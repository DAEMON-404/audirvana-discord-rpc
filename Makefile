# audirvana-discord-rpc — built with bare swiftc (SwiftPM is unusable on CLT-only installs)
NAME        := audirvana-rpc
VERSION     := $(shell sed -n 's/.*appVersion = "\(.*\)".*/\1/p' Sources/Core/Version.swift)
IDENTIFIER  := xyz.daemon-sec.audirvana-rpc
BUILD_DIR   := .build
BIN         := $(BUILD_DIR)/$(NAME)
TEST_BIN    := $(BUILD_DIR)/$(NAME)-tests
CORE_SRC    := $(wildcard Sources/Core/*.swift)
APP_SRC     := $(wildcard Sources/App/*.swift)
TEST_SRC    := $(wildcard Tests/*.swift)
SWIFTC      ?= swiftc
SWIFTFLAGS  ?= -O -swift-version 5
CODESIGN_IDENTITY ?= -
INFO_PLIST  := Info.plist
SECT_FLAGS  := -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $(INFO_PLIST)

.PHONY: all build test install uninstall probe run clean version

all: build

$(BUILD_DIR):
	@mkdir -p $(BUILD_DIR)

build: $(BUILD_DIR) $(CORE_SRC) $(APP_SRC) $(INFO_PLIST)
	$(SWIFTC) $(SWIFTFLAGS) $(CORE_SRC) $(APP_SRC) -o $(BIN) $(SECT_FLAGS)
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier $(IDENTIFIER) $(BIN)
	@echo "built $(BIN)"

test: $(BUILD_DIR) $(CORE_SRC) $(TEST_SRC)
	$(SWIFTC) -swift-version 5 $(CORE_SRC) $(TEST_SRC) -o $(TEST_BIN)
	@$(TEST_BIN)

install: build
	@VERSION=$(VERSION) BIN=$(BIN) IDENTIFIER=$(IDENTIFIER) scripts/install.sh

uninstall:
	@IDENTIFIER=$(IDENTIFIER) scripts/uninstall.sh

probe: build
	$(BIN) probe

run: build
	$(BIN) run

version:
	@echo $(VERSION)

clean:
	rm -rf $(BUILD_DIR)
