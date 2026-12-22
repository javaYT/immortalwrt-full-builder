# 🔥 ImmortalWrt 25.12.2 x86_64 全能功能版自动化编译 (full.config)

基于官方 **ImmortalWrt 25.12 稳定维护分支 (`openwrt-25.12`)** 与 **Linux 6.12 LTS 稳定内核**，采用全量功能配置 `full.config`，预装 OpenClash / AdGuard Home / Tailscale，突破 208KB 套接字限制、纯净现代 Firewall4 以及固定网口分配。

**本仓库为公开纯净开源仓库，享受 GitHub Actions 无限免费编译时长！**

---

## ⚡ 核心规格与特性
- **固件底座**：ImmortalWrt 25.12.2 (同步官方 `openwrt-25.12` 分支最新代码与安全补丁)
- **编译配置**：`full.config`（全功能全量版）
- **内核驱动**：Linux 6.12 LTS（硬核开启 `CONFIG_KERNEL_DEBUG_INFO_BTF=y` 原生 BTF）
- **网络调优**：套接字收发缓冲跃升至 64MB (`99-custom-network-tuning.conf`)，突破 BDP 物理限制，单连接理论吞吐暴增 315 倍
- **透明代理**：OpenClash（ImmortalWrt 官方 luci feed，预置 Meta 内核，开机即可导入订阅）
- **广告过滤**：AdGuard Home 管理中心（Ozero-top/luci-app-adguardhome-lite，AdGuardHome 内核首次在面板中一键安装）
- **防火墙**：100% 现代 Firewall4 (fw4) + Nftables + 双向 FullCone NAT1
- **远程互联**：原生 Tailscale (`tailscale` + `luci-app-tailscale-community`)，已移除 WireGuard 及其单独依赖
- **虚拟网卡**：内置内核级 TUN/TAP 驱动 (kmod-tun)，开箱支持 OpenVPN / Tailscale / ZeroTier / Mihomo / sing-box 及容器 TUN 隧道
- **存储扩展**：集成 FUSE 3 全栈 (`kmod-fuse`, `libfuse3`, `fuse3-utils`)，Docker 容器联动秒变轻 NAS
- **网口分配**：默认 LAN 地址 `192.168.10.1`，`br-lan` = `eth0` + `eth2` + `eth3`，WAN = `eth1`（DHCP），TTYD 终端免密登录

---

## 🚀 如何触发云端编译

1. 进入当前 GitHub 仓库的 **Actions** 页面。
2. 点击左侧工作流中的 **Build ImmortalWrt Firmware (Full)**。
3. 点击右侧的 **Run workflow** 按钮，GitHub Actions 将自动分配云端构建机进行全速多核编译！
4. 编译完成后，固件会自动在仓库的 **Releases** 中归档发布。

---

## 📢 更新日志

### 2026-12-22
- **状态 → 概览 → 端口状态显示协商速率**：`diy-part2.sh` 注入 `luci-mod-status` 的 `29_ports.js` 补丁，放宽上游仅 `speed > 0 && duplex` 才显示速率的限制，改为只要 `speed > 0` 即显示协商速率（如 `1 GbE`、`100 M`）；双工仅在已知时附加 `(H)` 标记与提示，解决部分网卡 `duplex` 为 `unknown` 或缺失时只显示“已连接”的问题。补丁带幂等与命中断言，上游结构变化时会在编译前报错拦截。
- **同步上游 main (`f6b4764`)**：上游新增 5 个提交，本仓库已合并并解决冲突。
  - **已采纳**：`diy-part2.sh` 的 LuCI 服务菜单排序改为严格断言模式（菜单键未命中、JSON 解析失败、排序未生效或找不到菜单文件时直接报错退出，不再静默跳过）；保留本仓库的菜单顺序（Tailscale 10 → UPnP 20 → Dockerman 30）。
  - **已一致**：上游在 `full.config` 中启用 `tailscale` 与 `luci-app-tailscale-community`，与本仓库既有定制一致。
  - **已采纳（按需精简）**：本仓库远程互联使用 Tailscale，已按上游移除 WireGuard 及其独占依赖（`kmod-wireguard`、`wireguard-tools`、`luci-proto-wireguard`、`rpcd-mod-wireguard`、`resolveip`、`kmod-crypto-kpp`、`kmod-crypto-lib-*`、`kmod-udptunnel4/6`），并同步更新 Release 说明与 README。
- **保持自有定制不变**：OpenClash（预置 Meta 内核）、AdGuard Home 管理中心、Tailscale 社区版、LAN `192.168.10.1` 与网口分配（`br-lan` = eth0/eth2/eth3，WAN = eth1）均未变动。

### 2026-12-21
- **同步上游 main (`77b1441`)**：合并上游新增的 `自动清理历史旧 Actions 记录与产物 (Clean Older Runs & Artifacts)` 步骤（`actions/github-script@v7`，构建成功后清理历史已完成的 workflow run 与 artifact，`continue-on-error: true` 不影响构建结果），并授予工作流 `actions: write` 权限；Actions Artifact 保留期按上游统一调整为 **1 天**（固件永久保留在 Releases 中）。
- **保持自有定制不变**：继续沿用本仓库的无 OpenList 上传版本（未恢复上游同一文件中的 OpenList 上传步骤及 `upload_openlist` 手动触发选项），其余插件（OpenClash / AdGuard Home 管理中心 / Tailscale 社区版）、网口与 LAN 配置均未变动。

### 2026-12-16
- **移除 OpenList 自动上传**：之前的工作流在上传步骤因缺少 `OPENLIST_URL` / `OPENLIST_USER` / `OPENLIST_PASS` 三个 secrets 会直接以退出码 1 失败，导致整次构建被标记为失败（其实固件已正常编译并发布到 Releases）。现已从工作流彻底移除该步骤及 `upload_openlist` 手动触发选项，并删除已无用的 `.github/scripts/upload_openlist.py`。

### 2026-12-13
- **新增 OpenList 自动上传与历史旧文件清理**：工作流集成 .github/scripts/upload_openlist.py（支持 >10MB 分片上传），每次云端编译后自动将最新固件上传至 OpenList 目录并清理历史旧文件，始终保留最新固件。

### 2026-12-12
- **彻底移除 Lucky 与 rtp2httpd**：从 `full.config`、构建脚本（`diy-part1.sh` / `diy-part2.sh`）及工作流（`.github/workflows/build-immortalwrt.yml`）中全面剔除 `lucky`（`luci-app-lucky` / `luci-i18n-lucky-zh-cn`）与 `rtp2httpd`（`luci-app-rtp2httpd`），保持固件更加轻量纯净。
- **清理无效历史残留配置**：移除 `full.config` 中未启用的 Passwall 历史子项、`luci-app-iptv-seven-days`（含 `CONFIG_OVERRIDE_PKGS` 覆盖项）及 `CONFIG_WEECHAT_ZSTD` 等死配置。
- **重构服务菜单排序**：清理已移除插件对应的菜单处理逻辑，并将 `diy-part2.sh` 中 LuCI「服务」子菜单权重统一调整为连续步进排序（`Daede 10` → `Honk 20` → `UPnP 30` → `Docker 40`）。
