#!/usr/bin/env bash
#
# vmToolbox 共享层（基础库）：后端探测、虚拟机生命周期、快照、备份原语、检查记账。
#
# 两重身份：
#   1. commands/*.sh 只调这里的 vm_* 函数，不直接摸 virsh / qemu-img —— 换后端只改这一层。
#   2. 外部工程可以 source 本文件复用（前置：先 source shellkit 的 bootstrap.sh，
#      并自行 conf_init）；vm_* 前缀即公开 API 边界，其余以下划线开头的都是内部函数。
#
# 约定（与 shellkit 一致）：
#   - stdout 只给数据；进度与结论走 log_*（stderr）
#   - 出参用 printf -v，不直接改调用方变量（Bash 3.2 没有 nameref）
#   - Bash 3.2 兼容：禁 declare -A / local -n / mapfile / ${v^^} / [[ -v ]]
#   - 空数组遍历写成 ${arr[@]+"${arr[@]}"}

# ---------- 常量 ----------

# 检查项状态词（health / doctor 报告的前缀）
VM_ST_OK=" OK "
VM_ST_WARN="WARN"
VM_ST_FAIL="FAIL"
VM_ST_SKIP="SKIP"

# ---------- 出参赋值（带保留名校验）----------
# 本库所有「printf -v 出参」都走这里：出参变量名若撞上库内部命名空间
# _vmx_*，会静默写进库的局部变量 —— 那种 bug 运行期看不出来，必须挡住。

# _vm_out VARNAME VALUE —— 把 VALUE 写进调用方的 VARNAME
# @exitcode 0 成功
# @exitcode 2 变量名为空或落在保留命名空间 _vmx_*
_vm_out() {
  local _vmx_t=${1:-} _vmx_v=${2:-}
  # 挡掉会被静默写坏的名字：空、以及 _vm_out 自己 / 出参持有者的局部名
  # （其余 _vmx_* 是各函数自己的局部，同名撞车要靠调用方避让，这里管不了）
  case "$_vmx_t" in
    '' | _vmx_t | _vmx_v | _vmx_tgt)
      log_error "reserved variable name: ${_vmx_t:-}"
      return "$SK_USAGE"
      ;;
  esac
  printf -v "$_vmx_t" '%s' "$_vmx_v"
  return 0
}

# ---------- 配置取值（显式参数 > 环境变量 > 配置文件 > 默认值）----------

# vm_conf KEY DEFAULT —— 取值并去掉首尾空白
vm_conf() {
  local _vmx_key=${1:-} _vmx_default=${2:-} _vmx_raw=""
  _vmx_raw=$(conf_get_any "$_vmx_key" "$_vmx_default")
  str_trim _vmx_raw
  printf '%s\n' "$_vmx_raw"
}

# ---------- 路径与时间 ----------

# vm_ts —— 时间戳（备份目录名用）
vm_ts() {
  date +%Y%m%d%H%M%S
}

# vm_backup_root OUTVAR —— 备份根目录（默认 /var/backups/vmtoolbox）
vm_backup_root() {
  local _vmx_tgt=${1:-} _vmx_d=""
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  _vmx_d=$(vm_conf BACKUP_DIR "/var/backups/vmtoolbox")
  _vm_out "$1" "$_vmx_d"
  return 0
}

# vm_collect_root OUTVAR —— 收集产物根目录（默认 /var/tmp/vmtoolbox）
vm_collect_root() {
  local _vmx_tgt=${1:-} _vmx_d=""
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  _vmx_d=$(vm_conf COLLECT_DIR "/var/tmp/vmtoolbox")
  _vm_out "$1" "$_vmx_d"
  return 0
}

# vm_images_dir OUTVAR —— 离线镜像库目录（默认 /var/lib/vmtoolbox/images）
vm_images_dir() {
  local _vmx_tgt=${1:-} _vmx_d=""
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  _vmx_d=$(vm_conf VM_IMAGES_DIR "/var/lib/vmtoolbox/images")
  _vm_out "$1" "$_vmx_d"
  return 0
}

# vm_state_dir OUTVAR —— 工具状态/记录目录（默认 /var/lib/vmtoolbox/state）
vm_state_dir() {
  local _vmx_tgt=${1:-} _vmx_d=""
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  _vmx_d=$(vm_conf VM_STATE_DIR "/var/lib/vmtoolbox/state")
  _vm_out "$1" "$_vmx_d"
  return 0
}

# vm_new_backup_dir OUTVAR [TAG] —— 建一个 <root>/<TAG>-<ts> 并把路径写进 OUTVAR
vm_new_backup_dir() {
  local _vmx_tgt=${1:-} _vmx_tag=${2:-backup} _vmx_root="" _vmx_dir=""
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  vm_backup_root _vmx_root
  _vmx_dir="$_vmx_root/$_vmx_tag-$(vm_ts)"
  fs_ensure_dir "$_vmx_dir" 700 || return "$SK_ERR"
  _vm_out "$1" "$_vmx_dir"
  return 0
}

# ---------- 后端与工具 ----------

# vm_backend OUTVAR —— 当前后端：libvirt | qemu | none
# VM_BACKEND 可显式指定 auto|libvirt|qemu|none；auto 时先 virsh 后 qemu-img。
vm_backend() {
  local _vmx_tgt=${1:-} _vmx_b=""
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  _vmx_b=$(vm_conf VM_BACKEND "auto")
  case "$_vmx_b" in
    libvirt | qemu | none)
      # 显式指定必须原样生效；none 曾落进探测分支，在装了 virsh 的机器上
      # 返回 libvirt（VM_BACKEND=none 强制用例在181实测失败）
      _vm_out "$1" "$_vmx_b"
      return 0
      ;;
  esac
  # 只看到 virsh 命令不算有 libvirt：libvirtd 没起来/URI 不通时，vm list 等
  # 读路径会得到空列表并 rc=0（误导）。先用 virsh uri 验证能连上 libvirt。
  if os_has_cmd virsh && vm_virsh -q uri >/dev/null 2>&1; then
    _vm_out "$1" "libvirt"
  elif os_has_cmd qemu-img; then
    _vm_out "$1" "qemu"
  else
    _vm_out "$1" "none"
  fi
  return 0
}

# vm_need_backend WANT —— 后端不满足返回 SK_PRECOND（WANT: libvirt|qemu）
vm_need_backend() {
  local _vmx_want=${1:-} _vmx_cur=""
  vm_backend _vmx_cur
  if [ "$_vmx_cur" = "$_vmx_want" ]; then
    return 0
  fi
  # libvirt 后端同时覆盖 qemu 能力；只要求 qemu 时 libvirt 也算够
  if [ "$_vmx_want" = "qemu" ] && [ "$_vmx_cur" = "libvirt" ]; then
    return 0
  fi
  if [ "$_vmx_cur" = "none" ] && os_has_cmd virsh; then
    log_error "需要 $_vmx_want 后端，但 virsh 存在却连不上 libvirt（检查 libvirtd 或 VM_LIBVIRT_URI）"
  elif [ "$_vmx_cur" = "none" ]; then
    log_error "需要 $_vmx_want 后端，当前是 none（离线环境请先安装 virsh/qemu-img）"
  else
    log_error "需要 $_vmx_want 后端，当前是 ${_vmx_cur}（离线环境请先安装 virsh/qemu-img）"
  fi
  return "$SK_PRECOND"
}

# vm_need_tools TOOL... —— 缺任何一个返回 SK_PRECOND，列出缺哪些
vm_need_tools() {
  local _vmx_missing="" _vmx_t=""
  for _vmx_t in "$@"; do
    if ! os_has_cmd "$_vmx_t"; then
      _vmx_missing="$_vmx_missing $_vmx_t"
    fi
  done
  if [ -n "$_vmx_missing" ]; then
    log_error "缺少工具:${_vmx_missing}（离线环境请先安装后重试）"
    return "$SK_PRECOND"
  fi
  return 0
}

# vm_virsh [-q] [ARGS...] —— 走 VM_LIBVIRT_URI 的 virsh 调用（数据/状态由调用方处理）
#
# -q：压掉 virsh 自己的 stderr（读路径只要数据，不要 libvirtd 的噪声）。
# 为什么安静标志收进这里而不是写在调用点的 `2>/dev/null`：那会把本函数的
# log_debug 一起吞掉，--verbose 就看不到后端到底跑了什么（issue#3）。
vm_virsh() {
  local _vmx_uri="" _vmx_quiet=""
  if [ "${1:-}" = "-q" ]; then
    _vmx_quiet=1
    shift
  fi
  _vmx_uri=$(vm_conf VM_LIBVIRT_URI "")
  # --verbose（SHELLKIT_DEBUG=1）时把每次后端调用打到 stderr
  log_debug "virsh${_vmx_uri:+ -c $_vmx_uri} $*"
  if [ -n "$_vmx_quiet" ]; then
    if [ -n "$_vmx_uri" ]; then
      virsh -c "$_vmx_uri" "$@" 2>/dev/null
    else
      virsh "$@" 2>/dev/null
    fi
  else
    if [ -n "$_vmx_uri" ]; then
      virsh -c "$_vmx_uri" "$@"
    else
      virsh "$@"
    fi
  fi
}

# vm_tool_version CMD —— 工具版本号（各家参数不一致，逐个试）；解析不出输出 ?
vm_tool_version() {
  local _vmx_c=${1:-} _vmx_line=""
  if [ -z "$_vmx_c" ] || ! os_has_cmd "$_vmx_c"; then
    printf '\n'
    return 1
  fi
  _vmx_line=$("$_vmx_c" --version 2>/dev/null | head -1)
  if [ -z "$_vmx_line" ]; then
    _vmx_line=$("$_vmx_c" version 2>/dev/null | head -1)
  fi
  if [ -z "$_vmx_line" ]; then
    _vmx_line=$("$_vmx_c" -v 2>/dev/null | head -1)
  fi
  printf '%s\n' "${_vmx_line:-?}"
  return 0
}

# ---------- 虚拟机生命周期（libvirt 后端）----------

# vm_list —— 全部虚拟机名（含关机），每行一个；stdout
vm_list() {
  vm_virsh -q list --all --name | sed '/^$/d'
}

# vm_exists NAME —— 域是否存在
vm_exists() {
  local _vmx_name=${1:-}
  [ -n "$_vmx_name" ] || return "$SK_USAGE"
  vm_virsh -q dominfo "$_vmx_name" >/dev/null
}

# vm_state OUTVAR NAME —— 域状态（running / shut off / paused / ...）
vm_state() {
  local _vmx_tgt=${1:-} _vmx_name=${2:-} _vmx_st=""
  if [ -z "$_vmx_tgt" ] || [ -z "$_vmx_name" ]; then
    return "$SK_USAGE"
  fi
  _vmx_st=$(vm_virsh -q domstate "$_vmx_name" | head -1)
  str_trim _vmx_st
  _vm_out "$1" "$_vmx_st"
  return 0
}

# vm_is_running NAME —— 状态为 running 返回 0
vm_is_running() {
  local _vmx_name=${1:-} _vmx_s=""
  vm_state _vmx_s "$_vmx_name" || return "$SK_ERR"
  [ "$_vmx_s" = "running" ]
}

# vm_start NAME —— 启动
vm_start() {
  local _vmx_name=${1:-}
  [ -n "$_vmx_name" ] || return "$SK_USAGE"
  run vm_virsh start "$_vmx_name"
}

# vm_shutdown NAME —— 优雅关机（ACPI）
vm_shutdown() {
  local _vmx_name=${1:-}
  [ -n "$_vmx_name" ] || return "$SK_USAGE"
  run vm_virsh shutdown "$_vmx_name"
}

# vm_stop NAME —— 强制断电
vm_stop() {
  local _vmx_name=${1:-}
  [ -n "$_vmx_name" ] || return "$SK_USAGE"
  run vm_virsh destroy "$_vmx_name"
}

# vm_reboot NAME —— 重启
vm_reboot() {
  local _vmx_name=${1:-}
  [ -n "$_vmx_name" ] || return "$SK_USAGE"
  run vm_virsh reboot "$_vmx_name"
}

# vm_undefine NAME —— 删除域定义（不动磁盘）
vm_undefine() {
  local _vmx_name=${1:-}
  [ -n "$_vmx_name" ] || return "$SK_USAGE"
  run vm_virsh undefine "$_vmx_name"
}

# vm_define_file XMLFILE —— 从 XML 文件定义域
vm_define_file() {
  local _vmx_file=${1:-}
  [ -n "$_vmx_file" ] || return "$SK_USAGE"
  [ -f "$_vmx_file" ] || {
    log_error "XML 不存在: $_vmx_file"
    return "$SK_PRECOND"
  }
  run vm_virsh define "$_vmx_file"
}

# vm_domxml OUTVAR NAME —— 把域 XML 写进临时文件并把路径写进 OUTVAR
vm_domxml() {
  local _vmx_tgt=${1:-} _vmx_name=${2:-} _vmx_f=""
  if [ -z "$_vmx_tgt" ] || [ -z "$_vmx_name" ]; then
    return "$SK_USAGE"
  fi
  _vmx_f="${TMPDIR:-/tmp}/vmtoolbox-domxml-$$-$_vmx_name.xml"
  if ! vm_virsh -q dumpxml "$_vmx_name" >"$_vmx_f"; then
    rm -f "$_vmx_f"
    log_error "无法导出域 XML: $_vmx_name"
    return "$SK_ERR"
  fi
  # 兜底清理：调用方正常 rm；异常退出时由清理栈收尸
  trap_push "rm -f '$_vmx_f'" >/dev/null 2>&1 || true
  trap_install >/dev/null 2>&1 || true
  _vm_out "$1" "$_vmx_f"
  return 0
}

# vm_ip OUTVAR NAME —— 第一个 IPv4（domifaddr）；取不到写空
vm_ip() {
  local _vmx_tgt=${1:-} _vmx_name=${2:-} _vmx_ip=""
  if [ -z "$_vmx_tgt" ] || [ -z "$_vmx_name" ]; then
    return "$SK_USAGE"
  fi
  _vmx_ip=$(vm_virsh -q domifaddr "$_vmx_name" |
    awk '{for(i=1;i<=NF;i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\//) {print $i; exit}}' |
    cut -d/ -f1)
  _vm_out "$1" "$_vmx_ip"
  return 0
}

# vm_disks OUTVAR NAME —— 域的磁盘后端文件路径，每行一个
vm_disks() {
  local _vmx_tgt=${1:-} _vmx_name=${2:-} _vmx_out="" _vmx_l=""
  if [ -z "$_vmx_tgt" ] || [ -z "$_vmx_name" ]; then
    return "$SK_USAGE"
  fi
  # domblklist: Target Source 两列，Source 为 - 表示空驱动器
  _vmx_out=$(vm_virsh -q domblklist "$_vmx_name" |
    awk 'NR>2 && $NF != "-" && NF >= 2 {print $NF}')
  _vm_out "$1" "$_vmx_out"
  return 0
}

# vm_uuid OUTVAR NAME —— 域 UUID
vm_uuid() {
  local _vmx_tgt=${1:-} _vmx_name=${2:-} _vmx_u=""
  if [ -z "$_vmx_tgt" ] || [ -z "$_vmx_name" ]; then
    return "$SK_USAGE"
  fi
  _vmx_u=$(vm_virsh -q domuuid "$_vmx_name" | head -1)
  str_trim _vmx_u
  _vm_out "$1" "$_vmx_u"
  return 0
}

# ---------- 快照 ----------

# vm_snap_create NAME SNAP [DESC] —— 内部磁盘快照
vm_snap_create() {
  local _vmx_name=${1:-} _vmx_snap=${2:-} _vmx_desc=${3:-}
  if [ -z "$_vmx_name" ] || [ -z "$_vmx_snap" ]; then
    return "$SK_USAGE"
  fi
  if [ -n "$_vmx_desc" ]; then
    run vm_virsh snapshot-create-as "$_vmx_name" "$_vmx_snap" "$_vmx_desc"
  else
    run vm_virsh snapshot-create-as "$_vmx_name" "$_vmx_snap"
  fi
}

# vm_snap_list NAME —— 快照名，每行一个；stdout
vm_snap_list() {
  local _vmx_name=${1:-}
  [ -n "$_vmx_name" ] || return "$SK_USAGE"
  vm_virsh -q snapshot-list "$_vmx_name" --name | sed '/^$/d'
}

# vm_snap_revert NAME SNAP —— 回滚
vm_snap_revert() {
  local _vmx_name=${1:-} _vmx_snap=${2:-}
  if [ -z "$_vmx_name" ] || [ -z "$_vmx_snap" ]; then
    return "$SK_USAGE"
  fi
  run vm_virsh snapshot-revert "$_vmx_name" "$_vmx_snap"
}

# vm_snap_delete NAME SNAP —— 删除快照
vm_snap_delete() {
  local _vmx_name=${1:-} _vmx_snap=${2:-}
  if [ -z "$_vmx_name" ] || [ -z "$_vmx_snap" ]; then
    return "$SK_USAGE"
  fi
  run vm_virsh snapshot-delete "$_vmx_name" "$_vmx_snap"
}

# ---------- 备份原语 ----------

# vm_backup_vm NAME DIR —— 备份单台：域 XML + 磁盘镜像
#   - 关机状态：干净冷备份（qemu-img convert -O qcow2，压缩紧凑）
#   - 运行状态：崩溃一致性在线副本（WARN 提示；要干净备份请先关机或打快照）
vm_backup_vm() {
  local _vmx_name=${1:-} _vmx_dir=${2:-} _vmx_s="" _vmx_xml="" _vmx_disks="" _vmx_path="" _vmx_base=""
  if [ -z "$_vmx_name" ] || [ -z "$_vmx_dir" ]; then
    return "$SK_USAGE"
  fi
  if ! vm_exists "$_vmx_name"; then
    log_error "虚拟机不存在: $_vmx_name"
    return "$SK_PRECOND"
  fi
  fs_ensure_dir "$_vmx_dir/vms/$_vmx_name" 700 || return "$SK_ERR"

  vm_state _vmx_s "$_vmx_name"
  _vmx_xml="$_vmx_dir/vms/$_vmx_name/domain.xml"
  if ! vm_virsh -q dumpxml "$_vmx_name" >"$_vmx_xml"; then
    log_error "导出域 XML 失败: $_vmx_name"
    return "$SK_ERR"
  fi
  log_ok "域定义已保存: $_vmx_xml"

  if [ "$_vmx_s" = "running" ]; then
    log_warn "「${_vmx_name}」正在运行：磁盘为崩溃一致性副本（先关机或快照可得干净备份）"
  fi

  vm_disks _vmx_disks "$_vmx_name"
  if [ -z "$_vmx_disks" ]; then
    log_warn "「${_vmx_name}」没有可见磁盘后端，只备份了域定义"
    return 0
  fi

  while IFS= read -r _vmx_path || [ -n "$_vmx_path" ]; do
    [ -n "$_vmx_path" ] || continue
    if [ ! -f "$_vmx_path" ]; then
      log_warn "磁盘文件不存在，跳过: $_vmx_path"
      continue
    fi
    _vmx_base=$(basename "$_vmx_path")
    log_info "复制磁盘: $_vmx_path → $_vmx_dir/vms/$_vmx_name/$_vmx_base"
    if os_has_cmd qemu-img; then
      # 非 shut off（running/paused/...）的 VM 镜像被 qemu 持共享写锁，
      # 裸 convert 报 "Failed to get shared write lock"（181 实测）；
      # --force-share 需要 qemu >= 4.0，旧版本不认识该选项 ⇒ 失败退回原样。
      if [ "$_vmx_s" != "shut off" ] &&
        run --no-die qemu-img convert --force-share -O qcow2 "$_vmx_path" "$_vmx_dir/vms/$_vmx_name/$_vmx_base"; then
        :
      elif run --no-die qemu-img convert -O qcow2 "$_vmx_path" "$_vmx_dir/vms/$_vmx_name/$_vmx_base"; then
        :
      else
        log_error "磁盘复制失败: $_vmx_path"
        return "$SK_ERR"
      fi
    else
      if ! run --no-die cp "$_vmx_path" "$_vmx_dir/vms/$_vmx_name/$_vmx_base"; then
        log_error "磁盘复制失败: $_vmx_path"
        return "$SK_ERR"
      fi
    fi
  done <<EOF
$_vmx_disks
EOF
  return 0
}

# vm_backup_config DIR —— 备份宿主侧虚拟化配置（网络/存储池定义 + 镜像库清单）
vm_backup_config() {
  local _vmx_dir=${1:-} _vmx_n="" _vmx_p=""
  if [ -z "$_vmx_dir" ]; then
    return "$SK_USAGE"
  fi
  fs_ensure_dir "$_vmx_dir/host" 700 || return "$SK_ERR"

  if ! os_has_cmd virsh; then
    log_warn "没有 virsh，跳过网络/存储池定义备份"
    return 0
  fi

  vm_virsh -q net-list --all | tail -n +3 | awk 'NF {print $1}' | while IFS= read -r _vmx_n; do
    [ -n "$_vmx_n" ] || continue
    vm_virsh -q net-dumpxml "$_vmx_n" >"$_vmx_dir/host/net-$_vmx_n.xml" || true
  done
  log_ok "网络定义已保存到 $_vmx_dir/host/"

  vm_virsh -q pool-list --all | tail -n +3 | awk 'NF {print $1}' | while IFS= read -r _vmx_p; do
    [ -n "$_vmx_p" ] || continue
    vm_virsh -q pool-dumpxml "$_vmx_p" >"$_vmx_dir/host/pool-$_vmx_p.xml" || true
  done
  log_ok "存储池定义已保存到 $_vmx_dir/host/"

  if os_has_cmd virsh; then
    vm_virsh -q list --all >"$_vmx_dir/host/vm-list.txt" || true
    vm_virsh -q net-list --all >"$_vmx_dir/host/net-list.txt" || true
    vm_virsh -q pool-list --all >"$_vmx_dir/host/pool-list.txt" || true
  fi
  return 0
}

# vm_backup_write_manifest DIR ACTION —— 写 MANIFEST.txt 与 SHA256SUMS
vm_backup_write_manifest() {
  local _vmx_dir=${1:-} _vmx_action=${2:-} _vmx_f="" _vmx_sum=""
  if [ -z "$_vmx_dir" ]; then
    return "$SK_USAGE"
  fi
  _vmx_sum="$_vmx_dir/SHA256SUMS"
  : >"$_vmx_sum"
  # 哈希走 shellkit 的 os_sha256（内部统一 shasum/sha256sum 探测）；
  # 行格式与工具输出一致（hash  ./path），verify 与 shasum -c 都认
  local _vmx_h="" _vmx_ok=1
  while IFS= read -r _vmx_f || [ -n "$_vmx_f" ]; do
    [ -n "$_vmx_f" ] || continue
    _vmx_h=$(os_sha256 "$_vmx_dir/${_vmx_f#./}") || {
      _vmx_ok=0
      break
    }
    # os_sha256 读不到文件时是「退出码 0 + 空输出」，别把空哈希写进清单
    # （否则 verify 会把空行当格式不对静默跳过，等于漏了一个文件）
    [ -n "$_vmx_h" ] || continue
    printf '%s  %s\n' "$_vmx_h" "$_vmx_f" >>"$_vmx_sum"
  done <<EOF
$(cd "$_vmx_dir" 2>/dev/null && find . -type f ! -name SHA256SUMS ! -name MANIFEST.txt | sort)
EOF
  if [ "$_vmx_ok" -eq 0 ]; then
    log_warn "没有 shasum/sha256sum，跳过校验和"
    rm -f "$_vmx_sum"
  fi

  fs_atomic_write "$_vmx_dir/MANIFEST.txt" "action=$_vmx_action
created=$(date '+%F %T')
host=$(hostname 2>/dev/null || echo unknown)
tool=vmtoolbox
" 600 || true
  return 0
}

# vm_backup_verify DIR —— 校验备份完整性（SHA256SUMS）；失败返回 SK_VERIFY
vm_backup_verify() {
  local _vmx_dir=${1:-} _vmx_sum="" _vmx_rc=0
  if [ -z "$_vmx_dir" ]; then
    return "$SK_USAGE"
  fi
  if [ ! -d "$_vmx_dir" ]; then
    log_error "目录不存在: $_vmx_dir"
    return "$SK_PRECOND"
  fi
  _vmx_sum="$_vmx_dir/SHA256SUMS"
  if [ ! -f "$_vmx_sum" ]; then
    log_warn "没有 SHA256SUMS，跳过校验和验证"
    return 0
  fi
  log_info "校验 SHA256SUMS"
  local _vmx_line="" _vmx_want="" _vmx_f="" _vmx_h=""
  while IFS= read -r _vmx_line || [ -n "$_vmx_line" ]; do
    [ -n "$_vmx_line" ] || continue
    _vmx_want="${_vmx_line%% *}"
    _vmx_f="${_vmx_line#* }"
    _vmx_f="${_vmx_f# }"
    [ -n "$_vmx_want" ] && [ -n "$_vmx_f" ] || continue
    _vmx_h=$(os_sha256 "$_vmx_dir/${_vmx_f#./}") || {
      log_warn "没有 shasum/sha256sum，跳过"
      return 0
    }
    # os_sha256 读不到文件时退出码是 0，只有输出为空才能区分
    if [ -z "$_vmx_h" ]; then
      log_error "文件读不到（已丢或无权限）: $_vmx_f"
      return "$SK_VERIFY"
    fi
    if [ "$_vmx_h" != "$_vmx_want" ]; then
      log_error "校验和不匹配: $_vmx_f"
      return "$SK_VERIFY"
    fi
  done <"$_vmx_sum"
  log_ok "校验和全部通过"
  return 0
}

# vm_backup_list —— 列出备份根目录下的备份（表格 → stdout）
vm_backup_list() {
  local _vmx_root="" _vmx_d="" _vmx_count=0
  vm_backup_root _vmx_root
  if [ ! -d "$_vmx_root" ]; then
    if [ -e "$_vmx_root" ]; then
      log_error "备份根目录不是目录: $_vmx_root"
      return "$SK_PRECOND"
    fi
    log_info "备份根目录不存在: $_vmx_root"
    printf 'total=0\n'
    return 0
  fi
  printf '%s\n' "# backup dir: $_vmx_root"
  printf '%-32s %10s %8s %s\n' "NAME" "SIZE" "VMS" "CREATED"
  for _vmx_d in "$_vmx_root"/*; do
    [ -d "$_vmx_d" ] || continue
    _vmx_count=$((_vmx_count + 1))
    printf '%-32s %10s %8s %s\n' \
      "$(basename "$_vmx_d")" \
      "$(du -sh "$_vmx_d" 2>/dev/null | awk '{print $1}')" \
      "$(ls -1 "$_vmx_d/vms" 2>/dev/null | wc -l | tr -d ' ')" \
      "$(vm_mtime_str "$_vmx_d")"
  done
  printf 'total=%s\n' "$_vmx_count"
  return 0
}

# ---------- 检查项记账 ----------
# 内部计数器以 VM_CHK_ 前缀暴露，仅供 vm_check_* 自身读写；
# 调用方只用 vm_check_begin / _note / _ok / _warn / _fail / _skip / _end。

vm_check_begin() {
  local _vmx_title=${1:-检查}
  VM_CHK_OK=0
  VM_CHK_WARN=0
  VM_CHK_FAIL=0
  VM_CHK_SKIP=0
  VM_CHK_TITLE="$_vmx_title"
  log_section "$_vmx_title"
  return 0
}

# vm_check_note STATE TEXT —— 记一条并打印到 stdout（报告本身就是数据）
# 彩色：stdout 是 TTY 且 SHELLKIT_COLOR!=never 时给状态标签上 ANSI；
# 管道/测试/JSON 场景保持纯文本（不能借 $() 判断 TTY——子管道里 -t1 恒假）。
vm_check_note() {
  local _vmx_state=${1:-} _vmx_text=${2:-} _vmx_label="" _vmx_color="" _vmx_paint=0
  case "$_vmx_state" in
    ok)
      VM_CHK_OK=$((${VM_CHK_OK:-0} + 1))
      _vmx_label="[$VM_ST_OK]"
      _vmx_color=32
      ;;
    warn)
      VM_CHK_WARN=$((${VM_CHK_WARN:-0} + 1))
      _vmx_label="[$VM_ST_WARN]"
      _vmx_color=33
      ;;
    fail)
      VM_CHK_FAIL=$((${VM_CHK_FAIL:-0} + 1))
      _vmx_label="[$VM_ST_FAIL]"
      _vmx_color=31
      ;;
    skip)
      VM_CHK_SKIP=$((${VM_CHK_SKIP:-0} + 1))
      _vmx_label="[$VM_ST_SKIP]"
      _vmx_color=36
      ;;
    *)
      _vmx_label='[????]'
      _vmx_color=35
      ;;
  esac
  if [ -t 1 ] && [ "${SHELLKIT_COLOR:-auto}" != "never" ]; then
    _vmx_paint=1
  fi
  if [ "$_vmx_paint" -eq 1 ]; then
    printf '\033[1;%sm%s\033[0m %s\n' "$_vmx_color" "$_vmx_label" "$_vmx_text"
  else
    printf '%s %s\n' "$_vmx_label" "$_vmx_text"
  fi
  return 0
}

vm_check_ok() { vm_check_note ok "${1:-}"; }
vm_check_warn() { vm_check_note warn "${1:-}"; }
vm_check_fail() { vm_check_note fail "${1:-}"; }
vm_check_skip() { vm_check_note skip "${1:-}"; }

# vm_check_end —— 打印汇总行；有 FAIL 返回 SK_ERR，只有 WARN 返回 SK_OK
# （告警不阻断巡检退出码语义：0=可接受，1=有故障要处理）
vm_check_end() {
  printf '%s\n' "----- ${VM_CHK_TITLE:-检查} 汇总: ok=${VM_CHK_OK:-0} warn=${VM_CHK_WARN:-0} fail=${VM_CHK_FAIL:-0} skip=${VM_CHK_SKIP:-0} -----"
  if [ "${VM_CHK_FAIL:-0}" -gt 0 ]; then
    return "$SK_ERR"
  fi
  return 0
}

# vm_check_summary_json —— 本轮检查结果单行 JSON（stdout）
vm_check_summary_json() {
  printf '{"title":"%s","ok":%s,"warn":%s,"fail":%s,"skip":%s}\n' \
    "$(vm_json_escape "${VM_CHK_TITLE:-}")" \
    "${VM_CHK_OK:-0}" "${VM_CHK_WARN:-0}" \
    "${VM_CHK_FAIL:-0}" "${VM_CHK_SKIP:-0}"
  return 0
}

# vm_suggest_action BAD ACTION1 ACTION2... —— 未知动作时给出最接近的建议
vm_suggest_action() {
  local _vmx_bad=${1:-} _vmx_best=""
  shift
  if [ "$#" -eq 0 ]; then
    return 0
  fi
  _vmx_best=$(str_suggest "$_vmx_bad" "$@" 2>/dev/null) || return 0
  if [ -n "$_vmx_best" ] && [ "$_vmx_best" != "$_vmx_bad" ]; then
    log_error "未知动作: ${_vmx_bad}（可用: $*）"
    log_info "你是想输入 ${_vmx_best} 吗？"
  else
    log_error "未知动作: ${_vmx_bad}（可用: $*）"
  fi
  return 0
}

# ---------- 危险操作二次确认 ----------

# vm_confirm_dangerous TEXT —— 真正动手前的人工确认（仅 TTY）
#   - TTY 且未开 SHELLKIT_NONINTERACTIVE（-y）：弹 confirm（默认 n），提示走 stderr
#   - 非 TTY / -y：直接放行 —— 脚本与 CI 的授权就是 --apply 本身，绝不能卡住
#   返回 0=继续执行；1=用户取消（调用方把取消当「成功地什么都没做」：return 0）
# 注意：绝不能不带守卫地调 confirm——非 TTY 下它会按默认值 n 静默取消。
vm_confirm_dangerous() {
  local _vmx_p=${1:-该操作有破坏性，确认执行？}
  if [ ! -t 0 ] || [ "${SHELLKIT_NONINTERACTIVE:-0}" = "1" ]; then
    return 0
  fi
  printf '\n'
  log_warn "$_vmx_p"
  if ! confirm "二次确认：继续？（y=执行，其它=取消）" "n"; then
    log_info "已取消，未做任何改动"
    return 1
  fi
  printf '\n'
  return 0
}

# ---------- 操作历史 ----------
# 记录格式（history.log，管道分隔）：时间|动作|虚拟机|详情
# 尽力而为：写不进不阻断主流程（历史是附属品，不是事务的一部分）。

# vm_history_add OP VM DETAIL —— 追加一条操作历史
vm_history_add() {
  local _vmx_op=${1:-} _vmx_vm=${2:-} _vmx_detail=${3:-} _vmx_dir="" _vmx_log=""
  [ -n "$_vmx_op" ] || return 0
  vm_state_dir _vmx_dir || return 0
  fs_ensure_dir "$_vmx_dir" 755 || return 0
  _vmx_log="$_vmx_dir/history.log"
  printf '%s|%s|%s|%s\n' "$(date '+%F %T')" "$_vmx_op" "$_vmx_vm" "$_vmx_detail" \
    >>"$_vmx_log" 2>/dev/null || true
  return 0
}

# vm_history_file OUTVAR —— 历史文件路径
vm_history_file() {
  local _vmx_tgt=${1:-} _vmx_dir=""
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  vm_state_dir _vmx_dir || return $?
  _vm_out "$_vmx_tgt" "$_vmx_dir/history.log"
  return 0
}

# vm_stage_backup SRC OUTVAR —— 把备份源摆成可用目录（灾备搬运用）
#   - 目录：要求含 vms/ 或 MANIFEST.txt，原样返回
#   - .tar.gz/.tgz：解到临时目录（挂清理栈），返回其内层唯一根
#   退出码：0 成功；2 参数/格式错；3 源不存在；5 结构异常（解不出根）
vm_stage_backup() {
  local _vmx_src=${1:-} _vmx_out=${2:-} _vmx_tmp="" _vmx_root="" _vmx_n=0 _vmx_d=""
  if [ -z "$_vmx_src" ] || [ -z "$_vmx_out" ]; then
    log_error "vm_stage_backup 需要 SRC 与 OUTVAR"
    return "$SK_USAGE"
  fi
  if [ ! -e "$_vmx_src" ]; then
    log_error "备份源不存在: ${_vmx_src}"
    return "$SK_PRECOND"
  fi

  if [ -d "$_vmx_src" ]; then
    if [ ! -d "$_vmx_src/vms" ] && [ ! -f "$_vmx_src/MANIFEST.txt" ]; then
      log_error "不是备份目录（缺 vms/ 与 MANIFEST.txt）: ${_vmx_src}"
      return "$SK_USAGE"
    fi
    _vm_out "$_vmx_out" "$_vmx_src"
    return 0
  fi

  case "$_vmx_src" in
    *.tar.gz | *.tgz) ;;
    *)
      log_error "备份源既不是目录也不是 .tar.gz: ${_vmx_src}"
      return "$SK_USAGE"
      ;;
  esac

  _vmx_tmp="${TMPDIR:-/tmp}/vmtoolbox-stage-$$"
  rm -rf "$_vmx_tmp"
  fs_ensure_dir "$_vmx_tmp" 700 || return "$SK_ERR"
  trap_push "rm -rf '$_vmx_tmp'" >/dev/null 2>&1 || true
  trap_install >/dev/null 2>&1 || true

  if ! run --no-die archive_extract "$_vmx_src" "$_vmx_tmp"; then
    log_error "备份包解压失败: ${_vmx_src}"
    return "$SK_VERIFY"
  fi

  # 根定位：解压根本身是备份，或其下唯一的那份
  if [ -d "$_vmx_tmp/vms" ] || [ -f "$_vmx_tmp/MANIFEST.txt" ]; then
    _vmx_root="$_vmx_tmp"
  else
    for _vmx_d in "$_vmx_tmp"/*; do
      if [ -d "$_vmx_d" ]; then
        _vmx_n=$((_vmx_n + 1))
        _vmx_root="$_vmx_d"
      fi
    done
    if [ "$_vmx_n" -ne 1 ] || { [ ! -d "$_vmx_root/vms" ] && [ ! -f "$_vmx_root/MANIFEST.txt" ]; }; then
      log_error "备份包结构异常（找不到备份根）: ${_vmx_src}"
      return "$SK_VERIFY"
    fi
  fi
  _vm_out "$_vmx_out" "$_vmx_root"
  return 0
}

# vm_backup_list_vms DIR —— 备份内的虚拟机名，每行一个（stdout）
vm_backup_list_vms() {
  local _vmx_dir=${1:-}
  [ -n "$_vmx_dir" ] && [ -d "$_vmx_dir/vms" ] || return "$SK_PRECOND"
  ls -1 "$_vmx_dir/vms" 2>/dev/null
  return 0
}

# ---------- 可移植取值与 SSH（统一 stat/ssh 的平台差异）----------

# vm_mtime FILE —— mtime 的 epoch 秒（stat -c/-f 可移植）；取不到输出 0
vm_mtime() {
  local _vmx_f=${1:-} _vmx_t=""
  _vmx_t=$(stat -c '%Y' "$_vmx_f" 2>/dev/null || stat -f '%m' "$_vmx_f" 2>/dev/null)
  if ! vm_is_number "$_vmx_t"; then
    _vmx_t=0
  fi
  printf '%s\n' "$_vmx_t"
  return 0
}

# vm_mtime_str FILE —— 人类可读 mtime（YYYY-MM-DD HH:MM:SS）；取不到输出空
vm_mtime_str() {
  local _vmx_f=${1:-} _vmx_t=""
  # 注意：不能写成 `stat -c ... | cut ... || stat -f ...` —— 管道里 || 只看 cut 的退出码，
  # BSD stat 失败时回退不触发、输出空串（macOS 上静默丢时间列的老 bug）。
  _vmx_t=$(stat -c '%y' "$_vmx_f" 2>/dev/null) || _vmx_t=""
  if [ -n "$_vmx_t" ]; then
    _vmx_t=${_vmx_t%%.*}
  else
    # BSD stat 默认给 "Dec 14 13:14:42 2026" 这种本地格式，-t 才是 ISO；
    # 不带 -t 的话 macOS 与 Linux 输出两个样，备份列表的时间列对不上。
    _vmx_t=$(stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' "$_vmx_f" 2>/dev/null) || _vmx_t=""
  fi
  printf '%s\n' "$_vmx_t"
  return 0
}

# vm_age_hours FILE —— mtime 距今小时数；取不到输出空并返回 1
# 注意取不到就是空，不是 0 —— 0 是「刚备份完」，未知说成 0 会让新鲜度检查误报通过。
vm_age_hours() {
  local _vmx_f=${1:-} _vmx_t=""
  _vmx_t=$(vm_mtime "$_vmx_f")
  if [ "$_vmx_t" = "0" ]; then
    printf '\n'
    return 1
  fi
  printf '%s\n' "$((($(date +%s) - _vmx_t) / 3600))"
  return 0
}

# vm_backup_latest OUTVAR —— 备份根下最新目录的完整路径；没有则写空
vm_backup_latest() {
  local _vmx_tgt=${1:-} _vmx_root="" _vmx_c="" _vmx_latest=""
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  vm_backup_root _vmx_root
  if [ -d "$_vmx_root" ]; then
    while IFS= read -r _vmx_c || [ -n "$_vmx_c" ]; do
      [ -n "$_vmx_c" ] || continue
      [ -d "$_vmx_root/$_vmx_c" ] || continue
      _vmx_latest="$_vmx_root/$_vmx_c"
      break
    done <<EOF
$(ls -1t "$_vmx_root" 2>/dev/null)
EOF
  fi
  _vm_out "$_vmx_tgt" "$_vmx_latest"
  return 0
}

# vm_ssh [-i KEY | -o OPT]... USER@IP CMD... —— SSH 统一入口
#   SSH_OPTS/SSH_KEY 走配置；前置的 -i/-o 是这一次调用的额外本地选项。
#   USER@IP 之后一律是远端命令（不要加 -- ，ssh 会把它拼进远端命令）。
#   失败只回码不 die。
vm_ssh() {
  local _vmx_uh="" _vmx_opts="" _vmx_path=""
  # 密钥与额外选项走数组：路径带空格时不能靠字符串拼接 + 无引号展开
  local _vmx_key=() _vmx_extra=()
  while [ "$#" -gt 0 ]; do
    case "${1:-}" in
      --)
        shift
        break
        ;;
      -i)
        if [ "$#" -lt 2 ]; then
          log_error "vm_ssh: -i 需要密钥路径"
          return "$SK_USAGE"
        fi
        _vmx_extra[${#_vmx_extra[@]}]=-i
        _vmx_extra[${#_vmx_extra[@]}]=$2
        shift 2
        ;;
      -o)
        if [ "$#" -lt 2 ]; then
          log_error "vm_ssh: -o 需要选项值"
          return "$SK_USAGE"
        fi
        _vmx_extra[${#_vmx_extra[@]}]=-o
        _vmx_extra[${#_vmx_extra[@]}]=$2
        shift 2
        ;;
      -*)
        _vmx_extra[${#_vmx_extra[@]}]=$1
        shift
        ;;
      *)
        break
        ;;
    esac
  done
  _vmx_uh=${1:-}
  if [ -z "$_vmx_uh" ]; then
    log_error "vm_ssh 需要 USER@IP"
    return "$SK_USAGE"
  fi
  shift
  _vmx_opts=$(vm_conf SSH_OPTS "-o BatchMode=yes -o ConnectTimeout=5")
  _vmx_path=$(vm_conf SSH_KEY "")
  if [ -n "$_vmx_path" ] && [ -f "$_vmx_path" ]; then
    _vmx_key[0]=-i
    _vmx_key[1]=$_vmx_path
  fi
  # 额外选项放最前：OpenSSH 的 -o 是先到先得，调用方指定的 ConnectTimeout
  # 必须盖过 SSH_OPTS 里的默认值，否则 exec --timeout 会被静默忽略。
  # shellcheck disable=SC2086
  run --no-die ssh ${_vmx_extra[@]+"${_vmx_extra[@]}"} $_vmx_opts ${_vmx_key[@]+"${_vmx_key[@]}"} "$_vmx_uh" "$@"
}

# vm_scp SRC... DEST —— SCP 统一入口（同上）
vm_scp() {
  local _vmx_opts="" _vmx_path=""
  local _vmx_key=()
  if [ "$#" -lt 2 ]; then
    log_error "vm_scp 需要 SRC... DEST"
    return "$SK_USAGE"
  fi
  _vmx_opts=$(vm_conf SSH_OPTS "-o BatchMode=yes -o ConnectTimeout=5")
  _vmx_path=$(vm_conf SSH_KEY "")
  if [ -n "$_vmx_path" ] && [ -f "$_vmx_path" ]; then
    _vmx_key[0]=-i
    _vmx_key[1]=$_vmx_path
  fi
  # shellcheck disable=SC2086
  run --no-die scp $_vmx_opts ${_vmx_key[@]+"${_vmx_key[@]}"} "$@"
}

# ---------- 输入校验（薄封装 shellkit validate_*，统一中文报错 + SK_USAGE）----------

# vm_req LABEL VALUE —— 非空
vm_req() {
  local _vmx_label=${1:-} _vmx_v=${2:-}
  if ! validate_not_empty "$_vmx_v"; then
    log_error "${_vmx_label}不能为空"
    return "$SK_USAGE"
  fi
  return 0
}

# vm_req_name LABEL VALUE —— 名称类输入：单行 + 安全字符（字母数字 . _ -，首字符字母数字）
# 同时挡换行注入与路径穿越片段（.. 单独在 vm_req_image 里挡）
vm_req_name() {
  local _vmx_label=${1:-名称} _vmx_v=${2:-}
  if ! validate_single_line "$_vmx_v"; then
    log_error "${_vmx_label}不能包含换行: ${SK_VALIDATE_ERR:-}"
    return "$SK_USAGE"
  fi
  case "$_vmx_v" in
    '' | *[!A-Za-z0-9._-]*)
      log_error "${_vmx_label}只能用字母/数字与 . _ - : $_vmx_v"
      return "$SK_USAGE"
      ;;
  esac
  case "$_vmx_v" in
    [A-Za-z0-9]*) ;;
    *)
      log_error "${_vmx_label}必须以字母或数字开头: $_vmx_v"
      return "$SK_USAGE"
      ;;
  esac
  return 0
}

# vm_req_num LABEL VALUE MIN MAX —— 整数且在区间内
vm_req_num() {
  local _vmx_label=${1:-} _vmx_v=${2:-} _vmx_min=${3:-0} _vmx_max=${4:-999999999}
  if ! vm_is_number "$_vmx_v"; then
    log_error "${_vmx_label}必须是整数: ${_vmx_v:-（空）}"
    return "$SK_USAGE"
  fi
  if [ "$_vmx_v" -lt "$_vmx_min" ] || [ "$_vmx_v" -gt "$_vmx_max" ]; then
    log_error "${_vmx_label}超出范围 [${_vmx_min}, ${_vmx_max}]: $_vmx_v"
    return "$SK_USAGE"
  fi
  return 0
}

# vm_req_version VALUE —— 版本号（x.y.z / v1.2.3，validate_version 语义）
vm_req_version() {
  local _vmx_v=${1:-}
  if ! validate_version "$_vmx_v"; then
    log_error "版本号不合法: ${_vmx_v:-（空）}（${SK_VALIDATE_ERR:-}）"
    return "$SK_USAGE"
  fi
  return 0
}

# vm_req_image VALUE —— 镜像路径：单行 + 禁 ..（路径穿越），允许绝对路径或镜像库内文件名
vm_req_image() {
  local _vmx_v=${1:-}
  if ! validate_single_line "$_vmx_v"; then
    log_error "镜像路径不能包含换行"
    return "$SK_USAGE"
  fi
  case "$_vmx_v" in
    '' )
      log_error "镜像路径不能为空"
      return "$SK_USAGE"
      ;;
    *..*)
      log_error "镜像路径不允许 .. : $_vmx_v"
      return "$SK_USAGE"
      ;;
  esac
  return 0
}

# vm_req_out_dir LABEL VALUE —— 输出目录参数：非空 + 单行
vm_req_out_dir() {
  local _vmx_label=${1:-} _vmx_v=${2:-}
  if ! validate_not_empty "$_vmx_v" || ! validate_single_line "$_vmx_v"; then
    log_error "${_vmx_label}不合法: ${SK_VALIDATE_ERR:-不能为空}"
    return "$SK_USAGE"
  fi
  return 0
}

# ---------- 小工具 ----------

# vm_json_escape STR —— JSON 字符串转义（控制字符、反斜杠与引号）
vm_json_escape() {
  local _vmx_s=${1:-}
  _vmx_s=$(printf '%s' "$_vmx_s" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n\t' '  ')
  printf '%s' "$_vmx_s"
}

# vm_count_lines —— 从 stdin 数行数，空输入算 0
vm_count_lines() {
  local _vmx_n=0 _vmx_l=""
  while IFS= read -r _vmx_l || [ -n "$_vmx_l" ]; do
    _vmx_n=$((_vmx_n + 1))
  done
  printf '%s\n' "$_vmx_n"
  return 0
}

# vm_is_number V —— 是十进制数字返回 0
vm_is_number() {
  case "${1:-}" in
    '' | *[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

# vm_human_size BYTES —— 人类可读大小
vm_human_size() {
  local _vmx_b=${1:-0} _vmx_u=0
  vm_is_number "$_vmx_b" || _vmx_b=0
  while [ "$_vmx_b" -ge 1024 ] && [ "$_vmx_u" -lt 4 ]; do
    _vmx_b=$((_vmx_b / 1024))
    _vmx_u=$((_vmx_u + 1))
  done
  case "$_vmx_u" in
    0) printf '%sB\n' "$_vmx_b" ;;
    1) printf '%sK\n' "$_vmx_b" ;;
    2) printf '%sM\n' "$_vmx_b" ;;
    3) printf '%sG\n' "$_vmx_b" ;;
    *) printf '%sT\n' "$_vmx_b" ;;
  esac
  return 0
}

# vm_qemu_virtual_bytes FILE —— qemu-img info 的虚拟大小（字节）；取不到输出空。
# 必须兼容各版本 qemu-img 的两种真实输出（线上 Kylin qemu-img 8.2 用前者）：
#   virtual size: 6 GiB (6442450944 bytes)
#   virtual size: 6442450944 bytes (6 GiB)
# 从括号或正文中定位 "<数字> bytes"，只信纯数字；旧实现 awk 取 $4 在真实
# 格式下拿到的是单位 "GiB"（测试用的假 qemu-img 格式不真实，掩盖了这一点）。
# 运行中 VM 的镜像被 qemu 持锁，普通 info 会报 "Failed to get shared write
# lock" 返回空（181 实测），先用 --force-share（qemu >=4.0），不支持再回退。
vm_qemu_virtual_bytes() {
  local _vmx_f=${1:-} _vmx_n="" _vmx_info=""
  [ -n "$_vmx_f" ] || return 0
  if ! os_has_cmd qemu-img; then
    return 0
  fi
  _vmx_info=$(qemu-img info --force-share "$_vmx_f" 2>/dev/null)
  if [ -z "$_vmx_info" ]; then
    _vmx_info=$(qemu-img info "$_vmx_f" 2>/dev/null)
  fi
  _vmx_n=$(printf '%s\n' "$_vmx_info" | awk '
    /virtual size/ {
      if (match($0, /\([0-9]+ bytes\)/)) {
        t = substr($0, RSTART + 1, RLENGTH - 2)
        sub(/ bytes$/, "", t)
      } else if (match($0, /[0-9]+ bytes/)) {
        t = substr($0, RSTART, RLENGTH - 6)
      } else {
        t = ""
      }
      if (t ~ /^[0-9]+$/) print t
      exit
    }')
  [ -n "$_vmx_n" ] || return 0
  printf '%s\n' "$_vmx_n"
  return 0
}

# vm_percent_used MOUNTPOINT —— 磁盘已用百分比（整数）；取不到输出空
vm_percent_used() {
  local _vmx_mp=${1:-} _vmx_p=""
  _vmx_p=$(df -P "$_vmx_mp" 2>/dev/null | awk 'NR==2 {gsub(/%/,"",$5); print $5}')
  if vm_is_number "$_vmx_p"; then
    printf '%s\n' "$_vmx_p"
    return 0
  fi
  printf '\n'
  return 1
}

# vm_file_size OUTVAR FILE —— 文件字节数（跨 macOS/GNU stat）；取不到写 0
vm_file_size() {
  local _vmx_tgt=${1:-} _vmx_f=${2:-} _vmx_s=""
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  _vmx_s=$(stat -c '%s' "$_vmx_f" 2>/dev/null || stat -f '%z' "$_vmx_f" 2>/dev/null || echo 0)
  vm_is_number "$_vmx_s" || _vmx_s=0
  _vm_out "$1" "$_vmx_s"
  return 0
}

# vm_dir_size_bytes DIR —— 目录占用字节数（du -sk * 1024）
vm_dir_size_bytes() {
  local _vmx_d=${1:-} _vmx_kb=""
  _vmx_kb=$(du -sk "$_vmx_d" 2>/dev/null | awk '{print $1}')
  vm_is_number "$_vmx_kb" || _vmx_kb=0
  printf '%s\n' "$((_vmx_kb * 1024))"
  return 0
}

# vm_have_line TEXT —— stdin 里有没有完全匹配 TEXT 的行（0=有）
vm_have_line() {
  local _vmx_want=${1:-} _vmx_l=""
  while IFS= read -r _vmx_l || [ -n "$_vmx_l" ]; do
    if [ "$_vmx_l" = "$_vmx_want" ]; then
      return 0
    fi
  done
  return 1
}

# vm_ask_name OUTVAR [PROMPT] —— 交互式选一台虚拟机（列出真实清单，可输编号或名字）
# stdin 不是终端时返回 SK_PRECOND，由调用方转成「需要 --name」的用法错。
vm_ask_name() {
  local _vmx_tgt=${1:-} _vmx_prompt=${2:-选择虚拟机} _vmx_list="" _vmx_count=0 _vmx_one=""
  local _vmx_ans="" _vmx_tries=0
  if [ -z "$_vmx_tgt" ]; then
    return "$SK_USAGE"
  fi
  if [ ! -t 0 ]; then
    return "$SK_PRECOND"
  fi
  if ! os_has_cmd virsh; then
    return "$SK_PRECOND"
  fi
  _vmx_list=$(vm_list)
  if [ -z "$_vmx_list" ]; then
    log_error "当前一台虚拟机都没有"
    return "$SK_PRECOND"
  fi
  _vmx_count=$(printf '%s\n' "$_vmx_list" | vm_count_lines)

  printf '\n'
  local _vmx_i=0 _vmx_n=""
  while IFS= read -r _vmx_n || [ -n "$_vmx_n" ]; do
    [ -n "$_vmx_n" ] || continue
    _vmx_i=$((_vmx_i + 1))
    printf '  %2d) %s\n' "$_vmx_i" "$_vmx_n"
  done <<EOF
$_vmx_list
EOF

  while [ "$_vmx_tries" -lt 3 ]; do
    _vmx_tries=$((_vmx_tries + 1))
    # 不能写 if ! ask; then return $? —— `!` 之后 $? 是 0，EOF 会被当成选好了
    ask _vmx_ans "${_vmx_prompt}（编号或名字）" "" "" || return $?
    if [ -z "$_vmx_ans" ]; then
      continue
    fi
    if printf '%s\n' "$_vmx_list" | vm_have_line "$_vmx_ans"; then
      _vm_out "$1" "$_vmx_ans"
      return 0
    fi
    if vm_is_number "$_vmx_ans" && [ "$_vmx_ans" -ge 1 ] && [ "$_vmx_ans" -le "$_vmx_count" ]; then
      _vmx_one=$(printf '%s\n' "$_vmx_list" | sed -n "${_vmx_ans}p")
      if [ -n "$_vmx_one" ]; then
        _vm_out "$1" "$_vmx_one"
        return 0
      fi
    fi
    log_warn "无效选择: $_vmx_ans"
  done
  return "$SK_USAGE"
}
