# A90 构建 + 零取证复盘：一行 shebang 让整机连 init 都没起来（2026-12-01 23:20）

## 0. 一句话

A90 把 /data 从 zram 搬到 /dev/sda34 真实闪存（方向正确），但 `init` 首行写成了 `#!/bin/sh`，
initramfs 里根本没有 `/bin/sh` → `kernel_execve` 失败 → 回退链全空 → `panic("No working init found")`
→ cmdline 有 `reboot=panic_warm` → 无限 panic-reboot 循环。**脚本一行都没跑**，所以零取证。

## 1. A90 相对 A89 的实质改动

| # | 改动 | 依据 |
|---|---|---|
| ① | /data 落 `/dev/sda34`（16 GiB ext4，has_journal + metadata_csum，29 段 seed90 预烘焙） | A89 实测 zram 37 s 吃 1 GB |
| ② | 删掉 zram / loop 两条 /data 分支（只留 tmpfs 兜底） | 同上 |
| ③ | TCP shell 由静态二进制 `casshd` 提供（5555+5557，主循环永不退出） | A89 实测 5555 只活到 uptime≈100 s |
| ④ | 新增 97061（sda34 头部+卷标+段数）、97062（/data 挂载源） | 一眼判读 |

## 2. 产物

| 文件 | 大小 | 校验 |
|---|---|---|
| `boot-A90-android-sda34.img` | 134,217,728 B | md5 da03852e8402883468ce13fb1c365b74 |
| `initramfs.debian-a90.cpio.gz` | 53,880,481 B | md5 76f6ea6de0d266c58d247ebc71a5359f / 34 条目 |
| `a90-init.sh` | 50,738 B / 826 行 | md5 69d673f665abb6ac5fe9bbe4a7fad658 |
| `a90-ats.sh` | 142,392 B | — |
| kernel | `Image.a86` 35,105,280 B | md5 5886785779f87f40e2c49e00bd62a1e7 |
| dtb | `cas-pin-seg-a86.dtb` 424,961 B | md5 9e6e87f25c572cbadac47733a0385d4d |

cmdline 494 字符（A89 逐字节复用）。

## 3. 现场：全通道失联

- `fastboot devices` 空；`adb` 只有主人的 PLC110 与 emulator。
- 5555/5557 90 s + 120 s 轮询全 `10051`（WSAENETUNREACH），从未 10035 或 0。
- `Get-NetAdapter` **无 UsbNcm 项**（A89 时 Up 426 Mbps）。
- PnP 只剩 `USB\VID_1D6B&PID_011E` 两条（历史残留），**A86–A89 一直在的 `PID_0111\CAS0001` + MI_02(NCM) 复合设备彻底消失**。
- 串口只剩 COM6（CH340）与 COM5（内核 console，驱动独占 EPERM）。

## 4. 根因链（内核源码实读）

1. `init/main.c:1642`：`if (init_eaccess(ramdisk_execute_command) != 0) { ramdisk_execute_command = NULL; prepare_namespace(); }`
   —— `fs/init.c:113 init_eaccess()` 只看 `/init` 是否 X_OK，**不解析 shebang** → 认为 init 可用。
2. `init/main.c:1545-1551` → `run_init_process()` → `:1438-1450` 直接 `kernel_execve("/init", …)`。
3. `fs/binfmt_script.c:132`：`file = open_exec(i_name)`，i_name = `/bin/sh`。
   **initramfs 的 bin/ 下只有 `bin/casdm` 与 `bin/busybox`**（cpio 条目实测）→ `open_exec` 返回 -ENOENT。
4. 回退链全部落空：cmdline 无 `init=`；`CONFIG_DEFAULT_INIT=""`（.config:36）；
   `/sbin/init`、`/etc/init`、`/bin/init`、`/bin/sh` 在 initramfs 里全不存在。
5. `init/main.c:1582` → `panic("No working init found.  Try passing init= option to kernel.")`
   → `kernel/panic.c:408-410 emergency_restart()` → 立刻重启，循环。

## 5. 逐版本 shebang 实测（cpio 内原文）

| 版本 | init 首行 | 结果 |
|---|---|---|
| A86 | `#!/bin/busybox sh` | 正常 |
| A87 | `#!/bin/busybox sh` | 正常 |
| A88 | `#!/bin/busybox sh` | 正常 |
| A89 | `#!/bin/busybox sh` | 正常 |
| **A90** | **`#!/bin/sh`** | **panic，零写入** |

同一版本里 `android-try.sh` 一直用 `#!/bin/sh`，**无害** —— 它是被 init 用 `.` source 的，
不经 execve，所以 shebang 根本不生效。只有 init 本体用它才致命。

## 6. 附带定案：011E 不是我们的 gadget

- `USB\VID_1D6B&PID_011E\0123456789ABCDEF` 的 BusReportedDeviceDesc = **CP3 USB Device**，
  LastArrivalDate 2026-11-30 12:07:34，与 CH340 同一秒；serial `0123456789ABCDEF` 与 SSK 硬盘盒相同。
- 我们真正的 gadget 指纹是实例名 **`CAS0001`** + 端口路径 `A&18C8CC73&0&0000` / `&0&0002`。
- 所以过去把 011E 当「gadget 活着」的证据是错的；A90 期间 0111 一次都没枚举 = gadget 一次都没建。

## 7. 排除项（全部无嫌疑）

- 镜像本体完好：`gzip -t` OK；`cpio -idm` 解出 34 条；解出 init sha256 = 39279a9fbed56733… 与磁盘版一致。
- `dash -n` / `busybox sh -n` 对两份脚本全通过；UTF-8、无 CR。
- 内核 gadget 配置齐备：`CONFIG_USB_GADGET=y` / `USB_CONFIGFS=y` / `USB_CONFIGFS_ACM=y` / `USB_CONFIGFS_NCM=y`。
- 因此不是「NCM 枚举问题」、不是「idProduct 被污染」、不是「sda34 写入卡住」。

## 8. 修复

把 `a90-init.sh:1` 的 `#!/bin/sh` 改回 `#!/bin/busybox sh`（+1 字节），重打包 → A91。
