# 09 — 触摸（ST 的 stmfts / FTS）移植进度

> **当前进度：W51 已实测，W52 补丁脚本已更新，尚未应用或构建。** 下方 §1–§8 是 W42 历史记录；其中「固件未运行」「probe 仍 -110」已被后续实测推翻。

## W52：下一次实机验证

- W51：FTI framebuffer 头为 `a5 01`，应用固件版本 `0025`，请求 SYS_INFO 后计数 `1 → 2`。`cxVer=ffff` 单独不足以判定 CX 损坏；`f3 74` / `f3 84` 尚无可信定义。W47 的 `43 01 a0 00 01` 证实固件回显了扫描命令，仍未验收到触点。
- W52：移除 FTI 路径上的旧式休眠/调谐命令、无条件面板初始化和扫后抢读。复位后等待 `03`，记录只读 CRC/FW 寄存器和 SYS_INFO，再发 `a0 00 01`。扫描后只由 IRQ 线程读取 FIFO：先读 8 字节，再按第 8 字节低 5 位读取剩余事件。设备树补充 `1080×2340`。不写触摸芯片 flash。
- 构建（PowerShell）：

```powershell
wsl -d Ubuntu-22.04 -u cas -- bash /mnt/e/cas-linux/tools/_w52_crc.sh --diff
if ($LASTEXITCODE -ne 0) { throw 'W52 diff failed' }
wsl -d Ubuntu-22.04 -u cas -- bash /mnt/e/cas-linux/tools/_w52_crc.sh
if ($LASTEXITCODE -ne 0) { throw 'W52 apply failed' }
wsl -d Ubuntu-22.04 -u cas -- bash /mnt/e/cas-linux/scripts/pack-w19.sh probe-W52-fti.img
if ($LASTEXITCODE -ne 0) { throw 'W52 build failed' }
Get-FileHash -Algorithm SHA256 'E:\cas-linux\work\out\probes\probe-W52-fti.img'
```

- 真机：仅在构建、哈希计算均成功且 `fastboot devices` 当前列出 `18ef1444` 时刷入 W52。按 §5 的既有顺序执行，每一步检查退出码；`flash boot` 使用 `probe-W52-fti.img`，不要照抄历史 W42 文件名。
- 通过 USB COM4 检查 `CASW52 power-on ret=0` 和 `/proc/bus/input/devices`。从 `Name="stmfts"` 对应的 `Handlers=` 读取实际 `eventN`。若有 `evtest`，运行 `evtest /dev/input/eventN`。仅有 BusyBox 时，分两次提交串口脚本：先启动 `timeout 25 dd if=/dev/input/eventN of=/tmp/w52-ev.bin bs=24 2>/tmp/w52-ev.err </dev/null >/dev/null &`，在这 25 秒内按下、拖动并抬起，然后另发 `hexdump -C /tmp/w52-ev.bin`。`bs=24` 对应本机 64 位 `struct input_event`。
- 收集 `dmesg | grep -a -e CASW52 -e CASW50 -e CASW44 -e stmfts` 和 `/proc/interrupts`。验收同一 slot 的 `ABS_MT_TRACKING_ID`、变化的 `ABS_MT_POSITION_X/Y`、抬起时 `TRACKING_ID=-1` 和 `SYN_REPORT`。若只有 echo 或 `f3`，记录原始字节和 IRQ 计数，仍判为未通过。
- 回滚源码：`wsl -d Ubuntu-22.04 -u cas -- bash /mnt/e/cas-linux/tools/_w52_crc.sh --revert`。真机回滚用现有 W51 镜像，不改动 F 盘原厂 ROM。


---

## 1. 当前状态速览

| 项 | 状态 | 证据 |
|---|---|---|
| 触摸两条供电轨 | ✅ 真 RPMH 稳压器（W31 起） | `regulator_summary`: `vreg_l13a_3p0 3008mV normal`、`vreg_l1c_1p8 1800mV normal` |
| I2C 控制器 `a94000.i2c` | ✅ 事务全部成功、零超时 | `/proc/interrupts` 的 `a94000.i2c` 计数递增；`dmesg | grep -c "timed out"` = **0** |
| 中断线 | ✅ `LEVEL_LOW`（W38），触发过 | `/proc/interrupts`: `166: msmgpio 39 Level` |
| 硬复位 | ✅ 已补（W40，gpio38 拉低 10ms 再拉高） | `CASW40 reset pulsed low 10ms then high` |
| 芯片是否在应答 | ✅ 是 | W41：目标缓冲区预填 `0xA5`，读回全被真实字节覆盖 |
| 芯片固件应用态 | ❌ **没有** | `READ_INFO(0x80)`/`READ_STATUS(0x84)`/`READ_ONE_EVENT(0x85)`/`LATEST_EVENT(0x87)` 全 0 |
| `stmfts` probe | ❌ `-110`（`-ETIMEDOUT`） | `SYSTEM_RESET(0xa0)` 等 1 秒拿不到 ready 事件 |

---

## 2. 两个根因（已各自定位并修复）

### 2.1 `I2C TXN timed out` — S5 的 FIFO 接口被固件禁用

`GENI_IF_DISABLE_RO(0x64)` 的 `FIFO_IF_DISABLE = BIT(0)`：

```
a94000 (QUPV3 wrap1 S5) : ifdis=0x1   ← FIFO 被禁用，写入被硬件丢弃（txstat 恒 0）
a8c000 (QUPV3 wrap1 S3) : ifdis=0x0   ← 对照，正常
```

驱动用 `i2c_get_dma_safe_msg_buf(msg, 32)`，小于 32 字节（stmfts 的 1 字节命令/8 字节寄存器）
全部退化成 FIFO 模式 → 数据被丢 → SE 停在 `M_GENI_CMD_ACTIVE`、SCL/SDA 一动不动 → 超时。

**修复**：`tools/_kpatch_geni_w37.py` 把两处阈值 `32` 改成 `1`，强制走 DMA。

### 2.2 中断永远不来 — 类型写成 EDGE_FALLING

INT 线被芯片持续拉低（`g39 io=0x0`），电平已经低了以后不可能再出现下降沿。
原厂 dtbo 写的是 `interrupts = <0x27 0x2008>`，`0x2008 & 0xf = 8 = IRQ_TYPE_LEVEL_LOW`。

**修复**：`dts/cas-5.15.dts` 的 `touchscreen@49` 改成 `interrupts = <39 IRQ_TYPE_LEVEL_LOW>`。

---

## 3. 现行补丁栈（都可通过 `--revert` 撤掉）

| 补丁 | 文件 | 作用 | 标记 |
|---|---|---|---|
| `tools/_kpatch_geni_w37.py` | `drivers/i2c/busses/i2c-qcom-geni.c` | DMA 阈值 32→1（**功能性，保留**） | `CASDBG_W37` |
| `tools/_kpatch_geni_w35.py` | 同上 | xfer 前重跑 `geni_se_init` + `config_packing` | `CASDBG_W35` |
| `tools/_kpatch_geni_w36.py` | 同上 | probe 期寄存器快照 + FIFO 写回测 | `CASDBG_W36` |
| `tools/_kpatch_stmfts_w39.py` | `drivers/input/touchscreen/stmfts.c` | REG_INFO / 事件缓冲区 / 命令结果埋点 | `CASDBG_W39` |
| `tools/_kpatch_stmfts_w40.py` | 同上 | 补 `reset-gpios` 硬复位 | `CASDBG_W40` |
| `tools/_kpatch_stmfts_w41.py` | 同上 | 预填 `0xA5` 的原始命令探测 | `CASDBG_W41` |
| `tools/_kpatch_stmfts_w42.py` | 同上 | **延时扫描 + ready 事件轮询**（待验证） | `CASDBG_W42` |

---

## 4. 待验证：W42（镜像已就绪，未刷入）

**镜像**：`E:\cas-linux\work\out\probes\probe-W42-pollsweep.img`（134,217,728 B，22:28）
`Image.boot` 30,679,048 B（22:28），`cas-pin-seg.dtb` 419,861 B。
字符串校验（`tools/_check_w42.sh`）：`CASW42=4 CASW41=1 CASW40=2 CASW39=5 CASW27=2 CASMODE=1 CASTXPG=1 CASRXPG=1 CASREINIT=1 CASPROBE=2`。

**它要回答的问题**：芯片是「还没准备好」（延时不够）还是「固件根本没起来」（需要下载固件）。

**它打印什么**（`dmesg | grep -a CASW42`）：

1. `CASW42 info t=<ms>ms ret=<n>: ..` —— 复位释放后，在 `0 / +20 / +50 / +100 / +200 / +400 / +800 / +1500 ms`
   各读一次 `READ_INFO(0x80)`。若某个延时之后开始出非零 → 就是**等得不够久**，改 `stmfts_power_on()` 的
   `msleep(20)` 即可收工。
2. `CASW42 ev <tag> n<i> ret=.. nz=..: ..` —— 读 `READ_ALL_EVENT(0x86)` 事件栈，看有没有
   `0x10`(CONTROLLER_READY) / `0x11`(SLEEP_OUT_CONTROLLER_READY) / `0x16`(STATUS)。
3. `CASW42 ... after-91 info/status` —— 写 `SLEEP_OUT(0x91)` 之后再读一次。
4. `CASW42 ... after-a0 info` —— 写 `SYSTEM_RESET(0xa0)` 之后再读一次。

全部恒为 `00` 或 `0xa5` 保持 → **固件没进应用态**，需要走固件下载路线（见 §6）。

---

## 5. 上机流程（照抄即可）

```powershell
$fb='C:\Users\User\AppData\Local\Android\Sdk\platform-tools\fastboot.exe'
& $fb devices                       # 期望 18ef1444  fastboot
& $fb erase misc
& $fb flash dtbo 'E:\cas-linux\work\stock\dtbo.img'
& $fb flash boot 'E:\cas-linux\work\out\probes\probe-W42-pollsweep.img'
& $fb reboot
Start-Sleep -Seconds 28
[System.IO.Ports.SerialPort]::GetPortNames()   # 期望 COM6,COM7,COM5,COM4
```

```powershell
# 复位串口 shell（首次常 RESET_UNKNOWN，再跑一次即 OK）
& 'C:\msys64\mingw64\bin\python.exe' 'E:\cas-linux\tools\cas_reset.py' -p COM4
# 抓日志
& 'C:\msys64\mingw64\bin\python.exe' 'E:\cas-linux\tools\cas_run.py' `
    -f 'E:\cas-linux\work\out\w42.sh' -p COM4 -b 115200 -s 16 -o 'E:\cas-linux\work\out\w42.log'
```

`E:\cas-linux\work\out\w42.sh` 内容：

```sh
dmesg | grep -a -e CASW42 -e CASW41 -e CASW40 -e CASW39 -e CASW27 -e stmfts
```

---

## 6. 若 W42 证明「固件没起来」——下一步路线

原厂 `boot.img` 里是完整 vendor FTS 驱动，`strings` 已取证到它需要的固件文件名：

```
st_fts.ftb   st_fts_j1.ftb   st_fts_j1s.ftb   st_fts_j2.ftb   st_fts_j2_1.ftb   st_fts_j2_2.ftb
```

以及关键日志模板：`Application firmware not running`、`Firmware mode: Application / Bootloader /
Host Download / TDDI Bootloader`、`fts_fwupdate_store`、`stm_fts_cmd`（sysfs）。

对应动作：

1. 从原厂 `super.img` / `vendor` 分区里抽出 `.ftb` 文件（原厂路径通常在 `/vendor/firmware/`），
   确认本机芯片型号（`st_fts_j2_1.ftb` / `st_fts_j2_2.ftb` 可能性最大）。
2. 把 `.ftb` 放进 initramfs `/lib/firmware/`，让内核 `CONFIG_FW_LOADER` 能取到。
3. 主线 `stmfts.c` **没有固件下载代码**（全文件只有 `READ_INFO` 那一次读取 + 命令序列）。
   要么把 vendor 的 FTS 库逻辑搬进来（`fts_fwupdate` 系列，工作量大），
   要么先验证「芯片是不是真的停在 bootloader」——W42 的 `after-a0` 读数能确认。

**这一步之前先别动**：W42 的扫描结果可能直接说明只需把 `msleep(20)` 改大，成本差两个数量级。

---

## 7. 踩过的坑（避免重走）

- **`devmem` 未映射地址会永久卡死串口 shell**（`0xa940040`、`0x33138`、`0x331138`），只能重启。
  凡 SE/GCC 寄存器一律走内核埋点，不走 `devmem`。
- **GCC 物理地址 = `0x100000 + halt_reg`**。`wrap1_core_clk` = `0x123138`，不是 `0x33138`。
- **`cas_serial.py -c` 不能传多行**（shell 会进 `>` 续行且 Ctrl-C 不一定救回）→ 多行一律
  `cas_run.py -f <脚本>`。
- **`pwsh` 会吃掉 `for s in ...; do printf "%s" "$s"` 里的 `$s`** → 循环校验写成 `.sh` 文件再 `bash`。
- **`i2c_get_dma_safe_msg_buf` 的阈值是硬编码常量**，别指望 DT 能调。
- **`GENI_FORCE_DEFAULT_REG(0x20)` 是自清零脉冲位**，写完立刻回读必为 0，不是配置丢失。
- `stmfts` 主线驱动**完全不碰** `reset-gpios`，DT 里写了也没用，必须自己 `gpiod_set_value`。
- 原厂 dtbo 的 `interrupts` 高位 `0x2000` 是 vendor 私有 flag，主线只认低 4 位。

---

## 8. 相关文件索引

| 路径 | 说明 |
|---|---|
| `dts/cas-5.15.dts` | 板级 DTS（touchscreen@49 在 §i2c13，`apps_rsc` 稳压器容器在 §供电） |
| `scripts/build-kernel.sh` | `PROJ=/mnt/e/cas-linux bash scripts/build-kernel.sh kernel` |
| `scripts/pack-w19.sh` | 打包启动镜像（输出名用 `sed` 改） |
| `tools/_kpatch_geni_w*.py` / `_kpatch_stmfts_w*.py` | 全部埋点补丁，支持 `--revert` |
| `tools/cas_reset.py` / `cas_run.py` / `cas_serial.py` | 串口三件套 |
| `work/out/w3[1-9]*.log`、`w4[0-1]*.log` | 各轮实测原始日志 |