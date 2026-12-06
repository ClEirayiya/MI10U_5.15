// cas-te.c — 用全局 GPIO 号采样面板 TE/ESD/RESET（f100000.pinctrl base=298）
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/gpio.h>
#include <linux/delay.h>
#include <linux/init.h>

#define CASTE_TAG "CASTE"

static int cas_n = 3000;
static int cas_step_us = 200;
module_param_named(n, cas_n, int, 0644);
module_param_named(step_us, cas_step_us, int, 0644);

/* 全局号 = 298 + pin 号 */
static int cas_te_gpio = 364;   /* GPIO_66 */
static int cas_esd_gpio = 349;  /* GPIO_51 */
static int cas_rst_gpio = 310;  /* GPIO_12 */
module_param_named(te_gpio, cas_te_gpio, int, 0644);
module_param_named(esd_gpio, cas_esd_gpio, int, 0644);
module_param_named(rst_gpio, cas_rst_gpio, int, 0644);

static void cas_sample(int gpio, const char *name, int n, int step_us, bool own)
{
	int i, v, prev = -1, trans = 0, hi = 0, lo = 0, first = -1, r;
	if (own) {
		r = gpio_request(gpio, name);
		if (r)
			pr_err(CASTE_TAG " %s gpio%d request rc=%d (continue read)\n", name, gpio, r);
		else {
			r = gpio_direction_input(gpio);
			if (r)
				pr_err(CASTE_TAG " %s gpio%d direction rc=%d\n", name, gpio, r);
		}
	}
	for (i = 0; i < n; i++) {
		v = gpio_get_value(gpio);
		if (v < 0) {
			pr_err(CASTE_TAG " %s gpio%d read err %d\n", name, gpio, v);
			break;
		}
		if (first < 0)
			first = v;
		if (prev >= 0 && v != prev)
			trans++;
		if (v) hi++; else lo++;
		prev = v;
		udelay(step_us);
	}
	pr_err(CASTE_TAG " SAMPLE %s gpio%d first=%d hi=%d lo=%d trans=%d n=%d\n",
	       name, gpio, first, hi, lo, trans, n);
	if (own)
		gpio_free(gpio);
}

static int __init cas_te_init(void)
{
	pr_err(CASTE_TAG " init begin n=%d step_us=%d\n", cas_n, cas_step_us);
	cas_sample(cas_rst_gpio, "RST", 50, 1000, false);
	cas_sample(cas_te_gpio, "TE", cas_n, cas_step_us, true);
	cas_sample(cas_esd_gpio, "ESD", 500, cas_step_us, true);
	pr_err(CASTE_TAG " init done\n");
	return 0;
}

static void __exit cas_te_exit(void)
{
	pr_err(CASTE_TAG " exit\n");
}

module_init(cas_te_init);
module_exit(cas_te_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("CAS panel GPIO sampler");
