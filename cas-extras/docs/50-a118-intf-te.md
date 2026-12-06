# A118：按 MiCode / LineageOS 回移 CAS 的 GPIO66 → INTF TE

> 2026-12-04 实机更新：用户已刷 A118（#46），Android 启动完成、USB 可用但仍黑。GPIO66 已切到 `mdp_vsync`，但活动设备树的根不含 `xiaomi,cas`，驱动仍选旧 RDPTR idx12；INTF1 TE 未被启用。见 [A119 单变量守卫修复](<E:/cas-linux/docs/51-a119-live-intf-te-guard.md>)。下文构建与验收口径保留为 A118 的历史记录。

## 1. 依据和结论

- 用户确认 A117 物理重启后仍黑屏、电脑识别正常。[A117 重启实录](<D:/deepseek-harness/tmp/a117/boot-a117-physical-reboot.log#L1-L30>)：5.15.195 #45，boot ID `beee87c9-4881-4a57-99a5-a90b7c6028c3`，145 s 时 `sys.boot_completed=1`，PP_DONE(8)=0、旧 PP RDPTR(12)=0、CTL_START(43)=1278，三个回调均 `cb:1`。`failed wait_for_idle … ret:-110 pp:0` 重复。`CAS117 mux … before=0x0 write=0x0` 说明 PP0 数据路由原来已选中，不是解绑。首次启动偶见 PP_DONE=1，没有持续增长。
- [小米 MiCode 主内核 cas-q-oss](https://github.com/MiCode/Xiaomi_Kernel_OpenSource/tree/b286e90108628643abec72c90deefbd1c17c4f94) 和 [同版官方 CAS 设备树仓](https://github.com/MiCode/kernel_devicetree/tree/dff15a4471e66022a3a38b872ee6a9aa151324d1) 是两套发布；[板级 overlay](https://github.com/MiCode/kernel_devicetree/blob/dff15a4471e66022a3a38b872ee6a9aa151324d1/qcom/cas-sm8250-overlay.dts#L9-L17) 对应 CAS、板号 `<41 0>`。并不把原厂板号写入现用 A117 三份已合并树的 `<0 0>`。
- [LineageOS 固定提交](https://github.com/LineageOS/android_kernel_xiaomi_sm8250/tree/6b34d24765327d746074c8e53b5ad0d24a51acc7) 仍属 4.19.325 techpack，不是 5.15 DPU；与本地旧树取 13 个板级/显示样本逐字节对照一致。两个仓的三版 J1S 都使用 [GPIO66 TE、GPIO12 RESET](https://github.com/MiCode/kernel_devicetree/blob/dff15a4471e66022a3a38b872ee6a9aa151324d1/qcom/xiaomi-sm8250-common.dtsi#L579-L610)，GPIO66 两态为 `mdp_vsync`、2 mA、下拉（[MiCode](https://github.com/MiCode/kernel_devicetree/blob/dff15a4471e66022a3a38b872ee6a9aa151324d1/qcom/kona-pinctrl.dtsi#L959-L984) / [LineageOS](https://github.com/LineageOS/android_kernel_xiaomi_sm8250/blob/6b34d24765327d746074c8e53b5ad0d24a51acc7/arch/arm64/boot/dts/vendor/qcom/kona-pinctrl.dtsi#L1123-L1148)），[主显示 `panel-te-source=0`](https://github.com/MiCode/kernel_devicetree/blob/dff15a4471e66022a3a38b872ee6a9aa151324d1/qcom/kona-sde-display.dtsi#L323-L338)。模拟 video 节点是回退，不能当实物面板。
- [原厂 major 6 catalog](https://github.com/MiCode/Xiaomi_Kernel_OpenSource/blob/b286e90108628643abec72c90deefbd1c17c4f94/techpack/display/msm/sde/sde_hw_catalog.c#L1966-L2008) 使用 INTF TE，[CMD encoder](https://github.com/LineageOS/android_kernel_xiaomi_sm8250/blob/6b34d24765327d746074c8e53b5ad0d24a51acc7/techpack/display/msm/sde/sde_encoder_phys_cmd.c#L1986-L2020) 的 RDPTR 在 [独立 INTF tear bank](https://github.com/LineageOS/android_kernel_xiaomi_sm8250/blob/6b34d24765327d746074c8e53b5ad0d24a51acc7/techpack/display/msm/sde/sde_hw_interrupts.c#L189-L196)，而 PP_DONE 不换。旧 idx12 静止不能证明真正的 INTF RDPTR 或 GPIO66 无边沿。A117 既没有消费 GPIO66 的 pinctrl，又走旧 PP TE。本轮补的是两处源码缺口，而不是已经证明了最终黑屏根因。

## 2. 实现边界

1. 从 A117 实际内嵌 DTB 派生三份 FDT：只给 J1S 增标准 `pinctrl-0` / `pinctrl-names = "default"`，在真实 TLMM 节点定义 GPIO66 `mdp_vsync`、2 mA 下拉（唯一 phandle `0x210`）。不申请 GPIO66 为普通 GPIO；原 `te-gpios` 不改名，保留 GPIO12。原厂两态内容相同，移植只用标准 default，不照搬厂商专有状态名。见 [DTB 证据](<D:/deepseek-harness/tmp/a118/dtb/README.md>)。
2. [八个 ACK DPU 文件差异](<D:/deepseek-harness/tmp/a118/kernel/a118-intf-te.patch>)：只在 `sm8250_cfg_init()` 且 `of_machine_is_compatible("xiaomi,cas")` 为真时给 DSI0 / INTF1 新 IRQ 和 TE ops。CMD enable/restore 配 INTF tearcheck 和源 0、post-kickoff 接通外部 TE、disable 关 TE、CMD 的 read-pointer linecount 取 INTF（runtime PM 非激活就不读）；登记了 `prepare_idle_pc` 但当前 encoder idle event 未调用它。只在外层 KMS runtime PM 引用下的 kickoff 检测到 autorefresh 已开才停用。TOP vsync mux 对此 CMD 路径不再写。参考 [Linux v6.18 INTF](https://raw.githubusercontent.com/torvalds/linux/v6.18/drivers/gpu/drm/msm/disp/dpu1/dpu_hw_intf.c) 和 [autorefresh PM 修正](https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/patch/?id=677b64577f818eb7edac82a61df5eacfd38c4179)。
3. ACK MDP 基址 `0xae01000`（[资源描述](<//wsl.localhost/Ubuntu-24.04/home/cas/anyhmos/ack515/arch/arm64/boot/dts/qcom/sm8250.dtsi#L2620-L2635>)）；INTF1 block `+0x6a800` → `0xae6b800`，block 内 VSYNC_SEL / TE_EN / VSYNC_CFG = `+0x280/+0x284/+0x288`。厂版以 `0xae00000` 为基址的 IRQ bank `+0x6e800/0x6e804/0x6e808` 换算成 ACK 相对 `+0x6d800/0x6d804/0x6d808`，对应 EN/STATUS/CLEAR。新 bank 追加（编号 14），bit2 → `DPU_IRQ_IDX(MDP_INTF1_TEAR_INTR, 2)` = `450`；旧 idx 8/12/43 编号不挪动，只把这条 CMD RDPTR 回调从 12 改到 450。以上是驱动地址换算，不用于用户态裸读。
4. **有意不动**：PP0_DONE(8)、CTL2_START(43)、现有 RDPTR refcount、CMD 模式和 tearcheck timing、DSI PHY/时钟/命令、DSC、现行供电、A98 ramdisk 和命令行。没有引入 watchdog 或假的 TE 事件。不把 56 条 host TX 返回非负当成面板收到 DCS `35 00`。如果 GPIO mux 已就绪而实际 INTF/帧仍无进展，再分开核对面板 DCS 的 LP/HS、VDDIO 和 DSC，不在本版叠加。

## 3. 产物与回读

| 产物 | 大小 | SHA-256 |
|---|---:|---|
| [A118 boot（候选，#46）](<E:/cas-linux/work/out/boot-A118-cas118.img>) | 134,217,728 B | `df39ea48b2ad113f45fa19603371846ca8a78a046840e4ab7eecb2fa419d893c` |
| [A118 ARM64 kernel blob](<E:/cas-linux/work/out/kernel-build/Image.boot.a118>) | 35,105,280 B | `6ec5c77ae1bb708036a5f49cbb17aa1a4cfe0b1da7fd74cd448ed184ca4ce54b` |
| [A118 DTB 段](<D:/deepseek-harness/tmp/a118/dtb/cas-pin-seg-a118.dtb>) | 425,405 B | `81e395ecee2fccf861a04f5f49915d86b502710964fb364da3c06c3e4a5a7948` |
| [A118 源码补丁](<D:/deepseek-harness/tmp/a118/kernel/a118-intf-te.patch>) | 17,173 B | `b9c4b5e78c4cd2028bba9b4d82f025b8f18aad9c8e8ef0292751d4885eaec462` |
| [A117 boot（回退，#45）](<E:/cas-linux/work/out/boot-A117-cas117.img>) | 134,217,728 B | `4689a70243f6d18cd6ccdf9af1d423a5fba40e21204bb4b19c1f71d3d075d092` |

- [构建日志](<D:/deepseek-harness/tmp/a118/kernel/build.log#L58-L61>)：clang/LLD 18.1.3，5.15.195 #46，`A118_BUILD_EXIT=0`。内核 `CAS118 te route:` 等标记已从链接后 Image 验证。
- [回读记录](<D:/deepseek-harness/tmp/a118/pack/verified.json.txt>)：boot v2 / 4096 页 / 项目 ID、内核 `text_offset=0x80000`、A98 ramdisk 54,924,971 B、cmdline 494 B；后二者与 A117 逐字节相同。DTB 仍始于 `0x55de000`、尾部仍始于 `0x5646000`，原厂尾部 43,753,472 B 逐字节相同。RTIC 173 B 内容不变、DTB 段内偏移 `0x67b54 → 0x67d10`，保留 RTIC/原厂尾部不是通过 AVB、启动加载器或内核完整性认证。
- [DTB 回读](<D:/deepseek-harness/tmp/a118/dtb/verification.json>)：3 个 FDT 每个仅 2 个预期的 dtc diff hunk，删差量能复原字节；[DTB 回归](<D:/deepseek-harness/tmp/a118/dtb/test_te_dtb.py>) 8 项 exit 0。Windows 对上表五个原件独立重算 SHA-256，全匹配。
- [源码回退试验](<D:/deepseek-harness/tmp/a118/pack/check-source-roundtrip.sh>)：`restore → check-base → A117 check → apply → check`，正反 `git apply --check`，退出 0；ACK 源树留在 A118，已有 A117 镜像未改。源码回退与设备 boot 回退是两种不同操作。

### 可重跑主机校验（PowerShell，均已执行）

```powershell
wsl.exe -d Ubuntu-24.04 --user root -e python3 -B /mnt/d/deepseek-harness/tmp/a118/pack/image.py verify
wsl.exe -d Ubuntu-24.04 --user root -e python3 -B /mnt/d/deepseek-harness/tmp/a118/dtb/te_dtb.py verify --dtc /home/cas/anyhmos/ack515/scripts/dtc/dtc
Get-FileHash -Algorithm SHA256 -LiteralPath "E:/cas-linux/work/out/boot-A118-cas118.img", "E:/cas-linux/work/out/boot-A117-cas117.img"
```

退出 0 的原文标记：`A118_VERIFY_OK: A117_ROLLBACK_OK`、`A118_DTB_VERIFY_OK: 3 board FDTs, GPIO66 pinctrl default only, RTIC bytes unchanged`、`A118_SOURCE_ROUNDTRIP_OK`。前两条只读离线文件。

## 4. A118 构建时定义的验收与停止条件（历史）

得到下一次明确上机指令后，先核对 CAS 身份、当前 #45 boot ID、boot 分区解析、容量、原件的 SHA-256 和物理 Fastboot 回退条件；只允许操作 boot，不动 DTBO、vbmeta、userdata 或原厂备份。写入后必须 `sync`、整分区 SHA-256 回读吻合再重启；若写入结果不明，停止且不自动重刷/重启。需要恢复时仅以已知运行过的 A117 boot 为设备回退，确认物理 Fastboot 识别目标后再做。

1. 重启后先确认电脑是否枚举 USB、是否有新 boot ID、`uname -v` 是否 `#46`，等 Android 两三分钟首次采样。若不枚举或无 shell，不做寄存器探测。
2. 用户看屏：记录 `正常显示 / 花屏闪烁 / 一直黑`，再短按一次电源，报告有无亮一下或出现锁屏，不连续强重启；反馈电脑是否仍能识别。每次刷后停在本步等确认，不能自动切下一版。
3. 只读取活动内核的 dmesg 和软件统计；先找 `CAS118 te route: intf=1 source=0 rdptr=450 pp_done=8 ctl_start=43`，可用时再读 TLMM `pinmux-pins` 验证软件 owner。不能读整个 GPIO debug 文件，不能用 gpiomon 申请 GPIO66，不能裸读 INTF 或任意 devmem。

```sh
uname -v; cat /proc/sys/kernel/random/boot_id; getprop sys.boot_completed
for p in /sys/kernel/debug/pinctrl/*/pinmux-pins; do
    [ -r "$p" ] || continue
    grep -E "^pin 66 " "$p"
done
grep -E "^idx:(8|43|450) " /sys/kernel/debug/dri/0/debug/core_irq
dmesg | grep -E "CAS118 te route:|CAS117 hw_irq: irq=(8|43|450) |failed wait_for_idle" | tail -30
```

同一 boot ID 至少两次采 `core_irq`，相隔约 10 s 并确保屏幕处于唤醒、有内容更新。`cb:1` 只代表回调在表，`irq` 增量才是硬件分发；软件 fallback 不计入。若 idx450 增而 idx8 不涨，RDPTR 路径已有活动但帧仍未完成；若两者都涨仍黑，查面板收包、供电和像素链。只有看见正常画面，并且灭亮/唤醒可复现，才算显示修复验收。单有 CTL_START、一次 PP_DONE 或 INTF RDPTR 均不足，RDPTR 也不等于独立测得 GPIO 边沿。

## 5. A118 实机结果（只读采样）

- [现场日志](<D:/deepseek-harness/tmp/a118/pack/field-a118-first.log>)：#46、`sys.boot_completed=1`、设备整 boot SHA 与候选一致。GPIO66 pinmux 为 `ae94000.dsi.0 … function mdp_vsync group gpio66`；两次 PP_DONE(8)=0、旧 RDPTR(12)=0（均 `cb:1`），CTL_START(43) 1496→1615，仍 `ret:-110`。
- [活动树](<D:/deepseek-harness/tmp/a119/of-baseline.log#L8-L19>) 根是 `qcom,kona-mtp/qcom,kona/qcom,mtp`。日志 `irq_rdptr=12` 与 idx450 无条目，判定 A118 守卫未命中；不是 INTF1 TE 启用后仍收不到中断。只修该条件的 A119 已离线校验，未上机。

用户态灯补丁、miui-services、sensors hals.conf、EGL 软渲染、adbd 自启仍待烘焙；A94 的 system_server 周期换 PID / services.jar 开机覆盖另追。
