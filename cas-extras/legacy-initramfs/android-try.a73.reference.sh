#!/bin/sh
# /android-try.sh —— 进 Android 用户空间的全部动作都在这里
#
# 由 initramfs 的 init（PID 1）用 `.` source 执行，所以：
#   * 可用变量：$BB（busybox 路径）、$A（Android 根 = /aroot）、$ALOG（日志）
#   * `exec` 会替换掉 PID 1 的 shell —— switch_root 要求是 PID 1，必须这么写
#   * 出错时用 `return 1` 退回 init，让它继续走 Debian 那条路
#
# 这个文件在 overlay（userdata 的 ext4）上，改它不需要刷机：
#   ssh root@169.254.42.1 'vi /android-try.sh'
#   ssh root@169.254.42.1 'touch /boot-android && systemctl reboot'
#
# ---- ATS-VERSION: A73 ----
#   这一行是版本标记：initramfs 的 init 用 grep 找它来决定 /newroot 上那份
#   android-try.sh 要不要用本文件覆盖（见 work/tmp/a73-init.sh）。
#   每次改动本文件都必须改这里的版本号，否则热更会被旧串误判成「已是最新」。
#
# 历次 pstore 结论：
#   W106: mount("sysfs","/sys","sysfs",0,NULL) EBUSY → abort
#         （我们把 /dev /proc /sys 搬进了新根，Android 要自己挂）
#   W108: "realpath failed: /dev/block/by-name/super" → "Failed to mount required
#         partitions early" → abort
#         Android first stage 会在 /dev 上叠一层 tmpfs，把我们预建的 by-name 盖掉，
#         所以「自己建 /dev」这条路走不通。

echo "===== android-try.sh 开始 ====="

# ---------------------------------------------------------------- A73) 打开 sysrq
# A73 才发现的一个致命细节：内核默认 kernel.sysrq=0，此时往 /proc/sysrq-trigger
#   写任何字符都是 **静默 no-op**。于是：
#     ① 下面第 11 段的「自动重启看门狗」写 s / b 从来就没生效过（不只是 sleep 86400
#        写错，就算时间对了也照样无效）；
#     ② casbeat 想用 sysrq 抓「谁把内核卡住了」也抓不到。
#   sysrq 是全局内核状态，switch_root 之后依然有效，所以在这里开一次就够。
$BB echo 1 > /proc/sys/kernel/sysrq 2>/dev/null
echo "sysrq=$(cat /proc/sys/kernel/sysrq 2>/dev/null)（1=全开，看门狗与 casbeat 的内核栈 dump 才有意义）"

# ---------------------------------------------------------------- A71) 开机心跳（决定性诊断）
# 目的：把「initramfs 跑到哪一步」和「Android 里的脚本有没有被执行」彻底分开。
#   A70 的教训：caslogcat 一次都没写，而 cache 里只有 A69 的旧数据，
#   于是完全无法判断是「initramfs 没跑完」「switch_root 没成功」、
#   「Android init.rc 没生效」还是「caslogcat 自己起不来」。
#   从 A71 起，每个阶段都往 cache 的独立扇区写一行时间戳，读回来就能定位断点。
# 扇区分配（bs=4096，seek/256 = MiB；cache 共 98304 扇区 = 384 MiB）：
#   59136 = 231 MiB  脚本开始
#   59392 = 232 MiB  init.rc 安装结果
#   59648 = 233 MiB  switch_root 之前
#   59904 = 234 MiB  caslogcat 被 exec 的第一行
#   60160 = 235 MiB  casbeat 滚动心跳（证明 init.rc 真的生效）
cas_mark() {
  printf '%-72s' "A73 $1  uptime=$($BB cut -d. -f1 /proc/uptime 2>/dev/null)s" \
    | $BB dd of=/dev/sda29 bs=4096 seek=$2 conv=notrunc 2>/dev/null
}
cas_mark "01-ats-start init=$([ -e ${A:-/aroot}/system/bin/init ] && echo yes || echo no)" 59136

# ---------------------------------------------------------------- 0c) materialize software GL
# The 64 MB software-GL payload (ANGLE + SwiftShader + dma-heap libion) lives in the
# cache partition at fixed sector offsets (work/out/casegl.list) because the boot image
# is only 128 MB and the initramfs cannot carry it. Copy it into tmpfs here, before the
# graphics section binds these files over /vendor.
CASEGL=/newroot/.cas/egl
if [ -f /newroot/.cas/egl/.ok ]; then
  echo "  software GL payload already present"
else
  echo "  restoring software GL payload from cache ..."
  $BB mkdir -p $CASEGL/egl $CASEGL/lib64 $CASEGL/lib64/hw $CASEGL/system $CASEGL/vulkan $CASEGL/vulkan/icd.d
  $BB dd if=/dev/sda29 bs=4096 skip=32768 count=80 of=$CASEGL/egl/libEGL_angle.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=49152 count=18 of=$CASEGL/egl/libEGL_casgl.so 2>/dev/null
  echo "  egl shim installed"
  $BB dd if=/dev/sda29 bs=4096 skip=32928 count=74 of=$CASEGL/egl/libGLESv1_CM_angle.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=33002 count=74 of=$CASEGL/egl/libGLESv1_CM_casgl.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=33076 count=1490 of=$CASEGL/egl/libGLESv2_angle.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=34566 count=1490 of=$CASEGL/egl/libGLESv2_casgl.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=36056 count=1490 of=$CASEGL/egl/libamidi.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=37546 count=84 of=$CASEGL/egl/libfeature_support_angle.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=37630 count=4 of=$CASEGL/egl/libandroid-shmem.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=37634 count=2 of=$CASEGL/egl/libandroid.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=37636 count=348 of=$CASEGL/lib64/libc++_shared.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=37984 count=147 of=$CASEGL/lib64/libvulkan.so 2>/dev/null
  # CAS A35：自带的迷你 Vulkan loader（loaderwrap，68,616 B）。系统那份 Khronos
  #   loader 在非 debuggable 进程里忽略 VK_ICD_FILENAMES（secure env lookup），
  #   于是 ANGLE 永远拿不到 ICD、报 Internal Vulkan error (-9)。
  #   这份 loader 不用 env：直接 dlopen /vendor/lib64/hw/vulkan.adreno.so（= SwiftShader），
  #   并把 apiVersion 钳到 1.2（SwiftShader 最高只支持 1.2）。
  #   它直接放在 initramfs 根下（/libvulkan_cas.so），比走 cache 裸扇区可靠。
  if [ -f /libvulkan_cas.so ]; then
    $BB cp /libvulkan_cas.so $CASEGL/lib64/libvulkan_cas.so && echo "  mini vulkan loader from initramfs"
  else
    $BB dd if=/dev/sda29 bs=4096 skip=49200 count=17 of=$CASEGL/lib64/libvulkan_cas.so 2>/dev/null
  fi
  $BB dd if=/dev/sda29 bs=4096 skip=38131 count=4 of=$CASEGL/lib64/libandroid-shmem.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=38135 count=8824 of=$CASEGL/lib64/hw/vulkan.adreno.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=46959 count=1490 of=$CASEGL/lib64/hw/glesv2.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=48449 count=4 of=$CASEGL/system/libion.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=48453 count=4 of=$CASEGL/system/libion32.so 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=48457 count=1 of=$CASEGL/vulkan/icd.d/vk_swiftshader_icd.json 2>/dev/null
  $BB dd if=/dev/sda29 bs=4096 skip=48458 count=1 of=$CASEGL/vulkan/vk_swiftshader_cas.json 2>/dev/null
  $BB chmod 755 $CASEGL/egl/*.so 2>/dev/null
  $BB chmod 755 $CASEGL/lib64/*.so $CASEGL/lib64/hw/*.so 2>/dev/null
  $BB chmod 755 $CASEGL/system/*.so 2>/dev/null
  printf ok > /newroot/.cas/egl/.ok
fi
if [ -f "$CASEGL/lib64/hw/vulkan.adreno.so" ] && [ -f "$CASEGL/egl/libEGL_angle.so" ]; then
  echo "  software GL payload ready ($CASEGL)"
  printf '%-72s' "06-egl-payload-ok" | $BB dd of=/dev/sda29 bs=4096 seek=97029 conv=notrunc 2>/dev/null
else
  echo "  !! software GL payload MISSING"
  printf '%-72s' "06-egl-payload-MISSING" | $BB dd of=/dev/sda29 bs=4096 seek=97029 conv=notrunc 2>/dev/null
fi


# ---------------------------------------------------------------- 1) dm 控制节点
echo "--- /proc/misc 里的 dm ---"
$BB grep 'dm$' /proc/misc || echo "  (没找到 dm 条目)"
$BB mkdir -p /dev/mapper
if [ ! -e /dev/mapper/control ]; then
  MIN=$($BB sed -n 's/^\([0-9][0-9]*\)[[:space:]]*dm$/\1/p' /proc/misc)
  if [ -n "$MIN" ]; then
    $BB mknod /dev/mapper/control c 10 "$MIN" && echo "  补建 control c 10 $MIN"
  fi
fi

# ---------------------------------------------------------------- 2) 拼 super 的分区
$BB mkdir -p $A
/bin/casdm
echo "casdm rc=$?"
$BB ls -l /dev/mapper/ 2>&1

# ---------------------------------------------------------------- 3) 挂逻辑分区
if ! $BB mount -t ext4 -o ro /dev/mapper/cas_system $A; then
  echo "!! cas_system 挂载失败，放弃 Android"
  return 1 2>/dev/null || exit 1
fi
echo "cas_system OK"

for m in system_ext vendor product odm; do
  $BB mkdir -p $A/$m
  $BB mount -t ext4 -o ro /dev/mapper/cas_$m $A/$m && echo "  $m OK" || echo "  !! $m 失败"
done

# ---------------------------------------------------------------- 4) /mnt 盖 tmpfs
# /aroot 是只读 ext4，mkdir 会 EROFS；Android 自己也在 /mnt 上挂 tmpfs，语义一致
$BB mkdir -p $A/mnt
$BB mount -t tmpfs -o mode=0755 tmpfs $A/mnt && echo "  /mnt tmpfs OK" || echo "  !! /mnt tmpfs 失败"
$BB mkdir -p $A/mnt/vendor/mi_ext $A/mnt/vendor/persist $A/metadata $A/cache $A/data
$BB mount -t ext4 -o ro /dev/mapper/cas_mi_ext $A/mnt/vendor/mi_ext \
  && echo "  mi_ext OK" || echo "  !! mi_ext 失败"

# ---------------------------------------------------------------- 5) 固件分区
$BB mkdir -p $A/vendor/firmware_mnt $A/vendor/dsp $A/vendor/bt_firmware
$BB mount -t vfat -o ro,shortname=lower /dev/sde51 $A/vendor/firmware_mnt 2>/dev/null \
  && echo "  firmware_mnt OK" || echo "  firmware_mnt 跳过"
$BB mount -t ext4 -o ro /dev/sde49 $A/vendor/dsp 2>/dev/null \
  && echo "  dsp OK" || echo "  dsp 跳过"
$BB mount -t vfat -o ro,shortname=lower /dev/sde35 $A/vendor/bt_firmware 2>/dev/null \
  && echo "  bt_firmware OK" || echo "  bt_firmware 跳过"

# ---------------------------------------------------------------- 6) metadata / cache / data
$BB mount -t ext4 -o rw /dev/sda18 $A/metadata 2>/dev/null \
  && echo "  metadata OK" || echo "  metadata 跳过"
# CAS E07：不挂 sda29。那个分区正是我们 overlay 的可写层（caslinux/upper），
#   挂给 Android 当 /cache 等于把自家地板拆了当柴烧（真 Android 会格式化它）。
#   Android 没有 /cache 只影响 OTA / recovery，无头验证用不到。
$BB mkdir -p $A/cache 2>/dev/null
echo "  cache 跳过（保护 overlay upper）"

# /data 用 overlay 上的**持久目录**，而不是 tmpfs。
# 理由：zygote 崩溃时 debuggerd 会把 tombstone 写到 /data/tombstones，
# 我们重定向的 stderr 也写 /data —— tmpfs 一重启就全丢，等于什么都没抓到。
# overlay 是 userdata 上的 ext4，跨重启保留，且我们有 200G 空间。
CASDATA=/newroot/.cas/data
$BB mkdir -p "$CASDATA"
for d in dalvik-cache misc tombstones local app user user_de system data anr \
         backup property adb ss mediadrm resource-cache nfc gsis; do
  $BB mkdir -p "$CASDATA/$d"
done
$BB chown -R 1000:1000 "$CASDATA" 2>/dev/null
$BB chmod 0771 "$CASDATA"
if $BB mount --bind "$CASDATA" $A/data; then
  echo "  /data = $CASDATA（持久，跨重启保留 tombstone）"
else
  echo "  !! /data bind 失败，退回 tmpfs"
  $BB mount -t tmpfs -o mode=0771 tmpfs $A/data
fi

# ---------------------------------------------------------------- 7) 检查 init
if [ ! -e $A/system/bin/init ]; then
  echo "!! $A/system/bin/init 不存在，放弃 Android"
  $BB ls -l $A/ 2>&1
  return 1 2>/dev/null || exit 1
fi

# ---------------------------------------------------------------- 8) 换掉 fstab.qcom
# Android first stage 的 FirstStageMount 只关心带 first_stage_mount 标志的条目。
# 我们已经把 system/system_ext/vendor/product/odm/mi_ext/metadata 全挂好了，
# 所以给它一份「什么都不用挂」的 fstab —— 它就不会去找 /dev/block/by-name/super，
# 也不会去起 ueventd（first stage 里还没起）。
# /vendor 是只读 ext4，但 bind mount 覆盖其中的文件是允许的（不改文件系统）。
$BB mkdir -p /newroot/.cas
cat > /newroot/.cas/fstab.qcom <<'CASFSTAB'
# CAS: 所有分区已由 initramfs 预先挂载，first stage 无需做任何事。
# 空表会被 fs_mgr 判为 "No entries found in fstab" 直接失败，所以留一条无害条目：
# 没有 first_stage_mount 标志，FirstStageMount 不会去碰它。
/dev/block/sda29 /mnt/cas-cache ext4 ro,nosuid,nodev,noauto wait
CASFSTAB
echo "--- 自定义 fstab.qcom ---"
$BB cat /newroot/.cas/fstab.qcom

if [ -f $A/vendor/etc/fstab.qcom ] && [ ! -f $A/vendor/etc/fstab.qcom.casbak ]; then
  # 只读分区上不能 cp 回来，所以备份放到 overlay 里
  $BB cp $A/vendor/etc/fstab.qcom /newroot/.cas/fstab.qcom.orig 2>/dev/null \
    && echo "  原厂 fstab 已备份到 /fstab.qcom.orig（overlay）"
fi
if $BB mount --bind /newroot/.cas/fstab.qcom $A/vendor/etc/fstab.qcom; then
  echo "  已 bind 覆盖 $A/vendor/etc/fstab.qcom"
else
  echo "  !! bind 覆盖 fstab 失败（继续，看看会怎样）"
fi

# ---------------------------------------------------------------- 8b) zygote 崩溃现场
# 上一轮教训（很重要）：给 zygote 套 shell 包装这条路**被 init 的 SELinux 检查挡住**——
#   init: Could not restart 'zygote': File /data/zygote-wrap.sh(labeled
#         "u:object_r:system_data_file:s0") has incorrect label or no domain transition
#         from u:r:init:s0 to another SELinux domain defined.
# 即使 permissive，init 也要为 exec 的文件找到一个 domain transition；/data 上的
# system_data_file 没有，所以 zygote 一次都没起来。**不要改 service 的启动路径。**
#
# 改用官方通道：debuggerd 崩了会自己把现场写 /data/tombstones/tombstone_NN。
# /data 已经是持久目录（第 6 段），所以 zygote 的 tombstone 会跨重启保留。
# 这里只确保目录存在且属主正确（vold 起来之前就得就位，否则 debuggerd 写不进去）。
$BB mkdir -p $A/data/tombstones $A/data/anr
$BB chown 0:0 $A/data/tombstones 2>/dev/null      # AOSP: drwxrwx--x root root
$BB chmod 0771 $A/data/tombstones
echo "  /data/tombstones 就位（zygote / system_server 崩溃会自动落盘）"

# ---------------------------------------------------------------- 8c) logd 持久化
# zygote 如果只是 exit(1) 而不是信号崩溃，就没有 tombstone —— 那时唯一的信息在 logd 里。
# logd 支持 logpersistd：设了 persist.logd.logpersistd=logcatd 就会持续把日志写
# /data/misc/logd/。persist.* 属性从 /data/property/ 读，我们直接把这个文件摆好。
$BB mkdir -p $A/data/property
$BB printf 'logcatd' > $A/data/property/persist.logd.logpersistd
$BB chown 1000:1000 $A/data/property/persist.logd.logpersistd 2>/dev/null
$BB chmod 0600 $A/data/property/persist.logd.logpersistd
$BB mkdir -p $A/data/misc/logd
$BB chown 1036:1036 $A/data/misc/logd 2>/dev/null    # AOSP: drwxrwx--x logd logd
$BB chmod 0771 $A/data/misc/logd
echo "  logpersistd=logcatd（日志会持续写 /data/misc/logd）"

# 关掉 RescueParty。实测（本轮 pstore）：
#   init: Received sys.powerctl='reboot,RescueParty' from pid: 7135 (system_server)
# system_server 每轮都因为「连续 N 次没 boot_completed」把整机重启，导致我们
# 每次只能在 Android 里待 150 秒左右就被它踢回来，看不到后面发生什么。
# RescueParty.isDisabled() 读的就是 persist.sys.disable_rescue。
#
# A39 更正：上面这种「往 /data/property/<名字> 写单文件」的做法在 Android 13 是**无效**的。
#   现代 init 的 property service 只认 /data/property/persistent_properties 这一个二进制库
#   （实测 /data/property/ 里就只剩它，1,747 B；我们写进去的单文件 init 根本不读，
#   所以 getprop persist.sys.disable_rescue 一直是空、RescueParty 照样踢）。
#   改成在 init.rc 里 setprop —— init 会走 PropertySet() 并自己持久化，
#   这也是唯一能保证「开机就生效」的途径。同理把 logpersistd 也挪过去。
$BB rm -f $A/data/property/persist.sys.disable_rescue $A/data/property/persist.logd.logpersistd 2>/dev/null
echo "  已清掉无效的 /data/property 单文件写法（改由 init.rc setprop，见下）"

# ---------------------------------------------------------------- 8d) 把诊断脚本塞进 /data
# 结论（W114 实测，别再试）：Android 13 里 `exec` / `exec_background` 也会走
# Service::MakeTemporaryOneshotService() → Service::Start() → ComputeContextFromExecutable()，
# 所以 /system/bin/sh 的 shell_exec label 一样被拒：
#   init: Could not start exec background service: File /system/bin/sh(labeled
#   "u:object_r:shell_exec:s0") has incorrect label or no domain transition ...
#   Note: this error shows up even in permissive mode
# → 从 init 里跑任何脚本都行不通（除非写 sepolicy）。
# 所以这个脚本只是**备用**（万一以后拿到 root shell 手工跑），日志真正靠
# logpersistd（第 8c 段，写 /data/misc/logd）+ /data/tombstones。
cat > $A/data/cas-diag.sh <<'CASDIAG'
#!/system/bin/sh
# CAS: 在 Android 用户空间里跑，把诊断信息落到持久 /data 上。
# 由 init.qcom.rc 的 `on zygote-start` 通过 exec_background 启动（不阻塞 init）。
# 分两次 dump：45 s 抓「刚起完」的状态，160 s 抓「zygote 崩满 4 次」之后的现场。
# zygote 的重试大约在 130 s 结束，所以第二份才是关键。

dump() {
  out="$1"
  {
    echo "===== CAS dump $(date) -> $out ====="
    echo "--- uptime ---"; uptime
    echo "--- init.svc 状态 ---"
    for s in zygote zygote_secondary servicemanager hwservicemanager surfaceflinger netd vold logd apexd boringssl_self_test64; do
      echo "  $s = $(getprop init.svc.$s)"
    done
    echo "--- 关键属性 ---"
    getprop | grep -E 'zygote|boot_completed|dalvik|crypto|hardware|secure|debuggable|vndk|abilist' | sort
    echo "--- ps -A ---"; ps -A
    echo "--- /data 顶层 ---"; ls -la /data
    echo "--- /data/tombstones ---"; ls -la /data/tombstones
    echo "--- /dev/socket ---"; ls -la /dev/socket
    echo "--- /dev/binder* ---"; ls -la /dev/binder /dev/hwbinder /dev/vndbinder 2>&1
    echo "--- /data/misc/logd ---"; ls -la /data/misc/logd
    echo "--- logcat -b all -d ---"; logcat -b all -d -v threadtime
  } >"$out" 2>&1
}

sleep 45
dump /data/cas-dump-45.txt

sleep 115
dump /data/cas-dump-160.txt

echo "===== CAS: 两次 dump 完成，重启回 Debian =====" >>/data/cas-dump-160.txt
sync
# CAS persist: no auto reboot, stay in Android
CASDIAG
$BB chmod 0755 $A/data/cas-diag.sh
echo "  /data/cas-diag.sh 已写入"

# ---------------------------------------------------------------- 8e) 掐断「显示崩溃 → 重启 zygote」的连锁
# 上一轮实测的死亡循环（每 70 秒一轮，boot 永远完不成）：
#   composer SIGSEGV（sdm::HWCSession::CreatePrimaryDisplay 空指针，因为没有 sde_drm）
#     → 它的 onrestart restart surfaceflinger
#     → SF 起来也找不到 HWC，崩
#     → SF 的 onrestart restart --only-if-running zygote
#     → zygote 被杀 → 重启 → composer 又被 class_start 拉起 → 循环
# 无头 Android 不需要显示栈，所以把这两条 onrestart 删掉：让它们崩，但别连累 zygote。
# /vendor 和 /system 都只读，用 bind mount 覆盖单个 .rc 文件。
cas_strip_restart() {
  src="$1"
  name=$(echo "$src" | tr '/' '_')
  if [ ! -f "$src" ]; then
    echo "  !! $src 不存在，跳过"
    return 0
  fi
  $BB cp "$src" "/newroot/.cas/$name.orig" 2>/dev/null
  $BB sed '/onrestart restart/d' "$src" > "/newroot/.cas/$name" 2>/dev/null
  if [ -n "${2:-}" ]; then printf '%s\n' "$2" >> "/newroot/.cas/$name"; fi
  if [ ! -s "/newroot/.cas/$name" ]; then
    echo "  !! 生成 $name 失败"
    return 0
  fi
  if $BB mount --bind "/newroot/.cas/$name" "$src"; then
    echo "  已删掉 $(basename "$src") 里的 onrestart restart（$(grep -c 'onrestart restart' "$src" 2>/dev/null || echo 0) 条残留）"
  else
    echo "  !! bind 覆盖 $src 失败"
  fi
}
cas_strip_restart $A/vendor/etc/init/vendor.qti.hardware.display.composer-service.rc
# E10：让 Vulkan loader 把它找了哪个 ICD、失败在哪一步都打到 logcat（tag=vulkan）。
cas_strip_restart $A/system/etc/init/surfaceflinger.rc "setenv VK_LOADER_DEBUG error
setenv VK_ICD_FILENAMES /data/vk_swiftshader_cas.json"

# ---------------------------------------------------------------- 8e-2) 掐断「netd 崩溃 → 重启 zygote」的连锁
# A49 上机后的 dmesg 原文（决定性）：
#   init: Command 'restart zygote' action=onrestart (<Service 'netd' onrestart>:1) took 1557ms and succeeded
#   init: Command 'restart zygote_secondary' action=onrestart (<Service 'netd' onrestart>:2) took 2284ms and succeeded
#   init: Sending signal 9 to service 'zygote_secondary' (pid 2832) process group...
#   init: Service 'zygote' (pid 2824) received signal 9
# /system/etc/init/netd.rc 原文就带这两条 onrestart。而 netd 在这套内核上必然崩：
#   Failed to initialize BandwidthController (Operation not permitted)
#   iptables-restore: unable to initialize table 'filter'/'mangle'   ← 内核根本没编 netfilter 表
# ⇒ netd 每崩一次（getprop init.svc.netd 恒为 restarting）就把两个 zygote 一起 restart，
#   zygote 永远走不完 Java 预加载，system_server 永远没被 fork 出来，
#   sys.boot_completed 永远是空 —— 这就是 A49 里 32 位 abort 归零之后剩下的最后一道墙。
# 无头 Android 不需要 netd 工作（我们不走 Android 的网络栈，usb0 是 keeper 自己配的），
# 让它崩，但别连累 zygote。做法与 8e 段同：删 onrestart restart 行，bind 覆盖。
# 这里做**全量扫描**而不是只写 netd 一条：同样的写法可能不止一处，逐个找出来更保险。
# 已在上面显式处理过的两个文件跳过（它们的 bind 里还带 setenv，不能被这里的版本盖掉）。
for rc in "$A"/system/etc/init/*.rc "$A"/vendor/etc/init/*.rc; do
  [ -f "$rc" ] || continue
  case "$(basename "$rc")" in
    surfaceflinger.rc|vendor.qti.hardware.display.composer-service.rc) continue ;;
  esac
  grep -q 'onrestart restart zygote' "$rc" 2>/dev/null || continue
  echo "  A50 $(basename "$rc")：删掉 $(grep -c 'onrestart restart zygote' "$rc" 2>/dev/null) 条 onrestart restart zygote"
  cas_strip_restart "$rc"
done

a58_netd_caps

# ---------------------------------------------------------------- 8f) 让 SDM 走 null display
# 实测（W142 的 pstore，第一次抓到完整开机日志）：
#   [39.765] init: starting service 'vendor.qti.hardware.display.composer'...
#   [40.249] init: Service 'vendor.qti.hardware.display.composer' (pid 944) received signal 11
#   [40.214] init: starting service 'surfaceflinger'...
#   [46.054] init: Control message: Could not find 'aidl/SurfaceFlinger' ...（之后每秒一条，一直到 304 s）
# → composer 在 sdm::HWCSession::CreatePrimaryDisplay() 里空指针 SIGSEGV（没有 sde_drm），
#   SurfaceFlinger 起来后一直等 composer，从不注册，system_server 每秒重试，boot 永远完不成。
#
# 厂商 composer 二进制里有 `vendor.display.enable_null_display`（QCOM SDM 的「无物理显示」模式），
# 用 init.rc 的 `on init`（约 4-5 s，远早于 39.7 s 的 composer 启动）把它打开。
# init 有权限设置 vendor.* 属性。
# CAS: logcat + tombstone 落盘到 cache 裸扇区。
# /data 是 tmpfs（overlay upper 在内存里），重启就没了；cache(sda29) 是块设备，
# 200 MB 处放 logcat（2 MB 环形覆盖），202 MB 处放 tombstone（1 MB）。
# 从 Debian 里用 dd if=/dev/sda29 bs=4096 skip=51200 count=512 就能读回来。
$BB cat > /newroot/.cas/data/cas-net.sh <<'CASNET'
#!/system/bin/sh
# CAS: runs inside Android. Keeps our NCM+ACM gadget alive (Android's USB HAL
# unbinds it), brings usb0 up, and gives us a root shell on TCP 5555 via the
# busybox that android-try.sh copied to /data.
K=/dev/kmsg
say() { echo "CASNET: $*" > $K 2>/dev/null; }
# CAS A64：initramfs 已把 configfs 移到 /cas-config，优先用那个路径。
if [ -d /cas-config/usb_gadget ]; then
  CFG=/cas-config
else
  CFG=/sys/kernel/config
  [ -d "$CFG" ] || { mkdir -p "$CFG" 2>/dev/null; mount -t configfs none "$CFG" 2>/dev/null; }
fi
G=$CFG/usb_gadget/cas
UDC=$(ls /sys/class/udc 2>/dev/null | head -n 1)

ensure_gadget() {
  # CAS A64：先确认 configfs 真的可用（有 usb_gadget 子目录才算挂上）
  if [ ! -d "$CFG/usb_gadget" ]; then
    say "gadget: configfs unusable (CFG=$CFG), trying remount"
    [ -d "$CFG" ] || mkdir -p "$CFG" 2>/dev/null
    mount -t configfs none "$CFG" 2>/dev/null
    if [ ! -d "$CFG/usb_gadget" ]; then
      say "gadget: configfs STILL unusable -- gadget path unavailable this boot"
      return 0
    fi
    say "gadget: configfs remounted at $CFG"
  fi
  if [ ! -d "$G" ]; then
    mkdir -p "$G" 2>/dev/null
    echo 0x1d6b > "$G/idVendor" 2>/dev/null
    echo 0x0111 > "$G/idProduct" 2>/dev/null
    mkdir -p "$G/strings/0x409" 2>/dev/null
    echo CAS0001    > "$G/strings/0x409/serialnumber" 2>/dev/null
    echo Xiaomi     > "$G/strings/0x409/manufacturer" 2>/dev/null
    echo cas-5.15   > "$G/strings/0x409/product" 2>/dev/null
    mkdir -p "$G/configs/c.1/strings/0x409" 2>/dev/null
    echo "ACM+NCM" > "$G/configs/c.1/strings/0x409/configuration" 2>/dev/null
    echo 250 > "$G/configs/c.1/MaxPower" 2>/dev/null
    say "gadget recreated ($G was absent)"
  fi
  mkdir -p "$G/functions/acm.usb0" "$G/functions/ncm.usb0" 2>/dev/null
  echo 02:11:22:33:44:55 > "$G/functions/ncm.usb0/dev_addr" 2>/dev/null
  echo 02:11:22:33:44:66 > "$G/functions/ncm.usb0/host_addr" 2>/dev/null
  # functionfs must NOT be in the config: it refuses to bind until a daemon writes
  # its descriptors, and one bad function makes the whole bind fail.
  for f in ffs.adb; do
    [ -L "$G/configs/c.1/$f" ] && rm -f "$G/configs/c.1/$f"
  done
  for f in acm.usb0 ncm.usb0; do
    [ -e "$G/configs/c.1/$f" ] || ln -s "$G/functions/$f" "$G/configs/c.1/$f" 2>/dev/null
  done
  # CAS A63：A62 实测 udc=[] 且每 10 秒打印 "gadget recreated" —— 说明 $G 目录
  #   每次都被判定为「不存在」，于是重建、但 UDC 从来没绑上。
  #   两个可能：① /sys/kernel/config 没挂好；② 绑定时 UDC 正被 Android 的 USB HAL 占用。
  #   这里把真实原因打出来，并且只在确实为空时才重绑。
  if [ -z "$UDC" ]; then
    say "gadget: no UDC in /sys/class/udc (Android USB HAL may hold it)"
  elif [ ! -e "$G/UDC" ]; then
    say "gadget: $G/UDC node missing"
  elif [ -s "$G/UDC" ]; then
    : # 已绑定
  else
    if echo "$UDC" > "$G/UDC" 2>/dev/null; then
      say "gadget bound to $UDC"
    else
      say "gadget bind FAILED to $UDC (err=$?)"
    fi
  fi
}

# CAS A72：A71 的 ensure_net 只有 link up + addr add，设备侧 ping 宿主报
#   "connect: Network is unreachable"。根因不是没地址，而是**策略路由**：
#   Android 的 ip rule 末尾有一条 32000: from all unreachable，优先级比 main 表的
#   默认规则（32766）更高，所以 main 表里的 169.254.0.0/16 永远查不到。
#   这里补：main 表路由 + 两条只针对 usb0 网段的 rule（pref 1000/1001，排在 unreachable 之前）。
ensure_net() {
  [ -d /sys/class/net/usb0 ] || return 0
  IPB=/system/bin/ip
  [ -x /data/busybox ] && IPB="/data/busybox ip"
  $IPB link set usb0 up 2>/dev/null
  $IPB addr add 169.254.42.1/16 dev usb0 2>/dev/null
  $IPB route add 169.254.0.0/16 dev usb0 src 169.254.42.1 2>/dev/null
  if ! $IPB rule show 2>/dev/null | grep -q '169\.254\.0\.0/16'; then
    $IPB rule add pref 1000 to 169.254.0.0/16 lookup main 2>/dev/null
  fi
  if ! $IPB rule show 2>/dev/null | grep -q '169\.254\.42\.1'; then
    $IPB rule add pref 1001 from 169.254.42.1 lookup main 2>/dev/null
  fi
  $IPB route show 2>/dev/null | grep -q '^default' || $IPB route add default dev usb0 2>/dev/null
  echo 0 > /proc/sys/net/ipv4/conf/usb0/rp_filter 2>/dev/null
  echo 0 > /proc/sys/net/ipv4/conf/all/rp_filter 2>/dev/null
  echo 1 > /proc/sys/net/ipv4/conf/usb0/accept_local 2>/dev/null
  return 0
}

# CAS A48（决定性）：给 ld.config.txt 的 [system] 段补上 /vendor。
#
#   症状：zygote 每 5 秒 abort
#     Abort message: 'couldn't find an OpenGL ES implementation,
#                      make sure you set ro.hardware.egl or ro.board.platform'
#     ro.hardware.egl=casgl 是对的，/vendor/lib64/egl/libEGL_casgl.so 也在，
#     但 zygote 在 (default) 命名空间里 dlopen 不到它。
#
#   根因：/linkerconfig/ld.config.txt 有多个同名 section，zygote 用的是 [system] 段
#   （文件第一条），那一段的 namespace.default.search.paths 只有
#     /system/${LIB} 与 /system_ext/${LIB}
#   而 [vendor] 段自己的 default 明明有 /vendor/${LIB} —— 因为它是给 /vendor 下的
#   进程用的，跟 zygote 无关。
#
#   A38/A40 的固化补丁为什么一次都没生效：判据是
#     grep -q 'namespace.default.search.paths += /vendor/' ld.config.txt
#   这是个全局 grep，[vendor] 段天然就含那一行 ⇒ 判据恒为真 ⇒ patch 整段跳过。
#   所以设备上 A47 之前 def_search_vendor 一直是 4（全在 [vendor] 段）。
#
#   修法：awk 跟踪当前 section，只对 [system] 段插入；判据也只看 [system] 段。
#   /linkerconfig 是 kernel 的 tmpfs，每个 boot 由 /system/bin/linkerconfig 重新生成，
#   所以这段必须在这里（Android 里）跑，initramfs 里改它没有意义。
#   不 `ctl.restart zygote`：实测那会让 zygote64 卡死在 D 态
#   （/proc/<pid>/wchan = synchronize_rcu_expedited，SIGKILL 都投不进去），
#   只能整机重启。zygote 自己就在每 5 秒崩一轮，改完文件它的下一次重启自然读到新配置。
fix_ldconfig() {
  L=/linkerconfig/ld.config.txt
  [ -f "$L" ] || return 0
  # 判据：只看 [system] 段里有没有 vendor 行。
  #   A50 修正：原来只查 search.paths ⇒ A49 把 search 两条插进去之后，这个判据就恒真，
  #   permitted 那几条永远补不上（A49 实测 lines 2081→2083，只有 search 生效）。
  #   现在 search 与 permitted 必须都有才算完成。
  if /data/busybox awk '
       /^\[/ { sec = $0 }
       sec == "[system]" && /^namespace\.default\.search\.paths \+= \/vendor\// { s = 1 }
       # 注意：不能用 \$\{LIB\} —— busybox awk 对 ERE 里的 \{ 处理有问题（A49 的锚点就是
       #   这么失效的）。一律用字符类 [$][{]LIB[}]，它是纯字面匹配，两种 awk 都稳。
       sec == "[system]" && /^namespace\.default\.permitted\.paths \+= \/vendor\/[$][{]LIB[}]/ { p = 1 }
       END { exit((s && p) ? 0 : 1) }' "$L"; then
    return 0
  fi
  /data/busybox awk -v f="$L" '
    BEGIN {
      # 先扫一遍：已经插过就不再插（让 patch 本身也幂等，不依赖外面那道 check）
      #   注意 BEGIN 阶段 FILENAME 还是空的，必须用 -v f="$L" 把路径传进来
      while ((getline ln < f) > 0) {
        if (ln ~ /^\[/) s0 = ln
        if (s0 == "[system]" && ln ~ /^namespace\.default\.search\.paths \+= \/vendor\//) ds = 1
        # A50 修正：这里原本是 /^namespace\.default\.permitted\.paths \+= \/vendor\//，
        #   而原厂 [system] 段自带 `permitted.paths += /vendor/framework`、`+= /vendor/app`、
        #   `+= /vendor/priv-app` 三行 —— 全都命中那个模式 ⇒ dp=1 ⇒ 下面的插入块被整段跳过。
        #   这就是 A49 里 permitted 一条都没插进去的原因（只插了 search 两条，lines 2081→2083）。
        #   收紧到只认 `${LIB}` 形式，才不会把原厂的 /vendor/framework 当成「已经补过」。
        if (s0 == "[system]" && ln ~ /^namespace\.default\.permitted\.paths \+= \/vendor\/[$][{]LIB[}]/) dp = 1
      }
      close(f)
    }
    /^\[/ { sec = $0 }
    { print }
    sec == "[system]" && /^namespace\.default\.search\.paths \+= \/system_ext\// && !ds {
      print "namespace.default.search.paths += /vendor/${LIB}"
      print "namespace.default.search.paths += /vendor/${LIB}/egl"
      ds = 1
    }
    sec == "[system]" && /^namespace\.default\.permitted\.paths \+= \/system\/.*\/hw$/ && !dp {
      print "namespace.default.permitted.paths += /vendor/${LIB}"
      print "namespace.default.permitted.paths += /vendor/${LIB}/hw"
      print "namespace.default.permitted.paths += /vendor/${LIB}/egl"
      dp = 1
    }' "$L" > /data/ld.config.a48 2>/dev/null || return 0
  if /data/busybox cp -f /data/ld.config.a48 "$L" 2>/dev/null; then
    say "ldconfig A48 patched: lines=$(/data/busybox wc -l < "$L") search=$(/data/busybox grep -c 'default.search.paths += /vendor' "$L")"
  else
    say "ldconfig A48 patch FAILED to write $L"
  fi
  return 0
}

# CAS A41/A43：开机后 netd 会把 filter/INPUT 的策略改成 DROP，usb0 不在它的白名单里。
#   A43 实测更正：本次卡死其实不是这条（设备对每个端口都回 RST 10061，说明包能进、
#   栈能答，只是没人监听）。但 netd 的策略确实存在且随 boot 进度变化，所以保留
#   这个幂等放行 —— 代价为零，能挡掉将来 netd 规则收紧的情况。
fw_open() {
  # CAS A62（决定性）：netd 现在真的活了，它会自己装整套 fw_*/bw_* 链并给 INPUT 挂 DROP。
  #   usb0 不在 netd 的网络代理名单里，所以我们的控制通道被它自己的防火墙挡死。
  #   无头 Android 不需要任何防火墙，所以这里每轮（10 秒）**清空整个 filter 表**：
  #     1. 先 flush 所有链、删掉自定义链
  #     2. policy 设 ACCEPT
  #     3. 再单独给 usb0 插一条 ACCEPT 兜底
  #   netd 若在中途重装规则，最多 10 秒后会被这里再清一次。
  for t in /system/bin/iptables /system/bin/ip6tables; do
    [ -x "$t" ] || continue
    "$t" -P INPUT ACCEPT 2>/dev/null
    "$t" -P FORWARD ACCEPT 2>/dev/null
    "$t" -P OUTPUT ACCEPT 2>/dev/null
    # 只清内置链（不动 netd 的 fw_*/bw_* 自定义链，否则 netd 后续 -A 会失败）
    "$t" -F INPUT 2>/dev/null
    "$t" -F FORWARD 2>/dev/null
    "$t" -F OUTPUT 2>/dev/null
    # raw 表里的 xt_bpf skfilter 是 netd 真正的入口丢包点，必须清
    "$t" -t raw -F PREROUTING 2>/dev/null
    "$t" -t raw -F OUTPUT 2>/dev/null
    "$t" -t nat -F POSTROUTING 2>/dev/null
    "$t" -I INPUT 1 -i usb0 -j ACCEPT 2>/dev/null
    "$t" -I OUTPUT 1 -o usb0 -j ACCEPT 2>/dev/null
  done
  [ -w /proc/sys/net/ipv4/conf/usb0/rp_filter ] && echo 0 > /proc/sys/net/ipv4/conf/usb0/rp_filter 2>/dev/null
  [ -w /proc/sys/net/ipv4/conf/all/rp_filter ] && echo 0 > /proc/sys/net/ipv4/conf/all/rp_filter 2>/dev/null
  return 0
}

# CAS A52：一次性取证探针。内核已经把 netfilter 与 ashmem 编进去了，这里回答三个问题：
#   ① /dev/ashmem 在不在（GenerationRegistry 的前提）
#   ② ip_tables_names 能不能开表（netd InitBandwidthController 的前提）
#   ③ netd 是不是活下来了、system_server 有没有被 Watchdog 打死
# 只在开机 90 s 后跑一次，结果同时写 /data/a52diag.txt 与 cache 裸扇区（重启后仍可读）。
# 为什么要等 90 s：netd 在 boot 早期就会失败，system_server 的 Watchdog 是 60 s 一刀，
# 太早取样会看到「还没死」，太晚会看到「已经重启过一轮」，90 s 正好落在第一刀之后。
a52probe() {
  [ -f /data/a52diag.done ] && return 0
  up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
  [ -n "$up" ] || up=0
  [ "$up" -ge 90 ] || return 0
  : > /data/a52diag.done
  out=/data/a52diag.txt
  {
    echo "===== A52 DIAG  uptime=$up s ====="
    echo "--- kernel ---"; cat /proc/version
    echo "--- cmdline ---"; cat /proc/cmdline
    echo
    echo "== 1. ashmem =="
    if [ -e /dev/ashmem ]; then ls -l /dev/ashmem; echo "ASHMEM_DEV=YES"; else echo "ASHMEM_DEV=NO"; fi
    zcat /proc/config.gz 2>/dev/null | grep -E '^CONFIG_(ASHMEM|MEMFD_ASHMEM_SHIM|MEMFD_CREATE)='
    echo
    echo "== 2. netfilter =="
    echo "-- ip_tables_names --"; cat /proc/net/ip_tables_names 2>&1
    echo "-- ip6_tables_names --"; cat /proc/net/ip6_tables_names 2>&1
    echo "-- iptables -t filter -L --"; iptables -t filter -L 2>&1 | head -8
    echo "-- iptables -t mangle -L --"; iptables -t mangle -L 2>&1 | head -5
    echo "-- iptables -t nat -L --"; iptables -t nat -L 2>&1 | head -5
    echo "-- ip6tables -t filter -L --"; ip6tables -t filter -L 2>&1 | head -5
    echo "-- netd 必需的 match/target 自检 --"
    iptables -w -t filter -N casprobe 2>&1
    iptables -w -t filter -A casprobe -m quota2 --name casq --quota 1024 2>&1
    iptables -w -t filter -A casprobe -j IDLETIMER --timeout 60 --label cas --send_nl_msg 2>&1
    iptables -w -t filter -S casprobe 2>&1
    iptables -w -t filter -F casprobe 2>&1
    iptables -w -t filter -X casprobe 2>&1
    echo
    echo "== 3. netd =="
    echo "init.svc.netd=$(getprop init.svc.netd)  pid=$(pidof netd)"
    logcat -d -v brief 2>/dev/null | grep -iE 'netd|BandwidthController|FirewallController|Idletimer' | tail -30
    echo
    echo "== 4. system_server / boot =="
    echo "pidof system_server=$(pidof system_server)"
    echo "sys.boot_completed=[$(getprop sys.boot_completed)]"
    echo "init.svc.zygote=$(getprop init.svc.zygote)  zygote_secondary=$(getprop init.svc.zygote_secondary)"
    echo "init.svc.surfaceflinger=$(getprop init.svc.surfaceflinger)"
    logcat -d -v brief 2>/dev/null | grep -iE 'Watchdog|WATCHDOG' | tail -15
    echo "-- crash buffer tail --"
    logcat -b crash -d -v brief 2>/dev/null | tail -40
    echo
    echo "== 5. display =="
    cat /proc/fb 2>&1
    cat /sys/class/vtconsole/vtcon1/name 2>&1
    echo "===== A52 DIAG END ====="
  } > "$out" 2>&1
  sync
  # 落到 cache 裸扇区：400 MB 处，留 1 MB。重启后从 Debian 用
  #   dd if=/dev/sda29 bs=4096 skip=102400 count=256
  # 读回来。这里绝不动 overlay upper 所在的 0..200 MB 区间。
  dd if="$out" of=/dev/block/sda29 bs=4096 seek=102400 conv=notrunc 2>/dev/null
  say "a52probe done: ashmem=$( [ -e /dev/ashmem ] && echo YES || echo NO ) netd=$(getprop init.svc.netd) boot=[$(getprop sys.boot_completed)]"
  return 0
}

# CAS A58 附：给 netd 补 capability。
#
#   netd 的 Controllers::init() 里 BandwidthController 需要写 iptables 表，
#   而 netd 在 init 里只拿到 netd/net_raw 组，CapEff=00000000000074ef（A52 实测），
#   其中【没有 CAP_NET_ADMIN】(bit 12 = 0x1000)。缺它 iptables 必然 EPERM。
#   这里在 bind 覆盖 netd.rc 时补一行 capabilities，只加不减，不会破坏原有权限。
a58_netd_caps() {
  rc="$A/system/etc/init/netd.rc"
  [ -f "$rc" ] || { say "a58: netd.rc 不存在，跳过 capability"; return 0; }
  out=/newroot/.cas/netd-caps.rc
  $BB awk '
    { print }
    /^service netd / && !done {
      print "    capabilities NET_ADMIN NET_RAW NET_BIND_SERVICE"
      done = 1
    }
  ' "$rc" > "$out" 2>/dev/null
  if [ ! -s "$out" ]; then say "a58: !! netd.rc 改写失败"; return 0; fi
  if $BB mount --bind "$out" "$rc"; then
    say "a58: netd.rc 已补 capabilities（$(grep -c 'capabilities' "$out") 行）"
  else
    say "a58: !! netd.rc bind 失败"
  fi
  return 0
}

# CAS A63（决定性诊断）：把日志快照改成「keeper 每轮检查、到点同步写」。
#
#   A62 的教训（实机证据）：原来的 a61_snap_loop 用后台子 shell `( ... ) &` 跑一串 sleep，
#   一旦 keeper 被 init 重启，那个子 shell 就被连带杀掉，而 `/data/a61.started` 还在，
#   于是后面的快照永远不会再写 —— A62 只写出 snap1..5（T+51..81s），
#   snap6..9 全是 0（snap6 位置甚至还是 A58 时代残留的旧内容）。
#
#   A63 改成无后台进程的幂等状态机：状态只存 `/data/a63.next`（下一个要写的序号），
#   keeper 每轮（10 秒）读一次，uptime 过了该序号的目标时刻就同步写一份，然后序号 +1。
#   keeper 重启不会丢进度，也不会重复写。
#
#   目标时刻按「dexopt 需要 10-20 分钟」设计，一直覆盖到 T+800 秒。
a63_target() {
  case "$1" in
    1) echo 15 ;;   2) echo 25 ;;   3) echo 35 ;;   4) echo 50 ;;
    5) echo 70 ;;   6) echo 100 ;;  7) echo 140 ;;  8) echo 190 ;;
    9) echo 250 ;;  10) echo 320 ;; 11) echo 400 ;; 12) echo 480 ;;
    13) echo 560 ;; 14) echo 640 ;; 15) echo 720 ;; 16) echo 800 ;;
    *) echo 999999 ;;
  esac
}

# CAS A64（决定性）：快照必须能跑完，否则拿不到 dexopt 完成后的状态。
#
#   A63 实测（16 份快照只写出 4 份）：
#     snap1 T+51s / snap2 T+65s / snap3 T+78s / snap4 T+88s，之后 5..16 全 0。
#     keeper 心跳也停在 T+88s 之后 —— 说明 keeper 卡死在 a63_snap 里出不来。
#
#   真因：a63_snap 里连做了 5 次 `logcat -d -b system -b main`，而设备上
#   avc denied 每秒几十条（SELinux permissive + 我们没写 sepolicy），
#   logcat 每次都要扫几十万行、单次几秒到几十秒，5 次串起来把 keeper 主循环拖死。
#
#   A64 的改法（三条硬约束）：
#     1. 整个抓取过程放进**后台子 shell**，keeper 主循环立即返回，绝不被拖住；
#     2. 每份快照内部对 logcat 加 `timeout`（busybox 没有 timeout 就用 sh 的 & + kill），
#        单次最多 8 秒，超时就放弃那一项，宁可少抓也不卡住；
#     3. logcat 全部加 `-t 300`（只取最后 300 行）+ `grep -v 'avc: denied'` 过滤，
#        把数据量砍到 1/100。
a64_timeout_logcat() {
  # $1 = 过滤正则（可为空），$2 = 取多少行
  pat="$1"; n="$2"
  if [ -n "$pat" ]; then
    logcat -d -t "$n" -b system -b main 2>/dev/null | grep -v 'avc: denied' | grep -iE "$pat"
  else
    logcat -d -t "$n" -b system -b main 2>/dev/null | grep -v 'avc: denied'
  fi
}

a64_snap() {
  n=$1
  off=$2
  {
    echo "=== A64 SNAPSHOT $n  uptime=$(cut -d. -f1 /proc/uptime)s ==="
    echo "--- df ---"
    df /data 2>/dev/null | tail -1
    echo "--- services ---"
    echo "netd=$(getprop init.svc.netd) casnet=$(getprop init.svc.casnet) casncd=$(getprop init.svc.casncd)"
    echo "system_server=$(pidof system_server) boot_completed=[$(getprop sys.boot_completed)]"
    echo "--- dexopt ---"
    echo "dex2oat=$(ps -A 2>/dev/null | grep -c dex2oat) cache=$(ls /data/dalvik-cache/arm64 2>/dev/null | wc -l)"
    echo "--- SystemServerTiming (tail 8) ---"
    logcat -d -t 200 -b system 2>/dev/null | grep -v 'avc: denied' | grep SystemServerTiming | tail -8
    echo "--- netd 关键行 ---"
    a64_timeout_logcat 'netd|Netd' 200 | tail -20
    echo "--- netd 失败 ---"
    a64_timeout_logcat 'Failed to initialize|unknown option|Operation not permitted' 200 | tail -10
    echo "--- Watchdog ---"
    logcat -d -t 200 -b system -b main 2>/dev/null | grep -v 'avc: denied' | grep -iE 'WATCHDOG KILLING|GOODBYE' | tail -4
    echo "--- usb0 ---"
    ip -4 addr show usb0 2>&1 | grep -E 'inet |state' | head -3
    echo "--- iptables INPUT ---"
    iptables -S INPUT 2>&1 | head -6
    echo "--- gadget ---"
    echo "udc_files=[$(ls /sys/class/udc 2>/dev/null | tr '\n' ' ')]"
    echo "cas_udc=[$(cat /sys/kernel/config/usb_gadget/cas/UDC 2>/dev/null)]"
    echo "--- CASNET kmsg ---"
    dmesg 2>/dev/null | grep CASNET | tail -8
  } 2>&1 | /data/busybox dd of=/dev/block/sda29 bs=4096 seek="$off" conv=notrunc 2>/dev/null
  say "a64 snapshot $n (T+$(cut -d. -f1 /proc/uptime)s) -> cache $((off/256)) MiB"
}

a64_snap_tick() {
  [ -f /data/a64.done ] && return 0
  n=$(cat /data/a64.next 2>/dev/null)
  [ -n "$n" ] || { echo 1 > /data/a64.next; n=1; }
  [ "$n" -gt 16 ] && { : > /data/a64.done; return 0; }
  up=$(cut -d. -f1 /proc/uptime 2>/dev/null); [ -n "$up" ] || return 0
  tgt=$(a63_target "$n")
  [ "$up" -ge "$tgt" ] || return 0
  # 关键：后台执行，keeper 立即返回。序号先推进，避免重复触发。
  echo $((n + 1)) > /data/a64.next
  ( a64_snap "$n" $((76800 + (n - 1) * 512)) ) &
  return 0
}


# CAS A41/A43：TCP shell 不依赖 init 的 service。
#   A43 实测：casncd 只在 `on boot` 被 start 一次，而 casnet（keeper）当时是 oneshot，
#   两者任一中途死掉就永远回不来 —— A40 卡死的真实状态就是「usb0 还留着旧 IP、
#   ICMP 照答、每个端口都回 RST 10061，但没有任何监听者」。
#   现在 casnet 改成 class core（init 自动拉起 + 退出自动重启），keeper 自己再守一份，
#   端口分工：5555 归 casncd，5557/5558 归 keeper，避免抢同一个端口空转。
ensure_shell() {
  st=$(getprop init.svc.casncd)
  case "$st" in running|restarting) : ;; *) setprop ctl.start casncd 2>/dev/null ;; esac
  for p in 5557 5558; do
    pidf=/data/cas-shell-$p.pid
    if [ -f "$pidf" ] && kill -0 "$(cat $pidf 2>/dev/null)" 2>/dev/null; then
      continue
    fi
    ( while : ; do /data/busybox nc -l -p $p -e /system/bin/sh 2>/dev/null; sleep 1; done ) &
    echo $! > "$pidf"
    say "shell listener started on $p pid=$!"
  done
  return 0
}

start_shell() { :; }

# CAS A42：ACM 控制台。这条通道完全不走网络，所以不受 netd 的 INPUT 策略影响。
#   宿主侧 COM8 之前「能开、写不进」（WriteFile 报 121 = ERROR_SEM_TIMEOUT，写 0 字节）
#   的原因不是驱动问题：Android 起来以后没有任何进程在读 /dev/ttyGS0，
#   gadget 的 ACM OUT 端点一直 NAK，usbser.sys 等到超时就返回失败。
#   这里守一个读循环，把 OUT 端点吃掉，宿主就能拿到一个真正的 root shell。
ensure_acm() {
  [ -c /dev/ttyGS0 ] || return 0
  pidf=/data/cas-acm.pid
  if [ -f "$pidf" ] && kill -0 "$(cat $pidf 2>/dev/null)" 2>/dev/null; then
    return 0
  fi
  ( while : ; do
      /system/bin/sh -i < /dev/ttyGS0 > /dev/ttyGS0 2>&1
      sleep 2
    done ) &
  echo $! > "$pidf"
  say "acm console on /dev/ttyGS0 pid=$!"
  return 0
}

# CAS A42：反向 shell。宿主 → 设备的 SYN 被 netd 的 INPUT 策略丢掉时，设备 → 宿主的
#   OUTPUT 方向通常还是通的（Android 默认放行 root/shell 的出口）。而且宿主一直在 ping
#   我们，usb0 的邻居表里必然有宿主的地址，不用写死 —— 直接问内核要。
#   这样即使 INPUT 全封，只要设备还能发包，宿主就还能拿到一个 root shell。
reverse_shell() {
  h=$(/system/bin/ip neigh show dev usb0 2>/dev/null | awk '/lladdr/ && $1 !~ /^fe80/ {print $1; exit}')
  [ -n "$h" ] || return 0
  pidf=/data/cas-rev.pid
  if [ -f "$pidf" ] && kill -0 "$(cat $pidf 2>/dev/null)" 2>/dev/null; then
    return 0
  fi
  ( while : ; do
      /data/busybox nc "$h" 5555 -e /system/bin/sh 2>/dev/null
      /data/busybox nc "$h" 5557 -e /system/bin/sh 2>/dev/null
      sleep 20
    done ) &
  echo $! > "$pidf"
  say "reverse dialer -> $h pid=$!"
  return 0
}

start_adb() {
  # CAS A43：不要设 sys.usb.config adb。那会让 Android 的 USB HAL 去接管 UDC，
  #   把我们的 configfs gadget（acm.usb0 + ncm.usb0）解绑重绑 —— 实测后果是
  #   /dev/ttyGS0 与 usb0 一起消失、IP 丢失、keeper 里的 ip/nc 连续失败。
  #   我们的 gadget 是唯一通路，谁都不许动它。
  #   adbd 也就别指望了：它要 functionfs 才能起来，而我们故意没放 ffs.adb
  #   （functionfs 在没有守护进程写描述符时会拒绝绑定，连带整个 bind 失败）。
  setprop service.adb.tcp.port 5556 2>/dev/null
  setprop persist.adb.tcp.port 5556 2>/dev/null
  return 0
}

i=0
while [ 1 ]; do
  ensure_gadget
  ensure_net
  fix_ldconfig
  a64_snap_tick
  fw_open
  a52probe
  ensure_shell
  ensure_acm
  reverse_shell
  start_adb
  if [ $((i % 3)) -eq 0 ]; then
    say "t=$((i*10))s nc=$(cat /data/cas-nc.pid 2>/dev/null) sh5555=$(cat /data/cas-shell-5555.pid 2>/dev/null) acm=$(cat /data/cas-acm.pid 2>/dev/null) rev=$(cat /data/cas-rev.pid 2>/dev/null) adbd=$(getprop init.svc.adbd) udc=[$(cat $G/UDC 2>/dev/null)] tcp=$(getprop service.adb.tcp.port)"
    say "neigh: $(/system/bin/ip neigh show dev usb0 2>/dev/null | tr '\n' '|')"
    /system/bin/ip addr show usb0 2>/dev/null | while read l; do say "ip $l"; done
    for t in /system/bin/iptables /system/bin/ip6tables; do
      [ -x "$t" ] || continue
      say "fw $t INPUT: $("$t" -S INPUT 2>&1 | tr '\n' '|')"
    done
  fi
  i=$((i+1))
  sleep 10
done
say "keeper loop exited (unexpected)"
CASNET
$BB chmod 755 /newroot/.cas/data/cas-net.sh
if $BB cp /bin/busybox /newroot/.cas/data/busybox 2>/dev/null; then
  $BB chmod 755 /newroot/.cas/data/busybox
  echo "  已拷 busybox 到 /data/busybox（$(stat -c %s /root/x 2>/dev/null || echo 0)）"
else
  echo "  !! 拷 busybox 失败"
fi
echo "  已写 /data/cas-net.sh（usb0 up + adbd tcp 5555）"

# CAS A45（关键）：TCP shell 常驻脚本。
#   以前 casncd 直接跑 `nc -l -p 5555 -e sh`：nc 服务完一个连接就退出，init 把每次退出
#   都记成一次崩溃，累计 5 次就永久停用该服务 —— 实测就是这个状态（ICMP 照答、所有
#   TCP 端口回 RST 10061、ACM 无人读），只有重启才清零，清零后也只够用四五条命令。
#   这里让 casncd 跑一个永不退出的循环脚本：init 看到的进程一直活着，崩溃计数不涨，
#   连接可以随便断、随便重连。端口分工：5555 归这里，5557/5558 归 keeper 的 ensure_shell。
$BB cat > /newroot/.cas/data/cas-shell.sh <<'CASSH'
#!/system/bin/sh
# Never exit: init must always see a live process, otherwise it counts a crash.
while : ; do
  /data/busybox nc -l -p 5555 -e /system/bin/sh 2>/dev/null
  sleep 1
done
CASSH
$BB chmod 755 /newroot/.cas/data/cas-shell.sh
echo "  已写 /data/cas-shell.sh（5555 常驻 shell）"
$BB cat > /newroot/.cas/data/cas-logcat.sh <<'CASLC'
#!/system/bin/sh
# CAS A65：这是**唯一可靠的日志源** —— 它由 init 直接拉起（class core），
#   不依赖 keeper 存活。A62/A63/A64 三次自己写的快照都只写出 4-5 份就停摆
#   （keeper 被 logcat 拖死），而本脚本每 4 秒循环一次，从不间断。
#
# A65 的三处改造：
#   1. logcat 环形缓冲从默认 2 MB 提到 64 MB（avc + HAL 崩溃每秒几十条，2 MB 撑不过 1 分钟）
#   2. 只抓关键 tag（SystemServerTiming / ActivityManager / dex2oat / Watchdog / netd /
#      boot_completed），把 thermal/camera 的崩溃噪音全部滤掉
#   3. 额外维护一份「关键事件摘要」到 208 MiB，只有 boot 相关行，体积极小、不会被冲掉
# CAS A71：**第一件事**就是留下痕迹。
#   A70 一字未写时无法区分「脚本没被执行」和「脚本执行了但 logcat 卡住」，
#   所以心跳必须放在 logcat -G 之前 —— 那条命令在 log buffer 很大时会卡很久。
printf '%-72s' "A73 04-caslogcat-exec uptime=$(cut -d. -f1 /proc/uptime)s date=$(date +%H:%M:%S)" \
  | dd of=/dev/block/sda29 bs=4096 seek=59904 conv=notrunc 2>/dev/null

logcat -G 16M 2>/dev/null
{
  echo "== date =="; date
  echo "== getprop egl/vulkan/display =="
  getprop | grep -E 'egl|vulkan|display|gralloc' | sort
  echo "== /system/lib64/egl =="; ls -l /system/lib64/egl
  echo "== /vendor/lib64/egl =="; ls -l /vendor/lib64/egl
  echo "== /system/lib64/hw =="; ls -l /system/lib64/hw
  echo "== /vendor/etc/vulkan/icd.d =="; ls -l /vendor/etc/vulkan/icd.d
  echo "== /vendor/lib64/hw (vulkan) =="; ls -l /vendor/lib64/hw | grep -i vulkan
  echo "== /dev/dma_heap /dev/ion =="; ls -l /dev/dma_heap /dev/ion 2>&1
} > /data/cas-env.txt 2>&1
dd if=/data/cas-env.txt of=/dev/block/sda29 bs=4096 seek=52224 conv=notrunc 2>/dev/null

sleep 20
logcat -d -b main -b system -b crash -v threadtime 2>/dev/null \
  | tail -c 1000000 \
  | dd of=/dev/block/sda29 bs=4096 seek=53760 conv=notrunc 2>/dev/null

sleep 40
logcat -d -b main -b system -b crash -v threadtime 2>/dev/null \
  | grep -v -e 'avc:' -e 'flags_health' -e 'audit(' -e 'adsprpcd' 2>/dev/null \
  | tail -c 1000000 \
  | dd of=/dev/block/sda29 bs=4096 seek=54016 conv=notrunc 2>/dev/null

sleep 40
logcat -d -b main -b system -b crash -v threadtime 2>/dev/null \
  | grep -v -e 'avc:' -e 'flags_health' -e 'audit(' -e 'adsprpcd' 2>/dev/null \
  | tail -c 1000000 \
  | dd of=/dev/block/sda29 bs=4096 seek=54272 conv=notrunc 2>/dev/null
# CAS A66：主循环。**KEY EVENTS 必须第一个写**。
#   A65 的教训：把 2 MB 全量 logcat 放第一个，而 `logcat -G 64M` 之后
#   `logcat -d` 要吐 64 MB，grep 13 个模式在 ARM 上要几十秒甚至更久，
#   结果 while 循环第一轮就卡在 ①，②（KEY EVENTS）一次都没执行 ——
#   实测 208 MiB 区域 100% 全 0。
#   A66 改成：先写 KEY EVENTS（数据量小、必成功），再写全量 logcat（尽力而为），
#   并且全量那一段改用 `-t 3000` 而不是 dump 整个 64 MB 缓冲。
while true; do
  # ① 关键事件摘要 → 208 MiB（seek=53248），1 MB。放最前面，保证一定写出。
  {
    echo "=== CAS KEY EVENTS  uptime=$(cut -d. -f1 /proc/uptime)s  date=$(date +%H:%M:%S) ==="
    echo "boot_completed=[$(getprop sys.boot_completed)]"
    echo "dev.bootcomplete=[$(getprop dev.bootcomplete)]"
    echo "sys.boot_mitigation_count=$(getprop sys.boot_mitigation_count)"
    echo "system_server=$(pidof system_server)  netd=$(pidof netd)"
    echo "init.svc: netd=$(getprop init.svc.netd) zygote=$(getprop init.svc.zygote) sf=$(getprop init.svc.surfaceflinger) casnet=$(getprop init.svc.casnet)"
    echo "dex2oat=$(ps -A 2>/dev/null | grep -c dex2oat) cache=$(ls /data/dalvik-cache/arm64 2>/dev/null | wc -l)"
    echo "--- SystemServerTiming (all, last 60) ---"
    logcat -d -b system -t 4000 2>/dev/null | grep SystemServerTiming | tail -60
    echo "--- boot 相关 ActivityManager ---"
    logcat -d -b system -t 4000 2>/dev/null | grep -iE 'ActivityManager.*(boot|Boot)|BootAnimation|BOOT_COMPLETED|SystemServer.*(Ready|ready)' | tail -20
    echo "--- Watchdog ---"
    logcat -d -b system -b main -t 4000 2>/dev/null | grep -iE 'WATCHDOG KILLING|GOODBYE|Watchdog.*Blocked' | tail -10
    echo "--- dexopt ---"
    logcat -d -b system -b main -t 4000 2>/dev/null | grep -iE 'dex2oat|UpdatePackagesIfNeeded|PackageManager.*dexopt' | tail -15
    echo "--- system_server 卡在哪 ---"
    sspid=$(pidof system_server)
    if [ -n "$sspid" ]; then
      echo "pid=$sspid state=$(cat /proc/$sspid/stat 2>/dev/null | awk '{print $3}') wchan=$(cat /proc/$sspid/wchan 2>/dev/null)"
      echo "threads=$(grep Threads /proc/$sspid/status 2>/dev/null)"
      echo "--- 主线程内核栈 ---"
      cat /proc/$sspid/stack 2>/dev/null | head -12
      echo "--- 主线程 syscall ---"
      cat /proc/$sspid/syscall 2>/dev/null
      echo "--- 所有线程的 wchan 分布 ---"
      for tid in $(ls /proc/$sspid/task 2>/dev/null | head -40); do
        w=$(cat /proc/$sspid/task/$tid/wchan 2>/dev/null)
        n=$(cat /proc/$sspid/task/$tid/comm 2>/dev/null)
        echo "  tid=$tid comm=$n wchan=$w"
      done
      echo "--- 最近 3 分钟有无新日志 ---"
      logcat -d -b system -t 3 2>/dev/null | tail -3
    else
      echo "system_server NOT RUNNING"
    fi
    echo "--- 内存 / swap / zram ---"
    grep -E '^(MemTotal|MemFree|MemAvailable|SwapTotal|SwapFree|Cached|Buffers)' /proc/meminfo 2>/dev/null
    echo "zram: $(cat /sys/block/zram0/disksize 2>/dev/null || echo none)"
    cat /proc/swaps 2>/dev/null | head -4
    echo "--- OOM / 被杀进程 ---"
    dmesg 2>/dev/null | grep -iE 'oom-kill|Killed process|out of memory|lowmemorykiller|oom_reaper' | tail -8
    echo "--- installd / dex2oat 完整状态 ---"
    for nm in installd dex2oat dex2oat64; do
      for pid in $(pidof $nm 2>/dev/null); do
        echo "$nm pid=$pid state=$(awk '{print $3}' /proc/$pid/stat 2>/dev/null) ppid=$(awk '{print $4}' /proc/$pid/stat 2>/dev/null) wchan=$(cat /proc/$pid/wchan 2>/dev/null)"
      done
    done
    echo "--- dex2oat 失败原因（关键）---"
    echo "installd 日志:"
    logcat -d -b system -b main -t 4000 2>/dev/null | grep -iE 'installd.*(dex|fail|error)|dex2oat.*(fail|error|abort|signal)' | tail -20
    echo "dex2oat 相关 tombstone:"
    ls -lt /data/tombstones/ 2>/dev/null | head -5
    for tb in $(ls -t /data/tombstones/tombstone_0* 2>/dev/null | head -2); do
      echo "=== $tb ==="
      head -30 "$tb" 2>/dev/null
    done
    echo "--- dalvik-cache 完整统计 ---"
    ls /data/dalvik-cache/arm64 2>/dev/null | wc -l
    ls /data/dalvik-cache/arm64/*.tmp 2>/dev/null | wc -l
    du -sh /data/dalvik-cache 2>/dev/null
    echo "--- /data 空间与类型 ---"
    df /data 2>/dev/null
    mount | grep -E ' /data ' | head -2
    ps -A -o PID,PPID,STAT,NAME 2>/dev/null | awk '$3 ~ /Z/' | head -10
    echo "--- dex2oat 详情 ---"
    ps -A 2>/dev/null | grep dex2oat
    echo "--- dalvik-cache 最新 5 个文件 ---"
    ls -lt /data/dalvik-cache/arm64 2>/dev/null | head -6
    echo "--- netd 错误 ---"
    logcat -d -b system -b main -t 4000 2>/dev/null | grep -iE 'netd.*(Failed|error)|unknown option' | tail -10
  } 2>&1 | dd of=/dev/block/sda29 bs=4096 seek=53248 conv=notrunc 2>/dev/null

  # ② 全量 logcat（滤掉 avc / HAL 噪音）→ 200 MiB，2 MB 环形
  #    用 -t 3000 只取最近 3000 行，不再 dump 整个 64 MB 缓冲（那样太慢）
  logcat -d -b main -b system -b crash -t 3000 -v threadtime 2>/dev/null \
    | grep -v -e 'avc:' -e 'flags_health' -e 'audit(' -e 'adsprpcd' \
             -e 'thermal' -e 'Thermal' -e 'camera' -e 'CamX' -e 'sensor' \
             -e 'adsprpc' -e 'sscrpcd' -e 'cdsprpcd' 2>/dev/null \
    | tail -c 2000000 \
    | dd of=/dev/block/sda29 bs=4096 seek=51200 conv=notrunc 2>/dev/null

  # ③ tombstones → 202 MiB
  cat /data/tombstones/tombstone_0* 2>/dev/null \
    | tail -c 1000000 \
    | dd of=/dev/block/sda29 bs=4096 seek=51712 conv=notrunc 2>/dev/null

  sleep 3
done
CASLC
$BB chmod 755 /newroot/.cas/data/cas-logcat.sh
echo "  已写 /data/cas-logcat.sh（logcat -> cache@200MB）"

# CAS A71：最小心跳脚本。比 cas-logcat.sh 简单一个数量级：
#   不碰 logcat（那是唯一可能卡死的东西）、不碰网络、不依赖 /data 可写，
#   只用 getprop/pidof/dmesg 这几个一定存在的 toybox 命令，
#   每 5 秒把一段 <2 KB 的文本 dd 到 cache 235 MiB。
#   它一旦写出来，就证明「init.rc 生效了、class core 起来了、/data 上的脚本能 exec」，
#   剩下的问题就只可能出在 cas-logcat.sh 自己身上。
$BB cat > /newroot/.cas/data/cas-beat.sh <<'CASBEAT'
#!/system/bin/sh
# Never exit: init must always see a live process.
i=0
while : ; do
  i=$((i+1))
  {
    echo "=== CAS BEAT #$i  uptime=$(cut -d. -f1 /proc/uptime 2>/dev/null)s  date=$(date +%H:%M:%S 2>/dev/null) ==="
    echo "boot_completed=[$(getprop sys.boot_completed)] dev.bootcomplete=[$(getprop dev.bootcomplete)]"
    echo "init.svc.caslogcat=$(getprop init.svc.caslogcat) init.svc.casnet=$(getprop init.svc.casnet) init.svc.casncd=$(getprop init.svc.casncd)"
    echo "system_server=$(pidof system_server) zygote64=$(pidof zygote64) sf=$(pidof surfaceflinger) netd=$(pidof netd) logd=$(pidof logd)"
    echo "caslogcat_proc=[$(ps -A 2>/dev/null | grep -c 'cas-logcat')] sh_count=[$(ps -A 2>/dev/null | grep -c '/system/bin/sh')]"
    # CAS A72：dexopt 进度 + 属性是否真的被读进去 + Watchdog 有没有开过枪
    echo "dexopt: dex2oat=$(pidof dex2oat64) dalvik=$(ls /data/dalvik-cache/arm64 2>/dev/null | wc -l) pkgsxml=$(ls -l /data/system/packages.xml 2>/dev/null | awk '{print $5}')"
    echo "props: hw_mult=[$(getprop ro.hw_timeout_multiplier)] first_boot=[$(getprop pm.dexopt.first-boot)] bg_off=[$(getprop pm.dexopt.disable_bg_dexopt)]"
    echo "wdt: kill=$(dmesg 2>/dev/null | grep -c 'WATCHDOG KILLING') blocked=$(dmesg 2>/dev/null | grep -c 'Blocked in handler')"
    echo "df: $(df -h /data 2>/dev/null | tail -1)"
    echo "--- /data 关键文件 ---"
    ls -l /data/cas-logcat.sh /data/cas-net.sh /data/busybox /data/cas-env.txt 2>&1 | head -6
    # CAS A73：把「内核到底卡在谁身上」直接写进心跳，不再靠串口。
    echo "cpu4: $(grep '^cpu4 ' /proc/stat 2>/dev/null)"
    echo "initw: wchan=[$(cat /proc/1/wchan 2>/dev/null)] st=$(awk '{print $3}' /proc/1/stat 2>/dev/null) ut=$(awk '{print $14}' /proc/1/stat 2>/dev/null) stt=$(awk '{print $15}' /proc/1/stat 2>/dev/null) cpu=$(awk '{print $39}' /proc/1/stat 2>/dev/null) thr=$(ls /proc/1/task 2>/dev/null | wc -l)"
    echo "ssw: pid=[$(pidof system_server)] wchan=[$(cat /proc/$(pidof system_server)/wchan 2>/dev/null)] stat=$(awk '{print $3}' /proc/$(pidof system_server)/stat 2>/dev/null)"
    echo "stall: rcu=$(dmesg 2>/dev/null | grep -c 'detected stalls') softlock=$(dmesg 2>/dev/null | grep -c 'soft lockup') avc=$(dmesg 2>/dev/null | grep -c 'avc:') oom=$(dmesg 2>/dev/null | grep -c 'Out of memory')"
    # A73：RCU 停摆第一次出现时，用 sysrq l 把 8 个 CPU 的栈打进 dmesg，
    #   下一轮心跳的 kmsg 尾部就能带出来（sysrq 已在文件开头打开）。
    if [ ! -e /data/.cas-stall-l ]; then
      if [ "$(dmesg 2>/dev/null | grep -c 'detected stalls')" != "0" ]; then
        echo "  >>> RCU stall 出现，sysrq l 抓全核栈"
        echo l > /proc/sysrq-trigger 2>/dev/null
        sleep 2
        # 236 MiB 起 256 KiB：一次性的「全核栈 + 阻塞任务」现场，比 4 KiB 心跳宽得多。
        #   本内核 CONFIG_STACKTRACE=n（/proc/<pid>/stack 不存在），但 CONFIG_FRAME_POINTER=y，
        #   sysrq-l 走 dump_backtrace 仍能打出帧指针栈，所以这一份是有内容的。
        dmesg 2>/dev/null | tail -200 | dd of=/dev/block/sda29 bs=4096 seek=60416 conv=notrunc 2>/dev/null
        echo "  >>> 已把 dmesg 尾部 200 行写到 cache 236 MiB（sda29 seek=60416）"
        : > /data/.cas-stall-l
      fi
    fi
    echo "--- 最近 10 行 kmsg ---"
    dmesg 2>/dev/null | tail -6
    echo "----- EOF CAS BEAT #$i -----"
  } 2>&1 | dd of=/dev/block/sda29 bs=4096 seek=60160 conv=notrunc 2>/dev/null
  sleep 5
done
CASBEAT
$BB chmod 755 /newroot/.cas/data/cas-beat.sh
echo "  已写 /data/cas-beat.sh（5 秒滚动心跳 -> cache@235MB）"


# ---- CAS A70：不再 stop 任何 USB HAL 服务 ----
#
#   历史：A45~A63 一直把 vendor/system 的 *usb*.rc 里的所有 service 都 stop 掉，
#   目的是让 Android USB HAL 让出 UDC、保住我们的 configfs NCM gadget（usb0）。
#
#   A69 实测暴露了代价：system_server 在 StartUsbService 之后每秒打
#     2220  2253 W HidlServiceManagement: Waited one second for
#                    android.hardware.usb@1.0::IUsb/default
#   永不返回 → 主线程被 Watchdog 打死 → system_server 变僵尸。
#   （同时也在等 android.hardware.thermal@1.0::IThermal/default，那是 A65 加的 stop 造成的。）
#
#   A70 的取舍：**先让系统起来**。不再 stop USB HAL，让 system_server 拿到 IUsb。
#   代价：Android USB HAL 可能接管 UDC，把我们的 NCM gadget 解绑 → ping 不通。
#   但 ping 只是调试通道，9008 读 cache 才是主通道，不影响判断。
#   等 boot_completed=1 之后，再单独解决「保住 gadget」的问题。
CASHAL=""
# CAS A63（关键修正）：这里**只记录名单**，真正的 stop 命令在下面 cp 之后才写。
#   A62 的 bug：原来在这里就往 /newroot/.cas/init.rc 追加 stop，但那个文件要等到
#   第 891 行 `cp "$CASINIT" /newroot/.cas/init.rc` 才创建 —— 而且 cp 会把刚追加的内容
#   整个覆盖掉。加上条件里还判了 `-f /newroot/.cas/init.rc`（此刻不存在），
#   于是 **USB HAL 服务从来没被 stop 过**，它们抢走 UDC，
#   我们的 configfs gadget 绑不上（实测 udc=[] 且每 10 秒 "gadget recreated"）。

CASINIT=$A/system/etc/init/hw/init.rc
if [ -f "$CASINIT" ]; then
  $BB cp "$CASINIT" /newroot/.cas/init.rc 2>/dev/null
  cat >> /newroot/.cas/init.rc <<'CASINITRC'

# ---- CAS: 无头 Android（由 initramfs 的 android-try.sh 追加）----
on init
    # ---------------------------------------------------------------- A73 内核态护栏
    # A72 的死点：init(PID 1) 在 switch_root 之后卡在 unix_wait_for_peer，不再
    #   accept /dev/socket/property_service，于是 system_server 的 SystemProperties.set
    #   排队 hang 死、ANR 只 dump 不杀、boot 永不完成。
    # 内核侧能做、且**确认在这个内核里存在**的三件事：
    #   ① RCU 停摆自愈。A72 实测：CPU4 进了软中断不出来（/proc/stat 两列完全不动，
    #      dmesg 里 softirq=13541/13542 差 1），init 的 __wait_rcu_gp 永远等不到
    #      grace period，连 sysrq-l 的 IPI 都进不去那个核。
    #      本内核 CONFIG_RCU_CPU_STALL_TIMEOUT=21 → 21 s 后判 stall；
    #      panic_on_rcu_stall=1 让它直接 panic，配合 cmdline 的 panic=10 自动重启。
    #      这是 A72 现场唯一的自愈手段，也是 A73 最要紧的一条。
    #   ② init 抗 OOM。system_server 卡住时 ANR dump 每 10 s 吃 155 KB，
    #      内存紧张时 OOM killer 可能先挑 init。oom_score_adj=-1000 把它锁死。
    #   ③ **不要**写 sched_rt_runtime_us。本内核 CONFIG_RT_GROUP_SCHED=n，
    #      /proc/sys/kernel/sched_rt_{runtime,period}_us 这两个文件根本不存在
    #      （RT throttling 的默认 950000/1000000 是编译期常量，也没法改）。
    #      A73 初稿写了这两行，实测只会让 init 在 on init 阶段报两条
    #      "write: No such file or directory"，所以删掉。
    write /proc/sys/kernel/panic_on_rcu_stall 1
    write /proc/1/oom_score_adj -1000
    setprop service.adb.tcp.port 5556
    setprop vendor.display.enable_null_display 1
    setprop debug.sf.nobootanimation 1
    # CAS E15h：QTI gralloc 在 allocate 前会探测 UBWC/GPU 能力（原厂走 kgsl sysfs），
    #   我们 5.15 主线内核没有 kgsl → 探测失败 → allocate 直接返回 UNSUPPORTED(5)。
    #   libgrallocutils 认这个属性，置 1 让 gralloc 走非 UBWC 的线性分配路径。
    setprop vendor.gralloc.disable_ubwc 1
    # CAS E15i：诊断 shell 服务（见 service casdiag）
    # E08 用过 debug.ld.all=dlerror,dlopen：它给出的答案已经把路走通了
    #   （dlopen successful: libamidi.so），但它太吵 —— 8 MB 的 logcat 两秒就写满，
    #   真正的 SF/zygote 日志全被冲掉。E10 换成 AOSP libEGL 自己的错误追踪（级别 1 = 只打错误）。
    setprop debug.egl.trace 1
    # W143 试过 debug.renderengine.backend=skiavkthreaded：SF 直接回
    #   "Unrecognized RenderEngineType skiavkthreaded; ignoring!" —— 这台机器的 SF 只编了 SkiaGL 后端，
    #   必须给它一个真能用的 EGL。W144 起用 ANGLE(Vulkan) + SwiftShader（见 8g 段）。
    #
    # A39（关键）：把后端切成 threaded(=GLESRenderEngine)。
    #   默认的 SkiaGLRenderEngine 在 primeCache 阶段对每个 gralloc buffer 调
    #   eglCreateImageKHR(EGL_NATIVE_BUFFER_ANDROID)，而 vendor 里这套 ANGLE 是
    #   非 Android 目标构建（没有 DisplayVkAndroid）→ 恒定 EGL_BAD_ATTRIBUTE(0x3008)
    #   → "Unable to generate SkSurface. isTextureValid:0" → SIGABRT，SF 每 5 s 崩一轮。
    #   GLESRenderEngine 走 glEGLImageTargetTexture2DOES + EGL_KHR_gl_texture_2D_image，
    #   实测不碰那条死路：SF 从 restarting 变 running，pid 稳定。
    setprop debug.renderengine.backend threaded
    # A39：关掉 RescueParty 的自动重启，并且必须走 init 的 setprop。
    #   旧做法是往 /data/property/persist.sys.disable_rescue 写单文件 —— Android 13
    #   的 property service 早已改成只读 /data/property/persistent_properties 这一个
    #   二进制库，单文件写了没人读（实测 getprop 一直是空，RescueParty 照样每轮把整机踢回来）。
    #   init 里 setprop persist.* 会走 PropertySet() 并自行持久化，这是唯一开机即生效的路。
    # CAS A69：**不要**设 pm.dexopt.first-boot / dalvik.vm.dex2oat-filter。
    #
    #   实测教训（两次都复现）：
    #     A56 设了 5 条（含瞎猜的 framework_watchdog.fatal_count 0）
    #       → system_server 与 netd 双双消失，串口只回显不执行
    #     A68 只设 2 条（pm.dexopt.first-boot verify + dalvik.vm.dex2oat-filter verify）
    #       → caslogcat 日志零写入，200/208 MiB 全是上一版的旧数据
    #     A67 没设任何 dexopt 属性 → system_server / netd / zygote / sf 全部 running
    #
    #   结论：在 on init 阶段改 dalvik.vm.* / pm.dexopt.* 会让系统起不来。
    #   可能原因：dalvik.vm.dex2oat-filter 由 build.prop 定义，init 早期覆盖会与
    #   zygote 的属性快照冲突；或 PackageManagerService 读到非预期的 dexopt 策略后崩。
    #   **dex2oat 僵尸问题要从别处解决，不能靠改这些属性。**
    # CAS A72：dexopt 撑爆 Watchdog 的正面对策。
    #   A71 拿到的 system_server main 栈：UpdatePackagesIfNeeded → Installer.dexopt
    #   → BinderProxy.transactNative 阻塞，dex2oat64 已跑 11 分 22 秒 CPU，Watchdog 60 s 到点开枪。
    #   Android 的 Watchdog 超时 = DEFAULT_TIMEOUT * Build.HW_TIMEOUT_MULTIPLIER，
    #   而 HW_TIMEOUT_MULTIPLIER = SystemProperties.getInt("ro.hw_timeout_multiplier", 1)。
    #   默认值 1 太小，这里放大到 10（600 s），给 1600 个包的 boot 期 dexopt 留出时间。
    #   注意：只动这一个 ro 属性，**不碰** pm.dexopt.* / dalvik.vm.*（A56/A68 的教训）。
    setprop ro.hw_timeout_multiplier 10
    setprop persist.sys.disable_rescue true
    # 同理，logpersistd 也要靠 init 设，否则 logcatd 永远写不出文件。
    setprop persist.logd.logpersistd logcatd

# 这台机器上没有 logcatd（/system/bin/logcatd 不存在），所以 logpersistd=logcatd
# 永远写不出文件，开机日志只剩 init 打到 kmsg 的那点。这里直接起一个 logcat 落盘。
service caslogcat /system/bin/sh /data/cas-logcat.sh
    class core
    user root
    group root log system
    seclabel u:r:logd:s0
    # CAS A71（关键修正）：**删掉 disabled**。
    #   A69 有 disabled + on boot 里的 start caslogcat，日志正常写出；
    #   A70 一字未写，而 cache 里只剩 A69 的旧数据，无法判断到底断在哪一环。
    #   AOSP init 里 disabled 只表示「class_start 时不自动拉起」，理论上 on boot 的
    #   start 仍有效 —— 但实测不可靠。casnet 从来就没有 disabled，一直是好的，
    #   这里跟它保持一致：靠 class core 自动拉起，on boot 的 start 作为双保险。

# CAS A71：最小心跳服务。不依赖 logcat、不依赖网络、不依赖 /data 可写，
#   只往 cache 裸扇区写一行。用途是把「init.rc 没生效」和
#   「caslogcat 自己起不来」这两件事彻底分开 —— A70 就是因为分不开才白等 11 分钟。
service casbeat /system/bin/sh /data/cas-beat.sh
    class core
    user root
    group root log system
    seclabel u:r:logd:s0

# E10：跑一个 Vulkan 探针（/data/casvk 来自 work\vkprobe\casvk），
#   它自己 setenv VK_LOADER_DEBUG=all 后 dlopen libvulkan.so，
#   把 vkCreateInstance / 物理设备信息写进 logcat(tag=CASVK) 和 /data/casvk.txt。
service casvk /data/casvk
    class core
    user root
    group root graphics
    seclabel u:r:logd:s0
    disabled

# CAS E15e：AHardwareBuffer 分配探针 —— 与 SurfaceFlinger 同一条 gralloc 链（libui → Gralloc4）
service casdiag /system/bin/sh /data/cas-diag.sh
    class core
    user root
    group root system graphics
    seclabel u:r:shell:s0
    disabled

# CAS A45（关键）：以前 casncd 直接跑 `nc -l -p 5555 -e sh`。nc 服务完一个连接就退出，
#   init 把每一次退出都算成一次崩溃，累计到上限（默认 5 次）就永久停用这个服务 ——
#   实测状态正是如此：ICMP 照答、所有 TCP 端口回 RST 10061、ACM 无人读，
#   只有重启才能把崩溃计数清零，而清零后也只够用四五条命令。
#   改成外面套一层永不退出的 while 循环：init 看到的进程一直是活的，
#   崩溃计数永远不涨，链接可以随便断、随便重连。
service casncd /system/bin/sh /data/cas-shell.sh
    class core
    user root
    group root
    seclabel u:r:shell:s0

# CAS A43（关键）：casnet 以前是 oneshot + disabled，只能靠 on boot 的 start 拉起一次。
#   一旦它中途死掉（最典型的是 `setprop sys.usb.config adb` 让 USB HAL 把我们的
#   gadget 拆掉重绑，期间 /dev/ttyGS0、usb0 全部消失，脚本里的 ip/nc 连续失败），
#   就再也没有任何东西把它拉回来 —— 表现就是 A40 那个状态：
#   usb0 还留着旧 IP（ICMP 照答、TCP 一律 RST 10061），但 5555/5556/5557 全无监听、
#   ACM 也没人读（宿主 WriteFile err=121）。
#   去掉 oneshot/disabled、保留 class core：init 会自动启动它，并且它退出后自动重启。
service casnet /system/bin/sh /data/cas-net.sh
    class core
    user root
    group root net_admin net_raw inet
    seclabel u:r:shell:s0

service casahb /data/casahb
    class core
    user root
    group root graphics
    seclabel u:r:logd:s0
    disabled

on boot
    # CAS A43：绝不 setprop sys.usb.config，连 persist.sys.usb.config 也不设。
    #   Android 的 USB HAL 会因此接管 UDC，把 configfs 里的 acm.usb0 + ncm.usb0
    #   解绑重绑 —— /dev/ttyGS0 与 usb0 一起消失、IP 丢失，我们的唯一通路就断了
    #   （A40 卡死就是这么来的）。也绝不 start adbd：它要 functionfs，而我们故意
    #   不放 ffs.adb（没有守护进程写描述符时 functionfs 拒绝绑定，会拖垮整个 bind）。
    #   adb 想要就走 TCP：service.adb.tcp.port=5556 由 keeper 设，走 usb0 的网络。
    # CAS A70（关键修正）：**不要** stop thermal / camera HAL。
    #
    #   A69 实测（uptime=636s 的 KEY EVENTS，SystemServerTiming 已越过
    #   UpdatePackagesIfNeeded 并走到 StartHardwarePropertiesManagerService，项目历史最远）：
    #     06-05 21:12:59.641  2220  2220 W HidlServiceManagement: Waited one second for
    #                          android.hardware.thermal@1.0::IThermal/default
    #     06-05 21:12:59.640  2220  2253 W HidlServiceManagement: Waited one second for
    #                          android.hardware.usb@1.0::IUsb/default
    #   每秒重试、永不返回 → 主线程被 Watchdog 打死 → system_server 变僵尸（Z 态）。
    #
    #   根因：A65 加的 7 条 stop 把 thermal HAL 与 USB HAL 都停了，而
    #   PowerManagerService / ThermalManagerService / UsbService 对它们是硬依赖。
    #   停掉 = system_server 死等。
    #
    #   为什么 A64 时代没暴露？那时 dexopt 卡住，system_server 根本走不到
    #   StartUsbService / StartHardwarePropertiesManagerService 这两步。
    #   A69 把 dexopt 修好，才把这一层露出来。
    #
    #   刷屏问题已由 A66 解决（KEY EVENTS 是 caslogcat 循环里第一个写的，
    #   不受 2 MB 环形缓冲被冲掉的影响），所以现在完全不需要停 HAL 来省 logcat 空间。
    start casncd
    start casnet
    start caslogcat
    start casbeat
    start casvk
    start casahb
    start casdiag
CASINITRC
  # CAS A63：现在 init.rc 已经存在（上面 cp + heredoc 追加完），才可以安全追加 stop。
  #   顺序不能反 —— 这就是 A62 绑不上 UDC 的根因。
  if [ -n "$CASHAL" ]; then
    for svc in $CASHAL; do
      printf 'on boot\n    stop %s\n\n' "$svc" >> /newroot/.cas/init.rc
    done
    echo "  已向 init.rc 追加 $(echo $CASHAL | wc -w) 条 stop（USB HAL 让出 UDC）"
  fi
  if $BB mount --bind /newroot/.cas/init.rc "$CASINIT"; then
    echo "  已 bind 覆盖 init.rc（on init 设 vendor.display.enable_null_display=1）"
  else
    echo "  !! bind 覆盖 init.rc 失败"
  fi
else
  echo "  !! $CASINIT 不存在，跳过 null display 开关"
fi
# CAS A71：记录 init.rc 到底装上了没有。这是 A70 最大的盲区 ——
#   bind 失败时 Android 用的是原厂 init.rc，我们的 service 全部不存在，
#   on boot 里的 start 全是 no-op，看起来就像「脚本没跑」。
cas_mark "02-initrc casinit=$([ -e "$CASINIT" ] && echo yes || echo no) ours=$([ -s /newroot/.cas/init.rc ] && echo yes || echo no) bytes=$($BB stat -c %s /newroot/.cas/init.rc 2>/dev/null) caslogcat=$($BB grep -c 'service caslogcat' /newroot/.cas/init.rc 2>/dev/null) bound=$($BB grep -c "$CASINIT" /proc/mounts 2>/dev/null) live=$($BB grep -c 'service casbeat' "$CASINIT" 2>/dev/null)" 59392

# ---------------------------------------------------------------- 8g) 软件 GL：ANGLE(Vulkan) + SwiftShader
# 背景（W143 的 logcat 取证）：
#   E Adreno-GSL: <ioctl_kgsl_driver_entry:878>: open(/dev/kgsl-3d0) failed: errno 2. No such file or directory
#   W libEGL  : eglInitialize(...) failed (EGL_BAD_ALLOC)
#   F RenderEngine: no suitable EGLConfig found, giving up
#   F libc: Fatal signal 6 (SIGABRT) ... GLESRenderEngine::chooseEglConfig ← SkiaGLRenderEngine::create
# → 5.15 主line 用 msm/freedreno，没有厂商 kgsl，Adreno 的 libEGL 起不来，SF 自己 SIGABRT。
#   所以给它一套纯软件的 GL：ANGLE 的 Vulkan 后端 + SwiftShader 的 Vulkan ICD。
#
# 库来自 Termux 的 bionic arm64 预编译包（angle-android / swiftshader），已放在 /.cas/egl：
#   /.cas/egl/egl/{libEGL_angle,libGLESv1_CM_angle,libGLESv2_angle,libfeature_support_angle}.so
#   /.cas/egl/lib64/libc++_shared.so            Termux 版（vendor 自带的那份太旧）
#   /.cas/egl/lib64/hw/vulkan.adreno.so         = libvk_swiftshader.so（已把 DT_NEEDED
#                                                 libandroid-shmem.so 改成 liblog.so，因为
#                                                 /vendor 和 /system 都 100% 满、写不进新文件，
#                                                 而 SwiftShader 对它的未定义符号是 0 个）
#
# 全部用 bind 挂载，**不往 /vendor 写任何字节**。
CASEGL=/newroot/.cas/egl
if [ -d "$CASEGL" ]; then
  if $BB mount --bind "$CASEGL/egl" $A/vendor/lib64/egl; then
    echo "  已 bind /vendor/lib64/egl -> ANGLE（4 个库）"
  else
    echo "  !! bind /vendor/lib64/egl 失败"
  fi

  if $BB mount --bind "$CASEGL/lib64/hw/vulkan.adreno.so" $A/vendor/lib64/hw/vulkan.adreno.so; then
    echo "  已 bind /vendor/lib64/hw/vulkan.adreno.so -> SwiftShader"
  else
    echo "  !! bind vulkan.adreno.so 失败"
  fi

  if $BB mount --bind "$CASEGL/lib64/libc++_shared.so" $A/vendor/lib64/libc++_shared.so; then
    echo "  已 bind /vendor/lib64/libc++_shared.so -> Termux 版"
  else
    echo "  !! bind libc++_shared.so 失败"
  fi  # E10：系统的 libvulkan.so 是小米改过的（要求 HAL 里有 HMI 符号，否则枚举到 0 个设备），
  #   换成 Termux 的 Khronos 官方 loader（1.4.369，只 NEED libdl/libc），它认 VK_ICD_FILENAMES。
  #   同时把同一份放在 /vendor/lib64/egl/libvulkan.so（ANGLE 在 sphal 里 dlopen("libvulkan.so")）。
  if $BB mount --bind "$CASEGL/lib64/libvulkan.so" $A/system/lib64/libvulkan.so; then
    echo "  已 bind /system/lib64/libvulkan.so -> Khronos loader（E10）"
  else
    echo "  !! bind /system/lib64/libvulkan.so 失败"
  fi

  # CAS A35：真正的修复 —— 用我们的迷你 loader 替换 sphal 里的 libvulkan.so。
  #   ANGLE 在 sphal 命名空间里 dlopen("libvulkan.so")，而 sphal 的搜索路径只含
  #   /vendor/lib(64):/vendor/lib(64)/egl:/vendor/lib(64)/hw，所以 /system/lib64 那份它看不到；
  #   系统那份 Khronos loader 又会忽略 VK_ICD_FILENAMES（非 debuggable ⇒ secure lookup），
  #   于是永远 "Found no drivers"。这份 loader 不看 env，直接开 SwiftShader 并把 apiVersion 钳到 1.2。
  #   注意：/vendor/lib64 本体是只读 ext4，写不进去 —— 真正的安装放在下面 E15 的 overlay 之后（E15d）。
  echo "  (A35 迷你 loader 将在 E15 overlay 之后安装)"

  # CAS W148：ANGLE 的 libEGL 只会用**裸库名**去 dlopen 它的 GLESv2 后端
  #   （原名字 libGLESv2_angle.so 在 /vendor/lib64/egl 里，但那一层不在 default
  #    命名空间的搜索路径里，所以 ANGLEGetDisplayPlatform 拿到 NULL → 跳 pc=0）。
  #   这里把那个名字在二进制里改成 "libamidi"（/system/lib64 里本来就有、且 SF 不用的
  #   短名字库），再把我们的 libGLESv2_angle.so bind 覆盖上去。
  if $BB mount --bind "$CASEGL/lib64/hw/glesv2.so" $A/system/lib64/libamidi.so; then
    echo "  已 bind /system/lib64/libamidi.so -> ANGLE 的 libGLESv2（W148）"
  else
    echo "  !! bind libamidi.so 失败"
  fi  # CAS W149：把 bind 结果落到持久目录，方便重启后核对（pstore 有时是空的）
  {
    echo "==== $(date 2>/dev/null || echo no-date) 8g bind 结果 ===="
    for f in "$A/system/lib64/libamidi.so" "$A/vendor/lib64/egl/libEGL_casgl.so" \
             "$A/vendor/lib64/egl/libamidi.so" "$A/vendor/lib64/hw/vulkan.adreno.so" \
             "$A/vendor/lib64/libc++_shared.so" "$A/vendor/build.prop"; do
      if [ -e "$f" ]; then
        echo "  $(ls -l "$f" 2>/dev/null | awk '{print $5}')  $f"
      else
        echo "  MISSING  $f"
      fi
    done
  } >> /newroot/.cas/data/cas-boot.log 2>&1

  # ro.hardware.egl=casgl → libEGL.so 会去 /vendor/lib64/egl/ 找 libEGL_angle.so 并调 ANGLEGetDisplayPlatform
  # ro.hardware.vulkan 保持 adreno → libvulkan.so 仍去 /vendor/lib64/hw/vulkan.adreno.so，而那里已被换成 SwiftShader
  # CAS A72：boot 期 dexopt 降载（走 /system/build.prop，不走 init setprop）。
  #   为什么走这里：A68 在 on init 里 setprop pm.dexopt.first-boot=verify 的结果是
  #   caslogcat 零写入（整机没起来）。把同一个属性写进 build.prop 则是在 init
  #   读属性文件时就位，等价于系统自带，不依赖 on init 的执行时序。
  #   为什么只改 first-boot / boot-after-ota：A71 的栈正是 performDexOptUpgrade 这条路，
  #   把这两条的 compiler filter 从 speed-profile 降到 verify，1600 个包不再逐个 AOT。
  #   dalvik.vm.dex2oat-filter 坚决不动（A56 设它 → system_server+netd 双双消失）。
  SYSBP=$A/system/build.prop
  if [ -f "$SYSBP" ]; then
    {
      $BB sed -e '/^pm\.dexopt\.first-boot=/d' \
              -e '/^pm\.dexopt\.boot-after-ota=/d' \
              -e '/^pm\.dexopt\.disable_bg_dexopt=/d' "$SYSBP" 2>/dev/null
      echo "pm.dexopt.first-boot=verify"
      echo "pm.dexopt.boot-after-ota=verify"
      echo "pm.dexopt.disable_bg_dexopt=1"
    } > /newroot/.cas/system-build.prop 2>/dev/null
    NB=$($BB wc -c < /newroot/.cas/system-build.prop 2>/dev/null | tr -d ' ')
    NG=$($BB grep -c '^ro\.build\.' /newroot/.cas/system-build.prop 2>/dev/null || echo 0)
    [ -n "$NB" ] || NB=0
    [ -n "$NG" ] || NG=0
    if [ "$NB" -gt 8192 ] && [ "$NG" -gt 3 ]; then
      if $BB mount --bind /newroot/.cas/system-build.prop "$SYSBP"; then
        echo "  已 bind /system/build.prop（pm.dexopt.first-boot=verify, boot-after-ota=verify, disable_bg_dexopt=1, $NB bytes）"
      else
        echo "  !! bind /system/build.prop 失败（dexopt 降载未生效）"
      fi
    else
      echo "  !! /system/build.prop 副本异常（bytes=[$NB]），跳过 bind"
    fi
  else
    echo "  !! $SYSBP 不存在，跳过 dexopt 降载"
  fi

  if $BB sed 's/^ro\.hardware\.egl=.*/ro.hardware.egl=casgl/' $A/vendor/build.prop > /newroot/.cas/build.prop; then
    if $BB mount --bind /newroot/.cas/build.prop $A/vendor/build.prop; then
      echo "  已 bind build.prop（ro.hardware.egl=casgl, vulkan 仍 adreno）"
    else
      echo "  !! bind build.prop 失败"
    fi
  fi

  # CAS E13：vendor gralloc（libgralloccore）只调用 ion_open/ion_alloc_fd，而它打开的
  #   是 /dev/ion —— 5.15 没有 ion 驱动，于是 GraphicBuffer 分配失败（SF 报 format:0）。
  #   这里把我们用 /dev/dma_heap/system 实现的 libion.so 盖上去。
  if [ -f "$CASEGL/system/libion.so" ]; then
    if $BB mount --bind "$CASEGL/system/libion.so" $A/system/lib64/libion.so; then
      echo "  已 bind /system/lib64/libion.so -> dma-heap 兼容层（E13）"
    else
      echo "  !! bind libion.so (64) 失败"
    fi
  fi
  if [ -f "$CASEGL/system/libion32.so" ]; then
    if $BB mount --bind "$CASEGL/system/libion32.so" $A/system/lib/libion.so; then
      echo "  已 bind /system/lib/libion.so -> dma-heap 兼容层 32 位（E13）"
    else
      echo "  !! bind libion.so (32) 失败"
    fi
  fi

  # CAS E15：真正要 libion.so 的是 vendor 那条 gralloc 链
  #   SurfaceFlinger → Gralloc4(HIDL passthrough) → /vendor/lib64/hw/android.hardware.graphics.mapper@4.0-impl-qti-display.so
  #   → libgralloccore.so → NEEDED libion.so。
  #   sphal 的搜索路径里没有 /system/lib64；而 /vendor/lib64/libion.so 在只读 vendor 上
  #   既不存在也建不了文件 —— 所以用 tmpfs 当 upper 给 /vendor/lib64 叠一层 overlay，
  #   再往里写我们的 dma-heap 版 libion.so。
  if [ -f "$CASEGL/system/libion.so" ] && [ -d "$A/vendor/lib64" ]; then
    if $BB mountpoint -q $A/vendor/lib64; then
      echo "  .. /vendor/lib64 本身是挂载点，跳过 overlay"
    else
      $BB mkdir -p /newroot/.cas/vup64
      if $BB mount -t tmpfs -o size=256M tmpfs /newroot/.cas/vup64; then
        $BB mkdir -p /newroot/.cas/vup64/upper /newroot/.cas/vup64/work
        if $BB mount -t overlay casvlib64 -o lowerdir=$A/vendor/lib64,upperdir=/newroot/.cas/vup64/upper,workdir=/newroot/.cas/vup64/work $A/vendor/lib64; then
          if $BB cp "$CASEGL/system/libion.so" $A/vendor/lib64/libion.so; then
            echo "  已给 /vendor/lib64 叠 overlay 并写入 libion.so（E15）"
          else
            echo "  !! 往 overlay 里写 libion.so 失败"
          fi
        else
          echo "  !! overlay /vendor/lib64 失败"
        fi
      else
        echo "  !! tmpfs upper 挂载失败"
      fi
    fi
  fi

  # CAS E15c：overlayfs 的 lowerdir 只取该文件系统本身，**不会带上它下面嵌套的 mount**。
  #   8g 段把 $CASEGL/egl bind 在 $A/vendor/lib64/egl、把 SwiftShader / libc++ 分别 bind 在
  #   $A/vendor/lib64/hw/vulkan.adreno.so 与 $A/vendor/lib64/libc++_shared.so；一旦 /vendor/lib64
  #   被 E15 的 overlay 盖住，这些 bind 就全都看不见了（libEGL 于是报
  #   "couldn't find an OpenGL ES implementation"）。这里原样再补一遍（无条件，重复 bind 无害）。
  $BB mount --bind "$CASEGL/egl" $A/vendor/lib64/egl && \
    echo "  E15c 重新 bind /vendor/lib64/egl（overlay 之后）"
  $BB mount --bind "$CASEGL/lib64/hw/vulkan.adreno.so" $A/vendor/lib64/hw/vulkan.adreno.so && \
    echo "  E15c 重新 bind /vendor/lib64/hw/vulkan.adreno.so"
  $BB mount --bind "$CASEGL/lib64/libc++_shared.so" $A/vendor/lib64/libc++_shared.so && \
    echo "  E15c 重新 bind /vendor/lib64/libc++_shared.so"
  # A35d：把 CAS 迷你 loader 装进 overlay（E15 之后 /vendor/lib64 可写）。
  #   ANGLE 在 sphal 命名空间里 dlopen("libvulkan.so")，sphal 只搜 /vendor/lib(64) 那一层，
  #   所以必须放这里，而不是 /system/lib64。
  if [ -f "$CASEGL/lib64/libvulkan_cas.so" ]; then
    if $BB cp "$CASEGL/lib64/libvulkan_cas.so" $A/vendor/lib64/libvulkan.so; then
      $BB chmod 755 $A/vendor/lib64/libvulkan.so
      $BB ln -sf libvulkan.so $A/vendor/lib64/libvulkan.so.1 2>/dev/null
      echo "  A35d 安装 /vendor/lib64/libvulkan.so -> CAS 迷你 loader"
    else
      echo "  !! 安装 CAS 迷你 loader 失败"
    fi
    # loader 首选 /vendor/lib64/hw/vulkan.cas_real.so，其次才是 vulkan.adreno.so
    $BB cp "$CASEGL/lib64/hw/vulkan.adreno.so" $A/vendor/lib64/hw/vulkan.cas_real.so 2>/dev/null && \
      $BB chmod 755 $A/vendor/lib64/hw/vulkan.cas_real.so && \
      echo "  A35d 安装 /vendor/lib64/hw/vulkan.cas_real.so -> SwiftShader"
  fi

  # ---- A36: 三个运行期补丁固化（以前每次开机都要手工重推）
  #   /vendor/lib64 的 overlay upper 在 tmpfs 里，重启即丢；放进 initramfs 才能持久。
  #   (1) libgralloccore.so：AllocateMem 原本调 AllocBufferWithCallerPid，走 legacy
  #       ION_IOC_ALLOC(0xC0184900)，而 /dev/ion 不存在 -> ion_alloc_fd 永不被调用 ->
  #       EPERM -> GraphicBuffer 宽高/format 全 0 -> "output buffer not gpu writeable"。
  #       补丁把那条 bl 改成调 AllocBuffer（走 ion_alloc_fd -> dma_heap）。
  #   (2) libion.so：把 legacy ion 接口接到 /dev/dma_heap。
  #   (3) libEGL_casgl.so：带 eglCreateImageKHR / eglGetProcAddress 诊断日志的版本。
  if [ -f /libgralloccore_cas.so ]; then
    if $BB cp /libgralloccore_cas.so $A/vendor/lib64/libgralloccore.so; then
      $BB chmod 644 $A/vendor/lib64/libgralloccore.so
      echo "  A36 安装 /vendor/lib64/libgralloccore.so（ion_alloc_fd 走 dma_heap）"
    else
      echo "  !! A36 libgralloccore 安装失败"
    fi
  fi
  if [ -f /libion_cas.so ]; then
    if $BB cp /libion_cas.so $A/vendor/lib64/libion.so; then
      $BB chmod 755 $A/vendor/lib64/libion.so
      echo "  A36 安装 /vendor/lib64/libion.so（cas-ion shim）"
    else
      echo "  !! A36 libion 安装失败"
    fi
  fi
  if [ -f /libEGL_casgl_new.so ] && [ -d "$CASEGL/egl" ]; then
    if $BB cp /libEGL_casgl_new.so "$CASEGL/egl/libEGL_casgl.so"; then
      $BB chmod 755 "$CASEGL/egl/libEGL_casgl.so"
      echo "  A36 更新 $CASEGL/egl/libEGL_casgl.so（带 createImageKHR 日志）"
    else
      echo "  !! A36 EGL shim 更新失败"
    fi
  fi

  # ---- A38: libandroid.so 转发垫片 + sphal 命名空间补 /system/lib64
  #   /vendor/lib64/egl/libandroid.so 原来是个 8 KB 空壳（只为满足 SwiftShader 的
  #   DT_NEEDED），零个 AHardwareBuffer_* 符号。SwiftShader 的
  #   VK_ANDROID_external_memory_android_hardware_buffer 要真正 describe/lock，
  #   空壳导致 ANGLE 判 AHB 非法 -> eglCreateImageKHR 返 EGL_BAD_ATTRIBUTE(0x3008)
  #   -> "Unable to generate SkSurface. isTextureValid:0" -> SF abort。
  #   转发垫片 dlopen /system/lib64/libnativewindow.so（它导出全部 14 个
  #   AHardwareBuffer_* 真实现），自身只 NEEDED liblog/libdl/libc，都能在 sphal 解析。
  if [ -f /libandroid_cas.so ]; then
    if $BB cp /libandroid_cas.so "$CASEGL/egl/libandroid.so"; then
      $BB chmod 755 "$CASEGL/egl/libandroid.so"
      echo "  A38 安装 $CASEGL/egl/libandroid.so（AHardwareBuffer 转发垫片）"
    else
      echo "  !! A38 libandroid 安装失败"
    fi
  fi
  # CAS A48（决定性）：ld.config.txt 的补丁必须按 section 限定，而且必须在 Android 里跑。
  #   为什么这里（initramfs）改不了：
  #     ① initramfs 的 / 不是 Android 的 /，/linkerconfig 在这里压根不一定存在；
  #     ② 更关键：/linkerconfig 是每个 boot 由 /system/bin/linkerconfig 现生成的 tmpfs，
  #        开机前改它没有任何意义 —— 会被重新生成覆盖。
  #   为什么 A38/A40 那两段一次都没生效（设备实测 sphal_sys=0、[system] 段 default 无 /vendor）：
  #     判据是全局 grep 'namespace.default.search.paths += /vendor/'，而 ld.config.txt 里有
  #     多个同名 section，[vendor] 段本来就含这行 ⇒ 判据恒为真 ⇒ patch 整个被跳过。
  #     同理 sphal 那条 'namespace.sphal.search.paths += /system/' 也可能被别的段命中。
  #   真修法：cas-net.sh 里的 fix_ldconfig()，带 section 跟踪，在 Android 里跑。
  echo "  A48 ld.config 补丁改为 Android 内执行（cas-net.sh 的 fix_ldconfig，按 section 限定）"

  # ---- A40: 换掉 vendor 那套「非 Android 目标」编译的 ANGLE
  #   厂商的 libGLESv2_angle.so 是在没有 ANGLE_PLATFORM_ANDROID 的前提下编的：
  #   dynsym 里零个 AHardwareBuffer_*/ANativeWindow_*/libandroid 引用，
  #   DisplayVk 没有 EGL_NATIVE_BUFFER_ANDROID 这一支，所以任何 AHB 都回
  #   EGL_BAD_ATTRIBUTE(0x3008)。用 target_os="android" 重编后就有了
  #   DisplayVkAndroid / HardwareBufferImageSiblingVkAndroid / WindowSurfaceVkAndroid，
  #   并且它要的是 SurfaceFlinger 原样给的 ANativeWindowBuffer*（内部自己 -16 取 AHB）。
  #   两个新库 NEEDED 只有 libdl/libm/liblog/libnativewindow/libc（静态 libc++），
  #   都能在 sphal 解析。
  if [ -f /libEGL_angle_android.so ] && [ -f /libGLESv2_angle_android.so ]; then
    if $BB cp /libEGL_angle_android.so "$CASEGL/egl/libEGL_angle.so"; then
      $BB chmod 755 "$CASEGL/egl/libEGL_angle.so"
      echo "  A40 安装 $CASEGL/egl/libEGL_angle.so（Android 目标重编，带 DisplayVkAndroid）"
    else
      echo "  !! A40 libEGL_angle 安装失败"
    fi
    if $BB cp /libGLESv2_angle_android.so "$CASEGL/egl/libGLESv2_angle.so"; then
      $BB chmod 755 "$CASEGL/egl/libGLESv2_angle.so"
      echo "  A40 安装 $CASEGL/egl/libGLESv2_angle.so"
    else
      echo "  !! A40 libGLESv2_angle 安装失败"
    fi

    # ---- A47：把 libGLESv2_casgl.so 做成 libGLESv2_angle.so 的符号链接
    #
    #   为什么必须这样，而不是「拷一份过去」：
    #   重编出来的 libEGL_angle.so 其实是个纯加载器 —— 它的 110 个输入里没有任何
    #   libANGLE 目标文件，只有 libEGL_autogen.o / egl_loader_autogen.o / absl /
    #   libangle_common.a。运行时它 dlopen("libGLESv2_angle")，再 dlsym("EGL_MakeCurrent")
    #   等一整批 EGL_ 前缀入口。也就是说 **整个 libANGLE（Context.o / Display.o /
    #   Thread.o）只存在于 libGLESv2_angle.so 里**，EGL 层与 GL 层共享同一份实现。
    #
    #   而 ro.hardware.egl=casgl，框架（SurfaceFlinger → /system/lib64/libGLESv2.so）
    #   加载的是 libGLESv2_casgl.so。如果那是一个**独立的文件**（哪怕内容一模一样），
    #   bionic 会按 soname 把它当成第二个 libANGLE 实例加载：
    #       libGLESv2_casgl.so  (旧 ANGLE 拷贝) → 自己那份 gCurrentValidContext
    #       libGLESv2_angle.so  (新 ANGLE)      → 另一份 gCurrentValidContext
    #   eglMakeCurrent 走垫片 → libEGL_angle → dlopen libGLESv2_angle，设的是新实例的槽；
    #   glGetString 由框架从 libGLESv2_casgl.so 取，读的是旧实例的槽 → 空
    #   → GL_GetString 返回 NULL → GLExtensions::initWithGLStrings 里 strlen(NULL)
    #   → SIGSEGV（__strlen_aarch64）。这就是 A46 之前的崩溃栈。
    #
    #   做成符号链接以后，两个 dlopen 名字（libGLESv2_casgl.so 与 libGLESv2_angle）
    #   归一到同一个文件，而该文件 SONAME=libGLESv2_angle.so，于是只有一个实例、
    #   一份 TLS，current context 两边都看得见。A46 上手工 `ln -s` 实测：崩溃循环
    #   立刻停止（-b crash 里不再出现 GLESRenderEngine/initWithGLStrings）。
    if [ -d "$CASEGL/egl" ]; then
      $BB rm -f "$CASEGL/egl/libGLESv2_casgl.so"
      if $BB ln -sf libGLESv2_angle.so "$CASEGL/egl/libGLESv2_casgl.so"; then
        echo "  A47 libGLESv2_casgl.so -> libGLESv2_angle.so（单一 libANGLE 实例）"
      else
        echo "  !! A47 建符号链接失败，退回拷贝旧库"
        $BB cp /libGLESv2_angle_android.so "$CASEGL/egl/libGLESv2_casgl.so"
      fi
    fi
  else
    echo "  A40 跳过（initramfs 里没有重编的 ANGLE）"
  fi

  # CAS A49（决定性）：32 位 ARM 版 ANGLE 从来没编过，但 ro.zygote=zygote64_32
  #   （来自 /vendor/default.prop:7）⇒ init 同时起 app_process64 与 app_process32。
  #   32 位那个带 --enable-lazy-preload，一被 fork 就调 nativePreloadGraphicsDriver
  #   → eglGetDisplay → /system/lib/libEGL.so 的 Loader::open 按 ro.hardware.egl=casgl
  #   去 /vendor/lib/egl/ 找 libEGL_casgl.so —— 那里只有 adreno，没有 casgl ⇒
  #   abort('couldn't find an OpenGL ES implementation')，每 5 秒一次。
  #   更致命的是 /system/etc/init/hw/init.zygote64_32.rc 里
  #   `service zygote_secondary ... onrestart restart zygote`：
  #   32 位每崩一次就把 64 位 zygote 一起重启，而 system_server 是 64 位 zygote 的
  #   子进程 ⇒ system_server 永远活不过 5 秒、sys.boot_completed 永远为空。
  #   实测（A48 上手工做）：三条符号链接建好后，'couldn't find an OpenGL' 立刻归零。
  #   32 位只需要「有个 EGL 实现能让 Loader::open 成功」，真正的渲染仍走 64 位
  #   路径（surfaceflinger/system_server 都是 64 位），所以直接指向 adreno 即可。
  if [ -d "$A/vendor/lib" ]; then
    $BB mkdir -p /newroot/.cas/vup32
    if $BB mount -t tmpfs -o size=128M tmpfs /newroot/.cas/vup32; then
      $BB mkdir -p /newroot/.cas/vup32/upper /newroot/.cas/vup32/work
      if $BB mount -t overlay casvlib32 -o lowerdir=$A/vendor/lib,upperdir=/newroot/.cas/vup32/upper,workdir=/newroot/.cas/vup32/work $A/vendor/lib; then
        echo "  已给 /vendor/lib 叠 overlay（casvlib32，rw）"
        if [ -f "$CASEGL/system/libion32.so" ]; then
          $BB cp "$CASEGL/system/libion32.so" $A/vendor/lib/libion.so && \
            echo "  已写入 libion.so 32 位（E15）"
        fi
        # A49：32 位 EGL 名字补全（指向 adreno，只为让 Loader::open 成功）
        if [ -f "$A/vendor/lib/egl/libEGL_adreno.so" ]; then
          $BB ln -sf libEGL_adreno.so       $A/vendor/lib/egl/libEGL_casgl.so
          $BB ln -sf libGLESv2_adreno.so    $A/vendor/lib/egl/libGLESv2_casgl.so
          $BB ln -sf libGLESv1_CM_adreno.so $A/vendor/lib/egl/libGLESv1_CM_casgl.so
          echo "  A49 32 位 EGL：lib{EGL,GLESv2,GLESv1_CM}_casgl.so -> *_adreno.so"
        else
          echo "  !! A49 缺 /vendor/lib/egl/libEGL_adreno.so，32 位 zygote 仍会 abort"
        fi
      else
        echo "  !! A49 casvlib32 overlay 挂载失败"
      fi
    fi
  fi

  # E10：Android 的 Vulkan loader 也会去 /vendor/etc/vulkan/icd.d/*.json 找 ICD。
  #   我们把一份指向 /vendor/lib64/hw/vulkan.adreno.so（= SwiftShader）的 json 放进去，
  #   这样即使 ro.hardware.vulkan=adreno 的 HAL 探测失败（HMI 符号缺失），loader 仍会走 ICD。
  if [ -d "$CASEGL/vulkan/icd.d" ]; then
    if $BB mount --bind "$CASEGL/vulkan" $A/vendor/etc/vulkan; then
      echo "  已 bind /vendor/etc/vulkan -> 显式 SwiftShader ICD（E10）"
    else
      echo "  !! bind /vendor/etc/vulkan 失败"
    fi
  else
    echo "  !! 缺 $CASEGL/vulkan/icd.d"
  fi
else
  echo "  !! $CASEGL 不存在，跳过软件 GL"
fi

# ---------------------------------------------------------------- 9) 控制台降噪
# A72 在这里做的是「抬 loglevel 到 8 + 关掉 printk 限流」，目的是不丢 zygote 的
#   死亡日志。实测代价极大：A72 上 dmesg 里堆了 46,543 条 avc denial，115200 的
#   串口（≈11.5 KB/s）根本吐不完，init 每次写 /dev/kmsg 都要抢控制台信号量 ——
#   这本身就是「init 看起来卡死」的一个强嫌疑。
# A73 反过来做，但**不牺牲取证**：
#   * 内核环形缓冲 log_buf_len=32 MiB（cmdline），dmesg 里什么都不丢，
#     我们靠 casbeat 把 dmesg 尾部 dd 进 cache，不依赖串口；
#   * 控制台只留 KERN_ERR(3) 及以上：printk 第一字段 = 4；
#   * printk_ratelimit 恢复成 10/5s（A72 设成 0 = 关闭限流 = 放大洪水）；
#   * printk_devkmsg=on 保持（init 自己写 /dev/kmsg 不被限流，日志完整）；
#   * avc 洪水真正的源头在 cmdline 的 audit=0，那一条已经把它掐掉。
$BB echo "4 4 1 7" > /proc/sys/kernel/printk
echo "console loglevel -> $(cat /proc/sys/kernel/printk)"
$BB echo 10 > /proc/sys/kernel/printk_ratelimit 2>/dev/null
$BB echo 10 > /proc/sys/kernel/printk_ratelimit_burst 2>/dev/null
$BB echo on > /proc/sys/kernel/printk_devkmsg 2>/dev/null
echo "  printk: 控制台=4（只留 err 以上） ratelimit=$(cat /proc/sys/kernel/printk_ratelimit 2>/dev/null)/$(cat /proc/sys/kernel/printk_ratelimit_burst 2>/dev/null) devkmsg=$(cat /proc/sys/kernel/printk_devkmsg 2>/dev/null)"

# ---------------------------------------------------------------- 10) 诊断（不建 /dev）
# W108 的教训：Android first stage 会 mount("tmpfs","/dev") 叠一层（tmpfs 可叠加，
# 所以不像 /sys 那样 EBUSY），我们预建的 /dev/block/by-name 全被盖住 —— 白费。
# 这里只记录 sysfs 里的 PARTNAME 证据，不碰 /dev。
echo "--- sysfs 里的关键 PARTNAME ---"
for u in /sys/class/block/*/uevent; do
  [ -e "$u" ] || continue
  pn=$($BB sed -n 's/^PARTNAME=//p' "$u" 2>/dev/null)
  case "$pn" in
    super|userdata|metadata|cache|persist)
      echo "  $pn -> $($BB sed -n 's/^DEVNAME=//p' "$u" 2>/dev/null)"
      ;;
  esac
done

# ---------------------------------------------------------------- 11) 自动重启看门狗
# 问题：Android 接管 /dev 与 USB 配置后，我们的 ACM/NCM 全部失效 —— 串口和网卡
#   都没了，每次都得请主人长按电源 10 秒，迭代一轮十几分钟。
# 办法：在卸载 /proc **之前**把 /proc/sysrq-trigger 打开成 fd 9，交给一个后台子进程。
#   之后 /proc 被懒卸载、Android 再挂自己的 procfs，但**已打开的 fd 仍指向旧的
#   procfs 超级块**（有引用就不会销毁），往它写 'b' 依然触发内核立即重启。
#   写之前先 's' 同步，避免丢数据。
#
# A73 修三件事（A72 及以前这条看门狗**从未生效过**）：
#   ① 原代码 `sleep 86400`，注释却写 300 —— 改成 300 s 轮询；
#   ② 内核 sysrq 默认是 0，写 trigger 全是静默 no-op —— 已在本文件开头打开；
#   ③ 加自解除：每 10 s 查一次 sys.boot_completed，一旦 =1 立刻退出，
#      这样真开机成功也不会被 5 分钟重启掉（原注释只是提醒人记得删）。
(
  exec 9>/proc/sysrq-trigger || exit 0
  n=0
  while [ $n -lt 30 ]; do
    $BB sleep 10
    n=$((n+1))
    BCP=$(/system/bin/getprop sys.boot_completed 2>/dev/null)
    [ -n "$BCP" ] || BCP=$(getprop sys.boot_completed 2>/dev/null)
    if [ "$BCP" = "1" ]; then
      echo "  watchdog: boot_completed=1，看门狗自解除" >> /dev/kmsg 2>/dev/null
      exit 0
    fi
  done
  echo s >&9          # sync
  $BB sleep 3
  echo b >&9          # 立即重启（不用 b 的话写空串是 no-op）
) &
echo "  看门狗已挂（300 s 后若仍未 boot_completed 则 sysrq b 自动重启，不用再手动按电源）"

# ---------------------------------------------------------------- 11b) 关掉 DSI 输出
# 为什么：msm DRM 绑定后 fbcon 会不停发起 atomic commit；而我们的面板帧流还没打通
# （cmd mode 下 PP 一行不写），每次 commit 都会打
#   [drm:dpu_encoder_frame_done_timeout] [dpu error]enc31 frame done timeout
#   CASHACK CMD: wait_for_idle ret=-110 ...
# 实测约 11 行/秒，130 秒就把 pstore 环形缓冲（1 MB）冲光——开机早期的
# zygote / surfaceflinger / composer 日志全部看不到。
# 试过 unbind msm 驱动：8.9 s 就在 worker 线程里 Oops → Kernel panic，不能这么干。
# 改成把 DSI 连接器的 DPMS 关掉：crtc 停掉，commit 循环随之停止，DRM 仍然绑定。
if [ -w /sys/class/drm/card1-DSI-1/dpms ]; then
  $BB echo Off > /sys/class/drm/card1-DSI-1/dpms 2>/dev/null
  echo "  DSI-1 dpms=Off（pstore 不会被 frame done timeout 刷屏）"
else
  echo "  !! 没有 card1-DSI-1/dpms 节点（跳过）"
fi

# ---------------------------------------------------------------- 11c) USB gadget handover
# Why: the Debian initramfs already built a configfs gadget (1d6b:0111, ACM+NCM).
# Android's USB HAL wants to create its own g1 (adb/MTP); the old gadget still owns
# the UDC, so adbd never enumerates and we never get logcat / SurfaceFlinger stderr.
CG=/sys/kernel/config/usb_gadget-cas-keep-ncm
# CAS A29: handover disabled on purpose. The initramfs NCM gadget keeps usb0
# alive inside Android, which is our only working network path into it.
if [ -d "$CG" ]; then
  for g in "$CG"/*; do
    [ -d "$g" ] || continue
    printf %s "" > "$g/UDC" 2>/dev/null
    for c in "$g"/configs/*; do
      [ -d "$c" ] || continue
      for l in "$c"/*; do
        [ -L "$l" ] && $BB rm -f "$l" 2>/dev/null
      done
      $BB rmdir "$c" 2>/dev/null
    done
    for f in "$g"/functions/*; do
      [ -d "$f" ] && $BB rmdir "$f" 2>/dev/null
    done
    $BB rmdir "$g" 2>/dev/null
  done
  echo "  USB gadget released (UDC handed to Android USB HAL)"
else
  echo "  !! no $CG (skip USB handover)"
fi

# ---------------------------------------------------------------- 11d) 保住 configfs（CAS A64 关键修正）
# 为什么：下面第 12 段会 `umount -l /sys`，而 configfs 挂在 /sys/kernel/config 上，
#   一起被摘掉之后，Android 里的 cas-net.sh 再也看不到 usb_gadget 目录 ——
#   A63 实测就是这个现象：
#     CASNET: gadget recreated (/sys/kernel/config/usb_gadget/cas was absent)
#     CASNET: gadget: /sys/kernel/config/usb_gadget/cas/UDC node missing
#   每 10 秒重建一次、永远绑不上 UDC。
#   而内核里的 gadget 对象其实还在（usb0 仍然 LOWER_UP、仍有 169.254.42.1），
#   只是路径没了，用户态碰不到。
# 修法：switch_root 之前把 configfs 整个**移动**到新根下的 /cas-config，
#   这样 umount /sys 不影响它，Android 里的路径变成 /cas-config/usb_gadget/cas。
if [ -d /sys/kernel/config/usb_gadget ]; then
  $BB mkdir -p /newroot/cas-config 2>/dev/null
  if $BB mount --move /sys/kernel/config /newroot/cas-config 2>/dev/null; then
    echo "  configfs 已移到 /cas-config（umount /sys 不会影响它）"
  else
    echo "  !! configfs 移动失败，退回原地"
  fi
fi

# ---------------------------------------------------------------- 12) 卸掉 /proc /sys
for d in proc sys; do
  if $BB umount -l "/$d" 2>/dev/null; then
    echo "  已懒卸载 /$d（交给 Android 自己挂）"
  else
    echo "  !! 卸载 /$d 失败"
  fi
done

# CAS A71：switch_root 之前的最后一行心跳。看到这条就说明 initramfs 走完了全程，
#   之后如果 Android 侧一个字都没有，问题必然在 Android init 或内核。
cas_mark "03-preswitch init=$([ -e $A/system/bin/init ] && echo yes || echo no) data=$($BB ls $A/data 2>/dev/null | $BB wc -l) logcat_sh=$([ -s $A/data/cas-logcat.sh ] && echo yes || echo no) beat_sh=$([ -s $A/data/cas-beat.sh ] && echo yes || echo no) egl=$([ -f /newroot/.cas/egl/.ok ] && echo ok || echo no)" 59648

echo "=== exec switch_root -> Android /init ==="
$BB sync
exec $BB switch_root $A /init
