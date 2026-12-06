# ============================================================================
# RV64G Phase 6 (verification) program for the ARTY A7.
#
# Self-checking BIST executed on-board via JTAG.
# Prints PASS/FAIL per test over UART and a summary line.
# LED code = 0x06 (phase 6).
#
# Register map:
#   x1  = ra (return address)
#   x10 = expected (lbl_check arg), x11 = actual (arg), x12 = name ptr (arg)
#   x16 = GPIO base, x18 = UART base, x19 = data base (0x4000)
#   x21 = a / operand, x22 = b / operand, x23 = result / operand
#   x30 = pass counter, x31 = fail counter
#
# Helper clobbers: x11, x13, x24-x29 (callers must not rely on these across
# helper calls). Helpers preserve x10, x12, x16, x18, x19, x21, x22, x23, x30, x31.
# ============================================================================
_start:
    lui  x16, 0x40002       # GPIO base 0x40002000
    lui  x18, 0x40000       # UART base 0x40000000
    lui  x19, 0x4           # data base 0x4000

    addi x11, x0, 0x06
    sd   x11, 0x00(x16)

    # install trap vector
    mov  x11, lbl_trap_entry
    csrw mtvec, x11

    addi x30, x0, 0
    addi x31, x0, 0

    mov  x10, str_greeting
    call lbl_puts

    # ---------------- R-type ALU ----------------
    addi x21, x0, 1000
    addi x22, x0, 300
    add  x23, x21, x22
    addi x10, x0, 1300
    mov  x11, x23
    mov  x12, str_add
    call lbl_check

    addi x21, x0, 1000
    addi x22, x0, 300
    sub  x23, x21, x22
    addi x10, x0, 700
    mov  x11, x23
    mov  x12, str_sub
    call lbl_check

    addi x21, x0, 3
    addi x22, x0, 4
    sll  x23, x21, x22
    addi x10, x0, 48
    mov  x11, x23
    mov  x12, str_sll
    call lbl_check

    addi x21, x0, 100
    addi x22, x0, 4
    srl  x23, x21, x22
    addi x10, x0, 6
    mov  x11, x23
    mov  x12, str_srl
    call lbl_check

    addi x21, x0, -8
    addi x22, x0, 2
    sra  x23, x21, x22
    addi x10, x0, -2
    mov  x11, x23
    mov  x12, str_sra
    call lbl_check

    addi x21, x0, 7
    addi x22, x0, 10
    slt  x23, x21, x22
    addi x10, x0, 1
    mov  x11, x23
    mov  x12, str_slt
    call lbl_check

    addi x21, x0, 0x10
    addi x22, x0, 0x0F
    sltu x23, x21, x22
    addi x10, x0, 0
    mov  x11, x23
    mov  x12, str_sltu
    call lbl_check

    addi x21, x0, 0xFF
    addi x22, x0, 0x0F
    and  x23, x21, x22
    addi x10, x0, 0x0F
    mov  x11, x23
    mov  x12, str_and
    call lbl_check

    addi x21, x0, 0xF0
    addi x22, x0, 0x0F
    or   x23, x21, x22
    addi x10, x0, 0xFF
    mov  x11, x23
    mov  x12, str_or
    call lbl_check

    addi x21, x0, 0xFF
    addi x22, x0, 0x0F
    xor  x23, x21, x22
    addi x10, x0, 0xF0
    mov  x11, x23
    mov  x12, str_xor
    call lbl_check

    # ---------------- I-type ----------------
    addi x21, x0, 5
    addi x21, x21, 7
    addi x10, x0, 12
    mov  x11, x21
    mov  x12, str_addi
    call lbl_check

    addi x21, x0, 1
    slli x23, x21, 31
    ld   x10, 0x00e8(x19)
    mov  x11, x23
    mov  x12, str_slli
    call lbl_check

    addi x21, x0, 100
    srli x23, x21, 4
    addi x10, x0, 6
    mov  x11, x23
    mov  x12, str_srli
    call lbl_check

    addi x21, x0, -100
    srai x23, x21, 2
    ld   x10, 0x00b0(x19)
    mov  x11, x23
    mov  x12, str_srai
    call lbl_check

    addi x21, x0, 7
    addi x22, x0, 10
    slti x23, x21, 10
    addi x10, x0, 1
    mov  x11, x23
    mov  x12, str_slti
    call lbl_check

    ld   x21, 0x00b8(x19)
    addi x22, x0, 0x10
    sltiu x23, x21, 0x10
    addi x10, x0, 0
    mov  x11, x23
    mov  x12, str_sltiu
    call lbl_check

    addi x21, x0, 0xFF
    xori x23, x21, 0x0F
    addi x10, x0, 0xF0
    mov  x11, x23
    mov  x12, str_xori
    call lbl_check

    addi x21, x0, 0xF0
    ori  x23, x21, 0x0F
    addi x10, x0, 0xFF
    mov  x11, x23
    mov  x12, str_ori
    call lbl_check

    addi x21, x0, 0xFF
    andi x23, x21, 0x0F
    addi x10, x0, 0x0F
    mov  x11, x23
    mov  x12, str_andi
    call lbl_check

    # ---------------- lui / auipc ----------------
    lui  x21, 0x12345
    lui  x10, 0x12345
    mov  x11, x21
    mov  x12, str_lui
    call lbl_check

    lbl_auipc_here:
        auipc x21, 0x0
        mov  x10, lbl_auipc_here
        mov  x11, x21
        mov  x12, str_auipc
        call lbl_check

    # ---------------- control flow ----------------
        jal  x23, lbl_jal_after
    lbl_jal_after:
        mov  x10, lbl_jal_after
        mov  x11, x23
        mov  x12, str_jal
        call lbl_check

        mov  x22, lbl_jalr_after
        jalr x23, x22, 0
    lbl_jalr_after:
        mov  x10, lbl_jalr_after
        mov  x11, x23
        mov  x12, str_jalr
        call lbl_check

        j    lbl_j_skip
        addi x23, x0, 99
    lbl_j_skip:
        addi x23, x0, 42
        addi x10, x0, 42
        mov  x11, x23
        mov  x12, str_j
        call lbl_check

        addi x21, x0, 7
        addi x22, x0, 7
        beq  x21, x22, lbl_beq_taken_b
        addi x23, x0, 0
        j    lbl_beq_check
    lbl_beq_taken_b:
        addi x23, x0, 1
    lbl_beq_check:
        addi x10, x0, 1
        mov  x11, x23
        mov  x12, str_beq_t
        call lbl_check

        addi x21, x0, 7
        addi x22, x0, 8
        beq  x21, x22, lbl_beq_ft_b
        addi x23, x0, 0
        j    lbl_beq_f_check
    lbl_beq_ft_b:
        addi x23, x0, 1
    lbl_beq_f_check:
        addi x10, x0, 0
        mov  x11, x23
        mov  x12, str_beq_f
        call lbl_check

        addi x21, x0, 7
        addi x22, x0, 8
        bne  x21, x22, lbl_bne_taken_b
        addi x23, x0, 0
        j    lbl_bne_check
    lbl_bne_taken_b:
        addi x23, x0, 1
    lbl_bne_check:
        addi x10, x0, 1
        mov  x11, x23
        mov  x12, str_bne_t
        call lbl_check

        addi x21, x0, 3
        addi x22, x0, 7
        blt  x21, x22, lbl_blt_taken_b
        addi x23, x0, 0
        j    lbl_blt_check
    lbl_blt_taken_b:
        addi x23, x0, 1
    lbl_blt_check:
        addi x10, x0, 1
        mov  x11, x23
        mov  x12, str_blt_t
        call lbl_check

        addi x21, x0, 7
        addi x22, x0, 7
        bge  x21, x22, lbl_bge_taken_b
        addi x23, x0, 0
        j    lbl_bge_check
    lbl_bge_taken_b:
        addi x23, x0, 1
    lbl_bge_check:
        addi x10, x0, 1
        mov  x11, x23
        mov  x12, str_bge_t
        call lbl_check

        ld   x21, 0x00b8(x19)
        addi x22, x0, 0x10
        bltu x21, x22, lbl_bltu_taken_b
        addi x23, x0, 0
        j    lbl_bltu_check
    lbl_bltu_taken_b:
        addi x23, x0, 1
    lbl_bltu_check:
        addi x10, x0, 0
        mov  x11, x23
        mov  x12, str_bltu_f
        call lbl_check

        addi x21, x0, 7
        addi x22, x0, 1
        bgeu x21, x22, lbl_bgeu_taken_b
        addi x23, x0, 0
        j    lbl_bgeu_check
    lbl_bgeu_taken_b:
        addi x23, x0, 1
    lbl_bgeu_check:
        addi x10, x0, 1
        mov  x11, x23
        mov  x12, str_bgeu_t
        call lbl_check

    # ---------------- loads ----------------
    ld   x23, 0x0000(x19)
    ld   x10, 0x00a8(x19)
    mov  x11, x23
    mov  x12, str_ld
    call lbl_check

    lw   x23, 0x0008(x19)
    ld   x10, 0x4090(x19)
    mov  x11, x23
    mov  x12, str_lw
    call lbl_check

    lwu  x23, 0x0008(x19)
    ld   x10, 0x0008(x19)
    mov  x11, x23
    mov  x12, str_lwu
    call lbl_check

    lh   x23, 0x0010(x19)
    ld   x10, 0x4098(x19)
    mov  x11, x23
    mov  x12, str_lh
    call lbl_check

    lhu  x23, 0x0010(x19)
    ld   x10, 0x0010(x19)
    mov  x11, x23
    mov  x12, str_lhu
    call lbl_check

    lb   x23, 0x0018(x19)
    ld   x10, 0x40a0(x19)
    mov  x11, x23
    mov  x12, str_lb
    call lbl_check

    lbu  x23, 0x0018(x19)
    ld   x10, 0x0018(x19)
    mov  x11, x23
    mov  x12, str_lbu
    call lbl_check

    # ---------------- stores ----------------
    addi x23, x0, 0x42
    sb   x23, 0x0038(x19)
    lbu  x23, 0x0038(x19)
    addi x10, x0, 0x42
    mov  x11, x23
    mov  x12, str_sb
    call lbl_check

    mov  x23, 0x4242
    sh   x23, 0x0030(x19)
    lhu  x23, 0x0030(x19)
    ld   x10, 0x40c8(x19)
    mov  x11, x23
    mov  x12, str_sh
    call lbl_check

    addi x23, x0, 0x42
    sw   x23, 0x0028(x19)
    lwu  x23, 0x0028(x19)
    addi x10, x0, 0x42
    mov  x11, x23
    mov  x12, str_sw
    call lbl_check

    mov  x23, 0x123456
    sd   x23, 0x0020(x19)
    ld   x23, 0x0020(x19)
    ld   x10, 0x40d0(x19)
    mov  x11, x23
    mov  x12, str_sd
    call lbl_check

    # ---------------- M extension ----------------
    ld   x21, 0x0060(x19)
    mov  x22, x21
    mul  x23, x21, x22
    ld   x10, 0x0068(x19)
    mov  x11, x23
    mov  x12, str_mul
    call lbl_check

    ld   x21, 0x40c0(x19)
    addi x22, x0, 2
    mulh x23, x21, x22
    addi x10, x0, -1
    mov  x11, x23
    mov  x12, str_mulh
    call lbl_check

    addi x21, x0, -1
    addi x22, x0, -1
    mulh x23, x21, x22
    addi x10, x0, 0
    mov  x11, x23
    mov  x12, str_mulhneg
    call lbl_check

    ld   x21, 0x00b8(x19)
    mov  x22, x21
    mulhu x23, x21, x22
    ld   x10, 0x0070(x19)
    mov  x11, x23
    mov  x12, str_mulhu
    call lbl_check

    addi x21, x0, -1
    ld   x22, 0x00b8(x19)
    mulhsu x23, x21, x22
    ld   x10, 0x0078(x19)
    mov  x11, x23
    mov  x12, str_mulhsu
    call lbl_check

    ld   x21, 0x00d8(x19)
    addi x22, x0, 7
    div  x23, x21, x22
    ld   x10, 0x00e0(x19)
    mov  x11, x23
    mov  x12, str_div
    call lbl_check

    ld   x21, 0x00d8(x19)
    addi x22, x0, 7
    divu x23, x21, x22
    ld   x10, 0x00e0(x19)
    mov  x11, x23
    mov  x12, str_divu
    call lbl_check

    ld   x21, 0x00d8(x19)
    addi x22, x0, 7
    rem  x23, x21, x22
    addi x10, x0, 1
    mov  x11, x23
    mov  x12, str_rem
    call lbl_check

    ld   x21, 0x00d8(x19)
    addi x22, x0, 7
    remu x23, x21, x22
    addi x10, x0, 1
    mov  x11, x23
    mov  x12, str_remu
    call lbl_check

    ld   x21, 0x40c0(x19)
    addi x22, x0, -1
    div  x23, x21, x22
    ld   x10, 0x40c0(x19)
    mov  x11, x23
    mov  x12, str_divoflow
    call lbl_check

    addi x21, x0, 42
    addi x22, x0, 0
    div  x23, x21, x22
    ld   x10, 0x4080(x19)
    mov  x11, x23
    mov  x12, str_divzero
    call lbl_check

    addi x21, x0, 42
    addi x22, x0, 0
    divu x23, x21, x22
    ld   x10, 0x4088(x19)
    mov  x11, x23
    mov  x12, str_divuz
    call lbl_check

    addi x21, x0, 42
    addi x22, x0, 0
    rem  x23, x21, x22
    addi x10, x0, 42
    mov  x11, x23
    mov  x12, str_remzero
    call lbl_check

    ld   x21, 0x40c0(x19)
    addi x22, x0, -1
    rem  x23, x21, x22
    addi x10, x0, 0
    mov  x11, x23
    mov  x12, str_removerflow
    call lbl_check

    addi x21, x0, -1
    addi x22, x0, -1
    div  x23, x21, x22
    addi x10, x0, 1
    mov  x11, x23
    mov  x12, str_divneg
    call lbl_check

    # ---------------- fence ----------------
    fence
    fence.i

    # ---------------- CSR ----------------
    csrr x23, mhartid
    addi x10, x0, 0
    mov  x11, x23
    mov  x12, str_mhartid
    call lbl_check

    csrr x23, misa
    addi x10, x0, 1
    mov  x11, x23
    mov  x12, str_misa
    call lbl_check

    addi x21, x0, 123
    csrw mscratch, x21
    csrr x23, mscratch
    addi x10, x0, 123
    mov  x11, x23
    mov  x12, str_ms_w
    call lbl_check

    addi x21, x0, 42
    csrrw x23, mscratch, x21
    addi x10, x0, 123
    mov  x11, x23
    mov  x12, str_rw1
    call lbl_check
    csrr x23, mscratch
    addi x10, x0, 42
    mov  x11, x23
    mov  x12, str_rw2
    call lbl_check

    addi x21, x0, 0x3F
    csrrc x23, mscratch, x21
    addi x10, x0, 42
    mov  x11, x23
    mov  x12, str_rc1
    call lbl_check
    csrr x23, mscratch
    addi x10, x0, 0
    mov  x11, x23
    mov  x12, str_rc2
    call lbl_check

    csrrsi x23, mscratch, 1
    addi x10, x0, 0
    mov  x11, x23
    mov  x12, str_rsi1
    call lbl_check
    csrr x23, mscratch
    addi x10, x0, 1
    mov  x11, x23
    mov  x12, str_rsi2
    call lbl_check

    csrrwi x23, mscratch, 0x5
    addi x10, x0, 1
    mov  x11, x23
    mov  x12, str_rwi1
    call lbl_check
    csrr x23, mscratch
    addi x10, x0, 5
    mov  x11, x23
    mov  x12, str_rwi2
    call lbl_check

    csrrci x23, mscratch, 1
    addi x10, x0, 5
    mov  x11, x23
    mov  x12, str_rci1
    call lbl_check
    csrr x23, mscratch
    addi x10, x0, 4
    mov  x11, x23
    mov  x12, str_rci2
    call lbl_check

    # ---------------- traps ----------------
    # ecall
    mov  x22, x19
    addi x22, x22, 0x40
    lbl_ecall:
    ecall
    ld   x10, 0x0000(x22)
    addi x11, x0, 0x0B
    mov  x12, str_ecall_c
    call lbl_check
    ld   x10, 0x0008(x22)
    mov  x11, lbl_ecall
    mov  x12, str_ecall_mepc
    call lbl_check

    # ebreak
    mov  x22, x19
    addi x22, x22, 0x40
    lbl_ebreak:
    ebreak
    ld   x10, 0x0000(x22)
    addi x11, x0, 0x03
    mov  x12, str_ebreak_c
    call lbl_check
    ld   x10, 0x0008(x22)
    mov  x11, lbl_ebreak
    mov  x12, str_ebreak_mepc
    call lbl_check

    # illegal (unsupported CSR 0x000)
    mov  x22, x19
    addi x22, x22, 0x40
    lbl_illegal:
    csrr x23, 0x000
    ld   x10, 0x0000(x22)
    addi x11, x0, 0x02
    mov  x12, str_illegal_c
    call lbl_check
    ld   x10, 0x0008(x22)
    mov  x11, lbl_illegal
    mov  x12, str_illegal_mepc
    call lbl_check

    # AMO trap (LR.W is decoded but not executed -> illegal)
    mov  x22, x19
    addi x22, x22, 0x40
    lbl_amo:
    .inst 0x0000102f
    ld   x10, 0x0000(x22)
    addi x11, x0, 0x02
    mov  x12, str_amo_c
    call lbl_check
    ld   x10, 0x0008(x22)
    mov  x11, lbl_amo
    mov  x12, str_amo_mepc
    call lbl_check

    # misaligned load
    mov  x22, x19
    addi x22, x22, 0x40
    lbl_misalign_load:
    ld   x23, 0x0006(x19)
    ld   x10, 0x0000(x22)
    addi x11, x0, 0x04
    mov  x12, str_misload_c
    call lbl_check
    ld   x10, 0x0008(x22)
    mov  x11, lbl_misalign_load
    mov  x12, str_misload_mepc
    call lbl_check

    # misaligned store
    mov  x22, x19
    addi x22, x22, 0x40
    lbl_misalign_store:
    sd   x23, 0x0006(x19)
    ld   x10, 0x0000(x22)
    addi x11, x0, 0x06
    mov  x12, str_misstore_c
    call lbl_check
    ld   x10, 0x0008(x22)
    mov  x11, lbl_misalign_store
    mov  x12, str_misstore_mepc
    call lbl_check

    # timer (MT IRQ via wfi)
    mov  x22, x19
    addi x22, x22, 0x40
    csrr x10, mtime
    addi x10, x10, 0x80
    csrw mtimecmp, x10
    csrr x10, mie
    addi x10, x10, 0x80
    csrw mie, x10
    csrr x10, mstatus
    addi x10, x10, 0x08
    csrw mstatus, x10
    lbl_wfi:
    wfi
    ld   x10, 0x0010(x22)
    ld   x11, 0x0000(x22)
    mov  x12, str_timer_c
    call lbl_check

    # ---------------- summary ----------------
    mov  x10, str_summary
    call lbl_puts
    mov  x10, x30
    call lbl_hex
    mov  x10, str_fails
    call lbl_puts
    mov  x10, x31
    call lbl_hex
    mov  x10, str_nl
    call lbl_puts
    mov  x10, str_done
    call lbl_puts

    # LED loop (phase 6)
    addi x11, x0, 0x06
    j    lbl_loop_emit

# ==============================================================================
# Helpers
# ==============================================================================

# lbl_puts: x10 = pointer to NUL-terminated string, prints to UART
# Clobbers x11-x13. Preserves x10/x16/x18/x19/x21/x22/x23/x30/x31.
lbl_puts:
    mov  x15, x1          # save ra (nested callers must not see a clobbered x1)
    mov  x11, x10
lbl_puts_loop:
    lb   x12, 0(x11)
    beq  x12, x0, lbl_puts_done
lbl_puts_wait:
    lw   x13, 0x08(x18)
    andi x13, x13, 1
    beq  x13, x0, lbl_puts_wait
    sb   x12, 0(x18)
    addi x11, x11, 1
    j    lbl_puts_loop
lbl_puts_done:
    mov  x1, x15          # restore ra
    ret

# lbl_hex: x10 = 64-bit value, prints 16 hex digits MSB first
# Clobbers x11/x13/x24/x25/x27. Preserves x10/x12/x16/x18/x19/x21/x22/x23/x30/x31.
lbl_hex:
    mov  x27, x10
    addi x13, x0, 15
lbl_hex_loop:
    slli x25, x13, 2
    srl  x25, x27, x25
    andi x25, x25, 0x0F
    addi x24, x0, 10
    blt  x25, x24, lbl_hex_dec
    addi x25, x25, 55
    j    lbl_hex_emit
lbl_hex_dec:
    addi x25, x25, 48
lbl_hex_emit:
    mov  x10, x25
    lw   x11, 0x08(x18)
    andi x11, x11, 1
    beq  x11, x0, lbl_hex_emit
    sb   x10, 0(x18)
    addi x13, x13, -1
    bge  x13, x0, lbl_hex_loop
    mov  x10, x27
    ret

# lbl_check: x10 = expected, x11 = actual, x12 = name ptr.
# Prints PASS/FAIL; increments x30 or x31. Restores x10/x11/x12 on return.
# Clobbers x13/x14/x17/x20/x24.
lbl_check:
    mov  x26, x1          # save outer ra (nested calls clobber x1)
    mov  x20, x11
    mov  x17, x10
    mov  x14, x12
    sub  x24, x10, x11
    bne  x24, x0, lbl_check_fail
    mov  x10, str_pass
    call lbl_puts
    mov  x10, x14
    call lbl_puts
    mov  x10, str_nl
    call lbl_puts
    addi x30, x30, 1
    j    lbl_check_done

lbl_check_fail:
    mov  x10, str_fail
    call lbl_puts
    mov  x10, x14
    call lbl_puts
    mov  x10, str_exp
    call lbl_puts
    mov  x10, x17
    call lbl_hex
    mov  x10, str_got
    call lbl_puts
    mov  x10, x20
    call lbl_hex
    mov  x10, str_nl
    call lbl_puts
    addi x31, x31, 1

lbl_check_done:
    mov  x1, x26          # restore outer ra
    mov  x10, x17
    mov  x11, x20
    mov  x12, x14
    ret

# lbl_trap_entry: stores mcause/mepc at x22, mepc += 4, clears MTIE, mret.
# Clobbers x10/x11. x22 must point to the 2-word save area.
lbl_trap_entry:
    csrr x10, mcause
    sd   x10, 0x0000(x22)
    csrr x11, mepc
    sd   x11, 0x0008(x22)
    ld   x10, 0x0008(x22)
    addi x10, x10, 4
    csrw mepc, x10
    csrr x10, mie
    andi x10, x10, 0x7F
    csrw mie, x10
    mret

# lbl_loop_emit: LED display loop (phase 6)
lbl_loop_emit:
    sd   x11, 0x00(x16)
    j    lbl_loop_emit

# ==============================================================================
# Data area
# ==============================================================================
.org 0x4000
    .dword 0x1234567890ABCDEF     # 0x4000: ld test data
    .dword 0x0000000080000000     # 0x4008: lw/lwu test data
    .dword 0x000000000000FFFF     # 0x4010: lh/lhu test data
    .dword 0x00000000000000FF     # 0x4018: lb/lbu test data
    .dword 0x0000000000000000     # 0x4020: sd scratch
    .dword 0x0000000000000000     # 0x4028: sw scratch
    .dword 0x0000000000000000     # 0x4030: sh scratch
    .dword 0x0000000000000000     # 0x4038: sb scratch
.org 0x4040
lbl_trap_save_mcause:
    .dword 0x0000000000000000     # 0x4040: mcause save
lbl_trap_save_mepc:
    .dword 0x0000000000000000     # 0x4048: mepc save
lbl_trap_expected_mcause:
    .dword 0x8000000000000007     # 0x4050: timer mcause expected
.org 0x4060
    .dword 0x00000000FFFFFFFF     # 0x4060: mul operand (2^32-1)
    .dword 0xFFFFFFFE00000001     # 0x4068: mul expected
    .dword 0xFFFFFFFFFFFFFFFE     # 0x4070: mulhu expected
    .dword 0xFFFFFFFFFFFFFFFF     # 0x4078: mulhsu expected
    .dword 0xFFFFFFFFFFFFFFFF     # 0x4080: div by zero expected
    .dword 0xFFFFFFFFFFFFFFFF     # 0x4088: divu by zero expected
    .dword 0xFFFFFFFF80000000     # 0x4090: lw expected
    .dword 0xFFFFFFFFFFFFFFFF     # 0x4098: lh expected
    .dword 0xFFFFFFFFFFFFFFFF     # 0x40a0: lb expected
    .dword 0x1234567890ABCDEF     # 0x40a8: ld expected
    .dword 0xFFFFFFFFFFFFFFE7     # 0x40b0: srai expected
    .dword 0xFFFFFFFFFFFFFFFF     # 0x40b8: 2^64-1 operand
    .dword 0x8000000000000000     # 0x40c0: INT_MIN / 2^63 operand
    .dword 0x0000000000004242     # 0x40c8: sh expected
    .dword 0x00000000000123456     # 0x40d0: sd expected
    .dword 0x00000000000F4240     # 0x40d8: 1000000 operand
    .dword 0x0000000000022E09     # 0x40e0: 142857 expected
    .dword 0x0000000080000000     # 0x40e8: slli expected

# ==============================================================================
# Strings
# ==============================================================================
.org 0x4100
str_greeting:
    .asciz "RV64G Phase 6 verify (self-checking BIST)\n"
str_pass:
    .asciz "PASS: "
str_fail:
    .asciz "FAIL: "
str_exp:
    .asciz " exp=0x"
str_got:
    .asciz " got=0x"
str_nl:
    .asciz "\n"
str_summary:
    .asciz "PASSES: 0x"
str_fails:
    .asciz " FAILURES: 0x"
str_done:
    .asciz "\nBIST COMPLETE\n"
str_add:
    .asciz "add"
str_sub:
    .asciz "sub"
str_sll:
    .asciz "sll"
str_srl:
    .asciz "srl"
str_sra:
    .asciz "sra"
str_slt:
    .asciz "slt"
str_sltu:
    .asciz "sltu"
str_and:
    .asciz "and"
str_or:
    .asciz "or"
str_xor:
    .asciz "xor"
str_addi:
    .asciz "addi"
str_slli:
    .asciz "slli"
str_srli:
    .asciz "srli"
str_srai:
    .asciz "srai"
str_slti:
    .asciz "slti"
str_sltiu:
    .asciz "sltiu"
str_xori:
    .asciz "xori"
str_ori:
    .asciz "ori"
str_andi:
    .asciz "andi"
str_lui:
    .asciz "lui"
str_auipc:
    .asciz "auipc"
str_jal:
    .asciz "jal"
str_jalr:
    .asciz "jalr"
str_j:
    .asciz "j"
str_beq_t:
    .asciz "beq(t)"
str_beq_f:
    .asciz "beq(f)"
str_bne_t:
    .asciz "bne(t)"
str_blt_t:
    .asciz "blt(t)"
str_bge_t:
    .asciz "bge(t)"
str_bltu_f:
    .asciz "bltu(f)"
str_bgeu_t:
    .asciz "bgeu(t)"
str_ld:
    .asciz "ld"
str_lw:
    .asciz "lw"
str_lwu:
    .asciz "lwu"
str_lh:
    .asciz "lh"
str_lhu:
    .asciz "lhu"
str_lb:
    .asciz "lb"
str_lbu:
    .asciz "lbu"
str_sb:
    .asciz "sb"
str_sh:
    .asciz "sh"
str_sw:
    .asciz "sw"
str_sd:
    .asciz "sd"
str_mul:
    .asciz "mul"
str_mulh:
    .asciz "mulh"
str_mulhneg:
    .asciz "mulh(neg)"
str_mulhu:
    .asciz "mulhu"
str_mulhsu:
    .asciz "mulhsu"
str_div:
    .asciz "div"
str_divu:
    .asciz "divu"
str_rem:
    .asciz "rem"
str_remu:
    .asciz "remu"
str_divoflow:
    .asciz "div(overflow)"
str_divzero:
    .asciz "div(by zero)"
str_divuz:
    .asciz "divu(by zero)"
str_remzero:
    .asciz "rem(by zero)"
str_removerflow:
    .asciz "rem(overflow)"
str_divneg:
    .asciz "div(neg)"
str_mhartid:
    .asciz "mhartid"
str_misa:
    .asciz "misa"
str_ms_w:
    .asciz "mscratch(w+r)"
str_rw1:
    .asciz "csrrw(old)"
str_rw2:
    .asciz "csrrw(new)"
str_rc1:
    .asciz "csrrc(old)"
str_rc2:
    .asciz "csrrc(new)"
str_rsi1:
    .asciz "csrrsi(old)"
str_rsi2:
    .asciz "csrrsi(new)"
str_rwi1:
    .asciz "csrrwi(old)"
str_rwi2:
    .asciz "csrrwi(new)"
str_rci1:
    .asciz "csrrci(old)"
str_rci2:
    .asciz "csrrci(new)"
str_ecall_c:
    .asciz "ecall(cause)"
str_ecall_mepc:
    .asciz "ecall(mepc)"
str_ebreak_c:
    .asciz "ebreak(cause)"
str_ebreak_mepc:
    .asciz "ebreak(mepc)"
str_illegal_c:
    .asciz "illegal(cause)"
str_illegal_mepc:
    .asciz "illegal(mepc)"
str_amo_c:
    .asciz "amo(cause)"
str_amo_mepc:
    .asciz "amo(mepc)"
str_misload_c:
    .asciz "misload(cause)"
str_misload_mepc:
    .asciz "misload(mepc)"
str_misstore_c:
    .asciz "misstore(cause)"
str_misstore_mepc:
    .asciz "misstore(mepc)"
str_timer_c:
    .asciz "timer(cause)"
