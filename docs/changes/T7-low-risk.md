# T7 — 低危清理

## L-2 `DEPLOY_ERRORS` 是死代码 → 改为真被读取

原来 `deploy_error()` 累加计数，全仓没有任何读取点。现在 `phase_profile` 末尾做交叉校验：

```bash
if [ "${DEPLOY_ERRORS:-0}" -gt "$failed" ]; then
    failed="$DEPLOY_ERRORS"
fi
```

局部 `failed` 只统计 `deploy_dir`/`render_copy` 的返回码；`DEPLOY_ERRORS` 覆盖底层所有写盘失败。
两者取大，避免「某条失败路径没被计数」导致假成功。

## L-4 `verify.sh` 头注释与实现不符

注释原写「全部通过退出 0，有告警退出 1」，实际是纯告警退 0。实现是对的，改注释：

```
# 退出码：有 [✗] 硬失败 → 1；只有 [!] 告警 → 0；全通过 → 0。
```

## F-6 `rollback.sh` 死分支

```bash
*/*) BK="$BACKUP_ROOT/$target" ;;
*)   BK="$BACKUP_ROOT/$target" ;;   # 与上一支完全相同
```

合并为两支：绝对路径直接用，其余拼到备份根下。

## F-7 三项

1. **硬编码分辨率**：`summary` 里的 `mode 2560x1600@60.001` 是模板仓库，换机器就错。
   改成先查再改：
   ```
   niri msg outputs | grep -E 'Output|Current mode|Available modes'
   niri msg output "<连接器名>" mode <模式>
   ```
2. **`confirm_plan` 路径表与实际不符**：原来手写死一串，漏了 fastfetch/nyxuri/
   xdg-desktop-portal。改成直接引用 `BACKUP_TARGETS` 数组，可选组件另列一行。
3. **`.config/zed` 备份了但 zed 插件默认不部署**：main 上本来就没这条（只在未合并的
   43655ab 里有），合并时注意不要带进来。

## F-5 dry-run 下打印空命令名

`ensure_aur_helper` 在 dry-run 里「假装装好」并 `return 0`，但 `aur_helper()` 仍返回空，
于是打印出命令名为空的畸形行：

```
[dry-run]  -S --needed --noconfirm rime-ice-git
```

修法：`helper` 为空时区分 dry-run 与非 dry-run：

- dry-run → `[dry-run] <清单>: 将会用 AUR 助手安装 <包>（助手尚未安装，实际会先装 paru）`
- 非 dry-run → `phase_fail "AUR 助手不可用"` 并返回 1

## 验证

```
selftest: 21 项全过
真机 ./scripts/verify.sh: exit 0，1 项已知告警（ToDesk 自启失败）
dry-run AUR 场景输出：将会用 AUR 助手安装 fake-aur-pkg（助手尚未安装，实际会先装 paru）
```
