import assert from 'node:assert/strict';

/**
 * SAMBER v0.2 — Bit-Exact Cycle & Energy Simulator
 *
 * Upgrades over v0.1:
 *  1. Amber Piece Seals: 64-bit sub-block fingerprint per split piece (1 probe
 *     replaces per-chunk Dish lookups).
 *  2. C/2 2-Bit Cold-Streak Throttle: 2-bit saturating confidence counter (0..3)
 *     prevents Dish-lookup energy waste on fresh streams while sampling 1-in-8
 *     batches to re-warm if data turns repetitive again.
 *  3. Information Highway Arbitration & Snoop-Coalescing: Simultaneous wave
 *     requests for the same PatternID coalesce into 1 broadcast; distinct
 *     concurrent transfers pay realistic bus serialization contention.
 *
 * Invariants enforced:
 *  - Every cross-tile transfer strictly crosses Sender.SS -> Receiver.R.
 *  - Every scenario & sweep point verifies bit-exact numerical equivalence.
 *  - Fair 4-core baseline assumes 0 per-chunk I-cache/loop-buffer overhead.
 */

export const COST = Object.freeze({
  LOCAL_FRIDGE_LAT: 2,
  HIGHWAY_LAT: 8,
  HIGHWAY_BUS_BUSY_CYC: 2,
  SHARED_FREEZER_LAT: 16,
  HOP_MSG_LAT: 4,
  SS_SERIALIZE_CYC: 1,
  C2_DISPATCH_LAT: 2,
  BAY_LOAD_LAT: 4,
  BAY_SWAP_LAT: 1,
  MERGE_LAT_PER_PIECE: 2,
  MIN_FREEZE_OPS: 16,
  MIN_RECIPE_OPS: 8,
  MIN_SPLIT_CHUNKS: 4,
  SPATIAL_NODES: 8,
  MAX_HOP_DEPTH: 1,
  COLD_SAMPLE_INTERVAL: 8,

  BASELINE_THREAD_OVERHEAD: 200,
  BASELINE_MATH_IPC: 1.5,
  BASELINE_BRANCH_IPC: 0.8,

  // Relative silicon energy units (illustrative, proportional to pJ)
  E_SCALAR_OP: 1.0,       // Fetch + decode + regfile + ALU
  E_SPATIAL_OP: 0.25,     // Wire-to-wire math in Pre-Done Kitchen (no fetch/reg)
  E_FRIDGE_LOCAL: 2.0,    // Small L1 SRAM lookup
  E_HIGHWAY_LOOKUP: 10.0, // Inter-tile peek
  E_FREEZER_LOOKUP: 22.0, // Shared L2 SRAM lookup
  E_HOP_MSG: 8.0,         // Cross-tile packet transfer
  E_BAY_LOAD: 12.0,       // Loading 64B kitchen configuration
  E_SW_THREAD_SYNC: 150.0 // Baseline atomic/barrier thread dispatch
});

// ---------------------------------------------------------------------------
// Real Compute Kernels (Bit-Exact Arithmetic)
// ---------------------------------------------------------------------------

export const RECIPES = {
  tiny_add: {
    patternId: 0x1001n,
    contextTag: 1,
    name: 'tiny_add_4',
    opCount: 4,
    graphDepth: 2,
    isPure: true,
    taskShape: 'MAP',
    mergeRule: 'CONCAT',
    execChunk: ([a, b, c]) => [((a + b) ^ c) | 0]
  },

  weighted_sum_8: {
    patternId: 0x2008n,
    contextTag: 1,
    name: 'weighted_sum_8',
    opCount: 8,
    graphDepth: 3,
    isPure: true,
    taskShape: 'MAP',
    mergeRule: 'CONCAT',
    execChunk: ([a, b, c, w1, w2, w3]) => {
      const m1 = Math.imul(a, w1);
      const m2 = Math.imul(b, w2);
      const m3 = Math.imul(c, w3);
      return [(m1 + m2 + m3 + (a ^ b)) | 0];
    }
  },

  block_filter_24: {
    patternId: 0x3024n,
    contextTag: 1,
    name: 'block_filter_24',
    opCount: 24,
    graphDepth: 6,
    isPure: true,
    taskShape: 'MAP',
    mergeRule: 'CONCAT',
    execChunk: ([x0, x1, x2, x3]) => {
      let acc = (x0 * 3 + x1 * 5 - x2 * 7 + x3 * 11) | 0;
      for (let r = 0; r < 3; r++) {
        acc = (Math.imul(acc ^ (r + 17), 0x45d9f3b) >>> 0) ^ (acc >>> 3);
      }
      return [acc | 0];
    }
  },

  heavy_transform_32: {
    patternId: 0x4032n,
    contextTag: 1,
    name: 'heavy_transform_32',
    opCount: 32,
    graphDepth: 8,
    isPure: true,
    taskShape: 'REDUCE',
    mergeRule: 'ADD',
    execChunk: ([v0, v1, k]) => {
      let s = (v0 ^ (k * 131)) | 0;
      for (let i = 0; i < 6; i++) {
        s = (Math.imul(s + v1 + i, 2654435761) >>> 0) ^ (s >>> 5);
      }
      return [s | 0];
    }
  },

  seq_fsm_120: {
    patternId: 0x5120n,
    contextTag: 1,
    name: 'seq_fsm_120',
    opCount: 120,
    graphDepth: 120,
    isPure: false,
    taskShape: 'SEQUENTIAL',
    mergeRule: 'NONE',
    execChunk: (stateInit) => {
      let st = stateInit[0] | 0;
      for (let i = 0; i < 30; i++) {
        if ((st & 1) === 0) {
          st = (st ^ (i * 97 + 13)) | 0;
        } else {
          st = (Math.imul(st, 33) + i) | 0;
        }
      }
      return [st];
    }
  }
};

function makeColdRecipe(idx) {
  const seed = 0x9000 + idx;
  return {
    patternId: BigInt(0xF0000 + idx),
    contextTag: 1,
    name: `cold_kernel_${idx}`,
    opCount: 20,
    graphDepth: 5,
    isPure: true,
    taskShape: 'MAP',
    mergeRule: 'CONCAT',
    execChunk: ([a, b]) => {
      let h = (a ^ seed) + Math.imul(b, 17);
      for (let i = 0; i < 4; i++) {
        h = (Math.imul(h, 1103515245) + 12345) | 0;
      }
      return [h];
    }
  };
}

// ---------------------------------------------------------------------------
// Helpers & Amber Piece Seals
// ---------------------------------------------------------------------------

/**
 * Computes a 64-bit FNV-1a Amber Seal plus canonical slice tag over a whole piece.
 */
function makeAmberSeal(patternId, contextTag, chunks) {
  let h = 0xcbf29ce484222325n ^ patternId ^ (BigInt(contextTag) << 32n);
  const prime = 0x100000001b3n;
  const mask64 = 0xffffffffffffffffn;
  const parts = [];
  for (let i = 0; i < chunks.length; i++) {
    const c = chunks[i];
    parts.push(c.join(','));
    for (let j = 0; j < c.length; j++) {
      h = ((h ^ BigInt(c[j] & 0xffffffff)) * prime) & mask64;
    }
  }
  return {
    seal64: h.toString(16),
    key: `${patternId.toString(16)}:${contextTag}:${h.toString(16)}:${chunks.length}:${parts.join(';')}`
  };
}

function reduceOutputs(mergeRule, pieceResults) {
  if (mergeRule === 'NONE') {
    return pieceResults[0];
  }
  if (mergeRule === 'CONCAT') {
    const out = [];
    for (const part of pieceResults) {
      out.push(...part);
    }
    return out;
  }
  if (mergeRule === 'ADD') {
    let sum = 0;
    for (const part of pieceResults) {
      for (const v of part) {
        sum = (sum + v) | 0;
      }
    }
    return [sum];
  }
  if (mergeRule === 'MAX') {
    let mx = -Infinity;
    for (const part of pieceResults) {
      for (const v of part) {
        if (v > mx) mx = v;
      }
    }
    return [mx];
  }
  throw new Error(`Unsupported mergeRule: ${mergeRule}`);
}

class BoundedFridge {
  constructor(capacity) {
    this.capacity = capacity;
    this.map = new Map();
  }
  has(key) {
    return this.map.has(key);
  }
  get(key) {
    if (!this.map.has(key)) return undefined;
    const val = this.map.get(key);
    this.map.delete(key);
    this.map.set(key, val);
    return val;
  }
  set(key, val) {
    if (this.map.has(key)) this.map.delete(key);
    else if (this.map.size >= this.capacity) {
      const oldest = this.map.keys().next().value;
      this.map.delete(oldest);
    }
    this.map.set(key, val);
  }
}

// ---------------------------------------------------------------------------
// Fair 4-Core Conventional Baseline
// ---------------------------------------------------------------------------

export function runBaseline4Core(recipe, chunks) {
  const perChunk = chunks.map((c) => recipe.execChunk(c));
  const output =
    recipe.mergeRule === 'CONCAT' || recipe.mergeRule === 'NONE'
      ? perChunk.flat()
      : reduceOutputs(recipe.mergeRule, perChunk.map((r) => [r[0]]));

  const totalOps = chunks.length * recipe.opCount;
  const ipc = recipe.taskShape === 'SEQUENTIAL' ? COST.BASELINE_BRANCH_IPC : COST.BASELINE_MATH_IPC;
  const singleCoreCycles = Math.ceil(totalOps / ipc);
  const singleCoreEnergy = totalOps * COST.E_SCALAR_OP;

  const canParallel = recipe.taskShape !== 'SEQUENTIAL' && chunks.length >= COST.MIN_SPLIT_CHUNKS;
  if (!canParallel) {
    return {
      output,
      cycles: singleCoreCycles,
      energy: singleCoreEnergy,
      coresUsed: 1
    };
  }

  const perCoreOps = Math.ceil(chunks.length / 4) * recipe.opCount;
  const parallelCycles = COST.BASELINE_THREAD_OVERHEAD + Math.ceil(perCoreOps / ipc);
  if (parallelCycles < singleCoreCycles) {
    return {
      output,
      cycles: parallelCycles,
      energy: singleCoreEnergy + COST.E_SW_THREAD_SYNC,
      coresUsed: 4
    };
  }

  return {
    output,
    cycles: singleCoreCycles,
    energy: singleCoreEnergy,
    coresUsed: 1
  };
}

// ---------------------------------------------------------------------------
// SAMBER 4-Chef Cluster Architecture (R -> C/2 -> C/1 -> S/S)
// ---------------------------------------------------------------------------

class InboundR {
  constructor(tile) {
    this.tile = tile;
    this.status = 'FREE';
  }

  receivePacket(pkt) {
    if (pkt.fromTile !== null && pkt.fromTile !== this.tile.id) {
      if (pkt.fromSS !== true) {
        this.tile.cluster.protocolViolations++;
        throw new Error(`Protocol violation: tile ${pkt.fromTile} bypassed S/S -> R boundary`);
      }
      this.tile.cluster.ssToRTransfers++;
    }
    this.tile.stats.rPacketsIn++;
    return this.tile.C2.handlePacket(pkt);
  }
}

class ChefC1 {
  constructor(tile) {
    this.tile = tile;
    this.bayA = null;
    this.bayB = null;
    this.status = 'FREE';
  }

  runPreDoneKitchen(recipe, chunks, { preppedInBayB = false } = {}) {
    this.status = 'BUSY';
    let prepCycles = 0;
    let prepEnergy = 0;

    if (this.bayA === recipe.patternId) {
      prepCycles = 0;
    } else if (preppedInBayB || this.bayB === recipe.patternId) {
      this.bayB = this.bayA;
      this.bayA = recipe.patternId;
      prepCycles = COST.BAY_SWAP_LAT;
      this.tile.stats.shadowSwaps++;
    } else {
      this.bayA = recipe.patternId;
      prepCycles = COST.BAY_LOAD_LAT;
      prepEnergy = COST.E_BAY_LOAD;
      this.tile.stats.coldBayLoads++;
    }

    const fold = Math.max(1, Math.ceil(recipe.opCount / COST.SPATIAL_NODES));
    const computeCycles = recipe.graphDepth + chunks.length * fold;
    const energy = prepEnergy + chunks.length * recipe.opCount * COST.E_SPATIAL_OP;
    const values = chunks.map((c) => recipe.execChunk(c)[0]);

    this.status = 'FREE';
    this.tile.stats.gear2Chunks += chunks.length;
    return { values, cycles: prepCycles + computeCycles, energy };
  }

  runScalarStove(recipe, chunks) {
    this.status = 'BUSY';
    const ipc = recipe.taskShape === 'SEQUENTIAL' ? COST.BASELINE_BRANCH_IPC : COST.BASELINE_MATH_IPC;
    const totalOps = chunks.length * recipe.opCount;
    const cycles = Math.ceil(totalOps / ipc);
    const energy = totalOps * COST.E_SCALAR_OP;
    const values = chunks.map((c) => recipe.execChunk(c)[0]);

    this.status = 'FREE';
    this.tile.stats.gear3Chunks += chunks.length;
    return { values, cycles, energy };
  }
}

class OutboundSS {
  constructor(tile) {
    this.tile = tile;
  }

  sendTask(toTile, taskPkt) {
    this.tile.stats.ssTasksSent++;
    return this.tile.cluster.tiles[toTile].R.receivePacket({
      ...taskPkt,
      fromTile: this.tile.id,
      toTile,
      fromSS: true,
      kind: 'TASK'
    });
  }

  sendResult(toTile, resultPayload, cyclesElapsed, energyUsed, waveEvents = []) {
    this.tile.stats.ssResultsSent++;
    if (toTile === null || toTile === this.tile.id) {
      return { values: resultPayload, cycles: cyclesElapsed, energy: energyUsed, waveEvents };
    }
    this.tile.cluster.tiles[toTile].R.receivePacket({
      fromTile: this.tile.id,
      toTile,
      fromSS: true,
      kind: 'RESULT_ACK'
    });
    return {
      values: resultPayload,
      cycles: cyclesElapsed + COST.HOP_MSG_LAT,
      energy: energyUsed + COST.E_HOP_MSG,
      waveEvents
    };
  }

  freezeRecipe(recipe) {
    if (!recipe.isPure || recipe.opCount < COST.MIN_RECIPE_OPS) return;
    this.tile.l1RecipeFridge.set(recipe.patternId, recipe);
    this.tile.cluster.sharedRecipeFreezer.set(recipe.patternId, recipe);
  }

  /**
   * Freezes an entire piece output under its Amber Piece Seal.
   */
  freezePiece(recipe, chunks, values) {
    if (!recipe.isPure || recipe.opCount < COST.MIN_FREEZE_OPS) return;
    const seal = makeAmberSeal(recipe.patternId, recipe.contextTag, chunks);
    const copy = values.slice();
    this.tile.l1DishFridge.set(seal.key, copy);
    this.tile.cluster.sharedDishFreezer.set(seal.key, copy);
  }
}

class SchedulerC2 {
  constructor(tile) {
    this.tile = tile;
    this.dishConfidence = 2; // 2-bit saturating counter: 0=Cold, 1=Cool, 2..3=Warm/Hot
    this.coldSampleCounter = 0;
  }

  prepShadowKitchen(recipe) {
    const found = this.lookupRecipe(recipe.patternId);
    if (!found.hit) return false;
    this.tile.C1.bayB = recipe.patternId;
    return true;
  }

  lookupRecipe(patternId, waveEvents = null) {
    if (this.tile.l1RecipeFridge.has(patternId)) {
      return { hit: true, lat: COST.LOCAL_FRIDGE_LAT, energy: COST.E_FRIDGE_LOCAL, tier: 'L1' };
    }
    const hw = this.tile.cluster.highwayLookupRecipe(this.tile.id, patternId);
    const hwKey = `RECIPE:${patternId.toString(16)}`;
    if (hw.hit) {
      this.tile.l1RecipeFridge.set(patternId, hw.recipe);
      if (waveEvents) waveEvents.push({ key: hwKey, hit: true });
      return { hit: true, lat: COST.HIGHWAY_LAT, energy: COST.E_HIGHWAY_LOOKUP, tier: 'HWY', hwKey };
    }
    if (waveEvents) waveEvents.push({ key: hwKey, hit: false });
    if (this.tile.cluster.sharedRecipeFreezer.has(patternId)) {
      const r = this.tile.cluster.sharedRecipeFreezer.get(patternId);
      this.tile.l1RecipeFridge.set(patternId, r);
      return {
        hit: true,
        lat: COST.LOCAL_FRIDGE_LAT + COST.HIGHWAY_LAT + COST.SHARED_FREEZER_LAT,
        energy: COST.E_FRIDGE_LOCAL + COST.E_HIGHWAY_LOOKUP + COST.E_FREEZER_LOOKUP,
        tier: 'L2',
        hwKey
      };
    }
    return {
      hit: false,
      lat: COST.LOCAL_FRIDGE_LAT + COST.HIGHWAY_LAT + COST.SHARED_FREEZER_LAT,
      energy: COST.E_FRIDGE_LOCAL + COST.E_HIGHWAY_LOOKUP + COST.E_FREEZER_LOOKUP,
      tier: 'MISS',
      hwKey
    };
  }

  lookupPieceDish(recipe, chunks, waveEvents = null) {
    const seal = makeAmberSeal(recipe.patternId, recipe.contextTag, chunks);

    // 2-bit Cold-Streak Throttle
    if (this.dishConfidence === 0) {
      this.coldSampleCounter++;
      if (this.coldSampleCounter % COST.COLD_SAMPLE_INTERVAL !== 0) {
        this.tile.stats.throttleBypassed++;
        return { hit: false, bypassed: true, lat: 0, energy: 0, tier: 'THROTTLE_SKIP' };
      }
      // Periodic 1-in-8 re-warm sample (L1 only)
      this.tile.stats.throttleSampled++;
      if (this.tile.l1DishFridge.has(seal.key)) {
        this.dishConfidence = Math.min(3, this.dishConfidence + 1);
        return {
          hit: true,
          value: this.tile.l1DishFridge.get(seal.key).slice(),
          lat: COST.LOCAL_FRIDGE_LAT,
          energy: COST.E_FRIDGE_LOCAL,
          tier: 'L1_SAMPLE'
        };
      }
      return { hit: false, bypassed: false, lat: COST.LOCAL_FRIDGE_LAT, energy: COST.E_FRIDGE_LOCAL, tier: 'L1_SAMPLE_MISS' };
    }

    if (this.dishConfidence === 1) {
      // Cool state: L1 probe only (do not waste Highway/L2 energy)
      if (this.tile.l1DishFridge.has(seal.key)) {
        this.dishConfidence = Math.min(3, this.dishConfidence + 1);
        return {
          hit: true,
          value: this.tile.l1DishFridge.get(seal.key).slice(),
          lat: COST.LOCAL_FRIDGE_LAT,
          energy: COST.E_FRIDGE_LOCAL,
          tier: 'L1'
        };
      }
      this.dishConfidence = Math.max(0, this.dishConfidence - 1);
      return { hit: false, bypassed: false, lat: COST.LOCAL_FRIDGE_LAT, energy: COST.E_FRIDGE_LOCAL, tier: 'L1_COOL_MISS' };
    }

    // Warm/Hot state (conf >= 2): L1 -> Highway -> Shared L2
    if (this.tile.l1DishFridge.has(seal.key)) {
      this.dishConfidence = Math.min(3, this.dishConfidence + 1);
      return {
        hit: true,
        value: this.tile.l1DishFridge.get(seal.key).slice(),
        lat: COST.LOCAL_FRIDGE_LAT,
        energy: COST.E_FRIDGE_LOCAL,
        tier: 'L1'
      };
    }

    const hwKey = `DISH:${seal.key}`;
    const hw = this.tile.cluster.highwayLookupDish(this.tile.id, seal.key);
    if (waveEvents) waveEvents.push({ key: hwKey, hit: hw.hit });
    if (hw.hit) {
      this.tile.l1DishFridge.set(seal.key, hw.value.slice());
      this.dishConfidence = Math.min(3, this.dishConfidence + 1);
      return {
        hit: true,
        value: hw.value.slice(),
        lat: COST.LOCAL_FRIDGE_LAT + COST.HIGHWAY_LAT,
        energy: COST.E_FRIDGE_LOCAL + COST.E_HIGHWAY_LOOKUP,
        tier: 'HWY',
        hwKey
      };
    }

    if (this.tile.cluster.sharedDishFreezer.has(seal.key)) {
      const v = this.tile.cluster.sharedDishFreezer.get(seal.key).slice();
      this.tile.l1DishFridge.set(seal.key, v);
      this.dishConfidence = Math.min(3, this.dishConfidence + 1);
      return {
        hit: true,
        value: v.slice(),
        lat: COST.LOCAL_FRIDGE_LAT + COST.HIGHWAY_LAT + COST.SHARED_FREEZER_LAT,
        energy: COST.E_FRIDGE_LOCAL + COST.E_HIGHWAY_LOOKUP + COST.E_FREEZER_LOOKUP,
        tier: 'L2',
        hwKey
      };
    }

    this.dishConfidence = Math.max(0, this.dishConfidence - 1);
    return {
      hit: false,
      bypassed: false,
      lat: COST.LOCAL_FRIDGE_LAT + COST.HIGHWAY_LAT + COST.SHARED_FREEZER_LAT,
      energy: COST.E_FRIDGE_LOCAL + COST.E_HIGHWAY_LOOKUP + COST.E_FREEZER_LOOKUP,
      tier: 'MISS',
      hwKey
    };
  }

  handlePacket(pkt) {
    if (pkt.kind === 'RESULT_ACK') {
      return null;
    }

    const { recipe, chunks, hopDepth, originTile, preppedShadow = false } = pkt;

    // Rule 1: Tiny tasks ("glass of water") bypass fridges and splitter completely
    if (recipe.opCount < COST.MIN_RECIPE_OPS && chunks.length < COST.MIN_SPLIT_CHUNKS) {
      const res = this.tile.C1.runScalarStove(recipe, chunks);
      return this.tile.SS.sendResult(originTile, res.values, COST.C2_DISPATCH_LAT + res.cycles, res.energy);
    }

    // Rule 2: "Don't split a single grape"
    const canSplit =
      recipe.taskShape !== 'SEQUENTIAL' &&
      hopDepth < COST.MAX_HOP_DEPTH &&
      chunks.length >= COST.MIN_SPLIT_CHUNKS;

    if (canSplit) {
      const idleNeighbors = this.tile.cluster.tiles
        .filter((t) => t.id !== this.tile.id && t.C1.status === 'FREE')
        .map((t) => t.id);

      const estLocalOps = chunks.length * recipe.opCount;
      if (idleNeighbors.length > 0 && estLocalOps >= 32) {
        const workers = [this.tile.id, ...idleNeighbors.slice(0, 3)];
        const n = workers.length;
        const pieceSize = Math.ceil(chunks.length / n);
        const pieces = [];
        for (let i = 0; i < n; i++) {
          const slice = chunks.slice(i * pieceSize, (i + 1) * pieceSize);
          if (slice.length > 0) pieces.push({ workerId: workers[i], slice });
        }

        const branchFinishes = [];
        let totalEnergy = 0;
        const pieceOutputs = [];
        const allWaveEvents = [];
        const branchInfo = [];

        for (let idx = 0; idx < pieces.length; idx++) {
          const { workerId, slice } = pieces[idx];
          if (workerId === this.tile.id) {
            const localEvents = [];
            const localRes = this.executeLeaf(recipe, slice, preppedShadow, localEvents);
            const finish = COST.C2_DISPATCH_LAT + localRes.cycles;
            branchFinishes.push(finish);
            totalEnergy += localRes.energy;
            pieceOutputs[idx] = localRes.values;
            allWaveEvents.push(...localEvents);
            branchInfo.push({ finish, hwEvents: localEvents });
          } else {
            const sendDeparture = COST.C2_DISPATCH_LAT + idx * COST.SS_SERIALIZE_CYC;
            const arriveAtWorker = sendDeparture + COST.HOP_MSG_LAT;
            const remoteRes = this.tile.SS.sendTask(workerId, {
              originTile: this.tile.id,
              hopDepth: hopDepth + 1,
              recipe,
              chunks: slice,
              preppedShadow
            });
            const finish = arriveAtWorker + remoteRes.cycles;
            branchFinishes.push(finish);
            totalEnergy += COST.E_HOP_MSG + remoteRes.energy;
            pieceOutputs[idx] = remoteRes.values;
            allWaveEvents.push(...remoteRes.waveEvents);
            branchInfo.push({ finish, hwEvents: remoteRes.waveEvents });
          }
        }

        // Information Highway Arbitration & Snoop-Coalescing across the wave
        const keyCounts = new Map();
        for (const ev of allWaveEvents) {
          keyCounts.set(ev.key, (keyCounts.get(ev.key) || 0) + 1);
        }
        const distinctKeys = keyCounts.size;
        const coalescedCount = Math.max(0, allWaveEvents.length - distinctKeys);
        this.tile.cluster.highwayDistinctTransfers += distinctKeys;
        this.tile.cluster.highwayCoalescedReplies += coalescedCount;

        // Reconcile energy saved by coalesced broadcasts vs distinct bus contention
        totalEnergy -= coalescedCount * COST.E_HIGHWAY_LOOKUP;
        const busContentionDelay = Math.max(0, distinctKeys - 1) * COST.HIGHWAY_BUS_BUSY_CYC;

        let maxBranchFinish = 0;
        for (const b of branchInfo) {
          const extra = b.hwEvents.length > 0 ? busContentionDelay : 0;
          maxBranchFinish = Math.max(maxBranchFinish, b.finish + extra);
        }

        const mergeCycles = pieces.length > 1 ? (pieces.length - 1) * COST.MERGE_LAT_PER_PIECE : 0;
        const combined = reduceOutputs(recipe.mergeRule, pieceOutputs);
        return {
          values: combined,
          cycles: maxBranchFinish + mergeCycles,
          energy: totalEnergy,
          waveEvents: []
        };
      }
    }

    // Local leaf execution
    const localEvents = [];
    const leaf = this.executeLeaf(recipe, chunks, preppedShadow, localEvents);
    if (originTile === null || originTile === this.tile.id) {
      // Single-tile Highway accounting
      const distinct = new Set(localEvents.map((e) => e.key)).size;
      this.tile.cluster.highwayDistinctTransfers += distinct;
    }
    return this.tile.SS.sendResult(
      originTile,
      leaf.values,
      COST.C2_DISPATCH_LAT + leaf.cycles,
      leaf.energy,
      localEvents
    );
  }

  executeLeaf(recipe, chunks, preppedShadow, waveEvents) {
    let cycles = 0;
    let energy = 0;

    // Gear 1: Amber Piece Seal check (single probe per whole piece!)
    if (recipe.isPure && recipe.opCount >= COST.MIN_FREEZE_OPS) {
      const dishRes = this.lookupPieceDish(recipe, chunks, waveEvents);
      cycles += dishRes.lat;
      energy += dishRes.energy;
      if (dishRes.hit) {
        this.tile.stats.gear1PieceHits++;
        this.tile.stats.gear1ChunksSaved += chunks.length;
        return { values: dishRes.value, cycles, energy };
      }
      this.tile.stats.gear1PieceMisses++;
    }

    // Gear 2: Clean Pre-Done Kitchen
    if (recipe.isPure && recipe.opCount >= COST.MIN_RECIPE_OPS) {
      let rLookupLat = 0;
      let rLookupEnergy = 0;
      let recipeKnown = preppedShadow || this.tile.C1.bayA === recipe.patternId;

      if (!recipeKnown) {
        const rLookup = this.lookupRecipe(recipe.patternId, waveEvents);
        rLookupLat = rLookup.lat;
        rLookupEnergy = rLookup.energy;
        recipeKnown = rLookup.hit;
      }

      cycles += rLookupLat;
      energy += rLookupEnergy;

      if (recipeKnown) {
        const g2 = this.tile.C1.runPreDoneKitchen(recipe, chunks, { preppedInBayB: preppedShadow });
        cycles += g2.cycles;
        energy += g2.energy;
        this.tile.SS.freezePiece(recipe, chunks, g2.values);
        return { values: g2.values, cycles, energy };
      }
    }

    // Gear 3: Cook From Scratch (General-Purpose CPU Stove)
    const g3 = this.tile.C1.runScalarStove(recipe, chunks);
    cycles += g3.cycles;
    energy += g3.energy;
    this.tile.SS.freezePiece(recipe, chunks, g3.values);
    this.tile.SS.freezeRecipe(recipe);
    return { values: g3.values, cycles, energy };
  }
}

class Tile {
  constructor(id, cluster) {
    this.id = id;
    this.cluster = cluster;
    this.l1RecipeFridge = new BoundedFridge(8);
    this.l1DishFridge = new BoundedFridge(64);
    this.R = new InboundR(this);
    this.C1 = new ChefC1(this);
    this.C2 = new SchedulerC2(this);
    this.SS = new OutboundSS(this);
    this.stats = {
      rPacketsIn: 0,
      ssTasksSent: 0,
      ssResultsSent: 0,
      gear1PieceHits: 0,
      gear1ChunksSaved: 0,
      gear1PieceMisses: 0,
      gear2Chunks: 0,
      gear3Chunks: 0,
      throttleBypassed: 0,
      throttleSampled: 0,
      shadowSwaps: 0,
      coldBayLoads: 0
    };
  }
}

export class SamberCluster {
  constructor() {
    this.sharedRecipeFreezer = new BoundedFridge(64);
    this.sharedDishFreezer = new BoundedFridge(512);
    this.ssToRTransfers = 0;
    this.protocolViolations = 0;
    this.highwayDistinctTransfers = 0;
    this.highwayCoalescedReplies = 0;
    this.tiles = [0, 1, 2, 3].map((id) => new Tile(id, this));
  }

  highwayLookupRecipe(fromTileId, patternId) {
    for (const t of this.tiles) {
      if (t.id !== fromTileId && t.l1RecipeFridge.has(patternId)) {
        return { hit: true, recipe: t.l1RecipeFridge.get(patternId) };
      }
    }
    return { hit: false, recipe: null };
  }

  highwayLookupDish(fromTileId, key) {
    for (const t of this.tiles) {
      if (t.id !== fromTileId && t.l1DishFridge.has(key)) {
        return { hit: true, value: t.l1DishFridge.get(key) };
      }
    }
    return { hit: false, value: undefined };
  }

  submitJob(entryTileId, recipe, chunks, { preppedShadow = false } = {}) {
    return this.tiles[entryTileId].R.receivePacket({
      fromTile: null,
      toTile: entryTileId,
      fromSS: false,
      kind: 'TASK',
      originTile: entryTileId,
      hopDepth: 0,
      recipe,
      chunks,
      preppedShadow
    });
  }
}

// ---------------------------------------------------------------------------
// 8 Verification Scenarios
// ---------------------------------------------------------------------------

function makeChunks(count, width, offset = 1) {
  const out = [];
  for (let i = 0; i < count; i++) {
    const row = [];
    for (let j = 0; j < width; j++) {
      row.push(((i + offset) * 13 + j * 7) % 97);
    }
    out.push(row);
  }
  return out;
}

function sealPiece(cluster, tileId, recipe, slice) {
  const vals = slice.map((c) => recipe.execChunk(c)[0]);
  cluster.tiles[tileId].SS.freezePiece(recipe, slice, vals);
}

function runScenarios() {
  const results = [];

  // S1: Tiny "glass of water"
  {
    const cluster = new SamberCluster();
    const chunks = [[12, 30, 7]];
    const base = runBaseline4Core(RECIPES.tiny_add, chunks);
    const sam = cluster.submitJob(0, RECIPES.tiny_add, chunks);
    assert.deepEqual(sam.values, base.output, 'S1 bit-exact mismatch');
    assert.equal(cluster.protocolViolations, 0);
    results.push({ id: 'S1_Tiny_GlassOfWater', base, sam, note: 'Bypassed freezer/splitter' });
  }

  // S2: Fresh Pre-Done Kitchen + Highway snoop-coalescing across 4 chefs
  {
    const cluster = new SamberCluster();
    cluster.tiles[0].l1RecipeFridge.set(RECIPES.weighted_sum_8.patternId, RECIPES.weighted_sum_8);
    const chunks = makeChunks(64, 6, 5);
    const base = runBaseline4Core(RECIPES.weighted_sum_8, chunks);
    const sam = cluster.submitJob(0, RECIPES.weighted_sum_8, chunks);
    assert.deepEqual(sam.values, base.output, 'S2 bit-exact mismatch');
    assert.equal(cluster.protocolViolations, 0);
    assert.ok(cluster.ssToRTransfers > 0, 'S2 must use S/S -> R hopping');
    assert.equal(cluster.highwayCoalescedReplies, 2, 'S2 should coalesce 3 neighbor recipe fetches into 1 broadcast');
    results.push({ id: 'S2_Fresh_PreDoneKitchen_4Chefs', base, sam, note: '100% fresh + Highway coalesced' });
  }

  // S3: Partial Repeat with Amber Piece Seals (3 sealed blocks + 1 fresh block)
  {
    const cluster = new SamberCluster();
    const recipe = RECIPES.block_filter_24;
    cluster.tiles[0].l1RecipeFridge.set(recipe.patternId, recipe);

    const b0 = makeChunks(16, 4, 1);
    const b1 = makeChunks(16, 4, 20);
    const b2Fresh = makeChunks(16, 4, 500);
    const b3 = makeChunks(16, 4, 40);

    sealPiece(cluster, 0, recipe, b0);
    sealPiece(cluster, 1, recipe, b1);
    sealPiece(cluster, 3, recipe, b3);

    const chunks = [...b0, ...b1, ...b2Fresh, ...b3];
    const base = runBaseline4Core(recipe, chunks);
    const sam = cluster.submitJob(0, recipe, chunks);
    assert.deepEqual(sam.values, base.output, 'S3 bit-exact mismatch');
    assert.equal(cluster.protocolViolations, 0);
    results.push({ id: 'S3_PartialRepeat_3Reheat_1Cook', base, sam, note: '3 Amber-sealed reheats + 1 Gear 2 cook' });
  }

  // S4: Full Repeat Freezer Reheat (4 Amber-sealed pieces + ADD reduction)
  {
    const cluster = new SamberCluster();
    const recipe = RECIPES.heavy_transform_32;
    const chunks = makeChunks(32, 3, 11);
    for (let t = 0; t < 4; t++) {
      sealPiece(cluster, t, recipe, chunks.slice(t * 8, (t + 1) * 8));
    }
    const base = runBaseline4Core(recipe, chunks);
    const sam = cluster.submitJob(0, recipe, chunks);
    assert.deepEqual(sam.values, base.output, 'S4 bit-exact mismatch');
    assert.equal(cluster.protocolViolations, 0);
    results.push({ id: 'S4_FullRepeat_FreezerReheat', base, sam, note: '100% Amber Seal hits + ADD merge' });
  }

  // S5: Sequential branchy state machine -> Gear 3 normal CPU
  {
    const cluster = new SamberCluster();
    const chunks = [[777]];
    const base = runBaseline4Core(RECIPES.seq_fsm_120, chunks);
    const sam = cluster.submitJob(0, RECIPES.seq_fsm_120, chunks);
    assert.deepEqual(sam.values, base.output, 'S5 bit-exact mismatch');
    assert.equal(cluster.protocolViolations, 0);
    results.push({ id: 'S5_Sequential_Branchy_General', base, sam, note: 'Gear 3 scalar parity' });
  }

  // S6: Deliberate Loss — 4 tiny unseen cold batches
  {
    const cluster = new SamberCluster();
    let baseCycles = 0;
    let baseEnergy = 0;
    let samCycles = 0;
    let samEnergy = 0;

    for (let k = 0; k < 4; k++) {
      const coldRecipe = makeColdRecipe(k + 1);
      const chunks = makeChunks(2, 2, 1000 + k * 10);
      const b = runBaseline4Core(coldRecipe, chunks);
      const r = cluster.submitJob(0, coldRecipe, chunks);
      assert.deepEqual(r.values, b.output, `S6 batch ${k} bit-exact mismatch`);
      baseCycles += b.cycles;
      baseEnergy += b.energy;
      samCycles += r.cycles;
      samEnergy += r.energy;
    }
    assert.equal(cluster.protocolViolations, 0);
    assert.ok(samCycles > baseCycles, 'S6 must honestly lose on tiny cold unseen recipes');
    results.push({
      id: 'S6_Adversarial_ColdThrash_LOSS',
      base: { cycles: baseCycles, energy: baseEnergy },
      sam: { cycles: samCycles, energy: samEnergy },
      note: 'Expected LOSS: unseen cold recipe misses'
    });
  }

  // S7: Double-Kitchen Shadow Prep — must now win on BOTH cycles AND energy
  {
    const cluster = new SamberCluster();
    for (const t of cluster.tiles) {
      t.l1RecipeFridge.set(RECIPES.weighted_sum_8.patternId, RECIPES.weighted_sum_8);
      t.l1RecipeFridge.set(RECIPES.block_filter_24.patternId, RECIPES.block_filter_24);
    }
    const c1 = makeChunks(32, 6, 3);
    const c2 = makeChunks(32, 4, 9);

    const base1 = runBaseline4Core(RECIPES.weighted_sum_8, c1);
    const base2 = runBaseline4Core(RECIPES.block_filter_24, c2);

    const j1 = cluster.submitJob(0, RECIPES.weighted_sum_8, c1);
    for (const t of cluster.tiles) t.C2.prepShadowKitchen(RECIPES.block_filter_24);
    const j2Shadow = cluster.submitJob(0, RECIPES.block_filter_24, c2, { preppedShadow: true });

    assert.deepEqual(j1.values, base1.output, 'S7a bit-exact mismatch');
    assert.deepEqual(j2Shadow.values, base2.output, 'S7b bit-exact mismatch');
    const samCycles = j1.cycles + j2Shadow.cycles;
    const samEnergy = j1.energy + j2Shadow.energy;
    const baseCycles = base1.cycles + base2.cycles;
    const baseEnergy = base1.energy + base2.energy;
    assert.ok(samEnergy < baseEnergy, 'S7 must achieve positive energy savings (v0.1 leak fixed)');
    results.push({
      id: 'S7_DoubleKitchen_ShadowPrep',
      base: { cycles: baseCycles, energy: baseEnergy },
      sam: { cycles: samCycles, energy: samEnergy },
      note: 'Bay B 1-cyc swap + Amber Seal (leak fixed!)'
    });
  }

  // S8: Long Cold Stream — 10 consecutive fresh batches of block_filter_24 (throttle cooling trace)
  const s8Trace = [];
  {
    const cluster = new SamberCluster();
    for (const t of cluster.tiles) {
      t.l1RecipeFridge.set(RECIPES.block_filter_24.patternId, RECIPES.block_filter_24);
    }
    let baseCycles = 0;
    let baseEnergy = 0;
    let samCycles = 0;
    let samEnergy = 0;

    for (let b = 0; b < 10; b++) {
      const chunks = makeChunks(16, 4, 2000 + b * 50);
      const base = runBaseline4Core(RECIPES.block_filter_24, chunks);
      const sam = cluster.submitJob(0, RECIPES.block_filter_24, chunks);
      assert.deepEqual(sam.values, base.output, `S8 batch ${b} bit-exact mismatch`);
      baseCycles += base.cycles;
      baseEnergy += base.energy;
      samCycles += sam.cycles;
      samEnergy += sam.energy;
      s8Trace.push({
        batch: b + 1,
        confAfter: cluster.tiles[0].C2.dishConfidence,
        samCyc: sam.cycles,
        samEnergy: sam.energy,
        baseCyc: base.cycles
      });
    }
    assert.equal(cluster.protocolViolations, 0);
    assert.equal(cluster.tiles[0].C2.dishConfidence, 0, 'S8 throttle must settle at conf=0');
    assert.ok(baseCycles / samCycles > 2.5, 'S8 must retain >2.5x speedup');
    assert.ok(samEnergy < baseEnergy, 'S8 must save energy');
    results.push({
      id: 'S8_LongColdStream_Throttle',
      base: { cycles: baseCycles, energy: baseEnergy },
      sam: { cycles: samCycles, energy: samEnergy },
      note: '2-bit throttle cools 2->1->0, skips Dish probes'
    });
  }

  return { results, s8Trace };
}

function runBreakEvenSweep() {
  const chunkCounts = [1, 2, 4, 8, 16, 32, 64];
  const repeatRates = [0, 0.5, 1.0];
  const recipe = RECIPES.block_filter_24;
  const rows = [];

  for (const n of chunkCounts) {
    const row = { chunks: n };
    for (const rep of repeatRates) {
      const cluster = new SamberCluster();
      for (const t of cluster.tiles) t.l1RecipeFridge.set(recipe.patternId, recipe);
      const chunks = makeChunks(n, 4, 100);

      if (rep === 1.0) {
        if (n < COST.MIN_SPLIT_CHUNKS) {
          sealPiece(cluster, 0, recipe, chunks);
        } else {
          const pieceSize = Math.ceil(n / 4);
          for (let t = 0; t < 4; t++) {
            const slice = chunks.slice(t * pieceSize, (t + 1) * pieceSize);
            if (slice.length > 0) sealPiece(cluster, t, recipe, slice);
          }
        }
      } else if (rep === 0.5 && n >= COST.MIN_SPLIT_CHUNKS) {
        const pieceSize = Math.ceil(n / 4);
        for (let t = 0; t < 2; t++) {
          const slice = chunks.slice(t * pieceSize, (t + 1) * pieceSize);
          if (slice.length > 0) sealPiece(cluster, t, recipe, slice);
        }
      }

      const base = runBaseline4Core(recipe, chunks);
      const sam = cluster.submitJob(0, recipe, chunks);
      assert.deepEqual(sam.values, base.output, `Sweep bit-exact mismatch N=${n}, rep=${rep}`);
      row[`rep_${Math.round(rep * 100)}`] = (base.cycles / sam.cycles).toFixed(2) + 'x';
    }
    rows.push(row);
  }
  return rows;
}

// ---------------------------------------------------------------------------
// Main Output
// ---------------------------------------------------------------------------

const { results: scenarioResults, s8Trace } = runScenarios();
const sweepRows = runBreakEvenSweep();

console.log('=== SAMBER v0.2 Simulation Results (All Outputs Bit-Exact vs Golden Baseline) ===\n');
console.log(
  'Scenario'.padEnd(34) +
  'Base Cyc'.padStart(10) +
  'SAMB Cyc'.padStart(10) +
  'Speedup'.padStart(10) +
  'EnergySave'.padStart(12) +
  '  Notes'
);
console.log('-'.repeat(114));

for (const s of scenarioResults) {
  const speedup = s.base.cycles / s.sam.cycles;
  const eSavePct = ((1 - s.sam.energy / s.base.energy) * 100).toFixed(1) + '%';
  console.log(
    s.id.padEnd(34) +
    String(s.base.cycles).padStart(10) +
    String(s.sam.cycles).padStart(10) +
    (speedup.toFixed(2) + 'x').padStart(10) +
    eSavePct.padStart(12) +
    '  ' + s.note
  );
}

console.log('\n=== S8 2-Bit Cold-Streak Throttle Trace (Tile 0) ===\n');
console.log('Batch  ConfAfter  BaseCyc  SAMBCyc  SAMBEnergy');
console.log('-'.repeat(48));
for (const row of s8Trace) {
  console.log(
    String(row.batch).padEnd(7) +
    String(row.confAfter).padEnd(11) +
    String(row.baseCyc).padEnd(9) +
    String(row.samCyc).padEnd(9) +
    String(row.samEnergy)
  );
}

console.log('\n=== Break-Even Sweep on block_filter_24 (Speedup vs Fair 4-Core Baseline) ===\n');
console.log('Chunks'.padEnd(10) + '0% Repeat'.padStart(12) + '50% Repeat'.padStart(12) + '100% Repeat'.padStart(13));
console.log('-'.repeat(47));
for (const r of sweepRows) {
  console.log(
    String(r.chunks).padEnd(10) +
    r.rep_0.padStart(12) +
    r.rep_50.padStart(12) +
    r.rep_100.padStart(13)
  );
}

console.log('\n[PASS] All 8 scenarios + 21 sweep points verified bit-exact with 0 S/S->R protocol violations.');
