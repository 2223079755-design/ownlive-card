TARGET = iphone:clang:latest:14.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES =

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = OwnLiveCard
OwnLiveCard_FILES = Tweak.xm
OwnLiveCard_FRAMEWORKS = UIKit Foundation Security
OwnLiveCard_CFLAGS = -fobjc-arc -Wno-unused-function

include $(THEOS_MAKE_PATH)/tweak.mk
