# ============================================================================
# RV64G Phase 11 (Peripheral test) program for the ARTY A7.
#
# Comprehensive MMIO test: UART, GPIO (mono LEDs + switch readback), JTAG TAP
# STATUS readout, XADC temperature sample, Ethernet CRS poll, SPI (EN/TX/DONE/
# RX). Prints a per-test line over UART and a final marker. LED code = 0x0B.
#
# Register map:
#   x16 = GPIO base, x18 = UART base, x19 = Ethernet base
#   x20 = SPI base,  x21 = JTAG base, x22 = XADC base
#   x30/x31 = helpers' preserved registers (values held across call lbl_puts/
#             lbl_hex), x10 = puts/hex arg, x11/x12/x13 = scratch
#
# NOTE: lbl_puts clobbers x11/x12/x13/x15 and preserves x10/x16/x18/x19/x30/x31.
#       lbl_hex  clobbers x11/x13/x24/x25/x27 and preserves x10/x16/x18/x19/x30/x31.
# ============================================================================

.global _start
_start:
    lui   x16, 0x40002       # GPIO base  0x40002000
    lui   x18, 0x40000       # UART base  0x40000000
    lui   x19, 0x40006       # Ethernet   0x40006000
    lui   x20, 0x40007       # SPI base   0x40007000
    lui   x21, 0x40003       # JTAG base  0x40003000
    lui   x22, 0x40004       # XADC base  0x40004000

    # phase code = 0x0B (LED0+LED1+LED3)
    li    x11, 0x0B
    sd    x11, 0x00(x16)

    la    x10, str_greeting
    call  lbl_puts

    # 2) GPIO: all mono LEDs on, then read switches back
    li    x11, 0x0F
    sd    x11, 0x00(x16)
    li    x13, 2500000       # ~50 ms at 50 MHz
lbl_gpio_wait:
    addi  x13, x13, -1
    bne   x13, x0, lbl_gpio_wait

    lw    x30, 0x04(x16)       # SW_IN (x30 preserved across helpers)
    la    x10, str_gpio_on
    call  lbl_puts
    mv    x10, x30
    call  lbl_hex
    la    x10, str_nl
    call  lbl_puts

    # restore the phase code
    li    x11, 0x0B
    sd    x11, 0x00(x16)

    # 3) JTAG: read TAP_STATUS (+0x08), read-only, does not move the TAP
    la    x10, str_jtag
    call  lbl_puts
    lw    x31, 0x08(x21)       # TAP_STATUS
    mv    x10, x31
    call  lbl_hex
    la    x10, str_nl
    call  lbl_puts

    # 4) XADC: start a Temperature sample, wait, read the FIFO data
    la    x10, str_xadc
    call  lbl_puts
    li    x11, 0x01           # CTRL: start=1, channel 0 (Temperature)
    sd    x11, 0x08(x22)
    li    x13, 1000000        # ~20 ms
lbl_xadc_wait:
    addi  x13, x13, -1
    bne   x13, x0, lbl_xadc_wait
    lw    x30, 0x00(x22)        # FIFO data ({sample[11:0], channel[4:0]})
    mv    x10, x30
    call  lbl_hex
    la    x10, str_nl
    call  lbl_puts

    # 5) Ethernet: enable MAC (MAC_EN|RX_EN|TX_EN), poll CRS, print result
    la    x10, str_eth
    call  lbl_puts
    li    x11, 0x0E            # CONTROL: MAC_EN | RX_EN | TX_EN
    sd    x11, 0x00(x19)
    li    x13, 20000           # bounded poll (~100 cycles each)
lbl_eth_poll:
    lw    x11, 0x04(x19)        # STATUS
    andi  x11, x11, 1            # bit0 = CRS
    bne   x11, x0, lbl_eth_up
    addi  x13, x13, -1
    bne   x13, x0, lbl_eth_poll
    la    x10, str_link_down
    call  lbl_puts
    j     lbl_eth_done
lbl_eth_up:
    la    x10, str_link_up
    call  lbl_puts
lbl_eth_done:

    # 6) SPI: release RES_N (bit3=1), EN, send 0xAA, wait DONE (bit1), print RX
    la    x10, str_spi
    call  lbl_puts
    li    x11, 0x09            # CTRL: EN=1, RES_N=1 (released)
    sd    x11, 0x00(x20)
    li    x11, 0xAA            # TXDATA
    sd    x11, 0x08(x20)
    li    x13, 500000
lbl_spi_wait:
    lw    x11, 0x04(x20)        # STATUS
    andi  x11, x11, 2           # bit1 = DONE
    bne   x11, x0, lbl_spi_done
    addi  x13, x13, -1
    bne   x13, x0, lbl_spi_wait
lbl_spi_done:
    lw    x30, 0x0C(x20)        # RXDATA
    mv    x10, x30
    call  lbl_hex
    la    x10, str_nl
    call  lbl_puts

    # 7) summary
    la    x10, str_done
    call  lbl_puts

lbl_loop:
    li    x11, 0x0B
    sd    x11, 0x00(x16)
    j     lbl_loop

# lbl_puts: x10 = pointer to NUL-terminated string, prints to UART
# Clobbers x11/x12/x13/x15. Preserves x10/x16/x18/x19/x30/x31.
lbl_puts:
    mv    x15, x1
    mv    x11, x10
lbl_puts_loop:
    lb    x12, 0(x11)
    beq   x12, x0, lbl_puts_done
lbl_puts_wait:
    lw    x13, 0x08(x18)
    andi  x13, x13, 1
    beq   x13, x0, lbl_puts_wait
    sb    x12, 0(x18)
    addi  x11, x11, 1
    j     lbl_puts_loop
lbl_puts_done:
    mv    x1, x15
    ret

# lbl_hex: x10 = 64-bit value, prints 16 hex digits MSB first
# Clobbers x11/x13/x24/x25/x27. Preserves x10/x16/x18/x19/x30/x31.
lbl_hex:
    mv    x27, x10
    addi  x13, x0, 15
lbl_hex_loop:
    slli  x25, x13, 2
    srl   x25, x27, x25
    andi  x25, x25, 0x0F
    addi  x24, x0, 10
    blt   x25, x24, lbl_hex_dec
    addi  x25, x25, 55
    j     lbl_hex_emit
lbl_hex_dec:
    addi  x25, x25, 48
lbl_hex_emit:
    mv    x10, x25
    lw    x11, 0x08(x18)
    andi  x11, x11, 1
    beq   x11, x0, lbl_hex_emit
    sb    x10, 0(x18)
    addi  x13, x13, -1
    bge   x13, x0, lbl_hex_loop
    mv    x10, x27
    ret

str_greeting:
    .asciz "Phase 11 (Peripheral test)\n"
str_gpio_on:
    .asciz "  GPIO: all LEDs on, SW = "
str_jtag:
    .asciz "  JTAG TAP_STATUS: 0x"
str_xadc:
    .asciz "  XADC FIFO data: 0x"
str_eth:
    .asciz "  ETH: "
str_link_up:
    .asciz "LINK UP\n"
str_link_down:
    .asciz "LINK DOWN (no peer)\n"
str_spi:
    .asciz "  SPI RX: 0x"
str_done:
    .asciz "ALL PERIPH TEST DONE\n"
str_nl:
    .asciz "\n"
