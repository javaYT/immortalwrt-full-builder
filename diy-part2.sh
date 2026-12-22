#!/bin/bash
# ==============================================================================
# DIY Part 2: 在执行 make 之前执行 (补丁注入、系统菜单纯化、服务菜单排序与语法门禁)
# ==============================================================================

set -e

echo "=================================================="
echo "--> 执行 DIY Part 2: 注入底层补丁与定制配置..."
echo "=================================================="

# 1. 确保版本号对齐为 25.12.2，保证与官方发布源及 distfeeds 完全兼容
if [ -f "include/version.mk" ]; then
  sed -i -E "s/25\.12-SNAPSHOT/25.12.2/g" include/version.mk 2>/dev/null || true
fi

# 1.1 默认 LAN 地址 192.168.1.1 -> 192.168.10.1
#     首次开机由 base-files 的 config_generate 生成 /etc/config/network，在此改写其默认值；
#     files/etc/uci-defaults/99-custom-settings 中还会再次强制设置，双重保障。
cfg_gen="package/base-files/files/bin/config_generate"
if [ -f "$cfg_gen" ]; then
  sed -i 's/ipad=${ipaddr:-"192\.168\.1\.1"}/ipad=${ipaddr:-"192.168.10.1"}/' "$cfg_gen"
  if grep -q 'ipad=${ipaddr:-"192.168.10.1"}' "$cfg_gen"; then
    echo "--> 已将 config_generate 默认 LAN 地址改为 192.168.10.1"
  else
    echo "[WARN] config_generate 中未找到默认 LAN 地址写法，将仅依赖 uci-defaults 设置 192.168.10.1" >&2
  fi
fi

# 1.2 关键插件门禁：确认目标插件已进入 .config，且已移除的插件不再被选中
#     (依赖不满足时 make defconfig 会静默丢弃软件包，必须在编译前拦截)
echo "--> 正在校验关键插件选择状态..."
gate_fail=0
for sym in luci-app-openclash luci-app-adguardhome-lite luci-app-tailscale-community tailscale kmod-tun; do
  if ! grep -q "^CONFIG_PACKAGE_${sym}=y" .config; then
    echo "[ERROR] 关键包未进入 .config: ${sym}" >&2
    gate_fail=1
  fi
done
for sym in luci-app-daede daed dae luci-app-honk honk luci-app-lucky lucky; do
  if grep -q "^CONFIG_PACKAGE_${sym}=[ym]" .config; then
    echo "[ERROR] 已移除的插件仍被选中: ${sym}" >&2
    gate_fail=1
  fi
done
if [ "$gate_fail" != "0" ]; then
  echo "[ERROR] 插件门禁未通过，已停止编译。" >&2
  exit 1
fi
echo "[OK] OpenClash / AdGuard Home / Tailscale 已选中，daede / honk / lucky 已移除。"

# 2. 强化 include/scan.mk 扫描缓存覆盖，强制使用 mv -f 防止特定环境下终端提示卡死
if [ -f "include/scan.mk" ]; then
  sed -i -E 's/\bmv[[:space:]]+(\$\(TMP_DIR\)\/\.\$\(SCAN_TARGET\)\.tmp)/mv -f \1/g' include/scan.mk 2>/dev/null || true
fi

# 2.1 彻底剔除 official feeds 中可能残留的旧版 v2ray-geodata，防止软链接冲突或覆盖
rm -rf feeds/packages/net/v2ray-geodata package/feeds/packages/v2ray-geodata 2>/dev/null || true

# 3. 幂等适配 include/bpf.mk：自动探测系统 Clang/LLVM BPF 路径（优先检索 /usr/bin 与 /usr/lib/llvm-*/bin）
if [ -f "include/bpf.mk" ]; then
  if ! grep -q 'LLVM_PATH:=$(or $(shell for path in /usr/bin' include/bpf.mk 2>/dev/null; then
    sed -i '/CLANG:=\$(LLVM_PATH)\/clang/i \
  ifeq ($(LLVM_PATH),/invalid)\
    LLVM_PATH:=$(or $(shell for path in /usr/bin /usr/lib/llvm-18/bin /usr/lib/llvm-*/bin /usr/local/bin; do \\\
      test -x $$path/clang \&\& test -x $$path/llc \&\& test -x $$path/llvm-dis \&\& \\\
      test -x $$path/opt \&\& test -x $$path/llvm-strip \&\& { echo $$path; break; }; \\\
    done),/invalid)\
  endif' include/bpf.mk 2>/dev/null || true
  fi
fi

# 5. 修复 upstream feeds 中 sms-tool-js 的 JSON 尾随逗号语法错误
sms_json="feeds/luci/applications/luci-app-sms-tool-js/root/usr/share/luci/menu.d/luci-app-sms-tool-js.json"
if [ -f "$sms_json" ]; then
  python3 -c "
import re
p = '$sms_json'
try:
    with open(p, 'r', encoding='utf-8') as f:
        text = f.read()
    fixed = re.sub(r'\},(\s*\}\s*)$', r'}\1', text)
    if fixed != text:
        with open(p, 'w', encoding='utf-8') as f:
            f.write(fixed)
except Exception:
    pass
" 2>/dev/null || true
fi

# 7. 导入自定义 files 覆盖层
if [ -d "$GITHUB_WORKSPACE/files" ]; then
  echo "--> 正在合并 files/ 文件覆盖层..."
  mkdir -p files
  cp -a "$GITHUB_WORKSPACE/files/"* files/ 2>/dev/null || true
  chmod 0755 files/usr/libexec/package-manager-call files/etc/uci-defaults/* 2>/dev/null || true
fi

# 7.1 概览「端口状态」显示协商速率
#     上游 29_ports.js 仅在 speed > 0 且 duplex 已知时才显示速率；部分网卡
#     /sys/class/net/<if>/duplex 为 unknown 或缺失，导致卡片只显示「已连接」。
#     放宽为 speed > 0 即显示协商速率，双工仅在已知时附加 (H) 标记与提示。
echo "--> 正在注入端口状态协商速率显示补丁..."
port_status_js=$(find feeds/ package/ -type f -path "*/luci-mod-status/htdocs/luci-static/resources/view/status/include/29_ports.js" 2>/dev/null | head -n 1)
if [ -z "$port_status_js" ] || [ ! -f "$port_status_js" ]; then
  echo "[ERROR] 未找到 LuCI 端口状态视图 (luci-mod-status/.../29_ports.js)" >&2
  exit 1
fi
python3 - "$port_status_js" <<'PY'
import sys

path = sys.argv[1]
with open(path, 'r', encoding='utf-8') as f:
    text = f.read()

old_cond = "if ((speed > 0) && duplex) {"
new_cond = "if (speed > 0) {"
old_title = "E('span', { 'title': _('Speed: %d Mbit/s, Duplex: %s').format(speed, duplex) })"
new_title = "E('span', { 'title': _('Speed: %d Mbit/s, Duplex: %s').format(speed, duplex || _('unknown')) })"

if old_cond in text:
    text = text.replace(old_cond, new_cond, 1)
if old_title in text:
    text = text.replace(old_title, new_title, 1)

if new_cond not in text or new_title not in text:
    sys.stderr.write("[ERROR] 端口状态补丁未命中: 上游 29_ports.js 结构已变化\n")
    sys.exit(1)

with open(path, 'w', encoding='utf-8') as f:
    f.write(text)

print(f"[OK] 端口状态协商速率补丁已生效: {path}")
PY

# 8. 动态从 feeds 提取原版 luci-mod-system.json，剔除 plugins 并写入 files/ 覆盖层
orig_mod_json=$(find feeds/ -type f -path "*/luci-mod-system/root/usr/share/luci/menu.d/luci-mod-system.json" 2>/dev/null | head -n 1)
if [ -n "$orig_mod_json" ] && [ -f "$orig_mod_json" ]; then
  echo "--> 动态生成 files/ 纯净系统菜单 (移除插件，保留软件包)..."
  mkdir -p files/usr/share/luci/menu.d/
  python3 -c "
import json, sys
src = sys.argv[1]
dst = sys.argv[2]
try:
    with open(src, 'r', encoding='utf-8') as f:
        data = json.load(f)
    if 'admin/system/plugins' in data:
        del data['admin/system/plugins']
    output = json.dumps(data, indent=4, ensure_ascii=False)
    with open(dst, 'w', encoding='utf-8') as f:
        f.write(output)
except Exception as e:
    print(f'[WARN] 生成 files/luci-mod-system.json 告警: {e}', file=sys.stderr)
" "$orig_mod_json" "files/usr/share/luci/menu.d/luci-mod-system.json" || true
fi

# 9. 预置 OpenClash Meta (mihomo) 内核，避免首次使用时需要先翻墙才能下载内核
#    使用 amd64-v1 通用版，兼容所有 x86_64 CPU；下载失败仅告警，可在 OpenClash 面板中在线更新内核
if grep -q "^CONFIG_PACKAGE_luci-app-openclash=y" .config; then
  echo "--> 正在预置 OpenClash Meta 内核 (clash-linux-amd64-v1)..."
  oc_core_url="https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-amd64-v1.tar.gz"
  oc_tmp=$(mktemp -d)
  if curl -fL --retry 3 --connect-timeout 20 -o "$oc_tmp/core.tar.gz" "$oc_core_url" \
     && tar -xzf "$oc_tmp/core.tar.gz" -C "$oc_tmp" \
     && [ -f "$oc_tmp/clash" ]; then
    mkdir -p files/etc/openclash/core
    install -m 0755 "$oc_tmp/clash" files/etc/openclash/core/clash_meta
    echo "    [+] 已写入 files/etc/openclash/core/clash_meta"
  else
    echo "[WARN] OpenClash Meta 内核下载失败，固件仍可正常编译；请开机后在 OpenClash 面板中更新内核" >&2
  fi
  rm -rf "$oc_tmp"
fi

# 10. 服务子菜单排序 (按 10 步进递增)
echo "--> 正在重构服务子菜单顺序 (步进 10)..."

package_selected() {
  grep -Eq "^CONFIG_PACKAGE_$1=[ym]$" .config
}

update_json_order() {
  local config_symbol="$1"
  local pkg_pattern="$2"
  local json_name="$3"
  local menu_key="$4"
  local order_val="$5"
  local rename_title="$6"
  local found=0
  local updated=0

  if ! package_selected "$config_symbol"; then
    return 0
  fi

  while IFS= read -r -d '' file; do
    [ -f "$file" ] || continue
    found=1

    python3 -c "
import json, sys

path = sys.argv[1]
target_key = sys.argv[2]
order = int(sys.argv[3])
rename = sys.argv[4] if len(sys.argv) > 4 and sys.argv[4] != '' else None

with open(path, 'r', encoding='utf-8') as f:
    data = json.load(f)

matched_keys = [
    k for k, v in data.items()
    if isinstance(v, dict) and k == target_key
]
if not matched_keys:
    raise SystemExit(f'[ERROR] 菜单键未命中: {target_key} in {path}')

for k in matched_keys:
    data[k]['order'] = order
    if rename:
        data[k]['title'] = rename

with open(path, 'w', encoding='utf-8') as f:
    json.dump(data, f, indent=4, ensure_ascii=False)

with open(path, 'r', encoding='utf-8') as f:
    verify = json.load(f)

for k in matched_keys:
    if verify.get(k, {}).get('order') != order:
        raise SystemExit(f'[ERROR] 菜单排序断言失败: {k} order != {order} in {path}')
    if rename and verify.get(k, {}).get('title') != rename:
        raise SystemExit(f'[ERROR] 菜单标题断言失败: {k} title != {rename} in {path}')

print(f'[OK] 菜单排序已生效: {path} -> {matched_keys} (order={order})')
" "$file" "$menu_key" "$order_val" "$rename_title"
    updated=1

  done < <(find package/ feeds/ -type f -path "$pkg_pattern/root/usr/share/luci/menu.d/$json_name" -print0 2>/dev/null)

  if [ "$found" -eq 0 ] || [ "$updated" -eq 0 ]; then
    echo "[ERROR] 未找到或未更新菜单文件: $config_symbol ($pkg_pattern/.../$json_name -> $menu_key)" >&2
    exit 1
  fi
}

# --- 1. tailscale (order: 10) ---
update_json_order "luci-app-tailscale-community" "*luci-app-tailscale-community*" "luci-app-tailscale-community.json" "admin/services/tailscale" 10 ""

# --- 2. upnp (order: 20) ---
update_json_order "luci-app-upnp" "*luci-app-upnp*" "luci-app-upnp.json" "admin/services/upnp" 20 ""

# --- 3. dockerman (order: 30 & 统一显示名为 Docker) ---
update_json_order "luci-app-dockerman" "*luci-app-dockerman*" "luci-app-dockerman.json" "admin/services/dockerman" 30 "Docker"
if package_selected "luci-app-dockerman"; then
  find package/ feeds/ -type f -path "*luci-app-dockerman*" -name "*.po" \
    -exec sed -i 's|msgstr "Dockerman JS"|msgstr "Docker"|g; s|msgstr "Dockerman"|msgstr "Docker"|g' {} + 2>/dev/null || true
fi

# 11. JSON 语法自检门禁
echo "--> 正在执行 JSON 语法自检门禁..."
python3 -c "
import json, os, sys

invalid = []
for root_dir in ['package', 'feeds', 'files']:
    if not os.path.exists(root_dir):
        continue
    for root, _, files in os.walk(root_dir):
        for f in files:
            if f.endswith('.json') and 'menu.d' in root:
                p = os.path.join(root, f)
                try:
                    with open(p, 'r', encoding='utf-8') as fp:
                        json.load(fp)
                except Exception as err:
                    invalid.append(f'{p}: {err}')

if invalid:
    for item in invalid:
        print(f'[ERROR] JSON 语法校验失败: {item}', file=sys.stderr)
    print('[ERROR] 发现损坏的 LuCI 菜单文件，已停止编译。', file=sys.stderr)
    raise SystemExit(1)
else:
    print('[OK] 所有 LuCI 菜单 JSON 格式严格通过校验！')
"
echo "--> DIY Part 2 执行成功！"
