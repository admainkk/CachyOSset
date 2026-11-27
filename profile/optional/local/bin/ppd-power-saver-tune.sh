#!/usr/bin/env bash
# ==============================================================================
# ppd-power-saver-tune.sh —— power-saver 档位的 CPU 加码（可选组件）
#
# 跟随 UPower/PowerProfiles 档位：
#   power-saver  -> no_turbo=1 + max_perf_pct=$MAX_PERF_PCT
#   其它档位     -> 原样写回启动时读到的值
#
# 与旧版的差异（旧版在本机实测「enabled 但 inactive，boot 时被 ordering cycle
# 删掉启动任务」）：
#   1. 单元不再声明 After=/Wants=power-profiles-daemon —— 去掉依赖环。
#      档位改用轮询读取，服务比 PPD 先起来也没关系。
#   2. 档位读取改用 busctl 直连 D-Bus，不再调用 powerprofilesctl
#      （它是 Python + PyGObject 脚本，python3.14 下会偶发 abort，
#        崩溃时空输出会被误判成「档位切换」，从而连续触发两次写 sysfs）。
#   3. 读失败就跳过本轮，绝不用空值触发写操作。
#   4. IGPU_TOGGLE 默认 0 —— 不再默认解绑核显。
#      本机内屏硬接在独显上（见 docs/hardware.md），解绑核显收益不明且有崩桌面风险。
#      想试就显式设 IGPU_TOGGLE=1，脚本自带 niri 健康检查与自动回滚。
#
# 状态：脚本语法已校验（bash -n）；systemd 单元未在全新机器上跑过 boot 验证。
# ==============================================================================
set -u

PSTATE=/sys/devices/system/cpu/intel_pstate
IGPU_PCI="${IGPU_PCI:-0000:00:02.0}"
IGPU_DRV=/sys/bus/pci/drivers/i915
MAX_PERF_PCT="${MAX_PERF_PCT:-60}"
INTERVAL="${INTERVAL:-3}"
IGPU_TOGGLE="${IGPU_TOGGLE:-0}"      # 0 = 只压 CPU，不动核显（默认）
HEALTH_DELAY="${HEALTH_DELAY:-3}"

log() { logger -t ppd-power-saver-tune -- "$*" 2>/dev/null || true; }
read_sys() { [ -r "$1" ] && cat "$1" 2>/dev/null || echo ""; }
write_sys() { [ -w "$1" ] && printf '%s\n' "$2" > "$1" 2>/dev/null; }

if [ ! -d "$PSTATE" ]; then
    log "没有 $PSTATE（非 Intel pstate），退出"
    exit 0
fi

ORIG_NO_TURBO="$(read_sys "$PSTATE/no_turbo")"; : "${ORIG_NO_TURBO:=0}"
ORIG_MAX_PCT="$(read_sys "$PSTATE/max_perf_pct")"; : "${ORIG_MAX_PCT:=100}"

# ---- niri 健康检查（只在动核显时用）----
niri_sock() { ls -1 /run/user/*/niri.wayland-*.sock 2>/dev/null | head -n1; }
niri_alive() {
    local s; s="$(niri_sock)"
    [ -n "$s" ] || return 0
    NIRI_SOCKET="$s" timeout 5 niri msg version >/dev/null 2>&1
}

igpu_bound() { [ -e "$IGPU_DRV/$IGPU_PCI" ]; }

igpu_off() {
    [ "$IGPU_TOGGLE" = "1" ] || return 0
    igpu_bound || return 0
    write_sys "$IGPU_DRV/unbind" "$IGPU_PCI" || return 1
    log "power-saver: 核显 $IGPU_PCI 已解绑"
    sleep "$HEALTH_DELAY"
    if ! niri_alive; then
        log "!! 解绑后 niri 无响应，立即回滚核显"
        write_sys "$IGPU_DRV/bind" "$IGPU_PCI"
        IGPU_TOGGLE=0
        log "已回滚；本次运行不再动核显"
        return 1
    fi
    log "健康检查通过"
    return 0
}

igpu_on() {
    [ "$IGPU_TOGGLE" = "1" ] || return 0
    igpu_bound && return 0
    [ -d "$IGPU_DRV" ] || return 0
    write_sys "$IGPU_DRV/bind" "$IGPU_PCI" && log "核显 $IGPU_PCI 已重新绑定"
}

apply_saver() {
    write_sys "$PSTATE/no_turbo" 1 && log "power-saver: no_turbo=1"
    write_sys "$PSTATE/max_perf_pct" "$MAX_PERF_PCT" && log "power-saver: max_perf_pct=$MAX_PERF_PCT"
    igpu_off
}

restore_orig() {
    write_sys "$PSTATE/no_turbo" "$ORIG_NO_TURBO" && log "restore: no_turbo=$ORIG_NO_TURBO"
    write_sys "$PSTATE/max_perf_pct" "$ORIG_MAX_PCT" && log "restore: max_perf_pct=$ORIG_MAX_PCT"
    igpu_on
}

on_exit() { restore_orig; log "服务退出，已全部还原"; exit 0; }
trap on_exit TERM INT HUP

# 读当前档位：走系统 D-Bus。失败返回非零，调用方跳过本轮。
get_profile() {
    local v
    v="$(busctl get-property net.hadess.PowerProfiles /net/hadess/PowerProfiles \
            net.hadess.PowerProfiles ActiveProfile 2>/dev/null)" || return 1
    v="${v#s \"}"
    v="${v%\"}"
    [ -n "$v" ] || return 1
    printf '%s' "$v"
}

log "start: max_perf_pct=$MAX_PERF_PCT igpu_toggle=$IGPU_TOGGLE"

last=""
while :; do
    if ! p="$(get_profile)"; then
        sleep "$INTERVAL"
        continue
    fi
    if [ "$p" != "$last" ]; then
        case "$p" in
            power-saver) apply_saver ;;
            *)           restore_orig ;;
        esac
        last="$p"
    fi
    sleep "$INTERVAL"
done
