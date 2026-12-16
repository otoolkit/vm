#!/usr/bin/env bash
# 回归 issue#5：
#   1) 文档里写死的子命令数必须与 --help 实际一致（README 命令表、llms.txt 速览表）；
#   2) doctor 对空配置 / 解析不了的配置不能报 [ OK ]（存在 ≠ 有效）。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"
cd "$TEST_ROOT" || exit 1

# ---- 数一数三处的子命令数 ----
help_count=$("$ENTRY" --help | awk '/^Commands:/{f=1;next} /^Options:/{f=0} f && /^  [a-z]/{print $1}' | wc -l | tr -d ' ')
readme_count=$(awk '/^## 命令一览/{f=1;next} /^## /{f=0} f && /^\| `/{c++} END{print c+0}' README.md)
llms_header=$(sed -n 's/^## 命令速览（\([0-9][0-9]*\) 个）$/\1/p' docs/llms.txt)
llms_rows=$(awk '/^## 命令速览/{f=1;next} /^## /{f=0} f && /^\| `/{c++} END{print c+0}' docs/llms.txt)

# CASE: README 命令表行数 == --help 实际命令数
assert_eq "$help_count" "$readme_count" "README command table row count must match --help"

# CASE: llms.txt 速览标题里的数字 == --help 实际命令数
assert_eq "$help_count" "$llms_header" "docs/llms.txt heading count must match --help"

# CASE: llms.txt 速览表行数 == --help 实际命令数
assert_eq "$help_count" "$llms_rows" "docs/llms.txt table row count must match --help"

# CASE: README 的 vm 行要标注 --apply（vm stop 演练是文档承诺，issue#1）
vm_row=$(awk -F'|' '/^\| `vm` /{print; exit}' README.md)
assert_contains "$vm_row" "--apply" "README vm row must mention --apply"

# ---- doctor 的配置校验 ----

# CASE: 空配置文件 → 不能报 [ OK ]，要说清是空的
EMPTY="$TEST_TMP_ROOT/empty.conf"
: >"$EMPTY"
out=$(VTB_HOME="$EMPTY" "$ENTRY" doctor 2>&1)
assert_not_contains "$out" "[ OK ] 配置文件" "empty config must not be reported OK"
assert_contains "$out" "配置文件为空" "empty config must say it is empty"

# CASE: 乱码/非法行配置 → 不能报 [ OK ]，要指出有几行解析不了
BAD="$TEST_TMP_ROOT/bad.conf"
printf 'not a key value\n===garbage===\n\x00\x01binary\n' >"$BAD"
out=$(VTB_HOME="$BAD" "$ENTRY" doctor 2>&1)
assert_not_contains "$out" "[ OK ] 配置文件" "unparseable config must not be reported OK"
assert_contains "$out" "无法解析" "unparseable config must report bad lines"

# CASE: 正常配置仍报 [ OK ]（回归保护）
GOOD="$TEST_TMP_ROOT/good.conf"
cp config.example "$GOOD"
out=$(VTB_HOME="$GOOD" "$ENTRY" doctor 2>&1)
assert_contains "$out" "[ OK ] 配置文件" "a valid config must still be reported OK"

# ---- VTB_HOME 不可用时要告警（不能静默回落默认配置）----

# CASE: VTB_HOME 指向不存在的文件 → 告警
out=$(VTB_HOME="$TEST_TMP_ROOT/no-such.conf" "$ENTRY" backup list 2>&1)
assert_contains "$out" "VTB_HOME" "missing VTB_HOME must warn"
assert_contains "$out" "不可读" "missing VTB_HOME warning explains unreadable"

# CASE: VTB_HOME 指向目录 → 告警
mkdir -p "$TEST_TMP_ROOT/vtbh-dir"
out=$(VTB_HOME="$TEST_TMP_ROOT/vtbh-dir" "$ENTRY" backup list 2>&1)
assert_contains "$out" "不可读" "directory VTB_HOME must warn"

# CASE: 合法 VTB_HOME 不告警
out=$(VTB_HOME="$GOOD" "$ENTRY" backup list 2>&1)
assert_not_contains "$out" "VTB_HOME 指向的配置文件不可读" "valid VTB_HOME must not warn"
