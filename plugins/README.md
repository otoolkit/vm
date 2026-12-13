# plugins/ —— 插件目录

放一个 `*.sh` 进来就会被自动加载（`lib/app.sh` 启动时 source），与内置命令**同权**：

- `cli_cmd <name> "描述" "<用法>"` 注册子命令 → 自动进 `--help`、补全、`help <name>`
- `menu_add "分组" "标题" "vmtoolbox <name> ..."` 注册交互菜单项
- 需要时 `app_conf_load` 取配置、`vm_*` 用基础库

约束（与内置一致）：

- Bash 3.2 兼容；stdout 只给数据，日志走 `log_*`
- 出参用 `_vm_out`；出参名禁用 `_vmx_` 前缀
- 危险动作默认演练，`--apply` 才动手

拷贝 `hello.sh.example` 为 `hello.sh` 即可试跑：

```bash
cp plugins/hello.sh.example plugins/hello.sh
./bin/vmtoolbox hello --who 世界
rm plugins/hello.sh   # 不想要了就删
```
