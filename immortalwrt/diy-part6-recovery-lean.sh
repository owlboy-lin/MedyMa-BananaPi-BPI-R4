#!/bin/bash

set -e

configure_recovery_lean() {
    local selected_device required forbidden
    [ -r .config ] || { echo 'Missing recovery-lean .config' >&2; return 1; }
    make defconfig

    selected_device="$(sed -n '/^CONFIG_TARGET_.*_DEVICE_.*=y$/p' .config)"
    if [ "$selected_device" != 'CONFIG_TARGET_mediatek_filogic_DEVICE_bananapi_bpi-r4=y' ]; then
        echo "recovery-lean must select only BPI-R4; resolved devices: $selected_device" >&2
        return 1
    fi

    for required in \
        'CONFIG_TARGET_mediatek_filogic=y' \
        'CONFIG_TARGET_PROFILE="DEVICE_bananapi_bpi-r4"' \
        'CONFIG_TARGET_ROOTFS_INITRAMFS=y' \
        'CONFIG_TARGET_ROOTFS_SQUASHFS=y'; do
        grep -qxF "$required" .config || {
            echo "recovery-lean lost a required setting: $required" >&2
            return 1
        }
    done

    # 瘦身线必须保持"瘦"：这些大件一旦被依赖拉回来，recovery 就会超出 32MiB
    for forbidden in \
        'CONFIG_PACKAGE_docker' \
        'CONFIG_PACKAGE_dockerd' \
        'CONFIG_PACKAGE_containerd' \
        'CONFIG_PACKAGE_docker-compose' \
        'CONFIG_PACKAGE_samba4-server' \
        'CONFIG_PACKAGE_ruby' \
        'CONFIG_PACKAGE_xray-core' \
        'CONFIG_PACKAGE_sing-box' \
        'CONFIG_PACKAGE_mihomo' \
        'CONFIG_PACKAGE_modemmanager' \
        'CONFIG_PACKAGE_frpc' \
        'CONFIG_PACKAGE_yq' \
        'CONFIG_PACKAGE_netdata'; do
        if grep -qxF "${forbidden}=y" .config; then
            echo "recovery-lean picked up a heavyweight package: ${forbidden}=y" >&2
            echo "Either trim its dependents or move the package back to the full-feature line" >&2
            return 1
        fi
    done
}

case "${1:-}" in
    --configure) configure_recovery_lean; exit ;;
    "") configure_recovery_lean ;;
    *) echo "Unknown DIY mode: $1" >&2; exit 2 ;;
esac

# 救砖镜像与主固件保持同一个管理地址
sed -i 's/192.168.1.1/192.168.89.1/g' package/base-files/files/bin/config_generate

bash "$GITHUB_WORKSPACE/scripts/apply-patches.sh" --directory=package/kernel/mt76 \
    "$GITHUB_WORKSPACE/patches/filogic/mt76/1007-mt76-makefile-wed-enable.patch"
