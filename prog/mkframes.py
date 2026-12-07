#!/usr/bin/env python3
"""Precompute + self-test Ethernet frames for the RV64G Phase 9 firmware.

The MAC RTL does NOT generate the CRC-32 FCS (software supplies the full
frame incl. FCS), and the IP/ICMP/UDP checksums must be correct or the peer
drops the frame. Two hard constraints from the RTL drive the layout:

  * TX pushes exactly 8 bytes per 64-bit burst, so every frame must be padded
    to a multiple of 8 bytes INCLUDING the 4-byte FCS. This also satisfies the
    Ethernet minimum frame size (64 bytes incl. FCS / 46-byte payload).
  * RX_LEN includes the received FCS (the RX FSM counts every byte while
    rx_dv is high), so a parsed reply's last 4 bytes are the FCS.

Frames that the firmware patches at runtime (DHCP REQUEST IPs, ping src/dst
MAC+IP+seq) have their FCS recomputed in assembly after patching; their
template CRC here is only a placeholder. Static frames (DHCP DISCOVER) carry
a correct FCS and are sent byte-for-byte.

Run:  python3 prog/mkframes.py          # self-test + emit .byte lists
"""
import sys

SRC_MAC = bytes([0x72, 0xB8, 0x04, 0x2D, 0xC6, 0xCC])   # locally-administered unicast
BCAST_MAC = bytes([0xFF] * 6)
ZERO_MAC = bytes([0x00] * 6)


# ---------------------------------------------------------------- primitives
def crc32(data: bytes) -> int:
    """Ethernet FCS CRC-32 (reflected, poly 0xEDB88320, init/xor 0xFFFFFFFF)."""
    crc = 0xFFFFFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xEDB88320 if (crc & 1) else (crc >> 1)
    return crc ^ 0xFFFFFFFF


def fcs_bytes(frame: bytes) -> bytes:
    """FCS appended little-endian (LSB first, as it appears on the wire)."""
    c = crc32(frame)
    return bytes([c & 0xFF, (c >> 8) & 0xFF, (c >> 16) & 0xFF, (c >> 24) & 0xFF])


def ip16_sum(words) -> int:
    s = 0
    for w in words:
        s += w
        s = (s & 0xFFFF) + (s >> 16)
    return s & 0xFFFF


def ones_complement_cksum(data: bytes) -> int:
    """16-bit one's-complement checksum (IPv4 header, ICMP, ...). data len must be even."""
    assert len(data) % 2 == 0, f"checksum over odd length {len(data)}"
    words = [int.from_bytes(data[i:i + 2], "big") for i in range(0, len(data), 2)]
    return (~ip16_sum(words)) & 0xFFFF


def mac_str(b): return ":".join(f"{x:02x}" for x in b)
def ip_str(b):  return ".".join(str(x) for x in b)
def ipv4(s):    return bytes(int(x) for x in s.split("."))


def eth_header(dst, src, ethertype):
    return dst + src + ethertype.to_bytes(2, "big")


def pad_to_burst8(body: bytes) -> bytes:
    """Zero-pad the body so that len(body)+4 (FCS) is a multiple of 8, and the
    payload is at least the Ethernet minimum (46 bytes => body >= 60)."""
    # (1) Ethernet minimum: body >= 60 (14 header + 46 payload)
    if len(body) < 60:
        body = body + bytes(60 - len(body))
    # (2) burst alignment: need (len(body)+4) % 8 == 0
    r = (len(body) + 4) % 8
    if r:
        body = body + bytes(8 - r)
    assert len(body) >= 60 and (len(body) + 4) % 8 == 0
    return body


# ---------------------------------------------------------------- frame builders
def arp_request(target_ip: bytes, src_ip: bytes = b"\x00\x00\x00\x00") -> bytes:
    """ARP request (op=1): 'who has target_ip? tell src_ip'. src_ip=0 is a
    classic ARP probe (legal before DHCP). Returns the PADDED frame incl. FCS;
    the firmware may overwrite tpa (offset 38..41) and recompute the FCS."""
    payload = (
        (1).to_bytes(2, "big") +       # htype: Ethernet
        (0x0800).to_bytes(2, "big") +  # ptype: IPv4
        (6).to_bytes(1, "big") +       # hlen
        (4).to_bytes(1, "big") +       # plen
        (1).to_bytes(2, "big") +       # op: request
        SRC_MAC + src_ip + ZERO_MAC + target_ip
    )
    assert len(payload) == 28
    body = eth_header(BCAST_MAC, SRC_MAC, 0x0806) + payload
    body = pad_to_burst8(body)
    return body + fcs_bytes(body)


def _bootp_dhcp(xid: int, msg_type: int, chaddr: bytes,
                req_ip: bytes = None, server_id: bytes = None) -> bytes:
    """BOOTP/DHCP message body (op..file + magic cookie + options)."""
    dhcp = bytearray()
    dhcp += (1).to_bytes(1, "big")            # op: BOOTREQUEST
    dhcp += (1).to_bytes(1, "big")            # htype: Ethernet
    dhcp += (6).to_bytes(1, "big")            # hlen
    dhcp += (0).to_bytes(1, "big")            # hops
    dhcp += xid.to_bytes(4, "big")            # xid
    dhcp += (0).to_bytes(2, "big")            # secs
    dhcp += (0).to_bytes(2, "big")            # flags (unicast response)
    dhcp += bytes(4)                          # ciaddr
    dhcp += bytes(4)                          # yiaddr (filled by server in OFFER)
    dhcp += bytes(4)                          # siaddr
    dhcp += bytes(4)                          # giaddr
    dhcp += chaddr + bytes(16 - len(chaddr))  # chaddr (16)
    dhcp += bytes(64)                         # sname
    dhcp += bytes(128)                        # file
    dhcp += (0x63825363).to_bytes(4, "big")   # magic cookie
    # option 53: message type
    dhcp += bytes([53, 1, msg_type])
    if msg_type == 3:  # REQUEST: request the offered IP + identify the server
        dhcp += bytes([50, 4]) + (req_ip or bytes(4))
        dhcp += bytes([54, 4]) + (server_id or bytes(4))
    # option 55: parameter request list (subnet, router, DNS)
    dhcp += bytes([55, 3, 1, 3, 6])
    # option 255: end
    dhcp += bytes([255])
    return bytes(dhcp)


def _ipv4(src_ip, dst_ip, proto, payload, ident=0x0001):
    """Wrap a payload in a bare IPv4 header (no UDP). Returns (ip_hdr, ip_total).
    The header checksum is computed over the finished 20-byte header."""
    ip_total = 20 + len(payload)
    ip_hdr = bytearray()
    ip_hdr += (0x45).to_bytes(1, "big")       # v=4, IHL=5
    ip_hdr += (0x00).to_bytes(1, "big")       # DSCP/ECN
    ip_hdr += ip_total.to_bytes(2, "big")     # total length
    ip_hdr += ident.to_bytes(2, "big")        # identification
    ip_hdr += (0x0000).to_bytes(2, "big")     # flags/frag
    ip_hdr += (64).to_bytes(1, "big")         # TTL
    ip_hdr += proto.to_bytes(1, "big")        # protocol
    ip_hdr += (0).to_bytes(2, "big")          # checksum (fill below)
    ip_hdr += src_ip                          # src
    ip_hdr += dst_ip                          # dst
    cksum = ones_complement_cksum(bytes(ip_hdr))
    ip_hdr[10] = (cksum >> 8) & 0xFF
    ip_hdr[11] = cksum & 0xFF
    return bytes(ip_hdr), ip_total


def _ipv4_udp(src_ip, dst_ip, sport, dport, payload, ident=0x0001):
    """Wrap a payload in UDP + IPv4. Returns (ip_hdr, udp_bytes, ip_total)."""
    udp_len = 8 + len(payload)
    udp = (sport).to_bytes(2, "big") + (dport).to_bytes(2, "big") + \
          udp_len.to_bytes(2, "big") + (0).to_bytes(2, "big")  # UDP cksum 0 (optional)
    udp += payload
    ip_hdr, ip_total = _ipv4(src_ip, dst_ip, 17, udp, ident=ident)
    return ip_hdr, udp, ip_total


def dhcp_discover(xid: int = 0x12345678) -> bytes:
    """DHCP DISCOVER (broadcast). Fully static: correct IP checksum + FCS."""
    dhcp = _bootp_dhcp(xid, msg_type=1, chaddr=SRC_MAC)
    ip_hdr, udp, _ = _ipv4_udp(bytes(4), b"\xff\xff\xff\xff", 68, 67, dhcp)
    body = eth_header(BCAST_MAC, SRC_MAC, 0x0800) + ip_hdr + udp
    body = pad_to_burst8(body)
    return body + fcs_bytes(body)


def dhcp_request(xid: int = 0x12345678, req_ip: bytes = None,
                 server_id: bytes = None) -> bytes:
    """DHCP REQUEST (broadcast). req_ip/server_id are placeholders (0) here;
    the firmware patches option 50/54 values and recomputes the FCS."""
    dhcp = _bootp_dhcp(xid, msg_type=3, chaddr=SRC_MAC,
                       req_ip=req_ip, server_id=server_id)
    ip_hdr, udp, _ = _ipv4_udp(bytes(4), b"\xff\xff\xff\xff", 68, 67, dhcp)
    body = eth_header(BCAST_MAC, SRC_MAC, 0x0800) + ip_hdr + udp
    body = pad_to_burst8(body)
    return body + fcs_bytes(body)


def icmp_echo(dst_mac: bytes, src_ip: bytes, dst_ip: bytes,
              seq: int = 0, ident: int = 0x1234, payload: bytes = b"RV64G-P9") -> bytes:
    """ICMP ECHO request. All dynamic fields are placeholders here; the
    firmware patches dst MAC / src IP / dst IP / seq and recomputes the ICMP
    checksum, IP checksum and FCS."""
    icmp = bytearray()
    icmp += (8).to_bytes(1, "big")            # type: echo request
    icmp += (0).to_bytes(1, "big")            # code
    icmp += (0).to_bytes(2, "big")            # checksum (fill below)
    icmp += ident.to_bytes(2, "big")          # identifier
    icmp += seq.to_bytes(2, "big")            # sequence
    icmp += payload
    # pad ICMP payload so the whole ICMP message is even (for the checksum)
    if len(icmp) % 2:
        icmp += b"\x00"
    cksum = ones_complement_cksum(bytes(icmp))
    icmp[2] = (cksum >> 8) & 0xFF
    icmp[3] = cksum & 0xFF
    # ICMP rides directly in IPv4 (proto=1); NO UDP header. ip_total = 20+len(icmp).
    ip_hdr, _ = _ipv4(src_ip, dst_ip, 1, bytes(icmp), ident=0x0002)
    body = eth_header(dst_mac, SRC_MAC, 0x0800) + ip_hdr + bytes(icmp)
    body = pad_to_burst8(body)
    return body + fcs_bytes(body)


# ---------------------------------------------------------------- layout map
def layout():
    """Return the byte offsets the firmware relies on (frame-relative)."""
    return {
        "eth_dst": 0, "eth_src": 6, "ethertype": 12,
        "ip_ver_ihl": 14, "ip_total_len": 16, "ip_proto": 23,
        "ip_cksum": 24, "ip_src": 26, "ip_dst": 30,
        "udp_sport": 34, "udp_dport": 36, "udp_len": 38,
        "bootp_op": 42, "bootp_xid": 46, "bootp_yiaddr": 58,
        "dhcp_opts": 282,                       # magic cookie ends at 281
        "arp_op": 20, "arp_sha": 22, "arp_spa": 28,
        "arp_tha": 32, "arp_tpa": 38,
        "icmp_type": 34, "icmp_cksum": 36, "icmp_id": 38, "icmp_seq": 40,
        "fcs_tail": 4,                          # last 4 bytes are the FCS
    }


# ---------------------------------------------------------------- self-test + emit
def emit(name, frame):
    print(f"# {name}  ({len(frame)} bytes incl. FCS, {len(frame)//8} bursts)")
    print(f"{name}:")
    for i in range(0, len(frame), 12):
        chunk = frame[i:i + 12]
        print("    .byte " + ", ".join(f"0x{b:02x}" for b in chunk))
    print()


def self_test():
    ok = True
    frames = {
        "arp":      arp_request(ipv4("192.168.1.1")),
        "dhcp_disc": dhcp_discover(),
        "dhcp_req": dhcp_request(),
        "ping":     icmp_echo(ZERO_MAC, bytes(4), ipv4("192.168.1.1")),
    }
    for name, f in frames.items():
        body, fcs = f[:-4], f[-4:]
        # length constraints
        if len(f) % 8 != 0:
            print(f"FAIL {name}: length {len(f)} not multiple of 8"); ok = False
        if len(f) < 64:
            print(f"FAIL {name}: length {len(f)} < Ethernet minimum 64"); ok = False
        # FCS correctness (for frames not marked placeholder-patched)
        calc = fcs_bytes(body)
        static = name in ("arp", "dhcp_disc")
        if static and calc != fcs:
            print(f"FAIL {name}: FCS mismatch"); ok = False
        # IP checksum + total-length correctness for IPv4 frames.
        # NOTE: compare against the L4 length field / known structure, NOT
        # len(body)-14, because body carries Ethernet burst padding.
        if name in ("dhcp_disc", "dhcp_req", "ping"):
            hdr = f[14:34]
            if ones_complement_cksum(hdr) != 0:
                print(f"FAIL {name}: IP header checksum invalid"); ok = False
            total_len = int.from_bytes(f[16:18], "big")
            proto = f[23]
            if name == "ping":
                if proto != 1:
                    print(f"FAIL ping: proto={proto}, expected 1 (ICMP)"); ok = False
                # ICMP rides bare in IPv4: 20 (ip) + 8 (icmp hdr) + 8 ("RV64G-P9")
                # = 36. The bug this guards against wrapped ICMP in a bogus UDP
                # header, inflating total_len to 44.
                if total_len != 36:
                    print(f"FAIL ping: total_len={total_len}, expected 36"); ok = False
            else:
                if proto != 17:
                    print(f"FAIL {name}: proto={proto}, expected 17 (UDP)"); ok = False
                udp_len = int.from_bytes(f[38:40], "big")
                if total_len != 20 + udp_len:
                    print(f"FAIL {name}: total_len={total_len} != 20+udp_len={20+udp_len}"); ok = False
        print(f"  {name}: len={len(f)} bursts={len(f)//8} "
              f"fcs={'ok' if calc==fcs else 'PLACEHOLDER'} "
              f"ipcksum={'ok' if name not in ('dhcp_disc','dhcp_req','ping') or ones_complement_cksum(f[14:34])==0 else 'BAD'}")
    # verify the DHCP DISCOVER option-53 value is 1 (DISCOVER)
    d = frames["dhcp_disc"]
    # walk options from dhcp_opts
    L = layout()
    p = L["dhcp_opts"]
    found53 = None
    while p < len(d) - 4:
        code = d[p]
        if code == 255: break
        if code == 0: break
        ln = d[p+1]
        if code == 53: found53 = d[p+2]
        p += 2 + ln
    if found53 != 1:
        print(f"FAIL dhcp_disc: option 53 = {found53}, expected 1"); ok = False
    else:
        print("  dhcp_disc: option 53 = 1 (DISCOVER) ok")
    # verify yiaddr offset is within the BOOTP header and options start after cookie
    if L["bootp_yiaddr"] != 58 or L["dhcp_opts"] != 282:
        print("FAIL layout: yiaddr/opts offsets changed"); ok = False
    print("SELF-TEST:", "PASS" if ok else "FAIL")
    return ok, frames


def main():
    ok, frames = self_test()
    print()
    emit("arp_frame", frames["arp"])
    emit("dhcp_disc_frame", frames["dhcp_disc"])
    emit("dhcp_req_frame", frames["dhcp_req"])
    emit("ping_frame", frames["ping"])
    L = layout()
    print("# layout offsets (frame-relative), mirrored by prog/eth_net.s:")
    for k, v in L.items():
        print(f"#   {k:12s} = {v}")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
