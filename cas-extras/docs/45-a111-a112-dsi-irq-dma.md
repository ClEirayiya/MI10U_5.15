# A111 / A112：DSI 中断取证 + 命令 DMA 卡死的厂商路径移植

> 生成日期：2026-12-03 13:20（Asia/Shanghai）
> 适用：`E:/cas-linux/work/out/boot-A111-cas111.img` / `boot-A112-cas112.img`
> 目标板：cas / SM8250（kona），自编内核 5.15.195（`/home/cas/anyhmos/ack515`）+ 原厂 Android 13 用户态

## 1. 问题陈述

现象链（A96 起稳定复现）：

```
j1s: mode 1080x2340 clock=157192 kHz h 16/8/8 v 600/32/560 -> 40.02 Hz   (A107 后已改 60.0 Hz)
j1s: DCS 0x0A ret=-110 val=0x00
on-command 第 1 条失败 dtype=0x39 len=5: -110
dsi_cmds2buf_tx: cmd dma tx failed, type=0x6, data0=0xa, len=4, ret=-110
dsi_mgr_bridge_pre_enable: prepare panel 0 failed, -110
[drm:dpu error]vblank timeout / enc31 frame done timeout
```

寄存器静息值（A96 实测，物理 = 0xae94000 + 4 + reg）：

| 寄存器 | mainline 偏移 | 物理地址 | 实测值 | 解读 |
| --- | --- | --- | --- | --- |
| `DSI_6G_HW_VERSION` | 0x00 | 0xae94000 | `0x20040000` | 6G / V2_4_0 |
| `DSI_CTRL` | 0x00 | 0xae94004 | `0x0` | 失败后 power_off 清零 |
| `DSI_DMA_LEN` | 0x48 | 0xae9404c | `0xc` | 长度已写入 |
| `DSI_TRIG_DMA` | 0x8c | 0xae94090 | `0x1` | **写 1 后硬件从未消费** |
| `DSI_TRIG_CTRL` | 0x80 | 0xae94084 | `0x80001004` | TE + BLOCK + DMA_TRIGGER=SW |
| `DSI_INTR_CTRL` | 0x10c | 0xae94110 | `0xaa20aa00` | 中断使能位图 |
| `DSI_CLK_STATUS` | 0x11c | 0xae94120 | `0x343` | **只有 AON 时钟在跑** |
| `MDSS HW_INTR_STATUS` | — | 0xae00010 | `0x10` | DSI0 位常挂 |

`DSI_CLK_STATUS = 0x343` 逐位拆开：`0x1`(AON_AHBM_HCLK) + `0x2`(DYN_AHBM_HCLK) + `0x40`(AON_BYTECLK) + `0x100`(AON_ESCCLK) + `0x200`(AON_PCLK)。
缺少 `0x20`(DYN_DSICLK) / `0x80`(DYN_BYTECLK) / `0x400`(DYN_PCLK) / `0x2000`(CMD_PCLK) / `0x4000`(VID_PCLK) —— **像素与字节时钟域根本没启动**。命令 DMA 要在该域里排空 FIFO，域停着就永远是 `TRIG_DMA=1` 不被消费。

## 2. 已排除的假设（勿重复验证）

| # | 假设 | 判定依据 |
| --- | --- | --- |
| 1 | MDSS 顶层有中断使能寄存器（0xae00014） | `dpu_hwio.h` 只有 `INTR_EN 0x010`（MDP 空间内偏移）；vendor/ksrc 全树无 MDSS 顶层 EN/CLEAR；写 0xae00014=0xffffffff 无任何变化 |
| 2 | 父中断（GIC SPI83）未使能 | `irq_set_chained_handler_and_data()` 内部 `irq_activate_and_startup()→irq_enable()→gic_unmask_irq()`；`GICD_ISENABLER3` 已含 bit19 |
| 3 | `dpu_mdss_enable()` 缺中断使能写 | chained irqchip 只维护 `enabled_mask` 位图是上游标准做法；`mdp5_mdss.c` 同构 |
| 4 | 面板供电不足 | 四路 regulator 全绑（vdda 1200 mV / vdds 880 mV / vci 3008 mV / vddio 1800 mV） |
| 5 | PLL 没锁 | `dsi0vco_clk 943,151,953` / `dsi0_phy_pll_out_dsiclk 157,191,992` / `byteclk 117,893,994` 全对 |
| 6 | `TRIG_CTRL` 默认值错 | 上游 gki 5.15 默认就是 `TE|MDP_NONE|SW|STREAM|BLOCK` = `0x80001004`，与实测一致 |
| 7 | `CMD_DMA_CTRL` 的 `FROM_FRAME_BUFFER` 是污染 | 上游 5.15 `dsi_ctrl_config()` 原版就写 `FROM_FRAME_BUFFER|LOW_POWER` |
| 8 | video 模式 VID+CMD 双引擎是 bug | 上游 `msm_dsi_host_xfer_prepare()` 同样无条件 OR `CMD_MODE_EN|ENABLE` |
| 9 | `dsi_sw_reset()` 少 force-clock 只是风格差异 | vendor `dsi_ctrl_hw_cmn_soft_reset()` 明确 force 全部时钟分支后才打 RESET 脉冲（见 §3） |

## 3. vendor `dsi_ctrl_hw_cmn_soft_reset()` 原文（A112 移植依据）

```c
/* ksrc/techpack/display/msm/dsi/dsi_ctrl_hw_cmn.c:174 */
#define DSI_CTRL_DYNAMIC_FORCE_ON (0x23F | BIT(8) | BIT(9) | BIT(11) | BIT(21))

static void dsi_ctrl_hw_cmn_soft_reset(struct dsi_ctrl_hw *ctrl)
{
	u32 reg_ctrl = DSI_R32(ctrl, DSI_CTRL);
	u32 reg;

	DSI_W32(ctrl, DSI_CTRL, reg_ctrl & ~0x7);   /* 清 ENABLE/VID_MODE_EN/CMD_MODE_EN */
	wmb();
	reg = DSI_R32(ctrl, DSI_CLK_CTRL);
	DSI_W32(ctrl, DSI_CLK_CTRL, reg | DSI_CTRL_DYNAMIC_FORCE_ON);
	wmb();
	DSI_W32(ctrl, DSI_SOFT_RESET, 0x1);
	udelay(1);
	DSI_W32(ctrl, DSI_SOFT_RESET, 0x0);
	DSI_W32(ctrl, DSI_CLK_CTRL, reg);            /* 还原时钟 */
	wmb();
	DSI_W32(ctrl, DSI_CTRL, reg_ctrl);           /* 还原 CTRL */
	wmb();
}
```

mainline `dsi_sw_reset()` 只做 `CLK_CTRL = 0x23F` → `RESET=1` → `msleep(20)` → `RESET=0`，**既不动 `DSI_CTRL`，也不 force `DYNAMIC_FORCE_ON`**。如果 ABL 留下的 `DYN_BYTECLK/DYN_PCLK` 是停的，这次复位就打在停摆的时钟域里，复位可能根本没落到 DSI 核。

## 4. vendor 命令 FIFO 复位（A112 第二处移植）

```c
/* ksrc/techpack/display/msm/dsi/dsi_ctrl_hw_cmn.c:760 */
static void dsi_ctrl_hw_cmn_reset_cmd_fifo(struct dsi_ctrl_hw *ctrl)
{
	DSI_W32(ctrl, DSI_TEST_PATTERN_GEN_CTRL, 0x0);
	DSI_W32(ctrl, DSI_TPG_DMA_FIFO_RESET, 0x1);
	udelay(1);
	DSI_W32(ctrl, DSI_TPG_DMA_FIFO_RESET, 0x0);
}
```

调用点：`dsi_kickoff_msg_tx()`（`dsi_ctrl.c:1308`）每次命令完成后必调，非 embedded 且 ver<2.4 才额外 soft_reset。

寄存器编号：vendor `DSI_TPG_DMA_FIFO_RESET 0x01EC` → mainline 编号 `0x1E8`（physical − base − 4）。`DSI_TEST_PATTERN_GEN_CTRL` mainline `0x158` → 物理 `0xae9415C` = vendor `0x15C`，一致。

## 5. A111 补丁清单（内核中断取证，10 锚点）

| tag | 文件 | 内容 |
| --- | --- | --- |
| A1 | `dsi_host.c` | `dsi_host_irq()` 加 `CAS111 dsi_isr #%d: isr=%08x id=%d`（前 40 次 + 每 1024 次） |
| A2 | `dsi_host.c` | `dsi_intr_ctrl()` 写后回读 `CAS111 intr_ctrl #%d: mask=%08x en=%d wr=%08x rb=%08x`（前 60 次） |
| A3 | `dsi_host.c` | `msm_dsi_host_cmd_xfer_commit()`：`DMA_CTRL |= BIT(28); &= ~BIT(24); &= ~BIT(29)`；`FIFO_CTRL |= BIT(20)|BIT(16)|0x33`；打印 `CAS111 commit: len=… dmactrl=… fifo=… trig=…` |
| B1 | `dpu_core_irq.c` | `CASHACK IRQ: register_callback irq_idx=%d total=%d` |
| B2 | `dpu_core_irq.c` | `CASHACK IRQ: enable_irq_locked(%d) -> %d` |
| B3 | `dpu_core_irq.c` | `CASHACK IRQ: dpu_core_irq dispatch #%d`（前 8 次） |
| C1 | `dpu_hw_interrupts.c` | `CASHACK INTR: irq_idx=%d reg_idx=%d en_off=0x%x mask=0x%x rb=0x%x`（**回读 INTR_EN，核心判据**） |
| C2 | `dpu_hw_ctl.c` | `CASHACK CTL: reset ctl=%d before=0x%x top=0x%x flush=0x%x` / `after=0x%x poll=%u` |
| C3 | `dpu_encoder.c` | `CASHACK ENCIRQ: register intr_idx=%d irq_idx=%d` |
| C4 | `dpu_encoder_phys_vid.c` | `CASHACK VID: enable intf=%d ctl=%d pp=%d` |

产物：`Image.boot.a111`（35,105,280 B）→ `boot-A111-cas111.img`，md5 `c0456f74ed96fb8a6de5c8fba77dcb5f`。

## 6. A112 补丁清单（命令 DMA 厂商路径，11 锚点）

| tag | 位置 | 内容 |
| --- | --- | --- |
| A0 | include | 补 `#include <linux/io.h>`（`devm_ioremap` / `readl_relaxed`） |
| A1 | 模块参数 | 新增 `cas_sw_reset_force=1` / `cas_fifo_reset=1` / `cas_clkstat_log=1` / `cas_disp_cc_log=1` |
| A1b | 宏 | 新增 `REG_DSI_TPG_DMA_FIFO_RESET 0x000001e8` |
| A2 | `dsi_host.c` | 新增 `cas112_dump_clk_status()`：一行打印 raw + 15 个位（`CAS112 clkst[tag]: …`） |
| A3 | `dsi_sw_reset()` | 整函数按 vendor 重写：`DSI_CTRL &= ~0x7` → `CLK_CTRL |= force_bits` → `RESET=1; udelay(1); RESET=0` → 还原 → 打印 `CAS112 sw_reset(force)` |
| A4 | `dsi_ctrl_config()` 末 | `cas112_dump_clk_status("ctrl_config")` |
| A5 | `dsi_cmd_dma_tx()` | 触发前 cmd FIFO 复位（TPG_CTRL=0 → TPG_DMA_FIFO_RESET 1/0），打印 `CAS112 fifo_reset: fifo=… st0=… trigdma=… ctrl=…` |
| A6a | `dsi_wait4video_done()` | 超时计数 `CAS112 video_done_timeout #%d st0 intr ctrl` |
| A6b | `dsi_wait4video_eng_busy()` | busy 分支前 20 次 `CAS112 video_eng_busy #%d st0=%08x` |
| A7 | `msm_dsi_host_power_on()` | `devm_ioremap(&pdev->dev, 0xaf08000, 4)` 只读打印 `CAS112 disp_cc_misc: %08x` |
| A8 | `struct msm_dsi_host` | 新增 `void __iomem *cas_disp_cc;` |

### 6.1 `DISP_CC_MISC_CMD` 定位（本轮定案）

vendor DTS `kona-sde.dtsi:573-585`：

```dts
qcom,mdss_dsi_ctrl0@ae94000 {
	compatible = "qcom,dsi-ctrl-hw-v2.4";
	reg = <0xae94000 0x400>, <0xaf08000 0x4>, <0x0ae6b800 0x300>;
	reg-names = "dsi_ctrl", "disp_cc_base", "mdp_intf_base";
};
```

`DISP_CC_MISC_CMD` 定义于 `drivers/clk/qcom/dispcc-kona.c:68` = `0x8000`，dispcc 节点 `reg = <0 0x0af00000 0 0x10000>` ⇒ **物理 0xaf08000，与 vendor DSI 的 `disp_cc_base` 完全一致**。

门控位语义（`dsi_ctrl_hw_2_2.c:116-139`，index=0 用低位）：

| 位 | 含义 |
| --- | --- |
| bit5 | DSI0 PIXEL_CLK 门控 |
| bit6 | DSI1 PIXEL_CLK 门控 |
| bit7 | DSI0 BYTE_CLK 门控 |
| bit8 | DSI1 BYTE_CLK 门控 |
| bit9 | DSI0 DSI_PHY 门控 |
| bit10 | DSI1 DSI_PHY 门控 |

语义：`enable=true` 是「打开 clock gating」（置位，允许门控）。vendor 默认 `clk_selection = PIXEL_CLK | DSI_PHY`（不含 BYTE_CLK），且 `force_hs_clk_lane` 为真时整段跳过。`dsi_ctrl_hw_22_phy_reset_config(enable)` 对 index0 是 `enable` 时清 bit0（解除 PHY reset 屏蔽）。

**A112 只读打印，不写**：确认默认值后再决定是 `&= ~(BIT(5)|BIT(9))` 解除门控还是别的方向。

产物：`Image.boot.a112`（35,105,280 B）→ `boot-A112-cas112.img`，md5 `deca2000e2ab07e6baa01aaedf78a5bd`，sha256 `227e6786f98ae2574fc297bf31f368cc0acd760d328c1570bca97c604d97afdc`。

## 7. 上机判据

第一优先看 `dmesg | grep -E "CAS111|CAS112|CASHACK"`：

| 判据 | 期望 | 含义 |
| --- | --- | --- |
| `CAS111 intr_ctrl #n: … wr=0x… rb=0x…` | `rb == wr` | DSI 中断使能位确实写进硬件 |
| `CAS111 dsi_isr #n` | 出现且计数增长 | DSI 子中断真的在来 |
| `CAS112 clkst[sw_reset]: raw=… dyn_dsi=… dyn_byte=… dyn_pclk=…` | `dyn_dsi=1 dyn_byte=1 dyn_pclk=1` | 时钟域已启动（关键） |
| `CAS112 clkst[ctrl_config]` | 同上 | 配置完成后时钟域仍活着 |
| `CAS112 sw_reset(force): ctrl=… clk=… fbits=…` | 出现 | 厂商式复位路径执行 |
| `CAS112 fifo_reset: fifo=0x…` | `fifo` 的 bit0x100/0x200/0x400 清零 | cmd FIFO 已清干净 |
| `CAS112 video_done_timeout #n` | 计数应停在上限附近不再猛涨 | VIDEO_DONE 中断是否恢复 |
| `CAS112 video_eng_busy #n st0=…` | `st0` bit3(0x8) | 视频引擎正在忙 → 触发前等待 |
| `CAS112 disp_cc_misc: 00000000` 或 `0x…` | 任一值都有意义 | 记录默认门控状态 |
| `CASHACK INTR: … en_off=0x10 mask=0x… rb=0x…` | `rb == mask` | DPU 子中断 INTR_EN 真被写 |
| `CASHACK CTL: reset ctl=0 … poll=0` | `poll=0` | CTL 软复位成功 |
| `CASHACK VID: enable intf=0 ctl=0 pp=0` | 出现 | 视频编码器真的走到 enable_timing |

点亮判据（历史 W114 口径）：`/proc/interrupts` 里 `dpu_mdss 0 Edge msm` 计数 **> 0 且持续增长** + `dsi_isr` 计数增长 + `dsi_poll: … intr=…01` + `j1s: prepare 完成` + `card0-DSI-1 status=connected`。

## 8. 上机步骤

```powershell
# 0) 物理：长按电源 12 s → 等 3 s → 短按开机 → 插 USB
# 1) 判活（必须用 .cmd 批处理，PowerShell 管道会假失败）
C:\Windows\System32\cmd.exe /c D:\deepseek-harness\tmp\ping112.cmd
# 2) 刷 A112
C:\msys64\mingw64\bin\python.exe D:/deepseek-harness/tmp/a112-go.py flash
# 3) 若 flash 报 NO_SHELL，改刷 A111 备份路径
C:\msys64\mingw64\bin\python.exe D:/deepseek-harness/tmp/a111-go.py flash   # 若存在
```

脚本内部流程：`mkdir -p /data/fw` → 宿主 5598 端口 serve → 设备侧 `toybox nc 169.254.102.147 5598 > /data/fw/boot-a112.img` → `md5sum` 校验 → `dd of=/dev/block/bootdevice/by-name/boot bs=1M` → `sync; md5sum` 回读 → `reboot` → 轮询 `wait_alive` → 抓 `uname -a` + 参数 + dmesg + 寄存器 + `/proc/interrupts`。

## 9. 设备连通性现状（2026-12-03 13:20 实测）

- `ping -n 2 -w 1200 169.254.42.1` → **TTL=64 ×2**（gadget NCM 链路正常，内核网络栈活）
- TCP：`5555 TIMEOUT 6007ms` / `5557 TIMEOUT 6007ms` / `5559 ECONNREFUSED 2049ms` / `22 ECONNREFUSED 2048ms`
- 结论：SYN 有人收、无人 listen ⇒ **用户态（init / casshd）已死**，软件侧无通道，只能物理断电重启。

## 10. 环境备忘

- 构建：`cd /home/cas/anyhmos/ack515 && make -j16 ARCH=arm64 LLVM=1 Image`，约 3 分钟；判成败只看 `grep -c "Error 1"` = 0
- boot 头：`python3 E:/cas-linux/tools/patch_image_header.py arch/arm64/boot/Image -o <out> --offset 0x80000`（会打「带 EFI/PE 头」警告，但 `first16 = 4d 5a 40 fa ff ff 6c 14 00 00 08 00 …` 与 A96–A111 完全一致，历史镜像全部可上机）
- 打包：`mk112.py` 固定 argv（ramdisk `initramfs.debian-a98.cpio.gz` 54,924,971 / dtb `cas-pin-seg-a86.dtb` 424,961 / kernel-addr 0x8000 / ramdisk 0x1000000 / second 0xf00000 / tags 0x100 / dtb 0x8000000 / page 4096 / header v2 / name cas-5.15 / cmdline `cmdline-a92.txt` 494 字符 / os 13.0.0 / 2024-03 / `--tail-from work/stock/boot.img`）
- 补丁脚本：`D:/deepseek-harness/tmp/patch_a112.py`，`--dry` 只匹配不写，每文件备份 `.cas112.bak`，幂等判据 = 文件含 `CAS112`
- 设备 shell 只走 5557；`devmem ADDR [WIDTH [DATA]]`，WIDTH 只接受 1/2/4/8
- **禁读 `/sys/kernel/debug/gpio`（每次触发整机重启）**、**禁写 `GICD_ISENABLER`**
