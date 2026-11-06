ALTIVEC_ROOT ?= /altivec
include $(ALTIVEC_ROOT)/make/entry.mk
ifeq ($(_altivec_relocated),)
PROJECT_ROOT := $(abspath $(dir $(firstword $(MAKEFILE_LIST)))/../..)
ARCHS ?= ppc i386 x86_64 arm64
PRODUCTS = myMessages myMessages-check myMessages-replica-check myMessages-replica-net-check
PACKAGE_PRODUCTS = myMessages
GROUP_core_SOURCES = ../shared/mm_http.c ../shared/mm_store.c ../shared/mm_render.c ../shared/mm_replica.c ../shared/mm_delta.c ../shared/mm_outbox_retry.c ../shared/mm_device.c ../shared/mm_history.c ../shared/mm_manage.c ../shared/mm_media.c
GROUP_core_CFLAGS = -std=gnu99
GROUP_bridge_SOURCES = ../shared/MMStore.m ../shared/MMRows.m ../shared/XPFoundation.m
GROUP_ui_SOURCES = main.m MMWindow.m MMSettings.m MMManagement.m XPAppKit.m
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
myMessages-replica-check_TYPE = executable
myMessages-replica-check_GROUPS = core
myMessages-replica-check_SOURCES = ../../tests/replica_test.c
myMessages-replica-check_FLAGS = -I../shared -Werror
myMessages-replica-check_CORE = static
myMessages-replica-check_SQLITE = 1
myMessages-replica-check_LDFLAGS = -framework SystemConfiguration -framework CoreFoundation -lpthread
myMessages-replica-net-check_TYPE = executable
myMessages-replica-net-check_GROUPS = core
myMessages-replica-net-check_SOURCES = ../../tests/replica_net_test.c
myMessages-replica-net-check_FLAGS = -I../shared -Werror
myMessages-replica-net-check_CORE = static
myMessages-replica-net-check_SQLITE = 1
myMessages-replica-net-check_LDFLAGS = -framework SystemConfiguration -framework CoreFoundation -lpthread
include $(ALTIVEC_ROOT)/altivec_common_mac.mk
endif
