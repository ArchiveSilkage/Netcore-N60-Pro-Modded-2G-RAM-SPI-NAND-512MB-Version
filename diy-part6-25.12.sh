#!/bin/bash
set -e
#
# File name: diy-part6-25.12.sh
# Description: DIY script for chasey-dev/immortalwrt-mt798x-rebase (25.12)
#              Runs after feeds install, before defconfig.
#
# 适用于磊科 N60 Pro 硬改机：2GB RAM + 512MB SPI NAND（W25N04KV，WildEdition U-Boot）
#

OPENWRT_DIR="${OPENWRT_DIR:-$PWD}"
[ -f "$OPENWRT_DIR/Makefile" ] && [ -f "$OPENWRT_DIR/scripts/package-metadata.pl" ] \
	|| { echo "ERROR: invalid OpenWrt source directory: $OPENWRT_DIR"; exit 1; }
cd -- "$OPENWRT_DIR"

DTS=target/linux/mediatek/dts/mt7986a-netcore-n60-pro.dts
WRAPPER_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PATCH_DIR="$WRAPPER_DIR/patches/chasey-25.12"

if git apply --check "$PATCH_DIR/001-package-metadata-drop-self-rank.patch"; then
	git apply "$PATCH_DIR/001-package-metadata-drop-self-rank.patch"
elif git apply --reverse --check "$PATCH_DIR/001-package-metadata-drop-self-rank.patch"; then
	echo 'INFO: package metadata fix already applied'
else
	echo 'ERROR: package metadata patch failed or has conflicts'; exit 1
fi
if git -C feeds/nikki apply --check "$PATCH_DIR/002-nikki-mihomo-alpha-drop-reverse-conflict.patch"; then
	git -C feeds/nikki apply "$PATCH_DIR/002-nikki-mihomo-alpha-drop-reverse-conflict.patch"
elif git -C feeds/nikki apply --reverse --check "$PATCH_DIR/002-nikki-mihomo-alpha-drop-reverse-conflict.patch"; then
	echo 'INFO: Nikki conflict fix already applied'
else
	echo 'ERROR: Nikki conflict patch failed or has conflicts'; exit 1
fi

WEECHAT_MAKEFILE=feeds/packages/net/weechat/Makefile
grep -q '^  CONFLICTS:=weechat-full$' "$WEECHAT_MAKEFILE" \
	|| { echo 'ERROR: weechat minimal variant must conflict with full'; exit 1; }
if grep -q '^  CONFLICTS:=weechat-minimal$' "$WEECHAT_MAKEFILE"; then
	echo 'ERROR: weechat full variant must not declare reverse conflict'; exit 1
fi

# 硬改 DTS 适配：
# 1) 内存 512MB -> 2GB
# 2) ubi 分区扩到 0x1fa80000（506.5MB，填满 512MB 闪存，
#    与现役 6.6 固件的 mtd 分区表及 fork 里 b1ef7fa8 的改法一致）
sed -i 's/reg = <0 0x40000000 0 0x20000000>;/reg = <0 0x40000000 0 0x80000000>;/' $DTS
sed -i 's/reg = <0x0580000 0x7a80000>;/reg = <0x0580000 0x1fa80000>;/' $DTS
grep -q 'reg = <0 0x40000000 0 0x80000000>;' $DTS || { echo 'ERROR: memory hardmod patch failed'; exit 1; }
grep -q 'reg = <0x0580000 0x1fa80000>;' $DTS || { echo 'ERROR: ubi hardmod patch failed'; exit 1; }

# 当前配置只构建 netcore_n60-pro（FIT/ubootmod）硬改布局；
# netcore_n60-pro-mtkuboot 使用原厂 MTK U-Boot 和 114.5MiB UBI，不在此脚本中切换。

# luci-app-cpu-status：chasey 树与全部 feeds 均无此包（唯一上游 gSpotx2f，支持 25.12），
# 克隆进树；不放入共享的 diy-part1.sh，避免与 6.6 管线的 padavanonly 内置版重名冲突
if [ -e package/luci-app-cpu-status ]; then
	[ -f package/luci-app-cpu-status/Makefile ] || { echo 'ERROR: invalid luci-app-cpu-status directory'; exit 1; }
	echo 'INFO: luci-app-cpu-status already present'
else
	git clone --depth 1 https://github.com/gSpotx2f/luci-app-cpu-status package/luci-app-cpu-status \
		|| { echo 'ERROR: clone luci-app-cpu-status failed'; exit 1; }
fi

# iStore：不走 feed（索引机制在本树静默丢弃 luci-app-store，见 run#5-#7 取证），
# 直接克隆入树；GNU tar 仅使用 packages feed，消除同名路径覆盖。
ISTORE_TMP="$(mktemp -d)"
trap 'rm -rf -- "$ISTORE_TMP"' EXIT
git clone --depth 1 https://github.com/istoreos/istore "$ISTORE_TMP" \
	|| { echo 'ERROR: clone istore failed'; exit 1; }
for d in luci-app-store luci-lib-taskd luci-lib-xterm taskd; do
	if [ -d "$ISTORE_TMP/luci/$d" ]; then
		cp -r "$ISTORE_TMP/luci/$d" package/
	elif [ -d "$ISTORE_TMP/$d" ]; then
		cp -r "$ISTORE_TMP/$d" package/
	else
		echo "ERROR: istore component $d not found"; exit 1
	fi
done
grep -q ' +tar' package/luci-app-store/Makefile \
	|| { echo 'ERROR: iStore GNU tar dependency missing'; exit 1; }
[ -f package/feeds/packages/tar/Makefile ] || { echo 'ERROR: GNU tar feed provider missing'; exit 1; }
[ ! -e package/tar ] || { echo 'ERROR: unexpected local GNU tar provider'; exit 1; }

# SanDisk CZ80 (0781:5580) 诊断结论（2026-11-07）：设备以 BOT(usb-storage) 正常绑定并挂载，
# 无 UAS 兼容问题，无需烘焙 usb-storage.quirks；旧固件"不识别"系缺 kmod-fs-exfat（config 已补）。

# 默认 LAN IP 改为 192.168.6.1（含 DHCP 起始段 192.168.6.100）
sed -i 's/192\.168\.1\.1/192.168.6.1/g' package/base-files/files/bin/config_generate
grep -q '192\.168\.6\.1' package/base-files/files/bin/config_generate \
	|| { echo 'ERROR: LAN address adaptation failed'; exit 1; }

# ⚠️ USB3 SS 链路问题——现状与教训（2026-11-08，run#8/#9 实测）：
# 该板 SS 链路硬件级薄弱：SS 训练（LFPS）能通过但所有控制传输超时
# （error -62/-71），任何 USB3.0 设备都无法枚举；USB2.0 设备正常。
# 6.6 内核会自动回落 HS 总线（CZ80 在旧固件以 480M 工作），6.12 不回落。
# 尝试过的修复（run#9）：板级 dts 覆盖 &ssusb 的 phys 去掉 u3port0 →
# xhci-mtk probe 以 error -110 (ETIMEDOUT) 失败，USB 全灭——U3 PHY 的
# session 是 xhci 初始化序列的隐含依赖，仅从 phys 列表移除引用不可行。
# 结论：USB3 设备在 6.12 上暂不可用（需驱动级 SS 禁用补丁或上游修复），
# USB2 设备不受影响。恢复原始 3-phy phys 配置。

# AdGuardHome luci 更新脚本适配 25.12（apk 时代无 opkg，实测报错 line 121）：
# 1) 架构判定改用 uname -m（aarch64 -> arm64 分支脚本自带）
AGH_SH=package/luci-app-adguardhome/root/usr/share/AdGuardHome/update_core.sh
[ -f "$AGH_SH" ] || { echo 'ERROR: AdGuardHome update_core.sh missing'; exit 1; }
sed -i '/opkg info kernel/c\Archt="$(uname -m)"' "$AGH_SH"
# 2) 可选 upx 压缩路径里的 xz 自举 opkg 改 apk（默认不启用 upx，不影响主流程）
sed -i '/opkg install xz/c\ \twhich xz || apk add xz || (echo "xz download fail" \&\& EXIT 1)' "$AGH_SH"
arch_count="$(grep -c 'Archt="$(uname -m)"' "$AGH_SH" || true)"
[ "$arch_count" -eq 2 ] || { echo 'ERROR: AdGuardHome architecture adaptation failed'; exit 1; }
if grep -q 'opkg info kernel' "$AGH_SH"; then
	echo 'ERROR: legacy opkg architecture detection remains'; exit 1
fi
grep -q 'apk add xz' "$AGH_SH" || { echo 'ERROR: AdGuardHome xz/apk adaptation failed'; exit 1; }

# IPv6 扩展前缀方案调优（ISP 仅下发 /64 无 PD，RFC 7278）：
# 1) 关闭 WAN6 源过滤——sourcefilter=1（默认）会把默认路由按源地址复制成
#    带 from 约束的路由（metric 384/640 = RA 优先级换算值），实测压过 LAN 侧
#    任何 metric 的路由（Linux v6 FIB 对源约束路由的优先处理），导致下游
#    /64 内互访被扔给上游网关。关闭后合并为一条普通默认路由，metric 语义恢复。
# 2) LAN 侧 ra_default=1——规避 odhcpd #388（源特定默认路由被判"无默认路由"
#    导致 LAN RA lifetime=0），保证下游始终有 v6 网关。
# 3) wan6 master + 两端 NDP relay——RFC 7278 要求的 NDP 代理，保上游回程可达
#    （与 LAN server 模式共存，odhcpd 三服务彼此独立）。
# 以上全部来自实测 + odhcpd #388/#23246/openwrt wiki 取证（2026-11-08）。
UD=files/etc/uci-defaults
mkdir -p $UD
cat > $UD/99-n60pro-ipv6 <<'EOF'
#!/bin/sh
set -e
# N60 Pro: IPv6 extendprefix tuning (sourcefilter / ra_default / NDP relay)
uci -q set network.wan6.sourcefilter='0'
uci -q commit network
if ! uci -q get dhcp.wan6 >/dev/null 2>&1; then
	_sec="$(uci -q add dhcp dhcp)" || exit 1
	[ -n "$_sec" ] || exit 1
	uci -q rename "dhcp.$_sec=wan6" || exit 1
fi
[ "$(uci -q get dhcp.wan6)" = 'dhcp' ] || exit 1
uci -q set dhcp.wan6.master='1'
uci -q set dhcp.wan6.ndp='relay'
uci -q set dhcp.lan.ra_default='1'
uci -q set dhcp.lan.ndp='relay'
uci -q commit dhcp
exit 0
EOF

# IPTV 组播防火墙规则——原实现失效，2026-11-15 实机取证后重写：
# 旧写法 `cat >> package/network/config/firewall/files/firewall.config` 改的是 **fw3（firewall）包**
# 的默认配置；25.12 实际用 firewall4，它的 /etc/config/firewall 来自 firewall4 源码仓的 root/
# （firewall4/Makefile: $(CP) -a $(PKG_BUILD_DIR)/root/*），package/ 下没有可注入的 files/。
# 后果：旧 append 写进了文件但**永不安装** → 构建零报错、设备上零规则（run#10 实测 nft 中
# 224.0.0.0/4 计数为 0、/rom/etc/config/firewall 无这两条）。与 feed 丢符号同属"静默失败"。
# 改为 uci-defaults 首启注入（与 99-n60pro-ipv6 同模式）：走 UCI 语义，与 fw3/fw4 无关，且幂等。
cat > $UD/92-n60pro-iptv <<'EOF'
#!/bin/sh
set -e
# N60 Pro: IPTV multicast firewall rules (igmpproxy forward + udpxy/msd_lite input)
# 仅在 IPTV 组件存在时注入 —— 否则留下的是永远匹配不到流量的死规则 + 多余暴露面。
#   igmpproxy      -> Allow-UDP-igmpproxy：wan→lan 转发组播，给 LAN 里的机顶盒
#   udpxy/msd_lite -> Allow-UDP-udpxy：放行发给路由器自身的组播，转 HTTP 给手机/PC
[ -x /usr/sbin/igmpproxy ] || [ -x /usr/bin/udpxy ] || [ -x /usr/bin/msd_lite ] || exit 0

# IPTV 若走独立 VLAN 接口（常见如 eth1.45 单独成 zone），把这里改成对应 zone 名；
# 前提是该 zone 已存在（uci show firewall | grep zone）。
IPTV_SRC='wan'

have_rule() { uci -q show firewall | grep -q "\.name='$1'"; }

# 新增一条 firewall rule。用 uci add 返回的段名而非 @rule[-1]：
# 若 add 失败，@rule[-1] 会指向**原有最后一条规则**并被改坏。
add_rule() {
	_name="$1"; shift
	have_rule "$_name" && return 0
	_sec="$(uci -q add firewall rule)" || return 1
	[ -n "$_sec" ] || return 1
	uci -q set "firewall.$_sec.name=$_name" || return 1
	for _kv in "$@"; do
		uci -q set "firewall.$_sec.${_kv%%=*}=${_kv#*=}" || return 1
	done
}

if [ -x /usr/sbin/igmpproxy ]; then
	add_rule 'Allow-UDP-igmpproxy' target='ACCEPT' src="$IPTV_SRC" dest='lan' \
		dest_ip='224.0.0.0/4' proto='udp' family='ipv4' || exit 1
fi

if [ -x /usr/bin/udpxy ] || [ -x /usr/bin/msd_lite ]; then
	add_rule 'Allow-UDP-udpxy' target='ACCEPT' src="$IPTV_SRC" \
		dest_ip='224.0.0.0/4' proto='udp' family='ipv4' || exit 1
fi

uci -q commit firewall || exit 1
exit 0
EOF
for f in "$UD/99-n60pro-ipv6" "$UD/92-n60pro-iptv"; do
	[ -s "$f" ] || { echo "ERROR: $f missing or empty"; exit 1; }
	sh -n "$f" || exit 1
done
