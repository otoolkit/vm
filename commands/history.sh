#!/usr/bin/env bash
#
# history 子命令：操作历史（谁在什么时候对哪台 VM 做了什么）。
# 数据来自 vm_state_dir/history.log，由各命令成功后 vm_history_add 追加。
# 动作：默认列出（可过滤）；--tail 控制条数。

cmd_history() {
  local __name="" __tail="" __file="" __line="" __n=0
  local __ts="" __op="" __vm="" __detail=""

  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __tail --tail -t 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __tail=${__tail:-30}
  vm_req_num "--tail" "$__tail" 1 1000 || return $?

  vm_history_file __file
  if [ ! -f "$__file" ]; then
    log_info "还没有操作历史（${__file}）"
    printf 'total=0\n'
    return 0
  fi

  # 过滤 + 倒序（新的在前）；bash 3.2 无 mapfile，用临时数组
  local -a __rows=()
  while IFS='|' read -r __ts __op __vm __detail || [ -n "$__ts" ]; do
    [ -n "$__ts" ] || continue
    if [ -n "$__name" ] && [ "$__vm" != "$__name" ]; then
      continue
    fi
    __rows[${#__rows[@]}]="$__ts|$__op|$__vm|$__detail"
  done <"$__file"

  local __i=$((${#__rows[@]} - 1)) __shown=0
  printf '%-19s %-16s %-16s %s\n' "TIME" "OP" "VM" "DETAIL"
  while [ "$__i" -ge 0 ] && [ "$__shown" -lt "$__tail" ]; do
    __line="${__rows[$__i]}"
    __i=$((__i - 1))
    __shown=$((__shown + 1))
    IFS='|' read -r __ts __op __vm __detail <<<"$__line"
    printf '%-19s %-16s %-16s %s\n' "$__ts" "$__op" "${__vm:--}" "${__detail:--}"
  done
  printf 'shown=%s total=%s\n' "$__shown" "${#__rows[@]}"
  return 0
}

cli_cmd history "操作历史（创建/删除/备份/快照…，按 VM 过滤）" "history [-n VM] [-t N]"
