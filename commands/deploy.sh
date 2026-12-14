#!/usr/bin/env bash
#
# deploy 子命令：离线部署（镜像库 → 新虚拟机 / 克隆）。
# 动作：preflight | images | create | clone
# 数据走 stdout，进度走 log_*。

cmd_deploy() {
  local __name="" __image="" __from="" __cpu="" __mem="" __disk=""
  local __net="" __full="" __nostart="" __action=""
  local __snap="" __live="" __backup="" __fromvm=""

  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __image --image -i 1
  cli_opt __from --from -f 1
  cli_opt __cpu --cpu "" 1
  cli_opt __mem --mem "" 1
  cli_opt __disk --disk "" 1
  cli_opt __net --net "" 1
  cli_opt __full --full
  cli_opt __nostart --no-start
  cli_opt __snap --snapshot -s 1
  cli_opt __live --live
  cli_opt __backup --backup -b 1
  cli_opt __fromvm --from-vm "" 1
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-preflight}
  case "$__action" in
    preflight | images | create | clone | from-backup) ;;
    *)
      vm_suggest_action "$__action" preflight images create clone from-backup
      return "$SK_USAGE"
      ;;
  esac

  case "$__action" in
    preflight)
      cmd_deploy_preflight
      return $?
      ;;
    images)
      cmd_deploy_images
      return $?
      ;;
  esac

  vm_need_backend libvirt || return $?

  case "$__action" in
    create)
      cmd_deploy_create "$__name" "$__image" "$__cpu" "$__mem" "$__disk" "$__net" "$__full" "$__nostart"
      ;;
    clone)
      cmd_deploy_clone "$__from" "$__name" "$__full" "$__snap" "$__live"
      ;;
    from-backup)
      cmd_deploy_from_backup "$__backup" "$__fromvm" "$__name" "$__cpu" "$__mem" "$__net" "$__nostart"
      ;;
  esac
}

# cmd_deploy_preflight —— 部署前检查（只读）
cmd_deploy_preflight() {
  local __cpu="" __mem="" __disk="" __img="" __dst="" __free_kb="" __need_kb=""
  __cpu=$(vm_conf VM_DEFAULT_CPU 2)
  __mem=$(vm_conf VM_DEFAULT_MEM 2048)
  __disk=$(vm_conf VM_DEFAULT_DISK 20)
  vm_images_dir __img
  __dst=$(vm_conf VM_DISK_DIR /var/lib/libvirt/images)

  vm_check_begin "部署预检"

  if os_has_cmd virsh; then
    vm_check_ok "工具可用: virsh"
  else
    vm_check_fail "工具缺失: virsh"
  fi
  if os_has_cmd qemu-img; then
    vm_check_ok "工具可用: qemu-img"
  else
    vm_check_fail "工具缺失: qemu-img"
  fi
  if [ -e /dev/kvm ]; then
    vm_check_ok "/dev/kvm 存在"
  else
    vm_check_warn "/dev/kvm 不存在"
  fi

  if [ -d "$__img" ] && [ -r "$__img" ]; then
    local __n=0
    __n=$(ls -1 "$__img"/*.qcow2 "$__img"/*.img "$__img"/*.iso 2>/dev/null | vm_count_lines)
    if [ "$__n" -gt 0 ]; then
      vm_check_ok "离线镜像库有 $__n 个镜像: $__img"
    else
      vm_check_warn "离线镜像库是空的: ${__img}（先把 qcow2/iso 放进去）"
    fi
  else
    vm_check_warn "离线镜像库目录不存在: $__img"
  fi

  # 磁盘空间
  __free_kb=$(df -Pk "$(dirname "$__dst")" 2>/dev/null | awk 'NR==2 {print $4}')
  if vm_is_number "$__free_kb"; then
    __need_kb=$((__disk * 1024 * 1024))
    if [ "$__free_kb" -gt "$__need_kb" ]; then
      vm_check_ok "磁盘空间足够（$(vm_human_size $((__free_kb * 1024))) 可用 ≥ $__disk G）"
    elif [ "$__free_kb" -gt $(( __need_kb / 2 )) ]; then
      vm_check_warn "磁盘空间紧张（可用 $(vm_human_size $((__free_kb * 1024)))，建议 ≥ $__disk G）"
    else
      vm_check_fail "磁盘空间不足（可用 $(vm_human_size $((__free_kb * 1024))) < $__disk G）"
    fi
  else
    vm_check_skip "无法读取磁盘剩余空间"
  fi

  # 内存
  local __mfree="" __mtotal=""
  if os_has_cmd free; then
    __mtotal=$(free -m 2>/dev/null | awk '/Mem:/ {print $2}')
    __mfree=$(free -m 2>/dev/null | awk '/Mem:/ {print $4}')
    if vm_is_number "$__mtotal"; then
      if [ "${__mfree:-0}" -gt "$__mem" ]; then
        vm_check_ok "内存充足（${__mfree}M 可用，VM 默认 $__mem M）"
      else
        vm_check_warn "内存偏紧（${__mfree}M 可用，VM 默认 $__mem M）"
      fi
    fi
  fi

  vm_check_end
}

# cmd_deploy_images —— 列出离线镜像库
cmd_deploy_images() {
  local __dir="" __f="" __sz=0 __fmt="" __vs=""
  vm_images_dir __dir
  if [ ! -d "$__dir" ]; then
    log_error "离线镜像库不存在: ${__dir}（先建目录并放入 qcow2/iso）"
    return "$SK_PRECOND"
  fi
  printf '%-40s %10s %s\n' "NAME" "SIZE" "FORMAT"
  local __found=0
  for __f in "$__dir"/*.qcow2 "$__dir"/*.img "$__dir"/*.iso; do
    [ -f "$__f" ] || continue
    __found=1
    vm_file_size __sz "$__f"
    __fmt="file"
    if os_has_cmd qemu-img; then
      __fmt=$(qemu-img info "$__f" 2>/dev/null | awk -F': ' '/^file format/ {print $2}')
      [ -n "$__fmt" ] || __fmt="file"
    fi
    printf '%-40s %10s %s\n' "$(basename "$__f")" "$(vm_human_size "$__sz")" "$__fmt"
  done
  if [ "$__found" -eq 0 ]; then
    printf '%s\n' "(空)"
  fi
  return 0
}

# cmd_deploy_create —— 从离线镜像创建虚拟机
cmd_deploy_create() {
  local __name=${1:-} __image=${2:-} __cpu=${3:-} __mem=${4:-} __disk=${5:-}
  local __net=${6:-} __full=${7:-} __nostart=${8:-}
  local __imgdir="" __diskdir="" __imgpath="" __newdisk="" __xmlf=""
  local __uuid="" __cpu_ok="" __mem_ok="" __disk_ok="" __net_ok=""

  if [ -z "$__name" ]; then
    if [ -t 0 ]; then
      ask __name "新虚拟机名称" "vm-$(vm_ts | tail -c 9)" "" || return $?
    fi
  fi
  if [ -z "$__image" ]; then
    log_error "需要 --image <镜像库里的文件名或绝对路径>"
    return "$SK_USAGE"
  fi
  if [ -z "$__name" ]; then
    log_error "需要 --name <虚拟机名>"
    return "$SK_USAGE"
  fi
  vm_req_name "虚拟机名" "$__name" || return $?
  vm_req_image "$__image" || return $?

  if vm_exists "$__name" 2>/dev/null; then
    log_error "虚拟机已存在: $__name"
    return "$SK_PRECOND"
  fi

  __cpu_ok=$(vm_conf VM_DEFAULT_CPU 2)
  __mem_ok=$(vm_conf VM_DEFAULT_MEM 2048)
  __disk_ok=$(vm_conf VM_DEFAULT_DISK 20)
  __net_ok=$(vm_conf VM_NETWORK default)
  if [ -n "$__cpu" ]; then __cpu_ok="$__cpu"; fi
  if [ -n "$__mem" ]; then __mem_ok="$__mem"; fi
  if [ -n "$__disk" ]; then __disk_ok="$__disk"; fi
  if [ -n "$__net" ]; then __net_ok="$__net"; fi

  # 交互向导：三个规格都没给时，带默认值逐项问（脚本传参则完全跳过）
  if [ -t 0 ] && [ -z "$__cpu" ] && [ -z "$__mem" ] && [ -z "$__disk" ]; then
    printf '\n'
    ask __cpu_ok "vCPU 核数" "$__cpu_ok" "" || return $?
    ask __mem_ok "内存 (MB)" "$__mem_ok" "" || return $?
    ask __disk_ok "磁盘 (GB)" "$__disk_ok" "" || return $?
    printf '\n'
  fi
  vm_req_num "CPU 核数" "$__cpu_ok" 1 64 || return $?
  vm_req_num "内存 MB" "$__mem_ok" 128 1048576 || return $?
  vm_req_num "磁盘 GB" "$__disk_ok" 1 65536 || return $?
  vm_req_name "网络名" "$__net_ok" || return $?

  vm_images_dir __imgdir
  __diskdir=$(vm_conf VM_DISK_DIR /var/lib/libvirt/images)
  case "$__image" in
    /*) __imgpath="$__image" ;;
    *) __imgpath="$__imgdir/$__image" ;;
  esac
  if [ ! -f "$__imgpath" ]; then
    log_error "镜像不存在: $__imgpath"
    return "$SK_PRECOND"
  fi
  fs_ensure_dir "$__diskdir" 755 || return "$SK_ERR"
  __newdisk="$__diskdir/$__name.qcow2"
  if [ -e "$__newdisk" ]; then
    log_error "目标磁盘已存在: $__newdisk"
    return "$SK_PRECOND"
  fi
  lock_acquire vmtoolbox-deploy 10 || return $?

  log_info "创建虚拟机: ${__name}（cpu=$__cpu_ok mem=${__mem_ok}M disk=${__disk_ok}G net=${__net_ok}）"

  # 磁盘
  if [ -n "$__full" ]; then
    log_info "全量拷贝镜像（--full）"
    if os_has_cmd qemu-img; then
      run qemu-img convert -O qcow2 "$__imgpath" "$__newdisk" || return $?
    else
      run cp "$__imgpath" "$__newdisk" || return $?
    fi
  else
    log_info "链接克隆（默认）"
    if os_has_cmd qemu-img; then
      local __fmt=""
      __fmt=$(qemu-img info "$__imgpath" 2>/dev/null | awk -F': ' '/^file format/ {print $2}')
      [ -n "$__fmt" ] || __fmt=qcow2
      run qemu-img create -f qcow2 -F "$__fmt" -b "$__imgpath" "$__newdisk" "${__disk_ok}G" ||
        return $?
    else
      log_error "没有 qemu-img，无法链接克隆（或用 --full 全量拷贝）"
      return "$SK_PRECOND"
    fi
  fi

  # 域 XML
  __uuid=$(uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid 2>/dev/null || date +%s)
  __xmlf="${TMPDIR:-/tmp}/vmtoolbox-create-$__name.xml"
  cat >"$__xmlf" <<EOF
<domain type='kvm'>
  <name>$__name</name>
  <uuid>$__uuid</uuid>
  <memory unit='MiB'>$__mem_ok</memory>
  <vcpu placement='static'>$__cpu_ok</vcpu>
  <os>
    <type arch='x86_64' machine='pc'>hvm</type>
    <boot dev='hd'/>
  </os>
  <devices>
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2'/>
      <source file='$__newdisk'/>
      <target dev='vda' bus='virtio'/>
    </disk>
    <interface type='network'>
      <source network='$__net_ok'/>
      <model type='virtio'/>
    </interface>
    <graphics type='vnc' port='-1' autoport='yes'/>
    <console type='pty'/>
  </devices>
</domain>
EOF

  vm_define_file "$__xmlf" || return $?
  rm -f "$__xmlf"
  log_ok "域已定义: $__name"

  if [ -z "$__nostart" ]; then
    vm_start "$__name" || return $?
    log_ok "虚拟机已启动: $__name"
  fi

  vm_history_add "deploy.create" "$__name" "cpu=$__cpu_ok mem=$__mem_ok disk=$__disk_ok image=$__image"
  log_info "下一步: vmtoolbox vm info -n $__name"
  printf '%s\n' "$__name"
  return 0
}

# cmd_deploy_clone —— 克隆现有虚拟机
cmd_deploy_clone() {
  local __from=${1:-} __name=${2:-} __full=${3:-} __snap=${4:-} __live=${5:-}
  local __disksdir="" __srcxml="" __s="" __base="" __n=0
  local __newfile="" __sdisks="" __nxml="" __tmp_snap="" __rc=0

  if [ -z "$__from" ] || [ -z "$__name" ]; then
    if [ -t 0 ]; then
      [ -n "$__from" ] || vm_ask_name __from "选择源虚拟机（克隆来源）" || return $?
      [ -n "$__name" ] || ask __name "新虚拟机名称" "clone-$(vm_ts | tail -c 9)" "" || return $?
    fi
  fi
  # 交互补问：要不要基于某个快照（留空=拷当前磁盘）
  if [ -t 0 ] && [ -z "$__snap" ] && [ -z "$__live" ] && [ -n "$__from" ]; then
    ask __snap "源快照名（留空=直接拷当前磁盘）" "" "" || true
  fi
  if [ -z "$__from" ] || [ -z "$__name" ]; then
    log_error "需要 --from <源VM> --name <新VM>"
    return "$SK_USAGE"
  fi
  vm_req_name "源虚拟机名" "$__from" || return $?
  vm_req_name "新虚拟机名" "$__name" || return $?
  if [ -n "$__snap" ]; then
    vm_req_name "快照名" "$__snap" || return $?
  fi
  if ! vm_exists "$__from" 2>/dev/null; then
    log_error "源虚拟机不存在: $__from"
    return "$SK_PRECOND"
  fi
  if vm_exists "$__name" 2>/dev/null; then
    log_error "目标虚拟机已存在: $__name"
    return "$SK_PRECOND"
  fi
  if [ -n "$__snap" ] && vm_is_running "$__from" 2>/dev/null; then
    log_error "从快照克隆需要源虚拟机关机: ${__from}（在线拷贝请用 --live）"
    return "$SK_PRECOND"
  fi
  if [ -z "$__live" ] && [ -z "$__snap" ] && vm_is_running "$__from" 2>/dev/null; then
    log_error "源虚拟机在运行，先关机再克隆（或用 --live 在线拷贝）: $__from"
    return "$SK_PRECOND"
  fi
  lock_acquire vmtoolbox-deploy 10 || return $?

  __disksdir=$(vm_conf VM_DISK_DIR /var/lib/libvirt/images)
  __srcxml=$(vm_domxml __s "$__from") || return $?
  __sdisks=$(vm_disks __s "$__from")

  # 基于快照克隆：临时快照护航 —— 记录当前 → 回滚到目标快照 → 拷盘 → 滚回 → 删临时
  if [ -n "$__snap" ]; then
    __tmp_snap="vmtoolbox-preclone-$(vm_ts)"
    log_info "创建临时快照护航: $__tmp_snap"
    vm_snap_create "$__from" "$__tmp_snap" "clone guard" || {
      rm -f "$__srcxml"
      return $?
    }
    log_info "回滚到目标快照: $__snap"
    if ! run --no-die vm_virsh snapshot-revert "$__from" "$__snap"; then
      log_error "回滚到快照失败: ${__snap}（源机未被改动，安全）"
      vm_snap_delete "$__from" "$__tmp_snap" || true
      rm -f "$__srcxml"
      return "$SK_ERR"
    fi
    # 快照带运行态时 revert 会把源机拉起来；拷盘前先确保关机
    if vm_is_running "$__from" 2>/dev/null; then
      vm_shutdown "$__from" || true
      local __i=0
      while vm_is_running "$__from" && [ "$__i" -lt 15 ]; do
        sleep 1
        __i=$((__i + 1))
      done
      vm_is_running "$__from" 2>/dev/null && vm_stop "$__from" || true
    fi
  fi

  if [ -n "$__live" ]; then
    log_warn "在线拷贝为崩溃一致性副本（源机不停机；要干净状态先关机或用快照）"
  fi
  log_info "克隆: $__from → $__name${__snap:+（快照 ${__snap}）}"

  # 拷磁盘（失败也必须先把源机滚回临时快照）
  __rc=0
  while IFS= read -r __s || [ -n "$__s" ]; do
    [ -n "$__s" ] || continue
    [ -f "$__s" ] || continue
    __base=$(basename "$__s")
    __newfile="$__disksdir/$__name-${__base}"
    if [ -e "$__newfile" ]; then
      log_error "目标磁盘已存在: $__newfile"
      __rc=$SK_PRECOND
      break
    fi
    log_info "拷贝磁盘: $__base"
    if os_has_cmd qemu-img; then
      run --no-die qemu-img convert -O qcow2 "$__s" "$__newfile" || {
        __rc=$?
        break
      }
    else
      run --no-die cp "$__s" "$__newfile" || {
        __rc=$?
        break
      }
    fi
    __n=$((__n + 1))
  done <<EOF
$__sdisks
EOF

  # 源机状态复位（无论成败）
  if [ -n "$__tmp_snap" ]; then
    log_info "恢复源机状态: $__tmp_snap"
    if ! run --no-die vm_virsh snapshot-revert "$__from" "$__tmp_snap"; then
      log_error "源机复位失败！可能停在快照 $__snap 上，手动执行:"
      log_error "  virsh snapshot-revert $__from $__tmp_snap"
      rm -f "$__srcxml"
      return "$SK_ERR"
    fi
    vm_snap_delete "$__from" "$__tmp_snap" || true
  fi

  if [ "$__rc" -ne 0 ]; then
    rm -f "$__srcxml"
    return "$__rc"
  fi

  # XML 变换：新名、去 uuid/mac、改磁盘路径
  __nxml="${TMPDIR:-/tmp}/vmtoolbox-clone-$__name.xml"
  sed -e "s|<name>$__from</name>|<name>$__name</name>|" \
      -e '/<uuid>/d' \
      -e '/<mac address=/d' \
      "$__srcxml" >"$__nxml"

  while IFS= read -r __s || [ -n "$__s" ]; do
    [ -n "$__s" ] || continue
    [ -f "$__s" ] || continue
    __base=$(basename "$__s")
    __newfile="$__disksdir/$__name-${__base}"
    sed -i.tmp "s|source file='$__s'|source file='$__newfile'|" "$__nxml" && rm -f "$__nxml.tmp"
  done <<EOF
$__sdisks
EOF

  vm_define_file "$__nxml" || {
    rm -f "$__srcxml" "$__nxml"
    return $?
  }
  rm -f "$__srcxml" "$__nxml"
  log_ok "克隆完成: ${__name}（$__n 个磁盘${__snap:+，来自快照 $__snap}${__live:+，在线}）"
  vm_history_add "deploy.clone" "$__name" "from=$__from${__snap:+ snap=$__snap}${__live:+ live=1}"
  log_info "下一步: vmtoolbox vm info -n $__name"
  printf '%s\n' "$__name"
  return 0
}

# cmd_deploy_from_backup SRC FROMVM NAME CPU MEM NET NOSTART —— 从备份重新部署
# 灾难恢复路径：备份目录或 .tar.gz → 校验 → 挑虚机 → 落新磁盘（新身份）→ 定义 → 启动。
# 规格：--cpu/--mem/--net 可改（写回 XML）；磁盘大小以备份为准。
cmd_deploy_from_backup() {
  local __src=${1:-} __fromvm=${2:-} __name=${3:-} __cpu=${4:-} __mem=${5:-}
  local __net=${6:-} __nostart=${7:-}
  local __bdir="" __vms="" __n=0 __one="" __xml="" __newxml=""
  local __disksdir="" __s="" __base="" __newfile="" __nxmlbase=""

  # 交互补参：备份源 → 备份内虚机 → 新名字
  if [ -t 0 ] && [ -z "$__src" ]; then
    local __root="" __latest="" __c="" __choices=""
    vm_backup_root __root
    if [ -d "$__root" ]; then
      while IFS= read -r __c || [ -n "$__c" ]; do
        [ -n "$__c" ] || continue
        [ -d "$__root/$__c" ] || continue
        __choices="$__choices $__c"
      done <<EOF
$(ls -1t "$__root" 2>/dev/null)
EOF
    fi
    if [ -z "$__choices" ]; then
      log_error "没有可用备份（先跑 backup all）"
      return "$SK_PRECOND"
    fi
    printf '\n可用备份:\n'
    __n=0
    for __c in $__choices; do
      __n=$((__n + 1))
      printf '  %2d) %s\n' "$__n" "$__c"
    done
    ask __one "选择备份（编号或名字）" "" "" || return $?
    if vm_is_number "$__one"; then
      __src=$(printf '%s\n' $__choices | sed -n "${__one}p")
    else
      __src="$__one"
    fi
  fi
  if [ -z "$__src" ]; then
    log_error "需要 -b/--backup <备份目录或 .tar.gz>"
    return "$SK_USAGE"
  fi

  # 摆渡 + 完整性闸
  vm_stage_backup "$__src" __bdir || return $?
  log_info "校验备份完整性…"
  vm_backup_verify "$__bdir" || return $?

  __vms=$(vm_backup_list_vms "$__bdir")
  if [ -z "$__vms" ]; then
    log_error "备份里没有虚拟机: $__bdir"
    return "$SK_PRECOND"
  fi

  if [ -z "$__fromvm" ]; then
    __n=$(printf '%s\n' "$__vms" | vm_count_lines)
    if [ "$__n" -eq 1 ]; then
      __fromvm=$__vms
    elif [ -t 0 ]; then
      printf '\n备份内虚拟机:\n'
      __i=0
      while IFS= read -r __one || [ -n "$__one" ]; do
        [ -n "$__one" ] || continue
        __i=$((__i + 1))
        printf '  %2d) %s\n' "$__i" "$__one"
      done <<EOF
$__vms
EOF
      ask __fromvm "选择要部署的虚拟机（编号或名字）" "" "" || return $?
      if vm_is_number "$__fromvm"; then
        __fromvm=$(printf '%s\n' "$__vms" | sed -n "${__fromvm}p")
      fi
    else
      log_error "备份内有 $__n 台虚拟机，需要 --from-vm 指定"
      return "$SK_USAGE"
    fi
  fi
  vm_req_name "备份内虚拟机名" "$__fromvm" || return $?
  __xml="$__bdir/vms/$__fromvm/domain.xml"
  if [ ! -f "$__xml" ]; then
    log_error "备份里没有虚拟机 ${__fromvm}（可选: $(printf '%s' "$__vms" | tr '\n' ' ')）"
    return "$SK_PRECOND"
  fi

  if [ -z "$__name" ]; then
    if [ -t 0 ]; then
      ask __name "新虚拟机名称" "$__fromvm" "" || return $?
    else
      __name=$__fromvm
    fi
  fi
  vm_req_name "新虚拟机名" "$__name" || return $?
  if [ -n "$__cpu" ]; then vm_req_num "CPU 核数" "$__cpu" 1 64 || return $?; fi
  if [ -n "$__mem" ]; then vm_req_num "内存 MB" "$__mem" 128 1048576 || return $?; fi
  if [ -n "$__net" ]; then vm_req_name "网络名" "$__net" || return $?; fi
  if vm_exists "$__name" 2>/dev/null; then
    log_error "目标虚拟机已存在: $__name"
    return "$SK_PRECOND"
  fi

  lock_acquire vmtoolbox-deploy 10 || return $?
  __disksdir=$(vm_conf VM_DISK_DIR /var/lib/libvirt/images)
  fs_ensure_dir "$__disksdir" 755 || return "$SK_ERR"

  log_info "从备份重新部署: $__fromvm → ${__name}（源: $(basename "$__bdir")）"

  # 磁盘：按备份内文件逐块落新身份名
  local __rc=0
  while IFS= read -r __s || [ -n "$__s" ]; do
    [ -n "$__s" ] || continue
    [ -f "$__s" ] || continue
    case "$__s" in
      *.xml) continue ;;
    esac
    __base=$(basename "$__s")
    __newfile="$__disksdir/$__name-${__base}"
    if [ -e "$__newfile" ]; then
      log_error "目标磁盘已存在: $__newfile"
      __rc=$SK_PRECOND
      break
    fi
    log_info "落盘: $__base"
    if os_has_cmd qemu-img; then
      run --no-die qemu-img convert -O qcow2 "$__s" "$__newfile" || { __rc=$?; break; }
    else
      run --no-die cp "$__s" "$__newfile" || { __rc=$?; break; }
    fi
  done <<EOF
$(ls -1 "$__bdir/vms/$__fromvm"/* 2>/dev/null)
EOF
  if [ "$__rc" -ne 0 ]; then
    return "$__rc"
  fi

  # XML 改写：新名/去 uuid+mac/磁盘路径/规格
  __nxmlbase="${TMPDIR:-/tmp}/vmtoolbox-frombackup-$__name.xml"
  sed -e "s|<name>$__fromvm</name>|<name>$__name</name>|" \
      -e '/<uuid>/d' \
      -e '/<mac address=/d' \
      "$__xml" >"$__nxmlbase"
  while IFS= read -r __s || [ -n "$__s" ]; do
    [ -n "$__s" ] || continue
    [ -f "$__s" ] || continue
    __base=$(basename "$__s")
    __newfile="$__disksdir/$__name-${__base}"
    sed -i.tmp "s|source file='$__s'|source file='$__newfile'|" "$__nxmlbase" 2>/dev/null ||
      sed -i.tmp "s|file=\"$__s\"|file=\"$__newfile\"|" "$__nxmlbase"
    rm -f "$__nxmlbase.tmp"
  done <<EOF
$(ls -1 "$__bdir/vms/$__fromvm"/* 2>/dev/null)
EOF
  if [ -n "$__cpu" ]; then
    sed -i.tmp "s|<vcpu[^>]*>[0-9]*</vcpu>|<vcpu placement='static'>$__cpu</vcpu>|" "$__nxmlbase" && rm -f "$__nxmlbase.tmp"
  fi
  if [ -n "$__mem" ]; then
    sed -i.tmp "s|<memory unit='[^']*'>[0-9]*</memory>|<memory unit='MiB'>$__mem</memory>|" "$__nxmlbase" && rm -f "$__nxmlbase.tmp"
  fi
  if [ -n "$__net" ]; then
    sed -i.tmp "s|<source network='[^']*'|<source network='$__net'|" "$__nxmlbase" && rm -f "$__nxmlbase.tmp"
  fi

  vm_define_file "$__nxmlbase" || {
    rm -f "$__nxmlbase"
    return $?
  }
  rm -f "$__nxmlbase"

  if [ -z "$__nostart" ]; then
    vm_start "$__name" || return $?
  fi
  vm_history_add "deploy.from-backup" "$__name" "src=$__fromvm backup=$(basename "$__bdir")${__cpu:+ cpu=$__cpu}${__mem:+ mem=$__mem}"
  log_ok "重新部署完成: $__name"
  log_info "下一步: vmtoolbox vm info -n $__name"
  printf '%s\n' "$__name"
  return 0
}

cli_cmd deploy "离线部署（preflight/images/create/clone/from-backup 灾备重部署）" "deploy [preflight|images|create|clone|from-backup] [-n NAME] [--image FILE] [--from VM] [--backup SRC] [--from-vm VM] [--snapshot SNAP] [--live] [--cpu N] [--mem MB] [--net NET] [--no-start]"
