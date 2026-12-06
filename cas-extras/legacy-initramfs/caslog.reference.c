// SPDX-License-Identifier: GPL-2.0
/*
 * caslog v4 —— 开机时间线日志落盘（不依赖任何文件系统/挂载点）
 *
 * 与 v3 的关键差异：
 *   v3 用 vfs_stat()/filp_open("/dev/sdaN")，而 kworker 的 fs 根是 initramfs 的根，
 *   switch_root 之后 /dev 就没了 → 每次都 "explicit /dev/sda29 unusable"。
 *   v4 改为：block_class 里按名字/devt 找 gendisk → blkdev_get_by_dev() → buffer_head 直写扇区。
 *
 * cmdline:
 *   caslog.dev=/dev/sda29     目标块设备（也可写 sda29；留空=自动找 300..500MB 的分区）
 *   caslog.slot_mb=2          每个时间点占多少 MB
 *   caslog.off_mb=0           起始偏移（MB）
 */
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/device.h>
#include <linux/blkdev.h>
#include <linux/blk_types.h>
#include <linux/buffer_head.h>
#include <linux/ktime.h>
#include <linux/kmsg_dump.h>
#include <linux/panic_notifier.h>
#include <linux/delay.h>
#include <linux/workqueue.h>
#include <linux/sched.h>
#include <linux/sched/debug.h>

#define CASLOG_VERSION	"v5"

static char caslog_dev[64] = "";
static int caslog_slot_mb = 2;
static int caslog_off_mb = 0;

/* CAS: rotate banks by boot count so the next boot (e.g. falling back to Debian)
 * cannot overwrite the timeline of a failed Android attempt. */
static int caslog_banks = 4;
static int caslog_bank;
#define CASLOG_CTR_SECT 97440
#define CASLOG_CTR_MAGIC 0x4341534cu

static int __init caslog_dev_setup(char *s)
{
	strscpy(caslog_dev, s, sizeof(caslog_dev));
	return 1;
}
__setup("caslog.dev=", caslog_dev_setup);

static int __init caslog_slot_setup(char *s)
{
	int v;

	if (!kstrtoint(s, 10, &v) && v >= 1 && v <= 64)
		caslog_slot_mb = v;
	return 1;
}
__setup("caslog.slot_mb=", caslog_slot_setup);

static int __init caslog_off_setup(char *s)
{
	int v;

	if (!kstrtoint(s, 10, &v) && v >= 0 && v <= 65536)
		caslog_off_mb = v;
	return 1;
}
__setup("caslog.off_mb=", caslog_off_setup);

static int __init caslog_banks_setup(char *s)
{
	int v;

	if (!kstrtoint(s, 10, &v) && v >= 1 && v <= 8)
	caslog_banks = v;
	return 1;
}
__setup("caslog.banks=", caslog_banks_setup);

/* ---------------- 目标分区（纯 block 层，无 VFS） ---------------- */

static struct block_device *caslog_bdev;

static int caslog_name_match(struct device *dev, const void *data)
{
	const char *want = data;
	const char *n = dev_name(dev);

	if (!strcmp(n, want))
		return 1;
	/* 允许 "/dev/sda29" 这类写法：只比最后一段 */
	if (!strncmp(want, "/dev/", 5) && !strcmp(n, want + 5))
		return 1;
	if (!strncmp(want, "/dev/block/", 11) && !strcmp(n, want + 11))
		return 1;
	return 0;
}

static struct block_device *caslog_open_named(const char *name)
{
	struct device *d;
	dev_t dt;
	struct block_device *bdev;

	d = class_find_device(&block_class, NULL, name, caslog_name_match);
	if (!d)
		return ERR_PTR(-ENODEV);
	dt = d->devt;
	put_device(d);

	bdev = blkdev_get_by_dev(dt, FMODE_READ | FMODE_WRITE, NULL);
	if (IS_ERR(bdev))
		return bdev;
	return bdev;
}

static int caslog_size_ok(struct block_device *bdev)
{
	loff_t sz = i_size_read(bdev->bd_inode);

	return sz >= 300LL * 1024 * 1024 && sz <= 500LL * 1024 * 1024;
}

static struct block_device *caslog_pick(void)
{
	struct block_device *bdev;
	struct device *d = NULL;
	char nm[32];
	int i;

	if (caslog_bdev)
		return caslog_bdev;

	if (caslog_dev[0]) {
		bdev = caslog_open_named(caslog_dev);
		if (!IS_ERR(bdev)) {
			pr_info("caslog: target %s size=%lld\n",
				caslog_dev, (long long)i_size_read(bdev->bd_inode));
			caslog_bdev = bdev;
			return bdev;
		}
		pr_info("caslog: explicit %s unusable (%ld)\n",
			caslog_dev, PTR_ERR(bdev));
	}

	/* 自动：block_class 里挑 300..500MB 的 sdaN */
	for (i = 1; i <= 48; i++) {
		snprintf(nm, sizeof(nm), "sda%d", i);
		d = class_find_device(&block_class, NULL, nm, caslog_name_match);
		if (!d)
			continue;
		bdev = blkdev_get_by_dev(d->devt, FMODE_READ | FMODE_WRITE, NULL);
		put_device(d);
		if (IS_ERR(bdev))
			continue;
		if (caslog_size_ok(bdev)) {
			pr_info("caslog: auto target %s size=%lld\n", nm,
				(long long)i_size_read(bdev->bd_inode));
			caslog_bdev = bdev;
			return bdev;
		}
		blkdev_put(bdev, FMODE_READ | FMODE_WRITE);
	}
	return NULL;
}

/* ---------------- 裸块写 ---------------- */

static int caslog_write(struct block_device *bdev, loff_t pos,
			const char *data, size_t len)
{
	sector_t blk = pos >> 12;
	size_t off = (size_t)(pos & 4095);

	while (len) {
		struct buffer_head *bh;
		size_t n;

		bh = __getblk(bdev, blk, 4096);
		if (!bh)
			return -ENOMEM;
		n = min(len, (size_t)4096 - off);
		memcpy(bh->b_data + off, data, n);
		mark_buffer_dirty(bh);
		sync_dirty_buffer(bh);
		if (!buffer_uptodate(bh)) {
			brelse(bh);
			return -EIO;
		}
		brelse(bh);
		data += n;
		len -= n;
		pos += n;
		blk++;
		off = 0;
	}
	return 0;
}

/* ---------------- 落盘 ---------------- */

static struct kmsg_dumper caslog_dumper;
static atomic_t caslog_busy = ATOMIC_INIT(0);

struct caslog_ent {
	struct delayed_work w;
	int idx;
};

static int caslog_delays[] = { 1, 3, 6, 10, 20, 40, 80, 150, 240, 400 };
#define CASLOG_NSLOT		ARRAY_SIZE(caslog_delays)
#define CASLOG_PANIC_IDX	CASLOG_NSLOT

static struct caslog_ent caslog_ents[CASLOG_NSLOT];

static int caslog_read(struct block_device *bdev, loff_t pos, void *dst, size_t len)
{
	sector_t blk = pos >> 12;
	size_t off = (size_t)(pos & 4095);
	size_t n = min(len, (size_t)4096 - off);
	struct buffer_head *bh;

	bh = __bread(bdev, blk, 4096);
	if (!bh)
		return -EIO;
	memcpy(dst, bh->b_data + off, n);
	brelse(bh);
	return (int)n;
}

static int caslog_bank_span_mb(void)
{
	return (int)(CASLOG_NSLOT + 1) * caslog_slot_mb;
}

static int caslog_bank_done;

static void caslog_bank_pick(struct block_device *bdev)
{
	struct cas_log_ctr { u32 magic; u32 count; } ctr;
	loff_t pos = (loff_t)CASLOG_CTR_SECT << 12;

	caslog_bank = 0;
	if (caslog_off_mb)
		return;

	memset(&ctr, 0, sizeof(ctr));
	if (caslog_read(bdev, pos, &ctr, sizeof(ctr)) != sizeof(ctr))
		pr_warn("caslog: counter read failed\n");
	if (ctr.magic != CASLOG_CTR_MAGIC)
		ctr.count = 0;

	caslog_bank = (int)(ctr.count % (u32)caslog_banks);
	ctr.magic = CASLOG_CTR_MAGIC;
	ctr.count++;
	if (caslog_write(bdev, pos, (const char *)&ctr, sizeof(ctr)))
		pr_warn("caslog: counter write failed\n");

	pr_info("caslog: boot #%u -> bank %d/%d base=%dMB\n",
		ctr.count - 1, caslog_bank, caslog_banks,
		caslog_bank * caslog_bank_span_mb());
}

static void caslog_dump(int idx, enum kmsg_dump_reason reason)
{
	char hdr[192];
	char line[1024];
	struct kmsg_dump_iter iter = { };
	struct block_device *bdev;
	loff_t base, limit, cap, skip, total = 0, written = 0;
	size_t len;
	int rc;

	if (atomic_xchg(&caslog_busy, 1)) {
		pr_info("caslog#%d: busy, skip\n", idx);
		return;
	}

	bdev = caslog_pick();
	if (!bdev) {
		pr_err("caslog#%d: no usable block device\n", idx);
		atomic_set(&caslog_busy, 0);
		return;
	}

	/* CAS: 分区在 late_initcall 时还没注册，所以 bank 在第一次真正打开设备后再定；
	 * 整个 boot 只定一次（否则每个槽都会把计数器 +1）。 */
	if (!caslog_bank_done) {
		caslog_bank_done = 1;
		caslog_bank_pick(bdev);
	}

	base = ((loff_t)(caslog_off_mb + caslog_bank * caslog_bank_span_mb()) +
		(loff_t)idx * caslog_slot_mb) << 20;
	limit = base + ((loff_t)caslog_slot_mb << 20);

	scnprintf(hdr, sizeof(hdr),
		  "\n===== CASLOG#%d %s boot_ms=%lld =====\n",
		  idx, kmsg_dump_reason_str(reason),
		  ktime_to_ms(ktime_get_boottime()));

	/* 第一遍量长度（内核 log 缓冲 32MB，槽只有 slot_mb MB） */
	while (kmsg_dump_get_line(&iter, true, line, sizeof(line), &len)) {
		if (!len)
			break;
		total += len;
	}

	cap = limit - base - (loff_t)strlen(hdr);
	skip = (total > cap) ? (total - cap) : 0;

	iter = (struct kmsg_dump_iter){ };
	rc = caslog_write(bdev, base, hdr, strlen(hdr));
	if (rc) {
		pr_err("caslog#%d: hdr write failed %d\n", idx, rc);
		atomic_set(&caslog_busy, 0);
		return;
	}
	written += strlen(hdr);

	{
		loff_t consumed = 0, pos = base + (loff_t)strlen(hdr);
		size_t off;

		while (kmsg_dump_get_line(&iter, true, line, sizeof(line), &len)) {
			if (!len)
				break;
			if (consumed + (loff_t)len <= skip) {
				consumed += (loff_t)len;
				continue;
			}
			off = 0;
			if (consumed < skip) {
				off = (size_t)(skip - consumed);
				consumed = skip;
			}
			if (pos + (loff_t)(len - off) > limit)
				break;
			rc = caslog_write(bdev, pos, line + off, len - off);
			if (rc)
				break;
			pos += (loff_t)(len - off);
			written += (loff_t)(len - off);
			consumed += (loff_t)(len - off);
		}
	}

	pr_info("caslog#%d: %lld B (log %lld B, skipped %lld) @%lldMB %s\n",
		idx, written, total, skip, base >> 20, rc ? "PARTIAL" : "OK");
	atomic_set(&caslog_busy, 0);
}

static void caslog_work_fn(struct work_struct *w)
{
	struct caslog_ent *e = container_of(w, struct caslog_ent, w.work);

	pr_info("caslog#%d: tick at %ds\n", e->idx, caslog_delays[e->idx]);

	/* 20s / 40s 两份先把全部任务栈打一遍，看卡在谁身上 */
	if (caslog_delays[e->idx] == 20 || caslog_delays[e->idx] == 40) {
		show_state();
		msleep(200);
	}
	caslog_dump(e->idx, KMSG_DUMP_OOPS);
}

static void caslog_dumper_fn(struct kmsg_dumper *d, enum kmsg_dump_reason reason)
{
	/*
	 * CAS：只处理 PANIC / OOPS。SHUTDOWN 时块层已经在往下掉，
	 * sync_dirty_buffer() 会永远等下去 —— 实测 
eboot -f 卡死在
	 * kernel_restart -> kmsg_dump -> caslog_write -> sync_dirty_buffer。
	 */
	if (reason > KMSG_DUMP_OOPS)
		return;
	caslog_dump(CASLOG_PANIC_IDX, reason);
}

static int caslog_panic(struct notifier_block *nb, unsigned long ev, void *p)
{
	kmsg_dump(KMSG_DUMP_PANIC);
	return NOTIFY_DONE;
}

static struct notifier_block caslog_panic_nb = {
	.notifier_call = caslog_panic,
};

static int __init caslog_init(void)
{
	struct block_device *bdev;
	int i;

	bdev = caslog_pick();
	if (bdev)
		caslog_bank_pick(bdev);

	for (i = 0; i < CASLOG_NSLOT; i++) {
		caslog_ents[i].idx = i;
		INIT_DELAYED_WORK(&caslog_ents[i].w, caslog_work_fn);
	}

	caslog_dumper.dump = caslog_dumper_fn;
	caslog_dumper.max_reason = KMSG_DUMP_OOPS;   /* CAS：别在 shutdown 时写盘 */
	kmsg_dump_register(&caslog_dumper);
	atomic_notifier_chain_register(&panic_notifier_list, &caslog_panic_nb);

	for (i = 0; i < CASLOG_NSLOT; i++)
		schedule_delayed_work(&caslog_ents[i].w,
				      (unsigned long)caslog_delays[i] * HZ);

	pr_info("caslog: ready %s dev='%s' slot=%dMB off=%dMB nslot=%zu banks=%d\n",
		CASLOG_VERSION, caslog_dev[0] ? caslog_dev : "auto",
		caslog_slot_mb, caslog_off_mb, CASLOG_NSLOT, caslog_banks);
	return 0;
}
late_initcall(caslog_init);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("cas boot timeline logger (raw block write)");
