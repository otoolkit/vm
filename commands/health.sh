#!/usr/bin/env bash
#
# health 子命令：只读健康巡检（宿主机 / 虚拟机 / 存储 / 服务）。
# 动作：all | host | vms | storage | services
# 退出码：0=无故障（可有 WARN），1=有 FAIL。

cmd_health() {
  local __name="" __action="" __json=""

  cli_opt_init
  cli_opt __name --name -n 1
  cli_opt __json --json -j
  cli_opts "$@" || return $?

  app_conf_load || return $?

  __action=${SK_OPTS_LEFT[0]:-all}
  case "$__action" in
    all | host | vms | storage | services) ;;
    *)
      vm_suggest_action "$__action" all host vms storage services
      return "$SK_USAGE"
      ;;
  esac

  # 统一记账会话：begin/end 只在这里；{ } 是brace组不是子shell，计数器共享
  # --json：明细（含 log_section）全走 stderr，stdout 只留一行 JSON
  if [ -n "$__json" ]; then
    {
      vm_check_begin "健康巡检（${__action}）"
      _health_dispatch "$__action" "$__name"
    } >&2
    vm_check_summary_json
    if [ "${VM_CHK_FAIL:-0}" -gt 0 ]; then
      return "$SK_ERR"
    fi
    return 0
  fi

  vm_check_begin "健康巡检（${__action}）"
  _health_dispatch "$__action" "$__name"
  vm_check_end
}

# _health_dispatch ACTION NAME —— 按范围跑检查（子函数只记条目，不 begin/end）
_health_dispatch() {
  local __scope=${1:-all} __name=${2:-}
  case "$__scope" in
    all)
      cmd_health_host || true
      cmd_health_vms "$__name" || true
      cmd_health_storage || true
      cmd_health_services || true
      ;;
    host) cmd_health_host || true ;;
    vms) cmd_health_vms "$__name" || true ;;
    storage) cmd_health_storage || true ;;
    services) cmd_health_services || true ;;
  esac
  return 0
}

# cmd_health_host —— 宿主机资源
cmd_health_host() {
  local __cpu_t="" __mem_t="" __disk_t="" __load_t=""
  __cpu_t=$(vm_conf HEALTH_CPU_THRESHOLD 85)
  __mem_t=$(vm_conf HEALTH_MEM_THRESHOLD 85)
  __disk_t=$(vm_conf HEALTH_DISK_THRESHOLD 85)
  __load_t=$(vm_conf HEALTH_LOAD_THRESHOLD 8)

  log_section "宿主机资源"

  # 负载
  local __load1="" __cpu=""
  __load1=$(awk '{print $1}' /proc/loadavg 2>/dev/null)
  if [ -z "$__load1" ]; then
    __load1=$(uptime 2>/dev/null | sed -n 's/.*load average[s]*: *\([0-9.]*\).*/\1/p')
  fi
  if vm_is_number "${__load1%%.*}"; then
    if [ "$(printf '%.0f' "$__load1" 2>/dev/null || echo 0)" -le "$__load_t" ]; then
      vm_check_ok "负载 ${__load1}（阈值 ${__load_t}）"
    else
      vm_check_warn "负载偏高: ${__load1}（阈值 ${__load_t}）"
    fi
  else
    vm_check_skip "取不到负载"
  fi

  # CPU 使用率（Linux: top；macOS: top -l 1；兜底 ps 求和但截到 100）
  __cpu=$(top -bn1 2>/dev/null | awk -F'[, ]+' '/Cpu\(s\)/ {for(i=1;i<=NF;i++) if ($i=="id") {print $(i+1); exit}}')
  if [ -z "$__cpu" ]; then
    __cpu=$(top -l 1 -n 0 2>/dev/null | awk -F'[ ,%]+' '/CPU usage/ {print 100-$NF; exit}')
  fi
  if [ -z "$__cpu" ]; then
    __cpu=$(ps -A -o pcpu 2>/dev/null | awk 'NR>1 {s+=$1} END {printf "%.0f", s}')
    if vm_is_number "$__cpu" && [ "$__cpu" -gt 100 ]; then
      __cpu=100
    fi
  fi
  if vm_is_number "$__cpu"; then
    if [ "$__cpu" -le "$__cpu_t" ]; then
      vm_check_ok "CPU 使用率 ${__cpu}%（阈值 ${__cpu_t}%）"
    elif [ "$__cpu" -lt $((__cpu_t + 5)) ]; then
      vm_check_warn "CPU 接近阈值: ${__cpu}%（阈值 ${__cpu_t}%）"
    else
      vm_check_fail "CPU 超阈值: ${__cpu}%（阈值 ${__cpu_t}%）"
    fi
  fi

  # 内存
  local __mem_used="" __mem_total="" __mem_pct=""
  if os_has_cmd free; then
    __mem_total=$(free -m 2>/dev/null | awk '/Mem:/ {print $2}')
    __mem_used=$(free -m 2>/dev/null | awk '/Mem:/ {print $3}')
    if vm_is_number "$__mem_total" && [ "$__mem_total" -gt 0 ]; then
      __mem_pct=$((__mem_used * 100 / __mem_total))
      if [ "$__mem_pct" -le "$__mem_t" ]; then
        vm_check_ok "内存使用率 ${__mem_pct}%（${__mem_used}/${__mem_total}M，阈值 ${__mem_t}%）"
      else
        vm_check_fail "内存超阈值: ${__mem_pct}%（阈值 ${__mem_t}%）"
      fi
    fi
  fi

  # 根分区
  local __disk_pct=""
  __disk_pct=$(vm_percent_used /)
  if vm_is_number "$__disk_pct"; then
    if [ "$__disk_pct" -le "$__disk_t" ]; then
      vm_check_ok "根分区使用率 ${__disk_pct}%（阈值 ${__disk_t}%）"
    elif [ "$__disk_pct" -lt $((__disk_t + 5)) ]; then
      vm_check_warn "根分区接近阈值: ${__disk_pct}%（阈值 ${__disk_t}%）"
    else
      vm_check_fail "根分区超阈值: ${__disk_pct}%（阈值 ${__disk_t}%）"
    fi
  fi

  if [ -e /dev/kvm ]; then
    vm_check_ok "/dev/kvm 存在"
  else
    vm_check_warn "/dev/kvm 不存在"
  fi

}

# cmd_health_vms NAME —— 虚拟机状态
cmd_health_vms() {
  local __name=${1:-} __n="" __s="" __ip="" __rc=0

  log_section "虚拟机状态"
  vm_need_backend libvirt || return $?

  if [ -n "$__name" ]; then
    if ! vm_exists "$__name" 2>/dev/null; then
      vm_check_fail "虚拟机不存在: $__name"
      return "$SK_ERR"
    fi
    __n="$__name"
    vm_state __s "$__n"
    case "$__s" in
      running)
        vm_check_ok "$__n 运行中"
        vm_ip __ip "$__n"
        if [ -n "$__ip" ]; then
          vm_check_ok "$__n IP: $__ip"
        else
          vm_check_warn "$__n 无 IP"
        fi
        ;;
      "shut off")
        vm_check_warn "$__n 未运行"
        ;;
      *)
        vm_check_fail "$__n 状态异常: $__s"
        ;;
    esac
  else
    local __list=""
    __list=$(vm_list)
    if [ -z "$__list" ]; then
      vm_check_skip "一台虚拟机都没有"
    fi
    while IFS= read -r __n || [ -n "$__n" ]; do
      [ -n "$__n" ] || continue
      vm_state __s "$__n"
      case "$__s" in
        running)
          vm_check_ok "$__n 运行中"
          vm_ip __ip "$__n"
          if [ -n "$__ip" ]; then
            vm_check_ok "$__n IP: $__ip"
          else
            vm_check_warn "$__n 无 IP"
          fi
          ;;
        "shut off")
          vm_check_warn "$__n 未运行"
          ;;
        *)
          vm_check_fail "$__n 状态异常: $__s"
          ;;
      esac
    done <<EOF
$__list
EOF
  fi

}

# cmd_health_storage —— 存储与备份
cmd_health_storage() {
  local __root="" __latest="" __age_h="" __max=48 __dir="" __size=0
  __max=$(vm_conf HEALTH_BACKUP_MAX_AGE_HOURS 48)

  log_section "存储与备份"

  # 存储池
  if os_has_cmd virsh; then
    if vm_virsh pool-list --all >/dev/null 2>&1; then
      local __p="" __cnt=0
      __p=$(vm_virsh pool-list --all 2>/dev/null | tail -n +3 | awk 'NF {print $1}' | vm_count_lines)
      vm_check_ok "存储池 $__p 个（virsh pool-list）"
    else
      vm_check_warn "存储池查询失败（libvirt 连不上）"
    fi
  else
    vm_check_skip "无 virsh，跳过存储池"
  fi

  # 备份目录
  vm_backup_root __root
  if [ -d "$__root" ]; then
    __size=$(vm_dir_size_bytes "$__root")
    vm_check_ok "备份目录: ${__root}（$(vm_human_size "$__size")）"
    # 只认目录：根下可能有散文件，ls -1t | head -1 会挑中文件
    vm_backup_latest __latest
    if [ -n "$__latest" ]; then
      __age_h=$(vm_age_hours "$__latest")
      if [ -z "$__age_h" ]; then
        vm_check_warn "备份时间未知: ${__latest##*/}（mtime 读不到）"
      elif [ "$__age_h" -le "$__max" ]; then
        vm_check_ok "最近备份: ${__latest##*/}（${__age_h}h 前）"
      else
        vm_check_warn "最近备份过旧: ${__latest##*/}（${__age_h}h > ${__max}h）"
      fi
    else
      vm_check_warn "备份目录是空的"
    fi
  else
    vm_check_skip "备份目录不存在: $__root"
  fi

  # 镜像库
  vm_images_dir __dir
  if [ -d "$__dir" ]; then
    __size=$(vm_dir_size_bytes "$__dir")
    vm_check_ok "镜像库: ${__dir}（$(vm_human_size "$__size")）"
  else
    vm_check_skip "镜像库不存在: $__dir"
  fi

}

# cmd_health_services —— 关键服务
cmd_health_services() {
  log_section "服务状态"

  # libvirtd
  if os_has_cmd systemctl; then
    if systemctl is-active --quiet libvirtd 2>/dev/null; then
      vm_check_ok "libvirtd 运行中"
    elif systemctl is-active --quiet libvirt 2>/dev/null; then
      vm_check_ok "libvirt 运行中"
    else
      vm_check_warn "libvirtd 未运行"
    fi
  elif pgrep -x libvirtd >/dev/null 2>&1; then
    vm_check_ok "libvirtd 进程存在"
  else
    vm_check_skip "无法探测 libvirtd（无 systemctl/无进程）"
  fi

  # qemu 进程
  local __q=0
  __q=$(pgrep -c -f qemu-system 2>/dev/null || echo 0)
  vm_is_number "$__q" || __q=0
  if [ "$__q" -gt 0 ]; then
    vm_check_ok "qemu 进程 $__q 个"
  else
    vm_check_warn "没有 qemu 进程（可能没有 VM 在跑）"
  fi

}

cli_cmd health "健康巡检（只读）" "health [all|host|vms|storage|services] [-n NAME]"
