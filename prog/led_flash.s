# =============================================================================
# RV64G Phase-display test program for the ARTY A7.
#
# Behaviour:
#   1. Print a greeting over UART (115200 8N1), proving the core runs.
#   2. Light the four mono LEDs as a 4-bit binary number = the phase code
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
#   x16        = GPIO base   (0x40002000)
#   x18        = UART base   (0x40000000)
# =============================================================================
_start:
    lui  x16, 0x40002      # GPIO base 0x40002000
    lui  x18, 0x40000      # UART base 0x40000000

    # greeting (proving the core runs and UART works)
    mov  x10, str_greeting
    call lbl_puts

    # Phase 12 (hardware JTAG chain) = 0b1100 -> LED2 and LED3 on
    mov  x11, 0x0c
    sd   x11, 0x00(x16)

lbl_loop:
    sd   x11, 0x00(x16)
    j    lbl_loop

# -----------------------------------------------------------------------------
# puts: x10 = pointer to NUL-terminated string, prints it to UART.
# Clobbers x11-x13.
# -----------------------------------------------------------------------------
lbl_puts:
    mov  x11, x10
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
.asciz "Phase 12 (JTAG)\n"
