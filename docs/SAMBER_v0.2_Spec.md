# SAMBER v0.2 — Architecture Specification

> **Status:** Conceptual Architecture v0.2 + Bit-Exact Cycle/Energy Simulation ([`sim/samber_sim.mjs`](../sim/samber_sim.mjs)).  
> **Substrate:** Fully digital, synchronous silicon CPU.  
> **Core Rule:** Freeze reusable sub-blocks in Amber when hot, skip straight to a pre-wired kitchen when data is fresh, throttle cold probes automatically, split big jobs in hardware across 4 stations, and run normal CPU code for everything else.

---

## 1. The Big Idea in Plain English

A normal CPU wastes time and energy doing three things over and over:
1. Recomputing the exact same math on inputs it already saw.
2. Re-reading and decoding the same short instruction loops for every new piece of data.
3. Spending hundreds of software cycles just to split a small parallel job across cores and merge the results.

**SAMBER** fixes this by turning each core into a **4-part Chef Station** arranged in a tight **4-Chef Cluster** (`Tile 0`–`Tile 3`):

| Kitchen Role | Silicon Block | Plain-English Job |
| :--- | :--- | :--- |
| **Chef** | **`C/1`** (Compute) | Does the actual work. Has **two stoves**: a fast **Pre-Done Kitchen** (double-buffered math grid `Bay A` / `Bay B`) for known recipes, plus a **Normal CPU Stove** so the chef is never limited to reheating. |
| **Inbound Servant** | **`R`** (Receive) | **Owns everything entering this chef's area** after leaving another chef's area (new tasks, split pieces, fetched recipes/dishes, returning answers). Checks packet health, computes incoming Amber Piece Seals, sets `FREE / BUSY / BACKPRESSURE`, and hands work to `C/2`. |
| **Head Assistant** | **`C/2`** (Scheduler / Prep / Combiner) | Decides **Gear 1, 2, or 3** using a **2-bit Cold-Streak Throttle**. Even when a finished dish isn't in the freezer, **`C/2` brings `C/1` a clean pre-done kitchen** (into shadow `Bay B`) shaped for that recipe. Also splits big parallel jobs across idle chefs, tracks piece IDs, and combines returned pieces at the origin. |
| **Outbound Servant** | **`S/S`** (Send / Store) | **Owns everything leaving this chef's area**—carries split work to other chefs' `R`, carries finished pieces back to the originating chef's `R` (or final output out of the cluster), and **freezes** useful recipes and Amber-sealed piece results into local fridges and the shared freezer. |
| **Fridge / Neighbors / Freezer** | **L1 Fridges + Info Highway + Shared L2 Freezer** | Each tile has a fast local **Recipe Fridge** and **Dish Fridge**. The **Information Highway** lets `R`/`C/2` peek into the other 3 chefs' fridges with bus arbitration and broadcast coalescing. A larger **Shared Freezer** backs all 4 tiles. |

---

## 2. Strict Inter-Tile Boundary (`Sender.S/S ===> Receiver.R`)

No chef ever reaches directly into another chef's `C/1` or `C/2`. **Every cross-tile transfer**—whether sending a split piece out or returning a finished result back—crosses strictly from the sender's **`S/S`** to the receiver's **`R`**:

```text
+-----------------------------------+           +-----------------------------------+
|          CHEF TILE 0 (Origin)     |           |          CHEF TILE 1 (Worker)     |
|                                   |           |                                   |
|  External Job ---> [ R ]          |           |                    [ R ]          |
|                      |            |           |                      |            |
|                      v            |           |                      v            |
|                   [ C/2 ]         |           |                   [ C/2 ]         |
|                  /   |   \        |           |                  /       \        |
|   Bay A/B <-----+    |    +---> [S/S] ====> [ R ] ---> [C/2] -> [ C/1 ]   |       |
|   & Stove            v            |  split    |  inbound        (cook /   |       |
|                   [ C/1 ]         |  piece    |  servant         reheat)  |       |
|                      |            |           |                    |      |       |
|                      +--------> [S/S] <==== [S/S] <----------------+------+       |
|             return / freeze       |  result   |  outbound servant                 |
+-----------------------------------+           +-----------------------------------+
          ^                                                                ^
          |__________ Information Highway (Arbitrated + Coalesced) ________|
                   (Read-only recipe & Amber-seal peek across L1s)
```

---

## 3. What's New in SAMBER v0.2

v0.1 exposed a real physical energy leak: blindly probing all 3 freezer tiers (`L1 + Highway + L2`) on every single chunk of a fresh workload burned more lookup energy than cooking it. **v0.2** fixes this in silicon with three lightweight mechanisms:

### 3.1 Amber Piece Seals (Sub-Block Fingerprinting)
Instead of probing the Dish Fridge for every single chunk, `R` and `S/S` maintain a streaming 64-bit fingerprint (**Amber Piece Seal**) over each split piece's input slice + `(pattern_id, context_tag)`.
* **One probe checks an entire piece** (e.g., 16 chunks at once instead of 16 separate probes).
* **On hit:** the entire piece output array is returned directly from the Dish Fridge/Freezer without touching `C/1`.

### 3.2 `C/2` 2-Bit Cold-Streak Throttle
Each tile keeps a **2-bit saturating confidence counter (`dishConfidence`, `0..3`, init `2`)** for Dish Freezer hits (`+1` on hit, `-1` on miss):
* **`conf >= 2` (Hot / Warm):** Probe `L1 -> Information Highway -> Shared L2 Freezer`.
* **`conf == 1` (Cool):** Probe `L1 Dish Fridge` only (`2` cycles, `2` energy units)—stops wasting Highway/L2 energy when data starts streaming fresh.
* **`conf == 0` (Cold / Streaming):** **Bypass Dish Freezer completely (`0` cycles, `0` energy)** and jump straight to **Gear 2 (Pre-Done Kitchen)**, sampling **`1` in every `8` pieces** (L1 probe only) so it automatically re-warms if repeated data returns.

### 3.3 Information Highway Arbitration & Snoop-Coalescing
* **Coalescing Broadcast:** When multiple worker tiles in the same split wave request the **same `pattern_id`** over the Information Highway, the bus serves **1 broadcast reply** instead of serializing 3 identical transfers.
* **Contention Modeling:** When multiple tiles request **distinct** keys concurrently on the Information Highway, realistic bus arbitration adds `HIGHWAY_BUS_BUSY_CYC = 2` cycles per additional distinct transfer.

---

## 4. The Three Execution Gears

1. **Gear 1 — Freezer Reheat *(Amber Piece Seal Hit)*:** Eligible for pure patterns with `op_count >= MIN_FREEZE_OPS (16)`, gated by `dishConfidence`. On hit, `C/1` does zero math.
2. **Gear 2 — Clean Pre-Done Kitchen *(Recipe Reuse on Fresh Data)*:** On dish miss (or `8 <= op_count < 16`), `C/2` fetches the recipe (`L1` / coalesced `Highway` / `L2`), configures `C/1`'s 8-node reconfigurable math array (`1` cycle swap if shadow-prepped in `Bay B`, `4` cycles cold load), and streams chunks at `1 / ceil(op_count / 8)` chunks/cycle with zero instruction fetch, decode, or register-file traffic.
3. **Gear 3 — Cook From Scratch *(General-Purpose CPU)*:** Tiny tasks (`op_count < 8`), `SEQUENTIAL` branchy code, or unseen recipes execute on the normal scalar stove (`1.5 IPC` math, `0.8 IPC` branchy). Pure `op_count >= 8` recipes and `op_count >= 16` piece results are frozen by `S/S` for future reuse.

---

## 5. Honest Gating Rules & v0.2 Cost Model

* **"Don't Freeze a Glass of Water":** `op_count < 8` skips all fridges; `8..15` skips Dish Freezer and uses Gear 2 directly; `>= 16` and `is_pure` uses Gear 1 gated by the 2-bit Cold-Streak Throttle.
* **"Don't Split a Single Grape":** `C/2` splits only when `task_shape != SEQUENTIAL`, `chunks >= 4`, `hop_depth < 1`, idle neighbors exist, and `chunks * op_count >= 32`.

| Parameter | Value | Meaning |
| :--- | :---: | :--- |
| `LOCAL_FRIDGE_LAT` | `2` cyc | Local L1 Recipe or Dish Fridge tag + read |
| `HIGHWAY_LAT` | `8` cyc | Neighbor L1 peek over Information Highway |
| `HIGHWAY_BUS_BUSY_CYC` | `2` cyc | Extra bus serialization per additional distinct Highway transfer in a wave |
| `SHARED_FREEZER_LAT` | `16` cyc | Shared L2 Freezer lookup |
| `HOP_MSG_LAT` | `4` cyc | `Sender.S/S -> Receiver.R` wire latency (+1 cyc/pkt serialization at `S/S`) |
| `C2_DISPATCH_LAT` | `2` cyc | `C/2` decision / split setup |
| `BAY_LOAD_LAT` / `BAY_SWAP_LAT` | `4` / `1` cyc | Cold-load vs. shadow-prepped `Bay A <-> Bay B` swap |
| `MERGE_LAT_PER_PIECE` | `2` cyc | `C/2` hardware reduction per returned piece |
| `SPATIAL_NODES` | `8` | Reconfigurable math nodes per `C/1` kitchen |
| `BASELINE_THREAD_OVERHEAD` | `200` cyc | Tuned lock-free SW 4-core fork/join cost on fair normal CPU |
| `BASELINE_MATH_IPC` / `BRANCH_IPC` | `1.5` / `0.8` | Normal core IPC (**0** per-chunk loop/I-cache setup assumed!) |

---

## 6. Versioned Roadmap

* **v0.1:** Kitchen primitives, `S/S -> R` boundary, initial cycle/energy sim (discovered Dish-probe energy leak on fresh streams).
* **v0.2 (Current):** Rebranded **SAMBER**; added **Amber Piece Seals**, **2-bit Cold-Streak Throttle**, and **Information Highway coalescing/arbitration**.
* **v0.3 (Next — RTL Prototype):** Synthesizable SystemVerilog for `r_inbound.sv`, `ss_outbound.sv`, `l1_amber_fridge.sv`, `c2_scheduler.sv` (with 2-bit throttle), and `c1_kitchen.sv` (`Bay A / Bay B` 8-node array) + self-checking testbenches.
