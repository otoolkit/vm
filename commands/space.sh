#!/usr/bin/env bash
#
# space 子命令：空间用量分析（只读）。
# 动作：report | analyze | backups

cmd_space() {
  local __top=10 __action=""

  cli_opt_init
  cli_opt __top --top -t 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-report}
  case "$__action" in
    report | analyze | backups) ;;
    *)
      log_error "未知动作: ${__action}（可用: report|analyze|backups）"
      return "$SK_USAGE"
      ;;
  esac

  case "$__action" in
    report)
      cmd_space_report
      ;;
    analyze)
      cmd_space_analyze "$__top"
      ;;
    backups)
      cmd_space_backups
      ;;
  esac
}

# cmd_space_report —— 宿主机 + 各 VM 磁盘 + 目录
cmd_space_report() {
  local __diskdir="" __root="" __imgdir="" __cdir="" __n="" __d="" __sz=0 __vs=""

  printf '=== 宿主机挂载点 ===\n'
  df -h 2>/dev/null | awk 'NR==1 || $NF=="/" || $NF ~ /var|home/' | sed 's/^/  /'

  printf '\n=== 目录占用 ===\n'
  vm_backup_root __root
  vm_images_dir __imgdir
  vm_collect_root __cdir
  __diskdir=$(vm_conf VM_DISK_DIR /var/lib/libvirt/images)
  printf '  %-40s %s\n' "备份 $__root" "$(vm_human_size "$(vm_dir_size_bytes "$__root" 2>/dev/null || echo 0)")"
  printf '  %-40s %s\n' "镜像库 $__imgdir" "$(vm_human_size "$(vm_dir_size_bytes "$__imgdir" 2>/dev/null || echo 0)")"
  printf '  %-40s %s\n' "磁盘目录 $__diskdir" "$(vm_human_size "$(vm_dir_size_bytes "$__diskdir" 2>/dev/null || echo 0)")"
  printf '  %-40s %s\n' "收集目录 $__cdir" "$(vm_human_size "$(vm_dir_size_bytes "$__cdir" 2>/dev/null || echo 0)")"

  printf '\n=== 虚拟机磁盘 ===\n'
  printf '%-24s %10s %10s %s\n' "VM" "ACTUAL" "VIRTUAL" "PATH"
  local __disks=""
  while IFS= read -r __n || [ -n "$__n" ]; do
    [ -n "$__n" ] || continue
    if ! vm_disks __disks "$__n" 2>/dev/null; then
      continue
    fi
    while IFS= read -r __d || [ -n "$__d" ]; do
      [ -n "$__d" ] || continue
      [ -f "$__d" ] || continue
      vm_file_size __sz "$__d"
      __vs=""
      if os_has_cmd qemu-img; then
        __vs=$(qemu-img info "$__d" 2>/dev/null | awk -F'[( )]+' '/virtual size/ {print $4}')
        [ -n "$__vs" ] || __vs="-"
      fi
      printf '%-24s %10s %10s %s\n' "$__n" "$(vm_human_size "$__sz")" "${__vs:--}" "$__d"
    done <<EOF
$__disks
EOF
  done <<EOF
$(vm_list 2>/dev/null)
EOF
  return 0
}

# cmd_space_analyze TOP —— 空间大户
cmd_space_analyze() {
  local __top=${1:-10} __diskdir="" __root="" __d=""
  vm_is_number "$__top" || __top=10
  __diskdir=$(vm_conf VM_DISK_DIR /var/lib/libvirt/images)
  vm_backup_root __root

  printf '=== 磁盘目录最大 %s 个文件 ===\n' "$__top"
  if [ -d "$__diskdir" ]; then
    du -ak "$__diskdir" 2>/dev/null | sort -rn | head -"$__top" | awk '{printf "  %s  %s\n", $1"K", $2}'
  else
    printf '  (目录不存在: %s)\n' "$__diskdir"
  fi

  printf '\n=== 备份目录最大 %s 个 ===\n' "$__top"
  if [ -d "$__root" ]; then
    du -ak "$__root" 2>/dev/null | sort -rn | head -"$__top" | awk '{printf "  %s  %s\n", $1"K", $2}'
  else
    printf '  (目录不存在: %s)\n' "$__root"
  fi
  return 0
}

# cmd_space_backups —— 备份清单与年龄
cmd_space_backups() {
  local __root="" __d="" __mtime="" __age_h="" __size=0
  vm_backup_root __root
  if [ ! -d "$__root" ]; then
    if [ -e "$__root" ]; then
      log_error "备份根目录不是目录: $__root"
      return "$SK_PRECOND"
    fi
    log_info "备份根目录不存在: $__root"
    printf 'total=0\n'
    return 0
  fi
  printf '%-32s %10s %8s %s\n' "NAME" "SIZE" "AGE(H)" "CREATED"
  local __n=0
  while IFS= read -r __d || [ -n "$__d" ]; do
    [ -n "$__d" ] || continue
    [ -d "$__d" ] || continue
    __mtime=$(stat -c '%Y' "$__d" 2>/dev/null || stat -f '%m' "$__d" 2>/dev/null || echo 0)
    __age_h=$((($(date +%s) - __mtime) / 3600))
    __size=$(vm_dir_size_bytes "$__d")
    printf '%-32s %10s %8s %s\n' \
      "$(basename "$__d")" "$(vm_human_size "$__size")" "$__age_h" \
      "$(date -d "@$__mtime" '+%F %T' 2>/dev/null || date -r "$__mtime" '+%F %T' 2>/dev/null)"
    __n=$((__n + 1))
  done <<EOF
$(ls -1d "$__root"/* 2>/dev/null)
EOF
  printf 'total=%s\n' "$__n"
  return 0
}

cli_cmd space "空间用量分析（report/analyze/backups）" "space [report|analyze|backups] [-t TOP]"
