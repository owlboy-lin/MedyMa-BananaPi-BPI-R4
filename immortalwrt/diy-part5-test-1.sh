#!/bin/bash

merge_package(){
    repo=`echo $1 | rev | cut -d'/' -f 1 | rev`
    pkg=`echo $2 | rev | cut -d'/' -f 1 | rev`
    git clone --depth=1 --single-branch $1
    [ -d package/openwrt-packages ] || mkdir -p package/openwrt-packages
    mv $2 package/openwrt-packages/
    rm -rf $repo
}

patch_makefile_dep() {
    local file_path="$1"
    local old_text="$2"
    local new_text="$3"
    local perl_status

    [ -f "$file_path" ] || return 0
    grep -qF "$old_text" "$file_path" || return 0

    PATCH_OLD_TEXT="$old_text" PATCH_NEW_TEXT="$new_text" \
        perl -0pi -e 'BEGIN { $old = $ENV{"PATCH_OLD_TEXT"}; $new = $ENV{"PATCH_NEW_TEXT"}; }
            $count = s/\Q$old\E/$new/g;
            END { exit($count > 0 ? 0 : 2); }' "$file_path"
    perl_status=$?

    [ "$perl_status" -eq 0 ] || {
        echo "Failed to apply literal patch to $file_path" >&2
        return "$perl_status"
    }
}

_autocore_makefile="package/emortal/autocore/Makefile"
if [ -f "$_autocore_makefile" ] && [ -f package/emortal/autocore/files/tempinfo ]; then
    install -m 0755 "$GITHUB_WORKSPACE/scripts/tempinfo" \
        package/emortal/autocore/files/tempinfo || exit 1
    _temp_deps=""
    for _temp_dep in wireless-tools coreutils-timeout; do
        if ! grep -qF "+TARGET_mediatek:$_temp_dep" "$_autocore_makefile"; then
            _temp_deps="${_temp_deps:+$_temp_deps }+TARGET_mediatek:$_temp_dep"
        fi
    done
    if [ -n "$_temp_deps" ]; then
        if ! awk -v deps="$_temp_deps" '
            /^define Package\/autocore$/ { in_package = 1 }
            in_package && /^endef$/ {
                print "  DEPENDS+=" deps
                in_package = 0
                inserted++
            }
            { print }
            END { if (inserted != 1) exit 1 }
            ' "$_autocore_makefile" > "$_autocore_makefile.tempinfo"; then
                rm -f "$_autocore_makefile.tempinfo"
                echo 'Cannot locate the autocore package dependency block' >&2
                exit 1
            fi
        mv -f "$_autocore_makefile.tempinfo" "$_autocore_makefile" || exit 1
    fi
    for _temp_dep in wireless-tools coreutils-timeout; do
        grep -qF "+TARGET_mediatek:$_temp_dep" "$_autocore_makefile" || {
            echo "Failed to add autocore temperature dependency: $_temp_dep" >&2
            exit 1
        }
    done
fi

rm -rf feeds/luci/themes/luci-theme-argon
rm -rf feeds/luci/applications/luci-app-argon-config
rm -rf feeds/luci/applications/luci-app-passwall
rm -rf feeds/luci/applications/luci-app-passwall2
rm -rf feeds/luci/applications/luci-app-modemband
rm -rf feeds/packages/net/{xray-core,v2ray-geodata,sing-box,chinadns-ng,dns2socks,hysteria,ipt2socks,microsocks,naiveproxy,shadowsocks-libev,shadowsocks-rust,shadowsocksr-libev,simple-obfs,tcping,trojan-plus,tuic-client,v2ray-plugin,xray-plugin,geoview,shadow-tls}

mkdir -p package/community
pushd package/community

# 保留 helloworld 源（dev 分支，包含 tuic-client）
git clone --depth=1 -b dev https://github.com/fw876/helloworld
# 立刻干掉里面的 gn，避免后续被注册
rm -rf ./helloworld/gn
git clone --depth=1 -b main https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git
git clone --depth=1 -b main https://github.com/Openwrt-Passwall/openwrt-passwall.git
git clone --depth=1 -b main https://github.com/Openwrt-Passwall/openwrt-passwall2.git
git clone --depth=1 -b master https://github.com/muink/luci-app-netspeedtest.git
git clone --depth=1 https://github.com/nikkinikki-org/OpenWrt-nikki
git clone --depth=1 https://github.com/1522042029/luci-app-socat
git clone --depth=1 https://github.com/jerrykuku/luci-theme-argon
merge_package https://github.com/MedyMa/luci-app luci-app/Luci-app/luci-app-fan
merge_package https://github.com/MedyMa/luci-app luci-app/Luci-app/luci-app-sfp-status
merge_package https://github.com/MedyMa/luci-app luci-app/Luci-app/luci-app-adguardhome
merge_package https://github.com/MedyMa/luci-app luci-app/Luci-app/luci-app-modemband
merge_package https://github.com/MedyMa/luci-app luci-app/Luci-app/luci-app-traffic
merge_package https://github.com/MedyMa/luci-app luci-app/Luci-app/rpcd-mod-router-status
if [ ! -f package/openwrt-packages/rpcd-mod-router-status/Makefile ] || \
   [ ! -f package/openwrt-packages/rpcd-mod-router-status/root/etc/init.d/router-status ]; then
    echo "Independent router status package was not fetched" >&2
    exit 1
fi
merge_package https://github.com/kenzok8/jell jell/wrtbwmon
merge_package "-b main https://github.com/linkease/ddnsto-openwrt-package" ddnsto-openwrt-package/ddnsto
merge_package "-b main https://github.com/linkease/ddnsto-openwrt-package" ddnsto-openwrt-package/luci-app-ddnsto
popd

# ========== 以下为原 Fix common package 的包级修复，已整合到此处 ==========
# 1. helloworld 专项修复：执行源专属修复脚本
sh "$GITHUB_WORKSPACE/scripts/fix-tuic-source.sh" || exit 1
sh "$GITHUB_WORKSPACE/scripts/fix-helloworld-hashes.sh" || exit 1

# 2. 修复 gn 宿主编译失败：移除 helloworld 旧版 gn，后续用官方 feeds 适配版
rm -rf package/community/helloworld/gn

# 3. 清理 helloworld 与 PassWall 重复核心包，避免依赖冲突
rm -rf package/community/helloworld/{xray-core,v2ray-core,sing-box,hysteria,shadowsocks-rust,shadowsocksr-libev,chinadns-ng,dns2socks,ipt2socks,microsocks,naiveproxy,simple-obfs,tcping,v2ray-plugin,xray-plugin,shadow-tls,mosdns,mihomo}

# 4. 移除 mosquitto 包，彻底规避 OpenSSL 3.x 编译兼容问题
rm -rf feeds/packages/net/mosquitto

# 5. 修复 samba4 无效依赖 libcrypt-compat 警告
if [ -f feeds/packages/net/samba4/Makefile ]; then
    sed -i 's/libcrypt-compat //g' feeds/packages/net/samba4/Makefile
fi
# ======================================================================

_go_values="feeds/packages/lang/golang/golang-values.mk"
_go_feed_default="$(sed -n 's/^GO_DEFAULT_VERSION:=[[:space:]]*//p' "$_go_values" 2>/dev/null)"
_go_default="$_go_feed_default"
case "$_go_default" in
    1.[0-9]|1.1[0-9]|1.2[0-6]) _go_default=1.27 ;;
esac
case "$_go_default" in
    ''|*[!0-9.]*)
        echo 'The 25.12 packages feed must provide its native versioned Go helpers' >&2
        exit 1
        ;;
esac
if ! grep -qxF "PKG_NAME:=golang$_go_default" "feeds/packages/lang/golang/golang$_go_default/Makefile"; then
    echo "Missing native Go $_go_default toolchain in the packages feed" >&2
    exit 1
fi
if [ "$_go_default" != "$_go_feed_default" ]; then
    sed -i "s/^GO_DEFAULT_VERSION:=.*/GO_DEFAULT_VERSION:=$_go_default/" "$_go_values" || exit 1
fi
rm -rf feeds/packages/net/mosdns
git clone --depth=1 https://github.com/sbwml/luci-app-mosdns -b v5 package/mosdns

mkdir -p package/OpenClash
pushd package/OpenClash
git clone --depth=1 https://github.com/vernesong/OpenClash
popd

f=feeds/packages/utils/containerd/Makefile
if [ ! -f "$f" ]; then
    echo "[DIY] containerd Makefile missing: $f" >&2
elif ! grep -q 'checklinkname=0' "$f"; then
    awk -v ins="MAKE_FLAGS += EXTRA_LDFLAGS='-s -w -checklinkname=0'" '{print} /^Build\/Compile=/ {print ins}' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    echo "[DIY] containerd: -checklinkname=0 injected=$(grep -c 'checklinkname=0' "$f")"
fi

if ! grep -q '_FORTIFY_SOURCE=0' package/libs/mbedtls/Makefile; then
    if grep -q '\$(if \$(findstring cortex-a53,\$(CONFIG_CPU_TYPE)),-march=armv8-a)' package/libs/mbedtls/Makefile; then
        sed -i '/$(if $(findstring cortex-a53,$(CONFIG_CPU_TYPE)),-march=armv8-a)/a TARGET_CFLAGS += -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0' package/libs/mbedtls/Makefile
  else
    echo 'TARGET_CFLAGS += -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0' >> package/libs/mbedtls/Makefile
  fi
fi

rm -rf feeds/packages/net/onionshare-cli

bash "$GITHUB_WORKSPACE/scripts/apply-patches.sh" "$GITHUB_WORKSPACE/patches/filogic/25.12/1004-luci-package-manager-apk-upload-untrusted-master.patch" || exit 1

bash "$GITHUB_WORKSPACE/scripts/apply-patches.sh" "$GITHUB_WORKSPACE/patches/filogic/25.12/1008-luci-package-manager-success-log.patch" || exit 1
bash "$GITHUB_WORKSPACE/scripts/apply-patches.sh" "$GITHUB_WORKSPACE/patches/filogic/25.12/1009-luci-package-manager-install-local-apk.patch" || exit 1

if grep -q 'mkdir $(PKG_BUILD_DIR)/bin' feeds/packages/net/vpnc/Makefile 2>/dev/null; then
    sed -i '/mkdir $(PKG_BUILD_DIR)\/bin/s/mkdir /mkdir -p /' feeds/packages/net/vpnc/Makefile
fi

./scripts/feeds install -a

# 安装官方 feeds 中的 gn 包，替换已删除的 helloworld 旧版
./scripts/feeds install gn c-ares udns

for f in \
    package/base-files/files/etc/apk/repositories \
    package/base-files/files/etc/apk/repositories.d/* \
    package/utils/alpine-repositories/files/repositories; do
    [ -f "$f" ] && grep -q 'kiddin9' "$f" 2>/dev/null && sed -i '/kiddin9/d' "$f" 2>/dev/null || true
done

rm -f package/base-files/files/etc/uci-defaults/99-apk-untrusted
bash "$GITHUB_WORKSPACE/scripts/apply-patches.sh" "$GITHUB_WORKSPACE/patches/filogic/25.12/1005-base-files-apk-manager-fixes-master.patch" || exit 1

if [ ! -f package/libs/mbedtls/Makefile ]; then
  echo "WARNING: package/libs/mbedtls/Makefile not found" >&2
elif ! grep -q 'define Package/libmbedtls' package/libs/mbedtls/Makefile; then
  echo "WARNING: package/libs/mbedtls/Makefile does not define libmbedtls" >&2
fi

export GOEXPERIMENT=
export GOPROXY=https://proxy.golang.org,direct

_rust_makefile="feeds/packages/lang/rust/Makefile"
if [ -f "$_rust_makefile" ]; then
    if grep -qF -- '--set=llvm.download-ci-llvm=false' "$_rust_makefile"; then
        echo "[DIY] rust: llvm.download-ci-llvm already false"
    elif grep -qF -- '--set=llvm.download-ci-llvm=true' "$_rust_makefile"; then
        sed -i 's/--set=llvm\.download-ci-llvm=true/--set=llvm.download-ci-llvm=false/' "$_rust_makefile"
        grep -qF -- '--set=llvm.download-ci-llvm=false' "$_rust_makefile" || {
            echo 'Failed to disable Rust CI LLVM download' >&2
            exit 1
        }
        echo "[DIY] rust: llvm.download-ci-llvm=false (build LLVM from source)"
    else
        echo 'WARNING: rust Makefile has no llvm.download-ci-llvm flag' >&2
    fi
fi

patch_makefile_dep \
    package/boot/uboot-mediatek/patches/450-add-bpi-r4.patch \
    'CONFIG_BOOTDELAY=30' \
    'CONFIG_BOOTDELAY=10'

bash "$GITHUB_WORKSPACE/scripts/apply-patches.sh" "$GITHUB_WORKSPACE/patches/filogic/25.12/1005-luci-dockerman-docker-menu.patch" || exit 1
bash "$GITHUB_WORKSPACE/scripts/apply-patches.sh" "$GITHUB_WORKSPACE/patches/filogic/25.12/1006-luci-argon-docker-menu-layout.patch" || exit 1
sh "$GITHUB_WORKSPACE/scripts/build-argon-styles.sh" package/community/luci-theme-argon || exit 1

bash "$GITHUB_WORKSPACE/scripts/apply-patches.sh" "$GITHUB_WORKSPACE/patches/filogic/25.12/1007-luci-dhcpv4-hide-empty-identifiers.patch" || exit 1

patch_dir="$GITHUB_WORKSPACE/patches/filogic/25.12"
bash "$GITHUB_WORKSPACE/scripts/apply-patches.sh" \
    "$patch_dir/1000-luci-rpcd-getWifiStationHints-master.patch" \
    "$patch_dir/1000-luci-status-60wifi-master.patch" \
    "$patch_dir/1001-luci-wireless-combined-master.patch"
