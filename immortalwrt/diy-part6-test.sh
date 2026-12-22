#!/bin/bash

set -e

configure_official_25_12() {
    local selected_device required bad_lines
    [ -r .config ] || { echo 'Missing ordinary 25.12 .config' >&2; return 1; }

    # defconfig 里若出现缺 '#' 的 "is not set" 之类非法行，make 只会报
    # "*** missing separator" 且不给行号，这里先做语法预检并打印准确行号
    bad_lines="$(awk '{sub(/\r$/,"")} NF && !/^#/ && !/^CONFIG_[A-Za-z0-9_.-]+=/ {printf "  %d: %s\n", NR, $0}' .config)"
    if [ -n "$bad_lines" ]; then
        echo 'defconfig 存在 make 无法解析的行（只允许 "CONFIG_X=..." 或 "# ..."）：' >&2
        printf '%s\n' "$bad_lines" >&2
        return 1
    fi

    # 25.12 源码树没有 vmlinux-btf 包，daed 的条件依赖会报
    # "has a dependency on 'vmlinux-btf', which does not exist"。
    # 用仓库里的轻量实现补上：只从本次构建的内核抽 .BTF，不重编内核。
    if [ ! -f package/kernel/vmlinux-btf/Makefile ]; then
        mkdir -p package/kernel/vmlinux-btf
        cp -f "$GITHUB_WORKSPACE/immortalwrt/packages/vmlinux-btf/Makefile" \
            package/kernel/vmlinux-btf/Makefile || return 1
    fi
    make defconfig

    selected_device="$(sed -n '/^CONFIG_TARGET_.*_DEVICE_.*=y$/p' .config)"
    if [ "$selected_device" != 'CONFIG_TARGET_mediatek_filogic_DEVICE_bananapi_bpi-r4=y' ]; then
        echo "Ordinary 25.12 must select only BPI-R4; resolved devices: $selected_device" >&2
        return 1
    fi
    # luci-app-daed 依赖 vmlinux-btf：内核 BTF 必须真的开启，否则 daed 编译失败
    for required in \
        'CONFIG_TARGET_mediatek_filogic=y' \
        'CONFIG_TARGET_PROFILE="DEVICE_bananapi_bpi-r4"' \
        'CONFIG_KERNEL_DEBUG_INFO_BTF=y' \
        'CONFIG_PACKAGE_vmlinux-btf=y'; do
        grep -qxF "$required" .config || {
            echo "Ordinary 25.12 profile lost a required setting: $required" >&2
            return 1
        }
    done
}

case "${1:-}" in
    --configure) configure_official_25_12; exit ;;
    "") configure_official_25_12 ;;
    *) echo "Unknown DIY mode: $1" >&2; exit 2 ;;
esac

sed -i 's/192.168.1.1/192.168.89.1/g' package/base-files/files/bin/config_generate

bash "$GITHUB_WORKSPACE/scripts/apply-patches.sh" --directory=package/kernel/mt76 \
    "$GITHUB_WORKSPACE/patches/filogic/mt76/1007-mt76-makefile-wed-enable.patch"
