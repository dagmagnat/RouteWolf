# SPDX-License-Identifier: GPL-2.0-only
include $(TOPDIR)/rules.mk

PKG_NAME:=amneziawg-tools
PKG_VERSION:=3.1.20260812
PKG_RELEASE:=1
PKG_SOURCE_VERSION:=ee0f0a9aa34ff0a0da4b3433b9512781cfe02843
PKG_SOURCE:=amneziawg-tools-$(PKG_SOURCE_VERSION).tar.gz
PKG_SOURCE_URL:=https://codeload.github.com/amnezia-vpn/amneziawg-tools/tar.gz/$(PKG_SOURCE_VERSION)?
PKG_HASH:=22438f231d39ea27e4bdc69707ec3103357f3cecc9ad3eecba18a61e5b39c9b9
PKG_BUILD_DIR:=$(BUILD_DIR)/amneziawg-tools-$(PKG_SOURCE_VERSION)
PKG_LICENSE:=GPL-2.0-only AND Apache-2.0
PKG_LICENSE_FILES:=COPYING
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

MAKE_PATH:=src
MAKE_VARS+=PLATFORM=linux WITH_WGQUICK=no WITH_BASHCOMPLETION=no WITH_SYSTEMDUNITS=no

define Package/amneziawg-tools
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=VPN
  TITLE:=AmneziaWG control utility and netifd protocol
  URL:=https://github.com/amnezia-vpn/amneziawg-tools
  DEPENDS:=+kmod-amneziawg +!BUSYBOX_CONFIG_IP:ip +!BUSYBOX_CONFIG_FEATURE_IP_LINK:ip
endef

define Package/amneziawg-tools/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/lib/netifd/proto
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/src/wg $(1)/usr/bin/awg
	$(INSTALL_BIN) ./files/amneziawg_watchdog $(1)/usr/bin/amneziawg_watchdog
	$(INSTALL_BIN) ./files/amneziawg.sh $(1)/lib/netifd/proto/amneziawg.sh
endef

$(eval $(call BuildPackage,amneziawg-tools))
