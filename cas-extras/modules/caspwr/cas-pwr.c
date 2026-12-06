// cas-pwr.c - CAS127/128 SPMI PMIC 直读/直写探针（pm8150l usid=5 的 ab/ibb/oledb 外设）
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/device.h>
#include <linux/platform_device.h>
#include <linux/spmi.h>
#include <linux/delay.h>
#include <linux/string.h>

static int cas_enable = 0;
module_param_named(enable, cas_enable, int, 0644);
MODULE_PARM_DESC(enable, "1 = try to enable AB/IBB/OLEDB (default 0 = read only)");

static int cas_labseq = 0;
module_param_named(labseq, cas_labseq, int, 0644);
MODULE_PARM_DESC(labseq, "1 = run full LAB(AB) bring-up: 0x49/0x40/0x41/0x46");

static int cas_absel = 0x0b;
module_param_named(absel, cas_absel, int, 0644);
MODULE_PARM_DESC(absel, "LAB voltage selector (0..15), default 0x0b");

static int cas_oledbsel = 0x0e;
module_param_named(oledbsel, cas_oledbsel, int, 0644);
MODULE_PARM_DESC(oledbsel, "OLEDB VOUT_PGM selector, default 0x0e (6.4V)");

static int cas_match_spmi(struct device *dev, const void *data)
{
	return !strcmp(dev_name(dev), "c440000.spmi");
}

static int cas_rd(struct spmi_device *sdev, u16 addr, const char *tag)
{
	u8 v = 0;
	int rc = spmi_ext_register_readl(sdev, addr, &v, 1);

	if (rc)
		pr_info("CAS127 %s rd %04x rc=%d\n", tag, addr, rc);
	else
		pr_info("CAS127 %s rd %04x = %02x\n", tag, addr, v);
	return rc ? -1 : v;
}

static int cas_wr(struct spmi_device *sdev, u16 addr, u8 val, const char *tag)
{
	int rc = spmi_ext_register_writel(sdev, addr, &val, 1);

	pr_info("CAS127 %s wr %04x = %02x rc=%d\n", tag, addr, val, rc);
	return rc;
}

static int cas_sec_wr(struct spmi_device *sdev, u16 base, u8 off, u8 val, const char *tag)
{
	int rc = cas_wr(sdev, base + 0xD0, 0xA5, tag);

	if (rc)
		return rc;
	return cas_wr(sdev, base + off, val, tag);
}

static int cas_sec_rmw(struct spmi_device *sdev, u16 base, u8 off, u8 mask, u8 val, const char *tag)
{
	u8 cur = 0;
	int rc = spmi_ext_register_readl(sdev, base + off, &cur, 1);

	if (rc) {
		pr_info("CAS127 %s rmw rd %04x rc=%d\n", tag, base + off, rc);
		return rc;
	}
	pr_info("CAS127 %s rmw pre %04x = %02x -> %02x\n", tag, base + off, cur,
		(u8)((cur & ~mask) | (val & mask)));
	return cas_sec_wr(sdev, base, off, (u8)((cur & ~mask) | (val & mask)), tag);
}

static void cas_dump(struct spmi_device *sdev, u16 base, const char *tag)
{
	static const u16 offs[] = { 0x04, 0x08, 0x40, 0x41, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4B, 0x5F };
	u8 v;
	int i, rc;

	for (i = 0; i < ARRAY_SIZE(offs); i++) {
		v = 0;
		rc = spmi_ext_register_readl(sdev, base + offs[i], &v, 1);
		if (rc)
			pr_info("CAS127 %s[%04x] ERR rc=%d\n", tag, base + offs[i], rc);
		else
			pr_info("CAS127 %s[%04x] = %02x\n", tag, base + offs[i], v);
	}
}

static void cas_poll_ok(struct spmi_device *sdev, u16 base, const char *tag)
{
	u8 v;
	int i, rc;

	for (i = 0; i < 12; i++) {
		v = 0;
		rc = spmi_ext_register_readl(sdev, base + 0x08, &v, 1);
		pr_info("CAS127 %s poll%d st=%02x rc=%d\n", tag, i, v, rc);
		if (!rc && (v & 0x80))
			break;
		msleep(2);
	}
}

static int __init cas_pwr_init(void)
{
	struct device *dev;
	struct platform_device *pdev;
	struct spmi_controller *ctrl;
	struct spmi_device *sdev;
	struct device *child;
	int rc, v;

	pr_info("CAS127 cas-pwr: init (enable=%d labseq=%d absel=0x%x oledbsel=0x%x)\n",
		cas_enable, cas_labseq, cas_absel, cas_oledbsel);

	dev = bus_find_device(&platform_bus_type, NULL, NULL, cas_match_spmi);
	if (!dev) {
		pr_err("CAS127 cas-pwr: c440000.spmi not found\n");
		return -ENODEV;
	}
	pdev = to_platform_device(dev);
	ctrl = platform_get_drvdata(pdev);
	pr_info("CAS127 cas-pwr: pdev=%s ctrl=%px nr=%d\n", dev_name(dev), ctrl, ctrl ? ctrl->nr : -1);
	if (!ctrl)
		return -ENODEV;

	child = device_find_child_by_name(&ctrl->dev, "0-05");
	if (!child) {
		pr_err("CAS127 cas-pwr: spmi child 0-05 not found\n");
		return -ENODEV;
	}
	sdev = to_spmi_device(child);
	pr_info("CAS127 cas-pwr: sdev=%s usid=%u ctrl=%px\n", dev_name(child), sdev->usid, sdev->ctrl);

	v = cas_rd(sdev, 0xdc04, "IBB");
	v = cas_rd(sdev, 0xde04, "AB");
	v = cas_rd(sdev, 0xe004, "OLEDB");

	cas_dump(sdev, 0xdc00, "IBB");
	cas_dump(sdev, 0xde00, "AB");
	cas_dump(sdev, 0xe000, "OLEDB");

	if (cas_enable) {
		pr_info("CAS127 === enable sequence start ===\n");
		/* AB (lab): voltage -> module enable */
		cas_sec_wr(sdev, 0xde00, 0x44, 0x80, "ABsel");
		cas_sec_wr(sdev, 0xde00, 0x46, 0x80, "ABen");
		msleep(5);
		cas_rd(sdev, 0xde08, "ABst");
		/* IBB */
		cas_sec_wr(sdev, 0xdc00, 0x44, 0x80, "IBBsel");
		cas_sec_wr(sdev, 0xdc00, 0x46, 0x80, "IBBen");
		msleep(10);
		cas_rd(sdev, 0xdc08, "IBBst");
		/* OLEDB */
		cas_wr(sdev, 0xe046, 0x80, "OLEDBen");
		msleep(5);
		cas_rd(sdev, 0xe045, "OLEDBrdy");
		cas_rd(sdev, 0xe008, "OLEDBst");
		pr_info("CAS127 === enable sequence done ===\n");
	}

	if (cas_labseq) {
		pr_info("CAS127 === LAB full sequence start ===\n");
		/* 1) IBB_EN_RDY: non-standalone gating bit */
		cas_sec_wr(sdev, 0xde00, 0x49, 0x80, "LABibbrdy");
		/* 2) disable SWIRE VOUT/PD programming (bits7:6 = 0) */
		cas_sec_rmw(sdev, 0xde00, 0x40, 0xc0, 0x00, "LABswp");
		/* 3) voltage selector + override */
		cas_sec_wr(sdev, 0xde00, 0x41, (u8)(0x80 | (cas_absel & 0x0f)), "LABvolt");
		/* 4) AMOLED mode */
		cas_sec_wr(sdev, 0xde00, 0x44, 0x80, "LABmode");
		/* 5) module enable */
		cas_sec_wr(sdev, 0xde00, 0x46, 0x80, "LABen");
		msleep(5);
		cas_poll_ok(sdev, 0xde00, "LAB");
		/* 6) OLEDB: VOUT_PGM -> enable */
		cas_wr(sdev, 0xe049, (u8)(cas_oledbsel & 0x1f), "OLEDBvout");
		cas_wr(sdev, 0xe046, 0x80, "OLEDBen2");
		msleep(5);
		cas_poll_ok(sdev, 0xe000, "OLEDB");
		pr_info("CAS127 === LAB full sequence done ===\n");
	}

	put_device(child);
	put_device(dev);
	return 0;
}

static void __exit cas_pwr_exit(void)
{
	pr_info("CAS127 cas-pwr: exit\n");
}

module_init(cas_pwr_init);
module_exit(cas_pwr_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("CAS127 SPMI PMIC power probe");
