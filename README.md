# SAMBER — 4-Core Pattern-Reusing Digital CPU

**SAMBER** is a custom 4-core digital silicon CPU architecture written in Verilog-2005. Instead of forcing programmers to manually multithread loops or constantly recompute repeated work, SAMBER detects repeating loops in **unmodified single-threaded machine code** directly in hardware, proves memory safety, caches results in compact ID-tagged "filing-cabinet" fridges, and automatically splits safe loops across 4 cores.

> **Status:** `v1.0` Uniform Silicon Overhaul — **`10/10` testbenches PASS (`4,341 / 4,341` checks, `0` warnings)** in Icarus Verilog 12.0, **`584 / 584` bit-exact** parity checks vs. official `PicoRV32`, and fits inside **`62%`** of a Lattice ECP5-85F FPGA.

---

## Architecture Overview

- **2×2 Core Cluster** (`0 → 1 → 3 → 2 → 0` clockwise `S/S → R` ring) — [`rtl/samber_4core_top.v`](rtl/samber_4core_top.v)
- **Uniform 32-bit Datapath** — [`rtl/samber_alu32.v`](rtl/samber_alu32.v) shared by both:
  - **Gear 3 Stove** (scalar CPU for general code, branches, calls, and dependent loops) — [`rtl/samber_c1_stove.v`](rtl/samber_c1_stove.v)
  - **Gear 2 Pre-Done Kitchen (`Bay A / Bay B`)** (5-stage pipelined loop accelerator) — [`rtl/samber_c1_kitchen.v`](rtl/samber_c1_kitchen.v)
- **Shared Central Auto-Crystallizer (Wall #2)** — [`rtl/samber_c2_crystallizer.v`](rtl/samber_c2_crystallizer.v): captures loops, checks induction/affine patterns and runtime memory aliasing, strips register names into a 64-bit `Pattern ID`, and dispatches across all 4 cores.
- **Gear 1 Filing-Cabinet ID-Tagged Fridges** — [`rtl/samber_fridge_bram.v`](rtl/samber_fridge_bram.v) (BRAM-backed) & [`rtl/samber_l1_fridge.v`](rtl/samber_l1_fridge.v): 2-way set-associative drawers indexed by low ID bits, redundant index bits stripped, slots kept in ascending `k0 < k1` order.
- **Memory Fabric** — 4× private `IMEM`, 4× true dual-port `DP16KD` `DMEM` ([`rtl/samber_dmem.v`](rtl/samber_dmem.v)), 4×4 Memory Network ([`rtl/samber_mem_net.v`](rtl/samber_mem_net.v)), Dual-Rail Info Highway, and Shared L3 Recipe/Dish Freezers.

---

## Unbiased Benchmark vs. Official `PicoRV32` (`RV32IM`)

Both designs were evaluated on the exact same 5 workloads (`µs = cycles / MHz`) targeting a **Lattice ECP5-85F-6**.

| Workload | 1-Core `PicoRV32` (`81.31 MHz` post-route) | 4-Core `PicoRV32` (`81.77 MHz`, manual 4 threads*) | 4-Core **SAMBER v1.0** (`29.94 MHz` post-place) | Winner (vs 1-Core / 4-Core) |
| :--- | :---: | :---: | :---: | :--- |
| **W1: `image_blend_256` (cold)** | `13,594` cyc (`167.2 µs`) | `~41.6 µs` | **`1,056` cyc (`35.3 µs`)** | **SAMBER `4.74×` / `1.18×` faster** |
| **W2: `image_blend_256` (repeat)** | `13,594` cyc (`167.2 µs`) | `~41.6 µs` | **`920` cyc (`30.7 µs`, `0` math runs)** | **SAMBER `5.44×` / `1.35×` faster** |
| **W3: `ai_dot_512`** | `15,388` cyc (`189.3 µs`) | `~47.0 µs` | **`1,644` cyc (`54.9 µs`)** | **SAMBER `3.45×` faster** *(4-core Pico `1.17×`)* |
| **W4: `progc_recurrence_64` (serial)** | `1,742` cyc (`21.4 µs`) | `21.3 µs` | **`601` cyc (`20.1 µs`)** | **SAMBER `1.07×` faster** *(near-tie post-route)* |
| **W5: `func_branch_test` (scalar)** | `115` cyc (`1.41 µs`) | `1.41 µs` | **`29` cyc (`0.97 µs`)** | **SAMBER `1.46×` faster** |

*\*4-Core `PicoRV32` `~cycles/4` assumes a programmer manually rewrites loops into 4 threads. SAMBER runs unmodified single-threaded binaries and splits work automatically in hardware.*

**Honest Tradeoffs:**
- **Area:** 4-core `PicoRV32` is **`~6.2×` smaller** (`8,247` vs `51,383` total `LUT4`s; `9%` vs `62%` of the ECP5-85F).
- **Clock:** SAMBER v1.0's `29.94 MHz` is **post-place** (typical post-route is ~10–20% lower), while `PicoRV32`'s `81.3–81.8 MHz` is **post-route**.
- **Strength:** SAMBER excels when running unmodified single-threaded loops and repeating workloads without recompiling or multithreading.

### ECP5-85F Resource Utilization (SAMBER v1.0)
- `Total LUT4s`: **`51,383 / 83,640` (`61%`)** *(down from `93,729` / `112%` before v1.0 overhaul)*
- `TRELLIS_COMB`: **`52,337 / 83,640` (`62%`)**
- `TRELLIS_FF`: **`23,118 / 83,640` (`27%`)**
- `DP16KD`: **`33 / 208` (`15%`)**
- `MULT18X18D`: **`40 / 156` (`25%`)**
- `TRELLIS_RAMW`: **`64 / 10,455` (`0%`)**

---

## Repository Layout

| Path | Description |
| :--- | :--- |
| [`rtl/`](rtl/) | Full 4-core Verilog-2005 RTL and 10 self-checking testbenches |
| [`bench/`](bench/) | Unmodified `PicoRV32` reference wrapper, hex programs, and head-to-head benchmark |
| [`programs/`](programs/) | Assembled `.sasm` and `.hex` workloads (`image_blend_256`, `ai_dot_512`, `func_branch_test`) |
| [`tools/`](tools/) | Zero-dependency assembler ([`samber_asm.mjs`](tools/samber_asm.mjs)) |
| [`sim/`](sim/) | Behavioral JS simulators (`samber_sim.mjs`, `samber_crystallizer.mjs`) |
| [`docs/`](docs/) | Architecture spec and frozen hardware contract |
| [`amaranth/`](amaranth/) | Starter Python/Amaranth HDL sandbox (`uv` + `amaranth==0.5.10`) for hand-porting |
| [`index.html`](index.html) | Interactive 4-Chef visual debugger |
| [`STATUS.md`](STATUS.md) | Detailed build log, synthesis metrics, and verification history |

---

## Quick Verification

With **Icarus Verilog (`iverilog` / `vvp`)** installed:

```powershell
# Run full 4-core SAMBER testbench
iverilog -g2005 -Wall -o $env:TEMP\tb4.vvp `
  rtl/samber_alu32.v rtl/samber_doorway.v rtl/samber_fridge_bram.v `
  rtl/samber_c2_throttle.v rtl/samber_c1_kitchen.v rtl/samber_imem.v `
  rtl/samber_dmem.v rtl/samber_mem_net.v rtl/samber_c1_stove.v `
  rtl/samber_c2_crystallizer.v rtl/samber_4core_top.v rtl/tb_samber_4core_top.v
vvp $env:TEMP\tb4.vvp
```

Full milestone details and per-module synthesis breakdowns are in [`STATUS.md`](STATUS.md).
