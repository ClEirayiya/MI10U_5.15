# REFERENCE ONLY: historical script writes block devices and starts unauthenticated root shells.
# The original embedded SSH public key was removed for public release. Do not deploy as-is.
#!/bin/busybox sh
# ============================================================================
# A93 initramfs init —— /data 从 zram 搬到 /dev/sda34 真实闪存
# ============================================================================
# A89 现场铁证（vmsnap 60508..60512）：uptime 110 s → 147 s 之间 MemFree 从
#   2,170,532 kB 掉到 1,173,320 kB，nr_free_pages 从 542,633 掉到 292,765，
#   zram 原始数据 1.06 GB → 1.19 GB。37 秒吃掉 1 GB 物理内存。
# 机理：zram 是纯 RAM 块设备，写进去的每字节（压缩后）永久占内存，没有
#   backing store。Android 首启往 /data 写 1.8 GB → 11.7 GB 内存见底 →
#   ext4 组描述符索引算成负数（4294937181 = -115）→ illegal pblock。
# A89 boot #2 pstore 时间线证明顺序：t=704 sysrq（D 状态），t=729 才第一次
#   EXT4-fs error → ext4 是后果，不是原因。
#
# A93 只改一件事：/data 落 /dev/sda34（start 23068672 / 432,388,056 扇区，
#   ≈206 GiB 真实 userdata），16 GiB ext4（has_journal + metadata_csum），
#   由 29 段 seed90 段表 dd 预烘焙，卷标 casdata90 作幂等判据。
#   原厂 userdata.img 734,323,180 B 在 F:/cas_images_OS1.0.4.0.TJJCNXM_13.0/images/，
#   随时可 fastboot flash userdata 完整还原 —— 风险可逆。
#
# 其余全部沿用 A89：qrtr 三模块、cmdline 校验 97054、pstore 97055/69100、
#   SPMI 97056/69120、五个 vm sysctl 97057、OOM 兜底 97060、tmpfs 补丁源、
#   soc0 注入、overlay upper tmpfs 4G、switch_root。
# 新增面包屑：97061（sda34 头部+卷标+段数）、97062（/data 挂载源）。
# ============================================================================
#   ① cmdline 加 fw_devlink=permissive（A85 定案：geni_i2c 的 dmas=<&gpi_dma1 …> 没有
#      supplier → device_links_check_suppliers() 在 really_probe() 之前返回 -EPROBE_DEFER
#      → geni_i2c_probe 一行都不执行 → A85 的 11 处 CASGENI pr_info 全沉默）。
#      真修法是 CONFIG_QCOM_GPI_DMA 真正编进 Image（A86 已确认 drivers/dma/qcom/gpi.o
#      存在、Image 里 qcom,sm8250-gpi-dma 字符串 = 1）；permissive 只是双保险。
#   ② 内核 spmi-pmic-arb.c 加 CASSPMI 插桩（A84 dmesg 铁证：
#      pmic_arb_wait_for_done: transaction failed (0x3) = DONE|FAILURE ×2，
#      紧跟 qcom-spmi-gpio read 0x4 failed / probe failed -5）。
#      插桩把 ppid / apid / offset / status / owner_ee / wr_ee / irq_ee 全打出来，
#      用来判定是「apid 未映射」还是「owner EE 不是 AP(0)」。
#   ③ DTB 三处修复：gpio-keys 恢复启用（vol-up 走 pm8150_gpios 6、hall 走 tlmm 14）、
#      pon_pwrkey status=okay（pm8150.dtsi 默认 disabled）、ramoops 加 no-map
#      （fs/pstore/ram_core.c 用 ioremap()，arm64 对仍在 direct map 的区域返回 NULL
#        → probe 失败 → /sys/fs/pstore 不出现；这是 A81 起 pstore 一直缺失的候选根因）。
#   ④ 新增 crumb 97054（cmdline + DT 校验）/ 97055（pstore）/ 97056（SPMI 早检）。
# A85: 在 A83（/data = loop ext4 + Android 侧 chcon/bind + libinputreader 补丁）之上加三件事：
#   ① /data 的 backing 从「tmpfs 上的 3 GiB 文件 + losetup」换成 **zram**（RAM 块设备）。
#      A83 现场实据：system_server 停在 UpdatePackagesIfNeeded，第一个 dex2oat64 起来后
#      卡在 D 状态，wchan = wait_on_page_writeback，SystemServer 的 Watchdog 因 dexopt
#      被 pause，boot_completed 永不置位，230 s 后 system_server 消失。
#      loop-over-tmpfs 的写路径是 ext4 → page cache → 回写到 tmpfs 文件，
#      wait_on_page_writeback 正是等这一跳；zram 没有 backing store，这一跳不存在。
#   ② qrtr / qrtr-smd / qrtr-tun 三个模块进 initramfs，switch_root 前 insmod。
#      A83 现场：所有 QMI 家族报 "control socket creation failed - 97"
#      （97 = EAFNOSUPPORT，AF_QIPCRTR=42 无实现）→ vendor HAL 大面积起不来。
#   ③ casprobe 换成 A86 版：除了 Input/EventHub，还会把 **system_server 全线程**
#      与 **D 状态的 dex2oat** 的 wchan/syscall/stack 写进 cache —— A83 缺的就是这份。
#   A83 保留不动：cust/exaid 只读探测、tmpfs overlay upper、补丁源只备料不 chcon。
#
# A83: 在 A82（真 ext4 /data + Android 侧 chcon/bind）之上加两件事：
#   ① 用二进制补丁版 libinputreader.so 把 InputReader 的无限 epoll 变成 1 s 轮询
#      （A82 现场 ANR 原文：Exception FW_SCOUT_HANG / Blocked in monitor
#        com.android.server.input.InputManagerService on ScoutSystemServiceMonitor
#        ← libinputreader.so InputReader::monitor+80 ← nativeMonitor+108；
#        反汇编定案：monitor() 的 condition_variable::wait 只靠 loopOnce() 每轮
#        notify_all 唤醒，而 loopOnce 在 mNextTimeout==INT64_MAX 时把 epoll 超时设成
#        -1（永久阻塞）→ monitor 永不返回 → Scout 判死 system_server。
#        补丁点 0x81f08  mov w22,#-0x1  →  mov w22,#0x3e8，2 字节。）
#   ② 带 casprobe（静态 aarch64 探测器）进 /data，Android 侧跑起来把
#      /dev/input、/proc/bus/input/devices、InputReader/EventHub 线程栈写进 cache。
#   另：DTB 里三份 touchscreen@49 的 compatible 从 st,stmfts5/st,fts 改成
#      st,stmfts（内核 stmfts_of_match 只认这个），见 cas-pin-seg-a83.dtb。
#   A80 现场铁证（dmesg 原文）：
#     sd 0:0:0:0: [sda] tag#22 CDB: opcode=0x2a 2a 08 00 05 e0 00 00 00 01 00
#     blk_update_request: I/O error, dev sda, sector 3080192 op 0x1:(WRITE)
#     Buffer I/O error on dev sda31, logical block 0, lost sync page write
#     EXT4-fs (sda31): I/O error while writing superblock
#     EXT4-fs (sda31): Remounting filesystem read-only
#   3080192(512B) = 385024(GPT 起始 LBA，4096B 逻辑扇区) x 8 → 正是 cust 的第 0 个
#   4096 B 块（ext4 超级块块）。而 mount 显示同一 sda31 超级块被挂了 13 次
#   （/data、/vendor/bin/hw/thermal、/vendor/lib/hw/audio.primary.kona.so、
#   /system/xbin/mqsasd、/data/user/0、/data_mirror/*），一次写失败 → 13 个挂载点
#   同时只读 → init 写不了 persistent property、PM 写不了 packages.xml →
#   用户态 2~5 分钟即死（A77 ~10min、A78 ~30min、A79 ~20min、A80 ~2min）。
#   A81 三条对策：
#     ① overlay upper 与 /data 全落 tmpfs（11.7 GB RAM，取 4 GiB），不碰任何 ext4 可写卷；
#     ② 补丁文件来自 initramfs 自带的 32 MiB tmpfs，用自写 cassetx（裸 syscall，静态
#        aarch64 ELF）打 security.selinux 标签后 bind 到 /vendor 单文件 —— 全程零 ext4；
#     ③ cust(sda31)/exaid(sda30) 只做只读探测（卷标 + 首 16 字节），一个字节都不写。
BB=/bin/busybox
# ---- cas_crumb：面包屑写 cache(sda29) 固定扇区。必须在任何使用点之前定义 ----
cas_crumb() {
  $BB printf '%-72s' "$1" | $BB dd of=/dev/sda29 bs=4096 seek="$2" conv=notrunc 2>/dev/null
}
# A93：先零填一扇区再写 crumb。
#   A87 现场 97054 的 72 字节文案后面跟着上一版残留（"omap=no"），读回来像新字段，
#   判读时差点被误导。dd 只覆盖写入长度，扇区尾部的旧字节不会自动清掉。
cas_zcrumb() {
  $BB dd if=/dev/zero of=/dev/sda29 bs=4096 seek="$2" count=1 conv=notrunc 2>/dev/null
  $BB printf '%-72s' "$1" | $BB dd of=/dev/sda29 bs=4096 seek="$2" conv=notrunc 2>/dev/null
}
$BB mount -t proc     proc /proc
$BB mount -t sysfs    sys  /sys
$BB mount -t devtmpfs dev  /dev 2>/dev/null || $BB mdev -s
$BB mount -t debugfs  debug /sys/kernel/debug 2>/dev/null
$BB mount -t configfs configfs /sys/kernel/config 2>/dev/null

# ==================================================================
# ---- A78 E01：抢救上一轮（A77）留在 cache 里的取证数据 ----
#   背景：A77 在 switch_root 之后约 10 min 用户态死（ping / 5555 / 串口同时消失），
#   Android 侧 cas-logcat.sh 早已把关键证据写进 cache(sda29) 的固定扇区：
#     51200 全量 logcat 2 MB / 51712 tombstones / 52224 cas-env.txt / 53248 KEY EVENTS
#     （system_server 的 state/wchan/stack、dexopt 进度、OOM 行）
#     53760 54016 54272 三段 logcat / 59904 60160 心跳
#   这些扇区是 flash 上的持久数据 —— 但本轮 ats 会重新覆盖它们，
#   所以必须在「任何写 cache 的动作」之前复制出来。三份副本：
#     ① /tmp/rescue                       initramfs 里就能 cat，COM8 直接看
#     ② cache 62000 起（索引 + 逐份）      Android 起来后 dd 就能读，永不丢
#     ③ /data/rescue                      ats 负责拷，switch_root 之后能读
# ==================================================================
RESC=/tmp/rescue
$BB mkdir -p $RESC 2>/dev/null
RSOK=0
for spec in ke:53248:256 lc1:53760:256 lc2:54016:256 lc3:54272:256 \
            full:51200:512 tomb:51712:256 env:52224:1 beat:60160:1 \
            a1:59136:8 a2:59392:8 a3:59648:8 a4:59904:8 crumbs:97024:24; do
  RN=${spec%%:*}
  REST=${spec#*:}
  RSEC=${REST%%:*}
  RCNT=${REST#*:}
  $BB dd if=/dev/sda29 of=$RESC/$RN.bin bs=4096 skip=$RSEC count=$RCNT 2>/dev/null
  SZ=$($BB stat -c %s $RESC/$RN.bin 2>/dev/null)
  if [ -n "$SZ" ] && [ "$SZ" -gt 0 ] 2>/dev/null; then RSOK=$((RSOK+1)); fi
done
# 副本 ②：按索引搬到 cache 62100 起（索引表自己写 62000，每份之间空 1 扇区）
RIDX=/tmp/rescue/index.txt
$BB rm -f $RIDX 2>/dev/null
RSEC2=62100
for f in $RESC/*.bin; do
  [ -f "$f" ] || continue
  RB=$($BB basename "$f" .bin)
  RSZ=$($BB stat -c %s "$f" 2>/dev/null)
  RCN=$((RSZ / 4096))
  [ "$RCN" -gt 0 ] 2>/dev/null || RCN=1
  $BB echo "$RB $RSEC2 $RCN" >> $RIDX
  $BB dd if="$f" of=/dev/sda29 bs=4096 seek=$RSEC2 conv=notrunc 2>/dev/null
  RSEC2=$((RSEC2 + RCN + 1))
done
$BB dd if=$RIDX of=/dev/sda29 bs=4096 seek=62000 conv=notrunc 2>/dev/null
$BB sync
RTOT=$($BB du -sk $RESC 2>/dev/null | $BB cut -f1)
cas_zcrumb "A93 00d-rescue files=$RSOK kb=$RTOT idx@62000" 97036
echo "cas: 抢救 A77 证据 $RSOK 份 / ${RTOT}KB（/tmp/rescue，cache 62000 起）"

# ---- A78 E02：记录设备真实块设备拓扑（决定 /data 能否扩容）----
#   离线一直无法确定两件事：① LUN0 到底多大；② /dev/sda34(userdata) 存不存在。
#   原厂 gpt_main0.bin 里 userdata 长度是 0，但那是打包模板，不代表设备现状
#   （设备实读 GPT 里 userdata 之后还多一个 darwin，说明设备表不是这个模板）。
#   这里把 /proc/partitions + 每块设备容量全写进 cache 60300，任何一次开机都能取回。
PARTS=/tmp/parts.txt
{
  $BB echo "== /proc/partitions =="
  $BB cat /proc/partitions 2>/dev/null
  $BB echo "== /sys/class/block (size 单位 512B) =="
  for bd in /sys/class/block/*; do
    [ -e "$bd/size" ] || continue
    BNM=$($BB basename "$bd")
    BSZ=$($BB cat "$bd/size" 2>/dev/null)
    $BB echo "$BNM size512=$BSZ"
  done
} > $PARTS 2>/dev/null
$BB dd if=$PARTS of=/dev/sda29 bs=4096 seek=60300 conv=notrunc 2>/dev/null
L0=$($BB cat /sys/class/block/sda/size 2>/dev/null)
S30=$($BB cat /sys/class/block/sda30/size 2>/dev/null)
S31=$($BB cat /sys/class/block/sda31/size 2>/dev/null)
S34=$($BB cat /sys/class/block/sda34/size 2>/dev/null)
if [ -b /dev/sda34 ]; then D34=yes; else D34=no; fi
cas_zcrumb "A93 00e-l0=$L0 d34=$D34 s34=$S34 s30=$S30 s31=$S31" 97037
echo "cas: LUN0=$L0 sda34=$D34($S34) sda30=$S30 sda31=$S31（单位 512B 扇区）"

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
  # CAS A30: add adb (functionfs) to the same gadget, so Android's adbd can
  # open it without us having to give up NCM (which is our only network in).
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

# ---- CAS A93: initramfs 阶段不再起 ACM 交互 shell ----
#   A91 现场铁证：宿主 COM8 上两种 prompt 交替出现
#     `/ #`          = initramfs 的 Debian ash（本块起的那一个）
#     `130|:/ #`     = Android 的 /system/bin/sh（cas-net.sh ensure_acm 起的）
#   两个进程同时 `sh -i < /dev/ttyGS0 > /dev/ttyGS0`，输入被瓜分，命令随机掉字。
#   交接标记 /tmp/acm-handover 在 initramfs 的 tmpfs 上，switch_root 之后路径失效，
#   后台 shell 的存活判定也不可靠，所以「交棒」这条路本身就不可靠。
#   A93 的处置：唯一读者 = Android 侧 cas-net.sh 的 ensure_acm（它在 su 域、能跑
#   /system/bin/sh、也能自己重启）。initramfs 侧只把信息写到 tty0 与 /tmp/probe.log，
#   不再抢 ttyGS0。串口换成 UMS 作为主取证通道（见 /data 挂载之后的 UMS 块）。

# ---- CAS A87: qrtr 三模块（QMI 家族的总开关）----
#   A83 现场实据（logcat 原文）：vendor HAL 的 QMI 初始化全部报
#     "control socket creation failed - 97"
#   97 = EAFNOSUPPORT。内核 include/linux/socket.h:220 定义 AF_QIPCRTR=42，
#   但 ack515 的 CONFIG_QRTR=m 且该模块从未编译、从未进 initramfs →
#   socket(AF_QIPCRTR, ...) 直接 EAFNOSUPPORT → sensors / adsprpcd / sscrpcd /
#   qseecomd / per_mgr / tftp_server / dataadpl 等一串 vendor 服务起不来或反复崩。
#   依赖关系：qrtr-smd.ko 与 qrtr-tun.ko 的 depends=qrtr → 必须按此顺序 insmod。
#   打进 initramfs 而不是 /vendor/lib/modules，是因为 /vendor 是只读 dm 分区。
for m in qrtr qrtr-smd qrtr-tun; do
  if [ -f "/$m.ko" ]; then
    if $BB insmod "/$m.ko" 2>/dev/null; then
      echo "  $m.ko 已装载"
    else
      echo "  !! $m.ko insmod 失败（可能已在运行或符号不匹配）"
    fi
  fi
done
QOK=0
# A87 修正：5.15 的 net/qrtr 没有 proc_create（源码 net/qrtr/*.c 零命中），
#   /proc/net/qrtr 恒不存在 → A84 的 qrtr=0 是判据错，不是模块没起来。
#   正确判据是协议表里有 qipcrtr（AF_QIPCRTR=42）。
$BB grep -qi 'qipcrtr' /proc/net/protocols 2>/dev/null && QOK=$((QOK + 1))
[ -d /sys/module/qrtr ] && QOK=$((QOK + 1))
[ -d /sys/module/qrtr_smd ] && QOK=$((QOK + 1))
[ -d /sys/module/qrtr_tun ] && QOK=$((QOK + 1))
cas_zcrumb "A93 01q-qrtr loaded=$QOK/4" 97053

# ---- A86 E03：cmdline / DT 校验（确认 fw_devlink=permissive 与 gpio-keys 真进了运行期）----
FWDL="none"
$BB grep -q 'fw_devlink=permissive' /proc/cmdline 2>/dev/null && FWDL="permissive"
GKEY="no"
[ -e /proc/device-tree/gpio-keys/compatible ] && GKEY="yes"
PWK="no"
[ -e /proc/device-tree/soc@0/spmi@c440000/pmic@0/power-on@800/pwrkey ] && PWK="okay"
# A87 删除 ramoops_nomap 判据：A86 现场 97054 打 ramoops_nomap=no，而 97055 是
#   pstore yes n=2 —— 两者并存证明该断言无效（arm64 上 ramoops 走 ioremap，与
#   no-map 无关），留着只会误导。
THP="default"
$BB grep -q 'transparent_hugepage=never' /proc/cmdline 2>/dev/null && THP="never"
cas_zcrumb "A93 01r-cmdline fw_devlink=$FWDL gpi_keys=$GKEY pwrkey=$PWK thp=$THP" 97054
echo "A93: cmdline fw_devlink=$FWDL gpio-keys=$GKEY pwrkey=$PWK thp=$THP"

# ---- A86 E04：pstore 是否终于出现（ramoops 加了 no-map 的验证点）----
PSD="no"
if [ -d /sys/fs/pstore ]; then
  PSN=$($BB ls /sys/fs/pstore 2>/dev/null | $BB wc -l)
  PSD="yes n=$PSN"
  $BB ls -l /sys/fs/pstore 2>/dev/null | $BB head -6 > /tmp/pstore.txt 2>/dev/null
  $BB dd if=/tmp/pstore.txt of=/dev/sda29 bs=4096 seek=69100 conv=notrunc 2>/dev/null
fi
cas_zcrumb "A93 01s-pstore $PSD" 97055
echo "A93: /sys/fs/pstore -> $PSD"

# ---- A86 E05：SPMI 早检（CASSPMI 插桩输出 + 失败计数）----
SPF=$($BB dmesg 2>/dev/null | $BB grep -ac 'transaction failed' 2>/dev/null)
SPM=$($BB dmesg 2>/dev/null | $BB grep -ac 'CASSPMI' 2>/dev/null)
SPB=$($BB dmesg 2>/dev/null | $BB grep -a 'CASSPMI' 2>/dev/null | $BB head -3 | $BB tr '\n' '|')
cas_zcrumb "A93 01t-spmi fail=$SPF n=$SPM" 97056
echo "A93: SPMI transaction failed=$SPF CASSPMI 行=$SPM"
$BB dmesg 2>/dev/null | $BB grep -a 'CASSPMI' 2>/dev/null | $BB head -40 > /tmp/spmi.txt 2>/dev/null
$BB dd if=/tmp/spmi.txt of=/dev/sda29 bs=4096 seek=69120 conv=notrunc 2>/dev/null
echo "cas: qrtr 模块 $QOK/4（/proc/net/protocols 含 qipcrtr + 3 个 /sys/module 目录）"

# ==================================================================
# ---- A87 E06：内存规整相关的内核参数（治「kcompactd0 长时霸占 CPU → 全核 soft lockup」）----
#   A86 的 pstore（console-ramoops-0 尾部 12 KB）是本次唯一的死亡现场：
#     [284.028882] watchdog: BUG: soft lockup - CPU#4 stuck for 134s! [kcompactd0:65]
#     [292.024883] watchdog: BUG: soft lockup - CPU#0 stuck for 44s! [busybox:22862]
#     [335.363812] rcu: rcu_preempt kthread starved for 17827 jiffies!
#   → 起算点在 t≈150 s，最早的受害者就是 kcompactd0；其余四核是被它拖住的
#     分配路径（__alloc_pages 拿不到 pageblock 锁）。A81(tmpfs)/A83(loop)/A84+A86(zram)
#     三种 /data 后端死法一模一样 → 死因不在 /data，在内存规整。
#
#   四条对策全部有源码依据（ack515 树内行号）：
#   ① vm.compaction_proactiveness=0
#        mm/compaction.c:3010  if (!sysctl_compaction_proactiveness) timeout = MAX_SCHEDULE_TIMEOUT;
#        → 关掉 5.15 的后台主动规整（默认 20，每 500 ms 唤醒 kcompactd）。
#        注意：显式 wakeup_kcompactd（vmscan.c:7019/7082/7272）仍有效，不会失去按需规整能力。
#   ② vm.compact_unevictable_allowed=0
#        mm/compaction.c:1932  (sysctl_compact_unevictable_allowed ? ISOLATE_UNEVICTABLE : 0)
#        → 不再尝试迁移 unevictable 页（这类页迁不动，扫描白烧 CPU，正是 kcompactd 卡住的典型）。
#   ③ vm.watermark_boost_factor=0
#        mm/page_alloc.c:2796  if (!watermark_boost_factor) return false;（boost_watermark 直接 false）
#        → 不再把 high 水位抬 150%；boosted 回收路径（vmscan.c:7019）也就不会额外唤醒 kcompactd。
#   ④ vm.extfrag_threshold=1000
#        mm/compaction.c:2307  if (fragindex >= 0 && fragindex <= sysctl_extfrag_threshold)
#        → 上限 1000（kernel/sysctl.c:177 max_extfrag_threshold），写 1000 使「碎片率触发」对
#          costly order（order>3）基本失效，只剩真正的按需规整。
#   另加 vm.min_free_kbytes=131072（抬高水位，减少直接回收/直接规整的频率）。
#
#   ⚠ 两个反例，故意不做：
#     * 不降 loglevel：console_loglevel 的过滤发生在 console_unlock（printk.c:2721），
#       早于 call_console_drivers → pstore 也是 console，降级会把 CPU 栈一起吞掉
#       （dump_stack/show_regs 都是 KERN_DEFAULT=4）。A86 能抓到现场正因 loglevel=7。
#     * 不写 softlockup_all_cpu_backtrace / hung_task_all_cpu_backtrace：
#       arch/arm64 没有 arch_trigger_cpumask_backtrace（x86/sparc/arm 才有），
#       这两个 sysctl 在 arm64 上是空操作。全任务栈改用 sysrq 'w'（见 ats 的 caswd.sh）。
SYSOK=0
SYSN=0
for kv in   "vm/compaction_proactiveness=0"   "vm/compact_unevictable_allowed=0"   "vm/watermark_boost_factor=0"   "vm/extfrag_threshold=1000"   "vm/min_free_kbytes=131072"; do
  SYSN=$((SYSN + 1))
  if $BB echo "${kv#*=}" > "/proc/sys/${kv%%=*}" 2>/dev/null; then
    SYSOK=$((SYSOK + 1))
  fi
done
# 回读实际生效值（不是我们想写的值）—— 判据必须看内核真的接受了没有
RD_CP=$($BB cat /proc/sys/vm/compaction_proactiveness 2>/dev/null)
RD_UA=$($BB cat /proc/sys/vm/compact_unevictable_allowed 2>/dev/null)
RD_WB=$($BB cat /proc/sys/vm/watermark_boost_factor 2>/dev/null)
RD_EF=$($BB cat /proc/sys/vm/extfrag_threshold 2>/dev/null)
RD_MF=$($BB cat /proc/sys/vm/min_free_kbytes 2>/dev/null)
cas_zcrumb "A93 01u-sysctl ok=$SYSOK/$SYSN cp=$RD_CP ua=$RD_UA wb=$RD_WB ef=$RD_EF mf=$RD_MF" 97057
echo "A93: vm sysctl $SYSOK/$SYSN  cp=$RD_CP ua=$RD_UA wb=$RD_WB ef=$RD_EF mf=$RD_MF"

# ---- A93 E07：OOM 死锁兜底（治 A88 的 Kernel panic - System is deadlocked on memory）----
#   A88 pstore 原文（t=378.4 s）：
#     Kernel panic - not syncing: System is deadlocked on memory
#     panic <- out_of_memory <- __alloc_pages_slowpath <- __alloc_pages <- alloc_pages
#       <- pagecache_get_page <- filemap_fault <- __do_fault <- do_handle_mm_fault <- do_page_fault
#   源码 mm/oom_kill.c:1172-1180：
#     if (!is_sysrq_oom(oc) && !is_memcg_oom(oc)) { dump_header(oc, NULL); panic(...); }
#     即 select_bad_process() 返回 NULL（连一个可杀的进程都找不到）才 panic。
#   源码 mm/oom_kill.c:1150-1158 的早退分支：
#     if (sysctl_oom_kill_allocating_task && current->mm
#         && !oom_unkillable_task(current) && oom_cpuset_eligible(current, oc)
#         && current->signal->oom_score_adj != OOM_SCORE_ADJ_MIN) {
#       ... 直接杀 current ... return true;   <- 绕开 select_bad_process 与 panic
#     }
#   我们这次的现场正是「init 在 filemap_fault 里分配失败」，init 有 mm、可杀，
#   所以写 1 后崩溃降级为「OOM kill 一个进程」，而不是整机 panic 重启丢现场。
$BB echo 1 > /proc/sys/vm/oom_kill_allocating_task 2>/dev/null
RD_OKT=$($BB cat /proc/sys/vm/oom_kill_allocating_task 2>/dev/null)
RD_POO=$($BB cat /proc/sys/vm/panic_on_oom 2>/dev/null)
cas_zcrumb "A93 01w-oomkill alloc=$RD_OKT panic_on_oom=$RD_POO" 97060
echo "A93: oom_kill_allocating_task=$RD_OKT panic_on_oom=$RD_POO"

# ---- CAS A76: soc0 由 cas-soc.ko 提供；这里仍留 soc_id 假文件 + mqsasd 空壳兜底 ----
#   为什么：thermal HAL 二进制里读 /sys/devices/soc0/soc_id，但内核没编 socinfo
#   （CONFIG_QCOM_SOCINFO=m 且该模块从未构建）→ 目录不存在 → std::stoi("") 抛
#   invalid_argument → std::terminate → HAL 每次启动就 SIGSEGV →
#   system_server 在 HardwarePropertiesManagerService 构造函数里死等
#   android.hardware.thermal@1.0::IThermal/default（HIDL getService 无超时）→
#   boot_completed 永不置位。补丁版 HAL 改读 /data/cas-soc-id，这里先备好内容。
#   356 = SM8250 (kona) 的 soc_id。
#   mqsasd 空壳：A72 现场它会在 ~1227 s 主动发 sys.powerctl=reboot，然后 init
#   卡在关机流程里（每秒 "Received control message after shutdown, ignoring"），
#   只能长按电源。空壳必须常驻不退出 —— 退出会被 init 记成崩溃并反复重启。
$BB printf "356" > /tmp/cas-soc-id
$BB cat > /tmp/cas-mqsasd.sh <<'CASMQS'
#!/system/bin/sh
# CAS A76: mqsasd 空壳。常驻不退出 —— 退出会被 init 记成一次崩溃并反复重启。
while : ; do sleep 3600; done
CASMQS
$BB chmod 755 /tmp/cas-mqsasd.sh
echo "cas: soc_id=[$($BB cat /tmp/cas-soc-id)] mqsasd 空壳已备"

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
        # ---- 可写层（A81 起固定 tmpfs，A82 沿用）----
        #   A77~A80 曾把 cust(sda31) 挂成 upper 求持久，A80 现场证明这条路是死的：
        #   同一个 ext4 超级块被 bind 挂 13 次，一个坏块 → 全部 remount ro → 用户态死。
        #   A81 不再挂任何 ext4 可写卷；/data 重启即丢，取证数据全在 cache 扇区。
        WORKD=""
        RWDESC="none"

        # ---- A81 E09：cust(sda31) / exaid(sda30) 只读探测（一个字节都不写）----
        #   A80 起 cust 是带 journal 的 1 GiB ext4，卷内 data/ + rescue/；exaid 384 MiB 缓存卷。
        #   它们本身没问题（97034/97038 复原都成功、errors_count 起步是 0），
        #   问题在于「同一个 ext4 超级块被 bind 挂了 13 次」这个用法：一次 EIO 全盘只读。
        #   A81 不再 mount、不再 replay、不再 fsck，只读卷标留证，供离线判读。
        CUST_LBL=""
        if [ -b /dev/sda31 ]; then
          CUST_LBL=$($BB dd if=/dev/sda31 bs=1 skip=1144 count=9 2>/dev/null)
        fi
        EX_LBL=""
        if [ -b /dev/sda30 ]; then
          EX_LBL=$($BB dd if=/dev/sda30 bs=1 skip=1144 count=10 2>/dev/null)
        fi
        cas_zcrumb "A93 00a-custprobe lbl=$CUST_LBL ro-only" 97034
        cas_zcrumb "A93 00f-exaidprobe lbl=$EX_LBL ro-only" 97038
        echo "A93: cust 卷标=[$CUST_LBL] exaid 卷标=[$EX_LBL]（只读探测，不写）"

        # ---- A81 E01：可写层 = tmpfs（4 GiB），彻底不碰 ext4 ----
        #   A77~A80 把 cust 当 overlay upper，代价两条：
        #     ① cust 只有 1 GiB，Android 首次开机 /data 要 700 MB+ → Available=0；
        #     ② 一个坏块（sector 3080192）就让 13 个挂载点同时只读。
        #   机器 MemTotal 11.7 GB，取 4 GiB 做 tmpfs；代价只是重启丢 /data，
        #   而 tombstone / logcat / 心跳本来就在 cache(sda29) 的固定扇区里，不受影响。
        UPPER=""
        WORKD=""
        RWDESC="none"
        if $BB mount -t tmpfs -o mode=0755,size=4G tmpfs /mnt/rw; then
          $BB mkdir -p /mnt/rw/upper /mnt/rw/work /mnt/rw/data
          UPPER=/mnt/rw/upper
          WORKD=/mnt/rw/work
          RWDESC="tmpfs(4G,重启即丢)"
          echo "可写层：tmpfs 4 GiB（A93 回到 A87 的内存预算）"
        else
          echo "可写层：!! tmpfs 挂载失败"
        fi
        # 面包屑 97033：可写层到底选了谁
        cas_zcrumb "A93 00b-rw upper=$RWDESC" 97033
        # 97035：cust 头部前 16 字节（只读；判 ext4 magic 53ef 在不在）
        if [ -b /dev/sda31 ]; then
          CUSTHEAD=$($BB dd if=/dev/sda31 bs=16 count=1 2>/dev/null | $BB od -An -tx1 -v | $BB tr -s ' \n' ' ')
          cas_zcrumb "A93 00c-custhead=$CUSTHEAD" 97035
        fi
        if [ -n "$UPPER" ] && $BB mount -t overlay -o "lowerdir=/mnt/ro,upperdir=$UPPER,workdir=$WORKD" overlay /newroot; then
          echo "overlay 已挂 /newroot（可写，$RWDESC）"
          # ============================================================
          # A93：/data = ext4 on /dev/sda34 真实闪存（唯一路径）→ tmpfs（最后兜底）
          #   zram / loop 两条路已整段删除，理由见下（A89 现场实测）。
          # ============================================================
          # 历史（A83~A89 走过的两条死路，勿回头）：
          #   A83 loop 文件：ext4 → page cache → writeback 到 tmpfs 文件 →
          #     dex2oat64 D 状态卡在 wait_on_page_writeback，SystemServer 停在
          #     UpdatePackagesIfNeeded（Watchdog 被 pause，不报 ANR，静默停住）。
          #   A87~A89 zram：纯 RAM 块设备，写进 /data 的每字节永久占内存，
          #     37 s 吃 1 GB → 11.7 GB 见底 → ext4 组描述符索引为负 → illegal pblock。
          #   → A93 两条都删掉，只走真实闪存。
          # ============================================================
          $BB mkdir -p /newroot/.cas/data /newroot/.cas/patch 2>/dev/null
          DVOK=0
          DVLOOP=""
          DVLBL=""
          DVRAW=0
          DVSEG=0
          DVMODE=none
          DVDEV=""
          DVSZ=17179869184
          # ============================================================
          # A93：/data 落到 /dev/sda34（真实闪存 206 GiB 的 userdata 区）
          # ============================================================
          # A93 现场铁证（vmsnap 60508..60512，三次采样连成一条线）：
          #   uptime 110 s  MemFree 2,170,532 kB  nr_free_pages 542,633  zram 1.06 GB
          #   uptime 147 s  MemFree 1,173,320 kB  nr_free_pages 292,765  zram 1.19 GB
          #   → 37 秒掉 1 GB 物理内存。
          # 原因不是「3 GiB 卷太大」，而是 zram 是**纯 RAM 块设备**：写进 /data 的
          #   每一个字节（压缩后）永久占物理内存，没有 backing store 可以回写。
          #   Android 首启往 /data 写 1.8 GB → zram 吃掉 1~1.5 GB RAM，加上
          #   Cached 7 GB，11.7 GB 见底 → 分配失败 → ext4 组描述符索引算成负数
          #   （ext4_get_group_desc: block_group = 4294937181 = -115）→
          #   illegal pblock / Corrupt filesystem。
          # A93 boot #2 的 pstore 时间线证明顺序：t=704 sysrq（D 状态），
          #   t=729 才第一次 EXT4-fs error → ext4 是**后果**不是原因。
          # 唯一能彻底不占 RAM 的落点就是真实闪存。可选落点只有 sda34：
          #   sda31 cust 1 GiB（A80 已证明一次 superblock EIO 就整卷 ro）；
          #   sda30 exaid 384 MiB（太小）；sda32 super 是 dm 容器；
          #   sda35 20 GiB 但首 512 B 是 NXSB（APFS），不能碰。
          # sda34 = start 23068672 / 432,388,056 扇区 ≈ 206 GiB，原厂 /data 就在上面。
          #   原厂 userdata.img 734,323,180 B 在 F:\cas_images_OS1.0.4.0.TJJCNXM_13.0\images\，
          #   随时 `fastboot flash userdata userdata.img` 可完整还原，风险可逆。
          # 种子卷 seed90：16 GiB / 4,194,304 blocks / 262,144 inodes /
          #   has_journal + metadata_csum / 29 段 / raw 614,400 B / gz 16,334 B。
          # 幂等：先读卷标（偏移 1144），等于 casdata90 就跳过整段 dd（重启不重写闪存）。
          # ============================================================
          S34SZ=$($BB cat /sys/class/block/sda34/size 2>/dev/null)
          if [ -b /dev/sda34 ] && [ -n "$S34SZ" ] && [ "$S34SZ" -gt 4194304 ] 2>/dev/null; then
            DVDEV=/dev/sda34
            CUR_LBL=$($BB dd if=/dev/sda34 bs=1 skip=1144 count=9 2>/dev/null)
            if [ "$CUR_LBL" = "casdata90" ]; then
              DVSEG=0
              DVRAW=0
              DVLBL=$CUR_LBL
              echo "A93：sda34 卷标已是 casdata90 → 跳过 seed 写入（闪存只写一次）"
            elif [ -f /seed90.raw.gz ] && [ -f /seed90.table ]; then
              if $BB gunzip -c /seed90.raw.gz > /mnt/rw/seed90.raw 2>/dev/null; then
                DVRAW=$($BB stat -c %s /mnt/rw/seed90.raw 2>/dev/null)
                while read -r OFF LEN SKIP; do
                  [ -n "$OFF" ] || continue
                  $BB dd if=/mnt/rw/seed90.raw of=/dev/sda34 bs=4096 \
                    skip=$((SKIP / 4096)) seek=$((OFF / 4096)) count=$((LEN / 4096)) \
                    conv=notrunc 2>/dev/null
                  DVSEG=$((DVSEG + 1))
                done < /seed90.table
                $BB sync 2>/dev/null
                DVLBL=$($BB dd if=/dev/sda34 bs=1 skip=1144 count=9 2>/dev/null)
                echo "A93：seed90 已写入 sda34（seg=$DVSEG raw=$DVRAW lbl=$DVLBL）"
              else
                echo "A93：!! gunzip /seed90.raw.gz 失败"
              fi
            else
              echo "A93：!! initramfs 里没有 seed90.raw.gz / seed90.table"
            fi
            # 97061：sda34 头部 16 字节 + 卷标 + 段数（一眼判「到底写进去没有」）
            D34HEAD=$($BB dd if=/dev/sda34 bs=16 count=1 2>/dev/null | $BB od -An -tx1 -v | $BB tr -s " \n" " ")
            cas_zcrumb "A93 00u-sda34 head=$D34HEAD lbl=$DVLBL seg=$DVSEG raw=$DVRAW" 97061
            # errors=continue：A80 现场一次 superblock EIO 就把 13 个挂载点同时打成只读，
            #   那次教训不能重演。commit=60 降低 journal 提交频率（闪存友好）。
            if $BB mount -t ext4 -o rw,noatime,nodiratime,errors=continue,commit=60 /dev/sda34 /newroot/.cas/data 2>/dev/null; then
              DVLBL=$($BB dd if=/dev/sda34 bs=1 skip=1144 count=9 2>/dev/null)
              DVOK=1
              DVMODE=ext4-sda34
              echo "A93：/data = ext4 16G on /dev/sda34（lbl=$DVLBL，journal=yes，真实闪存）"
            else
              echo "A93：!! mount -t ext4 /dev/sda34 失败 → 退回 tmpfs"
            fi
          else
            echo "A93：!! /dev/sda34 不可用（size=[$S34SZ]）→ 退回 tmpfs"
            cas_zcrumb "A93 00u-sda34 absent size=$S34SZ" 97061
          fi
          # 兜底：tmpfs（能开机但 apex 起不来，至少能取证）
          if [ "$DVOK" = "0" ]; then
            if $BB mount -t tmpfs -o mode=0771,size=3G tmpfs /newroot/.cas/data 2>/dev/null; then
              DVMODE=tmpfs
              echo "A93：!! 回退 /data = tmpfs 3G（apexd 会失败，仅取证）"
            fi
          fi
          cas_crumb "A93 00s-datavol ok=$DVOK mode=$DVMODE lbl=$DVLBL seg=$DVSEG raw=$DVRAW size=$DVSZ dev=$DVDEV" 97044
          cas_zcrumb "A93 00v-datasrc src=$DVMODE dev=$DVDEV ok=$DVOK" 97062
          # ============================================================
          # CAS A93：UMS 取证通道（把 cache 里的面包屑打成一块 FAT32 盘给宿主）
          #   为什么：A91 上机后 TCP 5555/5557 全 TIMEOUT、COM8 报
          #     PermissionError(13,...,31)，只有 gadget 描述符还活着 —— 三条
          #     用户态通道全废，cache(sda29) 里的面包屑一条都读不出来。
          #   mass_storage 走的是内核 f_mass_storage，不碰网络、不碰串口、
          #   不依赖 Android 用户态。只要 gadget 能绑上 UDC，宿主就看到一个 U 盘。
          #   落点：/data（sda34 真闪存）上的 64 MiB 稀疏文件；只读 LUN（ro=1），
          #   宿主改不动，我们不会被写坏。FAT32 由 busybox mkdosfs 现场造，
          #   因为 # CONFIG_NLS_UTF8 is not set → 文件名一律大写 ASCII 8.3。
          # ============================================================
          UMSOK=no
          UMSWHY=none
          UMSIMG=/newroot/.cas/data/ums.img
          UMSMNT=/newroot/.cas/umsmnt
          if [ -n "$UDC" ] && [ -d "$G" ] && [ -w /newroot/.cas/data ]; then
            $BB mkdir -p "$UMSMNT" 2>/dev/null
            UMSLBL=$($BB dd if="$UMSIMG" bs=1 skip=71 count=11 2>/dev/null | $BB tr -d '\000')
            if [ "$UMSLBL" != "CASUMS92" ]; then
              $BB rm -f "$UMSIMG" 2>/dev/null
              $BB dd if=/dev/zero of="$UMSIMG" bs=1M count=0 seek=64 2>/dev/null
              $BB mkdosfs -n CASUMS92 "$UMSIMG" >/dev/null 2>&1
              UMSLBL=$($BB dd if="$UMSIMG" bs=1 skip=71 count=11 2>/dev/null | $BB tr -d '\000')
            fi
            if [ "$UMSLBL" = "CASUMS92" ] && $BB mount -o loop "$UMSIMG" "$UMSMNT" 2>/dev/null; then
              # 面包屑：每个扇区一个文件，宿主直接能看
              for sn in 51500 51511 51515 51528 51529 51530 59136 59648 59904 60160 \
                        60200 60300 60400 60600 60601 60700 60800 62000 \
                        69100 69120 69400 69499 \
                        97024 97025 97026 97027 97028 97029 97030 97031 97032 97033 \
                        97034 97035 97036 97037 97038 97043 97044 97045 97046 97047 \
                        97050 97051 97053 97054 97055 97056 97057 97058 97059 97060 \
                        97061 97062 97280; do
                $BB dd if=/dev/sda29 bs=4096 skip=$sn count=1 of="$UMSMNT/S$sn.TXT" 2>/dev/null
              done
              # pstore 四个 bank 的头部各 8 个扇区（上一轮死前的内核原话）
              for b in 0 1 2 3; do
                bb=$((69500 + b * 64))
                $BB dd if=/dev/sda29 bs=4096 skip=$bb count=8 of="$UMSMNT/P$bb.TXT" 2>/dev/null
              done
              # 纯文本证据
              [ -f /tmp/probe.log ] && $BB cp /tmp/probe.log "$UMSMNT/PROBE.TXT" 2>/dev/null
              [ -f /tmp/parts.txt ] && $BB cp /tmp/parts.txt "$UMSMNT/PARTS.TXT" 2>/dev/null
              [ -f /tmp/pstore.txt ] && $BB cp /tmp/pstore.txt "$UMSMNT/PSTORELS.TXT" 2>/dev/null
              [ -f /tmp/spmi.txt ] && $BB cp /tmp/spmi.txt "$UMSMNT/SPMI.TXT" 2>/dev/null
              # dmesg 可能几十 MB（log_buf_len=32M），必须截断，否则 64 MiB 的 FAT 会写满
              $BB dmesg 2>/dev/null | $BB tail -c 4000000 > "$UMSMNT/DMESG.TXT"
              $BB cat /proc/cmdline > "$UMSMNT/CMDLINE.TXT" 2>/dev/null
              $BB cat /proc/partitions > "$UMSMNT/PARTITIONS.TXT" 2>/dev/null
              {
                echo "uptime=$($BB cut -d. -f1 /proc/uptime)s"
                echo "datavol=$DVMODE dev=$DVDEV ok=$DVOK lbl=$DVLBL seg=$DVSEG"
                echo "umsimg=$UMSIMG"
                for f in "$UMSMNT"/S*.TXT; do
                  $BB printf '%-14s' "${f##*/}"
                  $BB dd if="$f" bs=1 count=110 2>/dev/null | $BB tr -d '\000'
                  echo ""
                done
              } > "$UMSMNT/INDEX.TXT" 2>/dev/null
              $BB sync 2>/dev/null
              $BB umount "$UMSMNT" 2>/dev/null
              UMSOK=img
              echo "A93：UMS 镜像已备好 $UMSIMG（64 MiB FAT32，只读导出）"
            else
              UMSWHY="bad-lbl-or-mount lbl=[$UMSLBL]"
              echo "A93：!! UMS 镜像造不出来或 loop 挂不上（$UMSWHY）"
            fi
          else
            UMSWHY="no-data-dir-or-no-udc udc=[$UDC]"
            echo "A93：!! /data 不可写 → 放弃 UMS"
          fi
          # 把 mass_storage 挂进 config：先解绑，再改 config，再重绑。
          #   这一步不会伤到任何东西 —— 此刻还没有任何进程在读 ttyGS0。
          if [ "$UMSOK" = "img" ]; then
            $BB printf '' > $G/UDC 2>/dev/null
            $BB sleep 1
            $BB mkdir -p $G/functions/mass_storage.usb0 2>/dev/null
            $BB echo 0 > $G/functions/mass_storage.usb0/stall 2>/dev/null
            $BB echo 1 > $G/functions/mass_storage.usb0/lun.0/ro 2>/dev/null
            $BB echo 0 > $G/functions/mass_storage.usb0/lun.0/cdrom 2>/dev/null
            $BB echo 0 > $G/functions/mass_storage.usb0/lun.0/nofua 2>/dev/null
            $BB echo 1 > $G/functions/mass_storage.usb0/lun.0/removable 2>/dev/null
            if $BB echo "$UMSIMG" > $G/functions/mass_storage.usb0/lun.0/file 2>/dev/null; then
              [ -e $G/configs/c.1/mass_storage.usb0 ] || \
                $BB ln -s $G/functions/mass_storage.usb0 $G/configs/c.1/mass_storage.usb0 2>/dev/null
              if $BB echo "$UDC" > $G/UDC 2>/dev/null && [ -s $G/UDC ]; then
                UMSOK=bound
                echo "A93：UMS 已导出（UDC=$UDC，宿主应出现一块 64 MiB 只读 U 盘）"
              else
                # 回滚：mass_storage 绑不上就把符号链接摘掉，把 ACM+NCM 重新绑回来。
                #   宁可没有 U 盘，也不能因为一个坏 function 把整条 USB 弄没（A63 教训）。
                $BB rm -f $G/configs/c.1/mass_storage.usb0 2>/dev/null
                $BB printf '' > $G/UDC 2>/dev/null
                $BB sleep 1
                if $BB echo "$UDC" > $G/UDC 2>/dev/null; then
                  UMSOK=rollback
                  echo "A93：!! mass_storage 绑不上 → 已回滚 ACM+NCM（保住串口与网卡）"
                else
                  UMSOK=dead
                  echo "A93：!!! UDC 重绑彻底失败（$UDC）"
                fi
              fi
            else
              UMSOK=img
              echo "A93：!! lun.0/file 写入失败"
            fi
          fi
          cas_crumb "A93 00w-ums ok=$UMSOK img=$UMSIMG why=$UMSWHY" 97063
          cas_zcrumb "A93 00w-ums ok=$UMSOK why=$UMSWHY" 97064

          # ---- A87：补丁源只备料，不打标签（沿用 A83 方案；casprobe 已换 A86 版）----
          #   A81 现场铁证（97045 原文）：
          #     A81 00r-xattr thal=cassetx: FAIL rc=-61 apc=... rc=-61 ap32=... rc=-61 mqs=... rc=-61
          #   rc=-61 = ENODATA。根因不是 tmpfs 不支持 xattr（CONFIG_TMPFS_XATTR=y），
          #   而是 initramfs 阶段 selinuxfs 还没挂、policy 还没加载 → LSM 直接拒 security.*。
          #   → 打标签必须等 Android init 的 on post-fs-data（那时 /system/bin/chcon 可用，
          #     A78 现场用 chcon 成功给 thermal HAL 打过 hal_thermal_default_exec）。
          #   A82 的 /data 是真 ext4（EXT4_FS_SECURITY=y），所以 /data/caspatch 上
          #   chcon 在 Android 阶段是可行的 —— 这是 A82 相对 A81 的关键改善。
          #   A83 在素材里多带两件（A82 现场 FW_SCOUT_HANG 的直接对策）：
          #     libinputreader-a84.so  654,656 B  补丁版（0x81f08: 52807d16 = mov w22,#0x3e8）
          #     casprobe               770,312 B  静态 aarch64 探测器 A86 版（/dev/input + D 状态 + 全线程 + i2c/spmi）
          POK=0
          CPATCH=0
          PATCHF="cas-thal-p apc-min.xml ap32.so cassetx cas-mqsasd.sh cas-soc-id libinputreader-a84.so casprobe"
          $BB mkdir -p /mnt/patch 2>/dev/null
          if $BB mount -t tmpfs -o mode=0755,size=48m tmpfs /mnt/patch; then
            for f in cas-thal-p apc-min.xml ap32.so cassetx libinputreader-a84.so casprobe; do
              [ -f "/$f" ] && $BB cp "/$f" "/mnt/patch/$f" 2>/dev/null
            done
            [ -f /tmp/cas-mqsasd.sh ] && $BB cp /tmp/cas-mqsasd.sh /mnt/patch/cas-mqsasd.sh 2>/dev/null
            [ -f /tmp/cas-soc-id ]    && $BB cp /tmp/cas-soc-id    /mnt/patch/cas-soc-id    2>/dev/null
            $BB chmod 755 /mnt/patch/cas-thal-p /mnt/patch/cas-mqsasd.sh /mnt/patch/cassetx /mnt/patch/casprobe 2>/dev/null
            $BB chmod 644 /mnt/patch/apc-min.xml /mnt/patch/ap32.so /mnt/patch/cas-soc-id /mnt/patch/libinputreader-a84.so 2>/dev/null
            for f in $PATCHF; do
              [ -f "/mnt/patch/$f" ] && POK=$((POK + 1))
            done
            # 关键一步：拷进 ext4 /data —— Android 侧在 on early-boot 对它 chcon + bind
            $BB mkdir -p /newroot/.cas/data/caspatch 2>/dev/null
            if $BB cp -a /mnt/patch/. /newroot/.cas/data/caspatch/ 2>/dev/null; then
              for f in $PATCHF; do
                [ -f "/newroot/.cas/data/caspatch/$f" ] && CPATCH=$((CPATCH + 1))
              done
            fi
            cas_zcrumb "A93 00t-caspatch n=$CPATCH dir=/newroot/.cas/data/caspatch" 97046
            cas_zcrumb "A93 00r-xattr skipped-initramfs (A81 实测 rc=-61 policy-not-loaded)" 97045
            echo "A93：补丁标签推迟到 Android on early-boot（initramfs 阶段 policy 未加载）"
            cas_zcrumb "A93 00p-patch n=$POK dir=/newroot/.cas/patch" 97043
            if $BB mount --bind /mnt/patch /newroot/.cas/patch 2>/dev/null; then
              echo "A93：补丁源 tmpfs 已 bind 到 /newroot/.cas/patch（$POK 件）"
            else
              echo "A93：!! bind /mnt/patch -> /newroot/.cas/patch 失败"
            fi
          else
            echo "A93：!! tmpfs /mnt/patch 挂载失败"
          fi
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
          # ---- cas: 注入 ssh 公钥（overlay upper 是 tmpfs，重启会丢，必须每次写回）----
          if $BB mkdir -p /newroot/root/.ssh 2>/dev/null; then
            $BB chmod 700 /newroot/root/.ssh 2>/dev/null
            # Public export: original embedded SSH public key removed.
            $BB chmod 600 /newroot/root/.ssh/authorized_keys 2>/dev/null
            if $BB grep -q 'cas-linux' /newroot/root/.ssh/authorized_keys 2>/dev/null; then
              echo "ssh: 已写入 /root/.ssh/authorized_keys"
            else
              echo "ssh: 写公钥失败"
            fi
          fi
        else
          echo "overlay 挂载失败 → 退化为只读 squashfs 当 /"
          $BB mount -o bind /mnt/ro /newroot
        fi
        # ----------------------------------------------------------
        # ---- cas: 自带 android-try.sh 落到新根（overlay 上已有则保留）----
        if [ ! -f /newroot/android-try.sh ] && [ -f /android-try.sh ]; then
          $BB cp /android-try.sh /newroot/android-try.sh 2>/dev/null \
            && $BB chmod 755 /newroot/android-try.sh 2>/dev/null \
            && echo "cas: 已安装 /android-try.sh 到新根"
        fi
        # ---- cas: 一次性 Android 尝试（cmdline cas.android=1；cache 尾部标记防死循环）----
        if $BB grep -q 'cas.android=1' /proc/cmdline 2>/dev/null; then
          cas_crumb "01-arm-seen cmdline-has-cas.android=1" 97024
          ATSTAG='ATS-VERSION: A93'
          # CAS A71/A72/A74/A75/A76/A77：/newroot 是持久 overlay，旧版 android-try.sh 会残留在这里。
          #   init 上面那条常规逻辑是「已存在就不覆盖」，于是刷了新 initramfs
          #   却仍在跑旧脚本 —— A70 零写入就死在这。
          #   判据：文件里有没有本次自带的 "ATS-VERSION: <版本>" 标记行。
          #     没有 → 覆盖成本次自带的；已有 → 保留（热改能力不丢）。
          if [ -f /android-try.sh ]; then
            if [ ! -f /newroot/android-try.sh ] \
               || ! $BB grep -q "$ATSTAG" /newroot/android-try.sh 2>/dev/null; then
              if $BB cp /android-try.sh /newroot/android-try.sh 2>/dev/null; then
                $BB chmod 755 /newroot/android-try.sh 2>/dev/null
                cas_zcrumb "01b-ats-refreshed a91 size=$($BB wc -c < /newroot/android-try.sh 2>/dev/null)" 97030
              else
                cas_crumb "01b-ats-refresh-FAILED" 97030
              fi
            else
              cas_zcrumb "01b-ats-kept a91 size=$($BB wc -c < /newroot/android-try.sh 2>/dev/null)" 97030
            fi
          fi
          CASMK=""
          if [ -b /dev/sda29 ]; then
            CASMK=$($BB dd if=/dev/sda29 bs=4096 skip=97280 count=1 2>/dev/null | $BB head -c 4)
          fi
          cas_crumb "02-marker=[$CASMK] sda29=$([ -b /dev/sda29 ] && echo yes || echo no)" 97025
          if [ "$CASMK" = "NOPE-ALWAYS-ARM" ]; then
            echo "cas: cache 上已有尝试标记（CASA），本次不进 Android"
          else
            $BB printf 'CASA' | $BB dd of=/dev/sda29 bs=4096 seek=97280 conv=notrunc 2>/dev/null
            $BB sync
            $BB touch /newroot/boot-android
            if [ -f /newroot/boot-android ]; then
              cas_crumb "03-touch-ok flag-exists" 97026
            else
              cas_crumb "03-touch-FAILED" 97026
            fi
            echo "cas: 已布置一次性 Android 尝试"
          fi
        fi
        # 一次性「试进 Android」分支
        #   /newroot/boot-android 存在 → 本次开机进 Android，并**立刻删掉**这个文件
        #   （所以起不来时长按电源重启就自动回 Debian，不用刷机）
        #   要再试一次：Debian 里跑 cas-android-try（= touch /boot-android）再重启
        # ----------------------------------------------------------
        if [ -f /newroot/boot-android ]; then
          $BB printf '%-72s' "04-branch-enter" | $BB dd of=/dev/sda29 bs=4096 seek=97027 conv=notrunc 2>/dev/null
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
            $BB printf '%-72s' "05-try-returned" | $BB dd of=/dev/sda29 bs=4096 seek=97028 conv=notrunc 2>/dev/null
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
