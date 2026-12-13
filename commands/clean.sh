#!/usr/bin/env bash
#
# clean 子命令：清理过期备份 / 旧快照 / 旧日志 / 无主磁盘。
# 动作：backups | snapshots | logs | orphans | all
# 默认演练（列出将删什么），--apply 才真删。

cmd_clean() {
  local __apply="" __older="" __action=""

  cli_opt_init
  cli_opt __apply --apply
  cli_opt __older --older-than "" 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-all}
  case "$__action" in
    backups | snapshots | logs | orphans | all) ;;
    *)
      vm_suggest_action "$__action" backups snapshots logs orphans all
      return "$SK_USAGE"
      ;;
  esac

  local __rc=0
  if [ -n "$__apply" ]; then
    vm_confirm_dangerous "即将真删（动作: ${__action}，不可恢复）——建议先不带 --apply 演练过" || return 0
    lock_acquire vmtoolbox-clean 10 || return $?
    vm_history_add "clean" "-" "$__action"
  fi
  case "$__action" in
    backups)
      cmd_clean_backups "$__apply" "$__older" || __rc=$?
      ;;
    snapshots)
      cmd_clean_snapshots "$__apply" "$__older" || __rc=$?
      ;;
    logs)
      cmd_clean_logs "$__apply" "$__older" || __rc=$?
      ;;
    orphans)
      cmd_clean_orphans "$__apply" || __rc=$?
      ;;
    all)
      cmd_clean_backups "$__apply" "$__older" || true
      cmd_clean_snapshots "$__apply" "$__older" || true
      cmd_clean_logs "$__apply" "$__older" || true
      cmd_clean_orphans "$__apply" || true
      ;;
  esac

  if [ -z "$__apply" ]; then
    log_warn "演练模式（未删除任何东西）；加 --apply 才真删"
  fi
  return "$__rc"
}

# cmd_clean_backups APPLY DAYS —— 清理过期备份
cmd_clean_backups() {
  local __apply=${1:-} __days=${2:-} __root="" __d="" __mtime="" __age_h="" __rc=0
  vm_backup_root __root
  if [ -z "$__days" ]; then
    __days=$(vm_conf BACKUP_KEEP_DAYS 14)
  fi
  if [ ! -d "$__root" ]; then
    if [ -e "$__root" ]; then
      log_error "备份根目录不是目录: $__root"
      return "$SK_PRECOND"
    fi
    log_info "备份根目录不存在: $__root"
    return 0
  fi

  log_info "备份保留 $__days 天（${__root}）"
  while IFS= read -r __d || [ -n "$__d" ]; do
    [ -n "$__d" ] || continue
    [ -d "$__d" ] || continue
    __mtime=$(stat -c '%Y' "$__d" 2>/dev/null || stat -f '%m' "$__d" 2>/dev/null)
    [ -n "$__mtime" ] || continue
    __age_h=$((($(date +%s) - __mtime) / 3600))
    if [ "$__age_h" -gt $((__days * 24)) ]; then
      printf '过期备份: %s（%sh 前）\n' "$(basename "$__d")" "$__age_h"
      if [ -n "$__apply" ]; then
        rm -rf "$__d" || __rc=$SK_ERR
      fi
    fi
  done <<EOF
$(ls -1d "$__root"/* 2>/dev/null)
EOF
  return "$__rc"
}

# cmd_clean_snapshots APPLY DAYS —— 清理旧快照
cmd_clean_snapshots() {
  local __apply=${1:-} __days=${2:-} __n="" __s="" __t="" __rc=0
  if [ -z "$__days" ]; then
    __days=30
  fi
  vm_need_backend libvirt || return $?

  log_info "快照保留 $__days 天"
  while IFS= read -r __n || [ -n "$__n" ]; do
    [ -n "$__n" ] || continue
    while IFS= read -r __s || [ -n "$__s" ]; do
      [ -n "$__s" ] || continue
      # creation-time 列（snapshot-list 表格第 2 列，形如 2024-01-01 12:00:00）
      __t=$(vm_virsh snapshot-list "$__n" 2>/dev/null |
        awk -v s="$__s" '$1==s {print $2, $3}')
      if [ -z "$__t" ]; then
        continue
      fi
      local __mtime=""
      __mtime=$(date -j -f '%Y-%m-%d %H:%M:%S' "$__t" +%s 2>/dev/null ||
        date -d "$__t" +%s 2>/dev/null)
      [ -n "$__mtime" ] || continue
      local __age_d=0
      __age_d=$((($(date +%s) - __mtime) / 86400))
      if [ "$__age_d" -gt "$__days" ]; then
        printf '旧快照: %s / %s（%sd 前）\n' "$__n" "$__s" "$__age_d"
        if [ -n "$__apply" ]; then
          vm_snap_delete "$__n" "$__s" || __rc=$SK_ERR
        fi
      fi
    done <<EOF
$(vm_snap_list "$__n")
EOF
  done <<EOF
$(vm_list)
EOF
  return "$__rc"
}

# cmd_clean_logs APPLY DAYS —— 清理旧 qemu 日志
cmd_clean_logs() {
  local __apply=${1:-} __days=${2:-} __dir="" __f="" __rc=0
  if [ -z "$__days" ]; then
    __days=14
  fi
  __dir=$(vm_conf LIBVIRT_LOG_DIR /var/log/libvirt/qemu)
  if [ ! -d "$__dir" ]; then
    log_info "日志目录不存在: $__dir"
    return 0
  fi

  log_info "日志保留 $__days 天（${__dir}）"
  local __n=0
  while IFS= read -r __f || [ -n "$__f" ]; do
    [ -n "$__f" ] || continue
    [ -f "$__f" ] || continue
    if find "$__f" -mtime +"$__days" 2>/dev/null | grep -q .; then
      printf '旧日志: %s\n' "$(basename "$__f")"
      __n=$((__n + 1))
      if [ -n "$__apply" ]; then
        rm -f "$__f" || __rc=$SK_ERR
      fi
    fi
  done <<EOF
$(ls -1 "$__dir"/*.log "$__dir"/*.log.* 2>/dev/null)
EOF
  printf 'candidates=%s\n' "$__n"
  return "$__rc"
}

# cmd_clean_orphans APPLY —— 清理无主磁盘镜像
cmd_clean_orphans() {
  local __apply=${1:-} __disksdir="" __ref="" __f="" __rc=0
  __disksdir=$(vm_conf VM_DISK_DIR /var/lib/libvirt/images)
  vm_need_backend libvirt || return $?

  if [ ! -d "$__disksdir" ]; then
    log_info "磁盘目录不存在: $__disksdir"
    return 0
  fi

  # 收集所有 VM 引用的磁盘路径到临时清单
  __ref=$(mktemp "${TMPDIR:-/tmp}/vmtoolbox-refs.XXXXXX") || return "$SK_ERR"
  local __n="" __d=""
  while IFS= read -r __n || [ -n "$__n" ]; do
    [ -n "$__n" ] || continue
    if vm_disks __d "$__n" 2>/dev/null && [ -n "$__d" ]; then
      printf '%s\n' "$__d" >>"$__ref"
    fi
  done <<EOF
$(vm_list)
EOF

  log_info "扫描无主磁盘: $__disksdir"
  local __n2=0
  while IFS= read -r __f || [ -n "$__f" ]; do
    [ -n "$__f" ] || continue
    [ -f "$__f" ] || continue
    if ! grep -Fxq "$__f" "$__ref" 2>/dev/null; then
      printf '无主磁盘: %s\n' "$__f"
      __n2=$((__n2 + 1))
      if [ -n "$__apply" ]; then
        rm -f "$__f" || __rc=$SK_ERR
      fi
    fi
  done <<EOF
$(ls -1 "$__disksdir"/*.qcow2 "$__disksdir"/*.img 2>/dev/null)
EOF
  rm -f "$__ref"
  printf 'candidates=%s\n' "$__n2"
  return "$__rc"
}

cli_cmd clean "清理过期备份/快照/日志/无主磁盘（默认演练）" "clean [backups|snapshots|logs|orphans|all] [--apply] [--older-than DAYS]"
