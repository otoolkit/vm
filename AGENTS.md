# 这个工程：vmToolbox

这是一个 shellkit 工程。库通常在 `vendor/shellkit/`，随工程走，不改全局环境；
也可由 `lib/find_shellkit.sh` 的查找链落到组装根共享副本 / 同级检出 / 用户·系统安装
（多工程组装成一个新工程时只留一份 shellkit）。

## 结构

    bin/vmtoolbox          入口：定位自身 -> 加载库与应用 -> cli_run（无参数进菜单）
    lib/bootstrap.sh       基础层入口（给别人引用的就是这层）
    lib/find_shellkit.sh   shellkit 查找与加载（进程内只载一次）
    lib/app.sh             装配层：配置路径 + 加载 lib/*.sh 与 commands/*.sh 与 plugins/*.sh
    lib/vm.sh              基础库：后端/生命周期/快照/备份原语/检查记账（公开 vm_* API）
    lib/menu.sh            交互菜单引擎（menu_add 注册，menu_run 主循环）
    commands/*.sh          每个子命令一个文件，末尾 cli_cmd 注册自己
    plugins/*.sh           扩展点：不改工程源码就能加命令与菜单项（目录可选）
    vendor/shellkit/       库副本（版本见 vendor/shellkit/VERSION；可剥离）
    tests/                 断言库 + 逐文件执行器
    config.example         配置模板

## 加一个子命令：改两处，分发器不用动

1. 新建 `commands/<cmd>.sh`，复制 `commands/vm.sh` 改名，改函数名 `cmd_<cmd>` 与
   末尾的 `cli_cmd <cmd> "描述" "<cmd> [选项]"`。
2. 命令名带短横会自动派发到下划线函数名（`my-cmd` -> `cmd_my_cmd`）。
3. `make test`。

## 改行为之前先看这里

- 配置读写一律 `vm_conf`（内部走 `conf_get_any`），不要自己 `grep` 配置文件。
- 日志一律 `log_*`（走 stderr），不要 `echo` 到 stdout。
- 出参（往调用方变量写值）一律 `_vm_out VAR VALUE`；**出参名禁用 `_vmx_` 前缀**
  （那是 lib/vm.sh 的内部命名空间，撞名会静默写进库的局部变量）。
- 危险动作（删除/覆盖/断电/回滚）默认演练，`--apply` 才真动手。
- 想改 `vendor/shellkit/` 里的东西？它是镜像，**会被下一次 vendor 覆盖**。
  需要新能力就升级库版本，而不是就地改。
- shellkit 的落点统一走 `lib/find_shellkit.sh`（`load_shellkit`），不要在
  各处硬编码 `vendor/shellkit` 路径。同一进程里只允许 source 一次 shellkit ——
  二次加载会重置 `SK_CLI_NAMES` 等全局，冲掉先注册的子命令。
- 组合复用：借同族其它 toolbox 的 API 用 `use_toolbox <NAME> [BASE]`（同在
  `lib/find_shellkit.sh`），如 `use_toolbox linuxtoolbox "$PWD"` 拿到 `lin_*`。
  只 source 目标的 `lib/bootstrap.sh`，它自带的 `vendor/shellkit` 不会被引用。

## 验证

    make test          # 必须绿
    make lint          # shellcheck（装了才跑）
    ./bin/vmtoolbox --help

## 通用规则：用 shellkit 写 Bash

shellkit 是一个 Bash 库加脚手架：日志、配置、下载校验、重试、单实例锁、CLI 框架、i18n
都已经写好且测过。**你要做的是装配，不是重新实现一遍。**

### 三条硬事实

1. **基线是 Bash 3.2+**（macOS 自带的 /bin/bash 就是 3.2.57）。不是 4.x，不是 5.x。
2. **stdout 只给数据，日志一律 stderr。** 所以 `v=$(vm_conf KEY)` 永远是干净的。
3. **出参用 `_vm_out "$var" value`，函数不直接改调用方变量。** 3.2 没有 nameref。

### 禁用语法对照

写之前先看这张表。左边这些**在 3.2 上直接崩**，不是风格问题。

| 别写 | 写这个 | 在 3.2 上会怎样 |
|---|---|---|
| `declare -A m` | `case` 分派，或两个平行数组 | 报 `declare: -A: invalid option` |
| `${v^^}` / `${v,,}` | `printf '%s' "$v" \| tr a-z A-Z` | `bad substitution` |
| `local -n ref=$1` | 出参：`_vm_out "$var" value` | 报无效选项 |
| `mapfile -t a < f` | `while IFS= read -r l; do ...; done < f` | `command not found` |
| `[[ -v x ]]` | `[ -n "${x:-}" ]` | 条件表达式语法错 |
| `"${arr[@]}"`（数组可能为空） | `${arr[@]+"${arr[@]}"}` | `set -u` 下 unbound variable |
| `arr+=(x)` | `arr[${#arr[@]}]=x` | 能跑，但别和空数组展开混用 |

其余注意：`local -a` 声明数组可以，但未赋值的空数组在 `set -u` 下遍历会报错，
一律写成 `${arr[@]+"${arr[@]}"}`。

### 动手前

1. **先找现成的。** 需要的能力大概率已经在 `lib/core/` 里：日志、配置、下载、校验、
   重试、锁、清理、交互、CLI、i18n。不要先写一版再想着替换。
2. **不确定签名就查 `vendor/shellkit/lib/core/` 源码注释，不要发明函数名。**
   幻觉出来的 API（比如 `conf_require`、`log_success`）会让脚本在运行时才炸。
3. **写完就跑验证命令**（见下）。不要声称"应该能跑"。

### 交付前自检

    bash -n 改过的脚本            # 语法
    shellcheck -S warning -x ...  # 有则跑
    make test                     # 工程里的测试
    ./bin/vmtoolbox --help        # 帮助能不能出来

三条判据要同时成立才算过：**退出码为 0**、**没有 FAIL 行**、**你自己看过输出**。
只看退出码会漏掉"命令根本没跑"，只看输出会漏掉静默失效。

### 退出码

| 码 | 含义 |
|---|---|
| 0 | 成功 |
| 1 | 一般错误 |
| 2 | 用法错（参数不对） |
| 3 | 前置条件不满足（缺命令、非 root、该交互却没有默认值） |
| 4 | 网络失败 |
| 5 | 校验失败（sha256 不匹配、文档与代码不一致） |

返回码就是接口的一部分：**不要用 `exit 1` 糊弄所有失败**。

### 已踩过的坑（别再踩）

- **出参名撞库局部变量**：`vm_backup_root __d` 里 `__d` 恰好是被调函数的局部名时，
  `printf -v` 会写进被调方的局部变量，调用方拿到空值且不报错。解法：库内部局部一律
  `_vmx_` 前缀，出参名不用 `_vmx_` 前缀（`_vm_out` 会挡）。
- **`$var` 后面紧跟中文**：bash 会把中文并进变量名（`"$__name）"` 解析成变量 `__name）`）。
  中文/全角标点前一律写 `${var}`。
- **`assert_true` 不能带提示文案**：多出来的字符串会变成被测命令的参数。
