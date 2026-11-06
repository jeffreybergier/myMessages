ALTIVEC_ROOT ?= /altivec
include $(ALTIVEC_ROOT)/make/entry.mk
ifeq ($(_altivec_relocated),)
PROJECT_ROOT := $(abspath $(dir $(firstword $(MAKEFILE_LIST)))/../..)
ARCHS ?= ppc i386 x86_64 arm64
PRODUCTS = myMessages myMessages-check
PACKAGE_PRODUCTS = myMessages
GROUP_core_SOURCES = ../shared/mm_http.c ../shared/mm_store.c ../shared/mm_render.c
GROUP_core_CFLAGS = -std=gnu99
GROUP_bridge_SOURCES = ../shared/MMStore.m ../shared/MMRows.m ../shared/XPFoundation.m
GROUP_ui_SOURCES = main.m MMWindow.m MMSettings.m XPAppKit.m
myMessages_TYPE = app
myMessages_GROUPS = core bridge ui
myMessages_PLIST = Info.plist
myMessages_RESOURCES = $(wildcard Resources/*) ../shared/Resources/demo.json ../../LICENSE
myMessages_LOCALIZATIONS = ../shared/Resources
myMessages_FLAGS = -I../shared -Werror
myMessages_CORE = static
myMessages_COCOA = static
myMessages_SQLITE = 1
myMessages_LDFLAGS = -framework AppKit -framework Foundation -framework WebKit -framework SystemConfiguration -lobjc -lpthread
myMessages-check_TYPE = executable
myMessages-check_GROUPS = core
myMessages-check_SOURCES = ../../tests/native_probe.c
myMessages-check_FLAGS = -I../shared -Werror
myMessages-check_CORE = static
myMessages-check_SQLITE = 1
myMessages-check_LDFLAGS = -framework SystemConfiguration -framework CoreFoundation -lpthread
include $(ALTIVEC_ROOT)/altivec_common_mac.mk
endif
