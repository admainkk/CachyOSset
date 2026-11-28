# T5 — 包清单 CRLF 导致装包静默全量失败（M-3）

## 问题

`pkg_list` 的管道只处理空格和制表符：

```bash
grep -vE '^\s*(#|$)' "$f" | tr -s ' \t' '\n' | grep -v '^$' | sort -u
```

不清 `\r`。仓库在 Windows 上编辑过一次，或从网页复制粘贴，清单就会存成 CRLF：

```
$ cat -A packages/base.txt
fish^M$
kitty^M$
niri^M$
```

于是 `pacman -S 'niri\r'` 找不到包 —— 整个清单全量失败。

## 改法

```bash
tr -d '\r' < "$f" \
    | grep -vE '^[[:space:]]*(#|$)' \
    | tr -s '[:space:]' '\n' \
    | grep -vE '^$' \
    | grep -oE '^[A-Za-z0-9@._+:-]+$' \
    | sort -u
```

两处改动：
1. `tr -d '\r'` **在切词之前**执行
2. 末尾加 `grep -oE '^[A-Za-z0-9@._+:-]+$'`，只保留合法包名字符，顺带清掉行尾空格与不可见字符

## 验证

```
[✓] 包清单 CRLF/行尾空格被清理
```

用 `niri\r\nkitty\r\n# 注释\r\n\r\nfish\r\n  base-devel  \r\n` 输入，解析结果：

```
base-devel fish kitty niri
```

（`cat -A` 确认无 `^M`、无行尾空格）

并核对现有 9 个清单文件，新旧解析结果**逐一致**（41/3/2/11/2/1/6/7/2），无回归。
