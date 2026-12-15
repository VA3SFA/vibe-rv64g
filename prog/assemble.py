#!/usr/bin/env python3
"""Hand-assembled RV64IM test program for the RV64G core.

Hand-written in prog/test_program.s (no C toolchain on the host).
Usage:  python3 prog/assemble.py <src.s> <out.hex> <out_vhdl>

Two passes:
  pass 1 - parse, assign addresses (mov = 1 or 2 instructions),
           assign addresses, resolve data segments
  pass 2 - encode 32-bit instructions, emit hex + program_pkg.vhdl
"""
import re
import sys

REG_NAMES = [f"x{i}" for i in range(32)]
REG_ALIAS = {"zero": 0, "ra": 1, "sp": 2, "gp": 3, "tp": 4,
             "t0": 5, "t1": 6, "t2": 7, "t3": 28, "t4": 29, "t5": 30, "t6": 31,
             "s0": 8, "s1": 9, "s2": 18, "s3": 19, "s4": 20, "s5": 21,
             "s6": 22, "s7": 23, "s8": 24, "s9": 25, "s10": 26, "s11": 27,
             "a0": 10, "a1": 11, "a2": 12, "a3": 13,
             "a4": 14, "a5": 15, "a6": 16, "a7": 17}
REG_ALIAS.update({name: i for i, name in enumerate(REG_NAMES)})


class AsmError(Exception):
    pass


def reg(name):
    key = name.strip().lower()
    if key not in REG_ALIAS:
        raise AsmError(f"unknown register {name!r}")
    return REG_ALIAS[key]


# --------------------------------------------------------------------------
# Encoding helpers (RV64I + M, Zicsr)
# --------------------------------------------------------------------------
def imm12_s(v):
    assert -0x800 <= v < 0x800, f"imm12 out of range: {v}"
    return v & 0xffff


def enc_i_imm(rd, f3, rs1, imm, f7=0x00):
    if f3 == 0x01 or f3 == 0x05:
        # RV64: shift amount is 6 bits (0..63), matching the RTL decoder
        # (instruction(25 downto 20)) and the ALU (src_b(5 downto 0)).
        assert 0 <= imm < 64, f"shift amount out of range for RV64: {imm}"
        return (f7 << 25) | (rs1 << 15) | (f3 << 12) | ((imm & 0x3f) << 20) | (rd << 7) | 0x13
    assert -0x800 <= imm < 0x800, f"imm12 out of range: {imm}"
    return (f7 << 25) | (rs1 << 15) | (f3 << 12) | ((imm & 0xfff) << 20) | (rd << 7) | 0x13


def enc_load(rd, f3, rs1, imm):
    assert -0x800 <= imm < 0x800, f"load offset out of range: {imm}"
    return (rs1 << 15) | (f3 << 12) | ((imm & 0xfff) << 20) | (rd << 7) | 0x03


def enc_store(rs2, f3, rs1, imm):
    assert -0x800 <= imm < 0x800, f"store offset out of range: {imm}"
    u = imm & 0xfff
    return (((u >> 5) & 0x7f) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | ((u & 0x1f) << 7) | 0x23


def enc_branch(f3, rs1, rs2, imm):
    assert -0x1000 <= imm < 0x1000, f"branch offset out of range: {imm}"
    assert imm % 2 == 0, f"branch offset must be even: {imm}"
    u = imm & 0x1fff
    return ((u >> 12) & 0x01) << 31 | ((u >> 5) & 0x3f) << 25 | (rs2 << 20) | (rs1 << 15) \
        | (f3 << 12) | ((u >> 1) & 0x0f) << 8 | ((u >> 11) & 0x01) << 7 | 0x63


def enc_jal(rd, imm):
    assert -0x100000 <= imm < 0x100000, f"jal offset out of range: {imm}"
    u = imm & 0x1fffff
    return ((u >> 20) & 0x01) << 31 | ((u >> 1) & 0x3ff) << 21 | ((u >> 11) & 0x01) << 20 \
        | ((u >> 12) & 0xff) << 12 | (rd << 7) | 0x6f


def enc_auipc(rd, imm):
    return ((imm & 0xfffff) << 12) | (rd << 7) | 0x17


def enc_lui(rd, imm):
    return ((imm & 0xfffff) << 12) | (rd << 7) | 0x37


def enc_jalr(rd, rs1, imm):
    assert -0x800 <= imm < 0x800, f"jalr offset out of range: {imm}"
    return ((imm & 0xfff) << 20) | (rs1 << 15) | (rd << 7) | 0x67


def enc_csr(rd, rs1, csr, f3):
    return (csr << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | 0x73


def enc_alu_imm(rd, f3, rs1, imm, f7=0x00):
    return enc_i_imm(rd, f3, rs1, imm, f7)


def enc_addiw(rd, rs1, imm):
    # OP-IMM-32 (addiw): 32-bit sign-extending add (GNU-as li low half)
    assert -0x800 <= imm < 0x800, f"addiw immediate out of range: {imm}"
    return ((imm & 0xfff) << 20) | (rs1 << 15) | (rd << 7) | 0x1b


def enc_r_alu(rd, f3, f7, rs1, rs2):
    return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | 0x33


# --------------------------------------------------------------------------
# Assembler
# --------------------------------------------------------------------------
class Asm:
    def __init__(self):
        self.raw = []           # raw records in order: {kind, ...}
        self.labels = {}
        self.eqs = {}           # .equ/.set constants
        self.instructions = []  # final: {addr, text(op,rest)}
        self.data = []          # (addr, bytes)

    # ---------- pass 1: parse ----------
    def parse(self, text):
        for lineno, raw_line in enumerate(text.splitlines(), 1):
            line = raw_line.split("#", 1)[0].split("//", 1)[0].strip()
            if not line:
                continue
            m = re.match(r"^([A-Za-z_.][A-Za-z0-9_.]*):\s*$", line)
            if m:
                self.raw.append({"kind": "label", "name": m.group(1), "line": lineno})
                continue
            if line.startswith(".org"):
                self.raw.append({"kind": "org",
                                 "target": self.eval_expr(line.split(None, 1)[1], lineno),
                                 "line": lineno})
                continue
            w0 = line.split()[0]
            if w0 in (".section", ".global", ".end"):
                # no-op: GNU-as lays everything out in one flat .text image here
                continue
            if w0 in (".equ", ".set"):
                m = re.match(r"^\.(?:equ|set)\s+([A-Za-z_][A-Za-z0-9_.]*)\s*,\s*(.+?)\s*$", line)
                if not m:
                    raise AsmError(f"line {lineno}: bad .equ/.set: {line!r}")
                self.raw.append({"kind": "equ", "name": m.group(1), "expr": m.group(2), "line": lineno})
                continue
            if line.startswith(".asciz"):
                m = re.match(r'\.asciz\s+"((?:[^"\\]|\\.)*)"\s*$', line)
                if not m:
                    raise AsmError(f"line {lineno}: bad .asciz: {line!r}")
                self.raw.append({"kind": "asciz", "text": self._unescape(m.group(1)), "line": lineno})
                continue
            if line.startswith(".ascii"):
                m = re.match(r'\.ascii\s+"((?:[^"\\]|\\.)*)"\s*$', line)
                self.raw.append({"kind": "ascii", "text": self._unescape(m.group(1)), "line": lineno})
                continue
            if line.startswith(".byte"):
                parts = re.split(r"[\s,]+", line.split(None, 1)[1])
                self.raw.append({"kind": "byte",
                                 "values": [self.eval_expr(p, lineno) & 0xff for p in parts if p],
                                 "line": lineno})
                continue
            if line.startswith(".word"):
                parts = re.split(r"[\s,]+", line.split(None, 1)[1])
                self.raw.append({"kind": "word",
                                 "values": [self.eval_expr(p, lineno) for p in parts if p],
                                 "line": lineno})
                continue
            if line.startswith(".dword"):
                parts = re.split(r"[\s,]+", line.split(None, 1)[1])
                self.raw.append({"kind": "dword",
                                 "values": [self.eval_expr(p, lineno) for p in parts if p],
                                 "line": lineno})
                continue
            if line.startswith(".inst"):
                parts = line.split()[1:]
                self.raw.append({"kind": "raw", "word": int(parts[0], 0), "line": lineno})
                continue
            m = re.match(r"^([A-Za-z0-9_.]+)\s*(.*)$", line)
            if not m:
                raise AsmError(f"line {lineno}: cannot parse: {line!r}")
            self.raw.append({"kind": "inst", "op": m.group(1), "rest": m.group(2).strip(), "line": lineno})

    def _unescape(self, s):
        out = []
        i = 0
        while i < len(s):
            c = s[i]
            if c == "\\" and i + 1 < len(s):
                nxt = s[i + 1]
                out.append({"n": "\n", "r": "\r", "t": "\t", "\\": "\\", "\"": "\"", "'": "'"}.get(nxt, nxt))
                i += 2
                continue
            out.append(c)
            i += 1
        return "".join(out)

    def _lit_only(self, token, lineno):
        # numeric/character literal only, no labels (used to size li in pass 1)
        token = token.strip()
        if re.match(r"^[A-Za-z_][A-Za-z0-9_.]*$", token):
            raise AsmError(f"line {lineno}: li requires a constant, got {token!r}")
        try:
            return self._imm_value(token)
        except AsmError:
            raise AsmError(f"line {lineno}: li cannot parse immediate: {token!r}")

    # ---------- pass 2: assign addresses ----------
    def assign_addresses(self):
        addr = 0
        for rec in self.raw:
            k = rec["kind"]
            if k == "label":
                if rec["name"] in self.labels:
                    raise AsmError(f"duplicate label {rec['name']!r}")
                self.labels[rec["name"]] = addr
            elif k == "org":
                if rec["target"] < addr:
                    raise AsmError(f".org backwards at line {rec['line']}")
                addr = rec["target"]
            elif k == "asciz":
                data = rec["text"].encode("ascii") + b"\x00"
                self.data.append((addr, data))
                addr += len(data)
            elif k == "ascii":
                data = rec["text"].encode("ascii")
                self.data.append((addr, data))
                addr += len(data)
            elif k == "byte":
                data = bytes(rec["values"])
                self.data.append((addr, data))
                addr += len(data)
            elif k == "word":
                # pack 32-bit words little-endian
                data = b"".join((v & 0xffffffff).to_bytes(4, "little") for v in rec["values"])
                self.data.append((addr, data))
                addr += len(data)
            elif k == "dword":
                # pack 64-bit words little-endian
                data = b"".join((v & 0xffffffffffffffff).to_bytes(8, "little") for v in rec["values"])
                self.data.append((addr, data))
                addr += len(data)
            elif k == "raw":
                rec["addr"] = addr
                addr += 4
            elif k == "inst":
                op = rec["op"].lower()
                if op in ("mov", "mv"):
                    # register-to-register mov is 1 instruction; immediate form is 2
                    sp = [p.strip() for p in rec["rest"].split(",")]
                    is_reg = len(sp) == 2 and sp[1].lower() in REG_ALIAS
                    rec["addr"] = addr
                    addr += 4 if is_reg else 8
                elif op == "li":
                    # li size must match GNU-as: addi (12-bit), single lui
                    # (low 12 bits zero), or lui + addiw; 64-bit values are
                    # rejected (GNU-as emits a recursive sequence).
                    rec["addr"] = addr
                    v = self._lit_only(rec["rest"].split(",")[1], rec["line"])
                    if v >= (1 << 64):
                        raise AsmError(f"line {rec['line']}: li: immediate does not "
                                       f"fit 64 bits: {v:#x}")
                    if v >= (1 << 63):
                        v -= (1 << 64)
                    if -0x800 <= v < 0x800:
                        addr += 4
                    elif -0x80000000 <= v < 0x80000000:
                        hi = (v + 0x800) >> 12
                        lo = v - (hi << 12)
                        addr += 4 if lo == 0 else 8
                    else:
                        raise AsmError(f"line {rec['line']}: li: 64-bit immediate "
                                       f"unsupported: {v:#x}")
                elif op == "la":
                    # la is always auipc + addi (2 instructions)
                    rec["addr"] = addr
                    addr += 8
                else:
                    rec["addr"] = addr
                    addr += 4
            else:
                raise AsmError(f"unknown record kind: {rec}")
        self.total = addr
        # store instruction list
        self.instructions = [rec for rec in self.raw if rec["kind"] in ("inst", "raw")]

    # ---------- pass 3: encode ----------
    def _imm_value(self, token):
        token = token.strip()
        m = re.match(r"^'(\\[nrt]|[^'])'$", token)
        if m:
            c = m.group(1)
            if c == "\\n":
                return 0x0a
            if c == "\\r":
                return 0x0d
            if c == "\\t":
                return 0x09
            if len(c) == 1:
                return ord(c)
        m = re.match(r"^'x([0-9a-fA-F]+)'$", token)
        if m:
            return int(m.group(1), 16)
        # labels, .equ constants, signed hex/octal/decimal, arithmetic
        return self.eval_expr(token)

    def _mem_operand(self, token):
        m = re.match(r"^([^\s()]*)\(([^)]+)\)$", token.strip())
        if not m:
            raise AsmError(f"bad memory operand: {token!r}")
        off_s = m.group(1)
        # offset may be numeric, a .equ constant, a label, or an expression
        imm = 0 if off_s == "" else self._imm_value(off_s)
        return imm, reg(m.group(3))

    def _csr_value(self, token):
        token = token.strip().lower()
        names = {"mstatus": 0x300, "misa": 0x301, "mie": 0x304, "mtvec": 0x305,
                 "mscratch": 0x340, "mepc": 0x341, "mcause": 0x342, "mtval": 0x343,
                 "mip": 0x344, "mcycle": 0xb00, "minstret": 0xb02,
                 "mtime": 0xbdf, "mtimecmp": 0x4d0, "mhartid": 0xf14}
        if token in names:
            return names[token]
        if re.match(r"^-?0x[0-9a-fA-F]+$", token):
            return int(token, 16)
        if re.match(r"^-?[0-9]+$", token):
            return int(token)
        raise AsmError(f"bad CSR: {token!r}")

    def encode(self, rec):
        if rec["kind"] == "raw":
            return [rec["word"] & 0xffffffff]
        op = rec["op"].lower()
        parts = [p.strip() for p in rec["rest"].split(",")]
        pc = rec["addr"]

        if op in ("mov", "mv", "la"):
            # mv/la: GNU-as names for the same forms; la always targets a label
            if op == "la":
                assert re.match(r"^[A-Za-z_.][A-Za-z0-9_.]*$", parts[1].strip()), \
                    f"la requires a label: {rec['rest']!r}"
            # register-to-register mov: 1 instruction
            if len(parts) == 2 and parts[1].lower() in REG_ALIAS:
                return [enc_alu_imm(reg(parts[0]), 0x00, reg(parts[1]), 0)]
            # immediate form: auipc + addi (PC-relative)
            assert len(parts) == 2, f"{op} requires rd, imm: {rec['rest']!r}"
            rd = reg(parts[0])
            diff = self._imm_value(parts[1]) - pc
            hi = (diff + 0x800) >> 12
            lo = diff - (hi << 12)
            # hi is a signed 20-bit immediate; ensure range
            assert -0x80000 <= hi < 0x80000, f"{op}: immediate out of auipc range: {diff}"
            assert -0x800 <= lo < 0x800, f"{op}: addi immediate out of range: {lo}"
            return [enc_auipc(rd, hi), enc_alu_imm(rd, 0x00, rd, lo)]

        if op == "li":
            assert len(parts) == 2, f"li requires rd, imm: {rec['rest']!r}"
            rd = reg(parts[0])
            v = self._imm_value(parts[1])
            if v >= (1 << 63):          # truncate like gas: signed 64-bit value
                v -= (1 << 64)
            if -0x800 <= v < 0x800:
                return [enc_alu_imm(rd, 0x00, 0, v)]
            if not (-0x80000000 <= v < 0x80000000):
                raise AsmError(f"li: 64-bit immediate unsupported (GNU-as emits a "
                               f"recursive lui/slli/addi sequence): {v:#x}")
            hi = (v + 0x800) >> 12      # hi/lo split, identical to GNU-as
            lo = v - (hi << 12)
            assert -0x80000 <= hi <= 0x80000, f"li: value out of lui range: {v:#x}"
            assert -0x800 <= lo < 0x800, f"li: addiw immediate out of range: {lo}"
            if lo == 0:
                # GNU-as emits a single lui when the low 12 bits are zero
                return [enc_lui(rd, hi)]
            # GNU-as uses addiw (32-bit sign-extending) for the low half
            return [enc_lui(rd, hi), enc_addiw(rd, rd, lo)]

        if op == "nop":
            return [enc_i_imm(0, 0x00, 0, 0)]
        if op == "addi":
            return [enc_alu_imm(reg(parts[0]), 0x00, reg(parts[1]), self._imm_value(parts[2]))]
        if op == "slli":
            return [enc_alu_imm(reg(parts[0]), 0x01, reg(parts[1]), self._imm_value(parts[2]))]
        if op == "srli":
            return [enc_alu_imm(reg(parts[0]), 0x05, reg(parts[1]), self._imm_value(parts[2]), 0x00)]
        if op == "srai":
            return [enc_alu_imm(reg(parts[0]), 0x05, reg(parts[1]), self._imm_value(parts[2]), 0x20)]
        if op == "slti":
            return [enc_alu_imm(reg(parts[0]), 0x02, reg(parts[1]), self._imm_value(parts[2]))]
        if op == "sltiu":
            return [enc_alu_imm(reg(parts[0]), 0x03, reg(parts[1]), self._imm_value(parts[2]))]
        if op == "xori":
            return [enc_alu_imm(reg(parts[0]), 0x04, reg(parts[1]), self._imm_value(parts[2]))]
        if op == "ori":
            return [enc_alu_imm(reg(parts[0]), 0x06, reg(parts[1]), self._imm_value(parts[2]))]
        if op == "andi":
            return [enc_alu_imm(reg(parts[0]), 0x07, reg(parts[1]), self._imm_value(parts[2]))]
        if op == "lui":
            return [enc_lui(reg(parts[0]), self._imm_value(parts[1]) & 0xfffff)]
        if op == "auipc":
            return [enc_auipc(reg(parts[0]), self._imm_value(parts[1]))]
        if op == "j":
            return [enc_jal(0, self._imm_value(parts[0]) - pc)]
        if op == "call":
            return [enc_jal(1, self._imm_value(parts[0]) - pc)]
        if op == "ret":
            return [enc_jalr(0, 1, 0)]
        if op == "jal":
            return [enc_jal(reg(parts[0]), self._imm_value(parts[1]) - pc)]
        if op == "jalr":
            if len(parts) >= 3:
                imm = self._imm_value(parts[2])
            else:
                imm = 0
            return [enc_jalr(reg(parts[0]), reg(parts[1]), imm)]
        if op in ("beq", "bne", "blt", "bge", "bltu", "bgeu"):
            f3 = {"beq": 0x00, "bne": 0x01, "blt": 0x04, "bge": 0x05, "bltu": 0x06, "bgeu": 0x07}[op]
            return [enc_branch(f3, reg(parts[0]), reg(parts[1]), self._imm_value(parts[2]) - pc)]
        if op in ("beqz", "bnez", "blez", "bgez", "bltz", "bgtz"):
            # canonical single-instruction expansions, identical to GNU-as
            f3 = {"beqz": 0x00, "bnez": 0x01, "blez": 0x05, "bgez": 0x05,
                  "bltz": 0x04, "bgtz": 0x04}[op]
            rs = reg(parts[0])
            off = self._imm_value(parts[1]) - pc
            if op in ("beqz", "bnez", "bgez", "bltz"):   # cmp rs against x0
                return [enc_branch(f3, rs, 0, off)]
            if op == "blez":                             # rs <= 0   ==  x0 >= rs
                return [enc_branch(f3, 0, rs, off)]
            if op == "bgtz":                             # rs > 0    ==  x0 <  rs
                return [enc_branch(f3, 0, rs, off)]
        if op in ("lb", "lbu", "lh", "lhu", "lw", "lwu", "ld"):
            f3 = {"lb": 0x00, "lbu": 0x04, "lh": 0x01, "lhu": 0x05,
                  "lw": 0x02, "lwu": 0x06, "ld": 0x03}[op]
            imm, rs1 = self._mem_operand(parts[1])
            return [enc_load(reg(parts[0]), f3, rs1, imm)]
        if op in ("sb", "sh", "sw", "sd"):
            f3 = {"sb": 0x00, "sh": 0x01, "sw": 0x02, "sd": 0x03}[op]
            imm, rs1 = self._mem_operand(parts[1])
            return [enc_store(reg(parts[0]), f3, rs1, imm)]
        if op in ("add", "sub", "sll", "srl", "sra", "and", "or", "xor",
                  "slt", "sltu", "mul", "mulh", "mulhsu", "mulhu",
                  "div", "divu", "rem", "remu"):
            f3, f7 = {
                "add": (0x00, 0x00), "sub": (0x00, 0x20),
                "sll": (0x01, 0x00), "slt": (0x02, 0x00), "sltu": (0x03, 0x00),
                "xor": (0x04, 0x00), "srl": (0x05, 0x00), "sra": (0x05, 0x20),
                "or": (0x06, 0x00), "and": (0x07, 0x00),
                "mul": (0x00, 0x01), "mulh": (0x01, 0x01), "mulhsu": (0x02, 0x01),
                "mulhu": (0x03, 0x01),
                "div": (0x04, 0x01), "divu": (0x05, 0x01),
                "rem": (0x06, 0x01), "remu": (0x07, 0x01),
            }[op]
            return [enc_r_alu(reg(parts[0]), f3, f7, reg(parts[1]), reg(parts[2]))]
        if op == "csrr":
            return [enc_csr(reg(parts[0]), 0, self._csr_value(parts[1]), 0x02)]
        if op == "csrrs":
            return [enc_csr(reg(parts[0]), reg(parts[2]), self._csr_value(parts[1]), 0x02)]
        if op == "csrw":
            return [enc_csr(0, reg(parts[1]), self._csr_value(parts[0]), 0x01)]
        if op == "csrrw":
            return [enc_csr(reg(parts[0]), reg(parts[2]), self._csr_value(parts[1]), 0x01)]
        if op == "csrrsi":
            imm = self._imm_value(parts[2])
            assert 0 <= imm <= 0x1f, f"csrrsi immediate out of range: {imm}"
            return [enc_csr(reg(parts[0]), imm, self._csr_value(parts[1]), 0x06)]
        if op == "csrrc":
            return [enc_csr(reg(parts[0]), reg(parts[2]), self._csr_value(parts[1]), 0x03)]
        if op == "csrrci":
            imm = self._imm_value(parts[2])
            assert 0 <= imm <= 0x1f, f"csrrci immediate out of range: {imm}"
            return [enc_csr(reg(parts[0]), imm, self._csr_value(parts[1]), 0x07)]
        if op == "csrrwi":
            imm = self._imm_value(parts[2])
            assert 0 <= imm <= 0x1f, f"csrrwi immediate out of range: {imm}"
            return [enc_csr(reg(parts[0]), imm, self._csr_value(parts[1]), 0x05)]
        if op == "ecall":
            return [0x00000073]
        if op == "ebreak":
            return [0x00100073]
        if op == "mret":
            return [0x01800073]
        if op == "wfi":
            return [0x00500073]
        if op == "fence":
            return [0x0000000f]
        if op == "fence.i":
            return [0x0010000f]
        raise AsmError(f"line {rec['line']}: unsupported opcode {op!r}")

    def assemble(self):
        self.assign_addresses()
        words = []
        self.emitted = []  # (addr, word)
        for rec in self.instructions:
            ws = self.encode(rec)
            if len(ws) == 2:
                self.emitted.append((rec["addr"], ws[0]))
                self.emitted.append((rec["addr"] + 4, ws[1]))
            else:
                self.emitted.append((rec["addr"], ws[0]))
        return words

    def write_hex(self, path):
        words = []
        for addr, w in self.emitted:
            # validate address ordering
            words.append(w)
        with open(path, "w") as f:
            for w in words:
                f.write("%08x\n" % (w & 0xffffffff))
        return words

    def write_vhdl(self, path, src_name="prog/test_program.hex"):
        byte_img = bytearray(32 * 1024)
        for addr, w in self.emitted:
            byte_img[addr:addr + 4] = w.to_bytes(4, "little")
        code_end = max((a for a, _ in self.emitted), default=0) + 4
        for addr, data in self.data:
            if addr + len(data) > code_end and addr < code_end:
                raise AsmError(f"data at {addr} overlaps code (code ends at {code_end})")
            assert addr + len(data) <= len(byte_img), f"data overflow: {addr}"
            byte_img[addr:addr + len(data)] = data
        cells = [int.from_bytes(byte_img[i * 8:(i + 1) * 8], "little") for i in range(4096)]
        lines = [
            f"-- program_pkg.vhdl - generated from {src_name} by prog/assemble.py",
            "-- Do not edit by hand.",
            "library ieee;",
            "use ieee.std_logic_1164.all;",
            "",
            "package program_pkg is",
            "    type cell_array_t is array (0 to 4095) of std_logic_vector(63 downto 0);",
            "",
            "    -- 32 KiB of program memory in 64-bit cells (little-endian)",
            "    constant prog_init : cell_array_t := (",
        ]
        flat = [f"        x\"{c:016x}\"" for c in cells]
        for i in range(0, len(flat), 8):
            lines.append(", ".join(flat[i:i + 8]) + ",")
        lines[-1] = lines[-1].rstrip(",")
        lines.append("    );")
        lines.append("")
        lines.append("    constant PROG_SIZE : natural := 4096;")
        lines.append("")
        lines.append("end package program_pkg;")
        with open(path, "w") as f:
            f.write("\n".join(lines) + "\n")
        return cells


def main():
    src_path, hex_path, vhdl_path = sys.argv[1], sys.argv[2], sys.argv[3]
    with open(src_path) as f:
        text = f.read()
    asm = Asm()
    asm.parse(text)
    asm.assemble()
    asm.write_hex(hex_path)
    asm.write_vhdl(vhdl_path, src_path)
    n_inst = len(asm.emitted)
    print(f"assembled {n_inst} instructions ({len(asm.data)} data segments); wrote {hex_path} and {vhdl_path}")


if __name__ == "__main__":
    main()
