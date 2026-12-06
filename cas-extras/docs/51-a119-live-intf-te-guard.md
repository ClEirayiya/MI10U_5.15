# A119：用实机设备树识别 CAS DSI0，启用 A118 的 INTF TE 路径

> 2026-12-04。主人已刷 A119（#47），仍黑。整 boot 哈希核实为 A119，INTF1 TE 路径确实启用，RDPTR 与 CTL_START 有中断，但 PP_DONE 仍为零。见下方实机复盘。本次现场核对只读，未刷机或重启。

## 1. A118 现场：引脚复用正确，驱动仍用旧 PP RDPTR

- [A118 身份、引脚、IRQ](<D:/deepseek-harness/tmp/a118/pack/field-a118-first.log#L1-L36>) 与 [二次采样、整分区回读](<D:/deepseek-harness/tmp/a118/pack/field-a118-first.log#L95-L113>)：5.15.195 #46、boot ID `c44cbba4-ad48-4296-836e-0625d571a647`、`sys.boot_completed=1`、设备整 boot SHA-256 等于 A118 成品；GPIO66 的 pinmux owner 为 `ae94000.dsi.0`，function 为 `mdp_vsync`，未被 GPIO consumer 当普通 IO 占用。此输出证明软件选择，不等于测量电平或脉冲。
- [A118 实际路由与超时](<D:/deepseek-harness/tmp/a118/pack/field-a118-first.log#L48-L74>)：`CAS117 cmd route: intf=1 pp=0 ctl=2 mux_op=1 irq_pp=8 irq_rdptr=12 irq_ctl=43`。两次 `core_irq`，PP_DONE(8) `0→0`、旧 PP RDPTR(12) `0→0`、CTL_START(43) `1496→1615`，三者 `cb:1`；无 idx450 记录。`failed wait_for_idle … ret:-110 pp:0` 仍重复。**这不是 INTF1 TE 启用后仍零中断，而是 A118 根本没有选它。**
- [活动设备树](<D:/deepseek-harness/tmp/a119/of-baseline.log#L8-L19>) 的根为 `qcom,kona-mtp`、`qcom,kona`、`qcom,mtp`，与[小米官方板级 overlay](https://github.com/MiCode/kernel_devicetree/blob/dff15a4471e66022a3a38b872ee6a9aa151324d1/qcom/cas-sm8250-overlay.dts#L13-L17) 一致。主机封包的 FDT 含 `xiaomi,cas`，但运行时没有该串；没有证据区分加载器具体在哪一步换了根，驱动不能以其保留作为前提。

## 2. A119 只修一个选择条件

[单文件源码差异](<D:/deepseek-harness/tmp/a119/a119-live-dsi0-guard.patch>)：仅 `DPU_HW_VER_600 → sm8250_cfg_init()` 将 A118 的 `of_machine_is_compatible("xiaomi,cas")` 改为验证**活动设备树**：启用的 `cas,j1s-42-02-0a` 面板、`reg=0`（VC0），其直接父节点也是启用的 `qcom,mdss-dsi-ctrl`，且 `of_address_to_resource()` 转换后的首资源起址为 `0x0ae94000`。只查 OF 元数据，不探测寄存器。成功才替换为 CAS 专用 INTF1 table、加专用 IRQ bank，并记 `CAS119 catalog: live DSI0 J1S enables INTF1 TE`。非 CAS 根标签或通用 Kona 设备不会单凭根字符串启用。

A118 已写好的 INTF TE、`rdptr=450`、原 PP_DONE(8)/CTL_START(43)、面板、DSI 时钟和命令、DSC、DTB、A98 ramdisk 与 cmdline 全部保留。A118 驱动的 `prepare_idle_pc` 虽已登记，但现行 encoder idle event 未调用；外部 TE 在 post-kickoff 接通，autorefresh 路径只在检测到既有使能位时停用。A119 不改变这两个生命周期。

## 3. 成品、复验与回退

| 产物 | 大小 | SHA-256 |
|---|---:|---|
| [A119 boot（5.15.195 #47）](<E:/cas-linux/work/out/boot-A119-cas119.img>) | 134,217,728 B | `bafcdb07a36ae02fed55256edf20ab26e9f70b31a6cfd9d16b458bc3f95c2059` |
| [A119 kernel blob](<E:/cas-linux/work/out/kernel-build/Image.boot.a119>) | 35,105,280 B | `65b51bb2c3767a1e91a978a71316aa16ac0a381d9ecf5c6903b899923e28ec27` |
| [已验证原件 A118 回退 boot](<E:/cas-linux/work/out/boot-A118-cas118.img>) | 134,217,728 B | `df39ea48b2ad113f45fa19603371846ca8a78a046840e4ab7eecb2fa419d893c` |

- [构建日志](<D:/deepseek-harness/tmp/a119/build.log#L58-L62>)：Ubuntu clang/LLD 18.1.3，`A119_IMAGE_BUILT bytes=35105280`、`A119_BUILD_EXIT=0`。Windows `Get-FileHash` 对 boot 两件、kernel blob、DTB、差异五件另一次复算匹配，`A119_WINDOWS_SHA256_OK files=5`，退出 0。
- [封包回读](<D:/deepseek-harness/tmp/a119/verified.json.txt#L1-L23>)：Android boot header v2/4096，校验项目定义的镜像 ID 与内嵌 kernel。内核页区域之后从 `0x217c000` 到镜像末尾与 A118 逐字节相同，包含 54,924,971 B A98、425,405 B DTB（offset `0x55de000`）与 `0x5646000` 开始的原厂尾；命令行 494 B 同 A118。只验结构和字节，不等于 AVB 或上机认证通过。
- [源码回退演练](<D:/deepseek-harness/tmp/a119/source-roundtrip.log#L1-L7>)：验证当前只改一文件，restore 回 A118 八文件快照校验，重新 apply，再跑反向差异检查，`A119_SOURCE_ROUNDTRIP_OK`，退出 0；当前 ACK 留在 A119。源树回退不是设备分区回退。
- [观察脚本](<D:/deepseek-harness/tmp/a119/observe.py>) 的 [四项离线测试](<D:/deepseek-harness/tmp/a119/test_observe.py>) 覆盖主 DRM 计数解析、登记与增量区分、错版本提前停止、不同 boot ID 拒绝合并。`Ran 4 tests`、`OK`、退出 0；实机随后也以同脚本取证，见 §5。

已执行的主机命令（PowerShell）：

```powershell
wsl.exe -d Ubuntu-24.04 --user root -e bash /mnt/d/deepseek-harness/tmp/a119/build.sh 16
wsl.exe -d Ubuntu-24.04 --user root -e bash /mnt/d/deepseek-harness/tmp/a119/check-source-roundtrip.sh
wsl.exe -d Ubuntu-24.04 --user root -e python3 -B /mnt/d/deepseek-harness/tmp/a119/image.py verify
& 'C:/msys64/mingw64/bin/python.exe' -B 'D:/deepseek-harness/tmp/a119/test_observe.py'
```

独立 verify 末行 `A119_VERIFY_OK: A118_ROLLBACK_OK`。若用户明确安排设备安装，只允许已识别的 CAS 的 `boot`，核实 A118 回退原件和可进入物理 Fastboot；写后同步、整分区回读 SHA-256 匹配再重启。写入状态不明则停止，不重试或盲目重启。不动 DTBO、vbmeta 或 userdata。

## 4. A119 真机的判定顺序

1. 刷后待电脑重新识别、Android 启动，先看 1–2 分钟：正常 / 闪亮花屏 / 纯黑。短按电源一次，记录是否唤醒或闪一下、电脑是否仍能识别。等待确认，不自行换版。
2. 只读核对 #47、新 boot ID、整 boot SHA-256（可用时）；观察脚本采同一 boot 下两份 `core_irq`，确认 GPIO66 的 `mdp_vsync`；再找 catalog marker、`CAS118 te route: intf=1 source=0 rdptr=450 pp_done=8 ctl_start=43` 与 idx450 的 `cb:1`。在屏处于唤醒、有提交的采样窗口比较计数。实机已运行的现场命令：

```powershell
& 'C:/msys64/mingw64/bin/python.exe' -B 'D:/deepseek-harness/tmp/a119/observe.py' --interval 10 --hash-boot
```

| 真机表现 | 解释和下一步 |
|---|---|
| catalog / CMD route 没齐，仍选 idx12 | 先查版本、活动 OF、是否已 modeset；不能说已经试过 INTF TE。 |
| route 写明 450 但 `cb` 未入表 | 查 vblank 注册和 encoder idle/resume；尚未走到测试硬件事件那层。 |
| idx450 `cb:1`、有效采样窗内 `irq` 无增量 | 查外部 TE gate 的生命周期、面板 DCS 和专用 irq bank；引脚复用本身不能证明面板发 TE。 |
| idx450 增、idx8 不增 | 已有 INTF RDPTR 分发，但未观测到 PP_DONE；聚焦 CMD kickoff→PP_DONE 与中断分发。 |
| idx450/8 持续增仍黑 | 确认面板收包/光学显示链；首个独立变量是 ON 表单消息 LP。原厂 LP 对现版 HS，A119 首包 `dmactrl=10000000` 未置 `0x04000000`。不混时序/命令表、VDDIO 或 DSC。 |
| 显示正常，短按灭亮与唤醒均正常 | 才验收亮屏；单次 PP_DONE、CTL_START 增长或软件 fallback 不是显示证据。 |

不读任何裸 MMIO、整段寄存器 debugfs、`/sys/kernel/debug/gpio`，不使用 gpiomon。灯 / miui-services / sensors hals.conf / EGL 软渲染 / adbd 自启仍未烘焙到 A98，本变更不包含它们。

## 5. A119 实机复盘：新路径确实在用，帧完成仍为零

主人报告刷 A119 仍黑。[身份与首份采样](<D:/deepseek-harness/tmp/a119/field-a119-first.log#L1-L36>) 是 CAS、5.15.195 #47，boot ID `74201f0e-0aa9-4833-89a6-2c9ba781f8b5`，GPIO66 为 `mdp_vsync`。[第二份采样与完整回读](<D:/deepseek-harness/tmp/a119/field-a119-first.log#L99-L125>) 同一 boot，`sys.boot_completed=1`，boot SHA-256 等于成品，`A119_OBSERVE_OK`（退出 0）。

| 主 DRM 软件计数 | 首次 → 再次 | 实证 |
|---|---:|---|
| INTF1 RDPTR `idx450` | `1814 → 2098` | catalog、路由、回调及中断分发均成立 |
| CTL2_START `idx43` | `706 → 824` | 有硬件 START 事件，不等于出帧 |
| PP0_DONE `idx8` | `0 → 0` | 回调已登记，未见完成；仍 `failed wait_for_idle … ret:-110 pp:0` |

[同一启动的日志](<D:/deepseek-harness/tmp/a119/field-a119-first.log#L49-L73>) 中，idx450 前两次相差 `33.139 ms`。按当前 tearcheck 的 `2 × 2356`、设备树标称 `vsync=19.2 MHz` 和整数分频 `135` 计算，内部计数的预测值约 `33.131 ms`。这与实测吻合，不能仅凭 idx450 增长认定 GPIO66 收到了面板回传的 TE 边沿。A119 的路由缺失已经修好，PP_DONE 为零的根因未定。

首笔 ON 初始化的 `dmactrl=10000000` 显示硬件选择 HS，而 [MiCode](https://github.com/MiCode/kernel_devicetree/blob/dff15a4471e66022a3a38b872ee6a9aa151324d1/qcom/dsi-panel-j1s-42-02-0a-mp-dsc-cmd.dtsi#L132-L150) 与 [LineageOS](https://github.com/LineageOS/android_kernel_xiaomi_sm8250/blob/6b34d24765327d746074c8e53b5ad0d24a51acc7/arch/arm64/boot/dts/vendor/qcom/dsi-panel-j1s-42-02-0a-mp-dsc-cmd.dtsi#L132-L151) 都是 LP。[A120](<E:/cas-linux/docs/52-a120-j1s-on-lp.md>) 用原厂 LP 发送方式作为单变量对照，不把该差异当作已证明的根因。
