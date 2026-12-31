#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

if [ -n "${GITHUB_WORKSPACE:-}" ] && [ -d "$GITHUB_WORKSPACE/wrt/package" ]; then
	PACKAGE_PATH="$GITHUB_WORKSPACE/wrt/package"
	FEEDS_PATH="$GITHUB_WORKSPACE/wrt/feeds"
	OTHER_PATH="$GITHUB_WORKSPACE/Others"
else
	PACKAGE_PATH="./package"
	FEEDS_PATH="./feeds"
	OTHER_PATH="$(pwd)/Others"
fi

#解决wan口地址与lan口冲突
HOTPLUG_IFACE_DIR="$GITHUB_WORKSPACE/wrt/files/etc/hotplug.d/iface"
mkdir -p "$HOTPLUG_IFACE_DIR"
if [ -f "$OTHER_PATH/90-autolanip" ]; then
	echo " "
	if cp -f "$OTHER_PATH/90-autolanip" "$HOTPLUG_IFACE_DIR/90-autolanip" && chmod +x "$HOTPLUG_IFACE_DIR/90-autolanip"; then
		echo "autolanip has been added!"
	else
		echo "autolanip add failed; continuing!"
	fi
fi

#删除ddnsto菜单栏一级菜单DDNSTO（Dev）
DDNSTO_DIR="$(find "$PACKAGE_PATH" -maxdepth 1 -type d -name '*luci-app-ddnsto*' -print -quit)"
if [ -n "$DDNSTO_DIR" ]; then
	echo " "
	DDNSTO_LUA="$(find "$DDNSTO_DIR" -type f -name 'ddnsto.lua' -print -quit)"
	if [ -n "$DDNSTO_LUA" ]; then
		if sed -i '/entry({"admin", "ddnsto_dev"},/d; /^function action_ddnsto_dev()/,/^end$/d' "$DDNSTO_LUA"; then
			echo "ddnsto(Dev) has been removed!"
		else
			echo "ddnsto(Dev) remove failed; continuing!"
		fi
	else
		echo "ddnsto lua not found; continuing!"
	fi
fi

#修补命令统一入口：FIX <名称> <守卫目录> <命令...>
#守卫目录不存在时直接跳过，保证在 bash -e 下不中断
FIX() {
	local NAME=$1
	local GUARD=$2
	shift 2

	[ -d "$GUARD" ] || [ -f "$GUARD" ] || return 0

	echo " "
	if "$@"; then
		echo "$NAME has been fixed!"
	else
		echo "$NAME fix failed; continuing!"
	fi
}

#关闭GnuTLS的TPM2自动探测，避免引入未声明的TSS2依赖
GNUTLS_FILE="$FEEDS_PATH/packages/libs/gnutls/Makefile"
FIX "gnutls" "$GNUTLS_FILE" sed -i '/package.mk/a CONFIGURE_ARGS += --without-tpm2' "$GNUTLS_FILE"

#修改argon主题字体和颜色
ARGON_FILE="$PACKAGE_PATH/luci-theme-argon/luci-app-argon-config/root/etc/config/argon"
FIX "theme-argon" "$ARGON_FILE" sed -i "s/primary '.*'/primary '#31a1a1'/g; s/'0.2'/'0.5'/g; s/'none'/'bing'/g; s/'600'/'normal'/g" "$ARGON_FILE"

#修改aurora菜单式样
AURORA_PATH="$PACKAGE_PATH/luci-app-aurora-config/root/usr/share/aurora"
FIX "theme-aurora" "$AURORA_PATH" find "$AURORA_PATH" -type f -name '*.template' -exec sed -i \
	"s/nav_type '.*'/nav_type 'dropdown'/g; s/struct_radius_base '.*'/struct_radius_base '0.125rem'/g" {} +

#修改natmapt菜单位置
NATMAPT_FILE="$PACKAGE_PATH/luci-app-natmapt/root/usr/share/luci/menu.d/luci-app-natmap.json"
FIX "natmapt" "$NATMAPT_FILE" sed -i "s/network/services/g" "$NATMAPT_FILE"

# SDK 已提供 ndisc6 时，移除 QModem 内重复定义的副本。
if [ -d "$PACKAGE_PATH/mtk/applications/ndisc" ]; then
	FIX "qmodem-ndisc" "$PACKAGE_PATH/QModem/application/ndisc6" rm -rf \
		"$PACKAGE_PATH/QModem/application/ndisc6"
fi

# 保留 meta 一侧的冲突声明，避免双向 CONFLICTS 形成 Kconfig 循环。
FIX "mihomo-conflicts" "$PACKAGE_PATH/OpenWrt-nikki/mihomo-alpha" sed -i \
	'/^  CONFLICTS:=mihomo-meta$/d' "$PACKAGE_PATH/OpenWrt-nikki/mihomo-alpha/Makefile"

# 避免新版 WeeChat 虚拟依赖生成 Kconfig 自循环。
if grep -q '^define Package/weechat-minimal$' "$FEEDS_PATH/packages/net/weechat/Makefile"; then
	FIX "weechat-dependency" "$FEEDS_PATH/luci/applications/luci-app-weechat" sed -i \
		's/ +weechat / +!PACKAGE_weechat-full:weechat-minimal +PACKAGE_weechat-full:weechat-full /g' \
		"$FEEDS_PATH/luci/applications/luci-app-weechat/Makefile"
fi

#精简 sing-box 编译参数：
#1. 去掉不必要的 tags：with_gvisor、with_wireguard、with_acme、with_clash_api、with_dhcp
#   v1.14 的 Tailscale 依赖 with_gvisor，因此同步去掉 with_tailscale 以免编译失败
#2. GO_PKG_LDFLAGS 增加 -s -w 剥离调试信息
#3. Build/Compile 增加 -trimpath 去除本地编译路径
PATCH_SINGBOX_MAKEFILE() {
	local MK=$1 TMP
	TMP="$(mktemp)"
	awk '
	BEGIN { skip = 0; in_bc = 0; added_bc = 0; added_ld = 0 }
	{
		if (in_bc) {
			if ($0 ~ /^endef[[:space:]]*$/) in_bc = 0
			next
		}
		if ($0 ~ /^define Build\/Compile[[:space:]]*$/) { in_bc = 1; next }

		if ($0 ~ /^[[:space:]]*config SING_BOX_(TINY_)?BUILD_(ACME|CLASH_API|DHCP|GVISOR|TAILSCALE|WIREGUARD)[[:space:]]*$/) {
			skip = 1
			next
		}
		if (skip) {
			if ($0 ~ /^[[:space:]]*$/) {
				skip = 0
				print
				next
			}
			if ($0 !~ /^[[:space:]]*endif[[:space:]]*$/ && $0 !~ /^[[:space:]]*config[[:space:]]/) next
			skip = 0
		}

		if ($0 ~ /CONFIG_SING_BOX_(TINY_)?BUILD_(ACME|CLASH_API|DHCP|GVISOR|TAILSCALE|WIREGUARD)/) next
		if ($0 ~ /^GO_PKG_LDFLAGS[[:space:]]*[:+?]*=/) next

		if ($0 ~ /^GO_PKG_TAGS:=/) {
			gsub(/with_(acme|clash_api|dhcp|gvisor|tailscale|wireguard),?/, "")
			gsub(/,+/, ",")
			sub(/,$/, "")
		}

		gsub(/\+SING_BOX_BUILD_GVISOR:kmod-tun/, "+kmod-tun")

		if (index($0, "$(eval $(call BuildPackage,sing-box))") == 1 && !added_bc) {
			print "define Build/Compile"
			print "\t$(call GoPackage/Build/Compile,-trimpath)"
			print "endef"
			print ""
			added_bc = 1
		}
		print
		if ($0 ~ /^GO_PKG_BUILD_PKG:/ && !added_ld) {
			print "GO_PKG_LDFLAGS:=-s -w"
			added_ld = 1
		}
	}' "$MK" > "$TMP" || { rm -f "$TMP"; return 1; }
	mv -f "$TMP" "$MK"
}

SINGBOX_MAKEFILES="$(find "$PACKAGE_PATH" "$FEEDS_PATH" -maxdepth 4 -type f -path '*/sing-box/Makefile' 2>/dev/null)"
if [ -n "$SINGBOX_MAKEFILES" ]; then
	echo " "
	while IFS= read -r SINGBOX_MAKEFILE; do
		[ -n "$SINGBOX_MAKEFILE" ] || continue
		if PATCH_SINGBOX_MAKEFILE "$SINGBOX_MAKEFILE"; then
			echo "sing-box Makefile has been optimized: $SINGBOX_MAKEFILE"
		else
			echo "sing-box Makefile optimization failed: $SINGBOX_MAKEFILE; continuing!"
		fi
	done <<< "$SINGBOX_MAKEFILES"
fi
