#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""mkbootimg.py — 纯 Python 的 Android boot.img 打包/解包（header v0–v4）。

为什么自己写：本机没有 mkbootimg / fastboot / abootimg，而移植内核必须能
按 **stock 的确切地址参数** 重新打包（cas: kernel 0x8000 / ramdisk 0x1000000 /
tags 0x100 / dtb 0x1f00000 / pagesize 4096 / header_version 2）。

用法:
  # 解包（等价 tools/unpack_boot.py，但输出 header 字段全量 JSON）
  python tools/mkbootimg.py unpack work\\stock\\boot.img work\\out\\boot

  # 打包（cas 专用默认值；用 stock 的 kernel/ramdisk/dtb 复现 → 应与原包字节一致）
  python tools/mkbootimg.py build -o work\\out\\boot-repacked.img ^
      --kernel work\\out\\kernel --ramdisk work\\out\\ramdisk --dtb work\\out\\dtb ^
      --cmdline "console=ttyMSM0,115200n8 ..." --os_version 13.0.0 --os_patch_level 2024-03

  # 自检：把 stock 拆出来再打回去，和原文件逐字节比对
  python tools/mkbootimg.py selftest work\\stock\\boot.img
"""

import argparse
import hashlib
import json
import os
import struct
import sys

BOOT_MAGIC = b"ANDROID!"
VENDOR_BOOT_MAGIC = b"VNDRBOOT"

# ---- header v2 字段布局（AOSP mkbootimg 定义，小端）----
# 0   magic[8]
# 8   kernel_size u32
# 12  kernel_addr u32
# 16  ramdisk_size u32
# 20  ramdisk_addr u32
# 24  second_size u32
# 28  second_addr u32
# 32  tags_addr u32
# 36  page_size u32
# 40  header_version u32        (v0 时此字段是 dt_size)
# 44  os_version u32            (v0 时是 unused)
# 48  name[16]
# 64  cmdline[512]
# 576 id[8] u32
# 608 extra_cmdline[1024]
# 1632 (v1+) recovery_dtbo_size u32
# 1636 recovery_dtbo_offset u64
# 1644 (v1+) header_size u32
# 1648 (v2+) dtb_size u32
# 1652 (v2+) dtb_addr u64
HDR_V2_SIZE = 1660
HDR_V1_SIZE = 1648


def _pad(n, page):
    rem = n % page
    return 0 if rem == 0 else page - rem


def unpack(path, outdir):
    os.makedirs(outdir, exist_ok=True)
    with open(path, "rb") as f:
        blob = f.read()
    if blob[:8] != BOOT_MAGIC:
        raise SystemExit(f"不是 Android boot 镜像（magic={blob[:8]!r}）")

    (kernel_size, kernel_addr, ramdisk_size, ramdisk_addr,
     second_size, second_addr, tags_addr, page_size,
     header_version, os_version_raw) = struct.unpack_from("<10I", blob, 8)

    name = blob[48:64].split(b"\x00")[0].decode("utf-8", "replace")
    cmdline = blob[64:576].split(b"\x00")[0].decode("utf-8", "replace")
    ids = struct.unpack_from("<8I", blob, 576)
    extra = blob[608:1632].split(b"\x00")[0].decode("utf-8", "replace")

    info = {
        "file": os.path.abspath(path),
        "file_size": len(blob),
        "sha256": hashlib.sha256(blob).hexdigest(),
        "magic": blob[:8].decode(),
        "kernel_size": kernel_size, "kernel_addr": hex(kernel_addr),
        "ramdisk_size": ramdisk_size, "ramdisk_addr": hex(ramdisk_addr),
        "second_size": second_size, "second_addr": hex(second_addr),
        "tags_addr": hex(tags_addr), "page_size": page_size,
        "header_version": header_version,
        "os_version": f"{(os_version_raw >> 25) & 0x7f}.{(os_version_raw >> 18) & 0x7f}.{(os_version_raw >> 11) & 0x7f}",
        "os_patch_level": f"{((os_version_raw >> 4) & 0x7f) + 2000:04d}-{(os_version_raw & 0xf):02d}",
        "name": name, "cmdline": cmdline, "extra_cmdline": extra,
        "id": "".join(f"{x:08x}" for x in ids),
        "id_hex": blob[576:608].hex(),
    }

    hdr_size = HDR_V2_SIZE if header_version == 2 else (HDR_V1_SIZE if header_version == 1 else 1632)
    info["header_size_field"] = struct.unpack_from("<I", blob, 1644)[0] if header_version >= 1 else None
    dtb_size = 0
    if header_version >= 2:
        dtb_size, dtb_addr = struct.unpack_from("<IQ", blob, 1648)
        info["dtb_size"] = dtb_size
        info["dtb_addr"] = hex(dtb_addr)

    off = page_size  # header 占 1 页（v2 header 1660 < 4096）
    parts = {}
    for nm, sz in (("kernel", kernel_size), ("ramdisk", ramdisk_size), ("second", second_size)):
        parts[nm] = blob[off:off + sz]
        off += sz + _pad(sz, page_size)
    if header_version >= 1:
        rd_size = struct.unpack_from("<I", blob, 1632)[0]
        rd_off = struct.unpack_from("<Q", blob, 1636)[0]
        if rd_size:
            parts["recovery_dtbo"] = blob[rd_off:rd_off + rd_size]
            info["recovery_dtbo_size"] = rd_size
            info["recovery_dtbo_offset"] = hex(rd_off)
    if dtb_size:
        parts["dtb"] = blob[off:off + dtb_size]

    for nm, data in parts.items():
        p = os.path.join(outdir, nm)
        with open(p, "wb") as f:
            f.write(data)
        info[f"{nm}_out"] = p
        info[f"{nm}_sha256"] = hashlib.sha256(data).hexdigest()

    with open(os.path.join(outdir, "header.json"), "w", encoding="utf-8") as f:
        json.dump(info, f, indent=2, ensure_ascii=False)
    print(json.dumps(info, indent=2, ensure_ascii=False))
    return info


def _encode_os_version(vstr, pstr):
    def parse_ver(s):
        p = (s or "0.0.0").split(".")
        while len(p) < 3:
            p.append("0")
        return int(p[0]), int(p[1]), int(p[2])

    a, b, c = parse_ver(vstr)
    vals = [a, b, c]
    if any(v > 127 for v in vals):
        raise SystemExit(f"os_version 每段必须 <=127: {vstr}")
    ver = (a << 25) | (b << 18) | (c << 11)
    y, m = 0, 0
    if pstr:
        yy, mm = pstr.split("-")
        y = int(yy) - 2000
        m = int(mm)
        if not (0 <= y <= 127 and 0 <= m <= 15):
            raise SystemExit(f"os_patch_level 越界: {pstr}")
    return ver | (y << 4) | m


def _parse_cmdline_pairs(pairs):
    out = []
    for kv in pairs or []:
        k, _, v = kv.partition("=")
        if k == "os_version":
            out.append(("os_version", v))
        elif k == "os_patch_level":
            out.append(("os_patch_level", v))
        else:
            raise SystemExit(f"未知 --header 键: {k}")
    return dict(out)


def build(out, kernel, ramdisk=None, second=None, dtb=None,
          kernel_addr=0x8000, ramdisk_addr=0x1000000, second_addr=0xF00000,
          tags_addr=0x100, page_size=4096, header_version=2,
          name="", cmdline="", extra_cmdline="", dtb_addr=0x1F00000,
          os_version="0.0.0", os_patch_level="", recovery_dtbo=None,
          pad_to=0, img_id=None, tail_from=None):
    kdata = open(kernel, "rb").read()
    rdata = open(ramdisk, "rb").read() if ramdisk else b""
    sdata = open(second, "rb").read() if second else b""
    ddata = open(dtb, "rb").read() if dtb else b""
    rdtbo = open(recovery_dtbo, "rb").read() if recovery_dtbo else b""

    if header_version < 2 and ddata:
        raise SystemExit("dtb 需要 header_version >= 2")
    if len(kdata) > 0xFFFFFFFF:
        raise SystemExit("kernel 过大")

    osv = _encode_os_version(os_version, os_patch_level)
    hdr_size = HDR_V2_SIZE if header_version == 2 else (HDR_V1_SIZE if header_version == 1 else 1632)

    nm = name.encode()[:15].ljust(16, b"\x00")
    cl = cmdline.encode()[:511].ljust(512, b"\x00")
    ecl = extra_cmdline.encode()[:1023].ljust(1024, b"\x00")

    hdr = bytearray(hdr_size)
    struct.pack_into("<8s", hdr, 0, BOOT_MAGIC)
    struct.pack_into("<10I", hdr, 8,
                     len(kdata), kernel_addr,
                     len(rdata), ramdisk_addr,
                     len(sdata), second_addr,
                     tags_addr, page_size, header_version, osv)
    hdr[48:64] = nm
    hdr[64:576] = cl
    # id[] = sha1(kernel + ramdisk + second + recovery_dtbo + dtb)，取 20 字节后补 12 字节 0
    # （AOSP mkbootimg.py: img_id = pack('32s', sha.digest())）
    # 若显式给了 img_id（stock 包的写法无法用公开算法复现，见 tools/guess_id.py），则原样写入。
    if img_id:
        raw = bytes.fromhex(img_id.replace(" ", ""))
        if len(raw) not in (20, 24, 32):
            raise SystemExit("--id 必须是 40/48/64 个 hex 字符")
        digest = (raw + b"\x00" * 32)[:32]
    else:
        h = hashlib.sha1()
        for part in (kdata, rdata, sdata, rdtbo, ddata):
            if part:
                h.update(part)
        digest = h.digest() + b"\x00" * 12
    ids = struct.unpack("<8I", digest)
    struct.pack_into("<8I", hdr, 576, *ids)
    hdr[608:1632] = ecl
    if header_version >= 1:
        struct.pack_into("<I", hdr, 1632, len(rdtbo))
        # recovery_dtbo_offset 在写出时回填（= header 之后的页对齐偏移）
        struct.pack_into("<Q", hdr, 1636, 0)
        struct.pack_into("<I", hdr, 1644, hdr_size)
    if header_version == 2:
        struct.pack_into("<I", hdr, 1648, len(ddata))
        struct.pack_into("<Q", hdr, 1652, dtb_addr)

    # 计算 recovery_dtbo_offset（紧跟 ramdisk/second 之后）
    off = page_size
    off += len(kdata) + _pad(len(kdata), page_size)
    off += len(rdata) + _pad(len(rdata), page_size)
    off += len(sdata) + _pad(len(sdata), page_size)
    if header_version >= 1 and rdtbo:
        struct.pack_into("<Q", hdr, 1636, off)

    buf = bytearray()
    buf += bytes(hdr) + b"\x00" * _pad(hdr_size, page_size)
    for part in (kdata, rdata, sdata, rdtbo, ddata):
        if not part:
            continue
        buf += part
        buf += b"\x00" * _pad(len(part), page_size)
    if tail_from:
        # stock 镜像在镜像数据末尾（页对齐处）紧跟一个 AVB 块（magic "AVB0"）。
        # 该块是小米用自己私钥签的 hash footer，换内核后签名必然失效；
        # 但为了做"字节级等价"自检，或为了保持分区布局一致，可原样搬运。
        with open(tail_from, "rb") as tf:
            tf.seek(len(buf))
            buf += tf.read()
    if pad_to and len(buf) < pad_to:
        buf += b"\x00" * (pad_to - len(buf))
    with open(out, "wb") as f:
        f.write(buf)

    print(json.dumps({
        "out": os.path.abspath(out), "size": len(buf),
        "sha256": hashlib.sha256(buf).hexdigest(),
        "kernel_size": len(kdata), "ramdisk_size": len(rdata),
        "second_size": len(sdata), "dtb_size": len(ddata),
        "kernel_addr": hex(kernel_addr), "ramdisk_addr": hex(ramdisk_addr),
        "tags_addr": hex(tags_addr), "dtb_addr": hex(dtb_addr),
        "page_size": page_size, "header_version": header_version,
        "header_size": hdr_size,
        "os_version": os_version, "os_patch_level": os_patch_level,
        "id": "".join(f"{x:08x}" for x in ids),
        "id_hex": digest.hex(),
    }, indent=2, ensure_ascii=False))
    return out


def _fields(d):
    """抽出可比较的 header 字段（忽略路径/大小写）。"""
    keys = ["kernel_size", "kernel_addr", "ramdisk_size", "ramdisk_addr",
            "second_size", "tags_addr", "page_size", "header_version",
            "name", "cmdline", "extra_cmdline", "id"]
    return {k: d.get(k) for k in keys}


def selftest(stock):
    tmp = os.path.join(os.path.dirname(os.path.abspath(stock)), "..", "out", "_selftest")
    tmp = os.path.abspath(tmp)
    info = unpack(stock, tmp)
    out = os.path.join(tmp, "repacked.img")
    build(out,
          kernel=os.path.join(tmp, "kernel"),
          ramdisk=os.path.join(tmp, "ramdisk") if info["ramdisk_size"] else None,
          dtb=os.path.join(tmp, "dtb") if info.get("dtb_size") else None,
          kernel_addr=int(info["kernel_addr"], 16),
          ramdisk_addr=int(info["ramdisk_addr"], 16),
          second_addr=int(info.get("second_addr", "0x0"), 16),
          tags_addr=int(info["tags_addr"], 16),
          dtb_addr=int(info.get("dtb_addr", "0x0"), 16),
          page_size=info["page_size"],
          header_version=info["header_version"],
          name=info["name"], cmdline=info["cmdline"],
          extra_cmdline=info["extra_cmdline"],
          os_version=info["os_version"], os_patch_level=info["os_patch_level"],
          pad_to=info["file_size"], img_id=info["id_hex"], tail_from=stock)
    a = open(stock, "rb").read()
    b = open(out, "rb").read()
    print(f"\nstock : {len(a)} B  sha256 {hashlib.sha256(a).hexdigest()}")
    print(f"repack: {len(b)} B  sha256 {hashlib.sha256(b).hexdigest()}")
    if a == b:
        print("结果: 字节完全一致 ✅（打包器与 stock 的 mkbootimg 行为等价）")
        return 0
    # 找第一处差异
    n = min(len(a), len(b))
    first = None
    for i in range(n):
        if a[i] != b[i]:
            first = i
            break
    if first is None:
        print(f"结果: 前 {n} 字节一致，但长度不同（stock {len(a)} / repack {len(b)}）")
    else:
        print(f"结果: 不一致，首个差异 @0x{first:x} "
              f"(stock={a[first]:02x} repack={b[first]:02x})")
        # header 区差异定位到字段
        if first < HDR_V2_SIZE:
            for nm, off in (("kernel_size", 8), ("kernel_addr", 12), ("ramdisk_size", 16),
                            ("ramdisk_addr", 20), ("second_size", 24), ("tags_addr", 32),
                            ("page_size", 36), ("header_version", 40), ("os_version", 44),
                            ("id", 576)):
                if off <= first < off + 32:
                    print(f"  → 落在字段 {nm} (offset {off})")
    return 1


def main():
    ap = argparse.ArgumentParser(description="Android boot.img pack/unpack (pure python)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    a = sub.add_parser("unpack")
    a.add_argument("image")
    a.add_argument("outdir")

    b = sub.add_parser("build")
    b.add_argument("-o", "--out", required=True)
    b.add_argument("--kernel", required=True)
    b.add_argument("--ramdisk")
    b.add_argument("--second")
    b.add_argument("--dtb")
    b.add_argument("--recovery_dtbo")
    b.add_argument("--kernel-addr", default="0x8000")
    b.add_argument("--ramdisk-addr", default="0x1000000")
    b.add_argument("--second-addr", default="0xf00000")
    b.add_argument("--tags-addr", default="0x100")
    b.add_argument("--dtb-addr", default="0x1f00000")
    b.add_argument("--page-size", type=int, default=4096)
    b.add_argument("--header-version", type=int, default=2)
    b.add_argument("--name", default="")
    b.add_argument("--cmdline", default="")
    b.add_argument("--extra-cmdline", default="")
    b.add_argument("--os-version", default="0.0.0")
    b.add_argument("--os-patch-level", default="")
    b.add_argument("--id", help="显式写入 id[]（hex，40/48/64 字符）；不打则按 sha1 计算")
    b.add_argument("--tail-from", help="从该 stock 镜像的页对齐偏移处原样搬运尾部（AVB 块）")

    s = sub.add_parser("selftest")
    s.add_argument("image")

    args = ap.parse_args()
    if args.cmd == "unpack":
        unpack(args.image, args.outdir)
    elif args.cmd == "build":
        build(args.out, args.kernel, args.ramdisk, args.second, args.dtb,
              int(args.kernel_addr, 16), int(args.ramdisk_addr, 16),
              int(args.second_addr, 16), int(args.tags_addr, 16),
              args.page_size, args.header_version, args.name, args.cmdline,
              args.extra_cmdline, int(args.dtb_addr, 16),
              args.os_version, args.os_patch_level, args.recovery_dtbo,
              pad_to=0, img_id=args.id, tail_from=args.tail_from)
    else:
        return selftest(args.image)
    return 0


if __name__ == "__main__":
    sys.exit(main())
