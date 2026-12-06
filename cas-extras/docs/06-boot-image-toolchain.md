# 06 — boot 镜像工具链与打包口径（字节级已复现）

> 目的：把"自己编的内核怎么变成能启动的 boot.img"这条链路**做成可验证的**，而不是靠试。
> 结论先给：`tools/mkbootimg.py` 用 stock 的 kernel/ramdisk/dtb 重新打包，产出与官方
> `boot.img` **sha256 完全一致**（134,217,728 B，`a0353a4b…5cd4c1eb`）。这证明打包参数
> 全对，后续只需替换 kernel（和 dtb）。

---

## 1. 官方 boot.img 的确切参数（sha256 取证）

`python tools\mkbootimg.py unpack work\stock\boot.img work\out\boot`

| 字段 | 值 | 说明 |
|---|---|---|
| magic | `ANDROID!` | boot image |
| header_version | **2** | 有 dtb 段 |
| header_size | 1660 | v2 header 长度 |
| page_size | **4096** | 所有段按 4 KiB 对齐 |
| kernel_size | 52,727,824 | offset 0x1000 |
| kernel_addr | **0x8000** | ← 不是 0x80000，也不是 0x10008000 |
| ramdisk_size | 1,330,716 | offset 0x20C2000 = 52,736,000 |
| ramdisk_addr | **0x1000000** | |
| second_size | 0 | 无 second 段 |
| tags_addr | **0x100** | 注意是 0x100 而非常见的 0x10000100 |
| dtb_size | 1,613,904 | 4 个串联 FDT（kona v2.1 / v2 / v1 / 173 B stub） |
| dtb_addr | **0x1f00000** | |
| os_version | 13.0.0 | |
| os_patch_level | 2024-03 | |
| name | （空） | |
| id[32] | `eb644bb7d9d6327a06aa3af299ee8c1118581021` + 12 字节 0 | 见 §3 |

**关键纠错**：早期把 `kernel_offset=0x1000`、`ramdisk_offset=0x20C2000` 当成加载地址是错的，
那是**文件内偏移**。mkbootimg 真正要的是上表的 addr 字段。

stock cmdline（逐字）：

```
console=ttyMSM0,115200n8 androidboot.hardware=qcom androidboot.console=ttyMSM0
androidboot.memcg=1 lpm_levels.sleep_disabled=1 video=vfb:640x400,bpp=32,memsize=3072000
msm_rtb.filter=0x237 service_locator.enable=1 androidboot.usbcontroller=a600000.dwc3
swiotlb=2048 loop.max_part=7 cgroup.memory=nokmem,nosocket reboot=panic_warm buildvariant=user
```

---

## 2. stock 镜像里藏着 AVB 块（重要）

镜像数据（header + kernel + ramdisk + dtb）在 **0x351b000 = 55,681,024** 处结束（页对齐），
紧接着是 **`AVB0`** 魔数的 AVB hash footer（小米私钥签名）。

后果：

1. 我们自己编的内核放进去后，**AVB 签名必然失效**。解锁 bootloader 下 bootloader 只打印橙色
   警告并继续启动；未解锁的机器会直接拒绝。
2. `fastboot boot <img>`（不写分区）是**最安全的验证方式**：重启即回到 stock，不动任何分区。
3. 若要产出"分区布局与官方一致"的镜像，用 `--tail-from work\stock\boot.img` 原样搬运该块；
   若想要干净镜像，去掉该参数，镜像在 dtb 后结束（大小 55,681,024 B 量级）。
4. 想彻底消除告警只能拿到小米私钥重签（不可得），或改 `vbmeta` 的 disable-verification 标志
   —— 都属于**刷分区**操作，M1 阶段不做。

---

## 3. `id[32]` 字段之谜（不影响启动）

AOSP `mkbootimg.py` 的算法是 `sha1(kernel‖ramdisk‖second‖recovery_dtbo‖dtb)` 取 20 字节 + 12 字节 0。
但 stock 的 `eb644bb7…581021` **不是**这个算法的结果：

- `tools/guess_id.py`：8 个候选片段（含 kernel/ramdisk/dtb/cmdline/name/各 size 字段）的
  1–4 元全排列 + md5/sha256 + 整镜像清零口径，**全部无命中**。
- 曾另写脚本尝试"带页填充 / header 前缀"口径的全排列，计算量过大（12 键 5 元排列 ≈ 9.5 万组合 ×
  每次 55 MB 哈希）已放弃并删除该临时脚本。

结论：厂商魔改或写死。该字段仅作记录，**bootloader 不校验**。所以：
`mkbootimg.py build --id eb644bb7d9d6327a06aa3af299ee8c1118581021` 可原样复现字节一致；
不打 `--id` 则按 AOSP 算法新算一个，同样能启动。

---

## 4. 已验证的打包器行为

```powershell
python tools\mkbootimg.py selftest work\stock\boot.img
```

输出（实跑）：

```
stock : 134217728 B  sha256 a0353a4be8b1e0f978381552907fba26ac3b4ed5a15fe2c90f2432335cd4c1eb
repack: 134217728 B  sha256 a0353a4be8b1e0f978381552907fba26ac3b4ed5a15fe2c90f2432335cd4c1eb
结果: 字节完全一致 ✅（打包器与 stock 的 mkbootimg 行为等价）
```

复现时踩过的三个坑（脚本里已修）：

| 现象 | 原因 |
|---|---|
| 首个差异 `@0x1e (stock=00 repack=f0)` | `second_addr` 必须取 stock 的 `0x0`，不能用默认 0xF00000 |
| 长度不等（55.7 MB vs 128 MB） | stock 镜像尾部补零到 128 MiB（分区大小），需 `pad_to` |
| `struct.error: unpack requires a buffer of 32 bytes` | sha1 digest 只有 20 字节，要补 12 字节 0 再 `unpack("<8I")` |

---

## 5. 构建 → 打包 → 验证 流水线

| 步骤 | 命令 | 产物 |
|---|---|---|
| 装工具链 | `scripts/build-kernel.sh deps`（WSL2 Ubuntu 22.04） | clang-14 / lld-14 / aarch64-gcc |
| 取源码 | `scripts/build-kernel.sh fetch` | `~/kernels/linux-5.15.148`（不要在 `/mnt/e` 上编译，慢 3–5 倍） |
| 生成配置 | `scripts/build-kernel.sh config` | `.config`（arm64 defconfig + `scripts/cas_defconfig.fragment`） |
| 编译 | `scripts/build-kernel.sh kernel` | `work/out/kernel-build/Image` + `cas-5.15.dtb` |
| 打包 | `scripts/build-kernel.sh bootimg` | `work/out/kernel-build/boot-cas-5.15.img` |
| 上机验证 | `fastboot boot <img>`（**不写分区**） | 串口 115200 看 dmesg |

`build-kernel.sh config` 会自动做两件事：
1. 把 `dts/cas-5.15.dts` 装进 `arch/arm64/boot/dts/qcom/`；
2. 在 `arch/arm64/boot/dts/qcom/Makefile` 追加 `dtb-$(CONFIG_ARCH_QCOM) += cas-5.15.dtb`。

---

## 6. 板级 dts 的当前状态（`dts/cas-5.15.dts`）

已用 cpp + dtc 编译验证通过（`dtc 1.8.1`）：

```
cas-5.15.dtb = 81,103 B
警告数 46，与主线 sm8250-mtp.dtb 的 46 条**完全同类**（无新增警告）
mtp: 46 warnings / 88,762 B
```

编译命令（Windows 上即可跑，不需要 WSL）：

```powershell
$K='E:\cas-linux\work\kernelsrc\linux-5.15.148'
$q="$K\arch\arm64\boot\dts\qcom"
C:\msys64\mingw64\bin\gcc.exe -E -P -x assembler-with-cpp -nostdinc -undef -D__DTS__ `
  -I "$K/include" -I $q -o "$q\cas-5.15.dts.tmp" "$q\cas-5.15.dts"
C:\msys64\usr\bin\dtc.exe -I dts -O dtb -o "$q\cas-5.15.dtb" "$q\cas-5.15.dts.tmp"
```

> 坑：`C:\msys64\usr\bin\cpp.exe` 会报
> `cc1.exe: error while loading shared libraries: ?` （msys2 runtime DLL 不在 PATH）。
> 用 **mingw64 的 `gcc -E`** 代替即可，功能等价。

dts 里已经打开：`uart2`（ttyMSM0）、`ufs_mem_hc`/`ufs_mem_phy`、`usb_1`(+hsphy/qmpphy)、
`qupv3_id_0`、`i2c13`（触摸 `st,fts` @0x49，含 GPIO38 reset / GPIO39 irq）、`i2c11`（马达）。
尚未打开：显示（M3）、充电（M4）、音频（M5）、WiFi（P2）、ramoops（等首次启动读 `/proc/iomem`）。

---

## 7. 安全红线（每次刷机前重读）

1. **只用 `fastboot boot`**，不 `flash`。第一次能起内核之前不碰任何分区。
2. 绝不写 `persist / persistbak / modemst1,2 / fsg / fsc / devinfo / keystore / cdt / devcfg /
   xbl* / abl* / tz / hyp / keymaster / sec* / uefi* / multiimg* / spunvm / mdtp*`（清单见
   `docs/partition-map.md` §3）。
3. `anti_version.txt = 31 0a`（计数 1）：**不要点系统更新**，否则 rollback 单向门关闭。
4. 首次启动必须接 USB-TTL（uart2 = GPIO 引脚见 `docs/01-stock-inventory.md`），
   无输出就断电重启回 stock。
5. stock 包 `F:\cas_images_OS1.0.4.0.TJJCNXM_13.0` 只读，任何产物落 `E:\cas-linux`。
