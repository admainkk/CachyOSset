# 硬件事实（模板）

> **这份文件是模板，不是某台具体机器的档案。**
> 上面的采集值留空/<占位>，只保留**结论**——那些是换机器仍然成立的部分。
> 想给自用机器建档：把下表填成你自己的值，然后**别提交到公开仓库**
> （例如 `git update-index --skip-worktree docs/hardware.md`，或放进私有分支）。
>
> 本文件故意不含任何可识别设备的信息：无主机名、无机型、无面板型号、无分区大小。

## 一、身份

| 项 | 值 |
| --- | --- |
| 主机名 | `<hostname>` |
| 厂商 / 型号 | `<厂商> <型号>` |
| 系统 | CachyOS / Arch 系，内核 `<kernel>` |
| 引导 | UEFI + GRUB，根分区 btrfs |
| 桌面 | niri + Noctalia（Wayland） |

## 二、CPU

| 项 | 值 |
| --- | --- |
| 型号 | `<CPU 型号>` |
| 逻辑核 | `<n>` |
| 驱动 | `intel_pstate`（Intel）|
| governor | `powersave` |

### 结论：`intel_pstate` 的省电档只做了一半

先确认你的机器有没有 ACPI platform profile：

```sh
cat /sys/firmware/acpi/platform_profile
```

如果这个文件不存在，`power-profiles-daemon` 只能走 emulation 路径
（`PlatformDriver=placeholder`），它**只写** `scaling_governor` 和
`energy_performance_preference`，**不写** `no_turbo` / `max_perf_pct`。

后果：切到「省电模式」后 CPU 该睿频还是睿频。要真正限频必须自己补，
见 `docs/optional.md` 第 6 节（`--with-power-tune`）。

参考量级（i7-13700HX 实测，用于判断补丁有没有生效）：

| 状态 | 全核平均频率（24 线程满载 4 秒） |
| --- | --- |
| `no_turbo=0` + `max_perf_pct=100` | 约 3960 MHz |
| `no_turbo=1` + `max_perf_pct=60` | 约 1900 MHz |

## 三、双显卡

| GPU | 驱动 | DRM 节点 | 接的显示器 |
| --- | --- | --- | --- |
| 核显（Intel/AMD） | `i915` / `amdgpu` | `card1` / `renderD128` | 通常无 |
| 独显 | `nvidia` | `card2` / `renderD129` | 可能含内屏 |

### 先判断内屏接在哪块 GPU 上

```sh
ls /sys/class/drm/ | grep -E '^card[0-9]-(eDP|DP|HDMI)'
readlink -f /sys/class/drm/$(ls /sys/class/drm/ | grep -m1 -E '^card[0-9]-eDP-[0-9]+$')/device
```

- 指向核显 → 常见笔记本布局，可以尝试把合成器放核显省电
- 指向独显 → **内屏硬连线在独显上**，把合成器挪到核显**没有任何收益**

### 结论（内屏接独显的机器）

1. **没有 MUX 开关**的机器上，`supergfxctl` / `envycontrol` / `prime-select` 都没有意义。
   装了只会增加故障面。判断依据：PCI 设备目录下没有 mux 节点。
2. **合成器应渲染在独显上**（`renderD129`），桌面、Xwayland、终端的显存都记在独显名下。
3. **核显闲置时可能仍是 `active` 而非 `suspended`** —— 不接显示器、不跑 VAAPI 时它没有实际任务。
   `unbind` 它有崩桌面的风险，且省不了多少电，**默认不要动**。
4. **独显空载 10–14W 是物理下限**：`display_active=Enabled` 时进不了 D3cold。
5. **功耗墙常被 vBIOS 锁死**：`nvidia-smi -pl` 可能返回 `not supported in current scope`。

### ⚠️ 连接器编号不固定

NVIDIA 驱动下，**DRM 连接器名跨重启会变**（实测出现过 `eDP-1` → `eDP-2`、`DP-3` → `DP-1`）。

**不要写死 `eDP-1`**，用前先查：

```sh
niri msg outputs | grep -E 'Output|Current mode'
```

更坑的是运行时命令：名字没连上时

```sh
niri msg output eDP-1 mode 2560x1600@60.001
# Output "eDP-1" is not connected. The change will apply when it is connected.
```

**退出码仍然是 0**。脚本会误判为成功。判断成功与否只看 `niri msg outputs` 里的 `Current mode`。

本仓库的应对：`monitor.kdl` 里 `eDP-1` 与 `eDP-2` 各写一份；
`niri-power-mode.sh` 每轮自动探测已连接的 `eDP*`。

## 四、显示器

| 项 | 值 |
| --- | --- |
| 型号 | `<面板型号>` |
| 原生分辨率 | `<宽>x<高>` |
| 可用模式 | 如 `60.001` / `180.002`（`niri msg outputs` 里的 Available modes） |
| 缩放 | `<scale>` |
| VRR | 视面板而定，建议 `on-demand=true` |
| 背光 | `/sys/class/backlight/<设备名>`（NVIDIA 机器常是 `nvidia_0`） |

### 结论：刷新率是最大的单项耗电

实测同一台机器，仅改刷新率：

| 刷新率 | 独显平均功耗 |
| --- | --- |
| 60Hz | 约 13.3 W |
| 180Hz | 约 21.7 W |

所以「电池模式自动降到 60Hz」是最划算的省电手段，
本仓库用 `niri-power-mode.service` 做了这件事（见 `docs/optional.md`）。

## 五、内存与存储

| 项 | 值 |
| --- | --- |
| 内存 | `<n>` GiB |
| swap | `zram0`（zram，非磁盘） |
| 根分区 | btrfs，子卷 `@` → `/` |

多系统机器注意：Windows 的 NTFS 分区在非正常关机后会因 dirty 标记挂不上，
先 `ntfsfix` 或在 Windows 里关掉快速启动。

## 六、网络

| 项 | 值 |
| --- | --- |
| 无线 | `<网卡型号>`，接口 `wlan0` |
| 有线 | `<网卡型号>` |
| WiFi 省电 | `iw dev wlan0 get power_save`（`on` 时更省电但延迟略高） |

## 七、电源

| 项 | 值 |
| --- | --- |
| 电池 | `BAT0` |
| 省电服务 | `power-profiles-daemon`（`battery_aware=true`）|
| 休眠 | `cat /sys/power/mem_sleep`（`s2idle` 或 `deep`） |

**不要装 `tlp`** —— 与 `power-profiles-daemon` 冲突，两者会互相抢 CPU/电源设置。

### 闲置策略（Noctalia `[idle]`）

| 行为 | 超时（秒） |
| --- | --- |
| 锁屏 | 300 |
| 关屏 | 360 |
| 锁屏并挂起 | 900 |

## 八、桌面栈

| 组件 | 配置位置 |
| --- | --- |
| niri | `~/.config/niri/config.kdl` + include |
| Noctalia | `~/.config/noctalia/noctalia-config.toml` |
| kitty | `~/.config/kitty/kitty.conf` |
| fcitx5 | `~/.config/fcitx5/` |

### niri 配置结构

`~/.config/niri/config.kdl` 按 include 拆分，**改东西前先确认往哪个文件写**：

```
include "monitor.kdl"                     显示器（mode/scale/VRR）；eDP-1 与 eDP-2 各写一份
include "effects.kdl"                     视觉特效（符号链接 → normal / eyecare）
include optional=true "input__custom__.kdl"
include "layout.kdl"                      gaps / 列宽 / 焦点环 / 阴影
include "glow.kdl"                        焦点环与阴影
include "animations.kdl"
include "rules.kdl"                       窗口与图层规则
include "binds.kdl"                       快捷键
include "__custom__.kdl"                  个人配置，更新会保留 ← 自己的东西写这里
```

### niri 的 DRM 相关键（踩过的坑）

- `debug { render-drm-device "/dev/dri/card2" }` —— **有效**
- `debug { ignored-drm-devices "..." }` —— **无效**，niri 26.04 报 `unexpected node`
- 正确的键是单数：`debug { ignore-drm-device "0000:00:02.0" }` —— 通过 `niri validate`

验证配置语法一律用：

```sh
niri validate -c ~/.config/niri/config.kdl
```

### 快捷键网关

`binds.kdl` 里的动作统一走 `shell-action.sh <action>`，支持
`launcher` `session` `settings` `clipboard` `lock` `wallpaper-random`
`wallpaper-picker` `radial-launcher`。改快捷键时保持走网关，不要直接调 `noctalia msg`，
这样换 shell 不用重学按键。

## 九、常见「已知异常」（不影响使用，别当新问题查）

| 项 | 状态 | 说明 |
| --- | --- | --- |
| `cachyos-rate-mirrors.service` | failed | 镜像列表刷新失败，不影响 pacman 正常用 |
| `systemctl --user is-system-running` | `degraded` | 常由某个自启应用失败引起，看 `--failed` 定位 |

## 十、常用检查命令

```sh
# 电源档位 + CPU 上限
powerprofilesctl get
cat /sys/devices/system/cpu/intel_pstate/no_turbo /sys/devices/system/cpu/intel_pstate/max_perf_pct

# 刷新率 / VRR
niri msg outputs | grep -E "Output|Current mode|Variable"

# 独显状态
nvidia-smi --query-gpu=name,pstate,clocks.gr,power.draw,utilization.gpu,display_active --format=csv

# 核显状态
cat /sys/bus/pci/devices/0000:00:02.0/power/runtime_status

# 电池
upower -d | grep -E "state|percentage|energy-rate|time to"

# 失败的单元
systemctl --failed --no-pager
systemctl --user --failed --no-pager
```
