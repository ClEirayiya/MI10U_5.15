# A116 → A117：CMD 路由补齐与帧完成验证

**状态（2026-12-04，UTC+08）：A117 / 5.15.195 #45 已刷入、完整回读一致，Android 已启动完成；PP_DONE 只有一次，后续提交仍超时。等待主人确认 A117 屏幕现象。**

## 1. A116 现场证据与修正

- A116 已走 CMD 路径，映射为 PP0 / INTF1 / CTL2；PP0 tearcheck 已使能，行计数当时为零；有 `wait_idle ret=-110 pending_cnt=1`。这说明具体帧没有在等待窗口内交回 PP_DONE，不能由 DSI/MDP 总中断数倒推出帧送达。
- 原始日志已见 PP_DONE（8）、RDPTR（12）、CTL_START（43）使能。第 1 / 10 次 PP_DONE 超时会在请求快照后摘掉 RDPTR，却不更新 `vblank_refcount`；后续 refcount 2→1→2 不跨零，不能重新注册。它解释二次丢失 RDPTR，不证明首次 PP_DONE 超时由它引起。PP_DONE 与 RDPTR 分别推进 kickoff 和 vblank，不能互相替代。
- DPU 子块相对 MDP 0xae01000，PP0 为 0xae71000（有 TE2），INTF1 为 0xae6b800，INTF0 为 0xae6a800。A116 最后裸读的是 INTF0，随即 `Bus error`、通道失联；没有证据把二者定为唯一因果。禁止再用裸 MMIO、整段 INTF dump 或 `/sys/kernel/debug/gpio` 取证。
- CMD enable 原本已调用 `update_pending_flush_intf()`；一次运行期 mask 不足以证明初次 modeset 没设 INTF flush。CTL `0x018` 是 FLUSH，`0x01c` 才是 START。厂商 `trigger_start` 同样只写 CTL_START，并无额外「每帧触发 DSI」动作。
- `CMD_CFG0=0x8` 是 RGB888；不以 `TRIG_DMA` 回读是否自清判断 DSI 命令完成。若后续需要验证单笔 DCS，用同笔 DMA 完成位 / completion，把硬件 ISR、poll 恢复和最终超时分开。

## 2. A117 行为差异

| 改动 | 作用与边界 |
|---|---|
| CMD 配置 CTL 后调用 `bind_pingpong_blk(intf, true, hw_pp->idx)` | enable / runtime restore 共用；复用 ACK 视频路径现有的 INTF 输入路由。`CAS117 mux` 记录原值和写入目标，不增加写后探读；低四位 `0xf` 是解绑，PP0 选择值为 `0`。 |
| 删除 PP_DONE 超时直接摘 RDPTR 的动作 | 保留 refcount 门控、快照、pending 清理及 CTL reset 恢复，不把 PP_DONE 与 RDPTR 混为同一条 IRQ。 |
| 限制 A115 的强制 CTL_START | CMD 仅走自己的 `trigger_start`；参数 `cas_vid_force_start` 只为 ENABLING/ENABLED 且没有物理 start op 的 video 留后备路径。 |
| 删除高频和裸诊断回读 | `CAS117 hw_irq` 记录每个 IRQ 计数开头两次的真实分发，`CAS117 irq_fallback` 单记等候超时、读到 IRQ 状态后补调回调。CAS 的 DPU 快照跳过全部 INTF；runtime PM resume 失败不读取 DPU 快照。 |

具体差异见 [A117 源码补丁](<D:/deepseek-harness/tmp/a117/a117.patch>)。本次没有改 DSI、面板初始化、TE 参数、DTB 或 Android 用户态。厂商 INTF TE 引擎、GPIO66 `mdp_vsync` pinmux 与独立 TE IRQ bank 是后续可单独验证的候选；不把厂商 INTF 参数直接挪到 ACK PP。

## 3. 构建、校验与回退

| 文件 | 字节 | MD5 | SHA-256 |
|---|---:|---|---|
| [A117 boot 镜像](<E:/cas-linux/work/out/boot-A117-cas117.img>) | 134,217,728 | `934d93bd458a5cddcd3d75a721c3ebe8` | `4689a70243f6d18cd6ccdf9af1d423a5fba40e21204bb4b19c1f71d3d075d092` |
| [A116 回退镜像](<E:/cas-linux/work/out/boot-A116-cas116.img>) | 134,217,728 | `71d8d62cb7ef6580796e768d89f134e3` | `701b3a577102064d485fee479d81703fb96c8003e0057a571cc2ce497b19145f` |
| [A117 kernel blob](<E:/cas-linux/work/out/kernel-build/Image.boot.a117>) | 35,105,280 | — | `bf67277647f770556c8accf98d8c1fe8092c63d1856d5009ce5d0e3d272bfbbd` |

WSL Ubuntu-24.04 / clang 18.1.3，`make -j16 ARCH=arm64 LLVM=1 Image` 成功；从链接的 ARM64 Image 将 text offset 规范为 `0x80000`。Android boot v2 / header 1660 B / page 4096；对比 A116，除内核与随之更新的 ID 外，A98 ramdisk（54,924,971 B）、A86 DTB（424,961 B）、cmdline（494 B）与 `0x5646000` 起的 stock 尾逐字节一致。复制 stock 尾不等于生成或通过 AVB 签名。

[构建日志](<D:/deepseek-harness/tmp/a117/build.log#L37-L80>)原文：

```text
A117_IMAGE_BUILT bytes=35105280
#define UTS_VERSION "#45 SMP PREEMPT Fri Dec 4 17:29:50 CST 2026"
A117_VERIFY_OK: A116_ROLLBACK_OK
A117_BUILD_EXIT=0
```

复验已发布文件（只读；已运行，退出码 0）：

```powershell
wsl.exe -d Ubuntu-24.04 --user root -e python3 -B /mnt/d/deepseek-harness/tmp/a117/image.py verify
wsl.exe -d Ubuntu-24.04 --user root -e git -C /home/cas/anyhmos/ack515 apply --check --reverse /mnt/d/deepseek-harness/tmp/a117/a117.patch
Get-FileHash -Algorithm SHA256 -LiteralPath E:/cas-linux/work/out/boot-A117-cas117.img,E:/cas-linux/work/out/boot-A116-cas116.img
```

生成流程为 [build.sh](<D:/deepseek-harness/tmp/a117/build.sh>)（只用于准备好的 A116 #44 源树和空的 A117 输出位）。[校验明细](<D:/deepseek-harness/tmp/a117/verified.json.txt>) 已保存。源码已实测 `apply → restore → apply → check` 全部退出 0；需要恢复这 8 份 A116 源文件时，运行 `wsl.exe -d Ubuntu-24.04 --user root -e python3 -B /mnt/d/deepseek-harness/tmp/a117/patch.py restore`。它不回写构建产物或设备。旧镜像未覆盖；设备回退须先恢复已验证的刷写通道，再以表中校验值核对、写入和回读 A116，不能把本地验包当成回退实机已测。

## 4. 实机取证顺序（待操作与确认）

1. 先确认 A116 的屏幕基线：若仍无响应，拔 USB，长按电源约 12 秒，等 3 秒，再短按开机并插回 USB；等待 30–60 秒。记录「能显示画面 / 雪花或花屏 / 纯黑 / 无开机迹象」，以及有无振动或电脑 USB 重枚举。黑屏但有振动或 USB 不归为「无开机迹象」。
2. A116 现象确认后，再由主机侧检查已知通道、核验镜像和回退；本阶段不写 boot。允许上 A117 后，先确认 `uname -a` 为 #45；每次刷完均给物理测试步骤并等待回报。不要运行旧 A116 脚本的 `state` 或 `sweep`（包含裸寄存器访问）。
3. 恢复 shell 后，仅用下列只读命令。`core_irq` 已可读才采样，不挂载、不读其他 debugfs 项；同一开机内做两次采样，间隔约 10 秒。用 `CAS117 cmd route` 确认 IRQ 编号，若仍是 A116 的路由则对应 8/12/43。理想情况下从早期启动日志保留 `CAS117 mux`、`CAS117 hw_irq` 与第一条 `kickoff timeout` 的相对次序。

```sh
uname -a; getprop sys.boot_completed
dmesg | grep -E "CAS117|kickoff timeout|failed wait_for_idle|j1s:|dsi_poll|dsi_cmds2buf_tx" | tail -120
for irq in /sys/kernel/debug/dri/*/debug/core_irq; do
  [ -r "$irq" ] || continue
  printf "%s\n" "$irq"; grep -E "^idx:(8|12|43) " "$irq"
done
```

| 实机结果 | 下一步 |
|---|---|
| `CAS117 mux` 的低位 `f→0`，PP_DONE 开始增长 | 路由修正与帧完成恢复一致，但同一版本还有 START/RDPTR 修正，不能单独归因；以肉眼可见稳定画面为验收。 |
| MUX 原本即指向 PP0，CTL_START 增长而 PP_DONE / RDPTR 不增长 | 下一轮优先复核厂商 INTF TE、GPIO66 与专用 IRQ，保持 DSI 参数不变；不再假定 MUX 是根因。 |
| PP_DONE 增长但面板仍纯黑 / 花屏 | DPU 有帧完成，不等于像素正确抵达面板。优先验证 DSI/DCS 完成与面板初始化/亮度/像素流。 |
| 只有 `irq_fallback` 或没有 shell/计数 | 补调不是硬件 ISR；读取失败也不是零计数。保留该轮现象，不扩大 MMIO 扫描。 |

后续独立任务：灯补丁、miui-services、sensors hals.conf、EGL 软渲染、adbd 自启未烘焙；A94 的 system_server 周期性换 PID 与 services.jar 开机覆盖未解决。

## 5. 首次实机验证（2026-12-04）

- 主人确认 A116 重启仍黑屏、电脑检测正常；实机 #44、`sys.boot_completed=1`，详见 [A116 实机基线](<D:/deepseek-harness/tmp/a117/field-a116.md>)。
- 设备 `boot` 全分区先回读为 A116 SHA-256，与回退镜像一致。确认 by-name 指向 sde50、PARTNAME=boot、容量 134,217,728 B，未触碰其它分区。
- [实机工具](<D:/deepseek-harness/tmp/a117/device.py>)先核对同一 boot ID、上传镜像长度和 SHA-256，再写入、同步并重新回读。原文 `128+0 records out`、`134217728 bytes (128 M) copied`、`CAS_BOOT_WRITE_SYNC_OK`、`CAS_A117_FLASH_READBACK_OK`，退出 0；上传暂存已删除。
- [首次启动日志](<D:/deepseek-harness/tmp/a117/boot-a117-first.log>)：新 boot ID `cbc5b505-fc27-4516-b72f-300f6641fefb`、5.15.195 #45；52.21/62.32 s 时 `sys.boot_completed` 仍为空。再采样 144.02 s 时为 `1`，不是启动失败。
- [启动早期日志](<D:/deepseek-harness/tmp/a117/boot-a117-followup.log>)：`CAS117 mux: intf=1 pp=0 before=0x0 write=0x0`，表明 MUX 进入该配置函数时已指向 PP0，不支持「原来解绑」假设。`CAS117 cmd route … irq_pp=8 irq_rdptr=12 irq_ctl=43`。
- 0.996051 s 有一次 `CAS117 hw_irq: irq=8 count=1`，早于 1.364770 s 的首条 `CAS117 ctl_start write`，不能将它认作某一 Android 帧成功送屏。10.833468 s `irq_fallback: ctl_start irq=43 pending=1` 是软件补调，不计入下表硬件分发。

| 开机后 | PP_DONE（8） | RDPTR（12） | CTL_START（43） |
|---|---:|---:|---:|
| 52.21 s | 1 | 0 | 448 |
| 62.32 s | 1 | 0 | 525 |
| 144.02 s | 1 | 0 | 1249 |

三次采样三条 IRQ 都有 `cb:1`。RDPTR 不再被永久摘除，但没有硬件分发；PP_DONE 无持续进展，仍反复 `failed wait_for_idle … ret:-110 pp:0`。等待物理显示回报，不自动换版。若仍黑屏，下一轮先查 INTF TE 源、GPIO66 pinmux 和专用中断路径，不再按 MUX 猜测，也不做裸寄存器扫描。
