# 07 — 第一个可启动镜像（M1 实机验证手册）

> 状态：**镜像已产出并通过本地校验，等待上机**。
> 内核 5.15.148 + clang-14/lld-14 编译零警告；boot.img 参数与官方逐字段一致（已在 `06` 里字节级证明）。

---

## 1. 产物（`E:\cas-linux\work\out\`）

| 文件 | 大小 | sha256 前 32 位 | 用途 |
|---|---|---|---|
| `kernel-build\Image` | 31,650,304 B | `e5daf034b4bd733c551bdcd5a0477341` | arm64 内核本体 |
| `kernel-build\cas-5.15.dtb` | 82,466 B | `4a7a1468e0b8b50ee67155b538e172a0` | cas 板级设备树（含 6 条固定轨 + UFS 供电） |
| `kernel-build\boot-cas-5.15-clean.img` | 32,829,440 B | `28a7fb2d7d8453f2da2608de8c205389` | **首选**：新内核 + 自建 initramfs，**无 AVB 块**、不补零 |
| `kernel-build\boot-cas-5.15.img` | 134,217,728 B | `4245dc81413507258a02a3e8c355b7bd` | 同上内容 + 官方 AVB 块 + 补零到 128 MiB（"长得像官方包"的对照品） |
| `initramfs.cpio.gz` | 1,083,279 B | `750cd3afcd2679004ad457974aa919e5` | 上面的 ramdisk 源（busybox 静态 + M2 自动取证） |

> 注意：`boot-cas-5.15.img` 现在装的是**自建 initramfs**（早期那版装的是官方 ramdisk，已被覆盖）。
> 想要"新内核 + 官方 ramdisk"的对照品：`RAMDISK= bash scripts/build-kernel.sh bootimg`（不设 RAMDISK 即回落官方 ramdisk）。

三个镜像/包的编译信息：
`Linux version 5.15.148 (cas@localhost) (Ubuntu clang version 14.0.0-1ubuntu1.1, Ubuntu LLD 14.0.0) #1 SMP PREEMPT`
编译：**0 warning / 0 error**，首编 5m41s（16 线程）。

**该用哪个？**

- 想最快看到串口输出 → `boot-cas-5.15-clean.img`（自带 shell，不依赖 Android init）。
- 想验证"能不能喂得动 Android 用户空间" → `boot-cas-5.15.img`（官方 ramdisk，但 Android init 需要大量 Android 内核特性，大概率直接 panic，**仅作对照**）。

---

## 2. WSL2 环境（已装好，位置在 E 盘）

| 项 | 值 |
|---|---|
| 发行版 | `Ubuntu-22.04`（Ubuntu 22.04.5 LTS），**默认发行版** |
| 磁盘 | `E:\wsl\Ubuntu-22.04\ext4.vhdx`（当前 6.0 GB，动态增长；E 盘余量 71 GB→约 65 GB） |
| 用户 | `cas` / 密码 `cas`（sudo 免密；**建议改密码**） |
| 资源 | 16 vCPU / 23.8 GB RAM（WSL 默认吃一半，够用） |
| 源码树 | `~/kernels/linux-5.15.148`（3.3 GB，ext4 内，不要搬到 `/mnt/e`） |
| 工具链 | clang 14.0.0 / ld.lld 14.0.0 / llvm-ar / llvm-nm / llvm-objcopy / aarch64-linux-gnu-gcc 11.4 |
| 日志 | `~/logs`（预留） |

进入：`wsl -d Ubuntu-22.04`（已是默认，直接 `wsl` 也行）。

> 注意：C 盘上还留着旧的 `Ubuntu`、`Ubuntu-24.04` 两个发行版（各在 `C:\Users\User\AppData\Local\wsl\`）。
> C 盘只剩 18.9 GB，需要腾空间就 `wsl --manage <名字> --move E:\wsl\<名字>`（会停掉该发行版再搬）。

### 复现整条流水线

```powershell
wsl -d Ubuntu-22.04            # 进去
cd /mnt/e/cas-linux
sudo bash scripts/build-kernel.sh deps     # 已装过，可跳过
bash scripts/build-kernel.sh config        # 装 dts 进树 + defconfig + 片段
bash scripts/build-kernel.sh kernel        # 约 6 分钟（增量 <1 分钟）
bash scripts/build-kernel.sh bootimg       # 打 boot-cas-5.15.img
```

自建 initramfs 重打（本次用的命令）：

```bash
P=/mnt/e/cas-linux; OUT=$P/work/out/kernel-build
# initramfs 树已生成在 $OUT/initramfs-root，重打包：
( cd $OUT/initramfs-root && find . -print0 | cpio --null -o -H newc -R 0:0 | gzip -9 > $P/work/out/initramfs.cpio.gz )
python3 $P/tools/mkbootimg.py build -o $OUT/boot-cas-5.15-clean.img \
  --kernel $OUT/Image --ramdisk $P/work/out/initramfs.cpio.gz --dtb $OUT/cas-5.15.dtb \
  --kernel-addr 0x8000 --ramdisk-addr 0x1000000 --tags-addr 0x100 --dtb-addr 0x1f00000 \
  --page-size 4096 --header-version 2 --os-version 13.0.0 --os-patch-level 2024-03 \
  --cmdline "console=ttyMSM0,115200n8 earlycon loglevel=7 ignore_loglevel"
```

---

## 3. 配置审计（`=y` 才是编进 Image，`=m` 的没编）

| 类别 | 关键项 | 状态 |
|---|---|---|
| 平台 | `QCOM_SCM` `QCOM_SMEM` `QCOM_SMD_RPM` `QCOM_SMP2P` `QCOM_RPMH` `QCOM_RPMHPD` `QCOM_AOSS_QMP` | 全 `y` |
| 时钟/互连/pinctrl | `QCOM_CLK_RPMH` `SM_GCC_8250` `SM_DISPCC_8250` `PINCTRL_SM8250` `INTERCONNECT_QCOM(_SM8250/_RPMH)` | 全 `y` |
| 串口 | `SERIAL_QCOM_GENI` `SERIAL_QCOM_GENI_CONSOLE`（`uart2` 的 compatible 在 `sm8250.dtsi:908` 就是 `qcom,geni-debug-uart`） | `y` |
| 存储/UFS | `SCSI_UFS_QCOM` `PHY_QCOM_QMP` | `y` |
| USB | `USB_DWC3_QCOM` `PHY_QCOM_QMP` `PHY_QCOM_USB_SNPS_FEMTO_V2` | `y` |
| I2C（触摸/充电/音频总线） | `I2C_QCOM_GENI` | `y`（**第一版曾是 `m`，已修**） |
| IOMMU | `ARM_SMMU_QCOM` | `y` |
| 显示 | `DRM_MSM` `DRM_MSM_DSI` `DRM_PANEL_SIMPLE` `FRAMEBUFFER_CONSOLE` | `y` |
| 电源 | `REGULATOR_QCOM_RPMH` `REGULATOR_QCOM_LABIBB` `BATTERY_BQ27XXX` | `y` |
| 远程处理器 | `QCOM_Q6V5_PAS`（adsp/cdsp/slpi） | `y` |

⇒ `find arch/arm64 -name '*.ko'` = **0 个模块**：所有东西都 builtin，boot.img 里不用塞 modules。

两个踩过的符号名坑（写下来避免重复）：
`CONFIG_SMP2P` ✗ → 真名 **`CONFIG_QCOM_SMP2P`**；`CONFIG_PHY_QCOM_SNPS_FEMTO_V2` ✗ → 真名 **`CONFIG_PHY_QCOM_USB_SNPS_FEMTO_V2`**。

---

## 4. 上机步骤（设备已解锁 BL）

### 4.1 接线（必须先接，再谈成败）

UART 是 `uart2 @ 0x988000` = 官方 `ttyMSM0`。3.3V TTL，**只接 GND / TX(手机)→RX(USB-TTL) / RX(手机)←TX**，115200 8N1，不要接 VCC。
GPIO 位置与测试点见 `docs/01-stock-inventory.md` 的 uart2 段；没有测试点时用后盖内焊点（先量 GND 与 TX 静态电平 1.8V）。

### 4.2 启动

```powershell
fastboot devices                                  # 确认设备在
fastboot boot E:\cas-linux\work\out\kernel-build\boot-cas-5.15-clean.img   # 32 MB 干净镜像，首选
```

**只 `boot`，不 `flash`**：失败断电重启自动回 stock，零风险。

### 4.3 期望串口输出（依次出现）

```
[    0.000000] Booting Linux on physical CPU 0x0000000000 [0x411fd080]
[    0.000000] Linux version 5.15.148 (cas@localhost) (Ubuntu clang version 14.0.0-1ubuntu1.1 ...)
[    0.000000] Machine model: Xiaomi Mi 10 Ultra (cas)
...
[    0.xxxxxx] printk: console [ttyMSM0] enabled
...
==========================================================
  Xiaomi Mi 10 Ultra (cas) - Linux 5.15.148 booted
  shell in initramfs (RAM only, nothing persistent)
==========================================================
/ #
```

进 shell 后第一件事（这三条决定 M2 的下一步）：

```sh
cat /proc/iomem                 # ① 看 RAM 大小是否被 bootloader 填上、找 ramoops 空位
ls /sys/class/regulator         # ② 核对 rail 名（面板 vddio/vci/dvdd 要用）
dmesg | grep -iE 'ufs|geni|rpmh|smem|smmu|error|fail'   # ③ 谁没起来
```

---

## 5. 失败判读表（按"卡在哪一行"定位）

| 串口现象 | 最可能原因 | 处理 |
|---|---|---|
| **完全无输出** | ① 没接对/波特率错 ② bootloader 根本没加载镜像（`fastboot boot` 返回 OKAY 但 ABL 拒绝：镜像过大/AVB/`dtb_size` 不合规） ③ earlycon 没生效 | 先用官方 `boot.img` 复测串口链路；再确认 `fastboot boot` 后屏幕是否闪；用 32 MB 的干净镜像（不带 AVB 256 MB 尾巴更容易过） |
| 有 `Booting Linux` 但立刻卡住 | 设备树匹配失败 / memory 节点 size=0（见 §6） | 在 dts 里硬写 `memory@80000000` 的 size |
| `Kernel panic - not syncing: VFS: Unable to mount root fs` | 正常现象（我们没给根分区） | 用 initramfs 镜像；或加 `rdinit=/init` |
| 卡在 `Waiting for root device` | UFS 没起来（供电/PHY/时钟） | `dmesg` 看 `ufshcd` 报什么；M2 补 regulator |
| `qcom_smd_rpm` / `rpmh` 超时 | SMEM/RPMH 通道不匹配（vendor 用的是 cmd_db 固定地址） | 检查 `cmd_db`、`smem_mem` 预留是否被 bootloader 改写 |
| SMMU fault 刷屏 | `iommu` 与下游 DMA 描述符不匹配（常见于 UFS/USB） | 临时 `iommu.passthrough=1` 或 `arm-smmu.disable_bypass=0` 验证 |
| 反复重启 | 看门狗（`qcom_wdt` 没喂） | 加 `nowatchdog` 或禁用 `CONFIG_QCOM_WDT` |

---

## 6. 已知"依赖 bootloader 填值"的点（唯一的结构性风险）

`sm8250.dtsi:270` 的 memory 节点是：

```dts
memory@80000000 {
	device_type = "memory";
	/* We expect the bootloader to fill in the size */
	reg = <0x0 0x80000000 0x0 0x0>;
};
```

即 **size = 0，靠 ABL 在启动时补**（下游 4.19 的 kona dts 也是这么写的，所以 ABL 确实会 patch）。
若我们的镜像走的是同一路径（`fastboot boot` 正是 ABL 加载），它会被填上；**如果没填**，症状是
`Booting Linux` 后立刻 `Memory: 0MB` / `Unable to handle kernel NULL pointer`，此时在 `dts/cas-5.15.dts` 里加：

```dts
&{/memory@80000000} {
	/* 8 GB 版填 0x200000000；12 GB 版填 0x300000000；16 GB 版填 0x400000000
	 * 保守先用 4 GB 验证，能起来后再按实际容量加 */
	reg = <0x0 0x80000000 0x0 0x100000000>;
};
```

同理，`reserved-memory` 里 adsp/cdsp/slpi/wlan/ipa 等区域 sm8250.dtsi 已给全（`:298`–`:380`），
但**数值是 MTP 的**，与 cas 的实际 carveout 可能有差异 —— 等 M2/M3 用到 adsp/wlan 时再按官方
`dts\cas-merged.dts` 的 `reserved-mem` 段逐条对齐。

---

## 7. 下一步（M2，串口通了之后立刻做）

1. 回填 `memory` size（若需要）与 **ramoops** 预留区（拿 `/proc/iomem` 里的空洞）。
2. 打开 `&ufs_mem_hc` 的 `vcc/vccq/vccq2`（用 `/sys/class/regulator` 的实际名字），挂根分区 → 脱离 initramfs。
3. 面板 lab/ibb：用 mainline `qcom-labibb-regulator`（`CONFIG_REGULATOR_QCOM_LABIBB=y` 已开）接 pm8150l 的 lab/ibb，先让 DSI 能上电。
4. 记录一份"从 `fastboot boot` 到 shell"的完整串口日志存 `work/logs/boot-<日期>.log`，作为后续回归基线。
