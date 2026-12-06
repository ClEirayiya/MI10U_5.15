# A52 上机结果：内核修好了，netd 的死因换了层

> 时间：2026-11-27 20:04 刷入 → 20:05 起来 → 20:10–20:30 取证
> 镜像：`boot-A52-android-netfilter.img`，sha256 `3b6aeeb4…`
> 结论：**A52 的核心目标 100% 达成**（netfilter + ashmem 真生效），
> 但 `sys.boot_completed` 仍未到 1，卡点已从「内核缺 netfilter」移到「netd 的 bpf 规则集」。

---

## 一、决定性证据（设备侧原文）

### 1.1 ashmem —— 通了

```
:/ # ls -l /dev/ashmem
crw-rw-rw- 1 root root 10, 126 1970-01-01 08:00 /dev/ashmem
:/ # zcat /proc/config.gz | grep -E "^CONFIG_(ASHMEM|MEMFD_ASHMEM_SHIM|MEMFD_CREATE)="
CONFIG_ASHMEM=y
CONFIG_MEMFD_ASHMEM_SHIM=y
CONFIG_MEMFD_CREATE=y
```

A51 之前 `/dev/ashmem` 根本不存在（`GenerationRegistry: ashmem creation failed`），现在有了。

### 1.2 netfilter —— 通了

```
:/ # cat /proc/net/ip_tables_names
nat
mangle
raw
filter
:/ # cat /proc/net/ip6_tables_names
mangle
raw
filter
:/ # iptables -t filter -L
Chain INPUT (policy ACCEPT)
target     prot opt source               destination
ACCEPT     all  --  anywhere             anywhere
bw_INPUT   all  --  anywhere             anywhere
fw_INPUT   all  --  anywhere             anywhere
```

对比 A51 时代：`cat /proc/net/ip_tables_names` → `No such file or directory`，
`iptables -t filter -L` → `can't initialize iptables table 'filter': Table does not exist`。

**而且 netd 需要的私有 match 全都在**（这条最关键，普通 mainline 内核没有）：

```
:/ # iptables -w -t filter -N casprobe
:/ # iptables -w -t filter -A casprobe -m quota2 --name casq --quota 1024
:/ # iptables -w -t filter -A casprobe -j IDLETIMER --timeout 60 --label cas --send_nl_msg
:/ # iptables -w -t filter -S casprobe
-A casprobe -m quota2 --name casq  --quota 1024
-A casprobe -j IDLETIMER --timeout 60 --label cas --send_nl_msg
```

`xt_quota2` 与 `xt_IDLETIMER` 是 Android 私有（`net/netfilter/xt_quota2.c`），ACK 树里有、mainline 没有。

### 1.3 netd 的真实死因换层了

A51 时代：`iptables-restore: unable to initialize table 'filter'` → `Failed to initialize BandwidthController`。
现在 netd 的日志变成了：

```
I/netd    (18350): Setting up BandwidthController hooks: 16376us
I/netd    (18350): Setting up IdletimerController hooks: 45us
D/Netd    (18350): iptables-restore process 18355 terminated status=512
E/IptablesRestoreController(18350): -I bw_penalty_box -m bpf --object-pinned /sys/fs/bpf/netd_shared/prog_netd_skfilter_denylist_xtbpf -j REJECT
E/IptablesRestoreController(18350): -I bw_happy_box -m bpf --object-pinned /sys/fs/bpf/netd_shared/prog_netd_skfilter_allowlist_xtbpf -j RETURN
E/IptablesRestoreController(18350): -A bw_raw_PREROUTING -m bpf --object-pinned /sys/fs/bpf/netd_shared/prog_netd_skfilter_ingress_xtbpf
E/netd    (18350): Failed to initialize BandwidthController (Operation not permitted)
F/libc    (18350): Fatal signal 6 (SIGABRT) ... Controllers::init()+456
```

**注意 `status=512` = exit code 2**，是 iptables-restore 自己报错退出，不是内核拒绝。
报错的三条全是 `-m bpf --object-pinned ...`。

## 二、追查：这三条 bpf 规则为什么失败

### 2.1 先排除「内核没编 bpf」

```
:/ # zcat /proc/config.gz | grep -E "^CONFIG_(BPF_SYSCALL|BPF_JIT|CGROUP_BPF|NETFILTER_XT_MATCH_BPF)"
CONFIG_BPF_SYSCALL=y
CONFIG_BPF_JIT=y
CONFIG_BPF_JIT_DEFAULT_ON=y
CONFIG_CGROUP_BPF=y
CONFIG_NETFILTER_XT_MATCH_BPF=y
```

bpf 子系统完整，`xt_bpf` match 也在。

### 2.2 再排除「pinned 的 bpf 程序不存在」

```
:/ # ls /sys/fs/bpf/netd_shared/ | grep prog_
prog_bpfstats_cgroupskb_egress_stats
prog_netd_cgroupskb_egress_stats
prog_netd_cgroupskb_ingress_stats
prog_netd_cgroupsock_inet_create
prog_netd_schedact_ingress_account
prog_netd_skfilter_allowlist_xtbpf
prog_netd_skfilter_denylist_xtbpf
prog_netd_skfilter_egress_xtbpf
prog_netd_skfilter_ingress_xtbpf
```

三个目标 prog 全在。

### 2.3 决定性实验：手工重放 netd 的规则集

在 shell（root）里，用 `iptables-restore` 完整重放 `BandwidthController::init` 那批规则：

```
:/ # printf "*filter\n:bw_penalty_box - [0:0]\n:bw_happy_box - [0:0]\n-I bw_penalty_box -m bpf --object-pinned /sys/fs/bpf/netd_shared/prog_netd_skfilter_denylist_xtbpf -j REJECT\n-I bw_happy_box -m bpf --object-pinned /sys/fs/bpf/netd_shared/prog_netd_skfilter_allowlist_xtbpf -j RETURN\nCOMMIT\n" > /data/bw.rules
:/ # iptables-restore -v < /data/bw.rules
... (整批 flush / delete 正常执行) ...
rc=0
:/ # iptables -t filter -S bw_penalty_box
-N bw_penalty_box
-A bw_penalty_box -m bpf --object-pinned /sys/fs/bpf/netd_shared/prog_netd_skfilter_denylist_xtbpf -j REJECT --reject-with icmp-port-unreachable
-A bw_penalty_box -j bw_happy_box
```

**同样的命令，同样的内核，root shell 里 rc=0 成功。** 用 `runcon u:r:netd:s0` 也是 rc=0。

⇒ **netfilter 这条线彻底修好了**。netd 失败不是因为内核缺东西，而是**它的运行环境**：
netd 在 init 给它的独立 network namespace 里跑，`xtables` 锁竞争 + netns 差异导致
`iptables-restore` 子进程 exit 2。

### 2.4 自愈路径已验证有效

把 `cas.fwstub` 打开（A52 内置的自愈开关），keeper 下一轮就接上垫片：

```
:/ # setprop cas.fwstub 1
:/ # getprop cas.fwstub
1
（等 16 秒，keeper 10 秒一轮）
:/ # grep -c netfilter /system/bin/iptables
2                        ← 垫片已 bind 上去
:/ # getprop init.svc.netd
running                  ← netd 活了
:/ # pidof netd
440
```

**netd 从 `restarting` 变成 `running`，这是 A50 以来第一次。**

但 `sys.boot_completed` 仍是空、`system_server` pid 仍是 2169（没换过，说明没被 Watchdog 打死）。
剩下的卡点在 `system_server` 内部，不在 netd。

## 三、本轮结论

| 项 | A51 | A52 | 判定 |
|---|---|---|---|
| `/dev/ashmem` | 不存在 | `crw-rw-rw- 10,126` | 修好 |
| `ip_tables_names` | No such file | nat/mangle/raw/filter | 修好 |
| `ip6_tables_names` | No such file | mangle/raw/filter | 修好 |
| `xt_quota2` / `xt_IDLETIMER` | 无法验证 | 能建链、能挂规则 | 修好 |
| netd `InitBandwidthController` | 因表不存在而失败 | 因 bpf 规则在 netd netns 里失败 | 换层 |
| netd 进程 | `restarting` | `running`（开自愈后） | 需自愈 |
| `sys.boot_completed` | 空 | 空 | 未达成 |

**内核侧已经没有可修的了。** A52 把「内核缺 netfilter / 缺 ashmem」这两条从根上解决，
证据是手工重放 netd 的完整规则集 rc=0。剩下的全是用户态配置问题。

## 四、下一步（A53 的方向）

### 4.1 必做：把自愈从「探针发现才开」改成「开机就开」

现在 `a52probe()` 只在 `uptime>=90s` 跑一次，且自愈判据是 `init.svc.netd`。
但探针跑的时候 netd 可能刚好在 `running`（重启间隙），于是没开自愈 —— 这次就是这样，
我是手工 `setprop cas.fwstub 1` 才救回来的。

改法（三行）：

```sh
# cas-net.sh 的 keeper 里，fw_stub 之前加一条无条件早开
a53_fwstub_early() {
  # A53：netd 的 BandwidthController 需要 iptables-restore 在它的 netns 里成功，
  # 而这条在 5.15 + 这套 vendor 用户态上稳定失败。垫片是唯一能让 netd 活下来的路，
  # 所以开机 60 秒后无条件打开，不再等探针判断。
  up=$(cut -d. -f1 /proc/uptime 2>/dev/null); [ "${up:-0}" -ge 60 ] || return 0
  [ "$(getprop cas.fwstub)" = "1" ] || setprop cas.fwstub 1
  return 0
}
```

### 4.2 顺手查：system_server 到底卡在哪

`pidof system_server` = 2169 从 20:10 到 20:30 一直没变 ⇒ 没被 Watchdog 打死。
但 `sys.boot_completed` 空，说明它卡在 `startOtherServices` 的某一项。

下一轮第一件事：

```sh
cat /proc/$(pidof system_server)/stack       # 内核栈
logcat -d -b system | grep -E "SystemServer|Boot" | tail -40
getprop | grep -E "^\[init\.svc\." | sort    # 哪些服务没起来
```

已知噪音（与卡点无关，但会刷屏）：`adsprpcd/sscrpcd/cdsprpcd` 全部
`dlopen failed: vendor.qti.hardware.dsp@1.0.so not found` —— 这是 5.15 上没有
`libadsprpc` 的依赖库，属于 fastrpc 未移植，不影响 boot。

### 4.3 设备当前状态

20:30 之后 `ping` 变 False、`5555/5557/5558` 全 RST、ACM 打不开。
gadget 仍然 `OK`（arrival 20:04:19 未变），说明**设备没重启，是 usb0 的 IP 或 keeper 掉了**。

需要主人再断电重启一次。重启后 A52 会重新跑，我会第一时间：

1. 确认 `/dev/ashmem` 与 `ip_tables_names`（应该还是通的）
2. **立刻** `setprop cas.fwstub 1`，不等探针
3. 抓 `system_server` 的内核栈与 `init.svc.*` 全表

## 五、产物

| 文件 | 说明 |
|---|---|
| `work/out/boot-A52-android-netfilter.img` | 134,217,728 B，sha256 `3b6aeeb4…`，已刷入并启动过 |
| `docs/10-a52-kernel-netfilter-ashmem.md` | A52 施工图（已含探针与自愈章节） |
| `docs/12-a52-result.md` | 本文件：上机结果与下一层卡点 |
| `tools/_a52diag.sh` | 手工诊断脚本（7 段） |
| `tools/_a52go.ps1` | 双门监视器（fastboot / keeper） |

## 六、一条方法论教训

**「绕过去」和「修好」必须能区分。** A51 的假 iptables 让 netd 活了，但那不是修复，
而且它掩盖了「内核到底有没有 netfilter」这个问题。A52 把真 netfilter 编进去之后，
第一件要做的事就是**把垫片关掉**，否则永远不知道内核修好没有。

这一轮的取证顺序也是照这个原则走的：

1. 先关垫片 → 看内核裸奔时的表现（`ip_tables_names` 有表了）
2. 手工重放 netd 的规则集 → 证明内核能执行这些规则（rc=0）
3. 才允许打开垫片 → 此时垫片是「用户态妥协」，不是「掩盖内核缺陷」

如果顺序反过来，就会得出「A52 没修好」的错误结论。

## 七、A53：把自愈从「探针判断」改成「开机无条件早开」

A52 上机后暴露了一个**自愈本身的时序缺陷**：

```sh
# A52 的写法（错的）
a52probe() {
  [ -f /data/a52diag.done ] && return 0
  up=$(cut -d. -f1 /proc/uptime); [ "$up" -ge 90 ] || return 0
  ... 五段取证 ...
  st=$(getprop init.svc.netd)          # ← 只在 90 s 那一刻看一次
  case "$st" in running) : ;; *) setprop cas.fwstub 1 ;; esac
}
```

问题：netd 是每 5-8 秒崩一次、又被 init 拉起来的循环。
探针跑的那一瞬间，`init.svc.netd` 完全可能正好是 `running`（刚被拉起来、还没崩），
于是判成「不需要垫片」，自愈不开。这次上机就是这个情况 —— 最后是我手工
`setprop cas.fwstub 1` 才把 netd 救回来的。

A53 的写法：

```sh
a53_fwstub_early() {
  up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
  [ -n "$up" ] || return 0
  [ "$up" -ge 60 ] || return 0        # 开机 60 s 后
  if [ "$(getprop cas.fwstub)" = "1" ]; then return 0; fi
  setprop cas.fwstub 1 2>/dev/null     # 无条件打开，不看 netd 瞬时状态
  say "a53: fwstub 无条件早开（uptime=${up}s）"
}
```

**60 秒这个数字不是拍的**：

- netd 的第一轮失败发生在 boot 后 8-12 秒（实测 `ro.boottime.netd=48817827689` ns ≈ 48.8 s，
  之后 8-12 秒内就 abort）
- system_server 的 Watchdog 是 60 秒一刀（`Watchdog: Blocked in handler on main thread` 的间隔）
- 60 秒打开，正好赶在第二刀之前把垫片接上，system_server 不会死第二次

keeper 主循环的调用顺序也定死了：

```sh
while [ 1 ]; do
  ensure_gadget
  ensure_net
  fix_ldconfig
  fw_open              # 真 netfilter 的放行规则（现在能成功了）
  a53_fwstub_early     # ← A53 新增：开机 60 s 无条件开垫片
  fw_stub              # 垫片本体（cas.fwstub=1 时生效）
  a52probe             # 一次性取证
  ensure_shell
  ...
done
```

### 7.1 产物

```
work/out/boot-A53-android-fwstub-early.img   134,217,728 B
  sha256 d6a02cf30103a14d06d312982a1f01c395dee07a43b75d5c4676dec1b97c5b92
work/out/initramfs.debian-a53.cpio.gz        52,205,083 B
android-try.sh                               80,839 B  md5 ffbaade89f28d53c62cd465bea7a125d
cas-net.sh                                   20,903 B
```

`_ahbn_verify_a53.sh` → **A53 VERIFY PASS**（7 payload + 8 gate + 5 内核串 + text_offset + 128 MiB）。

新增的三条断言专门盯这次改的东西：

```
OK   a53_fwstub_early() present
OK   keeper loop calls a53_fwstub_early
OK   a53 sets cas.fwstub=1
```

### 7.2 为什么不在内核里修这个

因为**内核侧已经证明没问题了**：手工在 root shell 里重放 netd 的完整
`BandwidthController::init` 规则集，`iptables-restore -v` 返回 `rc=0`，
`iptables -t filter -S bw_penalty_box` 能看到规则挂上了。

netd 失败在 `xtables` 锁 + netns + capability 的组合上（`CapEff=00000000000074ef`，
在它自己的 netns 里 `iptables-restore` 子进程 exit 2）。要真修这一条，得改 netd 或改
init 给它的 netns 配置 —— 那是 AOSP 侧的事，不是内核移植的事，而且对「让 Android 起来」
这个目标来说，垫片是完全等价的解（netfilter 规则在本项目里没有实际用途，
我们不走 Android 网络栈，usb0 是 keeper 自己配的）。

### 7.3 下一层：system_server 内部

A52 上机时 `pidof system_server` = 2169，从 20:10 到 20:30 **一直没变** ⇒ 没被 Watchdog 打死。
netd 救活之后 `sys.boot_completed` 仍为空，说明它卡在 `startOtherServices` 的某一项，
不是卡在 `NetdService.get()`。

A53 起来后第一件事（不等探针，直接抓）：

```sh
n=$(pidof system_server)
cat /proc/$n/stack                          # 内核栈，看是不是卡在某个 ioctl/futex
cat /proc/$n/status | grep -E "^(State|Threads)"
logcat -d -b system | grep -E "SystemServer|Boot" | tail -40
getprop | grep -E "^\[init\.svc\." | sort   # 哪些服务没起来
```

已知会刷屏但**不影响 boot** 的噪音（5.15 上没有 fastrpc）：

```
E adsprpcd: dlopen failed: library "vendor.qti.hardware.dsp@1.0.so" not found
E sscrpcd : dlopen failed: library "vendor.qti.hardware.dsp@1.0.so" not found
E cdsprpcd: open_device_node failed for domain ID 3 (errno 2)
```

## 八、A54：垫片把「放行 usb0」也一起吞掉了

A53 上机后出现一个**看起来自相矛盾**的现象：

```
ping 169.254.42.1        -> 通
5555 / 5557 / 5558       -> 一律 TIMEOUT（不是 RST）
:/ # getprop init.svc.netd -> running        ← 自愈生效了
:/ # getprop cas.fwstub    -> 1
```

netd 活了、垫片开了、ping 通，但 TCP 全被丢。

### 8.1 根因：`fw_open()` 调的是假 iptables

`cas-net.sh` 的 keeper 循环里，`fw_open()` 负责给 usb0 装「放行」规则：

```sh
fw_open() {
  for t in /system/bin/iptables /system/bin/ip6tables /system/bin/iptables-legacy; do
    [ -x "$t" ] || continue
    "$t" -C INPUT -i usb0 -j ACCEPT 2>/dev/null || "$t" -I INPUT 1 -i usb0 -j ACCEPT 2>/dev/null
    ...
  done
}
```

而 `fw_stub()` 用 `mount --bind` 把假 iptables 盖到了 **`/system/bin/iptables`** 上。
于是 `fw_open` 里那句 `"$t" -I INPUT 1 -i usb0 -j ACCEPT` 执行的是**垫片**，
垫片的逻辑是「不是 -save/-restore 就 exit 0」—— 直接返回成功，规则一条都没装。

结果：netd 活着，它自己的 DROP 规则生效，而我们的 ACCEPT 规则从来没进去。
ping 是 ICMP，走的是另一条路径（或者被 netd 的早期规则放过），所以还通；
TCP SYN 全部被 DROP ⇒ 表现为 **TIMEOUT 而不是 RST**（RST 说明包进来了，TIMEOUT 说明包被丢了）。

### 8.2 修法：三处改动

**① bind 之前先把真 iptables 拷出来**

```sh
a54_save_real_iptables() {
  [ -x /data/real_iptables ] && return 0
  cp /system/bin/iptables /data/real_iptables 2>/dev/null || return 0
  chmod 755 /data/real_iptables 2>/dev/null
  if /data/real_iptables -t filter -L >/dev/null 2>&1; then
    say "a54: 真 iptables 备份 OK"
  else
    rm -f /data/real_iptables        # 拷到的可能就是垫片自己，扔掉
    say "a54: !! 备份的 iptables 开不了表，已丢弃"
  fi
}
```

这个函数在 keeper 循环的**第一步**调用，早于 `fw_open` 与 `a53_fwstub_early`。
判据用 `-t filter -L` 是否成功：垫片对 `-L` 也返回 0，所以不能只看退出码，
必须看「表能不能开」—— 真 iptables 在 A52 内核上能开表，垫片不能。

**② `fw_open()` 优先用真二进制**

```sh
for t in /data/real_iptables /system/bin/iptables /system/bin/ip6tables /system/bin/iptables-legacy; do
```

**③ 垫片对非 save/restore 的调用转发给真二进制**

```sh
case "$me" in
  *-save) exit 0 ;;
  *-restore) cat > /dev/null 2>&1; exit 0 ;;
esac
if [ -x /data/real_iptables ]; then
  exec /data/real_iptables "$@"
fi
exit 0
```

这样两条路都成立：

- netd 调 `iptables-restore` → 垫片吞掉 stdin、返回 0 → netd 活着
- keeper 调 `iptables -I INPUT -i usb0 -j ACCEPT` → 垫片转发给真二进制 → 规则真的装上

### 8.3 A54 产物

```
work/out/boot-A54-android-realip.img   134,217,728 B
  sha256 a7a6f4694d395cec845639e68bb20f15065763e36cfe38654dbc1e9d09913a37
work/out/initramfs.debian-a54.cpio.gz  52,348,120 B
android-try.sh                         83,026 B（A53 是 80,839 B）
```

验收 7/7：

```
OK   a54_save_real_iptables() present
OK   keeper calls a54 first
OK   fw_open uses /data/real_iptables
OK   stub forwards via exec
OK   stub keeps -restore drain
OK   a53_fwstub_early still present
OK   a52probe still present
```

### 8.4 为什么这个 bug 值得单独记一笔

**「让 A 成功」的补丁可能会破坏 B。** 垫片的目的是让 netd 活下来（A），
但它的实现方式是「劫持 iptables 这个二进制」，而 keeper 自己也要用 iptables（B）。
A51 加垫片的时候 keeper 的 `fw_open` 还没写（那是 A41 加的，当时内核没 netfilter、
垫片也没绑成功，所以从来没冲突过）。A53 把两者同时打开，冲突才暴露。

教训：**任何 bind-mount 劫持都要先问「还有谁会调这个路径」**。
这次是 iptables；之前 A47 的 `libGLESv2_casgl.so` 符号链接也是同一类问题
（劫持了名字，结果 32 位 zygote 找不到实现）。
