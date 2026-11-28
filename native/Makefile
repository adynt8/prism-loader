# Prism native loader. Needs Xcode (xcrun) and Python 3. Links Foundation
# and Security (for checking update signatures); nothing else.
#
#   make            build/Prism.dylib for iOS arm64
#   make test       build and run the /fs and URL protocol tests on this Mac
#   make package    build/Prism-<version>/ + .zip: what you send to friends
#   make clean
#
# The dylib carries a copy of the runtime (prism.js) as a last-resort fallback.
# By default the current published build is downloaded; to embed a local one:
#   make PRISM_JS=../../prism/dist/prism.js
#
# The dylib is unsigned; SideStore/AltStore sign it along with the app.

SDK      ?= iphoneos
ARCHS    ?= arm64
MIN_IOS  ?= 15.0
MIN_MAC  ?= 12.0
PYTHON   ?= python3
PRISM_JS_URL ?= https://raw.githubusercontent.com/adynt8/prism-builds/main/prism.js

BUILD    := build
DYLIB    := $(BUILD)/Prism.dylib
EMBEDDED := $(BUILD)/PrismEmbedded.h
KEYS_H   := $(BUILD)/PrismSigningKeys.h
PRISM_JS ?= $(BUILD)/prism.js
VERSION  := $(shell cat ../VERSION 2>/dev/null || echo dev)

CC       := xcrun -sdk $(SDK) clang
MAC_CC   := xcrun -sdk macosx clang

WARNINGS := -Wall -Wextra -Werror \
            -Wshadow -Wstrict-prototypes -Wmissing-prototypes -Wconversion -Wno-sign-conversion \
            -Wimplicit-retain-self -Wundeclared-selector \
            -Wnullable-to-nonnull-conversion
CFLAGS   := -fobjc-arc -Os -g $(WARNINGS) -I$(BUILD) -Isrc -DPRISM_VERSION='"$(VERSION)"'

LIB_SRCS := src/PrismLog.m src/PrismHook.m src/PrismFS.m src/PrismURLProtocol.m src/PrismVerify.m src/PrismBundle.m src/PrismLoader.m
HEADERS  := $(wildcard src/*.h)

.PHONY: all test package clean

all: $(DYLIB)

$(BUILD)/prism.js:
	@mkdir -p $(BUILD)
	curl -fsSL --retry 3 -o $@ $(PRISM_JS_URL)

$(EMBEDDED): $(PRISM_JS) ../tools/embed.py
	@mkdir -p $(BUILD)
	$(PYTHON) ../tools/embed.py $(PRISM_JS) $@

# Prism's public signing keys, compiled in.
$(KEYS_H): ../signing-keys.txt ../tools/keys.py
	@mkdir -p $(BUILD)
	$(PYTHON) ../tools/keys.py ../signing-keys.txt $@

$(DYLIB): $(LIB_SRCS) $(HEADERS) $(EMBEDDED) $(KEYS_H)
	@mkdir -p $(BUILD)
	$(CC) $(foreach a,$(ARCHS),-arch $(a)) -miphoneos-version-min=$(MIN_IOS) $(CFLAGS) \
	  -dynamiclib -install_name @rpath/Prism.dylib \
	  -framework Foundation -framework Security -Wl,-dead_strip \
	  $(LIB_SRCS) -o $@
	@echo "Built $@ ($(VERSION))"

# Host tests: the router and URL protocol only (the RN hooks need the app).
TEST_BIN := $(BUILD)/prism-tests
$(TEST_BIN): test/PrismTests.m src/PrismLog.m src/PrismHook.m src/PrismFS.m src/PrismURLProtocol.m src/PrismVerify.m $(HEADERS) $(KEYS_H)
	@mkdir -p $(BUILD)
	$(MAC_CC) -mmacosx-version-min=$(MIN_MAC) $(CFLAGS) -framework Foundation -framework Security \
	  test/PrismTests.m src/PrismLog.m src/PrismHook.m src/PrismFS.m src/PrismURLProtocol.m src/PrismVerify.m -o $@

test: $(TEST_BIN)
	./$(TEST_BIN)

# Only the dylib, the patch script, the runtime that was embedded and the guide.
# Never an IPA.
PKG := $(BUILD)/Prism-$(VERSION)
package: $(DYLIB)
	rm -rf $(PKG) $(PKG).zip
	mkdir -p $(PKG)
	cp $(DYLIB) ../tools/prism-patch.py ../README.md $(PKG)/
	cp $(PRISM_JS) $(PKG)/prism.js
	cd $(BUILD) && zip -qr Prism-$(VERSION).zip Prism-$(VERSION)
	@echo "Packaged $(PKG).zip"

clean:
	rm -rf $(BUILD)
