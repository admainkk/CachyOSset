# 这台机器的事实档案

> 本文只记**结论**和**值**，不记怎么排查出来的。
> 采集自本机实测，随硬件/驱动变动更新。

## 一、身份

| 项 | 值 |
| --- | --- |
| 主机名 | `cachyos-x8664` |
| 厂商 / 型号 | MECHREVO / JIGUANG Series（机械革命 极光系列） |
| 系统 | CachyOS（Arch 系），内核 `linux-cachyos` |
| 引导 | UEFI + GRUB，根分区 btrfs |
| 桌面 | niri + Noctalia（Wayland） |

## 二、CPU

| 项 | 值 |
| --- | --- |
| 型号 | Intel Core i7-13700HX（13th Gen） |
| 逻辑核 | 24 |
| 基准频率 | 2100 MHz |
| 睿频上限 | 约 5000 MHz |
| 驱动 | `intel_pstate`，governor `powersave` |
| 调度器 | `ananicy-cpp` |

实测频率（23 线程满载 4 秒，全核平均）：

| 状态 | 全核平均 |
| --- | --- |
| `no_turbo=0` + `max_perf_pct=100` | 3961 MHz |
| `no_turbo=1` + `max_perf_pct=60` | 1900 MHz |

**没有 ACPI `platform_profile`**（`/sys/firmware/acpi/platform_profile` 不存在）。

后果：`power-profiles-daemon` 切档走 emulation 路径（`PlatformDriver=placeholder`），
**只写 `scaling_governor` 和 `energy_performance_preference`，不写 `no_turbo` / `max_perf_pct`**。
这就是「开了省电模式却不省电」的根因 —— 需要 `ppd-power-saver-tune.service` 补。

## 三、GPU（最关键）

| GPU | PCI | 驱动 | DRM | 接的显示器 |
| --- | --- | --- | --- | --- |
| Intel UHD 770 | `0000:00:02.0` | `i915` | `card1` / `renderD128` | **无** |
| NVIDIA RTX 5060 Laptop | `0000:02:00.0` | `nvidia` | `card2` / `renderD129` | **内屏 eDP-\* + HDMI + DP** |

### 结论（不要重复验证）

1. **内屏硬连线在独显上，没有 MUX 开关。**
   `supergfxctl` / `envycontrol` / `prime-select` 都没装，PCI 设备下也没有 mux 节点。
2. **niri 渲染在独显上**（`renderD129`）；niri / Noctalia / Xwayland / kitty / firefox 的显存都记在 RTX 5060 名下。
3. **核显完全闲置**：不接显示器、不跑 VAAPI，状态是 `active` 而非 `suspended`。
4. **独显空载 12–14W 是物理下限。** `display_active=Enabled`，屏幕亮着就进不了 D3cold。
   把合成器挪到核显**没有收益**，因为屏不在核显上。
5. **功耗墙被 vBIOS 锁死**：`nvidia-smi -pl` 返回 `not supported in current scope`。
6. **刷新率是最大的单项耗电**：

| 刷新率 | 独显平均功耗 |
| --- | --- |
| 60Hz | 13.34 W |
| 180Hz | 21.66 W |

### ⚠️ 连接器编号不固定

实测重启后 `card2` 上的连接器整体重编号（`eDP-1`→`eDP-2`、`DP-3`→`DP-1`）。
**不要写死 `eDP-1`**，用前先查：

```sh
ls /sys/class/drm/ | grep -E '^card[0-9]-(eDP|DP|HDMI)'
niri msg outputs | grep -E 'Output|Current mode'
```

名字写错时 `niri msg output eDP-1 mode ...` **不报错、退出码 0**，只输出
`Output "eDP-1" is not connected...`。看脚本日志会以为切换成功，实际屏幕纹丝不动。

## 四、显示器

| 项 | 值 |
| --- | --- |
| 型号 | AU Optronics `B160QANAA.L` |
| 原生分辨率 | 2560x1600 |
| 可用模式 | `2560x1600@60.001`（preferred）、`2560x1600@180.002` |
| 缩放 | 1.5 |
| VRR | 支持，`on-demand=true` |
| 背光 | `/sys/class/backlight/nvidia_0`（走 Noctalia：`noctalia msg brightness-set <0-100>`） |

## 五、内存与存储

| 项 | 值 |
| --- | --- |
| 内存 | 15 GiB（可用约 10 GiB） |
| swap | `zram0`（zram，非磁盘） |
| 磁盘 | `nvme0n1` 953.9 GiB |
| 根分区 | `nvme0n1p7`，btrfs，277 GiB |
| 子卷 | `@` → `/`，另有 `/home` `/var/log` `/var/cache` `/root` `/srv` `/var/tmp` |
| EFI | `nvme0n1p5`，1 GiB vfat |
| Windows 分区 | 3 个 NTFS（`p3`/`p4`/`p6`） |

## 六、网络

| 项 | 值 |
| --- | --- |
| 无线 | Intel 700 Series CNVi Wi-Fi，`wlan0` |
| 有线 | Realtek RTL8125 2.5GbE |
| WiFi 省电 | `iw dev wlan0 get power_save` → `on` |
| 代理工具 | FlClash |

## 七、电源

| 项 | 值 |
| --- | --- |
| 电池 | `BAT0` |
| 省电服务 | `power-profiles-daemon`，`battery_aware=true` |
| 休眠 | `mem_sleep = [s2idle] deep` |
| 自定义服务 | `niri-power-mode.service`（用户级，运行中）、`ppd-power-saver-tune.service`（系统级，可选） |

**不要装 `tlp`** —— 与 `power-profiles-daemon` 冲突。

### 闲置策略（Noctalia `[idle]`）

| 行为 | 超时 |
| --- | --- |
| 锁屏 | 300 秒 |
| 关屏 | 360 秒 |
| 锁屏并挂起 | 900 秒 |

## 八、桌面栈

| 组件 | 版本 | 配置位置 |
| --- | --- | --- |
| niri | 26.04 | `~/.config/niri/config.kdl` + include |
| Noctalia | 5.3.0 | `~/.config/noctalia/noctalia-config.toml` |
| kitty | 0.49.2 | `~/.config/kitty/kitty.conf` |
| fcitx5 | 5.1.23 | — |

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

验证配置语法一律用 `niri validate -c <path>`。

### 快捷键网关

`binds.kdl` 里的动作统一走 `shell-action.sh <action>`，支持
`launcher` `session` `settings` `clipboard` `lock` `wallpaper-random`
`wallpaper-picker` `radial-launcher`。改快捷键时保持走网关，不要直接调 `noctalia msg`。

## 九、已知异常（不影响使用，别当新问题查）

| 项 | 状态 | 说明 |
| --- | --- | --- |
| `cachyos-rate-mirrors.service` | failed | 镜像列表刷新失败，不影响 pacman |
| `app-todesk@autostart.service` | failed | ToDesk 自启失败（装了 ToDesk 才有） |
| `systemctl --user is-system-running` | `degraded` | 由上面 ToDesk 那条引起 |
| 核显 `0000:00:02.0` | `active` 但无任务 | 见第三节；unbind 有崩桌面风险，不建议 |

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
