#!/bin/busybox sh
# init-supervisor.sh —— 后台监管：① 循环回放取证日志 ② 常驻 ACM shell 且死后自动重生
#
# 为什么需要它（三条铁律，全是实测踩出来的）
# ----------------------------------------
# ① 不能只回放一次：gadget 在开机 3~5 s 就绑定，但宿主往往几十秒后才打开串口；
#    串口没被打开时写 ttyGS0 的数据被直接丢弃（实测 COM4 打开后 0 字节）。
# ② shell 必须常驻、不能配 sleep：tty 一旦没有进程打开，宿主侧 IN/OUT 端点就 NAK，
#    WriteFile 直接超时（实测 pyserial Write timeout）。
# ③ shell 必须能自动重生：/msc.sh 导出 UFS 分区前要 `echo "" > UDC` 解绑 gadget，
#    而 shell 的 stdin/stdout 正是 ttyGS0 → 会被 SIGHUP 打死。没有重生，解绑一次
#    就永久失去控制台，只能长按电源键重启（已经踩过一次）。

BB=/bin/busybox
LOG=/tmp/probe.log

$BB mkdir -p /tmp /dev/pts 2>/dev/null
[ -f "$LOG" ] || cp /probe.log "$LOG" 2>/dev/null

# ---- ① 日志回放：宿主一连上就能收到完整取证 ----
(
	sleep 2
	while : ; do
		[ -e /tmp/serial-taken ] && exit 0     # 宿主接管后停止，避免和命令抢线路
		$BB cat "$LOG" > /dev/ttyGS0 2>/dev/null
		sleep 6
	done
) &

# ---- ② ACM shell：超时未出现 ttyGS0 就重试，退出后重生 ----
(
	sleep 3
	while : ; do
		if [ -c /dev/ttyGS0 ]; then
			env PATH=/bin $BB sh -i < /dev/ttyGS0 > /dev/ttyGS0 2>&1
		else
			sleep 2
		fi
		sleep 1
	done
) &

exit 0