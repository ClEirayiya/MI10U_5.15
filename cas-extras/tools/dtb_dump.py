#!/usr/bin/env python3
"""Dump every node (path + props) in an FDT, optionally filtering by prop name."""
import struct
import sys

sys.path.insert(0, r"E:\cas-linux\tools")
from patch_dtb_prop import parse_header, walk


def main():
    dtb = sys.argv[1]
    want = sys.argv[2] if len(sys.argv) > 2 else None
    buf = bytearray(open(dtb, "rb").read())
    hdr = parse_header(buf)
    n = 0
    for path, nstart, props in walk(buf, hdr):
        n += 1
        names = [p[0] for p in props]
        if want and want not in names:
            continue
        print("NODE %s  (struct+0x%x, %d props)" % (path or "/", nstart, len(props)))
        for name, voff, vlen, _ in props:
            raw = bytes(buf[voff:voff + vlen])
            if want and name != want:
                continue
            if vlen and vlen % 4 == 0:
                cells = " ".join("0x%08x" % c for c in struct.unpack(">%dI" % (vlen // 4), raw))
                print("   %-30s len=%-4d cells=[%s]" % (name, vlen, cells))
            else:
                print("   %-30s len=%-4d raw=%s" % (name, vlen, raw.hex()))
    print("TOTAL NODES: %d" % n)


if __name__ == "__main__":
    main()