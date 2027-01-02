TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = rootless
INSTALL_TARGET_PROCESSES = SpringBoard
include $(THEOS)/makefiles/common.mk
TWEAK_NAME = DynamicIsland
DynamicIsland_FILES = Tweak.m
DynamicIsland_CFLAGS = -fobjc-arc
DynamicIsland_FRAMEWORKS = UIKit QuartzCore CoreGraphics
include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += dynamicislandprefs
include $(THEOS_MAKE_PATH)/aggregate.mk
