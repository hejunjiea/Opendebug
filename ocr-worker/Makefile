export TARGET = iphone:clang:latest:13.0
# A separate arm64 executable runs on both arm64 and arm64e devices. No arm64e ABI mixing.
export ARCHS = arm64
export DEBUG = 0
include $(THEOS)/makefiles/common.mk
TOOL_NAME = odebug-ocr-worker
PADDLE_DEPS = ../third_party/paddleocr/runtime/ios
odebug-ocr-worker_FILES = main.mm PaddleOCR.mm VisionOCR.mm ../third_party/paddleocr/clipper/clipper.cpp
odebug-ocr-worker_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -fmodules-cache-path=$(THEOS_PROJECT_DIR)/.theos/module-cache -I$(PADDLE_DEPS)/include -I$(PADDLE_DEPS)/opencv/include/opencv4
odebug-ocr-worker_CCFLAGS = -std=c++17 -fexceptions -fcxx-exceptions
odebug-ocr-worker_FRAMEWORKS = Foundation CoreGraphics CoreVideo ImageIO Vision
odebug-ocr-worker_LIBRARIES = z
# Use ORT's combined static framework archive. A separately signed ORT dylib can
# be rejected by older rootful dyld/AMFI when spawned from SpringBoard (iOS 14).
# The runtime still lives only in this isolated worker, never in SpringBoard.
odebug-ocr-worker_LDFLAGS = $(PADDLE_DEPS)/lib/libonnxruntime.a $(PADDLE_DEPS)/opencv/lib/libopencv_imgproc.a $(PADDLE_DEPS)/opencv/lib/libopencv_core.a
odebug-ocr-worker_CODESIGN_FLAGS = -Sentitlements.plist
odebug-ocr-worker_INSTALL_PATH = /usr/libexec
include $(THEOS_MAKE_PATH)/tool.mk
