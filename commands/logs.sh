#!/usr/bin/env bash
#
# logs 子命令：日志查看与收集。
# 动作：collect | vm | host
# 数据走 stdout，进度走 log_*。

cmd_logs() {
  local __name="" __outdir="" __tail="" __action=""

  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __outdir --output-dir -o 1
  cli_opt __tail --tail -t 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-vm}
  case "$__action" in
    collect | vm | host) ;;
    *)
      vm_suggest_action "$__action" collect vm host
      return "$SK_USAGE"
      ;;
  esac

  __tail=${__tail:-$(vm_conf LOG_TAIL_LINES 500)}

  case "$__action" in
    host)
      cmd_logs_host "$__tail"
      ;;
    vm)
      if [ -z "$__name" ]; then
        if ! vm_ask_name __name "选择虚拟机"; then
          log_error "需要 --name <虚拟机>（或在交互终端里运行）"
          return "$SK_USAGE"
        fi
      fi
      cmd_logs_vm "$__name" "$__tail"
      ;;
    collect)
      cmd_logs_collect "$__name" "$__outdir" "$__tail"
      ;;
  esac
}

# cmd_logs_vm NAME TAIL —— 打印该 VM 的 qemu 日志尾部
cmd_logs_vm() {
  local __name=${1:-} __tail=${2:-} __logdir="" __f=""
  __logdir=$(vm_conf LIBVIRT_LOG_DIR /var/log/libvirt/qemu)
  __f="$__logdir/$__name.log"
  if [ ! -f "$__f" ]; then
    log_error "日志不存在: ${__f}（确认 LIBVIRT_LOG_DIR 与该 VM 是否用 qemu 日志）"
    return "$SK_PRECOND"
  fi
  printf '%s\n' "=== ${__f}（最后 $__tail 行）==="
  tail -"$__tail" "$__f"
  return 0
}

# cmd_logs_host TAIL —— 打印宿主机 libvirt 日志尾部
cmd_logs_host() {
  local __tail=${1:-} __lldir="" __got=0
  # LIBVIRT_LOG_DIR 是 qemu 日志目录（见 config.example）；libvirtd.log 在它的父目录
  __lldir=$(dirname "$(vm_conf LIBVIRT_LOG_DIR /var/log/libvirt/qemu)")

  if os_has_cmd journalctl; then
    printf '%s\n' "=== journalctl -u libvirtd（最后 $__tail 行）==="
    if journalctl -u libvirtd -n "$__tail" --no-pager 2>/dev/null; then
      __got=1
    fi
  fi
  if [ -f "$__lldir/libvirtd.log" ]; then
    printf '%s\n' "=== $__lldir/libvirtd.log（最后 $__tail 行）==="
    tail -"$__tail" "$__lldir/libvirtd.log"
    __got=1
  fi
  if [ "$__got" -eq 0 ]; then
    log_error "取不到 libvirt 宿主日志（journalctl 或 $__lldir/libvirtd.log）"
    return "$SK_PRECOND"
  fi
  return 0
}

# cmd_logs_collect NAME OUTDIR TAIL —— 收集日志到文件
cmd_logs_collect() {
  local __name=${1:-} __outdir=${2:-} __tail=${3:-}
  local __dir="" __logdir="" __lldir="" __f="" __rc=0

  if [ -n "$__outdir" ]; then
    vm_req_out_dir "--output-dir" "$__outdir" || return $?
    __dir="$__outdir"
  else
    local __c=""
    vm_collect_root __c
    __dir="$__c/logs-$(vm_ts)"
  fi
  fs_ensure_dir "$__dir" 700 || return "$SK_ERR"
  log_info "日志收集目录: $__dir"

  # LIBVIRT_LOG_DIR 是 qemu 日志目录（与 cmd_logs_vm 同一含义）；
  # libvirtd.log 在它的父目录。之前这里把它当 libvirt 根再拼 /qemu/，
  # 按 config.example 的值会拼成 .../qemu/qemu/<vm>.log，永远找不到。
  __logdir=$(vm_conf LIBVIRT_LOG_DIR /var/log/libvirt/qemu)
  __lldir=$(dirname "$__logdir")

  # VM 日志
  if [ -n "$__name" ]; then
    if [ -f "$__logdir/$__name.log" ]; then
      tail -"$__tail" "$__logdir/$__name.log" >"$__dir/vm-$__name.log" 2>/dev/null || true
      log_ok "已收集: vm-$__name.log"
    else
      log_warn "没有 VM 日志: $__logdir/$__name.log"
    fi
  else
    local __n=""
    while IFS= read -r __n || [ -n "$__n" ]; do
      [ -n "$__n" ] || continue
      if [ -f "$__logdir/$__n.log" ]; then
        tail -"$__tail" "$__logdir/$__n.log" >"$__dir/vm-$__n.log" 2>/dev/null || true
      fi
    done <<EOF
$(vm_list 2>/dev/null)
EOF
    log_ok "已收集全部 VM 日志"
  fi

  # 宿主日志
  if os_has_cmd journalctl; then
    journalctl -u libvirtd -n "$__tail" --no-pager >"$__dir/libvirtd-journal.txt" 2>/dev/null || true
  fi
  if [ -f "$__lldir/libvirtd.log" ]; then
    tail -"$__tail" "$__lldir/libvirtd.log" >"$__dir/libvirtd.log" 2>/dev/null || true
  fi

  printf '%s\n' "$__dir"
  return "$__rc"
}

cli_cmd logs "日志查看与收集（collect/vm/host）" "logs [collect|vm|host] [-n NAME] [-o DIR] [-t LINES]"
