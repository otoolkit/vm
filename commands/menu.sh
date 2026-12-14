#!/usr/bin/env bash
#
# menu 子命令：交互式主菜单（无参数启动 vmtoolbox 时就是它）。
# 内置菜单项在这里注册；plugins/*.sh 用 menu_add 加自己的项。

cmd_menu() {
  cli_opt_init
  cli_opts "$@" || return $?
  app_conf_load || return $?
  menu_run
}

# menu_register_defaults —— 内置菜单项。入口加载本文件时就注册好，
# 交互运行与 --help 互不影响（菜单注册表独立于 CLI 注册表）。
menu_register_defaults() {
  menu_clear

  menu_add "虚拟机" "查看全部虚拟机（状态/IP）" "vmtoolbox vm list"
  menu_add "虚拟机" "虚拟机详情" "vmtoolbox vm info"
  menu_add "虚拟机" "启动虚拟机" "vmtoolbox vm start"
  menu_add "虚拟机" "优雅关机" "vmtoolbox vm shutdown"
  menu_add "虚拟机" "强制断电" "vmtoolbox vm stop"
  menu_add "虚拟机" "重启虚拟机" "vmtoolbox vm reboot"
  menu_add "虚拟机" "删除虚拟机（演练）" "vmtoolbox vm delete"

  menu_add "快照" "创建快照" "vmtoolbox snapshot create"
  menu_add "快照" "快照列表" "vmtoolbox snapshot list"
  menu_add "快照" "回滚到快照" "vmtoolbox snapshot revert"
  menu_add "快照" "删除快照" "vmtoolbox snapshot delete"
  menu_add "快照" "全部快照清单（--all）" "vmtoolbox snapshot list --all"

  menu_add "备份与恢复" "备份全部虚拟机" "vmtoolbox backup all"
  menu_add "备份与恢复" "备份单台虚拟机" "vmtoolbox backup vm"
  menu_add "备份与恢复" "备份清单列表" "vmtoolbox backup list"
  menu_add "备份与恢复" "备份详情（内容一览）" "vmtoolbox backup info"
  menu_add "备份与恢复" "校验备份完整性" "vmtoolbox backup verify"
  menu_add "备份与恢复" "清理过期备份" "vmtoolbox clean backups"
  menu_add "备份与恢复" "恢复虚拟机（先演练）" "vmtoolbox restore vm"

  menu_add "部署" "部署预检（资源/镜像）" "vmtoolbox deploy preflight"
  menu_add "部署" "查看离线镜像库" "vmtoolbox deploy images"
  menu_add "部署" "从镜像创建虚拟机" "vmtoolbox deploy create"
  menu_add "部署" "克隆现有虚拟机（可选快照）" "vmtoolbox deploy clone"
  menu_add "部署" "从备份重新部署（灾备）" "vmtoolbox deploy from-backup"

  menu_add "升级" "升级预检" "vmtoolbox upgrade precheck"
  menu_add "升级" "打印升级步骤" "vmtoolbox upgrade plan"
  menu_add "升级" "执行升级（离线包）" "vmtoolbox upgrade apply"
  menu_add "升级" "升级状态记录" "vmtoolbox upgrade status"

  menu_add "健康监控" "全部巡检" "vmtoolbox health all"
  menu_add "健康监控" "宿主机资源" "vmtoolbox health host"
  menu_add "健康监控" "虚拟机状态" "vmtoolbox health vms"
  menu_add "健康监控" "存储与备份" "vmtoolbox health storage"

  menu_add "日志与排障" "收集虚拟机日志" "vmtoolbox logs collect"
  menu_add "日志与排障" "收集宿主机日志" "vmtoolbox logs host"
  menu_add "日志与排障" "虚拟机排障取材" "vmtoolbox diag vm"
  menu_add "日志与排障" "宿主机排障取材" "vmtoolbox diag host"
  menu_add "日志与排障" "网络排障取材" "vmtoolbox diag network"

  menu_add "清理与空间" "清理过期备份" "vmtoolbox clean backups"
  menu_add "清理与空间" "清理旧快照" "vmtoolbox clean snapshots"
  menu_add "清理与空间" "清理旧日志" "vmtoolbox clean logs"
  menu_add "清理与空间" "清理无主磁盘" "vmtoolbox clean orphans"
  menu_add "清理与空间" "空间用量报告" "vmtoolbox space report"
  menu_add "清理与空间" "空间大户分析" "vmtoolbox space analyze"

  menu_add "现场与执行" "打包运维现场" "vmtoolbox collect bundle"
  menu_add "现场与执行" "查看现场包列表" "vmtoolbox collect list"
  menu_add "现场与执行" "在虚拟机内执行命令" "vmtoolbox exec"

  menu_add "网络与历史" "网络概况" "vmtoolbox network all"
  menu_add "网络与历史" "虚拟机网卡与 IP" "vmtoolbox network vm"
  menu_add "网络与历史" "DHCP 租约" "vmtoolbox network leases"
  menu_add "网络与历史" "操作历史" "vmtoolbox history"
  menu_add "工具箱" "工具链自检" "vmtoolbox doctor"
  menu_add "工具箱" "离线速查卡" "vmtoolbox cheat all"
  menu_add "工具箱" "版本信息" "vmtoolbox version"
}

menu_register_defaults

cli_cmd menu "交互式主菜单（无参数启动时的默认入口）" "menu"
