# Deliberately not named CC: make has a builtin CC=cc that would win over ?=,
# and this must cross-compile to a Windows PE.
MINGW   ?= x86_64-w64-mingw32-gcc
CFLAGS  ?= -O2 -Wall -Wextra
TARGET  := amd_ags_x64.dll
SRC     := src/shim.c
DEF     := src/amd_ags_x64.def

all: $(TARGET)

$(TARGET): $(SRC) $(DEF)
	@command -v $(MINGW) >/dev/null || { echo "need mingw-w64 ($(MINGW) not found)" >&2; exit 1; }
	$(MINGW) $(CFLAGS) -shared -o $@ $(SRC) $(DEF) -static-libgcc

# Confirm the export table is what we intend: 14 forwarders + 1 real function.
verify: $(TARGET)
	@winedump -j export $(TARGET) | grep -E '^\s+[0-9A-F]+\s+[0-9]+\s+ags' || true

install: $(TARGET)
	@./install.sh

uninstall:
	@./install.sh --remove

status:
	@./install.sh --status

clean:
	rm -f $(TARGET)

.PHONY: all verify install uninstall status clean
