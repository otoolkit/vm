#!/usr/bin/env bash
#
# vm 子命令：虚拟机生命周期（列表 / 详情 / 启停 / 重启 / IP / 磁盘）。
# 动作（第一个位置参数）：list | info | start | shutdown | stop | reboot | ip | disks
# 数据走 stdout，进度走 log_*。缺 --name 且可交互时会列出清单让用户挑。

cmd_vm() {
  local __name="" __action="" __s="" __ip="" __u="" __disks="" __xml="" __apply="" __keep=""
  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __apply --apply
  cli_opt __keep --keep-disks
  cli_opt __json --json -j
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-list}
  case "$__action" in
    list | info | start | shutdown | stop | reboot | ip | disks | delete) ;;
    *)
      vm_suggest_action "$__action" list info start shutdown stop reboot ip disks delete
      return "$SK_USAGE"
      ;;
  esac

  vm_need_backend libvirt || return $?

  if [ "$__action" != "list" ]; then
    if [ -z "$__name" ]; then
      if ! vm_ask_name __name "选择虚拟机"; then
        log_error "需要 --name <虚拟机>（或在交互终端里运行）"
        return "$SK_USAGE"
      fi
    fi
    if ! vm_exists "$__name"; then
      log_error "虚拟机不存在: $__name"
      return "$SK_PRECOND"
    fi
  fi

  case "$__action" in
    list)
      if [ -n "$__json" ]; then
        { cmd_vm_list; } >&2
        cmd_vm_list_json
      else
        cmd_vm_list
      fi
      ;;
    info)
      cmd_vm_info "$__name"
      ;;
    start)
      log_info "启动 $__name"
      vm_start "$__name" || return $?
      vm_history_add "vm.start" "$__name" ""
      ;;
    shutdown)
      log_info "优雅关机 $__name"
      vm_shutdown "$__name" || return $?
      vm_history_add "vm.shutdown" "$__name" ""
      ;;
    stop)
      # 强制断电是 README 承诺的危险动作：默认演练，--apply 才真动手
      if [ -z "$__apply" ]; then
        log_warn "演练模式（未断电）；加 --apply 才真断电 ${__name}（未保存数据会丢失）"
        return 0
      fi
      vm_confirm_dangerous "将强制断电 ${__name}（未保存数据会丢失）" || return 0
      log_warn "强制断电 ${__name}（未保存数据会丢失）"
      vm_stop "$__name" || return $?
      vm_history_add "vm.stop" "$__name" "force"
      ;;
    reboot)
      log_info "重启 $__name"
      vm_reboot "$__name" || return $?
      vm_history_add "vm.reboot" "$__name" ""
      ;;
    ip)
      vm_ip __ip "$__name"
      if [ -n "$__ip" ]; then
        printf '%s\n' "$__ip"
      else
        log_warn "取不到 IP（客户机未跑 qemu-guest-agent / 无 DHCP 租约）"
        printf '\n'
        return "$SK_PRECOND"
      fi
      ;;
    delete)
      cmd_vm_delete "$__name" "$__apply" "$__keep"
      ;;
    disks)
      vm_disks __disks "$__name"
      if [ -n "$__disks" ]; then
        printf '%s\n' "$__disks"
      else
        log_warn "「${__name}」没有可见磁盘后端"
        printf '\n'
      fi
      ;;
  esac
}

# cmd_vm_delete NAME APPLY KEEPDISKS —— 删除虚拟机（默认演练）
# apply 时：删域定义 + 删磁盘文件（--keep-disks 只删定义）。运行中拒绝。
cmd_vm_delete() {
  local __name=${1:-} __apply=${2:-} __keep=${3:-}
  local __disks="" __d="" __sz=0 __total=0

  if vm_is_running "$__name" 2>/dev/null; then
    log_error "虚拟机在运行，先关机再删除: ${__name}（vm shutdown -n ${__name}）"
    return "$SK_PRECOND"
  fi
  vm_disks __disks "$__name"

  printf '=== 删除计划: %s ===\n' "$__name"
  printf '  %-6s %s\n' "域" "virsh undefine $__name"
  if [ -n "$__keep" ]; then
    printf '  %-6s %s\n' "磁盘" "（--keep-disks，保留）"
  else
    while IFS= read -r __d || [ -n "$__d" ]; do
      [ -n "$__d" ] || continue
      [ -f "$__d" ] || continue
      vm_file_size __sz "$__d"
      __total=$((__total + __sz))
      printf '  %-6s %s（%s）\n' "磁盘" "$__d" "$(vm_human_size "$__sz")"
    done <<EOF
$__disks
EOF
    printf '  合计释放: %s\n' "$(vm_human_size "$__total")"
  fi

  if [ -z "$__apply" ]; then
    log_warn "演练模式（未删除）；加 --apply 才真删"
    return 0
  fi
  vm_confirm_dangerous "将永久删除虚拟机 ${__name} 及其磁盘（见上方计划）" || return 0

  lock_acquire vmtoolbox-vm 10 || return $?

  if [ -z "$__keep" ]; then
    while IFS= read -r __d || [ -n "$__d" ]; do
      [ -n "$__d" ] || continue
      [ -f "$__d" ] || continue
      log_info "删除磁盘: $__d"
      run --no-die rm -f "$__d" || return $?
    done <<EOF
$__disks
EOF
  fi
  vm_undefine "$__name" || return $?
  vm_history_add "vm.delete" "$__name" "${__keep:+keep-disks }disks=$__total"
  log_ok "已删除: $__name"
  log_info "历史记录: vmtoolbox history -n $__name"
  return 0
}

# cmd_vm_list —— 表格：NAME STATE IP
cmd_vm_list() {
  local __n="" __s="" __ip=""
  printf '%-24s %-12s %s\n' "NAME" "STATE" "IP"
  while IFS= read -r __n || [ -n "$__n" ]; do
    [ -n "$__n" ] || continue
    vm_state __s "$__n"
    vm_ip __ip "$__n"
    printf '%-24s %-12s %s\n' "$__n" "$__s" "${__ip:--}"
  done <<EOF
$(vm_list)
EOF
  return 0
}

# cmd_vm_list_json —— 机器可读清单：stdout 单行 JSON，人读表走 stderr
cmd_vm_list_json() {
  local __n="" __s="" __ip="" __arr="" __first=1
  __arr="["
  while IFS= read -r __n || [ -n "$__n" ]; do
    [ -n "$__n" ] || continue
    vm_state __s "$__n"
    vm_ip __ip "$__n"
    if [ "$__first" -eq 1 ]; then
      __first=0
    else
      __arr="$__arr,"
    fi
    __arr="$__arr$(printf '{"name":"%s","state":"%s","ip":"%s"}' \
      "$(vm_json_escape "$__n")" "$(vm_json_escape "$__s")" "$(vm_json_escape "$__ip")")"
  done <<EOF
$(vm_list)
EOF
  __arr="$__arr]"
  printf '%s\n' "$__arr"
  return 0
}

# cmd_vm_info NAME —— 单台详情（dominfo 摘要 + IP + 磁盘）
cmd_vm_info() {
  local __name=${1:-} __ip="" __disks="" __d="" __sz=0
  printf '%s\n' "=== $__name ==="
  vm_virsh dominfo "$__name" 2>/dev/null |
    sed -n '1,20p' |
    sed 's/^/  /'
  vm_ip __ip "$__name"
  printf '  %-12s %s\n' "IP" "${__ip:--}"
  printf '  %-12s\n' "DISKS"
  vm_disks __disks "$__name"
  if [ -n "$__disks" ]; then
    while IFS= read -r __d || [ -n "$__d" ]; do
      [ -n "$__d" ] || continue
      vm_file_size __sz "$__d"
      printf '    %-40s %s\n' "$__d" "$(vm_human_size "$__sz")"
    done <<EOF
$__disks
EOF
  else
    printf '    %s\n' "--"
  fi
  # 快照数
  local __snaps=0
  __snaps=$(vm_snap_list "$__name" 2>/dev/null | vm_count_lines)
  printf '  %-12s %s\n' "SNAPSHOTS" "$__snaps"
  return 0
}

cli_cmd vm "虚拟机生命周期（list/info/start/shutdown/stop/reboot/ip/disks/delete）" "vm [list|info|start|shutdown|stop|reboot|ip|disks|delete] [-n NAME] [--json] [--apply] [--keep-disks]"
