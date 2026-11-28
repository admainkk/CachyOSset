# T1 — 备份名单补全

## 问题

`BACKUP_TARGETS` 漏了两类 nyxuri 会写的路径，导致「有备份可回滚」是假的：

| 漏的路径 | 谁写 | 后果 |
| --- | --- | --- |
| `.config/fcitx5-rime` | nyxuri 的 `fcitx5-rime` 插件 | 原有 rime 方案/自造词被覆盖，无法回滚 |
| `xdg:PICTURES/Wallpapers`（中文 locale = `~/图片/Wallpapers`） | nyxuri 的 `wallpapers` 插件 | 用户自己的壁纸被覆盖，无法回滚 |

同时名单里有一条 `.config/fcitx5` 是摆设——`profile/` 里没有 fcitx5 目录，该路径无人写入。

## 改法

1. `BACKUP_TARGETS` 删掉误写的 `.config/fcitx5`，逐条按 `upstream/plugins/*/manifest.toml` 核对后重写，并加注释标明每个插件的落点。
2. 新增 `BACKUP_TARGETS_FCITX5=(.config/fcitx5 .config/fcitx5-rime)`，**仅在 `--with-fcitx5` 时**纳入。
3. 新增 `wallpaper_target()`，**仅在 `--with-wallpapers` 时**纳入。
4. `backup_paths` 支持绝对路径（XDG 目录可能在 `$HOME` 外），`tar` 加 `-P` 保留绝对名；`rollback.sh` 的打包与解包同步加 `-P`。dry-run 的打印也同步加 `-P`，否则 dry-run 计划与实际命令不一致。
5. `paths.txt` 改为 `umask 077` 写入（原来 644，与「别让同机其他用户读」的注释矛盾）。

### 一个真坑：`xdg-user-dir` 在没配置时返回 `$HOME` 本身

没有 `~/.config/user-dirs.dirs` 时：

```
$ HOME=/tmp/x xdg-user-dir PICTURES
/tmp/x
```

直接拼接会得到 `/Wallpapers` 这种垃圾路径。已按 nyxuri 上游（`system/env.py:get_xdg_user_dir`）同样的逻辑回退到 `$HOME/Pictures`。

## 验证

```
[✓] 备份名单覆盖可选组件（fcitx5-rime / 壁纸）且清单 600
[✓] 未开可选组件时不无谓放大备份
```

外加手工验证：

| 场景 | 结果 |
| --- | --- |
| `--with-fcitx5` + 预置 `.config/fcitx5-rime/x.yaml` | 归档含 `.config/fcitx5-rime/x.yaml` |
| `--with-wallpapers` + 预置 `Pictures/Wallpapers/mine.jpg` | 归档含 `Pictures/Wallpapers/mine.jpg` |
| 都不带 | `paths.txt` 只有 `.config/niri` |
| 权限 | `paths.txt` 600、`home.tar.gz` 600 |

## 未做（留给后续任务）

- 符号链接解引用（T2）
- 回滚残留提示（T3）
