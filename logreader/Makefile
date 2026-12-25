export TARGET = iphone:clang:latest:13.0
# A separate arm64 executable runs on both arm64 and arm64e devices. No arm64e ABI mixing.
export ARCHS = arm64
export DEBUG = 0
include $(THEOS)/makefiles/common.mk
TOOL_NAME = odebug-logreader
odebug-logreader_FILES = main.m
odebug-logreader_CFLAGS = -fobjc-arc -fvisibility=hidden -fmodules-cache-path=$(THEOS_PROJECT_DIR)/.theos/module-cache
odebug-logreader_FRAMEWORKS = Foundation
# OSLogEventLiveStream lives in the private LoggingSupport framework; link weakly and
# dlopen at runtime so the binary loads even where the framework path differs.
odebug-logreader_LDFLAGS = -Wl,-U,_OBJC_CLASS_$$_OSLogEventLiveStream
# Fake-sign with com.apple.private.logging.stream so we can connect to diagnosticd.
odebug-logreader_CODESIGN_FLAGS = -Sentitlements.plist
odebug-logreader_INSTALL_PATH = /usr/bin
include $(THEOS_MAKE_PATH)/tool.mk
