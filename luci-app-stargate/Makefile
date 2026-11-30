# SPDX-License-Identifier: GPL-3.0-or-later

include $(TOPDIR)/rules.mk

PKG_VERSION:=0.1.0
PKG_RELEASE:=1

LUCI_TITLE:=LuCI support for Stargate
LUCI_DEPENDS:=+luci-base +luci-compat +luci-lib-jsonc +luci-lib-ip +luci-lib-nixio +libuci-lua +rpcd +rpcd-mod-file +rpcd-mod-luci +sing-box +curl +resolveip +ip-full
LUCI_PKGARCH:=all

define Package/luci-app-stargate/conffiles
/etc/config/stargate
endef

define Package/luci-app-stargate/prerm
#!/bin/sh
if [ -z "$${IPKG_INSTROOT}" ]; then
	[ -x /etc/init.d/stargate-dedup ] && {
		/etc/init.d/stargate-dedup stop >/dev/null 2>&1 || true
		/etc/init.d/stargate-dedup disable >/dev/null 2>&1 || true
	}
	[ -x /etc/init.d/stargate-xray ] && {
		/etc/init.d/stargate-xray stop >/dev/null 2>&1 || true
		/etc/init.d/stargate-xray disable >/dev/null 2>&1 || true
	}
	[ -x /etc/init.d/stargate ] && {
		/etc/init.d/stargate stop >/dev/null 2>&1 || true
		/etc/init.d/stargate disable >/dev/null 2>&1 || true
	}
	[ -x /usr/share/stargate/stargate.sh ] && /usr/share/stargate/stargate.sh firewall-clean >/dev/null 2>&1 || true
fi
exit 0
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
