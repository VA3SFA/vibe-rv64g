# ============================================================================
# RV64G Phase 11 (SPI) program for the ARTY A7.
#
# Exercises the SPI master MMIO (0x40007000): SSD1306-class OLED init sequence
# (DC=0 commands), plus a microSD CMD0/CMD8 probe (DC=0 commands). The board
# has no SPI peripheral wired by default, so the RX bytes reflect whatever the
# pins float at (usually 0x00); the test verifies the whole control path
# (EN / CTRL / TXDATA / STATUS / RXDATA) end to end. LED code = 0x0B.
#
# Registers:
#   x16 = GPIO base, x18 = UART base, x20 = SPI base
#   x10 = puts/hex arg, x11/x12/x13 = scratch
#   Helper clobbers: x11/x12/x13/x15/x26/x24/x25/x27
# ============================================================================

.global _start
_start:
    lui   x16, 0x40002       # GPIO base  0x40002000
    lui   x18, 0x40000       # UART base  0x40000000
    lui   x20, 0x40007       # SPI base   0x40007000

    # phase code = 0x0B
    li    x11, 0x0B
    sd    x11, 0x00(x16)

    la    x10, str_greeting
    call  lbl_puts

    # ---- 1) SSD1306 init (commands, DC=0) ----
    li    x12, 0              # DC = 0 (command)
    li    x10, 0x00           # CTRL: EN=0 for now (RES_N not set yet)
    sd    x10, 0x00(x20)
    # hold RES_N low (active) for a short pulse: CTRL = EN | RES_N=0 = 0x01
    li    x10, 0x01
    sd    x10, 0x00(x20)
    li    x13, 200000
lbl_res_wait:
    addi  x13, x13, -1
    bne   x13, x0, lbl_res_wait
    # release RES_N: CTRL = EN | RES_N=1 = 0x09
    li    x10, 0x09
    sd    x10, 0x00(x20)

    # OLED init commands
    la    x10, str_init_start
    call  lbl_puts
    li    x10, 0xAE
    call  lbl_spi_send
    li    x10, 0xD5
    call  lbl_spi_send
    li    x10, 0x80
    call  lbl_spi_send
    li    x10, 0xA3
    call  lbl_spi_send
    li    x10, 0x40
    call  lbl_spi_send
    li    x10, 0x8D
    call  lbl_spi_send
    li    x10, 0x14
    call  lbl_spi_send
    li    x10, 0x20
    call  lbl_spi_send
    li    x10, 0x02
    call  lbl_spi_send
    li    x10, 0xB1
    call  lbl_spi_send
    li    x10, 0xB5
    call  lbl_spi_send
    li    x10, 0x7C
    call  lbl_spi_send
    li    x10, 0xBA
    call  lbl_spi_send
    li    x10, 0x00
    call  lbl_spi_send
    li    x10, 0xA1
    call  lbl_spi_send
    li    x10, 0xC8
    call  lbl_spi_send
    li    x10, 0x13
    call  lbl_spi_send
    li    x10, 0xDA
    call  lbl_spi_send
    li    x10, 0x12
    call  lbl_spi_send
    li    x10, 0x81
    call  lbl_spi_send
    li    x10, 0xCF
    call  lbl_spi_send
    li    x10, 0xD9
    call  lbl_spi_send
    li    x10, 0xF1
    call  lbl_spi_send
    li    x10, 0xDB
    call  lbl_spi_send
    li    x10, 0x40
    call  lbl_spi_send
    li    x10, 0xA4
    call  lbl_spi_send
    li    x10, 0xA6
    call  lbl_spi_send
    li    x10, 0xAF
    call  lbl_spi_send
    la    x10, str_init_done
    call  lbl_puts

    # ---- 2) microSD probe: CMD0 then CMD8, print the last RX byte ----
    la    x10, str_probe
    call  lbl_puts
    li    x10, 0x40           # CMD0 (GO_IDLE_STATE)
    call  lbl_spi_send
    lw    x10, 0x0C(x20)        # RXDATA
    call  lbl_puts_rx

    li    x10, 0x48           # CMD8 (SEND_IF_COND)
    call  lbl_spi_send
    lw    x10, 0x0C(x20)        # RXDATA
    call  lbl_puts_rx

    la    x10, str_done
    call  lbl_puts

lbl_loop:
    li    x11, 0x0B
    sd    x11, 0x00(x16)
    j     lbl_loop

# lbl_spi_send: x10 = byte to send; x12 = DC flag (0 = command/DC=0, 1 = data/DC=1)
# clobbers x11/x13/x15
lbl_spi_send:
    mv    x15, x1
    li    x11, 0x09            # CTRL: EN=1, RES_N=1
    andi  x12, x12, 1
    slli  x12, x12, 1           # DC bit (bit 1) = 0 or 2
    or    x11, x11, x12
    sd    x11, 0x00(x20)        # write CTRL
    mv    x11, x10              # byte
    sd    x11, 0x08(x20)        # write TXDATA (starts the transfer)
    li    x13, 1000000          # wait budget
lbl_wait_done:
    lw    x11, 0x04(x20)        # STATUS
    andi  x11, x11, 2           # bit1 = DONE
    bne   x11, x0, lbl_wait_done_ok
    addi  x13, x13, -1
    bne   x13, x0, lbl_wait_done
lbl_wait_done_ok:
    mv    x1, x15
    ret

# lbl_puts_rx: x10 = RX byte (0..255), prints "RX=0xNN\n"
# clobbers x11/x13/x15/x14/x24/x25/x27; preserves x31..x30 (values held across
# the nested helper calls) and x1 (restored)
lbl_puts_rx:
    mv    x31, x1              # save ra in a preserved register
    mv    x30, x10             # save the RX byte in a preserved register
    la    x10, str_rx
    call  lbl_puts
    mv    x10, x30
    call  lbl_hex
    la    x10, str_nl
    call  lbl_puts
    mv    x1, x31
    ret

# lbl_puts: x10 = pointer to NUL-terminated string, prints to UART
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
    .asciz "Phase 11 (SPI)\n"
str_init_start:
    .asciz "  OLED init: "
str_init_done:
    .asciz "done\n"
str_probe:
    .asciz "  microSD probe:\n"
str_rx:
    .asciz "  RX=0x"
str_done:
    .asciz "SPI TEST DONE\n"
str_nl:
    .asciz "\n"
