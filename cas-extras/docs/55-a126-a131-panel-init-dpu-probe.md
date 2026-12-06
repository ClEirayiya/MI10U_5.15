# A126–A131：面板初始化定案（readid / DSC / TE）与 DPU 取证明细

> 产物根 `E:\cas-linux`；内核树 `/home/cas/anyhmos/ack515`（5.15.195）。
> 本文件覆盖 A126–A131 六个版本的改动、实测与判据。全部实机读数来自 A128（#53）与 A129（#54）。

## 1. 结论速览

| 版本 | 内核 | 核心改动 | 实测结果 |
|---|---|---|---|
| A126 | #52 | prepare 末尾补亮度、CAS126 打点 | 亮度命令 `0x51 00 00 0f ff` 在 `0x29` 之前下发 |
| A127 | #53 前 | 复核 dvdd 三路 | `regulator.10 vreg_l2c_1p2` enabled |
| A128 | #53 | DTS 加 `vreg_l2c_1p2` + panel 第三路 dvdd；`p_readid=1`（有害） | 三路电源全 enable；但开机 58 条 on-command 全部 `-110` |
| A129 | #54 | `p_readid=0` + 恢复 DSC `0x90/0x93` + `0x35` 不再跳过 + DPU cache memset + `cas_rx_eio` | 58 条零超时；`skipdsc=0` 重初始化后 **TE 开始周期性跳变** |
| A130 | #55 | `p_skip_dsc` 默认 0 + CAS130 打点 | 已编成，未单独上机 |
| A131 | #56/#57 | DPU 四条打点 + panel 三旋钮（dscval / skipreset / tracecmds） | `boot-A131b-probe.img` 待刷 |

## 2. 面板初始化链的两个致命默认值

### 2.1 `p_readid = 1`（A128 引入，A129 修掉）

A128 开机 dmesg 原文：

```
[0.964102] j1s: DCS 0x0A ret=-110 val=0x00
[1.367991] j1s: DCS 0x04 ret=-22 id=00 00 00
[1.772001] j1s: on-command 第 1 条失败 dtype=0x39 len=5: -110
```

机制：面板不回读（j1s 的 0x0A/0x04 读没有 DCS 回包能力），两次读把 DSI 命令引擎留在 busy 态；随后 58 条初始化命令一条都发不出去。**A129 把默认改 0 后，同一台机器 58 条全部成功、0 条 `dsi_poll`、0 条 `-110`。**

现场验证方法（不需重刷）：

```sh
echo 0 > /sys/module/panel_j1s/parameters/readid
echo 1 > /sys/class/graphics/fb0/blank; sleep 1
echo 0 > /sys/class/graphics/fb0/blank
```

### 2.2 DSC 两条（`0x90 01` / `0x93 …`）

原厂 on-command 表（`cas-merged.dts:26564` 起、`work/panel/j1s_mp_bytes.json`）共 58 条，尾部顺序固定：

```
#47 f0 55 aa 52 00 00
#48 15 01 … 02 90 01          ← SET_DSC 使能
#49 39 01 … 13 93 ab 28 00 0c 02 00 02 0e 01 1f 00 07 08 bb 08 7a 10 f0   ← DSC PPS
#50 15 01 … 02 03 11          ← SET_PIXEL_FORMAT = RGB888
#51 05 01 … 02 2c 00
#52 15 01 … 02 35 00          ← SET_TEAR_ON
#53 15 01 … 02 53 20
#54 39 01 … 05 51 00 00 0f ff ← 亮度 0x0FFF
#55 39 01 … 05 2a 00 00 04 37
#56 39 01 … 05 2b 00 00 09 23
#57 05 01 … 02 11 00
#58 05 01 … 02 29 00
```

A129 现场 A/B（同一内核、同一开机，仅改 `skipdsc`）：

| 参数 | on-command 条数 | TE（cas-te.ko, n=4000, step=200µs） |
|---|---|---|
| `skipdsc=1`（默认） | 55（跳 0x2C/0x90/0x93） | `first=0 hi=0 lo=4000 trans=0` |
| `skipdsc=0` 现场改 | 57（只跳 0x2C） | `first=0 hi=98 lo=3902 trans=192`（≈48 kHz 采样下 192 次跳变） |

复测 2 ms×2000：`hi=44 lo=1956 trans=88`。⇒ **DSC 两条是面板进入扫描态的必要条件，TE 恒 0 的直接原因就是它们被跳过。**

## 3. A129/A130/A131 改动清单（全部已在树里）

### 3.1 panel-j1s.c

```
:96   static int p_readid = 0;        /* CAS129: 默认不读回 */
:107  static int p_skip_dsc = 0;      /* CAS130: default SEND DSC */
:109  static int p_tear_on = 1;
:111  static int p_dsc_val = 1;       /* A131: 0x90 payload 现场可调 */
:113  static int p_skip_reset;        /* A131: 跳过硬复位 */
:115  static int p_trace_cmds;        /* A131: 逐条打印 */
```

跳过逻辑（`j1s_send_cmds`）：

```c
if (video && len >= 1 && payload[0] == MIPI_DCS_WRITE_MEMORY_START) { skipped++; continue; }
if (p_skip_dsc && len >= 1 && (payload[0] == 0x90 || payload[0] == 0x93)) { skipped++; continue; }
if (!p_tear_on && len >= 1 && payload[0] == MIPI_DCS_SET_TEAR_ON) { skipped++; continue; }
if (len >= 2 && payload[0] == 0x90) {   /* A131: 覆写 DSC 使能位 */
    u8 tmp[8]; if (len > sizeof(tmp)) len = sizeof(tmp);
    memcpy(tmp, payload, len); tmp[1] = (u8)(p_dsc_val & 1);
    ret = j1s_xfer(dsi, dtype, tmp, len, flags);
    …
}
```

### 3.2 dpu_hw_interrupts.c（A129）

`dpu_hw_intr_disable_irqs()` 的 for 循环之后补：

```c
/* CAS129: preinstall 把硬件 INTR_EN 清零但不清 cache，导致后续
 * enable_irq_locked() 命中 "already set" 分支而整段跳过寄存器写。 */
for (i = 0; i < ARRAY_SIZE(dpu_intr_set); i++)
    intr->cache_irq_mask[i] = 0;
```

### 3.3 dsi_host.c（A129）

`cas_rx_eio` 旋钮：读命令无回包时默认返回 0（不打断命令流），置 1 才返回 `-EIO`。

### 3.4 DPU 四条打点（A131，内核 #56 起）

| 位置 | 打印 | 判读 |
|---|---|---|
| `dpu_hw_ctl_trigger_flush_v1()` | `CAS131 flush_v1: ctl=%d n=%d pending=%08x intf=%08x merge=%08x`（前 8 次 + 每 1024 次） | `pending` 是否含 BIT31 ⇒ `update_pending_flush_intf` 是否被调用 |
| `dpu_hw_intr_enable_irq_locked()` | `CAS131 irq_en: idx=%d reg=%d en=%08x rb=%08x` | `rb` 是否等于 `en` ⇒ 寄存器是否真写进 |
| `dpu_hw_intf_enable_timing_engine()` | `CAS131 intf%u timing_en=%u rb=%08x cfg=%08x status=%08x` | `rb` bit0 = 时序引擎是否真开 |
| `dpu_hw_pp_setup_te_config()` | `CAS131 pp%u tear: …` + `CAS131 pp%u regs: sync_cfg/height/int_cnt/line_cnt/rdptr/tear_en` | tearcheck 九寄存器实值，`int_cnt`/`line_cnt` 是否动 |

## 4. 产物哈希

| 版本 | 文件 | 大小 | sha256 | md5 |
|---|---|---|---|---|
| A130 | `work/out/boot-A130-dsc.img` | 134,217,728 | `1a59e53f8b36f7e19dbe7d772d1129e5c0daea8714525f9b45aa24e31405afb0` | `f16f74d45c108c351b0811f78642716c` |
| A131 | `work/out/boot-A131-probe.img` (#56) | 134,217,728 | `8f455cd65c876240901504ea2429ce466563122ae7de974bdb621de7ee9921b7` | `07452fe50170f50e17a35a5aa12ed604` |
| A131b | `work/out/boot-A131b-probe.img` (#57, 含 PP 回读) | 134,217,728 | `4a2a56d89d677b525f1231591c16b98f24307fef6b9c438ecdcd314a5e5de405` | `0e234022455143bb8cef15053c79bf55` |

内核 Image：

- #55：35,105,280 B sha256 `8cf01548541f235c55b8566032c5ac1d0d6c2f75c8aa95100cd7c81cef7cea1b`
- #56：35,105,280 B sha256 `660a0bfb56078204d2fc97dfec88ac4342e29c27b62134112b38ce9294ce74e0`
- #57：35,105,280 B sha256 `a1659e0df49b5f466a9c5111b8fe4dde0f78d67e940984857d82384200ba23cd`

boot 头固定参数：kernel @0x8000 / ramdisk @0x1000000 / second 0 @0xf00000 / tags 0x100 / dtb 0x8000000 / page 4096 / header v2 / name `cas-5.15` / cmdline 494 字符（`cas.android=1 audit=0 fw_devlink=permissive transparent_hugepage=never`）。素材：`initramfs.debian-a98.cpio.gz` 54,924,971 B、`cas-pin-seg-a128.dtb` 425,831 B。

## 5. A131b 上机判据（一次开机全部可判）

```sh
dmesg | grep -E 'CAS130|CAS131' | tail -60

# 1. 参数默认值
#    CAS130 j1s: skipdsc=0 tearon=1 readid=0
#    CAS131 j1s: dscval=1 skipreset=0 tracecmds=0

# 2. flush 是否带 INTF 位
#    CAS131 flush_v1: ctl=2 n=0 pending=80000041 intf=00000002 …   ← 好
#    CAS131 flush_v1: ctl=2 n=0 pending=00020041 intf=00000000 …   ← 坏（未调 update_pending_flush_intf）

# 3. 中断是否真使能
#    CAS131 irq_en: idx=26 reg=0 en=04000000 rb=04000000

# 4. INTF 时序引擎
#    CAS131 intf1 timing_en=1 rb=00000001 cfg=…

# 5. PP0 是否在扫
#    CAS131 pp0 tear: vsync_mode=… / CAS131 pp0 regs: int_cnt=… line_cnt=…
```

## 6. 现场旋钮（无需重刷）

| 参数 | 路径 | 用途 |
|---|---|---|
| `dscval` | `/sys/module/panel_j1s/parameters/dscval` | 0 = 发 `0x90 00`（DSC 关闭）但仍发 PPS，测「非压缩流是否能显示」 |
| `skipreset` | `…/skipreset` | 1 = 跳过硬复位，验证「ABL 已初始化、二次复位把面板打回」假说 |
| `tracecmds` | `…/tracecmds` | 1 = 逐条打印初始化命令索引 |
| `readid` | `…/readid` | 必须 0 |
| `skipdsc` | `…/skipdsc` | 默认 0（发 DSC） |
| `tearon` | `…/tearon` | 默认 1（发 0x35） |
| `cas_vid_force_start` | `/sys/module/msm/parameters/cas_vid_force_start` | video 路径写 `CTL_START` 的唯一来源（默认 true） |

## 7. 禁区（长期有效）

1. `cat /sys/kernel/debug/gpio` → `msm_gpio_dbg_show` SError panic，整机重启（pstore 有完整栈）。
2. `devmem 0xae6a800` / `0xae6a804`（INTF_1 块，未开时序引擎时读）→ Bus error，拖死整机。
3. 对运行中的 `ae00000.mdss` 做 `unbind` → DRM/fbdev/网络共用路径全死。
4. `readid=1` + `fb0/blank` 重初始化组合容易把 shell 打死（DCS 读超时叠加）。

## 8. 下一步（A132 方向）

1. 刷 `boot-A131b-probe.img`，按第 5 节五项判据定位 DPU 卡点（flush 位 / irq_en / timing_en / PP0）。
2. 现场 sweep `dscval=0`（DSC off + PPS）与 `skipreset=1`。
3. 若 flush 缺 BIT31 且 irq 未使能 → A132 在 `dpu_encoder_phys_vid_enable()` 里补 `update_pending_flush_intf` 调用时机 / 在 `dpu_kms_enable_vblank` 路径补 `dpu_core_irq_register_callback`。
4. 若两者都正常但 PP0 仍不动 → 转 SMMU（`cbfrsynra=0x820` context fault，fsr=0x402）与 DPU 帧缓冲 IOVA。
5. 若 PP0 正常、INTF 时序也开而屏幕仍黑 → DSC 压缩流成为唯一剩余项（5.15 无 DPU DSC，需移植 `sde_hw_dsc.c` 273 行 + catalog/encoder/PP 绑定）。

## 9. 地址口径纠正（2026-12-06 22:40 复核，长期有效）

`dpu_reg_read/write` 的绝对地址 = `base_off + blk_off + reg_off`，其中 `base_off = dpu_kms->mmio`
= `msm_ioremap(pdev, "mdp")` = `mdp@ae01000`（不是 `mdss@ae00000`）。

| 块 | catalog base | 物理绝对地址 | 说明 |
|---|---|---|---|
| PP0 pingpong_0（PP_BLK_TE，带 TE2） | 0x70000 | **0xae71000** | 之前读的就是它，全 0 是真读数 |
| PP2 pingpong_2 | 0x71000 | 0xae72000 | 无 TE2 |
| INTF1（DSI0） | 0x6A800 | **0xae6b800** | 早期把 0xae6b8xx 当 intf_3 是错的，它就是 INTF1 |
| CTL2 | 0x1400 | 0xae02400 | 与现场一致 |
| DPU 顶层 INTR_EN | 0x0 + 0x010 | 0xae01010 | 与现场一致 |
| INTF1 中断 EN | 0x6A800 + 0x1c0 | **0xae6a9c0** | 中断寄存器不在 INTF 块内，单独一段 |

⇒ `devmem 0xae6a800` 落在 **未映射空洞**（相对 0x69800），必然 Bus error；这条禁区不是「INTF 块危险」，而是「该地址根本不是寄存器」。
⇒ 正确的 INTF1 只读入口是 0xae6b800 起；但为安全仍建议只通过内核打印读，不再用 devmem 碰 INTF/CTL 块。
