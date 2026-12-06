# cas 分区布局图（partition-map）

> **设备**：Xiaomi cas / Mi 10 Ultra（SM8250 kona），Android 13 / HyperOS `OS1.0.4.0.TJJCNXM`
> **源包**：`cas_images_OS1.0.4.0.TJJCNXM_13.0`（`F:\` 只读，本文件全部结论来自 `work\stock\` 副本）
> **生成**：`tools\parse_partitions.py` → 本文件；逻辑扇区 **4096 B**（不是 512 B），GPT 头位于 LBA1 = 文件偏移 0x1000
> **可信度**：所有表格由脚本从 XML/GPT 二进制直接解析，校验结果见文末「附录 B」

---

## 1. 一句话总览

整机共 **6 个物理 LUN / 116 个具名分区**（不含 `last_parti` 占位），XML 声明总量 **24.00 GiB**（25,170,080 KiB）；其中最高危的 `super` = **8.50 GiB**（占声明总量 35.4%），`userdata` 声明 12 GiB（50.0%）且受 `GROW_LAST_PARTITION_TO_FILL_DISK=true` 影响，**实际大小 = 整盘剩余空间**，远比声明值大。设备为 **A-only 单槽**（无任何 `_a`/`_b` 后缀，详见 §3.4）。

| 物理 LUN | 角色 | 分区数 | 声明容量 | 说明 |
|---|---|---|---|---|
| 0 | HLOS 主 LUN（boot/system/data 全在这） | 34 | 23.00 GiB | 含 GPT 保留区 24 KiB |
| 1 | UFS Boot LUN #1（xbl_4/xbl_5 冗余引导副本） | 4 | 15 MiB |  |
| 2 | UFS Boot LUN #2（xbl_4bak/xbl_5bak 备份引导副本） | 4 | 15 MiB |  |
| 3 | OTP / DDR 训练参数 LUN | 6 | 6.2 MiB |  |
| 4 | 受保护只读 LUN（boot/dtbo/vbmeta/modem 都在这） | 58 | 960 MiB |  |
| 5 | 受保护读写 LUN（modemst/fsg/fsc 等射频校准） | 10 | 32 MiB |  |
| **合计** | | **116** | **24.00 GiB** | |

> 注意：LUN 0 的 `userdata` 在 XML 里写 12 GiB，但 rawprogram0 的 `num_partition_sectors=0`，由刷机工具按磁盘实际容量扩展 —— 也就是说 **`super` 8.5 GiB 是固定的，`userdata` 是弹性的**。本文所有百分比按「声明值」计算。

> 另：包内 `gpt_main0.bin` 只描述 **前 11 GiB**（`AlternateLBA` = 2883588），`userdata` 在其表项里长度为 0 —— 它是固定区模板，真机 GPT 在首次启动/产线按整盘重建。所以「分区总数 116」是**布局**的数量，不含 userdata 撑满后的动态变化。

---

## 2. 主表（按物理顺序：LUN → start_sector）

`start_sector` 单位是 **4096 B 逻辑扇区**；「LUN 内偏移」= `start_sector × 4096`，LUN 之间是独立的物理分区（UFS LUN），偏移不叠加。
「稀疏」优先取 XML 的 `sparse` 属性，镜像在本地时用 `0xED26FF3D` magic 复核。

### 2.1 LUN 0 — HLOS 主 LUN（boot/system/data 全在这）

| # | start_sector | LUN 内偏移 | 大小 | label | type (GUID) | 镜像文件 | 稀疏 | RO | 备注 |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 0 | 0 | 24 KiB | `PrimaryGPT` | — | `gpt_main0.bin` | 否 | RO | GPT 主头(LBA1)+128 项分区表(LBA2-5)，扇区数 6 |
| 2 | 6 | 24 KiB | 8 KiB | `switch` | `6A4AFEF7-0D3F-453A-8A48-6373F67FFFF0` | `dummy.img` | 否 |  |  |
| 3 | 8 | 32 KiB | 32 KiB | `ssd` | `2C86E742-745E-4FDD-BFD8-B6A7AC638772` | — | 否 |  |  |
| 4 | 16 | 64 KiB | 32 KiB | `dbg` | `7B00B63B-DB10-4A44-B544-14D344F55DAC` | — | 否 |  |  |
| 5 | 24 | 96 KiB | 32 KiB | `bk01` | `60CC1090-1FF1-4329-9FBA-7AA104F27F2B` | — | 否 |  |  |
| 6 | 32 | 128 KiB | 128 KiB | `bk02` | `A2C69630-8BB1-4A8C-9D9F-38AB1D15C06C` | — | 否 |  |  |
| 7 | 64 | 256 KiB | 256 KiB | `bk03` | `53E5B8DE-C6A6-4767-875F-6B72ECBED0B0` | — | 否 |  |  |
| 8 | 128 | 512 KiB | 512 KiB | `bk04` | `30AEBF41-C0DB-4F61-B467-C454EFBE20C4` | — | 否 |  |  |
| 9 | 256 | 1.00 MiB | 512 KiB | `keystore` | `DE7D4029-0F5B-41C8-AE7E-F6C023A02B33` | — | 否 |  |  |
| 10 | 384 | 1.50 MiB | 512 KiB | `frp` | `91B72D4D-71E0-4CBF-9B8E-236381CFF17A` | — | 否 |  |  |
| 11 | 512 | 2.00 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `bk05` | `3FB510F6-4E73-49E7-9BDB-F6FEABA6086A` | — | 否 |  |  |
| 12 | 1024 | 4.00 MiB | 4 MiB<br><sub>4,096 KiB</sub> | `misc` | `82ACC91F-357C-4A68-9C8F-689E1B1A23A1` | `misc.img` | 否 |  |  |
| 13 | 2048 | 8.00 MiB | 8 MiB<br><sub>8,192 KiB</sub> | `bk06` | `148a567d-d92f-4e05-b2d0-d425171c07db` | — | 否 |  |  |
| 14 | 4096 | 16.00 MiB | 8 MiB<br><sub>8,192 KiB</sub> | `logfs` | `BC0330EB-3410-4951-A617-03898DBE3372` | `logfs_ufs_8mb.bin` | 否 |  |  |
| 15 | 6144 | 24.00 MiB | 8 MiB<br><sub>8,192 KiB</sub> | `bk07` | `f1121d8a-63cc-4d32-9a09-c877ae3f1edf` | — | 否 |  |  |
| 16 | 8192 | 32.00 MiB | 16 MiB<br><sub>16,384 KiB</sub> | `oops` | `C549751F-0A51-4334-A85E-7D3F4FDB3127` | — | 否 |  |  |
| 17 | 12288 | 48.00 MiB | 16 MiB<br><sub>16,384 KiB</sub> | `devinfo` | `65ADDCF4-0C5C-4D9A-AC2D-D90B5CBFCD03` | — | 否 |  |  |
| 18 | 16384 | 64.00 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `oem_misc1` | `4EF51EBC-5BF2-410B-8970-C2CE87227DF6` | — | 否 |  |  |
| 19 | 16640 | 65.00 MiB | 16 MiB<br><sub>16,384 KiB</sub> | `metadata` | `988A98C9-2910-4123-AAEC-1CF6B1BC28F9` | `metadata.img` | 是 |  |  |
| 20 | 20736 | 81.00 MiB | 15 MiB<br><sub>15,360 KiB</sub> | `bk08` | `412caad0-e24e-4f21-84f0-e3a21693b0c9` | — | 否 |  |  |
| 21 | 24576 | 96.00 MiB | 32 MiB<br><sub>32,768 KiB</sub> | `splash` | `AD99F201-DC71-4E30-9630-E19EEF553D1B` | — | 否 |  |  |
| 22 | 32768 | 128.00 MiB | 32 MiB<br><sub>32,768 KiB</sub> | `bk09` | `841993b6-dfc6-4b9f-8658-d75bca388e64` | — | 否 |  |  |
| 23 | 40960 | 160.00 MiB | 64 MiB<br><sub>65,536 KiB</sub> | `persist` | `6C95E238-E343-4BA8-B489-8681ED22AD0B` | — | 否 |  |  |
| 24 | 57344 | 224.00 MiB | 64 MiB<br><sub>65,536 KiB</sub> | `persistbak` | `6C95E238-E343-4BA8-B489-8681ED22AD0B` | — | 否 |  |  |
| 25 | 73728 | 288.00 MiB | 64 MiB<br><sub>65,536 KiB</sub> | `logdump` | `5AF80809-AABB-4943-9168-CDFC38742598` | — | 否 |  |  |
| 26 | 90112 | 352.00 MiB | 128 MiB<br><sub>131,072 KiB</sub> | `rawdump` | `66C9B323-F7FC-48B6-BF96-6F32E335A428` | — | 否 |  |  |
| 27 | 122880 | 480.00 MiB | 96 MiB<br><sub>98,304 KiB</sub> | `minidump` | `71D24153-E4E2-4275-815C-08E10959803B` | — | 否 |  |  |
| 28 | 147456 | 576.00 MiB | 32 MiB<br><sub>32,768 KiB</sub> | `mtdblk` | `765d015e-f055-4f21-a741-74914a7a924d` | — | 否 |  |  |
| 29 | 155648 | 608.00 MiB | 128 MiB<br><sub>131,072 KiB</sub> | `recovery` | `9D72D4E4-9958-42DA-AC26-BEA7A90B0434` | `recovery.img` | 否 |  |  |
| 30 | 188416 | 736.00 MiB | 384 MiB<br><sub>393,216 KiB</sub> | `cache` | `5594C694-C871-4B5F-90B1-690A6F68E0F7` | `cache.img` | 是 |  |  |
| 31 | 286720 | 1.094 GiB | 384 MiB<br><sub>393,216 KiB</sub> | `exaid` | `642765ba-8b75-488b-93ce-b9816edf5d9a` | `exaid.img` | 否 |  |  |
| 32 | 385024 | 1.469 GiB | 1 GiB<br><sub>1,048,576 KiB</sub> | `cust` | `C3008246-512A-4FEB-8A51-068FA4AD5F6D` | `cust.img` | 是 |  |  |
| 33 | 647168 | 2.469 GiB | 8.50 GiB<br><sub>8,912,896 KiB</sub> | `super` | `97D7B011-54DA-4835-B3C4-917AD6E73D74` | `super.img` | 是 | 是 |  |
| 34 | 2875392 | 10.969 GiB | 32 MiB<br><sub>32,768 KiB</sub> | `bk010` | `18e5ca2f-a642-488b-82d3-96e444258252` | — | 是 | 是 |  |
| 35 | 2883584 | 11.000 GiB | 12 GiB<br><sub>12,582,912 KiB</sub> | `userdata` | `1B81E7E6-F50D-419B-A739-2AEEF8DA3335` | `userdata.img` | 是 |  | **扇区数 0 = 由工具扩展填满整盘**（GROW_LAST）；实际远超声明 12 GiB |

### 2.2 LUN 1 — UFS Boot LUN #1（xbl_4/xbl_5 冗余引导副本）

| # | start_sector | LUN 内偏移 | 大小 | label | type (GUID) | 镜像文件 | 稀疏 | RO | 备注 |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 0 | 0 | 24 KiB | `PrimaryGPT` | — | `gpt_main1.bin` | 否 | RO | GPT 主头(LBA1)+128 项分区表(LBA2-5)，扇区数 6 |
| 2 | 6 | 24 KiB | 7 MiB<br><sub>7,168 KiB</sub> | `xbl_4` | `AEA0BA2C-CBDD-4805-B4F9-F428251C3E98` | `xbl_4.elf` | 否 | 是 |  |
| 3 | 1798 | 7.02 MiB | 7 MiB<br><sub>7,168 KiB</sub> | `xbl_5` | `DEA0BA2C-CBDD-4805-B4F9-F428251C3E98` | `xbl_5.elf` | 否 | 是 |  |
| 4 | 3590 | 14.02 MiB | 512 KiB | `xbl_config_4` | `AA325AE4-4276-B66D-0ADD-3494DF27706A` | `xbl_config_4.elf` | 否 |  |  |
| 5 | 3718 | 14.52 MiB | 512 KiB | `xbl_config_5` | `5A325AE4-4276-B66D-0ADD-3494DF27706A` | `xbl_config_5.elf` | 否 |  |  |
| 6 | 3846 | 15.02 MiB | 0<br><sub>0 KiB</sub> | `last_parti` | `00000000-0000-0000-0000-000000000000` | — | 否 | 是 | 扇区数 0 |

### 2.3 LUN 2 — UFS Boot LUN #2（xbl_4bak/xbl_5bak 备份引导副本）

| # | start_sector | LUN 内偏移 | 大小 | label | type (GUID) | 镜像文件 | 稀疏 | RO | 备注 |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 0 | 0 | 24 KiB | `PrimaryGPT` | — | `gpt_main2.bin` | 否 | RO | GPT 主头(LBA1)+128 项分区表(LBA2-5)，扇区数 6 |
| 2 | 6 | 24 KiB | 7 MiB<br><sub>7,168 KiB</sub> | `xbl_4bak` | `AEA0BA2C-CBDD-4805-B4F9-F428251C3E98` | `xbl_4.elf` | 否 | 是 |  |
| 3 | 1798 | 7.02 MiB | 7 MiB<br><sub>7,168 KiB</sub> | `xbl_5bak` | `DEA0BA2C-CBDD-4805-B4F9-F428251C3E98` | `xbl_5.elf` | 否 | 是 |  |
| 4 | 3590 | 14.02 MiB | 512 KiB | `xbl_config_4bak` | `AA325AE4-4276-B66D-0ADD-3494DF27706A` | `xbl_config_4.elf` | 否 |  |  |
| 5 | 3718 | 14.52 MiB | 512 KiB | `xbl_config_5bak` | `5A325AE4-4276-B66D-0ADD-3494DF27706A` | `xbl_config_5.elf` | 否 |  |  |
| 6 | 3846 | 15.02 MiB | 0<br><sub>0 KiB</sub> | `last_parti` | `00000000-0000-0000-0000-000000000000` | — | 否 | 是 | 扇区数 0 |

### 2.4 LUN 3 — OTP / DDR 训练参数 LUN

| # | start_sector | LUN 内偏移 | 大小 | label | type (GUID) | 镜像文件 | 稀疏 | RO | 备注 |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 0 | 0 | 24 KiB | `PrimaryGPT` | — | `gpt_main3.bin` | 否 | RO | GPT 主头(LBA1)+128 项分区表(LBA2-5)，扇区数 6 |
| 2 | 6 | 24 KiB | 104 KiB | `ALIGN_TO_128K_1` | `FDE1604B-D68B-4BD4-973D-962AE7A1ED88` | — | 否 | 是 |  |
| 3 | 32 | 128 KiB | 128 KiB | `cdt` | `A19F205F-CCD8-4B6D-8F1E-2D9BC24CFFB1` | — | 否 | 是 |  |
| 4 | 64 | 256 KiB | 1 MiB<br><sub>1,024 KiB</sub> | `bk31` | `D37A3651-9C07-467D-9898-E83881B4B1EC` | — | 否 | 是 |  |
| 5 | 320 | 1.25 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `ddr` | `20A0C19C-286A-42FA-9CE7-F64C3226A794` | `zeros_5sectors.bin` | 否 | 是 |  |
| 6 | 832 | 3.25 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `bk32` | `6CE93C62-BC7F-4D47-97CD-0095F8EED0FC` | — | 否 | 是 |  |
| 7 | 1344 | 5.25 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `mdmddr` | `433EE193-1A8E-4D35-860F-FF66676AF52B` | — | 否 |  |  |
| 8 | 1600 | 6.25 MiB | 0<br><sub>0 KiB</sub> | `last_parti` | `00000000-0000-0000-0000-000000000000` | — | 否 | 是 | 扇区数 0 |

### 2.5 LUN 4 — 受保护只读 LUN（boot/dtbo/vbmeta/modem 都在这）

| # | start_sector | LUN 内偏移 | 大小 | label | type (GUID) | 镜像文件 | 稀疏 | RO | 备注 |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 0 | 0 | 24 KiB | `PrimaryGPT` | — | `gpt_main4.bin` | 否 | RO | GPT 主头(LBA1)+128 项分区表(LBA2-5)，扇区数 6 |
| 2 | 6 | 24 KiB | 104 KiB | `bk41` | `2191E897-1B50-410A-9190-1ADD6203484B` | — | 否 | 是 |  |
| 3 | 32 | 128 KiB | 32 KiB | `multiimgoem` | `E126A436-757E-42D0-8D19-0F362F7A62B8` | `multi_image.mbn` | 否 | 是 |  |
| 4 | 40 | 160 KiB | 32 KiB | `multiimgoembak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 | 是 |  |
| 5 | 48 | 192 KiB | 32 KiB | `multiimgqti` | `846C6F05-EB46-4C0A-A1A3-3648EF3F9D0E` | — | 否 | 是 |  |
| 6 | 56 | 224 KiB | 32 KiB | `multiimgqtibak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 | 是 |  |
| 7 | 64 | 256 KiB | 128 KiB | `qupfw` | `21d1219f-2ed1-4ab4-930a-41a16ae75f7f` | `qupv3fw.elf` | 否 |  |  |
| 8 | 96 | 384 KiB | 128 KiB | `qupfwbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 |  |  |
| 9 | 128 | 512 KiB | 256 KiB | `apdp` | `E6E98DA2-E22A-4D12-AB33-169E7DEAA507` | `apdp.mbn` | 否 |  |  |
| 10 | 192 | 768 KiB | 256 KiB | `msadp` | `ED9E8101-05FA-46B7-82AA-8D58770D200B` | — | 否 |  |  |
| 11 | 256 | 1.00 MiB | 32 KiB | `sec` | `303E6AC3-AF15-4C54-9E9B-D9A8FBECF401` | — | 否 | 是 |  |
| 12 | 264 | 1.03 MiB | 32 KiB | `secdata` | `76cfc7ef-039d-4e2c-b81e-4dd8c2cb2a93` | — | 否 | 是 |  |
| 13 | 272 | 1.06 MiB | 32 KiB | `limits` | `10A0C19C-516A-5444-5CE3-664C3226A794` | — | 否 | 是 |  |
| 14 | 280 | 1.09 MiB | 32 KiB | `limits-cdsp` | `545d3707-8329-40e8-8b5e-3e554cbdc786` | — | 否 | 是 |  |
| 15 | 288 | 1.12 MiB | 128 KiB | `featenabler` | `741813D2-8C87-4465-8C69-032C771CCCE7` | `featenabler.mbn` | 否 |  |  |
| 16 | 320 | 1.25 MiB | 128 KiB | `featenablerbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 |  |  |
| 17 | 352 | 1.38 MiB | 128 KiB | `vbmeta` | `4b7a15d6-322c-42ac-8110-88b7da0c5d77` | `vbmeta.img` | 否 | 是 |  |
| 18 | 384 | 1.50 MiB | 128 KiB | `vbmeta_system` | `9D30B727-48F6-4BF2-A513-11C4D4850950` | `vbmeta_system.img` | 否 | 是 |  |
| 19 | 416 | 1.62 MiB | 128 KiB | `storsec` | `02DB45FE-AD1B-4CB6-AECC-0042C637DEFA` | — | 否 | 是 |  |
| 20 | 448 | 1.75 MiB | 256 KiB | `bk42` | `9D30B727-48F6-4BF2-A513-11C4D4850950` | — | 否 | 是 |  |
| 21 | 512 | 2.00 MiB | 256 KiB | `devcfg` | `F65D4B16-343D-4E25-AAFC-BE99B6556A6D` | `devcfg.mbn` | 否 |  |  |
| 22 | 576 | 2.25 MiB | 256 KiB | `devcfgbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 |  |  |
| 23 | 640 | 2.50 MiB | 512 KiB | `aop` | `D69E90A5-4CAB-0071-F6DF-AB977F141A7F` | `aop.mbn` | 否 | 是 |  |
| 24 | 768 | 3.00 MiB | 512 KiB | `aopbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | `aop.mbn` | 否 |  |  |
| 25 | 896 | 3.50 MiB | 512 KiB | `uefivarstore` | `165BD6BC-9250-4AC8-95A7-A93F4A440066` | — | 否 | 是 |  |
| 26 | 1024 | 4.00 MiB | 128 KiB | `vbmeta_vendor` | `e467bbe0-8310-41c9-88ae-6c56cbfecea6` | — | 否 | 是 |  |
| 27 | 1056 | 4.12 MiB | 128 KiB | `vbmeta_product` | `5ecf9dbc-35f1-4a33-8cb3-2402d15e0012` | — | 否 | 是 |  |
| 28 | 1088 | 4.25 MiB | 128 KiB | `vbmeta_odm` | `765e3045-ff02-48f7-aa7c-20e6f6bfe883` | — | 否 | 是 |  |
| 29 | 1120 | 4.38 MiB | 3.6 MiB<br><sub>3,712 KiB</sub> | `bk43` | `97649082-4dd7-4dee-a54e-b1c3398dd64b` | — | 否 | 是 |  |
| 30 | 2048 | 8.00 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `cmnlib` | `73471795-AB54-43F9-A847-4F72EA5CBEF5` | `cmnlib.mbn` | 否 | 是 |  |
| 31 | 2304 | 9.00 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `cmnlibbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 | 是 |  |
| 32 | 2560 | 10.00 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `cmnlib64` | `8EA64893-1267-4A1B-947C-7C362ACAAD2C` | `cmnlib64.mbn` | 否 | 是 |  |
| 33 | 2816 | 11.00 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `cmnlib64bak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 | 是 |  |
| 34 | 3072 | 12.00 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `keymaster` | `A11D2A7C-D82A-4C2F-8A01-1805240E6626` | `km4.mbn` | 否 | 是 |  |
| 35 | 3328 | 13.00 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `keymasterbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 | 是 |  |
| 36 | 3584 | 14.00 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `bluetooth` | `6cb747f1-c2ef-4092-add0-ca39f79c7af4` | `BTFM.bin` | 否 | 是 |  |
| 37 | 3840 | 15.00 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `dip` | `4114B077-005D-4E12-AC8C-B493BDA684FB` | — | 否 | 是 |  |
| 38 | 4096 | 16.00 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `uefisecapp` | `BE8A7E08-1B7A-4CAE-993A-D5B7FB55B3C2` | `uefi_sec.mbn` | 否 |  |  |
| 39 | 4608 | 18.00 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `uefisecappbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | `uefi_sec.mbn` | 否 |  |  |
| 40 | 5120 | 20.00 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `abl` | `BD6928A1-4CE0-A038-4F3A-1495E3EDDFFB` | `abl.elf` | 否 | 是 |  |
| 41 | 5632 | 22.00 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `ablbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | `abl.elf` | 否 | 是 |  |
| 42 | 6144 | 24.00 MiB | 4 MiB<br><sub>4,096 KiB</sub> | `tz` | `A053AA7F-40B8-4B1C-BA08-2F68AC71A4F4` | `tz.mbn` | 否 | 是 |  |
| 43 | 7168 | 28.00 MiB | 4 MiB<br><sub>4,096 KiB</sub> | `tzbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 |  |  |
| 44 | 8192 | 32.00 MiB | 32 MiB<br><sub>32,768 KiB</sub> | `spunvm` | `e42e2b4c-33b0-429b-b1ef-d341c547022c` | `spunvm.bin` | 否 |  |  |
| 45 | 16384 | 64.00 MiB | 8 MiB<br><sub>8,192 KiB</sub> | `hyp` | `E1A6A689-0C8D-4CC6-B4E8-55A4320FBD8A` | `hyp.mbn` | 否 |  |  |
| 46 | 18432 | 72.00 MiB | 8 MiB<br><sub>8,192 KiB</sub> | `hypbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 |  |  |
| 47 | 20480 | 80.00 MiB | 16 MiB<br><sub>16,384 KiB</sub> | `gsort` | `7C7E2B25-D52C-4829-BA6E-76408DF1B3CE` | — | 否 | 是 |  |
| 48 | 24576 | 96.00 MiB | 32 MiB<br><sub>32,768 KiB</sub> | `dtbo` | `24d0d418-d31d-4d8d-ac2c-4d4305188450` | `dtbo.img` | 否 |  |  |
| 49 | 32768 | 128.00 MiB | 64 MiB<br><sub>65,536 KiB</sub> | `logo` | `E5947DDB-0FDF-4FF0-A1E2-E408BC3DA4A7` | `logo.img` | 否 | 是 |  |
| 50 | 49152 | 192.00 MiB | 64 MiB<br><sub>65,536 KiB</sub> | `dsp` | `7EFE5010-2A1A-4A1A-B8BC-990257813512` | `dspso.bin` | 否 | 是 |  |
| 51 | 65536 | 256.00 MiB | 128 MiB<br><sub>131,072 KiB</sub> | `boot` | `20117F86-E985-4357-B9EE-374BC1D8487D` | `boot.img` | 否 |  |  |
| 52 | 98304 | 384.00 MiB | 448 MiB<br><sub>458,752 KiB</sub> | `modem` | `EBD0A0A2-B9E5-4433-87C0-68B6B72699C7` | `NON-HLOS.bin` | 否 | 是 |  |
| 53 | 212992 | 832.00 MiB | 32 MiB<br><sub>32,768 KiB</sub> | `mdtp` | `3878408A-E263-4B67-B878-6340B35B11E3` | — | 否 | 是 |  |
| 54 | 221184 | 864.00 MiB | 32 MiB<br><sub>32,768 KiB</sub> | `mdtpbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 | 是 |  |
| 55 | 229376 | 896.00 MiB | 52 MiB<br><sub>53,248 KiB</sub> | `bk45` | `d500442e-0dbb-4a38-9b1d-1b5d642e59f8` | — | 否 | 是 |  |
| 56 | 242688 | 948.00 MiB | 4 MiB<br><sub>4,096 KiB</sub> | `mdtpsecapp` | `EA02D680-8712-4552-A3BE-E6087829C1E6` | — | 否 | 是 |  |
| 57 | 243712 | 952.00 MiB | 4 MiB<br><sub>4,096 KiB</sub> | `mdtpsecappbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | — | 否 | 是 |  |
| 58 | 244736 | 956.00 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `imagefv` | `17911177-C9E6-4372-933C-804B678E666F` | `imagefv.elf` | 否 |  |  |
| 59 | 245248 | 958.00 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `imagefvbak` | `77036CD4-03D5-42BB-8ED1-37E5A88BAA34` | `imagefv.elf` | 否 |  |  |
| 60 | 245760 | 960.00 MiB | 0<br><sub>0 KiB</sub> | `last_parti` | `00000000-0000-0000-0000-000000000000` | — | 否 | 是 | 扇区数 0 |

### 2.6 LUN 5 — 受保护读写 LUN（modemst/fsg/fsc 等射频校准）

| # | start_sector | LUN 内偏移 | 大小 | label | type (GUID) | 镜像文件 | 稀疏 | RO | 备注 |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 0 | 0 | 24 KiB | `PrimaryGPT` | — | `gpt_main5.bin` | 否 | RO | GPT 主头(LBA1)+128 项分区表(LBA2-5)，扇区数 6 |
| 2 | 6 | 24 KiB | 104 KiB | `ALIGN_TO_128K_2` | `6891a3b7-0ccc-4705-bb53-2673cac193bd` | — | 否 | 是 |  |
| 3 | 32 | 128 KiB | 2 MiB<br><sub>2,048 KiB</sub> | `modemst1` | `EBBEADAF-22C9-E33B-8F5D-0E81686A68CB` | — | 否 |  |  |
| 4 | 544 | 2.12 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `modemst2` | `0A288B1F-22C9-E33B-8F5D-0E81686A68CB` | — | 否 |  |  |
| 5 | 1056 | 4.12 MiB | 2 MiB<br><sub>2,048 KiB</sub> | `fsg` | `638FF8E2-22C9-E33B-8F5D-0E81686A68CB` | — | 否 | 是 |  |
| 6 | 1568 | 6.12 MiB | 128 KiB | `fsc` | `57B90A16-22C9-E33B-8F5D-0E81686A68CB` | — | 否 |  |  |
| 7 | 1600 | 6.25 MiB | 768 KiB | `bk51` | `694BE4BC-8A47-4D18-870A-EB07C9D07CB2` | — | 否 |  |  |
| 8 | 1792 | 7.00 MiB | 8 MiB<br><sub>8,192 KiB</sub> | `mdm1m9kefs3` | `BF64FB9C-22C9-E33B-8F5D-0E81686A68CB` | — | 否 | 是 |  |
| 9 | 3840 | 15.00 MiB | 8 MiB<br><sub>8,192 KiB</sub> | `mdm1m9kefs1` | `2290BE64-22C9-E33B-8F5D-0E81686A68CB` | — | 否 |  |  |
| 10 | 5888 | 23.00 MiB | 8 MiB<br><sub>8,192 KiB</sub> | `mdm1m9kefs2` | `346C26D1-22C9-E33B-8F5D-0E81686A68CB` | — | 否 |  |  |
| 11 | 7936 | 31.00 MiB | 1 MiB<br><sub>1,024 KiB</sub> | `mdm1m9kefsc` | `5CB43A64-22C9-E33B-8F5D-0E81686A68CB` | — | 否 |  |  |
| 12 | 8192 | 32.00 MiB | 0<br><sub>0 KiB</sub> | `last_parti` | `00000000-0000-0000-0000-000000000000` | — | 否 | 是 | 扇区数 0 |

---

## 3. 刷机风险分级

四级：① 绝对禁区（碰了就丢校准/掉基带/变砖，且不可靠刷机恢复）；② 可刷但破坏回滚与校验链；③ 数据区（刷 = 清数据）；④ A/B 判定。

### 3.1 ① 绝对不能覆盖

这些分区承载 **每台机器唯一的校准数据 / 熔丝状态 / 签名链**，官方包里的镜像要么是空（`filename=""`），要么是通用占位；一旦被通用空镜像覆盖，**无法通过任何刷机包恢复**（只能返厂或换主板）。

| LUN | 分区 | 内容 | 覆盖后果 |
|---|---|---|---|
| 0 | `persist` | 传感器/触摸/指纹校准 + 部分 DRM key | 指纹失效、触摸漂移、传感器全挂；无备份不可逆 |
| 0 | `persistbak` | 上者的备份 | 同上，且把最后一份救命数据一起毁掉 |
| 0 | `devinfo` | 设备信息 / 解锁状态 / rollback index | 可能触发 BL 重新上锁或拒绝启动 |
| 0 | `keystore` | TEE keybox | Widevine L1 / 支付级密钥丢失 |
| 3 | `cdt` | 平台配置（DDR/时钟表） | **直接砖**，平台起不来 |
| 3 | `ddr` | DDR 训练参数 | **直接砖** |
| 3 | `mdmddr` | modem DDR 参数 | 基带起不来 |
| 4 | `devcfg / devcfgbak` | 签名过的 QUP/USB 配置 | USB 下载模式与快充异常，可能救不回来 |
| 1 | `xbl_4 / xbl_5` | UEFI 引导第一阶段 | **直接砖**（LUN1 是 boot LUN，写坏等于没引导） |
| 2 | `xbl_4bak / xbl_5bak` | 上者的备份链 | 同上，且失去最后一条引导路径 |
| 1 | `xbl_config_4 / xbl_config_5 (+bak)` | xbl 的配置数据 | 与 xbl 版本不匹配时不启动 |
| 4 | `abl / ablbak` | Android bootloader（fastboot 本体） | **直接砖**，fastboot 都进不去 |
| 4 | `tz / tzbak` | TrustZone | **直接砖** |
| 4 | `hyp / hypbak` | Hypervisor | **直接砖** |
| 4 | `aop / aopbak` | Always-On 子系统 | **直接砖** |
| 4 | `cmnlib / cmnlib64 / keymaster (+bak)` | TEE 关键库 | **直接砖** 或永久丢密钥 |
| 4 | `uefisecapp (+bak)` | UEFI secure app | 引导校验失败 |
| 4 | `qupfw (+bak)` | QUP 固件 | 外设异常 |
| 4 | `apdp / msadp` | 调试策略 / 签名调试配置 | 调试口与部分产测功能失效 |
| 4 | `sec / secdata / storsec` | 安全启动状态存储 | 校验链状态错乱，可能永久无法通过 AVB |
| 4 | `uefivarstore` | UEFI 变量区 | 引导参数丢失 |
| 4 | `multiimgoem / multiimgqti (+bak)` | 多镜像 OEM/QTI 表 | 基带/OEM 识别异常 |
| 4 | `limits / limits-cdsp` | 频率/功耗限制表 | 性能或散热策略异常 |
| 4 | `gsort` | GPU 排序表 | GPU 异常 |
| 4 | `spunvm` | SPU NVM | 安全子系统异常 |
| 4 | `mdtp / mdtpsecapp (+bak)` | Modem 调试策略 | 基带调试/认证异常 |
| 4 | `imagefv (+bak)` | 固件卷 | 引导链异常 |
| 5 | `modemst1 / modemst2` | IMEI / MEID / 射频校准（**每机唯一**） | **掉基带、IMEI 变 0，不可恢复** |
| 5 | `fsg` | 射频校准文件系统 | **信号/通话报废** |
| 5 | `fsc` | modem 文件系统计数/擦除计数 | 射频状态错乱 |
| 5 | `mdm1m9kefs1/2/3/c` | modem EFS 副本 | 掉基带 |

> **实操铁律**：`fastboot erase persist` / `fastboot flash modemst1 ...` / `fastboot flash xbl ...` 这三类命令在本机上等于「拿一台好机器换一台砖」。QFIL/EDL 全量烧录（`rawprogram*.xml` + `patch*.xml`）同样会写 `cdt`/`ddr`/`modemst*`，**做移植验证时不要用全量包刷机**，只做单分区 `fastboot flash`。

### 3.2 ② 可刷，但会破坏回滚 / 校验链

| 分区 | 作用 | 刷错的后果 |
|---|---|---|
| `boot` (LUN4) | kernel + ramdisk | 不启动；但可刷回，风险可控 —— **移植主战场** |
| `dtbo` (LUN4) | 32 MiB，29 条 overlay，按 board-id 选 | 选错 overlay → 黑屏/无触摸/无 UFS；可刷回 |
| `vbmeta` (LUN4) | AVB 顶层校验（含 boot、dtbo 的 hash） | 与 boot/dtbo 不匹配 → **卡 fastboot 红字 / dm-verity 报错**，必须同步关闭校验 |
| `vbmeta_system` (LUN4) | system/vendor 的 AVB 校验 | 只影响 super 内逻辑分区校验，刷 boot 时可不动 |
| `vbmeta_vendor` / `vbmeta_product` / `vbmeta_odm` (LUN4) | 对应分区 chained vbmeta | 同上，`filename` 为空 = 官方包不带，别乱写 |
| `recovery` (LUN0) | recovery ramdisk | 与 boot 的 ramdisk 需匹配，A-only 机型靠它进 recovery |
| `anti_version.txt` 对应逻辑 | **防回滚计数**（见附录 A） | 值 `1`，刷入更高版本后旧包会被拒绝，**这是唯一不可逆的软件层损失** |

### 3.3 ③ 数据区（刷 = 清数据，不影响硬件）

| 分区 | 大小 | 刷写/擦除后果 |
|---|---|---|
| `userdata` (LUN0) | 声明 12 GiB，实际≈整盘剩余 | 全清；FBE 密钥在 metadata，**两者任一丢失都等于丢全部数据** |
| `super` (LUN0) | 8.50 GiB | 动态分区容器（system/vendor/product/odm…），刷 = 换整个系统；`readonly=true` 只是 GPT 属性 |
| `metadata` (LUN0) | 16 MiB | 存 FBE keydirectory + 部分回滚保护；**擦除会导致首次开机强制恢复出厂 / 数据无法解密** |
| `cache` / `cust` / `exaid` (LUN0) | 384 MiB / 1 GiB / 384 MiB | OTA 缓存、运营商定制、售后工具区；可清，清了要重下 OTA |
| `misc` (LUN0) | 4 MiB | 存 bootloader 命令（`boot-recovery` 等）；写坏会导致重启进 recovery 循环 |
| `splash` / `logo` (LUN0/LUN4) | 32 MiB / 64 MiB | 开机 logo，纯外观 |
| `oops` / `logfs` / `logdump` / `rawdump` / `minidump` (LUN0) | 16 / 8 / 64 / 128 / 96 MiB | 崩溃转储与日志区，**写了没有风险也没有意义**；但注意 dump 区常被厂商工具当临时搬运区 |
| `frp` (LUN0) | 512 KiB | Factory Reset Protection 标志；刷空可绕 FRP，但会让设备激活状态异常 |
| `ALIGN_TO_128K_1/2`、`bk01~bk010` | 8 KiB ~ 512 KiB | 对齐填充 / 厂商预留槽；**不是实验田**——`bk*` 在部分机型上被产线工具当备份槽 |

`metadata` 严格说是「③ 里最危险的一个」：它不属于硬件唯一数据，但**丢了等于清机**，所以移植测试时不要为了「干净」而 `fastboot erase metadata`。

### 3.4 ④ A/B 判定：**A-only（单槽）**

结论明确：**本机是 A-only，没有 A/B 双槽。** 依据三条，互相印证：

1. `partition.xml` 全文 **零个** `_a` / `_b` 后缀的 label（`boot`、`dtbo`、`vbmeta`、`system` 全是裸名）；
2. `rawprogram0/4.xml` 里也没有 `boot_a`/`boot_b` 之类的成对条目，只有一个 `boot`；
3. `super` 是单一 8.5 GiB 容器，A/B 机型通常会把 super 拆成 `super` + 至少两套 slot 元数据，这里没有。

**容易误判的坑**：LUN1 的 `xbl_4`/`xbl_5` 与 LUN2 的 `xbl_4bak`/`xbl_5bak` **不是 A/B 槽**。这里的 4/5 是高通参考设计里 **UFS boot LUN 4/5 的命名残留**——本机两者并不在两个 LUN 上，而是同属刷机工具的 physical partition **1**（该 LUN 有自己的 `gpt_main1.bin`），是同一 LUN 内的两份独立分区；真正成对的是 LUN1（主）↔ LUN2（`bak` 备份）。A/B 槽会写成 `boot_a`/`boot_b`，本机零个。真正的 A/B 会体现为 `boot_a`/`boot_b`，本机没有。

由此得到的实操结论：

- `fastboot --set-active=a` 之类命令无意义，`fastboot getvar current-slot` 会返回空/报错；
- **没有 B 槽兜底**：刷坏 `boot` 后只能靠 `fastboot flash boot` 再刷回（fastboot 还在 abl 里，正常可用），但如果连 `abl` 都动了，就只能 EDL；
- OTA 是整包替换而非无缝切换，回滚完全依赖 `anti_version`（见附录 A）。

---

## 4. 与 5.15 内核移植的关系

### 4.1 移植只需要动三个分区

| 动作 | 分区 | 为什么 |
|---|---|---|
| 刷入新内核 | `boot` | kernel + ramdisk 都在这里（本包 boot.img 128 MiB，kernel 52.7 MiB，ramdisk 1.27 MiB，末尾 1.6 MiB 是 dtb 段） |
| 刷入新 overlay | `dtbo` | 32 MiB 里 29 条 FDT overlay，按 board-id 匹配；5.15 的 dts 编出来的 dtbo 要重新排版成同样结构 |
| 关掉校验 | `vbmeta` | 否则 boot/dtbo 的 hash 不匹配 → AVB 红字、dm-verity 失败 |

**除此之外一个分区都不要碰**，尤其是 §3.1 清单和 `modem`（`NON-HLOS.bin`，458 MiB，里面是整包基带固件，跟内核版本强绑定；5.15 换了 kernel 但基带仍用 13.0 的 `NON-HLOS.bin`，混刷其他版本的 modem 会直接掉信号）。

同时建议先备份（`fastboot fetch` 或 dd 出镜像）：`boot`、`dtbo`、`vbmeta`、`vbmeta_system`，四个加起来不到 200 MiB，是唯一的「后悔药」。

### 4.2 fastboot 命令模板（占位符，执行前替换）

```bash
# 0) 先确认在 fastboot 且能识别设备（A-only，current-slot 应为空）
fastboot devices
fastboot getvar current-slot      # A-only：报错或空值，属正常

# 1) 备份现有分区（强烈建议，出错唯一退路）
fastboot fetch boot   boot_stock.img      # 风险：无，只读
fastboot fetch dtbo   dtbo_stock.img      # 风险：无，只读
fastboot fetch vbmeta vbmeta_stock.img    # 风险：无，只读

# 2) 刷新内核 —— 风险：中。刷错=不启动，但 fastboot 仍在，可刷回 boot_stock.img
fastboot flash boot BOOT_IMG

# 3) 刷新 dtbo —— 风险：中高。overlay board-id 不匹配会黑屏/无触摸/挂 UFS，可刷回
fastboot flash dtbo DTBO_IMG

# 4) 关 AVB 校验并刷 vbmeta —— 风险：中高，且是「一次性」的
#    一定要用 --disable-verity --disable-verification，否则 boot/dtbo 一改就红字
fastboot --disable-verity --disable-verification flash vbmeta VBMETA_IMG

# 5) 重启验证
fastboot reboot
```

**逐条风险说明**

- `fastboot fetch` 不是所有版本都支持；不支持就用 `adb shell dd if=/dev/block/by-name/boot` 在系统内取。
- `flash boot`：**唯一安全区**。boot 是独立分区，写坏只是不启动，fastboot 在 `abl` 里不受影响。
- `flash dtbo`：本机 dtbo 有 29 条 overlay，靠 `qcom,board-id` 选表；5.15 编出来的 dtbo 如果 entry 顺序或 id 变了，会选到错误 dtb → 表现为黑屏、触摸全无、甚至 UFS 认不到。**先 `fastboot boot BOOT_IMG` 试启动再落盘**（本机 kernel 支持 fastboot boot 时不刷写）。
- `flash vbmeta`：`vbmeta.img` 只有 8 KiB（分区 128 KiB，其余是 0 填充）；带 disable 参数刷入会写 `vbmeta` 的 flags 位。**这一步不可逆地改变了校验状态**——之后即使刷回官方 boot，也必须保持 vbmeta 的 disable 状态，否则开不了机。想恢复原状要 `fastboot flash vbmeta vbmeta_stock.img` 并确保 boot/dtbo 也是原版。
- **绝对不要**为了「刷干净」而 `fastboot erase userdata` / `erase metadata` / `erase misc`：前两个清数据（metadata 一清，加密数据永久解不开），后一个会让机器反复进 recovery。
- **绝对不要** `fastboot flash modem NON-HLOS.bin`（除非基带真的坏了且版本完全对得上）；不要把 `xbl`/`abl`/`tz`/`devcfg` 写进任何自动化脚本。

### 4.3 失败时的回滚路径

| 现象 | 处置 |
|---|---|
| 刷完黑屏但能进 fastboot | `fastboot flash boot boot_stock.img` + `flash dtbo dtbo_stock.img` |
| 卡 AVB 红字 / dm-verity | 重刷 vbmeta（带 disable 参数）或恢复三个原版镜像 |
| 反复进 recovery | `fastboot flash misc misc.img`（本包里有 `misc.img`） |
| fastboot 进不去 | 只能 EDL（`QFIL`），且**只用官方 rawprogram 全量包**，不要再手工挑分区 |

---

## 附录 A — `anti_version.txt` / `misc` 原文

### A.1 `anti_version.txt`（防回滚计数，**决定能否降级**）

文件内容（`xxd` 视角）：

```
00000000  31 0a                                             |1.|
```

即 **ASCII 文本 `1` + 换行（0x31 0x0A，2 字节）**。

含义与影响：

- 这是小米/高通的 **anti-rollback 计数**，值为 `1`。它随每次 OTA/线刷递增，**只会变大不会变小**，且部分实现会把计数烧进 eFuse/安全分区，属于硬件级单向门。
- 实际约束：一旦刷入 anti_version ≥ 2 的包，**本包（值 1）及其更早版本会被 bootloader 拒绝启动**，刷回去会直接卡在「Anti-rollback」错误。
- 因此：**在做 5.15 移植的全过程里，不要刷任何新版本官方包 / 不要点系统 OTA**。只做 `boot`/`dtbo`/`vbmeta` 的单分区写入，就不会动这个计数。
- 反过来说，只要不碰官方包，本地自编译的 boot.img 不受 anti_version 约束（它校验的是厂商签名包）。

### A.2 `pkg_misc.txt`（包元信息，原样）

```
device=cas
build_number=V816.0.4.0.TJJCNXM
userdata_version=20240605.0000.00
mi_os_build_version=OS1.0.4.0.TJJCNXM
custom_bulid_number=cas.cn.1.1.0003
```

对应关系：`build_number=V816.0.4.0.TJJCNXM` 是内部版本，`mi_os_build_version=OS1.0.4.0.TJJCNXM` 是对外 HyperOS 版本，`device=cas` 与 dtbo/partition 布局一致。`userdata_version=20240605.0000.00` 是 data 分区格式版本，跨版本降级刷 data 会触发强制格式化。

---

## 附录 B — 一致性校验结果

### B.1 扇区大小：**4096 B，不是 512 B**

`partition.xml` 的 `parser_instructions` 明确写 `SECTOR_SIZE_IN_BYTES = 4096`，`rawprogram*.xml` 每条 `program` 也都是 `SECTOR_SIZE_IN_BYTES="4096"`，`gpt_main0.bin` 的 `EFI PART` 签名出现在 **文件偏移 4096（LBA1）**，三者一致。

因此校验必须用 `num_partition_sectors × 4096` 去比 `size_in_kB × 1024`。**若按 512 计算，全部条目会整齐地差 8 倍**（例如 `super`：2228224×512 = 1.06 GiB，而声明是 8.5 GiB）——这个 8 倍偏差本身就是「扇区是 4096」的反证，不是数据错误。

### B.2 扇区数 vs 声明大小

| LUN | label | 问题 |
|---|---|---|
| 0 | `userdata` | partition.xml size_in_kb=12582912 ≠ rawprogram size_in_KB=0.0 |

上表唯一一条是 `userdata` 的 `GROW` 特例：XML 声明 12 GiB，rawprogram 写 `num_partition_sectors=0` / `size_in_KB=0`，由刷机工具按整盘剩余空间扩展。**这不是错误**，是 `GROW_LAST_PARTITION_TO_FILL_DISK=true` 的标准产物。其余全部条目 `扇区数 × 4096 = size_in_KB` 精确相等。

### B.3 partition.xml ↔ rawprogram 覆盖差集

**无缺失**：partition.xml 中每个非 `last_parti` 分区都能在对应 rawprogram 里找到。

### B.4 空洞 / 重叠检查（同 LUN 内按 start_sector 排序）

| LUN | 前一项结束 | 后一项起始 | 间隙(扇区) | 结论 |
|---|---|---|---|---|
| — | — | — | 0 | **6 个 LUN 内部均无空洞、无重叠** |

- LUN 0 最后一项 `bk010` 结束于扇区 **2883584**（11.000 GiB）。
- LUN 1 最后一项 `xbl_config_5` 结束于扇区 **3846**（15.02 MiB）。
- LUN 2 最后一项 `xbl_config_5bak` 结束于扇区 **3846**（15.02 MiB）。
- LUN 3 最后一项 `mdmddr` 结束于扇区 **1600**（6.25 MiB）。
- LUN 4 最后一项 `imagefvbak` 结束于扇区 **245760**（960.00 MiB）。
- LUN 5 最后一项 `mdm1m9kefsc` 结束于扇区 **8192**（32.00 MiB）。

> LUN 0 从扇区 6 开始（0-5 被 GPT 主头+分区表占用），到 `userdata` 起始为止**严丝合缝**。`userdata` 之后的空间由 GROW 规则吃掉，因此不存在「尾部空洞」这一说。

### B.5 镜像文件：声明 vs 实际

| 镜像 | 本地大小 | 对应分区 | 分区大小 | 稀疏(magic) | 结论 |
|---|---|---|---|---|---|
| `boot.img` | 134,217,728 B (128 MiB) | `boot` | 128 MiB | 否 | 大小吻合 |
| `dtbo.img` | 33,554,432 B (32 MiB) | `dtbo` | 32 MiB | 否 | 大小吻合 |
| `gpt_main0.bin` | 24,576 B (24.0 KiB) | `PrimaryGPT` | - | 否 |  |
| `vbmeta.img` | 8,192 B (8.0 KiB) | `vbmeta` | 128 KiB | 否 | 镜像 < 分区（填充 93.8%） |
| `vbmeta_system.img` | 4,096 B (4.0 KiB) | `vbmeta_system` | 128 KiB | 否 | 镜像 < 分区（填充 96.9%） |

**本地缺失但被 rawprogram 引用的镜像（45 个）**：这是正常的——本工作区只复制了移植所需的 4 个镜像（boot/dtbo/vbmeta/vbmeta_system），其余大镜像（`super.img`、`NON-HLOS.bin`、`cust.img` 等）仍在只读源包里。**不要因此认为包不完整。**

| 镜像 | 引用它的分区 |
|---|---|
| `BTFM.bin` | `bluetooth` |
| `NON-HLOS.bin` | `modem` |
| `abl.elf` | `abl`, `ablbak` |
| `aop.mbn` | `aop`, `aopbak` |
| `apdp.mbn` | `apdp` |
| `cache.img` | `cache` |
| `cmnlib.mbn` | `cmnlib` |
| `cmnlib64.mbn` | `cmnlib64` |
| `cust.img` | `cust` |
| `devcfg.mbn` | `devcfg` |
| `dspso.bin` | `dsp` |
| `dummy.img` | `switch` |
| `exaid.img` | `exaid` |
| `featenabler.mbn` | `featenabler` |
| `gpt_backup0.bin` | `BackupGPT` |
| `gpt_backup1.bin` | `BackupGPT` |
| `gpt_backup2.bin` | `BackupGPT` |
| `gpt_backup3.bin` | `BackupGPT` |
| `gpt_backup4.bin` | `BackupGPT` |
| `gpt_backup5.bin` | `BackupGPT` |
| `gpt_main1.bin` | `PrimaryGPT` |
| `gpt_main2.bin` | `PrimaryGPT` |
| `gpt_main3.bin` | `PrimaryGPT` |
| `gpt_main4.bin` | `PrimaryGPT` |
| `gpt_main5.bin` | `PrimaryGPT` |
| `hyp.mbn` | `hyp` |
| `imagefv.elf` | `imagefv`, `imagefvbak` |
| `km4.mbn` | `keymaster` |
| `logfs_ufs_8mb.bin` | `logfs` |
| `logo.img` | `logo` |
| `metadata.img` | `metadata` |
| `misc.img` | `misc` |
| `multi_image.mbn` | `multiimgoem` |
| `qupv3fw.elf` | `qupfw` |
| `recovery.img` | `recovery` |
| `spunvm.bin` | `spunvm` |
| `super.img` | `super` |
| `tz.mbn` | `tz` |
| `uefi_sec.mbn` | `uefisecapp`, `uefisecappbak` |
| `userdata.img` | `userdata` |
| `xbl_4.elf` | `xbl_4`, `xbl_4bak` |
| `xbl_5.elf` | `xbl_5`, `xbl_5bak` |
| `xbl_config_4.elf` | `xbl_config_4`, `xbl_config_4bak` |
| `xbl_config_5.elf` | `xbl_config_5`, `xbl_config_5bak` |
| `zeros_5sectors.bin` | `ddr` |

### B.6 GPT 二进制解析（`gpt_main0.bin` / `gpt_both0.bin`）

`gpt_main0.bin`：24,576 B = 6 × 4096 B（LBA0 保护性 MBR + LBA1 头 + LBA2-5 分区表），`EFI PART` 出现在偏移 [4096]。
`gpt_both0.bin`：45,056 B = 主 GPT(24576) + 备份 GPT(20480)，`EFI PART` 出现在偏移 [4096, 40960]。

| 字段 | 值 |
|---|---|
| Revision | 1.0 |
| HeaderSize | 92 |
| MyLBA / AlternateLBA | 1 / 2883588 |
| FirstUsableLBA / LastUsableLBA | 6 / 2883583 |
| DiskGUID | `8FCB41B3-CA1D-C6D0-CBEE-6AFC2059F53C` |
| PartitionEntryLBA | 2（文件内偏移 8192，由 EntryArrayCRC32 反查确认） |
| NumberOfPartitionEntries × SizeOfEntry | 64 × 128 B （= 8 KiB） |
| HeaderCRC32 自校验 | ✅ 通过 (计算 0xf60b4842 / 文件内 0xf60b4842) |
| EntryArrayCRC32 自校验 | ✅ 通过 |
| 非空表项 | 34 个 |

**关键发现：这份 GPT 只描述 2883589 个扇区 = 11.00 GiB 的数据盘。**`AlternateLBA=2883588`（备份头位置）而不是整机 256 GB 对应的扇区数；`LastUsableLBA=2883583` 恰好是 `userdata` 起始扇区 `2883584` 的前一个。也就是说包内 GPT 是**「到 userdata 为止」的固定区模板**，`userdata` 表项长度为 0，真机首次启动/产线工具会按整盘容量重建 GPT 再把 userdata 撑满。

**GPT 表项（LUN0，按 LBA 顺序）与 partition.xml 交叉核对：**

| # | LBA 起 | 扇区数 | 大小 | GPT 内 name | 与 partition.xml 一致? |
|---|---|---|---|---|---|
| 0 | 6 | 2 | 8 KiB | `switch` | ✅ |
| 1 | 8 | 8 | 32 KiB | `ssd` | ✅ |
| 2 | 16 | 8 | 32 KiB | `dbg` | ✅ |
| 3 | 24 | 8 | 32 KiB | `bk01` | ✅ |
| 4 | 32 | 32 | 128 KiB | `bk02` | ✅ |
| 5 | 64 | 64 | 256 KiB | `bk03` | ✅ |
| 6 | 128 | 128 | 512 KiB | `bk04` | ✅ |
| 7 | 256 | 128 | 512 KiB | `keystore` | ✅ |
| 8 | 384 | 128 | 512 KiB | `frp` | ✅ |
| 9 | 512 | 512 | 2 MiB | `bk05` | ✅ |
| 10 | 1024 | 1024 | 4 MiB | `misc` | ✅ |
| 11 | 2048 | 2048 | 8 MiB | `bk06` | ✅ |
| 12 | 4096 | 2048 | 8 MiB | `logfs` | ✅ |
| 13 | 6144 | 2048 | 8 MiB | `bk07` | ✅ |
| 14 | 8192 | 4096 | 16 MiB | `oops` | ✅ |
| 15 | 12288 | 4096 | 16 MiB | `devinfo` | ✅ |
| 16 | 16384 | 256 | 1 MiB | `oem_misc1` | ✅ |
| 17 | 16640 | 4096 | 16 MiB | `metadata` | ✅ |
| 18 | 20736 | 3840 | 15 MiB | `bk08` | ✅ |
| 19 | 24576 | 8192 | 32 MiB | `splash` | ✅ |
| 20 | 32768 | 8192 | 32 MiB | `bk09` | ✅ |
| 21 | 40960 | 16384 | 64 MiB | `persist` | ✅ |
| 22 | 57344 | 16384 | 64 MiB | `persistbak` | ✅ |
| 23 | 73728 | 16384 | 64 MiB | `logdump` | ✅ |
| 24 | 90112 | 32768 | 128 MiB | `rawdump` | ✅ |
| 25 | 122880 | 24576 | 96 MiB | `minidump` | ✅ |
| 26 | 147456 | 8192 | 32 MiB | `mtdblk` | ✅ |
| 27 | 155648 | 32768 | 128 MiB | `recovery` | ✅ |
| 28 | 188416 | 98304 | 384 MiB | `cache` | ✅ |
| 29 | 286720 | 98304 | 384 MiB | `exaid` | ✅ |
| 30 | 385024 | 262144 | 1 GiB | `cust` | ✅ |
| 31 | 647168 | 2228224 | 8.50 GiB | `super` | ✅ |
| 32 | 2875392 | 8192 | 32 MiB | `bk010` | ✅ |
| 33 | 2883584 | 0 | 0 | `userdata` | ⚠ 0 长度占位（GROW 区，见上） |

- GPT 顺序 vs rawprogram0 顺序：✅ 完全一致
- GPT 顺序 vs partition.xml 顺序：✅ 完全一致
- `gpt_both0.bin` 备份头：MyLBA=2883588，表项数 34，与主头表项 name 序列 ✅ 一致；头 CRC ✅

### B.7 汇总：不一致项清单

**未发现 XML / 镜像 / GPT 之间的实质不一致。** 扇区算术逐条闭合，GPT 顺序与 rawprogram0、partition.xml 三方完全一致，两个 CRC 自校验均通过。

**以下是「看起来不一致、但属于设计使然」的三处，已逐一解释：**

1. **`userdata` 的 `num_partition_sectors=0` / `size_in_KB=0`**，而 partition.xml 声明 12 GiB —— `GROW_LAST_PARTITION_TO_FILL_DISK=true` 的标准产物，工具按整盘剩余空间扩展；
2. **GPT 里 `userdata` 表项长度为 0，且 `AlternateLBA` 只到 11 GiB** —— 包内 GPT 是固定区模板，真机会按整盘重建（见 B.6）；
3. **45 个 `filename` 指向的镜像本地不存在** —— 工作区只复制了移植所需的 4 个镜像，其余仍在只读源包里，不代表包不完整（见 B.5）。

---

*本文件由 `tools\parse_partitions.py` 生成；输入全部来自 `work\stock\` 副本，源包 `F:\` 全程只读。*
