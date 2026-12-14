#!/usr/bin/env bash
#
# diag 子命令：排障取材（写文件到收集目录）。
# 动作：vm | host | network | all
# 取材失败的项 log_warn 跳过继续；结束 stdout 打印产物目录。

cmd_diag() {
  local __name="" __outdir="" __action="" __dir=""

  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __outdir --output-dir -o 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-all}
  case "$__action" in
    vm | host | network | all) ;;
    *)
      vm_suggest_action "$__action" vm host network all
      return "$SK_USAGE"
      ;;
  esac

  if [ -n "$__outdir" ]; then
    vm_req_out_dir "--output-dir" "$__outdir" || return $?
    __dir="$__outdir"
  else
    local __c=""
    vm_collect_root __c
    __dir="$__c/diag-$(vm_ts)"
  fi
  fs_ensure_dir "$__dir" 700 || return "$SK_ERR"
  log_info "取材目录: $__dir"

  case "$__action" in
    vm | all)
      if [ "$__action" = "all" ]; then
        # 全部 VM 各收一份
        local __n=""
        while IFS= read -r __n || [ -n "$__n" ]; do
          [ -n "$__n" ] || continue
          __diag_vm "$__n" "$__dir/vm-$__n" || true
        done <<EOF
$(vm_list)
EOF
      else
        if [ -z "$__name" ]; then
          if ! vm_ask_name __name "选择虚拟机"; then
            log_error "需要 --name <虚拟机>（或在交互终端里运行）"
            return "$SK_USAGE"
          fi
        fi
        __diag_vm "$__name" "$__dir" || return $?
      fi
      ;;
    host)
      __diag_host "$__dir" || return $?
      ;;
    network)
      __diag_network "$__dir" || return $?
      ;;
  esac

  if [ "$__action" = "all" ]; then
    __diag_host "$__dir/host" || true
    __diag_network "$__dir/network" || true
  fi

  log_ok "取材完成: $__dir"
  printf '%s\n' "$__dir"
  return 0
}

# __diag_vm NAME DIR —— 单台虚拟机的排障材料
__diag_vm() {
  local __name=${1:-} __dir=${2:-} __s="" __xml="" __tail=""
  fs_ensure_dir "$__dir" 700 || return "$SK_ERR"

  vm_need_backend libvirt || return $?

  vm_virsh dominfo "$__name" >"$__dir/dominfo.txt" 2>/dev/null || true
  vm_virsh domblklist "$__name" >"$__dir/domblklist.txt" 2>/dev/null || true
  vm_virsh snapshot-list "$__name" >"$__dir/snapshot-list.txt" 2>/dev/null || true
  vm_state __s "$__name"
  printf '%s\n' "$__s" >"$__dir/state.txt"
  if vm_domxml __xml "$__name" 2>/dev/null; then
    cp "$__xml" "$__dir/domain.xml" 2>/dev/null || true
    rm -f "$__xml"
  fi
  local __ip=""
  vm_ip __ip "$__name"
  printf '%s\n' "$__ip" >"$__dir/ip.txt"

  # qemu 日志尾部
  local __logdir=""
  __logdir=$(vm_conf LIBVIRT_LOG_DIR /var/log/libvirt/qemu)
  __tail=$(vm_conf LOG_TAIL_LINES 500)
  if [ -f "$__logdir/$__name.log" ]; then
    tail -"$__tail" "$__logdir/$__name.log" >"$__dir/qemu-log-tail.txt" 2>/dev/null || true
  fi
  return 0
}

# __diag_host DIR —— 宿主机材料
__diag_host() {
  local __dir=${1:-} __tail=""
  __tail=$(vm_conf LOG_TAIL_LINES 500)
  fs_ensure_dir "$__dir" 700 || return "$SK_ERR"

  uptime >"$__dir/uptime.txt" 2>/dev/null || true
  df -h >"$__dir/df.txt" 2>/dev/null || true
  free -m >"$__dir/free.txt" 2>/dev/null || true
  if os_has_cmd lsmod; then
    lsmod 2>/dev/null | grep -i kvm >"$__dir/lsmod-kvm.txt" || true
  fi
  vm_tool_version virsh >"$__dir/virsh-version.txt" 2>/dev/null || true
  vm_tool_version qemu-img >"$__dir/qemu-img-version.txt" 2>/dev/null || true

  # libvirtd 日志
  if os_has_cmd journalctl; then
    journalctl -u libvirtd -n "$__tail" --no-pager >"$__dir/libvirtd-journal.txt" 2>/dev/null || true
  fi
  local __lldir=""
  # LIBVIRT_LOG_DIR 是 qemu 日志目录；libvirtd.log 在它的父目录
  __lldir=$(dirname "$(vm_conf LIBVIRT_LOG_DIR /var/log/libvirt/qemu)")
  if [ -f "$__lldir/libvirtd.log" ]; then
    tail -"$__tail" "$__lldir/libvirtd.log" >"$__dir/libvirtd-log-tail.txt" 2>/dev/null || true
  fi
  dmesg 2>/dev/null | tail -"$__tail" >"$__dir/dmesg-tail.txt" || true
  return 0
}

# __diag_network DIR —— 网络材料
__diag_network() {
  local __dir=${1:-} __n=""
  fs_ensure_dir "$__dir" 700 || return "$SK_ERR"

  if os_has_cmd virsh; then
    vm_virsh net-list --all >"$__dir/net-list.txt" 2>/dev/null || true
    while IFS= read -r __n || [ -n "$__n" ]; do
      [ -n "$__n" ] || continue
      vm_virsh net-dumpxml "$__n" >"$__dir/net-$__n.xml" 2>/dev/null || true
    done <<EOF
$(vm_virsh net-list --all 2>/dev/null | tail -n +3 | awk 'NF {print $1}')
EOF
  fi
  ip addr >"$__dir/ip-addr.txt" 2>/dev/null || ifconfig >"$__dir/ip-addr.txt" 2>/dev/null || true
  ip route >"$__dir/ip-route.txt" 2>/dev/null || netstat -rn >"$__dir/ip-route.txt" 2>/dev/null || true
  return 0
}

cli_cmd diag "排障取材（vm/host/network/all）" "diag [vm|host|network|all] [-n NAME] [-o DIR]"
