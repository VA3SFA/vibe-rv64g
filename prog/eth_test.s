# =============================================================================
# RV64G Phase 9 Ethernet network test for the ARTY A7 (DP83848J PHY, MII).
#
# Behaviour:
#   1. Print a greeting over UART (115200 8N1), proving the core runs.
#   2. Enable the Ethernet MAC (CONTROL: bit1 MAC_EN | bit2 RX_EN | bit3 TX_EN).
#   3. Time-based link poll: wait up to ~5 s (mtime @ 50 MHz) for STATUS bit0
#      (CRS) to assert — the DP83848J needs ~1-2 s to auto-negotiate after its
#      100 us boot-time PHY reset, so a fixed small iteration count is useless.
#      Print "LINK UP" or "LINK DOWN (no peer / timeout)".
#   4. Light the four mono LEDs as a 4-bit binary phase code (0x09).
#
# Build:  make build SRC=prog/eth_test.s   (regenerates src/fabric/program_pkg.vhdl)
# Program: make program
#
# Registers:
#   x1  = ra (call/ret)
#   x10 = scratch (puts pointer / arg)
#   x11 = scratch (phase code / CONTROL value)
#   x12 = scratch
#   x13 = scratch (STATUS read / mtime read)
#   x16 = GPIO base (0x40002000)
#   x18 = UART base (0x40000000)
#   x19 = MAC base  (0x40006000)
#   x21 = mtime start (link poll)
#   x22 = mtime deadline (link poll)
# =============================================================================
_start:
    lui  x16, 0x40002      # GPIO base 0x40002000
    lui  x18, 0x40000      # UART base 0x40000000
    lui  x19, 0x40006      # MAC base  0x40006000

    # greeting (proving the core runs and UART works)
    mov  x10, str_greeting
    call lbl_puts

    # enable the MAC (CONTROL): bit1 MAC_EN | bit2 RX_EN | bit3 TX_EN = 0x0E
    # (bit0 PHY reset pulse and bit4 sticky-clear are left 0)
    mov  x11, 0x0E
    sd   x11, 0x000(x19)

    # ---- time-based link poll ------------------------------------------------
    # mtime free-runs at the 50 MHz core clock (1 tick = 20 ns). The PHY needs
    # ~1-2 s to auto-negotiate after its 100 us boot reset, so poll STATUS bit0
    # (CRS) until it asserts OR a ~5 s deadline (250,000,000 ticks) expires.
    csrr x21, mtime            # x21 = start tick
    mov  x22, 250000000        # x22 = 5 s worth of ticks
    add  x22, x21, x22         # x22 = deadline tick
lbl_poll:
    lw   x13, 0x004(x19)       # STATUS read
    andi x13, x13, 1           # bit0 = CRS (link)
    bne  x13, x0, lbl_link_up
    csrr x13, mtime
    blt  x13, x22, lbl_poll    # not yet past deadline -> keep polling
    # timeout: no link within 5 s
    mov  x10, str_link_down
    call lbl_puts
    j    lbl_led
lbl_link_up:
    mov  x10, str_link_up
    call lbl_puts

lbl_led:
    # Phase 9 (Ethernet MAC) = 0b1001 -> LED0 and LED3 on
    mov  x11, 0x09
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
.asciz "Phase 9 (Ethernet) net test\n"
str_link_up:
.asciz "LINK UP\n"
str_link_down:
.asciz "LINK DOWN (no peer / 5s timeout)\n"