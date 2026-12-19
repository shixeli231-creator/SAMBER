# SAMBER v0.3 — Hardware Contract (Pre-Verilog Freeze)

> **Purpose:** Exact bit-widths, memory ports, packet formats, and hardware table limits frozen before writing Brick 1 of Verilog RTL. Every module in `rtl/` must obey this contract 1-to-1.

---

## 1. Clock, Reset & External Boot Port
* **Single Global Clock:** `clk` (rising edge) + synchronous active-low reset `rst_n`.
* **Reset State:** All 4 cores idle (`C/1 = IDLE`, `Bay A/B = invalid`, `L1 Fridges = empty`, `dishConfidence = 2`).
* **External Boot/Load Port:** Simple write port (`boot_we`, `boot_target_core[1:0]`, `boot_is_imem`, `boot_addr[9:0]`, `boot_wdata[31:0]`) loads `IMEM` & `DMEM` before pulsing `start_core[3:0]`.

---

## 2. Memory Architecture (4 Dual-Port Data SRAMs + Private `IMEM`)
* **Private Instruction Memory (`IMEM`):** `256 × 32-bit` per core. Strictly for `C/1` instruction fetch so fetches never stall data `LOAD / STORE`.
* **4 Separate Dual-Port Data SRAMs (`DMEM[0..3]`):** `1024 × 32-bit` (`4 KB`) per core:
  * **Port A (Private Local):** Connected directly to local `C/1` (`1`-cycle latency, zero contention).
  * **Port B (CPU-Wide 4×4 Memory Network):** Connects all 4 cores to all 4 `DMEM` banks via a lightweight 4×4 round-robin crossbar.
* **Global Address Map (12-bit word address in v0.3):**
  * `addr[11:10]` selects bank (`2'b00 = Core 0`, `2'b01 = Core 1`, `2'b10 = Core 2`, `2'b11 = Core 3`).
  * `addr[9:0]` selects word `0..1023` inside that core's SRAM.
  * Local hit (`addr[11:10] == CORE_ID`) uses Port A; remote access routes across Port B.

---

## 3. Fixed 32-Bit Scalar Instruction Format (`C/1` Gear 3 Stove)
```text
[31:28] opcode (4b) | [27:24] rd (4b) | [23:20] rs1 (4b) | [19:16] rs2 (4b) | [15:0] imm16 / targetPC (16b signed)
```
| Opcode | Mnemonic | Operation |
| :---: | :--- | :--- |
| `4'h0` | `HALT` | Stop core, assert `done` |
| `4'h1` | `LOAD` | `R[rd] = DMEM[R[rs1] + imm16]` |
| `4'h2` | `STORE` | `DMEM[R[rs1] + imm16] = R[rs2]` |
| `4'h3` | `ADD` | `R[rd] = R[rs1] + R[rs2]` |
| `4'h4` | `SUB` | `R[rd] = R[rs1] - R[rs2]` |
| `4'h5` | `MUL` | `R[rd] = R[rs1] * R[rs2]` (low 32b) |
| `4'h6` | `XOR` | `R[rd] = R[rs1] ^ R[rs2]` |
| `4'h7` | `ADDI` | `R[rd] = R[rs1] + imm16` |
| `4'h8` | `MULI` | `R[rd] = R[rs1] * imm16` |
| `4'h9` | `XORI` | `R[rd] = R[rs1] ^ imm16` |
| `4'hA` | `SHRI` | `R[rd] = R[rs1] >>> imm16[4:0]` (arithmetic) |
| `4'hB` | `SHLI` | `R[rd] = R[rs1] << imm16[4:0]` |
| `4'hC` | `BLT` | `if (signed(R[rs1]) < signed(R[rs2])) PC = imm16[7:0]` |

---

## 4. `C/1` Fixed Pre-Done Kitchen (`Bay A / Bay B`)
* **Fixed 6-Slot, 3-Stage Pipeline:**
  * **Stage 0:** 2 slots (`MUL / ALU`)
  * **Stage 1:** 2 slots (`ADD / SUB / SHIFT`)
  * **Stage 2:** 2 slots (`XOR / ADD`)
* **Double-Buffered Config (`Bay A` active, `Bay B` shadow):** Compact `64-bit` switch/op configuration per bay; `Bay A <-> Bay B` swap takes **`1` clock tick**.
* **Overflow Guard:** Loops needing `> 6` math slots or `> 3` stages cleanly return `REJECTED:KITCHEN_OVERFLOW` and execute on Gear 3.

---

## 5. `C/2` Fixed-Table Auto-Crystallizer & Throttle
Synthesizable fixed tables only:
* `16`-entry × `32-bit` instruction capture FIFO.
* `16 × 4-bit` register-to-slot rename table (`r0..r15`).
* `2` unsigned range comparators (`store_start <= load_end && load_start <= store_end`) for runtime memory alias safety.
* Streaming `64-bit` FNV-1a hasher for `Pattern ID` & `Amber Piece Seal`.
* `2-bit` saturating `dishConfidence` counter (`0..3`, reset `2`) + `3-bit` cold-sample counter (`1`-in-`8` L1 re-warm).

---

## 6. `s/s -> R` Clockwise Ring & Dual-Rail Info Highway Flit (`128-bit`)
Every cross-core wire strictly crosses `Sender.s/s ===> Receiver.R` (`Core 0 -> 1 -> 3 -> 2 -> 0`):
```text
[127:126] origin_id (2b) | [125:124] dest_id (2b) | [123:121] pkt_type (3b) | [120] last (1b)
[119:112] seq_piece (8b) | [111:64]  meta_tag (48b) | [63:0]  payload (64b)
Handshake signals: valid, ready
```
* `pkt_type`: `0=TASK_SPLIT`, `1=RESULT_RETURN`, `2=RECIPE_REQ`, `3=RECIPE_BCAST`, `4=SEAL_REQ`, `5=SEAL_RESP`.
* **Anti-Deadlock Rule:** Every `R` has a `2`-slot FIFO, and ring transit packets always drain ahead of injecting new local packets into `s/s`.
* **Coherence & Split Lock:** Amber Seals hash live input values (stale memory writes auto-miss). Active split address ranges are locked for the duration of a 4-chef split.

---

## 7. 5-Brick Verilog Build Order (`rtl/`)
1. **Brick 1:** `rtl/samber_doorway.v` (`s/s -> R` valid/ready 2-slot doorway + anti-deadlock testbench)
2. **Brick 2:** `rtl/samber_l1_fridge.v` (L1 Amber Fridge: ID + payload cache, 1-tick hit/miss)
3. **Brick 3:** `rtl/samber_c2_throttle.v` (`C/2` 2-bit Cold-Streak Throttle & Gear `1/2/3` picker)
4. **Brick 4:** `rtl/samber_c1_kitchen.v` (6-slot 3-stage Pre-Done Kitchen with `Bay A / Bay B` 1-tick swap)
5. **Brick 5:** `rtl/samber_2chef_ring.v` (2-Chef ring + dual-port SRAMs + real split & merge)
