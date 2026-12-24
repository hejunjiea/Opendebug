export THEOS_DEVICE_IP = 192.168.180.14
export THEOS_PACKAGE_SCHEME = roothide
TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e

# macOS Finder metadata must never enter a rootless package (it has caused dpkg
# ownership conflicts with an unrelated package that also shipped /.DS_Store).
THEOS_RSYNC_EXCLUDES += _MTN .git .svn .DS_Store ._*

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ODebug

ODebug_FILES = src/Tweak.xm \
               src/TANDebugConsole.m \
               src/TANSettingsImageEvidence.m \
               src/TANWindowStateEvidence.m \
               src/TANReverseEvidence.m \
               src/TANDebugVCDump.m \
               src/ODHIDManager.m \
               src/ODScreenManager.m \
               src/TANFunctionTrace.m \
               src/TANFunctionTraceArm64.S \
               src/TANHookConsole.m \
               src/TANReconIndex.m \
               src/TANSafeMode.m

ODebug_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unguarded-availability-new
ODebug_FRAMEWORKS = UIKit CoreGraphics
ODebug_LDFLAGS += -undefined dynamic_lookup $(THEOS)/vendor/lib/iphone/roothide/libsubstrate.tbd

include $(THEOS_MAKE_PATH)/tweak.mk

# 常驻调试服务（LaunchDaemon，root）：安全模式下插件内控制台必然消失，
# 这个服务从进程外工作，所以安全模式下照旧可用（保命通道 + root 调试 + 后续注入器）。
TOOL_NAME = odebugd odebug_rescue_launcher
odebugd_FILES = src/odebugd.m src/ODLayoutRescue.m src/ODRescueTransactions.m
odebugd_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unguarded-availability-new
odebugd_FRAMEWORKS = Foundation
odebugd_INSTALL_PATH = /usr/bin
# LaunchDaemon 默认在沙盒里 ⇒ 没有 task_for_pid / 列进程 / 读 jbroot 的权限。
# 这套 entitlement 从真机 /usr/sbin/frida-server.ent 里挑了最小集合（见文件内注释）。
odebugd_CODESIGN_FLAGS = -Slayout/usr/share/odebugd/odebugd.ent

# 早期 LaunchDaemon 不能依赖 plist 里的 /bin/sh（iOS 真实根视图没有它）。
# 原生 launcher 自己扫描当前 .jbroot-*，再用其中的 shell 执行 rescue 脚本。
odebug_rescue_launcher_FILES = src/odebug_rescue_launcher.c
odebug_rescue_launcher_INSTALL_PATH = /usr/libexec
odebug_rescue_launcher_CODESIGN_FLAGS = -Slayout/usr/share/odebugd/odebug-rescue.ent

include $(THEOS_MAKE_PATH)/tool.mk

SUBPROJECTS += Settings

include $(THEOS_MAKE_PATH)/aggregate.mk

after-stage::
	find "$(THEOS_STAGING_DIR)" -name .DS_Store -type f -delete

after-package::
	python3 tools/finalize_deb_control.py

after-install::
	install.exec "killall -9 SpringBoard"
