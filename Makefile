export THEOS_PACKAGE_SCHEME = rootless

TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = DynamicIsland

DynamicIsland_FILES = Tweak.m
DynamicIsland_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
DynamicIsland_FRAMEWORKS = UIKit Foundation CallKit
DynamicIsland_LIBRARIES = substrate

include $(THEOS_MAKE_PATH)/tweak.mk
