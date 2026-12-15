# Top-level Makefile for the VHDL RV64G core on the ARTY A7 100T.
#
# Common use:
#   make assemble   # prog/led_flash.s -> prog/led_flash.hex + src/fabric/program_pkg.vhdl (via GNU binutils)
#   make build      # assemble + fusesoc build -> build/.../top.bit
#   make program    # program the board over USB-JTAG (existing bitstream, volatile load)
#   make load       # build + program the board (volatile load)
#   make test       # build + program + verify the UART greeting (Phase-code)
#   make docs       # render doc/md/index.md -> doc/pdf/index.pdf + doc/html/index.html
#   make clean      # remove build/
#
# Notes:
#  - `make build`/`make load` take several minutes (Vivado) — fine to run in the
#    background; the board boots at the end of programming and the test program
#    prints a greeting right then.
#  - Vivado tools need the settings sourced (the recipes do this for you).
#  - The test program prints its phase code as "Phase <n> (<name>)\n" — see
#    prog/led_flash.s. The four mono LEDs show the same phase as a 4-bit
#    binary number (LED0 = bit 0, ..., LED3 = bit 3).

SHELL := /bin/bash
ROOT := $(CURDIR)
PYTHON ?= python3
VIVADO_SETTINGS ?= /opt/Xilinx/Vivado/2021.1/settings64.sh
FUSESOC ?= .venv/bin/fusesoc
# GNU binutils (riscv64-elf) — primary toolchain, replaces the hand-written
# Python assembler. Override with BINUTILS=<dir> if the path moves.
BINUTILS ?= /opt/toolchain/riscv64/bin
AS      := $(BINUTILS)/riscv64-elf-as
LD      := $(BINUTILS)/riscv64-elf-ld
OBJCOPY := $(BINUTILS)/riscv64-elf-objcopy
SRC ?= prog/led_flash.s
# Phase 6 verification uses its own firmware by default (verify.sh greps
# for the BIST greeting/summary). Override with VERIFY_SRC= for a different image.
VERIFY_SRC ?= prog/verify_phase6.s
HEX := $(SRC:.s=.hex)
BIN := build/tmp/$(notdir $(SRC:.s=).bin)
PKG := src/fabric/program_pkg.vhdl
BIT := build/riscv_core_0/arty_a7-vivado/riscv_core_0.runs/impl_1/top.bit
TCL := prog/program.tcl

.PHONY: help assemble build program load test verify docs clean

help:
	@echo "Targets:"
	@echo "  assemble   # $(SRC) -> $(HEX) + $(PKG)"
	@echo "  build      # assemble + fusesoc build -> $(BIT)"
	@echo "  program    # program the board over USB-JTAG (existing bitstream, volatile load)"
	@echo "  load       # build + program the board (volatile load)"
	@echo "  test       # build + program + verify the UART greeting (Phase-code)"
	@echo "  verify     # build + program + check the BIST summary (VERIFY_SRC= override)"
	@echo "  docs       # render the documentation package (md -> pdf + html)"
	@echo "  clean      # remove build/"

# Assemble via GNU binutils (as + objcopy -O binary), then pack the flat
# binary into .hex words + src/fabric/program_pkg.vhdl via prog/make_pkg.py.
$(HEX) $(PKG): $(SRC) prog/make_pkg.py Makefile
	mkdir -p build/tmp
	$(AS) $(SRC) -o build/tmp/$(notdir $(SRC:.s=)).o
	$(LD) -Ttext=0 -o build/tmp/$(notdir $(SRC:.s=)).elf build/tmp/$(notdir $(SRC:.s=)).o
	$(OBJCOPY) -O binary build/tmp/$(notdir $(SRC:.s=)).elf $(BIN)
	$(PYTHON) prog/make_pkg.py $(BIN) $(HEX) $(PKG)

assemble: $(HEX) $(PKG)

build: assemble
	source $(VIVADO_SETTINGS); \
	cd $(ROOT) && FUSESOC_CORES=. $(FUSESOC) run --target arty_a7 riscv_core

program:
	source $(VIVADO_SETTINGS); \
	cd $(ROOT)/build && vivado -mode batch -source ../$(TCL)

load: build program

test: build
	@bash prog/test.sh

verify:
	$(MAKE) build SRC=$(VERIFY_SRC)
	@bash prog/verify.sh

docs:
	mkdir -p doc/pdf doc/html
	pandoc doc/md/index.md -o doc/pdf/index.pdf --pdf-engine=pdflatex -V geometry:margin=2.2cm -V fontsize=10pt
	pandoc doc/md/index.md -o doc/html/index.html -s --toc --metadata title="RV64G Core on ARTY A7 100T"

clean:
	rm -rf build

default: help
.DEFAULT_GOAL := help
