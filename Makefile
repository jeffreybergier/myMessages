.PHONY: help build test-host check-project smoke check-access check-launchagent clean

GO ?= go
PYTHON ?= python3
BINARY := build/mymessages-server

help:
	@printf '%s\n' \
	  'build          Build the native host server (no Apple SDK required)' \
	  'test-host      Run offline tests with a synthetic imsg subprocess' \
	  'check-project  Check formatting and run go vet' \
	  'check-access   Live read-only CLI permission probe; no message output' \
	  'check-launchagent  Temporary GUI LaunchAgent permission probe (macOS)' \
	  'smoke          Live read-only HTTP smoke test; no message output' \
	  'clean          Remove owned build outputs'

build:
	@mkdir -p build
	$(GO) build -o $(BINARY) ./server/cmd/mymessages-server

test-host:
	$(GO) test -race ./server/...

check-project:
	@test -z "$$(gofmt -l server)" || { printf 'Run gofmt -w server.\n'; exit 1; }
	$(GO) vet ./server/...

check-access: build
	./$(BINARY) --check

check-launchagent: build
	$(PYTHON) tools/check_launchagent.py --binary $(BINARY)

smoke: build
	$(PYTHON) tools/smoke.py --binary $(BINARY)

clean:
	rm -rf build
