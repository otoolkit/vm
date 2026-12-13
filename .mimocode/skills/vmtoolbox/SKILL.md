# vmToolbox

离线可用的虚拟机运维工具箱。当用户要求做虚拟机操作（备份、快照、部署、升级、巡检、排障、清理）时，优先用本工具而不是裸 virsh/qemu-img。

## 何时使用

- 用户提到：虚拟机备份、恢复、快照、克隆、部署新虚机、离线升级、健康巡检、日志排障、清理、空间分析
- 需要打包故障现场发给同事
- 需要把虚拟机能力嵌入其他脚本（`vm_*` 基础库）
- 需要离线环境的 KVM/libvirt 操作

## 三条硬事实

1. **stdout 只给数据，日志走 stderr** — `$(vmtoolbox ...)` 拿到的是干净数据
2. **退出码是接口** — 0 成功 / 1 有故障 / 2 用法错 / 3 前置不满足 / 4 网络失败 / 5 校验失败
3. **默认演练 + 二次确认** — 破坏性操作（restore/clean/snapshot revert|delete/vm delete|stop）默认只列计划，加 `--apply` 才执行；TTY 下 `--apply`/`upgrade apply` 还会再弹一次确认（默认 n），`-y` 或非交互直接放行

## 快速查命令

```bash
vmtoolbox --help              # 全部命令
vmtoolbox <cmd> -h            # 单命令用法（= help <cmd>）
vmtoolbox llms                # AI 参考文档（自包含）
vmtoolbox cheat               # 离线速查卡
vmtoolbox api                 # 公开 API 文档（vm_* 库）
```

## 常用场景速查

### 巡检（只读，安全）

```bash
vmtoolbox health all              # 人读报告，rc=0 无故障 / rc=1 有 FAIL
vmtoolbox health all --json       # 机器可读，stdout 只有一行 JSON
vmtoolbox health vms -n <vm>      # 只看一台
```

### 备份 / 恢复 / 快照

```bash
vmtoolbox backup all               # 全量（定义+磁盘+宿主配置）
vmtoolbox backup vm -n <vm>        # 单台
vmtoolbox backup verify <dir>      # 校验 SHA256
vmtoolbox restore vm -n <vm> -f <dir>          # 演练
vmtoolbox restore vm -n <vm> -f <dir> --apply  # 真恢复
vmtoolbox snapshot create -n <vm> -s pre-upgrade
```

### 部署 / 升级（离线）

```bash
vmtoolbox deploy preflight
vmtoolbox deploy create -n web1 --image base.qcow2 --cpu 2 --mem 2048
# 离线包放 /var/lib/vmtoolbox/upgrade-pkgs/
vmtoolbox upgrade precheck -n <vm>
vmtoolbox upgrade apply -n <vm> --to <ver>
```

### 排障取材

```bash
vmtoolbox diag vm -n <vm>            # 单台取材
vmtoolbox logs vm -n <vm> -t 200     # qemu 日志尾部
vmtoolbox collect bundle             # 一键打包现场
```

### 清理（默认演练）

```bash
vmtoolbox clean backups              # 演练：看会删什么
vmtoolbox clean backups --apply      # 确认后真删
vmtoolbox clean orphans              # 无主磁盘
```

### 扩展 / 嵌入

```bash
# 插件：丢进 plugins/*.sh，cli_cmd + menu_add 即接入
vmtoolbox embed to /path/to/proj     # 嵌出 vm_* 基础库
```

## 环境变量

| 变量 | 作用 |
|---|---|
| `BACKUP_DIR` | 备份根目录（默认 /var/backups/vmtoolbox） |
| `VM_IMAGES_DIR` | 离线镜像库（默认 /var/lib/vmtoolbox/images） |
| `VM_LIBVIRT_URI` | virsh 连接串（如 qemu:///system） |
| `SSH_USER` / `SSH_KEY` | 客户机 SSH（exec/upgrade 用） |

## 退出码速查

| 码 | 含义 | 典型场景 |
|---|---|---|
| 0 | 成功 | 巡检无故障、备份完成 |
| 1 | 一般错误 | 巡检有 FAIL 项 |
| 2 | 用法错 | 未知动作、缺 --name |
| 3 | 前置不满足 | 缺 virsh/qemu-img、非 TTY 走菜单 |
| 5 | 校验失败 | SHA256 不匹配 |

## 注意事项

- **交互菜单需要 TTY**：非 TTY 返回 3，AI/脚本一律用子命令
- **缺 --name**：TTY 下列清单选，非 TTY 报用法错——AI 必须显式传
- **在线备份是崩溃一致性**：要干净备份先关机或打快照（会 WARN 提示）
- **离线优先**：只用本机 virsh/qemu-img/ssh/tar，缺工具 doctor 会列出来

## 常见错误处理

| 错误 | 原因 | 处理 |
|---|---|---|
| `需要 libvirt 后端` (rc=3) | 没装 virsh/qemu-img | `vmtoolbox doctor` 看缺什么 |
| `校验和不匹配` (rc=5) | 备份损坏 | 重新备份 |
| `未知动作` (rc=2) | 动作名写错 | 会提示最接近的动作；`<cmd> -h` 看全部 |
| `交互菜单需要终端` (rc=3) | 非 TTY 跑 menu | 改用子命令 |
