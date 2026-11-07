ALTIVEC_ROOT ?= /altivec
include $(ALTIVEC_ROOT)/make/entry.mk
ifeq ($(_altivec_relocated),)
PROJECT_ROOT := $(abspath $(dir $(firstword $(MAKEFILE_LIST)))/../..)
PRODUCTS = myMessages myMessages-background-check
PACKAGE_PRODUCTS = myMessages
myMessages_TYPE = app
myMessages_GROUPS = core bridge ui
GROUP_core_SOURCES = ../shared/mm_http.c ../shared/mm_store.c ../shared/mm_render.c ../shared/mm_replica.c ../shared/mm_delta.c ../shared/mm_outbox_retry.c ../shared/mm_device.c ../shared/mm_history.c ../shared/mm_manage.c ../shared/mm_media.c ../shared/mm_events.c ../shared/mm_notifications.c
GROUP_core_CFLAGS = -std=gnu99
GROUP_bridge_SOURCES = ../shared/MMStore.m ../shared/MMRows.m ../shared/XPFoundation.m
GROUP_ui_SOURCES = main.m AppDelegate.m XPBackgroundUpdates.m UI/MainViewController.m UI/ConversationViewController.m UI/SettingsViewController.m UI/ManagementViewController.m
GROUP_ui_MEMORY = arc
myMessages_PLIST = Info.plist
myMessages_RESOURCES = $(wildcard Resources/*) ../shared/Resources/demo.json ../../LICENSE
myMessages_LOCALIZATIONS = ../shared/Resources
myMessages_FLAGS = -I../shared -Werror
myMessages_CORE = static
myMessages_COCOA = static
myMessages_SQLITE = 1
myMessages_LDFLAGS = -framework UIKit -framework Foundation -framework CoreGraphics -framework SystemConfiguration -lpthread
myMessages_ENTITLEMENTS = AppEntitlements.plist
myMessages_SANDBOX = container
myMessages-background-check_TYPE = executable
myMessages-background-check_GROUPS = background_test
GROUP_background_test_SOURCES = ../../tests/background_ios_test.m XPBackgroundUpdates.m
GROUP_background_test_MEMORY = arc
myMessages-background-check_FLAGS = -I../shared -I. -Werror
myMessages-background-check_COCOA = static
myMessages-background-check_LDFLAGS = -framework UIKit -framework Foundation
include $(ALTIVEC_ROOT)/altivec_common_phone.mk
endif
