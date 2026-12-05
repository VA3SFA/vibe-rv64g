#!/bin/bash
# Test flow: program the board and verify the UART greeting.
#
# The board boots at the end of programming and the test program prints a
# "Phase N (<name>)\n" greeting right then — so a UART reader is started
# BEFORE the programming step.
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PYTHON_BIN="${PYTHON:-python3}"

# Start the reader in the background (polls for the greeting, then exits).
"$PYTHON_BIN" prog/uart_check.py /dev/ttyUSB1 180 "Phase" &
READER_PID=$!

# Program the board with the existing bitstream.
source /opt/Xilinx/Vivado/2021.1/settings64.sh

( cd build && vivado -mode batch -source ../prog/program.tcl )

# Wait for the reader to finish (it polls for the greeting, then exits).
rc=0
wait $READER_PID || rc=$?

if [ "$rc" -ne 0 ]; then
    echo "make test: FAILED — no greeting captured (reader exited $rc)"
    exit 1
fi

echo "make test: PASSED — phase greeting seen over UART"
exit 0
