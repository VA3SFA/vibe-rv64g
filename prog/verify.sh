#!/bin/bash
# Phase 6 verification flow: program the board and check the BIST summary.
#
# The board boots at the end of programming and the BIST prints per-test
# PASS/FAIL plus a summary line over UART — so a reader is started BEFORE
# the programming step.
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PYTHON_BIN="${PYTHON:-python3}"
CAPTURE="/tmp/opencode/verify_capture.txt"
mkdir -p /tmp/opencode

# Start the reader in the background (polls for "BIST COMPLETE", then exits).
"$PYTHON_BIN" prog/uart_check.py /dev/ttyUSB1 300 "BIST COMPLETE" > "$CAPTURE" 2>&1 &
READER_PID=$!

# Program the board with the existing bitstream.
source /opt/Xilinx/Vivado/2021.1/settings64.sh 2>/dev/null || true
( cd build && vivado -mode batch -source ../prog/program.tcl )

rc=0
wait $READER_PID || rc=$?

echo "---- UART capture ----"
cat "$CAPTURE"
echo "----------------------"

if [ "$rc" -ne 0 ]; then
    echo "make verify: FAILED — no BIST COMPLETE captured (reader exited $rc)"
    exit 1
fi

if grep -q "FAILURES: 0x0000000000000000" "$CAPTURE"; then
    echo "make verify: PASSED — zero failures"
    exit 0
fi

echo "make verify: FAILED — failures reported"
exit 1
