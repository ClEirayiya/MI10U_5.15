# 47 — A114：DSI lane_unstick + VID_MODE_EN toggle（把 A113 现场验证过的好状态固化进内核）

生成时间：2026-12-04 01:00 CST
基线：A113（kernel #41，`md5 c202909fe9bb583ae8f9ca02279b99d1`）
产物：`E:/cas-linux/work/out/boot-A114-cas114.img`（134,217,728 B，**md5 `01ab86ffc1d330333fa7ac3b27e84b7e`**，sha256 `68d86f1f66cf91ab8208c79ba832e6d39d2a2f88ddcf13f1b578c374b1d00ee9`）
内核：`Image.boot.a114` 35,105,280 B，md5 `a5fb2814124056b85ba842f44edf3a39`

## 1. 问题

A113 上屏幕纯黑（用户 m20351「c。纯黑。屏幕都没亮过」）。现场取证得到两条互相印证的硬证据：

1. **DSI 错误中断风暴**：`dpu_mdss 4 Edge dsi_isr` 累计 2.91 亿 → 3.8 亿，速率约 39k/s；每条 `isr=0x03000000`（ERROR|MASK_ERROR），没有一条 CMD_DMA_DONE / VIDEO_DONE。
2. **五条 lane 全 STOPSTATE**：`LANE_STATUS(0xae940a8)=0x00001f0f`、`STATUS0(0xae94008)=0x00002008`（VIDEO_MODE_ENGINE_BUSY 常驻）、`FIFO_STATUS(0xae9400c)=0xdddd1011`（bit0 VIDEO_MDP_FIFO_OVERFLOW）。

## 2. 现场 poke（A113 在线，已实测）

把三个寄存器按固定顺序写一遍，链路立刻变活，且保持 20 分钟以上：

```
devmem 0xae9411c 4 0x00200b3f     # DSI_CLK_CTRL |= DYNAMIC_FORCE_ON（bits 8/9/11/21）
devmem 0xae94118 4 0x00200b3f     # DSI_SOFT_RESET，回读 0x00000b1f（ABL 遗留的 5 条 lane reset 位）
devmem 0xae94004 4 0x000001f1     # DSI_CTRL 清 VID_MODE_EN
sleep 1
devmem 0xae94004 4 0x000001f3     # DSI_CTRL 恢复（ENABLE|VID_MODE_EN|LANE0-3|CLK_EN）
```

结果对比：

| 寄存器 | poke 前 | poke 后 |
|---|---|---|
| `LANE_STATUS 0xae940a8` | `0x00001f0f`（5 lane STOPSTATE） | **`0x00000000`** |
| `STATUS0 0xae94008` | `0x00002008`（VIDEO_MODE_ENGINE_BUSY） | **`0x00000000`** |
| `FIFO_STATUS 0xae9400c` | `0x55551019`（bit0 overflow） | `0x11111010` |
| `CLK_STATUS 0xae94120` | `0x008043c3` | `0x00c0f7c3`（多出 DYN_CMD_PCLK / CMD_PCLK / VID_PCLK） |
| `dsi_isr` 计数 | 每 2 s +78,000 | **静止不涨（停在 108）** |
| `INTF1_FRAME 0xae6b8ac` | +62 帧/秒 | +62 帧/秒（不变） |

**反向验证（关键）**：单独把 `0xae94118` 写成 `0x00000000`，1 s 内 `STATUS0` 回到 `0x2008`、`FIFO_STATUS` 回到 `0x55551019`、`LANE_STATUS` 回到 `0x00001f0f`。⇒ 那个 `0x1f` 不是错误，是必须保留的状态；驱动若"清理"它反而把链路打死。

## 3. 根因（源码定案）

### 3.1 `dsi_fifo_status()` 全量误判 → 错误中断闭环

`ack515/drivers/gpu/drm/msm/dsi/dsi_host.c:1928`：

```c
status = dsi_read(msm_host, REG_DSI_FIFO_STATUS);
/* fifo underflow, overflow */
if (status) {
	dsi_write(msm_host, REG_DSI_FIFO_STATUS, status);
	msm_host->err_work_state |= DSI_ERR_STATE_FIFO;
	...
}
```

`REG_DSI_FIFO_STATUS` 的 `DLN0..3_HS_FIFO_EMPTY/FULL/OVERFLOW`（0x10000–0x80000000）与 `DLN0_LP_FIFO_EMPTY`（0x1000）是**只读实时状态位**，链路静止时也读出 `0xdddd1011`。于是每次 `dsi_error()` 都判错 → `dsi_err_worker()` 关闭再重开 `MASK_ERROR` → 立刻再进中断，形成 39k/s 的死循环。

`dsi_err_worker()`（:1869）里唯一会调 `dsi_sw_reset_restore()` 的条件是 `status & DSI_ERR_STATE_MDP_FIFO_UNDERFLOW(0x8)`；现场 `dmesg | grep -c dsi_err_worker` = 10 且全是 `status=4`，所以复位路径没被触发——风暴纯由"掩码重开"驱动。

### 3.2 `dsi_sw_reset_restore()` 硬写 0x23F

`:1835` 里 `dsi_write(msm_host, REG_DSI_CLK_CTRL, DSI_CLK_CTRL_ENABLE_CLKS)` 把 `0x23F` 整体覆盖，会抹掉 vendor 的 `DSI_CTRL_DYNAMIC_FORCE_ON`（`0x23F|BIT(8)|BIT(9)|BIT(11)|BIT(21)`，`dsi_ctrl_hw_cmn.c:18`）。一旦将来 0x8 位真触发，这条路会把 force-on 打掉。

### 3.3 `dsi_op_mode_config()` 缺少收尾

`:1314` 只写 `DSI_CTRL = ... | VID_MODE_EN | ENABLE` 就结束。vendor 的 `dsi_ctrl_hw_cmn_ctrl_en()` 是"临时 force-on → 写 CTRL → 恢复 CLK_CTRL"，也没有 lane_unstick，因为厂商依赖 ABL 留下的 `DSI_SOFT_RESET` 状态不被破坏。5.15 mainline 在 `dsi_sw_reset()`（:1305）里把 `DSI_SOFT_RESET` 写成 `1 → 0`，正好把 bit1–4 的 lane reset 位清掉 —— 这就是"为什么原厂能亮、我们黑"的最后一块拼图。

### 3.4 面板 mode 判定短路

`panel-j1s.c:470`：`if (p_mode == 1) ... else if (p_mode == 0) ...VIDEO|VIDEO_BURST`，`p_mode` 默认 0 ⇒ 后面 `cas,cmd-mode-force` 分支永远走不到；且 DT 里写的是 `cas,cmd-mode`，代码读的是 `cas,cmd-mode-force`，两个名字都不对。

## 4. A114 补丁（6 处，`APPLY OK=6 FAIL=0`）

| # | 文件 | 位置 | 内容 |
|---|---|---|---|
| A1 | `dsi_host.c` | `cas_disp_cc_clear` 的 MODULE_PARM_DESC 之后 | 新增 4 个 knob：`cas_lane_unstick=1` / `cas_lane_reset_val=0x00200b3f` / `cas_video_toggle=1` / `cas_video_toggle_ms=1000` |
| A2 | `dsi_host.c` | `dsi_fifo_status()` | 新增 `CAS114_FIFO_REAL_ERR` 掩码（0x8/0x80/0x400/0x80000/0x800000/0x8000000/0x80000000），只有真实丢数据位才报错 |
| A3 | `dsi_host.c` | `dsi_sw_reset_restore()` | 改为 `read(CLK_CTRL) \| cas_clk_force_on`，不再硬写 0x23F |
| A4 | `dsi_host.c` | `dsi_error()` 开头 | 新增 `CAS114 err:` 一行十项原始值（ack/timeout/phy/fifo/status/clk/lane/intr/mask/ctrl） |
| A5 | `dsi_host.c` | `dsi_op_mode_config()` enable 分支尾 | 复刻 poke 序列：force-on → `DSI_SOFT_RESET=cas_lane_reset_val` → 写 `DSI_CTRL` → `VID_MODE_EN` 关 `cas_video_toggle_ms` 毫秒 → 开，两次各打一行 `CAS114` |
| A6 | `panel-j1s.c` | mode 判定 | `cas,cmd-mode` 与 `cas,cmd-mode-force` 都接受 |

`grep -c CAS114 dsi_host.c` = 11（含注释）。`strings Image | grep -c CAS114` = 3，三条独立字符串：

```
CAS114 err: ack=_ timeout=_ phy=_ fifo=_ status=_ clk=_ lane=_ intr=_ mask=_ ctrl=_
CAS114 lane_unstick: rst=_ ctrl=_ clk=_ lane=_ status=_ fifo=_
CAS114 vid_toggle: wait=_ms ctrl=_ lane=_ status=_ fifo=_ clkst=_
```

## 5. 上机判据

刷入 A114 后，第一件事看 `dmesg | grep CAS114`：

```
CAS114 lane_unstick: rst=00000b1f ctrl=000001f3 clk=00200b3f lane=00000000 status=00000000 fifo=11111010
CAS114 vid_toggle: wait=1000ms ctrl=000001f3 lane=00000000 status=00000000 fifo=11111010 clkst=00c0f7c3
```

六条判据（按顺序看）：

1. `lane=00000000` ⇒ 五条 lane 已离开 STOPSTATE（**这是能不能出画面的第一判据**）。
2. `status=00000000` ⇒ VIDEO_MODE_ENGINE_BUSY 已退出。
3. `fifo=11111010` ⇒ bit0 VIDEO_MDP_FIFO_OVERFLOW 已清零。
4. `clkst=00c0f7c3` ⇒ DYN_CMD_PCLK/CMD_PCLK/VID_PCLK 都已起来。
5. `grep -c dsi_err_worker` ⇒ 应为 0；`dpu_mdss 4 Edge dsi_isr` 总数应停在个位数/两位数且不再增长。
6. 屏幕是否亮。若以上 1–5 全绿但屏幕仍纯黑，则问题已离开 DSI 控制器，进入"DPU 是否真的往里送帧"（`PP0_LINE_COUNT 0xae7102c` 是否开始增长）与"面板是否在收到帧后点亮"。

## 6. 已排除（避免重走）

- PHY lane 配置：基址是 **0xae94600**（不是 0xae94800），`LN0..4 CFG0/CFG1/CFG2/TX_DCTRL` 全部符合 `dsi_phy_hw_v4_0_lane_settings()` 的 `tx_dctrl_1` 表（V4.1 quirk）。
- 时钟树：`dsi0vco_clk 943,151,953` / `dsi0_phy_pll_out_dsiclk 157,191,992` / `disp_cc_mdss_pclk0_clk_src 157,191,992` / `disp_cc_mdss_byte0_clk_src 117,893,994`，prepare/enable 计数全部 ≥1。
- PHY/PLL：`PHY_CMN_PHY_STATUS=0x7`（REFGEN READY）、`PLL_COMMON_STATUS_ONE=0x51`（LOCK）、`PHY_CMN_CTRL_0=0x7f`、`PHY_CMN_LANE_STATUS0/1=0x1f`。
- 供电：`vreg_l13a_3p0=3008 mV → vci`、`vreg_l1c_1p8=1800 mV → vddio`，两路 enable 计数都是 1。
- `VIDEO_COMPRESSION_MODE_CTRL 0xae942a0 = 0x0b00`：在线写 0 后 FIFO/LANE/CLKST 全无变化 ⇒ 不是黑屏原因。
- `CTL_SW_RESET` 卡 reset：W116 时代的假设；A113 实测 `CTL0_RESET=0`/`CTL2_RESET=0`，**作废**。
- `CLK_CTRL` 被 modeset 清零：早期读错地址（把 `0xae94118` 当 CLK_CTRL），真 `CLK_CTRL 0xae9411c` 一直是 `0x00200b3f`。
- `/sys/class/backlight` 不存在：`panel-j1s.c` 整文件没有 `backlight_device`，厂商 DTS 全 `bl_ctrl_dcs` ⇒ 正常。
- 面板复位供电：`reset-gpios=<&tlmm 12>`、`te-gpios=<&tlmm 66>` 都在 DT 里，`j1s_probe()` 无"没有 reset-gpios"告警 ⇒ gpiod 句柄非 NULL。

## 7. 构建记录

```
cd /home/cas/anyhmos/ack515 && make -j16 ARCH=arm64 LLVM=1 Image
  BUILD_RC=0  Error 1=0  error:=0  Image 35,105,280 B  md5 2c2ca36aa0941e3ae2107cbfefaf2e05
python3 /mnt/e/cas-linux/tools/patch_image_header.py arch/arm64/boot/Image \
        -o /mnt/e/cas-linux/work/out/kernel-build/Image.boot.a114 --offset 0x80000
  Image.boot.a114 35,105,280 B  md5 a5fb2814124056b85ba842f44edf3a39
python C:/msys64/mingw64/bin/python.exe D:/deepseek-harness/tmp/mk114.py
  boot-A114-cas114.img 134,217,728 B  md5 01ab86ffc1d330333fa7ac3b27e84b7e
```

`mk114.py` 与 mk112/mk113 同参数：ramdisk `initramfs.debian-a98.cpio.gz` 54,924,971 B、dtb `cas-pin-seg-a86.dtb` 424,961 B、kernel-addr 0x8000 / ramdisk 0x1000000 / second 0xf00000 / tags 0x100 / dtb 0x8000000、page 4096、header v2、name `cas-5.15`、cmdline 494 字符（`tmp/cmdline-a92.txt`）、os 13.0.0 / 2024-03、`--tail-from` 原厂 boot.img。

内嵌 kernel blob（偏移 4096、长 35,105,280）md5 = `a5fb2814124056b85ba842f44edf3a39` == `Image.boot.a114` ✔

## 8. 上机脚本

`D:/deepseek-harness/tmp/a114-go.py`（6,132 B，py_compile 通过）：

- `flash`：等活 → 打全部 26 个 knob → `mkdir -p /data/fw` → 宿主 5598 serve → 设备 `toybox nc 169.254.102.147 5598 > /data/fw/boot-a114.img` → md5 校验 → `dd of=/dev/block/bootdevice/by-name/boot bs=1M` → `sync; md5sum` 回读 → `reboot`（socket 重置是正常的，已 try/except）→ 等活 → 打 knobs/dmesg/REGS/IRQ。
- `state`：只打 knobs + dmesg + 13 个寄存器 + `/proc/interrupts`。
- `sweep`：四组组合（A114_default / A114_no_unstick / A114_unstick_only / A114_toggle_only），每组做一次 blank cycle 再取证。

`regs()` 读的是**修正后的物理地址**：`DSICTRL 0xae94004` / `STATUS0 0xae94008` / `FIFOSTAT 0xae9400c` / `TRIGCTRL 0xae94084` / `LANESTAT 0xae940a8` / `SOFTRESET 0xae94118` / `CLKCTRL 0xae9411c` / `CLKSTATUS 0xae94120` / `INTRCTRL 0xae94110` / `ERRMASK0 0xae9410c` / `INTF1EN 0xae6b800` / `INTF1FRAME 0xae6b8ac` / `PP0LINE 0xae7102c`。

## 9. 环境备忘

- WSL 里不能写 `E:/...` 路径，必须用 `/mnt/e/...`（本轮踩过一次：`python3: can't open file '/home/cas/anyhmos/ack515/E:/cas-linux/tools/patch_image_header.py'`）。
- `patch_image_header.py` 会打印 `first16: 4d 5a 40 fa ...` 与 `code0 = 0xfa405a4d <- MZ（带 EFI/PE 头，ABL 会拒）`，这是脚本的保守口径；A96–A113 全部同一形态且能启动，忽略。
- `strings Image | grep -c CAS114` 只统计**去重后的独立字符串**（3 条），源码里 11 处 `CAS114` 包含重复的 `pr_info` 格式串与注释。
- `devmem` 的宽度参数只接受 1/2/4/8，写 `32` 会报 `devmem: bad width`；写 0 时不给宽度会静默失败。
- 读未映射的 DPU 子块（如 `0xae44000` MIXER、`0xae71100`）会 `Bus error` 并可能打挂 shell —— 只读 `dpu_hw_catalog` 里确认存在的 base。
