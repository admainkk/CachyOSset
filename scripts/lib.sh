#!/usr/bin/env bash
# ==============================================================================
# CachyOSset — 共用函数库
# 被 install.sh / scripts/*.sh source。不要在 set -u 之外单独执行。
#
# 设计铁律（2026-11-27 破坏性测试后确立）：
#   1. 任何写盘动作都必须检查返回值；失败要冒泡到汇总与退出码。
#   2. 绝不把半成品 mv 到用户文件上（sed 被截断/磁盘满时长度会不对）。
#   3. 临时文件名必须不可预测（mktemp），避免预置同名符号链接写穿。
#   4. 备份失败就不许覆盖用户配置。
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

# 部署期错误计数：任何写入失败都累加，最后由调用方决定退出码
# 写盘失败计数。install.sh 的 phase_profile 会在阶段结束时读它做交叉校验，
# 避免只依赖局部 failed 变量而漏掉某些失败路径。
DEPLOY_ERRORS=0
deploy_error() { DEPLOY_ERRORS=$((DEPLOY_ERRORS + 1)); warn "$*"; }

# 临时文件登记表，异常退出时清理，避免留下 .cachyosset.* 垃圾
_TMP_FILES=()
cleanup_tmp_files() {
    local f
    for f in "${_TMP_FILES[@]:-}"; do
        [ -n "$f" ] && [ -e "$f" ] && rm -f "$f" 2>/dev/null
    done
    _TMP_FILES=()
}
trap cleanup_tmp_files EXIT INT TERM HUP

# DRY_RUN=1 时只打印，不执行
run() {
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf '   %s[dry-run]%s %s\n' "$C_DIM" "$C_OFF" "$*"
        return 0
    fi
    "$@"
}

# ---- 家目录占位符渲染 --------------------------------------------------------
_render_escape() {
    local s="$1"
    s="${s//\\/\\\\}"; s="${s//|/\\|}"; s="${s//&/\\&}"
    printf '%s' "$s"
}

# 渲染单个文件到 dest。
# 返回值：0 成功；非 0 失败（deploy_error 已累加 DEPLOY_ERRORS，调用方也要计数）。
render_copy() {
    local src="$1" dest="$2" home_esc tmp real_dest dir

    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf '   %s[dry-run]%s render %s -> %s\n' "$C_DIM" "$C_OFF" \
            "${src#"$REPO_DIR"/}" "${dest#"$HOME"/}"
        return 0
    fi

    # 目标是目录：明确报错，不要把文件塞进目录里
    if [ -d "$dest" ] && [ ! -L "$dest" ]; then
        deploy_error "跳过（目标是个目录，不是文件）: ~/${dest#"$HOME"/}"
        return 1
    fi

    # 目标是符号链接：跟随它写（dotfiles 用户常见），链接本身保留
    real_dest="$dest"
    if [ -L "$dest" ]; then
        real_dest="$(readlink -f "$dest" 2>/dev/null || true)"
        if [ -z "$real_dest" ]; then
            deploy_error "跳过（符号链接无法解析）: ~/${dest#"$HOME"/}"
            return 1
        fi
        if [ -d "$real_dest" ]; then
            deploy_error "跳过（符号链接指向目录）: ~/${dest#"$HOME"/} -> $real_dest"
            return 1
        fi
    fi

    dir="$(dirname "$real_dest")"
    if ! mkdir -p "$dir" 2>/dev/null; then
        deploy_error "无法创建目录: $dir"
        return 1
    fi

    home_esc="$(_render_escape "$HOME")"

    # mktemp 生成不可预测名字：预置同名符号链接无法写穿到别的文件
    if ! tmp="$(mktemp "$dir/.cachyosset.XXXXXXXX" 2>/dev/null)"; then
        deploy_error "无法创建临时文件于: $dir"
        return 1
    fi
    _TMP_FILES+=("$tmp")

    # sed 必须成功。磁盘满 / ulimit -f 时 sed 会被 SIGXFSZ 打断，返回非零。
    if ! sed "s|${PLACEHOLDER_HOME}|${home_esc}|g" "$src" > "$tmp" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        deploy_error "渲染失败（写入不完整）: ~/${dest#"$HOME"/}"
        return 1
    fi

    # 源非空但结果为空 = 渲染被截断，宁可失败也不要覆盖用户文件
    if [ -s "$src" ] && [ ! -s "$tmp" ]; then
        rm -f "$tmp" 2>/dev/null
        deploy_error "渲染结果为空（疑似截断）: ~/${dest#"$HOME"/}"
        return 1
    fi

    if ! mv -f "$tmp" "$real_dest" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        deploy_error "无法写入目标: ~/${dest#"$HOME"/}"
        return 1
    fi

    # mktemp 建的是 0600，mv 会把该权限带到目标文件上。
    # 配置不敏感，应与源文件保持一致（通常 644），否则用户看到的是一堆 -rw-------。
    local src_mode
    src_mode="$(stat -c '%a' "$src" 2>/dev/null || echo 644)"
    chmod "$src_mode" "$real_dest" 2>/dev/null || true

    return 0
}

# 递归部署一个目录；符号链接保持为符号链接（effects.kdl 的护眼状态不能重置）。
# 已存在的同名符号链接保持不动。
deploy_dir() {
    local src="$1" dest="$2" link_target rel f failed=0

    if [ ! -d "$src" ]; then
        deploy_error "源目录不存在: ${src#"$REPO_DIR"/}"
        return 1
    fi

    # 目标本身是符号链接（用户把 ~/.config/niri 链到 dotfiles 仓库）：跟随并说明
    if [ -L "$dest" ]; then
        note "~/${dest#"$HOME"/} 是符号链接 -> $(readlink "$dest" 2>/dev/null)，写入其目标"
    fi

    if ! run mkdir -p "$dest" 2>/dev/null; then
        deploy_error "无法创建目录: ~/${dest#"$HOME"/}"
        return 1
    fi

    while IFS= read -r -d '' f; do
        rel="${f#"$src"/}"
        if [ -L "$f" ]; then
            link_target="$(readlink "$f")"
            if [ -e "$dest/$rel" ] || [ -L "$dest/$rel" ]; then
                note "保留现有符号链接 ~/${dest#"$HOME"/}/$rel"
            else
                run ln -sfn "$link_target" "$dest/$rel" || {
                    deploy_error "无法创建符号链接: ~/${dest#"$HOME"/}/$rel"
                    failed=$((failed + 1))
                }
            fi
        else
            render_copy "$f" "$dest/$rel" || failed=$((failed + 1))
        fi
    # 只取普通文本文件；__pycache__/*.pyc 等二进制若混进来，render_copy 的 sed 会写坏它们。
    done < <(find "$src" \( -type f -o -type l \) \
                 ! -path '*__pycache__*' ! -name '*.pyc' -print0 | sort -z)

    [ "$failed" -eq 0 ] && return 0
    return 1
}

# ---- 备份 --------------------------------------------------------------------
# 只保留最近 N 份（默认 10），防止长期使用堆积。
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

# 校验一个备份目录是否可用（tar 完整 + 有清单）
# 用法: backup_is_valid <dir>
backup_is_valid() {
    local d="$1"
    [ -f "$d/home.tar.gz" ] || return 1
    [ -s "$d/paths.txt" ] || return 1
    # tar -tzf 只列不写：能完整读完才算有效
    tar -tzf "$d/home.tar.gz" >/dev/null 2>&1 || return 1
    return 0
}

# 用法: backup_paths ".config/niri" ".config/noctalia" ...
# 成功：NEW_BACKUP_DIR 指向备份目录，返回 0
# 失败：NEW_BACKUP_DIR 为空，返回 1（调用方必须中止覆盖）
backup_paths() {
    local rel existing=() stamp real u uniq=() acc=$'\n'
    NEW_BACKUP_DIR=""

    for rel in "$@"; do
        [ -n "$rel" ] || continue
        # 允许两种写法：相对 $HOME（常规）与绝对路径（XDG 目录可能在 HOME 外）
        case "$rel" in
            /*) local p="$rel" ;;
            *)  local p="$HOME/$rel" ;;
        esac
        { [ -e "$p" ] || [ -L "$p" ]; } || continue
        existing+=("$rel")

        # 符号链接：render_copy / deploy_dir 会**跟随链接写穿**到目标，
        # 而 tar 默认只存链接本身。不把目标内容也打进归档，
        # 回滚就只能还原一个链接，链接里的文件仍是覆盖后的新版本 ——
        # 备份看着“成功”、backup_is_valid 也过，实际一个字节内容都没存。
        [ -L "$p" ] || continue
        real="$(readlink -f "$p" 2>/dev/null || true)"
        case "$real" in
            '')        warn "~/$rel 是符号链接但无法解析，其内容不会进备份" ;;
            "$HOME"/*) existing+=("${real#"$HOME"/}") ;;
            *)         existing+=("$real") ;;
        esac
    done

    # 去重（链接与目标可能重叠，同名目录会重复打包）。
    # 注意不能用 existing=("${uniq[@]:-}")：数组为空时它会产生一个空字符串元素，
    # 让下面「没有需要备份的现有配置」判断失效，进而拿空路径去 tar 而中止安装。
    for u in "${existing[@]}"; do
        [ -n "$u" ] || continue
        case "$acc" in *$'\n'"$u"$'\n'*) continue ;; esac
        uniq+=("$u"); acc+="$u"$'\n'
    done
    existing=()
    [ "${#uniq[@]}" -gt 0 ] && existing=("${uniq[@]}")

    if [ "${#existing[@]}" -eq 0 ]; then
        note "没有需要备份的现有配置（全新安装）"
        return 0
    fi

    stamp="$(date +%Y%m%d-%H%M%S)"
    # 同秒并发时加随机后缀，避免两次安装共用同一个备份目录
    while [ -d "$BACKUP_ROOT/$stamp" ]; do
        stamp="$(date +%Y%m%d-%H%M%S)-$RANDOM"
    done
    NEW_BACKUP_DIR="$BACKUP_ROOT/$stamp"

    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf '   %s[dry-run]%s tar -P -czf %s -C $HOME %s\n' "$C_DIM" "$C_OFF" \
            "${NEW_BACKUP_DIR#"$HOME"/}/home.tar.gz" "${existing[*]}"
        return 0
    fi

    if ! mkdir -p "$NEW_BACKUP_DIR" "$STATE_DIR" 2>/dev/null; then
        warn "无法创建备份目录: $NEW_BACKUP_DIR"
        NEW_BACKUP_DIR=""
        return 1
    fi

    # 备份里是用户配置的完整副本：默认 077，别让同机其他用户读到。
    # -P 保留绝对路径（XDG 目录可能在 HOME 外）；相对路径仍相对 $HOME，
    # 回滚时同样用 -P -C "$HOME" 解包，两类都能落回原位。
    ( umask 077 && tar -P -czf "$NEW_BACKUP_DIR/home.tar.gz" -C "$HOME" "${existing[@]}" 2>/dev/null ) || {
        warn "备份打包失败"
        rm -rf "$NEW_BACKUP_DIR" 2>/dev/null
        NEW_BACKUP_DIR=""
        return 1
    }

    # 打包后立刻自检：拦截 tar 被中断留下的截断归档
    if ! tar -tzf "$NEW_BACKUP_DIR/home.tar.gz" >/dev/null 2>&1; then
        warn "备份归档校验失败（可能被中断），已丢弃"
        rm -rf "$NEW_BACKUP_DIR" 2>/dev/null
        NEW_BACKUP_DIR=""
        return 1
    fi

    # paths.txt 也要 600：它虽不含内容，但没必要和 home.tar.gz 的权限不一致
    ( umask 077 && printf '%s\n' "${existing[@]}" > "$NEW_BACKUP_DIR/paths.txt" ) || {
        warn "备份清单写入失败"
        rm -rf "$NEW_BACKUP_DIR" 2>/dev/null
        NEW_BACKUP_DIR=""
        return 1
    }

    # 清单写完后按回滚时的**同一套判据**自检。
    # 否则会留下 backup_is_valid 认不出的备份：用户以为有备份，
    # rollback.sh 列不出来，而安装已经覆盖了原文件。
    if ! backup_is_valid "$NEW_BACKUP_DIR"; then
        warn "备份自检未通过（归档或清单不可用），已丢弃"
        rm -rf "$NEW_BACKUP_DIR" 2>/dev/null
        NEW_BACKUP_DIR=""
        return 1
    fi

    printf '%s\n' "$NEW_BACKUP_DIR" > "$STATE_DIR/last-backup" 2>/dev/null || true
    ok "已备份 ${#existing[@]} 个路径 -> $NEW_BACKUP_DIR"
    prune_backups
    return 0
}
