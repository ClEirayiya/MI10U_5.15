# A93 构建与上机 + ColorFade/EGL 死因（2026-12-02 04:30）

> 前置：A92 上机已把 `sys.boot_completed` 打成 1，但 system_server 每 ~20–25 s 死一次（TEE → LockSettingsService 断言 4）。
> 本文覆盖：A93 造包与固化项、刷法与上机面包屑、TEE 链消失后的新死因（ANGLE 空指针）、ColorFade dex 补丁与上机实测。

## 一、A92 已确认的两处运行期修复（A93 固化的理由）

| 现象 | 根因 | 运行期修法 | 固化点 |
| --- | --- | --- | --- |
| `/dev/block/bootdevice/by-name/frp` ENOENT | 5.15 DT 目录名是 `soc@0`，ueventd 写的是 `soc` | `ln -sfn /dev/block/platform/soc@0 /dev/block/platform/soc` | caspatch.sh + 面包屑 97066 |
| 同文件 EACCES | `/dev/block/sda9` 是 0600 root:root，system_server 以 system 身份读 | `chown root:system` + `chmod 0660` | 同上 |
| services.jar 补丁加载时报 `ClassNotFoundException: SystemServer` | dex 校验和变 → ART 强制 verify → 原厂 dex 结构违规（`outs_size>regs`，原件 168 处） → 整 dex 被拒 | `setprop dalvik.vm.extra-opts -Xverify:none` | init.rc `on post-fs-data`（必须早于 zygote-start）+ 面包屑 97067/97068 |
| `casshd` 起不来 `Cannot find /.cas/casshd` | `/newroot/.cas` 是 initramfs overlay 上的目录，switch_root 后路径不存在（但**文件 bind 依旧有效**） | 落点改 `/data/casshd` | ats 服务定义 + 部署路径 |

## 二、A93 造包（V93 OK=202 FAIL=0）

- 源：`D:/deepseek-harness/tmp/a93-init.sh`（56,748 B）、`a93-ats.sh`（154,372 B）、`pk93.mjs`、`mk93.py`、`E:/cas-linux/work/tmp/v93.py`；三脚本 `bash -n` 全 RC=0。
- ats 五处改动：① 头部 `ATS-VERSION: A93`（init.sh 的 ATSTAG 同步）；② init.rc 尾部新增 `on post-fs-data` + `setprop dalvik.vm.extra-opts -Xverify:none`；③ caspatch.sh 尾部新增 soc symlink、sda9 chown/chmod（`ls -lZ` 首字段 `brw-rw----` 校验）、`chcon`+`mount --bind` `/data/fw/services.jar`、`setprop dalvik.vm.extra-opts` + 条件 `ctl.restart zygote`，四条面包屑 97066–97068；④ switch_root 前新增 `CASIP=/newroot/.cas/init.patched` → `cp -f /init.patched` → `mount --bind` 到 `$A/system/bin/init`，面包屑 97069，59648 的 preswitch 行追加 `initp=`；⑤ `service casshd /data/casshd` + 部署 `cp /casshd $A/data/casshd`。
- `init.patched`（2,151,880 B）= 原 init + 1 字节：`listen(property_fd, 8)` → `listen(property_fd, 1024)`。定位法：`pltscan.py` 解 `.rela.plt`+`.dynsym`+`.dynstr`，capstone 反汇编 `.plt` 得 `listen` 槽 = 0x1faf38；`.text` 里唯一 `bl` 于 0x121a88，前两条 `ldr w0,[x20,#0xd44]`（property_fd）+ `mov w1,#8`（0x52800101）→ 改 `mov w1,#0x400`（0x52808001，字节 `01 80 80 52`）。
- 产物：`E:/cas-linux/work/out/initramfs.debian-a93.cpio.gz` 54,924,797 B（cpio 35 条目，sha256 `f35e2a71…`，roundtrip SELFCHECK OK）；`E:/cas-linux/work/out/boot-A93-propbacklog.android-sda34.img` 134,217,728 B，**sha256 `c2d4245e459cf8ecf2bd6fd4191423c1e633b5bbed7489c200870468afa339a7`**，md5 `be43af5236614f49cc2239943644f755`；kernel 35,105,280 / ramdisk 54,924,797 / dtb 424,961 / header v2 / hs 1660 / name `cas-5.15` / cmdline 494 字符。
- 造包三连固定：`node pk93.mjs` → `python mk93.py` → `python v93.py`。

## 三、新刷机法：dd 写 boot 分区（不再依赖 fastboot）

- **该机不支持系统侧 `reboot bootloader`**：串口 `sync; reboot bootloader` 后宿主 `fastboot devices -l` 连续 25 轮全空，设备正常重启回 Android。进 fastboot 只能长按电源 12 s + 音量下+电源。
- 新路线（无需 fastboot）：`/dev/block/bootdevice/by-name/boot -> /dev/block/sde50`（**不是 sda**；by-name 里无 `init_boot`），`cat /sys/class/block/sde50/size` = 262144 扇区 = 134,217,728 B，与镜像尺寸恰好相等。
- 上传必须**前台** `toybox nc`（见第七节教训）：`toybox nc 169.254.102.147 5587 > /data/fw/boot-a93.img`，宿主 `net.createServer` + `createReadStream().pipe(sock)`，收完 `sock.end()`。
- 写入：`dd if=/data/fw/boot-a93.img of=/dev/block/bootdevice/by-name/boot bs=1M` → `134217728 bytes copied, 0.783 s, 163 M/s`、`DD=0`、`sync`；回读 `dd if=…boot bs=1M count=128 | md5sum` = `be43af52…` ✔。

## 四、A93 上机结果（四条固化全绿）

```
S97024=[01-arm-seen cmdline-has-cas.android=1]
S97069=[A93 01c-sec-A93-initpatch ok sz=2151880]
S97066=[A93 00y-blocknode soc=ok sda9=ok]
S97067=[A93 00y-fwjar chcon=ok bind=ok]
S97068=[A93 00y-zygote-restart fwjar=ok]
S97044=[A93 00s-datavol ok=1 mode=ext4-sda34 lbl=casdata90 size=17179869184]
S97050=[A93 00w-bind thal=ok apc=ok ap32=ok mqs=ok lir=ok apdef=no]
```

- uptime 44 s：`EO=-Xverify:none`；uptime 97 s：`SS=3563 BC=1`（首次 100 s 内进入 Android）。
- 运行期核对：`FWM`（`mount | grep -c services.jar`）=1、`/dev/block/sda9` = `brw-rw---- root system`、`/dev/block/platform` 有 `soc` 与 `soc@0`。
- 但 system_server 仍在轮换：`SS=3563(11 次) → 空 1 → 24144(16) → 15036(1) → 15475(4)`；`T=240` 时 `PEND=5`（A92 是 9 才挂）。
- **TEE 链彻底消失**：`sy93.txt`/`sy94.txt` 里 `Exit zygote` = 0、`FATAL EXCEPTION IN SYSTEM PROCESS` = 0、`LockSettingsService` = 0、`Failure to verify` = 0。

## 五、新硬墙：system_server 被 ANGLE 空指针打死（tombstone 原文链）

crash 缓冲 Cmdline 直方图（`cr94.txt` 4,004 行）：`com.android.provision` 55、`com.android.systemui` 30、`system_server` 1。

```
signal 11 (SIGSEGV), code 1 (SEGV_MAPERR), fault addr 0x0, Cause: null pointer dereference
pid 15475 / tid 15646 PowerManagerSer / uptime 92 s / pc 0000000000000000
#00 pc 0000000000000000 <unknown>
#01..#06 /vendor/lib64/egl/libGLESv2_angle.so (0x367570 / 0x2c47d4 / 0x2c4720 / 0x43b498 / 0x3e27e0 / 0x23a64c)
#07 libGLESv2_angle.so (EGL_CreateWindowSurface+180)
#08 /vendor/lib64/egl/libEGL_casgl.so (eglCreateWindowSurface+84)
#09..#11 /system/lib64/libEGL.so (eglCreateWindowSurfaceTmpl / Impl)
#12 libandroid_runtime.so (android_eglCreateWindowSurface+616)
#16 ColorFade.createEglSurface+140 ← #18 ColorFade.prepare+262
#20 DisplayPowerState.prepareColorFade+12 ← #22 DisplayPowerController.animateScreenStateChange+976
#24 DisplayPowerController.updatePowerState+482 ← #28 $DisplayControllerHandler.handleMessage+474
```

⇒ system_server **不是** watchdog/framework 断言杀死，而是屏幕开关渐变（ColorFade）建 EGL 窗口表面时调空函数指针。

软件 GL 链本身是活的（`mn94.txt`）：`CASLD: icd /vendor/lib64/hw/vulkan.cas_real.so negotiate r=0` → `create api=4198400 r=0`；
`glGetString(RENDERER) = ANGLE (Google, Vulkan 1.3.0 (SwiftShader Device (LLVM 10.0.0) (0x0000C0DE)), SwiftShader driver`、`VERSION = OpenGL ES 3.1.0 (ANGLE 2.1)`。
死点在配置协商：`chooseConfig surf 4 1 → num 1`，随后同参数两次 `num 0`（`err=0x3000`），`createContext cfg=0x0`（**config 为 NULL 也放行**），之后 `eglCreateWindowSurface(config=null)` 一跳到底。

**与 `docs/angle-ahb-wall.md` 的结论一致**：这套 ANGLE 是非 Android 目标构建，`libGLESv2_angle.so` 里 `AHardwareBuffer` 出现 0 次、无 `DisplayVkAndroid`，窗口表面（需要 AHB 颜色缓冲）在原理上就走不通。所以「让窗口表面能建起来」这条路不成立，只能绕开。

## 六、ColorFade dex 补丁（本轮产物）

- 路线：不动 ANGLE，改 framework dex —— A93 已固化 `-Xverify:none` + `on early-boot` bind，所以改字节不再被 DexFileVerifier 拦。
- 首选点 `Lcom/android/server/display/DisplayPowerState;->prepareColorFade`：code_off **5532480**、regs=6 ins=3 outs=3 tries=0，26 code unit。原件语义：

```java
if (mColorFade != null && mColorFade.prepare(mode, level)) {   // @0004 invoke-virtual ColorFade;->prepare
    mColorFadePrepared = true;  mColorFadeReady = false;
    scheduleColorFadeDraw();    return true;
}
mColorFadePrepared = false; mColorFadeReady = true; return false;   // @0015 —— AOSP 自带「渐变不可用」分支
```

改成直落 else 分支即等于「设备没有渐变能力」，与 `dismissColorFade()` 写入的字段值完全一致（`mColorFadePrepared=false / mColorFadeReady=true`），安全。
写入的 7 个 code unit（其余 19 unit 全 0x0000）：

```
0212              const/4 v2, #0
021f 6704         iput-boolean v2, v3, mColorFadePrepared   (field_idx 26372)
1112              const/4 v1, #1
011f 6705         iput-boolean v1, v3, mColorFadeReady      (field_idx 26373)
020f              return v2
```

- 纵深防御：`Lcom/android/server/display/ColorFade;->prepare`（acc=0x1、code_off **5422644**、regs=12 ins=3 **tries=2** insns=218）→ `0012`(const/4 v0,#0) + `000f`(return v0) + nop。**tries_size 未改**（异常表还在但代码不再抛），若日后报异常再把它置 0。
- 工具 `D:/deepseek-harness/tmp/patch2.py`：纯 Python（uleb128 / class_data / field_ids 解析 + 定长写 code_item 后 nop 填充 + 重算 sha1/adler32 + zip 重打包）。SRC = `services.patched.jar`（保留 A93 的 LockSettingsService 补丁）→ DST = `services.patchedB.jar` **9,140,276 B**，md5 **c6b0e12b80b151e15a35825554e119d0**，sha256 `e76548c7…`，本地回读 `cksum ok True sha ok True`，`VERIFY prepareColorFade first units [0212,021f,6704,1112,011f,6705,020f]`。

## 七、下发与实测（console shell 中途死掉，只拿到 36 s）

```
md5sum /data/fw/servicesB.jar                     → c6b0e12b80b151e15a35825554e119d0
cp -f /data/fw/servicesB.jar /data/fw/services.jar; chown 0.0; chmod 0644;
chcon u:object_r:system_file:s0 /data/fw/services.jar
md5sum /data/fw/services.jar /system/framework/services.jar
                                                → 两者均 c6b0e12b…（cp 原地写 inode，已生效的 bind 直接看到新内容，无需重挂）
setprop dalvik.vm.extra-opts -Xverify:none ; logcat -c ; setprop ctl.restart zygote  → RS=0
```

`/data/bk94.txt` 采样：`T=938 SS=15966` → `T=943 SS=`（重启）→ `T=948..984 SS=32125`（**同一 pid 连跑 36 s+**，此前每 ~80 s 必死）。此后 console shell 不再响应输入（tty 回显正常、`^C` 只回 `^C^C`、ping 仍通），只能断电重启。

## 八、新教训（长期）

1. **`(cmd) &` 后台跑 `toybox nc` 在这台机的 mksh 上不可靠**：`internal error: j_async: bad nzombie (27)`，连接建立但 0 字节且立刻断开（`/data/fw/servicesB.jar` 变 0 字节）。改成**前台** `toybox nc … > 文件; echo DLC=$?` + 长超时脚本（180 s）一次成功。
2. **`_ser1.py` 会给命令追加 `;echo __E__`**，所以命令不能以 `&` 结尾（`(...) &;echo` → `syntax error: unexpected ;`）→ 写 `( ... ) & :`。判断后台命令是否成功也不能靠 `UP=$?` 文本，因为**回显的行里就含这个串** → 用 `echo "U""P=$?"` 拆开。
3. **console shell 输出会「憋住」再一次性吐出**：`sleep 150; tail …` 这类命令在 45 s 采集窗口里必然读不到内容，看起来像 shell 死。判别法 = 发一个 `^C` 看是否把缓冲吐出来。
4. `_ser1.py` 单条 45 s 上限对 `sleep`/大 `logcat` 都太短 → 长命令用专门脚本（`_dl.py` 180 s、`_mon95.py` 每轮 6 s×20）。
5. 拉三份日志可一次完成：宿主 `net.createServer` 监听 5581/5582/5583 + `createWriteStream`，设备三条 `(toybox nc … < 文件) & :`（拿来日志时后台写法可用；上传文件时不可用，见教训 1）。

## 九、下一步

1. 断电重启后跑 `D:/deepseek-harness/tmp/_mon95.py`（20 轮 × 14 s）判稳态：同一 `system_server` pid 持续 ≥5 min、`BC=1`、crash 缓冲 `EGL_CreateWindowSurface` 计数 0。
2. 若 ColorFade 补丁有效 → 把 `services.patchedB.jar` 打进 A94 initramfs（`/services.patched.jar` + caspatch 按 md5 部署到 `/data/fw/services.jar`），使补丁不依赖 `/data` 现有内容（userdata 一刷就没了）。
3. UI 渲染仍无解（ANGLE 无 AHB、内核无 KGSL）：真解是「msm 下游树 + CONFIG_QCOM_KGSL + adreno 用户态」或「freedreno/mesa 走 DRM」，均属大工程，排在 system_server 稳态之后。
4. 遗留：init second_stage `SetProcessAttributesAndCaps()+704` SIGABRT 两次、`media.codec` SIGSYS（libion `open_heap` mkdirat 被 seccomp 拦）、camera provider `CamX::HwEnvironment::Initialize()+1556` SIGABRT、SPMI sid=10 FAILURE、`caspatch=stopped` 待查。