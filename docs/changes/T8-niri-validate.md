# T8 — 落盘前 niri validate（F-4，带降级）

## 问题

全流程没有 `niri validate`，校验只在阶段 8（`verify.sh`）做。也就是说：

**配置先写进 `~/.config/niri`，写完了才被告知有问题。**

实测：往 `profile/config/niri/config.kdl` 追加 `this is not kdl {{{`，
部署照样把它写进 `~/.config/niri/config.kdl`，阶段 8 才 `[✗] niri validate 失败`。
用户下次重登 niri 会直接读到坏配置（虽有备份可救，但要用户自己想到回滚）。

## 改法

新增 `precheck_niri_config()`，在 `phase_profile` **落盘之前**跑：

1. 把 `profile/config/niri` 渲染到 `mktemp -d` 临时目录
2. `niri validate -c <tmp>/niri/config.kdl`
3. 不通过 → `phase_fail` 并返回 1，**`~/.config/niri` 一个字节都不写**
4. 临时目录保留在日志里，方便排查

### 降级（这是关键，不能因为校验失败就卡死部署）

| 情况 | 行为 |
| --- | --- |
| `--dry-run` | 跳过（dry-run 本来就不写临时目录） |
| 未安装 niri（纯配置迁移） | `warn` 后**跳过校验，继续部署**，并提示落盘后自己验证 |
| 渲染到临时目录失败 | `warn` 后跳过校验（不因工具问题卡死） |
| 校验不通过 | `phase_fail` + 不落盘 + 退出码 1 |

### 一个细节

`effects.kdl` 是运行时符号链接（→ `effects_normal.kdl` / `effects_eyecare.kdl`），
渲染时按 `deploy_dir` 的规则会跟随链接。临时目录里没有它指向的文件，
所以补一个指向 `effects_normal.kdl` 的链接，保证 `validate` 有东西可读。

## 验证

```
[✓] niri 预校验：坏配置被拦在落盘前（~/.config/niri 未创建）
```

手工复核：

| 场景 | 结果 |
| --- | --- |
| 正常配置 | `[✓] niri 配置预校验通过`，55 文件落盘，exit 0 |
| 坏配置 `this is not kdl {{{` | `[✗] 预校验失败`，`~/.config/niri` **不存在**，exit 1 |
| 目标机无 niri | `[!] 未安装 niri，跳过配置预校验`，55 文件正常落盘，exit 0 |

（测试中曾出现一次假阳性：最小 PATH 里漏了 `readlink`，导致 `effects.kdl`
符号链接创建失败被计为写盘错误。补上 `readlink` 后恢复正常，确认不是代码问题。）
