# A96–A103 DSI 攻关记录（panel 内建 → card0-DSI-1 → 命令 DMA -110 → 运行时旋钮）

时间：2026-12-02 23:00 ~ 2026-12-03 06:55（Asia/Shanghai）
设备：cas / SM8250，内核 5.15.195 自编（ack515 树）+ 原厂 Android 13 用户态

## 1. 里程碑：msm 抢到 card0（A96，内核 #22）

- 把 `panel-j1s.c` / `panel-j1s-cmds.h` 放进 `drivers/gpu/drm/panel/`，Makefile/Kconfig 加 `CONFIG_DRM_PANEL_J1S`，`.config` 设 `=y`（必须内建：`dsi_mgr_setup_components()` → `msm_dsi_host_register(host, true)` 里 `of_drm_find_panel()` 找不到已 probe 的 panel 就返回 -EPROBE_DEFER，模块永远来不及）。
- 同时 `CONFIG_DRM_SIMPLEDRM=y → =m`，让 msm 拿到 card0。
- 结果实测：`/sys/class/drm` = card0 / card0-DSI-1 / renderD128；`/sys/bus/mipi-dsi/devices/ae94000.dsi.0` 绑定 `panel-j1s`；`card0-DSI-1/status=connected`、`modes=1080x2340`、`enabled=enabled`；`fb0: msmdrmfb frame buffer device`。
- dmesg 链：`bound ae01000.mdp (ops dpu_ops)` → `bound ae94000.dsi (ops dsi_ops)` → `dpu hardware revision:0x60000000` → `Initialized msm 1.8.0` → `fb0: msmdrmfb`。

## 2. 现象：所有 DCS 命令 -110

```
[0.490370] j1s: mode 1080x2340 clock=157192 kHz h 16/8/8 v 600/32/560 -> 40.02 Hz
[0.490406] j1s: probe OK（1080x2340, clock=157192 kHz, 4 lane, video-burst mode, 2 路电源）
[0.502978] disp_cc_mdss_pclk0_clk_src: rcg didn't update its configuration.
[0.529660] j1s: prepare 开始（2 路电源）
[0.777822] j1s: DCS 0x0A ret=-110 val=0x00
[1.185717] j1s: on-command 第 1 条失败 dtype=0x39 len=5: -110
[1.185741] dsi_mgr_bridge_pre_enable: prepare panel 0 failed, -110
[drm:dpu error]vblank timeout / enc31 frame done timeout
```

## 3. 寄存器级铁证（devmem，物理地址 = 0xae94000 + 4 + reg）

| 寄存器 | 偏移 | 实测值 | 说明 |
|---|---|---|---|
| DSI_6G_HW_VERSION | 0x00 | 0x20040000 | major=6G, minor=V2_4_0 |
| DSI_CTRL | 0x00 | 0x00000000 | 失败后 power_off 清零 |
| DSI_DMA_LEN | 0x48 | 0x0000000c | 最后一条命令（type=0x39 len=5，对齐 12）仍挂在 DMA |
| DSI_TRIG_DMA | 0x8c | 0x00000001 | **触发位写 1 后硬件从未消费** |
| DSI_TRIG_CTRL | 0x80 | 0x80001004 | TE(bit31) + BLOCK_DMA_WITHIN_FRAME(bit12) + DMA_TRIGGER=SW |
| DSI_INTR_CTRL | 0x10c | 0xaa20aa00 | CMD_DMA_DONE mask 被 xfer_restore 清掉 |
| DSI_CLK_STATUS | 0x11c | 0x00000343 | AON_AHBM/DYN_AHBM/AON_BYTECLK/AON_ESCCLK/AON_PCLK，无 PLL_UNLOCKED |
| MDSS HW_INTR_STATUS | 0xae00010 | 0x00000010 | **DSI0 位间歇常挂** |
| MDSS 0xae00014 | — | 0x00000000 | 写 0xffffffff 无任何行为变化（不是中断总开关） |

- `/proc/interrupts` 的 `dsi_isr` 计数**恒为 1**（唯一一次在 0.5 s）；`dpu_mdss` 域 `msm` 恒 0。
- `GICD_ISENABLER3 (0x17a0010c)` 初值 `0x00524288` —— **bit19（INTID 115 = SPI83 = mdss 父中断）为 0**。手工写 0x00080000 置位后立刻触发 `irq-gic-v3.c:794 WARNING ... Unexpected interrupt received!`（说明该 hwirq 在 GIC domain 里没有映射/没有 handler）⇒ **父中断从未被 Linux 正常接管**。
- 警告：手工写 GICD 使能位后设备网络侧陷入「ping 通但 TCP 全无响应」，怀疑电平中断无 handler 导致单核活锁。**今后禁止手写 GICD_ISENABLER**。

## 4. 时钟/供电已排除项

- clk_summary：`dsi0vco_clk 943151953`、`dsi0_phy_pll_out_dsiclk 157191992`、`dsi0_phy_pll_out_byteclk 117893994` ⇒ PLL 已锁、频率与 panel clock 完全一致。
- dmesg 无 `DSI PLL(%d) lock failed`、无 `Ref gen not ready`、无 `Failed to enable dsi esc/byte/pixel clk`。
- regulator_summary：`ae94000.dsi-vdda 1200mV`、`ae94400.dsi-phy-vdds 880mV`、`ae94000.dsi.0-vci 3008mV`、`vddio 1800mV` 全部已绑。
- `mdss_gdsc on`、`ae00000.mdss active`。

## 5. 源码对比（三棵树）

- ack515 = 5.15.195（现役）；/home/cas/anyhmos/ksrc = **4.19.325 厂商下游树**（含 techpack/display）；/root/gki-android13-5.15 = 5.15.220。
- `dsi_ctrl_config()` 三棵树完全一致：`CMD_DMA_CTRL = FROM_FRAME_BUFFER|LOW_POWER`、`TRIG_CTRL = TE|MDP_TRIGGER(NONE)|DMA_TRIGGER(SW)|STREAM(ch)`（+BLOCK_DMA_WITHIN_FRAME）、`CTRL = CLK_EN|lanes|ENABLE`。
- `dsi_mgr_bridge_pre_enable()`：vendor = phy → power_on → panel_prepare → host_enable → panel_enable；5.15 在 power_on 后多 `msm_dsi_host_enable_irq()`。
- **vendor 的 dpu_mdss 用 `devm_request_irq()` 常驻 handler（`irqreturn_t dpu_mdss_irq(int, void*)`）；5.15 用 `irq_set_chained_handler_and_data()`** —— 这是两棵树在中断接管上的本质差异，也是 #27 的动机。
- vendor techpack 走 **cmd mode + `DSI_CMD_MODE_DMA_SW_TRIGGER(0x90)`**，不使用 TRIG_CTRL.TE、也不用 TRIG_DMA；mainline 的 `dsi_host.c` 却把 TE 位恒置 1。

## 6. 面板 timing 修正（已落源码）

- 厂商 `cas-merged.dts` 三个 j1s 节点：`panel-type = "dsi_cmd_mode"`、`bpp = 30`、`compression = dsc`、`clockrate = 0x41ec3880 = 1,106,000,000 Hz/lane`。
- timing@1（120 fps）：hpw8/hbp8/hfp16、**vpw4/vfp4/vbp8** → vtotal 2356。timing@2（60 fps）：vpw32/vfp600/vbp560 → vtotal 3532。
- 旧 `panel.cfg` 用了 60 fps 的 porch + 120 fps 的 clock ⇒ 实测 40.02 Hz。**已把 `panel-j1s.c` 默认改成 vfp=4 / vbp=8 / vpw=4，与 157192 kHz 匹配 = 60.0 Hz**。

## 7. 内核 #23 ~ #28 补丁清单（全部在 ack515）

| 版本 | 改动 | Image md5 |
|---|---|---|
| #23 | dpu_mdss 加 enable_irq + pr_info；dsi_ctrl_config 末尾预置 VID_MODE_EN；dsi_cmd_dma_tx 加 dsi_tx 打印 | 7730db81236d0c1f9036f2a1b9f2cd93 |
| #24 | 关闭 `DSI_TRIG_CTRL_BLOCK_DMA_WITHIN_FRAME` | dc4379cf7ad27a1ecb287c74051c9cc7 |
| #25 | 撤销 #23 的 VID_MODE_EN 预置；panel `readid=0`；on-command 失败不阻断 | c78f7a0659bd299c13c9767ccd99e11c |
| #26 | `dsi_cmd_dma_tx` 加 2000×100us 轮询兜底；dpu_mdss 加 parent irq / status 打印 | 74f58362eb17939938e135d5b3be3024 |
| #27 | dpu_mdss 改 **devm_request_irq 常驻 handler**（vendor 式）；panel timing 改 60 Hz 组 | 1e67a6f5eaae6b1f97a38643ebbbc67a |
| #28 | 全部 DSI 行为改成 **运行时 module param 旋钮** + panel skip/oncmds 旋钮 | 453730817af5b4e9c00bb1f101e58ceb |

### #28 运行时旋钮（`/sys/module/msm/parameters/`）

| 参数 | 默认 | 作用 |
|---|---|---|
| `cas_te_trigger` | 0 | `DSI_TRIG_CTRL.TE`（等 TE 脚） |
| `cas_from_frame_buffer` | 0 | `DSI_CMD_DMA_CTRL.FROM_FRAME_BUFFER` |
| `cas_block_dma_within_frame` | 0 | `DSI_TRIG_CTRL.BLOCK_DMA_WITHIN_FRAME` |
| `cas_force_cmd_cfg` | 0 | 强制写 CMD_CFG0/1（否则按 video 分支） |
| `cas_xfer_cmd_mode` | 1 | DCS 传输期间 OR 进 `CMD_MODE_EN` |
| `cas_cmd_timeout_ms` | 200 | DCS DMA 超时（0..2000 ms） |

### #28 panel 旋钮（`/sys/module/panel_j1s/parameters/`）

`mode / hfp / hbp / hpw / vfp / vbp / vpw / clock / fps / readid / skiponcmds / oncmdsinenable`

## 8. 产物

| 文件 | 大小 | md5 |
|---|---|---|
| `work/out/boot-A96-panelbuiltin.img` | 134,217,728 | ef1fda180551eaf595f3f993a2400dd7 |
| `work/out/boot-A99-dsi24.img` | 134,217,728 | e4c5e91150adbebbe047eaef9422c9fd |
| `work/out/boot-A100-dsi25.img` | 134,217,728 | 3936efbf93521a16b89860c2242eb02d |
| `work/out/boot-A101-dsi26.img` | 134,217,728 | 8a4b6503198c037a70967781a6a64b27 |
| `work/out/boot-A102-dsi27.img` | 134,217,728 | 3ec167a28c707ddc4a7f9791102e7897 |
| `work/out/boot-A103-dsi28.img` | 134,217,728 | **62d983a8eec3737cfb613629e33286da** |
| `work/out/kernel-build/Image.boot.a103` | 35,101,184 | 873e237c798b424b1bd29a118736192b |
| `work/out/initramfs.debian-a98.cpio.gz`（含 casshd3） | 54,924,971 | 6b415e209551a2f8aefdc763e17a11c4 |
| `work/out/probes/cas-pin-seg-a86.dtb` | 424,961 | 9e6e87f25c572cbadac47733a0385d4d |

boot-A103 头：magic ANDROID!、kernel 35,101,184 / ramdisk 54,924,971 / dtb 424,961、header v2、name cas-5.15、cmdline 494 字符（与 A93 同文，511 上限）。

## 9. casshd3（D:/deepseek-harness/tmp/casshd3.c，597,944 B md5 4880156689d509fd4fa59f5fbd625855）

- 旧 casshd 的 `heartbeat()` 在主循环里同步 `open("/dev/block/sda29")` + `lseek(60800*4096)` + 4 KiB 写 —— 块设备一慢就把 accept 主循环卡死，backlog(16) 满了以后新 SYN 全丢，这就是「ping 通、5555/5557 打不开」的机制。
- casshd3：端口 5555/5557/5559、`listen(128)`、heartbeat 拆到独立 fork 子进程（O_NONBLOCK）、主循环 poll+accept、serve() 加 `alarm(1800)`、启动写 `/dev/kmsg`。

## 10. 下一步（设备恢复后按序执行）

1. 物理长按电源 12 s → 等 3 s → 短按开机 → 插 USB（5555/5557/5559 全超时，软件无入口）。
2. `python D:/deepseek-harness/tmp/a103-sweep.py flash`：上传 boot-A103 → dd 到 `by-name/boot`（= sde50）→ 回读 md5 → reboot → 抓 `dpu_mdss: parent irq=… requested (hwirq=115…)`、`dsi_ctrl_config: CAS28 …`。
3. `python D:/deepseek-harness/tmp/a103-sweep.py sweep`：8 组旋钮组合 A/B（默认 / te1 / ffb1 / te1+ffb1 / block1 / forcecmd / forcecmd+xfer0 / ffb1+forcecmd），每组 `fb0/blank` 触发一次 modeset 后抓 dmesg。
4. 判据：出现 `dsi_poll: waited=… intr=…01`（CMD_DMA_DONE）或 `j1s: prepare 完成` 且 `dpu error` 消失 ⇒ 锁定有效组合；再把它固化为默认值重编。
5. 若全组仍 -110：读 `GICD_ISENABLER3` 确认 bit19 是否被内核置位（**只读，不要写**）；若仍为 0，说明 `dpu_mdss_init()` 的 request_irq 没走到 → 加 `irq_set_irq_type(irq, IRQ_TYPE_LEVEL_HIGH)` + `enable_irq()` 并打印 `irq_get_irq_data()->hwirq` 与 `desc->depth`。

## 11. 环境备忘

- WSL：`wsl.exe -e bash /mnt/d/...`；内联 `bash -lc "…"` 会被拆；偶发 `E_UNEXPECTED` 重试 3 次。
- 设备 shell 只能走 5557（casshd）；`devmem ADDR [WIDTH [DATA]]`，WIDTH 只能 1/2/4/8。
- **禁止读 `/sys/kernel/debug/gpio`（打挂整机）**；**禁止写 GICD_ISENABLER**。
- 打包：`C:\msys64\mingw64\bin\python.exe D:/deepseek-harness/tmp/mk103.py`（runpy 调 `E:/cas-linux/tools/mkbootimg.py`）。
