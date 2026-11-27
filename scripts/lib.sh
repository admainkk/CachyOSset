#!/usr/bin/env bash
# ==============================================================================
# CachyOSset — 共用函数库
# 被 install.sh / scripts/*.sh source。不要在 set -u 之外单独执行。
# ==============================================================================

# 配置里使用的家目录占位符（上游 Nyxuri 同款约定）
PLACEHOLDER_HOME="/home/user"

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/cachyosset"
BACKUP_ROOT="$STATE_DIR/backups"

if [ -t 1 ]; then
    C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'
    C_BLU=$'\033[34m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'
else
    C_RED=''; C_GRN=''; C_YEL=''; C_BLU=''; C_DIM=''; C_OFF=''
fi

log()  { printf '%s:: %s%s\n' "$C_BLU" "$*" "$C_OFF"; }
ok()   { printf '%s[✓] %s%s\n' "$C_GRN" "$*" "$C_OFF"; }
warn() { printf '%s[!] %s%s\n' "$C_YEL" "$*" "$C_OFF" >&2; }
die()  { printf '%s[✗] %s%s\n' "$C_RED" "$*" "$C_OFF" >&2; exit 1; }
note() { printf '%s   %s%s\n' "$C_DIM" "$*" "$C_OFF"; }

have() { command -v "$1" >/dev/null 2>&1; }

# DRY_RUN=1 时只打印，不执行
run() {
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf '   %s[dry-run]%s %s\n' "$C_DIM" "$C_OFF" "$*"
        return 0
    fi
    "$@"
}

# ---- 家目录占位符渲染 --------------------------------------------------------
# 把 profile/ 里的 /home/user 渲染成真实 $HOME 后写盘。
_render_escape() {
    local s="$1"
    s="${s//\\/\\\\}"; s="${s//|/\\|}"; s="${s//&/\\&}"
    printf '%s' "$s"
}

render_copy() {
    local src="$1" dest="$2" home_esc
    home_esc="$(_render_escape "$HOME")"
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf '   %s[dry-run]%s render %s -> %s\n' "$C_DIM" "$C_OFF" "${src#$REPO_DIR/}" "${dest#$HOME/}"
        return 0
    fi
    mkdir -p "$(dirname "$dest")"
    sed "s|${PLACEHOLDER_HOME}|${home_esc}|g" "$src" > "$dest.cachyosset.tmp"
    mv -f "$dest.cachyosset.tmp" "$dest"
}

# 递归部署一个目录；符号链接保持为符号链接（effects.kdl 的护眼状态不能重置）
# 已存在的顶层符号链接保持不动。
deploy_dir() {
    local src="$1" dest="$2" link_target rel f
    # 注意：mkdir 必须走 run()，否则 --dry-run 会真的建出空目录（README 承诺只读）。
    run mkdir -p "$dest" 2>/dev/null || true
    while IFS= read -r -d '' f; do
        rel="${f#"$src"/}"
        if [ -L "$f" ]; then
            link_target="$(readlink "$f")"
            if [ -e "$dest/$rel" ] || [ -L "$dest/$rel" ]; then
                note "保留现有符号链接 ~/${dest#$HOME/}/$rel"
            else
                run ln -sfn "$link_target" "$dest/$rel"
            fi
        else
            render_copy "$f" "$dest/$rel"
        fi
    # 只取普通文本文件；__pycache__/*.pyc 等二进制若混进来，render_copy 的 sed 会写坏它们。
    done < <(find "$src" \( -type f -o -type l \) \
                 ! -path '*__pycache__*' ! -name '*.pyc' -print0 | sort -z)
}

# ---- 备份 --------------------------------------------------------------------
# 只保留最近 N 份（默认 10），防止长期使用堆积。
# 可用 CACHYOSSET_KEEP_BACKUPS 覆盖。
KEEP_BACKUPS="${CACHYOSSET_KEEP_BACKUPS:-10}"

prune_backups() {
    local keep="${KEEP_BACKUPS:-10}" dirs=() d i=0
    [ -d "$BACKUP_ROOT" ] || return 0
    [ "${DRY_RUN:-0}" = "1" ] && return 0
    while IFS= read -r d; do dirs+=("$d"); done < <(
        find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort -r
    )
    for d in "${dirs[@]:-}"; do
        [ -n "$d" ] || continue
        i=$((i + 1))
        [ "$i" -le "$keep" ] && continue
        rm -rf "${BACKUP_ROOT:?}/$d"
        note "清理旧备份: $d"
    done
}

# 用法: backup_paths ".config/niri" ".config/noctalia" ...
# 结果路径写入全局 NEW_BACKUP_DIR
backup_paths() {
    local rel existing=()
    NEW_BACKUP_DIR="$BACKUP_ROOT/$(date +%Y%m%d-%H%M%S)"
    for rel in "$@"; do
        if [ -e "$HOME/$rel" ] || [ -L "$HOME/$rel" ]; then
            existing+=("$rel")
        fi
    done
    if [ "${#existing[@]}" -eq 0 ]; then
        note "没有需要备份的现有配置（全新安装）"
        return 0
    fi
    # 先判 dry-run 再建目录：否则 --dry-run 也会留下 backups/<时间戳>/
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf '   %s[dry-run]%s tar -czf %s -C $HOME %s\n' "$C_DIM" "$C_OFF" \
            "${NEW_BACKUP_DIR#$HOME/}/home.tar.gz" "${existing[*]}"
        return 0
    fi
    mkdir -p "$NEW_BACKUP_DIR" "$STATE_DIR"
    if tar -czf "$NEW_BACKUP_DIR/home.tar.gz" -C "$HOME" "${existing[@]}" 2>/dev/null; then
        printf '%s\n' "${existing[@]}" > "$NEW_BACKUP_DIR/paths.txt"
        printf '%s\n' "$NEW_BACKUP_DIR" > "$STATE_DIR/last-backup"
        ok "已备份 ${#existing[@]} 个路径 -> $NEW_BACKUP_DIR"
        prune_backups
    else
        warn "备份失败，继续（如需安全请先手动备份）"
        rmdir "$NEW_BACKUP_DIR" 2>/dev/null || true
        NEW_BACKUP_DIR=""
    fi
}
