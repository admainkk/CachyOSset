# 可选配置

默认档位（`desktop`）只保证「能进桌面、刷新率跟着电源档位走」。
下面每一项都要显式加参数才会装。

---

## 1. 输入法：fcitx5 + Rime 雾凇

```bash
./install.sh --with-fcitx5
```

装什么：`fcitx5` `fcitx5-gtk` `fcitx5-qt` `fcitx5-configtool` `fcitx5-chinese-addons`
`fcitx5-rime` + AUR 的 `rime-ice-git`（雾凇拼音方案），并由 Nyxuri 的
`fcitx5-rime` 插件部署动态配色皮肤（NyxMellow）。

**为什么默认不装**：不输中文的人白装一堆东西，且 fcitx5 常驻占内存。

部署后要确认的：

| 检查 | 命令 |
| --- | --- |
| 环境变量已导出 | `niri` 的 `config.kdl` 里已有 `GTK_IM_MODULE` / `QT_IM_MODULE` / `XMODIFIERS=fcitx` |
| 开机自启 | `config.kdl` 里有 `spawn-at-startup "sh" "-c" "command -v fcitx5 ... && exec fcitx5 -d"` |
| 首个 `Ctrl+Space` 能唤出 | `__custom__.kdl` 里已把 `Ctrl+Space` 转给 `fcitx5-remote -t`（Wayland 下 fcitx5 未激活时自己抓不到） |

调方案：`fcitx5-configtool` → Rime → 选「雾凇拼音」。

---

## 2. 壁纸（含视频壁纸）

```bash
./install.sh --with-wallpapers
```

装什么：`mpvpaper`（动态壁纸）+ `ffmpeg`，并启用 Nyxuri 的 `wallpapers` 插件
（静态壁纸 fallback 装到 `~/图片/Wallpapers`，本机 XDG 目录是中文名）。

已内置的配套：

- `Mod+W` 打开壁纸选择器（静态/动态统一检索 + 实时预览）
- `Mod+Ctrl+W` 随机换一张
- `~/.config/noctalia/wallpaper-hook.sh`：换到视频壁纸时自动抽帧当缩略图，供 Noctalia 取色
- `~/.config/noctalia/mpvpaper-sync.sh`：把 mpvpaper 的播放列表和 Noctalia 壁纸同步

**注意**：视频壁纸会持续吃 GPU 解码。这台机器内屏在独显上，180Hz + 视频壁纸
是耗电大头，电池模式下建议用静态壁纸。

---

## 3. 开发工具

```bash
./install.sh --with-dev
```

`neovim` `nodejs` `npm` `ripgrep` `fd` `bat` `clang` `cmake` `gdb` `docker` `docker-compose`。

只装通用工具，不含任何语言全家桶（Python 在 `base.txt` 里，因为 Nyxuri 需要 3.11+）。

装完 Docker 要自己加组：

```bash
sudo usermod -aG docker "$USER"   # 重新登录生效
```

---

## 4. 本地 MySQL

```bash
./install.sh --with-db
```

装 `mysql` + `mysql-clients`（archlinuxcn 源）。

⚠️ **CachyOS 上 mysql 9.x 有已知打包缺陷**：`/usr/lib/tmpfiles.d/mysql.conf` 漏建
`/var/lib/mysql-files`，导致 `mysqld_pre_systemd` 的 `mktemp` 失败、初始化必挂。

装完先补目录再启动：

```bash
sudo mkdir -p /var/lib/mysql-files
sudo chown mysql:mysql /var/lib/mysql-files
sudo systemctl enable --now mysqld
```

防复发（tmpfiles 自动重建）：

```bash
echo 'd /var/lib/mysql-files 0750 mysql mysql -' | sudo tee /etc/tmpfiles.d/mysql-files.conf
```

服务名是 **`mysqld`**（不是 `mysql` / `mariadb`）。socket 在 `/run/mysqld/mysqld.sock`。

细节见 `docs/troubleshooting.md` 的 MySQL 段。

---

## 5. NVIDIA 驱动栈（高风险）

```bash
./install.sh --with-gpu-nvidia
```

**先判断你到底需不需要。** 只有「显示器接在 NVIDIA 上」的机器才需要完整的
NVIDIA 栈；纯核显机器装了只会增加故障面。

```bash
ls /sys/class/drm/ | grep -E '^card[0-9]-'
readlink -f /sys/class/drm/card*-eDP-*/device     # 指向 0000:02:00.0 说明内屏在独显上
```

装什么：`nvidia-utils` `lib32-nvidia-utils` `opencl-nvidia` `lib32-opencl-nvidia`
`libva-nvidia-driver` `nvidia-settings` `nvidia-prime`。

### 三条硬约束

1. **内核模块必须和内核版本严格对应。** CachyOS 用预编译的
   `linux-cachyos-nvidia-open`（对应 `linux-cachyos`），或走 DKMS。
   本机实测组合：`linux-cachyos 7.2.11` + `linux-cachyos-nvidia-open 7.2.11`。
2. **升级内核必须同时升级对应 nvidia 包**，否则黑屏进不了桌面。
   稳妥做法是升级前确认仓库里有同版本 nvidia 包，或直接
   `paru -Syu` 让 pacman 一起解决。
3. **本机没有 MUX。** 不要装/用 `supergfxctl` `envycontrol` `prime-select` 去「切独显」，
   它们对这台机器没有意义（内屏本来就接在独显上）。

### 相关 niri 配置

`~/.config/niri/config.kdl` 里可以用：

```kdl
debug {
    render-drm-device "/dev/dri/card2"     // 有效
    // ignored-drm-devices "..."          // 无效，26.04 报 unexpected node
    // ignore-drm-device "0000:00:02.0"   // 正确写法（单数）
}
```

改完必须 `niri validate -c ~/.config/niri/config.kdl`。

---

## 6. CPU 省电限频（system 级）

```bash
./install.sh --with-power-tune
```

装什么：`/usr/local/bin/ppd-power-saver-tune.sh` +
`/etc/systemd/system/ppd-power-saver-tune.service`，然后 enable + start。

作用：`power-saver` 档位下写 `no_turbo=1` + `max_perf_pct=60`（实测全核 3961 → 1900 MHz），
其他档位原样还原。

### 为什么需要它

这台机器**没有 ACPI `platform_profile`**，`power-profiles-daemon` 走 emulation 路径，
只写 `scaling_governor` 和 `energy_performance_preference`，**不碰 `no_turbo` / `max_perf_pct`**。
所以光点「省电模式」，CPU 该睿频还是睿频。

### 与旧版的差异（重要）

旧版服务在本机实测 `enabled` 但永远 `inactive` —— 单元里的
`After=` / `Wants=power-profiles-daemon.service` 形成 ordering cycle，
boot 时整个启动任务被 systemd 删掉（`ExecMainStartTimestamp` 为空）。

本仓库的版本：

1. **去掉 `After=` / `Wants=`**，档位改用轮询读取，服务先起也能自己等到 PPD 就绪；
2. **档位读取改用 `busctl`**，不再调 `powerprofilesctl`
   （它是 Python + PyGObject 脚本，python3.14 下会偶发 abort，空输出会被误判成档位切换，
   从而连续触发两次写 sysfs）；
3. **读失败跳过本轮**，绝不用空值触发写操作；
4. **`IGPU_TOGGLE` 默认 0**，不再默认解绑核显（本机核显不接屏，解绑省不了电还有崩桌面风险）。
   想试就 `sudo systemctl edit` 里设 `Environment=IGPU_TOGGLE=1`，脚本自带 niri 健康检查与自动回滚。

### 验证

```bash
systemctl is-active ppd-power-saver-tune.service
powerprofilesctl set power-saver
cat /sys/devices/system/cpu/intel_pstate/no_turbo        # 期望 1
cat /sys/devices/system/cpu/intel_pstate/max_perf_pct    # 期望 60
powerprofilesctl set balanced                            # 期望还原成 0 / 100
journalctl -t ppd-power-saver-tune -n 20
```

> 状态说明：脚本语法已校验（`bash -n`），逻辑与原版一致但改了读取方式与默认值；
> **systemd 单元未在全新机器上做 boot 验证**。如果 boot 后仍不 active，
> 用 `systemctl status ppd-power-saver-tune` 看是不是又进了 ordering cycle。

---

## 6.5 外接显示器亮度

```bash
./install.sh --with-display
```

装 `ddcutil`（+ `brightnessctl` 兜底）。

**内屏不需要这两个包**：笔记本内屏亮度走 Noctalia 背光（`nvidia_0`），
`niri-brightness.sh` 先调 `noctalia msg brightness-*`，是内屏就到此为止。
`ddcutil` 只在当前输出**不是** `eDP-*`/`LVDS-*`/`DSI-*` 时才尝试，用来调外接屏。

已知限制：

- 笔记本内屏**不支持 DDC/CI**，别指望 `ddcutil` 能调内屏
- Noctalia 的 `[brightness] enable_ddcutil` 保持 `false`
  （启动时扫 I2C 会在 NVIDIA 上卡住，上电扫盘也会变慢）
- 部分外接屏需要在显示器 OSD 里手动打开 DDC/CI

验证：

```sh
~/.config/niri/scripts/niri-brightness.sh down && echo ok
ddcutil detect          # 只应列出外接屏
```

---

## 7. 已内置、不需要开关的

| 功能 | 怎么用 | 说明 |
| --- | --- | --- |
| 电源档位 ↔ 刷新率联动 | 自动 | `niri-power-mode.service`：`power-saver` → 60Hz，其他档位 → `monitor.kdl` 原生模式 |
| 护眼模式 | `Mod+N` | 切 `effects.kdl` 符号链接 → 关模糊 + `wlsunset` 5500K |
| Scratchpad 终端 | `Mod+\`` | Kitty 浮动终端，可配 `niri-scratch-menu.py` |
| Orbit 星环启动器 | `Mod+A` / 鼠标侧键 | `~/.config/noctalia/tools/orbit-items__custom__.toml` 可改项目 |
| 壁纸选择器 | `Mod+W` | 需 `--with-wallpapers` 才有内容 |
| 剪贴板历史 | `Mod+V` | 依赖 `cliphist` + `wl-clipboard` |
| 亮度键 | `XF86MonBrightnessUp/Down` | 内屏走 Noctalia 背光，外接屏走 `ddcutil`（Noctalia 里 `enable_ddcutil=false`，避免启动时 I2C 卡住 NVIDIA） |
| 截图 | `Print` / `Mod+Shift+S` | 存到 `~/图片/Screenshots/` |
| 主题同步 | `nyxuri theme toggle` | GTK/Qt/kitty/Noctalia 一起切深浅色 |

---

## 8. 不建议装的

| 东西 | 原因 |
| --- | --- |
| `tlp` | 与 `power-profiles-daemon` 冲突，会互相抢 CPU/电源设置 |
| `supergfxctl` / `envycontrol` / `prime-select` | 本机无 MUX，内屏固定接独显，切不了也没意义 |
| 手改 `IGPU_TOGGLE=1` | 核显不接屏，解绑省不了电，反而有崩桌面风险 |
| 在 Noctalia 打开 `enable_ddcutil` | 启动时扫 I2C 会在 NVIDIA 上卡住；内屏也不支持 DDC/CI |
