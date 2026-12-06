// SPDX-License-Identifier: GPL-2.0
/*
 * Xiaomi "j1s" 42 02 0a AMOLED panel driver (1080x2340, 4-lane DSI, cmd mode)
 *
 * 这块面板原厂是带 DSC 跑的（qcom,compression-mode = "dsc"，8bpp / 10bpc /
 * slice 540x12）。5.15 的 msm 完全没有 DSC 栈（dsi_host.c 里 "dsc" 出现 0 次，
 * disp/dpu1 也没有 dpu_hw_dsc.c，主线 5.17 才加），所以本驱动走 24bpp 非压缩链路：
 *
 *   像素率  1112 x 2356 x 60 = 157,192,320 Hz
 *   带宽    157.19 MHz x 24bpp = 3.77 Gbps  <  4 lane x 1.106 GHz = 4.424 Gbps  ✓
 *
 * 因此初始化序列里跳过两条 DSC 命令（0x90 使能 / 0x93 配置），见 panel-j1s-cmds.h。
 *
 * msm 侧关键点（drivers/gpu/drm/msm/dsi/）：
 *   - dsi_host_parse_dt() 需要 dsi0 的 port@1 有 endpoint，且 remote-endpoint
 *     指向本驱动的 panel 节点，否则 msm_dsi_host_get_panel() 拿不到 panel，
 *     msm_dsi_manager_connector_init() 直接 -ENODEV，整条 DRM 链 bind 失败。
 *   - 本驱动必须注册成 mipi_dsi_driver（panel 节点是 dsi0 的子节点，带 reg=<0>），
 *     这样 of_drm_find_panel() 才能按 of_node 找到我们。
 *   - dsi_mgr_bridge_pre_enable() 的顺序是「先 host power_on，再 drm_panel_prepare」，
 *     所以 prepare() 里可以正常发 DCS 命令。
 *
 * 命令包格式（与原厂 DT 里的 qcom,mdss-dsi-on-command 一致）：
 *   <dtype> <last> <vc> <ack> <wait> <len_hi> <len_lo> <payload...>
 * 其中 dtype 就是 DSI 包类型（0x05 / 0x15 / 0x39），wait 单位毫秒。
 * msm 的 dsi_cmd_dma_add() 调 mipi_dsi_create_packet(&packet, msg)，
 * 而 mipi_dsi_create_packet() 正是用 msg->type 当 DSI 数据类型 —— 完全对得上。
 */

#include <linux/backlight.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/regulator/consumer.h>

#include <drm/drm_connector.h>
#include <drm/drm_mipi_dsi.h>
#include <drm/drm_modes.h>
#include <drm/drm_panel.h>
#include <video/mipi_display.h>

#include "panel-j1s-cmds.h"

/*
 * mode->clock 的取法（W115 修正）：
 *   msm 的 dsi_calc_pclk() 用
 *       pixel_clk_rate = mode->clock * 1000
 *       byte_clk_rate  = pixel_clk_rate * bpp / (8 * lanes)
 *       bit_clk_rate   = byte_clk_rate * 8
 *   面板刷新率 = pixel_clk_rate / (htotal * vtotal)。
 *
 *   W112-W114 按「原厂 qcom,mdss-dsi-panel-clockrate = 1,106,000,000」
 *   反解成 184,333 kHz —— 但那是 **DSC 8bpp** 下的 bit clock。
 *   我们走非 DSC 24bpp，于是 pixel clock 被推到 184.33 MHz，
 *   刷新率 = 184333000 / (1112*2356) = 70.4 Hz，面板等的是 60 Hz → 不锁。
 *
 *   正确的 60 Hz：
 *       pixel = 1112 * 2356 * 60 = 157,192,320 Hz  -> clock = 157192 kHz
 *       byte  = 157192320 * 24 / 32 = 117,894,240
 *       bit   = byte * 8 = 943,153,920（4 lane 完全够）
 */
#define J1S_PIXEL_CLOCK_KHZ	157192

/* 原厂 timing@1（120 Hz 那组，porch 小）：1080x2340 @ 60 Hz */
#define J1S_HFP		16
#define J1S_HBP		8
#define J1S_HPW		8
#define J1S_VBP		8
#define J1S_VFP		4
#define J1S_VPW		4

/* 原厂 qcom,mdss-dsi-bl-max-level = 0xFFF */
#define J1S_BL_MAX	0x0fff

/*
 * CAS A96：把时序/模式做成模块参数，配合 /data/panel.cfg 在开机时选择，
 * 换一种时序只要改一个文本文件 + 重启，不用重编模块、不用刷机。
 * 默认值 = 原厂 dtbo timing@0（vbp 560 / vfp 600 / vpw 32）。
 */
/* CAS116: the vendor j1s panel is a dsi_cmd_mode panel (all three stock
 * DTSI files say panel-type = "dsi_cmd_mode"), and the DPU cmd encoder path
 * (tearcheck + CTL_START handshake) is the only path the vendor ever used.
 * Default back to cmd mode; "mode=0" on the module param still selects the
 * old video-burst path for A/B testing.
 */
static int p_mode	= 0;		/* CAS124: 0=video-burst, 1=cmd */
static int p_hfp	= 16;
static int p_hbp	= 8;
static int p_hpw	= 8;
static int p_vfp	= 4;
static int p_vbp	= 8;
static int p_vpw	= 4;
static int p_clock	= 157192;	/* kHz，p_fps>0 时被忽略 */
static int p_fps	= 0;		/* >0：由 fps 反算 clock */
static int p_readid	= 0;		/* CAS129: 默认不读回（CAS128 实测 readid=1 会让开机 58 条全部 -110） */
static int p_skip_oncmds;		/* CAS28: skip the on-command table in prepare() */
static int p_oncmds_in_enable;		/* CAS28: (re)send the on-command table in enable() */
/* CAS126: enable() 阶段的 0x51/0x53 在 video 引擎启动后必然 -110（实测），
 * 亮度已由 prepare 末尾的 0x53/0x51 设置，这里默认不再重复。
 */
static int p_enable_bl;
/* CAS129: DSC 两条（0x90 使能 / 0x93 PPS）现场 A/B 开关。
 * 1（默认）= 不发，面板按非压缩 24bpp 收数据，先验证能否扫描；
 * 0       = 发，面板进 DSC 解码，但我们的 DSI 不发压缩流（画面会是噪声，仅诊断用）。
 */
static int p_skip_dsc	= 0;	/* CAS130: default SEND DSC 0x90/0x93 - A129 实测这两条让面板 TE 开始跳变 */
/* CAS129: 0x35 set_tear_on 是面板启动 TE 输出的开关，默认必须发（历史上被当 cmd-mode 专属跳过）。 */
static int p_tear_on	= 1;
/* CAS131: 0x90 的 payload 现场可调（1=DSC on，0=DSC off 但 PPS 仍发）。 */
static int p_dsc_val	= 1;
/* CAS131: 跳过 j1s_reset 硬复位（验证「二次复位清掉 ABL 初始化」假说）。 */
static int p_skip_reset;
/* CAS131: 每条 on-command 前后打印索引/耗时，定位慢命令。 */
static int p_trace_cmds;
module_param_named(mode, p_mode, int, 0644);
module_param_named(hfp, p_hfp, int, 0644);
module_param_named(hbp, p_hbp, int, 0644);
module_param_named(hpw, p_hpw, int, 0644);
module_param_named(vfp, p_vfp, int, 0644);
module_param_named(vbp, p_vbp, int, 0644);
module_param_named(vpw, p_vpw, int, 0644);
module_param_named(clock, p_clock, int, 0644);
module_param_named(fps, p_fps, int, 0644);
module_param_named(readid, p_readid, int, 0644);
module_param_named(skiponcmds, p_skip_oncmds, int, 0644);
module_param_named(oncmdsinenable, p_oncmds_in_enable, int, 0644);
module_param_named(enablebl, p_enable_bl, int, 0644);
module_param_named(skipdsc, p_skip_dsc, int, 0644);
module_param_named(tearon, p_tear_on, int, 0644);
module_param_named(dscval, p_dsc_val, int, 0644);
module_param_named(skipreset, p_skip_reset, int, 0644);
module_param_named(tracecmds, p_trace_cmds, int, 0644);

struct j1s_panel {
	struct drm_panel panel;
	struct mipi_dsi_device *dsi;
	struct gpio_desc *reset_gpio;
	/* CAS128: vddio / vci / dvdd 三路 */
	struct regulator_bulk_data supplies[3];
	int num_supplies;
	bool prepared;
};

static inline struct j1s_panel *to_j1s(struct drm_panel *panel)
{
	return container_of(panel, struct j1s_panel, panel);
}

static struct drm_display_mode j1s_mode = {
	.clock		= J1S_PIXEL_CLOCK_KHZ,
	.hdisplay	= 1080,
	.hsync_start	= 1080 + J1S_HFP,
	.hsync_end	= 1080 + J1S_HFP + J1S_HPW,
	.htotal		= 1080 + J1S_HFP + J1S_HPW + J1S_HBP,
	.vdisplay	= 2340,
	.vsync_start	= 2340 + J1S_VFP,
	.vsync_end	= 2340 + J1S_VFP + J1S_VPW,
	.vtotal		= 2340 + J1S_VFP + J1S_VPW + J1S_VBP,
	.width_mm	= 71,
	.height_mm	= 154,
	.type		= DRM_MODE_TYPE_DRIVER | DRM_MODE_TYPE_PREFERRED,
};

static void j1s_build_mode(void)
{
	int htotal = 1080 + p_hfp + p_hpw + p_hbp;
	int vtotal = 2340 + p_vfp + p_vpw + p_vbp;
	int hz, hz100;

	j1s_mode.hsync_start	= 1080 + p_hfp;
	j1s_mode.hsync_end	= 1080 + p_hfp + p_hpw;
	j1s_mode.htotal		= htotal;
	j1s_mode.vsync_start	= 2340 + p_vfp;
	j1s_mode.vsync_end	= 2340 + p_vfp + p_vpw;
	j1s_mode.vtotal		= vtotal;

	if (p_fps > 0)
		j1s_mode.clock = (int)(((long long)htotal * vtotal * p_fps) / 1000);
	else
		j1s_mode.clock = p_clock;

	hz100 = (int)(((long long)j1s_mode.clock * 100000) / htotal / vtotal);
	hz = hz100 / 100;
	pr_info("j1s: mode 1080x2340 clock=%d kHz h %d/%d/%d v %d/%d/%d → %d.%02d Hz\n",
		j1s_mode.clock, p_hfp, p_hpw, p_hbp, p_vfp, p_vpw, p_vbp,
		hz, hz100 % 100);
}

/*
 * 直接调 host->ops->transfer()：mipi_dsi_device_transfer() 在 drm_mipi_dsi.c 里是
 * static，而我们需要自己指定 dtype（0x05 / 0x15 / 0x39）。
 */
static ssize_t j1s_xfer(struct mipi_dsi_device *dsi, u8 dtype,
			const u8 *payload, u16 len, u32 flags)
{
	struct mipi_dsi_msg msg = {
		.channel	= dsi->channel,
		.type		= dtype,
		.tx_buf		= payload,
		.tx_len		= len,
		.flags		= flags,
	};

	return dsi->host->ops->transfer(dsi->host, &msg);
}

static int j1s_send_cmds(struct mipi_dsi_device *dsi, const u8 *buf, size_t buflen,
			 const char *what, u32 flags)
{
	size_t i = 0;
	int n = 0, skipped = 0;
	bool video = !!(dsi->mode_flags & MIPI_DSI_MODE_VIDEO);

	if (flags & MIPI_DSI_MSG_USE_LPM)
		pr_info("CAS120 j1s: %s start flags=0x%x\n", what, flags);

	while (i + 7 <= buflen) {
		u8 dtype = buf[i + 0];
		u8 wait  = buf[i + 4];
		u16 len  = ((u16)buf[i + 5] << 8) | buf[i + 6];
		const u8 *payload = buf + i + 7;
		ssize_t ret;

		if (i + 7 + len > buflen) {
			pr_err("j1s: %s 第 %d 条 payload 越界\n", what, n + 1);
			return -EINVAL;
		}

		/*
		 * video 模式下这两条 cmd-mode 专属命令必须跳过：
		 *   0x2C write_memory_start —— 会让面板进入「等主机推帧」的 cmd 模式
		 *   0x35 set_tear_on        —— TE 输出，video 模式没有意义
		 * 留着它们会把面板拽回 cmd 模式，video 流就没人接了。
		 */
		/* CAS129：0x2C 仍只在 video 模式跳过（它会让面板进等主机推帧态）；
		 * 0x35 set_tear_on 不再跳过 —— 它是面板启动 TE 扫描的开关，
		 * 历史「TE 恒 0」的头号嫌疑就是这两行把 0x35 吞了。
		 */
		if (video && len >= 1 && payload[0] == MIPI_DCS_WRITE_MEMORY_START) {
			skipped++;
			i += 7 + len;
			continue;
		}
		/* CAS129：DSC 两条按 p_skip_dsc 现场切换（默认不发）。 */
		if (p_skip_dsc && len >= 1 &&
		    (payload[0] == 0x90 || payload[0] == 0x93)) {
			skipped++;
			i += 7 + len;
			continue;
		}
		/* CAS129：0x35 关掉用的逃生开关（tearon=0）。 */
		if (!p_tear_on && len >= 1 &&
		    payload[0] == MIPI_DCS_SET_TEAR_ON) {
			skipped++;
			i += 7 + len;
			continue;
		}

		/* CAS131: 0x90 的 payload 现场可调（默认 1）。 */
		if (len >= 2 && payload[0] == 0x90) {
			u8 tmp[8];
			if (len > sizeof(tmp))
				len = sizeof(tmp);
			memcpy(tmp, payload, len);
			tmp[1] = (u8)(p_dsc_val & 1);
			if (p_trace_cmds)
				pr_info("CAS131 cmd #%d dtype=0x%02x dsc=%d len=%u\n",
					n + 1, dtype, tmp[1], len);
			ret = j1s_xfer(dsi, dtype, tmp, len, flags);
			if (ret < 0) {
				pr_err("j1s: %s 第 %d 条失败 dtype=0x%02x len=%u: %zd\n",
				       what, n + 1, dtype, len, ret);
				return ret;
			}
			if (wait)
				msleep(wait);
			n++;
			i += 7 + len;
			continue;
		}

		ret = j1s_xfer(dsi, dtype, payload, len, flags);
		if (ret < 0) {
			pr_err("j1s: %s 第 %d 条失败 dtype=0x%02x len=%u: %zd\n",
			       what, n + 1, dtype, len, ret);
			return ret;
		}

		if (wait)
			msleep(wait);

		n++;
		i += 7 + len;
	}

	pr_info("j1s: %s 回放完成，共 %d 条（跳过 %d 条 cmd-mode 专属）\n",
		what, n, skipped);
	return 0;
}

static int j1s_reset(struct j1s_panel *ctx)
{
	if (!ctx->reset_gpio)
		return 0;

	/* 原厂 qcom,mdss-dsi-reset-sequence = <1 1 0 1 1 10>：(电平, 延时ms) 三组 */
	gpiod_set_value_cansleep(ctx->reset_gpio, 1);
	msleep(1);
	gpiod_set_value_cansleep(ctx->reset_gpio, 0);
	msleep(1);
	gpiod_set_value_cansleep(ctx->reset_gpio, 1);
	msleep(10);

	return 0;
}

static int j1s_set_brightness(struct j1s_panel *ctx, u16 level)
{
	/* 原厂序列里就是 5 字节长包：51 00 00 00 00（这里是 51 00 00 0F FF） */
	u8 buf[5] = { MIPI_DCS_SET_DISPLAY_BRIGHTNESS,
		      0x00, 0x00, (level >> 8) & 0xff, level & 0xff };
	ssize_t ret;

	ret = j1s_xfer(ctx->dsi, MIPI_DSI_DCS_LONG_WRITE, buf, sizeof(buf), 0);
	if (ret < 0)
		pr_warn("j1s: 设置亮度 0x%04x 失败: %zd\n", level, ret);

	return ret < 0 ? ret : 0;
}

static void j1s_read_id(struct mipi_dsi_device *dsi)
{
	u8 cmd, val[4];
	struct mipi_dsi_msg msg;
	ssize_t ret;

	/* 0x0A get_power_mode：1 字节；0x04 get_display_id：3 字节 */
	cmd = MIPI_DCS_GET_POWER_MODE;
	memset(val, 0, sizeof(val));
	memset(&msg, 0, sizeof(msg));
	msg.channel	= dsi->channel;
	msg.type	= MIPI_DSI_DCS_READ;
	msg.tx_buf	= &cmd;
	msg.tx_len	= 1;
	msg.rx_buf	= val;
	msg.rx_len	= 1;
	ret = dsi->host->ops->transfer(dsi->host, &msg);
	pr_info("j1s: DCS 0x0A ret=%zd val=0x%02x\n", ret, val[0]);

	cmd = MIPI_DCS_GET_DISPLAY_ID;
	memset(val, 0, sizeof(val));
	msg.tx_buf	= &cmd;
	msg.tx_len	= 1;
	msg.rx_buf	= val;
	msg.rx_len	= 3;
	ret = dsi->host->ops->transfer(dsi->host, &msg);
	pr_info("j1s: DCS 0x04 ret=%zd id=%02x %02x %02x\n",
		ret, val[0], val[1], val[2]);
}

static int j1s_prepare(struct drm_panel *panel)
{
	struct j1s_panel *ctx = to_j1s(panel);
	int ret;

	if (ctx->prepared)
		return 0;

	pr_info("j1s: prepare 开始（%d 路电源）\n", ctx->num_supplies);
	pr_info("CAS130 j1s: skipdsc=%d tearon=%d readid=%d\n",
		p_skip_dsc, p_tear_on, p_readid);
	pr_info("CAS131 j1s: dscval=%d skipreset=%d tracecmds=%d\n",
		p_dsc_val, p_skip_reset, p_trace_cmds);

	if (ctx->num_supplies) {
		ret = regulator_bulk_enable(ctx->num_supplies, ctx->supplies);
		if (ret) {
			pr_err("j1s: 开电源失败: %d\n", ret);
			return ret;
		}
	}

	if (p_skip_reset)
		pr_info("CAS131 j1s: 跳过硬复位（skipreset=1）\n");
	else
		j1s_reset(ctx);

	if (p_readid)
		j1s_read_id(ctx->dsi);

	if (p_skip_oncmds) {
		pr_info("j1s: prepare 跳过 on-command（CAS28 skiponcmds=1）\n");
	} else {
		/* The CAS stock ON command set uses dsi_lp_mode. */
		ret = j1s_send_cmds(ctx->dsi, j1s_on_cmds, J1S_ON_CMDS_LEN,
				    "on-command", MIPI_DSI_MSG_USE_LPM);
		if (ret)
			pr_warn("j1s: on-command 失败 %d（不阻断，面板可能已由 ABL 初始化）\n", ret);
	}

	/* CAS126: 表尾 0x53/0x51 之后留一点时间让面板锁存亮度。 */
	msleep(30);
	ctx->prepared = true;
	pr_info("CAS126 j1s: prepare 完成，亮度已在 0x29 之后下发（0x0fff）\n");

	return 0;
}

static int j1s_unprepare(struct drm_panel *panel)
{
	struct j1s_panel *ctx = to_j1s(panel);

	if (!ctx->prepared)
		return 0;

	j1s_send_cmds(ctx->dsi, j1s_off_cmds, J1S_OFF_CMDS_LEN, "off-command", 0);

	if (ctx->reset_gpio)
		gpiod_set_value_cansleep(ctx->reset_gpio, 0);

	if (ctx->num_supplies)
		regulator_bulk_disable(ctx->num_supplies, ctx->supplies);

	ctx->prepared = false;

	return 0;
}

static int j1s_enable(struct drm_panel *panel)
{
	struct j1s_panel *ctx = to_j1s(panel);
	/* 原厂 #53：53 20 —— BCTRL + 背光使能 */
	const u8 ctrl_display[2] = { MIPI_DCS_WRITE_CONTROL_DISPLAY, 0x20 };

	if (p_oncmds_in_enable) {
		int ret = j1s_send_cmds(ctx->dsi, j1s_on_cmds, J1S_ON_CMDS_LEN,
					"on-command@enable", MIPI_DSI_MSG_USE_LPM);
		pr_info("j1s: enable 阶段补发 on-command ret=%d\n", ret);
	}

	if (p_enable_bl) {
		j1s_set_brightness(ctx, J1S_BL_MAX);
		j1s_xfer(ctx->dsi, MIPI_DSI_DCS_SHORT_WRITE_PARAM, ctrl_display, 2, 0);
	}

	pr_info("j1s: enable（亮度 0x%04x）\n", J1S_BL_MAX);

	return 0;
}

static int j1s_disable(struct drm_panel *panel)
{
	struct j1s_panel *ctx = to_j1s(panel);
	const u8 display_off = MIPI_DCS_SET_DISPLAY_OFF;	/* 0x28 */

	j1s_xfer(ctx->dsi, MIPI_DSI_DCS_SHORT_WRITE, &display_off, 1, 0);

	return 0;
}

static int j1s_get_modes(struct drm_panel *panel,
			 struct drm_connector *connector)
{
	struct drm_display_mode *mode;

	mode = drm_mode_duplicate(connector->dev, &j1s_mode);
	if (!mode)
		return -ENOMEM;

	drm_mode_set_name(mode);
	mode->type = DRM_MODE_TYPE_DRIVER | DRM_MODE_TYPE_PREFERRED;
	drm_mode_probed_add(connector, mode);

	connector->display_info.width_mm = j1s_mode.width_mm;
	connector->display_info.height_mm = j1s_mode.height_mm;
	connector->display_info.bpc = 8;

	return 1;
}

static const struct drm_panel_funcs j1s_panel_funcs = {
	.prepare	= j1s_prepare,
	.unprepare	= j1s_unprepare,
	.enable		= j1s_enable,
	.disable	= j1s_disable,
	.get_modes	= j1s_get_modes,
};

static int j1s_get_supplies(struct j1s_panel *ctx)
{
	static const char * const names[] = { "vddio", "vci", "dvdd" };
	struct device *dev = &ctx->dsi->dev;
	int i, n = 0;

	/* 全部按可选处理：这台机器的 PMIC 还没 probe 上来（SPMI 挂了），
	 * 面板轨只能靠 ABL 留下的状态，驱动不该因为拿不到 regulator 就失败。 */
	for (i = 0; i < ARRAY_SIZE(names); i++) {
		struct regulator *r = devm_regulator_get_optional(dev, names[i]);

		if (IS_ERR(r)) {
			pr_info("j1s: 电源 %s 不可用（%ld），跳过\n", names[i], PTR_ERR(r));
			continue;
		}
		ctx->supplies[n].supply = names[i];
		ctx->supplies[n].consumer = r;
		n++;
	}

	ctx->num_supplies = n;
	return 0;
}

static int j1s_probe(struct mipi_dsi_device *dsi)
{
	struct device *dev = &dsi->dev;
	struct j1s_panel *ctx;
	int ret;

	ctx = devm_kzalloc(dev, sizeof(*ctx), GFP_KERNEL);
	if (!ctx)
		return -ENOMEM;

	ctx->dsi = dsi;
	j1s_get_supplies(ctx);

	ctx->reset_gpio = devm_gpiod_get_optional(dev, "reset", GPIOD_OUT_LOW);
	if (IS_ERR(ctx->reset_gpio)) {
		ret = PTR_ERR(ctx->reset_gpio);
		pr_err("j1s: 拿 reset-gpios 失败: %d\n", ret);
		return ret;
	}
	if (!ctx->reset_gpio)
		pr_warn("j1s: 没有 reset-gpios，跳过硬件复位\n");

	drm_panel_init(&ctx->panel, dev, &j1s_panel_funcs, DRM_MODE_CONNECTOR_DSI);

	drm_panel_add(&ctx->panel);	/* 5.15 返回 void */

	dev_set_drvdata(dev, ctx);

	/*
	 * 原厂是 dsi_cmd_mode / burst_mode。
	 *
	 * 但 5.15 的 DPU cmd mode 需要 PP_DONE + CTL_START 两级握手（dpu_encoder_phys_cmd），
	 * 实测在 sm8250 上 CTL_START 中断永远不来（kickoff timeout / frame done timeout /
	 * DSI MDP FIFO underflow status=0xc），屏幕只能闪一下就黑。
	 *
	 * 所以默认走 video burst mode（dpu_encoder_phys_vid），它没有 TE / tearcheck /
	 * autorefresh / kickoff 那套握手，是上游最成熟的路径。
	 *
	 * 想在 DT 里切回 cmd mode：给 panel 节点加 `cas,cmd-mode;` 即可，
	 * 不用重编内核（只重打 dtb + boot.img，约 1 分钟）。
	 */
	j1s_build_mode();
	pr_info("CAS124 j1s: request %s mode (0=video-burst 1=cmd), cmd route retired\n",
		p_mode == 0 ? "video-burst" : (p_mode == 1 ? "cmd" : "dt"));
	if (p_mode == 1)
		dsi->mode_flags = 0;		/* cmd mode */
	else if (p_mode == 0)
		dsi->mode_flags = MIPI_DSI_MODE_VIDEO | MIPI_DSI_MODE_VIDEO_BURST;
	else if (device_property_read_bool(dev, "cas,cmd-mode") ||
		 device_property_read_bool(dev, "cas,cmd-mode-force"))
		dsi->mode_flags = 0;
	else
		dsi->mode_flags = MIPI_DSI_MODE_VIDEO | MIPI_DSI_MODE_VIDEO_BURST;
	dsi->format = MIPI_DSI_FMT_RGB888;	/* 24bpp 非压缩 */
	dsi->lanes = 4;

	ret = mipi_dsi_attach(dsi);
	if (ret) {
		pr_err("j1s: mipi_dsi_attach 失败: %d\n", ret);
		drm_panel_remove(&ctx->panel);
		return ret;
	}

	pr_info("j1s: probe OK（1080x2340, clock=%d kHz, 4 lane, %s mode, %d 路电源）\n",
		j1s_mode.clock,
		dsi->mode_flags ? "video-burst" : "cmd",
		ctx->num_supplies);

	return 0;
}

static int j1s_remove(struct mipi_dsi_device *dsi)
{
	struct j1s_panel *ctx = dev_get_drvdata(&dsi->dev);

	mipi_dsi_detach(dsi);
	drm_panel_remove(&ctx->panel);

	return 0;
}

static const struct of_device_id j1s_of_match[] = {
	{ .compatible = "cas,j1s-42-02-0a" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, j1s_of_match);

static struct mipi_dsi_driver j1s_driver = {
	.probe	= j1s_probe,
	.remove	= j1s_remove,
	.driver = {
		.name		= "panel-j1s",
		.of_match_table	= j1s_of_match,
	},
};
module_mipi_dsi_driver(j1s_driver);

MODULE_AUTHOR("cas");
MODULE_DESCRIPTION("Xiaomi j1s 42 02 0a AMOLED panel (1080x2340)");
MODULE_LICENSE("GPL v2");
