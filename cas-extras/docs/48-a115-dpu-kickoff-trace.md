# A115：DPU kickoff 全链面包屑 + `cas_vid_force_start`

> 产物 `E:/cas-linux/work/out/boot-A115-cas115.img`（134,217,728 B，md5 `0d6b037d2b8f81cb7b42ea3ddd413127`，sha256 `d60dcde662b65a366fba3850227966df8e7b0baec01d2cbe30134e23a8003b60`），内核 `5.15.195 #43`，Image 35,105,280 B（md5 `26b161d6792c86a1fb17869240d2ef90`）。

## 1. 为什么做 A115

A114（kernel #42）上机后，DSI 控制器侧首次进入「好状态」：

| 寄存器 | A113（错误风暴期） | A114 实测 | 判读 |
|---|---|---|---|
| `LANE_STATUS 0xae940a8` | 0x00001f0f（5 lane 全 STOPSTATE） | **0x00000000** | lane 已退出 STOPSTATE |
| `STATUS0 0xae94008` | 0x00002008（VIDEO_MODE_ENGINE_BUSY 常驻） | **0x00000000** | 引擎不再假忙 |
| `FIFO_STATUS 0xae9400c` | 0xdddd1011（bit0 VIDEO_MDP_FIFO_OVERFLOW） | **0x11111010** | overflow 位已清 |
| `CLK_STATUS 0xae94120` | 0x008043c3（DYN_DSICLK=0） | 0x00c0f7c3 | DYN_DSICLK 仍为 0，其余 dyn 位全 1 |
| `dpu_mdss 4 dsi_isr` | 3.8 亿（39k/s 错误风暴） | **54，恒定不涨** | 错误风暴已静音 |

但屏幕依旧纯黑，且新增三条硬证据：

1. `INTF1_FRAME(0xae6b8ac)` 每秒 +62 —— 时序引擎自己在跑；`INTF1_EN(0xae6b800)=1`。
2. `PP0(0xae71000)` 的 `0x000–0x03c` **全 0** —— pingpong 从未被配置、从未写行。
3. `CTL2(0xae02400)` 的 `CTL_TOP(0x014)=0` / `CTL_FLUSH(0x018)=0` / `CTL_START(0x01C)=0` / `CTL_PREPARE(0x0d0)=0` / `CTL_INTF_FLUSH(0x110)=0` / `CTL_INTF_MASTER(0x134)=0`，而 `CTL_INTF_ACTIVE(0x0f4)=0x2`、`CTL_LAYER0=0x01000002` 有值；`dpu_mdss 0 msm` 中断恒定 164 不涨。

⇒ 结论：**软件侧图层/混合器都配好了，但 kickoff 的 flush/start 从未真正落到 CTL 上，DPU 顶层中断一次都没来**。A115 的任务就是把这条件反射链的每一环钉死。

## 2. 源码前提（本轮复核结论，避免走回头路）

| 结论 | 依据 |
|---|---|
| **video 模式不写 `CTL_START` 是 vendor/mainline 共同设计，不是移植缺陷** | `dpu_encoder_phys_vid_init_ops()`（`dpu_encoder_phys_vid.c:695-722`）无 `trigger_start`，vendor `sde_encoder_phys_vid_init_ops()`（`sde_encoder_phys_vid.c:1296-1323`）同样没有 |
| vendor 只在 vid **disable** 路径手工补 trigger | `sde_encoder.c:3697` `hw_ctl->ops.trigger_flush(); hw_ctl->ops.trigger_start();` |
| `CTL_INTF_MASTER=0` 属正常 | 单 INTF 时 vendor `intf_cfg->intf_master = 0` |
| `CTL_PREPARE` 只在 cmd 模式写 | `dpu_encoder_trigger_kickoff_pending()` 里 `capabilities & MSM_DISPLAY_CAP_CMD_MODE` 才调 `trigger_pending` |
| `INTF1_CFG2=0x10` 是 mainline 正常值 | `dpu_hw_intf.c` 在 `cap & BIT(DPU_DATA_HCTL_EN)` 时写 `intf_cfg2 |= BIT(4)`，`INTF_SC7180_MASK` 含该位 |
| `INTF_ACTIVE_HCTL/ACTIVE_V_*=0` 属正常 | 全屏时 `p->width == p->xres` / `p->height == p->yres`，不置 BIT(29)/BIT(30) |
| `PP0 get_line_count()` 恒 0 属正常 | 依赖 `PP_VSYNC_INIT_VAL`/`PP_SYNC_CONFIG_HEIGHT`，两者为 0 时返回 0 |
| `CTL fetch_pipe` 不走属正常 | `sm8150_ctl[]` features 无 `DPU_CTL_FETCH_ACTIVE` |
| `DISP_INTF_SEL` 无写点是两树共有 | 全树只有 `#define`，无写点 |
| PP 基址 0xae71000 正确 | vendor `qcom,sde-pp-off=<0x71000 …>` 基准 0xae00000；mainline base 0xae01000 + 0x70000 = 同一地址 |

## 3. 十二个锚点（`patch_a115.py` P1–P11 + `patch_a115b.py` P12，全部 `APPLY OK=12 FAIL=0`）

| # | 文件 | 位置 | 内容 |
|---|---|---|---|
| P1 | `dpu_encoder.c` | `#include "disp/msm_disp_snapshot.h"` 之后 | `#include <linux/module.h>` + `cas_vid_force_start`（bool，默认 **true**，0644） |
| P2 | `dpu_kms.c` | `dpu_kms_flush_commit()` | `CAS115 flush_commit: mask=%08x`（循环前）+ `crtc=%d active=%d enable=%d`（循环内） |
| P3 | `dpu_crtc.c` | `dpu_crtc_commit_kickoff()` 的 `if (unlikely(!cstate->num_mixers)) return;` 之前 | `CAS115 crtc_kickoff: crtc=%d num_mixers=%d enc_mask=%08x active=%d` |
| P4 | `dpu_crtc.c` | 同函数 `reinit_completion` 之后 | `CAS115 crtc_kickoff done: play=%u frame_pending=%d` |
| P5 | `dpu_encoder.c` | `_dpu_encoder_kickoff_phys()` 的 `pending_flush = 0x0;` 之后 | `CAS115 kickoff_phys: num_phys=%d cur_master=%d force_start=%d` |
| P6 | `dpu_encoder.c` | 循环内 `if (phys->enable_state == DPU_ENC_DISABLED) continue;` 之前 | `CAS115 kickoff_phys: phys%d state=%d split=%d ctl=%d` |
| P7 | `dpu_encoder.c` | `_dpu_encoder_trigger_start(dpu_enc->cur_master);` 之后 | 强制 `ctl->ops.trigger_start(ctl)` + `CAS115 force_start: ctl=%d pending=%08x rb_flush=%08x` |
| P8 | `dpu_hw_ctl.c` | `dpu_hw_ctl_trigger_flush_v1()` 末尾 | `CAS115 trigger_flush: ctl=%d pmask=%08x intf=%08x m3d=%08x rb=%08x` |
| P9 | `dpu_hw_ctl.c` | `dpu_hw_ctl_trigger_start()` 写 `CTL_START=0x1` 之后 | `CAS115 trigger_start: ctl=%d pmask=%08x rb_start=%08x rb_flush=%08x` |
| P10 | `dpu_hw_intf.c` | `dpu_hw_intf_setup_timing_engine()` 尾部 `PANEL_FORMAT` 之后 | 回读 `FRAME_LINE_COUNT_EN / CONFIG / HSYNC_CTL / VSYNC_PERIOD_F0 / DISPLAY_HCTL` |
| P11 | `dpu_hw_intf.c` | `dpu_hw_intf_enable_timing_engine()` 写后 | `CAS115 intf_en: intf=%d enable=%d rb_en=%08x rb_status=%08x rb_flen=%08x` |
| P12 | `dpu_encoder_phys_cmd.c` | `dpu_encoder_phys_cmd_tearcheck_config()` | `CAS115 tearcheck: pp=%d vsync_hz=%u vtotal=%u vrefresh=%u vdisplay=%u` + `SKIPPED vsync_hz=%u` |

### P7 的实现要点

```c
if (cas_vid_force_start && dpu_enc->cur_master &&
    dpu_enc->cur_master->hw_ctl &&
    dpu_enc->cur_master->hw_ctl->ops.trigger_start) {
	struct dpu_hw_ctl *fctl = dpu_enc->cur_master->hw_ctl;
	fctl->ops.trigger_start(fctl);
	pr_info("CAS115 force_start: ctl=%d pending=%08x rb_flush=%08x\n",
		fctl->idx - CTL_0, fctl->pending_flush_mask,
		DPU_REG_READ(&fctl->hw, 0x018));
}
```

`CTL_FLUSH` 宏只在 `dpu_hw_ctl.c` 内可见（`dpu_encoder.c` 里用它编译报 `error: use of undeclared identifier 'CTL_FLUSH'`），因此回读用字面量 `0x018`。

## 4. 构建与产物

| 项 | 值 |
|---|---|
| 编译 | `cd /home/cas/anyhmos/ack515 && make -j16 ARCH=arm64 LLVM=1 Image`，rc=0、`error:` 0 条 |
| Image | 35,105,280 B，md5 `26b161d6792c86a1fb17869240d2ef90`，`strings \| grep -c CAS115` = 13 |
| Image.boot.a115 | 35,105,280 B，md5 `67744b18f335f352aedf812911b13126`（`patch_image_header.py --offset 0x80000`） |
| boot-A115-cas115.img | 134,217,728 B，md5 `0d6b037d2b8f81cb7b42ea3ddd413127` |
| 内嵌校验 | 偏移 4096 起 35,105,280 B 的 md5 = `67744b18…` = Image.boot.a115（MATCH） |
| 组成 | ramdisk 54,924,971 B / dtb 424,961 B / page 4096 / header v2 / name `cas-5.15` / os 13.0.0 / cmdline 494 字符 |

## 5. 上机判据（`dmesg \| grep CAS115`）

| 序号 | 打印 | 期望 | 说明 |
|---|---|---|---|
| ① | `CAS115 flush_commit: mask=…` | 出现 | 证明 `msm_atomic_commit_tail` 走到了 `flush_commit` |
| ② | `CAS115 flush_commit: crtc=0 active=1 enable=1` | active=1 | `crtc->state->active` 为假时会 `continue`，kickoff 根本不进 |
| ③ | `CAS115 crtc_kickoff: crtc=0 num_mixers=N …` | **N ≥ 1** | `num_mixers==0` 会直接 return —— 这是最可能的静默失败点 |
| ④ | `CAS115 crtc_kickoff done: play=…` | 出现 | 证明整段 kickoff 走完 |
| ⑤ | `CAS115 kickoff_phys: phys0 state=…` | **state ≠ 0**（3=ENABLING/4=ENABLED） | 0=DISABLED 会被 `continue` 跳过，等于不 flush |
| ⑥ | `CAS115 trigger_flush: ctl=2 pmask=… rb=…` | pmask 非 0 | `CTL_FLUSH` 是触发型寄存器，写后读回 0 属正常 |
| ⑦ | `CAS115 trigger_start: ctl=2 rb_start=…` | 出现 | 由 P7 的 force_start 触发 |
| ⑧ | `CAS115 force_start: ctl=2 pending=…` | 出现 | 旋钮生效 |
| ⑨ | `CAS115 intf_timing: rb_flen=…` | **rb_flen = 0x3** | `INTF_FRAME_LINE_COUNT_EN` 之前读到 0，用面包屑确认真伪 |
| ⑩ | `CAS115 intf_en: rb_en=1 …` | rb_en=1 | 时序引擎使能 |
| ⑪ | `CAS115 tearcheck: vsync_hz=…` | 若切 cmd mode，vsync_hz 必须 > 0 | `dpu_kms_get_clk_rate(dpu_kms,"vsync")` 为 0 时 tearcheck 整段跳过 |
| ⑫ | `/proc/interrupts` 的 `dpu_mdss 0 msm` | 开始增长 | 判 DPU 顶层中断是否被 flush 拉起 |

## 6. 上机步骤

```
1) 物理：长按电源 12 s → 等 3 s → 短按开机 → 插 USB
2) ping 169.254.42.1（只认 .cmd 批处理结果，PowerShell 会假失败）
3) C:\msys64\mingw64\bin\python.exe D:/deepseek-harness/tmp/a115-go.py flash
   流程：wait_alive → mkdir /data/fw → 宿主 5598 serve → toybox nc 拉取 → md5 校验
        → dd bs=1M 到 /dev/block/bootdevice/by-name/boot → sync + 回读 md5 → reboot
4) 开机后：C:\msys64\mingw64\bin\python.exe D:/deepseek-harness/tmp/a115-go.py state
5) 若需 A/B：... a115-go.py sweep（cas_vid_force_start = 1 / 0 两组）
```

## 7. 已排除（不要再重复验证）

1. **「DPU 子块基址比 mainline 低 0x1000」** —— 作废。vendor `kona-sde.dtsi` 的 `*-off` 基准是 **0xae00000**，mainline 基准是 **0xae01000**，两套偏移直接相减会差 0x1000；换算后 CTL2 = 0xae02400 / LM0 = 0xae45000 / VIG0 = 0xae05000 / PP0 = 0xae71000 / INTF1 = 0xae6b800 全部一致。**物理证据**：`devmem 0xae03400`（假的 +0x1000 候选）无输出 = 未映射，`0xae02400` 可读写。
2. **`DISP_INTF_SEL`** —— 两树都只有 `#define DISP_INTF_SEL 0x004`，无任何写点。
3. **`CTL_INTF_MASTER`** —— 单 INTF 时 vendor 也写 0。
4. **`INTF_CONFIG2=0x10` 是脏值** —— 是 mainline 在 `DPU_DATA_HCTL_EN` 下的正常写入。
5. **`INTF_ACTIVE_V/H=0` 是根因** —— 全屏时正常。
6. **DPU INTF 内置 TPG** —— mainline 与 vendor 都只有寄存器 `#define`、无实现函数，不能用来自测。
7. **CTL fetch_pipe** —— `sm8150_ctl[]` 无 `DPU_CTL_FETCH_ACTIVE`，不走属正常。
8. **`PP0` 全零 = 没送帧** —— `get_line_count()` 依赖两个同样为 0 的寄存器，PP 计数器不能作为判据；改用 `INTF1_FRAME/LINE` + DSI 中断。
9. **cmd mode 的 `p_mode` 前置短路** —— `if (p_mode == 1) … else if (p_mode == 0) video … else if (DT cas,cmd-mode) …`，默认 0 使 DT 属性永不可达；要切 cmd 必须 `echo 1 > /sys/module/panel_j1s/parameters/mode` 并在 **probe 前**生效（运行期改参数 + rebind 不会重走 DRM modeset，A114 实测无效）。
10. **`dsi_sw_reset()` / `dsi_ctrl_config()` / `dsi_cmd_dma_add()` 与上游/GKI 逐行差异** —— 已逐字比对，无差异。

## 8. 环境备忘

- 工程根 `E:/cas-linux`；工作目录 `D:/deepseek-harness`；内核树 `/home/cas/anyhmos/ack515`；vendor 4.19 树 `/home/cas/anyhmos/ksrc`。
- WSL 多次 `wsl -e bash` 之间 `/tmp` 不可靠 → 日志一律落 `/mnt/d/...`。
- WSL Python 脚本里锚点含制表符必须写 `\t` 转义，否则 `ANCHOR FAIL count=0`。
- `run_code` 里 `process.execPath` 指向 Electron，必须硬编码 `C:\Program Files\nodejs\node.exe`；Python 用 `C:\msys64\mingw64\bin\python.exe`（带 pyserial）。
- 网络判活只认 `PING.EXE` / `.cmd` 批处理；PowerShell 的 `Test-Connection` 会假失败。
- 设备上 `devmem` 对未映射地址**静默无输出**，与「读出 0」必须严格区分。
