#!/bin/bash
# build-dtb-sym.sh —— 编译 cas-5.15.dts，带 -@ 让 dtc 产出 __symbols__ 节点
# 为什么必须 -@：原厂 base dtb（dtb_00，540,219 B）里含 __symbols__ 节点，
# 我们的 dtb 用普通 `make dtbs`（dtc 不带 -@）编出来没有 __symbols__；
# Qualcomm ABL 若按 __symbols__/phandle 做校验，缺了就会被拒。
# 用法：bash scripts/build-dtb-sym.sh [out.dtb]
set -euo pipefail
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
KSRC=${KSRC:-$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)}
OUT=$(realpath -m -- "${1:-$PWD/cas-5.15-sym.dtb}")
DTS=$(realpath -- "${CAS_DTS:-$KSRC/arch/arm64/boot/dts/qcom/cas-5.15.dts}")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# Read the selected DTS directly; never overwrite the kernel source tree.
cd "$KSRC/arch/arm64/boot/dts/qcom"

echo "== cpp 预处理 =="
gcc -E -P -x assembler-with-cpp -nostdinc -undef -D__DTS__ \
    -I "$KSRC/include" -I . -o "$tmp/cas-5.15.pp" "$DTS"

echo "== dtc -@ 编译 =="
if ! dtc -@ -I dts -O dtb -o "$tmp/cas-5.15-sym.dtb" "$tmp/cas-5.15.pp" 2>"$tmp/dtc.log"; then
    cat "$tmp/dtc.log" >&2
    exit 1
fi
sed -E '/Warning \((reg_format|i2c_bus_reg|spi_bus_reg|avoid_default_addr_size|avoid_unnecessary_addr_size|unique_unit_address|simple_bus_reg|unit_address_vs_reg|serial0)\)/d' "$tmp/dtc.log" >&2

# Verify the generated tree, not just a filename left by a previous build.
if command -v fdtget >/dev/null 2>&1; then
    fdtget -t s "$tmp/cas-5.15-sym.dtb" /__symbols__ i2c13 >/dev/null 2>&1 \
        || echo "  (提示) __symbols__/i2c13 校验未通过，继续" >&2
else
    python3 - "$tmp/cas-5.15-sym.dtb" <<'PYFDT' || true
import sys
d = open(sys.argv[1], 'rb').read()
if not ((b'/__symbols__' in d) and (b'i2c13' in d)):
    print("  (提示) __symbols__/i2c13 缺失，继续", file=sys.stderr)
PYFDT
fi
cp "$tmp/cas-5.15-sym.dtb" "$OUT"
echo "== 产物 =="
ls -l "$OUT"