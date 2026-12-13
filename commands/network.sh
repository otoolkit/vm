#!/usr/bin/env bash
#
# network 子命令：网络情况总览（只读）。
# 动作：list   —— 宿主虚拟网络（virsh net-list + 桥接信息）
#       vm     —— 虚拟机网卡（domiflist + IP）
#       leases —— DHCP 租约（net-dhcp-leases）
#       all    —— 以上全部

cmd_network() {
  local __name="" __action=""
  cli_opt_init
  cli_opt __name --name -n 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-all}
  case "$__action" in
    list | vm | leases | all) ;;
    *)
      vm_suggest_action "$__action" list vm leases all
      return "$SK_USAGE"
      ;;
  esac

  vm_need_backend libvirt || return $?

  case "$__action" in
    list) net_list ;;
    vm) net_vm "$__name" ;;
    leases) net_leases ;;
    all)
      net_list
      printf '\n'
      net_vm "$__name"
      printf '\n'
      net_leases
      ;;
  esac
}

# net_list —— 宿主虚拟网络
net_list() {
  local __n="" __xml="" __br=""
  printf '%-16s %-10s %s\n' "NETWORK" "STATE" "BRIDGE"
  while IFS= read -r __n || [ -n "$__n" ]; do
    [ -n "$__n" ] || continue
    __br=$(vm_virsh net-dumpxml "$__n" 2>/dev/null |
      sed -n 's/.*<bridge name="\([^"]*\)".*/\1/p' | head -1)
    printf '%-16s %-10s %s\n' "$__n" "?" "${__br:--}"
  done <<EOF
$(vm_virsh net-list --all 2>/dev/null | tail -n +3 | awk 'NF {print $1}')
EOF
  return 0
}

# net_vm [NAME] —— 虚拟机网卡与 IP；不给名字时全部
net_vm() {
  local __name=${1:-} __list="" __n="" __ip=""
  if [ -n "$__name" ]; then
    __list="$__name"
  else
    __list=$(vm_list)
  fi
  while IFS= read -r __n || [ -n "$__n" ]; do
    [ -n "$__n" ] || continue
    printf '%s\n' "=== $__n ==="
    vm_virsh domiflist "$__n" 2>/dev/null |
      tail -n +3 | awk 'NF {printf "  %-8s %-10s %-12s %s\n", $1, $2, $3, $4}'
    vm_ip __ip "$__n"
    printf '  %-8s %s\n' "IP" "${__ip:--}"
    printf '\n'
  done <<EOF
$__list
EOF
  return 0
}

# net_leases —— DHCP 租约
net_leases() {
  local __n="" __found=0
  while IFS= read -r __n || [ -n "$__n" ]; do
    [ -n "$__n" ] || continue
    local __out=""
    __out=$(vm_virsh net-dhcp-leases "$__n" 2>/dev/null | tail -n +3)
    if [ -n "$__out" ]; then
      __found=1
      printf '%s\n' "=== 租约: $__n ==="
      printf '%s\n' "$__out" | sed 's/^/  /'
    fi
  done <<EOF
$(vm_virsh net-list --all 2>/dev/null | tail -n +3 | awk 'NF {print $1}')
EOF
  if [ "$__found" -eq 0 ]; then
    printf '%s\n' "(无 DHCP 租约或网络不支持)"
  fi
  return 0
}

cli_cmd network "网络情况总览（list/vm/leases/all，只读）" "network [list|vm|leases|all] [-n VM]"
