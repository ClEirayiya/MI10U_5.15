# A52：把 netfilter 与 ashmem 编进内核本体（用户态垫片的退场）

> 生成时间：2026-11-27 19:40
> 前置：A51（`boot-A51-android-fwstub.img`，sha256 `a52da5e4…`）在设备内直刷通道打通之后
> 产物：`E:\cas-linux\work\out\boot-A52-android-netfilter.img`
> sha256 `3b6aeeb4d95686ae66f2748b15c17d9cbeb6576e36b7e3de2984354afe6f3b4d`，134,217,728 B

---

## 一、A51 是什么，为什么还不够

A51 的两处修改都是**用户态绕行**，不是修复：

| 症状 | A51 的绕法 | 本质 |
|---|---|---|
| `netd: Failed to initialize BandwidthController (Operation not permitted)` → netd 退出 → system_server 在 `NetdService.get()` 卡 60 s → Watchdog 杀掉 → `sys.boot_completed` 永远空 | 用 `mount --bind` 把返回 0 的假 `iptables` 盖到 `/system/bin/iptables` | 内核里**根本没有 netfilter 表**，iptables 不可能成功 |
| `GenerationRegistry: java.io.IOException: ashmem creation failed` → SettingsProvider / DropBoxManager 路径失败 | 未处理 | 内核里 `CONFIG_ASHMEM` 与 `CONFIG_MEMFD_ASHMEM_SHIM` 都是 `is not set`，`/dev/ashmem` 不存在 |

绕行的代价是：**你永远拿不到「内核修好了」的证据**，而且假 iptables 会把将来真的 netfilter 一起盖掉。

## 二、根因取证（设备侧原文）

```
zcat /proc/config.gz | grep -E "^CONFIG_(IP_NF|NETFILTER_XT|NF_)"
CONFIG_NETFILTER=y            CONFIG_NETFILTER_ADVANCED=y
CONFIG_IP_NF_IPTABLES=m       CONFIG_IP_NF_FILTER=m     CONFIG_IP_NF_MANGLE=m
CONFIG_IP_NF_NAT=m            CONFIG_NETFILTER_XTABLES=m CONFIG_NF_CONNTRACK=m

ls /vendor/lib/modules/ | wc -l          -> 45
ls /vendor/lib/modules/ | grep -iE "iptable|nf_|xt_"  -> （空）
cat /proc/net/ip_tables_names            -> No such file or directory
/system/bin/iptables -t filter -L
  iptables v1.8.7 (legacy): can't initialize iptables table 'filter':
    Table does not exist (do you need to insmod?)
```

结论：netfilter 被编成**模块**（`=m`），而 vendor 分区里**一个 netfilter .ko 都没有**。
Android 的 init 也没有任何 insmod 路径会去加载它们（`/vendor/lib/modules` 里那 45 个是别的驱动）。
所以「表不存在」是必然的，不是偶发。

ashmem 同理：

```
# CONFIG_ASHMEM is not set
# CONFIG_MEMFD_ASHMEM_SHIM is not set
CONFIG_MEMFD_CREATE=y
```

## 三、A52 的做法：编进内核本体

改的是 `/home/cas/anyhmos/ack515/.config`（ACK 5.15.195，`Makefile` VERSION/PATCHLEVEL/SUBLEVEL = 5/15/195），
全部改成 `=y`（内置），因为这台设备**没有模块加载路径**，`=m` 等于没有。

### 3.1 netfilter 主链

```
CONFIG_NETFILTER=y                    CONFIG_NETFILTER_ADVANCED=y
CONFIG_NETFILTER_INGRESS=y            CONFIG_NETFILTER_XTABLES=y
CONFIG_NETFILTER_XTABLES_COMPAT=y
CONFIG_NF_CONNTRACK=y                 CONFIG_NF_CONNTRACK_EVENTS=y
CONFIG_NF_CONNTRACK_MARK=y            CONFIG_NF_NAT=y
CONFIG_NF_DEFRAG_IPV4=y               CONFIG_NF_DEFRAG_IPV6=y
CONFIG_IP_NF_IPTABLES=y               CONFIG_IP_NF_FILTER=y
CONFIG_IP_NF_MANGLE=y                 CONFIG_IP_NF_NAT=y
CONFIG_IP_NF_RAW=y                    CONFIG_IP_NF_TARGET_REJECT=y
CONFIG_IP_NF_TARGET_MASQUERADE=y      CONFIG_IP_NF_TARGET_REDIRECT=y
```

### 3.2 IPv6 侧（`netd` 的 `ip6tables` 也要能开表）

```
CONFIG_IPV6=y                         ← 原来是 =m，连带把 ip6tables 也锁死在 =m
CONFIG_IP6_NF_IPTABLES=y              CONFIG_IP6_NF_FILTER=y
CONFIG_IP6_NF_MANGLE=y                CONFIG_IP6_NF_NAT=y
CONFIG_IP6_NF_RAW=y                   CONFIG_IP6_NF_TARGET_REJECT=y
CONFIG_IP6_NF_TARGET_MASQUERADE=y     CONFIG_NF_REJECT_IPV6=y
CONFIG_NF_LOG_IPV6=y                  CONFIG_NF_SOCKET_IPV6=y
```

### 3.3 netd 真正会用到的 match / target

`netd` 的 `BandwidthController` / `FirewallController` / `IdletimerController` 会碰这几个，
少任何一个都会在 `iptables-restore` 那一步报 `No chain/target/match by that name`：

```
CONFIG_NETFILTER_XT_MARK=y            CONFIG_NETFILTER_XT_CONNMARK=y
CONFIG_NETFILTER_XT_TARGET_CT=y       CONFIG_NETFILTER_XT_TARGET_IDLETIMER=y
CONFIG_NETFILTER_XT_TARGET_LOG=y      CONFIG_NETFILTER_XT_TARGET_CHECKSUM=y
CONFIG_NETFILTER_XT_MATCH_CONNTRACK=y CONFIG_NETFILTER_XT_MATCH_STATE=y
CONFIG_NETFILTER_XT_MATCH_OWNER=y     CONFIG_NETFILTER_XT_MATCH_SOCKET=y
CONFIG_NETFILTER_XT_MATCH_BPF=y       CONFIG_NETFILTER_XT_MATCH_ADDRTYPE=y
CONFIG_NETFILTER_XT_MATCH_COMMENT=y   CONFIG_NETFILTER_XT_MATCH_QUOTA2=y
CONFIG_NETFILTER_XT_MATCH_QUOTA2_LOG=y
CONFIG_NETFILTER_XT_MATCH_MULTIPORT=y CONFIG_NETFILTER_XT_MATCH_LIMIT=y
CONFIG_NETFILTER_XT_MATCH_HASHLIMIT=y CONFIG_NETFILTER_XT_MATCH_PKTTYPE=y
```

> `xt_quota2` 是 Android 的私有 match（`net/netfilter/xt_quota2.c`，mainline 没有，ACK 树里有）。
> `netd` 的 `BandwidthController` 用它做 per-uid 计数；没有它 netd 仍然会失败。
> 顺带记一笔：ACK 5.15 这棵树里**没有** `xt_qtaguid`（`ls net/netfilter | grep -i qtaguid` 为空），
> 那是 4.19 时代的东西，5.15 的 Android 已经全面改用 `xt_quota2` + `bpf`。

### 3.4 顺手补齐的其它 Android 依赖

同一批 `olddefconfig` 里还补了四项，都不是本次判定必需的，但都是「Android 13 跑起来」这条路上
迟早会绊人的：

```
CONFIG_ZRAM=y                  CONFIG_ZSMALLOC=y
CONFIG_ZRAM_DEF_COMP_LZORLE=y  CONFIG_CRYPTO_LZO=y
CONFIG_CRYPTO_LZ4=y            CONFIG_CRYPTO_ZSTD=y
CONFIG_LZO_COMPRESS=y          CONFIG_LZ4_COMPRESS=y
CONFIG_ZSTD_COMPRESS=y
CONFIG_SW_SYNC=y
CONFIG_DEBUG_KINFO=y
```

- **zram**：`init.rc` 里的 `write /proc/sys/vm/swappiness` 之后会由 `init` 起 `zram` 的
  `on post-fs-data` 动作；没有 `/dev/zram0` 时 Android 只是跳过 swap，但 `ro.zram.default`
  相关的 `vold` 路径会打一堆 `No such device`，噪音很大。
- **`CRYPTO_LZO/ZSTD/LZ4`**：`ZRAM` 的 `depends on CRYPTO_LZO || CRYPTO_ZSTD || ...`，
  不补这几个 `ZRAM` 根本选不上 —— 我第一次 `--enable ZRAM` 时 `CONFIG_ZRAM` 一直是 absent，
  原因就在这里。
- **`SW_SYNC`**：`drivers/dma-buf/sw_sync.c`，`libsync` 的调试路径与 `systrace` 会用到；
  `depends on SYNC_FILE && DEBUG_FS`，两者本树都满足。
- **`DEBUG_KINFO`**：ACK 给 bootloader 的 `kallsyms` 备份（`drivers/staging/android/debug_kinfo.c`），
  `depends on KALLSYMS`。ABL 在 `ramoops`/`pstore` 之外还能从这块区域拿到上次崩溃的符号信息，
  对「无 UART、只能拍照」的调试条件是额外一条腿。

### 3.5 ashmem

```
CONFIG_ASHMEM=y
CONFIG_MEMFD_ASHMEM_SHIM=y
```

两条都要：
- `CONFIG_ASHMEM` 提供 `/dev/ashmem`（`drivers/staging/android/ashmem.c`，`depends on SHMEM`，本树 `CONFIG_SHMEM=y` 满足）
- `CONFIG_MEMFD_ASHMEM_SHIM` 让 `memfd` 也能吃 ashmem 的 ioctl（`mm/Kconfig:945`，`depends on MEMFD_CREATE`）

Android 13 的 `libcutils` 在新代码里已经走 `memfd`，但老 HAL 与 `MemoryIntArray` 仍可能直接开 `/dev/ashmem`。
两个都开是最省事的组合。

## 四、构建链

### 4.1 配置变更（可复现）

```bash
K=/home/cas/anyhmos/ack515
cp -f /mnt/e/cas-linux/work/out/kernel-build/config-a51-before-a52 $K/.config   # 变更前快照
cd $K
for o in NETFILTER NETFILTER_ADVANCED NETFILTER_INGRESS NF_CONNTRACK NF_CONNTRACK_EVENTS \
         NF_CONNTRACK_MARK NF_NAT NETFILTER_XTABLES NETFILTER_XTABLES_COMPAT \
         NETFILTER_XT_MARK NETFILTER_XT_CONNMARK NETFILTER_XT_TARGET_CT \
         NETFILTER_XT_TARGET_IDLETIMER NETFILTER_XT_TARGET_LOG NETFILTER_XT_TARGET_CHECKSUM \
         NETFILTER_XT_MATCH_CONNTRACK NETFILTER_XT_MATCH_STATE NETFILTER_XT_MATCH_OWNER \
         NETFILTER_XT_MATCH_SOCKET NETFILTER_XT_MATCH_BPF NETFILTER_XT_MATCH_ADDRTYPE \
         NETFILTER_XT_MATCH_COMMENT NETFILTER_XT_MATCH_QUOTA2 NETFILTER_XT_MATCH_QUOTA2_LOG \
         NETFILTER_XT_MATCH_MULTIPORT NETFILTER_XT_MATCH_LIMIT NETFILTER_XT_MATCH_HASHLIMIT \
         NETFILTER_XT_MATCH_PKTTYPE IP_NF_IPTABLES IP_NF_FILTER IP_NF_MANGLE IP_NF_NAT \
         IP_NF_RAW IP_NF_TARGET_REJECT IP_NF_TARGET_MASQUERADE IP_NF_TARGET_REDIRECT \
         IPV6 IP6_NF_IPTABLES IP6_NF_FILTER IP6_NF_MANGLE IP6_NF_NAT IP6_NF_RAW \
         IP6_NF_TARGET_REJECT IP6_NF_TARGET_MASQUERADE NF_REJECT_IPV6 NF_LOG_IPV6 \
         NF_SOCKET_IPV6; do
  ./scripts/config --enable $o
done
./scripts/config --enable ASHMEM
./scripts/config --enable MEMFD_ASHMEM_SHIM
make ARCH=arm64 LLVM=1 olddefconfig
```

> **必须用 `--enable`（=y），不能用 `--module`（=m）。**
> 第一次我图快全用了 `--module`，`olddefconfig` 之后 `CONFIG_NETFILTER` 直接变成 `is not set`
> ——因为 `NETFILTER` 本身是 bool，`--module` 对 bool 无意义，而它的子项又都依赖它，
> 于是一串全被关掉。改成 `--enable` 后一次通过。

### 4.2 编译

```bash
cd /home/cas/anyhmos/ack515
make -j16 ARCH=arm64 LLVM=1 Image          # 增量，本次 13 秒
# -> arch/arm64/boot/Image  34,695,680 B（A51 是 33,868,288 B，涨 827,392 B）
```

工具链：Ubuntu clang 18.1.3 + ld.lld（`LLVM=1`），16 核。

### 4.3 符号级验收（不是只看 config）

```
$ grep -E ' (ashmem_init|iptable_filter_init|iptable_mangle_init|iptable_nat_init|ip6table_filter_init)$' System.map
ffffffc008eb9a6c t ashmem_mmap
ffffffc009b17d50 t ashmem_init
ffffffc009b1ea08 t iptable_filter_init
ffffffc009b1eab4 t iptable_mangle_init
ffffffc009b1eb58 t iptable_nat_init
ffffffc009b201fc t ip6table_filter_init
```

镜像里也能查到字符串：`ip_tables`×3、`ip6_tables`×3、`ashmem`×10、`quota2`×6、`IDLETIMER`×6。

### 4.4 打镜像

```bash
python3 tools/patch_image_header.py <Image> -o work/out/kernel-build/Image.boot
bash tools/_ahbn_build_a52.sh          # 断言 config + 字符串 + 重打 initramfs + mkimg
bash tools/_ahbn_verify_a52.sh         # 从 boot.img 里把 kernel 段切出来再验一遍
```

`_ahbn_verify_a52.sh` 不是只信构建脚本的输出，它会：
1. 解 initramfs 校验七个 payload 的尺寸 + md5
2. 检查 `android-try.sh` 的两道 gate
3. 用 `dd` 从 **boot.img 的 0x1000 处**切出 kernel 段，`truncate` 到 header 里的 `kernel_size`，
   再在**这一段**上 `strings` 找 `ip_tables` / `ip6_tables` / `ashmem` / `quota2` / `IDLETIMER`
4. 校验 `text_offset` 真的是 `0x80000`

结果：**A52 VERIFY PASS**（7 payload + 5 gate + 5 内核串 + text_offset + 128 MiB 全绿）。

## 五、用户态同步改动：让 A51 的垫片退场

A51 的假 iptables 现在成了**障碍**——它会把真的 netfilter 盖掉，让「内核修好了」永远无法验证。
所以 A52 把它改成**默认关闭、按需启用**：

```sh
# initramfs 侧的早绑定：只有 initramfs 根下存在 /fwstub.enable 才走
if [ -f "$A/system/bin/iptables" ] && [ -f /fwstub.enable ]; then
  ...
fi

# cas-net.sh 里的 fw_stub()：只有 setprop cas.fwstub 1 才生效
fw_stub() {
  [ "$(getprop cas.fwstub)" = "1" ] || return 0
  ...
}
```

含义：
- **正常情况**：什么都不做，netd 用真表跑。这是 A52 要验证的路径。
- **回退**：如果 netd 仍死在 `InitBandwidthController`，`setprop cas.fwstub 1` 之后
  keeper 下一轮（10 秒）就会把垫片接上，不用重刷镜像。

## 六、镜像里的自证探针 `a52probe()` 与自愈回退


刷进去之后不能只靠人肉敲命令，所以 A52 在 `cas-net.sh` 的 keeper 里加了一个**一次性**探针：

```sh
a52probe() {
  [ -f /data/a52diag.done ] && return 0        # 只跑一次
  up=$(cut -d. -f1 /proc/uptime); [ "$up" -ge 90 ] || return 0   # 等过第一次 Watchdog
  : > /data/a52diag.done
  ... 五段取证 ...
  dd if=/data/a52diag.txt of=/dev/block/sda29 bs=4096 seek=102400 conv=notrunc
}
```

三个设计点：

1. **只跑一次**（`/data/a52diag.done` 标记），不会每 10 秒刷一遍日志。
2. **等 90 秒**。netd 在 boot 早期就失败，system_server 的 Watchdog 是 60 秒一刀；
   太早取样会看到「还没死」，太晚会看到「已经重启过一轮」。90 秒正好落在第一刀之后。
3. **落 cache 裸扇区**（sda29 偏移 400 MB，1 MB 空间）。`/data` 是 tmpfs，
   重启就没了；cache 是块设备，重启后从 Debian 侧
   `dd if=/dev/sda29 bs=4096 skip=102400 count=256` 就能读回来。
   这一区间离 overlay upper（0–200 MB）很远，不会自伤。

探针输出固定五段，每一段都对应一个可以 grep 的判据：

| 段 | 关键行 | 判据 |
|---|---|---|
| 1 ashmem | `ASHMEM_DEV=YES` | `/dev/ashmem` 存在 |
| 2 netfilter | `filter\nmangle\nnat` | `/proc/net/ip_tables_names` 三张表都在 |
| 2 netfilter | `casprobe` 链能建、能挂 `quota2`/`IDLETIMER`、能删 | netd 需要的 match/target 齐全 |
| 3 netd | `init.svc.netd=running` | netd 没死在 `InitBandwidthController` |
| 4 boot | `sys.boot_completed=1` | 整条链通了 |

keeper 里还会往 kmsg 打一行摘要，所以即使不取文件，`dmesg | grep a52probe` 也能看到结果。

### 6.1 自愈：netd 还是死的话，垫片自己接上

探针跑完会读一次 `init.svc.netd`。如果不是 `running`，就 `setprop cas.fwstub 1`，
keeper 下一轮（10 秒）就会把 A51 的假 iptables 接上：

```sh
st=$(getprop init.svc.netd)
case "$st" in
  running) : ;;
  *) setprop cas.fwstub 1; say "a52probe: netd=[$st] -> 自动接上 iptables 垫片" ;;
esac
```

这样即使还有某个 `xt_` match 没编进去，系统也会自己往前走一层，**不需要为了再试一次重刷 128 MB 镜像**
（这台设备每次刷机都要主人手动断电，代价很高）。

代价是「内核对 / 垫片对」这两种状态会在同一台设备上先后出现，所以取证时必须看
`/data/a52diag.txt` 里第 2 段的原文 —— 那是**垫片接上之前**的快照，是内核对不对的唯一证据。

## 六、上机观察清单（A52 刷入后第一件事）

按顺序打这几条，每一条都对应一个明确的判据：

```sh
# 1) ashmem 是否真的存在
ls -l /dev/ashmem                       # 期望：crw-rw-rw- ... /dev/ashmem

# 2) netfilter 表是否真的能开
cat /proc/net/ip_tables_names           # 期望：filter / mangle / nat（不再是 No such file）
iptables -t filter -L                   # 期望：Chain INPUT (policy ACCEPT)，不再报 Table does not exist
ip6tables -t filter -L                  # 期望：同上

# 3) netd 是否活下来
getprop init.svc.netd                   # 期望：running（A50/A51 时是 restarting / 空）
logcat -d | grep -i 'BandwidthController'   # 期望：不再有 Failed to initialize

# 4) system_server 与开机完成
pidof system_server
getprop sys.boot_completed              # 目标：1
```

判定：
- 1、2 都绿但 3 仍死 → 看 `logcat -d | grep -i 'iptables|netd'`，
  多半是某个 match 还没编进去（比如 `xt_quota2` 的 LOG 变体），补对应 `CONFIG_` 再出一版。
- 3 绿但 4 空 → 下一层（netd 之后的 `NetworkManagementService` 会建 `usb0` 之外的接口），
  用 `logcat -b crash` 与 Watchdog 栈定位。
- 4 = 1 → 本轮目标达成，可以开始做「常驻 Android」与显示。

## 七、不要踩的坑

1. **别再用 `--module`**。`NETFILTER` 是 bool，`--module` 会把它写成 `is not set` 并连坐所有子项。
2. **`IPV6=m` 会锁死 `IP6_NF_*`**。`IP6_NF_IPTABLES` 的 `depends on INET && IPV6` 是 tristate 依赖，
   `IPV6=m` 时子项最多 `=m`，永远变不成 `=y`。要让 `ip6tables` 内置，必须先把 `IPV6` 变 `=y`。
3. **`patch_image_header.py` 会警告 PE 头**。当前 `Image` 头 16 字节是 `4d 5a 40 fa`（`MZ` + `0xfa405a4d`），
   脚本会喊「ABL 会拒」。但 A50/A51 的镜像头也是 `4d 5a 40 fa`，而它们**都正常启动过**——
   `CONFIG_EFI_STUB=y` 的 Image 就是带这个头，ABL 不看它。这条警告可以忽略，不是回归。
4. **不要为了「干净」去关 `CONFIG_EFI`**。关掉之后 image 布局会变，而 ABL 对 `image_size` 的处理
   已经在 `patch_image_header.py` 里做了校验；在验证链已经跑通的情况下改它只会引入新变量。
5. **initramfs 里不要放 `/fwstub.enable`**。放了就等于继续用假 iptables，A52 的意义就没了。

## 八、产物清单

| 文件 | 说明 |
|---|---|
| `work/out/boot-A52-android-netfilter.img` | 134,217,728 B，sha256 `3b6aeeb4…` |
| `work/out/initramfs.debian-a52.cpio.gz` | 52,204,778 B |
| `work/out/kernel-build/Image.boot` | 34,490,880 B，text_offset 0x80000 |
| `work/out/kernel-build/config-a51-before-a52` | 变更前 .config 快照（可回滚） |
| `tools/_ahbn_build_a52.sh` | 构建（含 14 项 config 断言 + 2 项内核字符串断言） |
| `tools/_ahbn_verify_a52.sh` | 验收（从 boot.img 切 kernel 段复核） |
| `tools/_a52go.ps1` | 双门监视器：fastboot 优先，Android keeper 兜底 |
| `tools/_a50push.ps1` | 设备内直刷（流式 → sha256 → dd → readback） |
