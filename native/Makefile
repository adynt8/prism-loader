# Prism native loader. Needs Xcode (xcrun) and Node (for the embedded bundle).
#
#   make            build/Prism.dylib for iOS arm64
#   make test       build and run the /fs and URL protocol tests on this Mac
#   make clean
#
# The dylib is unsigned; SideStore/AltStore sign it along with the app.

SDK      ?= iphoneos
ARCHS    ?= arm64
MIN_IOS  ?= 15.0
MIN_MAC  ?= 12.0
NODE     ?= node

BUILD    := build
DYLIB    := $(BUILD)/Prism.dylib
EMBEDDED := $(BUILD)/PrismEmbedded.h
VERSION  := $(shell $(NODE) -p "require('../package.json').version" 2>/dev/null || echo dev)

CC       := xcrun -sdk $(SDK) clang
MAC_CC   := xcrun -sdk macosx clang

WARNINGS := -Wall -Wextra -Werror \
            -Wshadow -Wstrict-prototypes -Wmissing-prototypes -Wconversion -Wno-sign-conversion \
            -Wimplicit-retain-self -Wundeclared-selector \
            -Wnullable-to-nonnull-conversion
CFLAGS   := -fobjc-arc -Os -g $(WARNINGS) -I$(BUILD) -Isrc -DPRISM_VERSION='"$(VERSION)"'

LIB_SRCS := src/PrismHook.m src/PrismFS.m src/PrismURLProtocol.m src/PrismBundle.m src/PrismLoader.m
HEADERS  := $(wildcard src/*.h)
JS_SRCS  := $(shell find ../src -name '*.ts') ../scripts/build.mjs ../scripts/embed.mjs ../package.json

.PHONY: all test clean

all: $(DYLIB)

$(EMBEDDED): $(JS_SRCS)
	@mkdir -p $(BUILD)
	$(NODE) ../scripts/embed.mjs $@

$(DYLIB): $(LIB_SRCS) $(HEADERS) $(EMBEDDED)
	@mkdir -p $(BUILD)
	$(CC) $(foreach a,$(ARCHS),-arch $(a)) -miphoneos-version-min=$(MIN_IOS) $(CFLAGS) \
	  -dynamiclib -install_name @rpath/Prism.dylib \
	  -framework Foundation -Wl,-dead_strip \
	  $(LIB_SRCS) -o $@
	@echo "Built $@ ($(VERSION))"

# Host tests: the router and URL protocol only (the RN hooks need the app).
TEST_BIN := $(BUILD)/prism-tests
$(TEST_BIN): test/PrismTests.m src/PrismHook.m src/PrismFS.m src/PrismURLProtocol.m $(HEADERS)
	@mkdir -p $(BUILD)
	$(MAC_CC) -mmacosx-version-min=$(MIN_MAC) $(CFLAGS) -framework Foundation \
	  test/PrismTests.m src/PrismHook.m src/PrismFS.m src/PrismURLProtocol.m -o $@

test: $(TEST_BIN)
	./$(TEST_BIN)

clean:
	rm -rf $(BUILD)
