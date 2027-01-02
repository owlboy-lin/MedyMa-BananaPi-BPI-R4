#!/usr/bin/env bash
#
# 处理 feeds 里的插件，并克隆需要覆盖/新增的第三方插件
# 必须在 openwrt 源码根目录执行（build.yml 已保证）
#
set -euo pipefail

clone() {
  local url="$1" dir="$2"
  shift 2
  echo "==> clone ${url} -> ${dir}"
  git clone --depth 1 "$@" "$url" "$dir"
}

echo "==> 删除 feeds 中被覆盖的插件"
rm -rf feeds/packages/net/{mosdns,lucky}
# 保留官方 feed 的 smartdns（已适配核心 tools/rust 与 $(INCLUDE_DIR)/rust-package.mk），不用 kz8-small 写死旧路径的版本
rm -rf feeds/packages/net/{xray-core,v2ray-geodata,sing-box,chinadns-ng,dns2socks,hysteria,ipt2socks,microsocks,naiveproxy,shadowsocks-rust,shadowsocksr-libev,tcping,v2ray-plugin,xray-plugin,geoview,shadow-tls}
rm -rf feeds/luci/applications/{luci-app-passwall,luci-app-passwall2,luci-app-homeproxy,luci-app-timecontrol}
rm -rf feeds/luci/applications/{luci-app-lucky,luci-app-smartdns,luci-app-mosdns,luci-app-adguardhome}
rm -rf feeds/luci/applications/{luci-app-nikki,luci-app-momo,luci-app-daed}

# 仅官方多版本 golang 结构含 GO_DEFAULT_VERSION 时切换到 1.27；LEDE 等单版本 golang（已原生 1.27）直接跳过
if [ -f feeds/packages/lang/golang/golang-values.mk ] && grep -q '^GO_DEFAULT_VERSION:=' feeds/packages/lang/golang/golang-values.mk; then
  sed -i 's/^GO_DEFAULT_VERSION:=.*/GO_DEFAULT_VERSION:=1.27/' feeds/packages/lang/golang/golang-values.mk
  grep '^GO_DEFAULT_VERSION:=' feeds/packages/lang/golang/golang-values.mk || true
else
  echo "当前源无 GO_DEFAULT_VERSION 配置（单版本 golang 或已是高版本），跳过 Go 默认版本修改"
fi
rm -rf feeds/smpackage/{base-files,dnsmasq,firewall*,fullconenat,libnftnl,nftables,ppp,opkg,ucl,upx,vsftpd*,miniupnpd-iptables,wireless-regdb}

echo "==> 克隆依赖插件"
# passwall 的依赖包（xray-core / sing-box / hysteria / geoview ...）
# clone https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git package/pwpage
# golang 已改用官方 GO_DEFAULT_VERSION:=1.27，不再整目录替换 feeds/packages/lang/golang 


mkdir -p package/small
pushd package/small > /dev/null

## kz8-small（kenzok8/small-package 软件包合集；本地 package/ 会覆盖同名 feeds 包）
clone https://github.com/kenzok8/small-package.git kz8-small -b main
# 按 kenzok8 官方说明清理与 ImmortalWrt 冲突的核心系统包，避免顶掉原生 base-files/dnsmasq/nftables 等
rm -rf kz8-small/{base-files,dnsmasq,firewall*,fullconenat,libnftnl,nftables,ppp,opkg,ucl,upx,vsftpd*,miniupnpd-iptables,wireless-regdb}
# 删除 luci-theme-design：2024 旧版模板调用 disp.node()，与 ucode LuCI 不兼容会导致后台页面报错
rm -rf kz8-small/luci-theme-design
# 去掉与下面显式 clone / feeds 覆盖项重复或引起 Kconfig 自依赖、循环依赖的 kz8-small 包：
# - passwall / passwall2 / mosdns / adguardhome：后面会单独拉上游版本
# - ssr-plus 及其核心依赖（dns2tcp/lua-neturl/ipt2socks/microsocks/xray-core）：统一从 helloworld 单抽，避免整仓铺进 package/small
# - pptp-server + ikev2-manager：两者构成 ppp <-> kmod-ppp 循环依赖（本线未选用）
# - openwrt-natmap：与 kz8-small/luci-app-natmap/natmap 重复定义 natmap（保留 luci-app-natmap）
# - fchomo / nat6-helper / nikki：本线未选用，且在缺 feeds 时触发 Kconfig 自指报错
rm -rf kz8-small/{luci-app-passwall,luci-app-passwall2}
rm -rf kz8-small/{luci-app-mosdns,mosdns,luci-app-adguardhome}
rm -rf kz8-small/{luci-app-ssr-plus,dns2tcp,lua-neturl,ipt2socks,microsocks,xray-core}
rm -rf kz8-small/{luci-app-pptp-server,luci-app-ikev2-manager,ikev2-manager-core}
rm -rf kz8-small/{openwrt-natmap,luci-app-fchomo,luci-app-nat6-helper,luci-app-nikki,nikki}
# kz8-small/netdata 2.13.1 的 Download/netdata-dashboard 从 app.netdata.cloud/agent.tar.gz 拉包（make download 实测失败），
# 删除后由官方 packages feed（admin/netdata 1.38.1）经下面的 feeds install -a 自动补位；luci-app-netdata 前端保留。
rm -rf kz8-small/netdata
# kz8-small/vlmcsd 会把 feeds/packages/net/vlmcsd 顶掉，且本线编译失败（run 53255673067 三次 world 均失败于此）；
# 删除后让 feed 自带 vlmcsd 编译（上次成功构建用的就是 feed 版本）。
rm -rf kz8-small/vlmcsd
# 修复 aliyundrive-webdav 翻译子包 PKG_PO_VERSION 写成 2.3.3-1（缺少 -r）导致 ImmortalWrt 25.12 apk 版本校验失败
if [ -f kz8-small/luci-app-aliyundrive-webdav/Makefile ]; then
  sed -i 's|^PKG_PO_VERSION:=.*|PKG_PO_VERSION:=$(PKG_VERSION)-r$(PKG_RELEASE)|' kz8-small/luci-app-aliyundrive-webdav/Makefile
fi
# 修复 kz8-small 自带 check.c 的 alarm_func 签名为 void()，GCC 15 下 signal(SIGALRM, alarm_func) 报不兼容指针类型 error
if [ -f kz8-small/shadowsocksr-libev/src/server/check.c ]; then
  sed -i 's/^static void alarm_func()$/static void alarm_func(int sig)/' kz8-small/shadowsocksr-libev/src/server/check.c
fi
# 修复 speedtest-web：git 源码 tar.zst 哈希随压缩环境变化导致校验失败（设 PKG_MIRROR_HASH:=skip）；
# 以及重复编译时 upx 对已压缩二进制报 AlreadyPackedException 中断（追加 || true）
if [ -f kz8-small/speedtest-web/Makefile ]; then
  sed -i 's|^PKG_MIRROR_HASH:=.*|PKG_MIRROR_HASH:=skip|' kz8-small/speedtest-web/Makefile
  sed -i '/upx --lzma --best .*speedtest/ s/$/ || true/' kz8-small/speedtest-web/Makefile
fi
# kz8-small 的 smartdns 硬编码旧的 feeds/packages/lang/rust/rust-package.mk（ImmortalWrt master 已移至 $(INCLUDE_DIR)/rust-package.mk），改用官方 feed smartdns
rm -rf kz8-small/smartdns kz8-small/luci-app-smartdns
# honk 直接从作者完整仓库 openwrt-honk 获取（small-package 同步漏了 update.sh）；先移除 kz8-small 同名包避免重复定义
rm -rf kz8-small/honk kz8-small/luci-app-honk
clone https://github.com/kenzok8/openwrt-honk.git openwrt-honk-tmp -b main
mv openwrt-honk-tmp/honk openwrt-honk-tmp/luci-app-honk ./
rm -rf openwrt-honk-tmp

# 主题
clone https://github.com/eamonxg/luci-theme-aurora.git luci-theme-aurora -b master

# 定时控制
# clone https://github.com/gaobin89/luci-app-timecontrol.git luci-app-timecontrol -b js

# homeproxy（immortalwrt 版本，规则文件由 scripts/homeproxy.sh 在后面补）
# clone https://github.com/immortalwrt/homeproxy.git homeproxy -b master

# lucky
# clone https://github.com/gdy666/luci-app-lucky.git luci-app-lucky -b main

# smartdns
# clone https://github.com/pymumu/luci-app-smartdns.git luci-app-smartdns -b master

# VIKINGYFY/packages（一堆 luci 依赖）
# clone https://github.com/VIKINGYFY/packages.git VIKINGYFY-packages -b main

# passwall / passwall2
clone https://github.com/Openwrt-Passwall/openwrt-passwall.git luci-app-passwall -b main
clone https://github.com/Openwrt-Passwall/openwrt-passwall2.git luci-app-passwall2 -b main

# ssrp：只从 helloworld 抽取 LuCI 前端与其必依赖的小工具/默认 xray-core（aarch64 下 mihomo 默认 n），
# 不把 helloworld 整仓铺进 package/small，避免与 kz8-small / feeds 重名。
clone https://github.com/fw876/helloworld.git helloworld-tmp -b dev
for sub in luci-app-ssr-plus dns2tcp lua-neturl ipt2socks microsocks xray-core; do
  [ -d "helloworld-tmp/$sub" ] || { echo "helloworld 缺少目录: $sub" >&2; exit 1; }
  rm -rf "$sub"
  mv "helloworld-tmp/$sub" "./$sub"
done
rm -rf helloworld-tmp
# 修复 xray-core 的 upx 路径：仅 feed 版 upx（ImmortalWrt）装到 hostpkg/bin
if [ -f xray-core/Makefile ] && [ ! -f ../lean/upx/Makefile ]; then
  sed -i 's|STAGING_DIR_HOST)/bin/upx|STAGING_DIR_HOSTPKG)/bin/upx|g' xray-core/Makefile
fi

# mosdns（kz8-small 里的 mosdns 已在上面的清理段整目录删掉）
clone https://github.com/sbwml/luci-app-mosdns.git luci-app-mosdns -b v5

# adguardhome
# git clone -b 2024.09.05 --depth 1 https://github.com/XiaoBinin/luci-app-adguardhome.git
# clone https://github.com/kenzok78/luci-app-adguardhome.git luci-app-adguardhome -b main
# git clone -b master --depth 1 https://github.com/rufengsuixing/luci-app-adguardhome.git

# smartdns
# git clone -b master --depth 1 https://github.com/pymumu/luci-app-smartdns.git
# git clone -b master --depth 1 https://github.com/pymumu/smartdns.git
# sed -i 's@include ../../lang/rust/rust-package.mk@include $(TOPDIR)/feeds/packages/lang/rust/rust-package.mk@g' smartdns/package/openwrt/Makefile
# sed -n '33p' smartdns/package/openwrt/Makefile

# 网络测速
clone https://github.com/muink/luci-app-netspeedtest.git luci-app-netspeedtest -b master
# clone https://github.com/sirpdboy/netspeedtest.git luci-app-netspeedtest -b main

# openclash
# clone https://github.com/vernesong/OpenClash.git OpenClash -b master

# 透明代理系
# clone https://github.com/nikkinikki-org/OpenWrt-nikki.git luci-app-nikki -b main
# clone https://github.com/nikkinikki-org/OpenWrt-momo.git luci-app-momo -b main
# clone https://github.com/QiuSimons/luci-app-daed.git luci-app-daed -b master
# 流量监控（luci 前端 + bandix 核心包；核心是预编译二进制，按架构从 release 下载）
clone https://github.com/timsaya/luci-app-bandix.git luci-app-bandix -b main
clone https://github.com/timsaya/openwrt-bandix.git openwrt-bandix -b main
# 温度显示（状态页）
clone https://github.com/gSpotx2f/luci-app-temp-status.git luci-app-temp-status -b master
# 网盘（alist 的继任者，取代已失效的 aliyundrive-webdav）
# clone https://github.com/sbwml/luci-app-openlist2.git luci-app-openlist2 -b main
#luci-app-wolplus
# clone https://github.com/animegasan/luci-app-wolplus.git luci-app-wolplus -b main


popd > /dev/null

echo "==> 替换 adguardhome / 补齐 rpcd-mod-router-status"
# 只清理 package/small 下的 adguardhome，别动 feeds 或源码树其它位置
find package/small -type f -name Makefile -path '*adguardhome*' -exec rm -f {} + 2>/dev/null || true
rm -rf package/small/luci-app-adguardhome
clone https://github.com/MedyMa/luci-app.git package/MedyMa-app
mv package/MedyMa-app/Luci-app/luci-app-adguardhome package/small/luci-app-adguardhome
# 工作流第 13 步硬检查 CONFIG_PACKAGE_rpcd-mod-router-status=y，必须保留这个独立包
mkdir -p package/openwrt-packages
rm -rf package/openwrt-packages/rpcd-mod-router-status
cp -a package/MedyMa-app/Luci-app/rpcd-mod-router-status package/openwrt-packages/
rm -rf package/MedyMa-app

# muink 版 luci-app-netspeedtest 依赖 +librespeed-go；LEDE 等 feed 缺该包时从 ImmortalWrt 官方 packages 仓库补齐，避免 apk 报 no such package
if [ ! -f feeds/packages/net/librespeed-go/Makefile ] && [ ! -f package/small/librespeed-go/Makefile ]; then
  echo "==> feed 缺少 librespeed-go，从 ImmortalWrt packages 引入以匹配 luci-app-netspeedtest 依赖"
  mkdir -p package/small/librespeed-go/files
  lsg_base="https://raw.githubusercontent.com/immortalwrt/packages/master/net/librespeed-go"
  curl -fsSL --retry 3 "$lsg_base/Makefile" -o package/small/librespeed-go/Makefile
  curl -fsSL --retry 3 "$lsg_base/files/librespeed-go.config" -o package/small/librespeed-go/files/librespeed-go.config
  curl -fsSL --retry 3 "$lsg_base/files/librespeed-go.init" -o package/small/librespeed-go/files/librespeed-go.init
  # 原包位于 feeds/packages/net/librespeed-go 下用 ../../lang/golang 相对路径，放进 package/small 后需改为绝对变量路径
  sed -i 's|\.\./\.\./lang/golang/golang-package\.mk|$(TOPDIR)/feeds/packages/lang/golang/golang-package.mk|' package/small/librespeed-go/Makefile
fi

# vpnc 上游 Makefile 的 Build/Compile 用不带 -p 的 mkdir $(PKG_BUILD_DIR)/bin，
# 并行首轮或失败重试时 bin 目录已存在会直接报 File exists 退出（run 53274894066 两轮串行均败于此）。
if grep -q 'mkdir $(PKG_BUILD_DIR)/bin' feeds/packages/net/vpnc/Makefile 2>/dev/null; then
  sed -i '/mkdir $(PKG_BUILD_DIR)\/bin/s/mkdir /mkdir -p /' feeds/packages/net/vpnc/Makefile
fi

# 本 workflow 第 11 步只执行 ./scripts/feeds update -a，install 必须在这里补做，
# 否则 package/feeds 软链不存在，luci-base / curl / sqlite3-cli 都会报 does not exist。
echo "==> 安装 feeds 包软链"
./scripts/feeds install -a
./scripts/feeds install c-ares udns
[ -e package/feeds/luci/luci-base/Makefile ] || { echo "feeds install 后仍找不到 luci-base" >&2; exit 1; }

echo "==> 清理悬空软链（feeds 目录已删除、又没有补回来的那些包）"
if [ -d package/feeds ]; then
  find package/feeds -xtype l -delete
fi
echo "悬空软链数量: $(find package/feeds -xtype l 2>/dev/null | wc -l)"

echo "✅ packages.sh 完成"