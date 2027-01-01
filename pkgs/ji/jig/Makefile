# Build of jig and its unit tests outside the bootstrap: the package (package.nix), and a fast
# edit-compile-test loop (`nix-shell` here, then `make test`). The bootstrap uses bootstrap.luau.
CXX      ?= clang++
OPT      ?= -O0
CXXFLAGS ?= -std=c++26 $(OPT) -g -Wall -Wextra -Werror -Wno-unused-command-line-argument \
            -U_LIBCPP_HARDENING_MODE -D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_EXTENSIVE -fno-exceptions \
            -DJIG_STORE_DIR='"$(NIX_STORE_DIR)"'
NIX_STORE_DIR ?= /nix/store
LDLIBS   ?= -lblake3 -lzstd
BUILD    ?= build
PREFIX   ?= /usr/local

srcs   := $(wildcard src/*.cc)
objs   := $(patsubst src/%.cc,$(BUILD)/%.o,$(srcs))
common := $(filter-out $(BUILD)/main.o $(BUILD)/jig_test.o,$(objs))

.PHONY: all test install clean
all: $(BUILD)/jig $(BUILD)/jig_test
test: $(BUILD)/jig_test
	$<
install: $(BUILD)/jig
	install -D $< $(DESTDIR)$(PREFIX)/bin/jig

$(BUILD)/jig: $(BUILD)/main.o $(common)
	$(CXX) $(CXXFLAGS) -o $@ $^ $(LDLIBS)
$(BUILD)/jig_test: $(BUILD)/jig_test.o $(common)
	$(CXX) $(CXXFLAGS) -o $@ $^ $(LDLIBS)
$(BUILD)/%.o: src/%.cc $(wildcard src/*.h) | $(BUILD)
	$(CXX) $(CXXFLAGS) -c -o $@ $<
$(BUILD):
	mkdir -p $@
clean:
	rm -rf $(BUILD)
