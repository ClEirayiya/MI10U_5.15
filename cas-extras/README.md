# cas-extras — 配套模块 / 工具 / 脚本 / 文档

内核源码在仓库根目录。此处包含树外模块、工具、配置快照与历史记录；stock DTBO、原机 ramdisk、RTIC stub 和完整系统用户态不随仓库提供。

## modules/

| 模块 | 源码目录 | 用途 |
| --- | --- | --- |
| `cas-soc` | `modules/cassoc/` | 调试用 soc0 属性设备。 |
| `cas-te` | `modules/caste/` | 采样 TE / ESD / RST GPIO；历史设备曾用 GPIO base 298，不同环境需重新核对。 |
| `cas-pwr` | `modules/caspwr/` | SPMI PMIC 直读/直写探针，默认只读，参数可触发写入。 |
| `cas-pwr2` | `modules/caspwr2/` | 调试 PMIC IBB / AB(LAB) / OLEDB 寄存器。 |
| `cas-pwr3` | `modules/caspwr3/` | 采样 LAB 寄存器并尝试设备特定供电时序。 |
| `cas-gpio` | `modules/cas-gpio/` | 测试 GPIO 输出和回读。 |

`cas-pwr3` 特定实测中写 `0x46=0x80` 后 MODULE_EN 被清；原厂设备树注明 `qcom,swire-control`。这不能单独证明所有情况下 AP 都无法开启 AB，亦不单独证明黑屏原因。

### 编译方法

在仓库根目录先按根 [README](../README.md) 配置并完整编译与目标运行内核一致的源码、配置和工具链，再执行：

```bash
make -j"$(nproc)" O="$PWD/out" ARCH=arm64 LLVM=1 M="$PWD/cas-extras/modules/cassoc" modules
# 产物通常为 cas-extras/modules/cassoc/cas-soc.ko
```

核对匹配目标构建的 `Module.symvers`、导出符号，检查日志、`modinfo` 和实际设备加载结果。缺少 `Module.symvers`、未定义符号或 CRC 不一致不能因退出码为 0 而视为安全可用。启用 `CONFIG_MODVERSIONS` 时尤其需要匹配 CRC；仓库配置快照当前未启用该项。

## tools/

| 工具 | 用途与边界 |
| --- | --- |
| `mkbootimg.py` | `build` / `unpack` boot.img；须核对头字段与 AVB。 |
| `unpack_boot.py` | 拆解 boot.img。 |
| `patch_image_header.py` | 调整 arm64 Image 的 `text_offset`，不生成 Android boot 头。 |
| `mk_dtb_segment.py` | 拼接多份 FDT；`--append-stub` 的 RTIC stub 须自备。 |
| `patch_dtb_prop.py` | FDT 等长度属性修改，供分段工具导入。 |
| `fdt_add_symbols.py` | 将 overlay 标签映射至桩，已有同名标签也会覆盖；需核对合并结果。 |
| `fdt_inject.py` / `dtb_dump.py` | 注入 FDT 节点 / 打印 DTB。 |
| `cpio_repack.py` | 解包、重打 initramfs cpio。 |
| `panel_cmds.py` / `panel_extract.py` | 解析面板参数和命令。 |

## scripts/

- `build-dtb-sym.sh`：读取仓库内 DTS 并编译带符号 DTB；用法见根 [README](../README.md)。
- `build-kernel.sh`：旧 5.15.148 工程脚本，依赖外部 `/mnt/e/cas-linux`，可能复制 DTS、修改 Makefile 和写工程产物，**不是可移植一体化入口**。

## config/

- `cas-a131b.config`：开发树 `ack515/.config` 快照，不保证与 #57 实际构建配置逐字一致或复现哈希。
- `cas_defconfig.fragment`：历史片段，并非上述快照等价物；其中 EFI/MZ 必然拒启的注释不应视为定论。

## legacy-initramfs/

`legacy-initramfs/` 收录 A98 init、`casshd3.c`、`cassetx.c`、`casdm.c`、A73 Android 启动脚本及旧构建辅助资料，仅作研究参考，缺少素材，**不是完整可重现的 ramdisk**。历史代码含原始块设备写入及无认证 root shell 等高风险行为，可能丢失数据或暴露设备；原硬编码 SSH 公钥虽已移除，也不代表安全可部署，不要直接运行或刷入。

## docs/

建议从 [总索引](docs/00-INDEX.md)、[A124 传输模式](docs/53-a124-video-mode.md)、[A125 DSI](docs/54-a125-soft-reset-tpg.md) 和 [A126–A131 记录](docs/55-a126-a131-panel-init-dpu-probe.md) 开始。历史文件的本机绝对路径及旧相对链接不一定适用于公开仓库，须区分实测、假设与待上机项目。
