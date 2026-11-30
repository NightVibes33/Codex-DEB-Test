THEOS_PACKAGE_SCHEME = rootless
ARCHS = arm64
TARGET = iphone:clang:latest:15.0
include $(THEOS)/makefiles/common.mk
TWEAK_NAME = StoreRevive15
StoreRevive15_FILES = StoreRevive15.m
StoreRevive15_CFLAGS = -fobjc-arc
StoreRevive15_FRAMEWORKS = UIKit Foundation
include $(THEOS_MAKE_PATH)/tweak.mk
