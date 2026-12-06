# 01 — 官方包逆向与硬件清单（cas / Mi 10 Ultra）

> 数据来源：`F:\cas_images_OS1.0.4.0.TJJCNXM_13.0`（官方最终版，**只读**）。
> 方法：boot.img/dtbo.img 解包 → dt_table 拆分 → cas overlay 与 kona v2.1 base 合并 → dtc 反编译 → 节点/属性遍历。
> 产物：`dts\cas-merged.dts`（37,807 行 / 4,519 节点 / 991 个带 compatible）、`docs\cas-inventory.csv`。
> 版本：Android 13 / HyperOS 1.0.4.0，`os_version 13.0.0`，`os_patch_level 2024-03`。

---

## 1. boot.img

| 项 | 值 |
|---|---|
| 大小 | 134,217,728 B (128 MiB) |
| header | v2, page_size 4096, header_size 1660 |
| kernel | 52,727,824 B @ file 0x1000 |
| ramdisk | 1,330,716 B @ file 52,736,000 (0x20C2000) |
| dtb 段 | 1,613,904 B @ file 54,067,200 |
| sha256 | A0353A4BE8B1E0F978381552907FBA26AC3B4ED5A15FE2C90F2432335CD4C1EB |

dtb 段是 **4 个串联 FDT**：

| # | 内容 | 大小 |
|---|---|---|
| 0 | kona v2.1 SoC base | 540,219 |
| 1 | kona v2 SoC base | 540,215 |
| 2 | kona v1 SoC base | 533,297 |
| 3 | stub | 173 |

三个 base 的 `qcom,board-id` 都是 `<0x00 0x00>`，**机型不靠 base 区分**，靠 dtbo overlay 的 board-id 选。

内核 52.7 MB 说明厂商把几乎所有驱动都编进 Image（不是模块化），意味着 5.15 移植时"少什么就自己补"，没有现成 .ko 可蹭。

## 2. 开机命令行（原样）

```
console=ttyMSM0,115200n8 androidboot.hardware=qcom androidboot.console=ttyMSM0
androidboot.memcg=1 lpm_levels.sleep_disabled=1 video=vfb:640x400,bpp=32,memsize=3072000
msm_rtb.filter=0x237 service_locator.enable=1 androidboot.usbcontroller=a600000.dwc3
swiotlb=2048 loop.max_part=7 cgroup.memory=nokmem,nosocket reboot=panic_warm buildvariant=user
```

移植要点：
- `console=ttyMSM0,115200n8` 直接可用（GENI UART 在 5.15 主线有 `qcom_geni_serial`）；**串口是唯一可靠调试通道**，先把它打通再谈其它。
- `androidboot.usbcontroller=a600000.dwc3` 说明主 USB 控制器就是 `a600000`，与 dts 里 `qcom,dwc-usb3-msm@a600000` 一致。
- `video=vfb:640x400` / `msm_rtb` / `service_locator` 是 Android 遗留，Linux 启动可去掉；`swiotlb=2048` 建议保留（SM8250 + 大内存场景 DMA 需要）。
- 我们自己的 cmdline 建议：`console=ttyMSM0,115200n8 earlycon root=... rw swiotlb=2048 clk_ignore_unused pd_ignore_unused`（后两个在 bring-up 期非常有用）。

## 3. dtbo.img 与机型选择

| 项 | 值 |
|---|---|
| 大小 | 33,554,432 B |
| dt_table magic | 0xd7b7ab1e |
| header / entry | 32 / 32 字节 |
| entry 数 | 29 |
| total_size | 14,055,186 |
| page | 4096 |

**29 个 entry 的 id / rev / custom 全为 0** → Qualcomm bootloader 不按 id 选，而是把 dtbo 里所有 overlay 依次叠加、按 overlay 内的 `qcom,board-id` 匹配（实测 cas 机器的 board-id = `0x29 0x00`）。

entry 索引（按 dtbo 顺序）：0 kona MTP(WS)、1 munch、2 XR 5G UltraSound、3 pipa、4 skuld、5 cmi、6 XR 5G Fusion、7 elish、8 alioth、9 urd、10 kona MTP、11 thyme、12 lmi、13 XR kona Standalone、14 verthandi、15 dagu、16 kona standalone MTP、17 RUMI、18 poussin、19 umi、20 apollo、21 psyche、22 kona CDP、23 kona HDK、24 kona QRD、25 enuma、**26 cas**、27 kona AR Glass、28 kona CDP(LCD)。

cas overlay：偏移 `0x00c09aa4`，大小 **507,130 B**，`model = "Qualcomm Technologies, Inc. xiaomi cas"`，`qcom,board-id = <0x29 0x00>`，`/plugin/` 形式，**127 个 fragment**（覆盖 spmi_bus、thermal_zones、soc、usb0、usb_qmp_dp_phy、sde_dp、mdss_mdp 等，并内嵌约 50 个面板定义）。

> 移植含义：我们**不需要**照抄整个 overlay。做法是"以 cas overlay 为事实源，重写一份干净的 cas.dts"——只保留必要节点，丢掉 4.19 私有属性。

## 4. 硬件清单（已确认）

### 4.1 显示（最难、也最关键）

| 组件 | 节点 / 地址 | 说明 |
|---|---|---|
| DPU | `qcom,sde-kms` @ `ae00000` | SM8250 DPU，主线 `msm` 有 sm8250 catalog（需核对版本） |
| DSI ctrl | `dsi-ctrl-hw-v2.4` @ `ae94000` / `ae96000` | 双 DSI |
| DSI PHY | `dsi-phy-v4.1` @ `ae94400` / `ae96400` | 7nm，`dsi_pll_7nm_v4_1` |
| 时钟 | `dispcc` @ `af00000` | `qcom,kona-dispcc`，主线有 `dispcc-sm8250` |
| 面板 | 1080×2340（`0x438` × `0x924`），DSC，cmd mode | 60/90/120(144) Hz 多档 |
| 面板供电 | pm8150l `qpnp-amoled-regulator`（lab/ibb） | **主线没有**，必须自写（否则面板不亮） |
| 背光 | pm8150l wled = **disabled** | 自发光 OLED，无背光芯片 |
| 亮度/刷新 | `mi,mdss-dsi-panel-disp-rate-gpio = <&tlmm 0x32 0>`、`mi,*` HBM/DC-dimming/FOD 属性 | 私有实现，需在自写 panel 驱动里重新实现 |

面板**多供应商**（同一机型不同批次）：j1s、j2、j2s、j3s、k11a、l10a、l3a、l81a、m82、j11、j1t、j11r 等，运行时读 panel ID 选择；`qcom,dsi-display-primary` 里 `qcom,dsi-default-panel = <&dsi_sim_vid>`。
面板状态检测通过 reg_read，`status-offset-command = [39 00 00 00 00 00 05 ff aa 55 a5 81 15 01 00 00 00 00 02 6f 0f]`。

移植动作：先在主线 `drivers/gpu/drm/panel/` 写 **单面板**驱动（挑最常见的供应商，DSC cmd mode 1080×2340@60），把"能亮、能出图"跑通；多供应商识别和 120Hz/DC-dimming 后置。

### 4.2 触摸 / 生物识别

| 组件 | 位置 | compatible | 说明 |
|---|---|---|---|
| 触摸 | qupv3_se13 i2c @ `a94000`，addr `0x49` | `st,fts` | FocalTech FTS，坐标 1080×2340，带大量 `fts,touch-*zone-filter` 游戏防误触参数 |
| 指纹 | `fingerprint_goodix` | `goodix,fingerprint` | 光学屏下，gpio-reset / gpio-irq / fp-gpio-pwr，**依赖 QSEE TA → Linux 不可用** |
| 马达 | qupv3_se11 i2c @ `a8c000`，`0x5A` | `awinic,aw8697_haptic` | 线性马达 |

移植动作：FTS 驱动主线无同类（`edt-ft5x06` 不兼容），需从零写一个精简 i2c 触摸驱动（约 600–900 行，含中断+多点上报+唤醒手势可略）。

### 4.3 充电 / 电源（第二难点）

| 器件 | 总线 / 地址 | compatible | 作用 |
|---|---|---|---|
| pm8150b | SPMI 2/3 | `qcom,qpnp-smb5` + `qcom,qpnp-pdphy` | 主充电 + TypeC PD PHY |
| bq25790 | i2c@884000 `0x6B` | `ti,bq25790-charger` | 主 buck-boost 充电器（含 arti_vbus gpio） |
| smb1396 ×2 | i2c@884000 `0x34`/`0x35` | div2-cp master/slave | 双电荷泵（快充） |
| smb1390 ×2 | i2c@884000 `0x10`/`0x18` | div2-cp | 电荷泵（另一路/兼容） |
| bq28z610 | i2c@884000 `0x55` | `ti,bq28z610` | 电量计（真机电量） |
| max77932 | i2c@884000 `0x68` | `maxim,max77932` | Maxim buck-boost |
| fsa4480 | i2c@884000 `0x42` | `qcom,fsa4480-i2c` | TypeC 模拟开关（USB/音频） |
| pm8008 ×2 | i2c@884000 `0x08`/`0x09` | `qcom,i2c-pmic` | 相机 PMIC 对 |
| rx1619 + trim | i2c@888000 `0x61`/`0x67` | `nuvolta,wl_charger_rx1619` | 无线充接收 |
| idtp9415 | i2c@888000 `0x3b` | `idt,p9415` | 无线充 |
| max28200 | i2c@88c000 `0x2A` | `maxim,max28200` | 用途待查（疑电源/充电相关） |

移植动作：bring-up 阶段**只需要 bq25790 能限流充电 + bq28z610 读数**即可（保证电池不被耗干、能看电量）；双电荷泵快充、无线充全部后置。smb5（pm8150b）在主线没有，需自写最小 charger 驱动或直接用 bq25790 主控（推荐后者，绕开 smb5）。

### 4.4 音频

| 组件 | 位置 | 说明 |
|---|---|---|
| 声卡 | `qcom,kona-asoc-snd`，model `kona-mtp-snd-card` | 路由 `SpkrLeft IN → WSA_SPK1 OUT` / `SpkrRight IN → WSA_SPK2 OUT` |
| Codec | `qcom,bolero-codec` + `qcom,wcd938x-codec` | WCD938x（主 codec） |
| SWR | rx/tx macro | SoundWire |
| 功放 | 4× `qcom,wsa881x`（base）；overlay fragment@114 另加 **2× `cirrus,cs35l41` @ `0x40`/`0x42`（qupv3_se3 i2c @ `98c000`，带 reset-gpios）** |
| DSP | `qcom,lpass@17300000`（ADSP PIL） | 音频 DSP |
| 蓝牙 | `qcom,slim-ngd` @ `3ac0000` + `qcom,btfmslim_slave` | BT 走 **SLIMbus**（不是 UART！） |

> ⚠ 不确定项：wsa881x 与 cs35l41 同存。判断：cas 实机用 CS35L41 智能功放（overlay 显式新增 + 独立 reset gpio），wsa881x 是 base 配置残留。**上机后以 i2c 探测 0x40/0x42 是否有 ACK 作为最终判据**。

移植动作：5.15 上先只做 WCD938x + 耳机/听筒（PDM/I2S 路线），喇叭（CS35L41）后置——`cs35l41` 主线驱动在 5.15 是否存在需确认（见 mainline 审计）。

### 4.5 存储 / USB

| 组件 | 地址 | 说明 |
|---|---|---|
| UFS | `1d84000` + phy `1d87000`（qmp-v4） | 主线 `ufs-qcom` + `phy-qcom-qmp` 有 sm8250 |
| ICE | `1db0000` | 内联加密，主线 `ice.c` 有 |
| qcrypto | `1de0000` | 主线 `qce` 有 |
| SD | `8804000` | disabled（无卡槽） |
| USB3 | `a600000` + `snps,dwc3`；HS PHY `88e3000`（femto） | 主线 `dwc3-qcom` |
| DP-combo PHY | `88e8000` = **disabled** | 不启用（无视频输出需求） |

### 4.6 网络

| 组件 | 说明 |
|---|---|
| WiFi | `qcom,cnss-qca6390@b0000000`，QCA6390 over **PCIe**；主线 `ath11k` 支持 QCA6390（需 board-2.bin / bdwlan 校准文件） |
| BT | `qca,qca6390`，经 SLIMbus（`btfmslim_slave`）→ 主线 `hci_qca` 常规走 UART，SLIMbus 承载在 5.15 上基本没有现成方案（后置） |
| IPA | `1e00000`（含 ipa_smmu_wlan、pil 区域）——Linux 下**不需要**，ath11k 直接跑 |

### 4.7 相机 / 传感器 / NFC

| 组件 | 说明 |
|---|---|
| 相机 | `camcc@ad00000` + `cpas@ac40000` + 6× csiphy-v1.2.1 + 2× cci + 5 颗 sensor（含 eeprom/actuator/ois）+ jpeg/ipe/bps/a5 + cam_smmu |
| 闪光灯 | pm8150l `qcom,qpnp-flash-led-v2` |
| 传感器 | `qcom,ssc@5c00000`（SLPI PIL）+ `qcom,msm-ssc-sensors` + QMI —— 传感器全在 SLPI 固件里，Linux 无通路 |
| NFC | `nq@28`（se1 i2c @ `984000`），NXP SN100，主线 `nxp-nci` 可用（需 fw） |

相机在主线 CAMSS 上对 SM8250 基本无支持（需写 ISP 驱动），**明确后置到"可用手机"之后**，甚至放弃。

### 4.8 PMIC 拓扑

`spmi@c440000`：pm8150@0/1、pm8150b@2/3、pm8150l@4/5、pmk8002@6/7、pmxprairie@8/9、pm8009@a/b。
regulators：rpmh smpa4/5/6、ldoa2..18、smpc7/8、ldoc1..11、bobc1、smpf1/2、ldof1..7，以及 mx/cx/lmx/lcx/gfx/mmcx/ebi 的 lvl arc。
另有 `qcom,kona-pdc` 中断控制器、coresight tpdm/tpda 树。

移植动作：pm8150/pm8150b/pm8150l 的 **regulators 是开机必需**（UFS、显示、WiFi 供电全靠它）；主线有 `qcom-spmi-pmic` + `spmi-regulator` 框架和 pm8150 系列的部分定义，需要补/核对。

## 5. 结论：移植难度排序

1. **面板 + amoled regulator**（无主线驱动，必须自写；决定"有没有显示"）
2. **充电最小集**（bq25790 + bq28z610；保证设备可用不炸电池）
3. **触摸 FTS**（自写）
4. **音频 WCD938x / CS35L41**（部分 backport）
5. WiFi（ath11k + 校准文件）→ 相机 / 传感器 / 指纹（基本放弃或深度后置）

## 6. 待办

- [x] boot/dtbo 解包与合并树
- [x] 硬件清单
- [ ] partition.xml 分区表（`docs\partition-map.md`，子任务中）
- [ ] 主线 5.15 支持度审计（`docs\mainline-5.15-audit.md`，子任务中）
- [ ] BOM 表 `docs\cas-bom.csv`（与本文件配套）
- [ ] cas 干净 dts（去 4.19 私有属性）→ `dts\cas-5.15.dts`
- [ ] 串口 bring-up 验证板级时钟/供电
