# MI10U_5.15 — 小米 10 至尊纪念版（cas / SM8250）Linux 5.15 内核移植

> 把 Android 13 GKI 5.15 内核跑到小米 10 至尊纪念版（代号 **cas**，SM8250 / kona）上，
> 目标是让这块机器的屏幕、触摸、音频等外设在自编内核下真正工作起来。
> 本仓库提供内核源码与部分配套工具，供继续编译、验证和修复；启动镜像另需自备素材。

---

## 一、这是什么

本仓库包含一棵 Linux 5.15.195 内核源码树（基线：Google `android13-5.15-lts` / ACK，
含 Android 专用驱动：binder、ashmem、DMA-BUF heaps、ion、lowmem-killer 等），
在 `arch/arm64/boot/dts/qcom/cas-5.15.dts` 上为小米 10 至尊纪念版（SM8250）增加了整机设备树，
并对 MSM DRM（DPU / DSI）与面板驱动做了大量移植与调试补丁。

原厂内核为 4.19.157-perf 高通下游树（含 techpack）；本项目以 5.15 ACK 搭配原厂 Android 13 用户态，存在接口与硬件适配问题。

配套的外挂内核模块、打包工具、构建脚本放在 [`cas-extras/`](cas-extras/)。

---

## 二、当前状态

以下为历史记录，不能视为当前源码或新构建镜像的实机验收。A129（#54）有实机观察，A130（#55）未单独上机，**A131b（#57）在现有记录中已打包、待刷**。详见 [A126–A131 记录](cas-extras/docs/55-a126-a131-panel-init-dpu-probe.md)。

| 项目 | 观察及边界 |
| --- | --- |
| 内核、Android 用户态 | 较早版本曾记录启动、`sys.boot_completed=1` 及 zygote / system_server 启动，不代表 #57 已上机。 |
| UFS、USB、DRM | 曾记录 boot 读写回读、ACM/NCM 枚举、connector connected/enabled 与 `msmdrmfb`；注册不等于物理屏幕显示。 |
| 面板命令、TE | A129 同次开机对照：`skipdsc=1` 发送 55 条、TE 跳变 0/4000；`skipdsc=0` 发送 57 条、跳变 192/4000。初始化表共 58 条，不等于每次都发送 58 条；观察结果不单独证明唯一因果或画面输出。 |
| 屏幕 | 历史调试记录仍为黑屏，当前构建物未完成实机验收。 |

### 待排查方向

1. DPU / INTF：历史有 PP0 全零、CTL_START 和中断异常；某些 INTF TE 分支中 PP0 全零不单独证明故障。A131b 的 flush / IRQ / timing 打点仍待上机，不能预先断言 BIT31 缺失或 INTF 从未 flush。
2. DSC / 传输模式：原厂面板命令含 DSC 参数，当前驱动默认 video-burst、可切 cmd；压缩发送路径是待验证假设，并非已确认的唯一黑屏原因。
3. SMMU：曾记录 `fsr=0x402, cbfrsynra=0x820` context fault，应结合 SID、时间戳与映射信息归属，不能仅凭 fault 断定 DPU 取帧地址未映射。
4. AB / IBB：特定 `cas-pwr3` 实验写入后 MODULE_EN 被清，原厂 DTS 使用 `qcom,swire-control`；AP 在其他时序能否控制及其与黑屏的因果仍待验证。

---

## 三、目录结构

```
MI10U_5.15/
├── arch/arm64/boot/dts/qcom/cas-5.15.dts   ← 整机设备树（本项目的核心新增文件）
├── arch/arm64/configs/                     ← 内核配置片段见 cas-extras/config/
├── drivers/gpu/drm/msm/                    ← DPU / DSI 补丁主要落点
│   ├── disp/dpu1/
│   └── dsi/
├── drivers/gpu/drm/panel/panel-j1s.c       ← j1s 面板驱动（本机面板）
├── drivers/gpu/drm/panel/panel-j1s-cmds.h  ← 面板初始化命令表（58 on + 2 off）
├── cas-extras/                             ← 配套模块 / 工具 / 脚本 / 说明
│   ├── modules/                            ← 树外调试模块源码（cassoc / caste / caspwr / caspwr2 / caspwr3 / cas-gpio）
│   ├── tools/                              ← boot.img / dtb / cpio 打包解包工具
│   ├── scripts/                            ← 构建脚本
│   ├── config/                             ← 配置快照和历史片段
│   ├── legacy-initramfs/                   ← 有风险的历史参考源码，不是完整 ramdisk
│   └── docs/                               ← 移植过程中沉淀的技术文档
└── README.md
```

---

## 四、编译与打包

以下为实验步骤，不保证复现历史哈希或成功启动。本仓库不含 stock `dtbo.img`、原机 ramdisk、RTIC stub 或完整系统用户态；须自行取得与设备及固件匹配的素材，核对来源和使用权限。

### 4.1 环境

推荐 Ubuntu / WSL2 Linux 文件系统。历史构建使用 Ubuntu clang/LLD 18.1.3；不同发行版无后缀工具的版本不同，以下 meta 包不保证为 18。安装对应工具链后检查版本及路径：

```bash
sudo apt-get install -y --no-install-recommends \
  build-essential bc bison flex libssl-dev libelf-dev clang lld llvm \
  cpio kmod rsync python3 device-tree-compiler zstd xz-utils
# 如另行安装 LLVM 18，选择提供无后缀命令的工具目录：
export PATH="/usr/lib/llvm-18/bin:$PATH"
clang --version
ld.lld --version
command -v clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-objdump
```

### 4.2 配置与编译

`cas-extras/config/cas-a131b.config` 是开发树 `ack515/.config` 的快照，包含 `CONFIG_DRM_PANEL_J1S=y`；未证明与 #57 镜像的配置逐字一致，也不保证复现哈希。`olddefconfig` 可能调整配置，须检查差异。历史 `cas_defconfig.fragment` 不是该快照的等价物。

```bash
cd MI10U_5.15
mkdir -p out
cp cas-extras/config/cas-a131b.config out/.config
make O=out ARCH=arm64 LLVM=1 olddefconfig
grep -E '^(CONFIG_DRM_PANEL_J1S|CONFIG_DRM_MSM|CONFIG_EFI|CONFIG_MODULES)=|^# CONFIG_MODVERSIONS is not set|^CONFIG_MODVERSIONS=' out/.config
diff -u cas-extras/config/cas-a131b.config out/.config || true
make -j"$(nproc)" O=out ARCH=arm64 LLVM=1 Image
# 产物：out/arch/arm64/boot/Image
```

快照中 `CONFIG_EFI=y`；A96–A112 的历史记录指出含 `4d 5a 40 fa` 头部的镜像曾启动，不能仅凭 `MZ` 判断拒启或强制修改配置。

### 4.3 设备树和 boot.img 示例

历史 `legacy-initramfs/` 仅供研究，不是完整可重现的 ramdisk；其中存在原始块设备写入与无认证 root shell 等风险，移除旧硬编码 SSH 公钥不代表可安全部署。

entry 26、msm-id、RTIC stub 和 boot v2 地址均为实验记录口径，必须对照目标设备和固件确认。`fdt_add_symbols.py` 会覆盖已有同名标签并指向桩；符号存在不等于 overlay 语义正确，需另行核对。先设置以下变量，`CMDLINE` 不能超过 511 字节：

```bash
set -euo pipefail
: "${STOCK_DTBO:?请设置匹配设备的 stock dtbo.img 路径}"
: "${RAMDISK:?请设置匹配设备的 ramdisk 路径}"
: "${RTIC_STUB:?请设置匹配设备的 RTIC stub DTS/DTB 路径}"
: "${CMDLINE:?请设置已核验的内核命令行}"
for f in "$STOCK_DTBO" "$RAMDISK" "$RTIC_STUB"; do test -f "$f" || { echo "找不到: $f" >&2; exit 1; }; done
[ "$(printf '%s' "$CMDLINE" | wc -c)" -le 511 ] || { echo 'CMDLINE 超过 511 字节' >&2; exit 1; }
WORK="$(mktemp -d)"
echo "临时工作目录: $WORK"
KSRC="$PWD" bash cas-extras/scripts/build-dtb-sym.sh "$WORK/cas-base.dtb"
fdtget -t s "$WORK/cas-base.dtb" /__symbols__ i2c13 >/dev/null
python3 cas-extras/tools/fdt_add_symbols.py \
  --in "$WORK/cas-base.dtb" --out "$WORK/cas-stub.dtb" --dtbo "$STOCK_DTBO" --entry 26
python3 cas-extras/tools/mk_dtb_segment.py \
  --in "$WORK/cas-stub.dtb" -o "$WORK/cas-seg.dtb" \
  --msm-ids 0x164:0x20001 0x164:0x20000 0x164:0x10000 \
  --board-id 0x00:0x00 --append-stub "$RTIC_STUB"
python3 cas-extras/tools/patch_image_header.py out/arch/arm64/boot/Image \
  -o "$WORK/Image.boot" --offset 0x80000
python3 cas-extras/tools/patch_image_header.py "$WORK/Image.boot" --check --offset 0x80000
python3 cas-extras/tools/mkbootimg.py build \
  --kernel "$WORK/Image.boot" --ramdisk "$RAMDISK" --dtb "$WORK/cas-seg.dtb" \
  --kernel-addr 0x8000 --ramdisk-addr 0x1000000 --tags-addr 0x100 --dtb-addr 0x8000000 \
  --page-size 4096 --header-version 2 --name cas-5.15 --cmdline "$CMDLINE" -o "$WORK/boot-cas.img"
python3 cas-extras/tools/mkbootimg.py unpack "$WORK/boot-cas.img" "$WORK/inspect"
cmp "$WORK/Image.boot" "$WORK/inspect/kernel"
cmp "$RAMDISK" "$WORK/inspect/ramdisk"
cmp "$WORK/cas-seg.dtb" "$WORK/inspect/dtb"
sha256sum "$WORK/boot-cas.img"
```

回读后仍须检查所有头字段、DTB 内容与设备兼容性；上述示例不复制原镜像的全部头字段、不生成 AVB 签名，自检通过不等于启动成功。

### 4.4 上机前

核对机型、固件、boot 分区、镜像长度及头字段，备份并校验原 boot，准备恢复路径；确认 bootloader 与 AVB 状态。历史引导表现仅适用于对应设备和版本，解锁不保证镜像可以启动。

---

## 五、补丁说明（CAS 系列）

部分本项目改动以 `CAS<编号>` 注释标记；标记并非完整变更清单。主要分布在：

| 文件 | 说明 |
| --- | --- |
| `drivers/gpu/drm/msm/dsi/dsi_host.c` | DSI 主控移植：电压/时钟/软复位、命令 DMA、TPG、各类运行时旋钮 |
| `drivers/gpu/drm/msm/disp/dpu1/dpu_mdss.c` | MS-DSS 中断链（chained → request_irq 改造） |
| `drivers/gpu/drm/msm/disp/dpu1/dpu_hw_interrupts.c` | 中断使能 cache 与硬件不一致的修复 |
| `drivers/gpu/drm/msm/disp/dpu1/dpu_hw_ctl.c` | CTL flush / start 打点 |
| `drivers/gpu/drm/msm/disp/dpu1/dpu_encoder_phys_vid.c` | vblank 中断 refcount 门控修复 |
| `drivers/gpu/drm/msm/disp/dpu1/dpu_hw_catalog.c` | 为 cas 新增 INTF 表（带 tearcheck 中断） |
| `drivers/gpu/drm/panel/panel-j1s.c` | j1s 面板驱动 |
| `arch/arm64/boot/dts/qcom/cas-5.15.dts` | 整机设备树 |
| `drivers/spmi/spmi-pmic-arb.c` | SPMI 事务打点 |

### 运行时旋钮

DSI 侧暴露了 30 多个 `module_param`，可在不重编译的情况下现场调试（`/sys/module/msm/parameters/`）：

```
cas_te_trigger          cas_from_frame_buffer    cas_block_dma_within_frame
cas_force_cmd_cfg       cas_xfer_cmd_mode        cas_cmd_timeout_ms
cas_dma_fifo_ctrl       cas_dma_sched            cas_force_cmd_mode
cas_trig_sel            cas_pre_enable_host      cas_clk_force_on
cas_clk_keep_force      cas_clkstat_log          cas_disp_cc_log
cas_sw_reset_force      cas_fifo_reset           cas_lane_unstick
cas_dsi_tpg             cas_video_toggle         cas_vid_force_start
...
```

面板侧（`/sys/module/panel_j1s/parameters/`）：

```
mode hfp hbp hpw vfp vbp vpw clock fps
readid skiponcmds oncmdsinenable enablebl
skipdsc tearon dscval skipreset tracecmds
```

---

## 六、历史调试禁区（请勿直接复现）

以下为特定设备和时刻的观察，寄存器地址应重新核对；不同环境不保证相同行为。

| 操作 | 后果 |
| --- | --- |
| `cat /sys/kernel/debug/gpio` | `SError Interrupt`（`msm_gpio_dbg_show`）→ 内核 panic |
| `devmem 0xae6a800` / `0xae6a804`（历史探测地址） | 未开时序引擎时读到未映射地址 → `Bus error` 拖死整机 |
| 对运行中设备 `unbind ae00000.mdss` | DRM / fbdev / 网络共用路径被打死 |
| `readid=1`（面板读 ID） | 面板不回话 → 一次 `-110` 后整个初始化序列全废 |

---

## 七、许可

内核主体的许可说明见 [COPYING](COPYING) 和各文件许可标记。配套模块、脚本、文档及第三方内容应逐文件核查来源与许可；未确认权利归属的内容不作统一 MIT 或统一 SPDX 许可声明。

---

## 八、致谢与说明

* 内核基线来自 Google `android13-5.15-lts`（ACK）。
* 原厂 4.19 树的寄存器语义、面板时序、PPS 参数等作为移植参考。
* 本项目是**个人移植项目**，不保证任何设备安全性与稳定性。刷机有风险，后果自负。
* 欢迎提交 PR 一起把 DPU 流水线和 DSC 编码器补完。
