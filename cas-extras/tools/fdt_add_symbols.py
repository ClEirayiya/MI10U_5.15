#!/usr/bin/env python3
"""fdt_add_symbols.py —— 给 base dtb 补 __symbols__ + 无害桩节点

问题：Qualcomm ABL 在启动时会把 dtbo 里 board-id 匹配的那份 overlay 叠到
boot.img 里的 base dtb 上。原厂 entry26（xiaomi cas，507,130 B、1468 frag、
127 个 target=<phandle>）需要 base 的 __symbols__ 提供 143 个标签才能解析；
我们的主线 cas-5.15 dtb 只提供 378 个符号、同名命中 9 个 —— 缺 134 个，
叠加必然失败 → ABL 3.7 s 退回 fastboot（实测 V3：首次 GONE=1933 ms、GONE=3）。

解法：在 base dtb 里加一个 /cas-stub 节点，给它 143 个带 phandle 的子节点，
再把 __symbols__ 里这 143 个标签全部指向这些桩。这样：
  · ABL 的 overlay 叠加 100% 成功（每个 target 都能解析到 phandle）；
  · overlay 写进来的所有属性/子节点都落在桩上 → 对主线驱动完全惰性；
  · 内核看到的是纯净的 cas-5.15 节点树 + 一个没有 compatible 的垃圾节点。

用法：
  python fdt_add_symbols.py --in cas-5.15-sym.dtb --out cas-5.15-stub.dtb \
      [--dtbo stock_dtbo.img --entry 26] [--dump]
"""
import argparse, struct, sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fdt_inject import parse_fdt, build_fdt, Node, cells

def entry_labels(dtbo_path, idx):
    blob = open(dtbo_path, "rb").read()
    w = struct.unpack(">8I", blob[:32])
    hsz, esz = w[2], w[3]
    e = struct.unpack(">8I", blob[hsz + idx*esz: hsz + (idx+1)*esz])
    size, off = e[0], e[1]
    ov = blob[off:off+size]
    magic, _, off_struct, off_strings, _, _, _, _, size_strings, _ = struct.unpack(">10I", ov[:40])
    if magic != 0xD00DFEED:
        sys.exit("[FAIL] entry %d 不是 FDT (magic=0x%08x)" % (idx, magic))
    strings = ov[off_strings:off_strings+size_strings]
    p = off_struct
    stack = []
    labels = {}
    while p + 4 <= len(ov):
        tok, = struct.unpack(">I", ov[p:p+4]); p += 4
        if tok == 1:
            end = ov.find(b"\x00", p); nm = ov[p:end].decode("latin-1"); p = (end+1+3) & ~3
            stack.append(nm)
        elif tok == 2:
            if stack: stack.pop()
        elif tok == 3:
            ln, noff = struct.unpack(">II", ov[p:p+8]); p += 8
            val = ov[p:p+ln]; p = (p+ln+3) & ~3
            if len(stack) == 2 and stack[1] == "__fixups__":
                ne = strings.find(b"\x00", noff)
                labels[strings[noff:ne].decode()] = len([s for s in val.split(b"\x00") if s])
        elif tok == 4:
            pass
        elif tok == 9:
            break
    return labels

def sanitize(lbl):
    out = []
    for ch in lbl:
        out.append(ch if (ch.isalnum() or ch in "_-.") else "_")
    return "stub_" + "".join(out)

def max_phandle(root):
    mx = 0
    for nd, _d in root.walk():
        v = nd.get_prop("phandle")
        if v and len(v) == 4:
            mx = max(mx, struct.unpack(">I", v)[0])
    return mx

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--in", dest="inp", required=True)
    ap.add_argument("--out", dest="out", required=True)
    ap.add_argument("--dtbo", default=r"E:\cas-linux\work\stock\dtbo.img")
    ap.add_argument("--entry", type=int, default=26)
    ap.add_argument("--stub-name", default="cas-stub")
    ap.add_argument("--dump", action="store_true")
    a = ap.parse_args()

    labels = entry_labels(a.dtbo, a.entry)
    blob = open(a.inp, "rb").read()
    root, rsv, ver, lc, cpuid = parse_fdt(blob)
    print("[in ] %s  %d B" % (a.inp, len(blob)))
    print("[ovl] entry%d 需要 %d 个标签 / %d 处引用"
          % (a.entry, len(labels), sum(labels.values())))

    nxt = max_phandle(root) + 1
    stub = Node(a.stub_name)
    stub.set_prop("compatible", b"cas,overlay-sink")
    stub.set_prop("#address-cells", cells(2))
    stub.set_prop("#size-cells", cells(2))
    stub.set_prop("ranges", b"")
    mapping = {}
    for lbl in sorted(labels):
        nd = Node(sanitize(lbl))
        nd.set_prop("phandle", cells(nxt))
        nd.set_prop("#address-cells", cells(2))
        nd.set_prop("#size-cells", cells(2))
        nd.set_prop("#gpio-cells", cells(2))
        nd.set_prop("#interrupt-cells", cells(4))
        nd.set_prop("#clock-cells", cells(1))
        nd.set_prop("#phy-cells", cells(1))
        nd.set_prop("interrupt-controller", b"")
        stub.add_child(nd)
        mapping[lbl] = "/%s/%s" % (a.stub_name, sanitize(lbl))
        nxt += 1

    # 已存在同名 /cas-stub 就整体替换
    root.add_child(stub)

    syms = root.find("/__symbols__")
    if syms is None:
        syms = Node("__symbols__")
        root.add_child(syms)
    old = len(syms.props)
    for lbl, path in mapping.items():
        syms.set_prop(lbl, path.encode() + b"\x00")
    print("[sym] __symbols__ %d -> %d props（新增/覆盖 %d 个标签）"
          % (old, len(syms.props), len(mapping)))

    nb = build_fdt(root, rsv, version=ver, last_comp=lc, boot_cpuid=cpuid)
    open(a.out, "wb").write(nb)
    print("[out ] %s  %d B (+%d)" % (a.out, len(nb), len(nb)-len(blob)))

    # 回读校验
    r2, _, _, _, _ = parse_fdt(nb)
    s2 = r2.find("/__symbols__")
    have = {n.decode(): v.rstrip(b"\x00").decode() for n, v in s2.props}
    miss = [l for l in labels if l not in have]
    bad = [l for l in labels if "/%s/" % a.stub_name not in have.get(l, "")]
    print("[chk] 覆盖 %d/%d ; 未覆盖 %r ; 未指向桩 %r"
          % (len(labels)-len(miss), len(labels), miss[:5], bad[:5]))
    st2 = r2.find("/" + a.stub_name)
    print("[chk] 桩节点子数 = %d" % (len(st2.children) if st2 else -1))
    if a.dump:
        for l in sorted(labels)[:15]:
            print("      %-28s -> %s" % (l, have.get(l)))

main()