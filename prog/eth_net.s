# =============================================================================
# RV64G Phase 9 Ethernet NETWORK test firmware (ARTY A7, DP83848J PHY, MII).
#
# Flow:
#   1. UART greeting + LED phase code 0x09.
#   2. Enable MAC (CONTROL = 0x0E: MAC_EN|RX_EN|TX_EN; bit0 PHY-reset left 0 -
#      the PHY was reset at boot release and auto-negotiates on its own).
#   3. Link poll: STATUS bit0 (CRS) with a 5 s mtime deadline; retries forever
#      (message every 5 s) so a cable plugged in later is still picked up.
#   4. DHCP: send DISCOVER (static template, valid FCS); wait up to 10 s for an
#      OFFER (3 attempts). Parse yiaddr / server-id / router. Send REQUEST
#      (template patched: opt50=yiaddr, opt54=server-id, IP cksum + FCS
#      recomputed); wait up to 10 s for the ACK.
#   5. ARP: request the ping target (router option 3 if present, else the DHCP
#      server id) up to 3 times; save the peer MAC from the reply.
#   6. ICMP: 3 echo requests (template patched: peer MAC, src/dst IP, seq;
#      ICMP + IP checksums + FCS recomputed), 1 s each; count replies.
#   7. Summary over UART, then idle (LEDs stay 0x09).
#
# Build:    make build SRC=prog/eth_net.s   (regenerates src/fabric/program_pkg.vhdl)
# Program:  make program
#
# Frame templates (byte-identical to prog/mkframes.py; verified by
# prog/check_ethnet.py).  All are 8-byte aligned and padded to a multiple of 8
# bytes INCLUDING the 4-byte FCS - the TX engine pushes exactly 8 bytes per
# 64-bit burst and the MAC does NOT generate the FCS (software supplies it):
#   arp_frame       @ 0x2000   64 B  ( 8 bursts)
#   dhcp_disc_frame @ 0x2400  296 B  (37 bursts)
#   dhcp_req_frame  @ 0x2800  312 B  (39 bursts)
#   ping_frame      @ 0x2C00   64 B  ( 8 bursts)
#
# Scratch (writable BRAM, 0x0 window):
#   rxbuf @0x7000 (1 KiB)  received-frame buffer (drain clamped to 1 KiB)
#   txbuf @0x7400 (512 B)  patch-then-send buffer
#   vars  @0x7600          runtime variables (zero-init)
#   stack @0x7800          grows down; nested call depth <= 3
#
# MMIO (doc/planning.md):
#   UART 0x40000000 +0 TXDATA(w,byte) +8 STATUS(r: b0 tx_ready)
#   GPIO 0x40002000 +0 LED_OUT(w)
#   MAC  0x40006000 +0x000 CONTROL(w) +0x004 STATUS(r) +0x008 RX_LEN(r)
#                    +0x010 RX_DATA(r burst) +0x600 TX_DATA(w burst) +0xF00 TX_START(w)
#   MAC STATUS: b0 CRS b1 RX_VALID b2 RX_ERR(sticky) b3 TX_BUSY b4 TX_DONE(sticky)
#               b5 RX_OVF(sticky) b6 COL
#   mtime: free-runs at 50 MHz (1 tick = 20 ns).
#
# Frame offsets (frame-relative; see prog/mkframes.py layout()):
#   eth dst0 src6 ethertype12 | IPv4@14: totlen16 proto23 cksum24 src26 dst30
#   UDP@34 dport36 | BOOTP@42 op42 xid46 yiaddr58 chaddr70 | DHCP opts@282
#   (cookie ends @281; REQUEST opt50 value @287..290, opt54 value @293..296)
#   ARP@14 op20 sha22 spa28 tha32 tpa38 | ICMP@34 type34 cksum36 id38 seq40
#   FCS = last 4 bytes (RX_LEN includes them)
#
# Register map / subroutine contracts (everything not listed is preserved):
#   x0 zero  x1 ra  x2 sp=0x7800  x6 rxbuf  x7 txbuf  x18 UART  x19 MAC  x20 GPIO
#   lbl_emit      x12=byte                       leaf; clobbers x5
#   lbl_puts      x10=NUL ptr                    clobbers x5,x10,x12       (saves ra)
#   lbl_putdec    x10=0..255 minimal digits      clobbers x5,x12..x15      (saves ra)
#   lbl_putip     x10=ptr to 4 IP bytes          clobbers x5,x10,x12..x15,x27 (saves ra)
#   lbl_puthexn   x10=ptr,x11=count (2 hex/byte) clobbers x5,x10..x15      (saves ra)
#   lbl_memcpy    x10=src,x11=dst(8-align),x12=len(mult8)  leaf; clobbers x5,x13,x14
#   lbl_txframe   x21=frame(8-align),x22=len(mult8)        leaf; clobbers x13,x14,x15
#   lbl_waitframe x23=timeout ticks; out x22=len(0=timeout) leaf; clobbers x13,x14,x15,x21,x22,x23
#   lbl_cksum16   x24=ptr,x25=len(even); out x26=cksum     leaf; clobbers x5,x13,x14,x15,x23,x26
#   lbl_ipcksum   x21=IPv4 frame ptr; zero+recompute hdr cksum  clobbers x5,x13,x22..x26 (saves ra)
#   lbl_fcs       x21=frame,x22=len; CRC32 over len-4, store LE  leaf; clobbers x8,x13,x23..x26,x28
#   lbl_parse_dhcp x28=expected msg type; out x29=1/0; sets var_*  leaf; clobbers x10..x15,x21,x22
# =============================================================================
_start:
    lui  x18, 0x40000            # UART  0x40000000
    lui  x19, 0x40006            # MAC   0x40006000
    lui  x20, 0x40002            # GPIO  0x40002000
    mov  x2, stack_base
    mov  x6, rxbuf
    mov  x7, txbuf

    mov  x10, 0x09
    sd   x10, 0x00(x20)          # LED phase code 0x09 (Phase 9)

    mov  x10, str_greet
    call lbl_puts

    mov  x10, 0x0E               # CONTROL: MAC_EN|RX_EN|TX_EN (bit0 PHY-rst = 0)
    sd   x10, 0x000(x19)
    li   x5, 10000000 phy_stabilize
    addi x5, x5, -1
    bnez x5, phy_stabilize

# --- link poll (1 s deadline, retry forever) --------------------------------
lbl_linkretry:
    csrr x21, mtime
    mov  x22, 50000000           # 1 s @ 50 MHz
    add  x22, x21, x22
lbl_linkpoll:
    lw   x13, 0x004(x19)         # STATUS
    andi x13, x13, 1             # bit0 CRS
    bne  x13, x0, lbl_linkup
    csrr x13, mtime
    blt  x13, x22, lbl_linkpoll
    mov  x10, str_linkdown
    call lbl_puts
    j    lbl_linkretry
lbl_linkup:
    mov  x10, str_linkup
    call lbl_puts

# --- DHCP DISCOVER (3 attempts, each polls up to 10 x 1 s for an OFFER) -----
    addi x31, x0, 3              # DISCOVER send attempts
lbl_disc_try:
    mov  x21, dhcp_disc_frame
    mov  x22, 296
    call lbl_txframe
    addi x30, x0, 10             # poll counter: 10 x 1 s per attempt
lbl_disc_poll:
    mov  x23, 50000000           # 1 s
    call lbl_waitframe
    beq  x22, x0, lbl_disc_poll_next   # timeout: poll again
    mov  x28, 2                  # expect OFFER
    call lbl_parse_dhcp
    bne  x29, x0, lbl_dhcp_ok    # valid OFFER
lbl_disc_poll_next:
    addi x30, x30, -1
    bne  x30, x0, lbl_disc_poll
    addi x31, x31, -1
    bne  x31, x0, lbl_disc_try   # no OFFER: resend DISCOVER
    mov  x10, str_dhcpto
    call lbl_puts
    j    lbl_end
lbl_dhcp_ok:
    mov  x10, str_ip
    call lbl_puts
    mov  x10, var_myip
    call lbl_putip
    mov  x10, str_newline
    call lbl_puts

# --- DHCP REQUEST (patch opt50/opt54, recompute cksum+FCS) ------------------
    mov  x10, dhcp_req_frame
    mov  x11, txbuf
    addi x12, x0, 312
    call lbl_memcpy
    mov  x21, var_myip           # opt50 value @287..290 <- yiaddr
    mov  x22, txbuf
    addi x22, x22, 287
    lbu  x13, 0(x21)
    sb   x13, 0(x22)
    lbu  x13, 1(x21)
    sb   x13, 1(x22)
    lbu  x13, 2(x21)
    sb   x13, 2(x22)
    lbu  x13, 3(x21)
    sb   x13, 3(x22)
    mov  x21, var_srvip          # opt54 value @293..296 <- server id
    mov  x22, txbuf
    addi x22, x22, 293
    lbu  x13, 0(x21)
    sb   x13, 0(x22)
    lbu  x13, 1(x21)
    sb   x13, 1(x22)
    lbu  x13, 2(x21)
    sb   x13, 2(x22)
    lbu  x13, 3(x21)
    sb   x13, 3(x22)
    mov  x21, txbuf
    call lbl_ipcksum
    mov  x22, 312
    call lbl_fcs
    mov  x21, txbuf
    mov  x22, 312
    call lbl_txframe
    addi x30, x0, 10             # poll counter: 10 x 1 s for the ACK
lbl_ack_poll:
    mov  x23, 50000000           # 1 s
    call lbl_waitframe
    beq  x22, x0, lbl_ack_poll_next
    mov  x28, 5                  # expect ACK
    call lbl_parse_dhcp
    bne  x29, x0, lbl_target     # valid ACK
lbl_ack_poll_next:
    addi x30, x30, -1
    bne  x30, x0, lbl_ack_poll
    mov  x10, str_dhcpnak
    call lbl_puts
    j    lbl_end

# --- ping target: router (opt 3) if present, else server id -----------------
lbl_target:
    mov  x12, var_routerok
    lbu  x13, 0(x12)
    bne  x13, x0, lbl_target_router
    mov  x21, var_srvip
    mov  x22, var_target
    j    lbl_target_copy
lbl_target_router:
    mov  x21, var_router
    mov  x22, var_target
lbl_target_copy:
    lbu  x13, 0(x21)
    sb   x13, 0(x22)
    lbu  x13, 1(x21)
    sb   x13, 1(x22)
    lbu  x13, 2(x21)
    sb   x13, 2(x22)
    lbu  x13, 3(x21)
    sb   x13, 3(x22)
    mov  x10, str_arphdr
    call lbl_puts
    mov  x10, var_target
    call lbl_putip
    mov  x10, str_newline
    call lbl_puts

# --- ARP (3 attempts x 2 s): resolve var_target -> var_peermac --------------
    addi x29, x0, 3
lbl_arp_send:
    mov  x10, arp_frame
    mov  x11, txbuf
    addi x12, x0, 64
    call lbl_memcpy
    mov  x21, var_myip           # spa @28..31 <- my IP (template sha = our MAC)
    mov  x22, txbuf
    addi x22, x22, 28
    lbu  x13, 0(x21)
    sb   x13, 0(x22)
    lbu  x13, 1(x21)
    sb   x13, 1(x22)
    lbu  x13, 2(x21)
    sb   x13, 2(x22)
    lbu  x13, 3(x21)
    sb   x13, 3(x22)
    mov  x21, var_target         # tpa @38..41 <- target
    mov  x22, txbuf
    addi x22, x22, 38
    lbu  x13, 0(x21)
    sb   x13, 0(x22)
    lbu  x13, 1(x21)
    sb   x13, 1(x22)
    lbu  x13, 2(x21)
    sb   x13, 2(x22)
    lbu  x13, 3(x21)
    sb   x13, 3(x22)
    mov  x21, txbuf
    mov  x22, 64
    call lbl_fcs
    mov  x21, txbuf
    mov  x22, 64
    call lbl_txframe
    mov  x23, 100000000          # 2 s
    call lbl_waitframe
    beq  x22, x0, lbl_arp_next
    lbu  x13, 12(x6)             # ethertype hi = 0x08
    addi x14, x0, 8
    bne  x13, x14, lbl_arp_next
    lbu  x13, 13(x6)             # ethertype lo = 0x06 (ARP)
    addi x14, x0, 6
    bne  x13, x14, lbl_arp_next
    lbu  x13, 20(x6)             # ARP op hi = 0
    bne  x13, x0, lbl_arp_next
    lbu  x13, 21(x6)             # ARP op lo = 2 (reply)
    addi x14, x0, 2
    bne  x13, x14, lbl_arp_next
    addi x21, x6, 38             # tpa @38..41 == var_target ?
    mov  x22, var_target
    lbu  x13, 0(x21)
    lbu  x14, 0(x22)
    bne  x13, x14, lbl_arp_next
    lbu  x13, 1(x21)
    lbu  x14, 1(x22)
    bne  x13, x14, lbl_arp_next
    lbu  x13, 2(x21)
    lbu  x14, 2(x22)
    bne  x13, x14, lbl_arp_next
    lbu  x13, 3(x21)
    lbu  x14, 3(x22)
    bne  x13, x14, lbl_arp_next
    addi x21, x6, 22             # match: sha @22..27 -> var_peermac
    mov  x22, var_peermac
    lbu  x13, 0(x21)
    sb   x13, 0(x22)
    lbu  x13, 1(x21)
    sb   x13, 1(x22)
    lbu  x13, 2(x21)
    sb   x13, 2(x22)
    lbu  x13, 3(x21)
    sb   x13, 3(x22)
    lbu  x13, 4(x21)
    sb   x13, 4(x22)
    lbu  x13, 5(x21)
    sb   x13, 5(x22)
    mov  x10, str_arpok
    call lbl_puts
    mov  x10, var_peermac
    addi x11, x0, 6
    call lbl_puthexn
    mov  x10, str_newline
    call lbl_puts
    j    lbl_ping
lbl_arp_next:
    addi x29, x29, -1
    bne  x29, x0, lbl_arp_send
    mov  x10, str_arpto
    call lbl_puts
    j    lbl_end

# --- ICMP ping: 3 echoes (seq via var_seq), 1 s each ------------------------
lbl_ping:
    mov  x10, str_pinghdr
    call lbl_puts
    addi x29, x0, 0              # reply count
    addi x31, x0, 3              # attempts left
lbl_ping_loop:
    mov  x10, ping_frame
    mov  x11, txbuf
    addi x12, x0, 64
    call lbl_memcpy
    mov  x21, var_peermac        # eth_dst @0..5
    mov  x22, txbuf
    lbu  x13, 0(x21)
    sb   x13, 0(x22)
    lbu  x13, 1(x21)
    sb   x13, 1(x22)
    lbu  x13, 2(x21)
    sb   x13, 2(x22)
    lbu  x13, 3(x21)
    sb   x13, 3(x22)
    lbu  x13, 4(x21)
    sb   x13, 4(x22)
    lbu  x13, 5(x21)
    sb   x13, 5(x22)
    mov  x21, var_myip           # ip_src @26..29
    mov  x22, txbuf
    addi x22, x22, 26
    lbu  x13, 0(x21)
    sb   x13, 0(x22)
    lbu  x13, 1(x21)
    sb   x13, 1(x22)
    lbu  x13, 2(x21)
    sb   x13, 2(x22)
    lbu  x13, 3(x21)
    sb   x13, 3(x22)
    mov  x21, var_target         # ip_dst @30..33
    mov  x22, txbuf
    addi x22, x22, 30
    lbu  x13, 0(x21)
    sb   x13, 0(x22)
    lbu  x13, 1(x21)
    sb   x13, 1(x22)
    lbu  x13, 2(x21)
    sb   x13, 2(x22)
    lbu  x13, 3(x21)
    sb   x13, 3(x22)
    mov  x12, var_seq            # icmp seq @40..41 (BE; high byte 0)
    mov  x22, txbuf
    addi x22, x22, 40
    lbu  x13, 0(x12)
    sb   x0, 0(x22)
    sb   x13, 1(x22)
    mov  x22, txbuf              # ICMP cksum: zero @36..37, sum @34..49 (16 B)
    addi x22, x22, 36
    sb   x0, 0(x22)
    sb   x0, 1(x22)
    mov  x24, txbuf
    addi x24, x24, 34
    addi x25, x0, 16
    call lbl_cksum16             # out x26
    mov  x22, txbuf
    addi x22, x22, 36
    srli x13, x26, 8
    sb   x13, 0(x22)
    andi x13, x26, 0xFF
    sb   x13, 1(x22)
    mov  x21, txbuf              # IP cksum + FCS, then send
    call lbl_ipcksum
    mov  x22, 64
    call lbl_fcs
    mov  x21, txbuf
    mov  x22, 64
    call lbl_txframe
    mov  x23, 50000000           # 1 s
    call lbl_waitframe
    beq  x22, x0, lbl_ping_next
    lbu  x13, 12(x6)             # ethertype hi = 0x08
    addi x14, x0, 8
    bne  x13, x14, lbl_ping_next
    lbu  x13, 13(x6)             # ethertype lo = 0x00 (IPv4)
    bne  x13, x0, lbl_ping_next
    lbu  x13, 23(x6)             # IP proto = 1 (ICMP)
    addi x14, x0, 1
    bne  x13, x14, lbl_ping_next
    lbu  x13, 34(x6)             # ICMP type = 0 (echo reply)
    bne  x13, x0, lbl_ping_next
    lbu  x13, 38(x6)             # id hi = 0x12
    addi x14, x0, 0x12
    bne  x13, x14, lbl_ping_next
    lbu  x13, 39(x6)             # id lo = 0x34
    addi x14, x0, 0x34
    bne  x13, x14, lbl_ping_next
    addi x21, x6, 41             # seq @41 == var_seq ?
    mov  x12, var_seq
    lbu  x13, 0(x12)
    lbu  x14, 0(x21)
    bne  x13, x14, lbl_ping_next
    addi x29, x29, 1
lbl_ping_next:
    mov  x12, var_seq            # seq++ for next echo
    lbu  x13, 0(x12)
    addi x13, x13, 1
    sb   x13, 0(x12)
    addi x31, x31, -1
    bne  x31, x0, lbl_ping_loop
    mov  x10, str_replies
    call lbl_puts
    mov  x10, x29
    call lbl_putdec
    mov  x10, str_of3
    call lbl_puts
    mov  x10, str_done
    call lbl_puts

lbl_end:
    j    lbl_end

# --- strings ----------------------------------------------------------------
str_greet:
.asciz "RV64G Phase 9 eth_net (DHCP/ARP/ICMP)\n"
str_linkup:
.asciz "LINK UP\n"
str_linkdown:
.asciz "LINK DOWN (retry)\n"
str_ip:
.asciz "IP: "
str_newline:
.asciz "\n"
str_dhcpto:
.asciz "DHCP TIMEOUT (no OFFER)\n"
str_dhcpnak:
.asciz "DHCP NAK (no ACK)\n"
str_arphdr:
.asciz "ARP target: "
str_arpok:
.asciz "ARP: peer "
str_arpto:
.asciz "ARP TIMEOUT\n"
str_pinghdr:
.asciz "PING:\n"
str_replies:
.asciz "replies: "
str_of3:
.asciz "/3  "
str_done:
.asciz "ETH_NET DONE\n"

# --- helpers ----------------------------------------------------------------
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

# lbl_putdec: x10 = 0..255, minimal decimal digits. Clobbers x5,x12..x15. Saves ra.
lbl_putdec:
    addi sp, sp, -16
    sd   ra, 0(sp)
    addi x12, x0, 100
    div  x13, x10, x12          # hundreds
    rem  x14, x10, x12          # v % 100
    addi x12, x0, 10
    div  x15, x14, x12          # tens
    rem  x14, x14, x12          # ones
    addi x12, x0, 100
    bltu x10, x12, lbl_dec_nh   # v < 100 -> skip hundreds
    addi x12, x13, 48
    call lbl_emit
    j    lbl_dec_t
lbl_dec_nh:
    addi x12, x0, 10
    bltu x10, x12, lbl_dec_o    # v < 10 -> skip tens
lbl_dec_t:
    addi x12, x15, 48
    call lbl_emit
lbl_dec_o:
    addi x12, x14, 48
    call lbl_emit
    ld   ra, 0(sp)
    addi sp, sp, 16
    ret

# lbl_putip: x10 = ptr to 4 IP bytes (a.b.c.d). Clobbers x5,x10,x12..x15,x27. Saves ra.
lbl_putip:
    addi sp, sp, -16
    sd   ra, 0(sp)
    addi x27, x10, 0
    lbu  x10, 0(x27)
    call lbl_putdec
    addi x12, x0, '.'
    call lbl_emit
    lbu  x10, 1(x27)
    call lbl_putdec
    addi x12, x0, '.'
    call lbl_emit
    lbu  x10, 2(x27)
    call lbl_putdec
    addi x12, x0, '.'
    call lbl_emit
    lbu  x10, 3(x27)
    call lbl_putdec
    ld   ra, 0(sp)
    addi sp, sp, 16
    ret

# lbl_puthexn: x10 = ptr, x11 = count; 2 hex chars per byte. Clobbers x5,x10..x15. Saves ra.
lbl_puthexn:
    addi sp, sp, -16
    sd   ra, 0(sp)
lbl_phx_l:
    beq  x11, x0, lbl_phx_d
    lbu  x15, 0(x10)
    srli x13, x15, 4            # high nibble
    addi x14, x0, 10
    bltu x13, x14, lbl_phx_h1
    addi x13, x13, 87           # 'a'-10
    j    lbl_phx_e1
lbl_phx_h1:
    addi x13, x13, 48           # '0'
lbl_phx_e1:
    addi x12, x13, 0
    call lbl_emit
    andi x13, x15, 0xF          # low nibble
    addi x14, x0, 10
    bltu x13, x14, lbl_phx_l1
    addi x13, x13, 87
    j    lbl_phx_e2
lbl_phx_l1:
    addi x13, x13, 48
lbl_phx_e2:
    addi x12, x13, 0
    call lbl_emit
    addi x10, x10, 1
    addi x11, x11, -1
    j    lbl_phx_l
lbl_phx_d:
    ld   ra, 0(sp)
    addi sp, sp, 16
    ret

# lbl_memcpy: x10=src, x11=dst(8-align), x12=len(mult of 8). Leaf; clobbers x5,x13,x14.
lbl_memcpy:
    addi x5, x0, 0
lbl_mc_l:
    beq  x5, x12, lbl_mc_d
    add  x13, x10, x5
    ld   x14, 0(x13)
    add  x13, x11, x5
    sd   x14, 0(x13)
    addi x5, x5, 8
    j    lbl_mc_l
lbl_mc_d:
    ret

# lbl_txframe: x21=frame(8-align), x22=len(mult of 8). Clear TX_DONE, push 8B/burst,
# wait TX_DONE. Leaf; clobbers x13,x14,x15.
lbl_txframe:
    sd   x0, 0xF00(x19)         # TX_START: clear TX_DONE sticky BEFORE pushing
    addi x15, x0, 0
lbl_tx_l:
    beq  x15, x22, lbl_tx_w
    add  x13, x21, x15
    ld   x14, 0(x13)
    sd   x14, 0x600(x19)        # push 8 bytes to TX FIFO
    addi x15, x15, 8
    j    lbl_tx_l
lbl_tx_w:
    lw   x13, 0x004(x19)        # STATUS
    andi x13, x13, 0x10         # bit4 TX_DONE
    beq  x13, x0, lbl_tx_w
    ret

# lbl_waitframe: x23=timeout ticks; wait RX_VALID, settle 1 ms (frame-end + RX_LEN
# latch), read RX_LEN, clamp to 1 KiB, drain into rxbuf. out x22=len (0=timeout).
# Leaf; clobbers x13,x14,x15,x21,x22,x23.
lbl_waitframe:
    csrr x21, mtime
    add  x23, x21, x23          # deadline
lbl_wf_poll:
    lw   x13, 0x004(x19)        # STATUS
    andi x13, x13, 2            # bit1 RX_VALID
    bne  x13, x0, lbl_wf_got
    csrr x13, mtime
    blt  x13, x23, lbl_wf_poll
    addi x22, x0, 0             # timeout
    ret
lbl_wf_got:
    csrr x21, mtime
    mov  x13, 50000             # 1 ms settle @ 50 MHz
    add  x13, x21, x13
lbl_wf_settle:
    csrr x14, mtime
    blt  x14, x13, lbl_wf_settle
    lw   x22, 0x008(x19)        # RX_LEN (incl FCS)
    addi x13, x0, 1024
    bge  x22, x13, lbl_wf_clamp
    j    lbl_wf_drain
lbl_wf_clamp:
    addi x22, x0, 1024
lbl_wf_drain:
    addi x15, x0, 0             # offset
    srli x21, x22, 3            # cells = floor(len/8)
    andi x13, x22, 7
    beq  x13, x0, lbl_wf_dl
    addi x21, x21, 1            # ceil
lbl_wf_dl:
    beq  x21, x0, lbl_wf_dd
    ld   x13, 0x010(x19)        # pop 8 bytes from RX FIFO
    add  x14, x6, x15
    sd   x13, 0(x14)
    addi x15, x15, 8
    addi x21, x21, -1
    j    lbl_wf_dl
lbl_wf_dd:
    ret

# lbl_cksum16: x24=ptr, x25=len(even); 16-bit one's-complement. out x26.
# Leaf; clobbers x5,x13,x14,x15,x23,x26.
lbl_cksum16:
    addi x23, x0, 0             # sum
    addi x5, x0, 0
lbl_ck_l:
    beq  x5, x25, lbl_ck_d
    add  x13, x24, x5
    lbu  x14, 0(x13)            # high byte
    lbu  x15, 1(x13)            # low byte
    slli x14, x14, 8
    or   x14, x14, x15          # big-endian word
    add  x23, x23, x14
    addi x5, x5, 2
    j    lbl_ck_l
lbl_ck_d:
lbl_ck_fold:
    srli x13, x23, 16
    beq  x13, x0, lbl_ck_done
    slli x14, x23, 48
    srli x14, x14, 48           # sum & 0xFFFF
    add  x14, x14, x13
    mov  x23, x14
    j    lbl_ck_fold
lbl_ck_done:
    xori x26, x23, -1           # complement
    ret

# lbl_ipcksum: x21 = IPv4 frame ptr; zero + recompute the 20-byte header cksum.
# Clobbers x5,x13,x22..x26. Saves ra (calls cksum16).
lbl_ipcksum:
    addi sp, sp, -16
    sd   ra, 0(sp)
    addi x22, x21, 24           # cksum field @ frame+24
    sb   x0, 0(x22)
    sb   x0, 1(x22)
    addi x24, x21, 14           # IP header @ frame+14
    addi x25, x0, 20
    call lbl_cksum16            # out x26
    addi x22, x21, 24
    srli x13, x26, 8
    sb   x13, 0(x22)
    andi x13, x26, 0xFF
    sb   x13, 1(x22)
    ld   ra, 0(sp)
    addi sp, sp, 16
    ret

# lbl_fcs: x21=frame, x22=len; CRC-32 (reflected, poly 0xEDB88320, init/xor
# 0xFFFFFFFF) over len-4 bytes, stored little-endian in the last 4 bytes.
# Leaf; clobbers x8,x13,x23..x26,x28.
lbl_fcs:
    mov  x13, fcs_init
    lwu  x8, 0(x13)             # crc = 0xFFFFFFFF
    mov  x13, fcs_poly
    lwu  x28, 0(x13)            # poly = 0xEDB88320
    addi x22, x22, -4           # bytes to CRC = len - 4
    addi x25, x0, 0             # byte index
lbl_fcs_b:
    beq  x25, x22, lbl_fcs_d
    add  x13, x21, x25
    lbu  x13, 0(x13)
    xor  x8, x8, x13            # crc ^= byte
    addi x26, x0, 8
lbl_fcs_bit:
    beq  x26, x0, lbl_fcs_bn
    andi x13, x8, 1
    srli x23, x8, 1
    beq  x13, x0, lbl_fcs_sh
    xor  x23, x23, x28          # (crc>>1) ^ poly
lbl_fcs_sh:
    mov  x8, x23
    addi x26, x26, -1
    j    lbl_fcs_bit
lbl_fcs_bn:
    addi x25, x25, 1
    j    lbl_fcs_b
lbl_fcs_d:
    xori x8, x8, -1             # final XOR
    slli x8, x8, 32
    srli x8, x8, 32             # keep low 32 bits
    add  x13, x21, x22          # FCS location = frame + (len-4)
    sb   x8, 0(x13)
    srli x23, x8, 8
    sb   x23, 1(x13)
    srli x24, x8, 16
    sb   x24, 2(x13)
    srli x24, x8, 24
    sb   x24, 3(x13)
    ret

# lbl_parse_dhcp: x28 = expected DHCP msg type; parse the rxbuf frame.
# out x29 = 1 (valid + type match, var_* set) / 0 (reject).
# Validates ethertype/IP-proto/UDP-dport/BOOTP-op/chaddr, copies yiaddr, scans
# options for 53 (type), 54 (server id), 3 (router). Leaf; clobbers x10..x15,
# x21, x22. Reads x6 (rxbuf), x28; preserves x31 (caller's attempt counter).
lbl_parse_dhcp:
    addi x13, x0, 282
    bltu x22, x13, lbl_pd_reject      # too short to hold options
    add  x15, x6, x22                 # option-scan limit = rxbuf + len (set before x22 is reused)
    lbu  x13, 12(x6)                  # ethertype hi = 0x08
    addi x14, x0, 8
    bne  x13, x14, lbl_pd_reject
    lbu  x13, 13(x6)                  # ethertype lo = 0x00 (IPv4)
    bne  x13, x0, lbl_pd_reject
    lbu  x13, 23(x6)                  # IP proto = 17 (UDP)
    addi x14, x0, 17
    bne  x13, x14, lbl_pd_reject
    lbu  x13, 36(x6)                  # UDP dport hi = 0
    bne  x13, x0, lbl_pd_reject
    lbu  x13, 37(x6)                  # UDP dport lo = 68 (server->client)
    addi x14, x0, 68
    bne  x13, x14, lbl_pd_reject
    lbu  x13, 42(x6)                  # BOOTP op = 2 (BOOTREPLY)
    addi x14, x0, 2
    bne  x13, x14, lbl_pd_reject
    addi x21, x6, 70                  # chaddr @70..75 == 72:b8:04:2d:c6:cc ?
    lbu  x13, 0(x21)
    addi x14, x0, 0x72
    bne  x13, x14, lbl_pd_reject
    lbu  x13, 1(x21)
    addi x14, x0, 0xB8
    bne  x13, x14, lbl_pd_reject
    lbu  x13, 2(x21)
    addi x14, x0, 0x04
    bne  x13, x14, lbl_pd_reject
    lbu  x13, 3(x21)
    addi x14, x0, 0x2D
    bne  x13, x14, lbl_pd_reject
    lbu  x13, 4(x21)
    addi x14, x0, 0xC6
    bne  x13, x14, lbl_pd_reject
    lbu  x13, 5(x21)
    addi x14, x0, 0xCC
    bne  x13, x14, lbl_pd_reject
    addi x21, x6, 58                  # yiaddr @58..61 -> var_myip
    mov  x22, var_myip
    lbu  x13, 0(x21)
    sb   x13, 0(x22)
    lbu  x13, 1(x21)
    sb   x13, 1(x22)
    lbu  x13, 2(x21)
    sb   x13, 2(x22)
    lbu  x13, 3(x21)
    sb   x13, 3(x22)
    addi x10, x6, 282                 # option scan from @282 (limit x15 set above)
    addi x11, x0, 0                   # found53 = 0
lbl_pd_opt:
    bge  x10, x15, lbl_pd_check
    lbu  x13, 0(x10)                  # code
    addi x14, x0, 255
    beq  x13, x14, lbl_pd_check       # end option
    beq  x13, x0, lbl_pd_check        # pad
    lbu  x14, 1(x10)                  # len
    addi x12, x0, 53
    beq  x13, x12, lbl_pd_o53
    addi x12, x0, 54
    beq  x13, x12, lbl_pd_o54
    addi x12, x0, 3
    beq  x13, x12, lbl_pd_o3
    j    lbl_pd_next
lbl_pd_o53:
    addi x12, x10, 2
    lbu  x12, 0(x12)
    bne  x12, x28, lbl_pd_reject      # msg-type mismatch -> reject
    addi x11, x0, 1                   # found53 = 1
    j    lbl_pd_next
lbl_pd_o54:
    addi x21, x10, 2                  # server id -> var_srvip
    mov  x22, var_srvip
    lbu  x12, 0(x21)
    sb   x12, 0(x22)
    lbu  x12, 1(x21)
    sb   x12, 1(x22)
    lbu  x12, 2(x21)
    sb   x12, 2(x22)
    lbu  x12, 3(x21)
    sb   x12, 3(x22)
    j    lbl_pd_next
lbl_pd_o3:
    addi x21, x10, 2                  # router -> var_router (+ ok flag)
    mov  x22, var_router
    lbu  x12, 0(x21)
    sb   x12, 0(x22)
    lbu  x12, 1(x21)
    sb   x12, 1(x22)
    lbu  x12, 2(x21)
    sb   x12, 2(x22)
    lbu  x12, 3(x21)
    sb   x12, 3(x22)
    mov  x22, var_routerok
    addi x12, x0, 1
    sb   x12, 0(x22)
    j    lbl_pd_next
lbl_pd_next:
    addi x10, x10, 2
    add  x10, x10, x14                # ptr += 2 + len
    j    lbl_pd_opt
lbl_pd_check:
    beq  x11, x0, lbl_pd_reject       # option 53 not found
    addi x29, x0, 1
    ret
lbl_pd_reject:
    addi x29, x0, 0
    ret

# --- frame templates (byte-identical to prog/mkframes.py) -------------------
.org 0x2000
arp_frame:
    .byte 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x72, 0xb8, 0x04, 0x2d, 0xc6, 0xcc, 0x08, 0x06, 0x00, 0x01
    .byte 0x08, 0x00, 0x06, 0x04, 0x00, 0x01, 0x72, 0xb8, 0x04, 0x2d, 0xc6, 0xcc, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0, 0xa8, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x93, 0xfe, 0x09, 0x7c

.org 0x2400
dhcp_disc_frame:
    .byte 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x72, 0xb8, 0x04, 0x2d, 0xc6, 0xcc, 0x08, 0x00, 0x45, 0x00
    .byte 0x01, 0x15, 0x00, 0x01, 0x00, 0x00, 0x40, 0x11, 0x79, 0xd8, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff
    .byte 0xff, 0xff, 0x00, 0x44, 0x00, 0x43, 0x01, 0x01, 0x00, 0x00, 0x01, 0x01, 0x06, 0x00, 0x12, 0x34
    .byte 0x56, 0x78, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x72, 0xb8, 0x04, 0x2d, 0xc6, 0xcc, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x63, 0x82, 0x53, 0x63, 0x35, 0x01, 0x01, 0x37, 0x03, 0x01
    .byte 0x03, 0x06, 0xff, 0x00, 0xea, 0xca, 0x86, 0x04

.org 0x2800
dhcp_req_frame:
    .byte 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x72, 0xb8, 0x04, 0x2d, 0xc6, 0xcc, 0x08, 0x00, 0x45, 0x00
    .byte 0x01, 0x21, 0x00, 0x01, 0x00, 0x00, 0x40, 0x11, 0x79, 0xcc, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff
    .byte 0xff, 0xff, 0x00, 0x44, 0x00, 0x43, 0x01, 0x0d, 0x00, 0x00, 0x01, 0x01, 0x06, 0x00, 0x12, 0x34
    .byte 0x56, 0x78, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x72, 0xb8, 0x04, 0x2d, 0xc6, 0xcc, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x63, 0x82, 0x53, 0x63, 0x35, 0x01, 0x03, 0x32, 0x04, 0x00
    .byte 0x00, 0x00, 0x00, 0x36, 0x04, 0x00, 0x00, 0x00, 0x00, 0x37, 0x03, 0x01, 0x03, 0x06, 0xff, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x11, 0x21, 0x4e, 0x77

.org 0x2c00
ping_frame:
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x72, 0xb8, 0x04, 0x2d, 0xc6, 0xcc, 0x08, 0x00, 0x45, 0x00
    .byte 0x00, 0x24, 0x00, 0x02, 0x00, 0x00, 0x40, 0x01, 0xb9, 0x2e, 0x00, 0x00, 0x00, 0x00, 0xc0, 0xa8
    .byte 0x01, 0x01, 0x08, 0x00, 0xc5, 0xda, 0x12, 0x34, 0x00, 0x00, 0x52, 0x56, 0x36, 0x34, 0x47, 0x2d
    .byte 0x50, 0x39, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x5c, 0xb1, 0x87, 0x6d

# --- CRC-32 constants (read-only) -------------------------------------------
.org 0x2f00
fcs_init:
.word 0xFFFFFFFF
fcs_poly:
.word 0xEDB88320

# --- scratch + runtime variables (writable BRAM, zero-init) -----------------
.org 0x7000
rxbuf:                        # 1 KiB receive buffer (0x7000..0x73FF)
.org 0x7400
txbuf:                        # 512 B patch-then-send buffer (0x7400..0x75FF)
.org 0x7600
var_myip:
.word 0                       # offered IP (yiaddr)
var_srvip:
.word 0                       # DHCP server id (option 54)
var_router:
.word 0                       # router (option 3), if present
var_routerok:
.word 0                       # 1 if a router option was present
var_target:
.word 0                       # ping target IP
var_peermac:
.dword 0                      # peer MAC from ARP (6 of 8 bytes used)
var_seq:
.word 0                       # ICMP sequence counter
.org 0x7800
stack_base:                   # stack grows down from here