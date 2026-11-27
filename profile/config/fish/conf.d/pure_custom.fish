# ==============================================================================
# pure prompt 美化 —— 配色对齐 kitty themes/noctalia.conf
# 位置: ~/.config/fish/conf.d/pure_custom.fish
# 说明: 用 set -g 覆盖 pure 的 universal 默认值, 优先级 global > universal, 生效。
#      想还原删掉本文件即可。
# ==============================================================================

# ---------- 基础配色 ----------
set -g pure_color_primary        '#95d1d2'   # 主色: 当前目录、k8s namespace (青绿)
set -g pure_color_info           '#d2beee'   # 信息色: git 待推送/拉取 (淡紫)
set -g pure_color_mute           '#899292'   # 弱化色: at/耗时/git 分支 (灰)
set -g pure_color_success        '#95d1d2'   # 成功时提示符符号 (青绿)
set -g pure_color_danger         '#ffb4ab'   # 失败时提示符符号 / 退出码 (红)
set -g pure_color_warning        '#b4cbcb'   # 警告、命令耗时 (淡青)
set -g pure_color_light          '#e1e3e2'   # 高亮 (近白)
set -g pure_color_normal         normal
set -g pure_color_dark           '#3f4848'

# ---------- 提示符符号 ----------
set -g pure_symbol_prompt        '❯'
set -g pure_symbol_reverse_prompt '❮'         # vi 普通模式

# ---------- 当前目录 ----------
# 目录名缩写长度, 0 = 完整, 1 = 每个目录只留 1 个字符 (~/d/m/手c/顺滑光标)
set -g pure_shorten_prompt_current_directory_length 0
# 只保留路径最后 N 层, -1 = 全部
set -g pure_truncate_prompt_current_directory_keeps -1
set -g pure_begin_prompt_with_current_directory true

# ---------- Git ----------
set -g pure_enable_git true
set -g pure_symbol_git_dirty '✚'               # 有改动标记, 默认 '*'
set -g pure_symbol_git_unpulled_commits '⇣'
set -g pure_symbol_git_unpushed_commits '⇡'
set -g pure_symbol_git_stash '≡'
set -g pure_show_numbered_git_indicator false  # true 时用数字显示 ahead/behind 数量

# ---------- 命令耗时 (仅超过阈值才显示) ----------
set -g pure_threshold_command_duration 3      # 秒; 默认 5
set -g pure_show_subsecond_command_duration false

# ---------- 退出码 (失败时在提示符前显示 |1|) ----------
set -g pure_show_exit_status true
set -g pure_symbol_exit_status_prefix '|'
set -g pure_symbol_exit_status_separator '|'
set -g pure_convert_exit_status_to_signal false

# ---------- 系统时间 (默认关, 想开改 true) ----------
set -g pure_show_system_time false
set -g pure_system_time_format '+%H:%M'

# ---------- 单行紧凑模式 (提示符与输入同行, 省一行) ----------
set -g pure_enable_single_line_prompt false

# ---------- 其它 ----------
set -g pure_show_jobs false
set -g pure_enable_container_detection true
set -g pure_symbol_container_prefix '📦'
set -g pure_show_prefix_root_prompt true
set -g pure_symbol_prefix_root_prompt '#'
set -g pure_check_for_new_release false
