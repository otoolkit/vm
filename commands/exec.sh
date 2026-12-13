#!/usr/bin/env bash
#
# exec 子命令：在客户机里执行命令（SSH）。
# 用法：vmtoolbox exec -n <vm> -- <命令...>；--all 跑全部运行中的虚拟机。

cmd_exec() {
  local __name="" __all="" __user="" __tmo=""
  local __cmd="" __ip="" __key="" __opts="" __rc=0 __n=0

  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __all --all
  cli_opt __user --user -u 1
  cli_opt __tmo --timeout "" 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __cmd="${SK_OPTS_LEFT[*]:-}"
  if [ -z "$__cmd" ]; then
    log_error "缺少要执行的命令（用法: exec -n <vm> -- <命令...>）"
    return "$SK_USAGE"
  fi
  if [ -z "$__name" ] && [ -z "$__all" ]; then
    if [ -t 0 ]; then
      vm_ask_name __name "选择虚拟机" || return $?
    fi
  fi
  if [ -z "$__name" ] && [ -z "$__all" ]; then
    log_error "需要 --name <vm> 或 --all"
    return "$SK_USAGE"
  fi

  vm_need_backend libvirt || return $?

  __user=${__user:-$(vm_conf SSH_USER root)}
  __tmo=${__tmo:-$(vm_conf SSH_TIMEOUT 10)}
  vm_req_num "--timeout" "$__tmo" 1 600 || return $?
  __key=$(vm_conf SSH_KEY "")
  __opts=$(vm_conf SSH_OPTS "-o BatchMode=yes -o ConnectTimeout=5")
  if [ -n "$__key" ] && [ -f "$__key" ]; then
    __key="-i $__key"
  else
    __key=""
  fi

  local __targets="" __t=""
  if [ -n "$__all" ]; then
    __targets=$(vm_list)
  else
    __targets="$__name"
  fi

  while IFS= read -r __t || [ -n "$__t" ]; do
    [ -n "$__t" ] || continue
    if ! vm_exists "$__t" 2>/dev/null; then
      log_error "虚拟机不存在: $__t"
      __rc=$SK_ERR
      continue
    fi
    if ! vm_is_running "$__t" 2>/dev/null; then
      log_warn "跳过未运行的虚拟机: $__t"
      continue
    fi
    vm_ip __ip "$__t"
    if [ -z "$__ip" ]; then
      log_warn "取不到 IP，跳过: $__t"
      continue
    fi
    __n=$((__n + 1))
    if [ -n "$__all" ]; then
      printf '=== %s ===\n' "$__t"
    fi
    # shellcheck disable=SC2086
    if ! run --no-die ssh $__opts $__key -o ConnectTimeout="$__tmo" \
      "$__user@$__ip" -- "$__cmd"; then
      log_warn "「${__t}」上执行失败"
      __rc=$SK_ERR
    fi
  done <<EOF
$__targets
EOF

  if [ "$__rc" -ne 0 ]; then
    return "$__rc"
  fi
  return 0
}

cli_cmd exec "在客户机里执行命令（SSH）" "exec [-n VM | --all] [--user USER] [--timeout SEC] -- <命令...>"
