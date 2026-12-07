#!/usr/bin/env bash
# Compile + elaborate + run the SPI master testbench with Xilinx xsim.
#
# The repo has no fusesoc sim target, so this drives xsim directly (the core
# RTL is VHDL-2008; xsim is the simulator shipped with Vivado 2021.1).
# Scratch/work files go to /tmp/opencode so build/ (Vivado) is untouched.
#
# Usage: sim/run_spi_sim.sh
# Exit 0 iff the testbench reports "SPI MASTER TB: PASS".
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source /opt/Xilinx/Vivado/2021.1/settings64.sh

WORK="${XSIM_WORK:-/tmp/opencode/xsim_spi}"
mkdir -p "$WORK"
cd "$WORK" || exit 1

echo "== xvhdl (VHDL-2008) =="
xvhdl -2008 "$REPO/src/peripherals/spi_master.vhdl" "$REPO/sim/spi_master_tb.vhdl" || exit 1

echo "== xelab =="
xelab spi_master_tb -debug typical -snapshot spi_tb_snap || exit 1

echo "== xsim -R =="
xsim spi_tb_snap -R > xsim_out.txt 2>&1
# xsim may exit non-zero on a severity-failure report; the marker is authoritative.

echo "== result =="
if grep -q "SPI MASTER TB: PASS" xsim_out.txt; then
    grep -E "SPI MASTER TB|FAIL" xsim_out.txt || true
    echo "SIM PASS"
    exit 0
fi
echo "SIM FAIL — last lines of xsim output:"
tail -40 xsim_out.txt
exit 1