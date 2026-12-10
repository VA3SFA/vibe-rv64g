# ============================================================================
# Memtest86+ like DDR3L RAM test for RV64G
# Targets DDR3L controller MMIO region (0x40008000-0x400081FF)
# Uses assembly instructions available on ARTY A7 (RV64I+M)
# ============================================================================

.section .data
# Test pattern for verification
test_pattern: .dword 0xDEADBEEFDEADBEEF
test_pattern_len: .word 2

.section .text
.global _start

# --- MMIO Register Offsets (relative to 0x40008000) ---
.equ DDR3L_BASE, 0x40008000
.equ OFFSET_COMMAND, 0x00
.equ OFFSET_ROW, 0x01
.equ OFFSET_COL, 0x02
.equ OFFSET_BANK, 0x03
.equ OFFSET_MODE, 0x04
.equ OFFSET_STATUS, 0x05

# --- Command Codes ---
.equ CMD_ACT, 0x02
.equ CMD_WRITE, 0x04
.equ CMD_READ, 0x03
.equ CMD_NOP, 0x00

# --- Register/State Variables (using registers for simplicity) ---
# x1: Status register read/write
# x2: Command register write/read
# x3: Row address write/read
# x4: Col address write/read
# x5: Bank address write/read
# x6: Test pattern value (e.g., 0xDEADBEEFDEADBEEF)
# x7: Loop counter / Row counter
# x8: Temporary register
# x9: UART base address (0x40000000)

_start:
    # --- 1. Initialization ---
    # Set UART base address: 0x40000000
    lui x9, 0x4000
    addi x9, x9, 0x0000

    # Set initial test pattern
    la x6, test_pattern
    lw x6, 0(x6) # x6 = 0xDEADBEEFDEADBEEF

    # Set initial row/bank/col addresses (e.g., row 0, bank 0, col 0)
    addi x3, x0, 0
    addi x5, x0, 0
    addi x4, x0, 0

    # --- 2. Controller Initialization Sequence (Mode Set, Activate) ---
    # Write Mode Register (0x04): Example mode code for DDR3L 667MT/s
    # (Assuming mode code 0x03 is sufficient for basic operation, actual code depends on datasheet)
    addi x1, x0, 0x03
    
    # Write mode code to MMIO register
    lui x2, 0x4000
    addi x2, x2, 0x8004 # Address 0x40008004
    sd x1, 0(x2)

    # Activate Row (Write CMD_ACT to 0x00)
    addi x1, x0, CMD_ACT
    lui x2, 0x4000
    addi x2, x2, 0x8000 # Address 0x40008000
    sd x1, 0(x2)

    # Wait for ACT sequence to complete (Simplified wait loop)
    # In a real test, we would poll the STATUS register (0x05) for 'Row Open' bit
    # For now, we assume a small delay/wait is sufficient before issuing READ/WRITE
    addi x7, x0, 10000 # Simplified delay (10000 cycles)
    
    # --- 3. Memory Test Loop (Write/Read/Verify) ---
test_loop:
    # Check if test is finished (e.g., after 10 test rows)
    addi x7, x0, 10
    bge x7, x7, test_done

    # --- 3a. Write Test Pattern ---
    # Write x6 pattern to DDR3L address (Row 0, Col 0, Bank 0)
    # Address is encoded via MMIO registers, not direct memory access
    
    # Write Row Address (x3)
    lui x3, 0x4000
    addi x3, x3, 0x8001 # Address 0x40008001
    sd x3, 0(x3)
    
    # Write Col Address (x4)
    lui x4, 0x4000
    addi x4, x4, 0x8002 # Address 0x40008002
    sd x4, 0(x4)
    
    # Write Bank Address (x5)
    lui x5, 0x4000
    addi x5, x5, 0x8003 # Address 0x40008003
    sd x5, 0(x5)

    # Write Command (CMD_WRITE) to 0x00
    addi x1, x0, CMD_WRITE
    lui x2, 0x4000
    addi x2, x2, 0x8000 # Address 0x40008000
    sd x1, 0(x2)
    
    # Write Data (x6) to 0x04
    lui x2, 0x4000
    addi x2, x2, 0x8004 # Address 0x40008004
    sd x6, 0(x2)

    # Wait for WRITE cycle to complete (Simplified wait loop)
    addi x7, x0, 10000 
    
    # --- 3b. Read and Verify ---
    # Read data from DDR3L address 0x04
    lui x8, 0x4000
    addi x8, x8, 0x8004 # Address 0x40008004
    lw x8, 0(x8)
    
    # Compare read data (x8) with expected pattern (x6)
    bne x8, x6, test_fail
    
    # Success: Output status and advance
    lui x9, 0x4000
    addi x9, x9, 0x8000 # UART Base
    sd x7, 0(x9)      # Output success marker (x7 = row counter)
    
    addi x7, x7, 1
    j test_loop

test_fail:
    # Failure: Output error status
    lui x9, 0x4000
    addi x9, x9, 0x8000 # UART Base
    sd x7, 0(x9)      # Output failure marker (x7 = row counter)
    
test_done:
    # Halt execution
    j $
