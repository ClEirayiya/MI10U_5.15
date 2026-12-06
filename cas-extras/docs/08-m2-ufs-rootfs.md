# 08 · M2：UFS 存储 + 根文件系统

> 项目：cas（小米 10 至尊纪念版 / SM8250 kona）移植 Linux 5.15
> 前置：`docs/07-first-boot.md` 的 M1 镜像已在手（串口能出 shell）
> 本文所有数字都是本机实测值，可复核。

---

## 1. M2 的目标与出口条件

| # | 出口条件 | 判据 |
|---|---|---|
| 1 | UFS 控制器与 PHY 探测成功 | `dmesg` 出现 `ufshcd` 版本串 + `ufs_qcom_probe` 成功，无 `phy init failed` |
| 2 | 能枚举到存储设备节点 | `/dev/sda` 存在，`/proc/partitions` 有 6 个 LUN 对应的分区 |
| 3 | 能读到分区表 | `blkid` 或 `cat /proc/partitions` 看到 userdata / super 等大小与 `docs/partition-map.md` 吻合 |
| 4 | 能只读挂载 userdata | `mount -o ro /dev/sdX /mnt/root` 成功，能 `ls` |
| 5 | 能切根到 ext4 根分区 | `root=PARTLABEL=userdata` 启动，`cat /proc/cmdline` 与 `findmnt /` 正确 |

**M2 不要求**：写盘、跑 systemd 全量服务、显示、触摸、充电。这些是 M3–M5。

---

## 2. 关键发现：cas 与主线 sm8250-mtp 用的是同一套电源轨

反解 `dts/cas-merged.dts`（官方 dtbo entry_26 = cas overlay）里 UFS 节点的 supply phandle，逐个落到 PMIC rail：

| 消费者 | 属性 | phandle | 官方 rail 节点 | 官方 dts 行 | 主线对应 | 电压窗口（主线 mtp） |
|---|---|---|---|---|---|---|
| `ufshc@1d84000` | `vcc-supply` | `0x38f` | `rpmh-regulator-ldoa17` | 7268 | `vreg_l17a_3p0` | 2 856 000 – 3 008 000 µV |
| `ufshc@1d84000` | `vccq-supply` | `0x38a` | `rpmh-regulator-ldoa6` | 7066 | `vreg_l6a_1p2` | 1 200 000 µV |
| `ufshc@1d84000` | `vccq2-supply` | `0x0ab` | `rpmh-regulator-smpa4` | 6933 | `vreg_s4a_1p8` | 1 800 000 µV |
| `ufshc@1d84000` | `vccq-parent-supply` | `0x0ad` | `rpmh-regulator-smpc8` | 7384 | —（lp 模式父轨，暂不建模） |
| `ufsphy_mem@1d87000` | `vdda-phy-supply` | `0x07e` | `rpmh-regulator-ldoa5` | 7025 | `vreg_l5a_0p875` | 880 000 µV |
| `ufsphy_mem@1d87000` | `vdda-pll-supply` | `0x07f` | `rpmh-regulator-ldoa9` | 7102 | `vreg_l9a_1p2` | 1 200 000 µV |

**结论**：五条轨与主线 `arch/arm64/boot/dts/qcom/sm8250-mtp.dts`（第 213 / 220 / 234 / 283 行 + `vreg_s4a_1p8` 的 134 行）完全同构，电压窗口可直接照抄 —— 这大幅降低 M2 的不确定性：UFS 大概率"改个 dts 就活"。

### 2.1 为什么先建成 `regulator-fixed`

`cas-5.15.dts` 里这 6 条轨**不建 rpmh-regulators 实例，而是建 `regulator-fixed` + `regulator-always-on`**：

- ABL / RPMH 在 bootloader 阶段已经把电压设好并保持；
- 内核只"认领"不"改写" —— 避免 M2 阶段写错 RPMH 请求导致掉电（写错 RPMH 会直接黑屏重启，且没有日志）；
- `regulator-fixed` 让 UFS 驱动的 `regulator_enable()` 变成 no-op，`regulator_get_voltage()` 返回正确值，驱动校验全部通过。

等 M3/M4 真需要动态调压（面板亮度、充电升压）时，再把对应轨替换成 `&apps_rsc { regulators-0 {...} }` 的真实实例 —— 那时已经有串口和 shell，出错能看到日志。

### 2.2 已落地的 dts 片段

```dts
&ufs_mem_hc {
	status = "okay";
	vcc-supply = <&vreg_l17a_3p0>;      vcc-max-microamp = <750000>;
	vccq-supply = <&vreg_l6a_1p2>;      vccq-max-microamp = <700000>;
	vccq2-supply = <&vreg_s4a_1p8>;     vccq2-max-microamp = <750000>;
};

&ufs_mem_phy {
	status = "okay";
	vdda-phy-supply = <&vreg_l5a_0p875>;  vdda-max-microamp = <90200>;
	vdda-pll-supply = <&vreg_l9a_1p2>;    vdda-pll-max-microamp = <19000>;
};
```

已用 `dtc` 从**打包好的镜像里**反编译回读确认：`vreg_l17a_3p0 / vreg_l6a_1p2 / vreg_s4a_1p8 / vreg_l5a_0p875 / vreg_l9a_1p2` 五个 regulator 节点都在镜像内，且 `ufshc` 的 `vcc-supply` 指向对了。

---

## 3. 当前产物（2026-11-18 实测）

| 文件 | 大小 | sha256 | 说明 |
|---|---|---|---|
| `work/out/kernel-build/boot-cas-5.15-clean.img` | 32 829 440 B | `28a7fb2d7d8453f2da2608de8c205389fbf7ffc4dbd93ea89ed24a8595e60326` | **首选上机镜像**（无 AVB 块、不补零、含 M2 自动取证脚本） |
| `work/out/kernel-build/boot-cas-5.15.img` | 134 217 728 B | `4245dc81413507258a02a3e8c355b7bd96eaf0c4227dd4681fc39d2d5f38ced5` | 同上内容 + stock AVB 块 + 补零到 128 MiB |
| `work/out/kernel-build/cas-5.15.dtb` | 82 466 B | `4a7a1468e0b8b50ee67155b538e172a06456d41cd9a9a2523bae43df9167442f` | 含 6 条固定轨 + UFS 供电绑定 |
| `work/out/kernel-build/Image` | 31 650 304 B | `e5daf034b4bd733c551bdcd5a0477341b29864e169f57c0e1376d9d69a7a5640` | 内核本体（本次未改内核代码） |
| `work/out/initramfs.cpio.gz` | 1 083 279 B | `750cd3afcd2679004ad457974aa919e50de7d4fb3a51b3686abfd99d99e53056` | busybox + M2 自动取证 |
| `work/out/rootfs-debian-bookworm-arm64.tar.gz` | 193 172 130 B | `03c480803c553e1250393a6baa50aacdc4a328296bcd469486adb3b712fb0d12` | Debian 12 (bookworm) arm64 根文件系统 |
| `work/out/userdata-ext4.img` | 4 294 967 296 B | `2c58b14900c6d8a9a4546e7e615cae521ac5c2ae2671be0d2347cdda6cee02e0` | 4 GiB ext4，标签 `userdata`，已灌入上面的 rootfs |

回环校验：把 `boot-cas-5.15-clean.img` 解开，`kernel` 与 `dtb` 的 sha256 与源文件逐一相等。

---

## 4. 根文件系统（已在 WSL2 里做好）

### 4.1 构建方式

```bash
# WSL2 Ubuntu-22.04，root 身份
bash /mnt/e/cas-linux/scripts/build-rootfs.sh all
#   后面可单跑：bootstrap / config / tarball / image
#   可覆盖：ROOT= / MIRROR= / SUITE= / OUT= / SIZE=
```

脚本做四件事：

1. `debootstrap --arch=arm64 --variant=minbase --include=…` 拉 Debian 12 arm64，靠 `qemu-user-static` + `binfmt_misc`（`qemu-aarch64` 已注册）在 x86 上装完 arm64 系统；
2. 板级配置：`hostname=cas`、`/etc/fstab` 用 **PARTLABEL** 挂载、串口 getty、用户与密码、关掉移植期无用服务；
3. 打成 `rootfs-debian-bookworm-arm64.tar.gz`（193 MB）；
4. 生成 4 GiB ext4 镜像并灌入（`mkfs.ext4 -L userdata`）。

实测：rootfs 481 MB / 195 个包；`chroot` 里 `uname -m` = `aarch64`（qemu 验证通过）。

### 4.2 关键配置

```ini
# /etc/fstab —— 用 PARTLABEL 而不是 /dev/sdaX：
# UFS 有 6 个 LUN，设备节点顺序由 LUN 号决定，但标签是稳定的
PARTLABEL=userdata     /              ext4    defaults,noatime,errors=remount-ro  0 1
PARTLABEL=metadata     /metadata      ext4    defaults,noatime          0 2
tmpfs                  /tmp           tmpfs   defaults,nosuid,nodev,size=1G  0 0
```

```
# 串口自动登录（移植期专用；发布前必须去掉）
/etc/systemd/system/getty.target.wants/serial-getty@ttyMSM0.service
  → ExecStart=-/sbin/agetty --autologin root --keep-baud 115200,38400,9600 %I $TERM
```

用户：`root/cas`、`cas/cas`（`cas` 在 sudo 组，NOPASSWD）。时区 `Asia/Shanghai`，locale `en_US.UTF-8` + `zh_CN.UTF-8`。

---

## 5. 两条 M2 验证路径

### 5.1 路径 A：零风险只读探测（默认，先做这个）

`boot-cas-5.15-clean.img` 的 initramfs 里已内建三段自动取证，`fastboot boot` 后串口会直接打印：

```
=== M2 自动取证 1/3：块设备 ===
major minor  #blocks  name
 259        0  ...        sda
 259        1  ...        sda1
 ...
=== M2 自动取证 2/3：UFS / 存储相关 dmesg ===
...
=== M2 自动取证 3/3：regulator 实测电压 ===
vreg_l17a_3p0  3000000uV  enabled
vreg_s4a_1p8   1800000uV  enabled
...
=== 尝试只读挂载 userdata（不写盘）===
[OK] /dev/sda 已只读挂载 → /mnt/root
```

**不写一个字节**：`mount -o ro`。这是验证 UFS 栈最快也最安全的方式，MIUI 数据完全不受影响。

判读：

| 现象 | 含义 | 处置 |
|---|---|---|
| 完全没有 `sda` | UFS 没探测到 | 看 `dmesg | grep -i ufs`：`phy init failed` → 查 PHY 供电/时钟；`link startup failed` → 查 vcc/vccq 时序 |
| 有 `sda` 但没有分区 | GPT 没解析 | `grep -i "GPT\|partition"`；确认 `CONFIG_EFI_PARTITION=y`（已开） |
| 分区表大小与 `partition-map.md` 不符 | 读到的是旧 GPT 或被 GROW 影响 | 以 `rawprogram*.xml` 为准重新核对 |
| 挂载失败 `unknown filesystem` | userdata 是 f2fs 不是 ext4 | `blkid` 看类型，M2 只读探测不需要挂上 |
| 挂载失败 `Structure needs cleaning` | ext4 未干净卸载（正常，MIUI 在跑） | 只读挂载加 `-o ro,noload` |

### 5.2 路径 B：真正落盘（会清掉 MIUI 的用户数据）

只在路径 A 全部通过后再做，且**用户明确同意**的前提下：

```powershell
# 危险：userdata 里是 MIUI 的全部用户数据（照片/微信/账号）
fastboot flash userdata E:\cas-linux\work\out\userdata-ext4.img
fastboot boot E:\cas-linux\work\out\kernel-build\boot-cas-5.15-clean.img
```

启动 cmdline 加：

```
root=PARTLABEL=userdata rootfstype=ext4 rootwait rw
```

回滚：刷回官方 `super`/`userdata`（官方包 `images/` 里有 `super.img`；userdata 是 GROW 分区，官方 `rawprogram` 会重建）。

---

## 6. 取证清单（串口里逐条贴回来）

```sh
# 1. 存储栈
dmesg | grep -iE 'ufs|scsi|sd [0-9]' | tail -40
cat /proc/partitions
blkid

# 2. 供电（对照 §2 的六条轨，看电压是否 = 表中值、state 是否 enabled）
for r in /sys/class/regulator/*; do echo "$(cat $r/name) $(cat $r/microvolts 2>/dev/null) $(cat $r/state 2>/dev/null)"; done

# 3. 内存布局（M1 遗留项：ramoops 空位 + ABL 是否填了 memory size）
cat /proc/iomem
cat /proc/meminfo | head -3

# 4. 时钟 / 互联
cat /sys/kernel/debug/clk/clk_summary | grep -iE 'ufs|gcc_ufs' | head -20
ls /sys/class/devfreq

# 5. 中断（UFS 是否真在跑）
cat /proc/interrupts | grep -iE 'ufs|qmp'
```

---

## 7. 风险与红线

1. **写 userdata = 清机**。路径 B 之前必须确认用户数据已备份，且用户明确同意。
2. **不要 `fastboot flash boot`**，只用 `fastboot boot`（不写分区，断电即恢复）。
3. `root=PARTLABEL=` 依赖 GPT 标签；若某次刷机把标签改掉，改用 `root=/dev/sdaN` 并在文档里记下 LUN→节点映射。
4. `regulator-fixed` 阶段**不要**在驱动里调 `regulator_set_voltage()` —— 会返回 `-EINVAL`（fixed 不可变）。M3 需要调压时先换成 rpmh 实例。
5. UFS 的 ICE（内联加密）在 5.15 主线默认不开 `CONFIG_SCSI_UFS_CRYPTO`；移植期不需要，保持关闭避免意外。

---

## 8. 下一里程碑入口（M3 显示）

M2 通过后，M3 的第一件事不是面板，而是：

1. 用主线 `sim` 面板（`dsi_sim_vid`）点亮 DPU + DSI + PHY + dispcc，确认整条链路时钟能起来；
2. 再补 `qcom-labibb-regulator`（`CONFIG_REGULATOR_QCOM_LABIBB=y` 已开）驱动 pm8150l 的 lab/ibb，给 OLED 供正负压；
3. 最后写 j1s / l10a / l3a 等候选面板的驱动（1080×2340 cmd mode，DSI 序列见 `docs/03-panel-sequences.md`）。

DSC 在主线 5.15 的 msm 侧缺失（`docs/05-mainline-verified.md`），先走非压缩模式把屏点亮，再从 6.0 backport `dsi_dsc.c` + `dpu_hw_dsc.c`。
