#!/usr/bin/env bash
# niri-power-mode.sh
# 跟随 UPower 档位自动切刷新率：
#   power-saver  -> 切到 60Hz（省电）
#   其他档位     -> 恢复 monitor.kdl 里配置的原生模式（180Hz）
# 只改刷新率，不动分辨率、缩放、VRR、GPU、任何配置文件。
#
# 关于输出名：nvidia 的 DRM 连接器编号**会跨重启变化**（实测 eDP-1 -> eDP-2），
# 写死名字会导致 niri msg output <名字> 返回 "is not connected" 但退出码仍是 0，
# 脚本以为切换成功、实际什么都没做。所以这里每次自动探测已连接的输出，
# 优先 eDP*（笔记本内屏），可用 OUTPUT=eDP-1 强制指定。
set -u

OUTPUT="${OUTPUT:-}"                                    # 空 = 自动探测
SAVER_MODE="${SAVER_MODE:-2560x1600@60.001}"            # power-saver 档目标
RESTORE_FALLBACK="${RESTORE_FALLBACK:-2560x1600@180.002}"  # monitor.kdl 没写时的回退
CONFIG_KDL="${CONFIG_KDL:-$HOME/.config/niri/monitor.kdl}"
INTERVAL="${INTERVAL:-3}"

log() { logger -t niri-power-mode -- "$*" 2>/dev/null || true; }

# 从 niri 运行时目录找 socket，避免写死 PID
find_socket() {
    if [ -n "${NIRI_SOCKET:-}" ] && [ -S "${NIRI_SOCKET}" ]; then
        printf '%s' "$NIRI_SOCKET"; return 0
    fi
    local s
    s="$(ls -1 "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"/niri.wayland-*.sock 2>/dev/null | head -n1)"
    [ -n "$s" ] && printf '%s' "$s"
}

niri_msg() {
    local sock; sock="$(find_socket)"
    [ -n "$sock" ] || return 1
    NIRI_SOCKET="$sock" niri msg "$@" 2>/dev/null
}

# 列出「已连接」的输出及其当前模式，每行 "连接器名 模式"
# 输出未连接时 niri msg outputs 里没有 Current mode 行，正好被过滤掉
read_outputs() {
    niri_msg outputs | awk '
        /^Output .*\([^)]*\)/ {
            name = $0
            sub(/^.*\(/, "", name); sub(/\).*$/, "", name)
            next
        }
        /Current mode:/ && name != "" {
            m = $0
            sub(/.*@ /, "", m); sub(/ Hz.*/, "", m)
            print name, m
            name = ""
        }'
}

# 选一个输出并输出 "名字 模式"：
#   1) OUTPUT 若已连接，用它（手动强制）
#   2) 否则第一个已连接的 eDP*（笔记本内屏）
#   3) 再否则任何一个已连接输出
pick_output() {
    local n m first_edp="" first_any=""
    while read -r n m; do
        [ -n "$n" ] || continue
        [ -z "$first_any" ] && first_any="$n $m"
        case "$n" in
            eDP*) [ -z "$first_edp" ] && first_edp="$n $m" ;;
        esac
        if [ -n "$OUTPUT" ] && [ "$n" = "$OUTPUT" ]; then
            printf '%s %s' "$n" "$m"; return 0
        fi
    done <<< "$(read_outputs)"

    if [ -n "$OUTPUT" ]; then
        # 指定了名字但它没连上：不要瞎切别的屏
        return 1
    fi
    [ -n "$first_edp" ] && { printf '%s' "$first_edp"; return 0; }
    [ -n "$first_any" ] && { printf '%s' "$first_any"; return 0; }
    return 1
}

# 恢复目标 = monitor.kdl 里为该输出配置的 mode，没配就回退到 RESTORE_FALLBACK
restore_mode() {
    local out="$1" m
    m="$(awk -v out="$out" '
        $0 ~ "^[[:space:]]*output[[:space:]]+\"" out "\"" { inblock=1; next }
        inblock && /^[[:space:]]*}/ { inblock=0 }
        inblock && /^[[:space:]]*mode[[:space:]]+"/ {
            gsub(/.*mode[[:space:]]+"/, ""); gsub(/".*/, ""); print; exit
        }' "$CONFIG_KDL" 2>/dev/null)"
    [ -n "$m" ] && printf '%s' "$m" || printf '%s' "$RESTORE_FALLBACK"
}

set_mode() {   # $1 = 连接器名, $2 = 模式
    niri_msg output "$1" mode "$2" >/dev/null
}

# 读当前档位：直接走系统 D-Bus
# 注意：不要用 powerprofilesctl —— 它是 Python+PyGObject 脚本，在 python3.14 下会
# 偶发 abort（PyGILState_Ensure 致命错误），崩溃时输出为空会被误判成"档位切换"，
# 从而连续触发两次 modeset（黑屏）。这里用 busctl，失败即返回非零。
get_profile() {
    local v
    v="$(busctl get-property net.hadess.PowerProfiles /net/hadess/PowerProfiles \
            net.hadess.PowerProfiles ActiveProfile 2>/dev/null)" || return 1
    v="${v#s \"}"
    v="${v%\"}"
    [ -n "$v" ] || return 1
    printf '%s' "$v"
}

log "start: output=${OUTPUT:-auto} saver=$SAVER_MODE fallback=$RESTORE_FALLBACK"

last=""
while :; do
    # 读取失败（服务未就绪 / D-Bus 抖动）时跳过本轮：绝不因空值触发 modeset
    if ! p="$(get_profile)"; then
        sleep "$INTERVAL"
        continue
    fi

    if [ "$p" != "$last" ]; then
        if picked="$(pick_output)"; then
            name="${picked% *}"
            cur="${picked##* }"
            case "$p" in
                power-saver) target="$SAVER_MODE" ;;
                *)           target="$(restore_mode "$name")" ;;
            esac
            if [ -z "$target" ] || [ "$cur" = "${target##*@}" ]; then
                # 已经是目标刷新率，不需要 modeset
                last="$p"
            elif set_mode "$name" "$target"; then
                last="$p"
                log "$p [$name]: ${cur:-?}Hz -> ${target##*@}Hz"
            else
                # 不更新 last：下一轮继续重试，不会因为一次失败就放弃
                log "$p [$name]: 切换失败 -> $target（下一轮重试）"
            fi
        else
            # 同样不更新 last，等输出连上/改对名字
            log "no connected output (want=${OUTPUT:-any})，下一轮重试"
        fi
    fi

    sleep "$INTERVAL"
done
