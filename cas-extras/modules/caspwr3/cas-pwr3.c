// cas-pwr3: LAB(AB) PD_CTL / LCD-mode 单步实验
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

static struct spmi_controller *cas_ctrl;
static struct spmi_device *sdev;

static int cas_rd(u16 base, u8 off, u8 *v)
{
	return spmi_ext_register_readl(sdev, (u16)(base + off), v, 1);
}
static int cas_wr(u16 base, u8 off, u8 v)
{
	return spmi_ext_register_writel(sdev, (u16)(base + off), &v, 1);
}

static void cas_snap(const char *tag)
{
	u8 a08=0,a45=0,a46=0,a47=0,a41=0,a44=0,a49=0,a40=0,a5f=0,a4c=0,a50=0,a78=0;
	cas_rd(0xde00,0x08,&a08); cas_rd(0xde00,0x45,&a45); cas_rd(0xde00,0x46,&a46);
	cas_rd(0xde00,0x47,&a47); cas_rd(0xde00,0x41,&a41); cas_rd(0xde00,0x44,&a44);
	cas_rd(0xde00,0x49,&a49); cas_rd(0xde00,0x40,&a40); cas_rd(0xde00,0x5f,&a5f);
	cas_rd(0xde00,0x4c,&a4c); cas_rd(0xde00,0x50,&a50); cas_rd(0xde00,0x78,&a78);
	pr_info("CAS129 %s LAB st=%02x rdy45=%02x en46=%02x pd47=%02x v41=%02x sel44=%02x irdy49=%02x swpg40=%02x ss5f=%02x cs4c=%02x ps50=%02x ldo78=%02x\n",
		tag,a08,a45,a46,a47,a41,a44,a49,a40,a5f,a4c,a50,a78);
}

static int cas_poll(const char *tag, u16 base)
{
	int i, rc=-1; u8 v=0;
	for (i=0;i<40;i++){
		rc=cas_rd(base,0x08,&v);
		if(!rc && (v&0x80)){ pr_info("CAS129 %s OK after %d tries st=%02x\n",tag,i,v); return 0; }
		msleep(5);
	}
	pr_info("CAS129 %s FAIL st=%02x rc=%d\n",tag,v,rc);
	return -1;
}

static int cas_match(struct device *dev, const void *data)
{ return strcmp(dev_name(dev), "c440000.spmi") == 0; }

static int __init cas_init(void)
{
	struct device *d; struct platform_device *pdev; struct device *child;
	int rc=0;

	d = bus_find_device(&platform_bus_type, NULL, NULL, cas_match);
	if(!d){pr_err("CAS129 no spmi dev\n");return -ENODEV;}
	pdev = to_platform_device(d);
	cas_ctrl = platform_get_drvdata(pdev);
	if(!cas_ctrl){pr_err("CAS129 no ctrl\n");return -ENODEV;}
	child = device_find_child_by_name(&cas_ctrl->dev,"0-05");
	if(!child){pr_err("CAS129 no 0-05\n");return -ENODEV;}
	sdev = to_spmi_device(child);
	cas_snap("PRE");

	switch(step){
	case 1:
		rc = cas_wr(0xde00,0x47,0x03); pr_info("CAS129 S1 pd47=03 rc=%d\n",rc); msleep(5);
		rc = cas_wr(0xde00,0x46,0x80); pr_info("CAS129 S1 en46=80 rc=%d\n",rc); msleep(30);
		cas_poll("LAB",0xde00); break;
	case 2:
		rc = cas_wr(0xde00,0x44,0x00); pr_info("CAS129 S2 sel44=00 rc=%d\n",rc); msleep(5);
		rc = cas_wr(0xde00,0x47,0x03); pr_info("CAS129 S2 pd47=03 rc=%d\n",rc); msleep(5);
		rc = cas_wr(0xde00,0x46,0x80); pr_info("CAS129 S2 en46=80 rc=%d\n",rc); msleep(30);
		cas_poll("LAB",0xde00); break;
	case 3:
		rc = cas_wr(0xde00,0x5f,0x02); pr_info("CAS129 S3 ss5f rc=%d\n",rc);
		rc = cas_wr(0xde00,0x4c,0x00); pr_info("CAS129 S3 cs4c rc=%d\n",rc);
		rc = cas_wr(0xde00,0x53,0x00); pr_info("CAS129 S3 rdson53 rc=%d\n",rc);
		rc = cas_wr(0xde00,0x50,0x00); pr_info("CAS129 S3 ps50 rc=%d\n",rc);
		rc = cas_wr(0xde00,0x78,0x80); pr_info("CAS129 S3 ldo78 rc=%d\n",rc);
		rc = cas_wr(0xde00,0x49,0x80); pr_info("CAS129 S3 irdy49 rc=%d\n",rc);
		rc = cas_wr(0xde00,0x47,0x03); pr_info("CAS129 S3 pd47 rc=%d\n",rc);
		rc = cas_wr(0xde00,0x41,(u8)(0x80|(absel&0x0f))); pr_info("CAS129 S3 v41 rc=%d\n",rc);
		rc = cas_wr(0xde00,0x44,0x00); pr_info("CAS129 S3 sel44 rc=%d\n",rc);
		rc = cas_wr(0xde00,0x45,0x80); pr_info("CAS129 S3 rdy45 rc=%d\n",rc); msleep(5);
		rc = cas_wr(0xde00,0x46,0x80); pr_info("CAS129 S3 en46 rc=%d\n",rc); msleep(30);
		cas_poll("LAB",0xde00); break;
	case 4:
		rc = cas_wr(0xde00,0x45,0x80); pr_info("CAS129 S4 rdy45 rc=%d\n",rc); msleep(5);
		rc = cas_wr(0xde00,0x46,0x80); pr_info("CAS129 S4 en46 rc=%d\n",rc); msleep(30);
		cas_poll("LAB",0xde00); break;
	case 5:
		rc = cas_wr(0xdc00,0x47,0x00); pr_info("CAS129 S5 ibb pd47=00 rc=%d\n",rc); msleep(5);
		rc = cas_wr(0xdc00,0x46,0x80); pr_info("CAS129 S5 ibb en rc=%d\n",rc); msleep(30);
		cas_poll("IBB",0xdc00); break;
	default:
		pr_info("CAS129 dump-only\n"); break;
	}
	cas_snap("POST");
	return 0;
}
static void __exit cas_exit(void) {}
module_init(cas_init);
module_exit(cas_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("CAS129 LAB PD_CTL / LCD mode probe");
