# SPDX-License-Identifier: GPL-2.0-only
#
# 手动补齐 vmlinux-btf。
#
# immortalwrt openwrt-25.12 的源码树里没有这个包（整棵树只有 tools/dwarves、
# package/kernel/bpf-headers、package/libs/libbpf、package/network/utils/bpftool），
# 而 daed 的 Makefile 带条件依赖 "+DAED_USE_VMLINUX_BTF:vmlinux-btf"，
# metadata 于是报 "has a dependency on 'vmlinux-btf', which does not exist"。
#
# 这里不重编内核（kenzok8/jell 那份实现会下载 vanilla 源码再编一次内核，
# CI 上代价过高）：本次构建的 $(LINUX_DIR)/vmlinux 已经带 .BTF section
# （CONFIG_KERNEL_DEBUG_INFO_BTF=y），直接把它抽出来装到 cilium/ebpf 探测的路径。

include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=vmlinux-btf
PKG_VERSION:=$(LINUX_VERSION)
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

define Package/vmlinux-btf
	SECTION:=kernel
	CATEGORY:=Kernel
	TITLE:=Detached vmlinux BTF for CO-RE (dae/daed)
	DEPENDS:=@KERNEL_DEBUG_INFO_BTF
	PKGARCH:=all
	PKG_FLAGS:=nonshared
endef

define Package/vmlinux-btf/description
	Extracts the .BTF section already embedded in the kernel built for this
	target and installs it as /usr/lib/debug/boot/vmlinux-$(LINUX_VERSION),
	the detached-BTF fallback cilium/ebpf probes when /sys/kernel/btf/vmlinux
	is missing. With CONFIG_DEBUG_INFO_BTF=y the kernel usually provides the
	latter itself, so this package mainly satisfies daed's vmlinux-btf
	dependency and keeps a file-based fallback on disk.
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Compile
	[ -f "$(LINUX_DIR)/vmlinux" ] || { echo "vmlinux-btf: $(LINUX_DIR)/vmlinux 缺失（需先构建内核且 CONFIG_KERNEL_DEBUG_INFO_BTF=y）" >&2; exit 1; }
	$(TARGET_CROSS)objcopy -O binary --only-section=.BTF $(LINUX_DIR)/vmlinux $(PKG_BUILD_DIR)/vmlinux.btf
	[ -s "$(PKG_BUILD_DIR)/vmlinux.btf" ] || { echo "vmlinux-btf: $(LINUX_DIR)/vmlinux 没有 .BTF section，检查 CONFIG_KERNEL_DEBUG_INFO_BTF 与 CONFIG_KERNEL_DEBUG_INFO_REDUCED" >&2; exit 1; }
endef

define Package/vmlinux-btf/install
	$(INSTALL_DIR) $(1)/usr/lib/debug/boot
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/vmlinux.btf $(1)/usr/lib/debug/boot/vmlinux
	$(LN) vmlinux $(1)/usr/lib/debug/boot/vmlinux-$(LINUX_VERSION)
endef

$(eval $(call BuildPackage,vmlinux-btf))
