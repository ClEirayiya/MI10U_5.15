# SurfaceFlinger 无法合成的原因链（2026-11-26 结论）

设备：Xiaomi `cas`，GKI 5.15.195（`#12 SMP PREEMPT ... aarch64`），Android 13 / SDK 33，vendor 分区为原厂镜像 + 本项目补丁。

## 一、崩溃链（每 ~5 s 一轮，稳定复现）

```
E RenderEngine: Failed to create a valid texture. [0x…]:[128,128] isProtected:0 isWriteable:1 format:1
F RenderEngine: Unable to generate SkSurface. isTextureValid:0 dataspace:513
  #03 AutoBackendTexture::getOrCreateSurface(Dataspace, GrDirectContext*)+536
  #04 SkiaGLRenderEngine::drawLayersInternal+776
  #05 RenderEngine::drawLayers+260
  #06 skia::Cache::primeShaderCache+1488
  #07 SkiaGLRenderEngine::primeCache+20
  → SIGABRT，init.svc.surfaceflinger=restarting，sys.boot_completed 永远为空
```

起点是 `eglCreateImageKHR(dpy, EGL_NO_CONTEXT, EGL_NATIVE_BUFFER_ANDROID, buffer, {EGL_IMAGE_PRESERVED_KHR=1})` 恒定返回 `0x0`，`eglGetError()=0x3008 (EGL_BAD_ATTRIBUTE)`。

## 二、已排除的原因（每一步都有实测）

| 假设 | 实测 | 结论 |
| --- | --- | --- |
| EGL 链本身坏 | 33 个 image 相关入口全部可通过 `eglGetProcAddress` 取到；`eglInitialize` 成功；`EGL_VENDOR=Android`、`EGL_VERSION=1.5` | 排除 |
| 传入的不是 AHardwareBuffer | 内存 dump 首字 `0x5f626672` = `ANativeWindowBuffer::magic`；`+0x38 w / +0x3c h / +0x44 fmt / +0x48 usage / +0x60 native_handle` | 属实，SDK 侧垫片已做转换 |
| 转换参数错 | `AHardwareBuffer_createFromHandle` 4 参数签名；`method` 必须 2/3（反汇编 0x51a4：`and w9,w2,#0xfffffffe; cmp w9,#2; b.ne fail`） | 已修，`to_ahb` 返回 `rc=0` |
| 双 fd handle 非法 | 只有 `format==0x21 (BLOB)` 才要求 `numFds==1`（反汇编 0x5248 分支） | QTI 的双 fd 合法 |
| 需要 ANGLE 自己的 EGLClientBuffer | `eglGetNativeClientBufferANDROID(ahb)` 包装后再传，仍 `0x3008` | 排除 |
| 需要纯净 AHB | `AHardwareBuffer_allocate(128×128, RGBA, usage 0x300)` 得到的 pristine AHB，直接传，仍 `0x3008` | 排除 |
| 陈旧错误队列 | 每次测量前用 `eglGetError()` 出队清空（`drain_err()`） | 排除 |
| context 校验问题 | `ctx=EGL_NO_CONTEXT` → `0x3008`；`ctx=当前上下文(0x1)` → `0x3006 EGL_BAD_CONTEXT` | 说明先过 context 校验，再在 target 校验处被拒 |
| 走 dma-buf 绕开 | `eglCreateImageKHR(EGL_LINUX_DMA_BUF_EXT, …, fd/pitch/fourcc)` → `0x300C EGL_BAD_PARAMETER`，且 `eglQueryString(EGL_EXTENSIONS)` 里**没有** `EGL_EXT_image_dma_buf_import` | 该扩展未启用 |

## 三、根因：这套 ANGLE 是「非 Android 目标」构建，根本没有 AHardwareBuffer 支持

- `/vendor/lib64/egl/libEGL_angle.so`（327,680 B）只有 `NEEDED libdl/libc`，UND 里没有任何 `AHardwareBuffer*`/`ANativeWindow*`/`GraphicBuffer*`；字符串表里 `vulkan_icd.cpp`、`ChoosePhysicalDevice`、`AHardwareBuffer` 全为 **0** 次 —— 它只是前台转发层（末尾 `1c79c: ldr x8,[x8,#552]` → `blr x8`）。
- 真正的实现在 `/vendor/lib64/egl/libGLESv2_angle.so`（6,103,040 B）：`vulkan_icd.cpp`、`ChoosePhysicalDevice`、`external_memory_android_hardware_buffer` 各 1 次，但 **`AHardwareBuffer` = 0 次**、`libandroid.so` = 0 次。
  ⇒ 编译期没有 `ANGLE_PLATFORM_ANDROID`，因此没有 `DisplayVkAndroid`，`eglCreateImageKHR(EGL_NATIVE_BUFFER_ANDROID)` 落到通用 `DisplayVk` 上返回 BAD_ATTRIBUTE。
- 旁证：`eglCreateNativeClientBufferANDROID`（在扩展串里）实测返回 **NULL**；`GL_OES_EGL_image_external` 字符串虽在（2 次），但没有 AHB 入口就无从使用。
- 扩展串是静态列表，与实现能力不一致，这正是「宣称支持却恒定拒绝」的来源。

## 四、GPU 也没有第二条路

- 运行内核为纯 GKI 5.15：`/proc/config.gz` 有 `CONFIG_DRM_MSM=y`、`CONFIG_SM_GPUCC_8150=y`，但**没有 `CONFIG_QCOM_KGSL`**；`/dev/kgsl-3d0`、`/sys/class/kgsl*` 均不存在；`/vendor/lib/modules` 里没有 kgsl/gpu 模块。
- Adreno 用户态库其实齐全（`libEGL_adreno.so`、`libGLESv2_adreno.so`、`libadreno_utils.so`、`libvulkan.adreno.so`），但没有内核 KGSL 就无法用；本机 WSL 里也只有各版本 GKI 树，**没有 msm-kernel 树**。
- `/vendor/lib64/hw/vulkan.cas_real.so` 与 `vulkan.adreno.so` 字节相同（36,143,104 B），实为 **SwiftShader Vulkan**（`SwiftShader` 字符串 6 次，`vkGetAndroidHardwareBufferPropertiesANDROID` 2 次，`AHardwareBuffer` 17 次）⇒ 驱动侧的 AHB 支持是完备的，缺的只是 ANGLE 这一层。
- 顺带确认 `/vendor/lib64/egl/` 全套是手工拼装：`libGLESv2_casgl.so` 与 `libamidi.so` 都是 6,103,040 B 的同一份拷贝。

## 五、因此唯一可行的修法：重编 ANGLE（target_os=android）

Cuttlefish 就是用「SurfaceFlinger + ANGLE + SwiftShader」跑起来的，说明只要 ANGLE 带 `DisplayVkAndroid`，
`EGL_ANDROID_image_native_buffer` + `glEGLImageTargetTexture2DOES(GL_TEXTURE_EXTERNAL_OES, …)` 这条链是成立的，
而 SwiftShader 侧 `VK_ANDROID_external_memory_android_hardware_buffer` 已确认存在。

- 目标 commit：`f09a19cebdaf`（设备 `RenderEngine` 自报 `ANGLE 2.1.24923 git hash: f09a19cebdaf`）
- 构建参数：`target_os="android" target_cpu="arm64"`、`angle_enable_vulkan=true`、`angle_enable_gl=false`、`is_debug=false`
- 产物：`libEGL_angle.so` / `libGLESv2_angle.so`，替换 `/vendor/lib64/egl/` 下同名文件（保留 `libEGL_casgl.so` 垫片与 `libandroid.so` 转发 shim）

### 工具链障碍与绕法

- `depot_tools` 的 `ensure_bootstrap` 需要 `chrome-infra-packages.appspot.com`，本机超时 ⇒ 放弃 depot_tools。
- `ninja` 用 apt（archive.ubuntu.com 可达）；`gn` 用 `chromium.googlesource.com/gn/gn` 源码自举。
- DEPS 依赖用 `_angle_deps.py` 自解析并逐个 `git clone + checkout`（cipd 类型的跳过）。

## 六、绕路已经跑通：`debug.renderengine.backend=threaded`

在 ANGLE 重编完成之前，先证明「不碰那条死路」也能让 SurfaceFlinger 站住。

```
setprop debug.renderengine.backend threaded
stop surfaceflinger; start surfaceflinger
```

实测（同一台机器、同一套 vendor 库）：

| 指标 | 默认（SkiaGL） | threaded（GLES） |
|---|---|---|
| `init.svc.surfaceflinger` | `restarting`（每 5 s 一轮） | **`running`** |
| `pidof surfaceflinger` | 空 | **9271（稳定）** |
| `eglCreateImageKHR(EGL_NATIVE_BUFFER_ANDROID)` | 恒 `0x3008` | **不再被调用** |
| `Unable to generate SkSurface` | 每轮必现 | **消失** |
| 崩溃栈 | `SkiaGLRenderEngine::drawLayersInternal+776` | 换成无关的 thermal HAL `std::stoi` abort |

```
D RenderEngine: Threaded RenderEngine with GLES Backend
I RenderEngine: renderer  : ANGLE (Google, Vulkan 1.3.0 (SwiftShader Device (LLVM 10.0.0) (0x0000C0DE)), SwiftShader driver-5.0.0)
I RenderEngine: version   : OpenGL ES 3.2.0 (ANGLE 2.1.24923 git hash: f09a19cebdaf)
E RenderEngine: Failed to create placeholder image: 0x3000
D RenderEngine: shader cache generated - 64 shaders in 140.105728 ms
```

`GLESRenderEngine` 对 gralloc buffer 走 `glEGLImageTargetTexture2DOES` + `EGL_KHR_gl_texture_2D_image`，
不经过 `EGL_NATIVE_BUFFER_ANDROID`，所以 vendor ANGLE 缺 `DisplayVkAndroid` 这件事暂时不再是阻塞。

**残留问题**：`Failed to create placeholder image: 0x3000`（`EGL_SUCCESS`，说明是"返回空但没有错误"，
大概率同样是 `eglCreateNativeClientBufferANDROID` 返回 NULL）。它是非致命的，SF 起来之后才打。

## 七、`persist.sys.disable_rescue` 的正确写法

之前一直往 `/data/property/persist.sys.disable_rescue` 写单文件，`getprop` 读回来永远是空，
RescueParty 照样每轮把整机重启（`sys.boot_mitigation_count=138`）。原因：

- Android 13 的 property service 只读 `/data/property/persistent_properties` 这一个二进制库
- 实测 `/data/property/` 里也确实只剩它（1,747 B），我们写的单文件根本没人读

正确做法是在 init.rc 的 `on init` 里 `setprop persist.sys.disable_rescue true`，
由 init 自己走 `PropertySet()` 并持久化。A39 镜像已改成这个写法，
同时把 `persist.logd.logpersistd logcatd` 也挪过去。

## 八、真因：垫片一直在做**反向**的类型转换（E20）

前七节的所有排除实验都指向「ANGLE 拒绝任何 AHardwareBuffer」。重编 ANGLE 之后才看清：
被拒的真正原因不是 ANGLE 不支持，而是**我们喂给它的指针类型是错的**。

读 `src/common/android_util.cpp` 三行就明白了：

```cpp
ANativeWindowBuffer *ClientBufferToANativeWindowBuffer(EGLClientBuffer cb) {
    return reinterpret_cast<ANativeWindowBuffer *>(cb);      // 原样当 ANWB*
}
AHardwareBuffer *ANativeWindowBufferToAHardwareBuffer(ANativeWindowBuffer *wb) {
    return OffsetPointer<AHardwareBuffer>(wb, -16);          // AHB = ANWB - 16
}
bool IsValidNativeWindowBuffer(ANativeWindowBuffer *wb) {
    return wb->common.magic == ANDROID_NATIVE_BUFFER_MAGIC;  // 查 magic
}
```

`kAHardwareBufferToANativeWindowBufferOffset = sizeof(void*) * 2`（64 位上 = 16）。

也就是说 ANGLE 期望 `EGLClientBuffer` 是 **`ANativeWindowBuffer*`**，它自己 −16 就能拿到
`AHardwareBuffer*`（Android 里 `AHardwareBuffer` 就是个 `GraphicBuffer`，ANWB 是它的基类
子对象，位于 +16）。

而 E19 的垫片做的是：`to_ahb()` 把 SF 给的 ANWB* 转成 AHardwareBuffer*，然后把这个
AHB 指针当 `EGLClientBuffer` 传下去。ANGLE 于是把**一个 AHardwareBuffer 的地址**当成
ANativeWindowBuffer 去读 `common.magic`，读到的是 AHB 头两个指针，magic 校验必然失败
→ `EGL_BAD_PARAMETER` / `EGL_BAD_ATTRIBUTE`。

对照证据：`ctrl` 实验里用 `AHardwareBuffer_allocate` 分配**纯净** AHB 直接传给
`eglCreateImageKHR` 也是 0x3008 —— 因为纯净 AHB 同样不是 ANWB*。当时误判为「ANGLE 拒绝
一切 AHB」，实际是「ANGLE 从来没收到过 ANWB*」。

### 修正

垫片 v6 删除 `to_ahb()` / `try_dmabuf()` / `gncb` 包装 / `ctrl_probe`，`eglCreateImageKHR`
只做转发 + 日志（`describe_anwb()` 按 ANWB 布局读 magic/宽高/stride/format/usage/handle）。

### 重编后的两个库

```
libEGL_angle.so       930,528 B  md5 7dd198dd66129d2590d9aa965327f68d
libGLESv2_angle.so  6,879,728 B  md5 3d8e03f87c22a2af85f21671e8abdc18
```

`NEEDED` 只有 `libdl/libm/libnativewindow/liblog/libc`（静态 libc++，`_Unwind_*` 已解析）；
`DisplayVkAndroid` / `HardwareBufferImageSiblingVkAndroid` / `WindowSurfaceVkAndroid` 三个
目标文件都在，`VK_ANDROID_external_memory_android_hardware_buffer` 与
`vkGetAndroidHardwareBufferPropertiesANDROID` 都在字符串表里。

### 构建链条上遇到的三处（都已修）

1. `-rtlib=compiler-rt` —— Ubuntu clang 18 默认 `--rtlib=libgcc`，NDK 只有 compiler-rt。
2. `-static-libstdc++` —— `libc++_shared.so` 随 APK 分发，不在系统镜像上，vendor 库不能依赖。
3. 显式 `libunwind.a` —— 静态 libc++abi 的 `cxa_personality.o` 要 `_Unwind_*`，而 NDK 把
   `libunwind.a` 放在 `lib/clang/<ver>/lib/linux/aarch64/` 而不是 sysroot，且本构建里驱动
   不自动加它。

### 另一个必须固化的补丁

`namespace.default` 必须能看 `/vendor/${LIB}` 与 `/vendor/${LIB}/hw`，否则框架的
`/system/lib64/libvulkan.so`（在 default 里加载）dlopen `/vendor/lib64/hw/vulkan.cas_real.so`
会被拦。以前每次开机手工跑 `_fixldc.sh`，A40 已把它写进 `android-try.sh`。

---

## 九、WSI 补丁与「Android 目标构建」的代价

重编的 ANGLE 第一次上机时，`eglInitialize` 直接失败，SurfaceFlinger 报
`no suitable EGLConfig found, giving up`，`chooseConfig` 返回 `err=12289 (EGL_NOT_INITIALIZED)`。
日志把原因写得很清楚：

```
I CASLD : enumInstanceExt r=0 n=7
E ANGLE : ERR: vk_renderer.cpp:186 (VerifyExtensionsPresent): Extension not supported: VK_KHR_android_surface
E ANGLE : ERR: vk_renderer.cpp:186 (VerifyExtensionsPresent): Extension not supported: VK_KHR_surface
```

链路是：`DisplayVkAndroid::getWSIExtension()` 返回 `VK_KHR_ANDROID_SURFACE_EXTENSION_NAME`
→ `vk_renderer.cpp:2284` 据此把 `UseVulkanSwapchain` 定为 `Yes`
→ `:2106` 追加 `VK_KHR_SURFACE_EXTENSION_NAME`、`:2125` 追加 WSI 扩展、`:3938` 追加
`VK_KHR_SWAPCHAIN_EXTENSION_NAME`
→ `:2161` 调 `VerifyExtensionsPresent`，SwiftShader ICD 只有 7 个实例扩展、一个 WSI 都没有
→ 返回 `VK_ERROR_EXTENSION_NOT_PRESENT` → `eglInitialize` 失败。

也就是说：**原厂那套 ANGLE 能用，恰恰因为它是非 Android 目标构建**——`DisplayVk` 基类的
`getWSIExtension()` 返回 `nullptr`，整条 WSI 路径不存在，它一直是 surfaceless 跑。
我们为了拿到 `DisplayVkAndroid` 的 AHardwareBuffer 导入，才不得不接受 WSI 路径。

`_angle_patch_wsi.sh` 把那个函数改成 `return nullptr;`，等于「保留 Android 的 AHB 导入、
退回 surfaceless 的呈现方式」。重编后 `libGLESv2_angle.so` 6,879,696 B
（md5 `57a3ecb04d36f754640e350f4e927d4c`），`DisplayVkAndroid` /
`HardwareBufferImageSiblingVkAndroid` / `WindowSurfaceVkAndroid` 与
`vkGetAndroidHardwareBufferPropertiesANDROID` 都还在，`_Unwind_*` 未定义符号为 0。

## 十、为什么每次刷机后都要靠「重启窗口」

`android-try.sh` 原来把 5555 直接交给 init：

```
service casncd /data/busybox nc -l -p 5555 -e /system/bin/sh
```

`nc` 服务完一条连接就退出。init 把**每一次退出都记成一次崩溃**，累计到上限
（`ro.svcrash.max`，默认 5）就永久停用该服务，只有重启才清零。所以会出现这种极难解释的状态：

- ICMP 照答（内核活着、usb0 有 IP）
- 每个 TCP 端口都回 RST（`10061`），包括根本没监听的端口——所以「全端口超时」这种判断
  是测量伪影：`ConnectAsync().Wait(180)` 比 RST 经 NCM 往返（约 2 s）还短
- `/dev/ttyGS0` 无人读，宿主 `WriteFile` 报 121（`ERROR_SEM_TIMEOUT`，`outQue=0`）
- 崩溃计数清零后，只有四五条命令的窗口

A45 的修法：`casncd` 改跑常驻循环脚本 `/data/cas-shell.sh`

```sh
while : ; do
  /data/busybox nc -l -p 5555 -e /system/bin/sh 2>/dev/null
  sleep 1
done
```

init 看到的进程一直活着，崩溃计数不涨，连接可以随便断。配套的另外两处是
`service casnet` 去掉 `oneshot`/`disabled`（keeper 中途死掉会被自动拉起），以及
`on boot` 里不再 `setprop sys.usb.config adb` / `start adbd`（否则 Android USB HAL 会接管
UDC，把 configfs 的 `acm.usb0` + `ncm.usb0` 解绑重绑，`/dev/ttyGS0` 与 usb0 一起消失）。

还有一个传输层的教训：6.8 MB 的库不要走 shell 命令行。base64 是 9.2 MB，单条命令行装不下；
分块每块要 ~48 s（连接建立 + RST 往返），150 块要两小时。正确做法是让**设备自己开一个裸
sink**（`nc -l -p 5560 > /data/ang/l.so`），宿主用第二条 TCP 连接把原始字节流直接灌进去，
几秒钟完事，没有引号、没有行长限制、没有 base64 开销。
---

## 十一、新 ANGLE 在 SF 里崩溃的真因：两个 libANGLE 实例，修法是符号链接

前几节把 ANGLE 编出来了，`eglInitialize` 也终于通过了（WSI 补丁生效）。但 SurfaceFlinger
仍然每五秒崩一次，tombstone 落在同一个地方：

```
Fatal signal 11 (SIGSEGV), code 1 (SEGV_MAPERR), fault addr 0x0000000000000000
Cause: null pointer dereference
x0 = 0x0
#00  __strlen_aarch64+16            bionic/libc.so
#01  android::String8::setTo(char const*)      libutils.so
#02  GLExtensions::initWithGLStrings(...)+60   libsurfaceflinger.so
#03  GLESRenderEngine::create(...)+536         libsurfaceflinger.so
```

`x0 = 0` 说明传给 `strlen` 的就是 NULL：`glGetString(GL_VENDOR)` 之类返回了空指针。
这里有一个容易走偏的地方——最初以为是新库的 `glGetString` 坏了，或者 `eglMakeCurrent`
没成功。都不是。

### 关键事实：`libEGL_angle.so` 是纯加载器

查 ninja 的链接输入就很清楚。`libEGL_angle.so` 的 110 个输入里**没有任何 libANGLE 目标文件**，
只有 `libEGL_autogen.o`、`egl_loader_autogen.o`、约 105 个 absl 目标、`obj/xxhash/xxhash.o`、
`obj/libangle_common.a`，外加一个 `|| libGLESv2_angle.so.TOC` 的顺序依赖。真正的 libANGLE
（`Context.o`、`Display.o`、`Thread.o`，92 个 `obj/libANGLE_no_vulkan/*.o`）全在
`libGLESv2_angle.so` 里。

运行时 `libEGL_angle.so` 做的事是：`dlopen("libGLESv2_angle")`，然后
`dlsym("EGL_Initialize")`、`dlsym("EGL_MakeCurrent")`……逐条填进 `egl_loader_autogen.cpp`
的函数指针表。所以 `libGLESv2_angle.so` 自己就导出 `EGL_MakeCurrent`@0x23d088、
`EGL_Initialize`@0x23cfb4、`EGL_GetCurrentContext`@0x23def0。

### 于是 casgl 布局必然造出两份 libANGLE

设备上 `ro.hardware.egl = casgl`，框架（SurfaceFlinger 经 `/system/lib64/libGLESv2.so`）
加载的是 `libGLESv2_casgl.so`。原厂把 ANGLE 拷了一份放在那个名字下（6103040 B）。于是：

- `libGLESv2_casgl.so` —— 原厂旧 ANGLE，一份 `gCurrentValidContext`
- `libGLESv2_angle.so` —— 我们的新构建，另一份 `gCurrentValidContext`

`eglMakeCurrent` 经垫片 → `libEGL_angle.so` → dlopen 到达**新**实例，新实例把 current
context 记进自己的槽；而框架的 `glGetString` 由 linker 解析到**旧**实例，旧实例从没被
`eglMakeCurrent` 碰过，`GL_GetString` 里 `GetValidGlobalContext()` 返回空，
`GenerateContextLostErrorOnCurrentGlobalContext()` 之后就返回默认值 NULL。

这也解释了为什么「把内容完全相同的新库 copy 成 `libGLESv2_casgl.so`」没用：内容一样，
但 bionic 按 soname 认得它们是两个不同的 so，仍然是两份 libANGLE、两个槽。实测崩溃栈一字不变。

### 修法：把两个名字折叠到同一个文件

```sh
rm -f /vendor/lib64/egl/libGLESv2_casgl.so
ln -sf libGLESv2_angle.so /vendor/lib64/egl/libGLESv2_casgl.so
```

该文件的 `SONAME` 是 `libGLESv2_angle.so`，两种 dlopen 写法都落到同一份映射，于是单实例、
单 TLS 槽。手工在 A46 上验证：`ln -s` 之后 `logcat -b crash` 里 `initWithGLStrings` 立刻
不再出现，崩溃循环停止。

（顺便记一笔被排除的方向：曾经把 `src/libANGLE/Thread.cpp` 的
`gUseAndroidOpenGLTlsSlot` 默认值改成 `true`，想让 TLS 槽绕过这个问题。方向错了——
那个 flag 由 `Display.cpp:843` 在 Vulkan display 初始化时置位，`ANGLE_USE_ANDROID_TLS_SLOT`
在本构建里本来就定义了，而且它只解决「同一实例内跨模块共享」，解决不了「两个实例」。
补丁已回滚，`libGLESv2_angle.so` 回到 md5 `57a3ecb04d36f754640e350f4e927d4c`。）

### 为什么必须进镜像，不能只推库

`/vendor/lib64` 是 overlay，upper 在 tmpfs，运行时写进去的东西下次重启就没了。所以
`android-try.sh` 的 A40 段末尾加了 A47 一段（符号链接失败时退回拷贝旧库，只作兜底）：

```sh
if [ -d "$CASEGL/egl" ]; then
  $BB rm -f "$CASEGL/egl/libGLESv2_casgl.so"
  if $BB ln -sf libGLESv2_angle.so "$CASEGL/egl/libGLESv2_casgl.so"; then
    echo "  A47 libGLESv2_casgl.so -> libGLESv2_angle.so（单一 libANGLE 实例）"
  else
    echo "  !! A47 建符号链接失败，退回拷贝旧库"
    $BB cp /libGLESv2_angle_android.so "$CASEGL/egl/libGLESv2_casgl.so"
  fi
fi
```

A47 镜像：`boot-A47-android-singlelib.img`，134,217,728 B，
sha256 `bed33d887abd10c315340731e949d31cfba96ef03b307b8b2f6e7c4510fac625`。

### 还没解决的部分

符号链接让崩溃循环停了，但那次实验里 SurfaceFlinger 卡进了 `D (disk sleep)`，
`SigPnd` 里躺着待投递的 SIGKILL，`kill -9` 返回 0 却杀不掉——进程陷在某个不可中断的
内核等待里。这条只能靠整机重启解锁，所以「符号链接之后 SF 能否真正起来」还没被观测到，
是 A47 刷入后要回答的第一个问题。
---

## 十二、`sys.boot_completed` 永远为空的真因：32 位 zygote 把 64 位 zygote 一起打死

到 A47 为止，ANGLE 这条线已经全部打通：`eglInitialize` 成功、`Extension not supported: VK_KHR_android_surface` 消失、surfaceflinger 稳定 `running`、`GLExtensions::initWithGLStrings` 的崩溃计数归零。但 `sys.boot_completed` 一直是空的，system_server 活不过 5 秒。这一段记录它的真因，与 ANGLE 无关。

### 12.1 三条互相独立的缺陷

| # | 缺陷 | 表现 | 修法 |
|---|---|---|---|
| 1 | `/linkerconfig/ld.config.txt` 的 `[system]` 段 `namespace.default` 缺 `/vendor/${LIB}` | 64 位 zygote `dlopen("libEGL_casgl.so")` 失败，`couldn't find an OpenGL ES implementation` | A48：`fix_ldconfig()` 按 section 限定插入 |
| 2 | `namespace.default.isolated = true`，但 A48 只插了 `search.paths`、没插 `permitted.paths` | 文件找得到、打不开 | A49：修锚点正则，插 base / `/hw` / `/egl` 三条 |
| 3 | **`ro.zygote=zygote64_32` 但 32 位 `/vendor/lib/egl/` 从来没有 casgl** | 32 位 zygote 每 5 s abort，并靠 `onrestart restart zygote` 把 64 位 zygote 一起重启 | A49：三条 32 位符号链接指向 adreno |

第 3 条是真正让系统起不来的那一条。

### 12.2 为什么 A38/A40 的 ld.config 补丁从未生效

两个独立原因，任一个都足够让它失效：

```sh
# 判据是全局 grep，而 [vendor] 段天然含这一行
if ! grep -q 'namespace.default.search.paths += /vendor/' ld.config.txt; then
```

设备实测 `def_search_vendor=4`，四条全部落在 `[vendor]` 段里 ⇒ 判据恒真 ⇒ 整段跳过。而且 `/linkerconfig` 是每个 boot 由 `/system/bin/linkerconfig` 现生成的 tmpfs，从 initramfs 改它本来就没有意义。

正确的做法是把补丁放进 `cas-net.sh`（在 Android 里跑），并用 awk 的 section 跟踪器把判据和插入都限定在 `[system]` 段。

### 12.3 busybox awk 不吃 `\{`

A48 的 permitted 锚点是

```awk
sec == "[system]" && /^namespace\.default\.permitted\.paths \+= \/system\/\$\{LIB\}\/hw$/ && !dp {
```

busybox awk 对它匹配失败（`\{` 的处理与 gawk 不同），所以 `search.paths` 两条插进去了、`permitted.paths` 一条都没插，`ld.config.txt` 只从 2081 行长到 2083 行。改成

```awk
sec == "[system]" && /^namespace\.default\.permitted\.paths \+= \/system\/.*\/hw$/ && !dp {
```

后正常，插入三条（`/vendor/${LIB}`、`/hw`、`/egl`）。`/egl` 不能少 —— `libEGL_casgl.so` 就住在 `/vendor/lib64/egl/`。

### 12.4 真正致命的那条：32 位 EGL 名字

`ro.zygote` 来自 `/vendor/default.prop:7`：

```
ro.zygote=zygote64_32
```

于是 init 同时起两个 zygote。`/system/etc/init/hw/init.zygote64_32.rc` 的关键三行：

```
service zygote_secondary /system/bin/app_process32 -Xzygote /system/bin --zygote \
        --socket-name=zygote_secondary --enable-lazy-preload
    onrestart restart zygote        ← 32 位每崩一次就重启 64 位 zygote
```

`--enable-lazy-preload` 使 32 位 zygote 一被 fork 就调用 `nativePreloadGraphicsDriver`：

```
native: #07  /system/lib/libEGL.so (android::Loader::open(android::egl_connection_t*)+822)
native: #08  /system/lib/libEGL.so (android::egl_init_drivers()+46)
native: #09  /system/lib/libEGL.so (eglGetDisplay+12)
native: #26  /system/bin/app_process32 (main+1096)
Abort message: 'couldn't find an OpenGL ES implementation, make sure you set ro.hardware.egl or ro.board.platform'
```

`Loader::open` 按 `ro.hardware.egl=casgl` 去 `/vendor/lib/egl/` 找 `libEGL_casgl.so`，而那里只有 Adreno：

```
/vendor/lib/egl/   只有 adreno：
  eglSubDriverAndroid.so 41804   libEGL_adreno.so 21452
  libGLESv1_CM_adreno.so 186520  libGLESv2_adreno.so 2991256
  libq3dtools_adreno.so 165288   libq3dtools_esx.so 958104
/vendor/lib64/egl/ 才有完整 casgl（64 位重编的那套）
```

**32 位 ARM 版 ANGLE 从来没编过**，所以这个 abort 每 5 秒一次；而 `onrestart restart zygote` 让每一次都顺手杀掉 64 位 zygote，system_server 作为它的子进程自然永远活不过 5 秒。

### 12.5 修法与实测

`/vendor/lib` 在运行期是可写的 —— `android-try.sh` 早就给它叠了 `overlay casvlib32`（upperdir `/newroot/.cas/vup32/upper`），只是原来那条 overlay 被 `libion32.so` 的存在性卡住。A49 把它改成无条件挂载，并加三条链接：

```sh
$BB ln -sf libEGL_adreno.so       $A/vendor/lib/egl/libEGL_casgl.so
$BB ln -sf libGLESv2_adreno.so    $A/vendor/lib/egl/libGLESv2_casgl.so
$BB ln -sf libGLESv1_CM_adreno.so $A/vendor/lib/egl/libGLESv1_CM_casgl.so
```

32 位这条路只需要「有一个能用的 EGL 实现让 `Loader::open` 成功」，真正的渲染全在 64 位（surfaceflinger 与 system_server 都是 64 位），所以指向 Adreno 就够。

在 A48 上手工做这三条链接的实测结果：

```
couldn't find an OpenGL 的最后一条：06-05 21:24:03   ← 正是建链接的那一刻
之后计数冻结在 143，不再增长
```

### 12.6 仍然存在的第二层问题

链接生效后 system_server 仍不稳定，采样呈每 8 秒起落一次（`t=1 空 / t=2 32761 / t=3 空 / t=4 31102 …`），`sys.boot_completed` 依旧为空。下一个嫌疑是 A47 时发现的 ashmem 缺失：

```
zcat /proc/config.gz | grep -iE "ASHMEM|MEMFD"
# CONFIG_MEMFD_ASHMEM_SHIM is not set
# CONFIG_ASHMEM is not set
CONFIG_MEMFD_CREATE=y
```

`GenerationRegistry` 报 `java.io.IOException: ashmem creation failed`（`MemoryIntArray.nativeCreate` → `GenerationRegistry.getBackingStoreLocked:126` → `SettingsProvider.call` → `DropBoxManagerService.trimToFit` / `BootReceiver.addTombstoneToDropBox`），触发点在 Watchdog 注册 settings observer 的路上。这条要么改内核配置，要么给 `libandroid` 补一层 ashmem shim。

### 12.7 一条不要碰的捷径

`setprop ctl.restart zygote` 在这台设备上会让 zygote64 卡进不可中断睡眠：

```
/proc/<pid>/status: State: D (disk sleep)
/proc/<pid>/wchan:  synchronize_rcu_expedited
SigPnd: 0000000000000100        ← SIGKILL 已排队
kill -9 → rc=0，但进程仍在
```

只有整机重启能解锁。zygote 本来就在每 5 秒崩一轮，改完文件它下一次自动重启就会读到新配置，不需要手动 restart。
## 十三、最后一层：`sys.boot_completed` 仍然是空，因为 netd 在这套内核上必然死

A50 剥掉 `netd.rc` 的 `onrestart restart zygote` 之后，两个 zygote 不再被连坐，
system_server **第一次真正被 fork 出来**，并且在一个 180 秒的采样窗口里 pid 一直是 2213
（此前每 5 秒换一个）。但 `sys.boot_completed` 依旧是空，Watchdog 每 60 秒打死它一次：

```
Watchdog: *** WATCHDOG KILLING SYSTEM PROCESS: Blocked in handler on main thread (main)
  at java.lang.Thread.sleep(Native Method)
  at android.net.util.NetdService.get(NetdService.java:96)
  at android.net.util.NetdService.get(NetdService.java:114)
  at com.android.server.NetworkManagementService$Dependencies.getNetd(NetworkManagementService.java:123)
  at com.android.server.NetworkManagementService.connectNativeNetdService(NetworkManagementService.java:431)
  at com.android.server.NetworkManagementService.create(NetworkManagementService.java:262)
  at com.android.server.SystemServer.startOtherServices(SystemServer.java:2033)
*** GOODBYE!
```

netd 侧只有两行：

```
netd: Setting up BandwidthController hooks: 316341us
netd: Failed to initialize BandwidthController (Operation not permitted)
```

### 13.1 根因是内核构建选择，不是用户态 bug

```
zcat /proc/config.gz | grep -E "^CONFIG_(NETFILTER|IP_NF|NF_)"
CONFIG_NETFILTER=y
CONFIG_NETFILTER_ADVANCED=y
CONFIG_NETFILTER_INGRESS=y
CONFIG_NETFILTER_XTABLES=m
CONFIG_NF_CONNTRACK=m
CONFIG_NF_NAT=m
CONFIG_IP_NF_IPTABLES=m
CONFIG_IP_NF_FILTER=m
CONFIG_IP_NF_MANGLE=m
CONFIG_IP_NF_NAT=m

ls /vendor/lib/modules/ | grep -iE "iptable|nf_|xt_"     ->  （空）
ls /vendor/lib/modules/ | wc -l                          ->  45
cat /proc/net/ip_tables_names                            ->  No such file or directory
```

netfilter 编成了模块（`=m`），但**一个 netfilter `.ko` 都没打进 vendor 分区**。
模块不在，内核里就没有任何 iptables 表：

```
/system/bin/iptables -t filter -L
iptables v1.8.7 (legacy): can't initialize iptables table `filter':
  Table does not exist (do you need to insmod?)
```

`netd` 在 `InitBandwidthController()` 里用 `iptables-restore` 建立带宽统计链，
这一步失败它就 `exit()`。而 `system_server` 在 `startOtherServices()` 里同步调用
`NetdService.get()`，那个函数是 `Thread.sleep` 轮询 —— 主线程被卡住 60 秒，
Watchdog 判定系统挂死，把自己杀掉。于是：

**netd 死 → system_server 卡 60 秒 → Watchdog 杀 system_server → zygote 重新 fork →
再来一遍 → `sys.boot_completed` 永远为空。**

这也解释了为什么 A50 之前所有「让 zygote 活下来」的努力都只是在往下挪一层：
真正的死结在 netd 与内核之间，跟 ANGLE、跟 zygote 都无关。

### 13.2 修法：让 iptables 直接成功

既然内核里根本没有 netfilter，任何规则写进去都不可能有实际效果。
那么让 `iptables` **返回成功**，在行为上完全等价于「netfilter 不存在」，
但 netd 能活下来、system_server 能继续 boot。

```sh
#!/system/bin/sh
me=$(basename "$0")
case "$me" in
  *-save)    exit 0 ;;                          # 空规则集
  *-restore) cat > /dev/null 2>&1; exit 0 ;;    # 吃掉 stdin，否则 netd 写管道会卡
esac
exit 0
```

三个细节都不能少：

1. **`-restore` 必须把 stdin 读空**。`iptables-restore` 的输入是 netd 写进管道的规则文本；
   子进程不读，netd 的 `write()` 迟早阻塞在满管道上，症状会变成另一种卡死。
2. **`/system` 是只读的，但 `mount --bind` 覆盖单个文件不需要写权限**，只要挂载点存在。
   `iptables` / `iptables-restore` / `iptables-save` / `ip6tables*` 全是同一个二进制的符号链接，
   一次 bind 全部覆盖。
3. **在哪一层 bind 决定 netd 会不会崩第一次**：
   - initramfs 阶段（`switch_root` 之前，`$A/system` 已挂上）→ netd 第一次启动看到的就是 stub，**零崩溃**；
   - `cas-net.sh` 的 keeper 里（`on boot` 之后）→ netd 已经崩过几轮，需要 `setprop ctl.start netd` 把它拉回来。
   A51 两层都做：initramfs 里 bind（主），keeper 的 `fw_stub()` 兜底（防止文件级 bind 不跨 `switch_root`）。

设备上手工验证（决定性）：

```sh
mount --bind /data/fipt/iptables /system/bin/iptables     # mount rc=0
/system/bin/iptables -t filter -L                         # rc=0
setprop ctl.restart netd; sleep 8                         # getprop init.svc.netd = running
```

`netd` 从此持续 `running`，`system_server` 不再死在 `NetdService.get()`。

### 13.3 顺带记录：这台内核上 `reboot` 的每条路都不通

```
setprop sys.powerctl reboot,bootloader      ->  无反应
/system/bin/reboot bootloader               ->  无反应

dmesg:
[1724.804555] init: Received sys.powerctl='reboot' from pid: 1206 (/system/xbin/mqsasd)
[1726.165285] init: sys.powerctl: do_shutdown: 0 IsShuttingDown: 0
```

`do_shutdown: 0` —— init 收到属性但从不执行关机。同一个内核缺陷也让 zygote 的
`onrestart` 里那句 `write /sys/power/state on` 报 `Invalid argument`。

**唯一可用的重启路径**：

```sh
echo 1 > /proc/sys/kernel/sysrq
echo b > /proc/sysrq-trigger
```

### 13.4 顺带记录：不必等 fastboot，可以从 Android 里直接写 boot 分区

```
/dev/block/by-name/boot -> /dev/block/sde50
/sys/class/block/sde50/size = 262144     (x 512 = 134,217,728 B，与镜像大小完全一致)
```

流式推送 + 校验 + 刷写（`_a50push.ps1` / `_a51go.ps1` 实现）：

```
shell:  (/data/busybox nc -l -p 5561 > /data/a51.img &)      # 主连接全程不关，否则 nc 被 SIGHUP
data :  第二条 TCP 灌 134,217,728 B（1 MB 缓冲）              # 实测 26 秒
verify: stat -c %s + sha256sum                                 # 不匹配就绝不刷
flash : dd if=/data/a51.img of=/dev/block/sde50 bs=1048576 conv=fsync && sync
check : dd if=/dev/block/sde50 bs=1048576 | sha256sum          # READBACK MATCH 才算完
```

这条通道让每次迭代不再需要主人手动进 fastboot —— 之前每一轮都要靠一次
「长按电源键断电重启 + 抓 fastboot 窗口」。


## 十四、A52：不再绕，直接把 netfilter 与 ashmem 编进内核

第十三节把 netd 的死因查到了内核构建选择上，A51 用「假 iptables」绕过去。绕行能救急，
但它有两个无法回避的副作用：

1. 假 `iptables` 会把将来**真的** netfilter 一起盖掉，永远无法验证内核到底修好了没有；
2. ashmem 那条完全没动（`CONFIG_ASHMEM` / `CONFIG_MEMFD_ASHMEM_SHIM` 都是 `is not set`），
   `GenerationRegistry: ashmem creation failed` 随时可能以另一种形态回来。

A52 在源头修：`/home/cas/anyhmos/ack515/.config` 里把 netfilter（v4 + v6 + netd 需要的全部
match/target）与 ashmem 全部从 `=m` / `is not set` 改成 **`=y`**，重新编 `Image`。

### 14.1 为什么必须是 `=y` 而不是 `=m`

这台设备的 `/vendor/lib/modules/` 只有 45 个 .ko，一个 netfilter 模块都没有，而且没有任何
init 路径会去 insmod。`=m` 在这里等价于「不存在」。第一次我用 `scripts/config --module`
批量设置，`olddefconfig` 之后 `CONFIG_NETFILTER` 直接变成 `is not set` ——
因为 `NETFILTER` 是 bool，`--module` 对 bool 无意义，子项随之全部塌掉。改用 `--enable` 才通过。

`IPV6` 是同一个坑的另一种形态：它原来是 `=m`，而 `IP6_NF_IPTABLES` 的
`depends on INET && IPV6` 是 tristate 依赖，`IPV6=m` 时子项最多只能 `=m`。要 `ip6tables`
内置，必须先把 `IPV6` 变 `=y`。

### 14.2 符号级证据（不是只看 .config）

```
ffffffc008eb9a6c t ashmem_mmap
ffffffc009b17d50 t ashmem_init
ffffffc009b1ea08 t iptable_filter_init
ffffffc009b1eab4 t iptable_mangle_init
ffffffc009b1eb58 t iptable_nat_init
ffffffc009b201fc t ip6table_filter_init
```

`_ahbn_verify_a52.sh` 更进一步：用 `dd` 从 **boot.img 的 0x1000** 切出 kernel 段，
`truncate` 到 header 的 `kernel_size`，再在**这一段**上 `strings` 找 `ip_tables` / `ip6_tables` /
`ashmem` / `quota2` / `IDLETIMER`。这样验的是「镜像里真的有」，而不是「构建脚本说它有」。

### 14.3 用户态同步退场

A51 的垫片改成默认关闭：

```sh
if [ -f "$A/system/bin/iptables" ] && [ -f /fwstub.enable ]; then ... fi   # initramfs 侧
fw_stub() { [ "$(getprop cas.fwstub)" = "1" ] || return 0 ; ... }          # cas-net.sh 侧
```

正常情况什么都不做，让 netd 用真表跑；万一 `InitBandwidthController` 仍然失败，
`setprop cas.fwstub 1` 之后 keeper 下一轮（10 秒）接上垫片，不用重刷。

### 14.4 产物

```
boot-A52-android-netfilter.img   134,217,728 B
sha256 3b6aeeb4d95686ae66f2748b15c17d9cbeb6576e36b7e3de2984354afe6f3b4d
initramfs.debian-a52.cpio.gz     52,204,778 B
Image                            34,695,680 B（A51 是 33,868,288 B，涨 827,392 B）
```

完整施工图见 `docs/10-a52-kernel-netfilter-ashmem.md`。

### 14.5 一个不该被误判的警告

`patch_image_header.py` 看到 `Image` 前 16 字节是 `4d 5a 40 fa`（`MZ` + `0xfa405a4d`）会喊
「带 EFI/PE 头，ABL 会拒」。但 A50、A51 的镜像头也是 `4d 5a 40 fa`，而它们都正常启动过 ——
`CONFIG_EFI_STUB=y` 的 arm64 Image 天生就带这个头，ABL 不看它。这条是**已知误报**，
不要因为它去关 `CONFIG_EFI`：关掉会改 image 布局，在验证链已跑通的前提下等于自找变量。
