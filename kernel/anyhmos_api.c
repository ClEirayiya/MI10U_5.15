// SPDX-License-Identifier: GPL-2.0
/*
 * anyhmos 鸿蒙 IPC 模块（sheng_hmos_ipc）所需的内核侧 API 表。
 *
 * 背景：该模块不逐个 __symbol_get 内部符号，而是要求内核导出一张
 * 「类型化」的函数指针表 sheng_hmos_ipc_api_v1（20 项），因为它用到的
 * 多数符号（security_binder_* / task_work_add / zap_page_range /
 * has_capability_noaudit / __wake_up_pollfree / close_fd_get_file）都没有
 * EXPORT_SYMBOL，模块无法单独取址。
 *
 * 这里把 5.15 内核里的真实实现地址填进表并导出。语义不做任何替换：
 * 表里就是内核自己的函数，模块通过指针调用到的是同一份代码。
 */

#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/export.h>
#include <linux/sheng_hmos_api_v1.h>

const struct sheng_hmos_ipc_api_v1 sheng_hmos_ipc_api_v1 = {
	.magic		= SHENG_HMOS_API_MAGIC,
	.version	= 1,
	.size		= sizeof(struct sheng_hmos_ipc_api_v1),

	.api___list_lru_init			= __list_lru_init,
	.api___wake_up_pollfree			= __wake_up_pollfree,
	.api_close_fd_get_file			= close_fd_get_file,
	.api_has_capability_noaudit		= has_capability_noaudit,
	.api_list_lru_add			= list_lru_add,
	.api_list_lru_count_node		= list_lru_count_node,
	.api_list_lru_del			= list_lru_del,
	.api_list_lru_destroy			= list_lru_destroy,
	.api_list_lru_isolate			= list_lru_isolate,
	.api_list_lru_walk_node			= list_lru_walk_node,
	.api_mmput_async			= mmput_async,
	.api_security_binder_set_context_mgr	= security_binder_set_context_mgr,
	.api_security_binder_transaction	= security_binder_transaction,
	.api_security_binder_transfer_binder	= security_binder_transfer_binder,
	.api_security_binder_transfer_file	= security_binder_transfer_file,
	.api_security_cred_getsecid		= security_cred_getsecid,
	.api_security_release_secctx		= security_release_secctx,
	.api_security_secid_to_secctx		= security_secid_to_secctx,
	.api_task_work_add			= task_work_add,
	.api_zap_page_range			= zap_page_range,
};
EXPORT_SYMBOL_GPL(sheng_hmos_ipc_api_v1);

static int __init sheng_hmos_api_init(void)
{
	pr_info("SHENG_IPC api table v1 exported: magic=0x%llx size=%u\n",
		(unsigned long long)sheng_hmos_ipc_api_v1.magic,
		sheng_hmos_ipc_api_v1.size);
	return 0;
}
arch_initcall(sheng_hmos_api_init);
