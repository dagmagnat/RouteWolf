include $(TOPDIR)/rules.mk

PKG_NAME:=xray-core
PKG_VERSION:=26.11.9
PKG_RELEASE:=1
PKG_LICENSE:=MPL-2.0
PKG_LICENSE_FILES:=LICENSE
PKG_SOURCE:=xray-$(PKG_VERSION)-linux-mips32le.zip
PKG_SOURCE_URL:=https://github.com/XTLS/Xray-core/releases/download/v$(PKG_VERSION)
PKG_SOURCE_URL_FILE:=Xray-linux-mips32le.zip
PKG_HASH:=793dc40029283eb9ccead188b05abf0d34b64aab16ad1f6eadd204963a54837b

include $(INCLUDE_DIR)/package.mk

# The upstream Go executable is already stripped.
RSTRIP:=:

define Package/xray-core
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Xray core for the Xiaomi Mi Router 3
  URL:=https://github.com/XTLS/Xray-core
  DEPENDS:=@TARGET_ramips_mt7620 +ca-bundle +kmod-tun
endef

define Package/xray-core/description
  Xray with TUN support, using the upstream MIPS little-endian soft-float
  executable. Provides the core only. Runs when started by a VPN manager
  or with a user-supplied configuration.
endef

define Build/Prepare
	$(INSTALL_DIR) $(PKG_BUILD_DIR)
	unzip -oq $(DL_DIR)/$(PKG_SOURCE) xray_softfloat LICENSE -d $(PKG_BUILD_DIR)
endef

define Build/Configure
endef

define Build/Compile
endef

define Package/xray-core/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/usr/share/licenses/xray-core
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/xray_softfloat $(1)/usr/bin/xray
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/LICENSE $(1)/usr/share/licenses/xray-core/LICENSE
endef

$(eval $(call BuildPackage,xray-core))
