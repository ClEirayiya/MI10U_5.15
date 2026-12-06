#!/usr/bin/env python3
"""unpack_boot.py - Android boot.img (header v0/v1/v2/v3/v4) unpacker, no deps.

Usage: python unpack_boot.py <boot.img> <outdir>
Writes: kernel, ramdisk, second, recovery_dtbo, dtb (+ header.json)
"""
import json
import os
import struct
import sys

MAGIC = b"ANDROID!"


def align(n, p):
    return (n + p - 1) // p * p


def u32(b, o):
    return struct.unpack_from("<I", b, o)[0]


def u64(b, o):
    return struct.unpack_from("<Q", b, o)[0]


def cstr(b):
    return b.split(b"\x00", 1)[0].decode("utf-8", "replace")


def parse_hdr_v2(h):
    d = {}
    d["magic"] = h[0:8].decode("ascii", "replace")
    d["kernel_size"] = u32(h, 0x08)
    d["kernel_addr"] = hex(u32(h, 0x0C))
    d["ramdisk_size"] = u32(h, 0x10)
    d["ramdisk_addr"] = hex(u32(h, 0x14))
    d["second_size"] = u32(h, 0x18)
    d["second_addr"] = hex(u32(h, 0x1C))
    d["tags_addr"] = hex(u32(h, 0x20))
    d["page_size"] = u32(h, 0x24)
    d["header_version"] = u32(h, 0x28)
    osv = u32(h, 0x2C)
    d["os_version"] = "%d.%d.%d" % ((osv >> 25) & 0x7F, (osv >> 18) & 0x7F, (osv >> 11) & 0x7F)
    d["os_patch_level"] = "%d-%02d" % (2000 + ((osv >> 4) & 0x7F), osv & 0xF)
    d["name"] = cstr(h[0x30:0x40])
    d["cmdline"] = cstr(h[0x40:0x240])
    d["id"] = h[0x240:0x260].hex()
    d["extra_cmdline"] = cstr(h[0x260:0x660])
    hv = d["header_version"]
    d["recovery_dtbo_size"] = 0
    d["recovery_dtbo_offset"] = 0
    d["header_size"] = 0
    d["dtb_size"] = 0
    d["dtb_addr"] = 0
    if hv in (1, 2):
        if len(h) >= 0x670:
            d["recovery_dtbo_size"] = u32(h, 0x660)
            d["recovery_dtbo_offset"] = u64(h, 0x664)
            d["header_size"] = u32(h, 0x66C)
        if hv == 2 and len(h) >= 0x67C:
            d["dtb_size"] = u32(h, 0x670)
            d["dtb_addr"] = hex(u64(h, 0x674))
    return d


def parse_hdr_v3(img):
    """v3/v4: 4096-byte header, fixed-size subimages, no page alignment."""
    d = {}
    d["magic"] = img[0:8].decode("ascii", "replace")
    d["kernel_size"] = u32(img, 0x08)
    d["ramdisk_size"] = u32(img, 0x0C)
    d["os_version_raw"] = u32(img, 0x10)
    d["header_size"] = u32(img, 0x14)
    d["reserved"] = [u32(img, 0x18 + 4 * i) for i in range(4)]
    d["header_version"] = u32(img, 0x28)
    d["cmdline"] = cstr(img[0x2C:0x2C + 1536])
    d["page_size"] = 4096
    d["name"] = ""
    d["extra_cmdline"] = ""
    d["dtb_size"] = 0
    d["recovery_dtbo_size"] = 0
    d["second_size"] = 0
    return d


def main():
    path, outdir = sys.argv[1], sys.argv[2]
    img = open(path, "rb").read()
    os.makedirs(outdir, exist_ok=True)
    if img[:8] != MAGIC:
        sys.exit("not an ANDROID! boot image (magic=%r)" % img[:8])
    hv = u32(img, 0x28)
    if hv >= 3:
        d = parse_hdr_v3(img)
        off = 4096
        for name in ("kernel", "ramdisk"):
            size = d[name + "_size"]
            open(os.path.join(outdir, name), "wb").write(img[off:off + size])
            off += align(size, 4096)
        d["_layout"] = "v3/v4 fixed 4096 alignment"
    else:
        d = parse_hdr_v2(img)
        pg = d["page_size"]
        if pg not in (2048, 4096, 8192, 16384, 65536):
            sys.exit("implausible page_size %d" % pg)
        off = pg
        parts = [("kernel", d["kernel_size"]), ("ramdisk", d["ramdisk_size"]),
                 ("second", d["second_size"])]
        if d["recovery_dtbo_size"]:
            parts.append(("recovery_dtbo", d["recovery_dtbo_size"]))
        if d["dtb_size"]:
            parts.append(("dtb", d["dtb_size"]))
        written = {}
        for name, size in parts:
            if size == 0:
                continue
            blob = img[off:off + size]
            p = os.path.join(outdir, name)
            open(p, "wb").write(blob)
            written[name] = {"path": p, "size": len(blob), "offset": off}
            off = align(off + size, pg)
        d["_written"] = written
        d["_img_size"] = len(img)
        d["_trailing_bytes"] = len(img) - off
    json.dump(d, open(os.path.join(outdir, "header.json"), "w"), indent=2, ensure_ascii=False)
    print(json.dumps(d, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
