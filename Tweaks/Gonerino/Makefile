TARGET := iphone:clang:latest:14.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = YouTube
FINALPACKAGE = 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Gonerino

$(TWEAK_NAME)_FILES = $(wildcard sources/*.m sources/*.x)
$(TWEAK_NAME)_FRAMEWORKS = UIKit Foundation
$(TWEAK_NAME)_CFLAGS = -fobjc-arc -Iheaders

include $(THEOS_MAKE_PATH)/tweak.mk
