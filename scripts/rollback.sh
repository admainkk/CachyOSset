#!/usr/bin/env bash
# ==============================================================================
# CachyOSset — 回滚
#
#   ./scripts/rollback.sh            列出可用备份
#   ./scripts/rollback.sh latest     还原最近一次备份
#   ./scripts/rollback.sh <目录>     还原指定备份
#
# 备份是 install.sh 在覆盖前打的 tar.gz（~/.local/state/cachyosset/backups/<时间>/）。
# 还原前会把「当前状态」再打一份 tar.gz，所以回滚本身也可撤销。
# ==============================================================================
set -uo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib.sh
. "$REPO_DIR/scripts/lib.sh"

list_backups() {
    [ -d "$BACKUP_ROOT" ] || { note "还没有任何备份"; return 1; }
    local d
    for d in "$BACKUP_ROOT"/*/; do
        [ -f "$d/home.tar.gz" ] || continue
        printf '  %s  (%s)\n' "$(basename "$d")" \
            "$(du -h "$d/home.tar.gz" 2>/dev/null | cut -f1)"
        [ -f "$d/paths.txt" ] && sed 's/^/       /' "$d/paths.txt"
    done
}

target="${1:-}"

if [ -z "$target" ]; then
    log "可用备份"
    list_backups || exit 1
    printf '\n用法: %s latest|<备份目录名>\n' "${0##*/}"
    exit 0
fi

if [ "$target" = "latest" ]; then
    target="$(ls -1d "$BACKUP_ROOT"/*/ 2>/dev/null | sort | tail -1)"
    [ -n "$target" ] || die "没有可用备份"
    target="$(basename "$target")"
fi

BK="$BACKUP_ROOT/$target"
[ -f "$BK/home.tar.gz" ] || die "找不到备份: $BK/home.tar.gz"

log "将要还原: $BK"
[ -f "$BK/paths.txt" ] && { note "包含路径:"; sed 's/^/   /' "$BK/paths.txt"; }

printf '确认还原？当前状态会先另存一份。 [y/N] '
read -r ans || true
case "${ans:-n}" in y|Y) ;; *) die "已取消" ;; esac

safety="$BACKUP_ROOT/$(date +%Y%m%d-%H%M%S)-pre-rollback"
mkdir -p "$safety"
paths=()
if [ -f "$BK/paths.txt" ]; then
    while IFS= read -r rel; do [ -n "$rel" ] && paths+=("$rel"); done < "$BK/paths.txt"
fi
if [ "${#paths[@]}" -gt 0 ]; then
    tar -czf "$safety/home.tar.gz" -C "$HOME" "${paths[@]}" 2>/dev/null \
        && ok "当前状态已另存: $safety" || warn "另存当前状态失败"
fi
# 回滚也会产生备份，同样参与轮转，否则反复回滚会堆
prune_backups

tar -xzf "$BK/home.tar.gz" -C "$HOME" || die "解包失败"
ok "已还原 $target"
note "重新加载: niri msg action load-config-file ; systemctl --user daemon-reload"
