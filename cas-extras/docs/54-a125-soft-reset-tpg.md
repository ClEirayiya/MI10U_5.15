# 54 · A125：DSI 软复位常驻（疑为「全黑」根因）+ TIMING_DB_MODE + TPG 棋盘格

日期：2026-12-05 18:20 CST
上一版：A124（`boot-A124-video.img` sha256 `eccad785…`，内核 #50，video-burst）
用户实测反馈（m24855）：**「d」= 完全无反应，背光都不亮**

---

## 1. 结论先行

A124 上机现场 `DSI_STATUS0`（`0xae94008`）读回 **`0x00000000`**，即
`VIDEO_MODE_ENGINE_BUSY(0x8)` 恒为 0 —— **DSI 视频引擎从未发送过任何一个视频包**。
而 j1s 的 54+ 条 DCS（含 `0x11` sleep-out、`0x51` 亮度、`0x29` display-on）全部走命令 DMA，
在 `pre_enable` 阶段就已经成功送达（日志「on-command 回放完成」）。

于是画面变成：面板已 display-on，但 GRAM 里从来没有像素 → **扫描全黑**。
AMOLED 全黑与断电在肉眼下完全一致，这就是用户看到的「完全无反应、背光都不亮」。

## 2. 根因：`cas_lane_unstick` 把 `DSI_SOFT_RESET.bit0` 常驻为 1

`drivers/gpu/drm/msm/dsi/dsi_host.c` `dsi_op_mode_config()`（A114 引入）：

```c
if (enable && video_mode && cas_lane_unstick) {
        ...
        dsi_write(msm_host, REG_DSI_RESET, (u32)cas_lane_reset_val);  /* 0x00200b3f */
        wmb();
        dsi_write(msm_host, REG_DSI_CTRL, dsi_ctrl);
}
```

`cas_lane_reset_val` 默认 `0x00200b3f`，**bit0 = 1**。
而 vendor `dsi_ctrl_hw_cmn_soft_reset()`（`ksrc/techpack/display/msm/dsi/dsi_ctrl_hw_cmn.c:168`）的形态是：

```c
DSI_W32(ctrl, DSI_SOFT_RESET, 0x1);
udelay(1);
DSI_W32(ctrl, DSI_SOFT_RESET, 0x0);   /* 必须写回 0 */
```

即 **bit0 是「触发位」，不是「电平位」**。我方把它常驻为 1，等于把整个 DSI 控制器
（含视频引擎）永久按在软复位里。

### 2.1 为什么 A113/A114 当时看起来是「修好了」

A113 观测到写 `0x00200b3f` 后：`LANE_STATUS` 从 `0x1f0f` → `0`、`STATUS0` 从 `0x2008` → `0`、
39k/s 的 DSI 错误中断风暴停止。
当时的解读是「解锁成功」。

实际发生的事情是：**控制器被复位掉，所以错误自然消失**。
`STATUS0` 从 `0x2008`（`VIDEO_MODE_ENGINE_BUSY`）变成 `0` 不是「空闲」，是「死」。
这是一个把故障信号当成成功信号的典型误判，本轮予以纠正。

### 2.2 旁证

- `dsi_sw_reset()`（`dsi_host.c:1350`）本来就写成 1 → udelay → 0，与 vendor 一致 —— 说明代码库里
  正确的写法早已存在，只是 `cas_lane_unstick` 这条 later patch 用了错误的语义。
- A124 现场 `CAS114 lane_unstick: rst=00000b1f`（读回 bit0=1、bit1-4=1，即 lane 复位位被拉高），
  与「视频引擎不 busy」互为因果。

## 3. 第二处缺口：`DSI_DSI_TIMING_DB_MODE` 从不清零

vendor `dsi_ctrl_hw_cmn_video_engine_setup()`（`dsi_ctrl_hw_cmn.c:486-513`）末行：

```c
/* Disable Timing double buffering */
DSI_W32(ctrl, DSI_DSI_TIMING_DB_MODE, 0x0);
```

`DSI_DSI_TIMING_DB_MODE` vendor 偏移 `0x01E8` → mainline 编号 `0x1e4`。
mainline `dsi.xml.h` **完全没有这个宏**，`dsi_host.c` 也从不写。
若该位被 ABL 置 1，`ACTIVE_H/ACTIVE_V/TOTAL/ACTIVE_HSYNC/ACTIVE_VSYNC_VPOS` 全部停在影子集里，
视频引擎会继续跑旧时序（或压根不跑）。

## 4. 第三处：`cas_video_toggle` 默认拉车 1 秒

`cas_video_toggle = 1` + `cas_video_toggle_ms = 1000`：每次 enable 后把 `VID_MODE_EN` 清掉 1 秒再写回。
在 A114 的语境里它是「把视频引擎从 BUSY 唤醒」的尝试；在软复位已修好的前提下它只是**额外延迟 1 秒**，
A125 默认改为 0。

## 5. A125 的四处改动（全部落在 `dsi_host.c`）

| # | 位置 | 改动 | 默认值 |
|---|------|------|--------|
| A1 | knob 区 | 新增 `cas_lane_reset_pulse` | **1**（脉冲形态） |
| A2 | knob 区 | 新增 `cas_timing_db_off` / `cas_dsi_tpg` | 1 / 1 |
| A3 | define 区 | 新增 `REG_DSI_DSI_TIMING_DB_MODE 0x1e4` | — |
| A4 | `dsi_timing_setup()` video 分支 | flush 前先写 `DB_MODE=0` | — |
| A5 | `dsi_op_mode_config()` | `RESET=1 → udelay(1) → RESET=0` | — |
| A6 | `msm_dsi_host_enable()` 末尾 | 调 `msm_dsi_host_test_pattern_en(host)` 打棋盘格 | — |
| A7 | knob 区 | `cas_video_toggle` 默认 1 → 0 | 0 |

### 5.1 A5 代码

```c
if (cas_lane_reset_pulse) {
        dsi_write(msm_host, REG_DSI_RESET, 0x1);
        wmb();
        udelay(1);
        dsi_write(msm_host, REG_DSI_RESET, 0x0);
} else {
        dsi_write(msm_host, REG_DSI_RESET, (u32)cas_lane_reset_val);
}
wmb();
```

### 5.2 A6 代码（判据一次性打全）

```c
if (cas_dsi_tpg && (msm_host->mode_flags & MIPI_DSI_MODE_VIDEO) && !cas_force_cmd_mode) {
        msleep(30);
        msm_dsi_host_test_pattern_en(host);
        msleep(40);
        pr_info("CAS125 tpg: st0=%08x lane=%08x fifo=%08x clkst=%08x vid0=%08x vid1=%08x "
                "total=%08x acth=%08x actv=%08x hsync=%08x vsync=%08x db=%08x flush=%08x\n", ...);
}
```

TPG 依据 `dsi_host.c:3211 msm_dsi_host_video_test_pattern_setup()`：
`TPG_MAIN_CONTROL(0x198)=0x100`（棋盘格）、`TPG_VIDEO_CONFIG(0x1a0)=BPP(24bpp)|RGB`、
`TEST_PATTERN_GEN_CTRL(0x158) |= VIDEO_PATTERN_SEL(MDSS_GENERAL=3)`，最后 `|= EN(0x1)`。
该函数在上游**没有任何调用者**（`msm_dsi_manager_tpg_enable()` 也无人调用），所以要靠本轮新增旋钮触发。

## 6. 构建与产物

- 补丁脚本 `D:/deepseek-harness/tmp/patch_a125.py`，**7 锚点 count=1、APPLY OK=1 FAIL=0**，
  `dsi_host.c` 94,811 → 98,011 B，`CAS125` 计数 8。
- 编译：`make -j16 ARCH=arm64 LLVM=1 Image` → rc=0、`Error 1` = 0。
- 版本串：`Linux version 5.15.195 (root@localhost) (Ubuntu clang version 18.1.3 (1ubuntu1), Ubuntu LLD 18.1.3) #51 SMP PREEMPT Sat Dec 5 18:11:52 CST 2026`。
- `arch/arm64/boot/Image` 35,105,280 B sha256 `4cebf99af49cc110bcda3a4eb5cdff0bbc2c134ae46bcbfcedb0cfd024e04374`。
- `Image.boot.a125` 35,105,280 B sha256 `be947b2c22fe3de0938187d432ebb532629f2618a2aab895eeb3aa7e2b790197`（`--offset 0x80000`）。
- `E:/cas-linux/work/out/boot-A125-tpg.img` 134,217,728 B
  **sha256 `66e496d53e8f7a4a36cb6763f8e5bc7cfcca43eaac4909e858dc2aca554b1fa5`**，
  kernel 35,105,280 / ramdisk 54,924,971 / dtb 424,961 / header v2 / name `cas-5.15` / cmdline 494 字符。
- `strings Image | grep -c CAS125` = **1**（唯一 pr_info，符合预期；`cas_` 旋钮名不在 strings 里）。

## 7. 上机判据（按重要性排序）

1. **屏幕现象**：
   - **出现黑白棋盘格** → 面板 + PHY + 时序全部正常，故障纯在 DPU→DSI，后续只需修 DPU 侧；
   - **仍全黑** → 面板从未被点亮（供电 / DCS / 复位），与 DPU 无关，转查电源与 `0x29`。
2. `dmesg | grep CAS125` 必须出现，且 `st0` 的 bit3（`VIDEO_MODE_ENGINE_BUSY`）**应为 1**。
3. `db=` 应为 `0x00000000`（`TIMING_DB_MODE` 已清零）、`flush=` 应为 `0x00000001`。
4. `total=` 应为 `0x09350457`（h_total 1112 = 0x458 − 1 = 0x457，v_total 2356 = 0x934 − 1 = 0x933；
   实际按 `DSI_TOTAL_H_TOTAL(h_total-1) | V_TOTAL(v_total-1)<<16` 组装）。
5. `acth=` / `actv=` 非 0 且符合 1080x2340。
6. `CAS114 lane_unstick` 日志里的 `rst=` 应变成 `00000000`（脉冲已归零）。
7. `failed wait_for_idle` / `panel dead` / `vblank timeout` 计数应为 0。

## 8. 上机步骤（需物理操作）

1. 长按电源键 **12 s** 强制断电；
2. 等 **3 s**；
3. **短按**电源键开机（不要进 recovery/fastboot）；
4. 插 USB（gadget 会枚举成 `CAS0001`，COM8 + NCM）；
5. 宿主执行 `C:\msys64\mingw64\bin\python.exe D:/deepseek-harness/tmp/a125go.py flash`；
6. 重启后看屏幕 + 执行 `... a125go.py observe`。

## 9. 若 TPG 仍全黑：下一步

- 面板供电：确认 `vci`(3.0 V) / `vddio`(1.8 V) 实际电压。PMIC 未 probe（SPMI sid=10 事务失败），
  只能靠 ABL 遗留状态；若 ABL 已经关掉面板轨，我方无从恢复，需要先把 SPMI 打通。
- DCS 是否真到达面板：`p_readid=1` 读 `0x0A`（get_power_mode）与 `0x04`（get_display_id），
  拿到非 0 值即证明面板在线且能回话。
- `0x29` display-on 之后的 wait 是否足够；`j1s_enable()` 里的 `0x53 0x20` 是否被拒。

## 10. 相关档案

- `docs/53-a124-video-mode.md`（A124，cmd 模式退场的六版对照）
- `docs/45-a111-a112-dsi-irq-dma.md`（DSI 寄存器编号体系与 CLK_STATUS 位定义）
- `docs/44-a107-a110-w125-port.md`（W125 死因链与 DPU 中断）
