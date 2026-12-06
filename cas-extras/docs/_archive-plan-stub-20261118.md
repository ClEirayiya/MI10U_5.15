# 小米 10 至尊版（cas）Linux 5.15 移植计划

<!-- 2026-11-18：本次改动仅按“在标题之后插入 0.3 节”的要求追加本节。
     落盘时 docs\ 下未见本文件既有正文（该目录仅有 cas-inventory.csv），
     因此 0.1 / 0.2 等原有章节未在此重建，待原稿归位后并入，本文件不臆造其内容。 -->

## 0.3 实测修正（2026-11-18，来自官方包逆向）

本节全部结论来自对官方最终版包的实测：`work\stock\boot.img`（header 解析 + dtb 段拆分）、`work\stock\dtbo.img`（dt_table 拆分）、`fdtoverlay` 合并 cas overlay 后的完整设备树（`dts\cas-merged.dts`，37,807 行 / 4,519 节点 / 991 个带 compatible）。以下数值均为实测，可直接作为后续 M1–M6 的验收基线。

### 0.3.1 取证与版本判定

- 源包：`F:\cas_images_OS1.0.4.0.TJJCNXM_13.0`，官方最终版，**只读**（禁止删除、修改、移动，不得在其中生成文件）。
- `boot.img`：134,217,728 B，sha256 `A0353A4BE8B1E0F978381552907FBA26AC3B4ED5A15FE2C90F2432335CD4C1EB`，mtime 2026-10-21。该哈希写进 `scripts\step1-unpack.ps1` 作为流水线入口校验，不匹配即中止。
- 系统版本：Android 13 / HyperOS 1.0.4.0（header 内 `os_version 13.0.0`、`os_patch_level 2024-03`）。
- **结论：原计划中按 "Android 10/11" 建立的假设全部作废**，包括：旧版 boot header v0/v1 布局、旧 `dtb`/`dtbo` 组织、旧 vendor 内核版本区间、以及按 Android 10/11 时代 GKI/vendor 关系推断的驱动来源。后续一律以 Android 13 + 5.15 vendor 基线为准。

### 0.3.2 boot.img 结构（header v2）

- header：v2，page_size 4096，header_size 1660，`dtb_addr = 0x1f00000`。
- kernel：52,727,824 B @ 0x1000。
- ramdisk：1,330,716 B @ file offset 52,736,000（header v2 按 page 对齐，0x1000 + 52,727,824 向上取整）。
- dtb 段：1,613,904 B @ 54,067,200，为 **4 棵串联 FDT**：
  - kona v2.1 SoC：540,219 B（off 0x00000000）——**合并用 base**；
  - kona v2 SoC：540,215 B（off 0x00083e3b）；
  - kona v1 SoC：533,297 B（off 0x00107c72）；
  - 173 B stub（off 0x00189fa3）。
- base dtb 里 `qcom,board-id` 全部是 `<0x00 0x00>`：**base 不区分机型**，机型完全由 dtbo overlay 的 board-id 选择。这意味着 cas 的板级差异必须靠 overlay 承载，不能指望 boot 内 base dtb。

### 0.3.3 dtbo.img 与机型选择

- `dtbo.img`：33,554,432 B，dt_table magic `0xd7b7ab1e`，29 个 entry，`total_size = 14,055,186`，page 4096，version 0。
- 全部 29 个 entry 的 `id`/`rev`/`custom[0..3]` 都是 0：**bootloader 不是靠 dt_table 的 id/rev 字段选机型**，而是解析 overlay 内部的 `qcom,board-id`（以及 model）匹配。
- **cas = entry 26**：overlay 偏移 `0x00c09aa4`（12,622,500），大小 507,130 B。
- cas overlay 内容：`model = "Qualcomm Technologies, Inc. xiaomi cas"`，`qcom,board-id = <0x29 0x00>`，`/plugin/` 形式（fragment 式覆盖），共 **127 个 fragment**。
- 结论：**`qcom,board-id = <0x29 0x00>` 就是 cas 的机型键**；M1 之后的 cas dts 必须保留该 board-id，否则与 dtbo 匹配不上。

### 0.3.4 合并设备树

- 合并方式：`fdtoverlay -i <kona v2.1 base dtb> -o cas-merged.dtb <entry 26 overlay>`，得 986,696 B；`dtc -I dtb -O dts` 反编译为 `dts\cas-merged.dts`（37,807 行）。
- 规模：4,519 节点 / 991 个带 compatible 的节点（清单见 `docs\cas-inventory.csv`）。
- 用法：后续所有硬件核对以 `dts\cas-merged.dts` 为准，`python tools\dts_query.py dts\cas-merged.dts buses|node|resolve ...` 直接查询。

### 0.3.5 显示

- SoC：SM8250（kona）；显示控制器为 **SM8250 DPU**，clock/power 域 `dispcc@af00000`。
- DSI：**DSI ctrl 2.4** + **DSI PHY 7nm v4.1**（Qualcomm 平台驱动族）。
- 面板：**OLED 1080x2340（0x438 x 0x924）**，**DSC command mode**，支持 **60 / 90 / 120 Hz** 三档。
- 调光/特性：FOD（屏下指纹区域）、HBM（高亮）、DC dimming 均通过 `mi,*` 私有属性下发，**不是标准 DRM 属性**，需要自建转换层（M3 任务）。
- 刷新率切换：GPIO tlmm **0x32**（gpio 50）。
- 面板多供应商（`j1s` / `l10a` / `l3a` / `j2` / `j2s` …），**运行时按 panel id 选择**，同一份 dts 内含多套 panel 节点。
- 供电：面板由 pm8150l 的 `qpnp-amoled-regulator`（lab / ibb 两路）供电；**无背光芯片**（`wled` 节点 disabled），调光靠面板自身命令。
- 影响：M3 先固定单一 panel + 60 Hz 跑通 DSC cmd mode，再补 90/120 Hz 与 `mi,*` 调光语义；panel id 读取（通常经 DSI 读 0xDA/0xDB 或 cmdline）需在 bring-up 时确认。

### 0.3.6 触摸与指纹

- 触摸：**FocalTech FTS**，挂在 `qupv3_se13` 的 `i2c@a94000`，地址 **0x49**；注意 compatible 是 **`"st,fts"`**（不是 `focaltech,*`），匹配主线上游 `st,fts` 驱动时不要按厂商名找。
- 指纹：**Goodix 光学屏下**，依赖 **QSEE TA**（闭源可信应用）。**Linux 下不可用**，不排期；不影响开机与日常使用。

### 0.3.7 供电与充电

- 主充电：**pm8150b `smb5`**（USB PD/TypeC 角色切换、OTG、vbus 检测）。
- 快充链路：**`bq25790`（0x6B）** + **双 `SMB1396`（0x34 / 0x35）电荷泵** + **`SMB1390`**（并联/分压拓扑），小米私有充电策略。
- 电量计：**`bq28z610`（0x55）**。
- TypeC/音频开关：**`fsa4480`（0x42）**。
- 无线充：接收端 **`rx1619`（0x61）**、**`idtp9415`（0x3b）**。
- 总线：以上器件全部落在 `qupv3_se15`（`i2c@884000`）/ `qupv3_se16`（`i2c@888000`）/ `qupv3_se17`（`i2c@88c000`）。
- 影响：M4 充电 bring-up 必须按「smb5 主控 + bq25790/SMB1396 从属」的分层实现，不能只写 smb5；电量计与充电策略分离。

### 0.3.8 音频

- 平台：**`kona-asoc-snd`**（machine driver）+ **bolero**（LPASS 数字部分）+ **`wcd938x`**（codec）+ **`wsa881x`**（智能功放）。
- overlay 额外新增 **2× Cirrus `cs35l41`（0x40 / 0x42）**，挂在 `qupv3_se3` 的 `i2c@98c000`。
- 已知不确定：`wsa881x` 与 `cs35l41` 同时存在树里（前者来自 base 音频配置，后者由 overlay 新增）。**以 cs35l41 为主用路径**，`wsa881x` 视为待实测（可能仅在特定 SKU/模式下启用）。
- 影响：M5 音频按 cs35l41 + wcd938x 组合先跑通播放/录音，wsa 留作可选。

### 0.3.9 网络（WiFi / 蓝牙）

- WiFi：**QCA6390**，走 **PCIe**（`cnss@b0000000`）+ **IPA** 卸载。
- 蓝牙：**QCA6390**，走 **SLIMbus**（`btfmslim`），**不是 UART**；M5 不能按常见 `hci_qca` UART 方案接。
- 影响：WiFi/BT 都依赖 QCA6390 firmware + `qcom,cnss-qca6390` 资源描述；主线 5.15 的 `ath11k` 只覆盖 WiFi 侧，BT SLIMbus 需额外方案。

### 0.3.10 存储与 USB

- 存储：**`ufs@1d84000`** + **`ufs-phy-qmp-v4`** + **`ice`**（inline crypto）+ **`qcrypto`**。
- USB：**`dwc3@a600000`** + **femto HS PHY**（USB2）；**QMP DP-combo PHY 在 dts 里是 disabled**（不接 DP alt mode）。
- 影响：M2 存储走 UFS + qmp-v4 PHY；USB 先做 HS（dwc3 + femto），DP over TypeC 不排期。

### 0.3.11 相机 / NFC / 传感器 / PMIC

- 相机：`camcc`（clock）+ `cpas`（power）+ **6× `csiphy1.2.1`** + **2× `cci`** + **5 颗 sensor**（型号与挂载见 `cas-inventory.csv`）。
- NFC：**NXP `SN100`**，`nq@28`，挂 `qupv3_se1` i2c 地址 **0x28**。
- 传感器：走 **SLPI / SSC**（`ssc@5c00000`），非 AP 直连。
- PMIC 全集：**`pm8150` / `pm8150b` / `pm8150l` / `pmk8002` / `pm8009` / `pm800800` / `pmprairie`**，全部在 **`spmi@c440000`**。
- 其他：**`aw8697` 马达（0x5A，`qupv3_se11`）**。

### 0.3.12 原计划中作废 / 修正的假设

- **作废**：按 Android 10/11 的 boot header、dtb/dtbo 组织、vendor 内核版本区间做的所有推断（实际 Android 13 / HyperOS 1.0.4.0，5.15 vendor 基线）。
- **作废**：base dtb 按机型区分（实际 base 的 board-id 全 0，机型只由 dtbo overlay 选）。
- **作废**：靠 dt_table 的 id/rev/custom 区分机型（实际 29 个 entry 全为 0，只能解析 overlay 内 board-id）。
- **作废**：触摸按 `focaltech,*` 匹配（实际 compatible 为 `"st,fts"`）。
- **作废**：蓝牙走 UART（实际 SLIMbus/`btfmslim`）。
- **作废**：面板有独立背光芯片（实际 `wled` disabled，用 qpnp-amoled-regulator + 面板命令调光）。
- **修正**：屏幕参数不是 1080p 常规 60Hz，而是 1080x2340 DSC cmd mode、60/90/120Hz、多供应商 panel。
- **保留待实测**：面板供应商选择逻辑、wsa881x 与 cs35l41 的主用关系、`mi,*` 私有属性的完整语义。
