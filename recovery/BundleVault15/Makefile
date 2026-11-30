THEOS_PACKAGE_SCHEME = rootless
ARCHS = arm64
TARGET = iphone:clang:latest:15.0
include $(THEOS)/makefiles/common.mk
APPLICATION_NAME = BundleVault15
BundleVault15_FILES = main.m
BundleVault15_CFLAGS = -fobjc-arc
BundleVault15_FRAMEWORKS = UIKit Foundation UniformTypeIdentifiers
BundleVault15_INSTALL_PATH = /Applications
include $(THEOS_MAKE_PATH)/application.mk
