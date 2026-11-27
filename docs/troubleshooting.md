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
