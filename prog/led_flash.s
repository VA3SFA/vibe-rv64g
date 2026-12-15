# =============================================================================
# RV64G Phase-display test program for the ARTY A7.
#
# Behaviour:
#   1. Print a greeting over UART (115200 8N1), proving the core runs.
#   2. Enable the Ethernet MAC (CONTROL: bit1 MAC_EN | bit2 RX_EN | bit3 TX_EN).
#   3. Settle briefly after the boot-time PHY reset, then poll STATUS bit0 (CRS)
#      for a link and print the result over UART.
#   4. Light the four mono LEDs as a 4-bit binary number = the phase code
#      currently being worked on (LED0 = bit 0, ..., LED3 = bit 3).
#      The value is re-emitted every iteration so the board always shows
#      the active phase, even after a reprogram.
#
# Phase code reference:
#   0 = idle / nothing started
#   7 = DDR3L controller
#   8 = documentation package
#   9 = Ethernet MAC
#  12 = hardware JTAG chain
#
# Registers:
#   x1         = ra (return address, set by call)
#   x10        = scratch (puts pointer / greeting arg)
#   x11        = phase code (stored in x11, re-written to LED_OUT each loop)
#   x12        = loop counter (counter for settle/poll)
#   x13        = scratch (poll result / STATUS read)
#   x16        = GPIO base   (0x40002000)
#   x18        = UART base   (0x40000000)
#   x19        = MAC base    (0x40006000)
# =============================================================================

.global _start
_start:
    lui  x16, 0x40002      # GPIO base 0x40002000
    lui  x18, 0x40000      # UART base 0x40000000
    lui  x19, 0x40006      # MAC base  0x40006000

    # greeting (proving the core runs and UART works)
    la x10, str_greeting
    call lbl_puts

    # enable the MAC (CONTROL): bit1 MAC_EN | bit2 RX_EN | bit3 TX_EN = 0x0E
    # (bit0 PHY reset pulse and bit4 sticky-clear are left 0)
    li x11, 0x0E
    sd   x11, 0x000(x19)

    # settle: let the boot-time PHY reset (~100 us) settle before polling
    li x12, 1000
lbl_settle:
    addi x12, x12, -1
    bne  x12, x0, lbl_settle

    # poll STATUS bit0 (CRS) for up to 1000 iterations
    li x12, 1000
lbl_poll_status:
    lw   x13, 0x004(x19)   # STATUS read
    andi x13, x13, 1       # bit0 = CRS (link)
    bne  x13, x0, lbl_link_up
    addi x12, x12, -1
    bne  x12, x0, lbl_poll_status
    la x10, str_link_down
    call lbl_puts
    j    lbl_loop
lbl_link_up:
    la x10, str_link_up
    call lbl_puts

    # Phase 9 (Ethernet MAC) = 0b1001 -> LED0 and LED3 on
    li x11, 0x09

lbl_loop:
    sd   x11, 0x00(x16)
    j    lbl_loop

# -----------------------------------------------------------------------------
# puts: x10 = pointer to NUL-terminated string, prints it to UART.
# Clobbers x11-x13.
# -----------------------------------------------------------------------------
lbl_puts:
    mv x11, x10
lbl_puts_loop:
    lb   x12, 0(x11)
    beq  x12, x0, lbl_puts_done
lbl_puts_wait:
    lw   x13, 0x08(x18)     # UART STATUS
    andi x13, x13, 1        # bit0 = tx_ready
    beq  x13, x0, lbl_puts_wait
    sb   x12, 0(x18)        # UART TXDATA (byte)
    addi x11, x11, 1
    j    lbl_puts_loop
lbl_puts_done:
    ret

# -----------------------------------------------------------------------------
# strings
# -----------------------------------------------------------------------------
str_greeting:
.asciz "Phase 9 (Ethernet)\n"
str_link_up:
.asciz "LINK UP\n"
str_link_down:
.asciz "LINK DOWN (no peer)\n"
