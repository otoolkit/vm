#!/usr/bin/env bash
#
# embed 子命令 —— 把 vmToolbox 作为基础库嵌进别的工程。
#
# 嵌进去之后，对方一行 source 就能用上全部基础能力：
#
#     . vendor/vmtoolbox/lib/bootstrap.sh
#     vm_need_backend libvirt || exit $?
#     vm_list
#
# 拷过去的东西：lib/（bootstrap + find_shellkit + vm）+ VERSION + API.md。
# vendor/shellkit 有就一并拷（嵌出的副本可独立跑）；没有也能嵌 ——
# 对方的查找链会从组装根 / SHELLKIT_DIR / 系统安装找到共用的 shellkit。
# 不拷 commands/、tests/、lib/menu.sh —— 那是「应用」层，对方自己长。

cmd_embed() {
  local __to="" __force="" __action=""
  cli_opt_init
  cli_opt __to --to -t 1
  cli_opt __force --force -f
  cli_opts "$@" || return $?

  __action=${SK_OPTS_LEFT[0]:-to}

  case "$__action" in
    to)
      if [ -z "$__to" ]; then
        __to=${SK_OPTS_LEFT[1]:-}
      fi
      embed_to "$__to" "$__force" || return $?
      ;;
    api | doc)
      embed_api_doc || return $?
      ;;
    *)
      vm_suggest_action "$__action" to api
      return "$SK_USAGE"
      ;;
  esac
  return 0
}

# embed_to DEST [FORCE] —— 落盘到 DEST/vendor/vmtoolbox
embed_to() {
  local __dest=${1:-} __force=${2:-} __target="" __f=""
  if [ -z "$__dest" ]; then
    log_error "用法: vmtoolbox embed to <目标工程目录>"
    return "$SK_USAGE"
  fi
  if [ ! -d "$__dest" ]; then
    log_error "目标不是目录: $__dest"
    return "$SK_PRECOND"
  fi

  __target="$__dest/vendor/vmtoolbox"
  if [ -d "$__target" ] && [ -z "$__force" ]; then
    log_error "目标已存在: ${__target}（加 --force 覆盖）"
    return "$SK_PRECOND"
  fi

  fs_ensure_dir "$__target" 755 || return "$SK_ERR"

  # 1. 公开基础层
  fs_ensure_dir "$__target/lib" 755 || return "$SK_ERR"
  for __f in bootstrap.sh find_shellkit.sh vm.sh; do
    __src="$APP_ROOT/lib/$__f"
    if [ ! -f "$__src" ]; then
      log_error "缺源文件: $__src"
      return "$SK_PRECOND"
    fi
    fs_atomic_copy "$__src" "$__target/lib/$__f" || return "$SK_ERR"
    log_debug "copied lib/$__f"
  done

  # 2. shellkit 依赖（自带 vendor 就镜像一份；没有就靠查找链用共享副本）
  if [ -d "$APP_ROOT/vendor/shellkit" ]; then
    run --no-die rm -rf "$__target/vendor" || true
    fs_ensure_dir "$__target/vendor" 755 || return "$SK_ERR"
    run --no-die cp -R "$APP_ROOT/vendor/shellkit" "$__target/vendor/shellkit" || return "$SK_ERR"
    log_ok "shellkit 库已镜像"
  else
    log_warn "本工程未自带 vendor/shellkit，嵌出的副本靠查找链用共享 shellkit"
  fi

  # 3. 版本与 API 文档
  if [ -f "$APP_ROOT/VERSION" ]; then
    fs_atomic_copy "$APP_ROOT/VERSION" "$__target/VERSION" || true
  fi
  embed_api_doc >"$__target/API.md" 2>/dev/null || true

  # 4. 一行接入示例
  fs_atomic_write "$__target/README.embed.md" "vmToolbox 基础库

接入一行：

    . \"vendor/vmtoolbox/lib/bootstrap.sh\"

之后可用 vm_* （后端探测 / 生命周期 / 快照 / 备份原语 / 巡检记账）与
shellkit 的 log_* conf_* fs_* run …。出参约定 _vm_out，命名空间 _vmx_*。
shellkit 落点由 lib/find_shellkit.sh 查找（自带 vendor / 组装根共享 / 同级 /
用户·系统安装）。完整 API 见 API.md；交互/命令层没拷过来，只装能力。

升级：在有网机器上更新 vmToolbox 后重新执行
    vmtoolbox embed to <你的工程> --force
" 644 || true

  log_ok "已嵌入: $__target"
  printf '%s\n' "$__target"
  printf '%s\n' "接入: . \"\$PWD/vendor/vmtoolbox/lib/bootstrap.sh\"" >&2
  return 0
}

# embed_api_doc —— 把公开 API 打出来（供 API.md 与 `embed api` 用）
embed_api_doc() {
  cat <<'EOF'
# vmToolbox 公开 API

入口（一行 source）：

    . vendor/vmtoolbox/lib/bootstrap.sh

（会经 lib/find_shellkit.sh 找到 shellkit 并载入 lib/vm.sh；
也可以手工先 source shellkit 再 source lib/vm.sh。）

## 稳定性约定

- `vm_*` 公开函数名与退出码语义视为稳定，破坏性改动升版本号。
- `_vm_out` 是出参赋值原语（带保留名校验）；`_vmx_*` 是库内部命名空间，
  **出参变量名禁止用 `_vmx_` 前缀**（撞名会静默写进库的局部变量）。
- `log_*` `conf_*` `fs_*` `run` `retry` `ask_*` 来自 shellkit，按其兼容性政策走。

## 配置与后端

| 函数 | 说明 | 退出码 |
|---|---|---|
| `vm_conf KEY [DEFAULT]` | 取配置并 trim（显式 > 环境 > config > 默认） | 0 |
| `vm_backend OUTVAR` | 探测后端写入 OUTVAR：`libvirt`/`qemu`/`none` | 0 / 2 |
| `vm_need_backend WANT` | 后端不满足即失败（libvirt 覆盖 qemu） | 0 / 3 |
| `vm_need_tools TOOL...` | 缺工具列出清单并失败 | 0 / 3 |
| `vm_virsh ARGS...` | 带 VM_LIBVIRT_URI 的 virsh | 透传 |

## 生命周期（libvirt）

| 函数 | 说明 | 退出码 |
|---|---|---|
| `vm_list` | 全部域名（含关机），每行一个 → stdout | 0 |
| `vm_exists NAME` | 域是否存在 | 0 / 1 |
| `vm_state OUTVAR NAME` | 状态（running / shut off / …） | 0 / 2 |
| `vm_is_running NAME` | 在跑返回 0 | 0 / 1 |
| `vm_start` `vm_shutdown` `vm_stop` `vm_reboot` | 启动 / 优雅关机 / 断电 / 重启 | 0 / 2 |
| `vm_undefine NAME` | 删定义（不动磁盘） | 0 / 2 |
| `vm_define_file XML` | 从 XML 定义域 | 0 / 2 / 3 |
| `vm_domxml OUTVAR NAME` | 导出域 XML 到临时文件，路径写 OUTVAR | 0 / 2 |
| `vm_ip OUTVAR NAME` | 第一个 IPv4（取不到写空） | 0 / 2 |
| `vm_disks OUTVAR NAME` | 磁盘后端路径，每行一个 | 0 / 2 |
| `vm_uuid OUTVAR NAME` | 域 UUID | 0 / 2 |
| `vm_ask_name OUTVAR [PROMPT]` | 交互选虚机（非 TTY 返回 3） | 0 / 2 / 3 |

## 快照

| 函数 | 说明 |
|---|---|
| `vm_snap_create NAME SNAP [DESC]` | 内部磁盘快照 |
| `vm_snap_list NAME` | 快照名 → stdout |
| `vm_snap_revert NAME SNAP` | 回滚 |
| `vm_snap_delete NAME SNAP` | 删除 |

## 备份原语

| 函数 | 说明 |
|---|---|
| `vm_backup_root OUTVAR` / `vm_collect_root OUTVAR` / `vm_images_dir OUTVAR` | 目录约定 |
| `vm_new_backup_dir OUTVAR [TAG]` | 建 `<root>/<TAG>-<ts>` |
| `vm_backup_vm NAME DIR` | 单台：域 XML + 磁盘（在线副本会 WARN 崩溃一致性） |
| `vm_backup_config DIR` | 宿主网络/存储池定义 + 清单 |
| `vm_backup_write_manifest DIR ACTION` | MANIFEST.txt + SHA256SUMS |
| `vm_backup_verify DIR` | 校验 SHA256（不匹配返回 5） |
| `vm_backup_list` | 备份清单表格 → stdout |

## 巡检记账

| 函数 | 说明 |
|---|---|
| `vm_check_begin TITLE` / `vm_check_end` | 开一轮 / 收尾（有 FAIL 返回 1） |
| `vm_check_ok/warn/fail/skip TEXT` | 记一条并打到 stdout |
| `vm_check_summary_json` | 单行 JSON 汇总 → stdout |

## 小工具

`vm_ts` `vm_human_size BYTES` `vm_file_size OUTVAR FILE` `vm_dir_size_bytes DIR`
`vm_percent_used MP` `vm_is_number V` `vm_count_lines` `vm_have_line TEXT`
`vm_json_escape S` `vm_tool_version CMD` `vm_suggest_action BAD A1 A2...`

## 退出码（全工具箱统一）

0 成功 / 1 一般错误（巡检=有 FAIL）/ 2 用法错 / 3 前置不满足 / 4 网络失败 / 5 校验失败
EOF
  return 0
}

cli_cmd embed "嵌出基础库到别的工程（to DIR | api）" "embed [to <DIR> | api] [--force]"
