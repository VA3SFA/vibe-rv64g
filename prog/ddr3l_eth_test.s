# ============================================================================
# DDR3L + Ethernet + GPIO Test for ARTY A7 100T
# Build: make build SRC=prog/ddr3l_eth_test.s
# ============================================================================

.global _start
_start:
    # ---- Set up base addresses (following eth_net.s convention) ----
    # lui immediate sets upper 20 bits (shifted left 12)
    # 0x40000000 = 0x40000 << 12, so lui x18, 0x40000
    # 0x40006000 = 0x40006 << 12, so lui x19, 0x40006
    # 0x40002000 = 0x40002 << 12, so lui x20, 0x40002
    # 0x40008000 = 0x40008 << 12, so lui x21, 0x40008

    lui    x18, 0x40000      # UART  0x40000000
    ori    x18, x18, 0       # UART base = 0x40000000 (lower 12 bits = 0)

    lui    x19, 0x40006      # MAC   0x40006000
    ori    x19, x19, 0       # MAC base = 0x40006000

    lui    x20, 0x40002      # GPIO  0x40002000
    ori    x20, x20, 0       # GPIO base = 0x40002000

    lui    x21, 0x40008      # DDR3L 0x40008000
    ori    x21, x21, 0       # DDR3L base = 0x40008000

    # ---- Set up stack pointer (0x7800) ----
    # eth_net.s uses: mov x2, stack_base
    # The assembler resolves 'stack_base' label address via auipc+addi
    la x2, stack_base  # x2 = stack_base (0x7800)

    # TX_START is at MAC + 0xF00 = 0x40006F00; 0xF00 does not fit imm-12,
    # so compute the absolute address once (pc-independent lui+addi):
    lui    x14, 0x40007     # 0x40007 << 12 = 0x40007000
    addi   x14, x14, -0x100  # 0x40007000 - 0x100 = 0x40006F00 (TX_START)

    # ---- Set x6 = rxbuf, x7 = txbuf (firmware convention) ----
    # rxbuf and txbuf must be defined as labels in the data section
    la x6, rxbuf  # x6 = rxbuf address
    la x7, txbuf  # x7 = txbuf address

    # ---- 1. DDR3L MMIO Test ----
    # Output: "DDR3L INIT\n"
    # mov x10, msg_ddr3l_init; call lbl_puts
    la x10, msg_ddr3l_init
    call   lbl_puts

    # Write CMD_NOP (0x0) to command register at offset 0x00
    addi   x10, x0, 0        # x10 = 0 (CMD_NOP)
    sd     x10, 0x00(x21)    # Write CMD_NOP

    # Read status register at offset 0x00
    ld     x10, 0x00(x21)    # Read status register

    # Write CMD_ACTIVE (0x2) with row address, col address, bank
    # Row address 0x0F to offset 0x04
    addi   x10, x0, 15       # row address = 15 (0x0F)
    sd     x10, 0x04(x21)    # Write row address

    # Column address 0x100 to offset 0x08
    addi   x10, x0, 256      # col address = 256 (0x100)
    sd     x10, 0x08(x21)    # Write column address

    # Bank 0x00 to offset 0x0C
    addi   x10, x0, 0        # bank = 0
    sd     x10, 0x0C(x21)    # Write bank

    # Write CMD_ACTIVE (0x2) to command register
    addi   x10, x0, 2        # CMD_ACTIVE = 2
    sd     x10, 0x00(x21)    # Write CMD_ACTIVE

    # ---- Poll until busy flag (bit 0) is set ----
    # Poll timeout value (1000000)
    li x11, 1000000  # poll timeout (auipc+addi form)

poll_ddr3l_busy:
    ld     x10, 0x00(x21)    # Read status
    andi   x10, x10, 1       # Check busy flag (bit 0)
    bne    x10, x0, ddr3l_busy_ok  # If busy=1, we're good
    addi   x11, x11, -1      # Decrement timeout
    bne    x11, x0, poll_ddr3l_busy  # If timeout != 0, continue

    # Timeout - DDR3L didn't become busy
    j      ddr3l_timeout

ddr3l_busy_ok:

    # ---- Wait for busy flag to clear (operation complete) ----
poll_ddr3l_done:
    ld     x10, 0x00(x21)    # Read status
    andi   x10, x10, 1       # Check busy flag
    beq    x10, x0, ddr3l_done  # When busy=0, done
    j      poll_ddr3l_done

ddr3l_done:

    # ---- Write CMD_MODE_REG (0x7) with mode value 0x00 ----
    addi   x10, x0, 7        # CMD_MODE_REG = 7
    sd     x10, 0x00(x21)    # Write CMD_MODE_REG

    # Write mode value 0x00 to mode register (offset 0x10)
    addi   x10, x0, 0        # mode value = 0
    sd     x10, 0x10(x21)    # Write mode value

    # ---- Read status register to verify controller ready ----
poll_ddr3l_ready:
    ld     x10, 0x00(x21)    # Read status
    andi   x10, x10, 1       # Check busy flag
    beq    x10, x0, ddr3l_ready  # When busy=0, controller ready
    j      poll_ddr3l_ready

ddr3l_ready:

    # ---- 2. Ethernet MAC Test ----
    # Output: "ETH MAC ENABLE\n"
    la x10, msg_eth_enable
    call   lbl_puts

    # Read MAC STATUS register (offset 0x004)
    lw     x13, 0x004(x19)   # Read STATUS register
    andi   x13, x13, 1       # Check CRS (bit 0)

    # Write CONTROL register (offset 0x000) with 0x0E (MAC_EN|RX_EN|TX_EN)
    addi   x10, x0, 14       # 0x0E = 14 (MAC_EN|RX_EN|TX_EN)
    sd     x10, 0x000(x19)   # Write CONTROL = 0x0E

    # ---- Wait stabilization using software loop (200ms @ 50MHz) ----
    # Nested loop: outer 100 * inner 100000 = 10M ticks = 200ms at 50MHz
    li x15, 100  # Outer loop counter
dw_outer:
    li x16, 100000  # Inner loop counter
dw_inner:
    addi   x16, x16, -1      # Decrement inner counter
    bne    x16, x0, dw_inner  # If inner != 0, continue
    addi   x15, x15, -1      # Decrement outer counter
    bne    x15, x0, dw_outer  # If outer != 0, continue

    # Read MAC STATUS again and check CRS bit
    lw     x13, 0x004(x19)   # Read STATUS
    andi   x13, x13, 1       # Check CRS (bit 0)

    # Determine link status and output appropriate message
    beq    x13, x0, link_down  # If CRS=0, link down

link_up:
    # CRS is high - link up
    la x10, msg_link_up
    call   lbl_puts
    j      eth_tx_test

link_down:
    # CRS is low - link down
    la x10, msg_link_down
    call   lbl_puts
    j      eth_test_done_output

    # ---- 3. TX test ----
eth_tx_test:
    # Trigger TX transmission with minimal frame
    # Clear TX_DONE sticky by writing 0 to TX_START
    sd     x0, 0x00(x14)    # TX_START: clear TX_DONE sticky

    # Write minimal frame to TX FIFO (offset 0x600)
    # For minimal test, push 8 bytes (1 burst) and trigger transmission
    li x12, 8  # 8 bytes = 1 burst (auipc+addi form)

lbl_tx_push:
    beq    x12, x0, lbl_tx_done
    # Push 8 bytes to TX FIFO
    # Use pattern byte 0xDE
    addi   x13, x0, 0xDE     # pattern byte 0xDE (222, fits in 12 bits)
    sd     x13, 0x600(x19)   # Push 8 bytes to TX FIFO
    addi   x12, x12, -8      # Decrement counter by 8
    j      lbl_tx_push

lbl_tx_done:
    # Trigger TX transmission by writing to TX_START
    addi   x10, x0, 1        # TX_START = 1
    sd     x10, 0x00(x14)   # Write TX_START (starts transmission)

    # ---- Wait for TX_DONE (bit 4) sticky ----
poll_tx_done:
    lw     x13, 0x004(x19)   # Read STATUS
    andi   x13, x13, 0x10    # Check bit 4 (TX_DONE)
    beq    x13, x0, poll_tx_done  # Wait until TX_DONE=1

    # ---- 4. GPIO LED Test and Final UART Output ----
    # Write 0x09 to LED_OUT to set phase code
    addi   x10, x0, 9        # x10 = 9
    sd     x10, 0x00(x20)    # LED_OUT = 9

    # Write 0x01, 0x02, 0x04, 0x08 sequentially to test each LED
    addi   x10, x0, 1        # x10 = 1
    sd     x10, 0x00(x20)    # LED_OUT = 1 (test LED0)

    addi   x10, x0, 2        # x10 = 2
    sd     x10, 0x00(x20)    # LED_OUT = 2 (test LED1)

    addi   x10, x0, 4        # x10 = 4
    sd     x10, 0x00(x20)    # LED_OUT = 4 (test LED2)

    addi   x10, x0, 8        # x10 = 8
    sd     x10, 0x00(x20)    # LED_OUT = 8 (test LED3)

    # Read GPIO input switches
    lw     x10, 0x04(x20)    # Read GPIO switches

    # Output: "ETH TEST DONE\n"
    la x10, msg_eth_test_done
    call   lbl_puts

    # End with infinite loop
lbl_end:
    j      lbl_end

# ---- ddr3l_timeout: timeout handler for DDR3L poll ----
ddr3l_timeout:
    # Output timeout message and end
    j      lbl_end

# ---- eth_test_done_output: post-MAC test output and GPIO section ----
eth_test_done_output:
    # Output: "ETH TEST DONE\n" already sent by code at lbl_puts
    # Continue to GPIO LED test and final output
    j      gpio_and_final_output

# ---- gpio_and_final_output: GPIO LED test and final UART output ----
gpio_and_final_output:
    # Write 0x09 to LED_OUT to set phase code
    addi   x10, x0, 9        # x10 = 9
    sd     x10, 0x00(x20)    # LED_OUT = 9

    # Write 0x01, 0x02, 0x04, 0x08 sequentially to test each LED
    addi   x10, x0, 1        # x10 = 1
    sd     x10, 0x00(x20)    # LED_OUT = 1 (test LED0)

    addi   x10, x0, 2        # x10 = 2
    sd     x10, 0x00(x20)    # LED_OUT = 2 (test LED1)

    addi   x10, x0, 4        # x10 = 4
    sd     x10, 0x00(x20)    # LED_OUT = 4 (test LED2)

    addi   x10, x0, 8        # x10 = 8
    sd     x10, 0x00(x20)    # LED_OUT = 8 (test LED3)

    # Read GPIO input switches
    lw     x10, 0x04(x20)    # Read GPIO switches

    # Output: "ETH TEST DONE\n" - already sent above
    # (The code above at lbl_puts already outputs it)

    # End with infinite loop
    j      lbl_end

# ---- Helpers ----
# lbl_emit: x12 = byte; wait UART tx_ready, store. Leaf; clobbers x5.
lbl_emit:
lbl_emit_w:
    lw   x5, 0x008(x18)         # UART STATUS
    andi x5, x5, 1              # bit0 tx_ready
    beq  x5, x0, lbl_emit_w
    sb   x12, 0x000(x18)        # UART TXDATA (byte)
    ret

# lbl_puts: x10 = NUL-terminated ptr. Clobbers x5,x10,x12. Saves ra.
lbl_puts:
    addi sp, sp, -16
    sd   ra, 0(sp)
lbl_puts_l:
    lbu  x12, 0(x10)
    beq  x12, x0, lbl_puts_d
    call lbl_emit
    addi x10, x10, 1
    j    lbl_puts_l
lbl_puts_d:
    ld   ra, 0(sp)
    addi sp, sp, 16
    ret

# ---- Data area with string and label definitions ----
# rxbuf and txbuf labels must be defined for mov instruction resolution
.org 0x7000
rxbuf:                        # Receive buffer (0x7000..0x73FF) - for mov x6, rxbuf
.org 0x7400
txbuf:                        # TX buffer (0x7400..0x75FF) - for mov x7, txbuf

# String constants (addresses computed by assembler during pass 1)
.org 0x7800
stack_base:                   # Stack grows down from here

msg_ddr3l_init:
    .asciz "DDR3L INIT\n"

msg_eth_enable:
    .asciz "ETH MAC ENABLE\n"

msg_link_up:
    .asciz "LINK STATUS: UP\n"

msg_link_down:
    .asciz "LINK STATUS: DOWN\n"

msg_eth_test_done:
    .asciz "ETH TEST DONE\n"
