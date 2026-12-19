"""Testbench for your hand-written SamberAlu32 (Amaranth 0.5)."""

from amaranth.sim import Simulator
from samber_alu32 import AluOp, SamberAlu32

MASK = 0xFFFFFFFF


def to_s32(x: int) -> int:
    x &= MASK
    return x - (1 << 32) if (x & 0x80000000) else x


def run_suite(has_shift: bool, has_cmp: bool):
    dut = SamberAlu32(has_shift=has_shift, has_cmp=has_cmp)
    sim = Simulator(dut)
    checks = 0
    failures = 0

    vectors = [
        (AluOp.PASS_A, 123, 456),
        (AluOp.ADD, 10, 32),
        (AluOp.ADD, 0xFFFFFFFF, 1),
        (AluOp.SUB, 50, 8),
        (AluOp.SUB, 8, 50),
        (AluOp.XOR, 0xAAAA5555, 0x0F0F0F0F),
        (AluOp.AND, 0xAAAA5555, 0x0F0F0F0F),
        (AluOp.OR, 0xAAAA0000, 0x00005555),
        (AluOp.SRA, 0x80000000, 4),
        (AluOp.SRA, 0x00000080, 3),
        (AluOp.SLL, 0x00000003, 5),
        (AluOp.SLL, 0x12345678, 0),
        (AluOp.SLT, 0xFFFFFFFF, 1),   # -1 < 1 -> 1
        (AluOp.SLT, 5, 5),            # 5 < 5 -> 0
        (AluOp.SLT, 10, 0xFFFFFFFF),  # 10 < -1 -> 0
    ]

    async def bench(ctx):
        nonlocal checks, failures
        for op, a, b in vectors:
            ctx.set(dut.op, int(op))
            ctx.set(dut.a, a)
            ctx.set(dut.b, b)

            # Expected outputs matching rtl/samber_alu32.v
            exp_eq = int((a & MASK) == (b & MASK)) if has_cmp else 0
            exp_lt = int(to_s32(a) < to_s32(b)) if has_cmp else 0

            if op == AluOp.PASS_A:
                exp_y = a & MASK
            elif op == AluOp.ADD:
                exp_y = (a + b) & MASK
            elif op == AluOp.SUB:
                exp_y = (a - b) & MASK
            elif op == AluOp.XOR:
                exp_y = (a ^ b) & MASK
            elif op == AluOp.AND:
                exp_y = (a & b) & MASK
            elif op == AluOp.OR:
                exp_y = (a | b) & MASK
            elif op == AluOp.SRA:
                exp_y = (to_s32(a) >> (b & 31)) & MASK if has_shift else (a & MASK)
            elif op == AluOp.SLL:
                exp_y = (a << (b & 31)) & MASK if has_shift else (a & MASK)
            elif op == AluOp.SLT:
                exp_y = exp_lt
            else:
                exp_y = a & MASK

            got_y = ctx.get(dut.y)
            got_eq = ctx.get(dut.cmp_eq)
            got_lt = ctx.get(dut.cmp_lt)

            checks += 1
            if (got_y, got_eq, got_lt) != (exp_y, exp_eq, exp_lt):
                failures += 1
                print(
                    f"FAIL ({op.name}, a=0x{a:08x}, b=0x{b:08x}): "
                    f"got y=0x{got_y:08x} eq={got_eq} lt={got_lt}, "
                    f"exp y=0x{exp_y:08x} eq={exp_eq} lt={exp_lt}"
                )

    sim.add_testbench(bench)
    sim.run()
    label = f"has_shift={has_shift}, has_cmp={has_cmp}"
    print(f"[{label}] {checks - failures}/{checks} passed")
    return failures


if __name__ == "__main__":
    total_fail = 0
    total_fail += run_suite(True, True)
    total_fail += run_suite(False, True)
    total_fail += run_suite(True, False)
    raise SystemExit(1 if total_fail else 0)
