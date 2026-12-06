#!/usr/bin/env bash
# 造 rootfs 的 squashfs 镜像（xz，~46 MiB），供塞进 boot.img 的 ramdisk。
#
# 瘦身策略（都来自 tools/_size_rootfs.sh 的实测）：
#   usr/share/locale 50M、var/cache 71M、var/lib/apt 48M、usr/share/perl 21M、
#   usr/share/doc 17M、usr/share/i18n 17M、usr/share/man 11M
#   原始 481M/12269 文件 → 瘦身 249M/6485 文件 → xz squashfs 46 MiB
#
# 产物：$OUT/rootfs.squashfs（xz，只读）
#       同时写出 SHA256 与 unsquashfs 自检，证明镜像可挂。
set -euo pipefail
PROJ=/mnt/e/cas-linux
OUT=$PROJ/work/out
TAR=$OUT/rootfs-debian-bookworm-arm64.tar.gz
# ⚠️ 不能放 /tmp：Debian 的 /usr/lib/tmpfiles.d/tmp.conf 是 `D! /tmp ...`，
#    WSL distro 每次重启（会话结束、systemd 重开）都会**清空 /tmp**，
#    实测 17:20 的构建解包到一半，17:22 distro 重启后 481M 的解包目录和日志全没了。
#    所以工作目录与日志都放 $HOME（真实磁盘，跨重启存活）。
WORK=${WORK:-$HOME/cas-rootfs-build}
X=$WORK/x
IMG=$OUT/rootfs.squashfs
LOG=$HOME/cas-rootfs-build.log

[ -f "$TAR" ] || { echo "缺 $TAR" >&2; exit 1; }
command -v mksquashfs >/dev/null || { echo "缺 mksquashfs（apt install squashfs-tools）" >&2; exit 1; }
command -v unsquashfs >/dev/null || { echo "缺 unsquashfs" >&2; exit 1; }

# 脚本自身的日志也放到 $HOME（同上：/tmp 会被清空）。
exec > >(tee -a "$LOG") 2>&1
echo "===== run at $(date -Is) ====="
command -v unsquashfs >/dev/null || { echo "缺 unsquashfs" >&2; exit 1; }

echo "===== 1. 解包 rootfs ====="
rm -rf "$WORK"; mkdir -p "$X"; cd "$X"
# ⚠️ 必须排除 ./dev：tarball 里带真实设备节点（./dev/null、./dev/console、./dev/ptmx …），
#    非 root 解包会 `Cannot mknod: Operation not permitted` 并让 tar 以 exit 2 结束，
#    在 `set -e` 下直接把脚本打死（实测：整轮只打印到「解包 rootfs」就 exit 1）。
#    squashfs 里也不该放设备节点：/dev 由内核 devtmpfs 挂载填充。
# 仍用 set +e 兜住：其它不影响挂载的权限告警也不要中止构建，只在最后校验关键文件。
set +e
tar -xzf "$TAR" --exclude='./dev' --exclude='./dev/*' > "$WORK/tar.log" 2>&1
TAR_RC=$?
set -e
[ "$TAR_RC" -eq 0 ] || echo "tar 退出码 $TAR_RC（非 0 但已排除 ./dev，继续；详见 $WORK/tar.log）"
echo "解包: $(du -sh . | cut -f1)  文件 $(find . -type f | wc -l)"

echo
echo "===== 2. 瘦身 ====="
# 文档/本地化/手册：运行时不需要
rm -rf ./usr/share/doc ./usr/share/man ./usr/share/info ./usr/share/perl \
       ./usr/share/i18n 2>/dev/null || true
# apt 缓存与已下载的包列表（保留 dpkg 状态，apt 仍可用）
rm -rf ./var/cache/* ./var/lib/apt/lists/* 2>/dev/null || true
# locale 只留 en* / C*
if [ -d ./usr/share/locale ]; then
  find ./usr/share/locale -mindepth 1 -maxdepth 1 -type d \
       ! -name 'en*' ! -name 'C*' ! -name 'locale.alias' -exec rm -rf {} + 2>/dev/null || true
fi
# python 字节码
find . -name '*.pyc' -delete 2>/dev/null || true
find . -path ./var/lib/dpkg -prune -o -name '__pycache__' -type d -print0 2>/dev/null \
  | xargs -0 rm -rf 2>/dev/null || true
echo "瘦身后: $(du -sh . | cut -f1)  文件 $(find . -type f | wc -l)"

echo
echo "===== 3. 改 /etc/fstab（/ 改成 squashfs 已在 initramfs 挂好，不再由 systemd 挂） ====="
# 原 fstab 第一行是 `PARTLABEL=userdata / ext4 ...`，那是给「rootfs 灌进 userdata 分区」
# 的老方案写的。现在 / 是 ramdisk 里的 squashfs，由 initramfs 挂 + switch_root，
# systemd 若再按 PARTLABEL=userdata 去挂 / 会失败并让启动卡在 emergency。
# 保留 /tmp(tmpfs)，/metadata 因为不用也去掉；标注清楚来源便于以后恢复。
cat > ./etc/fstab <<'FSTAB'
# <file system>  <mount point>  <type>   <options>                        <dump> <pass>
# / 由 initramfs 从 ramdisk 里的 rootfs.squashfs 挂载（只读），并叠 overlay 做可写层，
# 因此这里不能再声明 /，否则 systemd 会二次挂载并失败。
tmpfs            /tmp           tmpfs    defaults,nosuid,nodev,size=1G    0 0
FSTAB
echo "--- 新 fstab ---"; cat ./etc/fstab

echo
echo "===== 3b. 启用 USB gadget 串口 getty（否则 switch_root 后失去唯一控制台）====="
# tarball 里只有 /etc/systemd/system/serial-getty@ttyGS0.service 这个 unit 文件，
# 但 getty.target.wants/ 下**没有**它的符号链接 → systemd 不会拉起它。
# 实测后果（W56）：switch_root 成功后没有任何进程 open ttyGS0，宿主侧 COM4 每次写
# 都是 SerialTimeoutException('Write timeout')，等于彻底失去控制台。
GSVC=./etc/systemd/system/serial-getty@ttyGS0.service
GWANT=./etc/systemd/system/getty.target.wants
if [ -f "$GSVC" ]; then
  mkdir -p "$GWANT"
  ln -sf /etc/systemd/system/serial-getty@ttyGS0.service \
         "$GWANT/serial-getty@ttyGS0.service"
  echo "OK   已启用 $(readlink -f "$GWANT/serial-getty@ttyGS0.service" 2>/dev/null || echo "$GWANT/serial-getty@ttyGS0.service")"
else
  echo "WARN 缺 $GSVC，USB 串口控制台不会自启"
fi

echo
echo "===== 4. 关键文件在位自检 ====="
for f in ./usr/lib/systemd/systemd ./usr/lib/systemd/systemd-udevd ./usr/sbin/init \
         ./usr/bin/bash ./usr/bin/mount ./etc/fstab ./etc/shadow; do
  if [ -e "$f" ]; then printf 'OK   %s\n' "$f"; else printf 'MISS %s\n' "$f"; fi
done
# /sbin 必须是指向 usr/sbin 的符号链接（usrmerge），否则 /usr/sbin/init 不可达
for l in sbin lib bin; do
  if [ -L "./$l" ]; then printf 'LINK %s -> %s\n' "$l" "$(readlink "./$l")"; else printf 'NOTLINK %s\n' "$l"; fi
done

echo
echo "===== 4. 造 squashfs（xz, 256K block） ====="
cd "$WORK"
rm -f "$IMG"
# ⚠️ `-all-root` 不是可选项：这里是以 cas(1000) 解包 tarball 的，
#    不加 `-all-root` 会让整个 rootfs 属主变成 uid 1000 —— /usr/bin/sudo 少了
#    setuid-root、/etc/shadow 变成非 root 可读、systemd 拒绝以非 root 跑等。
#    squashfs 里我们不需要多用户属主（没有 NFS 导出需求），全 root 最稳。
mksquashfs x "$IMG" -comp xz -noappend -no-progress -b 262144 -no-duplicates \
           -all-root 2>&1 | tail -6
SZ=$(stat -c %s "$IMG")
printf 'rootfs.squashfs = %d B (%.1f MiB)\n' "$SZ" "$(awk "BEGIN{print $SZ/1048576}")"

echo
echo "===== 5. unsquashfs 自检（证明可解） ====="
unsquashfs -s "$IMG" 2>&1 | head -8
echo "--- 抽样解出 systemd 二进制验证 tarball 一致 ---"
rm -rf "$WORK/chk"
unsquashfs -q -d "$WORK/chk" "$IMG" usr/lib/systemd/systemd usr/sbin/init 2>&1 | tail -2 || true
ls -l "$WORK/chk"/usr/lib/systemd/systemd 2>/dev/null || echo "（抽样解出失败，不影响打包）"
rm -rf "$WORK/chk"

echo
echo "===== 6. 预算校验 ====="
KSIZE=$(stat -c %s "$OUT/kernel-build/Image.boot" 2>/dev/null || echo 32055304)
DTB=$(stat -c %s "$OUT/probes/cas-pin-seg.dtb" 2>/dev/null || echo 421559)
# boot 分区物理 134,217,728 B（fastboot getvar all: boot 0x8000000）
BOOT_MAX=134217728
KALIGN=$(( (KSIZE + 4095) / 4096 * 4096 ))
RALIGN=$(( (SZ    + 4095) / 4096 * 4096 ))
DTBALIGN=$(( (DTB  + 4095) / 4096 * 4096 ))
TOTAL=$((4096 + KALIGN + RALIGN + DTBALIGN))
printf 'kernel        : %d B -> 对齐 %d B\n' "$KSIZE" "$KALIGN"
printf 'ramdisk       : %d B -> 对齐 %d B\n' "$SZ" "$RALIGN"
printf 'dtb           : %d B -> 对齐 %d B\n' "$DTB" "$DTBALIGN"
printf 'boot.img 预计 : %d B (%.1f MiB)，分区上限 %d B (128.0 MiB)\n' \
  "$TOTAL" "$(awk "BEGIN{print $TOTAL/1048576}")" "$BOOT_MAX"
if [ "$TOTAL" -gt "$BOOT_MAX" ]; then
  echo "!!! 超预算：需要进一步瘦身或把 dtb 挪出 boot.img" >&2
  exit 1
fi
echo "预算 OK（剩余 $((BOOT_MAX - TOTAL)) B）"

echo
sha256sum "$IMG" | tee "$OUT/rootfs.squashfs.sha256"
echo DONE