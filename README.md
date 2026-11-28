# CachyOSset

一台**双显卡笔记本（Intel 核显 + NVIDIA 独显，内屏硬连在独显上）** 上的 CachyOS 桌面配置，从零可复现。

> 硬件细节已脱敏成模板（见 `docs/hardware.md`）：里面只留**换机器仍然成立的结论**，
> 不留任何可识别设备的信息。

上游是 [Nyxuri](https://github.com/ech678/Nyxuri)（插件化 niri/Noctalia 桌面配置系统）——
本仓库 = **Nyxuri 完整源码（`upstream/`）** + **这台机器验证过的实际配置（`profile/`）** + **一个能一次跑完的安装器（`install.sh`）**。

> 想复现的是「现在这台机器长什么样」，不是「Nyxuri 默认长什么样」。
> 所以 niri/Noctalia 是照当前 `~/.config` 的真实状态固化的，包括那些踩坑后才改对的细节。

---

## 一、这台机器的既成事实

部署前请先确认你的机器是不是同类。**不一样的地方会决定你要不要用 `--with-gpu-nvidia`。**

| 项 | 值 |
| --- | --- |
| 机型 | 双显卡笔记本（参考机器：Intel 核显 + NVIDIA 独显） |
| CPU | Intel（`intel_pstate`，24 逻辑核） |
| GPU | 核显（闲置）+ 独显（驱动内屏） |
| 内屏 | 2560x1600，60Hz / 180Hz 两档，缩放 1.5 |
| 引导 | UEFI + GRUB，根分区 btrfs |
| 桌面 | niri + Noctalia（Wayland） |
| 终端 / 输入法 | kitty / fcitx5 |

**三条会咬人的硬件事实**（详见 `docs/hardware.md`）：

1. **内屏硬连线在独显上，没有 MUX。** niri 渲染在 NVIDIA（`renderD129`），核显完全闲置。
   所以「把合成器挪到核显省电」在这台机器上没有任何收益。
2. **NVIDIA 的连接器名会跨重启变化**（`eDP-1` ⇄ `eDP-2`）。
   写死名字的脚本会静默失效 —— `niri msg output eDP-1 mode ...` 名字错时**不报错、退出码 0**。
   本仓库的 `monitor.kdl` 两个名字各写一份，刷新率脚本每轮自动探测。
3. **刷新率是最大的单项耗电**：60Hz 时独显约 13.3W，180Hz 约 21.7W。
   电源档位联动（`power-saver → 60Hz`）已做成服务，默认随本仓库安装。

---

## 二、从零开始

### 前置

- 已装好 CachyOS（或 Arch 系），能进 TTY / 有一个能用的桌面
- 普通用户 + 可用的 `sudo`
- 网络可用（装包需要）

> **发行版差异**：包清单以 **CachyOS 仓库**为准（`noctalia`、`ananicy-cpp`、`cachyos-ananicy-rules`
> 等只在那里有）。纯 Arch 能跑，但需自己启用 AUR 与 archlinuxcn 源，并准备 `paru`/`yay`。
> 脚本会在装 AUR 包前自动尝试补齐 `paru`，失败只告警不中断。

### 四步

```bash
# 1. 取仓库
git clone git@github.com:<你的账号>/CachyOSset.git ~/CachyOSset
cd ~/CachyOSset

# 2. 先干跑一遍，确认它要动什么（强烈建议）
./install.sh --dry-run

# 3. 正式部署（默认档位 desktop）
./install.sh

# 4. 注销重登（或重启），进桌面后自检
nyxuri doctor
./scripts/verify.sh
```

### 装完必须做的一件事

**确认屏幕模式对上了。** 首次进桌面如果只有 60Hz 或缩放不对：

```bash
niri msg outputs | grep -E 'Output|Current mode'          # 先看真实连接器名（eDP-1 还是 eDP-2）
niri msg output "$(niri msg outputs | grep -oP '^Output .*\(\K[^)]+' | head -1)" mode 2560x1600@180.002
```

---

## 三、安装器怎么用

```bash
./install.sh [选项]
```

| 选项 | 作用 |
| --- | --- |
| `--profile base` | 只装系统包 + 本机配置覆盖（不装 Nyxuri 生态） |
| `--profile desktop` | **默认**。base + Nyxuri 部署（fish/kitty/starship/主题/`nyxuri` CLI） |
| `--profile full` | desktop + 输入法 + 壁纸 + 开发工具 |
| `--with-fcitx5` | 输入法栈（fcitx5 + rime 雾凇 + 中文附加组件） |
| `--with-wallpapers` | 壁纸插件（含视频壁纸 mpvpaper） |
| `--with-dev` | 开发工具（neovim/nodejs/docker/ripgrep/fd…） |
| `--with-display` | 外接屏亮度（ddcutil + brightnessctl 兜底） |
| `--with-db` | 本地 MySQL 9.x + 客户端 |
| `--with-gpu-nvidia` | NVIDIA 驱动栈（**先读 `docs/optional.md` 的警告**） |
| `--with-power-tune` | CPU 省电限频服务（system 级，需 sudo） |
| `--no-nyxuri` | 即使 desktop/full 也不跑 `nyxuri on` |
| `--skip-packages` | 不装包（也不跑 `nyxuri on`，因为后者会自行装缺失的包）。只重放 `profile/` 配置 |
| `--dry-run` | 只打印，**真正零写入**（连空目录都不建） |
| `--yes` | 不问确认直接跑（非交互环境本来就自动跳过确认）|
| `--allow-no-backup` | 备份失败也继续覆盖（**默认中止**，磁盘满时慎用） |

装包/覆盖前会先打印一份计划（档位、可选组件、会覆盖哪些路径、备份位置）并等你确认；
非交互（管道 / CI）自动放行，`--yes` 直接跳过。

常见组合：

```bash
./install.sh --profile full --yes                 # 一次装齐
./install.sh --skip-packages                      # 只重放 profile/ 配置（不装包、不跑 nyxuri on）
./install.sh --with-power-tune                    # 在已有系统上追加 CPU 限频
./install.sh --profile base --no-nyxuri           # 最小：只要 niri + Noctalia 能亮
```

### 安装器做的七件事

| 阶段 | 内容 |
| --- | --- |
| 1 系统包 | `packages/*.txt` → `pacman -S --needed`；缺的 AUR 包走 paru/yay/shelly（没有助手时自动尝试装 paru，纯 Arch 上会提示手装） |
| 2 基础服务 | `power-profiles-daemon` / `NetworkManager` / `bluetooth`：unit 存在且未启用才 enable（**不受 `--skip-packages` 影响**） |
| 3 备份 | 把 `nyxuri` 与 profile 会写到的路径整体打包到 `~/.local/state/cachyosset/backups/`；符号链接会连目标内容一起备份 |
| 4 Nyxuri | 把 `upstream/` 的 launcher 链到 `~/.local/bin/nyxuri`，然后逐个 `nyxuri on <插件>`（`--skip-packages` 时跳过本阶段后半） |
| 5 配置覆盖 | 先 `niri validate` 预校验（没装 niri 则降级跳过），通过后把 `profile/` 渲染（`/home/user` → 真实 `$HOME`）落盘 |
| 6 用户服务 | `niri-power-mode.service`：电源档位 ↔ 刷新率联动 |
| 7 可选服务 | `ppd-power-saver-tune.service`（仅 `--with-power-tune`） |
| 8 校验 | 调 `scripts/verify.sh` |

**顺序很重要**：先 Nyxuri 部署，再 profile 覆盖 —— 所以最终生效的一定是本机验证过的版本，不是上游模板。

**备份必须排在 Nyxuri 之前**：Nyxuri 阶段自己就会写 `~/.config/{niri,kitty,fish,starship.toml,…}`。
备份若排在它后面，归档里存的是「已被覆盖后的内容」，用户原件再也拿不回来，回滚等于没回滚。
备份失败时后面所有写盘阶段都不执行（`--allow-no-backup` 可显式放行）。

**默认不碰的东西**：`greeter`（会改 `/etc/greetd`、换掉登录管理器）、显示驱动、TLP。

---

## 四、部署后会得到什么

| 路径 | 来源 | 说明 |
| --- | --- | --- |
| `~/.config/niri/*.kdl` | `profile/` | 拆分式配置：`monitor` / `layout` / `glow` / `animations` / `rules` / `binds` / `__custom__` |
| `~/.config/niri/scripts/*` | `profile/` | 动作网关 `shell-action.sh`、会话 `session-shell.sh`、亮度、护眼、scratchpad |
| `~/.config/niri/effects.kdl` | `profile/` | **符号链接** → `effects_normal.kdl` ⇄ `effects_eyecare.kdl`（护眼开关靠它记状态） |
| `~/.config/noctalia/` | `profile/` | 外壳配置 + GTK/glow/palette 模板 + Orbit 启动器 + 壁纸选择器 |
| `~/.config/kitty/`, `~/.config/fish/`, `~/.config/starship.toml` | `profile/` | 本机改过的版本（含 fish 的 pure prompt、kitty 的 Windows 式快捷键） |
| `~/.config/systemd/user/niri-power-mode.service` | `profile/` | 档位 ↔ 刷新率联动 |
| `~/.local/bin/niri-power-mode.sh` | `profile/` | 上面那个服务的实现（自动探测 eDP 名 + `busctl` 读档位） |
| `~/.local/bin/nyxuri` | `upstream/` | Nyxuri CLI（软链到仓库内 launcher） |
| `/usr/local/bin/ppd-power-saver-tune.sh` | `profile/optional/` | 仅 `--with-power-tune` |

**自己的东西写哪里**：文件名带 `__custom__` 的（`__custom__.kdl`、`input__custom__.kdl`、`fish/conf.d/__custom__.fish`）在 Nyxuri 更新时会自动保留。要长期固化，就改 `profile/` 里的对应文件再 `git commit`。

---

## 五、可选配置

完整说明（含风险与取舍）见 **[`docs/optional.md`](docs/optional.md)**。速查：

| 组件 | 命令 | 适合谁 | 风险 |
| --- | --- | --- | --- |
| 输入法（fcitx5 + rime 雾凇） | `--with-fcitx5` | 中文输入 | 低 |
| 壁纸（含视频壁纸） | `--with-wallpapers` | 想让桌面好看点 | 低（体积大） |
| 开发工具 | `--with-dev` | 写代码 | 低 |
| 外接屏亮度 | `--with-display` | 接外接显示器、想用键盘调亮度 | 低 |
| 本地 MySQL | `--with-db` | 本地开发要库 | 中（有已知打包缺陷） |
| NVIDIA 驱动栈 | `--with-gpu-nvidia` | 内屏接独显的机器 | **高**（内核/驱动版本必须对齐） |
| CPU 省电限频 | `--with-power-tune` | 想更省电 | 中（system 级服务） |
| 护眼模式 | 已内置，`Mod+N` | 夜间用 | 无 |
| Scratchpad 终端 | 已内置，`Mod+\`` | 随手开终端 | 无 |
| Orbit 星环启动器 | 已内置，`Mod+A` | 喜欢花活 | 无 |

---

## 六、校验与回滚

```bash
./scripts/selftest.sh              # 安装器自检（沙盒 HOME + 桩 pacman/systemctl，不碰真机）
./scripts/verify.sh                # 只读检查：语法/文件/服务/显示/电源
./scripts/rollback.sh              # 列出备份（损坏的会标出来）
./scripts/rollback.sh latest       # 还原最近一次有效备份（会先把当前状态再备份一份）
./scripts/rollback.sh latest --yes # 同上，不交互（脚本里用）
./scripts/rollback.sh 20250101-1200 --yes
```

`selftest.sh` 用来在**改安装器之后**回归：15 个用例覆盖参数解析、dry-run 零写入、
完整部署、幂等、备份/回滚链路、备份失败中止、`ulimit` 截断保护、服务 enable 映射、
备份轮转、损坏备份识别、`verify.sh` 退出码语义、备份早于 Nyxuri。全部在 `mktemp` 出来的沙盒里跑，
`pacman`/`systemctl`/`sudo` 都换成桩，可以在已部署好的机器上反复执行。

备份位置：`~/.local/state/cachyosset/backups/<时间戳>/home.tar.gz`（含 `paths.txt` 清单）。
`install.sh` 每次覆盖前都会打一份，**全新安装时不打**（没有东西可备份）。

**自动轮转**：只保留最近 10 份（`rollback.sh` 产生的 `*-pre-rollback` 也算），
可用 `CACHYOSSET_KEEP_BACKUPS=<n>` 调整。

### 退出码与失败语义

| 情形 | 行为 |
| --- | --- |
| 配置写入失败 / 备份失败 / `niri validate` 不过 | `install.sh` **退出码 1**，并列出失败阶段 |
| `verify.sh` 只有 `[!]` 告警 | 退出码 0（告警不等于故障，比如某软件没装） |
| `verify.sh` 出现 `[✗]` | 退出码 1 |
| `rollback.sh` 备份损坏 / 安全备份失败 | 退出码 1，**且绝不覆盖**你的当前文件 |

被 `ulimit -f`、磁盘满、信号打断的半截写入：临时文件丢弃、**原文件保持不动**，不会出现
“文件被截断但脚本报成功”。

### 回滚的边界（重要）

回滚只恢复备份**包含**的路径内容；备份之后你新创建的文件**不会被删除**
（避免误删你后来加的东西）。要彻底还原到某个时点，回滚后再手动清理。

---

## 七、已知坑（省你几个小时）

| 症状 | 原因 | 怎么办 |
| --- | --- | --- |
| 重启后刷新率回 60Hz、VRR 关了、缩放变了 | 连接器名从 `eDP-1` 变 `eDP-2`，niri **静默忽略**整段 output 配置，`niri validate` 还是 valid | `monitor.kdl` 两个名字各写一份（已内置）；改名前先 `niri msg outputs` |
| `niri msg output eDP-1 mode ...` 不报错但没反应 | 名字没连上时 niri 退出码仍为 0 | 别信退出码，看 `Current mode` |
| 开了省电模式但不省电 | 本机无 ACPI `platform_profile`，`power-profiles-daemon` 只写 governor/EPP，**不写 `no_turbo`/`max_perf_pct`** | `--with-power-tune` 补齐 |
| 省电服务 `enabled` 却永远 `inactive` | 单元里 `Wants=`/`After=` 与 PPD 形成 ordering cycle，boot 时启动任务被删 | 本仓库的单元已去掉依赖环；旧单元见 `docs/troubleshooting.md` |
| 屏幕偶发黑屏两次 | 刷新率脚本读到空档位 → 误判成「档位切换」→ 连续两次 modeset | 脚本改用 `busctl` 且读失败跳过本轮（已内置） |
| MySQL 9.x 初始化必挂 | CachyOS 打包漏建 `/var/lib/mysql-files` | `docs/troubleshooting.md` |
| 装 TLP 后电源行为更怪 | TLP 与 `power-profiles-daemon` 冲突 | **不要装 TLP** |
| 核显 unbind 后桌面崩 | 有崩桌面风险，且本机核显不接屏、省不了电 | 默认 `IGPU_TOGGLE=0`，别手改 |

更多见 [`docs/troubleshooting.md`](docs/troubleshooting.md)。

---

## 八、目录结构

```text
CachyOSset/
├── install.sh                 # 唯一入口：装包 → Nyxuri → 配置 → 服务 → 校验
├── packages/                  # 包清单（base / 各可选组件），一行一个包
│   ├── base.txt
│   ├── nyxuri-deps.txt
│   ├── optional-fcitx5.txt · optional-fcitx5-aur.txt
│   ├── optional-wallpapers.txt · optional-dev.txt · optional-db.txt
│   ├── optional-display.txt
│   └── optional-gpu-nvidia.txt
├── profile/                   # 本机配置快照（/home/user 占位符）
│   ├── config/{niri,noctalia,kitty,fish,starship.toml,systemd/user}
│   ├── local/bin/niri-power-mode.sh
│   └── optional/              # 需显式开启的组件（system 级服务）
├── scripts/
│   ├── lib.sh                 # 渲染/备份/日志
│   ├── verify.sh              # 只读自检
│   ├── selftest.sh            # 安装器回归自检（沙盒 + 桩，不碰真机）
│   └── rollback.sh            # 还原备份
├── docs/
│   ├── hardware.md            # 这台机器的硬件结论与限制
│   ├── optional.md            # 可选组件详解
│   └── troubleshooting.md     # 踩坑笔记
└── upstream/                  # Nyxuri 完整源码（上游原样快照，未修改）
```

---

## 九、上游与许可

- `upstream/` 是 [ech678/Nyxuri](https://github.com/ech678/Nyxuri) 的原样快照（GPL-3.0，见该目录内 `LICENSE`）。
  本仓库没有修改它；升级上游就把新快照覆盖进 `upstream/` 再 `git commit`。
- Nyxuri 官方安装方式（不用本仓库时）：

  ```bash
  git clone --depth 1 https://github.com/ech678/Nyxuri.git ~/Nyxuri
  cd ~/Nyxuri && ./install.sh
  ```

- 本仓库的 `install.sh` / `scripts/` / `profile/` 为本机适配层。

> Nyxuri `main` 分支在激进开发中，想要稳定建议用它的 Release。本仓库锁定的是快照，不受上游变动影响。
