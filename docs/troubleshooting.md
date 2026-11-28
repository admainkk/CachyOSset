# 踩坑笔记

每条都是本机实测过的：现象 → 原因 → 解决 → 验证。

---

## 1. 重启后刷新率回 60Hz、VRR 关了、缩放变了

### 现象

明明 `monitor.kdl` 里写了 `mode "2560x1600@180.002"`，重启后变成 60Hz。
`niri validate -c ~/.config/niri/config.kdl` 还是报 valid。

### 原因

NVIDIA 的 DRM 连接器编号**跨重启会变**（实测 `eDP-1` → `eDP-2`，`DP-3` → `DP-1`）。
niri 对未连接的 output 名字**静默忽略整段配置**，不报错、不警告。

更坑的是运行时命令：名字写错时

```sh
niri msg output eDP-1 mode 2560x1600@60.001
# Output "eDP-1" is not connected. The change will apply when it is connected.
```

**退出码仍是 0**。脚本会以为切换成功。

### 解决

1. `monitor.kdl` 里 `eDP-1` 和 `eDP-2` **各写一份**（本仓库已内置）。
2. 脚本里**自动探测**已连接的输出，不写死名字。
   `~/.local/bin/niri-power-mode.sh` 的做法：解析 `niri msg outputs`，
   优先取第一个已连接的 `eDP*`，可用 `OUTPUT=eDP-2` 强制指定。
3. 手动改名前先查：

```sh
niri msg outputs | grep -E 'Output|Current mode'
```

### 验证

```sh
niri msg outputs | grep -E 'Output|Current mode|Variable'
# 期望: Current mode: 2560x1600 @ 180.002 Hz / Variable refresh rate: supported, enabled
```

---

## 2. 屏幕一两分钟内黑两次，没重启也没动设置

### 现象

桌面突然黑一下又自己回来，短时间内连黑两次。日志里 `niri-power-mode` 有两条模式切换记录。

### 原因

旧版脚本用 `powerprofilesctl get` 读电源档位。它是 **Python + PyGObject 脚本**，
在 python3.14 下会偶发 abort（`PyGILState_Ensure` 致命错误）。

崩溃时**输出为空**，脚本把空字符串当成「档位变了」，于是连续触发两次 modeset
（一次按空值判定、一次按真实值判定），屏幕就黑两次。

### 解决

改读 D-Bus，且**读失败就跳过本轮**：

```sh
busctl get-property net.hadess.PowerProfiles /net/hadess/PowerProfiles \
        net.hadess.PowerProfiles ActiveProfile
```

```bash
if ! p="$(get_profile)"; then
    sleep "$INTERVAL"; continue      # 绝不用空值触发写操作
fi
```

本仓库的 `profile/local/bin/niri-power-mode.sh` 与
`profile/optional/local/bin/ppd-power-saver-tune.sh` 都是这个写法。

### 验证

```sh
journalctl --user -t niri-power-mode -n 30
# 不应该出现 "no connected output" 或连续两条 60Hz/180Hz 切换
```

---

## 3. 开了省电模式但续航没变，CPU 照样睿频

### 现象

控制中心（或 `powerprofilesctl set power-saver`）切到省电，但
`cat /sys/devices/system/cpu/intel_pstate/no_turbo` 还是 `0`，
`max_perf_pct` 还是 `100`，全核还是跑到 3.9GHz。

### 原因

这台机器**没有 ACPI `platform_profile`**：

```sh
$ cat /sys/firmware/acpi/platform_profile
没有那个文件或目录
```

`power-profiles-daemon` 只能走 emulation 路径（`PlatformDriver=placeholder`），
**只写 `scaling_governor` 和 `energy_performance_preference`**，
不写 `no_turbo` / `max_perf_pct`。这两项得自己补。

### 解决

```bash
./install.sh --with-power-tune
```

装一个 system 级服务：`power-saver` 档位 → `no_turbo=1` + `max_perf_pct=60`，
其他档位原样还原。详见 `docs/optional.md` 第 6 节。

### 验证

```sh
systemctl is-active ppd-power-saver-tune.service
powerprofilesctl set power-saver
cat /sys/devices/system/cpu/intel_pstate/no_turbo        # 1
cat /sys/devices/system/cpu/intel_pstate/max_perf_pct    # 60
```

---

## 4. 省电服务 `enabled` 却永远 `inactive`

### 现象

```sh
$ systemctl is-enabled ppd-power-saver-tune.service
enabled
$ systemctl is-active ppd-power-saver-tune.service
inactive
$ systemctl show ppd-power-saver-tune.service -p ExecMainStartTimestamp
ExecMainStartTimestamp=          # 空的
```

### 原因

旧单元里写了：

```ini
After=power-profiles-daemon.service
Wants=power-profiles-daemon.service
```

在本机（CachyOS + power-profiles-daemon 0.30）形成 **ordering cycle**，
boot 时 systemd 直接把这个启动任务删掉。所以 enabled 但从来没被启动过。

### 解决

**去掉 `After=` / `Wants=`**，让服务自己轮询档位：

```ini
[Unit]
Description=Extra CPU power caps while PowerProfiles profile is power-saver

[Service]
Type=simple
ExecStart=/usr/local/bin/ppd-power-saver-tune.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

脚本里档位读取失败就跳过本轮，所以服务比 PPD 先起来也没关系。

### 验证

```sh
systemctl status ppd-power-saver-tune --no-pager
journalctl -t ppd-power-saver-tune -n 20
# 期望看到 "start: max_perf_pct=60 igpu_toggle=0"
```

---

## 5. MySQL 9.x 装完启不来

### 现象

```sh
$ sudo systemctl start mysqld
Job for mysqld.service failed...
$ sudo mysqld --initialize
... Table 'mysql.user' doesn't exist
```

或

```sh
Can't connect to local MySQL server through socket '/run/mysqld/mysqld.sock' (2)
```

### 原因

CachyOS 打包缺陷：`/usr/lib/tmpfiles.d/mysql.conf` **漏建 `/var/lib/mysql-files`**。
`mysqld_pre_systemd` 里的 `mktemp` 因为目录不存在而失败，初始化必挂。

### 解决

```bash
sudo mkdir -p /var/lib/mysql-files
sudo chown mysql:mysql /var/lib/mysql-files
echo 'd /var/lib/mysql-files 0750 mysql mysql -' | sudo tee /etc/tmpfiles.d/mysql-files.conf
sudo systemctl enable --now mysqld
```

如果之前初始化失败留下了半成品数据目录：

```bash
# ⚠️ 这会删除 /var/lib/mysql 下所有数据库数据，只在确认是废弃的半成品目录时使用。
#    已有数据库请先备份：mysqldump --all-databases > backup.sql
sudo rm -rf /var/lib/mysql/*
sudo systemctl start mysqld          # 会重新初始化
```

### 验证

```sh
systemctl is-active mysqld
sudo mysql -uroot -p -e 'select version();'
```

### 备注

- 服务名是 `mysqld`，**不是** `mysql` / `mariadb`
- socket：`/run/mysqld/mysqld.sock`，端口 3306
- `ERROR 1820`（必须先改密码）和 `ERROR 1819`（密码策略不满足）会互相卡死：
  先降策略再改密码 —— `SET GLOBAL validate_password.policy=LOW;`

---

## 6. `niri msg output` 明明执行成功，屏幕没动

见第 1 节。核心是：**niri 对未连接的 output 名字不报错，退出码 0**。
判断成功与否只看 `niri msg outputs` 里的 `Current mode`。

---

## 7. niri 配置里 `ignored-drm-devices` 报 `unexpected node`

### 现象

```kdl
debug {
    ignored-drm-devices "0000:00:02.0"
}
```

`niri validate` 报 `unexpected node`。

### 原因

niri 26.04 的键名是**单数**。

### 解决

```kdl
debug {
    ignore-drm-device "0000:00:02.0"
}
```

改完必须：

```sh
niri validate -c ~/.config/niri/config.kdl
```

---

## 8. 亮度键对外接屏无效 / 按一下卡半天

### 现象

内屏亮度键正常，接了外接显示器后按键没反应，或者每次按都卡几秒。

### 原因

1. 内屏背光走 `nvidia_0`，不是标准 `intel_backlight`；
2. Noctalia 的 `enable_ddcutil` 打开后会在启动时扫 I2C，在 NVIDIA 上容易卡住；
3. 笔记本内屏本身**不支持 DDC/CI**，老的 `ddcutil setvcp 10 ± 10` 是空操作。

### 解决

已内置的 `~/.config/niri/scripts/niri-brightness.sh` 做了分层：

- 先调 `noctalia msg brightness-up/down`（内屏 + OSD）
- 当前输出是 `eDP-*` / `LVDS-*` / `DSI-*` 就到此为止
- 否则才尝试 `ddcutil`（外接屏）
- Noctalia 里 `[brightness] enable_ddcutil = false` 保持不变

### 验证

```sh
~/.config/niri/scripts/niri-brightness.sh down
cat /sys/class/backlight/nvidia_0/brightness
```

---

## 9. 护眼模式切换后重启又变回普通模式

### 现象

`Mod+N` 开了护眼，重启后回到普通模糊效果。

### 原因

护眼状态存在 `effects.kdl` 这个**符号链接指向谁**上：

```
effects.kdl -> effects_normal.kdl    # 普通
effects.kdl -> effects_eyecare.kdl   # 护眼
```

如果部署时把 `effects.kdl` 当普通文件覆盖了，状态就丢了。

### 解决

本仓库的 `profile/config/niri/effects.kdl` 是**相对符号链接**，
安装器 `deploy_dir` 遇到已存在的符号链接**不覆盖**，保留你的护眼状态。

`toggle-eyecare.sh --sync`（由 `config.kdl` 的 `spawn-at-startup` 调用）
会在每次 niri 启动时按符号链接方向重新对齐 `wlsunset` 进程，
所以即使 wlsunset 挂了也能自愈。

### 验证

```sh
readlink ~/.config/niri/effects.kdl
pgrep -a wlsunset
```

---

## 10. `nyxuri on <插件>` 报 sudo 需要密码 / 包装不上

### 现象

```sh
sudo: 读取密码需要一个终端；请使用 -S 选项以从标准输入进行读取
 -> error installing repo packages
[!] noctalia 缺少声明包: gtk-layer-shell
```

### 原因

`nyxuri on` 在非交互环境（stdin 不是终端）里调 `sudo pacman`，拿不到密码。

### 解决

先手动把缺的包装上，或直接在终端里跑一次 `./install.sh`（有 TTY）。
装完再重放配置：

```bash
./install.sh --skip-packages
```

### 验证

```sh
nyxuri list noctalia     # 应为 deployed/enabled
```

---

## 11. 系统体检 `degraded`、`--failed` 有单元

### 现象

```sh
$ systemctl --user is-system-running
degraded
```

### 原因

本机常见两条，都与桌面无关：

| 单元 | 说明 |
| --- | --- |
| `cachyos-rate-mirrors.service` | 镜像列表刷新失败，不影响 pacman 正常用 |
| `app-todesk@autostart.service` | ToDesk 自启失败（装了 ToDesk 才有） |

### 解决

不用修。真要看：

```sh
systemctl --failed --no-pager
systemctl --user --failed --no-pager
```

---

## 12. 更新上游 Nyxuri 会不会覆盖我的改动

### 结论

不会，但有前提。

1. 文件名带 `__custom__` 的（`__custom__.kdl`、`input__custom__.kdl`、
   `fish/conf.d/__custom__.fish`）Nyxuri 更新时**一定保留**。
2. `monitor.kdl`、`effects.kdl`、`effects_normal.kdl`、`glow.kdl`、`colors.kdl`、
   `layout.kdl` 在 niri 的 manifest 里声明了 `preserve`，也保留。
3. **本仓库的 `profile/` 是更强的保证**：即使 `nyxuri update --force` 采纳了模板版，
   再跑一次 `./install.sh --skip-packages` 就会把本机版本重新盖回去。

要长期固化自己的改动：改 `profile/` 里的文件 → `git commit`。

---

## 13. 想彻底回到装之前

```bash
./scripts/rollback.sh              # 看有哪些备份
./scripts/rollback.sh latest       # 还原最近一次
```

还原前会把当前状态再打一份 tar.gz（`*-pre-rollback`），所以回滚本身也能撤销。

system 级组件（`--with-power-tune` 装的）不在备份范围内，要手动卸：

```bash
sudo systemctl disable --now ppd-power-saver-tune.service
sudo rm -f /etc/systemd/system/ppd-power-saver-tune.service /usr/local/bin/ppd-power-saver-tune.sh
sudo systemctl daemon-reload
```

---

## 14. `--dry-run` 之后 HOME 里多出空目录

### 现象

```sh
./install.sh --dry-run
find ~ -newer /tmp/marker -type d
# .config/niri  .config/noctalia  .local/state/cachyosset/backups/...
```

明明只是干跑，却建出了目录（0 个文件）。

### 原因

`scripts/lib.sh` 里有两处 `mkdir -p` 写在了 `run()` 保护之外：

```bash
deploy_dir() {  mkdir -p "$dest" ... }      # 每个 profile 目录都会建
backup_paths() { mkdir -p "$NEW_BACKUP_DIR" ... }   # 备份目录也建
```

`run()` 只在 `DRY_RUN=1` 时打印，`mkdir` 没走它就直接执行了。

### 解决

两处都改成先判 dry-run / 走 `run()`：

```bash
deploy_dir() {  run mkdir -p "$dest" 2>/dev/null || true ; ... }
backup_paths() { if [ "$DRY_RUN" = 1 ]; then printf ...; return 0; fi; mkdir -p ... }
```

已修复。验证：

```sh
rm -rf /tmp/d1 && mkdir -p /tmp/d1
HOME=/tmp/d1 ./install.sh --dry-run --yes
find /tmp/d1 -mindepth 1        # 应为空
```

---

## 15. 部署日志里 `niri-power-mode.service` 出现两次

### 原因

`phase_profile` 里的循环 `for src in profile/config/*` 已经把
`profile/config/systemd/` 整个部署到 `~/.config/systemd`，
后面又显式写了一句 `deploy_dir .../config/systemd/user`，重复了一遍。

### 解决

删掉显式那句，靠循环覆盖。已修复。

（行为上无害，但日志里同一文件 render 两次，容易让人以为配置被覆盖了两轮。）

---

## 16. 备份越堆越多

### 现象

每跑一次 `install.sh` 多一份 ~96K 的 tar.gz，`rollback.sh` 还会再追加
`<时间戳>-pre-rollback`。用久了 `~/.local/state/cachyosset/backups/` 能堆几十份。

### 解决

`scripts/lib.sh` 加了 `prune_backups()`，只保留最近 **10** 份
（含 `*-pre-rollback`），`install.sh` 备份成功后与 `rollback.sh` 另存后都会调用。

调整保留数量：

```sh
CACHYOSSET_KEEP_BACKUPS=5 ./install.sh --skip-packages
```

验证：

```sh
ls -1 ~/.local/state/cachyosset/backups | wc -l
```

---

## 17. `--profile` 后面忘了给值，报错看不懂

### 现象

```sh
$ ./install.sh --profile --yes
[✗] 未知档位: --yes（可选 base / desktop / full）
```

明明漏的是 `--profile` 的值，报错却说 `--yes` 是档位。

### 原因

```bash
PROFILE="${2:-}"; shift 2 || die "需要参数"
```

`shift 2` 在有第二个参数时不会失败，于是 `--yes` 被当成档位值。

### 解决

先判空、再判是否以 `-` 开头，最后才 `shift`：

```bash
[ "$#" -ge 2 ] || die "--profile 需要一个值（base / desktop / full）"
case "${2:-}" in ''|-*) die "..." ;; esac
PROFILE="$2"; shift 2
```

已修复，退出码为 1。

---

## 18. 纯 Arch 上阶段 1 装包失败

### 现象

在非 CachyOS 的 Arch 上，`pacman -S paru` 报 `target not found`。

### 原因

`paru` 在 CachyOS 官方仓库里有，但**纯 Arch 的官方仓库没有**（属 AUR）。
早期版本把 `paru` 直接写进了 `packages/base.txt`，于是纯 Arch 阶段 1 直接失败。

### 解决

- 把 `paru` 移出 `base.txt`；
- `install.sh` 新增 `ensure_aur_helper()`：只有在真的要装 AUR 包、
  且系统里没有 paru/yay/shelly 时，才尝试 `pacman -S paru`；
  装不上就**告警并跳过 AUR 部分**，不影响其余部署。

### 备注

纯 Arch 用户请自行准备 AUR 助手（或启用 archlinuxcn 源），
并且 `noctalia` / `ananicy-cpp` / `cachyos-ananicy-rules` 这些包在纯 Arch 上
需要从 AUR 或 CachyOS 仓库获取。**本仓库的包清单以 CachyOS 为基准。**

---

## 19. 剪贴板和亮度键「看起来缺包」

### 现象

参考机器上 `cliphist`、`brightnessctl`、`ddcutil` 都没装，
容易误判成「剪贴板面板 / 亮度键是坏的」。

### 真相

两条链路都不经过这些包：

| 功能 | 实际路径 |
| --- | --- |
| `Mod+V` 剪贴板 | `shell-action.sh clipboard` → `noctalia msg panel-toggle clipboard`（Noctalia 自带面板，只要 `wl-clipboard`） |
| 亮度键 | `niri-brightness.sh` → `noctalia msg brightness-up/down`（内屏背光 `nvidia_0`，由 Noctalia 管） |

`ddcutil` / `brightnessctl` 只出现在**兜底分支**：

- `ddcutil`：当前输出不是 `eDP-*`/`LVDS-*`/`DSI-*` 时，尝试调外接屏
- `brightnessctl`：只有上游 Nyxuri 的 `niri-brightness.sh` 用，本机版本没用

### 结论

- `cliphist`、`brightnessctl` 已从 `base.txt` **移除**（多余依赖）
- `ddcutil` + `brightnessctl` 移到 `packages/optional-display.txt`，
  用 `--with-display` 才装（接外接屏才需要）

### 验证

```sh
~/.config/niri/scripts/niri-brightness.sh down && echo ok
cat /sys/class/backlight/nvidia_0/brightness
```

---

## 20. `deploy_dir` 会不会把 `.pyc` 写坏

### 原因

`render_copy` 用 `sed` 做占位符替换。如果 `profile/` 里混进二进制
（`__pycache__/*.pyc`），`sed` 会把文件写坏。

### 解决

`deploy_dir` 的 `find` 已加过滤：

```bash
find "$src" \( -type f -o -type l \) \
     ! -path '*__pycache__*' ! -name '*.pyc' -print0
```

### 验证

```sh
mkdir -p /tmp/s/__pycache__ && printf x > /tmp/s/__pycache__/a.pyc && printf 'a=1\n' > /tmp/s/ok.py
bash -c '. scripts/lib.sh; REPO_DIR=$PWD; deploy_dir /tmp/s /tmp/d'
find /tmp/d -type f      # 只应出现 ok.py
```

---

## 21. 脚本报「成功」但文件根本没写进去

### 症状

`install.sh` 结尾打印「所有阶段通过」，退出码 0，但 `~/.config/niri/` 里没东西，
或者只有一部分。早期版本的日志里会有一堆 `Permission denied` 但照样报成功。

### 原因

写盘动作（`mkdir` / `sed` / `mv`）的返回值没被检查，失败后继续往下走，
最后汇总只看「有没有抛异常」而不是「有没有出错」。

### 现在的行为

`scripts/lib.sh` 里任何写盘失败都会：

1. 累加内部错误计数，并把具体路径打到 stderr；
2. 让所在阶段计入 `FAILED_PHASES`；
3. 最终 `install.sh` **退出码为 1**，并列出失败阶段。

### 验证

```sh
rm -rf /tmp/ro && mkdir -p /tmp/ro && chmod 555 /tmp/ro
HOME=/tmp/ro ./install.sh --skip-packages --no-nyxuri --yes; echo "exit=$?"
# 期望 exit=1，并且有「无法写入目标」或「阶段失败」字样
chmod 755 /tmp/ro
```

---

## 22. 文件被截断成一半（`ulimit -f` / 磁盘满）

### 症状

部署后 `rules.kdl` 只有 4096 字节（源文件 13331 字节），`niri validate` 才报错。
脚本自己却报成功。

### 原因

`sed` 写临时文件时被 `SIGXFSZ`（文件大小超限）或 `ENOSPC`（磁盘满）打断，
留下半截文件。老版本直接 `mv` 上去了，等于把用户配置毁掉。

### 现在的行为

- 渲染用 `mktemp` 生成不可预测的临时文件名；
- 渲染后检查退出码 + 结果非空；
- 任何一步不对就**丢弃临时文件，原文件一个字节都不动**；
- 异常退出时 trap 清理所有临时文件。

### 验证

```sh
rm -rf /tmp/t && mkdir -p /tmp/t/.config/niri
printf 'GOOD\n%.0s' {1..400} > /tmp/t/.config/niri/rules.kdl
before=$(stat -c%s /tmp/t/.config/niri/rules.kdl)
HOME=/tmp/t bash -c 'ulimit -f 4; exec ./install.sh --skip-packages --no-nyxuri --yes'
after=$(stat -c%s /tmp/t/.config/niri/rules.kdl)
echo "$before -> $after"     # 两者必须相同
```

---

## 23. 备份失败却照样覆盖了配置

### 症状

磁盘满、`~/.local/state` 不可写、或者备份目录权限不对时，老版本会 `warn` 一句
「另存当前状态失败」然后继续覆盖。结果：用户配置没了，备份也没有。

### 现在的行为

**备份失败 = 中止覆盖。** 这是硬规则。

```sh
# 默认：备份失败就退出，文件不动
./install.sh

# 确实不要备份（例如一次性容器里试跑）
./install.sh --allow-no-backup
```

### 验证

```sh
rm -rf /tmp/b && mkdir -p /tmp/b/.config/niri && echo OLD > /tmp/b/.config/niri/rules.kdl
mkdir -p /tmp/b/.local/state/cachyosset/backups
chmod 555 /tmp/b/.local/state/cachyosset/backups
HOME=/tmp/b ./install.sh --skip-packages --no-nyxuri --yes; echo "exit=$?"
head -1 /tmp/b/.config/niri/rules.kdl    # 必须还是 OLD
chmod 755 /tmp/b/.local/state/cachyosset/backups
```

---

## 24. 回滚用了一个被截断的备份

### 症状

`rollback.sh` 解包到一半失败，或者只还原了一部分文件。

### 原因

备份 tar 在打包时被中断（`Ctrl-C`、磁盘满），留下一个**能读开头但读不完**的归档。
老版本直接 `tar -x` 就用了。

### 现在的行为

- 打包后立刻 `tar -tzf` 自检，读不全就丢弃整个备份目录；
- `rollback.sh` 用 `backup_is_valid()` 过滤：归档必须能完整读取 + 有 `paths.txt`；
- 列备份时损坏的会标 `[损坏，不可用]`；
- `latest` **跳过**损坏备份；
- 还原前另存当前状态，另存失败则中止（回滚本身也必须可撤销）。

### 验证

```sh
# 造一个截断备份，latest 不应选中它
head -c 100 <某个有效备份>/home.tar.gz > /tmp/bad.tar.gz
```

---

## 25. `ppd-power-saver-tune.service` 一直 enabled 但永远 inactive

### 症状

```sh
systemctl is-enabled ppd-power-saver-tune.service   # enabled
systemctl is-active  ppd-power-saver-tune.service   # inactive
systemctl status     ppd-power-saver-tune.service
# Active: inactive (dead)
# 日志: Found ordering cycle ... Job ppd-power-saver-tune.service/start deleted to break ordering cycle
```

省电档（power-saver）下 CPU 并没有被限频，`no_turbo` / `max_perf_pct` 不变。

### 原因

旧版 unit 写了：

```ini
After=power-profiles-daemon.service
Wants=power-profiles-daemon.service
```

在本机（CachyOS + power-profiles-daemon 0.30）形成 **ordering cycle**：
`ppd-power-saver-tune → power-profiles-daemon → multi-user.target → ppd-power-saver-tune`。
systemd 为打破循环直接**删掉**这个启动任务，于是服务永远起不来，`enabled` 只是残留状态。

### 解决

仓库里的 unit 已去掉这两行（档位改用 `busctl` 轮询，服务先起也能自己等到 PPD 就绪）。
把新版装上去：

```bash
cd ~/CachyOSset
sudo cp -a /etc/systemd/system/ppd-power-saver-tune.service \
           /etc/systemd/system/ppd-power-saver-tune.service.bak.$(date +%Y%m%d-%H%M%S)
sudo install -Dm644 profile/optional/systemd/system/ppd-power-saver-tune.service \
                    /etc/systemd/system/ppd-power-saver-tune.service
sudo install -Dm755 profile/optional/local/bin/ppd-power-saver-tune.sh \
                    /usr/local/bin/ppd-power-saver-tune.sh
sudo systemctl daemon-reload
sudo systemctl enable --now ppd-power-saver-tune.service
```

### 验证

```sh
systemctl is-active ppd-power-saver-tune.service   # active
journalctl -t ppd-power-saver-tune -n 20 --no-pager
cat /sys/devices/system/cpu/intel_pstate/no_turbo /sys/devices/system/cpu/intel_pstate/max_perf_pct
```

`scripts/verify.sh` 现在会自动认出这种旧版 unit，直接报 `[✗]` 并给出修复命令。

---

## 26. VRR 显示 `disabled`，但 `monitor.kdl` 写的是 `on-demand=true`

### 症状

```sh
niri msg outputs | grep -i variable
# Variable refresh rate: supported, disabled
```

而配置里明明是：

```kdl
output "eDP-1" {
    variable-refresh-rate on-demand=true
}
```

### 原因（这不是故障）

`on-demand` 的语义是**「只在屏上出现了匹配 `variable-refresh-rate` 窗口规则的窗口时才开 VRR」**，
不是「一直开」。所以桌面上只有终端、编辑器这类不匹配规则的窗口时，
`vrr_enabled` 就是 `false`。

规则在 `rules.kdl`，匹配的是浏览器和游戏一类：

```kdl
window-rule {
    match app-id=r#"^(brave.*|zen.*|firefox.*)$"#
    variable-refresh-rate true
}
```

### 怎么确认它工作

开一个浏览器窗口（或用视频全屏），再查：

```sh
niri msg -j outputs | python3 -c "import json,sys; d=json.load(sys.stdin); [print(k, v['vrr_supported'], v['vrr_enabled']) for k,v in d.items()]"
```

`vrr_enabled` 应该变成 `true`。

### 想让 VRR 一直开

```kdl
output "eDP-1" {
    variable-refresh-rate on-demand=false
}
```

但常开 VRR 会更费电，笔记本上一般不值。

## 27. 装完重启没网 / 没蓝牙：服务 enable 被静默跳过

### 症状

`packages/base.txt` 里的 `networkmanager`、`bluez` 都装上了，但：

```sh
systemctl is-enabled NetworkManager.service   # disabled
systemctl is-enabled bluetooth.service        # disabled
```

重启后没有网络、蓝牙图标不出现，而安装日志里**看不到任何报错**。

### 原因

安装器早先用「服务名去掉 `.service`」当包名去 `pacman -Qq` 查，
查不到就 `continue` 静默跳过。但**服务名 ≠ 包名**，而且 `pacman -Qq` 区分大小写：

| 服务 | 想当然的包名 | 真实包名 |
| --- | --- | --- |
| `bluetooth.service` | `bluetooth`（不存在） | `bluez` |
| `NetworkManager.service` | `NetworkManager`（大小写不对） | `networkmanager` |

于是这两个服务永远不会被 enable，且没有任何输出提示你漏了。

### 现在的做法

判断依据换成「**unit 文件是否存在**」，与包名彻底解耦：

```bash
for svc in power-profiles-daemon.service NetworkManager.service bluetooth.service; do
    unit="/usr/lib/systemd/system/$svc"
    [ -e "$unit" ] || continue          # 没装这个包，unit 根本不存在
    ...
done
```

日志里会带上真实包名（`pacman -Qqo` 反查），dry-run 也会打印 `systemctl enable --now ...`，
不可能再出现「装了但没 enable 还没提示」。

### 已经踩了怎么修

```sh
sudo systemctl enable --now NetworkManager.service bluetooth.service
```

或者直接重放一遍（幂等）：

```sh
./install.sh --skip-packages
```

---

## 29. dotfiles 用户：回滚说成功，但配置没还原

### 症状

把 `~/.config/niri` 软链到自己的 dotfiles 仓库：

```sh
ln -sfn ~/dotfiles/niri ~/.config/niri
```

部署后想回滚，`rollback.sh` 报 `[✓] 已还原`，但 `~/dotfiles/niri/config.kdl` 里
还是部署后的新内容，原件没了。

### 原因

两处行为叠加：

1. `render_copy` / `deploy_dir` 遇到符号链接会**跟随它写**（dotfiles 用户常见布局），
   所以「覆盖」实际发生在链接目标里。
2. `tar` **默认不解引用符号链接**，归档里只存一个空壳链接：

   ```
   lrwxrwxrwx .config/niri -> /home/you/dotfiles/niri
   ```

于是备份「成功」、`backup_is_valid` 通过、`paths.txt` 齐全，但归档里
**没有一个字节的配置内容**。回滚只是把链接放回去。

### 解决

已修：`backup_paths` 遇到 `-L` 时会把 `readlink -f` 解析出的**目标路径也加进归档**：

- 目标在 `$HOME` 下 → 转相对路径
- 目标在 `$HOME` 外 → 保持绝对路径（配合 `tar -P`）
- 无法解析 → 明确 `warn`

### 验证

```sh
H=/tmp/dots; rm -rf $H; mkdir -p $H/dotfiles/niri $H/.config
echo "DOTFILES-ORIGINAL" > $H/dotfiles/niri/config.kdl
ln -sfn $H/dotfiles/niri $H/.config/niri
HOME=$H ./install.sh --skip-packages --no-nyxuri --yes

# 清单应含 dotfiles/niri
cat $H/.local/state/cachyosset/backups/*/paths.txt

# 归档里应有原件内容
tar -xzOf $H/.local/state/cachyosset/backups/*/home.tar.gz dotfiles/niri/config.kdl | head -1
#   → DOTFILES-ORIGINAL

HOME=$H ./scripts/rollback.sh latest --yes
head -1 $H/dotfiles/niri/config.kdl
#   → DOTFILES-ORIGINAL
```

`./scripts/selftest.sh` 里有对应用例。

---

## 30. 回滚后配置目录里多出一堆文件

### 症状

部署前 `~/.config/niri` 只有 1 个文件，部署后 14 个；回滚后仍是 14 个，
只是 `config.kdl` 内容恢复了。

### 原因

`rollback.sh` 只用 `tar -x` 覆盖，**不删除**备份里没有的文件。
这是刻意的：那些文件可能是你自己后来加的，自动删有风险。

### 现在的行为

回滚会明确列出来：

```
[!] 回滚只还原、不删除：另有 19 个文件是部署带进来、备份里没有的，仍留在磁盘上
   ~/.config/niri/animations.kdl
   ~/.config/niri/binds.kdl
   ...
   确认不需要的可以手工删；不确定就先留着，它们不影响已还原的配置
```

判据是把「归档成员列表」与「当前磁盘」对照，当前有、归档里没有的 = 残留（最多列 20 个）。

### 要彻底回到装之前

按提示逐个删，或者整目录重命名后再看：

```sh
mv ~/.config/niri ~/.config/niri.deployed
mv ~/.config/niri.deployed ~/.config/niri   # 确认没问题再删
```

---

## 31. 回滚报「当前状态另存失败，已中止」但不知道卡在哪

### 症状

```
[✗] 当前状态另存失败，已中止（不覆盖）
```

没有说是哪个路径。

### 原因

`paths.txt` 里记的路径如果在备份之后被你自己删了，`tar` 会因为成员不存在退 2，
整个安全备份失败。旧版只报「失败」，不说是哪个。

### 现在的行为

先过滤并点名：

```
[!] 以下路径当前已不存在，不会计入安全备份：
   .config/kitty
```

然后继续正常回滚。仍然 fail-closed（安全备份失败就不覆盖），但原因看得见。

---

## 32. `--skip-packages` 却还在编译 AUR 包

### 症状

```
./install.sh --skip-packages
```

屏幕上却在编译 `gtk-layer-shell` / `wl-clipboard` / `python-cairo` 之类。

### 原因

`--skip-packages` 原本只跳过 `phase_packages`，但 `phase_nyxuri` 里的
`nyxuri on <插件>` 会读 manifest 的 `packages` 字段**自行安装缺失的包**，
而且输出被 `>/dev/null 2>&1` 吞掉，所以只看到一行 `[✓] nyxuri on niri`。

### 为什么不能「不装包但重放配置」

两条硬约束，查过源码：

1. `upstream/nyxuri/deploy/engine.py:613-622` —— 包缺失时 `plugin_on` 直接
   返回 `missing-packages`，**整个插件不部署**。
2. `upstream/nyxuri/ui/tui.py:536-537` —— 非交互环境下
   `prompt_confirm(..., "y")` 直接返回 True，关 stdin 也拦不住装包。

nyxuri 也没有任何「跳过装包」的环境变量或参数。

### 现在的行为

`--skip-packages` 时明确不跑 `nyxuri on`：

```
[!] 跳过 nyxuri on（它会自行安装缺失的包，与 --skip-packages 矛盾）
   已保留 nyxuri CLI 链接；要重放插件配置请先装齐依赖，或不加 --skip-packages
```

`~/.local/bin/nyxuri` 链接仍会建，之后可以手工 `nyxuri on <插件>`。

---

## 33. 包清单存成 CRLF，装包全量失败

### 症状

`pacman -S` 对清单里每个包都报「目标未找到」，一个都没装上，脚本却没提示哪里不对。

### 原因

`packages/*.txt` 在 Windows 上编辑过、或从网页复制粘贴，会存成 CRLF：

```
$ cat -A packages/base.txt
fish^M$
kitty^M$
```

旧管道只处理空格和制表符，不清 `\r`，于是包名变成 `niri\r`。

### 解决

已修：`pkg_list` 先 `tr -d '\r'` 再切词，末尾用
`grep -oE '^[A-Za-z0-9@._+:-]+$'` 只保留合法包名字符（顺带清行尾空格）。

### 验证

```sh
printf 'niri\r\nkitty\r\n# 注释\r\n\r\nfish\r\n' > /tmp/t.txt
# 解析结果应为：fish kitty niri
```

---

## 34. 配置写坏了，下次登录 niri 直接黑屏

### 症状

部署后重登 niri，桌面起不来或配置报错。

### 原因

旧版流程没有落盘前校验：坏配置先写进 `~/.config/niri`，阶段 8（`verify.sh`）
才报 `[✗] niri validate 失败`。这时文件已经在那儿了。

### 现在的行为

`phase_profile` 在落盘**之前**先做预校验：把 `profile/config/niri` 渲染到临时目录，
`niri validate` 通过才继续。不通过则：

```
[✗] niri 配置预校验失败（坏配置不会写入 ~/.config/niri）：
   <niri validate 的原始输出>
   临时渲染目录保留以便排查: /tmp/xxxx/niri
```

**`~/.config/niri` 一个字节都不会被写。**

降级规则（不会因为校验不了就卡死部署）：

| 情况 | 行为 |
| --- | --- |
| `--dry-run` | 跳过 |
| 目标机没装 niri（纯配置迁移） | 跳过并提示，继续部署 |
| 渲染到临时目录失败 | 跳过（不因工具问题卡死） |
| 校验不通过 | 不落盘 + 退出码 1 |

### 已经写坏了怎么救

```sh
./scripts/rollback.sh            # 列出备份
./scripts/rollback.sh latest --yes
niri validate -c ~/.config/niri/config.kdl
```
