#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
_lp_gen_casdm.py —— 由 super-layout.json 生成 casdm.c（freestanding，无 libc）

为什么需要它：initramfs 里的 busybox 有 losetup 但**没有 dmsetup**，而设备上的
super 是 virtual A/B 布局（system 4 段、vendor/product/system_ext 各 2 段），
单段 losetup 拼不出来。

为什么不用 libc：这台 WSL 只装了 `libc6-arm64-cross`（运行库），没装
`libc6-dev-arm64-cross`（头文件），而且没有外网。所以直接 freestanding：
自带 `_start` + 裸 syscall，`-nostdlib -static` 编出来只有几 KB。

表是**硬编码**的（来自 super-layout.json），运行时不解析任何东西：
    casdm       建全部 + 在 /dev/mapper/ 下 mknod
    casdm -r    删全部
"""
import json
import sys

LAYOUT = sys.argv[1] if len(sys.argv) > 1 else "/home/cas/work/lp/super-layout.json"
OUT = sys.argv[2] if len(sys.argv) > 2 else "/mnt/e/cas-linux/tools/casdm.c"
SUPER = "/dev/sda32"

parts = json.load(open(LAYOUT))

# ---- 生成静态表 ----
tables = []
plist = []
for idx, p in enumerate(parts):
    name = p["name"]
    segs = p["segs"]
    rows = []
    start = 0
    for s in segs:
        if s["type"] != 0:
            rows.append((start, s["sectors"], None, 0))
        else:
            rows.append((start, s["sectors"], SUPER, s["off_bytes"] // 512))
        start += s["sectors"]
    vn = "segs_%s" % name
    lines = ["static const struct seg %s[] = {" % vn]
    for (st, ln, dv, of) in rows:
        if dv is None:
            lines.append("\t{ %dull, %dull, 0, 0ull }," % (st, ln))
        else:
            lines.append('\t{ %dull, %dull, "%s", %dull },' % (st, ln, dv, of))
    lines.append("};")
    tables.append("\n".join(lines))
    plist.append('\t{ "cas_%s", %s, %d, %dull },' % (name, vn, len(rows), start))

SRC = r'''/* casdm.c —— 由 _lp_gen_casdm.py 生成，别手改
 *
 * 用 device-mapper 的 linear target 把 super 里的 LP 分区拼成块设备
 * （virtual A/B 布局：system 4 段、vendor/product/system_ext 各 2 段）。
 *
 * freestanding：不依赖 libc，自带 _start + 裸 syscall。
 *   casdm       建全部，并在 /dev/mapper/ 下 mknod
 *   casdm -r    删全部
 */

typedef unsigned long long u64;
typedef unsigned int u32;
typedef long i64;

#define AT_FDCWD   (-100)
#define O_RDWR     2
#define S_IFBLK    0060000
#define S_IFDIR    0040000

#define SC_IOCTL    29
#define SC_MKNODAT  33
#define SC_MKDIRAT  34
#define SC_UNLINKAT 35
#define SC_OPENAT   56
#define SC_CLOSE    57
#define SC_WRITE    64
#define SC_EXIT     93

static long sys6(long n, long a, long b, long c, long d, long e, long f)
{
	register long x8 __asm__("x8") = n;
	register long x0 __asm__("x0") = a;
	register long x1 __asm__("x1") = b;
	register long x2 __asm__("x2") = c;
	register long x3 __asm__("x3") = d;
	register long x4 __asm__("x4") = e;
	register long x5 __asm__("x5") = f;
	__asm__ volatile("svc #0"
			 : "+r"(x0)
			 : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5)
			 : "memory");
	return x0;
}
#define sys0(n)                 sys6(n,0,0,0,0,0,0)
#define sys1(n,a)               sys6(n,(long)(a),0,0,0,0,0)
#define sys2(n,a,b)             sys6(n,(long)(a),(long)(b),0,0,0,0)
#define sys3(n,a,b,c)           sys6(n,(long)(a),(long)(b),(long)(c),0,0,0)
#define sys4(n,a,b,c,d)         sys6(n,(long)(a),(long)(b),(long)(c),(long)(d),0,0)

/* ---- 极简字符串/输出 ---- */

static int scmp(const char *a, const char *b)
{
	while (*a && *a == *b) { a++; b++; }
	return (int)(unsigned char)*a - (int)(unsigned char)*b;
}

static char obuf[8192];
static u64 opos;

static void oputc(char c) { if (opos < sizeof(obuf) - 1) obuf[opos++] = c; }

static void ostr(const char *s) { while (*s) oputc(*s++); }

static void ou64(u64 v)
{
	char t[24];
	int i = 0;
	if (!v) { oputc('0'); return; }
	while (v) { t[i++] = (char)('0' + (v % 10)); v /= 10; }
	while (i--) oputc(t[i]);
}

static void ohex(u64 v)
{
	char t[20];
	int i = 0, k;
	if (!v) { oputc('0'); return; }
	while (v) { int d = (int)(v & 0xf); t[i++] = (char)(d < 10 ? '0' + d : 'a' + d - 10); v >>= 4; }
	for (k = i - 1; k >= 0; k--) oputc(t[k]);
}

static void oflush(void)
{
	if (opos) sys3(SC_WRITE, 1, obuf, opos);
	opos = 0;
}

/* ---- dm-ioctl ---- */
#define DM_IOCTL 0xfd

struct dm_ioctl {
	u32 version[3];
	u32 data_size;
	u32 data_start;
	u32 target_count;
	int open_count;
	u32 flags;
	u32 event_nr;
	u32 padding;
	u64 dev;
	char name[128];
	char uuid[129];
	char data[7];
};

struct dm_target_spec {
	u64 sector_start;
	u64 length;
	int status;
	u32 next;
	char target_type[16];
};

/* _IOWR(0xfd, nr, struct dm_ioctl)，sizeof(struct dm_ioctl) == 312：
 * (3<<30) | (312<<16) | (0xfd<<8) | nr  =  0xC138FD00 | nr
 * 不用 <sys/ioctl.h> 的宏，因为 freestanding 编译没有头文件。 */
#define DM_VERSION      0xC138FD00u
#define DM_DEV_CREATE   0xC138FD03u
#define DM_DEV_REMOVE   0xC138FD04u
#define DM_DEV_SUSPEND  0xC138FD06u
#define DM_DEV_STATUS   0xC138FD07u
#define DM_TABLE_LOAD   0xC138FD09u

#define DM_HDRSZ 312

struct seg {
	u64 start;
	u64 len;
	const char *dev;   /* 0 = zero target */
	u64 off;
};

struct part {
	const char *name;
	const struct seg *segs;
	int nsegs;
	u64 sectors;
};

__TABLES__

__PARTS__

static char iobuf[8192];
static int dmfd = -1;

static void hdr(void *p, const char *name)
{
	struct dm_ioctl *io = (struct dm_ioctl *)p;
	char *b = (char *)p;
	u64 i;
	for (i = 0; i < DM_HDRSZ; i++) b[i] = 0;
	io->version[0] = 4;
	io->version[1] = 0;
	io->version[2] = 0;
	io->data_size = sizeof(iobuf);
	io->data_start = DM_HDRSZ;
	if (name) {
		i = 0;
		while (name[i] && i < 127) { io->name[i] = name[i]; i++; }
		io->name[i] = 0;
	}
}

static int dm_create(const char *name, const struct seg *segs, int n)
{
	struct dm_ioctl *io = (struct dm_ioctl *)iobuf;
	u32 off = DM_HDRSZ;
	int i;

	/* 先删掉同名的（不存在就算了） */
	hdr(iobuf, name);
	sys3(SC_IOCTL, dmfd, DM_DEV_REMOVE, iobuf);

	hdr(iobuf, name);
	{
		long r = sys3(SC_IOCTL, dmfd, DM_DEV_CREATE, iobuf);
		if (r < 0)
			return (int)r;          /* 裸 -errno */
	}

	hdr(iobuf, name);
	for (i = 0; i < n; i++) {
		struct dm_target_spec *sp;
		char *params;
		u64 plen;

		off = (off + 7u) & ~7u;
		sp = (struct dm_target_spec *)(iobuf + off);
		sp->sector_start = segs[i].start;
		sp->length = segs[i].len;
		sp->status = 0;
		params = iobuf + off + sizeof(*sp);

		if (segs[i].dev) {
			const char *t = "linear";
			int k = 0, j = 0;
			while (t[k]) { sp->target_type[k] = t[k]; k++; }
			sp->target_type[k] = 0;
			while (segs[i].dev[j] && j < 120) { params[j] = segs[i].dev[j]; j++; }
			params[j++] = ' ';
			{
				char t2[24];
				int m = 0, q;
				u64 v = segs[i].off;
				if (!v) t2[m++] = '0';
				while (v) { t2[m++] = (char)('0' + (v % 10)); v /= 10; }
				for (q = m - 1; q >= 0; q--) params[j++] = t2[q];
			}
			params[j] = 0;
			plen = (u64)j + 1;
		} else {
			const char *t = "zero";
			int k = 0;
			while (t[k]) { sp->target_type[k] = t[k]; k++; }
			sp->target_type[k] = 0;
			params[0] = 0;
			plen = 1;
		}
		/* 关键：内核按上一个 spec 的 next 前进，**不会重新对齐**。
		 * 所以下一段必须落在 off+next 处，填充只能靠 next 值本身。 */
		{
			u32 nxt = (u32)((sizeof(*sp) + plen + 7u) & ~7u);
			u32 z;
			for (z = (u32)(sizeof(*sp) + plen); z < nxt; z++)
				((char *)sp)[z] = 0;
			sp->next = nxt;
			off += nxt;
		}
	}
	io->target_count = (u32)n;
	io->data_size = off;

	{
		long r = sys3(SC_IOCTL, dmfd, DM_TABLE_LOAD, iobuf);
		if (r < 0)
			return (int)r;
	}

	hdr(iobuf, name);
	{
		long r = sys3(SC_IOCTL, dmfd, DM_DEV_SUSPEND, iobuf);
		if (r < 0)
			return (int)r;
	}

	/* 取 dev_t 并 mknod */
	hdr(iobuf, name);
	{
		long r = sys3(SC_IOCTL, dmfd, DM_DEV_STATUS, iobuf);
		if (r < 0)
			return (int)r;
	}
	{
		/* 内核回填的 io->dev 已经是 new_encode_dev() 形式（(major<<8)|minor
		 * 再带上高位 minor），sys_mknod 内部走 new_decode_dev()，直接透传即可 */
		u64 dv = io->dev;
		char path[64];
		int k = 0;
		const char *pre = "/dev/mapper/";
		int q = 0;
		while (pre[q]) path[k++] = pre[q++];
		q = 0;
		while (name[q] && k < 60) path[k++] = name[q++];
		path[k] = 0;
		sys4(SC_MKNODAT, AT_FDCWD, path, S_IFBLK | 0600, dv);
	}
	return 0;
}

__attribute__((used)) int cas_main(long sp)
{
	long *argv = (long *)(sp);
	int argc = (int)argv[0];
	char **av = (char **)(argv + 1);
	int rm = 0;
	int i;
	int fail = 0;
	int nparts = (int)(sizeof(parts) / sizeof(parts[0]));

	if (argc > 1 && av[1] && scmp(av[1], "-r") == 0)
		rm = 1;

	sys3(SC_MKDIRAT, AT_FDCWD, "/dev/mapper", S_IFDIR | 0755);

	dmfd = (int)sys4(SC_OPENAT, AT_FDCWD, "/dev/mapper/control", O_RDWR, 0);
	if (dmfd < 0) {
		ostr("casdm: open /dev/mapper/control failed\n");
		oflush();
		return 1;
	}

	for (i = 0; i < nparts; i++) {
		if (rm) {
			hdr(iobuf, parts[i].name);
			sys3(SC_IOCTL, dmfd, DM_DEV_REMOVE, iobuf);
			{
				char path[64];
				int k = 0, q = 0;
				const char *pre = "/dev/mapper/";
				while (pre[q]) path[k++] = pre[q++];
				q = 0;
				while (parts[i].name[q] && k < 60) path[k++] = parts[i].name[q++];
				path[k] = 0;
				sys3(SC_UNLINKAT, AT_FDCWD, path, 0);
			}
			continue;
		}
		{
			int r = dm_create(parts[i].name, parts[i].segs, parts[i].nsegs);
			ostr("casdm: ");
			ostr(parts[i].name);
			ostr(" ");
			ou64(parts[i].sectors);
			ostr(" sectors (");
			ou64(parts[i].sectors * 512ull);
			ostr(" B) ");
			if (r == 0) {
				ostr("OK\n");
			} else {
				ostr("FAILED errno=");
				ou64((u64)(-r));
				ostr("\n");
				fail++;
			}
			oflush();
		}
	}

	if (rm) {
		ostr("casdm: removed all\n");
		oflush();
	}
	sys1(SC_CLOSE, dmfd);
	return fail ? 1 : 0;
}

__asm__(
".global _start\n"
"_start:\n"
"	mov x0, sp\n"
"	bl  cas_main\n"
"	mov x8, #93\n"
"	svc #0\n"
);
'''

src = SRC.replace("__TABLES__", "\n".join(tables)).replace("__PARTS__", "static const struct part parts[] = {\n" + "\n".join(plist) + "\n};")

open(OUT, "w", newline="\n").write(src)
print(f"写出 {OUT}（{len(src)} B, {len(parts)} 个分区）")
for p in parts:
    print(f"  cas_{p['name']:<12} {len(p['segs'])} segs")
