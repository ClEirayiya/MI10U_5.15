#!/usr/bin/env python3
"""FDT in-place property patcher (same-length only).

用途：不改 dts、不重编译，直接改已编好的 .dtb 里的某个属性值（长度必须一致）。

用法：
  python tools/patch_dtb_prop.py in.dtb -o out.dtb --path / --prop qcom,board-id --cells 0x00 0x00
  python tools/patch_dtb_prop.py in.dtb --check --path / --prop qcom,board-id
  python tools/patch_dtb_prop.py in.dtb --list --path /

只支持 32 位 cell 属性（reg / *-id / phandle 数组等）；字符串属性可用 --string。
长度不一致直接报错退出，绝不越界改写相邻数据。
"""
import argparse
import struct
import sys

FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE = 1
FDT_END_NODE = 2
FDT_PROP = 3
FDT_NOP = 4
FDT_END = 9


def parse_header(buf):
    if len(buf) < 40:
        sys.exit("dtb 太小 (<40 B)，不是 FDT")
    (magic, totalsize, off_struct, off_strings, off_rsvmap, version,
     last_comp, boot_cpuid, size_strings, size_struct) = struct.unpack(">10I", buf[:40])
    if magic != FDT_MAGIC:
        sys.exit("magic 不是 0xd00dfeed（实际 0x%08x）" % magic)
    if totalsize > len(buf):
        sys.exit("header totalsize=%d 大于文件 %d" % (totalsize, len(buf)))
    return dict(magic=magic, totalsize=totalsize, off_struct=off_struct,
                off_strings=off_strings, off_rsvmap=off_rsvmap, version=version,
                last_comp=last_comp, boot_cpuid=boot_cpuid,
                size_strings=size_strings, size_struct=size_struct)


def get_string(buf, off_strings, nameoff):
    start = off_strings + nameoff
    end = buf.index(b"\x00", start)
    return buf[start:end].decode("utf-8", "replace")


def walk(buf, hdr):
    """Yield (path, node_start_in_struct, [(name, val_off, val_len, nameoff)]) for every node."""
    off = hdr["off_struct"]
    names = []          # names[level] = 该层节点名
    props_stack = []    # 每层的属性列表（关键：出栈后属性必须回到父层，不能残留子层）
    node_start = off
    end = hdr["off_struct"] + hdr["size_struct"]
    while off < end:
        tag = struct.unpack(">I", buf[off:off + 4])[0]
        if tag == FDT_BEGIN_NODE:
            name_end = buf.index(b"\x00", off + 4)
            name = buf[off + 4:name_end].decode("utf-8", "replace")
            del names[len(names):]          # 兄弟节点覆盖，而不是追加
            names.append(name)
            props_stack.append([])
            node_start = off
            off = (name_end + 4) & ~3
        elif tag == FDT_END_NODE:
            path = "/" + "/".join(n for n in names[1:] if n)
            yield path, node_start, props_stack[-1] if props_stack else []
            if props_stack:
                props_stack.pop()
            if len(names) > 1:
                names.pop()
            off += 4
        elif tag == FDT_PROP:
            vlen, nameoff = struct.unpack(">II", buf[off + 4:off + 12])
            val_off = off + 12
            if props_stack:
                props_stack[-1].append(
                    (get_string(buf, hdr["off_strings"], nameoff), val_off, vlen, nameoff))
            off = (val_off + vlen + 3) & ~3
        elif tag == FDT_NOP:
            off += 4
        elif tag == FDT_END:
            break
        else:
            sys.exit("struct block 里遇到未知 tag %d @0x%x" % (tag, off))


def render_prop_value(cells, string, raw):
    if raw is not None:
        return bytes.fromhex(raw.replace(" ", ""))
    if string is not None:
        return string.encode("utf-8") + b"\x00"
    return b"".join(struct.pack(">I", c & 0xFFFFFFFF) for c in (cells or []))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dtb")
    ap.add_argument("-o", "--out")
    ap.add_argument("--path", default="/", help="节点路径，例如 / 或 /reserved-memory")
    ap.add_argument("--prop")
    ap.add_argument("--cells", nargs="*", type=lambda s: int(s, 0))
    ap.add_argument("--string")
    ap.add_argument("--raw", help="十六进制字节串，例如 '00112233'")
    ap.add_argument("--list", action="store_true", help="列出该节点全部属性")
    ap.add_argument("--check", action="store_true", help="只读取并打印，不写")
    a = ap.parse_args()

    buf = bytearray(open(a.dtb, "rb").read())
    hdr = parse_header(buf)

    target = None
    for path, nstart, props in walk(buf, hdr):
        if path == a.path:
            target = (path, nstart, props)

    if target is None:
        sys.exit("找不到节点 %r；用 --list 配 --path 逐层确认路径" % a.path)

    path, nstart, props = target
    if a.list:
        print("节点 %s @struct+0x%x，%d 个属性：" % (path, nstart, len(props)))
        for name, voff, vlen, _ in props:
            raw = bytes(buf[voff:voff + vlen])
            if vlen and vlen % 4 == 0:
                cells = " ".join("0x%08x" % c for c in struct.unpack(">%dI" % (vlen // 4), raw))
                print("  %-28s len=%-4d cells=[%s]" % (name, vlen, cells))
            else:
                print("  %-28s len=%-4d raw=%s" % (name, vlen, raw.hex()))
        return

    if a.prop is None:
        sys.exit("需要 --prop（或用 --list 查看属性名）")

    hit = [p for p in props if p[0] == a.prop]
    if not hit:
        sys.exit("节点 %s 里没有属性 %r" % (path, a.prop))
    name, voff, vlen, nameoff = hit[0]
    old = bytes(buf[voff:voff + vlen])
    new = render_prop_value(a.cells, a.string, a.raw)

    old_cells = " ".join("0x%08x" % c for c in struct.unpack(">%dI" % (vlen // 4), old)) if vlen and vlen % 4 == 0 else old.hex()
    new_cells = " ".join("0x%08x" % c for c in struct.unpack(">%dI" % (len(new) // 4), new)) if len(new) and len(new) % 4 == 0 else new.hex()
    print("%s/%s: len %d -> %d" % (path.rstrip("/") or "/", a.prop, vlen, len(new)))
    print("  old = [%s]" % old_cells)
    print("  new = [%s]" % new_cells)

    if a.check:
        print("(--check：未写入)")
        return

    if len(new) != vlen:
        sys.exit("长度不一致（%d != %d），拒绝原地改写；请改 dts 重编译" % (len(new), vlen))

    buf[voff:voff + vlen] = new
    out = a.out or a.dtb
    open(out, "wb").write(buf)
    print("已写入 %s (%d B)" % (out, len(buf)))

    # 回读自验
    buf2 = bytearray(open(out, "rb").read())
    hdr2 = parse_header(buf2)
    for path2, _, props2 in walk(buf2, hdr2):
        if path2 == a.path:
            for nm, vo, vl, _ in props2:
                if nm == a.prop:
                    back = bytes(buf2[vo:vo + vl])
                    ok = "OK" if back == new else "MISMATCH"
                    print("回读 %s = %s  [%s]" % (nm, back.hex(), ok))
                    if back != new:
                        sys.exit(1)
                    return


if __name__ == "__main__":
    main()