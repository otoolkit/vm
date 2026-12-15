#!/usr/bin/env bash
#
# vmToolbox 交互菜单引擎（可扩展）。
#
# 用法分两步：
#   1. 注册：menu_add "分组" "菜单项标题" "要执行的命令行"
#      - commands/menu.sh 注册内置菜单项
#      - plugins/*.sh 里同样可以调 menu_add —— 这就是扩展点
#   2. 运行：menu_run（主循环：选分组 → 选动作 → 执行 → 回到主菜单）
#
# 命令行以「本工程入口 + 子命令」形式注册（如 "vmtoolbox backup all"），
# 由 menu_run 在工程内解析执行。注册源都是本机代码（commands/ 与 plugins/），
# 信任级别与 source 相同，因此执行时按注册串分词后直接调用，不额外起 shell。
#
# 约定：Bash 3.2 兼容；出参 printf -v；stdout 给菜单界面本身（它就是交互数据）。

# 注册表（平行数组；Bash 3.2 没有关联数组）
MENU_REG_GROUP=()
MENU_REG_TITLE=()
MENU_REG_CMD=()

# menu_add GROUP TITLE CMDLINE... —— 注册一个菜单项；CMDLINE 剩余参数会拼成一条命令行
menu_add() {
  local _vmx_group=${1:-} _vmx_title=${2:-} _vmx_cmd="" _vmx_x="" _vmx_first=1
  if [ -z "$_vmx_group" ] || [ -z "$_vmx_title" ]; then
    log_error "menu_add 需要 GROUP TITLE CMD..."
    return "$SK_USAGE"
  fi
  shift 2
  for _vmx_x in "$@"; do
    if [ "$_vmx_first" -eq 1 ]; then
      _vmx_cmd="$_vmx_x"
      _vmx_first=0
    else
      _vmx_cmd="$_vmx_cmd $_vmx_x"
    fi
  done
  if [ -z "$_vmx_cmd" ]; then
    log_error "menu_add 缺命令行: $_vmx_title"
    return "$SK_USAGE"
  fi
  MENU_REG_GROUP[${#MENU_REG_GROUP[@]}]="$_vmx_group"
  MENU_REG_TITLE[${#MENU_REG_TITLE[@]}]="$_vmx_title"
  MENU_REG_CMD[${#MENU_REG_CMD[@]}]="$_vmx_cmd"
  return 0
}

# menu_clear —— 清空注册表（测试用）
menu_clear() {
  MENU_REG_GROUP=()
  MENU_REG_TITLE=()
  MENU_REG_CMD=()
  return 0
}

# _menu_groups —— 去重后的分组名，按首次注册顺序，每行一个
_menu_groups() {
  local _vmx_i=0 _vmx_g="" _vmx_seen=""
  while [ "$_vmx_i" -lt "${#MENU_REG_GROUP[@]}" ]; do
    _vmx_g="${MENU_REG_GROUP[$_vmx_i]}"
    case "$_vmx_seen" in
      *"|$_vmx_g|"*) ;;
      *)
        _vmx_seen="$_vmx_seen|$_vmx_g|"
        printf '%s\n' "$_vmx_g"
        ;;
    esac
    _vmx_i=$((_vmx_i + 1))
  done
  return 0
}

# _menu_titles_of GROUP —— 该分组下菜单项标题，每行一个
_menu_titles_of() {
  local _vmx_want=${1:-} _vmx_i=0
  while [ "$_vmx_i" -lt "${#MENU_REG_GROUP[@]}" ]; do
    if [ "${MENU_REG_GROUP[$_vmx_i]}" = "$_vmx_want" ]; then
      printf '%s\n' "${MENU_REG_TITLE[$_vmx_i]}"
    fi
    _vmx_i=$((_vmx_i + 1))
  done
  return 0
}

# _menu_cmd_of GROUP TITLE —— 该菜单项对应的命令行（stdout）
_menu_cmd_of() {
  local _vmx_want_g=${1:-} _vmx_want_t=${2:-} _vmx_i=0
  while [ "$_vmx_i" -lt "${#MENU_REG_GROUP[@]}" ]; do
    if [ "${MENU_REG_GROUP[$_vmx_i]}" = "$_vmx_want_g" ] &&
      [ "${MENU_REG_TITLE[$_vmx_i]}" = "$_vmx_want_t" ]; then
      printf '%s\n' "${MENU_REG_CMD[$_vmx_i]}"
      return 0
    fi
    _vmx_i=$((_vmx_i + 1))
  done
  return 1
}

# _menu_pick VAR PROMPT COUNT LINES [KEYWORDS] —— 从 LINES 里选一项写进 VAR
# （支持序号或原文；KEYWORDS 是竖线分隔的额外关键字，如 "q|quit"，命中就原样写入）
_menu_pick() {
  local _vmx_tgt=${1:-} _vmx_prompt=${2:-} _vmx_count=${3:-} _vmx_lines=${4:-} _vmx_keys=${5:-}
  local _vmx_ans="" _vmx_one="" _vmx_tries=0
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  while [ "$_vmx_tries" -lt 3 ]; do
    _vmx_tries=$((_vmx_tries + 1))
    # 注意：不能写成 `if ! ask ...; then return $?; fi` —— `!` 之后的 $? 是 0，
    # 失败会被吞成成功（EOF 时菜单不退出反而继续跑，issue#2）。
    ask _vmx_ans "$_vmx_prompt" "" "" || return $?
    if [ -z "$_vmx_ans" ]; then
      log_warn "请选择一个编号"
      continue
    fi
    # 额外关键字（q / b 之类）原样放行，由调用方解释
    if [ -n "$_vmx_keys" ]; then
      case "|$_vmx_keys|" in
        *"|$_vmx_ans|"*)
          _vm_out "$1" "$_vmx_ans"
          return 0
          ;;
      esac
    fi
    # 直接输入了原文
    if printf '%s\n' "$_vmx_lines" | vm_have_line "$_vmx_ans"; then
      _vm_out "$1" "$_vmx_ans"
      return 0
    fi
    # 输入了编号
    if vm_is_number "$_vmx_ans" && [ "$_vmx_ans" -ge 1 ] && [ "$_vmx_ans" -le "$_vmx_count" ]; then
      _vmx_one=$(printf '%s\n' "$_vmx_lines" | sed -n "${_vmx_ans}p")
      if [ -n "$_vmx_one" ]; then
        _vm_out "$1" "$_vmx_one"
        return 0
      fi
    fi
    log_warn "无效选择: $_vmx_ans"
  done
  return "$SK_USAGE"
}

# _menu_is_risky CMDLINE —— 交互菜单里跑之前值得再确认一次的动作
# （破坏性动作本身还有 --apply 二次闸；这里拦的是「立即生效且有副作用」的）
_menu_is_risky() {
  # 只拦「命令自身不做二次确认」的立即生效动作；带 --apply / upgrade apply /
  # vm delete 等危险命令已在命令内 vm_confirm_dangerous，菜单再问会双重确认。
  case " ${1:-} " in
    *" exec "*) return 0 ;;
    *" vm shutdown "* | *" vm reboot "*) return 0 ;;
  esac
  return 1
}

# _menu_run_cmd CMDLINE —— 执行注册进来的命令行（信任源见文件头）
# 行首的 vmtoolbox 解析成工程入口：菜单项不必依赖 PATH 上装了 vmtoolbox。
_menu_run_cmd() {
  local _vmx_cmdline=${1:-} _vmx_rc=0
  if [ -z "$_vmx_cmdline" ]; then
    return "$SK_USAGE"
  fi
  case "$_vmx_cmdline" in
    vmtoolbox | vmtoolbox\ *)
      _vmx_cmdline="$VTB_ROOT/bin/vmtoolbox${_vmx_cmdline#vmtoolbox}"
      ;;
  esac

  # 风险动作：TTY 下先问一次（脚本/CI 非交互不问，由命令自身的 --apply 把关）
  if _menu_is_risky "$_vmx_cmdline" &&
    [ -t 0 ] && [ "${SHELLKIT_NONINTERACTIVE:-0}" != "1" ]; then
    printf '\n'
    log_warn "该动作有副作用: $_vmx_cmdline"
    if ! confirm "确认执行？" "n"; then
      log_info "已取消"
      return 0
    fi
    printf '\n'
  fi

  log_info "执行: $_vmx_cmdline"
  # shellcheck disable=SC2086
  eval "$_vmx_cmdline" || _vmx_rc=$?
  if [ "$_vmx_rc" -ne 0 ]; then
    log_warn "命令返回 $_vmx_rc"
  fi
  return "$_vmx_rc"
}

# menu_run —— 交互主循环；q 退出。stdin 不是终端时返回 SK_PRECOND。
menu_run() {
  local _vmx_groups="" _vmx_group="" _vmx_gcount=0
  local _vmx_items="" _vmx_item="" _vmx_icount=0 _vmx_cmd="" _vmx_pick=""

  if [ ! -t 0 ]; then
    log_error "交互菜单需要终端（stdin 不是 tty）；请直接用子命令，如: vmtoolbox health all"
    return "$SK_PRECOND"
  fi

  if [ "${#MENU_REG_CMD[@]}" -eq 0 ]; then
    log_error "菜单是空的（没有菜单项注册）"
    return "$SK_ERR"
  fi

  while :; do
    _vmx_groups=$(_menu_groups)
    _vmx_gcount=$(printf '%s\n' "$_vmx_groups" | vm_count_lines)

    printf '\n'
    log_section "vmToolbox 交互菜单"
    _vmx_pick=0
    while IFS= read -r _vmx_group || [ -n "$_vmx_group" ]; do
      [ -n "$_vmx_group" ] || continue
      _vmx_pick=$((_vmx_pick + 1))
      printf '  %2d) %s\n' "$_vmx_pick" "$_vmx_group"
    done <<EOF
$_vmx_groups
EOF
    printf '   q) 退出\n'

    _menu_pick _vmx_group "选择分组（编号或名称）" "$_vmx_gcount" "$_vmx_groups" "q|Q|quit|exit" || return $?
    case "$_vmx_group" in
      q | Q | quit | exit)
        log_info "再见"
        return 0
        ;;
    esac

    _vmx_items=$(_menu_titles_of "$_vmx_group")
    _vmx_icount=$(printf '%s\n' "$_vmx_items" | vm_count_lines)
    if [ "$_vmx_icount" -eq 0 ]; then
      log_warn "分组「${_vmx_group}」没有动作"
      continue
    fi

    printf '\n'
    printf '%s\n' "── $_vmx_group ──"
    _vmx_pick=0
    while IFS= read -r _vmx_item || [ -n "$_vmx_item" ]; do
      [ -n "$_vmx_item" ] || continue
      _vmx_pick=$((_vmx_pick + 1))
      printf '  %2d) %s\n' "$_vmx_pick" "$_vmx_item"
    done <<EOF
$_vmx_items
EOF
    printf '   b) 返回上级\n'

    _menu_pick _vmx_item "选择动作（编号或名称）" "$_vmx_icount" "$_vmx_items" "b|B|back" || return $?
    case "$_vmx_item" in
      b | B | back)
        continue
        ;;
    esac

    if ! _vmx_cmd=$(_menu_cmd_of "$_vmx_group" "$_vmx_item"); then
      log_warn "找不到菜单项: $_vmx_group / $_vmx_item"
      continue
    fi

    printf '\n'
    _menu_run_cmd "$_vmx_cmd" || true
  done
}
