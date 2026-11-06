.DEFAULT_GOAL := help
ALTIVEC_ROOT ?= /altivec
GO ?= go
PYTHON ?= python3
BINARY := build/mymessages-server

ifneq ($(wildcard $(ALTIVEC_ROOT)/make/entry.mk),)
include $(ALTIVEC_ROOT)/make/entry.mk
ifeq ($(_altivec_relocated),)
PROJECT_ROOT := $(abspath $(dir $(firstword $(MAKEFILE_LIST))))
PLATFORMS = macOS iOS
PROJECT_macOS_DIR = source/macOS
PROJECT_iOS_DIR = source/iOS
TEST_HOST_COMMAND = $(PYTHON) -B $(PROJECT_ROOT)/tests/run_core.py && $(GO) test -race ./server/...
include $(ALTIVEC_ROOT)/make/projects.mk
endif
else
.PHONY: help test-host
help:
	@printf '%s\n' 'Host: make build server-test check-access smoke' \
	 'Native: docker compose run --rm altivec "make test-host check-project debug release"'
test-host: server-test
endif

.PHONY: build server-test check-server check-project check-access smoke check-launchagent
build:
	@mkdir -p build
	$(GO) build -o $(BINARY) ./server/cmd/mymessages-server
server-test:
	$(GO) test -race ./server/...
check-server:
	@test -z "$$(gofmt -l server)"
	$(GO) vet ./server/...
check-project:
	node tools/check-project.cjs
	$(PYTHON) -B tests/check_boundaries.py
check-access: build
	./$(BINARY) --check
smoke: build
	$(PYTHON) tools/smoke.py --binary $(BINARY)
check-launchagent: build
	$(PYTHON) tools/check_launchagent.py --binary $(BINARY)
