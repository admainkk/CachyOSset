# T2 — 符号链接备份空洞（P0）

## 问题（三份独立审计都命中，是本项目唯一真丢数据的路径）

dotfiles 用户常把 `~/.config/niri` 软链到自己的 dotfiles 仓库。而：

- `render_copy` / `deploy_dir` 会**跟随链接写穿**到目标（代码里还专门 note 了「写入其目标」）
- `backup_paths` 的 `tar` **默认不解引用符号链接**，归档里只存一个空壳链接

于是形成最坏组合：备份「成功」、`backup_is_valid` 通过、`paths.txt` 齐全，
但归档里**没有一个字节的配置内容**。回滚只是把链接放回去，链接里的文件
仍是覆盖后的新版本 —— 原件永久丢失，且无任何提示。

这直接违反铁律 4「备份失败就不许覆盖」：这里备份没失败，但内容无效，铁律被绕过。

## 复现（修前实测）

```sh
H=/tmp/p0; mkdir -p $H/dotfiles/niri $H/.config
echo "DOTFILES-ORIGINAL" > $H/dotfiles/niri/config.kdl
ln -sfn $H/dotfiles/niri $H/.config/niri
HOME=$H ./install.sh --skip-packages --no-nyxuri --yes

# 部署后
head -1 $H/dotfiles/niri/config.kdl
#   → "// 引入由 nwg-displays 生成的显示器配置"   （原件已被覆盖）

tar -tzvf $H/.local/state/cachyosset/backups/*/home.tar.gz
#   → lrwxrwxrwx .config/niri -> /tmp/p0/dotfiles/niri
#     只有链接，没有内容

tar -xzOf $H/.local/state/cachyosset/backups/*/home.tar.gz dotfiles/niri/config.kdl
#   → （空）
```

## 改法

`backup_paths` 遍历目标时，遇到符号链接就把 `readlink -f` 解析出的**目标路径也加进归档**：

- 目标在 `$HOME` 下 → 转成相对路径
- 目标在 `$HOME` 外 → 保持绝对路径（配合 T1 引入的 `tar -P`）
- 无法解析 → 明确 `warn`，不静默

并做去重（链接与目标可能重叠，同名目录会重复打包）。

### 一个必须绕开的 shell 坑

去重**不能**写成 `existing=("${uniq[@]:-}")`：数组为空时它会展开出**一个空字符串元素**，
让后面 `[ "${#existing[@]}" -eq 0 ]` 判断失效，进而拿空路径去 `tar` 而中止安装。
已改为 `existing=()` + 判非空再赋值。

（同一模式在 `prune_backups` / `cleanup_tmp_files` 里也有，但后面紧跟 `[ -n "$x" ]` 兜住了，
属同类隐患、当前不炸。）

## 验证

```
[✓] 符号链接：备份含目标内容，回滚能还原原件（P0）
```

手工复核：

| 检查 | 修前 | 修后 |
| --- | --- | --- |
| `paths.txt` | `.config/niri` | `.config/niri` + `dotfiles/niri` |
| 归档含 `dotfiles/niri/config.kdl` | ❌ 无 | ✅ `DOTFILES-ORIGINAL` |
| 回滚后目标首行 | 覆盖后的新内容 | ✅ `DOTFILES-ORIGINAL` |
