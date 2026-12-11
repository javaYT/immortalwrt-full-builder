#!/bin/bash
# ==============================================================================
# DIY Part 1: 在拉取 feeds 之前执行 (Feeds 订阅配置与自定义插件源初始化)
# ==============================================================================

set -e

echo "=================================================="
echo "--> 执行 DIY Part 1: 配置自定义 Feed 与插件源码..."
echo "=================================================="

# 1. 解除官方 Feeds 的 Commit 静态锁定，全面跟踪 openwrt-25.12 官方最新维护分支以获取最新包修复
sed -i -E 's/\^[0-9a-fA-F]+/;openwrt-25.12/g' feeds.conf.default

# 2. 准备 package/custom-apps 目录
mkdir -p package/custom-apps

# 3. 将仓库内内置的 package/custom-apps (如 luci-app-iptv-seven-days) 复制到构建树中
if [ -d "$GITHUB_WORKSPACE/package/custom-apps" ]; then
    echo "--> 正在导入本地自定义插件 (package/custom-apps)..."
    cp -r "$GITHUB_WORKSPACE/package/custom-apps/"* package/custom-apps/ 2>/dev/null || true
elif [ -d "$GITHUB_WORKSPACE/custom-apps" ]; then
    echo "--> 正在导入本地自定义插件 (custom-apps)..."
    cp -r "$GITHUB_WORKSPACE/custom-apps/"* package/custom-apps/ 2>/dev/null || true
fi

# 4. 克隆外部独立维护的自定义插件仓库
echo "--> 正在同步外部自定义插件仓库..."
[ ! -d "package/custom-apps/rtp2httpd" ] && git clone --depth=1 https://github.com/stackia/rtp2httpd.git package/custom-apps/rtp2httpd || true

# 4.1 AdGuard Home 管理中心 (Ozero-top/luci-app-adguardhome-lite)
#     与官方一键脚本 install.sh 同源，但改为编译成正式 apk 包装入固件，开机即用。
#     优先使用最新 Release 标签（与 install.sh 默认行为一致），获取失败时回退 main 分支。
#     AdGuardHome 内核仍按插件设计，首次进入 LuCI → 服务 → AdGuard Home 管理中心 在线安装。
if [ ! -d "package/custom-apps/luci-app-adguardhome-lite" ]; then
    AGH_REPO="Ozero-top/luci-app-adguardhome-lite"
    AGH_TAG=$(curl -fsSL --retry 3 "https://api.github.com/repos/$AGH_REPO/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
    AGH_TMP=$(mktemp -d)
    echo "--> 正在拉取 AdGuard Home 管理中心源码 (${AGH_TAG:-main})..."
    if ! git clone --depth=1 ${AGH_TAG:+--branch "$AGH_TAG"} "https://github.com/$AGH_REPO.git" "$AGH_TMP/src"; then
        rm -rf "$AGH_TMP/src"
        git clone --depth=1 "https://github.com/$AGH_REPO.git" "$AGH_TMP/src"
    fi
    if [ ! -f "$AGH_TMP/src/src/luci-app-adguardhome-lite/Makefile" ]; then
        echo "[ERROR] AdGuard Home 管理中心源码结构异常：缺少 src/luci-app-adguardhome-lite/Makefile" >&2
        exit 1
    fi
    cp -a "$AGH_TMP/src/src/luci-app-adguardhome-lite" package/custom-apps/luci-app-adguardhome-lite
    rm -rf "$AGH_TMP"
    echo "    [+] luci-app-adguardhome-lite $(cat package/custom-apps/luci-app-adguardhome-lite/VERSION 2>/dev/null)"
fi

# 同步 Passwall 官方维护的最权威 Loyalsoldier v2ray-geodata 规则包 (支持 telegram 标签)
echo "--> 正在同步 Loyalsoldier v2ray-geodata 规则包定义..."
mkdir -p package/custom-apps/v2ray-geodata
curl -fsSL "https://raw.githubusercontent.com/Openwrt-Passwall/openwrt-passwall-packages/main/v2ray-geodata/Makefile" \
  -o package/custom-apps/v2ray-geodata/Makefile

# 规避 Alpine apk 因 12 位与 14 位时间戳判定失准导致的假更新：版本号尾部补齐 00 秒数对齐 14 位规范
sed -i -E 's/VERSION:=\$\(GEOSITE_VER\)\.\$\(PKG_RELEASE\)/VERSION:=\$\(GEOSITE_VER\)00.\$\(PKG_RELEASE\)/' package/custom-apps/v2ray-geodata/Makefile
sed -i -E 's/VERSION:=\$\(GEOIP_VER\)\.\$\(PKG_RELEASE\)/VERSION:=\$\(GEOIP_VER\)00.\$\(PKG_RELEASE\)/' package/custom-apps/v2ray-geodata/Makefile

# 5. 注册 custom 本地 Feed
sed -i -E '/^[[:space:]]*src-link[[:space:]]+custom[[:space:]]+/d' feeds.conf.default
printf '\nsrc-link custom %s/package/custom-apps\n' "$PWD" >> feeds.conf.default

echo "--> DIY Part 1 执行完成！feeds.conf.default 配置如下："
cat feeds.conf.default
