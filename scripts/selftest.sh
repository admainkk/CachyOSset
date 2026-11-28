#!/usr/bin/env bash
# ==============================================================================
# CachyOSset — 安装器自检（不需要真机、不需要 sudo、不碰真实 $HOME）
#
#   ./scripts/selftest.sh            跑全部用例
#   ./scripts/selftest.sh -v         额外打印每个用例的原始输出
#
# 每个用例都在 mktemp 出来的沙盒 HOME 里跑，pacman/systemctl/sudo 一律换成桩，
# 所以可以在已部署好的机器上反复跑，不会改动任何真实文件。
# ==============================================================================
set -uo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
VERBOSE=0
[ "${1:-}" = "-v" ] && VERBOSE=1

PASS=0; FAIL=0; FAILED_NAMES=()
C_GRN=$'\033[32m'; C_RED=$'\033[31m'; C_YEL=$'\033[33m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'

pass_t() { PASS=$((PASS + 1)); printf '%s[✓]%s %s\n' "$C_GRN" "$C_OFF" "$*"; }
fail_t() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); printf '%s[✗]%s %s\n' "$C_RED" "$C_OFF" "$*"; }
show()   { [ "$VERBOSE" = "1" ] && sed 's/^/      | /' "$1" || true; }

# ---- 沙盒 ---------------------------------------------------------------------
# 建一个 HOME + 一组桩命令。所有用例都从这里起步。
new_sandbox() {
    SB="$(mktemp -d)"; SBHOME="$SB/home"; SBBIN="$SB/bin"
    mkdir -p "$SBHOME" "$SBBIN"
    export STUB_LOG="$SB/calls.log"; : > "$STUB_LOG"

    # pacman：默认「包都装了」，-Qqo 给出假归属
    cat > "$SBBIN/pacman" <<'EOF'
#!/bin/sh
echo "[pacman] $*" >> "$STUB_LOG"
case "$1" in
  -Qq)  exit "${STUB_PACMAN_Q:-0}" ;;
  -Qqo) echo "stub-owner" ;;
  -Si)  exit 0 ;;
esac
exit 0
EOF
    # systemctl：ppd-power-saver-tune 当作已启用且 unit 是新版（After 里没有 ppd）
    cat > "$SBBIN/systemctl" <<'EOF'
#!/bin/sh
echo "[systemctl] $*" >> "$STUB_LOG"
case "$*" in
  *"is-enabled ppd-power-saver-tune.service"*) exit 0 ;;
  *"show -p After"*)                           echo "basic.target"; exit 0 ;;
  *is-enabled*)                                exit 1 ;;
  *is-active*)                                 exit 0 ;;
esac
exit 0
EOF
    printf '#!/bin/sh\necho "[sudo] $*" >> "$STUB_LOG"\nexit 0\n' > "$SBBIN/sudo"
    chmod +x "$SBBIN"/*
}

# 在沙盒里跑 install.sh：run_install [参数...]
run_install() {
    env HOME="$SBHOME" PATH="$SBBIN:/usr/local/bin:/usr/bin:/bin" \
        "$REPO_DIR/install.sh" "$@" > "$SB/out.log" 2>&1
}

cleanup_sandbox() { [ -n "${SB:-}" ] && rm -rf "$SB"; SB=""; }

# ---- 1. 语法 ------------------------------------------------------------------
t_syntax() {
    local f bad=0
    for f in install.sh scripts/lib.sh scripts/verify.sh scripts/rollback.sh scripts/selftest.sh; do
        bash -n "$REPO_DIR/$f" || bad=$((bad + 1))
    done
    [ "$bad" -eq 0 ] && pass_t "bash -n 全部通过" || fail_t syntax "$bad 个脚本语法错误"
}

# ---- 2. 参数解析与退出码 -------------------------------------------------------
t_args() {
    local n=0
    "$REPO_DIR/install.sh" --help >/dev/null 2>&1            || { fail_t args "--help 退出码非 0"; return; }
    for bad_arg in --bogus --profile --profile= --profile=nope; do
        "$REPO_DIR/install.sh" "$bad_arg" >/dev/null 2>&1 && n=$((n + 1))
    done
    [ "$n" -eq 0 ] && pass_t "非法参数/档位全部退出非 0" || fail_t args "$n 个非法参数被当成合法"
}

# ---- 3. HOME 缺失要给人话 ------------------------------------------------
t_home_unset() {
    new_sandbox
    local out rc
    out="$(env -u HOME "$REPO_DIR/install.sh" --dry-run 2>&1)"; rc=$?
    cleanup_sandbox
    if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'HOME 未设置'; then
        pass_t "HOME 未设置：退出 1 且提示可读"
    else
        fail_t home "HOME 未设置时 rc=$rc，输出: $out"
    fi
}

# ---- 4. dry-run 必须零写入 -----------------------------------------------------
t_dry_run() {
    new_sandbox
    run_install --dry-run --yes
    local n
    n="$(find "$SBHOME" -mindepth 1 | wc -l)"
    cleanup_sandbox
    [ "$n" -eq 0 ] && pass_t "dry-run 零写入（沙盒 HOME 仍然空）" || fail_t dryrun "dry-run 写了 $n 个路径"
}

# ---- 5. 完整部署：渲染/符号链接/权限 -------------------------------------------
t_deploy() {
    new_sandbox
    run_install --profile base --yes; local rc=$?
    local err=()
    [ "$rc" -eq 0 ] || err+=("exit=$rc")
    grep -rlq '/home/user' "$SBHOME/.config" 2>/dev/null && err+=("占位符未渲染")
    [ -L "$SBHOME/.config/niri/effects.kdl" ] || err+=("effects.kdl 不是符号链接")
    [ "$(readlink "$SBHOME/.config/niri/effects.kdl")" = "effects_normal.kdl" ] || err+=("effects.kdl 指向错")
    [ -x "$SBHOME/.config/niri/scripts/shell-action.sh" ] || err+=("shell-action.sh 不可执行")
    [ -x "$SBHOME/.local/bin/niri-power-mode.sh" ] || err+=("niri-power-mode.sh 不可执行")
    [ "$(stat -c '%a' "$SBHOME/.config/niri/config.kdl")" = "644" ] || err+=("config.kdl 权限不是 644")
    grep -q "$SBHOME/.config/noctalia/templates" "$SBHOME/.config/noctalia/noctalia-config.toml" 2>/dev/null \
        || err+=("toml 里的家目录没渲染成 $SBHOME")
    show "$SB/out.log"; cleanup_sandbox
    [ "${#err[@]}" -eq 0 ] && pass_t "完整部署：渲染/符号链接/可执行位/权限都正确" \
                           || fail_t deploy "${err[*]}"
}

# ---- 6. 幂等：连跑两次，配置文件字节一致 ---------------------------------------
t_idempotent() {
    new_sandbox
    run_install --profile base --yes
    local a b
    a="$(find "$SBHOME/.config" "$SBHOME/.local/bin" -type f -exec sha256sum {} + | sort)"
    run_install --profile base --yes
    b="$(find "$SBHOME/.config" "$SBHOME/.local/bin" -type f -exec sha256sum {} + | sort)"
    cleanup_sandbox
    [ "$a" = "$b" ] && pass_t "幂等：第二次部署后配置字节一致" || fail_t idem "两次部署结果不同"
}

# ---- 7. 备份 → 手改 → 覆盖 → 回滚 --------------------------------------------
t_backup_rollback() {
    new_sandbox
    run_install --profile base --yes
    echo '# 用户手改标记' >> "$SBHOME/.config/niri/binds.kdl"
    run_install --profile base --yes
    local bk
    bk="$(ls -d "$SBHOME/.local/state/cachyosset/backups"/*/ 2>/dev/null | head -1)"
    local err=()
    [ -n "$bk" ] || err+=("第二次部署没有产生备份")
    grep -q '# 用户手改标记' "$SBHOME/.config/niri/binds.kdl" && err+=("覆盖失败（手改还在）")
    env HOME="$SBHOME" PATH="$SBBIN:$PATH" "$REPO_DIR/scripts/rollback.sh" latest --yes \
        > "$SB/rb.log" 2>&1 || err+=("rollback 退出码非 0")
    grep -q '# 用户手改标记' "$SBHOME/.config/niri/binds.kdl" || err+=("回滚没还原手改")
    ls -d "$SBHOME/.local/state/cachyosset/backups"/*-pre-rollback >/dev/null 2>&1 \
        || err+=("回滚前没留安全备份")
    show "$SB/rb.log"; cleanup_sandbox
    [ "${#err[@]}" -eq 0 ] && pass_t "备份 → 覆盖 → 回滚 latest 全链路" || fail_t rollback "${err[*]}"
}

# ---- 8. 备份失败必须中止，且不碰用户文件 ---------------------------------------
t_backup_fail() {
    new_sandbox
    run_install --profile base --yes                       # 先装一遍，制造已有配置
    printf 'MUST-SURVIVE\n' > "$SBHOME/.config/niri/config.kdl"
    local before; before="$(sha256sum "$SBHOME/.config/niri/config.kdl")"
    # 全新安装不会建 state 目录，先建出来再设成不可写，模拟磁盘满/权限坏
    mkdir -p "$SBHOME/.local/state/cachyosset"
    chmod 500 "$SBHOME/.local/state/cachyosset"            # 备份目录不可写
    run_install --profile base --yes; local rc=$?
    chmod 700 "$SBHOME/.local/state/cachyosset"
    local after; after="$(sha256sum "$SBHOME/.config/niri/config.kdl")"
    local err=()
    [ "$rc" -eq 1 ] || err+=("退出码 $rc，预期 1")
    [ "$before" = "$after" ] || err+=("用户文件被改写了")
    grep -q '已中止' "$SB/out.log" || err+=("没有明确说已中止")
    show "$SB/out.log"; cleanup_sandbox
    [ "${#err[@]}" -eq 0 ] && pass_t "备份失败：中止 + 退出 1 + 原文件不动" || fail_t backupfail "${err[*]}"
}

# ---- 9. 写入被截断（ulimit -f）时原文件不动 ------------------------------------
t_truncate() {
    new_sandbox
    mkdir -p "$SBHOME/.config"
    local src="$SB/big.src"
    : > "$src"
    local i
    for i in $(seq 1 200); do printf '%s\n' "$(head -c 200 /dev/zero | tr '\0' 'B')" >> "$src"; done
    printf 'ORIGINAL\n' > "$SBHOME/.config/big.conf"

    ( export HOME="$SBHOME" REPO_DIR="$REPO_DIR" DRY_RUN=0
      # shellcheck source=lib.sh
      . "$REPO_DIR/scripts/lib.sh"
      ulimit -f 1
      render_copy "$src" "$SBHOME/.config/big.conf" ) > "$SB/out.log" 2>&1
    local rc=$?
    local err=()
    [ "$rc" -ne 0 ] || err+=("截断时返回了 0")
    [ "$(cat "$SBHOME/.config/big.conf")" = "ORIGINAL" ] || err+=("原文件被截断覆盖")
    [ "$(find "$SBHOME/.config" -name '.cachyosset.*' | wc -l)" -eq 0 ] || err+=("残留临时文件")
    show "$SB/out.log"; cleanup_sandbox
    [ "${#err[@]}" -eq 0 ] && pass_t "ulimit 截断：返回非 0、原文件不动、无临时残留" || fail_t truncate "${err[*]}"
}

# ---- 10. 基础服务 enable：服务名 ≠ 包名（历史 bug 回归）------------------------
t_service_map() {
    new_sandbox
    run_install --profile base --yes
    local err=() svc
    for svc in power-profiles-daemon.service NetworkManager.service bluetooth.service; do
        grep -q "enable --now $svc" "$STUB_LOG" || err+=("$svc 没被 enable")
    done
    # dry-run 也要把动作打出来（不能因为 dry-run 就整段跳过）
    : > "$STUB_LOG"
    run_install --profile base --dry-run
    grep -q 'dry-run\] sudo systemctl enable --now bluetooth.service' "$SB/out.log" \
        || err+=("dry-run 没打印 enable 动作")
    show "$SB/out.log"; cleanup_sandbox
    [ "${#err[@]}" -eq 0 ] && pass_t "服务 enable：三个 unit 都覆盖，dry-run 也打印" || fail_t svcmap "${err[*]}"
}

# ---- 11. 备份轮转 -------------------------------------------------------------
t_rotation() {
    new_sandbox
    mkdir -p "$SBHOME/.config/niri"
    local i
    for i in 1 2 3 4 5; do
        printf 'v%s\n' "$i" > "$SBHOME/.config/niri/config.kdl"
        ( export HOME="$SBHOME" REPO_DIR="$REPO_DIR" DRY_RUN=0
          . "$REPO_DIR/scripts/lib.sh"
          KEEP_BACKUPS=3
          backup_paths .config/niri ) >/dev/null 2>&1
        sleep 1
    done
    local n; n="$(ls -1 "$SBHOME/.local/state/cachyosset/backups" 2>/dev/null | wc -l)"
    cleanup_sandbox
    [ "$n" -eq 3 ] && pass_t "备份轮转：KEEP_BACKUPS=3 时只留 3 份" || fail_t rotation "留了 $n 份，预期 3"
}

# ---- 12. 损坏备份：列表标出来、latest 跳过 ------------------------------------
t_corrupt_backup() {
    new_sandbox
    run_install --profile base --yes
    echo 'x' >> "$SBHOME/.config/niri/binds.kdl"
    run_install --profile base --yes                       # 产生第二份备份
    local all; all="$(ls -d "$SBHOME/.local/state/cachyosset/backups"/*/ | sort)"
    local newest; newest="$(printf '%s\n' "$all" | tail -1)"
    truncate -s 10 "${newest}home.tar.gz"                  # 弄坏最新的
    local err=()
    env HOME="$SBHOME" "$REPO_DIR/scripts/rollback.sh" > "$SB/list.log" 2>&1
    grep -q '损坏，不可用' "$SB/list.log" || err+=("列表没标出损坏")
    env HOME="$SBHOME" "$REPO_DIR/scripts/rollback.sh" "$(basename "$newest")" --yes \
        > "$SB/rb.log" 2>&1 && err+=("损坏备份竟然还原成功")
    env HOME="$SBHOME" "$REPO_DIR/scripts/rollback.sh" latest --yes > "$SB/rb2.log" 2>&1
    grep -q "$(basename "$newest")" "$SB/rb2.log" && err+=("latest 挑中了损坏备份")
    show "$SB/rb2.log"; cleanup_sandbox
    [ "${#err[@]}" -eq 0 ] && pass_t "损坏备份：标注、拒绝还原、latest 跳过" || fail_t corrupt "${err[*]}"
}

# ---- 13. verify.sh 的退出码语义 ----------------------------------------------
t_verify_exit() {
    local err=()
    new_sandbox
    env HOME="$SBHOME" "$REPO_DIR/scripts/verify.sh" > "$SB/empty.log" 2>&1
    [ $? -eq 1 ] || err+=("空 HOME 下 verify 没退出 1")
    cleanup_sandbox

    new_sandbox
    run_install --profile base --yes
    env HOME="$SBHOME" PATH="$SBBIN:/usr/local/bin:/usr/bin:/bin" \
        CACHYOSSET_EXPECT_NYXURI=0 "$REPO_DIR/scripts/verify.sh" > "$SB/v.log" 2>&1
    local rc=$?
    [ "$rc" -eq 0 ] || err+=("--no-nyxuri 场景 verify 退出 $rc，预期 0")
    grep -q '\[·\] nyxuri CLI 未部署' "$SB/v.log" || err+=("没把 nyxuri 缺失降级成 [·]")
    show "$SB/v.log"; cleanup_sandbox
    [ "${#err[@]}" -eq 0 ] && pass_t "verify 退出码：空 HOME→1，--no-nyxuri→0 且只提示" || fail_t verify "${err[*]}"
}

# ---- 14. 包清单可解析、无注释混入 ---------------------------------------------
t_pkg_lists() {
    local err=() f n
    for f in "$REPO_DIR"/packages/*.txt; do
        n="$(grep -vE '^\s*(#|$)' "$f" | tr -s ' \t' '\n' | grep -v '^$' | grep -cE '^\s*#')"
        [ "$n" -eq 0 ] || err+=("$(basename "$f") 混入 $n 行注释")
    done
    [ "${#err[@]}" -eq 0 ] && pass_t "包清单解析干净（无注释/空行混入）" || fail_t pkgs "${err[*]}"
}

# ---- 15. 备份必须早于 nyxuri -------------------------------------------------
# nyxuri 阶段自己就会写 ~/.config/{niri,kitty,fish,starship.toml}。
# 备份若排在它后面，归档里存的就是「已被覆盖后的内容」——用户原件不可恢复，
# 回滚等于没回滚。历史 bug：备份原本写在 phase_profile 里，晚于 phase_nyxuri。
t_backup_before_nyxuri() {
    new_sandbox
    # python3 换成桩：launcher.sh 会 exec python3 跑 nyxuri，桩模拟「插件写配置」。
    # 不桩的话这条用例会真的去跑上游 nyxuri（慢，且依赖网络/依赖）。
    cat > "$SBBIN/python3" <<'EOF'
#!/bin/sh
case "$*" in *version_info*) echo "3.13"; exit 0 ;; esac
mkdir -p "$HOME/.config/niri" "$HOME/.config/kitty"
printf 'NYXURI_WROTE\n' > "$HOME/.config/niri/config.kdl"
printf 'NYXURI_WROTE\n' > "$HOME/.config/kitty/kitty.conf"
exit 0
EOF
    chmod +x "$SBBIN/python3"
    mkdir -p "$SBHOME/.config/niri" "$SBHOME/.config/kitty"
    printf 'USER_ORIGINAL\n' > "$SBHOME/.config/niri/config.kdl"
    printf 'USER_ORIGINAL\n' > "$SBHOME/.config/kitty/kitty.conf"

    run_install --yes; local rc=$?          # desktop 档位，含 nyxuri
    local err=() bk line_bk line_nx
    [ "$rc" -eq 0 ] || err+=("exit=$rc")
    grep -q 'nyxuri on niri' "$SB/out.log" || err+=("nyxuri 阶段没跑，用例失效")
    bk="$(ls -d "$SBHOME/.local/state/cachyosset/backups"/*/ 2>/dev/null | head -1)"
    if [ -z "$bk" ]; then
        err+=("没有产生备份")
    else
        [ "$(tar -xzOf "$bk/home.tar.gz" .config/niri/config.kdl 2>/dev/null)" = "USER_ORIGINAL" ] \
            || err+=("归档里的 niri 配置不是用户原件（备份晚于 nyxuri）")
        [ "$(tar -xzOf "$bk/home.tar.gz" .config/kitty/kitty.conf 2>/dev/null)" = "USER_ORIGINAL" ] \
            || err+=("归档里的 kitty 配置不是用户原件")
    fi
    line_bk="$(grep -n '备份现有配置' "$SB/out.log" | head -1 | cut -d: -f1)"
    line_nx="$(grep -n 'nyxuri on niri' "$SB/out.log" | head -1 | cut -d: -f1)"
    { [ -n "$line_bk" ] && [ -n "$line_nx" ] && [ "$line_bk" -lt "$line_nx" ]; } \
        || err+=("备份阶段没有排在 nyxuri 之前")
    show "$SB/out.log"; cleanup_sandbox
    [ "${#err[@]}" -eq 0 ] && pass_t "备份早于 nyxuri：归档里是用户原件" \
                           || fail_t backuporder "${err[*]}"
}


# ---- 15. 备份名单覆盖可选组件（fcitx5-rime / 壁纸） -------------------------
# nyxuri 的 fcitx5-rime 插件写 .config/fcitx5-rime（不是 .config/fcitx5）；
# wallpapers 插件写 xdg:PICTURES/Wallpapers（中文 locale 是 ~/图片）。
# 两者都不在默认名单里，漏了就等于 nyxuri 覆盖用户配置无法回滚。
t_backup_optional_targets() {
    new_sandbox
    # xdg-user-dir 桩：真实行为是「没有 user-dirs.dirs 时返回 $HOME 本身」
    cat > "$SBBIN/xdg-user-dir" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$HOME"
STUB
    chmod +x "$SBBIN/xdg-user-dir"

    # 带开关：两个目录都要进备份
    mkdir -p "$SBHOME/.config/niri" "$SBHOME/.config/fcitx5-rime" "$SBHOME/Pictures/Wallpapers"
    echo A > "$SBHOME/.config/niri/rules.kdl"
    echo R > "$SBHOME/.config/fcitx5-rime/x.yaml"
    echo M > "$SBHOME/Pictures/Wallpapers/mine.jpg"
    HOME="$SBHOME" PATH="$SBBIN:$PATH" "$REPO_DIR/install.sh" \
        --skip-packages --no-nyxuri --with-fcitx5 --with-wallpapers --yes >"$SB/out.log" 2>&1
    local bk; bk="$(ls -d "$SBHOME"/.local/state/cachyosset/backups/*/ 2>/dev/null | head -1)"
    if [ -z "$bk" ]; then fail_t opt_targets "没有产生备份"; return; fi
    local miss=()
    tar -tzf "$bk/home.tar.gz" 2>/dev/null | grep -q 'fcitx5-rime/x.yaml' || miss+=("fcitx5-rime")
    tar -tzf "$bk/home.tar.gz" 2>/dev/null | grep -q 'Wallpapers/mine.jpg' || miss+=("壁纸")
    # paths.txt 与归档都要 600：备份是用户配置完整副本
    [ "$(stat -c %a "$bk/paths.txt")" = "600" ] || miss+=("paths.txt 权限 $(stat -c %a "$bk/paths.txt")")
    if [ "${#miss[@]}" -eq 0 ]; then
        pass_t "备份名单覆盖可选组件（fcitx5-rime / 壁纸）且清单 600"
    else
        fail_t opt_targets "缺失: ${miss[*]}"
    fi
}

# ---- 16. 不带可选开关时不放大备份 -------------------------------------------
t_backup_optional_skipped() {
    new_sandbox
    cat > "$SBBIN/xdg-user-dir" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$HOME"
STUB
    chmod +x "$SBBIN/xdg-user-dir"
    mkdir -p "$SBHOME/.config/niri" "$SBHOME/.config/fcitx5-rime" "$SBHOME/Pictures/Wallpapers"
    echo A > "$SBHOME/.config/niri/rules.kdl"
    echo R > "$SBHOME/.config/fcitx5-rime/x.yaml"
    echo M > "$SBHOME/Pictures/Wallpapers/mine.jpg"
    HOME="$SBHOME" PATH="$SBBIN:$PATH" "$REPO_DIR/install.sh" \
        --skip-packages --no-nyxuri --yes >"$SB/out.log" 2>&1
    local bk; bk="$(ls -d "$SBHOME"/.local/state/cachyosset/backups/*/ 2>/dev/null | head -1)"
    if [ -n "$bk" ] \
       && ! tar -tzf "$bk/home.tar.gz" 2>/dev/null | grep -q 'mine.jpg' \
       && ! tar -tzf "$bk/home.tar.gz" 2>/dev/null | grep -q 'fcitx5-rime'; then
        pass_t "未开可选组件时不无谓放大备份"
    else
        fail_t opt_skip "可选项被无谓打包进备份"
    fi
}


# ---- 18. 符号链接：备份必须含目标真实内容（P0） ----------------------------
# dotfiles 用户把 ~/.config/niri 软链到仓库外/仓库内目录。deploy_dir 与 render_copy
# 都会跟随链接写穿到目标，于是「覆盖」发生在链接目标里。若备份只存链接本身，
# 回滚只能还原一个空壳链接，目标文件仍是覆盖后的新版本 —— 原件永久丢失。
t_symlink_backup_deref() {
    new_sandbox
    mkdir -p "$SBHOME/dotfiles/niri" "$SBHOME/.config"
    echo "DOTFILES-ORIGINAL" > "$SBHOME/dotfiles/niri/config.kdl"
    ln -sfn "$SBHOME/dotfiles/niri" "$SBHOME/.config/niri"

    HOME="$SBHOME" PATH="$SBBIN:$PATH" "$REPO_DIR/install.sh" \
        --skip-packages --no-nyxuri --yes >"$SB/out.log" 2>&1
    local bk; bk="$(ls -d "$SBHOME"/.local/state/cachyosset/backups/*/ 2>/dev/null | head -1)"
    if [ -z "$bk" ]; then fail_t symlink_backup "没有产生备份"; return; fi

    local got
    got="$(tar -xzOf "$bk/home.tar.gz" dotfiles/niri/config.kdl 2>/dev/null | head -1)"
    if [ "$got" != "DOTFILES-ORIGINAL" ]; then
        fail_t symlink_backup "归档不含链接目标的真实内容（拿到: '${got}'）"
        return
    fi

    # 回滚必须真的把目标内容还原（而不只是把链接放回去）
    HOME="$SBHOME" PATH="$SBBIN:$PATH" "$REPO_DIR/scripts/rollback.sh" latest --yes \
        >"$SB/roll.log" 2>&1
    local after; after="$(head -1 "$SBHOME/dotfiles/niri/config.kdl" 2>/dev/null)"
    if [ "$after" = "DOTFILES-ORIGINAL" ]; then
        pass_t "符号链接：备份含目标内容，回滚能还原原件（P0）"
    else
        fail_t symlink_backup "回滚后目标内容不对: '${after}'"
    fi
}


# ---- 19. 回滚：提示残留 + 容忍已删除路径（P1 / P2-4） ----------------------
t_rollback_leftover() {
    new_sandbox
    mkdir -p "$SBHOME/.config/niri" "$SBHOME/.config/kitty"
    echo ORIG > "$SBHOME/.config/niri/rules.kdl"
    echo K > "$SBHOME/.config/kitty/kitty.conf"
    HOME="$SBHOME" PATH="$SBBIN:$PATH" "$REPO_DIR/install.sh" \
        --skip-packages --no-nyxuri --yes >"$SB/out.log" 2>&1

    # 用户自己删掉备份里列过的目录：回滚必须容忍，并说明是哪个
    rm -rf "$SBHOME/.config/kitty"
    HOME="$SBHOME" PATH="$SBBIN:$PATH" "$REPO_DIR/scripts/rollback.sh" latest --yes \
        >"$SB/roll.log" 2>&1
    local rc=$?
    local miss=()
    [ "$rc" -eq 0 ] || miss+=("已删除路径导致回滚失败 rc=$rc")
    grep -q '当前已不存在' "$SB/roll.log" || miss+=("没告知已删除的路径")
    grep -q '\.config/kitty' "$SB/roll.log" || miss+=("没点名 .config/kitty")
    grep -q '只还原、不删除' "$SB/roll.log" || miss+=("没提示残留文件")
    [ "$(head -1 "$SBHOME/.config/niri/rules.kdl")" = "ORIG" ] || miss+=("原件未还原")

    if [ "${#miss[@]}" -eq 0 ]; then
        pass_t "回滚：容忍已删除路径、点名它、并提示残留文件"
    else
        fail_t rollback_leftover "${miss[*]}"
    fi
}


# ---- 20. --skip-packages 必须真的挡住 nyxuri 装包（M-1） -------------------
# nyxuri on 会读 manifest 自行安装缺失的包，关 stdin 也拦不住
# （prompt_confirm 在 stdin 不可读时返回默认 "y"）。所以 --skip-packages
# 必须直接不跑 nyxuri on，否则「只重放配置」是假的。
t_skip_packages_no_nyxuri_install() {
    new_sandbox
    mkdir -p "$SBHOME"
    # 桩：真的 nyxuri 会写这个文件；被调用即说明没挡住
    cat > "$SBBIN/nyxuri" <<'STUB'
#!/usr/bin/env bash
echo "called: $*" >> "$STUB_LOG"
exit 0
STUB
    chmod +x "$SBBIN/nyxuri"
    # 让 install.sh 用的 ~/.local/bin/nyxuri 也指向桩
    mkdir -p "$SBHOME/.local/bin"
    ln -sfn "$SBBIN/nyxuri" "$SBHOME/.local/bin/nyxuri"

    HOME="$SBHOME" PATH="$SBBIN:$PATH" "$REPO_DIR/install.sh" \
        --skip-packages --yes >"$SB/out.log" 2>&1
    local miss=()
    if grep -q 'nyxuri on' "$STUB_LOG" 2>/dev/null; then
        miss+=("nyxuri on 仍被调用（会自行装包）")
    fi
    grep -q '跳过 nyxuri on' "$SB/out.log" || miss+=("没有告知用户已跳过")
    # 但 CLI 链接仍应保留
    [ -e "$SBHOME/.local/bin/nyxuri" ] || miss+=("nyxuri CLI 链接也没了")

    if [ "${#miss[@]}" -eq 0 ]; then
        pass_t "--skip-packages 不跑 nyxuri on（不会偷偷装 AUR 包）"
    else
        fail_t skip_packages "${miss[*]}"
    fi
}


# ---- 21. 包清单 CRLF / 行尾空格（M-3） -------------------------------------
# 仓库在 Windows 上被编辑过一次，或从网页复制粘贴，就会存成 CRLF。
# 旧管道只切空格和制表符，包名会带 \r → pacman -S 'niri\r' 找不到包，
# 整个清单静默全量失败。
t_pkglist_crlf() {
    new_sandbox
    mkdir -p "$SB/packages"
    printf 'niri\r\nkitty\r\n# 注释\r\n\r\nfish\r\n  base-devel  \r\n' > "$SB/packages/t.txt"
    local got
    got="$(REPO_DIR="$SB" bash -c '
        eval "$(sed -n "/^pkg_list()/,/^}/p" "'"$REPO_DIR"'/install.sh")"
        pkg_list t.txt' 2>/dev/null | tr '\n' ' ')"
    if [ "$got" = "base-devel fish kitty niri " ]; then
        pass_t "包清单 CRLF/行尾空格被清理"
    else
        fail_t pkglist_crlf "解析结果不对: '${got}'"
    fi
}


# ---- 22. 落盘前 niri validate（F-4，带降级） -------------------------------
# 坏配置必须在写进 ~/.config/niri 之前被拦住，而不是写完再在阶段 8 报错。
# 但目标机没装 niri 时要降级跳过，不能因为无法校验就把部署卡死。
t_niri_precheck() {
    # (a) 坏配置 → 拦住且 ~/.config/niri 不创建
    new_sandbox
    mkdir -p "$SB/repo"
    cp -a "$REPO_DIR/install.sh" "$REPO_DIR/scripts" "$REPO_DIR/packages" "$REPO_DIR/profile" "$SB/repo/" 2>/dev/null
    if [ -f "$SB/repo/profile/config/niri/config.kdl" ]; then
        printf '\nthis is not kdl {{{\n' >> "$SB/repo/profile/config/niri/config.kdl"
        HOME="$SBHOME" PATH="$SBBIN:$PATH" "$SB/repo/install.sh" \
            --skip-packages --no-nyxuri --yes >"$SB/out.log" 2>&1
        local rc=$?
        if [ "$rc" -ne 0 ] && [ ! -d "$SBHOME/.config/niri" ]; then
            pass_t "niri 预校验：坏配置被拦在落盘前（~/.config/niri 未创建）"
        else
            fail_t niri_precheck "坏配置未被拦住（rc=$rc, 目录存在=$([ -d "$SBHOME/.config/niri" ] && echo 是 || echo 否)）"
        fi
    else
        fail_t niri_precheck "复制 profile 失败，无法测试"
    fi
}

printf 'CachyOSset 自检 —— %s\n\n' "$REPO_DIR"
t_syntax
t_args
t_home_unset
t_dry_run
t_deploy
t_idempotent
t_backup_rollback
t_backup_fail
t_truncate
t_service_map
t_rotation
t_corrupt_backup
t_verify_exit
t_pkg_lists
t_backup_before_nyxuri
t_backup_optional_targets
t_backup_optional_skipped
t_symlink_backup_deref
t_rollback_leftover
t_skip_packages_no_nyxuri_install
t_pkglist_crlf
t_niri_precheck

printf '\n通过 %d 项，失败 %d 项\n' "$PASS" "$FAIL"
if [ "$FAIL" -gt 0 ]; then
    printf '%s失败用例:%s\n' "$C_YEL" "$C_OFF"
    printf '  - %s\n' "${FAILED_NAMES[@]}"
    exit 1
fi
exit 0
