#!/usr/bin/env bash
# ==============================================================================
# CachyOSset — 从零部署本机 niri + Noctalia 桌面（Nyxuri 基线 + 本机 profile）
#
#   ./install.sh --help          看全部选项
#   ./install.sh --dry-run       只打印将要执行的动作
#
# 设计原则：
#   * 幂等：重复执行不会重复破坏现场；覆盖前一定先备份。
#   * 不猜硬件：GPU/内核相关包都放在可选组，默认不擅自动显示驱动。
#   * 不静默失败：任一阶段失败只跳过该阶段并汇总，最后统一报告。
# ==============================================================================

set -uo pipefail

# HOME 是后面一切路径的基础。在 source lib.sh 之前先检查，
# 否则只会得到一句难懂的「HOME: 未绑定的变量」。
if [ -z "${HOME:-}" ]; then
    printf '\033[31m[✗]\033[0m 环境变量 HOME 未设置。\n' >&2
    printf '      请用正常登录的 shell 运行（sudo -E 或 env HOME=/home/你的用户名）。\n' >&2
    exit 1
fi
case "$HOME" in
    /*) ;;
    *)  printf '\033[31m[✗]\033[0m HOME 必须是绝对路径，当前为 %s\n' "$HOME" >&2; exit 1 ;;
esac

# 去掉尾部斜杠：HOME=/home/kk/ 会让渲染结果变成 /home/kk//.config/x，
# 日志里剥前缀也失效（显示全长路径）。根目录 / 例外，保留。
while [ "${#HOME}" -gt 1 ] && [ "${HOME%/}" != "$HOME" ]; do HOME="${HOME%/}"; done

export HOME

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$REPO_DIR/scripts/lib.sh"

PROFILE="desktop"
WITH_NYXURI=1
NYXURI_OVERRIDE=""     # 命令行显式指定的 --no-nyxuri，优先级高于档位默认值
WITH_FCITX5=0
WITH_WALLPAPERS=0
WITH_DEV=0
WITH_DISPLAY=0
WITH_DB=0
WITH_GPU_NVIDIA=0
WITH_POWER_TUNE=0
SKIP_PACKAGES=0
DRY_RUN=0
ASSUME_YES=0
# 备份失败时是否仍允许覆盖。默认 0（宁可不装，也不能把用户配置弄丢）
ALLOW_NO_BACKUP=0
FAILED_PHASES=()

# 备份目标：nyxuri 插件写的目录 ∪ 本机 profile 覆盖的目录。
# 名单必须覆盖「任何会被后面阶段写入的路径」——备份漏了谁，回滚就救不回谁。
# 逐条对照 upstream/plugins/*/manifest.toml 核过：
#   niri→.config/niri          noctalia→.config/noctalia
#   kitty→.config/kitty        fish→.config/fish
#   starship→.config/starship.toml
#   fastfetch→.config/fastfetch  theme→.config/nyxuri
#   xdg-desktop-portal→.config/xdg-desktop-portal
#   fcitx5-rime→.config/fcitx5-rime（注意：**不是** .config/fcitx5）
#   wallpapers→xdg:PICTURES/Wallpapers（见 wallpaper_target）
BACKUP_TARGETS=(
    .config/niri .config/noctalia .config/kitty .config/fish
    .config/starship.toml .config/fastfetch .config/nyxuri
    .config/xdg-desktop-portal
    .config/systemd/user .local/bin
)
# 只在装了对应可选组件时才纳入，避免无谓地放大备份：
#   输入法：fcitx5-rime 是 nyxuri 插件写的；.config/fcitx5 是本机设置；
#           .local/share/fcitx5/themes 是 Noctalia 主题模板的输出目录
#           （noctalia-config.toml 里 nyxmellow 的 output_path）
BACKUP_TARGETS_FCITX5=(.config/fcitx5 .config/fcitx5-rime .local/share/fcitx5/themes)
BACKUP_OK=0            # 1 = 备份已完成（或用户显式放弃备份）

# nyxuri 的 wallpapers 插件写 `xdg:PICTURES/Wallpapers`，即 ~/图片/Wallpapers（中文 locale）
# 或 ~/Pictures/Wallpapers。这个路径不在 ~/.config 下，不显式加就会被覆盖而没备份。
wallpaper_target() {
    local d
    d="$(xdg-user-dir PICTURES 2>/dev/null || true)"
    # xdg-user-dir 在**没有 ~/.config/user-dirs.dirs 时返回 $HOME 本身**（实测），
    # 直接取用会让目标变成 "/Wallpapers"。按 nyxuri 上游同样的逻辑回退。
    if [ -z "$d" ] || [ "$d" = "$HOME" ] || [ "$d" = "$HOME/" ]; then
        d="$HOME/Pictures"
    fi
    # 位于 HOME 下就用相对路径（backup_paths 以 -C $HOME 打包）；否则给绝对路径
    case "$d" in
        "$HOME"/*) printf '%s/Wallpapers\n' "${d#"$HOME"/}" ;;
        *)         printf '%s\n' "$d/Wallpapers" ;;
    esac
}

usage() {
    cat <<'EOF'
CachyOSset — CachyOS / Arch 上从零部署 niri + Noctalia 桌面

用法: ./install.sh [选项]

配置档:
  --profile base      只装系统包 + 本机配置覆盖（不含 Nyxuri 插件生态）
  --profile desktop   默认。base + Nyxuri 部署（fish/kitty/starship/主题/CLI）
  --profile full      desktop + fcitx5 + 壁纸 + 开发工具

可选组件（可与 --profile 组合，覆盖档位默认值）:
  --with-fcitx5        输入法栈（fcitx5 + rime + 中文附加组件）
  --with-wallpapers    壁纸插件（含视频壁纸 mpvpaper）
  --with-dev           开发工具（neovim/nodejs/docker/ripgrep/fd ...）
  --with-display       外接显示器亮度（ddcutil）+ brightnessctl 兜底
  --with-db            本地数据库（mysql + 客户端）
  --with-gpu-nvidia    NVIDIA 驱动栈（仅独显机器；先看 docs/optional.md）
  --with-power-tune    CPU 省电限频服务（systemd system 级，需要 sudo）
  --no-nyxuri          即使 desktop/full 也不跑 nyxuri 部署

其它:
  --skip-packages      不装包（已装好依赖、只想重放配置时）
  --dry-run            只打印，不改动系统
  --yes                不问确认直接跑（非交互环境自动跳过确认）
  --allow-no-backup    备份失败也继续覆盖（默认中止；磁盘满时慎用）
  -h, --help           显示本帮助

示例:
  ./install.sh                          # 全新机器：默认 desktop
  ./install.sh --profile full --yes     # 一次装齐
  ./install.sh --skip-packages          # 只重放配置
  ./install.sh --with-power-tune        # 追加 CPU 限频服务
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --profile)
            [ "$#" -ge 2 ] || die "--profile 需要一个值（base / desktop / full）"
            case "${2:-}" in
                ''|-*) die "--profile 需要一个值（base / desktop / full），拿到的是 '${2:-}'" ;;
            esac
            PROFILE="$2"; shift 2
            ;;
        --profile=*)
            PROFILE="${1#--profile=}"
            [ -n "$PROFILE" ] || die "--profile= 后面需要值（base / desktop / full）"
            shift
            ;;
        --with-fcitx5)     WITH_FCITX5=1; shift ;;
        --with-wallpapers) WITH_WALLPAPERS=1; shift ;;
        --with-dev)        WITH_DEV=1; shift ;;
        --with-display)    WITH_DISPLAY=1; shift ;;
        --with-db)         WITH_DB=1; shift ;;
        --with-gpu-nvidia) WITH_GPU_NVIDIA=1; shift ;;
        --with-power-tune) WITH_POWER_TUNE=1; shift ;;
        --no-nyxuri)       NYXURI_OVERRIDE=0; shift ;;
        --skip-packages)   SKIP_PACKAGES=1; shift ;;
        --dry-run)         DRY_RUN=1; shift ;;
        --yes|-y)          ASSUME_YES=1; shift ;;
        --allow-no-backup) ALLOW_NO_BACKUP=1; shift ;;
        -h|--help)         usage; exit 0 ;;
        *)                 usage; die "未知参数: $1" ;;
    esac
done

export DRY_RUN

case "$PROFILE" in
    base)    WITH_NYXURI=0 ;;
    desktop) WITH_NYXURI=1 ;;
    full)    WITH_NYXURI=1; WITH_FCITX5=1; WITH_WALLPAPERS=1; WITH_DEV=1 ;;
    *)       die "未知档位: $PROFILE（可选 base / desktop / full）" ;;
esac
# 命令行显式 --no-nyxuri 覆盖档位默认值
if [ -n "$NYXURI_OVERRIDE" ]; then WITH_NYXURI="$NYXURI_OVERRIDE"; fi

# ------------------------------------------------------------------------------
# 预检
# ------------------------------------------------------------------------------
preflight() {
    log "预检"
    [ "$(id -u)" -eq 0 ] && die "请勿以 root 运行。脚本会在需要时自己调用 sudo。"

    # HOME 必须存在、绝对路径、可写。否则后续写入会静默失败或写错地方。
    [ -n "${HOME:-}" ] || die "HOME 未设置。请用普通登录用户运行（不要用 env -u HOME）。"
    case "$HOME" in
        /*) ;;
        *) die "HOME 必须是绝对路径，当前为 '$HOME'" ;;
    esac
    [ -d "$HOME" ] || die "HOME 不存在: $HOME"
    [ -w "$HOME" ] || die "HOME 不可写: $HOME"

    have pacman || die "找不到 pacman：本脚本只适用于 CachyOS / Arch 系。"
    [ -d "$REPO_DIR/upstream/nyxuri" ] || die "仓库不完整：缺少 upstream/nyxuri。请重新克隆本仓库。"
    # 包清单缺失会让阶段 1 完全静默地什么都不装，必须在预检拦住
    [ -d "$REPO_DIR/packages" ] || die "仓库不完整：缺少 packages/ 目录（阶段 1 将无包可装）。"
    [ -f "$REPO_DIR/packages/base.txt" ] || die "仓库不完整：缺少 packages/base.txt。"

    if [ -r /etc/os-release ] && grep -qi '^ID=cachyos' /etc/os-release; then
        ok "系统: CachyOS"
    else
        warn "不是 CachyOS（按 Arch 系继续）。部分包名可能不同。"
    fi

    if have python3; then
        local v
        v="$(python3 -I -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
        ok "Python $v"
        case "$v" in
            3.1[1-9]|3.[2-9][0-9]|[4-9].*) ;;
            *) warn "Nyxuri 需要 Python 3.11+，当前 $v（base 档位不受影响）" ;;
        esac
    else
        warn "没有 python3（Nyxuri 部署与 nyxuri CLI 需要它）"
    fi

    if [ "$DRY_RUN" = "1" ]; then
        warn "DRY-RUN：只打印，不修改系统"
    fi
    printf '\n'
}

confirm() {
    [ "$ASSUME_YES" = "1" ] && return 0
    [ ! -t 0 ] && return 0
    local ans
    read -r -p "$1 [Y/n] " ans || true
    case "${ans:-y}" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

# 真正动手前确认一次计划。dry-run 与 --yes 不打断，非交互（管道/CI）自动放行。
# 这是 --yes / ASSUME_YES 的唯一生效点，没有它 --yes 就是个空开关。
confirm_plan() {
    [ "$DRY_RUN" = "1" ] && return 0
    [ "$ASSUME_YES" = "1" ] && return 0
    [ -t 0 ] || return 0

    printf '\n将要执行:\n'
    note "档位: $PROFILE$( [ "$WITH_NYXURI" = "1" ] && printf '（含 Nyxuri 部署）' || printf '（不含 Nyxuri）' )"
    local comps=()
    [ "$WITH_FCITX5" = "1" ] && comps+=("输入法")
    [ "$WITH_WALLPAPERS" = "1" ] && comps+=("壁纸")
    [ "$WITH_DEV" = "1" ] && comps+=("开发工具")
    [ "$WITH_DISPLAY" = "1" ] && comps+=("外接屏亮度")
    [ "$WITH_DB" = "1" ] && comps+=("数据库")
    [ "$WITH_GPU_NVIDIA" = "1" ] && comps+=("NVIDIA 驱动")
    [ "$WITH_POWER_TUNE" = "1" ] && comps+=("CPU 限频服务")
    [ "${#comps[@]}" -gt 0 ] && note "可选组件: ${comps[*]}"
    [ "$SKIP_PACKAGES" = "1" ] && note "不装包（--skip-packages）"
    note "会覆盖: ${BACKUP_TARGETS[*]}"
    [ "$WITH_FCITX5" = "1" ] && note "  + 输入法: ${BACKUP_TARGETS_FCITX5[*]}"
    [ "$WITH_WALLPAPERS" = "1" ] && note "  + 壁纸: $(wallpaper_target)"
    note "覆盖前会先备份到 ${BACKUP_ROOT}（备份失败则中止）"
    printf '\n'
    if ! confirm "确认继续？"; then
        warn "已取消，未做任何修改"
        exit 1
    fi
}

phase_fail() { FAILED_PHASES+=("$1"); warn "阶段失败: $1"; }

# ------------------------------------------------------------------------------
# 3. 备份（必须早于任何写盘阶段）
#
# 关键时序：nyxuri 阶段自己就会写 ~/.config/{niri,kitty,fish,starship.toml,...}。
# 若备份放在 nyxuri 之后，归档里存的就是「已被覆盖后的内容」——用户原件从此
# 不可恢复，回滚等于没回滚。所以备份必须独立成一个**先于** nyxuri 的阶段。
# ------------------------------------------------------------------------------
phase_backup() {
    log "阶段 3/8：备份现有配置"

    # 只把「本次真的会写」的路径算进来
    local targets=("${BACKUP_TARGETS[@]}")
    if [ "$WITH_FCITX5" = "1" ]; then
        targets+=("${BACKUP_TARGETS_FCITX5[@]}")
    fi
    if [ "$WITH_WALLPAPERS" = "1" ]; then
        targets+=("$(wallpaper_target)")
    fi

    if backup_paths "${targets[@]}"; then
        BACKUP_OK=1
        return 0
    fi

    # 备份失败就不许往下写。这是“覆盖前一定先备份”承诺的唯一执行点。
    if [ "$ALLOW_NO_BACKUP" = "1" ]; then
        warn "备份失败，但因 --allow-no-backup 继续覆盖（回滚将不可用）"
        BACKUP_OK=1
        return 0
    fi
    warn "备份失败，已中止：后面的 nyxuri 与配置覆盖都不执行（你的文件未被修改）"
    warn "如确定不要备份：重跑并加 --allow-no-backup"
    phase_fail "备份失败（已中止，未修改配置）"
    return 1
}

# ------------------------------------------------------------------------------
# 1. 系统包
# ------------------------------------------------------------------------------
pkg_list() {   # 读取 packages/<name>.txt，忽略注释与空行
    local f="$REPO_DIR/packages/$1"
    [ -f "$f" ] || return 0
    # tr -d '\r' 必须在切词前：文件存成 CRLF（Windows 编辑器/网页复制）时，
    # 包名会带 \r，pacman -S 'niri\r' 找不到包，整个清单静默全量失败。
    # 再用 grep 只留合法包名字符，防掉行尾空格、不可见字符。
    tr -d '\r' < "$f" \
        | grep -vE '^[[:space:]]*(#|$)' \
        | tr -s '[:space:]' '\n' \
        | grep -vE '^$' \
        | grep -oE '^[A-Za-z0-9@._+:-]+$' \
        | sort -u
}

install_repo_pkgs() {
    local names=() miss=() p
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        names+=("$p")
        pacman -Qq "$p" >/dev/null 2>&1 || miss+=("$p")
    done < <(pkg_list "$1")
    [ "${#names[@]}" -eq 0 ] && return 0
    if [ "${#miss[@]}" -eq 0 ]; then
        ok "$1: 全部已安装（${#names[@]} 个）"
        return 0
    fi
    log "$1: 安装 ${#miss[@]} 个包"
    note "${miss[*]}"
    if [ "$DRY_RUN" = "1" ]; then
        run sudo pacman -S --needed --noconfirm "${miss[@]}"
        return 0
    fi
    sudo pacman -S --needed --noconfirm "${miss[@]}" || { phase_fail "pacman $1"; return 1; }
}

aur_helper() {
    for h in paru yay shelly; do have "$h" && { printf '%s' "$h"; return 0; }; done
    return 1
}

# 没有 AUR 助手时尝试装 paru。CachyOS 官方仓库自带；纯 Arch 没有，只能提示。
ensure_aur_helper() {
    aur_helper >/dev/null && return 0
    if pacman -Si paru >/dev/null 2>&1; then
        log "安装 AUR 助手 paru（来自当前仓库）"
        if [ "${DRY_RUN:-0}" = "1" ]; then
            printf '   %s[dry-run]%s sudo pacman -S --needed --noconfirm paru\n' "$C_DIM" "$C_OFF"
            return 0
        fi
        sudo pacman -S --needed --noconfirm paru >/dev/null 2>&1 || true
    fi
    aur_helper >/dev/null
}

install_aur_pkgs() {
    local helper names=() miss=() p
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        names+=("$p")
        pacman -Qq "$p" >/dev/null 2>&1 || miss+=("$p")
    done < <(pkg_list "$1")
    # 清单为空/不存在：没东西要装，也不该因为找不到 AUR 助手而报警
    [ "${#names[@]}" -eq 0 ] && return 0
    [ "${#miss[@]}" -eq 0 ] && { ok "$1: 全部已安装（${#names[@]} 个）"; return 0; }
    if ! ensure_aur_helper; then
        warn "未找到 AUR 助手（paru/yay/shelly），纯 Arch 需先手装 paru 或 yay"
        phase_fail "AUR 助手缺失（$1 未装: ${miss[*]}）"
        return 1
    fi
    helper="$(aur_helper)"
    if [ -z "$helper" ]; then
        # dry-run 下 ensure_aur_helper 只是「假装装好」，aur_helper 仍为空。
        # 直接打印会得到命令名为空的畸形输出，这里明确说明。
        if [ "$DRY_RUN" = "1" ]; then
            note "[dry-run] $1: 将会用 AUR 助手安装 ${miss[*]}（助手尚未安装，实际会先装 paru）"
            return 0
        fi
        warn "$1: AUR 助手不可用（${miss[*]} 未装）"
        phase_fail "AUR 助手不可用（$1）"
        return 1
    fi
    log "$1: 用 $helper 安装 ${miss[*]}"
    # 装包失败不能只 warn：否则「所有阶段通过」与实际情况不符（文件头写的「不静默失败」）
    run "$helper" -S --needed --noconfirm "${miss[@]}" || {
        warn "$1 部分包安装失败（可稍后手装）"
        phase_fail "AUR $1（${miss[*]}）"
        return 1
    }
    return 0
}

phase_packages() {
    if [ "$SKIP_PACKAGES" = "1" ]; then
        ok "跳过装包（--skip-packages）"
        return 0
    fi
    log "阶段 1/8：系统包"

    install_repo_pkgs base.txt

    [ "$WITH_NYXURI" = "1" ] && install_repo_pkgs nyxuri-deps.txt
    [ "$WITH_FCITX5" = "1" ] && { install_repo_pkgs optional-fcitx5.txt; install_aur_pkgs optional-fcitx5-aur.txt; }
    [ "$WITH_WALLPAPERS" = "1" ] && install_repo_pkgs optional-wallpapers.txt
    [ "$WITH_DEV" = "1" ] && install_repo_pkgs optional-dev.txt
    [ "$WITH_DISPLAY" = "1" ] && install_repo_pkgs optional-display.txt
    [ "$WITH_DB" = "1" ] && install_repo_pkgs optional-db.txt
    [ "$WITH_GPU_NVIDIA" = "1" ] && install_repo_pkgs optional-gpu-nvidia.txt

    phase_system_services
}

# 基础系统服务：独立成阶段，不再挂在 phase_packages 里。
# 原因：--skip-packages 会在 phase_packages 开头 return，而「装包」与
# 「启用已装服务」是两件事 —— 用户重放配置时仍然需要 NetworkManager/bluetooth 是启用的。
#
# 判断依据是「unit 文件是否存在」，**不要**拿服务名去掉 .service 去 pacman -Qq 查包：
# 包名 ≠ 服务名，而且 pacman -Qq 区分大小写。实测两种漏法：
#   bluetooth.service      由 bluez 提供，没有叫 bluetooth 的包
#   NetworkManager.service 的包名是小写 networkmanager，写 NetworkManager 查不到
# 这两条都会让「已安装但未 enable」的服务被静默跳过，装完重启没网/没蓝牙。
phase_system_services() {
    log "阶段 2/8：基础系统服务"
    if ! have systemctl; then
        warn "没有 systemctl，跳过"
        return 0
    fi
    local svc unit owner any=0
    for svc in power-profiles-daemon.service NetworkManager.service bluetooth.service; do
        unit="/usr/lib/systemd/system/$svc"
        [ -e "$unit" ] || continue                 # 没装这个包，unit 根本不存在
        any=1
        systemctl is-enabled "$svc" >/dev/null 2>&1 && continue
        owner="$(pacman -Qqo "$unit" 2>/dev/null | head -1)"
        note "启用系统服务: $svc${owner:+（包 $owner）}"
        if [ "$DRY_RUN" = "1" ]; then
            printf '   %s[dry-run]%s sudo systemctl enable --now %s\n' "$C_DIM" "$C_OFF" "$svc"
        else
            sudo systemctl enable --now "$svc" >/dev/null 2>&1 \
                || warn "启用 $svc 失败（不影响桌面）"
        fi
    done
    [ "$any" = "1" ] || note "没有需要启用的基础服务（相关包未安装）"
}

# ------------------------------------------------------------------------------
# 4. Nyxuri 源码部署（提供 fish/kitty/starship/主题/nyxuri CLI）
# ------------------------------------------------------------------------------
phase_nyxuri() {
    if [ "$WITH_NYXURI" != "1" ]; then
        ok "跳过 Nyxuri 部署（档位/参数要求）"
        return 0
    fi
    log "阶段 4/8：Nyxuri 配置部署"
    local launcher="$REPO_DIR/upstream/nyxuri/launcher.sh"
    [ -f "$launcher" ] || { phase_fail "nyxuri launcher 缺失"; return 1; }

    run chmod +x "$launcher"
    run mkdir -p "$HOME/.local/bin"
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf '   %s[dry-run]%s ln -sfn %s %s/.local/bin/nyxuri\n' "$C_DIM" "$C_OFF" "$launcher" "$HOME"
    else
        ln -sfn "$launcher" "$HOME/.local/bin/nyxuri"
        ok "nyxuri CLI -> ~/.local/bin/nyxuri"
    fi

    # 只启用与本机桌面相关的插件。greeter / wallpapers 默认不碰：
    #   greeter 会改 /etc/greetd（需要 root、会换掉登录管理器）
    #   wallpapers 会下载壁纸包（体积大，属用户内容）
    local plugins=(niri noctalia theme kitty fish starship fastfetch xdg-desktop-portal)
    [ "$WITH_FCITX5" = "1" ] && plugins+=(fcitx5-rime)
    [ "$WITH_WALLPAPERS" = "1" ] && plugins+=(wallpapers)

    # --skip-packages 必须真的挡住装包。
    # nyxuri on 会读 manifest 里的 packages 自行装缺失的包（upstream/nyxuri/deploy/engine.py:613-622），
    # 而且包缺失时它会直接跳过整个插件部署，所以「不装包但重放配置」在缺包时不可能成立。
    # 关 stdin 也拦不住：prompt_confirm 在 stdin 不可读时返回默认值 "y"（ui/tui.py:536-537）。
    # 因此只能明确不跑 nyxuri on。
    if [ "$SKIP_PACKAGES" = "1" ]; then
        warn "跳过 nyxuri on（它会自行安装缺失的包，与 --skip-packages 矛盾）"
        note "已保留 nyxuri CLI 链接；要重放插件配置请先装齐依赖，或不加 --skip-packages"
        return 0
    fi

    local p failed=0
    for p in "${plugins[@]}"; do
        if [ "$DRY_RUN" = "1" ]; then
            printf '   %s[dry-run]%s NYXURI_AUTO_YES=1 nyxuri on %s\n' "$C_DIM" "$C_OFF" "$p"
            continue
        fi
        if NYXURI_AUTO_YES=1 "$HOME/.local/bin/nyxuri" on "$p" </dev/null >/dev/null 2>&1; then
            ok "nyxuri on $p"
        else
            warn "nyxuri on $p 失败（继续）"
            failed=$((failed + 1))
        fi
    done
    [ "$failed" -gt 0 ] && phase_fail "nyxuri on（$failed 个插件）"
    return 0
}

# ------------------------------------------------------------------------------
# niri 配置预校验（落盘前）
#
# 把 profile/config/niri 渲染到临时目录，用 niri validate 检查。
# 这样坏配置不会进 ~/.config/niri。目标机没装 niri 时降级为跳过（不阻断）。
# ------------------------------------------------------------------------------
precheck_niri_config() {
    local src="$REPO_DIR/profile/config/niri"
    [ -d "$src" ] || return 0
    if [ "$DRY_RUN" = "1" ]; then
        note "[dry-run] 跳过 niri validate（dry-run 不写临时目录）"
        return 0
    fi
    if ! have niri; then
        warn "未安装 niri，跳过配置预校验（落盘后请自行 niri validate -c ~/.config/niri/config.kdl）"
        return 0
    fi
    local tmp
    tmp="$(mktemp -d)" || { warn "无法创建临时目录，跳过预校验"; return 0; }
    _TMP_FILES+=("$tmp")
    if ! deploy_dir "$src" "$tmp/niri" >/dev/null 2>&1; then
        warn "无法把 niri 配置渲染到临时目录，跳过预校验"
        return 0
    fi
    # effects.kdl 是运行时符号链接（→ effects_normal.kdl / effects_eyecare.kdl），
    # 渲染时会跟着链接走；临时目录里没有它指向的文件，补一份保证 validate 有东西可读。
    if [ ! -e "$tmp/niri/effects.kdl" ] && [ -e "$tmp/niri/effects_normal.kdl" ]; then
        ln -s effects_normal.kdl "$tmp/niri/effects.kdl" 2>/dev/null || true
    fi
    local out
    if out="$(niri validate -c "$tmp/niri/config.kdl" 2>&1)"; then
        ok "niri 配置预校验通过"
        return 0
    fi
    warn "niri 配置预校验失败（坏配置不会写入 ~/.config/niri）："
    printf '%s\n' "$out" | sed 's/^/   /'
    note "临时渲染目录保留以便排查: $tmp/niri"
    return 1
}

# ------------------------------------------------------------------------------
# 5. 本机 profile 覆盖（这台机器的 niri / Noctalia / 脚本 / 服务）
# ------------------------------------------------------------------------------
phase_profile() {
    log "阶段 5/8：本机配置覆盖"

    # 备份已在阶段 2 做过（且早于 nyxuri）。这里只做兜底断言，绝不重复备份：
    # 此刻 ~/.config 已被 nyxuri 改过，再备份一次会把用户原件彻底顶掉。
    if [ "$BACKUP_OK" != "1" ]; then
        warn "备份未完成，拒绝覆盖配置"
        phase_fail "配置覆盖（等待备份）"
        return 1
    fi

    # 落盘前先校验 niri 配置：否则坏配置先写进 ~/.config/niri，阶段 8 才报错，
    # 用户下次登录 niri 直接读到坏文件（虽有备份可救，但要用户自己想到回滚）。
    # 降级：目标机没装 niri（纯配置迁移场景）时跳过校验并提示，不阻断部署。
    if ! precheck_niri_config; then
        phase_fail "niri 配置预校验未通过（未写入 ~/.config/niri）"
        return 1
    fi

    local src name failed=0
    for src in "$REPO_DIR/profile/config"/*; do
        name="$(basename "$src")"
        if [ -d "$src" ]; then
            deploy_dir "$src" "$HOME/.config/$name" || failed=$((failed + 1))
        else
            render_copy "$src" "$HOME/.config/$name" || failed=$((failed + 1))
        fi
    done

    # 用户级脚本（systemd/user 已由上面 profile/config/* 的循环覆盖）
    deploy_dir "$REPO_DIR/profile/local/bin" "$HOME/.local/bin" || failed=$((failed + 1))

    if [ "$DRY_RUN" != "1" ]; then
        find "$HOME/.config/niri/scripts" -type f \( -name '*.sh' -o -name '*.py' \) \
            -exec chmod +x {} + 2>/dev/null || true
        find "$HOME/.config/noctalia" -maxdepth 1 -type f -name '*.sh' \
            -exec chmod +x {} + 2>/dev/null || true
        chmod +x "$HOME/.config/noctalia/tools/"*.py 2>/dev/null || true
        chmod +x "$HOME/.local/bin/niri-power-mode.sh" 2>/dev/null || true
    fi

    # 交叉校验：局部 failed 只统计 deploy_dir/render_copy 的返回码，
    # DEPLOY_ERRORS 覆盖底层所有写盘失败（含 chmod/tar 之类）。
    # 两者取大，避免「某条失败路径没被计数」导致假成功。
    if [ "${DEPLOY_ERRORS:-0}" -gt "$failed" ]; then
        failed="$DEPLOY_ERRORS"
    fi
    if [ "$failed" -gt 0 ]; then
        phase_fail "配置覆盖：$failed 处写入失败（见上面 [!] 行）"
        return 1
    fi
    [ "$DRY_RUN" = "1" ] || ok "配置已落盘（/home/user 已渲染为 $HOME）"
    return 0
}

# ------------------------------------------------------------------------------
# 6. 用户级服务（动态刷新率与电源档位联动）
# ------------------------------------------------------------------------------
phase_services() {
    log "阶段 6/8：用户级服务"
    if ! have systemctl; then
        warn "没有 systemctl，跳过"
        return 0
    fi
    run systemctl --user daemon-reload || true
    if [ "$DRY_RUN" = "1" ]; then
        printf '   %s[dry-run]%s systemctl --user enable --now niri-power-mode.service\n' "$C_DIM" "$C_OFF"
        return 0
    fi
    if systemctl --user enable --now niri-power-mode.service >/dev/null 2>&1; then
        ok "niri-power-mode.service 已启用（power-saver → 60Hz，其余档位 → monitor.kdl 原生模式）"
    else
        warn "niri-power-mode.service 启用失败，登录桌面后可手动: systemctl --user enable --now niri-power-mode.service"
        phase_fail "niri-power-mode.service"
    fi
}

# ------------------------------------------------------------------------------
# 7. 可选：CPU 省电限频（system 级，需要 sudo）
# ------------------------------------------------------------------------------
phase_power_tune() {
    if [ "$WITH_POWER_TUNE" != "1" ]; then
        return 0
    fi
    log "阶段 7/8：CPU 省电限频服务（可选）"
    if [ ! -d /sys/devices/system/cpu/intel_pstate ]; then
        warn "本机没有 intel_pstate（非 Intel 或已改驱动），跳过 CPU 限频服务"
        return 0
    fi
    run sudo install -Dm755 "$REPO_DIR/profile/optional/local/bin/ppd-power-saver-tune.sh" \
        /usr/local/bin/ppd-power-saver-tune.sh
    run sudo install -Dm644 "$REPO_DIR/profile/optional/systemd/system/ppd-power-saver-tune.service" \
        /etc/systemd/system/ppd-power-saver-tune.service
    run sudo systemctl daemon-reload
    if [ "$DRY_RUN" = "1" ]; then
        printf '   %s[dry-run]%s systemctl enable --now ppd-power-saver-tune.service\n' "$C_DIM" "$C_OFF"
        return 0
    fi
    if sudo systemctl enable --now ppd-power-saver-tune.service >/dev/null 2>&1; then
        ok "ppd-power-saver-tune.service 已启用（power-saver → no_turbo=1 + max_perf_pct=60）"
    else
        warn "服务启用失败；查看: journalctl -t ppd-power-saver-tune -n 50"
        phase_fail "ppd-power-saver-tune.service"
    fi
}

# ------------------------------------------------------------------------------
# 8. 校验
# ------------------------------------------------------------------------------
phase_verify() {
    log "阶段 8/8：校验"
    if [ "$DRY_RUN" = "1" ]; then
        note "dry-run 跳过校验"
        return 0
    fi
    # verify 的硬失败才能计入阶段失败；纯告警不该把部署判为失败。
    export CACHYOSSET_EXPECT_NYXURI="$WITH_NYXURI"
    if ! bash "$REPO_DIR/scripts/verify.sh"; then
        phase_fail "校验（见上面 [✗] 行）"
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------------------
# 汇总
# ------------------------------------------------------------------------------
summary() {
    printf '\n'
    log "完成"
    if [ "${#FAILED_PHASES[@]}" -gt 0 ]; then
        warn "以下阶段有问题，请按提示处理："
        local x; for x in "${FAILED_PHASES[@]}"; do printf '   - %s\n' "$x"; done
    else
        ok "所有阶段通过"
    fi
    if [ -n "${NEW_BACKUP_DIR:-}" ] && [ -d "${NEW_BACKUP_DIR:-/nonexistent}" ]; then
        note "备份位置: $NEW_BACKUP_DIR"
        note "回滚: $REPO_DIR/scripts/rollback.sh"
    fi
    cat <<EOF

下一步:
  1. 注销并重新登录 niri 会话（或重启），让 niri / 输入法 / 服务全部生效。
  2. 首次进桌面先确认屏幕模式：
       niri msg outputs | grep -E 'Output|Current mode'
       60Hz 省电 / 180Hz 顺滑，手动切：
       # 先看有哪些模式，再把 <模式> 换成你要的（如 2560x1600@60.001）
       niri msg outputs | grep -E 'Output|Current mode|Available modes'
       niri msg output "<连接器名>" mode <模式>
  3. 系统体检: nyxuri doctor
  4. 详细说明: README.md · docs/hardware.md · docs/optional.md · docs/troubleshooting.md
EOF
}

# ------------------------------------------------------------------------------
main() {
    printf '%s\n' "=============================================="
    printf ' CachyOSset 部署 (%s)\n' "$PROFILE"
    printf '%s\n\n' "=============================================="
    preflight
    confirm_plan
    phase_packages
    phase_system_services

    # 备份先于一切写盘。备份失败就一个字节都不许写 —— 包括 nyxuri 阶段。
    # 否则用户原件会被 nyxuri 覆盖，而备份里存的是覆盖后的内容，回滚救不回来。
    if phase_backup; then
        phase_nyxuri
        phase_profile
        phase_services
        phase_power_tune
    else
        warn "跳过 Nyxuri / 配置 / 服务阶段（没有可用备份）"
    fi
    phase_verify
    summary

    # 有任何一个阶段失败就不能报成功。调用方（脚本 / CI）靠退出码判断。
    if [ "${#FAILED_PHASES[@]}" -gt 0 ]; then
        return 1
    fi
    return 0
}

main
exit $?
