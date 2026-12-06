#!/usr/bin/env python3
"""Build a Qualcomm-style multi-FDT dtb segment (like stock boot.img's dtb area).

原厂 cas boot.img 的 dtb 段 = 3 个 FDT（kona v2.1 / v2 / v1，msm-id 分别
<0x164 0x20001> / <0x164 0x20000> / <0x164 0x10000>）+ 1 个 173 字节 rtic stub，
三段 base 的 qcom,board-id 都是 <0x00 0x00>。ABL 按 SoC 版本精确挑一个；只提供
一份且版本不匹配时会被拒（退回 fastboot）。

本工具把任意 dtb 复制成 N 份、只改 qcom,msm-id（长度不变，8 字节 2 cell），
再可选追加 rtic stub，拼成段。可选同时改 qcom,board-id（长度不变）。

用法：
  python tools/mk_dtb_segment.py --in cas-5.15.dtb -o cas-seg.dtb \
      --msm-ids 0x164:0x20001 0x164:0x20000 0x164:0x10000 \
      --board-id 0x00:0x00 --append-stub dts/base/boot_03_off00189fa3.dts
"""
import argparse
import os
import struct
import sys

# 相对本文件定位，保证 Windows 与 WSL 都能跑（不要写死 E:\cas-linux\tools）
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from patch_dtb_prop import parse_header, walk

FDT_MAGIC = 0xD00DFEED


def find_prop(buf, path, prop):
    hdr = parse_header(buf)
    for p, _nstart, props in walk(buf, hdr):
        if p == path:
            for name, voff, vlen, _ in props:
                if name == prop:
                    return voff, vlen
    return None


def patch_cells(buf, path, prop, cells, required=True):
    hit = find_prop(buf, path, prop)
    if hit is None:
        if required:
            sys.exit("节点 %s 缺少属性 %s（不能靠长度不变的补丁新增，请改 dts 重编译）" % (path, prop))
        return False
    voff, vlen = hit
    new = b"".join(struct.pack(">I", c & 0xFFFFFFFF) for c in cells)
    if len(new) != vlen:
        sys.exit("%s/%s 长度 %d != %d，拒绝改写" % (path, prop, len(new), vlen))
    buf[voff:voff + vlen] = new
    return True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--in", dest="src", required=True)
    ap.add_argument("-o", "--out", required=True)
    ap.add_argument("--msm-ids", nargs="+", required=True,
                    help="形如 0x164:0x20001，按顺序生成同样多的 FDT 副本")
    ap.add_argument("--board-id", help="形如 0x00:0x00；给了就统一改写")
    ap.add_argument("--append-stub", help="rtic stub 的 dts/dtb 路径（.dts 用 dtc 现编）")
    ap.add_argument("--dtc", default=None,
                    help="dtc 路径；默认依次找 PATH 上的 dtc、C:\\msys64\\usr\\bin\\dtc.exe")
    a = ap.parse_args()

    # dtc 路径解析：显式给了就用；否则 PATH 上的 dtc；再退到 msys64 的 Windows 版。
    dtc = a.dtc
    if not dtc:
        import shutil
        dtc = shutil.which("dtc") or r"C:\msys64\usr\bin\dtc.exe"

    base = bytearray(open(a.src, "rb").read())
    if struct.unpack(">I", base[:4])[0] != FDT_MAGIC:
        sys.exit("%s 不是 FDT" % a.src)

    board = None
    if a.board_id:
        w0, w1 = a.board_id.split(":")
        board = (int(w0, 0), int(w1, 0))

    parts = []
    for spec in a.msm_ids:
        w0, w1 = spec.split(":")
        msm = (int(w0, 0), int(w1, 0))
        buf = bytearray(base)
        patch_cells(buf, "/", "qcom,msm-id", msm)
        if board:
            ok = patch_cells(buf, "/", "qcom,board-id", board, required=False)
            if not ok:
                print("[warn] 根节点无 qcom,board-id，未改写")
        # 自验
        voff, vlen = find_prop(buf, "/", "qcom,msm-id")
        got = struct.unpack(">2I", bytes(buf[voff:voff + vlen]))
        assert got == msm, "msm-id 回读不一致"
        parts.append(bytes(buf))
        print("variant msm-id=<0x%x 0x%x> board-id=%s size=%d" %
              (msm[0], msm[1], ("<0x%x 0x%x>" % board) if board else "(keep)", len(buf)))

    if a.append_stub:
        if a.append_stub.lower().endswith(".dts"):
            import os
            import subprocess
            import tempfile
            tmp = os.path.join(tempfile.gettempdir(), "rtic-stub.dtb")
            r = subprocess.run([dtc, "-I", "dts", "-O", "dtb", "-o", tmp, a.append_stub],
                               capture_output=True, text=True)
            if r.returncode != 0:
                sys.exit("dtc 编 stub 失败：%s%s" % (r.stdout, r.stderr))
            stub = open(tmp, "rb").read()
        else:
            stub = open(a.append_stub, "rb").read()
        if struct.unpack(">I", stub[:4])[0] != FDT_MAGIC:
            sys.exit("stub 不是 FDT")
        parts.append(stub)
        print("stub size=%d" % len(stub))

    seg = b"".join(parts)
    open(a.out, "wb").write(seg)
    print("写出 %s：%d 个 FDT，共 %d B" % (a.out, len(parts), len(seg)))

    # 回读：逐个校验 msm-id 与总长
    off = 0
    i = 0
    while off < len(seg):
        hdr = parse_header(bytearray(seg[off:]))
        tot = hdr["totalsize"]
        sub = bytearray(seg[off:off + tot])
        try:
            voff, vlen = find_prop(sub, "/", "qcom,msm-id")
            cells = struct.unpack(">2I", bytes(sub[voff:voff + vlen]))
            print("  [%d] off=0x%08x size=%d msm-id=<0x%x 0x%x>" % (i, off, tot, cells[0], cells[1]))
        except (SystemExit, TypeError):
            print("  [%d] off=0x%08x size=%d (无 msm-id，stub)" % (i, off, tot))
        off += tot
        i += 1
    if off != len(seg):
        sys.exit("拼接长度不一致：%d != %d" % (off, len(seg)))


if __name__ == "__main__":
    main()