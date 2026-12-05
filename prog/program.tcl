# Program the ARTY A7 100T board with the built bitstream via Vivado hw_manager.
#
# NOTE: this writes the bitstream to the FPGA over the on-board FT2232H USB-JTAG
# (a VOLATILE load). It does NOT write the Quad-SPI flash — the boot/flash
# contents are unchanged. See doc/upload-code.txt.
#
# Usage (from anywhere, with the Vivado settings sourced):
#   source /opt/Xilinx/Vivado/2021.1/settings64.csh
#   vivado -mode batch -source prog/program.tcl
#
# If PROGRAM_BIT is unset, the default FuseSoC build output is used (resolved
# relative to this script, so the script can be run from any cwd).
# The board boots immediately at the end of programming — run a UART reader
# BEFORE this script starts.

if {![info exists PROGRAM_BIT]} {
    set _script_dir [file dirname [info script]]
    set PROGRAM_BIT [file join $_script_dir ".." "build/riscv_core_0/arty_a7-vivado/riscv_core_0.runs/impl_1/top.bit"]
}

if {![file exists $PROGRAM_BIT]} {
    error "Bitstream not found: $PROGRAM_BIT — build it first:
      make build"
}

puts "Opening hw_manager..."
open_hw_manager

puts "Connecting to hw server..."
connect_hw_server

puts "Opening hw target..."
open_hw_target

set devices [get_hw_devices]
puts "Found [llength $devices] hw device(s):"
foreach d $devices {
    puts "  - $d"
    puts "    devname = [get_property NAME $d]"
}

if {[llength $devices] != 1} {
    error "Expected exactly one hw device, found [llength $devices]"
}

set dev [lindex $devices 0]

puts "Setting PROGRAM.FILE = $PROGRAM_BIT"
set_property PROGRAM.FILE $PROGRAM_BIT $dev

puts "Programming device $dev..."
program_hw_devices $dev

puts "Program completed."
close_hw_target
disconnect_hw_server
close_hw_manager
