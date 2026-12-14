#!/usr/bin/env python3
"""Convert a flat binary image (from riscv64-elf-objcopy -O binary) into:
  - <out.hex>              : 32-bit little-endian words, one per line
  - <out.vhdl> (package)   : src/fabric/program_pkg.vhdl, 4096 x 64-bit cells

The image starts at offset 0 (BRAM address 0); anything beyond 32 KiB is an
error (the BRAM is exactly 32 KiB).
"""
import os
import sys

CELLS = 4096  # 4096 * 64 bits = 32 KiB
CELL_BYTES = 8


def main():
    if len(sys.argv) != 4:
        print("usage: make_pkg.py <bin> <hex> <vhdl>", file=sys.stderr)
        sys.exit(2)
    bin_path, hex_path, vhdl_path = sys.argv[1:4]

    with open(bin_path, "rb") as f:
        data = f.read()
    if len(data) > CELLS * CELL_BYTES:
        print(f"error: image is {len(data)} bytes, exceeds 32 KiB BRAM", file=sys.stderr)
        sys.exit(1)

    data = data + b"\x00" * (CELLS * CELL_BYTES - len(data))

    # .hex file: one 32-bit little-endian word per line (8192 words)
    with open(hex_path, "w") as f:
        for i in range(0, len(data), 4):
            w = data[i] | (data[i + 1] << 8) | (data[i + 2] << 16) | (data[i + 3] << 24)
            f.write(f"{w:08x}\n")

    # package file
    lines = []
    src_prog = os.path.basename(bin_path).replace(".bin", ".s")
    lines.append(f"-- program_pkg.vhdl - generated from {src_prog} by prog/make_pkg.py")
    lines.append("-- Do not edit by hand.")
    lines.append("library ieee;")
    lines.append("use ieee.std_logic_1164.all;")
    lines.append("")
    lines.append("package program_pkg is")
    lines.append("    type cell_array_t is array (0 to 4095) of std_logic_vector(63 downto 0);")
    lines.append("")
    lines.append("    -- 32 KiB of program memory in 64-bit cells (little-endian)")
    lines.append("    constant prog_init : cell_array_t := (")

    all_words = []
    for cell in range(CELLS):
        base = cell * 8
        v = 0
        for b in range(8):
            v |= data[base + b] << (8 * b)
        all_words.append(f"x\"{v:016x}\"")
    for i in range(0, CELLS, 8):
        words = all_words[i:i + 8]
        lines.append("        " + ",         ".join(words) + ",")
    # drop the trailing comma on the final line so the aggregate closes cleanly
    if lines and lines[-1].rstrip().endswith(","):
        lines[-1] = lines[-1].rstrip()[:-1]

    lines.append("    );")
    lines.append("end package program_pkg;")
    lines.append("")
    with open(vhdl_path, "w") as f:
        f.write("\n".join(lines))


if __name__ == "__main__":
    main()
