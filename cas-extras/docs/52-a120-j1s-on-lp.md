# A120：J1S 开屏命令改用原厂 LP 传输

> 2026-12-04。A119（#47）实机仍黑。用户重启后已核实真机运行 A120（#48）；首包确实为 LP，PP_DONE 仍为 0。屏幕实物现象尚待用户确认，见 §5。

## 1. A119 实机定界

[A119 首次现场取证](<D:/deepseek-harness/tmp/a119/field-a119-first.log#L49-L73>)记录 `CAS119 catalog` 和 `CAS118 te route: intf=1 source=0 rdptr=450 pp_done=8 ctl_start=43`；[两次采样和整分区回读](<D:/deepseek-harness/tmp/a119/field-a119-first.log#L99-L125>)为同一 boot `74201f0e-0aa9-4833-89a6-2c9ba781f8b5`，`sys.boot_completed=1`，A119 SHA-256 匹配。

| 主 DRM IRQ | 两次采样 | 能证明什么 |
|---|---:|---|
| `idx450` INTF1 RDPTR | `1814 → 2098` | 专用 bank 已启用并分发；不证明 GPIO66 上有真实面板 TE |
| `idx43` CTL2_START | `706 → 824` | 控制器有 START 事件；不证明发送了完整帧 |
| `idx8` PP0_DONE | `0 → 0` | 回调已登记，采样内仍未见完成；`failed wait_for_idle: id:31 ret:-110 pp:0` |

首两个 RDPTR 相隔 `33.139 ms`，接近当前 tearcheck 内部回绕计算值 `33.131 ms`（`4712 × 135 / 19.2 MHz`）。这支持“计数可以由内部时序产生”的解释，不证明外部 TE 一定没有。PP0_DONE 对照厂商与上游均为 TOP0 bit8；不改 IRQ 编号。详见 [A119 实机复盘](<E:/cas-linux/docs/51-a119-live-intf-te-guard.md#L61-L73>)。

## 2. 单变量依据与源码

- [MiCode J1S MP 板级配置](https://github.com/MiCode/kernel_devicetree/blob/dff15a4471e66022a3a38b872ee6a9aa151324d1/qcom/dsi-panel-j1s-42-02-0a-mp-dsc-cmd.dtsi#L132-L150) 和 [LineageOS 同一面板](https://github.com/LineageOS/android_kernel_xiaomi_sm8250/blob/6b34d24765327d746074c8e53b5ad0d24a51acc7/arch/arm64/boot/dts/vendor/qcom/dsi-panel-j1s-42-02-0a-mp-dsc-cmd.dtsi#L132-L151) 的 ON 表均为 `dsi_lp_mode`；[原厂镜像 DT](<E:/cas-linux/dts/cas-merged.dts#L26701-L26704>) 相同。[MiCode DSI 面板代码](https://github.com/MiCode/Xiaomi_Kernel_OpenSource/blob/b286e90108628643abec72c90deefbd1c17c4f94/techpack/display/msm/dsi/dsi_panel.c#L575-L598) 给每条消息设置 `MIPI_DSI_MSG_USE_LPM`。
- A119 的 J1S 原始消息固定 `flags=0`。ACK [DSI host prepare/restore](<//wsl.localhost/Ubuntu-24.04/home/cas/anyhmos/ack515/drivers/gpu/drm/msm/dsi/dsi_host.c#L2659-L2694>) 在非 LP 消息上清 DMA 控制的 `LOW_POWER`（bit26），传完才恢复。A119 [首个实际 ON DMA 回读](<D:/deepseek-harness/tmp/a119/field-a119-first.log#L55-L58>) 为 `dmactrl=10000000`，确是 HS。不能把 restore 后的回读当作发包时的模式。
- [A120 单文件差异](<D:/deepseek-harness/tmp/a120/a120-j1s-on-lp.patch#L1-L56>)：`j1s_send_cmds(..., const char *what, u32 flags)` 逐条透传；prepare 与默认关闭的 enable 补发都给 ON 表传 `MIPI_DSI_MSG_USE_LPM`（`0x2`），OFF 保留 `0`。命令字节、间隔、独立显示控制和亮度调用、时序、DSC、供电、复位、DPU/IRQ 以及 A98 都不改。原厂 OFF 同样声明 LP，但不在本次对照中。
- [原有首条传输日志](<//wsl.localhost/Ubuntu-24.04/home/cas/anyhmos/ack515/drivers/gpu/drm/msm/dsi/dsi_host.c#L1823-L1835>) 在 DMA 触发后、等待完成前读 `dmactrl`。A120 新增一条 ON 起始软件标记，复用现成回读。预期在 `CAS120 j1s: on-command start flags=0x2` 后首笔 `len=12` 读到 `dmactrl=14000000`，用于验证 bit26 已置。它不是面板 ACK；即使 56 条返回成功也不是物理显示的证明。

## 3. 主机产物与实测校验

| 文件 | 字节 | SHA-256 |
|---|---:|---|
| [A120 boot](<E:/cas-linux/work/out/boot-A120-lp-only.img>) | 134,217,728 | `7db3ad0e221b18cdd92d711f07f8a1a5de198476fb9407b0bcd393e194986012` |
| [A119 回退 boot](<E:/cas-linux/work/out/boot-A119-cas119.img>) | 134,217,728 | `bafcdb07a36ae02fed55256edf20ab26e9f70b31a6cfd9d16b458bc3f95c2059` |
| [A120 内核镜像](<E:/cas-linux/work/out/kernel-build/Image.boot.a120>) | 35,105,280 | `f55d7d0a2e3eb0c169cbe3d5340d1af65e1ca878e9691d615fb6dbf195b1083b` |

A120 MD5：`20eaaebd217f189374d6cc02b3c6b5e0`。5.15.195 #48，clang/LLD 18.1.3。[构建日志](<D:/deepseek-harness/tmp/a120/build.log#L39-L45>)为 `A120_BUILD_EXIT=0`；[封包独立回读](<D:/deepseek-harness/tmp/a120/verified.json.txt#L1-L23>)为 `A120_VERIFY_OK: A119_ROLLBACK_OK`，退出 0。Android v2 启动包从 `0x217c000` 起逐字节与 A119 相同；A98 ramdisk、DTB、cmdline 及原厂镜像尾部均未改。该校验不等于启动链签名验收。

[源码回退演练](<D:/deepseek-harness/tmp/a120/source-roundtrip.log#L1-L11>)检查 A120 → A119 原文件 → A120 正向及反向差异，`A120_SOURCE_ROUNDTRIP_OK`、退出 0，源码最终留在 A120。[离线观察脚本回归](<D:/deepseek-harness/tmp/a120/test-observe.log#L1-L11>) `Ran 6 tests` / `OK`、退出 0，未连接 A120 真机。Windows `Get-FileHash` 独立复核两版 boot、A120 内核、差异与源码备份共 5 件，`A120_WINDOWS_SHA256_OK files=5`、退出 0。

主机复验命令（当前产物原地只读；若要重编，先存档已发布镜像和构建记录，构建时间会因重跑而变）：

```powershell
wsl.exe -d Ubuntu-24.04 --user root -e python3 -B /mnt/d/deepseek-harness/tmp/a120/image.py verify
& 'C:/msys64/mingw64/bin/python.exe' -B 'D:/deepseek-harness/tmp/a120/test_observe.py'
Get-FileHash -Algorithm SHA256 -LiteralPath 'E:/cas-linux/work/out/boot-A120-lp-only.img','E:/cas-linux/work/out/boot-A119-cas119.img'
```

重建入口为 [build.sh](<D:/deepseek-harness/tmp/a120/build.sh#L1-L24>)（Ubuntu-24.04 下 `.../build.sh 16`，使用共享 flock）；[源码演练入口](<D:/deepseek-harness/tmp/a120/check-source-roundtrip.sh#L1-L18>)会临时改源文件，非只读。

## 4. 真机验收与设备回退

1. 测前核对 A120 的哈希，保留上表 A119（已知能启动但仍黑）和物理 Fastboot 恢复条件；如果安装，只写已确认 CAS 的 `boot`，不动 DTBO、vbmeta、userdata。任何代刷均等待明确指示；写入状态不明就停，不盲目重启。
2. 刷后等电脑重新识别，等开机约 1–2 分钟，观察是否显示、闪亮/花屏或一直黑。若仍黑，短按一次电源，留意是否闪亮，USB 是否仍在；若显示正常，确认后再测短按熄屏/唤醒。先记录物理结果，暂不换下一版。
3. 用 [observe.py](<D:/deepseek-harness/tmp/a120/observe.py#L44-L89>)核对 CAS、#48、同一 boot 及整 boot SHA，采 GPIO66 软件复用、首次 ON 发包的 bit26、主 DRM `idx8/43/450` 两次计数。测量时保持唤醒且有提交；脚本只读，不读取裸 MMIO、整段寄存器或 GPIO debug，不运行 gpiomon。

```powershell
& 'C:/msys64/mingw64/bin/python.exe' -B 'D:/deepseek-harness/tmp/a120/observe.py' --interval 10 --hash-boot
```

| 现场结果 | 如何判定 |
|---|---|
| `LP_BIT26=1`，PP_DONE 持续增加且屏幕能亮醒 | 单变量呈正结果；仍以实物正常和唤醒复测为最终判据。 |
| `LP_BIT26=1`，有 RDPTR / CTL_START，PP_DONE 仍为零 | ON 走 LP 已验证但单改不足。先区分 TOP0 bit8 未产生还是未分发；只考虑驱动已上电路径内、限额在清状态前取证。确认硬件不产出时再评估 CAS 单接口 CTL0 对照，不与 TE 时序、DSC 或供电叠加。 |
| `LP_BIT26=1`，PP_DONE 增但屏幕仍黑 | 上游提交进展与光学显示分开，继续用单变量核对面板链，不用计数宣布亮屏。 |
| `LP_BIT26=0` 或首笔不可关联 | 没有验证到此实验的发送模式，先查版本/日志，不把这次记作 LP 无效。 |

若 A120 不能正常启动，按现场已知的物理方式进 Fastboot，只恢复上表经 SHA 核实的 A119 boot；不使用格式化、解锁、禁用验证或改其他分区作为恢复步骤。五项 A98 用户态烘焙与 A94 system_server / services.jar 遗留均不在本轮。

## 5. A120 重启后的实机取证

用户报告已重启，尚未描述屏幕。Windows 枚举 `CAS0001` 和 UsbNcm #2 正常，已知对端 `169.254.42.1` ping 两次均 TTL=64。[只读样本](<D:/deepseek-harness/tmp/a120/field-a120-reboot.log#L1-L20>)确认设备 CAS、内核 `5.15.195 #48`，boot ID `feaeb687-2272-4ea8-8815-a337a701ece8` 与 A119 不同，`sys.boot_completed=1`。DRM 软件状态为 connected/enabled，SurfaceFlinger `running`，不是屏幕物理验证。

[开机日志](<D:/deepseek-harness/tmp/a120/field-a120-reboot.log#L55-L73>)中，`CAS120 j1s: on-command start flags=0x2` 后首笔 `len=12`、`dmactrl=14000000`，对比 A119 只差 `0x04000000`，已验证**主机发起首包时选择 LP**。驱动回放 56 条未报错不等于面板确认收包。

| 主 DRM IRQ | 同 boot 两次计数 |
|---|---:|
| `idx450` INTF1 RDPTR | `3615 → 3938` |
| `idx43` CTL2_START | `1349 → 1470` |
| `idx8` PP0_DONE | `0 → 0`（`cb:1`） |

同 boot 两次采样 uptime `156.45 → 170.32 s`；`failed wait_for_idle: id:31 ret:-110 pp:0` 仍出现。首两次 RDPTR 相隔 `33.134 ms`，和 A119 的 `33.139 ms`、内部回绕估计 `33.131 ms` 接近，不能判定 GPIO66 有外部 TE。[整分区回读与对照摘要](<D:/deepseek-harness/tmp/a120/field-a120-reboot.log#L100-L126>)为 `A120_PARTITION_SHA256_OK` 与 `A120_OBSERVE_OK`，脚本退出 0。

结论：ON 首包的模式切换已落到控制器，但这次没有观测到 PP_DONE 恢复。等待实际是亮、闪/花屏还是纯黑，若仍黑按 §4 的判据先分辨硬件未置位与驱动未分发。不新增镜像，不代刷、不重启、不裸读 MMIO。
