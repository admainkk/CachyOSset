#!/usr/bin/env bash
# ==============================================================================
# CachyOSset — 回滚
#
#   ./scripts/rollback.sh                  列出可用备份
#   ./scripts/rollback.sh latest           还原最近一次备份
#   ./scripts/rollback.sh latest --yes     同上，不交互（脚本里用）
#   ./scripts/rollback.sh <目录>           还原指定备份
#
# 备份是 install.sh 在覆盖前打的 tar.gz（~/.local/state/cachyosset/backups/<时间>/）。
# 还原前会把「当前状态」再打一份 tar.gz，所以回滚本身也可撤销。
# ==============================================================================
set -uo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib.sh
. "$REPO_DIR/scripts/lib.sh"

ASSUME_YES=0
target=""
for arg in "$@"; do
    case "$arg" in
        -y|--yes|-f|--force) ASSUME_YES=1 ;;
        -h|--help)
            sed -n '2,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        -*) die "未知选项: $arg（可用: --yes）" ;;
        *)
            [ -z "$target" ] || die "只能指定一个备份，多给了: $arg"
            target="$arg" ;;
    esac
done

list_backups() {
    [ -d "$BACKUP_ROOT" ] || { note "还没有任何备份"; return 1; }
    local d found=0
    for d in "$BACKUP_ROOT"/*/; do
        [ -d "$d" ] || continue
        if backup_is_valid "${d%/}"; then
            if [ -f "$d/paths.txt" ]; then
                printf '  %s  (%s)\n' "$(basename "$d")" \
                    "$(du -h "$d/home.tar.gz" 2>/dev/null | cut -f1)"
                sed 's/^/       /' "$d/paths.txt"
            else
                printf '  %s  (%s)\n' "$(basename "$d")" \
                    "$(du -h "$d/home.tar.gz" 2>/dev/null | cut -f1)"
            fi
            found=$((found + 1))
        else
            # 截断/损坏的备份直接标出来，别让它被当成可用选项
            printf '  %s  [损坏，不可用]\n' "$(basename "$d")"
        fi
    done
    [ "$found" -gt 0 ]
}

if [ -z "$target" ]; then
    log "可用备份"
    list_backups || exit 1
    printf '\n用法: %s latest|<备份目录名> [--yes]\n' "${0##*/}"
    exit 0
fi

if [ "$target" = "latest" ]; then
    # 只从**有效**备份里挑最近一个；损坏的不算
    target=""
    while IFS= read -r d; do
        if backup_is_valid "$d"; then target="$(basename "$d")"; break; fi
    done < <(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -printf '%p\n' 2>/dev/null | sort -r)
    [ -n "$target" ] || die "没有可用的备份（可能全部损坏）"
fi

# 允许三种写法：备份目录名 / 相对备份根的路径 / 绝对路径
case "$target" in
    /*) BK="$target" ;;
    */*) BK="$BACKUP_ROOT/$target" ;;
    *) BK="$BACKUP_ROOT/$target" ;;
esac
backup_is_valid "$BK" || die "备份不存在或已损坏: $BK"

log "将要还原: $BK"
[ -f "$BK/paths.txt" ] && { note "包含路径:"; sed 's/^/   /' "$BK/paths.txt"; }

if [ "$ASSUME_YES" != "1" ]; then
    if [ ! -t 0 ]; then
        die "非交互环境（stdin 不是终端），请显式加 --yes"
    fi
    printf '确认还原？当前状态会先另存一份。 [y/N] '
    read -r ans || true
    case "${ans:-n}" in y|Y) ;; *) die "已取消" ;; esac
fi

# 还原前必须先把当前状态存下来；存不下来就不许动手（否则回滚本身无法撤销）
safety="$BACKUP_ROOT/$(date +%Y%m%d-%H%M%S)-pre-rollback"
paths=()
if [ -f "$BK/paths.txt" ]; then
    while IFS= read -r rel; do [ -n "$rel" ] && paths+=("$rel"); done < "$BK/paths.txt"
fi

# 备份时的路径现在可能已经不在了（用户自己删了）。tar 遇到不存在的成员会退 2，
# 旧版就直接中止、且不告诉用户是哪个路径 —— 无法定位。这里先过滤并告知。
if [ "${#paths[@]}" -gt 0 ]; then
    live=(); gone=()
    for rel in "${paths[@]}"; do
        case "$rel" in
            /*) p="$rel" ;;
            *)  p="$HOME/$rel" ;;
        esac
        if [ -e "$p" ] || [ -L "$p" ]; then live+=("$rel"); else gone+=("$rel"); fi
    done
    if [ "${#gone[@]}" -gt 0 ]; then
        warn "以下路径当前已不存在，不会计入安全备份："
        printf '   %s\n' "${gone[@]}"
    fi
    paths=()
    [ "${#live[@]}" -gt 0 ] && paths=("${live[@]}")
fi

if [ "${#paths[@]}" -gt 0 ]; then
    mkdir -p "$safety" || die "无法创建安全备份目录: $safety"
    ( umask 077 && tar -P -czf "$safety/home.tar.gz" -C "$HOME" "${paths[@]}" 2>/dev/null ) \
        || { rm -rf "$safety"; die "当前状态另存失败（路径: ${paths[*]}），已中止（不覆盖）"; }
    cp -f "$BK/paths.txt" "$safety/paths.txt" 2>/dev/null || true
    tar -tzf "$safety/home.tar.gz" >/dev/null 2>&1 \
        || { rm -rf "$safety"; die "安全备份自检失败，已中止（不覆盖）"; }
    ok "当前状态已另存: $safety"
fi
# 回滚也会产生备份，同样参与轮转，否则反复回滚会堆
prune_backups

tar -P -xzf "$BK/home.tar.gz" -C "$HOME" || die "解包失败（备份可能已损坏）"
ok "已还原 $target"

# 回滚只覆盖、不删除：部署产物（备份里本来没有的文件）会留下来。
# 不自动删（可能误删用户后来自己加的），但必须让用户看见。
# 判据：把归档的成员列表与当前磁盘对照，当前有、归档里没有的 = 残留。
arch_list="$(mktemp)"; cur_list="$(mktemp)"
tar -tzf "$BK/home.tar.gz" 2>/dev/null \
    | sed 's|^\./||; s|/$||' | grep -v '^$' | sort -u > "$arch_list" || true

for rel in "${paths[@]}"; do
    case "$rel" in
        /*) p="$rel" ;;
        *)  p="$HOME/$rel" ;;
    esac
    [ -e "$p" ] || [ -L "$p" ] || continue
    if [ -d "$p" ]; then
        find "$p" -mindepth 1 2>/dev/null | sed "s|^$HOME/||"
    else
        printf '%s\n' "${p#"$HOME"/}"
    fi
done | sort -u > "$cur_list" || true

leftover="$(comm -13 "$arch_list" "$cur_list" 2>/dev/null | head -20)"
n_left="$(comm -13 "$arch_list" "$cur_list" 2>/dev/null | wc -l)"
rm -f "$arch_list" "$cur_list"

if [ "${n_left:-0}" -gt 0 ]; then
    warn "回滚只还原、不删除：另有 $n_left 个文件是部署带进来、备份里没有的，仍留在磁盘上"
    printf '%s\n' "$leftover" | sed 's|^|   ~/|'
    [ "$n_left" -gt 20 ] && note "（只列出前 20 个）"
    note "确认不需要的可以手工删；不确定就先留着，它们不影响已还原的配置"
fi

note "重新加载: niri msg action load-config-file ; systemctl --user daemon-reload"
