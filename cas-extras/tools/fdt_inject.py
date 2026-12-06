#!/usr/bin/env python3
"""
fdt_inject.py —— 在【不改变原厂 dtb 结构】的前提下，向 FDT 注入附加节点/属性

为什么需要它
------------
实机单变量实验（全部 200 ms 采样、S3~S6）结论：
  · ABL 接受原厂 dtb（单份 dtb_00 也行）、接受我们的裸 Image、接受我们的
    initramfs 与 cmdline；
  · 唯独「dtb 换成我们主线编的 cas-5.15.dtb」→ 3.7 s 内退回 fastboot。
    已排除：AVB 尾、FDT 段数量/形态、board-id=0x29、pmic-id 缺失、no-map。
所以第一阶段不让 ABL 读我们的 dtb，而是**取原厂 dtb 原样 + 注入几个节点**：
ABL 眼里它还是那个熟悉的 vendor dtb（/memory 由 ABL 填、/mem-offline、
/firmware/android/* 全在），内核眼里多了 simplefb 帧缓冲和 ramoops。

注入内容（由 --add-framebuffer / --add-ramoops / --set-bootargs 控制）：
  /chosen/framebuffer@9c000000            compatible = "simple-framebuffer"
      reg = <0 0x9c000000 0 0x2300000>  width/height/stride/format
      → simplefb.c:558-568 simplefb_init()（fs_initcall）遍历 /chosen 子节点
        建 platform device，fbcon 接管后内核日志直接画在 LK 留下的 splash 内存
  /reserved-memory/cont_splash_region@9c000000   就地补 no-map（不新建节点！）
      → 必须 no-map！arch/arm64/mm/ioremap.c:44-47
           "Don't allow RAM to be mapped."
           if (WARN_ON(pfn_is_map_memory(__phys_to_pfn(phys_addr)))) return NULL;
        @chosen 子节点不参与内存预留（drivers/of/fdt.c:__fdt_scan_reserved_mem()
        只在 depth==1 且节点名 "reserved-memory" 时进入），所以必须改
        /reserved-memory 里的节点。
      → 但**不能新建**一个同 reg 的 no-map 节点：drivers/of/fdt.c:482-490
           if (nomap) { if (memblock_overlaps_region(&memblock.memory, base, size)
                        && memblock_is_region_reserved(base, size))
                          return -EBUSY; }
        原厂 cont_splash_region 排在前面且无 no-map，已先把它 reserve 掉，
        后补的 no-map 同 reg 节点必被判 -EBUSY（实测 T1 屏幕无字的原因）。
        正解是给原厂那个节点**本身**加 no-map，它在扫描时尚未 reserved。
  /reserved-memory/ramoops@90a00000      compatible = "ramoops"
      → panic 后 pstore 留日志；走 vmap 路径（fs/pstore/ram_core.c
        persistent_ram_buffer_map 里 pfn_valid 成立时用 vmap），无需 no-map。

用法
----
  python fdt_inject.py --in stock_dtb_00.dtb -o out.dtb \
      [--add-framebuffer 0x9c000000,0x2300000,1080,2340,4320,x8r8g8b8] \
      [--add-ramoops 0x90a00000,0x200000] \
      [--set-bootargs "console=ttyMSM0,115200n8 console=tty0 ..."] \
      [--dump]
"""

import argparse
import struct
import sys

FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE = 0x1
FDT_END_NODE = 0x2
FDT_PROP = 0x3
FDT_NOP = 0x4
FDT_END = 0x9


# ---------------------------------------------------------------- 解析
class Node:
    __slots__ = ("name", "props", "children")

    def __init__(self, name):
        self.name = name
        self.props = []       # list[(name_bytes, value_bytes)]
        self.children = []    # list[Node]

    def find(self, path):
        """path 形如 '/chosen' 或 '/reserved-memory/foo@0'。只按节点名匹配。"""
        if path in ("", "/"):
            return self
        cur = self
        for part in [p for p in path.split("/") if p]:
            nxt = None
            for c in cur.children:
                if c.name.split("@")[0] == part.split("@")[0] and c.name == part:
                    nxt = c
                    break
            if nxt is None:
                for c in cur.children:
                    if c.name.split("@")[0] == part.split("@")[0]:
                        nxt = c
                        break
            if nxt is None:
                return None
            cur = nxt
        return cur

    def set_prop(self, name, value):
        nb = name.encode() if isinstance(name, str) else name
        for i, (n, _) in enumerate(self.props):
            if n == nb:
                self.props[i] = (nb, value)
                return False
        self.props.append((nb, value))
        return True

    def get_prop(self, name):
        nb = name.encode() if isinstance(name, str) else name
        for n, v in self.props:
            if n == nb:
                return v
        return None

    def add_child(self, child):
        for c in self.children:
            if c.name == child.name:
                c.props, c.children = child.props, child.children
                return False
        self.children.append(child)
        return True

    def walk(self, depth=0):
        yield self, depth
        for c in self.children:
            yield from c.walk(depth + 1)


def parse_fdt(blob):
    if len(blob) < 40:
        sys.exit("[FAIL] 太小，不是 FDT")
    magic, totalsize, off_struct, off_strings, off_rsvmap, version, \
        last_comp, boot_cpuid, size_strings, size_struct = struct.unpack(">10I", blob[:40])
    if magic != FDT_MAGIC:
        sys.exit(f"[FAIL] magic 0x{magic:08x} != 0x{FDT_MAGIC:08x}")
    if off_rsvmap and off_rsvmap < len(blob):
        rsv = []
        p = off_rsvmap
        while p + 16 <= len(blob):
            a, s = struct.unpack(">QQ", blob[p:p + 16])
            if a == 0 and s == 0:
                break
            rsv.append((a, s))
            p += 16
    else:
        rsv = []

    strings = blob[off_strings:off_strings + size_strings]

    def s_at(off):
        end = strings.find(b"\x00", off)
        return strings[off:end]

    p = off_struct
    root = None
    stack = []
    while p + 4 <= len(blob):
        tok, = struct.unpack(">I", blob[p:p + 4])
        p += 4
        if tok == FDT_BEGIN_NODE:
            end = blob.find(b"\x00", p)
            name = blob[p:end].decode("latin-1")
            p = (end + 1 + 3) & ~3
            nd = Node(name)
            if stack:
                stack[-1].children.append(nd)
            else:
                root = nd
            stack.append(nd)
        elif tok == FDT_END_NODE:
            if stack:
                stack.pop()
        elif tok == FDT_PROP:
            ln, nameoff = struct.unpack(">II", blob[p:p + 8])
            p += 8
            val = blob[p:p + ln]
            p = (p + ln + 3) & ~3
            if stack:
                stack[-1].props.append((s_at(nameoff), val))
        elif tok == FDT_NOP:
            pass
        elif tok == FDT_END:
            break
        else:
            sys.exit(f"[FAIL] struct 块未知 token 0x{tok:x} @0x{p - 4:x}")
    if root is None:
        sys.exit("[FAIL] 没解析到根节点")
    return root, rsv, version, last_comp, boot_cpuid


# ---------------------------------------------------------------- 序列化
def build_fdt(root, rsv, version=17, last_comp=16, boot_cpuid=0):
    strings = bytearray()
    strmap = {}

    def intern(s):
        if s in strmap:
            return strmap[s]
        off = len(strings)
        strmap[s] = off
        strings.extend(s + b"\x00")
        return off

    body = bytearray()

    def emit(node):
        body.extend(struct.pack(">I", FDT_BEGIN_NODE))
        nm = node.name.encode("latin-1") + b"\x00"
        body.extend(nm)
        while len(body) % 4:
            body.extend(b"\x00")
        for pname, pval in node.props:
            body.extend(struct.pack(">III", FDT_PROP, len(pval), intern(pname)))
            body.extend(pval)
            while len(body) % 4:
                body.extend(b"\x00")
        for c in node.children:
            emit(c)
        body.extend(struct.pack(">I", FDT_END_NODE))

    emit(root)
    body.extend(struct.pack(">I", FDT_END))

    rsvblob = bytearray()
    for a, s in rsv:
        rsvblob.extend(struct.pack(">QQ", a, s))
    rsvblob.extend(struct.pack(">QQ", 0, 0))

    off_rsvmap = 40
    off_struct = off_rsvmap + len(rsvblob)
    off_struct = (off_struct + 3) & ~3
    off_strings = off_struct + len(body)
    total = off_strings + len(strings)

    hdr = struct.pack(">10I", FDT_MAGIC, total, off_struct, off_strings,
                      off_rsvmap, version, last_comp, boot_cpuid,
                      len(strings), len(body))
    out = bytearray()
    out.extend(hdr)
    out.extend(rsvblob)
    while len(out) < off_struct:
        out.extend(b"\x00")
    out.extend(body)
    out.extend(strings)
    return bytes(out)


# ---------------------------------------------------------------- 命令
def cells(*vals):
    return struct.pack(">" + "I" * len(vals), *vals)


def add_framebuffer(root, spec):
    addr, size, w, h, stride, fmt = spec.split(",")
    addr, size, w, h, stride = (int(x, 0) for x in (addr, size, w, h, stride))
    chosen = root.find("/chosen")
    if chosen is None:
        chosen = Node("chosen")
        root.add_child(chosen)
    # /chosen 的子节点 reg 是 4 cell，需要声明地址/长度宽度
    chosen.set_prop("#address-cells", cells(2))
    chosen.set_prop("#size-cells", cells(2))
    chosen.set_prop("ranges", b"")
    fb = Node(f"framebuffer@{addr:x}")
    fb.set_prop("status", b"okay\x00")
    fb.set_prop("compatible", b"simple-framebuffer\x00")
    fb.set_prop("reg", cells(0, addr, 0, size))
    fb.set_prop("width", cells(w))
    fb.set_prop("height", cells(h))
    fb.set_prop("stride", cells(stride))
    fb.set_prop("format", fmt.encode() + b"\x00")
    added = chosen.add_child(fb)
    print(f"[ok] /chosen/framebuffer@{addr:x} {'added' if added else 'updated'} "
          f"reg=<0 0x{addr:x} 0 0x{size:x}> {w}x{h} stride={stride} fmt={fmt}")

    rm = root.find("/reserved-memory")
    if rm is None:
        print("[warn] 没有 /reserved-memory 节点，no-map 无法注入 —— simplefb 很可能 probe 失败")
        return
    # 关键：不能另建一个同 reg 的 no-map 节点。
    # drivers/of/fdt.c:482-490（early_init_dt_reserve_memory_arch）：
    #   if (nomap) {
    #       if (memblock_overlaps_region(&memblock.memory, base, size) &&
    #           memblock_is_region_reserved(base, size))
    #               return -EBUSY;
    #   }
    # /reserved-memory 的子节点按 DTS 顺序扫描；原厂 cont_splash_region@9c000000
    # 排在前面且无 no-map → 它先 memblock_reserve() 掉；我们再补一个同 reg 的
    # no-map 节点就会被这条规则判 -EBUSY，内核只打一行
    #   "Reserved memory: failed to reserve memory for node ..."
    # no-map 从未生效 → 该区仍在 direct map → arch/arm64/mm/ioremap.c:44-47
    # pfn_is_map_memory() 为真 → ioremap_wc() 返 NULL → simplefb probe 失败。
    # 正解：给**已有的** splash 预留节点直接加 no-map（它扫描时还没被 reserved）。
    hit = None
    for c in rm.children:
        v = c.get_prop("reg")
        if v and len(v) == 16:
            a_, s_ = struct.unpack(">QQ", v)
            if a_ == addr and s_ == size:
                hit = c
                break
    if hit is None:
        print(f"[warn] /reserved-memory 下没有 reg=<0 {addr:#x} 0 {size:#x}> 的节点，"
              f"退回新建 no-map 节点（可能 -EBUSY）")
        nm = Node(f"framebuffer-nomap@{addr:x}")
        nm.set_prop("reg", cells(0, addr, 0, size))
        nm.set_prop("no-map", b"")
        rm.add_child(nm)
        return
    had = hit.get_prop("no-map") is not None
    hit.set_prop("no-map", b"")
    print(f"[ok] /reserved-memory/{hit.name} 直接加 no-map"
          f"{'' if had else '（原来没有）'} —— 避开 fdt.c:488 的 -EBUSY 规则")


def add_ramoops(root, spec):
    addr, size = (int(x, 0) for x in spec.split(","))
    rm = root.find("/reserved-memory")
    if rm is None:
        print("[warn] 没有 /reserved-memory，跳过 ramoops")
        return
    nd = Node(f"ramoops@{addr:x}")
    nd.set_prop("compatible", b"ramoops\x00")
    nd.set_prop("reg", cells(0, addr, 0, size))
    nd.set_prop("record-size", cells(0x40000))
    nd.set_prop("console-size", cells(0x100000))
    nd.set_prop("pmsg-size", cells(0x40000))
    nd.set_prop("ftrace-size", cells(0x40000))
    added = rm.add_child(nd)
    print(f"[ok] /reserved-memory/ramoops@{addr:x} {'added' if added else 'updated'} "
          f"reg=<0 0x{addr:x} 0 0x{size:x}>")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--in", dest="inp", required=True)
    ap.add_argument("-o", "--out", required=True)
    ap.add_argument("--add-framebuffer", default=None,
                    help="addr,size,w,h,stride,format  例 0x9c000000,0x2300000,1080,2340,4320,x8r8g8b8")
    ap.add_argument("--add-ramoops", default=None,
                    help="addr,size  例 0x90a00000,0x200000")
    ap.add_argument("--set-bootargs", default=None)
    ap.add_argument("--dump", action="store_true", help="写完后回读打印关键路径")
    a = ap.parse_args()

    with open(a.inp, "rb") as f:
        blob = f.read()
    root, rsv, version, last_comp, boot_cpuid = parse_fdt(blob)
    print(f"[ok] 解析 {a.inp}: {len(blob):,} B  节点数={sum(1 for _ in root.walk())}  "
          f"version={version} last_comp={last_comp} rsv={len(rsv)}")

    if a.add_framebuffer:
        add_framebuffer(root, a.add_framebuffer)
    if a.add_ramoops:
        add_ramoops(root, a.add_ramoops)
    if a.set_bootargs:
        chosen = root.find("/chosen")
        if chosen is None:
            chosen = Node("chosen")
            root.add_child(chosen)
        old = chosen.get_prop("bootargs")
        chosen.set_prop("bootargs", a.set_bootargs.encode() + b"\x00")
        print(f"[ok] /chosen/bootargs 替换")
        print(f"     old: {old.decode(errors='replace') if old else '(none)'}")
        print(f"     new: {a.set_bootargs}")

    out = build_fdt(root, rsv, version, last_comp, boot_cpuid)
    with open(a.out, "wb") as f:
        f.write(out)
    print(f"[OK] {a.out}  {len(out):,} B  (原 {len(blob):,} B, +{len(out)-len(blob):,})")

    # 自验：重新解析一遍
    root2, _, _, _, _ = parse_fdt(out)
    print(f"[check] 回读节点数={sum(1 for _ in root2.walk())}")
    if a.dump:
        paths = ["/", "/chosen", "/memory", "/reserved-memory"]
        if a.add_framebuffer:
            addr_hex = a.add_framebuffer.split(",")[0]
            paths.append("/reserved-memory/cont_splash_region@" + addr_hex[2:])
        for path in paths:
            nd = root2.find(path)
            if nd is None:
                print(f"  {path}: (不存在)")
                continue
            print(f"  {path}  ({len(nd.props)} props, {len(nd.children)} children)")
            for n, v in nd.props:
                print(f"     {n.decode(errors='replace'):24s} len={len(v):<4} {v.hex()}")


if __name__ == "__main__":
    main()