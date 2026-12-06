#!/bin/busybox sh
# msc.sh —— 把手机的某个 UFS 分区导出成 USB Mass Storage，让宿主以 USB 全速读写。
#
# 为什么需要它
# ------------
# 串口实测吞吐 ≈ 11 KB/s（115200 baud 双向开销）。推一个 134 MB 的 boot.img
# 要好几个小时，整条「改代码 → 造镜像 → 上机」的迭代链因此完全卡死。
# USB 2.0 有 20~30 MB/s，同样 134 MB ≈ 5 秒。
#
# 致命陷阱（已踩过一次）
# ----------------------
# `echo "" > $G/UDC` 会**解绑 UDC**，而交互 shell 的 stdin/stdout 正是 /dev/ttyGS0
# （挂在这个 gadget 上）→ shell 立刻被 SIGHUP 杀掉，同一命令行里后面的语句
# 全部不执行，gadget 从此永久解绑，串口消失，只能长按电源键重启。
# 所以：**所有解绑/重绑必须在 setsid 分离进程里做，且 stdio 指向 /dev/tty0**。
#
# 用法
# ----
#   sh /msc.sh boot     # 导出 /dev/sde50 (boot,   262144 扇区 = 134217728 B)
#   sh /msc.sh dtbo     # 导出 /dev/sde47 (dtbo,    65536 扇区 =  33554432 B)
#   sh /msc.sh off      # 回到纯 ACM 控制台模式
#
# 分区对照来自实测 /sys/class/block/*/uevent 的 PARTNAME：
#   sde50=boot sde47=dtbo sda11=misc sda28=recovery

BB=/bin/busybox
G=/sys/kernel/config/usb_gadget/cas
MODE="${1:-boot}"
LOG=/dev/tty0          # 输出走屏幕：ttyGS0 一会儿就没了，不能用来记账

case "$MODE" in
	boot) DEV=/dev/sde50 ;;
	dtbo) DEV=/dev/sde47 ;;
	misc) DEV=/dev/sda11 ;;
	*)    DEV="" ;;
esac

log() { echo "[msc] $*" > "$LOG" 2>/dev/null; echo "[msc] $*"; }

# ---- 解绑（这一步会杀掉挂在 ttyGS0 上的 shell，所以本脚本必须已 setsid 分离）----
if [ -e "$G/UDC" ]; then
	echo "" > "$G/UDC" 2>/dev/null
	sleep 1
fi

rm -f "$G/configs/c.1/mass_storage.usb0" 2>/dev/null

if [ -z "$DEV" ]; then
	# off 模式：只留 ACM
	[ -e "$G/configs/c.1/acm.usb0" ] || $BB ln -s "$G/functions/acm.usb0" "$G/configs/c.1/acm.usb0" 2>/dev/null
	UDC=$($BB ls /sys/class/udc 2>/dev/null | $BB head -n 1)
	[ -n "$UDC" ] && echo "$UDC" > "$G/UDC" 2>/dev/null
	log "ACM only, UDC=$UDC"
	exit 0
fi

# ---- 导出 LUN（直接指向分区块设备，不经过文件，零拷贝）----
$BB mkdir -p "$G/functions/mass_storage.usb0"
echo 0 > "$G/functions/mass_storage.usb0/stall" 2>/dev/null
echo 0 > "$G/functions/mass_storage.usb0/lun.0/ro" 2>/dev/null
echo 0 > "$G/functions/mass_storage.usb0/lun.0/cdrom" 2>/dev/null
echo 0 > "$G/functions/mass_storage.usb0/lun.0/nofua" 2>/dev/null
echo "$DEV" > "$G/functions/mass_storage.usb0/lun.0/file" 2>/dev/null

# ACM 也留着：万一 mass storage 侧出问题，还有控制台
[ -e "$G/configs/c.1/acm.usb0" ] || $BB ln -s "$G/functions/acm.usb0" "$G/configs/c.1/acm.usb0" 2>/dev/null
$BB ln -s "$G/functions/mass_storage.usb0" "$G/configs/c.1/mass_storage.usb0" 2>/dev/null

UDC=$($BB ls /sys/class/udc 2>/dev/null | $BB head -n 1)
if [ -z "$UDC" ]; then log "FAIL: no UDC"; exit 1; fi
echo "$UDC" > "$G/UDC" 2>/dev/null
log "exported $DEV as LUN0, UDC=$UDC  -> host sees a disk"
log "READY ($MODE)"