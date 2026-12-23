# vmToolbox

[![OToolkit 官网](https://img.shields.io/badge/🌐-OToolkit%20官网-0d7a5f)](https://otoolkit.github.io/)

[![CI](https://github.com/otoolkit/vm/actions/workflows/ci.yml/badge.svg)](https://github.com/otoolkit/vm/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/otoolkit/vm)](https://github.com/otoolkit/vm/releases)
[![Pages](https://img.shields.io/badge/🌐-使用网站-otoolkit.github.io/vm-3fb950)](https://otoolkit.github.io/vm/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](https://github.com/otoolkit/vm/blob/main/LICENSE)
[![Bash](https://img.shields.io/badge/bash-3.2%2B-4EAA25)](https://github.com/yi-nology/shellkit)
[![shellkit](https://img.shields.io/badge/built%20on-shellkit-8A8A8A)](https://github.com/yi-nology/shellkit)

**OToolkit 家族**（同一套 ShellKit 架构的离线运维工具，覆盖操作系统 / 集群 / 虚拟机 / 镜像 / 数据库 / 中间件 / 可观测性）：

[统一官网](https://otoolkit.github.io/toolboxes/) · [K8sToolbox](https://otoolkit.github.io/k8s/) · [LinuxToolbox](https://otoolkit.github.io/linux/) · [vmToolbox](https://otoolkit.github.io/vm/) · [imgToolbox](https://otoolkit.github.io/img/) · [离线使用指南](https://otoolkit.github.io/usage/) · [AI 使用指南（可选）](https://otoolkit.github.io/ai-guide/) · [站点 llms.txt](https://otoolkit.github.io/llms.txt)

> 离线、无 AI 也能完整使用：直接运行 `vmtoolbox` 进入交互菜单，`vmtoolbox --help` / `doctor` / `cheat` 均随包提供。

离线可用的虚拟机运维工具箱。一套 shell 命令覆盖**备份、恢复、部署、升级、健康监控、
日志排障、清理、空间分析、现场打包、客户机命令执行**，面向没有外网的机房与堡垒机环境。

用 [shellkit](https://github.com/yi-nology/shellkit) 装配：日志走 stderr、失败有固定退出码、
写文件原子、Bash 3.2+ 兼容（macOS 自带 bash 可直接跑）。库默认随工程走（`vendor/shellkit`），
拷到任何机器都不需要先装 shellkit；也可与同族 toolbox 共享一份（见「共享一份 shellkit」）。

**双模式**：无参数进入交互菜单；给了子命令就是可脚本化的 CLI。
**可扩展**：新命令丢进 `commands/`，新能力丢进 `plugins/`，菜单项用 `menu_add` 注册；
`lib/vm.sh` 的 `vm_*` 函数是公开基础库，可被外部工程 source 复用。

## 快速开始

```bash
cp config.example config      # 按需改 BACKUP_DIR / SSH_* / 阈值
./bin/vmtoolbox doctor        # 工具链自检
./bin/vmtoolbox --help        # 22 个子命令
./bin/vmtoolbox               # 无参数 = 交互菜单（需要终端）
./bin/vmtoolbox cheat         # 离线命令速查卡
```

建议把入口软链进 PATH：

```bash
ln -s "$PWD/bin/vmtoolbox" ~/.local/bin/vmtoolbox
```

## 安装（一键）

```bash
# 在线：拉最新 Release，校验 SHA256 后装到 ~/.local/share/vmtoolbox
curl -fsSL https://raw.githubusercontent.com/otoolkit/vm/main/install.sh | bash

# 离线：克隆/拷贝仓库后本地装（不联网）
./install.sh

# 卸载
./install.sh --uninstall --yes
```

软链默认落在 `~/.local/bin/vmtoolbox`；`--prefix` / `--link-dir` 可改位置；
已有 `config` 不会被覆盖。装完自检：`vmtoolbox doctor`。

## 命令一览

| 命令 | 作用 | 常用动作 |
|---|---|---|
| `vm` | 虚拟机生命周期 | `list` `info` `start` `shutdown` `stop` `reboot` `ip` `disks` `delete`（`stop`/`delete` 需 `--apply`；`list` 支持 `--json`） |
| `snapshot` | 快照管理 | `create` `list` `revert` `delete`（回滚/删除需 `--apply`） |
| `backup` | 离线备份 | `all` `vm` `config` `list` `verify` `prune` |
| `restore` | 从备份恢复 | `vm` `config` `list`（默认演练，`--apply` 才动手） |
| `deploy` | 离线部署 | `preflight` `images` `create` `clone` |
| `upgrade` | 离线升级 | `precheck` `plan` `apply` `status` |
| `health` | 健康巡检（只读） | `all` `host` `vms` `storage` `services`，支持 `--json` |
| `diag` | 排障取材 | `vm` `host` `network` `all` |
| `logs` | 日志查看/收集 | `collect` `vm` `host` |
| `clean` | 清理（默认演练） | `backups` `snapshots` `logs` `orphans` `all` |
| `space` | 空间用量 | `report` `analyze` `backups` |
| `collect` | 打包运维现场 | `bundle` `list` |
| `exec` | 客户机内执行 | `-n <vm>` / `--all` + 命令 |
| `related` | OToolkit 生态相关工具箱与联动提示 | `--json` |
| `cheat` | 离线速查卡 | `all` `vm` `backup` `snapshot` `deploy` `upgrade` `troubleshoot` |
| `doctor` | 工具链自检 | |
| `menu` | 交互式主菜单 | |
| `llms` | 打印 AI 参考文档（同 `docs/llms.txt`） | |
| `api` | 打印公开 API 文档 | |
| `embed` | 嵌出基础库（`to DIR` 落 `DIR/vendor/vmtoolbox/` / `api`） | |
| `history` | 操作历史（按 VM 过滤） | |
| `network` | 网络情况（list/vm/leases/all） | |
| `version` | 版本信息 | |

## 典型工作流

**每天巡检**

```bash
vmtoolbox health all            # 退出码 0=无故障（可有告警），1=有 FAIL
vmtoolbox space report
```

**出事了先取材**

```bash
vmtoolbox collect bundle -o /tmp/incident-20240101
# 产出一个 tar.gz：健康巡检 + 空间 + 虚拟机清单 + 备份索引 + 环境
vmtoolbox diag vm -n web-01
```

**部署新机器**

```bash
vmtoolbox deploy preflight
cp base.qcow2 /var/lib/vmtoolbox/images/
vmtoolbox deploy create -n web-01 --image base.qcow2 --cpu 4 --mem 8192 --disk 100
```

**升级（离线包）**

```bash
vmtoolbox backup vm -n web-01                 # 先备份
vmtoolbox snapshot create -n web-01 -s pre-upgrade
# 把 .deb / .rpm 放进 /var/lib/vmtoolbox/upgrade-pkgs/
vmtoolbox upgrade precheck -n web-01
vmtoolbox upgrade apply -n web-01 --to v2.0 --reboot
vmtoolbox upgrade status
```

**清理（先演练再动手）**

```bash
vmtoolbox clean backups            # 先看会删什么
vmtoolbox clean backups --apply    # 确认后再删
vmtoolbox clean orphans            # 找无主磁盘镜像
```

## 架构

```
bin/vmtoolbox          入口：定位自身 -> 加载库与应用 -> cli_run（无参数进菜单）
lib/bootstrap.sh       基础层入口（给别人引用的就是这层）
lib/find_shellkit.sh   shellkit 查找与加载（进程内只载一次）
lib/app.sh             装配层：配置 + 加载 lib/*.sh、commands/*.sh、plugins/*.sh
lib/vm.sh              基础库：后端探测 / 生命周期 / 快照 / 备份原语 / 检查记账（公开 vm_* API）
lib/menu.sh            交互菜单引擎（menu_add 注册，menu_run 主循环）
commands/*.sh          每个子命令一个文件，末尾 cli_cmd 注册自己
plugins/*.sh           扩展点：不改工程源码就能加菜单项与能力
vendor/shellkit/       库副本（版本见 vendor/shellkit/VERSION；可剥离）
tests/                 断言库 + 逐文件执行器
```

### 三种扩展姿势

1. **新子命令**：复制 `commands/vm.sh` 改名，改 `cmd_<name>` 与末尾 `cli_cmd`，分发器不用动。
2. **插件**：往 `plugins/` 丢一个 `.sh`，里面 `cli_cmd` 注册命令、`menu_add` 加菜单项。
3. **当基础库**：外部工程 `. /path/to/vmtoolbox/lib/bootstrap.sh` 一行拿到
   shellkit + `vm_*` API（配置走 `vm_conf`，出参走 `_vm_out`，Bash 3.2 兼容）。

### 共享一份 shellkit（多工程组装）

同族多个 toolbox 可以组装进同一个新工程，**只需要一份 shellkit**。
查找链（先命中先用，见 `lib/find_shellkit.sh`）：

1. `$SHELLKIT_DIR` —— 显式指定
2. `<项目>/../vendor/shellkit` —— 组装根共享副本
3. `<项目>/../shellkit` —— 开发时同级检出
4. `<项目>/vendor/shellkit` —— 工程自带副本（独立发布 / 离线）
5. `$PROJECT_HOME/vendor/shellkit` / `~/.local/share/shellkit` / `/usr/local/share/shellkit`

组装布局：

```
newproject/
  vendor/shellkit/      ← 全局只留这一份
  vmtoolbox/            ← 可以剥掉自带的 vendor/
  k8stoolbox/
  linuxtoolbox/
```

同一 bash 进程里 source 多个工程的 `bootstrap.sh` 是安全的：`load_shellkit`
有加载守卫，第二次不会再 source shellkit，也就不会冲掉先注册的子命令。

### 组合复用（借同族其它 toolbox）

`use_toolbox` 是借同族其它 toolbox 能力的标准入口（`lib/find_shellkit.sh` 里，
四个 toolbox 通用）：

```bash
. /path/to/vmtoolbox/lib/bootstrap.sh        # 先装好 shellkit 与 vm_*
use_toolbox k8stoolbox "$PWD" || exit $?     # 借来 k8s_*
use_toolbox linuxtoolbox "$PWD" || exit $?   # 借来 lin_*
vm_list && k8s_kubectl get nodes             # 多套 API 同时可用
```

解析顺序：`../<NAME>` → `vendor/<NAME>` → `~/.local/share/<NAME>` → `/usr/local/share/<NAME>`。
只 source 目标的 `lib/bootstrap.sh`（基础层，不带它的命令与界面）；
shellkit 只用调用方已加载的那一份 —— 目标自带的 `vendor/shellkit` **不会被引用**。
同一 NAME 一个进程只加载一次（记在 `SK_TOOLBOX_LOADED`），出参 `TOOLBOX_ROOT`。
退出码：0 成功（含已借过）/ 2 借不到 / 3 找不到。

同级检出、上面的组装布局、`embed` 出的 `vendor/<toolbox>` 布局都在第一级
`../<NAME>` 命中；独立安装走 `~/.local/share/<NAME>`。

## 离线约定

- 不访问外网。所有命令只用本机工具：`virsh` `qemu-img` `ssh` `tar`。
- 缺工具时**明确跳过并告警**，不静默降级（`doctor` 会列出来哪些能力不可用）。
- 危险动作（删除/覆盖/断电/回滚）默认只演练，带 `--apply` 才真动手。
- 备份产物自带 `SHA256SUMS` 与 `MANIFEST.txt`，`backup verify` 可验。
- 收集产物是 `tar.gz`，可直接拷走。

## 配置

`config.example` 是模板，复制成 `config`。取值优先级（shellkit 硬约定）：

    显式参数 > 环境变量 > config 文件 > 内置默认值

配置文件路径用 `VTB_HOME` 覆盖（默认 `$VTB_ROOT/config`）；`APP_CONF`/`APP_ROOT`
已更名为 `VTB_HOME`/`VTB_ROOT`，避免与其它工具箱撞名。

关键项：

```bash
BACKUP_DIR=/var/backups/vmtoolbox      # 备份根目录
VM_IMAGES_DIR=/var/lib/vmtoolbox/images # 离线镜像库（qcow2/iso）
VM_DISK_DIR=/var/lib/libvirt/images     # 新建磁盘落点
SSH_USER=root                           # 客户机 SSH 用户
HEALTH_DISK_THRESHOLD=85                # 巡检阈值
```

## 给 AI 用

AI / 脚本接入从这三处进入，都不需要联网：

```bash
./bin/vmtoolbox llms          # 打印 AI 参考文档（同 docs/llms.txt，站点也有）
./bin/vmtoolbox <cmd> -h      # 单命令用法（= help <cmd>）
./bin/vmtoolbox --help        # 全部命令
```

`health` / `vm list` / `history` / `backup list` / `snapshot list` 都支持 `--json`（stdout 单行 JSON）。
`docs/llms.txt` 是自包含的：退出码语义、stdout/stderr 约定、危险动作演练默认、
命令速览、常见任务→命令映射、配置键、已知坑。站点镜像：
https://otoolkit.github.io/vm/llms.txt

## 退出码

| 码 | 含义 |
|---|---|
| 0 | 成功（巡检命令：无故障） |
| 1 | 一般错误（巡检命令：有 FAIL 项） |
| 2 | 用法错 |
| 3 | 前置条件不满足（缺工具、后端不可用、目录不存在） |
| 4 | 网络失败 |
| 5 | 校验失败（SHA256 不匹配） |

## 开发

```bash
make test        # 全部测试
make lint        # shellcheck
make fmt         # shfmt 只检查
make completion  # bash 补全脚本
```

结构与改法见 [AGENTS.md](AGENTS.md)。加子命令：复制 `commands/backup.sh`，
改 `cmd_<name>` 与末尾 `cli_cmd`，分发器不用动。

## 硬约定（来自 shellkit，别违反）

1. stdout 只给数据，日志一律 `log_*`（stderr）。
2. 出参用 `_vm_out VAR VALUE`，不要直接 `printf -v`；出参名禁用 `_vmx_` 前缀
   （那是库内部命名空间，撞名会静默写进库的局部变量）。
3. 取值优先级统一走 `vm_conf`（内部 `conf_get_any`）。
4. 写文件用 `fs_atomic_write` / `fs_atomic_copy`。
5. 危险动作两道闸：默认演练（`--apply` 才执行）+ TTY 下二次确认（`-y`/非交互放行）。
6. Bash 3.2 兼容：禁 `declare -A` `local -n` `mapfile` `${v^^}` `[[ -v ]]`；
   空数组写 `${arr[@]+"${arr[@]}"}`；`$var` 后面紧跟中文时必须写 `${var}`。
