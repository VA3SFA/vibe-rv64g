# ARTY A7-100T (xc7a100tcsg324-1) constraints for the RV64G RISC-V core project.
# Derived from the official Digilent "Arty-A7-100-Master.xdc" (board rev D/E).
# Port names match src/top.vhdl.

# 100 MHz system clock (board oscillator on E3)
set_property -dict { PACKAGE_PIN E3  IOSTANDARD LVCMOS33 } [get_ports { clk }]
create_clock -period 10.000 -name src_clk [get_ports { clk }]

# 50 MHz core clock (divide-by-2 pre-scaler in top.vhdl)
create_generated_clock -name core_clk -source [get_ports { clk }] -divide_by 2 [get_nets { core_clk }]

# Buttons: btn[0] = CPU reset (debounced in top), btn[1..3] = GPIO MMIO inputs
set_property -dict { PACKAGE_PIN D9  IOSTANDARD LVCMOS33 } [get_ports { btn[0] }]
set_property -dict { PACKAGE_PIN C9  IOSTANDARD LVCMOS33 } [get_ports { btn[1] }]
set_property -dict { PACKAGE_PIN B9  IOSTANDARD LVCMOS33 } [get_ports { btn[2] }]
set_property -dict { PACKAGE_PIN B8  IOSTANDARD LVCMOS33 } [get_ports { btn[3] }]

# Switches (active high when up)
set_property -dict { PACKAGE_PIN A8  IOSTANDARD LVCMOS33 } [get_ports { sw[0] }]
set_property -dict { PACKAGE_PIN C11 IOSTANDARD LVCMOS33 } [get_ports { sw[1] }]
set_property -dict { PACKAGE_PIN C10 IOSTANDARD LVCMOS33 } [get_ports { sw[2] }]
set_property -dict { PACKAGE_PIN A10 IOSTANDARD LVCMOS33 } [get_ports { sw[3] }]

# Monochrome LEDs (active high)
set_property -dict { PACKAGE_PIN H5  IOSTANDARD LVCMOS33 } [get_ports { led[0] }]
set_property -dict { PACKAGE_PIN J5  IOSTANDARD LVCMOS33 } [get_ports { led[1] }]
set_property -dict { PACKAGE_PIN T9  IOSTANDARD LVCMOS33 } [get_ports { led[2] }]
set_property -dict { PACKAGE_PIN T10 IOSTANDARD LVCMOS33 } [get_ports { led[3] }]

# RGB LEDs (active high)
set_property -dict { PACKAGE_PIN G6  IOSTANDARD LVCMOS33 } [get_ports { led0_r }]
set_property -dict { PACKAGE_PIN F6  IOSTANDARD LVCMOS33 } [get_ports { led0_g }]
set_property -dict { PACKAGE_PIN E1  IOSTANDARD LVCMOS33 } [get_ports { led0_b }]
set_property -dict { PACKAGE_PIN G3  IOSTANDARD LVCMOS33 } [get_ports { led1_r }]
set_property -dict { PACKAGE_PIN J4  IOSTANDARD LVCMOS33 } [get_ports { led1_g }]
set_property -dict { PACKAGE_PIN G4  IOSTANDARD LVCMOS33 } [get_ports { led1_b }]
set_property -dict { PACKAGE_PIN J3  IOSTANDARD LVCMOS33 } [get_ports { led2_r }]
set_property -dict { PACKAGE_PIN J2  IOSTANDARD LVCMOS33 } [get_ports { led2_g }]
set_property -dict { PACKAGE_PIN H4  IOSTANDARD LVCMOS33 } [get_ports { led2_b }]
set_property -dict { PACKAGE_PIN K1  IOSTANDARD LVCMOS33 } [get_ports { led3_r }]
set_property -dict { PACKAGE_PIN H6  IOSTANDARD LVCMOS33 } [get_ports { led3_g }]
set_property -dict { PACKAGE_PIN K2  IOSTANDARD LVCMOS33 } [get_ports { led3_b }]

# USB-UART (FTDI FT2232H channel B)
# uart_txd: FPGA TX -> host RX (Digilent sch net uart_rxd_out)
# uart_rxd: host TX -> FPGA RX (Digilent sch net uart_txd_in)
set_property -dict { PACKAGE_PIN D10 IOSTANDARD LVCMOS33 } [get_ports { uart_txd }]
set_property -dict { PACKAGE_PIN A9  IOSTANDARD LVCMOS33 } [get_ports { uart_rxd }]

# Soft JTAG TAP on Pmod JB (the on-board FTDI JTAG is reserved for Vivado configuration)
set_property -dict { PACKAGE_PIN E15 IOSTANDARD LVCMOS33 } [get_ports { jtag_tck }]
set_property -dict { PACKAGE_PIN E16 IOSTANDARD LVCMOS33 } [get_ports { jtag_tms }]
set_property -dict { PACKAGE_PIN D15 IOSTANDARD LVCMOS33 } [get_ports { jtag_tdi }]
set_property -dict { PACKAGE_PIN C15 IOSTANDARD LVCMOS33 } [get_ports { jtag_tdo }]

# USB host PHY on Pmod JD (no USB receptacle on ARTY A7; needs external VBUS
# for bus-powered devices; D+/D- signaling only)
set_property -dict { PACKAGE_PIN D4  IOSTANDARD LVCMOS33 } [get_ports { usb_dp }]
set_property -dict { PACKAGE_PIN D3  IOSTANDARD LVCMOS33 } [get_ports { usb_dm }]

# XADC auxiliary channels on the ChipKit analog headers
# Outer header (ChipKit A0-A5): VAUX4, VAUX5, VAUX6, VAUX7, VAUX15, VAUX0
# Inner header (ChipKit A6-A11): VAUX12, VAUX13, VAUX14
set_property -dict { PACKAGE_PIN C6  IOSTANDARD LVCMOS33 } [get_ports { vaux4_p }]
set_property -dict { PACKAGE_PIN C5  IOSTANDARD LVCMOS33 } [get_ports { vaux4_n }]
set_property -dict { PACKAGE_PIN A6  IOSTANDARD LVCMOS33 } [get_ports { vaux5_p }]
set_property -dict { PACKAGE_PIN A5  IOSTANDARD LVCMOS33 } [get_ports { vaux5_n }]
set_property -dict { PACKAGE_PIN C4  IOSTANDARD LVCMOS33 } [get_ports { vaux6_p }]
set_property -dict { PACKAGE_PIN B4  IOSTANDARD LVCMOS33 } [get_ports { vaux6_n }]
set_property -dict { PACKAGE_PIN B1  IOSTANDARD LVCMOS33 } [get_ports { vaux7_p }]
set_property -dict { PACKAGE_PIN A1  IOSTANDARD LVCMOS33 } [get_ports { vaux7_n }]
set_property -dict { PACKAGE_PIN B3  IOSTANDARD LVCMOS33 } [get_ports { vaux15_p }]
set_property -dict { PACKAGE_PIN B2  IOSTANDARD LVCMOS33 } [get_ports { vaux15_n }]
set_property -dict { PACKAGE_PIN D14 IOSTANDARD LVCMOS33 } [get_ports { vaux0_p }]
set_property -dict { PACKAGE_PIN C14 IOSTANDARD LVCMOS33 } [get_ports { vaux0_n }]
set_property -dict { PACKAGE_PIN B7  IOSTANDARD LVCMOS33 } [get_ports { vaux12_p }]
set_property -dict { PACKAGE_PIN B6  IOSTANDARD LVCMOS33 } [get_ports { vaux12_n }]
set_property -dict { PACKAGE_PIN E6  IOSTANDARD LVCMOS33 } [get_ports { vaux13_p }]
set_property -dict { PACKAGE_PIN E5  IOSTANDARD LVCMOS33 } [get_ports { vaux13_n }]
set_property -dict { PACKAGE_PIN A4  IOSTANDARD LVCMOS33 } [get_ports { vaux14_p }]
set_property -dict { PACKAGE_PIN A3  IOSTANDARD LVCMOS33 } [get_ports { vaux14_n }]
