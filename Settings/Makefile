TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = OpenDebugSettings

OpenDebugSettings_FILES = ODSettingsRootController.m \
                          ODSettingsCapabilitiesController.m \
                          ODSettingsTokenController.m \
                          ODSettingsHelpController.m \
                          ODSettingsCells.m \
                          ODSettingsMCPController.m \
                          ODSettingsLogsController.m \
                          ODSettingsLogClient.m \
                          ODSettingsLocalization.m \
                          ODSettingsStatus.m \
                          ../src/shared/ODPreferences.m \
                          ../src/shared/ODStatusSnapshot.m \
                          Vendor/AltList/TANOpenDebugAltListController.m \
                          Vendor/AltList/ATLApplicationListControllerBase.m \
                          Vendor/AltList/ATLApplicationListMultiSelectionController.m \
                          Vendor/AltList/ATLApplicationListSelectionController.m \
                          Vendor/AltList/ATLApplicationListSubcontroller.m \
                          Vendor/AltList/ATLApplicationListSubcontrollerController.m \
                          Vendor/AltList/ATLApplicationSection.m \
                          Vendor/AltList/ATLApplicationSelectionCell.m \
                          Vendor/AltList/ATLApplicationSubtitleCell.m \
                          Vendor/AltList/ATLApplicationSubtitleSwitchCell.m \
                          Vendor/AltList/LSApplicationProxy+AltList.m \
                          Vendor/AltList/PSSpecifier+AltList.m

OpenDebugSettings_FRAMEWORKS = UIKit CoreGraphics
OpenDebugSettings_RESOURCES = $(wildcard Resources/*.plist)
OpenDebugSettings_INSTALL_PATH = /Library/PreferenceBundles
OpenDebugSettings_CFLAGS = -fobjc-arc -fmodules-cache-path=$(THEOS_PROJECT_DIR)/.theos/module-cache -I../src/shared -IVendor/AltList
OpenDebugSettings_LDFLAGS += -undefined dynamic_lookup

internal-stage::
	$(ECHO_NOTHING)mkdir -p $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences$(ECHO_END)
	$(ECHO_NOTHING)cp Resources/OpenDebugSettings.plist $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/OpenDebugSettings.plist$(ECHO_END)

after-stage::
	rm -f "$(THEOS_STAGING_DIR)/Library/PreferenceBundles/OpenDebugSettings.bundle/Root.plist"
	cp -R Resources/*.lproj "$(THEOS_STAGING_DIR)/Library/PreferenceBundles/OpenDebugSettings.bundle/"

include $(THEOS_MAKE_PATH)/bundle.mk
