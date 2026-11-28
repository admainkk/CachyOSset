# T6 — P2 四项清理

## 1. HOME 末尾斜杠导致双斜杠

`HOME=/tmp/x/` 时渲染出 `/tmp/x//.config/niri`，日志里剥前缀也失效（显示全长路径）。

修法：在 preflight 之后归一化，保留根目录 `/` 例外：

```bash
while [ "${#HOME}" -gt 1 ] && [ "${HOME%/}" != "$HOME" ]; do HOME="${HOME%/}"; done
```

验证：`HOME=/tmp/t6a/` → 渲染结果 `/tmp/t6a`，无双斜杠目录。

## 2. 服务 enable 逻辑被 `--skip-packages` 一起跳过

`phase_packages` 开头 `SKIP_PACKAGES=1 → return 0`，而
`power-profiles-daemon` / `NetworkManager` / `bluetooth` 的 enable 逻辑
写在同一函数末尾，于是整块被跳过。

「装包」和「启用已装服务」是两件事：用户重放配置时仍然需要 NetworkManager 是启用的。

修法：抽出 `phase_system_services()` 独立成阶段 2，`main` 里在 `phase_packages`
之后无条件调用。

## 3. 备份漏了 `.local/share/fcitx5/themes`

`profile/config/noctalia/noctalia-config.toml:217-228` 的 nyxmellow 主题模板把
`output_path` 指到 `~/.local/share/fcitx5/themes/nyxmellow/`。该路径不在
`~/.config` 下，备份名单覆盖不到。

修法：加入 `BACKUP_TARGETS_FCITX5`（仅 `--with-fcitx5` 时纳入）。

## 4. rollback 安全备份失败不报路径

已在 T3 一并处理：过滤已不存在路径并点名打印。

## 附带：阶段编号统一

原来注释是 `1/2/4/4/5/6`、日志是 `x/7`，两套编号互相矛盾。现统一为 8 个阶段，
注释与日志一致：

| 编号 | 阶段 |
| --- | --- |
| 1 | 系统包 |
| 2 | 基础系统服务 |
| 3 | 备份 |
| 4 | Nyxuri 配置部署 |
| 5 | 本机配置覆盖 |
| 6 | 用户级服务 |
| 7 | CPU 省电限频（可选） |
| 8 | 校验 |

## 验证

```
[✓] 家目录路径已全部渲染为 /tmp/t6a      （HOME 带尾斜杠时）
[✓] 清单含 .local/share/fcitx5/themes   （--with-fcitx5 时）
[✓] 归档中 fcitx5/themes 条目数 = 3
selftest: 21 项全过
```
