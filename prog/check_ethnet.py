#!/usr/bin/env python3
"""Offline verification for prog/eth_net.s (no board needed).

Checks, in order:
  1. The four frame templates embedded in eth_net.s are byte-identical to the
     frames mkframes.py builds with the same parameters gen_tpl.py used.
  2. Every template is a multiple of 8 bytes (TX pushes exactly 8 B / burst).
  3. Each template's trailing 4 bytes are the correct CRC-32 (reflected,
     poly 0xEDB88320, init/xor 0xFFFFFFFF) over the preceding bytes, stored
     little-endian - this is the algorithm lbl_fcs in the firmware mirrors.
  4. The runtime patch offsets the firmware writes to land on the intended
     fields (DHCP opt50/opt54 code+len, ping ICMP id/type, ARP op/sha/tpa).
  5. The 16-bit one's-complement checksum algorithm lbl_cksum16/lbl_ipcksum
     mirror: zero the field, sum big-endian 16-bit words, fold, complement;
     re-summing the completed header must yield 0.

Exit status 0 = all checks pass.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import mkframes as M  # noqa: E402

SRC = os.path.join(HERE, "eth_net.s")

# Template name -> (mkframes builder result, .org address) as in gen_tpl.py.
TEMPLATES = [
    ("arp_frame",       M.arp_request(M.ipv4("192.168.1.1")),                    0x2000),
    ("dhcp_disc_frame", M.dhcp_discover(),                                       0x2400),
    ("dhcp_req_frame",  M.dhcp_request(),                                        0x2800),
    ("ping_frame",      M.icmp_echo(M.ZERO_MAC, bytes(4), M.ipv4("192.168.1.1")), 0x2C00),
]

FAILURES = []


def fail(msg):
    FAILURES.append(msg)
    print(f"  FAIL: {msg}")


def ok(msg):
    print(f"  ok:   {msg}")


def parse_templates(path):
    """Return {name: bytes} for each `name:` label followed by .byte lines."""
    with open(path) as f:
        lines = f.read().splitlines()
    out = {}
    i = 0
    while i < len(lines):
        line = lines[i].split("#", 1)[0].strip()
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*):$", line)
        if m:
            name = m.group(1)
            data = bytearray()
            j = i + 1
            while j < len(lines):
                dl = lines[j].split("#", 1)[0].strip()
                if not dl.startswith(".byte"):
                    break
                vals = dl.split(None, 1)[1]
                for tok in re.split(r"[\s,]+", vals):
                    if tok:
                        data.append(int(tok, 0))
                j += 1
            if data:
                out[name] = bytes(data)
            i = j
            continue
        i += 1
    return out


def crc32_reflected(data):
    """Mirror of lbl_fcs: reflected CRC-32, poly 0xEDB88320, init/xor 0xFFFFFFFF."""
    crc = 0xFFFFFFFF
    poly = 0xEDB88320
    for b in data:
        crc ^= b
        for _ in range(8):
            lsb = crc & 1
            crc >>= 1
            if lsb:
                crc ^= poly
    return crc ^ 0xFFFFFFFF


def cksum16(data):
    """Mirror of lbl_cksum16 over an even-length byte string (big-endian words)."""
    assert len(data) % 2 == 0
    s = 0
    for i in range(0, len(data), 2):
        s += (data[i] << 8) | data[i + 1]
        s &= 0xFFFFFFFF
    while s >> 16:
        s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF


def main():
    print(f"== check_ethnet: {SRC} vs mkframes ==")
    if not os.path.exists(SRC):
        print(f"FAIL: {SRC} not found")
        return 1
    parsed = parse_templates(SRC)

    # --- 1 & 2: template bytes identical + 8-byte aligned -------------------
    print("[1/2] template bytes vs mkframes, 8-byte alignment")
    for name, ref, org in TEMPLATES:
        got = parsed.get(name)
        if got is None:
            fail(f"{name}: label/.byte block not found in eth_net.s")
            continue
        if len(got) != len(ref):
            fail(f"{name}: length {len(got)} != mkframes {len(ref)}")
            continue
        if len(got) % 8 != 0:
            fail(f"{name}: length {len(got)} not a multiple of 8")
        diff = [k for k in range(len(ref)) if got[k] != ref[k]]
        if diff:
            k = diff[0]
            fail(f"{name}: {len(diff)} byte(s) differ; first at +{k}: "
                 f"eth_net=0x{got[k]:02x} mkframes=0x{ref[k]:02x}")
        else:
            ok(f"{name}: {len(got)} B identical, {len(got)//8} bursts, @ {org:#x}")

    # --- 3: FCS correctness --------------------------------------------------
    print("[3] FCS = CRC-32(body) little-endian, per template")
    for name, ref, _ in TEMPLATES:
        body, fcs = ref[:-4], ref[-4:]
        c = crc32_reflected(body)
        expect = bytes([c & 0xFF, (c >> 8) & 0xFF, (c >> 16) & 0xFF, (c >> 24) & 0xFF])
        if fcs == expect and fcs == M.fcs_bytes(body):
            ok(f"{name}: FCS {fcs.hex()} correct")
        else:
            fail(f"{name}: FCS {fcs.hex()} != crc32 {expect.hex()}")

    # --- 4: patch offsets land on intended fields ----------------------------
    print("[4] runtime patch offsets")
    L = M.layout()
    req = parsed.get("dhcp_req_frame", b"")
    if len(req) >= 297:
        # opt50 (requested IP): code@285=0x32, len@286=0x04, value@287..290
        # opt54 (server id):    code@291=0x36, len@292=0x04, value@293..296
        if req[282:285] == bytes([53, 1, 3]):
            ok("dhcp_req: opt53 msg-type=REQUEST(3) @282")
        else:
            fail(f"dhcp_req: opt53 @282 = {req[282:285].hex()} (want 350103)")
        if req[285] == 0x32 and req[286] == 0x04:
            ok("dhcp_req: opt50 code/len @285/286, value@287..290 patchable")
        else:
            fail(f"dhcp_req: opt50 @285 = {req[285]:#x}/{req[286]:#x} (want 0x32/0x04)")
        if req[291] == 0x36 and req[292] == 0x04:
            ok("dhcp_req: opt54 code/len @291/292, value@293..296 patchable")
        else:
            fail(f"dhcp_req: opt54 @291 = {req[291]:#x}/{req[292]:#x} (want 0x36/0x04)")
    else:
        fail("dhcp_req: too short to check options")

    ping = parsed.get("ping_frame", b"")
    if len(ping) >= 42:
        if ping[14] == 0x45:
            ok("ping: IPv4 @14 (0x45)")
        else:
            fail(f"ping: byte@14 = {ping[14]:#x} (want 0x45)")
        if ping[23] == 1:
            ok("ping: IP proto=ICMP(1) @23")
        else:
            fail(f"ping: ip_proto @23 = {ping[23]} (want 1)")
        if ping[L["icmp_type"]] == 0x08:
            ok("ping: ICMP type=echo-request(8) @34")
        else:
            fail(f"ping: icmp_type @34 = {ping[L['icmp_type']]:#x} (want 8)")
        if ping[38:40] == bytes([0x12, 0x34]):
            ok("ping: ICMP id=0x1234 @38..39")
        else:
            fail(f"ping: icmp id @38 = {ping[38:40].hex()} (want 1234)")
        if ping[30:34] == M.ipv4("192.168.1.1"):
            ok("ping: IP dst=192.168.1.1 @30..33 (template default)")
        else:
            fail(f"ping: ip_dst @30 = {ping[30:34].hex()}")

    arp = parsed.get("arp_frame", b"")
    if len(arp) >= 42:
        if arp[12:14] == bytes([0x08, 0x06]):
            ok("arp: ethertype=ARP(0x0806) @12")
        else:
            fail(f"arp: ethertype @12 = {arp[12:14].hex()} (want 0806)")
        if arp[20:22] == bytes([0x00, 0x01]):
            ok("arp: op=request(1) @20")
        else:
            fail(f"arp: op @20 = {arp[20:22].hex()} (want 0001)")
        if arp[22:28] == M.SRC_MAC:
            ok("arp: sha = our MAC @22..27")
        else:
            fail(f"arp: sha @22 = {arp[22:28].hex()} (want {M.SRC_MAC.hex()})")

    # --- 5: IP checksum mirror algorithm -------------------------------------
    print("[5] IP checksum mirror (lbl_cksum16/lbl_ipcksum)")
    if len(ping) >= 34:
        hdr = bytearray(ping[14:34])
        hdr[10:12] = bytes(2)              # zero the cksum field (hdr+10 == frame 24)
        c = cksum16(bytes(hdr))
        hdr[10:12] = bytes([(c >> 8) & 0xFF, c & 0xFF])
        if cksum16(bytes(hdr)) == 0:
            ok("ping: IP cksum verifies to 0 after patch (algorithm correct)")
        else:
            fail("ping: IP cksum does not verify to 0")
        # ICMP checksum over the 16-byte ICMP header+payload (frame 34..49)
        if len(ping) >= 50:
            ic = bytearray(ping[34:50])
            ic[2:4] = bytes(2)             # zero icmp cksum
            ci = cksum16(bytes(ic))
            ic[2:4] = bytes([(ci >> 8) & 0xFF, ci & 0xFF])
            if cksum16(bytes(ic)) == 0:
                ok("ping: ICMP cksum verifies to 0 (algorithm correct)")
            else:
                fail("ping: ICMP cksum does not verify to 0")

    print()
    if FAILURES:
        print(f"RESULT: {len(FAILURES)} FAILURE(S)")
        return 1
    print("RESULT: ALL CHECKS PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())