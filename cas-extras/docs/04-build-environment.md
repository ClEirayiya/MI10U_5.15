# 04 — 构建与烧写环境手册（cas / SM8250 kona / Linux 5.15 主线）

目标：在本机（Windows + PowerShell 7）上可复现地 **克隆 5.15 → 配置 → 交叉编译 `Image` + `cas.dtb` → 打 header v2 的 `boot.img` 与 `dtbo.img` → 安全烧写 / 回滚 / 救砖**。

事实源（本手册所有数值均来自实测，不是估计）：

| 依据 | 路径 |
|---|---|
| stock boot header | `E:\cas-linux\work\out\boot\header.json` |
| stock dtbo 结构 | `E:\cas-linux\work\out\dtbo\dtbo_index.json` |
| 分区表 | `E:\cas-linux\work\stock\partition.xml` |
| 合并后设备树 | `E:\cas-linux\dts\cas-merged.dts` |
| 官方包（只读） | `F:\cas_images_OS1.0.4.0.TJJCNXM_13.0\` |

占位符约定：`[USER]` = WSL 用户名、`[KVER]` = 5.15.y 具体 tag、`[UART_LABEL]` = 自建 dts 里 console UART 的 node label、`[RAMOOPS_BASE]` = 自行挑的保留内存基址、`[SLOT]` = `a` 或 `b`。

---

## 0. 本机现状（实测）

### 0.1 取证方式与能力边界

本会话**没有命令执行通道**：Windows 主机上 PTY 捕获适配器不可用（探测调用返回 `capability_unavailable`，原文 *"Windows PTY process capture is unavailable because this adapter does not yet verify descendant cleanup"*）。所以第 0 节结论来自两类**可复核的静态证据**：

| 证据 | 能证明什么 |
|---|---|
| 文件/目录存在性（枚举） | 某个 `.exe` 装没装、装在哪 |
| `C:\msys64\var\lib\pacman\local\*\desc`（pacman 本地数据库） | **装了哪个版本**（包元数据，比 `--version` 更硬） |

`--version` 的实时输出与 `PATH` 的解析结果必须由本机跑一次探针补全（脚本已交付：`E:\cas-linux\scripts\build-env-probe.ps1`）：

```powershell
pwsh -NoProfile -File E:\cas-linux\scripts\build-env-probe.ps1
# 需要留档 / 交给 CI：
pwsh -NoProfile -File E:\cas-linux\scripts\build-env-probe.ps1 -OutJson E:\cas-linux\work\out\build-env.json
```

### 0.2 已核实：装了

| 组件 | 实测 | 证据 |
|---|---|---|
| MSYS2 | 完整安装于 `C:\msys64`，pacman 本地库 383 条包记录 | `C:\msys64\var\lib\pacman\local\` |
| `make` | **4.4.1-3**，`C:\msys64\usr\bin\make.exe` | `...\local\make-4.4.1-3\desc` |
| `bc` / `bison` / `flex` | `1.08.2-1` / `3.8.2-5` / `2.6.4-4` | 各自 `desc` |
| `gcc`（msys 目标） | `15.3.0-1`，产出 **PE/COFF** | `...\local\gcc-15.3.0-1\desc` |
| `binutils` | `2.47-1` | 同上 |
| `base-devel` | `2026.08-3` | 同上 |
| `dtc` | **1.8.1-1**；`dtc.exe` / `fdtoverlay.exe` / `fdtget.exe` / `fdtput.exe` / `fdtdump.exe` / `convert-dtsv0.exe` 全在 `C:\msys64\usr\bin\` | 包元数据 + 目录枚举 |
| `openssl` / `zstd` / `xz` / `gzip` / `tar` / `curl` / `wget` / `perl` | `3.6.5` / `1.5.7` / `5.8.4` / `1.15` / `8.23.0` / `1.25.0` / `5.42.3` | 各自 `desc` |
| `python` | **两个**：`C:\msys64\mingw64\bin\python3.14.exe`（3.14.8）与 `C:\msys64\usr\bin\python.exe`（3.12.15）；`python` 解析到哪个取决于 PATH 顺序 | 目录枚举 + 包元数据 |
| `git` | MSYS2 侧**没有**；`C:\Program Files\Git\cmd\git.exe` 存在（Git for Windows） | 目录枚举 |
| `wsl.exe` | 存在 `C:\Windows\System32\wsl.exe`；但 `C:\Users\User\AppData\Local\Packages\` 下**无** `*Ubuntu*` → 未安装任何发行版 | 目录枚举 |
| `E:` | 系统盘（存在 `E:\Windows`、`E:\Users`、`E:\ProgramData`）；工程在 `E:\cas-linux` | 目录枚举 |
| 官方包 | `F:\cas_images_OS1.0.4.0.TJJCNXM_13.0\images\` 含 `boot.img` / `dtbo.img` / `vbmeta*.img` / `super.img` / `persist.img` / `NON-HLOS.bin` / `xbl_*.elf` / `rawprogram0-5.xml` / `patch0-5.xml` / `gpt_*_0..5.bin`，以及 **EDL loader `prog_ufs_firehose_sm8250_ddr_4.elf` / `_5.elf`**（救砖齐备） | 目录枚举 |

### 0.3 已核实：缺（三条会直接卡住）

| 缺项 | 后果 | 落地动作 |
|---|---|---|
| **clang / LLVM**（无 `clang.exe`、无 `llvm-*`、无 `ld.lld`） | 走不了 `LLVM=1` | 只在 WSL 里装 `clang-14 lld-14 llvm-14`（第 2.2 节） |
| **任何 aarch64 交叉工具链**（无 `aarch64-linux-gnu-gcc/ld`） | 产不出 arm64 ELF | WSL `apt install gcc-aarch64-linux-gnu`（第 2.1 节）；MSYS2 的 `gcc 15.3.0` 只能产 PE/COFF，**编不了内核** |
| **`cpio`** | 做不了 initramfs | WSL `apt install cpio`（第 5.2 节） |
| `git`（MSYS2 侧） | — | 用 `C:\Program Files\Git\cmd\git.exe`，或 WSL 内 `git` |
| `pahole` / `libelf` / `elfutils` | `CONFIG_DEBUG_INFO_BTF` 无法生成 | 关掉 BTF（第 4.2 节）；WSL 可 `apt install dwarves libelf-dev` |
| `mkbootimg` / `unpack_bootimg` / `mkdtimg` | 打不了 `boot.img` / `dtbo.img` | 第 5.3 / 6.3 节（`pip install mkbootimg` + `mkdtimg.py`） |
| `fastboot` / `adb` | 烧不了机 | 第 7.0 节 |

### 0.4 关键纠正：`make` 不缺，缺的是 PATH

`C:\msys64\usr\bin\make.exe`（4.4.1）**确实存在**。"`make --version` 不是内部或外部命令"的真实原因是 PATH 里只有 `C:\msys64\mingw64\bin`，没有 `C:\msys64\usr\bin`。

```powershell
# 会话级修复（立刻生效）
$env:PATH = 'C:\msys64\usr\bin;' + $env:PATH
make --version            # 期望: GNU Make 4.4.1

# 永久修复（用户级，重开终端生效）
[Environment]::SetEnvironmentVariable('PATH',
  'C:\msys64\usr\bin;' + [Environment]::GetEnvironmentVariable('PATH','User'), 'User')
where.exe make
```

**但这不改变路线结论**：编内核要 arm64 ELF 工具链，MSYS2 里没有；卡点是工具链，不是 `make`。

### 0.5 stock 参数（打包必须照抄）

`boot.img`（`E:\cas-linux\work\out\boot\header.json`）：

| 字段 | 实测值 |
|---|---|
| `magic` | `ANDROID!` |
| `page_size` | **4096** |
| `header_version` / `header_size` | **2** / 1660 |
| `kernel_addr` / `kernel_size` | `0x00008000` / 52,727,824 B（file 偏移 `0x1000`） |
| `ramdisk_addr` / `ramdisk_size` | `0x01000000` / 1,330,716 B（file 偏移 `0x20C2000`） |
| `second_addr` / `second_size` | `0x0` / 0 |
| `tags_addr` | **`0x00000100`** |
| `dtb_addr` / `dtb_size` | **`0x01F00000`** / 1,613,904 B（file 偏移 `0x3380000`=54,067,200） |
| `os_version` / `os_patch_level` | **13.0.0** / **2024-03** |
| 镜像总大小 | 134,217,728 B（= boot 分区 128 MiB；尾部 78,532,608 B 补零） |

stock cmdline 原文：

```
console=ttyMSM0,115200n8 androidboot.hardware=qcom androidboot.console=ttyMSM0 androidboot.memcg=1 lpm_levels.sleep_disabled=1 video=vfb:640x400,bpp=32,memsize=3072000 msm_rtb.filter=0x237 service_locator.enable=1 androidboot.usbcontroller=a600000.dwc3 swiotlb=2048 loop.max_part=7 cgroup.memory=nokmem,nosocket reboot=panic_warm buildvariant=user
```

> ⚠ **必须纠正的常见误抄**：`0x1000` 与 `0x20C2000` 是 **文件内偏移**，**不是** `mkbootimg --kernel_offset / --ramdisk_offset`。header 里存的是**加载地址**：`--kernel_offset 0x8000`、`--ramdisk_offset 0x1000000`、`--tags_offset 0x100`、`--dtb_offset 0x1f00000`、`--base 0x0`。抄错这四个值 → 内核被加载到错误物理地址，无任何输出（看起来像"黑砖"）。

`dtbo.img`（`E:\cas-linux\work\out\dtbo\dtbo_index.json`）：

- `magic 0xd7b7ab1e`、`total_size 14,055,186`、`header_size 32`、`dt_entry_size 32`、`dt_entry_count 29`、`dt_entries_offset 32`、`page_size 4096`、`version 0`、文件补齐到 33,554,432 B（= dtbo 分区 32 MiB）。
- entry 结构 32 B：`{u32 dtb_size, u32 dtb_offset, u32 id, u32 rev, u32 custom[4]}`，**29 个 entry 的 `id`/`rev`/`custom[4]` 全为 0**。
- 数据区紧接 entry 表（`entry_00 offset 960 = 32 + 29×32`），**entry 之间不按页对齐**（`entry_00 size 457423` → `entry_01 offset 458383`）。
- 机型不靠 `id` 选，靠每个 overlay 内部的 `qcom,board-id`；cas = `<0x29 0x00>`，对应 `entry_26`（`offset 0x00c09aa4`，507,130 B）。

分区（`E:\cas-linux\work\stock\partition.xml`，`SECTOR_SIZE_IN_BYTES=4096`，UFS lun0..5，无 slot 后缀）：

| 分区 | 大小 | 分区 | 大小 |
|---|---|---|---|
| `boot` | 131,072 KB = 128 MiB | `dtbo` | 32,768 KB = 32 MiB |
| `super` | 8,912,896 KB ≈ 8.5 GiB | `userdata` | 12,582,912 KB = 12 GiB |
| `vbmeta` / `vbmeta_system` / `vbmeta_vendor` / `vbmeta_product` / `vbmeta_odm` | 各 128 KB | `metadata` | 16,384 KB |
| `misc` | 4,096 KB | `persist` / `persistbak` | 65,536 KB（各） |
| `modemst1` / `modemst2` / `fsg` | 2,048 / 2,048 / 2,048 KB | `fsc` | 128 KB |

`anti_version.txt` = **1**；`pkg_misc.txt`：`device=cas`、`build_number=V816.0.4.0.TJJCNXM`、`mi_os_build_version=OS1.0.4.0.TJJCNXM`。

### 0.6 串口事实（决定第 8 节）

`E:\cas-linux\dts\cas-merged.dts` 实测：

- 第 30 行：`serial0 = "/soc/qcom,qup_uart@988000"` → **stock 的 `ttyMSM0` 就是物理基址 `0x988000`**。
- 第 34048 行：`qcom,qup_uart@988000 { compatible = "qcom,msm-geni-console"; reg = <0x988000 0x4000>; interrupts = <0x00 0x25b 0x04>; status = "disabled"; }` → 主线必须改成 `compatible = "qcom,geni-debug-uart"` 且 `status = "okay"`（`qcom,msm-geni-console` 主线驱动不认）。
- 第 34064 行：`qup_uart@998000`（`qupv3_se6_4uart`）是 `qcom,msm-geni-serial-hs`、`status = "ok"` —— 那是高速串口，不是 console。
- 全文**没有** `ramoops` / `pstore` 节点（只有第 4455 行 `qcom,msm-imem@146bf000`）→ ramoops 必须自建 reserved-memory（8.3 节）。
- 全文**没有** `serial@a84000` 节点；UART 节点共 7 个（`988000` / `998000` / `a90000` / `a94000` / `88c000` / `890000` / `994000`）。网上顺手抄的 `0xa84000` 不是本机 console。

---

## 1. 构建方式选型

### 1.1 方案 A（推荐）：WSL2 + Ubuntu 22.04 原生编译

理由：arm64 内核构建需要 ELF 交叉工具链 + `cpio` + `libelf`，Linux 侧一条 `apt` 齐活；Windows 原生连链接器都产不出 ELF。

#### A-1 安装 WSL2 与 Ubuntu 22.04

```powershell
# 管理员 PowerShell；Win10 2004+ / Win11
wsl --install -d Ubuntu-22.04
wsl --set-default-version 2
wsl -l -v
wsl --status
# 首次进入需创建 [USER] 与密码
```

老版本（`--install` 不被识别）走手工启用：

```powershell
dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart
dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart
# 重启后：
Invoke-WebRequest -Uri https://wslstorestorage.blob.core.windows.net/wslblob/wsl_update_x64.msi -OutFile "$env:TEMP\wsl_update_x64.msi"
Start-Process msiexec.exe -ArgumentList "/i `"$env:TEMP\wsl_update_x64.msi`" /quiet" -Wait
wsl --set-default-version 2
wsl --install -d Ubuntu-22.04
```

#### A-2 Ubuntu 内一次装齐

```bash
sudo apt update
sudo apt install -y \
  build-essential git bc bison flex libssl-dev libelf-dev libncurses-dev \
  dwarves cpio kmod rsync ccache device-tree-compiler \
  python3 python3-pip python3-venv zip unzip xz-utils \
  gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu \
  clang-14 lld-14 llvm-14 \
  adb fastboot android-sdk-platform-tools-common
```

自检：

```bash
make --version | head -1
aarch64-linux-gnu-gcc --version | head -1
clang-14 --version | head -1
ld.lld-14 --version | head -1
cpio --version | head -1
pahole --version
dtc --version
fastboot --version
```

#### A-3 打包工具

```bash
# boot.img：pypi 包（同时提供 mkbootimg 与 unpack_bootimg）
python3 -m pip install --user mkbootimg
export PATH="$HOME/.local/bin:$PATH"
mkbootimg --help | head -5

# 备选：osm0sis 的 mkbootimg 脚本集
git clone --depth 1 https://github.com/osm0sis/mkbootimg "$HOME/tools/mkbootimg"
export PATH="$HOME/tools/mkbootimg:$PATH"
```

`mkdtimg` 官方源码依赖 AOSP 构建系统（`libufdt`），单独编不划算 → 用第 6.3 节给的等价 Python 实现（40 行，字段与 stock `dt_table` 完全对齐，可自检）。

#### A-4 源码树放 WSL 内部文件系统（关键提速）

`/mnt/e` 是 9p/DRVFS 跨系统访问，内核构建（几万次 small-file stat + 编译）会慢一个数量级。**源码与 `O=` 输出都放 WSL 内部，只把产物回拷 `E:`**。

```bash
# 首次导入（工程其余部分留在 E:，只同步到 home 便于本地编译）
mkdir -p "$HOME/cas"
rsync -a --exclude 'work/out' /mnt/e/cas-linux/ "$HOME/cas/cas-linux/"

# 编译输出也放 home
mkdir -p "$HOME/cas/build"

# 产物回拷（Windows 侧 tools\unpack_boot.py / dtbo_split.py 要用）
cp "$HOME/cas/build/arch/arm64/boot/Image" /mnt/e/cas-linux/work/out/
cp "$HOME/cas/build/arch/arm64/boot/dts/qcom/cas-5.15.dtb" /mnt/e/cas-linux/work/out/
```

`/etc/wsl.conf`（避免 `/mnt/e` 上文件全 0777、避免 CRLF 污染）：

```ini
[automount]
options = "metadata,umask=22,fmask=11"

[boot]
systemd = false
```

```powershell
# 写完生效
wsl --shutdown
```

```bash
git config --global core.autocrlf false
git config --global core.fileMode false
```

经验值：同一构建在 `/mnt/e` 约比 `~/` 慢 **3–5×**（瓶颈是 stat/sync，不是 CPU）；所以 `-j$(nproc)` 不要省。

### 1.2 方案 B（不推荐，仅用于 dts/dtb 这类轻活）：MSYS2 / Windows 原生

| 项 | 现状 | 处理 |
|---|---|---|
| `make` | **有** 4.4.1（`C:\msys64\usr\bin\make.exe`） | 把 `usr\bin` 加进 PATH（0.4 节） |
| `bc` / `bison` / `flex` | **有**（已装） | 无需处理 |
| `libssl-dev` | 有 `openssl 3.6.5` 运行库/头文件，但 Kbuild 在 MSYS2 上路径与 `.dll` 依赖仍会炸 | 不用于内核构建 |
| `libelf-dev` / `pahole` | **无** | 必须 `--disable DEBUG_INFO_BTF`，否则 `make` 直接失败 |
| **交叉工具链** | **无** `aarch64-*`；`gcc 15.3.0` 只产 PE/COFF | **硬阻断**：Kbuild 需要 ELF 输出 + Linux 链接脚本 |
| `cpio` | **无** | initramfs 只能在 WSL/Linux 侧做 |

结论：MSYS2 的正确用途就是本工程已在用的那一件事 —— `dtc.exe` / `fdtoverlay.exe` 做 dtb 合并与语法检查：

```powershell
# dts 语法检查（改完 dts 必跑）
C:\msys64\usr\bin\dtc.exe -I dts -O dtb -o $env:TEMP\cas-check.dtb E:\cas-linux\dts\cas-merged.dts

# overlay 合并验证（base + cas overlay）
C:\msys64\usr\bin\fdtoverlay.exe `
  -i E:\cas-linux\work\out\boot\dtblist\boot_00_off00000000.dtb `
  -o $env:TEMP\cas-merged-check.dtb `
     E:\cas-linux\work\out\dtbo\entry_26_off00c09aa4_id00000000.dtb
```

真正的内核构建一律走方案 A。

---

## 2. 交叉编译工具链

### 2.1 GCC 路线（Ubuntu 包 `gcc-aarch64-linux-gnu`）

```bash
sudo apt install -y gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu
aarch64-linux-gnu-gcc --version | head -1     # 22.04 自带 gcc 11.x

make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- defconfig
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j"$(nproc)" Image dtbs
```

### 2.2 Clang/LLVM 路线（Qualcomm 平台推荐）

`LLVM=1` 让 Kbuild 用 `clang` / `ld.lld` / `llvm-objcopy` / `llvm-strip` 整套；Ubuntu 的 `clang-14` 带版本后缀，用 `LLVM=-14` 让 Kbuild 自动补齐后缀：

```bash
sudo apt install -y clang-14 lld-14 llvm-14
clang-14 --version | head -1
ld.lld-14 --version | head -1

make ARCH=arm64 LLVM=-14 LLVM_IAS=1 defconfig
make ARCH=arm64 LLVM=-14 LLVM_IAS=1 -j"$(nproc)" Image dtbs
```

等价的"PATH 里 clang 已指向 14"写法：

```bash
make ARCH=arm64 LLVM=1 LLVM_IAS=1 -j"$(nproc)" Image dtbs
```

### 2.3 关于 `make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- LLVM=1`

能跑，但语义要清楚：**`LLVM=1` 会把 `CC`/`LD`/`AR`/`OBJCOPY` 全部覆盖成 LLVM 工具，`CROSS_COMPILE` 只剩少量 binutils 回退路径（如带前缀的 `nm`）在用**。两条路线二选一更干净：

```bash
# 全 LLVM
make ARCH=arm64 LLVM=-14 LLVM_IAS=1 ...
# 全 GCC
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- ...
```

`LLVM_IAS=1`：5.15 的 arm64 已支持 clang 集成汇编器，能省掉 GNU `as`，也避免 `.S` 文件在 clang 下的老问题。

### 2.4 `CROSS_COMPILE_ARM32`（本机不需要）

cas 的用户空间是纯 arm64（不会跑 32 位 userspace），也没有 32 位 compat 目标要编，因此**不需要**设这个变量。它只在需要 `arm-linux-gnueabi*-` 产物的特定目标上被引用。

若从别的脚本继承了该变量导致报错，**清空**它（填 `aarch64-` 是错的 —— 那不是 32 位工具链）：

```bash
make ARCH=arm64 LLVM=-14 CROSS_COMPILE_ARM32= Image dtbs
```

确实需要时（例如要 32 位 compat vDSO 相关目标）：

```bash
sudo apt install -y gcc-arm-linux-gnueabi
make ARCH=arm64 LLVM=-14 CROSS_COMPILE_ARM32=arm-linux-gnueabi- Image dtbs
```

### 2.5 AOSP clang（可选，与移植计划里的 `clang-r416183b` 对齐）

```bash
mkdir -p "$HOME/tools" && cd "$HOME/tools"
git clone --depth 1 https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86 -b main clang-aosp
export PATH="$HOME/tools/clang-aosp/clang-r416183b/bin:$PATH"
clang --version | head -1
make ARCH=arm64 LLVM=1 LLVM_IAS=1 -j"$(nproc)" Image dtbs
```

---

## 3. 源码获取

### 3.1 主路线：kernel.org stable（5.15.y LTS）

```bash
cd "$HOME/cas"

# 先列出可用 tag（决定 [KVER]）
git ls-remote --tags https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git 'refs/tags/v5.15.*' \
  | sed 's#.*refs/tags/##' | grep -v '\^{}' | sort -V | tail -5

# 浅克隆固定 tag（示例 v5.15.148；请替换为上面列出的最新 5.15.y）
git clone --depth 1 -b v5.15.148 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git linux-cas
cd linux-cas
git log -1 --format='%H %d %s'
```

已克隆后想再看 tag 列表（`sort -V` 做版本序，别用字典序，否则 `v5.15.9` 会排在 `v5.15.148` 后面）：

```bash
cd "$HOME/cas/linux-cas"
git fetch --tags --unshallow 2>/dev/null || git fetch --tags
git tag -l 'v5.15.*' | sort -V | tail -5
```

### 3.2 备选镜像

| 用途 | 地址 | 说明 |
|---|---|---|
| 官方 stable（推荐） | `https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git` | 5.15.y 权威来源 |
| GitHub 镜像 | `https://github.com/gregkh/linux`，`-b linux-5.15.y` | 与 kernel.org stable 同源，跟分支而非固定 tag |
| 注意 | `https://github.com/torvalds/linux` | **没有** `linux-5.15.y` 分支（只有 `master`）；要 5.15.y 请用 `gregkh/linux` |

```bash
git clone --depth 1 -b linux-5.15.y https://github.com/gregkh/linux linux-cas
```

### 3.3 版本选择

| 选择 | 何时用 |
|---|---|
| `v5.15.148` | 需要**已验证的固定点**，便于写进 CI 与文档 |
| 最新 5.15.y | 跟安全修复；代价是 bring-up 期间多一个变量 |

纪律：**每个能 boot 的提交打 tag `cas-boot-YYYYMMDD`，`boot.img` 与内核 commit 成对归档**，否则出问题无法二分。

---

## 4. 配置

### 4.1 基线

```bash
cd "$HOME/cas/linux-cas"
mkdir -p "$HOME/cas/build"
make ARCH=arm64 LLVM=-14 O="$HOME/cas/build" defconfig
```

`arm64 defconfig` 已含 `ARCH_QCOM` / `ARM64` / GICv3 / PSCI / `SERIAL_EARLYCON` / `DEVTMPFS`；下面是把 cas 从"能编"推到"能出 early console + 挂 UFS + 点屏"的增量。

### 4.2 关键选项（可直接粘贴执行）

> 按你的约束，本节**不落盘**为 `scripts/defconfig-fragment.sh`，直接粘进 WSL 执行。

```bash
cd "$HOME/cas/linux-cas"
CFG="$HOME/cas/build/.config"
c() { scripts/config --file "$CFG" "$@"; }

# ---------- 平台基础 ----------
c --enable ARCH_QCOM
c --enable ARM64
c --enable PCI
c --enable PCIE_QCOM
c --enable ARM_SMMU
c --enable IOMMU_SUPPORT
c --enable QCOM_IOMMU
c --enable QCOM_COMMAND_DB
c --enable QCOM_SMEM
c --enable QCOM_SMP2P
c --enable QCOM_SMSM
c --enable QCOM_RPROC_COMMON
c --enable QCOM_SYSMON
c --enable QCOM_LLCC
c --enable QCOM_TSENS
c --enable QCOM_PDC
c --enable QCOM_CPR

# ---------- 时钟 / pinctrl（SM8250 = kona） ----------
c --enable COMMON_CLK_QCOM
c --enable SM_GCC_8250              # gcc-kona
c --enable SM_DISPCC_8250           # dispcc
c --enable SM_GPUCC_8250
c --enable SM_VIDEOCC_8250
c --enable SM_CAMCC_8250            # camcc（若 5.15 无此符号，见 4.3 的 DROPPED 检查）
c --enable QCOM_CLK_RPMH
c --enable QCOM_CLK_SMD_RPM
c --enable QCOM_HFPLL
c --enable PINCTRL_MSM
c --enable PINCTRL_SM8250
c --enable PINCTRL_SPMI_MISC

# ---------- RPMH / SPMI / regulator（UFS、显示、WiFi 的供电全在这） ----------
c --enable QCOM_RPMH
c --enable QCOM_RPMHPD
c --enable MAILBOX
c --enable QCOM_APCS_IPC
c --enable QCOM_IPCC
c --enable SPMI
c --enable SPMI_MSM_PMIC_ARB
c --enable MFD_SPMI_PMIC
c --enable REGULATOR_QCOM_SPMI
c --enable REGULATOR_QCOM_RPMH
c --enable REGULATOR_QCOM_LABIBB     # pm8150l lab/ibb —— OLED 面板供电必需
c --enable QCOM_SPMI_ADC5
c --enable QCOM_SPMI_TEMP_ALARM

# ---------- 串口（唯一可靠调试通道） ----------
c --enable SERIAL_QCOM_GENI
c --enable SERIAL_QCOM_GENI_CONSOLE
c --enable SERIAL_EARLYCON
c --enable QCOM_GENI_SE             # GENI 公共层，I2C/SPI/UART 都依赖
c --enable I2C
c --enable I2C_QCOM_GENI
c --enable SPI
c --enable SPI_QCOM_GENI

# ---------- 存储 ----------
c --enable BLK_DEV_INITRD
c --enable RD_GZIP
c --enable SCSI
c --enable SCSI_UFSHCD
c --enable SCSI_UFSHCD_PLATFORM
c --enable SCSI_UFS_QCOM
c --enable PHY_QCOM_QMP
c --enable PHY_QCOM_QMP_UFS
c --enable EXT4_FS
c --enable EROFS_FS
c --enable EROFS_FS_ZIP
c --enable F2FS_FS
c --enable F2FS_FS_XATTR
c --enable TMPFS
c --enable DEVTMPFS
c --enable DEVTMPFS_MOUNT

# ---------- USB（dwc3@a600000 + femto PHY + gadget 调试口） ----------
c --enable USB_SUPPORT
c --enable USB
c --enable USB_DWC3
c --enable USB_DWC3_QCOM
c --enable USB_DWC3_DUAL_ROLE
c --enable PHY_QCOM_QMP_USB
c --enable PHY_QCOM_QMP_COMBO
c --enable PHY_QCOM_USB_SNPS_FEMTO_V2
c --enable USB_GADGET
c --enable USB_CONFIGFS
c --enable USB_CONFIGFS_F_FS
c --enable USB_CONFIGFS_ACM
c --enable USB_CONFIGFS_RNDIS
c --enable USB_CONFIGFS_MASS_STORAGE

# ---------- 显示（先 DPU/DSI/PHY，面板驱动后加） ----------
c --enable DRM
c --enable DRM_KMS_HELPER
c --enable DRM_MSM
c --enable DRM_MSM_DSI
c --enable DRM_MSM_DSI_7NM_PHY
c --enable DRM_MSM_DP
c --enable DRM_PANEL
c --enable DRM_FBDEV_EMULATION
c --enable FB
c --enable FRAMEBUFFER_CONSOLE
c --enable BACKLIGHT_CLASS_DEVICE

# ---------- 远端处理器（PIL；音频/WiFi 固件加载要用） ----------
c --enable QCOM_Q6V5_COMMON
c --enable QCOM_Q6V5_PAS
c --enable RPMSG
c --enable RPMSG_QCOM_GLINK_SMEM

# ---------- SLIMbus（BT 走 btfmslim，不是 UART） ----------
c --enable SLIMBUS
c --enable SLIM_QCOM_CTRL
c --enable SLIM_QCOM_NGD_CTRL

# ---------- WiFi（QCA6390 over PCIe；还需要 board-2.bin/bdwlan 固件） ----------
c --enable CFG80211
c --enable MAC80211
c --enable RFKILL
c --enable ATH11K
c --enable ATH11K_PCI

# ---------- 输入（电源键 / 音量键） ----------
c --enable INPUT
c --enable INPUT_EVDEV
c --enable INPUT_PM8941_PWRKEY
c --enable INPUT_QPNP_POWER_ON

# ---------- CPU 频率 ----------
c --enable CPU_FREQ
c --enable ARM_QCOM_CPUFREQ_HW

# ---------- 崩溃取证（ramoops，见 8.3） ----------
c --enable PSTORE
c --enable PSTORE_RAM
c --enable PSTORE_CONSOLE
c --enable PSTORE_PMSG
c --enable MAGIC_SYSRQ

# ---------- bring-up 期先关掉（会报错/拖慢） ----------
c --disable DEBUG_INFO_BTF        # 没有 pahole 时必关
c --disable MODULE_SIG
c --disable SECURITY_LOCKDOWN_LSM

# 收敛依赖
make ARCH=arm64 LLVM=-14 O="$HOME/cas/build" olddefconfig
```

### 4.3 必做自检：哪些符号被 Kconfig 丢了

`scripts/config --enable` 对**不存在的符号是静默失败**（写进去，但 `olddefconfig` 后消失）。每次改完必须跑：

```bash
cd "$HOME/cas/linux-cas"
CFG="$HOME/cas/build/.config"
for s in ARCH_QCOM PCIE_QCOM SM_GCC_8250 SM_DISPCC_8250 SM_CAMCC_8250 \
         QCOM_RPMH QCOM_RPMHPD REGULATOR_QCOM_SPMI REGULATOR_QCOM_LABIBB \
         QCOM_SPMI_ADC5 SERIAL_QCOM_GENI SERIAL_QCOM_GENI_CONSOLE \
         SCSI_UFS_QCOM PHY_QCOM_QMP_UFS DRM_MSM DRM_MSM_DSI DRM_MSM_DSI_7NM_PHY \
         USB_DWC3_QCOM PHY_QCOM_USB_SNPS_FEMTO_V2 QCOM_Q6V5_PAS \
         SLIMBUS SLIM_QCOM_NGD_CTRL ATH11K ATH11K_PCI \
         EXT4_FS EROFS_FS F2FS_FS PSTORE_RAM INPUT_PM8941_PWRKEY ; do
  grep -q "^CONFIG_$s=y" "$CFG" || echo "!! DROPPED: $s"
done
```

出现 `DROPPED` 时的定位法（以 camcc 为例）：

```bash
grep -rn -i "camcc" "$HOME/cas/linux-cas/drivers/clk/qcom/Kconfig"
grep -rn "8250"   "$HOME/cas/linux-cas/drivers/clk/qcom/Kconfig" | head
```

符号在 5.15 里可能叫别的名字，或该驱动尚未进主线 —— **以 Kconfig 为准，不要硬凑**。

---

## 5. boot.img 打包

### 5.1 先有 Image 与 dtb

```bash
cd "$HOME/cas/linux-cas"
make ARCH=arm64 LLVM=-14 O="$HOME/cas/build" -j"$(nproc)" Image dtbs
ls -l "$HOME/cas/build/arch/arm64/boot/Image"
ls -l "$HOME/cas/build/arch/arm64/boot/dts/qcom/" | grep -i cas
```

### 5.2 最小 initramfs（busybox，Stage-0 用）

Stage-0 **不需要 rootfs**：initramfs 里直接起 shell，走 `console=ttyMSM0`。需要 **arm64** 版 busybox（amd64 主机上取 arm64 包）：

```bash
mkdir -p "$HOME/cas/dl" && cd "$HOME/cas/dl"
sudo dpkg --add-architecture arm64 && sudo apt update
apt download busybox-static:arm64
dpkg-deb -x busybox-static_*_arm64.deb "$HOME/cas/dl/bb"
file "$HOME/cas/dl/bb/bin/busybox"     # 期望: ELF 64-bit LSB ... ARM aarch64
```

若 `apt download` 拿不到，直接从 ports 归档取（挑目录里最新的 `_arm64.deb`）：
`http://ports.ubuntu.com/ubuntu-ports/pool/main/b/busybox/`

组装：

```bash
rm -rf "$HOME/cas/initramfs"
mkdir -p "$HOME/cas/initramfs"/{bin,sbin,etc,proc,sys,dev,tmp,mnt,newroot}
cp "$HOME/cas/dl/bb/bin/busybox" "$HOME/cas/initramfs/bin/busybox"
chmod +x "$HOME/cas/initramfs/bin/busybox"
for a in sh mount umount cat ls dmesg sleep echo mkdir mknod; do
  ln -sf busybox "$HOME/cas/initramfs/bin/$a"
done

cat > "$HOME/cas/initramfs/init" <<'EOF'
#!/bin/busybox sh
/bin/busybox --install -s /bin
mount -t proc     none /proc
mount -t sysfs    none /sys
mount -t devtmpfs none /dev 2>/dev/null
echo "=== cas 5.15 initramfs up ==="
cat /proc/version
exec setsid sh -c 'exec sh </dev/ttyMSM0 >/dev/ttyMSM0 2>&1'
EOF
chmod +x "$HOME/cas/initramfs/init"

cd "$HOME/cas/initramfs"
find . -print0 | cpio --null -ov --format=newc 2>/dev/null | gzip -9 > "$HOME/cas/build/ramdisk-cas.cpio.gz"
ls -l "$HOME/cas/build/ramdisk-cas.cpio.gz"
```

### 5.3 mkbootimg（header v2，参数照抄 stock）

```bash
CMDLINE='console=ttyMSM0,115200n8 earlycon root=PARTLABEL=userdata rootwait rw swiotlb=2048 clk_ignore_unused pd_ignore_unused init=/sbin/init'

mkbootimg \
  --kernel         "$HOME/cas/build/arch/arm64/boot/Image" \
  --ramdisk        "$HOME/cas/build/ramdisk-cas.cpio.gz" \
  --dtb            "$HOME/cas/build/arch/arm64/boot/dts/qcom/cas-5.15.dtb" \
  --base           0x00000000 \
  --kernel_offset  0x00008000 \
  --ramdisk_offset 0x01000000 \
  --second_offset  0x00000000 \
  --tags_offset    0x00000100 \
  --dtb_offset     0x01f00000 \
  --pagesize       4096 \
  --header_version 2 \
  --os_version     13.0.0 \
  --os_patch_level 2024-03 \
  --cmdline        "$CMDLINE" \
  --output         "$HOME/cas/build/boot-cas-5.15.img"

ls -l "$HOME/cas/build/boot-cas-5.15.img"
```

参数与来源一一对应（不要改）：

| 参数 | 值 | 来源 |
|---|---|---|
| `--pagesize` | `4096` | `header.json.page_size` |
| `--kernel_offset` | `0x8000` | `header.json.kernel_addr` |
| `--ramdisk_offset` | `0x1000000` | `header.json.ramdisk_addr` |
| `--second_offset` | `0x0` | `header.json.second_addr` |
| `--tags_offset` | `0x100` | `header.json.tags_addr` |
| `--dtb_offset` | `0x1f00000` | `header.json.dtb_addr` |
| `--header_version` | `2` | `header.json.header_version` |
| `--os_version` / `--os_patch_level` | `13.0.0` / `2024-03` | `header.json` |
| `--base` | `0x0` | 因为 header 里存的是绝对地址（`addr = base + offset`） |

**Stage-0 变体**（只验证内核能起，不挂 rootfs）：把 cmdline 换成

```bash
CMDLINE='console=ttyMSM0,115200n8 earlycon ignore_loglevel loglevel=8 initcall_debug keep_bootcon swiotlb=2048 clk_ignore_unused pd_ignore_unused'
```

### 5.4 用 `tools\unpack_boot.py` 验证自己打的包（必做）

这是唯一可信的回环验证：用**独立解析器**把包解回来，与 stock 的 header 逐字段对比。

```bash
# WSL 内（该脚本是纯标准库，python3 直接可跑）
python3 /mnt/e/cas-linux/tools/unpack_boot.py \
        "$HOME/cas/build/boot-cas-5.15.img" "$HOME/cas/build/verify"
```

```powershell
# Windows 内等价用法（工程既有调用方式）
python E:\cas-linux\tools\unpack_boot.py `
       \\wsl$\Ubuntu-22.04\home\[USER]\cas\build\boot-cas-5.15.img `
       E:\cas-linux\work\out\boot-built
```

逐字段比对（`kernel_size` 会不同，那是正常的；其余必须一致）：

```bash
python3 - <<'PY'
import json, os
stock = json.load(open('/mnt/e/cas-linux/work/out/boot/header.json'))
built = json.load(open(os.path.expanduser('~/cas/build/verify/header.json')))
keys = ["magic","page_size","header_version","os_version","os_patch_level",
        "kernel_addr","ramdisk_addr","second_addr","tags_addr","dtb_addr"]
bad = 0
for k in keys:
    a, b = stock.get(k), built.get(k)
    ok = (a == b); bad += (not ok)
    print(("OK   " if ok else "DIFF "), f"{k:16}", a, "|", b)
print("\n结果:", "全部一致" if bad == 0 else f"{bad} 项不一致 —— 禁止烧写")
PY
```

再验证"解出来的东西能用"：

```bash
# arm64 Image 前 4 字节应为 0x644d5241（"ARM\x64"）
xxd -l 64 "$HOME/cas/build/verify/kernel"

# dtb magic 应为 d00dfeed，且能被 dtc 解析
xxd -l 8 "$HOME/cas/build/verify/dtb"
dtc -I dtb -O dts "$HOME/cas/build/verify/dtb" > /dev/null && echo "dtb OK"
```

> 打成 `header_version 3/4` 是最常见的打包事故：bootloader 会按 v3/GKI 解析 → 完全没有输出。

---

## 6. dtbo 打包

### 6.1 本机 dtbo 的真实结构（必须匹配）

见 0.5 节：`magic 0xd7b7ab1e`、`header_size 32`、`entry_size 32`、`count 29`、`entries_offset 32`、`page_size 4096`、`version 0`、entry 之间**不按页对齐**、全部 `id/rev/custom=0`。

### 6.2 官方 `mkdtimg` 写法

```bash
mkdtimg create "$HOME/cas/build/dtbo-cas.img" \
  --page_size=4096 \
  --id=0 --rev=0 \
  --custom0=0 --custom1=0 --custom2=0 --custom3=0 \
  "$HOME/cas/build/cas-overlay.dtbo"
```

### 6.3 无 AOSP 环境时的等价实现（本机推荐）

```bash
cat > "$HOME/tools/mkdtimg.py" <<'PY'
#!/usr/bin/env python3
# mkdtimg.py OUT [--id=N] [--rev=N] [--custom0..3=N] [--page_size=N] DTB...
import sys, struct

def main(argv):
    if len(argv) < 2:
        sys.exit("usage: mkdtimg.py OUT [--id=N|--rev=N|--customK=N|--page_size=N] DTB...")
    out, idv, rev, page = argv[0], 0, 0, 4096
    customs, dtbs = [0, 0, 0, 0], []
    for a in argv[1:]:
        if   a.startswith('--id='):        idv  = int(a.split('=', 1)[1], 0)
        elif a.startswith('--rev='):       rev  = int(a.split('=', 1)[1], 0)
        elif a.startswith('--page_size='): page = int(a.split('=', 1)[1], 0)
        elif a.startswith('--custom'):     customs[int(a[len('--custom')])] = int(a.split('=', 1)[1], 0)
        else: dtbs.append(a)
    blobs = [open(p, 'rb').read() for p in dtbs]
    if not blobs:
        sys.exit("no dtb input")
    n, hdr, esz = len(blobs), 32, 32
    off, entries = hdr + esz * n, []
    for b in blobs:
        entries.append((len(b), off, idv, rev, *customs))
        off += len(b)
    total = off
    buf = bytearray(struct.pack('<8I', 0xd7b7ab1e, total, hdr, esz, n, hdr, page, 0))
    for e in entries:
        buf += struct.pack('<8I', *e)
    for b in blobs:
        buf += b
    buf += b'\x00' * ((-len(buf)) % page)
    open(out, 'wb').write(buf)
    print(f"{out}: entries={n} total_size={total} file={len(buf)} page={page}")

main(sys.argv[1:])
PY
chmod +x "$HOME/tools/mkdtimg.py"
```

用法（与官方参数一致）：

```bash
python3 "$HOME/tools/mkdtimg.py" "$HOME/cas/build/dtbo-cas.img" \
  --page_size=4096 --id=0 --rev=0 --custom0=0 --custom1=0 --custom2=0 --custom3=0 \
  "$HOME/cas/build/cas-overlay.dtbo"
```

自检（header 必须与 stock 同构）：

```bash
python3 - <<'PY'
import struct, os
p = os.path.expanduser('~/cas/build/dtbo-cas.img')
magic, total, hsz, esz, cnt, eoff, page, ver = struct.unpack('<8I', open(p,'rb').read(32))
print(f"magic={magic:#x} total={total} header_size={hsz} entry_size={esz} count={cnt} entries_off={eoff} page={page} version={ver}")
assert magic == 0xd7b7ab1e and hsz == 32 and esz == 32 and eoff == 32, "header 不对"
assert page == 4096 and ver == 0, "page/version 不对"
print("header OK")
PY
```

### 6.4 两种策略

| 策略 | 做法 | 优点 | 风险 |
|---|---|---|---|
| **A. 保留原 dtbo 全量** | 不 flash `dtbo`，维持 stock 29 entry；我们的设备树**直接编成完整 dtb** 放进 `boot.img`（不用 overlay） | 完全不动分区，回滚成本 0 | 内核 dtb 与 vendor dtbo 可能双重定义同一属性，调试期难判断谁生效 |
| **B. 单 entry（bring-up 推荐）** | flash 自建 `dtbo-cas.img`，只放 1 个 overlay，`id/rev/custom=0`，overlay 内含 `qcom,board-id = <0x29 0x00>`，以 `/plugin/` 形式 | 干净、属性来源唯一、可控 | overlay 写错 → 无输出（先用 `fastboot boot` 验证，见 7.3） |

策略 B 的最小 overlay 骨架（`cas-overlay.dts`）：

```dts
/dts-v1/;
/plugin/;

/ {
    model = "Xiaomi cas (mainline 5.15)";
    compatible = "qcom,kona-mtp", "qcom,kona", "qcom,sm8250";
    qcom,board-id = <0x29 0x00>;

    fragment@0 {
        target-path = "/soc/qcom,qup_uart@988000";
        __overlay__ {
            compatible = "qcom,geni-debug-uart";
            status = "okay";
        };
    };
};
```

编译 + 打包（`-@` 会生成 `__symbols__`/`__fixups__`，overlay 必需）：

```bash
cd "$HOME/cas/build"
dtc -I dts -O dtb -@ -o cas-overlay.dtbo /mnt/e/cas-linux/dts/cas-overlay.dts
python3 "$HOME/tools/mkdtimg.py" dtbo-cas.img --page_size=4096 --id=0 --rev=0 \
        --custom0=0 --custom1=0 --custom2=0 --custom3=0 cas-overlay.dtbo
```

用工程自带解析器交叉验证（`dtbo_split.py` 读 `dt_table` 并按 entry 拆）：

```bash
python3 /mnt/e/cas-linux/tools/dtbo_split.py "$HOME/cas/build/dtbo-cas.img" "$HOME/cas/build/dtbo-verify"
# 期望 dtbo_index.json: dt_entry_count = 1，entry_00 size = overlay 大小
```

---

## 7. 烧写与回滚

### 7.0 platform-tools（本机缺）

```powershell
# 有 winget：
winget install --id Google.PlatformTools -e
# 或手工：下 https://developer.android.com/tools/releases/platform-tools 的 windows 包，解到 E:\tools\platform-tools
$env:PATH = 'E:\tools\platform-tools;' + $env:PATH
fastboot --version
```

### 7.1 前置检查（每次写机都跑）

```powershell
fastboot devices                       # 期望: 序列号 + fastboot
fastboot getvar product                # 期望: cas
fastboot getvar current-slot           # a 或 b —— 后面所有 flash 都依赖
fastboot getvar anti                   # 期望: 1（与 anti_version.txt 一致）
fastboot oem device-info               # 关键: device unlocked: true
fastboot getvar all 2>&1 | Tee-Object -FilePath E:\cas-linux\work\out\getvar-all.txt
```

三处硬性前置，缺一不刷：

1. `device unlocked: true`（BL 未解锁时 flash 会被拒）。
2. `current-slot` 已记录（写错槽等于白刷一轮）。
3. `boot-cas-5.15.img` 已通过 5.4 的逐字段比对（`page_size` / 四个 addr / `header_version` 全对）。

进入 fastboot / EDL 的三种方式：

```powershell
# ① 关机后：按住 音量下 + 电源 约 10s
# ② 系统内（adb 已授权）
adb reboot bootloader
# ③ 直接进 EDL 9008（救砖 / 全盘 dump）
adb reboot edl
```

### 7.2 备份：本工程的实际策略（不要盲目 dd）

关键事实：`boot` / `dtbo` / `vbmeta*` / `super` 的 **stock 原件就在 `F:\cas_images_OS1.0.4.0.TJJCNXM_13.0\images\`**（只读、可信），并且 `E:\cas-linux\work\stock\` 已有工作副本与其 sha256 记录（`docs\01-stock-inventory.md`：`boot.img` = `A0353A4BE8B1E0F978381552907FBA26AC3B4ED5A15FE2C90F2432335CD4C1EB`）。所以这三个分区的"备份"就是官方包本身，不必再 dump。

真正要判断的是 `persist` / `modemst1` / `modemst2` / `fsg` / `fsc`：

- 它们含 IMEI、射频校准、sensor/WiFi/BT MAC、电池曲线；
- 官方包里的 `images\persist.img` 是**出厂内容，不含本机校准** → **不能**用来恢复本机；
- 工程 `README.md` 红线：**不读、不写、不备份进仓库**。

因此是"三选一"：

| 场景 | 动作 |
|---|---|
| 只改 `boot` / `dtbo` / `vbmeta`（本项目 bring-up 的全部工作） | **完全不碰** persist/modemst，直接跳过 |
| 要动 `super` / `userdata`（装 postmarketOS rootfs） | 以 `F:\...\images\super.img` 为回滚源即可 |
| 要做整机镜像级备份 | 走 9008 + firehose 全盘 raw dump，落到**离线介质**（移动硬盘），**不放 `E:\cas-linux\`**、不进 git |

`fastboot fetch` 的可行性（结论：本机大概率不支持）：

```powershell
# platform-tools 34+ 才有 fetch；Qualcomm aboot 通常回 unknown command
fastboot fetch boot E:\cas-linux\work\out\dump-boot.img
```

报 `unknown command` 就走 TWRP + `dd`（前提：有可 `fastboot boot` 的 TWRP）：

```powershell
fastboot boot E:\cas-linux\work\twrp-cas.img
adb shell "ls -l /dev/block/by-name/" | Tee-Object -FilePath E:\cas-linux\work\out\by-name.txt

adb shell "dd if=/dev/block/by-name/boot   of=/tmp/boot.img   bs=4096"
adb shell "dd if=/dev/block/by-name/dtbo   of=/tmp/dtbo.img   bs=4096"
adb shell "dd if=/dev/block/by-name/vbmeta of=/tmp/vbmeta.img bs=4096"
adb pull /tmp/boot.img   E:\cas-linux\work\out\dump-boot.img
adb pull /tmp/dtbo.img   E:\cas-linux\work\out\dump-dtbo.img
adb pull /tmp/vbmeta.img E:\cas-linux\work\out\dump-vbmeta.img
```

### 7.3 先 `fastboot boot`，别急着 flash

```powershell
fastboot boot E:\cas-linux\work\out\boot-cas-5.15.img
```

判据：console 打出 `Booting Linux on physical CPU 0x0000000000 [0x00000000]`。**连续 10 次成功再考虑写盘**（移植计划的 Stage-0 纪律），因为 `fastboot boot` 不写分区，断电即回原状。

### 7.4 正式烧写

```powershell
cd E:\cas-linux\work\out
$SLOT = (fastboot getvar current-slot 2>&1 | Select-String 'current-slot:').ToString().Split(':')[1].Trim()

fastboot flash boot_$SLOT boot-cas-5.15.img      # 1) 内核
fastboot flash dtbo      dtbo-cas.img            # 2) 策略 B 才需要
fastboot --disable-verity --disable-verification flash vbmeta E:\cas-linux\work\stock\vbmeta.img   # 3) 关 AVB
fastboot reboot
```

说明：

- `vbmeta` 直接用 stock 的即可 —— `--disable-verity --disable-verification` 会把 vbmeta header 的 flags 置 2（禁用校验），无需自己签。
- 若 fastboot 版本不支持这两个开关，用 `avbtool` 生成空 vbmeta：

```bash
# WSL 内（avbtool 来自 AOSP external/avb）
python3 avbtool make_vbmeta_image --flags 2 --output ~/cas/build/vbmeta-disabled.img
```

```powershell
fastboot flash vbmeta \\wsl$\Ubuntu-22.04\home\[USER]\cas\build\vbmeta-disabled.img
```

- **不要随手 flash `super`**（8.5 GiB，会覆盖 Android 侧全部 system/vendor/odm/product）；装 postmarketOS 时只格式化 `userdata`。

### 7.5 回滚（必须背下来）

```powershell
cd E:\cas-linux\work\stock
$SLOT = (fastboot getvar current-slot 2>&1 | Select-String 'current-slot:').ToString().Split(':')[1].Trim()
fastboot flash boot_$SLOT boot.img
fastboot flash dtbo      dtbo.img
fastboot flash vbmeta    vbmeta.img
fastboot reboot
```

一键回官方（`flash_all*` 会清数据，最后手段）：

```powershell
cd 'F:\cas_images_OS1.0.4.0.TJJCNXM_13.0'
.\flash_all_except_storage.bat     # 保留 userdata
# .\flash_all.bat                  # 全清（含 userdata）
```

### 7.6 变砖 → 9008 / EDL 救砖

前提：`anti_version = 1`，只能刷 anti 版本 **≥ 1** 的包（即当前官方包及更新版本）。

进 9008：`adb reboot edl`；无 adb 时 **关机后按住 音量上 + 音量下 + 电源 约 10s**，插 USB，设备管理器出现 `Qualcomm HS-USB QDLoader 9008`。

QFIL（Windows）：

1. `Configuration` → `FireHose Configuration` → `Device Type: UFS`；
2. `Select Build Type: Flat Build`；
3. `Programmer Path`：`F:\cas_images_OS1.0.4.0.TJJCNXM_13.0\images\prog_ufs_firehose_sm8250_ddr_4.elf`（不行换 `_5.elf`）；
4. `Load XML`：`rawprogram0.xml … rawprogram5.xml`，再 `patch0.xml … patch5.xml`；
5. `Download`。UFS 有 6 个 LUN → 必须 0–5 共 6 组，缺一组会漏分区。

`qdl`（Linux / WSL 替代）：

```bash
qdl --storage ufs \
    /mnt/f/cas_images_OS1.0.4.0.TJJCNXM_13.0/images/prog_ufs_firehose_sm8250_ddr_4.elf \
    /mnt/f/cas_images_OS1.0.4.0.TJJCNXM_13.0/images/rawprogram0.xml \
    /mnt/f/cas_images_OS1.0.4.0.TJJCNXM_13.0/images/patch0.xml
# lun1..lun5 同理追加
```

**动 `persist` / `modemst1` / `modemst2` / `fsg` / `fsc` 的唯一正当理由**：你已经有一份**本机**的 9008 原始 dump（离线介质、有 sha256）。没有这份 dump 时，救砖只恢复 `boot` / `dtbo` / `vbmeta` / `super` 相关分区，这五个分区一律不动 —— 写坏即 IMEI 与射频校准永久丢失，官方包的 `persist.img` 救不回本机。

---

## 8. 调试通道

### 8.1 串口（可靠但需确认硬件）

软件侧已确定：**console = `ttyMSM0` = `qcom,qup_uart@988000`**（0.6 节的两条 dts 证据）。

自建 cas dts 里必须这样写（stock 的 `qcom,msm-geni-console` 主线驱动不认）：

```dts
&[UART_LABEL] {                     /* 例: qupv3_se2_2uart，按你 dts 里 0x988000 节点的 label */
    compatible = "qcom,geni-debug-uart";
    status = "okay";
};

/ {
    aliases { serial0 = &[UART_LABEL]; };
    chosen  { stdout-path = "serial0:115200n8"; };
};
```

硬件侧：**cas 的 UART 引出点未确认**。该节点在 stock 树里挂了 `pinctrl-0`（tlmm 引脚），具体是哪两个 GPIO / 有没有测试点，**需查 PCB 点位图或拆机确认**。不确定时优先走 USB 路线（8.3 / 8.4），不要为了串口先拆机。

### 8.2 `earlycon` 与启动参数（hang 定位）

```bash
console=ttyMSM0,115200n8 earlycon ignore_loglevel loglevel=8 initcall_debug keep_bootcon \
swiotlb=2048 clk_ignore_unused pd_ignore_unused panic=10
```

| 参数 | 作用 |
|---|---|
| `earlycon` | 按 `stdout-path` 推早期 console（需 `CONFIG_SERIAL_EARLYCON` + 该驱动注册 earlycon） |
| `ignore_loglevel` + `loglevel=8` | 把 debug 级日志也打出来 |
| `initcall_debug` | 每个 initcall 前后打点 → 卡在哪个驱动一眼可见 |
| `keep_bootcon` | 注册真 console 后不注销 boot console，避免"日志突然断" |
| `panic=10` | panic 10 s 后自动重启（配合 ramoops 取日志） |
| `clk_ignore_unused` / `pd_ignore_unused` | bring-up 期常见"clock/pd 未被引用就被关"导致 hang |
| `swiotlb=2048` | 沿用 stock（SM8250 + 大内存 DMA） |

`earlycon` 不出字时的降级顺序：

```bash
# ① 显式给地址（SE 物理基址 0x988000）
earlycon=qcom_geni,0x988000 console=ttyMSM0,115200n8
# ② 怀疑 earlycon 驱动未注册：只留 console + keep_bootcon，看 probe 之后的日志
console=ttyMSM0,115200n8 keep_bootcon ignore_loglevel loglevel=8
# ③ 排除波特率问题（个别板子分频不同）
console=ttyMSM0,9600n8 keep_bootcon
```

### 8.3 `pstore` / `ramoops`（无串口时的救命通道）

`cas-merged.dts` 里**没有** ramoops 节点，必须自建。先在 stock 树里找一块不与 vendor 保留区冲突的空洞：

```bash
grep -n "reserved-memory" -A 400 /mnt/e/cas-linux/dts/cas-merged.dts | grep -E "reg = <|label|no-map" | head -60
```

挑一块 ≥ 4 MiB 的空洞（示例占位 `[RAMOOPS_BASE]`，**必须用上一步的真实值替换**）——注意 `reserved-memory` 在 vendor 树里可能已在别处定义，用 `&reserved_memory { ... }` 追加：

```dts
&reserved_memory {
    ramoops@[RAMOOPS_BASE] {
        compatible   = "ramoops";
        reg          = <0x0 [RAMOOPS_BASE] 0x0 0x400000>;  /* 4 MiB */
        record-size  = <0x40000>;                          /* 256 KiB */
        console-size = <0x200000>;                         /* 2 MiB   */
        pmsg-size    = <0x100000>;                         /* 1 MiB   */
        ftrace-size  = <0x40000>;                          /* 256 KiB */
        no-map;
    };
};
```

内核选项（4.2 已含）：`CONFIG_PSTORE=y`、`PSTORE_RAM=y`、`PSTORE_CONSOLE=y`、`PSTORE_PMSG=y`。

取日志：

```bash
# A. 系统能起
mount -t pstore pstore /sys/fs/pstore 2>/dev/null || true
ls -l /sys/fs/pstore/
tail -200 /sys/fs/pstore/console-ramoops-0

# B. 起不到 init：cmdline 加 init=/bin/sh（或让 initramfs 无条件起 shell），再执行上面那条 tail
```

### 8.4 USB gadget + ssh（主线阶段比 adb 省事）

cmdline 不需要改；内核侧开 `USB_CONFIGFS` 系列（4.2 已含）。目标设备（Linux）侧：

```bash
modprobe libcomposite
cd /sys/kernel/config/usb_gadget
mkdir -p g1 && cd g1
echo 0x1d6b > idVendor; echo 0x0104 > idProduct
mkdir -p strings/0x409           && echo "cas" > strings/0x409/serialnumber
mkdir -p configs/c.1/strings/0x409 && echo "rndis+acm" > configs/c.1/strings/0x409/configuration
mkdir -p functions/rndis.usb0 functions/acm.usb0
ln -s functions/rndis.usb0 configs/c.1/
ln -s functions/acm.usb0  configs/c.1/
ls /sys/class/udc > UDC          # 绑到 a600000.dwc3

ip addr add 172.16.42.1/24 dev usb0
ip link set usb0 up
```

主机（Windows）侧：设备管理器出现 `Remote NDIS Compatible Device`，网卡配 `172.16.42.2/24`，然后 `ssh root@172.16.42.1`。

### 8.5 hang 的分层定位

| 现象 | 先查 |
|---|---|
| 完全没有输出（连 earlycon 都没有） | `boot.img` 的 `header_version` 与四个 addr（5.4 比对）；`--dtb` 是否为空；ABL 是否真加载了新 boot（换 `fastboot boot`） |
| 打出 `Booting Linux...` 后停住 | `initcall_debug`：看最后一个 initcall；常见是 `clk` / `regulator` / `pinctrl` |
| 卡 `Waiting for root device` | `root=PARTLABEL=userdata` 拼写；`SCSI_UFS_QCOM` 是否编入；UFS PHY 供电（`REGULATOR_QCOM_RPMH`） |
| 起来后立刻重启 | `panic=10` + ramoops 取 `console-ramoops-0`；先加 `pd_ignore_unused` 兜住 |
| 系统在跑但屏幕不亮 | 走 `docs\02-display-bringup.md`（DPU/DSI/PHY 先于面板；lab/ibb 供电） |

---

## 9. 命令速查表

| # | 阶段 | 命令（可直接复制） |
|---|---|---|
| 1 | 探针 | `pwsh -NoProfile -File E:\cas-linux\scripts\build-env-probe.ps1` |
| 2 | 修 PATH | `$env:PATH = 'C:\msys64\usr\bin;' + $env:PATH; make --version` |
| 3 | 装 WSL | `wsl --install -d Ubuntu-22.04` |
| 4 | 装依赖 | `sudo apt install -y build-essential git bc bison flex libssl-dev libelf-dev libncurses-dev dwarves cpio kmod rsync ccache device-tree-compiler python3 python3-pip zip unzip gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu clang-14 lld-14 llvm-14 adb fastboot` |
| 5 | 打包工具 | `python3 -m pip install --user mkbootimg` |
| 6 | 同步工程 | `mkdir -p ~/cas && rsync -a --exclude 'work/out' /mnt/e/cas-linux/ ~/cas/cas-linux/` |
| 7 | 看 tag | `git ls-remote --tags https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git 'refs/tags/v5.15.*' \| sed 's#.*refs/tags/##' \| grep -v '\^{}' \| sort -V \| tail -5` |
| 8 | 克隆 | `git clone --depth 1 -b v5.15.148 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git ~/cas/linux-cas` |
| 9 | defconfig | `cd ~/cas/linux-cas && make ARCH=arm64 LLVM=-14 O=~/cas/build defconfig` |
| 10 | 改配置 | `scripts/config --file ~/cas/build/.config --enable SM_GCC_8250 --enable SERIAL_QCOM_GENI_CONSOLE --enable DRM_MSM_DSI_7NM_PHY` |
| 11 | 收敛配置 | `make ARCH=arm64 LLVM=-14 O=~/cas/build olddefconfig` |
| 12 | 自检丢项 | `for s in ARCH_QCOM SCSI_UFS_QCOM DRM_MSM_DSI_7NM_PHY ATH11K_PCI; do grep -q "^CONFIG_$s=y" ~/cas/build/.config \|\| echo "DROPPED: $s"; done` |
| 13 | 编译 | `make ARCH=arm64 LLVM=-14 O=~/cas/build -j"$(nproc)" Image dtbs` |
| 14 | 做 initramfs | `cd ~/cas/initramfs && find . -print0 \| cpio --null -ov --format=newc \| gzip -9 > ~/cas/build/ramdisk-cas.cpio.gz` |
| 15 | 打 boot.img | `mkbootimg --kernel ~/cas/build/arch/arm64/boot/Image --ramdisk ~/cas/build/ramdisk-cas.cpio.gz --dtb ~/cas/build/arch/arm64/boot/dts/qcom/cas-5.15.dtb --base 0x0 --kernel_offset 0x8000 --ramdisk_offset 0x1000000 --second_offset 0x0 --tags_offset 0x100 --dtb_offset 0x1f00000 --pagesize 4096 --header_version 2 --os_version 13.0.0 --os_patch_level 2024-03 --cmdline "console=ttyMSM0,115200n8 earlycon root=PARTLABEL=userdata rootwait rw swiotlb=2048 clk_ignore_unused pd_ignore_unused init=/sbin/init" --output ~/cas/build/boot-cas-5.15.img` |
| 16 | 验证 boot | `python3 /mnt/e/cas-linux/tools/unpack_boot.py ~/cas/build/boot-cas-5.15.img ~/cas/build/verify` |
| 17 | 打 dtbo | `python3 ~/tools/mkdtimg.py ~/cas/build/dtbo-cas.img --page_size=4096 --id=0 --rev=0 --custom0=0 --custom1=0 --custom2=0 --custom3=0 ~/cas/build/cas-overlay.dtbo` |
| 18 | 验证 dtbo | `python3 /mnt/e/cas-linux/tools/dtbo_split.py ~/cas/build/dtbo-cas.img ~/cas/build/dtbo-verify` |
| 19 | 设备检查 | `fastboot devices; fastboot getvar current-slot; fastboot getvar anti; fastboot oem device-info` |
| 20 | 存 getvar | `fastboot getvar all 2>&1 \| Tee-Object E:\cas-linux\work\out\getvar-all.txt` |
| 21 | 进 fastboot | `adb reboot bootloader` |
| 22 | 进 EDL | `adb reboot edl` |
| 23 | 试启动 | `fastboot boot E:\cas-linux\work\out\boot-cas-5.15.img` |
| 24 | 刷 boot | `fastboot flash boot boot-cas-5.15.img` |
| 25 | 刷 dtbo | `fastboot flash dtbo dtbo-cas.img` |
| 26 | 关 AVB | `fastboot --disable-verity --disable-verification flash vbmeta E:\cas-linux\work\stock\vbmeta.img` |
| 27 | 回滚 boot | `fastboot flash boot E:\cas-linux\work\stock\boot.img` |
| 28 | 回滚 dtbo | `fastboot flash dtbo E:\cas-linux\work\stock\dtbo.img` |
| 29 | 回滚 vbmeta | `fastboot flash vbmeta E:\cas-linux\work\stock\vbmeta.img` |
| 30 | 全量回官方 | `cd 'F:\cas_images_OS1.0.4.0.TJJCNXM_13.0'; .\flash_all_except_storage.bat` |
| 31 | 救砖进 9008 | 关机 → 按住 音量上+音量下+电源 10s → 插 USB → 确认 `QDLoader 9008` |
| 32 | QFIL 救砖 | `Flat Build` → Programmer `images\prog_ufs_firehose_sm8250_ddr_4.elf` → Load XML `rawprogram0-5.xml` + `patch0-5.xml` → Download |
| 33 | qdl 救砖 | `qdl --storage ufs .../prog_ufs_firehose_sm8250_ddr_4.elf .../rawprogram0.xml .../patch0.xml` |
| 34 | 取 panic | `tail -200 /sys/fs/pstore/console-ramoops-0` |
| 35 | 串口自检 | `stty -F /dev/ttyMSM0 115200 && cat /dev/ttyMSM0` |

---

## 附：与其它文档的接口

| 本手册产出 | 交给谁 |
|---|---|
| `cas-5.15.dtb` / `cas-overlay.dtbo` | `docs\02-display-bringup.md`（DPU/DSI/panel 的 dts 基线） |
| `boot-cas-5.15.img` | 移植计划 M1 判据（`fastboot boot` 出 `Booting Linux`） |
| defconfig 片段 + `DROPPED` 自检结果 | 移植计划的 `configs\fragments\*.config` 与 M0「可复现构建」判据 |
| 分区事实（boot 128 MiB / dtbo 32 MiB / super 8.5 GiB / userdata 12 GiB） | `docs\partition-map.md` |
