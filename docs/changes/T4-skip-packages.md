# T4 — `--skip-packages` 名不副实（M-1）

## 问题

`--skip-packages` 只让 `phase_packages` 提前 return，但 `phase_nyxuri` 里的
`nyxuri on <插件>` 会读 manifest 的 `packages` 字段**自行安装缺失的包**，
而且 stdout/stderr 全被 `>/dev/null 2>&1` 吞掉。

实测（AUR 助手打桩记录）：

```
[paru] -S --needed --noconfirm gtk-layer-shell wl-clipboard python-cairo
[paru] -S --needed --noconfirm adw-gtk-theme
[paru] -S --needed --noconfirm xdg-desktop-portal
```

用户明确说了「只重放配置」，实际仍在编译 AUR 包，屏幕上只有一行 `[✓] nyxuri on niri`。

## 调查：能不能「只重放配置、不装包」

不能。两条硬约束：

1. `upstream/nyxuri/deploy/engine.py:613-622` —— 包缺失时 `plugin_on` 直接
   `Step(uid, False, "missing-packages: ...")`，**整个插件不部署**。
   所以缺包时「不装包但重放配置」在逻辑上不存在。
2. 关 stdin 也拦不住。`upstream/nyxuri/ui/tui.py:536-537`：

   ```python
   fd = stdin_fd()
   if fd is None:
       return default.lower().startswith("y")   # 默认值是 "y"
   ```

   非交互环境下 `prompt_confirm("cli_confirm_install", "y")` 直接返回 True。

nyxuri 也没有任何「跳过装包」的环境变量或命令行参数（已 grep 确认）。

## 改法

`--skip-packages` 时**明确不跑 `nyxuri on`**，并说明原因与补救方式：

```
[!] 跳过 nyxuri on（它会自行安装缺失的包，与 --skip-packages 矛盾）
   已保留 nyxuri CLI 链接；要重放插件配置请先装齐依赖，或不加 --skip-packages
```

`~/.local/bin/nyxuri` 链接仍然创建（后续可手工 `nyxuri on <插件>`）。
README 两处措辞同步改掉。

## 验证

```
[✓] --skip-packages 不跑 nyxuri on（不会偷偷装 AUR 包）
```

用例断言三件事：桩 nyxuri **未被调用**、日志里**有**跳过说明、CLI 链接**仍在**。

不加 `--skip-packages` 时行为不变：dry-run 计划里仍有 8 条 `nyxuri on`。
