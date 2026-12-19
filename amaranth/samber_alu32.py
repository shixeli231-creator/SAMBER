"""SAMBER v1.0 - Uniform 32-bit ALU (Amaranth HDL starter).

Your job: fill in the TODOs inside elaborate() to match rtl/samber_alu32.v!
When you think it's ready, run:
    uv run python test_alu32.py
"""

from enum import IntEnum
from amaranth import *


class AluOp(IntEnum):
    PASS_A = 0
    ADD = 1
    SUB = 2
    XOR = 3
    AND = 4
    OR = 5
    SRA = 6
    SLL = 7
    SLT = 8


class SamberAlu32(Elaboratable):
    def __init__(self, has_shift: bool = True, has_cmp: bool = True):
        self.has_shift = has_shift
        self.has_cmp = has_cmp

        # Inputs (unsigned 4-bit op, unsigned 32-bit operands)
        self.op = Signal(4)
        self.a = Signal(32)
        self.b = Signal(32)

        # Outputs
        self.y = Signal(32)
        self.cmp_eq = Signal()
        self.cmp_lt = Signal()

    def elaborate(self, platform):
        m = Module()

        # -----------------------------------------------------------------
        # Step 1: Shared 32-bit add/sub
        #   - Check if self.op == AluOp.SUB
        #   - Compute add_res = a + (~b if sub else b) + sub
        # Hint: In Amaranth, combinational logic uses `m.d.comb += ...`
        #       and an inline ternary is `Mux(cond, when_true, when_false)`.
        # -----------------------------------------------------------------
        add_res = Signal(32)
        # TODO: write is_sub and drive add_res with m.d.comb += ...

        # -----------------------------------------------------------------
        # Step 2: Optional barrel shifter (SRA / SLL)
        #   - If self.has_shift is True:
        #       In Amaranth you can use `self.a.as_signed() >> self.b[:5]`
        #       for SRA, and `self.a << self.b[:5]` for SLL!
        #       (Or write the 5-stage bit-reversed shifter like Verilog.)
        #   - If self.has_shift is False:
        #       just pass self.a through.
        # -----------------------------------------------------------------
        sh_res = Signal(32)
        if self.has_shift:
            # TODO: drive sh_res for SRA vs SLL
            pass
        else:
            m.d.comb += sh_res.eq(self.a)

        # -----------------------------------------------------------------
        # Step 3: Optional comparator (cmp_eq, cmp_lt)
        #   - If self.has_cmp is True:
        #       cmp_eq = (a == b)
        #       cmp_lt = (a.as_signed() < b.as_signed())
        #   - If False, they stay 0 by default in Amaranth!
        # -----------------------------------------------------------------
        if self.has_cmp:
            # TODO: drive self.cmp_eq and self.cmp_lt
            pass

        # -----------------------------------------------------------------
        # Step 4: Output mux (m.Switch / m.Case)
        #   with m.Switch(self.op):
        #       with m.Case(AluOp.PASS_A):
        #           m.d.comb += self.y.eq(self.a)
        #       ...
        #       with m.Default():
        #           m.d.comb += self.y.eq(self.a)
        # -----------------------------------------------------------------
        # TODO: fill in all 9 AluOp cases

        return m
