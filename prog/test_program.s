# ============================================================================
# RV64G test program for the ARTY A7 RV64G core.
#
# Flow:
#   1. Setup: GPIO/UART/XADC bases, mtvec = ISR, arm the timer.
#   2. Print a greeting and run self-tests over UART:
#        - MUL: 1000 * 300 = 300000
#        - DIV: 0xFFFFF / 0x123 = 3603
#        - REM: 0x100000 % 0x7 = 4
#        - XADC temperature (channel 0) and VCCINT (channel 1), 12-bit samples
#   3. Arm the timer (mtimecmp = mtime + PERIOD) and enable interrupts.
#   4. Infinite mirror loop: switches -> GPIO LEDs, blink toggled by the ISR.
#
# Registers:
#   x1         = ra (return address, set by call)
#   x10        = arg (value to print / string pointer)
#   x11-x15    = scratch (helpers and ISR may clobber these)
#   x16        = GPIO base   (0x40002000)
#   x17        = BLINK base  (0x1000)  -- 64-bit blink state word
#   x18        = UART base   (0x40000000)
#   x19        = XADC base   (0x40004000)
#   x20        = timer period = 2^21 cycles (~42 ms at 50 MHz)
#   x21-x31    = unused
#
# UART: 115200 8N1. Writes to TXDATA (+0x00) are dropped silently when the
# transmitter is busy, so every byte is written while polling STATUS bit 0.
# ============================================================================

# ----------------------------------------------------------------------------
# start
# ----------------------------------------------------------------------------
_start:
    lui  x18, 0x40000     # UART base 0x40000000
    lui  x19, 0x40004     # XADC base 0x40004000
    lui  x16, 0x40002     # GPIO base 0x40002000
    lui  x17, 0x1         # BLINK base 0x1000 (zero-initialized in BRAM)
    mov  x20, 0x200000    # period = 2^21 cycles

    # install the trap vector
    mov  x11, lbl_isr_entry
    csrw mtvec, x11

    # enable the machine timer interrupt (MTIE = bit 7 of mie). MIE stays
    # off until the end of the setup so the printout sequence is not
    # interrupted (the ISR clobbers x10-x15).
    csrr x10, mie
    addi x10, x10, 0x80
    csrw mie, x10

    # --- print greeting + self-tests ---------------------------------------
    mov  x10, str_greeting
    call lbl_puts

    mov  x10, str_mul
    call lbl_puts
    mov  x11, 1000
    mov  x12, 300
    mul  x10, x11, x12
    call lbl_print_dec
    mov  x10, str_newline
    call lbl_puts

    mov  x10, str_div
    call lbl_puts
    mov  x11, 0xFFFFF
    mov  x12, 0x123
    div  x10, x11, x12
    call lbl_print_dec
    mov  x10, str_newline
    call lbl_puts

    mov  x10, str_rem
    call lbl_puts
    mov  x11, 0x100000
    mov  x12, 0x7
    rem  x10, x11, x12
    call lbl_print_dec
    mov  x10, str_newline
    call lbl_puts

    # XADC temperature channel (channel 0 -> CTRL 0b1)
    mov  x10, str_temp
    call lbl_puts
    mov  x11, 1
    sd   x11, 0x08(x19)     # XADC CTRL (start, channel 0)
lbl_wait_temp:
    lw   x13, 0x04(x19)     # XADC STATUS
    andi x13, x13, 0x80     # bit7 = ready (fifo count > 0)
    beq  x13, x0, lbl_wait_temp
    ld   x10, 0x00(x19)     # XADC DATA (bits[16:5] = sample)
    srli x10, x10, 5
    call lbl_print_dec
    mov  x10, str_newline
    call lbl_puts

    # XADC VCCINT channel (channel 1 -> CTRL 0b11)
    mov  x10, str_vccint
    call lbl_puts
    mov  x11, 3
    sd   x11, 0x08(x19)     # XADC CTRL (start, channel 1)
lbl_wait_vccint:
    lw   x13, 0x04(x19)     # XADC STATUS
    andi x13, x13, 0x80
    beq  x13, x0, lbl_wait_vccint
    ld   x10, 0x00(x19)     # XADC DATA
    srli x10, x10, 5
    call lbl_print_dec
    mov  x10, str_newline
    call lbl_puts

    # --- arm the timer and enable interrupts --------------------------------
    csrr x10, mtime
    add  x10, x10, x20       # mtime + PERIOD
    csrw mtimecmp, x10

    csrr x10, mstatus
    addi x10, x10, 0x08      # MIE = bit 3
    csrw mstatus, x10

    # --- infinite mirror loop ----------------------------------------------
lbl_main_loop:
    lw   x10, 0x04(x16)      # switches
    ld   x11, 0(x17)         # blink state word
    slli x12, x11, 22        # blink bit0 -> LED0 red (bit 22)
    or   x12, x10, x12
    sd   x12, 0x00(x16)      # LED_OUT
    j    lbl_main_loop

# ----------------------------------------------------------------------------
# ISR: toggle blink, mirror the switches, re-arm the timer.
# ----------------------------------------------------------------------------
lbl_isr_entry:
    ld   x11, 0(x17)         # blink state
    xori x11, x11, 1         # toggle bit 0
    sd   x11, 0(x17)

    lw   x10, 0x04(x16)      # switches
    ld   x11, 0(x17)         # fresh blink state
    slli x12, x11, 22
    or   x12, x10, x12
    sd   x12, 0x00(x16)      # LED_OUT

    csrr x10, mtime
    add  x10, x10, x20
    csrw mtimecmp, x10

    mret

# ----------------------------------------------------------------------------
# helpers
# ----------------------------------------------------------------------------

# puts: x10 = pointer to NUL-terminated string, prints to UART.
# Clobbers x11-x13.
lbl_puts:
    mov  x11, x10
lbl_puts_loop:
    lb   x12, 0(x11)
    beq  x12, x0, lbl_puts_done
lbl_puts_wait:
    lw   x13, 0x08(x18)      # UART STATUS
    andi x13, x13, 1         # bit0 = tx_ready
    beq  x13, x0, lbl_puts_wait
    sb   x12, 0(x18)         # UART TXDATA (byte)
    addi x11, x11, 1
    j    lbl_puts_loop
lbl_puts_done:
    ret

# print_dec: x10 = unsigned 32-bit value, prints as decimal.
# Clobbers x11-x15. Buffer at 0x0800 (BRAM), MSB-first.
lbl_print_dec:
    mov  x14, x10           # value copy
    mov  x13, 10            # divisor
    mov  x12, 0x0800        # cursor (buffer start)
    mov  x11, x12           # start backup
    beq  x14, x0, lbl_print_zero
lbl_pd_loop:
    rem  x15, x14, x13
    addi x15, x15, 48       # '0'
    sb   x15, 0(x12)        # store LSB-first digit
    addi x12, x12, 1
    divu x14, x14, x13
    bne  x14, x0, lbl_pd_loop
    j    lbl_pd_reverse
lbl_print_zero:
    addi x15, x0, 48        # '0'
    sb   x15, 0(x12)
    addi x12, x12, 1
lbl_pd_reverse:
    beq  x12, x11, lbl_pd_done
    addi x12, x12, -1
    lb   x15, 0(x12)
lbl_pd_wait:
    lw   x13, 0x08(x18)     # UART STATUS
    andi x13, x13, 1
    beq  x13, x0, lbl_pd_wait
    sb   x15, 0(x18)
    j    lbl_pd_reverse
lbl_pd_done:
    ret

# ----------------------------------------------------------------------------
# strings (placed after the code; addresses shown in the .listing)
# ----------------------------------------------------------------------------
str_greeting:
.asciz "CPU BIST OK\n"
str_mul:
.asciz "MUL: "
str_div:
.asciz "DIV: "
str_rem:
.asciz "REM: "
str_temp:
.asciz "TEMP (12-bit): "
str_vccint:
.asciz "VCCINT (12-bit): "
str_newline:
.asciz "\n"
