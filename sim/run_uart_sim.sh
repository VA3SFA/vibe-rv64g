#!/usr/bin/env bash
# Compile + elaborate + run the UART controller testbench with Xilinx xsim.
#
# The repo has no fusesoc sim target, so this drives xsim directly (the core
# RTL is VHDL-2008; xsim is the simulator shipped with Vivado 2021.1).
# Scratch/work files go to /tmp/opencode so build/ (Vivado) is untouched.
#
# Usage: sim/run_uart_sim.sh
# Exit 0 iff the testbench reports "UART TB: PASS".
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source /opt/Xilinx/Vivado/2021.1/settings64.sh

WORK="${XSIM_WORK:-/tmp/opencode/xsim_uart}"
mkdir -p "$WORK"
cd "$WORK" || exit 1

echo "== xvhdl (VHDL-2008) =="
xvhdl -2008 "$REPO/src/peripherals/uart_controller.vhdl" "$REPO/sim/uart_controller_tb.vhdl" || exit 1

echo "== xelab =="
xelab uart_controller_tb -debug typical -snapshot uart_tb_snap || exit 1

echo "== xsim -R =="
xsim uart_tb_snap -R > xsim_out.txt 2>&1
# xsim may exit non-zero on a severity-failure report; the marker is authoritative.

echo "== result =="
if grep -q "UART TB: PASS" xsim_out.txt; then
    grep -E "UART TB: (PASS|FAIL)" xsim_out.txt
    echo "UART SIM: PASS"
    exit 0
else
    echo "UART SIM: FAIL (no PASS marker in xsim_out.txt)"
    tail -40 xsim_out.txt
    exit 1
fi
