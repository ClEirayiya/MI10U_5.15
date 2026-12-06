// cas-gpio.c — 直接驱动 tlmm GPIO（全局号 = 298 + pin），用于 A129 面板 VCI 开关验证
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/gpio.h>
#include <linux/delay.h>
#include <linux/init.h>

#define CGPIO_TAG "CASGPIO"

static int pin = 71;
static int val = 1;
static int keep = 1;
static int read_after = 200;
module_param(pin, int, 0644);
module_param(val, int, 0644);
module_param(keep, int, 0644);
module_param(read_after, int, 0644);

static int g_gpio = -1;

static int __init casgpio_init(void)
{
	int g = 298 + pin, r, v;

	pr_err(CGPIO_TAG " init pin=%d gpio=%d val=%d keep=%d\n", pin, g, val, keep);

	/* 先做一次输入采样，记录请求前的原始电平 */
	r = gpio_request(g, "cas-gpio");
	if (r) {
		pr_err(CGPIO_TAG " request rc=%d\n", r);
		return 0;
	}
	g_gpio = g;

	r = gpio_direction_input(g);
	if (!r)
		pr_err(CGPIO_TAG " pre_input_read=%d\n", gpio_get_value(g));

	r = gpio_direction_output(g, val);
	pr_err(CGPIO_TAG " direction_output(%d) rc=%d\n", val, r);

	v = gpio_get_value(g);
	pr_err(CGPIO_TAG " readback_now=%d\n", v);

	msleep(read_after);
	v = gpio_get_value(g);
	pr_err(CGPIO_TAG " readback_after_%dms=%d\n", read_after, v);

	if (!keep) {
		gpio_free(g);
		g_gpio = -1;
		pr_err(CGPIO_TAG " freed\n");
	}
	pr_err(CGPIO_TAG " init done\n");
	return 0;
}

static void __exit casgpio_exit(void)
{
	if (g_gpio >= 0) {
		gpio_free(g_gpio);
		pr_err(CGPIO_TAG " exit freed %d\n", g_gpio);
	}
}

module_init(casgpio_init);
module_exit(casgpio_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("CAS tlmm GPIO driver");
