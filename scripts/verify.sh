#!/usr/bin/env bash
# ==============================================================================
# CachyOSset — 部署后校验
# 只读检查，不改任何东西。
# 退出码：有 [✗] 硬失败 → 1；只有 [!] 告警 → 0（告警不等于故障，比如某软件没装）；
#         全通过 → 0。
#   ./scripts/verify.sh
# ==============================================================================
set -uo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib.sh
. "$REPO_DIR/scripts/lib.sh"

# ERR = 硬失败（配置真有问题）；WARN = 告警（环境差异，不一定是故障）
ERR=0
WARN=0
pass() { printf '%s[✓]%s %s\n' "$C_GRN" "$C_OFF" "$*"; }
fail() { printf '%s[✗]%s %s\n' "$C_RED" "$C_OFF" "$*"; ERR=$((ERR + 1)); }
soft() { printf '%s[!]%s %s\n' "$C_YEL" "$C_OFF" "$*"; WARN=$((WARN + 1)); }
# 信息：不计入任何计数（例如用户本就不要的组件）
hint() { printf '%s[·]%s %s\n' "$C_YEL" "$C_OFF" "$*"; }

# install.sh 会 export：0 = 用户明确不要 Nyxuri（--no-nyxuri / --profile base）
EXPECT_NYXURI="${CACHYOSSET_EXPECT_NYXURI:-1}"

log "1. 配置语法"
if have niri; then
    if niri validate -c "$HOME/.config/niri/config.kdl" >/dev/null 2>&1; then
        pass "niri validate 通过"
    else
        fail "niri validate 失败：niri validate -c ~/.config/niri/config.kdl"
    fi
else
    soft "未安装 niri"
fi

log "2. 关键命令"
for bin in niri noctalia kitty fish; do
    if have "$bin"; then pass "$bin"; else soft "$bin 缺失"; fi
done
if [ "$EXPECT_NYXURI" = "0" ]; then
    if [ -x "$HOME/.local/bin/nyxuri" ]; then
        pass "nyxuri CLI -> $HOME/.local/bin/nyxuri"
    else
        hint "nyxuri CLI 未部署（本次按请求跳过）"
    fi
elif [ -x "$HOME/.local/bin/nyxuri" ]; then
    pass "nyxuri CLI -> $HOME/.local/bin/nyxuri"
else
    soft "nyxuri CLI 不存在（部署失败？看阶段 2 日志）"
fi

log "3. 配置文件"
for f in .config/niri/config.kdl .config/niri/monitor.kdl .config/niri/binds.kdl \
         .config/niri/scripts/shell-action.sh .config/noctalia/noctalia-config.toml \
         .config/systemd/user/niri-power-mode.service .local/bin/niri-power-mode.sh; do
    if [ -e "$HOME/$f" ]; then pass "~/$f"; else fail "缺失 ~/$f"; fi
done
if [ -L "$HOME/.config/niri/effects.kdl" ]; then
    pass "effects.kdl -> $(readlink "$HOME/.config/niri/effects.kdl")（护眼状态）"
else
    soft "~/.config/niri/effects.kdl 不是符号链接，护眼切换会失效"
fi

log "4. 占位符渲染"
# 只检查配置类文件。README.md 等文档里出现 /home/user 是在解释占位符机制本身，
# 属于预期内容，不该当成未渲染。
leftover="$(grep -rl '/home/user' "$HOME/.config/niri" "$HOME/.config/noctalia" \
    "$HOME/.config/kitty" "$HOME/.config/fish" 2>/dev/null \
    | grep -E '\.(kdl|toml|conf|sh|css|fish|lua|py)$' | head -3 | tr '\n' ' ')"
if [ -n "$leftover" ]; then
    soft "仍有 /home/user 占位符未渲染：$leftover"
else
    pass "家目录路径已全部渲染为 $HOME"
fi

log "5. 用户服务"
if have systemctl; then
    if systemctl --user is-enabled niri-power-mode.service >/dev/null 2>&1; then
        pass "niri-power-mode.service enabled"
    else
        soft "niri-power-mode.service 未启用"
    fi
    if systemctl --user is-active niri-power-mode.service >/dev/null 2>&1; then
        pass "niri-power-mode.service active"
    else
        soft "niri-power-mode.service 未运行（需要图形会话；登录桌面后再看）"
    fi
else
    soft "没有 systemctl"
fi

log "6. 显示与刷新率"
if have niri && [ -n "${NIRI_SOCKET:-}$(ls -1 /run/user/$(id -u)/niri.wayland-*.sock 2>/dev/null | head -1)" ]; then
    out="$(niri msg outputs 2>/dev/null | head -40)"
    if [ -n "$out" ]; then
        printf '%s\n' "$out" | grep -E '^Output|Current mode|Variable refresh' | sed 's/^/   /'
        edp="$(niri msg outputs 2>/dev/null | grep -oP '^Output .*\(\K[^)]+' | grep -m1 '^eDP' || true)"
        if [ -n "$edp" ]; then
            pass "内屏连接器: $edp（注意：重启后可能改名 eDP-1 / eDP-2）"
        else
            soft "没找到已连接的 eDP 输出"
        fi
    else
        soft "niri msg outputs 无输出"
    fi
else
    note "不在 niri 会话内，跳过显示检查"
fi

log "7. 电源档位与 CPU 上限"
if have busctl; then
    prof="$(busctl get-property net.hadess.PowerProfiles /net/hadess/PowerProfiles \
        net.hadess.PowerProfiles ActiveProfile 2>/dev/null | sed 's/^s "//; s/"$//')"
    [ -n "${prof:-}" ] && pass "PowerProfiles: $prof" || soft "读不到 PowerProfiles 档位"
fi
if [ -d /sys/devices/system/cpu/intel_pstate ]; then
    note "no_turbo=$(cat /sys/devices/system/cpu/intel_pstate/no_turbo 2>/dev/null)  max_perf_pct=$(cat /sys/devices/system/cpu/intel_pstate/max_perf_pct 2>/dev/null)"
    if systemctl is-enabled ppd-power-saver-tune.service >/dev/null 2>&1; then
        # 旧版 unit 带 After=/Wants=power-profiles-daemon，会形成 ordering cycle。
        # 这个判断必须**先于** is-active：Restart=always 会把它反复拉起，
        # 偶尔看起来是 active，但 ordering cycle 仍然存在。
        if systemctl show -p After --value ppd-power-saver-tune.service 2>/dev/null \
             | tr ' ' '\n' | grep -qx 'power-profiles-daemon.service'; then
            fail "ppd-power-saver-tune.service 用的是旧版 unit（After=power-profiles-daemon）→ ordering cycle，开机启动会被 systemd 删掉。修复：见 docs/troubleshooting.md 第 25 节"
        elif systemctl is-active ppd-power-saver-tune.service >/dev/null 2>&1; then
            pass "ppd-power-saver-tune.service active"
        else
            soft "ppd-power-saver-tune.service enabled 但未 active：journalctl -t ppd-power-saver-tune -n 50"
        fi
    else
        note "未安装 CPU 限频服务（--with-power-tune 才会装）"
    fi
fi

log "8. 独显状态（有 nvidia-smi 才查）"
if have nvidia-smi; then
    nvidia-smi --query-gpu=name,pstate,power.draw,display_active --format=csv,noheader 2>/dev/null \
        | sed 's/^/   /' || soft "nvidia-smi 执行失败"
else
    note "没有 nvidia-smi（核显/无独显机器）"
fi

log "9. 失败单元"
if have systemctl; then
    u="$(systemctl --failed --no-legend --plain 2>/dev/null | head -5)"
    [ -n "$u" ] && { soft "system 级失败单元:"; printf '%s\n' "$u" | sed 's/^/   /'; } || pass "无失败的系统单元"
    uu="$(systemctl --user --failed --no-legend --plain 2>/dev/null | head -5)"
    [ -n "$uu" ] && { soft "user 级失败单元:"; printf '%s\n' "$uu" | sed 's/^/   /'; } || pass "无失败的用户单元"
fi

printf '\n'
if [ "$ERR" -eq 0 ] && [ "$WARN" -eq 0 ]; then
    ok "校验全部通过"
    exit 0
fi
if [ "$ERR" -gt 0 ]; then
    warn "$ERR 项失败、$WARN 项告警（见上）"
    exit 1
fi
# 只有告警：不算失败，但要让用户看见
warn "$WARN 项告警，无硬失败（告警不一定是故障，先看 docs/troubleshooting.md）"
exit 0
