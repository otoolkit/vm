#!/usr/bin/env bash
#
# snapshot 子命令：虚拟机快照管理。
# 动作：create | list | revert | delete
# revert/delete 默认演练，--apply 才动手。

cmd_snapshot() {
  local __name="" __snap="" __desc="" __apply="" __all="" __action=""

  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __snap --snap -s 1
  cli_opt __desc --desc -d 1
  cli_opt __apply --apply
  cli_opt __all --all
  cli_opt __json --json -j
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-list}
  case "$__action" in
    create | list | revert | delete) ;;
    *)
      vm_suggest_action "$__action" create list revert delete
      return "$SK_USAGE"
      ;;
  esac

  vm_need_backend libvirt || return $?

  if [ -z "$__name" ] && [ -z "$__all" ]; then
    if ! vm_ask_name __name "选择虚拟机"; then
      log_error "需要 --name <虚拟机> 或 --all（或在交互终端里运行）"
      return "$SK_USAGE"
    fi
  fi
  if [ -n "$__name" ] && ! vm_exists "$__name"; then
    log_error "虚拟机不存在: $__name"
    return "$SK_PRECOND"
  fi

  case "$__action" in
    create)
      if [ -z "$__snap" ]; then
        __snap="snap-$(vm_ts)"
      fi
      vm_req_name "快照名" "$__snap" || return $?
      log_info "创建快照: $__name / $__snap"
      vm_snap_create "$__name" "$__snap" "$__desc" || return $?
      vm_history_add "snapshot.create" "$__name" "$__snap"
      log_info "下一步: vmtoolbox snapshot list -n $__name"
      ;;
    list)
      if ! os_has_cmd virsh; then
        printf '\n'
        return "$SK_PRECOND"
      fi
      if [ -n "$__json" ]; then
        cmd_snapshot_list_json "$__name" "$__all"
        return $?
      fi
      if [ -n "$__all" ]; then
        # 全局清单：每台 VM 一节（有快照才输出）
        local __n="" __any=0
        while IFS= read -r __n || [ -n "$__n" ]; do
          [ -n "$__n" ] || continue
          local __out=""
          __out=$(vm_virsh snapshot-list "$__n" 2>/dev/null | sed '1,2d' | sed '/^$/d')
          if [ -n "$__out" ]; then
            __any=1
            printf '%s\n' "=== $__n ==="
            printf '%s\n' "$__out" |
              awk '{printf "  %-28s %-24s %s\n", $1, $2, $3}'
          fi
        done <<EOF
$(vm_list)
EOF
        if [ "$__any" -eq 0 ]; then
          printf '%s\n' "(所有虚拟机都没有快照)"
        fi
        return 0
      fi
      printf '=== 快照: %s ===\n' "$__name"
      vm_virsh snapshot-list "$__name" 2>/dev/null |
        sed '1,2d' |
        awk 'NF {printf "  %-28s %-24s %s\n", $1, $2, $3}'
      return 0
      ;;
    revert)
      __snapshot_pick_target "$__name" __snap "$__snap"
      [ -n "$__snap" ] || return "$SK_USAGE"
      vm_req_name "快照名" "$__snap" || return $?
      log_info "回滚目标: $__name → $__snap"
      if [ -z "$__apply" ]; then
        log_warn "演练模式（未回滚）；加 --apply 才真回滚（未保存数据会丢）"
        return 0
      fi
      vm_confirm_dangerous "将把 ${__name} 回滚到快照 ${__snap}（未保存数据会丢）" || return 0
      lock_acquire vmtoolbox-snapshot 10 || return $?
      if vm_is_running "$__name"; then
        log_info "虚拟机在运行，先优雅关机"
        vm_shutdown "$__name" || true
        # 等关机，最多 30s
        local __i=0
        while vm_is_running "$__name" && [ "$__i" -lt 30 ]; do
          sleep 1
          __i=$((__i + 1))
        done
        if vm_is_running "$__name"; then
          log_warn "关机超时，强制断电"
          vm_stop "$__name" || return $?
        fi
      fi
      vm_snap_revert "$__name" "$__snap" || return $?
      vm_start "$__name" || true
      vm_history_add "snapshot.revert" "$__name" "$__snap"
      log_ok "已回滚并重启: $__name ← $__snap"
      ;;
    delete)
      __snapshot_pick_target "$__name" __snap "$__snap"
      [ -n "$__snap" ] || return "$SK_USAGE"
      vm_req_name "快照名" "$__snap" || return $?
      log_info "删除目标: $__name / $__snap"
      if [ -z "$__apply" ]; then
        log_warn "演练模式（未删除）；加 --apply 才真删"
        return 0
      fi
      vm_confirm_dangerous "将删除快照 ${__snap}（不可恢复）" || return 0
      lock_acquire vmtoolbox-snapshot 10 || return $?
      vm_snap_delete "$__name" "$__snap" || return $?
      vm_history_add "snapshot.delete" "$__name" "$__snap"
      log_ok "快照已删除"
      ;;
  esac
}

# __snapshot_pick_target NAME OUTVAR GIVEN —— 定位要操作的快照：
# 给了就用；只有一台快照自动用它；多台列出来交互选
__snapshot_pick_target() {
  local __tname=${1:-} __out=${2:-} __given=${3:-} __snaps="" __count=0 __pick="" __rc=0
  if [ -n "$__given" ]; then
    _vm_out "$__out" "$__given"
    return 0
  fi
  __snaps=$(vm_snap_list "$__tname")
  __count=$(printf '%s\n' "$__snaps" | vm_count_lines)
  if [ "$__count" -eq 0 ]; then
    log_error "「${__tname}」没有快照"
    _vm_out "$__out" ""
    return "$SK_PRECOND"
  fi
  if [ "$__count" -eq 1 ]; then
    _vm_out "$__out" "$__snaps"
    return 0
  fi
  if [ ! -t 0 ]; then
    log_error "有 $__count 个快照，需要 --snap 指定"
    _vm_out "$__out" ""
    return "$SK_USAGE"
  fi
  printf '%s\n' "可选快照:"
  local __i=0 __s=""
  while IFS= read -r __s || [ -n "$__s" ]; do
    [ -n "$__s" ] || continue
    __i=$((__i + 1))
    printf '  %2d) %s\n' "$__i" "$__s"
  done <<EOF
$__snaps
EOF
  # 不能写 if ! ask; then return $? —— `!` 之后 $? 是 0，取消会被当成成功
  ask __pick "选择快照（编号或名字）" "" "" || {
    __rc=$?
    _vm_out "$__out" ""
    return "$__rc"
  }
  if vm_is_number "$__pick"; then
    __pick=$(printf '%s\n' "$__snaps" | sed -n "${__pick}p")
  fi
  _vm_out "$__out" "$__pick"
  return 0
}

# cmd_snapshot_list_json NAME ALL —— 机器可读快照清单
# 单台 → [{"name","created","state"},...]；--all → [{"vm","snapshots":[...]}]
cmd_snapshot_list_json() {
  local __name=${1:-} __all=${2:-} __n="" __arr="" __first=1
  if [ -n "$__all" ]; then
    __arr="["
    while IFS= read -r __n || [ -n "$__n" ]; do
      [ -n "$__n" ] || continue
      local __snaps="" __sarr="[" __sfirst=1 __s=""
      __snaps=$(vm_virsh snapshot-list "$__n" --name 2>/dev/null | sed '/^$/d')
      [ -n "$__snaps" ] || continue
      while IFS= read -r __s || [ -n "$__s" ]; do
        [ -n "$__s" ] || continue
        if [ "$__sfirst" -eq 1 ]; then
          __sfirst=0
        else
          __sarr="$__sarr,"
        fi
        __sarr="$__sarr\"$(vm_json_escape "$__s")\""
      done <<EOF
$__snaps
EOF
      __sarr="$__sarr]"
      if [ "$__first" -eq 1 ]; then
        __first=0
      else
        __arr="$__arr,"
      fi
      __arr="$__arr$(printf '{"vm":"%s","snapshots":%s}' \
        "$(vm_json_escape "$__n")" "$__sarr")"
    done <<EOF
$(vm_list)
EOF
    __arr="$__arr]"
    printf '%s\n' "$__arr"
    return 0
  fi
  # 单台
  __arr="["
  while IFS= read -r __n || [ -n "$__n" ]; do
    [ -n "$__n" ] || continue
    local __created="" __state=""
    __created=$(printf '%s\n' "$__n" | awk '{print $2" "$3}')
    __state=$(printf '%s\n' "$__n" | awk '{print $NF}')
    if [ "$__first" -eq 1 ]; then
      __first=0
    else
      __arr="$__arr,"
    fi
    __arr="$__arr$(printf '{"name":"%s","created":"%s","state":"%s"}' \
      "$(vm_json_escape "$(printf '%s\n' "$__n" | awk '{print $1}')")" \
      "$(vm_json_escape "$__created")" "$(vm_json_escape "$__state")")"
  done <<EOF
$(vm_virsh snapshot-list "$__name" 2>/dev/null | sed '1,2d' | sed '/^$/d')
EOF
  __arr="$__arr]"
  printf '%s\n' "$__arr"
  return 0
}

cli_cmd snapshot "虚拟机快照管理（create/list/revert/delete）" "snapshot [create|list|revert|delete] [-n NAME] [--all] [--json] [-s SNAP] [-d DESC] [--apply]"
