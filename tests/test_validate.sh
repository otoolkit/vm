#!/usr/bin/env bash
# 输入校验：非法名称/版本/数值必须在碰后端之前（或假后端下）以 rc=2 拒绝。
set -u
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test_helper.sh"

ENTRY="$TEST_ROOT/bin/vmtoolbox"

# ---- 假 virsh：只为让 vm_backend 探测到 libvirt，校验本身不碰它 ----
STUB="$TEST_TMP_ROOT/vstub"
mkdir -p "$STUB"
cat >"$STUB/virsh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  list) printf 'vm-a\n' ;;
  dominfo) [ "${2:-}" = "vm-a" ] && exit 0 || exit 1 ;;  # 只有 vm-a 存在
  *) exit 0 ;;
esac
EOF
chmod +x "$STUB/virsh"
export PATH="$STUB:$PATH"

# CASE: 虚拟机名含空格 / 路径穿越片段 → rc=2
out=$("$ENTRY" deploy create --name "bad name" --image base.qcow2 2>&1)
rc=$?
assert_eq "2" "$rc" "deploy create rejects name with space (got rc=$rc)"
assert_contains "$out" "只能用字母/数字" "name error message is specific"

out=$("$ENTRY" deploy create --name ok-name --image "../../etc/passwd" 2>&1)
rc=$?
assert_eq "2" "$rc" "deploy create rejects image with .. (got rc=$rc)"
assert_contains "$out" "不允许 .." "image traversal error message"

# CASE: 非数值规格 → rc=2
out=$("$ENTRY" deploy create --name ok-name --image base.qcow2 --cpu two 2>&1)
rc=$?
assert_eq "2" "$rc" "deploy create rejects non-numeric cpu (got rc=$rc)"
assert_contains "$out" "必须是整数" "cpu error message"

# CASE: 数值越界 → rc=2
out=$("$ENTRY" deploy create --name ok-name --image base.qcow2 --cpu 999 2>&1)
rc=$?
assert_eq "2" "$rc" "deploy create rejects out-of-range cpu (got rc=$rc)"
assert_contains "$out" "超出范围" "range error message"

# CASE: 版本号不合法 → rc=2（plan 无后端依赖）
out=$("$ENTRY" upgrade plan --to "not a version" 2>&1)
rc=$?
assert_eq "2" "$rc" "upgrade plan rejects bad version (got rc=$rc)"
assert_contains "$out" "版本号不合法" "version error message"

# CASE: 合法版本号放行（后续因缺离线包/虚机报前置错，但不是用法错）
out=$("$ENTRY" upgrade apply -n vm-a --to v2.0.1 2>&1)
rc=$?
assert_ne "2" "$rc" "valid version is not a usage error (got rc=$rc)"

# CASE: 快照名含空格 → rc=2
out=$("$ENTRY" snapshot create -n vm-a -s "bad snap" 2>&1)
rc=$?
assert_eq "2" "$rc" "snapshot rejects name with space (got rc=$rc)"

# CASE: --timeout 非数值 → rc=2
out=$("$ENTRY" exec -n vm-a --timeout abc -- true 2>&1)
rc=$?
assert_eq "2" "$rc" "exec rejects non-numeric timeout (got rc=$rc)"
assert_contains "$out" "--timeout" "timeout error names the flag"
