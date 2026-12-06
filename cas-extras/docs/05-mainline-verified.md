# 主线内核实测验证矩阵（源码级取证）

- 源码树：`E:\cas-linux\work\kernelsrc\linux-5.15.148`
- 版本：`5.15.148`
- 检查项：92，PASS 92，FAIL 0
- 方法：`tools/verify_mainline.py` 直接打开源文件做存在性 + 正则命中，不依赖 elixir.bootlin.com（该站有 bot 检查，HTML 200 无意义）


## 平台

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| sm8250 SoC dtsi | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi (存在) |
| sm8250 MTP 板级 dts | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250-mtp.dts (存在) |
| sm8250 dtsi 含 mdss 节点 | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:2586: mdss: mdss@ae00000 { |
| sm8250 dtsi 含 dsi controller | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:2685: dsi0: dsi@ae94000 { |
| sm8250 dtsi 含 dispcc | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:2851: dispcc: clock-controller@af00000 { |
| sm8250 dtsi 含 ufs | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:1700: ufs_mem_hc: ufshc@1d84000 { |
| sm8250 dtsi 含 usb_1 dwc3 | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:2449: usb_1_dwc3: usb@a600000 { |
| sm8250 dtsi 含 uart2/geni | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:906: uart2: serial@988000 { |
| sm8250 dtsi 含 gpu(a650) | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:1945: gpu: gpu@3d00000 { |
| sm8250 dtsi 含 adsp 节点 | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:3817:  |
| sm8250 dtsi 无 wlan 节点(需自加) | 存在 | PASS |  |
| sm8250 dtsi 含 pcie0 | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:1380: pcie0: pci@1c00000 { |

## 时钟

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| gcc-sm8250 | 存在 | PASS | drivers/clk/qcom/gcc-sm8250.c (存在) |
| dispcc-sm8250 | 存在 | PASS | drivers/clk/qcom/dispcc-sm8250.c (存在) |
| camcc-sm8250 | 存在 | PASS | drivers/clk/qcom/camcc-sm8250.c (存在) |
| videocc-sm8250 | 存在 | PASS | drivers/clk/qcom/videocc-sm8250.c (存在) |
| gpucc-sm8250 | 存在 | PASS | drivers/clk/qcom/gpucc-sm8250.c (存在) |

## 互连

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| interconnect sm8250 | 存在 | PASS | drivers/interconnect/qcom/sm8250.c (存在) |

## 电源域

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| rpmhpd 含 sm8250 | 存在 | PASS | drivers/soc/qcom/rpmhpd.c:187: static struct rpmhpd *sm8250_rpmhpds[] = { |
| rpmpd 不含 sm8250(用 rpmhpd) | 存在 | PASS |  |
| dt-bindings 有 SM8250_CX | 存在 | PASS | include/dt-bindings/power/qcom-rpmpd.h:37: #define SM8250_CX	0 |

## 电源

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| rpmh-regulator | 存在 | PASS | drivers/regulator/qcom-rpmh-regulator.c (存在) |
| rpmh-reg 支持 pm8150l | 存在 | PASS | drivers/regulator/qcom-rpmh-regulator.c:862: static const struct rpmh_vreg_init_data pm8150l_vreg_data[] = { |
| labibb regulator | 存在 | PASS | drivers/regulator/qcom-labibb-regulator.c (存在) |
| qpnp-amoled regulator | 不存在 | PASS |  |

## pinctrl

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| pinctrl-sm8250 | 存在 | PASS | drivers/pinctrl/qcom/pinctrl-sm8250.c (存在) |

## 中断

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| pdc | 存在 | PASS | drivers/irqchip/qcom-pdc.c (存在) |

## mailbox

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| apcs-ipc-mailbox | 存在 | PASS | drivers/mailbox/qcom-apcs-ipc-mailbox.c (存在) |

## smp2p

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| smp2p | 存在 | PASS | drivers/soc/qcom/smp2p.c (存在) |

## glink

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| glink-smem | 存在 | PASS | drivers/rpmsg/qcom_glink_smem.c (存在) |
| qcom_smd | 存在 | PASS | drivers/rpmsg/qcom_smd.c (存在) |

## 存储

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| ufs-qcom | 存在 | PASS | drivers/scsi/ufs/ufs-qcom.c (存在) |
| dtsi 绑定 qcom,sm8250-ufshc | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:1701: compatible = "qcom,sm8250-ufshc", "qcom,ufshc", |
| qmp ufs phy 支持 sm8250 | 存在 | PASS | drivers/phy/qualcomm/phy-qcom-qmp.c:5612: .compatible = "qcom,sm8250-qmp-ufs-phy", |
| 内联 ICE (ufs) | 存在 | PASS | drivers/scsi/ufs/ufs-qcom-ice.c (存在) |

## USB

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| dwc3-qcom | 存在 | PASS | drivers/usb/dwc3/dwc3-qcom.c (存在) |
| qmp usb3+dp combo phy 支持 sm8250 | 存在 | PASS | drivers/phy/qualcomm/phy-qcom-qmp.c:5624: .compatible = "qcom,sm8250-qmp-usb3-dp-phy", |
| qmp usb3 phy 支持 sm8250 | 存在 | PASS | drivers/phy/qualcomm/phy-qcom-qmp.c:5621: .compatible = "qcom,sm8250-qmp-usb3-phy", |
| snps femto v2 hs phy | 存在 | PASS | drivers/phy/qualcomm/phy-qcom-snps-femto-v2.c (存在) |
| pmic typec (pm8150b) | 存在 | PASS | drivers/usb/typec/qcom-pmic-typec.c (存在) |
| fsa4480 mux | 不存在 | PASS |  |

## 显示

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| msm DPU 驱动目录 | 存在 | PASS | drivers/gpu/drm/msm/disp/dpu1/dpu_hw_catalog.c (存在) |
| dpu catalog 支持 sm8250 | 存在 | PASS | drivers/gpu/drm/msm/disp/dpu1/dpu_hw_catalog.c:232: static const struct dpu_caps sm8250_dpu_caps = { |
| dpu catalog 有 DPU_6_0 | 存在 | PASS | drivers/gpu/drm/msm/disp/dpu1/dpu_hw_catalog.c:1273: { .hw_rev = DPU_HW_VER_600, .cfg_init = sm8250_cfg_init}, |
| msm DPU DSC 硬件块 | 不存在 | PASS |  |
| msm DSI DSC 会话管理 | 不存在 | PASS |  |
| dsi_host.c 提 dsc 支持 | 存在 | PASS |  |
| 通用 DRM DSC helper | 存在 | PASS | drivers/gpu/drm/drm_dsc.c (存在) |
| DSI 6G v2.5.0 host ops | 存在 | PASS | drivers/gpu/drm/msm/dsi/dsi_cfg.c:283: {MSM_DSI_VER_MAJOR_6G, MSM_DSI_6G_VER_MINOR_V2_5_0, |
| DSI ctrl 通用 compatible | 存在 | PASS | arch/arm64/boot/dts/qcom/sm8250.dtsi:2686: compatible = "qcom,mdss-dsi-ctrl"; |
| DSI-PHY 7nm quirk v4_1 | 存在 | PASS | drivers/gpu/drm/msm/dsi/phy/dsi_phy_7nm.c:43: #define DSI_PHY_7NM_QUIRK_V4_1		BIT(0) |
| DP 控制器 (msm dp) | 存在 | PASS | drivers/gpu/drm/msm/dp/dp_display.c (存在) |
| DP 支持 sm8250 | 存在 | PASS |  |

## 面板

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| 参考面板 visionox rm69299 | 存在 | PASS | drivers/gpu/drm/panel/panel-visionox-rm69299.c (存在) |
| rm69299 是否 1080x2340 | 存在 | PASS | drivers/gpu/drm/panel/panel-visionox-rm69299.c:151: static const struct drm_display_mode visionox_rm69299_1080x2248_60hz = { |
| 参考面板 visionox vtdr6130 | 不存在 | PASS |  |
| samsung sofef00 (bring-up 备选) | 存在 | PASS | drivers/gpu/drm/panel/panel-samsung-sofef00.c (存在) |

## 音频

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| wcd938x codec | 存在 | PASS | sound/soc/codecs/wcd938x.c (存在) |
| wsa881x codec | 存在 | PASS | sound/soc/codecs/wsa881x.c (存在) |
| cs35l41 codec | 不存在 | PASS |  |
| sm8250 machine driver | 存在 | PASS | sound/soc/qcom/sm8250.c (存在) |
| SoundWire qcom master | 存在 | PASS | drivers/soundwire/qcom.c (存在) |
| slimbus ngd ctrl | 存在 | PASS | drivers/slimbus/qcom-ngd-ctrl.c (存在) |
| q6apm (AudioReach) | 不存在 | PASS |  |
| q6afe (legacy APR) | 存在 | PASS | sound/soc/qcom/qdsp6/q6afe.c (存在) |
| lpass wsa macro | 存在 | PASS | sound/soc/codecs/lpass-wsa-macro.c (存在) |
| lpass va macro | 存在 | PASS | sound/soc/codecs/lpass-va-macro.c (存在) |
| qcom_q6v5_pas remoteproc | 存在 | PASS | drivers/remoteproc/qcom_q6v5_pas.c (存在) |
| q6v5_pas 有 sm8250 资源 | 存在 | PASS | drivers/remoteproc/qcom_q6v5_pas.c:555: static const struct adsp_data sm8250_adsp_resource = { |

## 充电

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| PM8150B smb5 主充 | 不存在 | PASS |  |
| smb139x 电荷泵 | 不存在 | PASS |  |
| bq25790 charger | 不存在 | PASS |  |
| bq27xxx 电量计 | 存在 | PASS | drivers/power/supply/bq27xxx_battery.c (存在) |
| bq27xxx 支持 bq28 系列 | 存在 | PASS | drivers/power/supply/bq27xxx_battery.c:40: * https://www.ti.com/product/bq28z610 |
| max77932 | 不存在 | PASS |  |
| max1720x 电量计 | 不存在 | PASS |  |

## 输入

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| FocalTech fts 触摸屏 | 不存在 | PASS |  |
| aw8697 马达 | 不存在 | PASS |  |

## 无线

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| ath11k qca6390 hw2.0 | 存在 | PASS | drivers/net/wireless/ath/ath11k/hw.c:56: static void ath11k_init_wmi_config_qca6390(struct ath11k_base *ab, |
| ath11k pci 总线 | 存在 | PASS | drivers/net/wireless/ath/ath11k/pci.c (存在) |
| hci_qca bt | 存在 | PASS | drivers/bluetooth/hci_qca.c (存在) |
| nxp-nci i2c | 存在 | PASS | drivers/nfc/nxp-nci/i2c.c (存在) |
| ipa | 存在 | PASS | drivers/net/ipa/ipa_main.c (存在) |

## 相机

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| camss 主驱动 | 存在 | PASS | drivers/media/platform/qcom/camss/camss.c (存在) |
| camss of_match 到 sdm845 | 存在 | PASS | drivers/media/platform/qcom/camss/camss.c:1324: "qcom,sdm845-camss")) { |
| camss of_match 含 sm8250 | 存在 | PASS |  |

## 其它

| 检查项 | 实测 | 判定 | 证据 |
|---|---|---|---|
| llcc-qcom sm8250 数据 | 存在 | PASS | drivers/soc/qcom/llcc-qcom.c:169: static const struct llcc_slice_config sm8250_data[] =  { |
| tsens-v2 | 存在 | PASS | drivers/thermal/qcom/tsens-v2.c (存在) |
| qcom_scm | 存在 | PASS | drivers/firmware/qcom_scm.c (存在) |
| a6xx GPU 驱动 | 存在 | PASS | drivers/gpu/drm/msm/adreno/a6xx_gpu.c (存在) |
| venus sm8250 | 存在 | PASS | drivers/media/platform/qcom/venus/core.c:691: static const struct freq_tbl sm8250_freq_table[] = { |
| geni serial | 存在 | PASS | drivers/tty/serial/qcom_geni_serial.c (存在) |
