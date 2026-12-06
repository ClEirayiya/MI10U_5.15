# A124：J1S 默认切回 video-burst + A121 全量回退（#50）

> 产物：`E:/cas-linux/work/out/boot-A124-video.img` 134,217,728 B · sha256 `eccad785972acfb0d20a41dce205e851bcd94112b3e69a97570cea3957b5de4f` · md5 `e7d6c1b281ff1e2eb001702f769635b3`
> 回滚：A120 `boot-A120-lp-only.img` sha256 `7db3ad0e221b18cdd92d711f07f8a1a5de198476fb9407b0bcd393e194986012` · A121 `boot-A121-tearcheck.img` sha256 `c7a5979cf156dd96e4b54ec3a740d09bc4f14cfddfa2b3c497ee441bb16af2da`

## 1. 为什么放弃 cmd 模式

A116–A121 六版都在 cmd（command mode）路由上打，全部倒在同一处：**`PP_DONE`（`core_irq` idx 8）状态位一次都没有置起**。

| 版本 | 改动 | 现场结果 |
|---|---|---|
| A116 | cmd 路由打点 | `failed wait_for_idle: id:31 ret:-110 pp:0` |
| A117 | 补 CMD MUX / RDPTR 注册 / 去重复 CTL_START | 同上，`PP_DONE=0` |
| A118 | 移植 GPIO66 mdp_vsync + INTF1 TE（守卫未命中） | 同上 |
| A119 | 按活设备树识别 J1S（守卫命中） | `idx450`/`idx43` 增，`idx8=0` |
| A120 | J1S ON 改 LP（首包 DMA bit26 置位） | `idx8=0` |
| A121 | tearcheck 三参数 + `WR_PTR_IRQ` + RDPTR 去门控 | `PP_DONE=0`，592 次 `-110` |

现场寄存器（A122 Debian 侧只读，mmap `/dev/mem`）：`INTR_EN=0x04000100`（bit8 PP0_DONE + bit26 INTF1 **已使能**）、`CTL_TOP=0x00020000`（CMD mode sel 正确）、`CTL_INTF_ACTIVE=0x2`、`INTF_MUX=0`（pingpong_0 绑定正确）、`PP0(0xae71000)` 整块 0x00–0x3C **全 0**、`INTF1 LINE_COUNT=0` 且 `INT_COUNT_VAL` 恒定。

源码对账：vendor 4.19 的 `sde_encoder_phys_cmd_tearcheck_config()` 在 `has_intf_te` 分支下**同样只配 INTF、不写 PP**（互斥 if/else），所以「PP0 全 0」不是偏离；vendor 全树 `grep MDP_SW_TRIGGER|kickoff_mdp|cmd_mode_mdp_trigger` 只命中宏定义与 DUMP_REG_VALUE，**没有任何「每帧把 MDP 帧推给 DSI」的代码**。⇒ cmd 路由缺的不是一个补丁点，而是整条 DSPP→PP→DSI 的硬件握手在本平台（新内核 + 老用户态 + 无 GPU 节点）根本不通。

## 2. 为什么 video-burst 判据链更短

video 模式不使用 tearcheck / kickoff 握手：

- 完成判定 = `dpu_encoder_phys_vid_wait_for_commit_done()` 的 `wait_event_timeout(..., hw_ctl->ops.get_flush_register(hw_ctl) == 0, msecs_to_jiffies(50))`；
- 帧同步 = INTF1 VSYNC 中断（`core_irq` **idx 27**）；
- A34 / A113 / A117 的 video 侧修复早已在树里：`dpu_encoder_phys_vid.c` 无 CAS121 残留、CAS34 共 6 处（`:409` 去 vblank_refcount 门控的 register vsync、`:561` reset 失败不摘中断、`:639` `post_kickoff INTF%d enable_timing(1)`）、`dpu_encoder.c:324` 的 `irq_fallback`。
- **A120 之后从未实测过 video 模式**（A109 打包后从未上机、A121 是 cmd）。

## 3. A124 改了什么（单文件，2 处）

`drivers/gpu/drm/panel/panel-j1s.c`：

```c
-static int p_mode	= 1;		/* 0=video-burst, 1=cmd */
+static int p_mode	= 0;		/* CAS124: 0=video-burst, 1=cmd */
```

```c
 	j1s_build_mode();
+	pr_info("CAS124 j1s: request %s mode (0=video-burst 1=cmd), cmd route retired\n",
+		p_mode == 0 ? "video-burst" : (p_mode == 1 ? "cmd" : "dt"));
 	if (p_mode == 1)
```

同轮把 A121 的四个 DPU 文件整包回退到 A120 基线（`dpu_encoder_phys_cmd.c` / `dpu_hw_intf.c` / `dpu_hw_pingpong.c` / `dpu_hw_pingpong.h`），复原 SHA256：

```
dpu_encoder_phys_cmd.c  3dfcef19de11a9dee1bdbf521b346a3c2387b289f9ae66262384400d5d4181fa
dpu_hw_intf.c           d25ef25585603042e7e702f127a8811b786a635c8356bc01a7053b5ef6c6f9de
dpu_hw_pingpong.c       725d14d1dc83c8718d6fb8bba60706236a31ebdaa377fe1b6c299063314d31f0
dpu_hw_pingpong.h       984dd90affecd2f3bc0a8d61a16be587c76ce69ccd5a5d00694a695280716f81
```

其余全部不动：DSI 驱动 / DTB（`cas-pin-seg-a86.dtb` 424,961 B）/ A98 initramfs / A119 catalog 守卫 / A120 的 LP 消息标志 / 面板时序 / DSC 跳过策略。

**依据**：`dsi.c:20`、`dsi_host.c:1275/2991/3012` 都用 `dsi->mode_flags & MIPI_DSI_MODE_VIDEO` 决定编码器类型，`p_mode=0` 时 `j1s_probe()` 置 `MIPI_DSI_MODE_VIDEO | MIPI_DSI_MODE_VIDEO_BURST` ⇒ 自动走 `dpu_encoder_phys_vid`。

## 4. 主机侧验证

| 检查 | 结果 |
|---|---|
| 补丁锚点 | 2 处 count=1，`A124_SOURCE_PREPARE_OK` / `CHECK_BASE_OK` / `APPLY_OK` / `CHECK_OK` |
| 补丁 sha256 | `17a47cb51bd471751d85bd18b5b2a9abd82d8337c0a50dfafbef54098122e0cf`（1,807 B） |
| 反向 diff | `A124_REVERSE_DIFF_OK`（`git apply --reverse --check` 通过） |
| 编译 | `A124_BUILD_EXIT=0`，无 `Error 1`；版本串 `Linux version 5.15.195 (root@localhost) (Ubuntu clang version 18.1.3 (1ubuntu1), Ubuntu LLD 18.1.3) #50 SMP PREEMPT Sat Dec 5 05:49:27 CST 2026` |
| 链接镜像 | `Image 35,105,280 B` raw sha256 `7a90fb8d0c544c7e203186fee0ab6fdef09456d3fce48bd50374290728b964d6` |
| 头部补丁 | `Image.boot.a124` 35,105,280 B sha256 `cf03b7cac698fae416a6adb0f1769ad22cf4e107e6a99c7962815ba5f28d0c47`，first16 `4d 5a 40 fa ff ff 6c 14 00 00 08 00 00 00 00 00` |
| 打包 | kernel 35,105,280 / ramdisk 54,924,971 / dtb 424,961 / header v2 1660 / page 4096 / name `cas-5.15` |
| 回读 | magic `ANDROID!`、cmdline 494 字符且与 `cmdline-a92.txt` 逐字节相同（含 `cas.android=1`）、kernel 段与 ramdisk 段 sha256 均与源文件一致、kernel 内 `#50 SMP` 与 `CAS124 j1s: request %s mode` 均在 |
| dtb 段 | 偏移 90,038,272 起 424,961 B 与 `cas-pin-seg-a86.dtb` sha256 完全一致（后续三个 `d00dfeed` 是同源 FDT 拼接副本，属既有打包形态） |

**boot v2 头字段偏移备忘**（本次踩坑）：`header_size` 在 **1644**、`dtb_size` 在 **1648**、`dtb_addr` 在 **1652**；`rec_dtbo_size/off` 在 1632/1636；`extra_cmdline` 在 608（1024 B）。按 44 读 `dtb_size` 会得到 436,208,003 这类垃圾值。

## 5. 上机判据

刷入后等 90 s，取 `dmesg`：

```
dmesg | grep -E "CAS124|CAS34 vid|vblank timeout|panel dead|wait_for_idle|j1s: probe"
```

| # | 判据 | 期望 |
|---|---|---|
| 1 | `CAS124 j1s: request video-burst mode (0=video-burst 1=cmd), cmd route retired` | 必现 |
| 2 | `j1s: probe OK（… video-burst …）` | 必现 |
| 3 | `j1s: mode 1080x2340 clock=157192 kHz h 16/8/8 v 4/8/4 → 59.99 Hz` | 必现 |
| 4 | `CAS34 vid: register vsync irq idx=27 ret=0 refcnt=N` | ret 恒 0 |
| 5 | `CAS34 vid: post_kickoff INTF1 enable_timing(1)` | 每帧出现 |
| 6 | `failed wait_for_idle … pp:0` | **应为 0 次** |
| 7 | `panel dead` | 应为 0 次 |
| 8 | `/sys/kernel/debug/dri/0/debug/core_irq` | `idx:27`（INTF1 VSYNC）持续增长；`idx:8` 无意义 |
| 9 | `vblank timeout` | 若出现 = `CTL_FLUSH` 写下去没清回 0 |
| 10 | 屏幕实物 | 应出现画面（哪怕花屏/雪花也算打通） |

## 6. 上机步骤

设备上一轮在 Debian 里 `echo ae00000.mdss > /sys/bus/platform/drivers/msm/unbind` 后卡死（gadget 仍枚举但 IP/用户态全死），先物理恢复：

1. **长按电源 12 s** 强制断电 → 等 3 s → **短按电源** 开机 → 插 USB。
2. 进 fastboot（音量下 + 电源）后：

```bat
C:\Users\User\AppData\Local\Android\Sdk\platform-tools\fastboot.exe devices
C:\Users\User\AppData\Local\Android\Sdk\platform-tools\fastboot.exe flash boot E:\cas-linux\work\out\boot-A124-video.img
C:\Users\User\AppData\Local\Android\Sdk\platform-tools\fastboot.exe reboot
```

3. 若设备能正常起 Android（`sys.boot_completed=1`、5557 可连），按第 5 节取判据；若起不来，回滚 A120。

## 7. 已排除清单（不要再改）

| 项 | 结论 |
|---|---|
| INTF timing engine 开关 | 两树 cmd 模式都不开，属正常 |
| `INTF_DSI_CMD_MODE_TRIGGER_EN 0x084` | 两树全无写入点 |
| `DSI_CMD_MODE_MDP_SW_TRIGGER 0x94` | vendor 4.19 全树也无写入 |
| `max_cmd_packets_interleave` | CAS116 输出与 vendor 逐位吻合 |
| `CTL_INTF_MASTER` / `bind_pingpong_blk` | 现场 `INTF_MUX=0` 已正确 |
| `CTL_TOP` CMD 位 | 现场 `0x00020000` = BIT(17) 正确 |
| PP flush 组 | mainline/vendor 都无 PP flush 位（PP 由 LM 位覆盖） |
| `REG_DSI_TRIG_DMA 0x8c` vs vendor 0x90 | `io_offset=4` 同址，已定案 |
| `config_clk_gating` | `enable=true` 是**关钟**，方向反 |
| tearcheck 三参数 + `WR_PTR_IRQ` + RDPTR 去门控 | A121 实测无效 |
| 每帧写 0x94 / CTL 触发 DSI | vendor 无此代码 |

## 8. 下一步（若 A124 仍黑）

1. 若判据 1–5 全绿但屏幕仍黑：问题已不在 DPU 帧握手，转查 **DSI video 通路**（`VID_MODE_EN`、`DSI_VIDEO_MODE_CTRL`、`DSI_ERR` 掩码、`dsi_isr` 计数）——A114 的 `cas_video_toggle` 在 video 模式才会生效。
2. 若 `vblank timeout` 大量出现：读 `CTL_FLUSH`（`0xae02418`）与 `CTL_INTF_FLUSH`（`0xae02510`），确认 `update_pending_flush_intf_v1()` 是否在 flush 前被调用。
3. 若 `j1s: probe` 报错或 `CAS124` 未出现：查 DTB 的 `cas,cmd-mode` 属性是否覆盖了 `p_mode`（`j1s_probe()` 里 DT 分支优先）。
