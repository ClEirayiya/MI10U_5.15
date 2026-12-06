# 02 — 显示子系统 bring-up 施工图（cas）

> 显示是这台机器移植的**第一难关**，也是最大风险点：面板驱动、OLED 供电（lab/ibb）在主线都没有现成实现。
> 本文件给出"分三步走、每步都可验证"的施工方案，目的是把"能不能点亮"这个不确定性在 **M3 之前**就消除。

---

## 0. 源码级复核结论（2026-11-18，linux-5.15.148 实测，可复核）

证据文件：`docs/05-mainline-verified.md`（92 项检查，全部对真实源码做存在性 + 正则命中）。
本机源码树：`E:\cas-linux\work\kernelsrc\linux-5.15.148`；工具：`tools/verify_mainline.py`。

| 环节 | 主线 5.15.148 实测 | 结论 |
|---|---|---|
| DPU / SDE | `dpu_hw_catalog.c` 含 `sm8250` 与 `DPU_HW_VER_600`；`sm8250.dtsi:2586 mdss@ae00000` | ✅ 零改动 |
| DSI 控制器 | `dsi_cfg.c:283` 有 `MSM_DSI_6G_VER_MINOR_V2_5_0` + `msm_dsi_6g_v2_host_ops`；dtsi 用通用 `qcom,mdss-dsi-ctrl`，版本由硬件寄存器自动识别 | ✅ 零改动（不需要为 v2.4/v2.5 单独适配） |
| DSI PHY | `drivers/gpu/drm/msm/dsi/phy/dsi_phy_7nm.c` 含 `DSI_PHY_7NM_QUIRK_V4_1`（第 43 行 define，第 1067/1115 行两处 cfg 使用） | ✅ 零改动 |
| dispcc | `drivers/clk/qcom/dispcc-sm8250.c` 存在；dtsi `dispcc: clock-controller@af00000` | ✅ 零改动 |
| **DSC（压缩）** | `drivers/gpu/drm/msm/dsi/dsi_dsc.c` **不存在**；`disp/dpu1/dpu_hw_dsc.c` **不存在**；`dsi_host.c` 0 处 `dsc`；但通用 `drivers/gpu/drm/drm_dsc.c` **存在** | ❌ 必须从 6.0 backport（通用 helper 已在，可减少工作量） |
| 面板驱动 | 无 1080×2340 cmd-mode 同名面板；**`panel-visionox-rm69299.c` 存在**（visionox，DSC 相关写法可参考）；`panel-visionox-vtdr6130.c` 不存在（6.6 才有） | ⚠ 自写 `panel-xiaomi-cas.c`，抄 rm69299 骨架 |
| lab/ibb 偏压 | `drivers/regulator/qcom-labibb-regulator.c` **存在**；`qpnp-amoled-regulator.c` 全版本不存在 | ✅ 用 labibb 驱动 + pm8150l 参数（约 1 人日），不必自写 300 行 |
| DP over Type-C | `phy-qcom-qmp.c:3826 sm8250_usb3dpphy_cfg`、兼容串 `qcom,sm8250-qmp-usb3-dp-phy` **存在** | ⚠ PHY 有，msm 侧 `dp_display.c` 无 sm8250 绑定 → 想用 DP 需自写 glue |

**对施工顺序的影响**：第 1 步（点亮）不要押在 DSC 上——先用非压缩模式把 DPU→DSI→PHY→面板链路跑通，
DSC 作为独立里程碑（M4 之后）再补。

---

## 1. 已知硬件事实（来自 cas overlay）

```
mdss_mdp (sde)  @ ae00000        qcom,sde-kms
dsi-ctrl-0/1    @ ae94000/ae96000  dsi-ctrl-hw-v2.4
dsi-phy-0/1     @ ae94400/ae96400  dsi-phy-v4.1, dsi_pll_7nm_v4_1
dispcc          @ af00000          qcom,kona-dispcc
sde_dsi (primary)  qcom,dsi-display-primary
    vddio-supply = <rpmh vrm 0x80>
    vci-supply   = <rpmh vrm 0x38d>
    dvdd-supply  = <rpmh vrm 0x394>
    lab-supply   = <ab_vreg:  ab@de00   (pm8150l qpnp-amoled)>
    ibb-supply   = <ibb_vreg: ibb@dc00  (pm8150l qpnp-amoled)>
    qcom,platform-te-gpio   = <&tlmm 0x42 0>   → GPIO 66
    qcom,mdss-dsi-panel-reset-gpio = <&tlmm 0x0c 0> → GPIO 12
    qcom,dsi-default-panel  = <&dsi_sim_vid>   ← 关键！
```

`qcom,dsi-default-panel` 指向 **`dsi_sim_vid`（模拟面板）**，说明厂商驱动是**运行时读 panel ID** 再匹配真面板，而不是静态指定。这给我们一个重要便利（见第 3 步）。

## 2. 面板 ID 编码（已解出）

面板用 3 段 ID 描述，`mi,panel-id = <供应商 ASCII 打包> <版本 3 字节>`：

| 供应商 | ID 高字节 | 例 |
|---|---|---|
| J1S | `0x4a3153` = "J1S" | `mi,panel-id = <0x4a3153 0x420201>` |
| J2  | `0x4a32`   = "J2"  | `mi,panel-id = <0x4a32 0x420201>` |
| L10A / L3A / L11R / K11A / J1T / J1U / J2S / J3S / M82 / L81A | "L10A"… | 见 `docs/cas-panels.csv` |

共 **52 个面板节点**（27 个 cmd mode、16 个 video mode、39 个带 DSC）。cas 实际使用的候选（cmd mode + DSC + 1080×2340）：

```
dsi_j1s_42_02_0a_dsc_cmd        id 0x4a3153 / 0x420201
dsi_j1s_42_02_0a_p1_1_dsc_cmd   id 0x4a3153 / 0x420201
dsi_j1s_42_02_0a_mp_dsc_cmd     id 0x4a3153 / 0x420202
dsi_j2_42_02_0b_dsc_cmd         id 0x4a32   / 0x420201
dsi_j2_mp_42_02_0b_dsc_cmd      id 0x4a32   / 0x420201
dsi_j2_p1/p2_1_42_02_0b_dsc_cmd id 0x4a32   / 0x420201
dsi_j2s_mp_42_02_0a/0b_dsc_cmd  id 0x4a32   / 0x420201
dsi_l10a_36_02_0a / 42_02_0a / 42_02_0b_dsc_cmd
dsi_l3a_mp_42_02_0a_dsc_cmd
dsi_k11a_38_08_0a_dsc_cmd       (120Hz)
dsi_j1t_38_0c_0a_dsc_cmd
dsi_j1u_42_02_0b_dsc_cmd
dsi_l11r_38_08_0a_dsc_cmd
```

命名规律：`<供应商>_<AA>_<BB>_<CC>` 中 AA/BB/CC 与 `mi,panel-id` 后 3 字节一一对应（如 `42_02_01`）。所以**运行时读到的 ID 可直接映射到节点名**，移植时按此表建匹配表即可。

面板状态检测用 reg_read，厂商给的探测命令：
```
status-offset-command = [39 00 00 00 00 00 05 ff aa 55 a5 81  15 01 00 00 00 00 02 6f 0f]
```
（先解 DSC/厂商扩展锁 `ff aa 55 a5 81`，再读 `0x6f` 寄存器。我们的驱动照抄即可，用于读 ID/温度/状态。）

## 3. 三步走施工方案

### 步骤 A：用主线 sim 面板点亮通路（不写任何面板驱动）

主线 `msm` 里本来就有 `dsi_sim_vid` / `dsi_sim_cmd`（`drivers/gpu/drm/msm/dsi/dsi_host.c` 的 `dsi_panel_init` 与 `panel/panel-sim.c`）。做法：

1. cas.dts 里把 `qcom,dsi-display-primary` 的 `qcom,dsi-panel` 指向主线自带的 **panel-sim**（或我们自己 dts 里的 `qcom,mdss_dsi_sim_video`）。
2. 需要先解决的是 **lab/ibb 供电**（见步骤 C 的必要性）——sim 面板也要 DSI PHY 供电，但不需 OLED 的 lab/ibb。所以这一步可以先只给 vddio/vci/dvdd，把 **DPU + DSI ctrl + DSI PHY + dispcc** 全跑通，屏幕**不亮**但内核日志里能看到 modeset 成功、DPU 收到 commit、DSI 时序发出（可用示波器/或直接看 `dsi-ctrl` 时钟是否起振）。
3. 验证判据：`dmesg` 无 msm 报错、`/sys/kernel/debug/dri/0/` 下能看到 crtc/encoder/connector、`modetest` 能列模式。

**这一步把"DPU/DSI/PHY/dispcc 是否可用"与"面板驱动是否正确"彻底解耦**，是整个移植最重要的降风险动作。

### 步骤 B：打通 lab/ibb（qpnp-amoled-regulator）

OLED 的 EL 面板需要 **LAB（正向 5.5–7.6V）与 IBB（负向 -5.5V）** 两路，由 pm8150l 内部的 AMOLED 电源模块给出，通过 SPMI 写寄存器控制。主线没有这个驱动。

最小实现（约 250–350 行，`drivers/regulator/qcom_qpnp_amoled.c`）：

- 设备树 bindings：`qcom,qpnp-amoled-regulator`，子节点 `ab@de00`（lab）与 `ibb@dc00`，各带 `reg`（SPMI 地址）、`qcom,swire-control`、`qcom,ab-cost`/`qcom,ibb-cost` 等厂商属性（照抄 dts 即可）。
- 本质是两路 PWM/开关型 DC-DC，靠 SPMI 的 `0xde00`/`0xdc00 基址寄存器设置电压/电流/使能；厂商驱动通过 `qpnp-amoled-regulator.c` 的 `qpnp_ab_ibb_*` 接口暴露 regulator。
- 可以先做成**固定电压 + 使能**的极简 regulator（够点屏），后续再做亮度联动（HBM/DC dimming 时 lab 电压要跟着变）。
- 验证判据：`regulator_summary` 里出现 ab/ibb，且使能后面板 VDD_EL 有电压（万用表/或读 ADC）。

### 步骤 C：写真面板驱动（`panel-xiaomi-cas.c`）

选**一个**供应商先做（建议 J1S 或 J2 —— 中文市场最常见；上机实测 ID 后确定）。要点：

1. **只搬初始化序列**：`qcom,mdss-dsi-on-command` / `-off-command` / `-timing-switch-*`，从 vendor dts 的对应面板节点直接抄十六进制，按 DSI 通用命令格式（`panel-cmd` 数组）转换。注意 vendor 用的是 Qualcomm 私有 `mdss-dsi-cmd` 格式（含 `0x39`/`0x15`/`0x05` data type 前缀），转换规则：`<data_type> <last> <vc> <ack> <wait> <payload_len> <payload...>` → 内核 `struct mipi_dsi_cmd` 的通用写法（`mipi_dsi_dcs_write_seq`）。
2. DSC 配置：`qcom,mdss-dsi-dsc-*` 里的 slice height/width、bpp、initial decoder 参数，对应 `drm_dsc_config`。
   **⚠ 源码级复核（5.15.148 实测）：5.15 的 msm 并没有 DSC 栈** —— `drivers/gpu/drm/msm/dsi/dsi_dsc.c` 与
   `disp/dpu1/dpu_hw_dsc.c` 都不存在，`dsi_host.c` 里 0 处 `dsc` 引用。存在的是**通用辅助层**
   `drivers/gpu/drm/drm_dsc.c` + `include/drm/drm_dsc.h`。所以路线是：
   ① 先不启用 DSC，用**非 DSC 模式**（降低像素时钟 / 单 slice 旁路，等价于 vendor 的 dsc-disabled 变体，
      或直接把 1080×2340@60 走 DSI 非压缩带宽 —— 4 lane × ~1.1 GHz 名义带宽够 1080p60 8bpc RGB 但不够 120 Hz）
      把链路点亮；
   ② 再按主题 `docs/05-mainline-verified.md` 的结论，从 **6.0** 移植 `dpu_hw_dsc.c` + `dsi_dsc.c` +
      `dpu_hw_catalog` 的 DSC 拓扑 + `dpu_encoder` 的 DSC 打包路径（这是"整块功能"，预计 8–15 人日）。
   ③ 面板端的 slice 参数照抄 vendor dts（j1s：slice-width 540、slice-height 12、8bpp、bpc 10、ver 0x11）。
3. 时序：`panel-width 0x438`(1080)、`panel-height 0x924`(2340)、`hfp/hbp/hpw/vfp/vbp/vpw` 照抄；`panel-phy-timings` 换成主线 `dsi_phy` 的 timing 结构。
4. 多帧率：先固定 60Hz。`mi,mdss-dsi-panel-disp-rate-gpio = <&tlmm 0x32 0>`（GPIO 50）是**硬件刷新率切换脚**，后续做 90/120Hz 时用。
5. 亮度：走 DCS `0x51`（亮度）+ `0x53`（背光控制）；HBM 用 `mi,mdss-dsi-panel-hbm-*` 的寄存器序列；DC dimming 同理。**先只做 0x51 线性亮度**。

## 4. 关键坑（提前规避）

| 坑 | 说明 | 规避 |
|---|---|---|
| `qcom,dsi-default-panel = sim` | 直接照抄 dts 会点亮模拟面板（黑屏但 modeset 成功），误判为"面板不亮" | 我们自己的 dts 显式指定真面板节点 |
| 双 DSI | cas 面板是 **dual DSI**（`dual dsi dphy`），两个 ctrl 要同时配置 | 先确认用 1 个还是 2 个 DSI；主线上 dual-DSI 需要 `qcom,dsi-ctrl = <&dsi0 &dsi1>` 且两路同步 |
| lab/ibb 不使能就点屏 | 会看到"背光/画面极暗或全黑"但所有日志正常 | 严格按 A→B→C 顺序，别跳步 |
| DSC slice 配错 | 画面撕裂/花屏/只有上半屏 | 从 vendor dts 抄 slice 参数，别自己算 |
| dispcc 时钟没起来 | DPU 挂死或 dmesg 报 `clk prepare failed` | bring-up 期加 `clk_ignore_unused`，并先单独验证 dispcc probe |
| TE 中断 | cmd mode 必须有 TE（GPIO 66）才不撕裂 | dts 里 `qcom,platform-te-gpio` 必须对；先用 vsync 源，TE 后接 |

## 5. 工作量估计（单人）

| 步骤 | 内容 | 人日 |
|---|---|---|
| A | sim 面板点亮通路（DPU/DSI/PHY/dispcc + dts） | 8–15 |
| B | amoled lab/ibb regulator 驱动 | 5–8 |
| C | 单面板驱动（init 序列 + DSC + 亮度） | 10–20 |
| D | 多供应商 ID 识别 + 90/120Hz + HBM/DC dimming | 15–25 |
| 合计 | 到"显示可用" | **约 40–68 人日**（并行度高的项目里 2–3 个月） |

## 6. 下一步动作（本文件对应的施工单）

1. 从 `dts/cas-merged.dts` 抽出候选面板的**完整初始化序列**（`qcom,mdss-dsi-on-command` 等），生成 `dts/panel-j1s-cmds.txt` 便于转换。
2. 在 `dts/cas-5.15.dts` 里先写 `&mdss`/`&dsi0`/`&dsi_phy0`/`&dispcc` 节点（用主线 binding）。
3. 用主线 5.15 编 `msm` + `panel-sim`，跑步骤 A。
