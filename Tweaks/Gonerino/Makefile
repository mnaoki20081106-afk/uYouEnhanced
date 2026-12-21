TARGET := iphone:clang:latest:14.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = YouTube
FINALPACKAGE = 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Gonerino

# Same file list as upstream (ReelSequenceFilter.m is left out upstream too).
# The upstream before-all step that runs Go to generate headers/ChangelogData.h
# is dropped: the generated header is committed instead.
$(TWEAK_NAME)_FILES = $(filter-out sources/ReelSequenceFilter.m,$(shell find sources -name "*.x*" -o -name "*.m*"))
$(TWEAK_NAME)_FRAMEWORKS = UIKit Foundation UserNotifications UniformTypeIdentifiers MobileCoreServices
$(TWEAK_NAME)_CFLAGS = -fobjc-arc -DPACKAGE_VERSION='@"$(shell grep '^Version:' control | cut -d' ' -f2)"' -Iheaders

include $(THEOS_MAKE_PATH)/tweak.mk
