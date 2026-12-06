#!/usr/bin/env python3
"""把 arm64 Image 头的 text_offset 从 0 改成 0x80000（与原厂 4.19 一致）。

背景
----
Linux 5.15 的 arch/arm64/kernel/head.S 里 Image 头的 load offset 是硬编码的
`.quad 0`（TEXT_OFFSET 宏在 5.x 早期被移除），所以主线编译出来的 Image
text_offset 一律是 0。原厂 4.19 的 kona 内核是 0x80000。

为什么要改：
  cas 的 ABL 是 Qualcomm 自家 arm64 加载器。Qualcomm ABL 判定内核落点时，
  在部分版本里读的是 Image 头里的 text_offset（DRAM 基址 + text_offset）。
  若 text_offset=0，落点会变成 0x80000000 —— 正好压在 hyp_mem / xbl_aop /
  cmd_db / smem 这几块 reserved 上，开机会瞬间踩坏 hypervisor。
  改成 0x80000 后落点 = 0x80080000，与原厂完全相同，风险归零。

安全性：
  text_offset 这个字段只给 bootloader 看，内核自身从不读它
  （内核是 position-independent + CONFIG_RELOCATABLE 自搬移），
  所以改它不影响内核行为，只影响加载地址。

用法：
  python tools/patch_image_header.py <Image>            # 就地改，打印前后值
  python tools/patch_image_header.py <Image> -o OUT     # 另存
  python tools/patch_image_header.py <Image> --check    # 只检查，不改
"""
import argparse
import struct
import sys

ARM64_MAGIC = b"ARM\x64"
DESIRED_TEXT_OFFSET = 0x80000
FIELD_OFF_TEXT_OFFSET = 8


def read_header(path):
    with open(path, "rb") as f:
        head = f.read(64)
    if len(head) < 64:
        raise SystemExit(f"[x] {path} 长度不足 64 字节，不是 arm64 Image")
    if head[56:60] != ARM64_MAGIC:
        raise SystemExit(f"[x] {path} 里偏移 56 的 magic 不是 'ARM\\x64'（实际 {head[56:60]!r}）")
    code0, code1 = struct.unpack("<II", head[0:8])
    text_offset = struct.unpack("<Q", head[8:16])[0]
    image_size = struct.unpack("<Q", head[16:24])[0]
    flags = struct.unpack("<Q", head[24:32])[0]
    res5 = struct.unpack("<I", head[60:64])[0]
    return {
        "code0": code0,
        "code1": code1,
        "text_offset": text_offset,
        "image_size": image_size,
        "flags": flags,
        "res5": res5,
        "first16": head[:16].hex(" "),
    }


def describe(h):
    has_pe = h["res5"] != 0
    mz = "MZ"
    note_code0 = ""
    if h["code0"] == 0xd503201f:
        note_code0 = "   <- 0xd503201f = NOP（裸镜像，无 PE 头，正确）"
    elif h["code0"] == 0xfa405a4d:
        note_code0 = "   <- 0xfa405a4d = " + mz + "（带 EFI/PE 头；需按具体镜像验证兼容性）"
    note_pe = "   <- 非 0 说明带 PE 头" if has_pe else ""
    return (
        f"first16      : {h['first16']}\n"
        f"code0        : 0x{h['code0']:08x}{note_code0}\n"
        f"text_offset  : 0x{h['text_offset']:x}\n"
        f"image_size   : 0x{h['image_size']:x} ({h['image_size'] / 1048576:.2f} MiB)\n"
        f"flags        : 0x{h['flags']:x}\n"
        f"pe_header_off: 0x{h['res5']:x}{note_pe}"
    )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image")
    ap.add_argument("-o", "--out")
    ap.add_argument("--check", action="store_true", help="只检查不改")
    ap.add_argument("--offset", type=lambda s: int(s, 0), default=DESIRED_TEXT_OFFSET)
    a = ap.parse_args()

    before = read_header(a.image)
    print(f"[i] {a.image}")
    print(describe(before))

    if before["code0"] == 0xfa405a4d:
        print("[i] Image 带 EFI/PE 头；不要据此单独判断能否启动。")

    need_patch = before["text_offset"] != a.offset
    if a.check:
        print(f"[{'ok' if not need_patch else 'x'}] text_offset 应为 0x{a.offset:x}")
        return 0 if not need_patch else 1

    if not need_patch:
        print(f"[ok] text_offset 已是 0x{a.offset:x}，无需修改头字段")
        if not a.out:
            return 0

    with open(a.image, "rb") as f:
        data = bytearray(f.read())
    struct.pack_into("<Q", data, FIELD_OFF_TEXT_OFFSET, a.offset)

    dest = a.out or a.image
    # 有 --out 时目标是新文件，必须用 "wb"（曾误用 "r+b" 导致
    # FileNotFoundError: .../Image.boot）
    with open(dest, "wb" if a.out else "r+b") as f:
        f.write(data)
    after = read_header(dest)
    if after["text_offset"] != a.offset:
        print("[x] text_offset 回读不一致", file=sys.stderr)
        return 1
    print(f"[+] 已写入 {dest}")
    print(f"    text_offset: 0x{before['text_offset']:x} -> 0x{after['text_offset']:x}")
    print(describe(after))
    return 0


if __name__ == "__main__":
    sys.exit(main())