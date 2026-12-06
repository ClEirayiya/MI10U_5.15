# 小米 10 至尊纪念版（cas / SM8250 kona）移植 Linux 5.15 LTS 专业方案

> **阅读顺序**：先读 §0.3（实测修正，2026-11-18），它是当前唯一的事实基线；§0–§10 为方案正文，凡与 §0.3 冲突处，**一律以 §0.3 为准**（正文里 Android 10/11 等旧假设已标注作废）。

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
- DSI：**DSI ctrl 2.4（vendor 标称）** + **DSI PHY 7nm v4.1**。
  - 源码实测（5.15.148）：`dsi_cfg.c:283` 已含 `MSM_DSI_6G_VER_MINOR_V2_5_0` + `msm_dsi_6g_v2_host_ops`，DSI 控制器版本由硬件寄存器**自动识别**（dtsi 用通用 `qcom,mdss-dsi-ctrl`），不需要为 v2.4 做版本适配；`dsi_phy_7nm.c:43` 已定义 `DSI_PHY_7NM_QUIRK_V4_1`，PHY 侧零改动。**唯一真缺的是 DSC**（见 0.3.4 影响）。
- 面板：**OLED 1080x2340（0x438 x 0x924）**，**DSC command mode**，支持 **60 / 90 / 120 Hz** 三档。
- 调光/特性：FOD（屏下指纹区域）、HBM（高亮）、DC dimming 均通过 `mi,*` 私有属性下发，**不是标准 DRM 属性**，需要自建转换层（M3 任务）。
- 刷新率切换：GPIO tlmm **0x32**（gpio 50）。
- 面板多供应商（`j1s` / `l10a` / `l3a` / `j2` / `j2s` …），**运行时按 panel id 选择**，同一份 dts 内含多套 panel 节点。
- 供电：面板由 pm8150l 的 lab / ibb 两路偏压供电；**无背光芯片**（`wled` 节点 disabled），调光靠面板自身命令。
  - vendor 用的是私有 `qpnp-amoled-regulator`（**主线 5.15 / 5.16 / 5.18 / 6.0 / 6.1 / 6.6 全都不存在**，实测确认）。
  - 但主线有 **`drivers/regulator/qcom-labibb-regulator.c`**（实测存在）：直接拿它 + pm8150l 的寄存器基址/参数即可，不必自写 300 行私有 regulator（约 1 人日改参数）。
- 影响：M3 先固定单一 panel + 60 Hz 跑通 DSC cmd mode，再补 90/120 Hz 与 `mi,*` 调光语义；panel id 读取（通常经 DSI 读 0xDA/0xDB 或 cmdline）需在 bring-up 时确认。

### 0.3.6 触摸与指纹

- 触摸：**FocalTech FTS**，挂在 `qupv3_se13` 的 `i2c@a94000`，地址 **0x49**，dts compatible 写的是 **`"st,fts"`**。
  - **源码实测纠正**：主线 5.15 **没有** `st,fts` 触摸驱动。`drivers/input/touchscreen/` 里与 FTS 沾边的只有 `edt-ft5x06.c`（focaltech,ft6236 兼容，电容屏通用驱动，协议不同）和 `stmfts.c`（**STMicroelectronics** FingerTip，compatible `st,stmfts`，与本机无关）。→ **必须自写 FTS 驱动**（i2c 多点 + 亮灭屏唤醒 + 手势），可参考 `edt-ft5x06.c` 的 input-mt 骨架，寄存器/事件格式从 vendor `fts_*` 源码抄。
- 指纹：**Goodix 光学屏下**，依赖 **QSEE TA**（闭源可信应用）。**Linux 下不可用**，不排期；不影响开机与日常使用。

### 0.3.7 供电与充电

- 主充电：**pm8150b `smb5`**（USB PD/TypeC 角色切换、OTG、vbus 检测）。源码实测：主线**没有** `qcom_smb5.c`，6.6 也没有；`qcom-pmic-typec.c` 有（PD 角色切换可用）。
- 快充链路：**`bq25790`（0x6B）** + **双 `SMB1396`（0x34 / 0x35）电荷泵** + **`SMB1390`**（并联/分压拓扑），小米私有充电策略。
- 电量计：**`bq28z610`（0x55）**。
- TypeC/音频开关：**`fsa4480`（0x42）**。源码实测：`drivers/usb/typec/mux/fsa4480.c` **5.15 不存在**（6.0 才有），要么从 6.0 backport（约 1 人日），要么先固定路由（不切模拟音频）绕过。
- 无线充：接收端 **`rx1619`（0x61）**、**`idtp9415`（0x3b）**。
- 总线：以上器件全部落在 `qupv3_se15`（`i2c@884000`）/ `qupv3_se16`（`i2c@888000`）/ `qupv3_se17`（`i2c@88c000`）。
- 影响：M4 充电 bring-up 必须按「smb5 主控 + bq25790/SMB1396 从属」的分层实现，不能只写 smb5；电量计与充电策略分离。
  - 源码实测：`bq25790_charger.c` **5.15 不存在**（自写）；`smb139x` 无；`bq27xxx_battery.c` 在（`bq28z610` 需加 chip 支持）；`max77932` / `max1720x` 均无。→ 充电是**纯自写**区，估 15–25 人日不变。

### 0.3.8 音频

- 平台：**`kona-asoc-snd`**（machine driver）+ **bolero**（LPASS 数字部分）+ **`wcd938x`**（codec）+ **`wsa881x`**（智能功放）。
  - 源码实测：`sound/soc/qcom/sm8250.c`、`wcd938x.c`、`wsa881x.c`、`soundwire/qcom.c`、`lpass-wsa/va-macro.c`、`qcom-ngd-ctrl.c` 全在；但 **`q6apm.c`（AudioReach）5.15 不存在**，只有 legacy APR（`q6afe.c`）→ 先用 legacy 路径出声。
- overlay 额外新增 **2× Cirrus `cs35l41`（0x40 / 0x42）**，挂在 `qupv3_se3` 的 `i2c@98c000`。源码实测：`sound/soc/codecs/cs35l41.c` **5.15 不存在**（5.16 起才有）→ 需从 5.16 backport codec + amplifier 绑定（约 2–4 人日）。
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

---

<!-- 以下为方案正文（2026-11-18 初稿），与 §0.3 冲突处以 §0.3 为准 -->

> 目标设备：Xiaomi Mi 10 Ultra，设备代号 **cas**，平台 **SM8250（kona）**，出厂 Android 10 / MIUI 12，vendor kernel **msm-4.19**，boot header v2（无 vendor_boot），A/B + dynamic partitions。
> 目标内核：**linux-5.15.y（LTS）**主线 + linux-msm 补丁集，clang 编译，dtb 走 dtbo 分区。
> 文档性质：工程执行方案（WBS + 验收 + 风险）。所有器件型号以 vendor DTS 实测为准，标注「待确认」的不做假设。

---

## 0. 路线裁决（先定这个，否则后面全白干）

| 路线 | 内核 | 用户空间 | 可行性 | 结论 |
|---|---|---|---|---|
| **A** | 5.15 主线 | postmarketOS / Debian（systemd + wayland） | 高，可增量验收 | **推荐主线**。纯内核移植的正解：每个驱动都能独立验证，不被 HAL 绑架 |
| **B** | 5.15 主线 | AOSP 13/14（GKI 形态 + 自写 vendor HAL 接口层） | 中，需 libhybris 式胶水或重写 HAL | 二期可做。必须放弃「跑原厂 MIUI」的任何幻想 |
| **C** | 5.15 vendor 化 | 原厂 MIUI 12 用户空间 | 不具备工程可行性 | **否决**。原厂 vendor HAL / kgsl / msm_ion / adsprpc / qseecom 全部绑定 4.19 uapi 与私有 kABI，5.15 上 vendor 模块无法加载，等价于重写整机 HAL（10× 工作量且不可维护） |

**关键判断**：cas 的「移植内核」若以「刷完还能用 MIUI 全部功能」为验收，本质是**换 SoC 平台软件栈**，不是内核移植。因此验收标准必须写成「5.15 上能 boot → adb → 显示 → 触摸 → 充电 → WiFi → 音频 → 图形」，MIUI 保留在另一 slot 作为回滚。

最近参考系（务必先吃透，能省 3 个月）：
- 主线已有 `sm8250.dtsi` 与 `sm8250-mtp.dts`，且 **umi / cmi / lmi / alioth 等 kona 机型已有主线 dts**（pmaports 亦有 umi、lmi 端口）。
- 直接 fork `sm8250-xiaomi-umi.dts`（Mi 10）作为 cas 的骨架，改 display/touch/charger/regulator 差异，而不是从 mtp 从零写。

---

## 1. 验收标准（Definition of Done，按阶段冻结）

| ID | 里程碑 | 判据 |
|---|---|---|
| M0 | 可复现构建 | `make` 出 Image + dtb，CI 可重建，产物 sha256 入档 |
| M1 | 内核进得去、出得来 | `fastboot boot` 起 5.15，earlycon 打印到 `Booting Linux`，ramoops 能取回 panic |
| M2 | 有 shell | USB gadget RNDIS/ACM 通，`ssh`/`adb` 可用，rootfs 挂 UFS |
| M3 | 有画面 | DRM/DSI 点亮 2340×1080@60，控制台可见 |
| M4 | 能操作 | 触摸、电源键、音量键、亮度调节可用 |
| M5 | 能续航 | 充电（含 120W 双电芯降级策略）、电量计、温控、suspend/resume |
| M6 | 能联网 | WiFi（QCA6391/ath11k）、BT 可用 |
| M7 | 能出声 | 扬声器/听筒/耳麦、通话录音链路（无 modem 时仅本地播放） |
| M8 | 能跑图形 | GPU（A650）freedreno + zap shader，weston/gnome 硬加速 |
| M9 | 加分项 | 相机（CAMSS）、指纹、NFC、传感器（SEE/SLPI） |

**明确排除（Phase-3，单独立项）**：Modem 通话/数据（需 QMI + vendor modem firmware + 运营商认证，主线基本不做）、Widevine L1、指纹（依赖 QSEE TA）、快充协议完整握手。

---

## 2. 前置条件与不可逆操作防护（第 0 天，必须做完）

1. **解锁 BL**（小米解锁工具，绑定账号 168h/30d 规则），确认 `fastboot oem device-info` 显示 unlocked。
2. **全盘备份（EDL）**：`persist`、`modemst1/2`、`fsg`、`fsc`、`devinfo`、`xbl/xbl_config`、`tz`、`abl`、`dtbo`、`boot`、`vbmeta`、`super` 分区表。
   - persist 内含 **sensor 校准、WiFi/BT MAC、指纹校准、电池曲线**，刷丢后无法从官方包恢复（官方 fastboot 包不含 persist）→ 这是最容易造成「永久残废」的一步。
   - 优先用 9008 firehose loader 做全盘 raw dump（`lun0..lun5`），不要只依赖 TWRP 分区备份。
3. **建立救援通道**：保留 stock `boot_a/boot_b`、`dtbo_a/b`、`vbmeta` 镜像到本地与云端；验证 `fastboot boot` 能用（小米解锁后一般可用，若被禁则只能用 `fastboot flash boot` + 回滚脚本）。
4. **AVB 处理**：解锁后 `vbmeta` 仍会校验 boot/dtbo；准备好 `fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img`（flags=2 的空 vbmeta），并记录原始 vbmeta 以便回滚。
5. 拆机准备：QUP debug UART 引出点（需点位图），作为无显示阶段唯一可靠日志通道；无串口时全靠 earlycon + ramoops，调试效率下降 5×。

---

## 3. 工程基线与仓库结构

```
cas-linux/
├── build.sh                  # 唯一入口：TOOLCHAIN/defconfig/dtb 打包一条命令
├── configs/
│   ├── cas_defconfig         # 从 sm8250_defconfig 派生
│   └── fragments/            # disp.config usb.config audio.config cam.config
├── dts/                      # 上游化前的本地 dts（最终 PR 回主线）
│   ├── sm8250-xiaomi-cas.dts
│   ├── sm8250-xiaomi-cas-pmic.dtsi
│   └── sm8250-xiaomi-cas-display.dtsi
├── bootimg/                  # mkbootimg 参数、dtbo 拼装、slot 脚本
├── patches/                  # 按子系统编号的 quilt 补丁（每个补丁=一个验收点）
├── ci/                       # build + dtb 语法检查 + checkpatch
└── docs/                     # 本方案、BOM 表、bring-up 日志
```

- 内核基座：`linux-5.15.y` 最新 stable（5.15 是 LTS，维护到 2026-10），叠加 `linux-msm` 的 sm8250 相关补丁（display/usb/ufs 常需）。
- 工具链：`clang-r416183b`（AOSP 12）+ `aarch64-linux-gnu-gcc 11` 交叉（部分 asm 仍需 GCC）、`pahole`、`dtc 1.6+`、`mkbootimg/unpack_bootimg`（AOSP 11 分支，支持 header v2）、`mkdtimg`。
- 构建纪律：`O=out` 外部构建、`ccache`、`KCFLAGS=-Wno-error` 仅临时、每阶段 `defconfig` 用 fragment 叠加，禁止一份万能 config（否则 suspend 回归无法二分）。
- 版本纪律：每次能 boot 的提交打 tag `cas-boot-YYYYMMDD`，对应 boot.img 一起归档（内核与 dtb 必须成对，否则无法二分）。

---

## 4. 信息收集（vendor 树是唯一真相源，2 周）

从官方 fastboot 包 / OTA 里取 `boot.img`、`dtbo.img`、`vendor.img`、`system.img`，然后：

1. **拆 boot/dtbo**：`unpack_bootimg --boot_img boot.img --out boot_out`；`mkdtimg dump dtbo.img -b dtb_out`，得到 cas 的 vendor dtb（内含 `kona-cas-*.dts` 编译产物）→ `dtc -I dtb -O dts` 反编译成可读 dts。
2. **提取设备树拓扑**（决定 80% 的工作量）：regulator 供电路径、GPIO 编号与功能、I2C/SPI 总线上的每个从设备、pinctrl 状态、panel/touch/charger/fuelgauge/codec 的 compatible 字符串。
3. **提取 cmdline**：`boot_out/cmdline` + 从 stock 系统 `/proc/cmdline`，记录 `androidboot.*`、`console=ttyMSM0`、`earlycon` 参数格式、`board_id`/`ddr` 参数。
4. **defconfig 差分**：`vendor/kernel/arch/arm64/configs/vendor/kona_defconfig` 与 `gki_defconfig` 对比，得到小米私有开关清单（这是「哪些功能靠私有驱动」的答案）。
5. **BOM 落表**：产出 `docs/cas-bom.csv`（器件 | 总线 | 地址/CS | GPIO | vendor 驱动名 | 主线驱动 | 缺口 | 优先级）。这张表就是整个项目的任务分解依据。
6. **分区表落档**：`ls -l /dev/block/by-name/`、`super` 内动态分区布局、A/B slot 实际使用情况（cas 出厂默认 slot 可能非 a）。

产出物：`cas-bom.csv` + `cas-topology.dts`（注释版）+ `cas-cmdline.txt` + `cas-defconfig.diff`。**这四份文件不齐，不要开始写驱动。**

---

## 5. Bring-up 分层路线（严格自底向上，禁止跳级）

### Stage 0 — 让 5.15 在 cas 上跑起来（不需要任何驱动）
- 写最小 `sm8250-xiaomi-cas.dts`：`/memory`、`/chosen bootargs`、`cpus`、`psci`、`timer`、`intc`、`soc` 骨架，其余节点 `status = "disabled"`。
- 打 boot.img：kernel=Image、dtb=cas.dtb、cmdline 保留 `console=ttyMSM0,115200n8 earlycon`。
- **只用 `fastboot boot`，不 flash**（flash 前至少 10 次 boot 成功）。
- 通过判据：earlycon 出 `Booting Linux on physical CPU`。若黑屏无输出 → 先怀疑 dtb 未进 dtbo/boot 的 dtb 段、memreserve 冲掉 ramoops、或 `chosen` 覆盖了 bootloader 传入的 cmdline（kona 的 bootloader 会 append，注意 `bootargs` 不要写死覆盖）。

### Stage 1 — 时钟/中断/电源骨架
`gcc-sm8250`、`rpmh-rsc`、`rpmhpd`、`icc-rpmh`、`pinctrl-sm8250`、`qcom,rpmh-regulator`（pm8150/pm8150b/pm8150l/pm8009 四颗 PMIC 的 SPMI 拓扑必须与 vendor 完全一致，错一个 regulator 就是 later 的随机挂死）、`tsens`、`llcc`、`cpufreq-qcom-hw`（EPSS）。
- 坑：kona 的 `cpufreq` 走 `cpufreq-qcom-hw` + `qcom,cpufreq-hw` 双域（little/big），vendor 用了自定义 `msm_performance` 限频节点，主线必须换成 `devfreq`/`opp` 表，否则 GPU/CPU 会锁最低频。
- 判据：`dmesg` 无 `Failed to get regulator`；`cat /sys/kernel/debug/clk/clk_summary` 有非零频率；`lscpu` 看到 8 核（1×3.09 + 3×2.42 + 4×1.80 报点按 EPSS 实际 bin 读取）。

### Stage 2 — 存储（第一个「真实可用」节点）
`ufs-qcom` + `phy-qcom-qmp-ufs`（sm8250 的 UFS 3.1 PHY 配置表来自 vendor dts 的 `qcom,phy-init-sequence`，**必须逐字节搬**）。注意：
- `vcc`/`vccq`/`vccq2` 供电与 `reset-gpios` 时序；
- inline crypto（ICE）先关，跑通后再开（ICE 配错 = 数据静默损坏）；
- `ufs` 的 `lanes-per-direction`、gear 速率按 vendor 值，别用 mtp 默认。
- 判据：`/dev/sda` 出现，`dd` 读写 ≥800MB/s（UFS3.1 单通道）。

### Stage 3 — USB（开发效率分水岭，优先于显示）
`dwc3-qcom` + `phy-qcom-qmp-usb`（combo PHY），gadget 配 `RNDIS + ACM + mass_storage`。
- 坑：kona 的 USB 走 `usb_2` 控制器 + `qcom,usb-ssphy`，VBUS/ID 检测在 `pm8150b` 的 `typec` 节点，主线 `qcom-pmic-typec` 需要 `tcpm` 配置；没有 typec 时强制 `dr_mode = "peripheral"` 先跑通。
- 判据：主机能 ping 通板子（`usb0` 静态 IP），`ssh` 进去。**从此不用再拔插 tf 卡/重刷 boot 取日志。**

### Stage 4 — 显示（DRM/DPU + DSI + panel）
- `msm`（DPU）：5.15 的 `dispcc-sm8250` + `dpu` 已有 sm8250 catalog，但 cas 的 panel 是 **2340×1080 120Hz 双曲 OLED**，必须自写 panel driver：`panel-xiaomi-cas.c`（DSI 初始化序列从 vendor `dsi-panel-*.dtsi` 反编译搬，含 `mdss-dsi-on-command` 的 0x… 序列、`porch`、`timing`、`lp11` 时序）。
- 背光：cas 用 PMIC WLED（`pm8150l-wled`）或独立 `ktd3136`（待 BOM 确认）；亮度曲线按 vendor `backlight-max-level` 映射。
- 顺序：先 `simple-framebuffer`（bootloader 保留的 splash framebuffer）出彩色画面证明 panel 上电，再上 DRM。
- 判据：`modetest` 出图，`fbcon` 可见，120Hz 模式至少 60Hz 稳定。

### Stage 5 — 输入与电源键
- 触摸：cas 为 **on-cell 光学屏下方案**（IC 型号待 dts 确认，focaltech/novatek/synaptics 三选一）。主线 `focaltech`/`novatek` 驱动可直接用，但需 `vdd`/`iovdd`/`reset`/`irq` 四要素与 `panel` 的 `reset-gpios` 严格同步（顺序错 = 无中断）。
- 按键：`pm8150` 的 `pon`（power/vol-up）、`pm8150b`/`pm8009` 的 `gpio-keys`。
- 判据：`evtest` 有坐标且与屏幕方向一致（`touchscreen-swapped-x-y` 按实际调）。

### Stage 6 — 充电、电量、温控、suspend（最容易被低估的一块）
- cas 是 **双电芯 2S + 双电荷泵 120W**，vendor 用 `xm_charger` 私有框架（`/sys/class/power_supply/*` 一堆自定义节点）。主线无对应模型 → **必须自写** `cas-charger.c`：`pm8150b` 的 `qpnp,smb`（USB/DC 输入、OTG、boost）+ 双电荷泵 I2C 驱动（按 BOM 确认 SC8551/bq2597x 系）+ 2S 均衡与 NTC 保护。
  - 策略：第一阶段**只做 5V/2A 安全充电 + 原厂曲线查表限流**，120W 快充放到 M5 之后（涉及电池安全，宁慢勿炸）。
- 电量计：`pm8150b` 的 `qpnp,fg` 或独立 `bq27z561`（待确认），需从 persist 读电池曲线（`batt_profile`）。
- 温控：`tsens` + `lmh` + 自写 thermal zone（vendor `thermal-engine` 的 trip 点表可复用）。
- suspend：`rpmh` + `cpuidle-qcom`，`echo mem > /sys/power/state` 后电流 <20mA 才算过。
- 判据：充满自动停充、拔插重协商、`power_supply` 上报 SOC 误差 <3%。

### Stage 7 — 音频
`wcd938x`（codec）+ `wsa88xx`（扬声器 amplifier，SoundWire）+ `q6dsp`/`adsp` remoteproc + `q6apm`/`q6afe`（5.15 的 ASoC q6 栈已可用，但需自写 machine driver `sm8250-cas.c`，DAPM route 从 vendor `kona-cas.c` 搬）。
- 坑：`adsp` 固件必须取自 stock `vendor/firmware/adsp.mbn`（不能混用其他机型版本，会 crash）；`slimbus`/`soundwire` 的 `wsa` 时钟由 `lpass` 提供，`lpasscc` 节点漏了就是无声。
- 判据：`aplay` 出声、`arecord` 录音、耳机插拔检测。

### Stage 8 — 无线
- WiFi：**QCA6391（ath11k，PCIe）**。需要 `qcom,pcie-sm8250` + ath11k `qca6390` hw1.0 + **board-2.bin/bdwlan 校准文件**（从 stock `vendor/firmware` 抓，机型专属，缺失则只能 2.4G 且功率异常）。
- BT：`btqca` + `hci_qca`（走 UART/QUP），firmware `qca/…` 按 stock 版本取。
- 判据：`iw dev` 扫描、关联、iperf3 >300Mbps。

### Stage 9 — GPU
`msm/adreno` a650 + `zap shader`（`qcom,zap-shader` 固件从 stock 取，签名与 TEE 绑定），`gpucc-sm8250`、`opp` 表来自 vendor `kgsl` dtsi。
- 判据：`glmark2`/`weston` 硬加速，`/sys/class/devfreq` 有频率变化。

### Stage 10 — 相机（独立子项目，P3）
`camss` + `csiphy` + 自写 sensor subdev（OV48C 主摄 / 潜望长焦 / 超广）。**5.15 主线 CAMSS 对 sm8250 支持不完整**，需 backport 后续版本补丁或维护私有分支；sensor 的 `regulator`/`clock`/`cci` 时序全在 vendor dtsi。
- 现实预期：能出 RAW/预览即达标，3A（AE/AF/AWB）需 userspace（libcamera softISP）配合，工作量 3–6 人月。

### 明确做不了的（写进文档，避免无限投入）
- 指纹（光学屏下）：依赖 QSEE TA（`goodix_fp` 的 TA 在 `tz` 分区内），主线无法运行 TrustZone app → 只能做「原始 SPI 图像采集 + userspace 匹配」的实验性方案，不可作为验收项。
- Modem 通话/数据、Widevine L1、120W 完整快充协议、双卡、VoLTE。

---

## 6. 引导链与打包细节（踩坑高发区）

1. **boot header v2**：cas 是 Android 10 引导链，`mkbootimg --header_version 2`；`--dtb` 段若使用需与 dtbo 分区内容不冲突（SM8250 上 dtb 走 dtbo，boot 里 dtb 段填 0 长度或用 `--dtb_offset`）。
2. **dtbo 必须是完整 dtb list**：`mkdtimg create dtbo.img --page_size=2048 cas.dtb`，并保证 `id`/`rev`/`custom` 字段与 stock 一致（小米 bootloader 会按 `board_id`/`pmic_id` 选择条目，填错 = 直接不启动且无日志）。
3. **cmdline 不要覆盖 `androidboot.*`**：bootloader 传入的参数必须保留（`slot_suffix`、`hwcolor`、`ddr` 等），只追加 `console`/`earlycon`。
4. **A/B**：`fastboot --slot all flash boot`，或用 `fastboot boot` 临时验证；切 slot 用 `fastboot --set-active=a`。
5. **ramoops**：在 dtb 里保留 bootloader 的 `ramoops` memreserve（`0x9ff00000` 一带，按 stock dts 抄），否则 panic 后无任何可读信息。
6. **dm-verity**：rootfs 走 initramfs 时全关；接 UFS rootfs 时用 `root=/dev/sdaX rootwait` + `dm-mod.create` 按需。

---

## 7. 调试方法论

| 手段 | 用途 | 说明 |
|---|---|---|
| earlycon (`8250` on QUPv3 SE) | Stage 0–2 唯一日志 | 需 `qcom,geni-se-qup` 之前就能工作，直接在 dts 给 `earlycon=…,0x…` 物理地址 |
| ramoops/pstore | panic 回溯 | `/sys/fs/pstore/console-ramoops-0`，每次挂死必取 |
| USB RNDIS + ssh | Stage 3 之后主力 | 比 adb 稳，可 `dmesg -w` |
| `boot.img` 二分 | 定位回归 | 每 tag 归档 boot.img + dts，配合 `fastboot boot` 秒级切换 |
| `initcall_debug` + `ignore_loglevel` | 卡死定位 | 定位到具体 probe |
| 拆机 UART | 最后手段 | 需要点位图；只在「连 earlycon 都没有」时用 |

**常见死机点清单**（提前准备对策）：regulator 缺失导致 UFS probe 挂死；`pinctrl` 状态名拼错导致 I2C 无 ACK；`interconnect` 未配导致 display 花屏；`adsp` 固件不匹配导致 remoteproc crash loop；dtbo id 不匹配导致静默不启动。

---

## 8. 工作量与排期（单人全职估算）

| 阶段 | 内容 | 人周 | 累计 |
|---|---|---|---|
| P0 | 备份/解锁/工具链/信息收集 | 2 | 2 |
| P1 | Stage 0–1 骨架 boot + clk/pmic | 3–4 | 6 |
| P2 | Stage 2–3 UFS + USB shell | 3–5 | 11 |
| P3 | Stage 4–5 显示 + 触摸 | 4–8 | 19 |
| P4 | Stage 6 充电/电量/温控/suspend | 6–10 | 29 |
| P5 | Stage 7 音频 | 4–8 | 37 |
| P6 | Stage 8 无线 | 3–5 | 42 |
| P7 | Stage 9 GPU | 2–4 | 46 |
| P8 | Stage 10 相机（独立） | 12–24 | 58–70 |

- 3 人并行（内核/显示+输入/电源+音频），关键路径压到 **约 5 个月到 M7**；相机另计。
- 单人现实预期：**M3（有画面）≈ 3 个月，M7（日常可用）≈ 9–11 个月**。

---

## 9. 风险登记册

| 风险 | 概率 | 影响 | 缓解 |
|---|---|---|---|
| persist 丢失导致校准/MAC 永久损坏 | 中 | 致命 | 第 0 天 EDL 全盘 dump + 双备份 |
| panel 初始化序列搬运错误 → 黑屏且无日志 | 高 | 高 | 先用 simplefb 验证上电；序列逐条对照 vendor dtsi |
| 120W 双电芯充电自写驱动出安全问题 | 中 | 致命（热失控） | 一期只做 5V/2A + 硬件 NTC 兜底，快充后置 |
| ath11k 校准文件机型专属，缺失 | 高 | 中 | 从 stock vendor 分区原样提取并归档 |
| adsp/gpu 固件与 TEE 签名绑定 | 高 | 中 | 只用本机 stock 固件，禁止跨机型 |
| 主线 CAMSS 对 sm8250 不完整 | 高 | 中 | 相机独立分支，backport 或长期不合主线 |
| dtbo id 不匹配导致静默不启动 | 中 | 高 | 打包脚本强制校验 id/rev 并 diff stock |

---

## 10. 今天就能开始的 5 件事

1. 把官方 fastboot 包解出来，`unpack_bootimg` + `mkdtimg dump`，dtc 反编译出 `cas.dts`。
2. 建 `docs/cas-bom.csv`，把 dts 里所有 I2C/SPI 从设备与 regulator 填进去（这是后面所有排期的依据）。
3. 用 `sm8250-xiaomi-umi.dts` 做骨架，删到只剩 cpu/psci/timer/intc/memory，编出第一个能 `fastboot boot` 的 Image。
4. 验证 EDL 全盘 dump 可用，并把 persist 的 sha256 记下来（回滚时用来证明「没被动过」）。
5. 建立 `build.sh` + tag 纪律，第一个 tag 叫 `cas-boot-0001`（哪怕它 boot 不起来）。
