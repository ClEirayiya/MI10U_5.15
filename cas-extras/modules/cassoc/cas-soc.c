// SPDX-License-Identifier: GPL-2.0
// cas-soc.c -- 为 cas 移植内核补出 /sys/devices/soc0 全套属性（对齐下游 socinfo 语义）
//
// 为什么需要
//   ack515 的 drivers/soc/qcom/socinfo.c 里 CONFIG_QCOM_SOCINFO=m，但该驱动没有
//   of_match_table，只绑定 platform_device 名为 "qcom-socinfo" 的实例；cas-5.15.dts
//   里没有这个节点（grep socinfo/smem 零命中）→ /sys/devices/soc0 整个目录不存在。
//   vendor 侧 86 个二进制/脚本读它：soc_id(140) hw_platform(53) platform_subtype_id(20)
//   revision(9) platform_version(7) machine(2) serial_number(1) pmic_model(1) 等。
//   thermal HAL 启动时 std::stoi(read("/sys/devices/soc0/soc_id")) 读到空串 →
//   throw std::invalid_argument → 进程死 → SystemServer 里 HIDL getService 无超时
//   等待 → 主线程永停 → sys.boot_completed 永不置位。
//
// 语义对齐（照 ksrc/drivers/soc/qcom/socinfo.c 的 show 函数）
//   hw_platform        是**名字**不是数字：hw_platform[hw_type] 查表，cas 的 CDT
//                      platform type = 41 = HW_PLATFORM_J1S → "CAS"
//   platform_subtype   名字（Unknown/charm/strange/strange_2a；QRD 用另一张表）
//   platform_subtype_id 数字
//   chip_family        以 0x%x 打印
//   machine            soc_id 表反查名（356 → "SM8250"）；init.qcom.usb.sh 取前两字符
//                      与 "SA" 比较，所以必须是 "SM8250" 这种形态
//   soc_id / revision / serial_number / family 由 drivers/base/soc.c 的
//                      soc_device_register() 自动建，其余走 custom_attr_group
//
// 数值来源：SMEM item 137 (SMEM_HW_SW_BUILD_ID) 的 struct socinfo；
//   读不到（本移植 smem 驱动未 probe，qcom_smem_get 返回 -EPROBE_DEFER）就用
//   模块参数兜底。兜底默认值按 SM8250 kona / cas 取。
//
// 用法
//   insmod cas-soc.ko                       # 356 / 2.0 / hw_platform=CAS
//   insmod cas-soc.ko soc_id=356 hw_platform=41 subtype=0 platform_version=0
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/err.h>
#include <linux/sys_soc.h>
#include <linux/slab.h>
#include <linux/device.h>
#include <linux/sysfs.h>
#include <linux/string.h>
#include <linux/soc/qcom/smem.h>

#define SMEM_HW_SW_BUILD_ID 137
#define SMEM_SOCINFO_BUILD_ID_LENGTH 32
#define SMEM_SOCINFO_CHIP_ID_LENGTH  32

/* 与 ack515 drivers/soc/qcom/socinfo.c 的 struct socinfo 逐字段一致（含版本注释顺序） */
struct cas_socinfo {
	__le32 fmt;
	__le32 id;
	__le32 ver;
	char build_id[SMEM_SOCINFO_BUILD_ID_LENGTH];
	__le32 raw_id;
	__le32 raw_ver;
	__le32 hw_plat;
	__le32 plat_ver;
	__le32 accessory_chip;
	__le32 hw_plat_subtype;
	__le32 pmic_model;
	__le32 pmic_die_rev;
	__le32 pmic_model_1;
	__le32 pmic_die_rev_1;
	__le32 pmic_model_2;
	__le32 pmic_die_rev_2;
	__le32 foundry_id;
	__le32 serial_num;
	__le32 num_pmics;
	__le32 pmic_array_offset;
	__le32 chip_family;
	__le32 raw_device_family;
	__le32 raw_device_num;
	__le32 nproduct_id;
	char chip_id[SMEM_SOCINFO_CHIP_ID_LENGTH];
	__le32 num_clusters;
	__le32 ncluster_array_offset;
	__le32 num_defective_parts;
	__le32 ndefective_parts_array_offset;
	__le32 nmodem_supported;
};

/* ---- hw_platform 名字表（照 ksrc socinfo.c 的 hw_platform[]）---- */
#define HW_PLATFORM_UNKNOWN   0
#define HW_PLATFORM_SURF      1
#define HW_PLATFORM_FFA       2
#define HW_PLATFORM_FLUID     3
#define HW_PLATFORM_MTP_MDM   7
#define HW_PLATFORM_MTP       8
#define HW_PLATFORM_LIQUID    9
#define HW_PLATFORM_DRAGON    10
#define HW_PLATFORM_QRD       11
#define HW_PLATFORM_J1S       41
#define HW_PLATFORM_CAS       41
#define HW_PLATFORM_MAX       52

static const char *const cas_hw_platform[HW_PLATFORM_MAX] = {
	[HW_PLATFORM_UNKNOWN] = "Unknown",
	[HW_PLATFORM_SURF]    = "Surf",
	[HW_PLATFORM_FFA]     = "FFA",
	[HW_PLATFORM_FLUID]   = "Fluid",
	[HW_PLATFORM_MTP_MDM] = "MDM_MTP_NO_DISPLAY",
	[HW_PLATFORM_MTP]     = "MTP",
	[HW_PLATFORM_LIQUID]  = "Liquid",
	[HW_PLATFORM_DRAGON]  = "Dragon",
	[HW_PLATFORM_QRD]     = "QRD",
	[36] = "CMI",
	[37] = "LMI",
	[HW_PLATFORM_J1S]     = "CAS",
	[42] = "APOLLO",
	[43] = "UMI",
	[44] = "ALIOTH",
	[45] = "THYME",
	[46] = "ENUMA",
	[47] = "ELISH",
	[48] = "PSYCHE",
	[50] = "MUNCH",
	[51] = "DAGU",
};

static const char *const cas_hw_subtype[] = {
	"Unknown", "charm", "strange", "strange_2a", "Invalid",
};

/* ---- 模块参数（SMEM 读不到时的兜底）---- */
static char *par_soc_id   = "356";
static char *par_revision = "2.0";
static char *par_machine  = "SM8250";
static char *par_chip_name = "SM8250";
static int  par_hw_platform  = HW_PLATFORM_CAS;   /* 41 = J1S = "CAS" */
static int  par_subtype      = 0;
static int  par_platform_ver = 0;
static int  par_pmic_model   = 0;
static int  par_chip_family  = 0;
static int  par_nproduct_id  = 0;
static int  par_raw_id       = 0;
static int  par_raw_ver      = 0;
static int  par_foundry_id   = 0;
static int  par_serial_num   = 0;
static int  par_num_clusters = 8;
module_param(par_soc_id, charp, 0444);
module_param(par_revision, charp, 0444);
module_param(par_machine, charp, 0444);
module_param(par_chip_name, charp, 0444);
module_param(par_hw_platform, int, 0444);
module_param(par_subtype, int, 0444);
module_param(par_platform_ver, int, 0444);
module_param(par_pmic_model, int, 0444);
module_param(par_chip_family, int, 0444);
module_param(par_nproduct_id, int, 0444);
module_param(par_raw_id, int, 0444);
module_param(par_raw_ver, int, 0444);
module_param(par_foundry_id, int, 0444);
module_param(par_serial_num, int, 0444);
module_param(par_num_clusters, int, 0444);

/* ---- 运行期缓冲（sysfs 读时必须有效）---- */
static char buf_soc_id[32];
static char buf_revision[32];
static char buf_machine[64];
static char buf_serial[32];
static char buf_chip_name[64];
static char buf_hw_platform[40];
static char buf_subtype[24];
static char buf_subtype_id[16];
static char buf_platform_ver[16];
static char buf_pmic_model[16];
static char buf_chip_family[16];
static char buf_raw_id[16];
static char buf_raw_ver[16];
static char buf_foundry_id[16];
static char buf_raw_dev_family[16];
static char buf_raw_dev_num[16];
static char buf_nproduct_id[16];
static char buf_num_clusters[16];
static char buf_build_id[40];

static struct soc_device_attribute cas_attr;
static struct soc_device *cas_soc_dev;

#define CAS_ATTR(name, buf)						\
static ssize_t name##_show(struct device *dev,				\
			   struct device_attribute *a, char *b)	\
{									\
	return sysfs_emit(b, "%s\n", buf);				\
}									\
static DEVICE_ATTR_RO(name)

CAS_ATTR(hw_platform, buf_hw_platform);
CAS_ATTR(platform_subtype, buf_subtype);
CAS_ATTR(platform_subtype_id, buf_subtype_id);
CAS_ATTR(platform_version, buf_platform_ver);
CAS_ATTR(pmic_model, buf_pmic_model);
CAS_ATTR(chip_family, buf_chip_family);
CAS_ATTR(raw_id, buf_raw_id);
CAS_ATTR(raw_version, buf_raw_ver);
CAS_ATTR(foundry_id, buf_foundry_id);
CAS_ATTR(raw_device_family, buf_raw_dev_family);
CAS_ATTR(raw_device_number, buf_raw_dev_num);
CAS_ATTR(chip_name, buf_chip_name);
CAS_ATTR(nproduct_id, buf_nproduct_id);
CAS_ATTR(num_clusters, buf_num_clusters);
CAS_ATTR(build_id, buf_build_id);

static struct attribute *cas_soc_attrs[] = {
	&dev_attr_hw_platform.attr,
	&dev_attr_platform_subtype.attr,
	&dev_attr_platform_subtype_id.attr,
	&dev_attr_platform_version.attr,
	&dev_attr_pmic_model.attr,
	&dev_attr_chip_family.attr,
	&dev_attr_raw_id.attr,
	&dev_attr_raw_version.attr,
	&dev_attr_foundry_id.attr,
	&dev_attr_raw_device_family.attr,
	&dev_attr_raw_device_number.attr,
	&dev_attr_chip_name.attr,
	&dev_attr_nproduct_id.attr,
	&dev_attr_num_clusters.attr,
	&dev_attr_build_id.attr,
	NULL,
};
static const struct attribute_group cas_soc_group = {
	.attrs = cas_soc_attrs,
};

static void cas_set_hw_platform(unsigned int type)
{
	if (type < HW_PLATFORM_MAX && cas_hw_platform[type])
		snprintf(buf_hw_platform, sizeof(buf_hw_platform), "%s",
			 cas_hw_platform[type]);
	else
		snprintf(buf_hw_platform, sizeof(buf_hw_platform), "Unknown");
}

static void cas_soc_fill_defaults(void)
{
	snprintf(buf_soc_id, sizeof(buf_soc_id), "%s", par_soc_id);
	snprintf(buf_revision, sizeof(buf_revision), "%s", par_revision);
	snprintf(buf_machine, sizeof(buf_machine), "%s", par_machine);
	snprintf(buf_chip_name, sizeof(buf_chip_name), "%s", par_chip_name);
	snprintf(buf_serial, sizeof(buf_serial), "%d", par_serial_num);
	cas_set_hw_platform(par_hw_platform);
	snprintf(buf_subtype_id, sizeof(buf_subtype_id), "%d", par_subtype);
	snprintf(buf_subtype, sizeof(buf_subtype), "%s",
		 cas_hw_subtype[(par_subtype >= 0 && par_subtype < 4) ? par_subtype : 4]);
	snprintf(buf_platform_ver, sizeof(buf_platform_ver), "%d", par_platform_ver);
	snprintf(buf_pmic_model, sizeof(buf_pmic_model), "%d", par_pmic_model);
	snprintf(buf_chip_family, sizeof(buf_chip_family), "0x%x", par_chip_family);
	snprintf(buf_raw_id, sizeof(buf_raw_id), "%d", par_raw_id);
	snprintf(buf_raw_ver, sizeof(buf_raw_ver), "%d", par_raw_ver);
	snprintf(buf_foundry_id, sizeof(buf_foundry_id), "%d", par_foundry_id);
	snprintf(buf_raw_dev_family, sizeof(buf_raw_dev_family), "%d", par_chip_family);
	snprintf(buf_raw_dev_num, sizeof(buf_raw_dev_num), "%d", par_nproduct_id);
	snprintf(buf_nproduct_id, sizeof(buf_nproduct_id), "%d", par_nproduct_id);
	snprintf(buf_num_clusters, sizeof(buf_num_clusters), "%d", par_num_clusters);
	snprintf(buf_build_id, sizeof(buf_build_id), "cas-5.15");
}

static void cas_soc_fill_from_smem(void)
{
	struct cas_socinfo *info;
	size_t sz = 0;
	unsigned int v;

	info = qcom_smem_get(QCOM_SMEM_HOST_ANY, SMEM_HW_SW_BUILD_ID, &sz);
	if (IS_ERR_OR_NULL(info)) {
		pr_info("cas-soc: smem item %d 不可用(%ld)，用模块参数兜底\n",
			SMEM_HW_SW_BUILD_ID, info ? PTR_ERR(info) : -ENODATA);
		return;
	}
	if (sz < offsetofend(struct cas_socinfo, ver)) {
		pr_warn("cas-soc: smem item 太短(%zu)，用模块参数兜底\n", sz);
		return;
	}

	/* id / ver 总是可用 */
	snprintf(buf_soc_id, sizeof(buf_soc_id), "%u", le32_to_cpu(info->id));
	v = le32_to_cpu(info->ver);
	snprintf(buf_revision, sizeof(buf_revision), "%u.%u",
		 (v >> 16) & 0xffff, v & 0xffff);

	if (sz >= offsetofend(struct cas_socinfo, build_id)) {
		char tmp[SMEM_SOCINFO_BUILD_ID_LENGTH + 1];
		memcpy(tmp, info->build_id, SMEM_SOCINFO_BUILD_ID_LENGTH);
		tmp[SMEM_SOCINFO_BUILD_ID_LENGTH] = 0;
		snprintf(buf_build_id, sizeof(buf_build_id), "%s", tmp);
	}
	if (sz >= offsetofend(struct cas_socinfo, raw_id))
		snprintf(buf_raw_id, sizeof(buf_raw_id), "%u",
			 le32_to_cpu(info->raw_id));
	if (sz >= offsetofend(struct cas_socinfo, raw_ver))
		snprintf(buf_raw_ver, sizeof(buf_raw_ver), "%u",
			 le32_to_cpu(info->raw_ver));
	if (sz >= offsetofend(struct cas_socinfo, hw_plat))
		cas_set_hw_platform(le32_to_cpu(info->hw_plat));
	if (sz >= offsetofend(struct cas_socinfo, plat_ver))
		snprintf(buf_platform_ver, sizeof(buf_platform_ver), "%u",
			 le32_to_cpu(info->plat_ver));
	if (sz >= offsetofend(struct cas_socinfo, hw_plat_subtype)) {
		v = le32_to_cpu(info->hw_plat_subtype);
		snprintf(buf_subtype_id, sizeof(buf_subtype_id), "%u", v);
		snprintf(buf_subtype, sizeof(buf_subtype), "%s",
			 cas_hw_subtype[(v < 4) ? v : 4]);
	}
	if (sz >= offsetofend(struct cas_socinfo, pmic_model))
		snprintf(buf_pmic_model, sizeof(buf_pmic_model), "%u",
			 le32_to_cpu(info->pmic_model));
	if (sz >= offsetofend(struct cas_socinfo, foundry_id))
		snprintf(buf_foundry_id, sizeof(buf_foundry_id), "%u",
			 le32_to_cpu(info->foundry_id));
	if (sz >= offsetofend(struct cas_socinfo, serial_num))
		snprintf(buf_serial, sizeof(buf_serial), "%u",
			 le32_to_cpu(info->serial_num));
	if (sz >= offsetofend(struct cas_socinfo, chip_family))
		snprintf(buf_chip_family, sizeof(buf_chip_family), "0x%x",
			 le32_to_cpu(info->chip_family));
	if (sz >= offsetofend(struct cas_socinfo, raw_device_family))
		snprintf(buf_raw_dev_family, sizeof(buf_raw_dev_family), "%u",
			 le32_to_cpu(info->raw_device_family));
	if (sz >= offsetofend(struct cas_socinfo, raw_device_num))
		snprintf(buf_raw_dev_num, sizeof(buf_raw_dev_num), "%u",
			 le32_to_cpu(info->raw_device_num));
	if (sz >= offsetofend(struct cas_socinfo, nproduct_id))
		snprintf(buf_nproduct_id, sizeof(buf_nproduct_id), "%u",
			 le32_to_cpu(info->nproduct_id));
	if (sz >= offsetofend(struct cas_socinfo, num_clusters))
		snprintf(buf_num_clusters, sizeof(buf_num_clusters), "%u",
			 le32_to_cpu(info->num_clusters));

	pr_info("cas-soc: SMEM 命中 id=%u ver=0x%x hw_plat=%s size=%zu\n",
		le32_to_cpu(info->id), le32_to_cpu(info->ver), buf_hw_platform, sz);
}

static int __init cas_soc_init(void)
{
	int ret;

	cas_soc_fill_defaults();
	cas_soc_fill_from_smem();

	cas_attr.family = "Snapdragon";
	cas_attr.machine = buf_machine;
	cas_attr.soc_id = buf_soc_id;
	cas_attr.revision = buf_revision;
	cas_attr.serial_number = buf_serial;
	cas_attr.custom_attr_group = &cas_soc_group;

	cas_soc_dev = soc_device_register(&cas_attr);
	if (IS_ERR_OR_NULL(cas_soc_dev)) {
		ret = cas_soc_dev ? PTR_ERR(cas_soc_dev) : -ENODEV;
		pr_err("cas-soc: soc_device_register 失败: %d\n", ret);
		cas_soc_dev = NULL;
		return ret;
	}

	pr_info("cas-soc: /sys/devices/soc0 就位 soc_id=%s revision=%s machine=%s hw_platform=%s\n",
		buf_soc_id, buf_revision, buf_machine, buf_hw_platform);
	return 0;
}

static void __exit cas_soc_exit(void)
{
	if (cas_soc_dev) {
		soc_device_unregister(cas_soc_dev);
		cas_soc_dev = NULL;
	}
	pr_info("cas-soc: 已卸载\n");
}

module_init(cas_soc_init);
module_exit(cas_soc_exit);

MODULE_LICENSE("GPL v2");
MODULE_DESCRIPTION("cas: fake /sys/devices/soc0 for Qualcomm vendor blobs");
MODULE_AUTHOR("cas-linux");
