#!/usr/bin/env bash
# =============================================================================
# cas (Xiaomi Mi 10 Ultra / SM8250 kona) — Linux 5.15 内核构建脚本
#
# 在哪里跑：WSL2 Ubuntu 22.04（不要在 /mnt/e 上编译，慢 3–5 倍）
#   wsl -d Ubuntu-22.04
#   cd ~ && cp -r /mnt/e/cas-linux/scripts .   # 或直接从 /mnt/e 执行本脚本
#
# 用法：
#   ./build-kernel.sh deps          # 首次：装工具链与依赖
#   ./build-kernel.sh fetch         # 首次：下载并解压 linux-5.15.148
#   ./build-kernel.sh config        # 生成 .config（arm64 defconfig + cas 片段）
#   ./build-kernel.sh kernel        # 编译 Image(+dtbs)
#   ./build-kernel.sh initramfs     # 造最小 initramfs（静态 busybox，直接进 shell）\n#   ./build-kernel.sh bootimg       # 打 boot.img（用 stock 的 ramdisk）\n#   ./build-kernel.sh bootimg-initramfs  # 打 boot.img（用自建 initramfs，M1 首选）
#   ./build-kernel.sh all           # config + kernel + bootimg
#
# 设计约束（都来自实测，见 docs/05-mainline-verified.md 与 docs/06-boot-image-toolchain.md）：
#   - 目标版本锁定 5.15.148（LTS 末段），源码树 ~/kernels/linux-5.15.148
#   - boot.img 参数必须与 stock 一致：kernel_addr 0x8000 / ramdisk_addr 0x1000000
#     / tags_addr 0x100 / dtb_addr 0x1f00000 / page 4096 / header v2
#   - 不签 AVB（小米私钥不可得）：解锁 bootloader 下仅告警；用 fastboot boot 验证
# =============================================================================
set -euo pipefail

KVER="5.15.148"
KVMAJ="5.x"
SRC="${KSRC:-${HOME}/kernels/linux-${KVER}}"
PROJ="${PROJ:-/mnt/e/cas-linux}"          # Windows 侧项目根（产物落这里）
OUT="${PROJ}/work/out/kernel-build"
STOCK="${PROJ}/work/stock/boot.img"
JOBS="$(nproc)"

# ---- stock cmdline（逐字取自官方 boot.img header，见 tools/mkbootimg.py unpack）----
STOCK_CMDLINE="console=ttyMSM0,115200n8 androidboot.hardware=qcom androidboot.console=ttyMSM0 androidboot.memcg=1 lpm_levels.sleep_disabled=1 video=vfb:640x400,bpp=32,memsize=3072000 msm_rtb.filter=0x237 service_locator.enable=1 androidboot.usbcontroller=a600000.dwc3 swiotlb=2048 loop.max_part=7 cgroup.memory=nokmem,nosocket reboot=panic_warm buildvariant=user"
# 调试用 cmdline：保留控制台，去掉 android 专用项，加 earlycon
# earlycon 的名字是 qcom_geni（drivers/tty/serial/qcom_geni_serial.c:1237 的
# OF_EARLYCON_DECLARE(qcom_geni, "qcom,geni-debug-uart", ...)），并非 msm_geni_serial；
# 而 sm8250.dtsi 里 uart2 的 compatible 本来就是 "qcom,geni-debug-uart"（:908），
# 所以直接写裸 earlycon 让 DT 自己匹配即可。
DEBUG_CMDLINE="console=ttyMSM0,115200n8 console=tty0 earlycon loglevel=4 keep_bootcon panic=0 fbcon=nodefer"
# console= 的顺序很重要：最后一个成为 /dev/console。
#   ttyMSM0 = qup_uart2@988000，本机没接 UART（用户只有 USB 线）→ 写了也无害
#   tty0    = 屏幕（simplefb → fbcon），用户的硬需求：日志必须显示在屏幕上
#
# fbcon=nodefer 是必需的（源码依据，drivers/video/fbdev/core/fbcon.c）：
#   :138  static bool deferred_takeover = true;   ← 默认**推迟**接管
#   :493  "nodefer" → deferred_takeover = false;  （__setup("fbcon=",...) 在 :516）
#   :2994 fbcon_fb_registered(): if (deferred_takeover) { pr_info("fbcon: Deferring
#         console take-over\n"); return 0; }   ← 推迟时直接返回，不接管
#   :3357 fbcon_start():        if (deferred_takeover) { 注册 dummycon notifier; return; }
# 推迟模式的解锁条件是 dummycon 首次真正输出（dummycon.c:56/77 的
# dummycon_putc_called → raw_notifier_call_chain），在 panic=0 + 无人写 tty 的
# 场景下可能永远不触发 → 屏幕一片空白。所以显式 nodefer。
#
# 另外确认过：arm64 的 fb_is_primary_device() 恒返回 0
#   （arch/arm64/include/asm/fb.h:18 `return 0;`），所以 fbcon_select_primary()
#   里的 primary_device 分支在 arm64 上**永远不成立**，接管只能靠
#   `con2fb_map_boot[i] == idx` 这一条；而 con2fb_map_boot 是 static（BSS 全 0），
#   simplefb 注册成 fb0（node=0）正好与之相等 → 条件满足。

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\n\033[1;31m[FATAL] %s\033[0m\n' "$*" >&2; exit 1; }

cmd_deps() {
  log "安装依赖（需要 sudo）"
  sudo apt-get update
  sudo apt-get install -y --no-install-recommends \
    build-essential bc bison flex libssl-dev libelf-dev \
    clang lld llvm clang-14 lld-14 llvm-14 \
    cpio kmod rsync python3 python3-pip \
    device-tree-compiler gcc-aarch64-linux-gnu \
    zstd xz-utils
  # 注意：只装 clang-14 不会生成无版本后缀的 /usr/bin/clang，
  # 必须同时装 clang / lld / llvm 三个 meta 包（它们提供 clang、llvm-ar、llvm-nm…）。
  log "工具链"
  clang --version | head -1 || true
  ld.lld --version | head -1 || true
  aarch64-linux-gnu-gcc --version | head -1 || true
  python3 --version
}

cmd_fetch() {
  mkdir -p "$(dirname "${SRC}")"
  if [ -f "${SRC}/Makefile" ]; then
    log "源码树已存在：${SRC}"
    grep -E '^(VERSION|PATCHLEVEL|SUBLEVEL)' "${SRC}/Makefile" | head -3
    return
  fi
  log "下载 linux-${KVER}.tar.xz（约 121 MiB）"
  cd "$(dirname "${SRC}")"
  curl -fL --retry 3 -o "linux-${KVER}.tar.xz" \
    "https://cdn.kernel.org/pub/linux/kernel/v${KVMAJ}/linux-${KVER}.tar.xz"
  log "校验大小（126,609,064 字节为已知正确值）"
  ls -l "linux-${KVER}.tar.xz"
  tar -xf "linux-${KVER}.tar.xz"
  [ -f "${SRC}/Makefile" ] || die "解压失败"
}

cmd_config() {
  [ -d "${SRC}" ] || die "源码树不存在，先跑 fetch"
  log "复制 cas 板级 dts 进源码树"
  install -m 644 "${PROJ}/dts/cas-5.15.dts" \
    "${SRC}/arch/arm64/boot/dts/qcom/cas-5.15.dts"
  if ! grep -q 'cas-5.15.dtb' "${SRC}/arch/arm64/boot/dts/qcom/Makefile"; then
    printf 'dtb-$(CONFIG_ARCH_QCOM) += cas-5.15.dtb\n' \
      >> "${SRC}/arch/arm64/boot/dts/qcom/Makefile"
    log "已把 cas-5.15.dtb 加入 qcom/Makefile"
  fi

  log "生成 .config：arm64 defconfig + cas 片段"
  cd "${SRC}"
  make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- defconfig
  if [ -f "${PROJ}/scripts/cas_defconfig.fragment" ]; then
    "${SRC}/scripts/kconfig/merge_config.sh" -m -O . \
      .config "${PROJ}/scripts/cas_defconfig.fragment"
    make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig
  fi
  log "关键项自检（应当全是 y）"
  for sym in CONFIG_ARCH_QCOM CONFIG_SERIAL_QCOM_GENI_CONSOLE CONFIG_SCSI_UFS_QCOM \
             CONFIG_PHY_QCOM_QMP CONFIG_USB_DWC3_QCOM CONFIG_PINCTRL_SM8250 \
             CONFIG_INTERCONNECT_QCOM_SM8250 CONFIG_QCOM_RPMHPD \
             CONFIG_DRM_MSM CONFIG_DRM_PANEL_SIMPLE CONFIG_QCOM_SMP2P CONFIG_QCOM_SMD_RPM \
             CONFIG_QCOM_Q6V5_PAS CONFIG_ARM_SMMU_QCOM CONFIG_ARM_QCOM_CPUFREQ_HW; do
    v="$(grep -E "^${sym}=" .config || echo "${sym}=<缺失>")"
    printf '  %-40s %s\n' "$sym" "$v"
  done
}

cmd_kernel() {
  [ -f "${SRC}/.config" ] || die "没有 .config，先跑 config"
  cd "${SRC}"
  log "编译（${JOBS} 线程，clang-14 + lld）"
  make -j"${JOBS}" ARCH=arm64 LLVM=1 \
    CC=clang LD=ld.lld AR=llvm-ar NM=llvm-nm OBJCOPY=llvm-objcopy OBJDUMP=llvm-objdump \
    Image dtbs 2>&1 | tee "${OUT}/build.log" || die "编译失败，看 ${OUT}/build.log"
  mkdir -p "${OUT}"
  cp -v arch/arm64/boot/Image "${OUT}/Image"
  cp -v arch/arm64/boot/dts/qcom/cas-5.15.dtb "${OUT}/cas-5.15.dtb"

  # ---- 关键：把 Image 改成 ABL 认得的裸 arm64 image --------------------------
  # 两个实测约束（见 docs/06-boot-image-toolchain.md、docs/09-abl-reject-analysis.md）：
  #   1) CONFIG_EFI=y 会让 head.S 首 4 字节变成 "MZ"（PE/EFI 头），ABL 直接拒；
  #      所以 .config 必须 --disable EFI / EFI_STUB。
  #   2) text_offset 在 5.15 主线恒为 0（head.S 里写死 .quad 0），原厂 4.19 是 0x80000。
  #      用 patch_image_header.py 补成 0x80000，让 ABL 的 DRAM_base+text_offset 落点
  #      落在安全区，而不是压在 hyp_mem@80000000。
  if grep -q '^CONFIG_EFI=y' .config 2>/dev/null; then
    die "CONFIG_EFI=y：Image 会带 PE 头，ABL 会拒绝。先跑：./scripts/config --disable EFI --disable EFI_STUB && make olddefconfig"
  fi
  log "给 Image 补 text_offset=0x80000（裸镜像化）"
  python3 "${PROJ}/tools/patch_image_header.py" "${OUT}/Image" \
      -o "${OUT}/Image.boot" --offset 0x80000 | tee "${OUT}/patch-header.log"
  python3 "${PROJ}/tools/patch_image_header.py" "${OUT}/Image.boot" --check \
      | tee -a "${OUT}/patch-header.log"

  ls -l "${OUT}/Image" "${OUT}/Image.boot" "${OUT}/cas-5.15.dtb"
}

cmd_initramfs() {
  log "构建最小 initramfs（aarch64 静态 busybox，直接进 shell）"
  # ⚠️ 绝对不能 cp /bin/busybox —— WSL 是 x86-64，装进去的是 x86-64 ELF，
  #    arm64 内核 exec 时 ENOEXEC → /init 起不来 → "No working init found" panic
  #    （2026-11-18 T3 实测踩过这个坑，屏幕已能显示日志，报的就是这句）
  local BB_SRC="${BB_SRC:-$HOME/toolchain-aarch64/busybox}"
  if [ ! -x "${BB_SRC}" ]; then
    log "取 aarch64 静态 busybox"
    bash "${PROJ}/scripts/fetch-aarch64-busybox2.sh" || {
      die "需要 aarch64 静态 busybox：请先跑 scripts/fetch-aarch64-busybox2.sh"
    }
  fi
  # 架构硬校验：不是 ARM aarch64 就拒绝打包
  local bbdesc
  bbdesc="$(file -b "${BB_SRC}")"
  case "${bbdesc}" in
    *"ARM aarch64"*) : ;;
    *) die "busybox 架构不对，拒绝打包：${BB_SRC} => ${bbdesc}" ;;
  esac
  log "busybox: ${BB_SRC} => ${bbdesc}"

  local R="${OUT}/initramfs-root"
  rm -rf "${R}"
  mkdir -p "${R}/bin" "${R}/dev" "${R}/proc" "${R}/sys" "${R}/tmp"
  cp "${BB_SRC}" "${R}/bin/busybox"
  chmod +x "${R}/bin/busybox"
  # 打包前再校验一次（防止 cp 时被替换）
  bbdesc="$(file -b "${R}/bin/busybox")"
  case "${bbdesc}" in
    *"ARM aarch64"*) log "initramfs/bin/busybox OK: ${bbdesc}" ;;
    *) die "initramfs 里的 busybox 不是 aarch64：${bbdesc}" ;;
  esac
  # ---- 取证脚本：输出同时进串口控制台和 /tmp/probe.log（供 USB 控制台回放）----
  # ---- 取证脚本：独立文件 scripts/rootfs-probe.sh（改它，不要改这里）----
  # 屏幕是唯一输出通道，所以脚本内容要短到一屏可见；详见该文件头注释。
  local PROBE_SRC="${PROJ}/scripts/rootfs-probe.sh"
  [ -f "${PROBE_SRC}" ] || die "缺少取证脚本：${PROBE_SRC}"
  cp "${PROBE_SRC}" "${R}/probe.sh"
  chmod +x "${R}/probe.sh"

  # ---- 迭代加速器：把某个 UFS 分区导出成 USB 大容量存储 ----
  # 串口只有 ~11 KB/s，推 134 MB 的 boot.img 要几小时；USB 2.0 只要 5 秒。
  # 必须放进 initramfs：否则每次想用都得先靠串口把脚本喂进去。
  local MSC_SRC="${PROJ}/scripts/msc.sh"
  [ -f "${MSC_SRC}" ] || die "缺少 msc.sh：${MSC_SRC}"
  cp "${MSC_SRC}" "${R}/msc.sh"
  chmod +x "${R}/msc.sh"

  # ---- 后台监管：log 回放 + ACM shell 重生（解绑 UDC 会杀掉 shell，必须能重拉）----
  local SUP_SRC="${PROJ}/scripts/init-supervisor.sh"
  [ -f "${SUP_SRC}" ] || die "缺少 init-supervisor.sh：${SUP_SRC}"
  cp "${SUP_SRC}" "${R}/init-supervisor.sh"
  chmod +x "${R}/init-supervisor.sh"

  # ---- casdm：静态 freestanding 的 dm-linear 建盘工具 ----
  #   initramfs 里的 busybox 有 losetup 但**没有 dmsetup**；而设备上的 super 是
  #   virtual A/B 布局（system 4 段、vendor/product/system_ext 各 2 段），
  #   单段 losetup 拼不出来。casdm 只做一件事：把 LP 分区拼成块设备。
  #   源码 tools/casdm.c，由 tools/_lp_gen_casdm.py 从 super-layout.json 生成。
  local CASDM_SRC="${PROJ}/tools/casdm"
  if [ -f "${CASDM_SRC}" ]; then
    cp "${CASDM_SRC}" "${R}/bin/casdm"
    chmod +x "${R}/bin/casdm"
    log "已放入 casdm: $(stat -c %s "${R}/bin/casdm") B"
  else
    log "警告：缺少 tools/casdm，Android 启动分支会不可用"
  fi

  # ---- 真 rootfs：xz squashfs，挂在 loop 上做只读 /，再叠 overlay 可写层 ----
  #   由 scripts/build-rootfs-squashfs.sh 生成（约 46 MiB）。
  #   CAS_NO_ROOTFS=1 时跳过 → 回到老的「只取证、PID 1 驻留」镜像，用于对比。
  local RF="${PROJ}/work/out/rootfs.squashfs"
  if [ "${CAS_NO_ROOTFS:-0}" = "1" ]; then
    log "按 CAS_NO_ROOTFS=1 跳过 rootfs.squashfs（纯取证镜像）"
  elif [ -f "${RF}" ]; then
    cp "${RF}" "${R}/rootfs.squashfs"
    log "已放入 rootfs.squashfs: $(stat -c %s "${R}/rootfs.squashfs") B"
  else
    die "缺少 rootfs.squashfs（先跑 scripts/build-rootfs-squashfs.sh）或设 CAS_NO_ROOTFS=1"
  fi

  cat > "${R}/init" <<'INIT'
#!/bin/busybox sh
BB=/bin/busybox
$BB mount -t proc     proc /proc
$BB mount -t sysfs    sys  /sys
$BB mount -t devtmpfs dev  /dev 2>/dev/null || $BB mdev -s
$BB mount -t debugfs  debug /sys/kernel/debug 2>/dev/null
$BB mount -t configfs configfs /sys/kernel/config 2>/dev/null

# ------------------------------------------------------------------
# USB CDC-ACM 控制台：手机把自己枚举成串口，宿主侧出现新 COM 口
# 免拆机、免焊 UART 测试点也能拿到全部内核日志
# ------------------------------------------------------------------
G=/sys/kernel/config/usb_gadget/cas
$BB mkdir -p $G 2>/dev/null
if [ -d "$G" ]; then
  echo 0x1d6b          > $G/idVendor
  echo 0x0111          > $G/idProduct
  echo 0x0200          > $G/bcdUSB
  $BB mkdir -p $G/strings/0x409
  echo "Xiaomi"                > $G/strings/0x409/manufacturer
  echo "cas-5.15-console"      > $G/strings/0x409/product
  echo "cas0001"               > $G/strings/0x409/serialnumber
  $BB mkdir -p $G/configs/c.1/strings/0x409
  echo "ACM+NCM"               > $G/configs/c.1/strings/0x409/configuration
  echo 250                     > $G/configs/c.1/MaxPower
  $BB mkdir -p $G/functions/acm.usb0
  [ -e $G/configs/c.1/acm.usb0 ] || $BB ln -s $G/functions/acm.usb0 $G/configs/c.1/acm.usb0 2>/dev/null
  # ---- CDC-NCM 网卡 ----
  # 宿主机 C:\Windows\INF\UsbNcm.inf 按 USB\Class_02&SubClass_0d&Prot_00 直接匹配，
  # 不需要 MS OS 描述符；RNDIS 在这台宿主机上卡 Code 10，已弃用。
  # 速度实测 ~8 MB/s（串口 11 KB/s），推镜像、跑 ssh 都靠它。
  $BB mkdir -p $G/functions/ncm.usb0 2>/dev/null
  echo 02:11:22:33:44:55 > $G/functions/ncm.usb0/dev_addr  2>/dev/null
  echo 02:11:22:33:44:66 > $G/functions/ncm.usb0/host_addr 2>/dev/null
  [ -e $G/configs/c.1/ncm.usb0 ] || $BB ln -s $G/functions/ncm.usb0 $G/configs/c.1/ncm.usb0 2>/dev/null
  UDC=$($BB ls /sys/class/udc 2>/dev/null | $BB head -n 1)
  if [ -n "$UDC" ]; then
    BOUND=0
    i=0
    while [ $i -lt 10 ]; do
      if echo "$UDC" > $G/UDC 2>/dev/null; then BOUND=1; break; fi
      $BB sleep 1
      i=$((i+1))
    done
    if [ "$BOUND" = "1" ]; then
      echo "USB: ACM+NCM 已绑定 $UDC（宿主侧多一个串口 + 一块 NCM 网卡）"
    else
      echo "USB: NCM 绑定失败 → 回滚 ACM-only（保住串口）"
      $BB rm -f $G/configs/c.1/ncm.usb0 2>/dev/null
      echo "$UDC" > $G/UDC 2>/dev/null && echo "USB: 已回滚 ACM-only"
    fi
  else
    echo "USB console: 没有 UDC（dwc3 未进入 peripheral 模式）"
  fi
else
  echo "USB console: configfs gadget 目录建不起来"
fi

# 取证输出 → 屏幕（tty0）+ 串口（ttyMSM0）+ 存一份到 /tmp/probe.log
#   ⚠️ 这台机器目前没有可用输入设备（触摸/键盘都没起来），用户无法在 shell 里
#   敲命令 → 屏幕上的 shell 提示符只是个摆设，还会把取证文字滚出屏幕。
$BB sh /probe.sh 2>&1 | $BB tee /tmp/probe.log

# ------------------------------------------------------------------
# switch_root 进真系统（Debian bookworm + systemd）
#   ramdisk 里带 rootfs.squashfs（xz，约 46 MiB），挂在 loop 上做只读 /
#   再叠一层 tmpfs 做可写上层（overlay），这样 / 可写、重启即恢复
#   CAS_ROOTFS=0 可跳过这段，回到老的「PID 1 静默驻留」取证模式
# ------------------------------------------------------------------
# ⚠️ 这里只能写 [ -x $BB ]。曾经写成 `[ -x $BB losetup ]`，sh 会把它当成
#    「两个操作数的 -x」，报 "losetup: unknown operand" 并返回 2 → 整个
#    switch_root 块被静默跳过（PID 1 仍是 busybox，根仍是 rootfs，实测踩过）。
#    losetup 是 busybox 的 applet，busybox 可执行就够。
if [ "${CAS_ROOTFS:-1}" = "1" ] && [ -f /rootfs.squashfs ] && [ -x "$BB" ]; then
  echo
  echo "=== 进入用户空间：挂 rootfs.squashfs + overlay + switch_root ==="
  $BB mkdir -p /mnt/ro /mnt/rw /mnt/up /newroot
  if $BB losetup -f >/dev/null 2>&1; then
    LOOP=$($BB losetup -f)
    if $BB losetup -r "$LOOP" /rootfs.squashfs; then
      echo "loop: $LOOP -> /rootfs.squashfs"
      if $BB mount -t squashfs -o ro "$LOOP" /mnt/ro; then
        echo "squashfs 已挂 /mnt/ro"
        # ---- 可写层 ----
        # 优先把真实分区挂成 overlay 的 upper：这样 /etc、/root、/home 的改动
        # 能跨重启保留（以前固定 tmpfs，重启全丢）。
        # ⚠️ 必须「后台挂 + 轮询」而不是前台 mount：某些分区一旦块层卡住，
        #    mount 会停在 D 状态，前台等它等于永远等下去（实测 blkid 读裸分区
        #    就踩过：init 卡死 = 串口也没了 = 只能重刷 boot）。卡住就放弃并回退。
        UPPER=""
        WORKD=""
        RWDESC="none"
        # CAS E07：cust 优先。cache 是真 Android 的 cache 分区，Android 一起来
        #   就会格式化它 —— 我们的 overlay upper 放在那儿等于随时被抹掉。
        for lbl in cust casrw userdata cache; do
          RWDEV=""
          if [ -e "/dev/disk/by-partlabel/$lbl" ]; then
            RWDEV=$($BB readlink -f "/dev/disk/by-partlabel/$lbl" 2>/dev/null)
          fi
          if [ -z "$RWDEV" ]; then
            # ⚠️ initramfs 里没有 udev，/dev/disk/by-partlabel 根本不存在
            #    （实测：这条路径在 init 阶段永远是空的，所以之前一直回退 tmpfs）。
            #    内核会在 sysfs 里导出 PARTNAME（实测 sda34 的 uevent 里有
            #    PARTNAME=userdata），扫它即可，零 I/O。
            for u in /sys/class/block/*/uevent; do
              if [ -e "$u" ] && $BB grep -q "^PARTNAME=$lbl\$" "$u" 2>/dev/null; then
                RWDEV="/dev/$($BB sed -n 's/^DEVNAME=//p' "$u" 2>/dev/null)"
                break
              fi
            done
          fi
          if [ -n "$RWDEV" ] && [ -b "$RWDEV" ]; then :; else RWDEV=""; fi
          if [ -z "$RWDEV" ]; then
            continue
          fi
          for fs in ext4 f2fs; do
            echo "可写层：尝试 $RWDEV（$lbl）作为 $fs"
            $BB mount -t "$fs" -o rw "$RWDEV" /mnt/rw &
            MPID=$!
            n=0
            while [ $n -lt 10 ]; do
              if ! $BB kill -0 $MPID 2>/dev/null; then break; fi
              $BB sleep 1
              n=$((n+1))
            done
            if $BB grep -q " /mnt/rw " /proc/mounts 2>/dev/null; then
              $BB mkdir -p /mnt/rw/caslinux/upper /mnt/rw/caslinux/work 2>/dev/null &
              MPID=$!
              n=0
              while [ $n -lt 10 ]; do
                if ! $BB kill -0 $MPID 2>/dev/null; then break; fi
                $BB sleep 1
                n=$((n+1))
              done
              if [ -d /mnt/rw/caslinux/upper ]; then
                UPPER=/mnt/rw/caslinux/upper
                WORKD=/mnt/rw/caslinux/work
                RWDESC="$RWDEV($fs,$lbl)"
                echo "可写层：持久分区 $RWDESC"
                break
              fi
              echo "可写层：$lbl/$fs 已挂但建目录没回来（可能卡住），继续试下一个"
            else
              echo "可写层：$lbl/$fs 未成功（或超时），继续"
            fi
          done
          if [ -n "$UPPER" ]; then break; fi
        done
        # 迟到的成功也算数（后台 mount 在超时之后才回来）
        if [ -z "$UPPER" ] && $BB grep -q " /mnt/rw " /proc/mounts 2>/dev/null; then
          $BB mkdir -p /mnt/rw/caslinux/upper /mnt/rw/caslinux/work 2>/dev/null
          if [ -d /mnt/rw/caslinux/upper ]; then
            UPPER=/mnt/rw/caslinux/upper
            WORKD=/mnt/rw/caslinux/work
            RWDESC="late"
            echo "可写层：持久分区（迟到）"
          fi
        fi
        if [ -z "$UPPER" ]; then
          if $BB mount -t tmpfs -o mode=0755 tmpfs /mnt/rw; then
            $BB mkdir -p /mnt/rw/upper /mnt/rw/work
            UPPER=/mnt/rw/upper
            WORKD=/mnt/rw/work
            RWDESC="tmpfs(重启即丢)"
            echo "可写层：回退 tmpfs（不持久）"
          fi
        fi
        if [ -n "$UPPER" ] && $BB mount -t overlay -o "lowerdir=/mnt/ro,upperdir=$UPPER,workdir=$WORKD" overlay /newroot; then
          echo "overlay 已挂 /newroot（可写，$RWDESC）"
          # 就位（每次开机写一遍，幂等）：串口 getty 永不被 systemd 放弃 + 控制台安静
          GD=/newroot/etc/systemd/system/serial-getty@ttyGS0.service.d
          if $BB mkdir -p "$GD" 2>/dev/null; then
            $BB printf '[Unit]\nStartLimitIntervalSec=0\n\n[Service]\nRestart=always\nRestartSec=1\n' > "$GD/override.conf" 2>/dev/null
          fi
          if $BB mkdir -p /newroot/etc/sysctl.d 2>/dev/null; then
            $BB echo "kernel.printk = 4 4 1 7" > /newroot/etc/sysctl.d/50-quiet-console.conf 2>/dev/null
          fi
          # 一键「下次开机试 Android」—— 写个 flag 文件就够，init 读到会自己删掉
          if $BB mkdir -p /newroot/usr/local/bin 2>/dev/null; then
            $BB printf '%s\n' \
              '#!/bin/sh' \
              '# 下次开机尝试进 Android（一次性：init 读到就删，失败自动回 Debian）' \
              'touch /boot-android || exit 1' \
              'sync' \
              'echo "已安排：下次开机尝试 Android（起不来就长按电源重启，会自动回 Debian）"' \
              > /newroot/usr/local/bin/cas-android-try 2>/dev/null
            $BB chmod +x /newroot/usr/local/bin/cas-android-try 2>/dev/null
          fi
          # usb0 的地址：initramfs 里没有 iproute2，交给 switch_root 之后的 systemd
          if $BB mkdir -p /newroot/etc/systemd/system/multi-user.target.wants 2>/dev/null; then
            $BB printf '%s\n' \
              '[Unit]' \
              'Description=cas USB-NCM usb0 address (169.254.42.1/16)' \
              'After=local-fs.target' \
              'Before=sshd.service' \
              '' \
              '[Service]' \
              'Type=oneshot' \
              'RemainAfterExit=yes' \
              'ExecStart=-/sbin/ip link set usb0 up' \
              'ExecStart=-/sbin/ip addr add 169.254.42.1/16 dev usb0' \
              'ExecStart=-/sbin/ip -6 addr add fe80::1/64 dev usb0' \
              '' \
              '[Install]' \
              'WantedBy=multi-user.target' \
              > /newroot/etc/systemd/system/cas-ncm-ip.service 2>/dev/null
            $BB ln -sf ../cas-ncm-ip.service \
              /newroot/etc/systemd/system/multi-user.target.wants/cas-ncm-ip.service 2>/dev/null
          fi
          echo "就位：serial-getty@ttyGS0 Restart=always，kernel.printk=4 4 1 7"
        else
          echo "overlay 挂载失败 → 退化为只读 squashfs 当 /"
          $BB mount -o bind /mnt/ro /newroot
        fi
        # ----------------------------------------------------------
        # 一次性「试进 Android」分支
        #   /newroot/boot-android 存在 → 本次开机进 Android，并**立刻删掉**这个文件
        #   （所以起不来时长按电源重启就自动回 Debian，不用刷机）
        #   要再试一次：Debian 里跑 cas-android-try（= touch /boot-android）再重启
        # ----------------------------------------------------------
        if [ -f /newroot/boot-android ]; then
          # ----------------------------------------------------------
          # 一次性 Android 分支：真正的动作全在 /android-try.sh 里
          #   （overlay 上，改脚本不用刷机；见该文件头部注释）
          #   init 的 stdout 是 /dev/console=tty0（屏幕已黑），所以日志进文件
          # ----------------------------------------------------------
          $BB rm -f /newroot/boot-android
          $BB sync
          ALOG=/newroot/android-try.log
          echo "===== Android try $(date) =====" >> $ALOG 2>&1
          if [ -f /newroot/android-try.sh ]; then
            A=/aroot
            BB=$BB
            exec 1>>$ALOG 2>&1
            . /newroot/android-try.sh
            # 走到这儿说明脚本没 exec switch_root（中途放弃）
            echo "!! android-try.sh 返回了，继续走 Debian" >> $ALOG
          else
            echo "!! /android-try.sh 不存在，跳过 Android" >> $ALOG
          fi
        fi

        # /dev /proc /sys 不能带进新根之前先准备好挂点
        for d in dev proc sys tmp run; do
          $BB mkdir -p "/newroot/$d" 2>/dev/null
        done
        # ⚠️ busybox 的 switch_root 只做 chroot+MS_MOVE，**不会**帮你搬 /dev /proc /sys
        #    （util-linux 的 switch_root 才会）。不搬的话 systemd 起来看到的是空 /proc，
        #    直接 "Failed to mount proc" 后卡死。这里显式 move。
        for d in dev proc sys; do
          if ! $BB mount --move "/$d" "/newroot/$d" 2>/dev/null; then
            echo "!! mount --move /$d 失败（继续，但 systemd 可能会因此失败）"
          fi
        done
        # switch_root 要求新根上有一个可执行的 init；usrmerge 布局下 /sbin/init 是符号链接
        if [ -x /newroot/usr/lib/systemd/systemd ]; then
          echo "switch_root -> /usr/lib/systemd/systemd"
          exec $BB switch_root /newroot /usr/lib/systemd/systemd
        elif [ -x /newroot/usr/sbin/init ]; then
          echo "switch_root -> /usr/sbin/init"
          exec $BB switch_root /newroot /usr/sbin/init
        else
          echo "!! 新根里找不到 systemd/init，回退到取证驻留"
        fi
      else
        echo "!! squashfs 挂载失败（内核缺 CONFIG_SQUASHFS_XZ？），回退到取证驻留"
      fi
    else
      echo "!! losetup 失败，回退到取证驻留"
    fi
  else
    echo "!! 没有可用 loop 设备（缺 /dev/loop-control 或 CONFIG_BLK_DEV_LOOP？），回退到取证驻留"
  fi
fi

echo
echo "=== 取证完成。要重启：长按电源键约 10 秒 ==="

# 后台监管脚本：回放取证 + 常驻 ACM shell，shell 死后自动重生
#   ⚠️ 三条铁律，全是实测踩出来的：
#   ① 不能只回放一次：gadget 在开机 3~5 s 就绑定，但宿主往往几十秒后才打开
#      串口，串口没被打开时写 ttyGS0 的数据被直接丢弃（实测 COM4 打开后 0 字节）。
#   ② shell 必须**常驻**、不能配 sleep：tty 一旦没被任何进程打开，宿主侧
#      IN/OUT 端点就 NAK，WriteFile 直接超时（实测 pyserial Write timeout）。
#   ③ **shell 必须能自动重生**：/msc.sh 导出 UFS 分区前要 `echo "" > UDC`
#      解绑 gadget，而 shell 的 stdin/stdout 正是 ttyGS0 → 会被 SIGHUP 打死。
#      没有重生，解绑一次就永久失去控制台，只能长按电源键重启（踩过一次）。
/init-supervisor.sh &
echo "!!! PID 1 静默驻留中（取证已完成，屏幕内容保持不动）              !!!"
echo "!!! 退出 PID 1 = 'Attempted to kill init!' = 内核 panic = 重启循环  !!!"
while : ; do
  $BB sleep 3600
done
INIT
  chmod +x "${R}/init"
  ( cd "${R}" && find . -print0 | cpio --null -o -H newc -R 0:0 2>/dev/null \
      | gzip -9 > "${PROJ}/work/out/initramfs.cpio.gz" )
  ls -l "${PROJ}/work/out/initramfs.cpio.gz"
}

cmd_bootimg() {
  mkdir -p "${OUT}"
  [ -f "${OUT}/Image" ] || die "没有 Image，先跑 kernel"
  # 用 kernel 阶段产出的裸镜像（text_offset=0x80000、无 PE 头）；缺失则退回 Image
  local KIMG="${OUT}/Image.boot"
  [ -f "${KIMG}" ] || { log "警告：没有 Image.boot，退回 Image（可能带 PE 头被 ABL 拒）"; KIMG="${OUT}/Image"; }
  # dtb 每次都从源码树同步（否则改完 dts 只跑 bootimg 会打进旧 dtb）
  if [ -f "${SRC}/arch/arm64/boot/dts/qcom/cas-5.15.dtb" ]; then
    cp -v "${SRC}/arch/arm64/boot/dts/qcom/cas-5.15.dtb" "${OUT}/cas-5.15.dtb"
  fi
  [ -f "${OUT}/cas-5.15.dtb" ] || die "缺 ${OUT}/cas-5.15.dtb（先跑 kernel 或 dtbs）"

  # ---- 拼成 Qualcomm 形态的 dtb 段 ----------------------------------------
  # 原厂 boot.img 的 dtb 段 = 3 份 base（kona v2.1/v2/v1，board-id 全 <0 0>）
  #                      + 1 个 173 B rtic stub。ABL 按 XBL 报上来的 SoC 修订号
  # 精确挑一份；只给一份且版本不匹配会被拒（实测：退回 fastboot）。
  # 我们不知道这颗 SM8250-AB 到底是 v2 还是 v2.1，所以照样出三份让 ABL 自己挑。
  local DTBSRC="${OUT}/cas-5.15.dtb"
  local DTBSEG="${OUT}/cas-seg.dtb"
  local STUB="${PROJ}/dts/base/boot_03_off00189fa3.dts"
  if [ -f "${STUB}" ]; then
    python3 "${PROJ}/tools/mk_dtb_segment.py" --in "${DTBSRC}" -o "${DTBSEG}" \
      --msm-ids 0x164:0x20001 0x164:0x20000 0x164:0x10000 \
      --board-id 0x00:0x00 --append-stub "${STUB}" \
      | tee "${OUT}/dtb-segment.log"
    DTBSRC="${DTBSEG}"
  else
    log "警告：缺 rtic stub ${STUB}，dtb 段只用单份 base（可能被 ABL 拒）"
  fi
  [ -f "${STOCK}" ] || die "缺 ${STOCK}（stock boot.img，用于取 ramdisk 与 AVB 块）"

  # RAMDISK 可用环境变量覆盖，例如 RAMDISK=work/out/initramfs.cpio.gz 打自建 initramfs 版
  if [ -n "${RAMDISK:-}" ]; then
    log "使用外部 ramdisk：${RAMDISK}"
    cp -v "${RAMDISK}" "${OUT}/ramdisk"
  else
    log "从 stock boot.img 取 ramdisk（不做修改，先用 stock 的 initramfs 验串口）"
    python3 "${PROJ}/tools/mkbootimg.py" unpack "${STOCK}" "${OUT}/stock-unpack" \
      > "${OUT}/stock-header.json"
    cp -v "${OUT}/stock-unpack/ramdisk" "${OUT}/ramdisk"
  fi

  log "打包 boot.img（调试 cmdline + stock 参数）"
  python3 "${PROJ}/tools/mkbootimg.py" build \
    -o "${OUT}/boot-cas-5.15.img" \
    --kernel "${KIMG}" \
    --ramdisk "${OUT}/ramdisk" \
    --dtb "${DTBSRC}" \
    --kernel-addr 0x8000 --ramdisk-addr 0x1000000 \
    --tags-addr 0x100 --dtb-addr 0x1f00000 \
    --second-addr 0 \
    --page-size 4096 --header-version 2 \
    --os-version 13.0.0 --os-patch-level 2024-03 \
    --cmdline "${DEBUG_CMDLINE}" \
    --tail-from "${STOCK}" \
    | tee "${OUT}/boot-cas-5.15.json"

  # 第二份：不带 AVB 块、不补零的"干净"镜像（首选上机；签名校验分支根本不进入）
  log "打包干净版 boot.img（无 AVB 块 / 不补零）"
  python3 "${PROJ}/tools/mkbootimg.py" build \
    -o "${OUT}/boot-cas-5.15-clean.img" \
    --kernel "${KIMG}" \
    --ramdisk "${OUT}/ramdisk" \
    --dtb "${DTBSRC}" \
    --kernel-addr 0x8000 --ramdisk-addr 0x1000000 \
    --tags-addr 0x100 --dtb-addr 0x1f00000 \
    --second-addr 0 \
    --page-size 4096 --header-version 2 \
    --os-version 13.0.0 --os-patch-level 2024-03 \
    --cmdline "${DEBUG_CMDLINE}" \
    > "${OUT}/boot-cas-5.15-clean.json"

  log "产物"
  ls -l "${OUT}/boot-cas-5.15.img" "${OUT}/boot-cas-5.15-clean.img"
  cat <<EOF

下一步（Windows 侧，设备需已解锁 bootloader）：
  fastboot boot ${OUT//\/mnt\/e/E:}/boot-cas-5.15.img     # 不写分区，重启即恢复
若串口无输出，改用 stock cmdline 重打（把 --cmdline 换成）：
  ${STOCK_CMDLINE}

注意：
  - 该镜像里的 AVB 块是从 stock 原样搬运的，签名对新内核无效；解锁状态下 bootloader
    会打印橙色警告但继续启动。要彻底干净就删掉 --tail-from，让镜像在 dtb 后结束。
  - 首次启动务必接 USB-TTL（GPIO 引脚见 docs/01-stock-inventory.md 的 uart2 段），
    fastboot boot 之后 30 秒内没有串口输出就断电重启回 stock。
EOF
}

cmd_all() { cmd_config; cmd_kernel; cmd_bootimg; }

mkdir -p "${OUT}"
case "${1:-}" in
  deps)     cmd_deps ;;
  fetch)    cmd_fetch ;;
  config)   cmd_config ;;
  kernel)   cmd_kernel ;;
  initramfs) cmd_initramfs ;;
  bootimg)  cmd_bootimg ;;
  bootimg-initramfs) cmd_initramfs; RAMDISK="${PROJ}/work/out/initramfs.cpio.gz" cmd_bootimg ;;
  all)      cmd_all ;;
  *)        sed -n '2,30p' "$0"; exit 1 ;;
esac
