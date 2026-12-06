#!/bin/busybox sh
# rootfs-probe.sh v10: keep the known-good boot usable for pstore recovery.
# No raw MMIO reads: a bus stall in the recovery boot destroys the comparison.
# Keep full pstore files in sysfs for USB retrieval; show only a short summary.

BB=/bin/busybox
R=/tmp/res
: > $R

$BB dmesg -n 1
$BB mkdir -p /dev/pts
$BB mount -t devpts devpts /dev/pts 2>/dev/null ||
	$BB mount -t devpts -o newinstance devpts /dev/pts 2>/dev/null

printf '\033[2J\033[H'
echo "##### cas 5.15.148  probe v10  #####"

# sysfs provides the mount point, not the pstore filesystem contents.
echo "--- [0] pstore ---" >> "$R"
if ! $BB grep -q ' /sys/fs/pstore pstore ' /proc/mounts; then
	$BB mount -t pstore pstore /sys/fs/pstore >> "$R" 2>&1 || :
fi
if $BB grep -q ' /sys/fs/pstore pstore ' /proc/mounts; then
	$BB ls -l /sys/fs/pstore/ 2>&1 | $BB head -n 4 >> "$R"
else
	echo 'pstore is not mounted' >> "$R"
fi

echo "--- [0b] console-ramoops tail ---" >> $R
for f in /sys/fs/pstore/console-ramoops-0 /sys/fs/pstore/console-ramoops; do
	[ -f "$f" ] || continue
	$BB tail -n 4 "$f" >> $R
	break
done

echo "--- [0c] dmesg-ramoops tail ---" >> $R
for f in /sys/fs/pstore/dmesg-ramoops-0 /sys/fs/pstore/dmesg-ramoops; do
	[ -f "$f" ] || continue
	$BB tail -n 3 "$f" >> $R
	break
done

echo "--- [0d] CASLASTLOG (内核自报的上一轮日志) ---" >> $R
$BB dmesg | $BB grep -a 'CASLASTLOG' | $BB tail -n 3 >> $R

# ------------------------------------------------- [1] 上一轮死前的内核行
# 复位前最后写进 printk 的东西一定会进 dmesg 环形缓冲（若没被清）
echo "--- [1] pstore console 里的 Exception/abort 行 ---" >> $R
for f in /sys/fs/pstore/console-ramoops-0 /sys/fs/pstore/console-ramoops; do
	[ -f "$f" ] || continue
	$BB grep -aiE 'CASBEAT|Exception|abort|SError|Unhandled|panic|Internal error|Unable to handle' "$f" | $BB tail -n 3 >> $R
	break
done

# ------------------------------------------------- [2] pinctrl 状态
echo "--- [2] pinctrl ---" >> $R
$BB dmesg | $BB grep -a 'CASDBG' | $BB tail -n 3 >> $R
$BB dmesg | $BB grep -aE 'sm8250-pinctrl.*prob|gpiochip' | $BB tail -n 3 >> $R

# ------------------------------------------------- [3] probe 失败清单
echo "--- [3] failures ---" >> $R
$BB dmesg | $BB grep -aE 'probe of .* failed|failed with error' | $BB tail -n 4 >> $R

# ------------------------------------------------- [4] counts
# ⚠️ 只用纯 sysfs 目录计数，**不读任何会触发硬件访问的文件**：
#    · /sys/kernel/debug/gpio      → msm_gpio_dbg_show()，逐条 GPIO 做 MMIO ← 已证死因
#    · /sys/kernel/debug/clk/clk_summary → 逐时钟回读硬件寄存器，同样危险
#    W20 黑匣子：上一次启动活到 9.731 s，死在 read() 里的 ldr w9,[x9]。
echo "--- [4] counts (sysfs only) ---" >> $R
{
	printf 'regul   : '; $BB ls /sys/class/regulator 2>/dev/null | $BB wc -l
	printf 'i2c     : '; $BB ls /sys/bus/i2c/devices 2>/dev/null | $BB wc -l
	printf 'spmi    : '; $BB ls /sys/bus/spmi/devices 2>/dev/null | $BB wc -l
	printf 'platform: '; $BB ls /sys/bus/platform/devices 2>/dev/null | $BB wc -l
	printf 'block   : '; $BB grep -c '^ *[0-9]' /proc/partitions 2>/dev/null
} >> $R

# ------------------------------------------------- [5] gpio counts ONLY
# ⚠️ 绝对不要读 /sys/kernel/debug/gpio —— 它走 msm_gpio_dbg_show()，
#    会对每条 GPIO 做 MMIO 读，正是历史上把自己弄死的那条 b9400129。
#    W20 黑匣子已证明这一点：死前栈是 el0_svc → invoke_syscall（用户态读文件触发的）。
echo "--- [5] gpio ---" >> $R
printf 'gpiochips: ' >> $R
$BB ls -d /sys/class/gpio/gpiochip* 2>/dev/null | $BB wc -l >> $R

$BB dmesg -n 7
$BB cat $R
echo ""

echo "=== probe v10 done. Full pstore records: /sys/fs/pstore ==="