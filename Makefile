export THEOS_PACKAGE_SCHEME = roothide
TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e

# macOS Finder metadata must never enter a rootless package (it has caused dpkg
# ownership conflicts with an unrelated package that also shipped /.DS_Store).
THEOS_RSYNC_EXCLUDES += _MTN .git .svn .DS_Store ._*

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ODebug

# 位置即归属：src/plugin/ 进入插件，src/daemon/ 进入后台管家，
# src/shared/ 两边共用。新增功能文件放进对应目录就自动参与编译。
ODebug_FILES = $(wildcard src/shared/*.m) \
               $(wildcard src/plugin/*.m) \
               $(wildcard src/plugin/*.xm) \
               $(wildcard src/plugin/*.S)

# clang 的模块缓存放在工程目录内，避免写到系统临时目录（构建环境可能只允许工作区写入）。
OD_COMMON_CFLAGS = -fmodules-cache-path=$(THEOS_PROJECT_DIR)/.theos/module-cache

ODebug_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unguarded-availability-new \
                -Isrc/shared -Isrc/plugin $(OD_COMMON_CFLAGS)
ODebug_FRAMEWORKS = UIKit CoreGraphics
ODebug_LDFLAGS += -undefined dynamic_lookup $(THEOS)/vendor/lib/iphone/roothide/libsubstrate.tbd

include $(THEOS_MAKE_PATH)/tweak.mk

# 常驻调试服务（LaunchDaemon，root）：安全模式下插件内控制台必然消失，
# 这个服务从进程外工作，所以安全模式下照旧可用（保命通道 + root 调试 + 后续注入器）。
TOOL_NAME = odebugd odebug_rescue_launcher
odebugd_FILES = $(wildcard src/shared/*.m) $(wildcard src/daemon/*.m)
odebugd_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unguarded-availability-new \
                 -Isrc/shared -Isrc/daemon $(OD_COMMON_CFLAGS)
odebugd_FRAMEWORKS = Foundation
odebugd_INSTALL_PATH = /usr/bin
# LaunchDaemon 默认在沙盒里 ⇒ 没有 task_for_pid / 列进程 / 读 jbroot 的权限。
# 这套 entitlement 从真机 /usr/sbin/frida-server.ent 里挑了最小集合（见文件内注释）。
odebugd_CODESIGN_FLAGS = -Slayout/usr/share/odebugd/odebugd.ent

# 早期 LaunchDaemon 不能依赖 plist 里的 /bin/sh（iOS 真实根视图没有它）。
# 原生 launcher 自己扫描当前 .jbroot-*，再用其中的 shell 执行 rescue 脚本。
odebug_rescue_launcher_FILES = $(wildcard src/rescue/*.c)
odebug_rescue_launcher_CFLAGS = $(OD_COMMON_CFLAGS)
odebug_rescue_launcher_INSTALL_PATH = /usr/libexec
odebug_rescue_launcher_CODESIGN_FLAGS = -Slayout/usr/share/odebugd/odebug-rescue.ent

include $(THEOS_MAKE_PATH)/tool.mk

SUBPROJECTS += Settings

include $(THEOS_MAKE_PATH)/aggregate.mk

after-stage::
	"$(THEOS_PROJECT_DIR)/tools/stage_ocr_worker.sh" "$(THEOS_STAGING_DIR)"
	"$(THEOS_PROJECT_DIR)/tools/stage_logreader.sh" "$(THEOS_STAGING_DIR)"
	rm -f "$(THEOS_STAGING_DIR)/Library/PreferenceBundles/OpenDebugSettings.bundle/Root.plist"
	find "$(THEOS_STAGING_DIR)" -name .DS_Store -type f -delete

after-package::
	python3 tools/finalize_deb_control.py
