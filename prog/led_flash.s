# =============================================================================
# RV64G LED-flash test program for the ARTY A7.
#
# Behaviour:
#   1. Print a greeting over UART (115200 8N1), proving the core runs.
#   2. Arm the machine timer (mtimecmp = mtime + PERIOD) and enable MIE.
#   3. Infinite loop: mirror the four switches onto the mono LEDs and rotate
#      a flashing LED through LEDs 0..3. The ISR (one per timer period)
#      rotates the flash mask stored in BRAM and re-arms the timer.
#   4. The LEDs rotate at 1/4 period (42 ms): LED0 -> LED1 -> LED2 -> LED3.
#
# Registers:
#   x1         = ra (return address, set by call)
#   x10-x15    = scratch (helpers and the ISR may clobber these)
#   x16        = GPIO base   (0x40002000)
#   x17        = flash-state BRAM base (0x1000)
#   x18        = UART base   (0x40000000)
#   x20        = timer period (2^21 cycles at 50 MHz ~= 42 ms)
#   x9         = wrap value for the mask rotation (8)
# =============================================================================
_start:
    lui  x16, 0x40002      # GPIO base 0x40002000
    lui  x17, 0x1          # flash-state base 0x1000 (BRAM, zero-initialized)
    lui  x18, 0x40000      # UART base 0x40000000
    mov  x20, 0x200000     # period = 2^21 cycles (~42 ms)
    mov  x9, 8             # wrap value for the mask rotation

    # install the trap vector and arm the machine timer
    mov  x11, lbl_isr_entry
    csrw mtvec, x11
    csrr x10, mie
    addi x10, x10, 0x80     # MTIE = bit 7 of mie
    csrw mie, x10

    # prime the flash mask (BRAM starts zeroed): LED0 flashes first
    mov  x11, 1
    sd   x11, 0(x17)

    # greeting (MIE is still off so puts cannot be interrupted)
    mov  x10, str_greeting
    call lbl_puts

    # arm the machine timer for the first flash rotation
    csrr x10, mtime
    add  x10, x10, x20      # mtime + PERIOD
    csrw mtimecmp, x10

    # enable the machine interrupt — the ISR takes over from here
    csrr x10, mstatus
    addi x10, x10, 0x08     # MIE = bit 3 of mstatus
    csrw mstatus, x10

    # The greeting already printed above (MIE was still off), so no printout
    # races the ISR. Enter the flash loop.
    j    lbl_main_loop

# -----------------------------------------------------------------------------
# Main loop: mirror switches -> mono LEDs, then overlay the rotating flash mask.
# -----------------------------------------------------------------------------
lbl_main_loop:
    lw   x10, 0x04(x16)     # switches (4 bits)
    ld   x11, 0(x17)        # rotating flash mask (bits 3:0) — written by the ISR
    or   x11, x10, x11      # mirror switches + flash the LED
    sd   x11, 0x00(x16)     # LED_OUT (mono LEDs b[3:0])
    j    lbl_main_loop

# -----------------------------------------------------------------------------
# ISR: rotate the flash mask and re-arm the timer.
# -----------------------------------------------------------------------------
lbl_isr_entry:
    sd   x10, 8(x17)        # save switches
    sd   x11, 16(x17)       # save flash

    ld   x11, 0(x17)        # current flash mask (0x01/0x02/0x04/0x08)
    beq  x11, x9, lbl_isr_wrap   # mask == 0x08 -> wrap to 0x01
    slli x11, x11, 1        # else rotate left (0x01->0x02->0x04->0x08)
    j    lbl_isr_store
lbl_isr_wrap:
    addi x11, x0, 1         # wrap: 0x01
lbl_isr_store:
    sd   x11, 0(x17)        # store new mask
    csrr x10, mtime
    add  x10, x10, x20      # mtime + PERIOD
    csrw mtimecmp, x10
    ld   x10, 8(x17)        # restore switches
    ld   x11, 16(x17)       # restore flash state
    mret

# -----------------------------------------------------------------------------
# puts: x10 = pointer to NUL-terminated string, prints it to UART.
# Clobbers x11-x13 (must not race the ISR — only called with MIE off).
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
.asciz "LED flash test\n"
