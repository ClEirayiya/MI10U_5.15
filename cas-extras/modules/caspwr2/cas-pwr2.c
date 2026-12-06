// cas-pwr2 v2: compact single-step PM8150L (sid=5) power probing
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/platform_device.h>
#include <linux/spmi.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/string.h>

static int step = 0;
module_param(step, int, 0644);
static int absel = 0x0b;
module_param(absel, int, 0644);
static int use_sec = 0;
module_param(use_sec, int, 0644);

static struct spmi_controller *cas_ctrl;
static struct spmi_device *sdev;

static int cas_rd(u16 base, u8 off, u8 *v)
{
	return spmi_ext_register_readl(sdev, (u16)(base + off), v, 1);
}

static int cas_wr_raw(u16 base, u8 off, u8 v)
{
	return spmi_ext_register_writel(sdev, (u16)(base + off), &v, 1);
}

static int cas_wr(u16 base, u8 off, u8 v)
{
	if (!use_sec)
		return cas_wr_raw(base, off, v);
	{
		u8 code = 0xA5;
		int rc = cas_wr_raw(base, 0xD0, code);
		if (rc)
			return rc;
	}
	return cas_wr_raw(base, off, v);
}

static void cas_snap(const char *tag)
{
	u8 i08 = 0, i46 = 0, i44 = 0, a08 = 0, a46 = 0, a41 = 0, a44 = 0,
	    o08 = 0, o46 = 0, o45 = 0;

	cas_rd(0xdc00, 0x08, &i08); cas_rd(0xdc00, 0x46, &i46); cas_rd(0xdc00, 0x44, &i44);
	cas_rd(0xde00, 0x08, &a08); cas_rd(0xde00, 0x46, &a46); cas_rd(0xde00, 0x41, &a41);
	cas_rd(0xde00, 0x44, &a44);
	cas_rd(0xe000, 0x08, &o08); cas_rd(0xe000, 0x46, &o46); cas_rd(0xe000, 0x45, &o45);
	pr_info("CAS128 %s ibb08=%02x ibb46=%02x ibb44=%02x | ab08=%02x ab46=%02x ab41=%02x ab44=%02x | oledb08=%02x oledb46=%02x oledb45=%02x\n",
		tag, i08, i46, i44, a08, a46, a41, a44, o08, o46, o45);
}

static int cas_poll(const char *tag, u16 base)
{
	int i, rc = -1;
	u8 v = 0;
	for (i = 0; i < 20; i++) {
		rc = cas_rd(base, 0x08, &v);
		if (!rc && (v & 0x80)) {
			pr_info("CAS128 %s OK after %d tries st=%02x\n", tag, i, v);
			return 0;
		}
		msleep(5);
	}
	pr_info("CAS128 %s FAIL st=%02x rc=%d\n", tag, v, rc);
	return -1;
}

static int cas_match(struct device *dev, const void *data)
{
	return strcmp(dev_name(dev), "c440000.spmi") == 0;
}

static int __init cas_init(void)
{
	struct device *d;
	struct platform_device *pdev;
	struct device *child;
	int rc = 0;

	d = bus_find_device(&platform_bus_type, NULL, NULL, cas_match);
	if (!d) { pr_err("CAS128 no spmi platform dev\n"); return -ENODEV; }
	pdev = to_platform_device(d);
	cas_ctrl = platform_get_drvdata(pdev);
	if (!cas_ctrl) { pr_err("CAS128 no ctrl\n"); return -ENODEV; }
	child = device_find_child_by_name(&cas_ctrl->dev, "0-05");
	if (!child) { pr_err("CAS128 no 0-05\n"); return -ENODEV; }
	sdev = to_spmi_device(child);

	cas_snap("PRE");

	switch (step) {
	case 1: /* IBB enable only */
		rc = cas_wr(0xdc00, 0x46, 0x80);
		pr_info("CAS128 S1 ibb en wr rc=%d\n", rc); msleep(30);
		cas_poll("IBB", 0xdc00);
		break;
	case 2: /* AB enable only */
		rc = cas_wr(0xde00, 0x46, 0x80);
		pr_info("CAS128 S2 ab en wr rc=%d\n", rc); msleep(30);
		cas_poll("AB", 0xde00);
		break;
	case 3: /* AB volt then enable */
		rc = cas_wr(0xde00, 0x41, (u8)(0x80 | (absel & 0x0f)));
		pr_info("CAS128 S3 ab volt rc=%d\n", rc); msleep(10);
		rc = cas_wr(0xde00, 0x46, 0x80);
		pr_info("CAS128 S3 ab en rc=%d\n", rc); msleep(30);
		cas_poll("AB", 0xde00);
		break;
	case 4: /* AB full: mode=amoled, volt, enable */
		rc = cas_wr(0xde00, 0x44, 0x80);
		pr_info("CAS128 S4 ab mode rc=%d\n", rc); msleep(10);
		rc = cas_wr(0xde00, 0x41, (u8)(0x80 | (absel & 0x0f)));
		pr_info("CAS128 S4 ab volt rc=%d\n", rc); msleep(10);
		rc = cas_wr(0xde00, 0x46, 0x80);
		pr_info("CAS128 S4 ab en rc=%d\n", rc); msleep(30);
		cas_poll("AB", 0xde00);
		break;
	case 5: /* OLEDB enable */
		rc = cas_wr(0xe000, 0x46, 0x80);
		pr_info("CAS128 S5 oledb en rc=%d\n", rc); msleep(20);
		cas_poll("OLEDB", 0xe000);
		break;
	case 6: /* IBB amoled mode + enable */
		rc = cas_wr(0xdc00, 0x44, 0x80);
		pr_info("CAS128 S6 ibb mode rc=%d\n", rc); msleep(10);
		rc = cas_wr(0xdc00, 0x46, 0x80);
		pr_info("CAS128 S6 ibb en rc=%d\n", rc); msleep(30);
		cas_poll("IBB", 0xdc00);
		break;
	case 7: /* AB disable test */
		rc = cas_wr(0xde00, 0x46, 0x00);
		pr_info("CAS128 S7 ab dis rc=%d\n", rc); msleep(10);
		break;
	default:
		pr_info("CAS128 dump-only\n");
		break;
	}

	cas_snap("POST");
	return 0;
}

static void __exit cas_exit(void)
{
}

module_init(cas_init);
module_exit(cas_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("CAS128 compact PM8150L power probe");
