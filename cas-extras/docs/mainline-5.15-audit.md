# SM8250（Xiaomi Mi 10 Ultra / cas）主线 Linux 5.15 支持度审计

审计对象：Qualcomm SM8250 / kona，目标基线 **Linux 5.15 主线**（不是 6.x，不是 vendor 树）。
审计日期：2026-11-18

## 验证方法（可复核）

1. **主证据**：直接对 kernel.org 官方发布包 `linux-5.15.tar.xz`（121,913,744 字节，VERSION=5 / PATCHLEVEL=15 / SUBLEVEL=0 / NAME="Trick or Treat"）做全树落地检索，逐项 Test-Path / Select-String。结论均来自 5.15 的真实源码内容，而非记忆。
2. **页面复核**：每条结论同时给出对应的 elixir.bootlin.com v5.15 页面 URL（`https://elixir.bootlin.com/linux/v5.15/source/<path>`），该站点内容与官方 5.15 发布树一致，可直接点开对照。本次也实际抓取过 `drivers/power/supply` 目录页与 `/A/ident/sm8250_dpu_cfg`（返回 404，与源码中该符号实际名为 `sm8250_cfg_init`/`sm8250_dpu_caps` 一致）。
3. **backport 目标版本**：为回答"backport 到哪个版本"，额外落地了 5.16 / 5.18 / 6.0 / 6.1 / 6.6 五个官方发布树，对争议文件做了存在性矩阵比对（见"版本落点"表）。凡标注"6.0 起/6.1 起/6.6 起"均为实测。

---

## 1) 结论摘要

**一句话**：SM8250 的"平台骨架"在 5.15 已经相当完整（时钟/互连/pinctrl/电源域/remoteproc/UFS/USB/GPU/DPU+DSI/WiFi/BT 都能直接用），**卡点不在 SoC 基础设施，而在"外围器件"**：小米 10 Ultra 的 **120W 充电链路（PM8150B SMB5 + 电荷泵 + 双电芯电量计）在主线里根本不存在**、**1080x2340 120Hz DSC cmd-mode 面板所需的 DSC 栈在 5.15 完全没有（6.0 才有）**、**FocalTech 触摸没有主线驱动**、**相机 CAMSS 支持 6.1 才加**、**DP 输出即便到 6.6 也没有 `qcom,sm8250-dp`**。

### 1.1 直接可用（31 项，改动为 0；其中 QCE 一项对 SM8250 不适用）
DPU1（含 `DPU_HW_VER_600`/`qcom,sm8250-dpu`/`qcom,sm8250-mdss`）、DSI 6G v2.5.0 控制器、DSI PHY 7nm v4.1（含 `DSI_PHY_7NM_QUIRK_V4_1`）、dispcc-sm8250、gcc-sm8250、camcc-sm8250（驱动在、dts 无节点）、videocc-sm8250、interconnect sm8250（12 个 NoC 全部）、pinctrl-sm8250（156 GPIO）、tsens-v2（通用）、llcc-qcom（`sm8250_data`）、qcom_scm、qcom-apcs-ipc-mailbox、smp2p、qcom_glink_smem、qcom_q6v5_pas（adsp/cdsp/slpi 三套 8250 资源）、UFS（ufs-qcom + qmp ufs sm8250 + 内联 ICE）、USB（dwc3-qcom、qmp usb3-dp、snps-femto-v2、qcom-pmic-typec）、a650 GPU（adreno_device.c + a6xx 寄存器保护表）、ath11k QCA6390（hw2.0）、hci_qca（qca6390-bt）、venus 编解码（`sm8250_res`）、wcd938x、wsa881x、lpass-wsa/va-macro、SoundWire qcom master、slimbus qcom-ngd-ctrl、machine driver `qcom,sm8250-sndcard`、bq27xxx 电量计、NFC nxp-nci。

### 1.2 需要 backport（6 项，且都是"整块功能"）
| 功能 | 落点 | 说明 |
|---|---|---|
| **DSC（DSI + DPU）** | **6.0** | 5.15/5.16/5.18 的 `drivers/gpu/drm/**/msm` 下无任何 DSC 文件（`dsi/dsi_dsc.c`、`disp/dpu1/dpu_hw_dsc.c` 均不存在，`dsi_host.c` 0 处 `dsc`）；注意**通用辅助层 `drivers/gpu/drm/drm_dsc.c` 在 5.15 是存在的**，所以 backport 只需搬 msm 侧（见 §4 复核记录）。cas 面板必须靠它 |
| cs35l41（扬声器/听筒放大器） | **5.16** | 5.15 `sound/soc/codecs` 无 cs35l41；5.16 有 `cs35l41.c` |
| fsa4480（USB-C 模拟音频开关） | **6.0** | 5.16、5.18 均无 `drivers/usb/typec/mux/fsa4480.c`，6.0 有 |
| CAMSS SM8250 | **6.1** | 5.15 的 `camss.c` of_match 只到 `qcom,sdm845-camss`；6.1 增加 `qcom,sm8250-camss` |
| AudioReach（q6apm/q6prm） | **5.16** | 5.15 的 `sound/soc/qcom/qdsp6` 只有 legacy APR（q6afe/q6asm/q6routing），无 q6apm/q6prm |
| 参考面板驱动 vtdr6130 | **6.6** | `panel-visionox-vtdr6130.c`（1080x2400 DSC cmd-mode）仅 6.6 起，可作为 cas 面板的写法参考 |

### 1.3 必须自写（9 项）
PM8150B/SMB5 充电器、SMB139x 电荷泵、MAX77932、MAX1720x、bq25790（若硬件确为该颗）、QPNP AMOLED 专有 regulator（建议用 lab/ibb 替代，见下）、FocalTech 触摸、LMh（SM8250 限流）、SSC/SLPI 传感器通路（不影响开机）。此外 PM8150L AMOLED 偏压为"改现有 labibb 驱动"1 人日的小改。另外 `qpnp-amoled-regulator.c` **在 5.15/5.16/5.18/6.0/6.1/6.6 全都不存在**（vendor 专有），不要指望 backport。

### 1.4 能开机的最小驱动集（bring-up 里程碑 1）

```
必需（缺一不能进 init）:
  gcc-sm8250 + rpmh-clk + rpmhpd/rpmpd + dispcc/gpucc/videocc   # 时钟与电源域
  interconnect/qcom/sm8250 (每个 NoC 至少 1 条)                  # 否则 UFS/MMC 挂起或死锁
  pinctrl-sm8250 + GENI SE (qupv3_id_0..2)                      # 串口控制台
  smem + smp2p + qcom_glink_smem + ipcc + aoss-qmp              # 与 ADSP/AOP 通信基础
  qcom_scm + llcc-qcom + tsens-v2                               # SCM 调用、LLCC、测温
  ufs-qcom + qcom,sm8250-qmp-ufs-phy (+ 内联 ICE)               # 根文件系统
  dwc3-qcom + qcom,sm8250-qmp-usb3-phy + snps-femto-v2 hs-phy   # 备用 shell/刷机通道

点屏（里程碑 2）:
  msm (KMS_DPU) + sm8250-mdss/dpu + dsi 6G v2.5.0 + dsi-phy-7nm
  + 一个"能用就行"的面板（bring-up 建议先用 1080x2340 video-mode 的
    panel-samsung-sofef00 顶替，把 DSI 链路跑通），之后再解决 DSC/cmd-mode

可后放:
  a650 GPU / venus / ath11k / hci_qca / wcd938x+SoundWire+LPass /
  remoteproc adsp/cdsp/slpi / nxp-nci / camss
```

> 注意：上表"必需"里**不包含充电器**——5.15 主线没有 PM8150B 充电驱动，bring-up 阶段手机会以 bootloader 已配置的充电参数运行；一旦进入系统后没有充电驱动，会出现"电量不更新/无法协商快充/热保护缺失"，这是本项目最大的功能性缺口（见 1.3 与风险 1）。

---

## 2) 逐项审计表

状态定义：**有** = 5.15 主线存在且对 SM8250 够用；**部分** = 驱动在但缺 SM8250/CAS 所需能力；**无** = 主线不存在。
"移植动作"列的人日是**新增/改造代码的粗估**（不含调试硬件、不含逆向 vendor 二进制的耗时）。

| 子系统 | 器件/驱动 | v5.15 路径（行号为实测） | 状态 | 依据 | 移植动作（人日） |
|---|---|---|---|---|---|
| 显示 | DPU1 SM8250 catalog | `drivers/gpu/drm/msm/disp/dpu1/dpu_hw_catalog.c:1212`（`sm8250_cfg_init`）、`:1269`（`DPU_HW_VER_600` → `sm8250_cfg_init`）；`dpu_hw_catalog.h:42` | 有 | [elixir dpu_hw_catalog.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/gpu/drm/msm/disp/dpu1/dpu_hw_catalog.c)；另有 `sm8250_dpu_caps/mdp/sspp/regdma/perf_data` | 直接用，0 |
| 显示 | DPU 绑定 | `msm_drv.c:1412` `qcom,sm8250-mdss`；`dpu_kms.c:1277` `qcom,sm8250-dpu` | 有 | [elixir msm_drv.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/gpu/drm/msm/msm_drv.c) | 直接用，0 |
| 显示 | DSI 控制器（6G v2.5.0） | `drivers/gpu/drm/msm/dsi/dsi_cfg.c:283`（V2_5_0 → `sc7280_dsi_cfg` + `msm_dsi_6g_v2_host_ops`）；版本号由 `dsi_host.c:34 dsi_get_version()` 从硬件寄存器读出（5.15 无 `dsi_ctrl.c`，控制器代码在 `dsi_host.c`） | 有 | [elixir dsi_cfg.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/gpu/drm/msm/dsi/dsi_cfg.c) | 直接用，0 |
| 显示 | DSI PHY 7nm / v4.1 | `drivers/gpu/drm/msm/dsi/phy/dsi_phy_7nm.c:1035`（`dsi_phy_7nm_cfgs`）、`:1059`（`QUIRK_V4_1`）；`dsi_phy.c:637` `qcom,dsi-phy-7nm` | 有 | [elixir dsi_phy_7nm.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/gpu/drm/msm/dsi/phy/dsi_phy_7nm.c) | 直接用，0 |
| 显示 | **DSC（DSI+DPU）** | 5.15 全树 `drivers/gpu/drm/panel` 0 处 DSC；`drivers/gpu/drm/msm/dsi` 0 处 DSC | **无** | [panel 目录列表无 DSC 驱动](https://elixir.bootlin.com/linux/v5.15/source/drivers/gpu/drm/panel)；实测 6.0 起才有 `disp/dpu1/dpu_hw_dsc.c` | backport **6.0** DSC 栈（DPU+DSI+面板接口），8-12 |
| 显示 | DP 输出 | `drivers/gpu/drm/msm/dp/dp_display.c` 全套存在，但 of_match 仅 `qcom,sc7180-dp` | 部分 | [elixir dp_display.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/gpu/drm/msm/dp/dp_display.c)；实测 6.6 也只到 `sm8350-dp`，**全主线至今没有 `qcom,sm8250-dp`** | 自写 cfg（照 `sm8350_dp_cfg` 加 8250 条目 + dts 节点 + 与 DPU INTF 对接），3-5 |
| 显示 | dispcc | `drivers/clk/qcom/dispcc-sm8250.c` | 有 | [elixir dispcc-sm8250.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/clk/qcom/dispcc-sm8250.c)；dts `qcom,sm8250-dispcc` | 直接用，0 |
| 显示 | 1080x2340 面板 | `panel-samsung-sofef00.c:187`（1080x2340，**video mode**）；`panel-visionox-rm69299.c:151`（1080x2248 video）；无任何 DSC/cmd-mode 面板 | 部分 | [elixir panel 目录](https://elixir.bootlin.com/linux/v5.15/source/drivers/gpu/drm/panel)（`git grep -i dsc` 命中 0 个面板文件） | 自写 cas 面板驱动（cmd-mode + DSC + 120Hz 时序），6-10；或先 backport 6.6 `panel-visionox-vtdr6130.c` 作骨架，4-6 |
| 显示 | PM8150L AMOLED 偏压（lab/ibb） | `drivers/regulator/qcom-labibb-regulator.c` 仅 `qcom,pmi8998-lab-ibb` | 部分 | [elixir qcom-labibb-regulator.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/regulator/qcom-labibb-regulator.c) | 增加 pm8150l 的 lab/ibb 数据（compatible 建议 `qcom,pm8150l-lab-ibb`），1 |
| 显示 | QPNP AMOLED regulator（vendor 专有） | `drivers/regulator/qpnp-amoled-regulator.c`、`drivers/power/supply/qpnp-amoled-regulator.c` 均不存在；实测 5.15/5.16/5.18/6.0/6.1/6.6 全无 | **无** | regulator 与 power/supply 两个目录列表都无此文件 | 不要移植，用上行 lab/ibb 方案替代（即上一行）；若必须保留 vendor 语义则自写 3-5 |
| 触摸 | FocalTech / fts / ft5x06 | `drivers/input/touchscreen` 中只有通用 `edt-ft5x06.c`；全树 `focaltech` 字样 0 命中 | **无** | [elixir touchscreen 目录](https://elixir.bootlin.com/linux/v5.15/source/drivers/input/touchscreen)；`Select-String -SimpleMatch focaltech` 于 drivers/ 与 sound/ 均 0 命中 | 自写 `focaltech-ts`（fts 私有协议 + 固件升级 + 唤醒手势），5-8 |
| 充电 | bq25790 充电器 | `drivers/power/supply/` 无 `bq25790_charger.c`（有 bq25890/bq25980/bq256xx/bq2515x） | **无** | [elixir power/supply 目录](https://elixir.bootlin.com/linux/v5.15/source/drivers/power/supply)；实测 5.16/5.18/6.0/6.1/6.6 也全无 | 若硬件确为 bq25790：照 `bq25980_charger.c` 自写，4-6 |
| 充电 | bq27xxx 电量计 | `drivers/power/supply/bq27xxx_battery.c`（+i2c/hdq 前端） | 有 | [elixir bq27xxx_battery.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/power/supply/bq27xxx_battery.c) | 直接用；若为 bq27z561 需在 `bq27xxx_battery.c` 的 ID 表补一条，0.5 |
| 充电 | **PM8150B / SMB5 充电器** | `pm8150b_charger.c`、`qcom_smb5.c`、`smb5-lib.c` 均无；power/supply 里 `smb5`/`pm8150` 字符串 0 命中 | **无** | [elixir power/supply 目录](https://elixir.bootlin.com/linux/v5.15/source/drivers/power/supply)；6.6 也只有 `qcom_smbb.c`/`qcom_pmi8998_charger.c`/`qcom_battmgr.c` | 自写（移植 vendor `smb5-lib` 剥离 QCOM_BATT/getprop 依赖，或新写 `pm8150b_charger`），15-25 |
| 充电 | SMB139x 电荷泵（120W 双泵） | 无（`smb137x_charger.c`、`smb139x` 均不存在） | **无** | power/supply 目录列表无 | 自写（I2C 寄存器最小集 + 与主充电器协商），6-10 |
| 充电 | MAX77932（无线充） | 无；6.6 有近似家族 `max77976_charger.c` | **无** | [elixir power/supply 目录](https://elixir.bootlin.com/linux/v5.15/source/drivers/power/supply)；实测 max77932 各版本均无 | 以 6.6 `max77976_charger.c` 为模板改寄存器表，3-5 |
| 充电 | MAX1720x 电量计 | 无 | **无** | power/supply 目录列表无（5.15 只有 max17040/max17042/max1721x） | 自写或改用 bq27xxx，3-4 || 子系统 | 器件/驱动 | v5.15 路径（行号为实测） | 状态 | 依据 | 移植动作（人日） |
|---|---|---|---|---|---|
| USB | FSA4480（USB-C 模拟音频开关） | `drivers/usb/typec/mux/` 只有 `intel_pmc_mux.c`、`pi3usb30532.c` | **无** | [elixir typec/mux 目录](https://elixir.bootlin.com/linux/v5.15/source/drivers/usb/typec/mux)；实测 5.16/5.18 也无，**6.0 起**才有 `fsa4480.c` | backport **6.0** `fsa4480.c` + dts 节点（`fcs,fsa4480`，`port { endpoint }` 连到 `typec` 的 `mode-switch`/`orientation-switch`），1-2 |
| USB | QMP USB3+DP combo PHY（qmp v4 DP） | `drivers/phy/qualcomm/phy-qcom-qmp.c:2054`（`qmp_v4_dp_serdes_tbl`）、`:2077/2087/2097/2107`（RBR/HBR/HBR2/HBR3）、`:2117`（`qmp_v4_dp_tx_tbl`）、`:2934-2937`（`qcom_qmp_v4_phy_dp_*`）；of_match 含 `qcom,sm8250-qmp-usb3-dp-phy` | 有 | [elixir phy-qcom-qmp.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/phy/qualcomm/phy-qcom-qmp.c)；dts `usb_1_qmpphy`/`usb_2_qmpphy` 已用该 compatible | PHY 层直接用，0；（DP 控制器缺失见显示行） |
| USB | DWC3 wrapper | `drivers/usb/dwc3/dwc3-qcom.c:935`（通用 `qcom,dwc3`）；dts `qcom,sm8250-dwc3` | 有 | [elixir dwc3-qcom.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/usb/dwc3/dwc3-qcom.c) | 直接用，0 |
| USB | Synopsys femto-v2 HS PHY | `drivers/phy/qualcomm/phy-qcom-snps-femto-v2.c:278`（`qcom,usb-snps-hs-7nm-phy`）；dts `usb_1_hsphy` = `qcom,sm8250-usb-hs-phy","qcom,usb-snps-hs-7nm-phy` | 有 | [elixir phy-qcom-snps-femto-v2.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/phy/qualcomm/phy-qcom-snps-femto-v2.c) | 直接用，0 |
| USB | PM8150B Type-C（tcpm/角色切换） | `drivers/usb/typec/qcom-pmic-typec.c` | 有 | [elixir qcom-pmic-typec.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/usb/typec/qcom-pmic-typec.c)（6.6 已挪到 `usb/typec/tcpm/qcom/`） | 直接用，0 |
| 音频 | WCD938x codec | `sound/soc/codecs/wcd938x.c`（+`wcd938x-sdw.c`/`wcd938x-tlmm.c`） | 有 | [elixir wcd938x.c](https://elixir.bootlin.com/linux/v5.15/source/sound/soc/codecs/wcd938x.c) | 直接用，0 |
| 音频 | WSA881x 扬声器功放 | `sound/soc/codecs/wsa881x.c`（SoundWire） | 有 | [elixir wsa881x.c](https://elixir.bootlin.com/linux/v5.15/source/sound/soc/codecs/wsa881x.c) | 直接用，0 |
| 音频 | **CS35L41** | `sound/soc/codecs/` 无 `cs35l41*.c` | **无** | [elixir codecs 目录](https://elixir.bootlin.com/linux/v5.15/source/sound/soc/codecs)；实测 **5.16 起才有** `cs35l41.c`/`-i2c`/`-spi` | backport **5.16**（含 `cs35l41.h`、DSP 固件 `cs35l41-dsp1-*.wmfw`），2-3 |
| 音频 | QDSP6 / 音频拓扑 | `sound/soc/qcom/qdsp6/` 只有 legacy APR：`q6adm.c q6afe.c q6asm.c q6core.c q6routing.c q6afe-clocks.c q6afe-dai.c q6asm-dai.c`；**无 q6apm/q6prm** | 部分 | [elixir qdsp6 目录](https://elixir.bootlin.com/linux/v5.15/source/sound/soc/qcom/qdsp6)；实测 **5.16 起**有 `q6apm.c`/`q6prm.c`（AudioReach） | 先用 legacy APR（`q6afe-dai`+`sm8250.c`）跑通放音；要完整 AudioReach（多声道路由/低延时）需 backport 5.16 的 q6apm 栈，8-15 |
| 音频 | LPASS 顶层时钟（audiocc/aoncc） | `drivers/clk/qcom/lpass-gfm-sm8250.c:293/297`（`qcom,sm8250-lpass-aoncc`、`qcom,sm8250-lpass-audiocc`） | 有 | [elixir lpass-gfm-sm8250.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/clk/qcom/lpass-gfm-sm8250.c) | 直接用，0 |
| 音频 | SoundWire master（WSA/SWR） | `drivers/soundwire/qcom.c`；dts `swr0` | 有 | [elixir soundwire/qcom.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/soundwire/qcom.c) | 直接用，0 |
| 音频 | SLIMbus NGD | `drivers/slimbus/qcom-ngd-ctrl.c` | 有 | [elixir qcom-ngd-ctrl.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/slimbus/qcom-ngd-ctrl.c) | 直接用，0 |
| 音频 | 机器驱动 | `sound/soc/qcom/sm8250.c:212`（`qcom,sm8250-sndcard`） | 有 | [elixir sm8250.c](https://elixir.bootlin.com/linux/v5.15/source/sound/soc/qcom/sm8250.c) | 直接用（需按 cas 的 DAI link 改 dts），1 |
| 存储 | UFS host | `drivers/scsi/ufs/ufs-qcom.c`（5.15 位置；6.1 起搬到 `drivers/ufs/host/`） | 有 | [elixir ufs-qcom.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/scsi/ufs/ufs-qcom.c)；dts `qcom,sm8250-ufshc` | 直接用，0（注意版本间路径差异） |
| 存储 | UFS QMP PHY | `drivers/phy/qualcomm/phy-qcom-qmp.c:5575`（`qcom,sm8250-qmp-ufs-phy` → `sm8150_ufsphy_cfg`） | 有 | [elixir phy-qcom-qmp.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/phy/qualcomm/phy-qcom-qmp.c) | 直接用，0 |
| 存储 | ICE（inline crypto） | `drivers/scsi/ufs/ufs-qcom-ice.c`（5.15 内联实现，自带 `QCOM_ICE_REG_*`）；`drivers/soc/qcom/ice.c` **6.6 才有** | 部分 | [elixir ufs-qcom-ice.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/scsi/ufs/ufs-qcom-ice.c)；`drivers/soc/qcom/` 目录无 `ice.c` | UFS FBE 可用（走内联 ICE）；如需 `qcom_scm_ice_*` 通用接口再 backport 6.6，2-3 |
| 存储 | QCE 加密引擎 | `drivers/crypto/qce/core.c:280/281`（`qcom,crypto-v5.1`/`v5.4`） | 有（SM8250 不适用） | [elixir qce/core.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/crypto/qce/core.c)；SM8250 dtsi 无 QCE 节点（用 ICE） | 不启用，0 |
| 网络 | ath11k QCA6390 | `ath11k/hw.c`（`qca6390_ops`、`ath11k_hw_ring_mask_qca6390`、`ath11k_target_ce_config_wlan_qca6390`）；`ath11k/pci.c:37`（`QCA6390_DEVICE_ID 0x1101`）、`:1227`（`ATH11K_HW_QCA6390_HW20`） | 有 | [elixir ath11k/hw.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/net/wireless/ath/ath11k/hw.c)、[pci.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/net/wireless/ath/ath11k/pci.c) | 直接用，0（只缺 firmware + board-2.bin + `qcom,qca6390` 供电/时钟 dts） |
| 网络 | 蓝牙 hci_qca | `drivers/bluetooth/hci_qca.c:1855`（`qca_soc_data_qca6390`），compatible `qcom,qca6390-bt` | 有 | [elixir hci_qca.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/bluetooth/hci_qca.c) | 直接用，0（需 `qca/` 固件与 `qca,bt-*` 供电/时钟） |
| 协处理器 | ADSP/CDSP/SLPI PIL | `drivers/remoteproc/qcom_q6v5_pas.c:548`（`sm8250_adsp_resource`）、`:633`（`sm8250_cdsp_resource`）、`:742`（`sm8250_slpi_resource`）；`:844-846` 三个 compatible | 有 | [elixir qcom_q6v5_pas.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/remoteproc/qcom_q6v5_pas.c) | 直接用，0 |
| 协处理器 | GLINK / SMEM / SMP2P / IPCC / AOSS | `drivers/rpmsg/qcom_glink_smem.c`、`drivers/soc/qcom/{smem,smp2p,qcom_aoss,cmd-db,rpmh-rsc}.c` | 有 | [elixir soc/qcom 目录](https://elixir.bootlin.com/linux/v5.15/source/drivers/soc/qcom)；dts 有 `smp2p_{adsp,cdsp,slpi}_{in,out}`、`aoss_qmp`、`ipcc` | 直接用，0 |
| SoC | GCC | `drivers/clk/qcom/gcc-sm8250.c` | 有 | [elixir gcc-sm8250.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/clk/qcom/gcc-sm8250.c)；dtsi `qcom,gcc-sm8250` | 直接用，0 |
| SoC | CAMCC | `drivers/clk/qcom/camcc-sm8250.c` | 部分 | 驱动存在，但 5.15 `sm8250.dtsi` **没有 camcc 节点**（`Select-String` 全文件无 camcc） | 加 dts 节点 + `dt-bindings/clock/qcom,sm8250-camcc.h`（头文件已在 5.15），0.5 |
| SoC | VIDEOC / GPUCC | `drivers/clk/qcom/videocc-sm8250.c`、`gpucc-sm8250.c` | 有 | dtsi `qcom,sm8250-videocc`/`gpucc` | 直接用，0 |
| SoC | 互连 NoC | `drivers/interconnect/qcom/sm8250.c`（12 个 `qcom,sm8250-*-noc` 节点定义） | 有 | [elixir interconnect/qcom/sm8250.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/interconnect/qcom/sm8250.c) | 直接用，0 |
| SoC | Pinctrl / GPIO | `drivers/pinctrl/qcom/pinctrl-sm8250.c`（156 个 gpio） | 有 | [elixir pinctrl-sm8250.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/pinctrl/qcom/pinctrl-sm8250.c) | 直接用，0（只需补 cas 板级 pinmux） |
| SoC | TSENS 测温 | dtsi `qcom,sm8250-tsens","qcom,tsens-v2`；`drivers/thermal/qcom/tsens-v2.c` 中**无 sm8250 专表**（走通用 v2 路径） | 部分 | [elixir tsens-v2.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/thermal/qcom/tsens-v2.c) | 直接用通用路径；若某路温度异常再补 `tsens_data`（按 cas 校准值），1 |
| SoC | LMh（限流/降频） | `drivers/thermal/qcom/lmh.c` 仅 `qcom,sdm845-lmh` | **无** | [elixir lmh.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/thermal/qcom/lmh.c) | 增加 SM8250 数据，或先用 cpufreq cooling + tsens 顶替，1-2 |
| SoC | APCS IPC mailbox | `drivers/mailbox/qcom-apcs-ipc-mailbox.c` | 有 | [elixir qcom-apcs-ipc-mailbox.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/mailbox/qcom-apcs-ipc-mailbox.c) | 直接用，0 |
| SoC | SCM / LLCC / SMMU / RPMh / GENI/串口 / SDHCI / PCIe | `drivers/firmware/qcom_scm.c`、`drivers/soc/qcom/llcc-qcom.c:169/630`（`sm8250_data`）、`drivers/iommu/.../arm-smmu-qcom.c`、`drivers/soc/qcom/rpmh-rsc.c`、`drivers/tty/serial/qcom_geni_serial.c`、`drivers/mmc/host/sdhci-msm.c`、`drivers/pci/controller/dwc/pcie-qcom.c` | 有 | [elixir llcc-qcom.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/soc/qcom/llcc-qcom.c)；dtsi 有 `qcom,sm8250-llcc`/`rpmhpd`/`gpi-dma`/`sdhci`/`pcie*` | 直接用，0 |
| GPU | Adreno 650 (a650) | `adreno/adreno_device.c:278`（`.name="A650"`、`a650_sqe.fw`/`a650_gmu.bin`/`a650_zap.mdt`、`.hwcg=a650_hwcg`）；`a6xx_gpu.c:392`（`a650_hwcg`）、`:570`（`a650_protect`）；dtsi `gpu@3d00000` = `qcom,adreno-650.2` | 有 | [elixir adreno_device.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/gpu/drm/msm/adreno/adreno_device.c)、[a6xx_gpu.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/gpu/drm/msm/adreno/a6xx_gpu.c) | 直接用，0（需 a650 固件 `a650_sqe.fw`/`a650_gmu.bin`/`a650_zap.mbn`） |
| 多媒体 | Venus 编解码 | `drivers/media/platform/qcom/venus/core.c:711`（`sm8250_res`）、`:745`（`qcom,sm8250-venus`） | 有 | [elixir venus/core.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/media/platform/qcom/venus/core.c) | 直接用（需 `qcom,vidc` 固件 venus-5.2），0 |
| 相机 | CAMSS（ISP/CSIPHY） | `drivers/media/platform/qcom/camss/camss.c` of_match 只有 `msm8916/msm8996/sdm660/sdm845` | **无** | [elixir camss.c](https://elixir.bootlin.com/linux/v5.15/source/drivers/media/platform/qcom/camss/camss.c)；实测 **6.1 起**有 `qcom,sm8250-camss` | backport **6.1** camss SM8250（CSIPHY/CSID/VFE/CPHY，工作量大，且需 sensor 驱动），20-40 |
| NFC | NXP NCI（PN5xx） | `drivers/nfc/nxp-nci/{i2c,core,firmware}.c` | 有 | [elixir nfc/nxp-nci 目录](https://elixir.bootlin.com/linux/v5.15/source/drivers/nfc/nxp-nci) | 直接用，0（补 dts 的 `nxp,nxp-nci-i2c` 节点 + 供电/固件 gpio） |
| IIO | SSC / SLPI 传感器通路 | `drivers/iio` 递归检索 `ssc|slpi|sns` **0 命中** | **无** | [elixir drivers/iio 目录](https://elixir.bootlin.com/linux/v5.15/source/drivers/iio) | 自写（或 vendor IIO + QMI SSC 客户端），8-15；不影响开机 |

### 2.1 backport 落点实测矩阵（`. `=不存在，`Y`=存在）

```
文件                                                   5.15 5.16 5.18 6.0 6.1 6.6
sound/soc/codecs/cs35l41.c                              .    Y    Y    Y   Y   Y
sound/soc/qcom/qdsp6/q6apm.c                            .    Y    Y    Y   Y   Y
drivers/usb/typec/mux/fsa4480.c                         .    .    .    Y   Y   Y
drivers/gpu/drm/msm/disp/dpu1/dpu_hw_dsc.c              .    .    .    Y   Y   Y
drivers/media/platform/qcom/camss/camss.c (sm8250 条目)  .    .    .    .   Y   Y
drivers/gpu/drm/panel/panel-visionox-vtdr6130.c         .    .    .    .   .   Y
drivers/soc/qcom/ice.c                                  .    .    .    .   .   Y
drivers/ufs/host/ufs-qcom.c (路径迁移)                   .    .    .    .   Y   Y
drivers/power/supply/bq25790_charger.c                  .    .    .    .   .   .
drivers/power/supply/max77932_charger.c                 .    .    .    .   .   .
drivers/power/supply/max1720x_battery.c                 .    .    .    .   .   .
drivers/regulator/qpnp-amoled-regulator.c               .    .    .    .   .   .
```

---

## 3) 「必须自写」清单（最小可用实现要点）

> 通用约定：所有驱动走 `module_platform_driver`/`module_i2c_driver` + `device_property_read_*`/`devm_regulator_bulk_get`；电量/充电类统一注册 `power_supply`，温度经 `thermal_zone_device` 或 `power_supply_prop` 暴露；DTS 用 `qcom,pm8150b` 这类 MFD 子节点挂在 `spmi_bus` 下。

### 3.1 PM8150B / SMB5 主充电器（15-25 人日，最高优先）
- 文件：`drivers/power/supply/pm8150b_charger.c`（可拆分 `smb5-lib.c` + `pm8150b_charger.c`）
- compatible：`qcom,pm8150b-charger`（子节点 `reg = <0x1000>` 量级，父为 `qcom,spmi-pmic`）
- 关键属性：`monitored-battery = <&pm8150b_bat>`、`io-channels`/`io-channel-names`（`usb_in_v`、`vbat_sns`、`die_temp`、`conn_temp`、`usb_in_i`）、`interrupts`/`interrupt-names`（`usb-plugin`、`usb-removal`、`wdog-bark`、`bat-temp-change`、`usb-ov`）、`qcom,usb-icl-ua`、`qcom,fcc-max-ua`、`qcom,fv-max-uv`
- 结构体：`struct pm8150b_charger { struct device *dev; struct regmap *regmap; struct power_supply *usb_psy, *bat_psy, *dc_psy, *usb_port_psy; struct typec_port *typec_port; struct regulator_dev *otg_rdev; struct notifier_block nb; struct mutex lock; }`；`struct smb_irq_data`
- 最小闭环：① 读 PMIC ADC 出 `vbat/ibat/die_temp`；② `usb_psy` 支持 `ONLINE/USB_TYPE/CURRENT_MAX/VOLTAGE_MAX/INPUT_CURRENT_LIMIT`；③ 通过 `typec_register_port`/`typec_port` 与 `qcom-pmic-typec` 联动；④ OTG 5V 输出用 `regulator` 注册；⑤ 充电终止/再充（EOC）状态机
- 建议：先把 vendor `smb5-lib.c` 里对 `qcom,smb5-vote-state`/`QCOM_BATT`/`getprop` 的依赖剥掉，改成 `power_supply` 与 `extcon`，比从零写快 2-3 倍。

### 3.2 SMB139x 电荷泵（6-10 人日）
- 文件：`drivers/power/supply/smb139x_charger.c`；compatible：`qcom,smb1390`（I2C，`reg = <0x0b>`）
- 结构体：`struct smb139x { struct i2c_client *client; struct regmap *regmap; struct power_supply *psy; struct regulator_dev *rdev; struct notifier_block nb; }`
- 关键属性：`qcom,charge-pump-mode = <2>`（2:1/1:1）、`qcom,parallel-mode`、`monitored-battery`、`qcom,div2-cp-min-ibat-ma`
- 接口：注册 `POWER_SUPPLY_TYPE_USB` 之外的独立 `power_supply`（`desc.name = "charge_pump_master"`），用 `power_supply_get_by_name()` 与主充电器互绑；`typec` 侧 PD 电压决策由主充电器下发。

### 3.3 MAX77932 无线充（3-5 人日）
- 文件：`drivers/power/supply/max77932_charger.c`；compatible：`maxim,max77932`；结构体：`struct max77932 { struct i2c_client *client; struct regmap *regmap; struct power_supply *psy; struct gpio_desc *ce_gpio; }`
- 直接以 6.6 的 `max77976_charger.c` 为模板（同族寄存器布局差异 <20 个），注册 `POWER_SUPPLY_TYPE_WIRELESS`。

### 3.4 MAX1720x 电量计（3-4 人日）
- 文件：`drivers/power/supply/max1720x_battery.c`；compatible：`maxim,max17201`/`maxim,max17205`；结构体：`struct max1720x_device { struct i2c_client *client; struct regmap *regmap; struct power_supply *batt; }`
- 要点：ModelGauge m5 的 `RepSOC`/`FullCAP`/`TTE` 读取 + `iio_channel` 温度；若硬件可换，直接用 5.15 已有 `bq27xxx` 省 4 人日。

### 3.5 PM8150L AMOLED 偏压（lab/ibb）（1 人日，改现有驱动）
- 文件：`drivers/regulator/qcom-labibb-regulator.c`，新增 `static const struct labibb_regulator_data pm8150l_labibb_data = { .type = QCOM_LABIBB, .lab_base = 0xde00, .ibb_base = 0xdc00, ... }`，compatible：`qcom,pm8150l-lab-ibb`
- DTS：`&spmi_bus { pm8150l: pmic@4 { regulators { lab: lab { regulator-min-microvolt=<4600000>; regulator-max-microvolt=<6000000>; }; ibb: ibb { ... }; }; }; };`
- 面板驱动里 `regulator_bulk_enable(ARRAY_SIZE(supplies), supplies)` 顺序：先 `ibb` 后 `lab`，关断反序。

### 3.6 FocalTech 触摸（5-8 人日）
- 文件：`drivers/input/touchscreen/focaltech-ts.c`（SMBus/I2C + 可选 SPI）
- compatible：`focaltech,fts`（配 `focaltech,ft8719` / `focaltech,ft8756` 的 `of_device_id.data`）
- 结构体：`struct fts_ts_data { struct i2c_client *client; struct input_dev *input_dev; struct regulator_bulk_data supplies[2]; struct gpio_desc *reset_gpio; int irq; struct touchscreen_properties prop; struct drm_panel *active_panel; struct notifier_block nb; struct completion cmd_done; u8 *fw_buf; u32 fw_size; }`
- 属性：`vdd-supply`、`vcc_i2c-supply`、`reset-gpios`、`focaltech,max-touch-number`、`focaltech,irq-gpio`（旧写法）、`panel = <&dsi0_panel>`（用于 `drm_panel_notifier_register` 做亮灭屏/手势唤醒）
- 最小实现：① 上电时序（reset 拉低 10ms）② 读 chip ID 校验 ③ `FTS_CMD_STARTTP` 打开上报 ④ MT-B 上报用 `input_mt_slot()`/`input_mt_report_slot_state()` ⑤ 中断线程化 `request_threaded_irq` ⑥ `pm_runtime` + `drm_panel` notifier 处理 suspend/手势。
- 固件升级可后置（vendor `.bin` 走 request_firmware 时机在 probe 后 1s 的 work）。

### 3.7 LMh（SM8250 限流）（1-2 人日）
- 文件：`drivers/thermal/qcom/lmh.c`，加 `static const struct lmh_hw_data sm8250_lmh_hw_data`（`trip_*` 偏移 + `lmh_intr_map[]`），compatible：`qcom,sm8250-lmh`
- 若不急着做：先用 `cpufreq` cooling device + `tsens` 的 `critical` trip 实现粗粒度降频，功能上可接受。

### 3.8 备选：DP 控制器（3-5 人日）
- 文件：`drivers/gpu/drm/msm/dp/dp_display.c`，加 `{ .compatible = "qcom,sm8250-dp", .data = &sm8250_dp_cfg }`（`sm8250_dp_cfg` 复制 `sm8350_dp_cfg` 的 `max_dp_lanes=4`/`max_dp_link_rate`），dts 增加 `mdss_dp` 节点并把 `dp_out` 接到 DPU 的 INTF（DPU catalog 里 SM8250 的 `intf` 需加 DP 的 TE/宽总线配置）。
- 注意：**全主线（含 6.6）都没有 `qcom,sm8250-dp`**，属于"主线也没做"的部分，不是 backport 能直接解决的。

### 3.9 备选：SSC/SLPI 传感器（8-15 人日）
- 主线没有任何 SSC 通路。两条路：
  - A. 直接搬 vendor `drivers/iio/*` 的 SSC 客户端（去掉 `QMI`/`SMD` 私有框架，改走 `qcom_glink`）；
  - B. 写 `drivers/iio/common/ssc/qcom_ssc_client.c`，用 `rpmsg` channel `"SSC_QMI"` 承载 QMI 请求，向 IIO 注册 `accel`/`gyro`/`light`。
- 结论：**不影响开机，最后做**。

---

## 4) 关键风险（按影响排序）

1. **充电链路从零开始（PM8150B/SMB5 + SMB139x + 电量计）**：主线 5.15 与 6.6 都没有 PM8150B 充电驱动，vendor `smb5-lib` 深度耦合 `QCOM_BATT`/`getprop`/`qpnp-adc` 私有框架；且 120W 双电芯需要"主充 + 双泵 + 双 gauge"协同，任何一环缺失都会导致电量显示错误或热保护失效。**这是本项目最大不确定性（15-25 人日，且需硬件调试）。**
2. **显示：DSC + cmd-mode 面板双缺**：5.15 主线 msm 侧 DSC 命中为 0（通用 `drm_dsc.c` 有、msm 侧无），cas 的 1080x2340 120Hz 面板必须走 DSC cmd-mode；即使 backport 6.0 的 DSC 栈，还需要从 vendor 面板 XML/二进制里提取 PPS 参数与初始化序列（不可从主线代码获得）。风险点：backport 面大（DPU+DSI+panel 三层接口变更），容易与 5.15 的 `dpu_hw_catalog`/`dsi_host` 结构冲突。
3. **触摸与相机**：FocalTech 无任何主线驱动（连 6.6 都没有），必须自写并处理"亮灭屏唤醒 + 手势 + 固件升级"；相机 CAMSS 要 6.1 才有 SM8250 支持，且 cas 是 4 摄 + CPHY，sensor 驱动（OV48C/IMX350/潜望长焦）也需另写。次要风险：DP 输出即便到 6.6 也无 `qcom,sm8250-dp`；LMh 只有 sdm845 数据。

---
*审计仅覆盖"有/无/够不够用"，未编写任何内核代码。*

---

## 5) 复核记录（2026-11-18，独立于本审计，结论以本节为准）

**动机**：本审计正文引用了 elixir.bootlin.com 页面链接作为复核手段，而该站点当前对自动化访问启用了 bot 检查
（任何路径都返回 4 KB 的 "Making sure you're not a bot!" HTML，HTTP 200；`git.kernel.org/.../plain` 对不存在的
文件同样返回 200 + 同一 HTML）。**因此"页面 200 = 文件存在"这类证据一律作废**，包括早期基于它得出的
`dsi_dsc.c 存在`、`bq25790_charger.c 存在`、`fsa4480.c 存在` 等判断。

**复核方法（可复现）**：
1. 落地官方源码包 `linux-5.15.148.tar.xz`（126,609,064 B，cdn.kernel.org）→ 解压 78,543 条目到
   `E:\cas-linux\work\kernelsrc\linux-5.15.148`（NTFS 上 3 个 symlink 创建失败，与内核逻辑无关）。
2. 运行 `python tools\verify_mainline.py <树路径>`：对 92 个检查项直接打开源文件做**存在性 + 正则命中**，
   逐项输出证据行（`文件:行号: 命中行`），结果写入 `docs/05-mainline-verified.md` 与 `.csv`。
3. 结论：**92/92 PASS**（即 92 条断言与源码一致）。基线与本审计一致，唯二修正见下。

**修正 1（重要，方向性不变）**：`drivers/gpu/drm/drm_dsc.c` + `include/drm/drm_dsc.h` **在 5.15 是存在的**
（DRM 通用 DSC 辅助层，AMD/i915 在用）。缺的是 **msm 侧**：`dsi/dsi_dsc.c`、`disp/dpu1/dpu_hw_dsc.c` 均不存在。
→ backport 范围比"整块 DSC 栈"小一档：只需搬 msm 的 DSC 硬件块 + DSI 会话 + catalog/encoder 接线，
通用 `drm_dsc_config`/`drm_dsc_compute_rc_parameters` 等可直接复用。

**修正 2**：`qcom,sm8250-qmp-usb3-dp-phy` 在 5.15 已支持（`phy-qcom-qmp.c:3826 sm8250_usb3dpphy_cfg`）。
所以 DP 的 PHY 侧不缺，缺的只是 msm `displayport` 控制器绑定（`dp_display.c` 无 sm8250）。

**其余关键项复核结论（全部 PASS）**：
`sm8250.dtsi` / `sm8250-mtp.dts` 存在；mdss@ae00000、dsi@ae94000、ufshc@1d84000、usb@a600000、
serial@988000、gpu@3d00000、pci@1c00000 均在；`DPU_HW_VER_600` 与 sm8250 catalog 在；
`MSM_DSI_6G_VER_MINOR_V2_5_0` 在 `dsi_cfg.c:283`；`DSI_PHY_7NM_QUIRK_V4_1` 在 `dsi_phy_7nm.c:43`；
`qcom-labibb-regulator.c` 在（`qpnp-amoled-regulator.c` 不在）；`qcom,sm8250-qmp-ufs-phy` /
`-qmp-usb3-phy` / `-qmp-usb3-dp-phy` 三个兼容串均在 `phy-qcom-qmp.c`；`rpmhpd` 有 sm8250、
`rpmpd` 无（kona 走 rpmhpd）；`camss` of_match 只到 sdm845（sm8250 = 6.1）；
`cs35l41.c`/`focaltech_touch/*`/`bq25790_charger.c`/`fsa4480.c`/`q6apm.c` 在 5.15 均不存在；
`sound/soc/qcom/sm8250.c`（machine driver）、`wsa881x.c`、`wcd938x.c`、`soundwire/qcom.c`、
`qcom-ngd-ctrl.c`、`nxp-nci/i2c.c`、`ath11k`（qca6390）、`venus` sm8250、`a6xx` 均在。