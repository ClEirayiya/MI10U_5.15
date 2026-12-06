# A113：DSI 时钟域 force-on（`dsi_ctrl_hw_cmn_ctrl_en` 移植）+ MDSS 父中断 A/B + DISP_CC_MISC_CMD 可写实验

> 产物：`E:/cas-linux/work/out/boot-A113-cas113.img`（134,217,728 B，md5 `c202909fe9bb583ae8f9ca02279b99d1`，sha256 `da2fceb25a992fd5ea6c2acf09248b85946f0d6249dace4bf1d34c46acf80769`）
> 内核：`work/out/kernel-build/Image.boot.a113`（35,105,280 B，md5 `37caca78875353de1b84ad7e7d4c85ea`，`text_offset=0x80000`）
> 补丁脚本：`D:/deepseek-harness/tmp/patch_a113.py`（11,391 B，`APPLY OK=11 FAIL=0`）；上机脚本：`D:/deepseek-harness/tmp/a113-go.py`

## 1. 问题：为什么要做 A113

A96–A112 的现场事实链：

| 观测 | 值 | 含义 |
|---|---|---|
| `DSI_CLK_STATUS`（0xae94120） | `0x343` | 只有 AON_AHBM_HCLK(0x1) + DYN_AHBM_HCLK(0x2) + AON_DSICLK(0x10) + AON_BYTECLK(0x40) + AON_PCLK(0x200)；**DYN_DSICLK 0x20 / DYN_BYTECLK 0x80 / DYN_PCLK 0x400 / CMD_PCLK 0x2000 / VID_PCLK 0x4000 全 0** |
| `DSI_TRIG_DMA`（0xae94090） | `1` | 软件触发已下，硬件从不消费、不自清 |
| `DSI_DMA_LEN`（0xae9404c） | `12` | 命令已装进 DMA，长度正常 |
| 每条 DCS | `-110`（ETIMEDOUT） | `dsi_cmds2buf_tx: cmd dma tx failed, type=0x6, data0=0xa, len=4` |
| `/proc/interrupts` | `dpu_mdss 0 Edge msm` = 0；`dpu_mdss 4 Edge dsi_isr` = 1 | MDP 顶层中断一次不来，DSI 子中断只来一次 |

结论：**像素/字节时钟域没跑起来**。命令 DMA 引擎挂在 DYN_DSICLK/DYN_BYTECLK 上，域停着，FIFO 永远排不空。

## 2. 源码定案：vendor 是怎么把 DYN 时钟域打开的

### 2.1 `dsi_ctrl_hw_cmn_ctrl_en()`（`ksrc/techpack/display/msm/dsi/dsi_ctrl_hw_cmn.c:589`）

```c
static void dsi_ctrl_hw_cmn_ctrl_en(struct dsi_ctrl_hw *ctrl, bool on)
{
	u32 reg, clk_ctrl;

	clk_ctrl = DSI_R32(ctrl, DSI_CLK_CTRL);
	DSI_W32(ctrl, DSI_CLK_CTRL, clk_ctrl | DSI_CTRL_DYNAMIC_FORCE_ON);
	wmb();
	reg = DSI_R32(ctrl, DSI_CTRL);
	if (on) reg |= DSI_CTRL_ENABLE; else reg &= ~DSI_CTRL_ENABLE;
	DSI_W32(ctrl, DSI_CTRL, reg);
	wmb();
	DSI_W32(ctrl, DSI_CLK_CTRL, clk_ctrl);
	wmb();
}
```

其中 `#define DSI_CTRL_DYNAMIC_FORCE_ON (0x23F | BIT(8) | BIT(9) | BIT(11) | BIT(21))`（`dsi_ctrl_hw_cmn.c:18`），全树只有 :174（soft_reset）与 :595（ctrl_en）两处使用。

**语义**：`0x23F` = AHBS_HCLK_ON|AHBM_SCLK_ON|PCLK_ON|DSICLK_ON|BYTECLK_ON|ESCCLK_ON|FORCE_ON_DYN_AHBM_HCLK，与 mainline `DSI_CLK_CTRL_ENABLE_CLKS` 完全一致；**BIT(8)/BIT(9)/BIT(11)/BIT(21) 是无文档名的「强制动态分支」位**，vendor 只在「置 DSI_CTRL.ENABLE」的那一瞬间把它们拉高，写完立刻恢复原值。

### 2.2 调用点与执行顺序

| 位置 | 函数 | 说明 |
|---|---|---|
| `dsi_ctrl.c:2493` | `dsi_ctrl_setup()` 末尾 | host_setup + enable_status_interrupts + `ctrl_en(true)` |
| `dsi_ctrl.c:3715/3717` | `dsi_ctrl_set_host_engine_state()` | 按 `DSI_CTRL_ENGINE_ON/OFF` 调 true/false |
| `dsi_display.c:7400` | `dsi_display_ctrl_host_enable()` | 由 `dsi_display_prepare()` 调用 |

`dsi_display_prepare()`（`dsi_display.c:7295`）顺序：`dsi_display_ctrl_isr_configure(true)` → `dsi_panel_pre_prepare` → `dsi_display_ctrl_host_enable`（**这里 ctrl_en(true)**）→ `dsi_display_clk_ctrl(DSI_LINK_CLK, ON)` → `dsi_display_soft_reset` → `dsi_panel_prepare`（发 DCS）。

即 **vendor 在发第一条面板命令之前，就已经在 force-on 包裹下把 `DSI_CTRL.ENABLE` 置上了**。

### 2.3 mainline 缺了什么

`ack515/drivers/gpu/drm/msm/dsi/dsi_host.c` 的 `dsi_op_mode_config()`（A113 前原文）：

```c
	dsi_ctrl = dsi_read(msm_host, REG_DSI_CTRL);
	if (enable) { ... dsi_ctrl |= DSI_CTRL_ENABLE; }
	dsi_write(msm_host, REG_DSI_CTRL, dsi_ctrl);   /* ← 没有任何 CLK_CTRL 包裹 */
```

以及 `dsi_ctrl_config()` 里的 `data |= DSI_CTRL_ENABLE; dsi_write(REG_DSI_CTRL, data);` 同样裸写。A112 的 `dsi_sw_reset(force)` 只在 soft reset 期间短暂置过 `0x200b3f`，reset 结束就恢复 —— **ENABLE 落笔时域又是停的**，所以 CLK_STATUS 仍是 `0x343`。

## 3. A113 的十一条锚点

### 3.1 `dsi_host.c`（P1–P6，6 条）

| 锚 | 内容 |
|---|---|
| P1 | 三个新旋钮：`cas_clk_keep_force=1` / `cas_dsi_en_force=1` / `cas_disp_cc_clear=1` |
| P2 | `dsi_op_mode_config()` 整函数替换：写 `DSI_CTRL` 前后做 force-on 包裹，打 `CAS113 op_mode: video=%d enable=%d ctrl=%08x clk=%08x forced=%d keep=%d`，enable 时再 `cas112_dump_clk_status(msm_host, "op_mode")` |
| P3 | `dsi_ctrl_config()` 的 `DSI_CTRL.ENABLE` 写同样包裹，打 `CAS113 ctrl_config en: ctrl=%08x clk=%08x keep=%d` |
| P4 | `dsi_ctrl_config()` 的 `CLK_CTRL` 写：`cas_clk_keep_force` 时写 `ENABLE_CLKS \| cas_clk_force_on` |
| P5 | `msm_dsi_host_xfer_restore()`：`cas_clk_keep_force` 时 **不再回写 clk_ctrl_restore**（否则每条 DCS 结束都把 force 位撤掉，等于没做） |
| P6 | `msm_dsi_host_power_on()` 的 CAS112 只读段整体替换：映射 `0xaf08000`，`cas_disp_cc_clear` 时写 `cc_before & ~0x2a1`，回读，打 `CAS113 disp_cc: before=%08x target=%08x after=%08x clear=%d` |

`0x2a1 = BIT(0) | BIT(5) | BIT(7) | BIT(9)`：

| 位 | vendor 语义（`dsi_ctrl_hw_2_2.c`） |
|---|---|
| BIT(0) | DSI0 **PHY reset mask**（1 = 屏蔽 PHY reset）——`dsi_ctrl_hw_22_phy_reset_config()` |
| BIT(5) | DSI0 PIXEL_CLK **clock gating**（1 = gating 开）——`config_clk_gating(PIXEL_CLK)` |
| BIT(7) | DSI0 BYTE_CLK clock gating |
| BIT(9) | DSI0 DSI_PHY clock gating |

`dispcc-kona.c:1566` / `dispcc-sm8250.c:1263` 都只有 `regmap_update_bits(regmap, 0x8000, 0x10, 0x10)`（只碰 BIT(4)=MDP gating），**两侧驱动都不会替我们清 DSI0 的这四位**。

### 3.2 `dpu_mdss.c`（M1–M5，5 条）

| 锚 | 内容 |
|---|---|
| M1 | 补 `#include <linux/interrupt.h>` / `<linux/module.h>`（原文件没有，`module_param_named` 与 `IRQCHIP_STATE_LINE_LEVEL` 都需要） |
| M2 | 旋钮 `cas_mdss_chained`（默认 1 = GKI `irq_set_chained_handler_and_data`；0 = CAS27 的 `devm_request_irq`） |
| M3 | 新函数 `dpu_mdss_irq_chained(struct irq_desc *desc)`：`chained_irq_enter` → 读 `HW_INTR_STATUS` 打 `CAS113 dpu_mdss_irq[chained]: status=%08x` → `generic_handle_domain_irq` 循环（失败 `break`，不 `return IRQ_NONE`）→ `chained_irq_exit` |
| M4 | `dpu_mdss_init()`：按旋钮二选一注册，两种路径都打 `CAS113 dpu_mdss: parent irq=%d {chained\|requested} (hwirq=%lu)`；随后 `irq_get_irqchip_state(irq, IRQCHIP_STATE_LINE_LEVEL, &lvl)` 打 `CAS113 mdss_line: irq=%d rc=%d line_level=%d` |
| M5 | `dpu_mdss_destroy()`：chained 时 `irq_set_chained_handler_and_data(irq, NULL, NULL)` |

### 3.3 为什么 CAS27 的 `devm_request_irq` 可疑（M2 的动机）

- GKI 用 chained handler，`dpu_mdss_irq()` 内部必须 `chained_irq_enter/exit`（负责 `irq_mask_ack` 与 `irq_unmask`，对 GICv3 是 `gic_ack`/`gic_eoi` + `gic_unmask_irq`）。
- CAS27 换成 `devm_request_irq` 后这两句被删掉，同时 `dpu_mdss_irq()` 变成 `irqreturn_t`。若父中断是 level 触发且 GIC 侧靠 `irq_unmask` 复位，缺 `chained_irq_exit` 就可能只来一次。
- 现场吻合：`dsi_isr` 恰好只来 **1** 次，`msm` 0 次。M2 默认改回 chained，并用 `line_level` 直接读 GIC 的线电平做独立判据：**line=1 而计数不涨 ⇒ 卡在 enable/mask；line=0 ⇒ MDSS 根本没抬线**。

## 4. 构建与产物

```
cd /home/cas/anyhmos/ack515
make -j16 ARCH=arm64 LLVM=1 Image              # BUILD_RC=0, grep -c "Error 1" = 0
python3 /mnt/e/cas-linux/tools/patch_image_header.py arch/arm64/boot/Image \
        -o /mnt/e/cas-linux/work/out/kernel-build/Image.boot.a113 --offset 0x80000
# patch_image_header.py 的 EFI/PE 警告是保守口径（A96–A112 同样首 16 字节 4d 5a 40 fa …，ABL 均正常引导）
C:\msys64\mingw64\bin\python.exe D:/deepseek-harness/tmp/mk113.py
```

| 项 | 值 |
|---|---|
| `Image` | 35,105,280 B（与 A111/A112 同尺寸） |
| `strings arch/arm64/boot/Image \| grep -c CAS113` | **7**（6 个独立字符串：`ctrl_config` / `disp_cc` / `dpu_mdss` / `dpu_mdss_irq` / `mdss_line` / `op_mode`） |
| `Image.boot.a113` | 35,105,280 B，md5 `37caca78875353de1b84ad7e7d4c85ea` |
| `boot-A113-cas113.img` | 134,217,728 B，md5 `c202909fe9bb583ae8f9ca02279b99d1`，sha256 `da2fceb25a992fd5ea6c2acf09248b85946f0d6249dace4bf1d34c46acf80769` |
| 内嵌 kernel blob | 偏移 4096 起 35,105,280 B，md5 `37caca78875353de1b84ad7e7d4c85ea` = `Image.boot.a113` ✔ |
| ramdisk | `initramfs.debian-a98.cpio.gz` 54,924,971 B（35 条目） |
| dtb | `cas-pin-seg-a86.dtb` 424,961 B |
| cmdline | `tmp/cmdline-a92.txt` 494 字符（含 `fw_devlink=permissive`、`transparent_hugepage=never`） |

## 5. 上机步骤

```
# 0) 设备必须先物理复位：长按电源 12 s → 等 3 s → 短按开机 → 插 USB
C:\Windows\System32\cmd.exe /c D:\deepseek-harness\tmp\pingNNN.cmd      # 判活唯一口径：TTL=64
C:\msys64\mingw64\bin\python.exe D:/deepseek-harness/tmp/a113-go.py flash
# 若 flash 成功但画面仍黑：
C:\msys64\mingw64\bin\python.exe D:/deepseek-harness/tmp/a113-go.py sweep
```

`a113-go.py flash` 流程：`wait_alive`（5557 上 `echo CASALIVE`）→ 打印 `uname -r` / `id` → 打印全部旋钮现值 → `mkdir -p /data/fw` → 宿主 5598 端口 serve 134 MB → 设备 `toybox nc 169.254.102.147 5598 > /data/fw/boot-a113.img` → `md5sum` 校验 → `dd of=/dev/block/bootdevice/by-name/boot bs=1M` → `sync` + 回读 md5 → `reboot` → 重新 `wait_alive` → 打 dmesg / REGS / IRQ。

## 6. 上机判据（按优先级）

| # | 判据 | 期望 | 含义 |
|---|---|---|---|
| 1 | `CAS113 disp_cc: before=%08x target=%08x after=%08x clear=1` | `after` 的 bit0/5/7/9 为 0 | DISP_CC_MISC_CMD 写成功（能证明该寄存器可写、且位语义正确） |
| 2 | `CAS113 op_mode: … clk=%08x` | `clk` 含 `0x200b3f` 的 force 位（至少 `0x200` 段 + `0x23f`） | 写 `DSI_CTRL.ENABLE` 时 force-on 生效 |
| 3 | `CAS112 clkst[op_mode]: raw=…` | `dyn_dsi=1 dyn_byte=1 dyn_pclk=1` | **核心判据：DYN 时钟域真的跑起来了** |
| 4 | `CAS112 clkst[ctrl_config]` / `[disp_cc]` | 同上 | 确认不是只在 op_mode 一瞬间 |
| 5 | DCS 打印 | `-110` 消失，`j1s: DCS` 连续走完 | 命令 DMA 通了 |
| 6 | `CAS113 mdss_line: irq=… rc=0 line_level=?` | rc=0 才有意义；配合 `/proc/interrupts` 的 `dpu_mdss 0 Edge msm` | line=1 且 msm 计数涨 = 中断链修好 |
| 7 | `CAS113 dpu_mdss_irq[chained]: status=%08x` | 出现且 status 非 0 | MDP 顶层中断到手 |
| 8 | `/proc/interrupts` | `dpu_mdss 0 Edge msm` 从 0 变正数 | DPU 主中断活了 |
| 9 | 屏幕 | 出画面 / 至少不再全黑 | 终极目标 |

`sweep` 的五组对照（都只改运行时旋钮，不用重刷）：

| 组 | `cas_clk_keep_force` | `cas_dsi_en_force` | `cas_disp_cc_clear` | 目的 |
|---|---|---|---|---|
| `CAS113_default` | 1 | 1 | 1 | 全开（默认） |
| `CAS113_no_force` | 0 | 0 | 0 | 回到 A112 行为（对照） |
| `CAS113_keep_only` | 1 | 0 | 1 | 只保留 force 位、不做写 ENABLE 包裹 |
| `CAS113_cc_only` | 0 | 0 | 1 | 只清 DISP_CC（单独验证门控位） |
| `CAS113_no_cc` | 1 | 1 | 0 | 只做 force-on（单独验证时钟域） |

## 7. 已排除假设（本轮复核，不要再走）

1. **「vendor 有 non-embedded 命令路径，mainline 只有 embedded」** —— `dsi_cmd_dma_add()` 与 GKI 逐行一字不差，打包格式错作废。
2. **「`dsi_ctrl_config()` 的 `CMD_DMA_CTRL=FROM_FRAME_BUFFER\|LOW_POWER`、`TRIG_CTRL=TE\|MDP(NONE)\|SW\|STREAM\|BLOCK` 是错配」** —— GKI 同值，上游默认。
3. **「MDSS 顶层有 EN/CLEAR 寄存器（0xae00014）需要自己写」** —— vendor 全树无此访问，chained irqchip 是标准做法。**不要再写 0xae00014。**
4. **「`msm_dsi_host_xfer_prepare()` 无条件 OR `CMD_MODE_EN\|ENABLE` 是错误」** —— GKI 同样，video 下 VID+CMD 双引擎是上游默认。
5. **「`dsi_sw_reset()` 缺 force-on」** —— A112 已补，但 reset 结束就恢复，不是 ENABLE 时刻的那次写，所以单独修它不够（A112 的 CLK_STATUS 仍是 0x343）。
6. **「面板供电 / PLL / regulator」** —— A96 起已四路全绑、PLL 已锁、clk_summary 全对。

## 8. 环境备忘（本轮踩过）

- WSL 每次调用 stderr 有 `wsl: Failed to start the systemd user session for 'root'.`，**是噪声**，不影响 stdout。
- `/home/cas/anyhmos/ack515` 不是 git 树（`fatal: not a git repository`），改动只能靠 patch 脚本 + `grep -n CAS113` 复核。
- `patch_image_header.py` 对带 EFI/PE 头的 Image 会打 `[!] ABL 只认裸 Image` —— 这是脚本对「首 16 字节 = 4d 5a 40 fa」的保守判定。A96–A112 全部是同样首 16 字节且实机可引导，**不要为此改 `CONFIG_EFI`**。
- 判活只看 `ping 169.254.42.1`（TTL=64，`.cmd` 批处理）；5555/5557 TIMEOUT + 5559/22 ECONNREFUSED = gadget 活、用户态死（casshd 没起来）。
- 设备当前（2026-12-03 14:42）仍处此状态：ping 2/2、5555/5557 TIMEOUT、5559/22 REFUSED ⇒ **A113 只能备好待刷**。
