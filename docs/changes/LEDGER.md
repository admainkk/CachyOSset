# 改动台账 / 文件锁登记

> 规则见仓库根目录 `AGENTS.md` 第一节。
> **动手前先在这里认领文件；锁被占用就等，不许并行改同一个文件。**

## 进行中（持有文件锁）

| 任务 ID | 持有者 | 文件 | 起始时间 | 说明 |
| --- | --- | --- | --- | --- |

## 已完成

| 任务 ID | 完成时间 | commit | 文件 | 摘要 |
| --- | --- | --- | --- | --- |
| T0-git-consolidate | 2026-11-28 | — | — | main 已含「备份前移」；`43655ab`/`f532802` 由 T1 在 main 上重做，不直接 cherry-pick（改同一段会冲突） |
| T9-docs | 2026-11-28 | （本任务 commit） | `README.md` `docs/troubleshooting.md` | 阶段表对齐 8 阶段 + 补第 29~34 节 |
| T8-niri-validate | 2026-11-28 | eabf8cf | `install.sh` `scripts/selftest.sh` | 落盘前 niri validate（带降级） |
| T7-low-risk | 2026-11-28 | b2ae4b9 | `install.sh` `scripts/verify.sh` `scripts/rollback.sh` `scripts/lib.sh` | DEPLOY_ERRORS 交叉校验 / verify 注释 / 死分支 / 硬编码分辨率 / dry-run 空命令名 |
| T6-p2-cleanups | 2026-11-28 | 3afda1a | `install.sh` `scripts/rollback.sh` | HOME 归一化 / 服务 enable 独立阶段 / fcitx5 主题进备份 / 阶段编号统一 |
| T5-pkglist-crlf | 2026-11-28 | 0891fc2 | `install.sh` `scripts/selftest.sh` | 包清单清 CRLF/行尾空格 |
| T4-skip-packages | 2026-11-28 | deea3c3 | `install.sh` `README.md` `scripts/selftest.sh` | --skip-packages 不再跑 nyxuri on |
| T3-rollback-leftover | 2026-11-28 | 776b05a | `scripts/rollback.sh` `scripts/selftest.sh` | P1 残留提示 + P2-4 容忍已删除路径 |
| T2-symlink-backup | 2026-11-28 | 520188d | `scripts/lib.sh` `scripts/selftest.sh` | P0：符号链接目标内容也进备份，回滚能还原 |
| T1-backup-manifest | 2026-11-28 | 9fc5df1 | `install.sh` `scripts/lib.sh` `scripts/rollback.sh` `scripts/selftest.sh` | 备份名单补全：fcitx5-rime / 壁纸 / 绝对路径 + `-P` / paths.txt 600 |

## 排队中（等锁）

| 任务 ID | 等待的文件 | 备注 |
| --- | --- | --- |

## 历史说明

- `43655ab`（壁纸进备份）与 `f532802`（fcitx5-rime 路径修正）是**未被合入 main 的修复**，
  留在 `fix/backup-order` 分支上。它们与 main 的 `phase_backup()` 改同一段，
  直接 merge 会冲突 3 个文件。因此由 T1 在 main 上**重做一遍**，做完这两个分支即可删除。
- 曾发生过的冲突事故：多个会话/子代理同时改 `install.sh`，导致工作区出现
  `<<<<<<< HEAD` 冲突标记且被误提交前就进入未完成 merge 状态。本台账就是为了根治这个。
