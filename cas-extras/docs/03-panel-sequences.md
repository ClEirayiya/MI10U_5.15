# 03 · 面板 DSI 命令序列（cas / 小米10至尊版官方包）

来源：`dts/cas-merged.dts`（dtc 反编译，37807 行）。由 `tools/panel_cmds.py` 生成，字节与 dts 原文逐字节一致。

## vendor 私有命令数组格式

```
<dtype> <last> <vc> <ack> <wait> <len_hi> <len_lo> <payload[len]> ...
```

固定 7 字节头（Qualcomm `struct dsi_cmd_desc`），长度为 **16 位大端**：`len = (len_hi << 8) | len_lo`，其后紧跟 `len` 个 payload 字节。

| dtype | 含义 |
| --- | --- |
| 0x39 | DCS long write |
| 0x15 | DCS short write |
| 0x05 | DCS short read |
| 0x29 | generic long write |
| 0x03 | generic short write |
| 0x13 | generic short read |
| 0x23 | generic long read |

示例：`39 01 00 00 00 00 05 ff aa 55 a5 81` → DCS long write, last=1, len=5, payload=`ff aa 55 a5 81`。

## 每面板统计

| node | mi,panel-id | on 条数 | on 字节 | off 字节 | timing-switch 字节 | nolp 字节 |
| --- | --- | --- | --- | --- | --- | --- |
| dsi_j1s_42_02_0a_dsc_cmd | 0x4a3153 0x420201 | 2 | 1304 | 36 | 212 | 242 |
| dsi_j2_42_02_0b_dsc_cmd | 0x4a32 0x420201 | 2 | 936 | 36 | 36 | 116 |
| dsi_l10a_36_02_0a_dsc_cmd | 0x4c4401 0x420200 | 2 | 605 | 36 | 36 | 136 |
| dsi_l10a_42_02_0a_dsc_cmd | 0x4c4401 0x420200 | 2 | 576 | 36 | 98 | 136 |
| dsi_l3a_mp_42_02_0a_dsc_cmd | 0x4c3341 0x420200 | 3 | 2740 | 54 | 178 | 111 |
| dsi_j2s_mp_42_02_0a_dsc_cmd | 0x4a32 0x420201 | 2 | 1304 | 36 | 136 | 258 |
| dsi_k11a_38_08_0a_dsc_cmd |  | 3 | 2007 | 81 | 201 | 339 |

## on-command 前 16 字节分组（同族判定）

- `39 01 00 00 00 00 05 ff aa 55 a5 81 15 01 00 00` → dsi_j1s_42_02_0a_dsc_cmd
- `39 01 00 00 00 00 06 f0 55 aa 52 08 07 39 01 00` → dsi_j2_42_02_0b_dsc_cmd
- `39 01 00 00 00 00 06 f0 55 aa 52 08 00 39 01 00` → dsi_l10a_36_02_0a_dsc_cmd
- `39 01 00 00 00 00 06 f0 55 aa 52 08 00 15 01 00` → dsi_l10a_42_02_0a_dsc_cmd
- `39 00 00 00 00 00 06 f0 55 aa 52 08 00 15 00 00` → dsi_l3a_mp_42_02_0a_dsc_cmd
- `39 01 00 00 00 00 06 f0 55 aa 52 08 07 15 01 00` → dsi_j2s_mp_42_02_0a_dsc_cmd
- `05 01 00 00 0a 00 02 11 00 39 01 00 00 00 00 02` → dsi_k11a_38_08_0a_dsc_cmd

