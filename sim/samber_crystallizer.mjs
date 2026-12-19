import assert from 'node:assert/strict';

/**
 * SAMBER Wall #2 — Hardware Pattern Auto-Crystallizer
 *
 * Runs completely UNANNOTATED, ordinary scalar assembly programs with ZERO
 * programmer hints (no manual recipes, no isPure tags, no MAP/REDUCE labels).
 *
 * Demonstrates how C/2's hardware snooper:
 *  1. Watches Gear 3 scalar execution for 2 backward branches (cold pass).
 *  2. Proves safety in hardware (induction check, affine memory bounds check,
 *     runtime pointer alias proof, loop-carried dependency check).
 *  3. Strips all register names (r0..r15) and memory addresses to build a
 *     canonical 64-bit Pattern ID + executable Pre-Done Kitchen DAG.
 *  4. Auto-splits remaining iterations around the 4-Chef clockwise s/s -> R ring,
 *     checking Amber Piece Seals (Gear 1) and executing the discovered DAG in
 *     Bay B/A (Gear 2), returning pieces via the Direct Info Highway.
 *  5. Safely rejects aliased/loop-carried recurrences back to Gear 3.
 */

export const COST = Object.freeze({
  LOCAL_FRIDGE_LAT: 2,
  HIGHWAY_LAT: 8,
  SHARED_FREEZER_LAT: 16,
  HOP_MSG_LAT: 4,
  SS_SERIALIZE_CYC: 1,
  C2_DISPATCH_LAT: 2,
  CRYSTALLIZE_OVERHEAD_CYC: 4, // Hardware snooper + Bay B auto-wire time
  BAY_LOAD_LAT: 4,
  MERGE_LAT_PER_PIECE: 2,
  SPATIAL_NODES: 8,
  MIN_SPLIT_ITERS: 4,
  BASELINE_MATH_IPC: 1.5,

  E_SCALAR_OP: 1.0,
  E_SPATIAL_OP: 0.25,
  E_FRIDGE_LOCAL: 2.0,
  E_HIGHWAY_LOOKUP: 10.0,
  E_FREEZER_LOOKUP: 22.0,
  E_HOP_MSG: 8.0,
  E_BAY_LOAD: 12.0,
  E_CRYSTALLIZE: 16.0
});

// ---------------------------------------------------------------------------
// Standard Unannotated Scalar ISA & Golden Normal CPU Baseline
// ---------------------------------------------------------------------------

function execOneScalar(inst, regs, mem, pc) {
  switch (inst.op) {
    case 'LOAD':
      regs[inst.rd] = mem[(regs[inst.rs1] + (inst.imm || 0)) | 0] | 0;
      return pc + 1;
    case 'STORE':
      mem[(regs[inst.rs1] + (inst.imm || 0)) | 0] = regs[inst.rs2] | 0;
      return pc + 1;
    case 'ADD':
      regs[inst.rd] = (regs[inst.rs1] + regs[inst.rs2]) | 0;
      return pc + 1;
    case 'SUB':
      regs[inst.rd] = (regs[inst.rs1] - regs[inst.rs2]) | 0;
      return pc + 1;
    case 'MUL':
      regs[inst.rd] = Math.imul(regs[inst.rs1], regs[inst.rs2]);
      return pc + 1;
    case 'XOR':
      regs[inst.rd] = (regs[inst.rs1] ^ regs[inst.rs2]) | 0;
      return pc + 1;
    case 'ADDI':
      regs[inst.rd] = (regs[inst.rs1] + inst.imm) | 0;
      return pc + 1;
    case 'MULI':
      regs[inst.rd] = Math.imul(regs[inst.rs1], inst.imm);
      return pc + 1;
    case 'XORI':
      regs[inst.rd] = (regs[inst.rs1] ^ inst.imm) | 0;
      return pc + 1;
    case 'SHRI':
      regs[inst.rd] = regs[inst.rs1] >> (inst.imm & 31);
      return pc + 1;
    case 'SHLI':
      regs[inst.rd] = regs[inst.rs1] << (inst.imm & 31);
      return pc + 1;
    case 'BLT':
      return regs[inst.rs1] < regs[inst.rs2] ? inst.target : pc + 1;
    case 'HALT':
      return -1;
    default:
      throw new Error(`Unknown ISA op: ${inst.op}`);
  }
}

export function runNormalCpu(program, initRegs, initMem) {
  const regs = new Int32Array(16);
  regs.set(initRegs);
  const mem = new Int32Array(initMem);

  let pc = 0;
  let retired = 0;
  const maxSteps = 200000;
  while (pc >= 0 && retired < maxSteps) {
    const inst = program[pc];
    retired++;
    pc = execOneScalar(inst, regs, mem, pc);
  }
  assert.equal(pc, -1, 'Normal CPU did not reach HALT');

  return {
    regs,
    mem,
    retired,
    cycles: Math.ceil(retired / COST.BASELINE_MATH_IPC),
    energy: retired * COST.E_SCALAR_OP
  };
}

// ---------------------------------------------------------------------------
// C/2 Hardware Snooper & Pattern Crystallizer (Wall #2 Engine)
// ---------------------------------------------------------------------------

function hash64Str(str) {
  let h = 0xcbf29ce484222325n;
  const prime = 0x100000001b3n;
  const mask64 = 0xffffffffffffffffn;
  for (let i = 0; i < str.length; i++) {
    h = ((h ^ BigInt(str.charCodeAt(i))) * prime) & mask64;
  }
  return h;
}

function makeAmberSeal(patternId, scalarVals, memInputsFlat) {
  let h = 0xcbf29ce484222325n ^ patternId;
  const prime = 0x100000001b3n;
  const mask64 = 0xffffffffffffffffn;
  for (let i = 0; i < scalarVals.length; i++) {
    h = ((h ^ BigInt(scalarVals[i] >>> 0)) * prime) & mask64;
  }
  for (let i = 0; i < memInputsFlat.length; i++) {
    h = ((h ^ BigInt(memInputsFlat[i] >>> 0)) * prime) & mask64;
  }
  return `${patternId.toString(16)}:${h.toString(16)}:${scalarVals.join(',')}:${memInputsFlat.join(',')}`;
}

/**
 * Evaluates a register-stripped canonical DAG in Gear 2 (Pre-Done Kitchen).
 */
function evalCanonicalDag(dag, scalarVals, memSliceRow) {
  const vals = new Int32Array(dag.nodes.length);
  for (let i = 0; i < dag.nodes.length; i++) {
    const n = dag.nodes[i];
    switch (n.kind) {
      case 'MEM':
        vals[i] = memSliceRow[n.slot] | 0;
        break;
      case 'SCALAR':
        vals[i] = scalarVals[n.slot] | 0;
        break;
      case 'ADD':
        vals[i] = (vals[n.a] + vals[n.b]) | 0;
        break;
      case 'SUB':
        vals[i] = (vals[n.a] - vals[n.b]) | 0;
        break;
      case 'MUL':
        vals[i] = Math.imul(vals[n.a], vals[n.b]);
        break;
      case 'XOR':
        vals[i] = (vals[n.a] ^ vals[n.b]) | 0;
        break;
      case 'ADDI':
        vals[i] = (vals[n.a] + n.imm) | 0;
        break;
      case 'MULI':
        vals[i] = Math.imul(vals[n.a], n.imm);
        break;
      case 'XORI':
        vals[i] = (vals[n.a] ^ n.imm) | 0;
        break;
      case 'SHRI':
        vals[i] = vals[n.a] >> (n.imm & 31);
        break;
      case 'SHLI':
        vals[i] = vals[n.a] << (n.imm & 31);
        break;
      default:
        throw new Error(`Unsupported DAG node kind: ${n.kind}`);
    }
  }
  return vals[dag.rootId] | 0;
}

class HardwareCrystallizer {
  /**
   * Attempts to prove safety and extract a register-stripped Pattern Recipe
   * from a captured loop body [loopStartPC .. branchPC].
   */
  static analyze(program, loopStartPC, branchPC, regs) {
    const branchInst = program[branchPC];
    if (!branchInst || branchInst.op !== 'BLT') {
      return { ok: false, reason: 'REJECTED:NON_COUNTED_BRANCH' };
    }

    const idxReg = branchInst.rs1;
    const limitReg = branchInst.rs2;
    const body = program.slice(loopStartPC, branchPC);

    if (body.length === 0 || body.length > 24) {
      return { ok: false, reason: 'REJECTED:LOOP_SIZE_OUT_OF_RANGE' };
    }

    // Check 1: Single positive induction update ADDI idxReg, idxReg, step; limitReg invariant
    let step = null;
    const writtenRegs = new Set();
    for (const inst of body) {
      if (inst.op === 'BLT' || inst.op === 'HALT') {
        return { ok: false, reason: 'REJECTED:INNER_BRANCH' };
      }
      if (inst.rd !== undefined) {
        if (inst.rd === limitReg) {
          return { ok: false, reason: 'REJECTED:LIMIT_MODIFIED' };
        }
        if (inst.rd === idxReg) {
          if (inst.op !== 'ADDI' || inst.rs1 !== idxReg || inst.imm <= 0 || step !== null) {
            return { ok: false, reason: 'REJECTED:COMPLEX_INDUCTION' };
          }
          step = inst.imm;
        } else {
          writtenRegs.add(inst.rd);
        }
      }
    }
    if (step === null) {
      return { ok: false, reason: 'REJECTED:NO_INDUCTION_VAR' };
    }
    if (step !== 1) {
      return { ok: false, reason: 'REJECTED:NON_UNIT_STRIDE' };
    }

    const curIdx = regs[idxReg];
    const limitVal = regs[limitReg];
    const remainingIters = limitVal - curIdx;
    if (remainingIters < COST.MIN_SPLIT_ITERS) {
      return { ok: false, reason: 'REJECTED:TOO_FEW_ITERS' };
    }

    // Symbolic execution of loop body to build expression trees & affine address tags
    const env = {};
    for (let r = 0; r < 16; r++) {
      env[r] = r === idxReg ? { kind: 'IDX' } : { kind: 'ENTRY_REG', reg: r };
    }

    const memReads = [];  // { baseReg, imm, addrStart, addrEnd, nodeRef }
    const memWrites = []; // { baseReg, imm, addrStart, addrEnd, expr }

    const extractAffineAddr = (expr, extraImm) => {
      if (expr.kind === 'ADD') {
        if (expr.a.kind === 'ENTRY_REG' && expr.b.kind === 'IDX') {
          return { baseReg: expr.a.reg, offset: extraImm };
        }
        if (expr.b.kind === 'ENTRY_REG' && expr.a.kind === 'IDX') {
          return { baseReg: expr.b.reg, offset: extraImm };
        }
      }
      if (expr.kind === 'ADDI') {
        const inner = extractAffineAddr(expr.a, extraImm + expr.imm);
        if (inner) return inner;
      }
      return null;
    };

    for (const inst of body) {
      if (inst.op === 'ADDI' && inst.rd === idxReg) {
        continue; // Induction update handled separately
      }
      if (inst.op === 'LOAD') {
        const affine = extractAffineAddr(env[inst.rs1], inst.imm || 0);
        if (!affine) {
          return { ok: false, reason: 'REJECTED:NON_AFFINE_LOAD' };
        }
        const startAddr = (regs[affine.baseReg] + curIdx + affine.offset) | 0;
        const endAddr = (regs[affine.baseReg] + (limitVal - 1) + affine.offset) | 0;
        const loadExpr = { kind: 'MEM_LOAD', baseReg: affine.baseReg, offset: affine.offset };
        memReads.push({ ...affine, startAddr, endAddr, expr: loadExpr });
        env[inst.rd] = loadExpr;
      } else if (inst.op === 'STORE') {
        const affine = extractAffineAddr(env[inst.rs1], inst.imm || 0);
        if (!affine) {
          return { ok: false, reason: 'REJECTED:NON_AFFINE_STORE' };
        }
        const startAddr = (regs[affine.baseReg] + curIdx + affine.offset) | 0;
        const endAddr = (regs[affine.baseReg] + (limitVal - 1) + affine.offset) | 0;
        memWrites.push({ ...affine, startAddr, endAddr, expr: env[inst.rs2] });
      } else if (inst.op === 'ADD' || inst.op === 'SUB' || inst.op === 'MUL' || inst.op === 'XOR') {
        env[inst.rd] = { kind: inst.op, a: env[inst.rs1], b: env[inst.rs2] };
      } else if (inst.op === 'ADDI' || inst.op === 'MULI' || inst.op === 'XORI' || inst.op === 'SHRI' || inst.op === 'SHLI') {
        env[inst.rd] = { kind: inst.op, a: env[inst.rs1], imm: inst.imm };
      } else {
        return { ok: false, reason: `REJECTED:UNSUPPORTED_OP_${inst.op}` };
      }
    }

    // Check 2: Hardware Memory Alias Proof
    for (const w of memWrites) {
      for (const r of memReads) {
        if (w.startAddr <= r.endAddr && r.startAddr <= w.endAddr) {
          return { ok: false, reason: 'REJECTED:MEMORY_ALIAS_HAZARD' };
        }
      }
      for (const w2 of memWrites) {
        if (w !== w2 && w.startAddr <= w2.endAddr && w2.startAddr <= w.endAddr) {
          return { ok: false, reason: 'REJECTED:WRITE_WRITE_HAZARD' };
        }
      }
    }

    // Check 3: Classify loop-carried registers (MAP vs REDUCE_ADD vs unsafe dependency)
    const referencedEntryRegs = new Set();
    const collectEntryRegs = (expr) => {
      if (!expr || typeof expr !== 'object') return;
      if (expr.kind === 'ENTRY_REG') referencedEntryRegs.add(expr.reg);
      if (expr.kind === 'MEM_LOAD') referencedEntryRegs.add(expr.baseReg);
      collectEntryRegs(expr.a);
      collectEntryRegs(expr.b);
    };
    for (const w of memWrites) collectEntryRegs(w.expr);

    // Check if any written register is read at loop entry across iterations
    let mode = null;
    let reduceReg = null;
    let rootExpr = null;
    let outputStore = null;

    if (memWrites.length === 1) {
      // Check if any written register also feeds back into memWrites[0].expr as ENTRY_REG
      for (const r of writtenRegs) {
        if (referencedEntryRegs.has(r)) {
          return { ok: false, reason: 'REJECTED:LOOP_CARRIED_DEPENDENCY' };
        }
      }
      mode = 'MAP';
      outputStore = memWrites[0];
      rootExpr = memWrites[0].expr;
    } else if (memWrites.length === 0) {
      // Look for exactly one associative ADD accumulator register
      const candidates = [];
      for (const r of writtenRegs) {
        const finalExpr = env[r];
        if (finalExpr && finalExpr.kind === 'ADD') {
          let delta = null;
          if (finalExpr.a.kind === 'ENTRY_REG' && finalExpr.a.reg === r) delta = finalExpr.b;
          else if (finalExpr.b.kind === 'ENTRY_REG' && finalExpr.b.reg === r) delta = finalExpr.a;
          if (delta) candidates.push({ reg: r, delta });
        }
      }
      if (candidates.length !== 1) {
        return { ok: false, reason: 'REJECTED:NO_RECOG_OUTPUT_OR_REDUCE' };
      }
      reduceReg = candidates[0].reg;
      rootExpr = candidates[0].delta;
      collectEntryRegs(rootExpr);
      for (const r of writtenRegs) {
        if (referencedEntryRegs.has(r)) {
          return { ok: false, reason: 'REJECTED:LOOP_CARRIED_DEPENDENCY' };
        }
      }
      mode = 'REDUCE_ADD';
    } else {
      return { ok: false, reason: 'REJECTED:MULTI_STORE_NOT_V02' };
    }

    // Check if IDX leaks directly into math expression (v0.2 supports data-driven MAP/REDUCE)
    const hasRawIdx = (expr) => {
      if (!expr || typeof expr !== 'object') return false;
      if (expr.kind === 'IDX') return true;
      return hasRawIdx(expr.a) || hasRawIdx(expr.b);
    };
    if (hasRawIdx(rootExpr)) {
      return { ok: false, reason: 'REJECTED:INDEX_DEPENDENT_MATH' };
    }

    // Check 4: Strip register names -> Canonical DAG + 64-bit structural Pattern ID
    const memSlots = []; // [{ baseReg, offset }]
    const memSlotMap = new Map();
    const scalarRegs = [];
    const scalarSlotMap = new Map();
    const nodes = [];

    const compileExpr = (expr) => {
      if (expr.kind === 'MEM_LOAD') {
        const mKey = `${expr.baseReg}:${expr.offset}`;
        let slot = memSlotMap.get(mKey);
        if (slot === undefined) {
          slot = memSlots.length;
          memSlotMap.set(mKey, slot);
          memSlots.push({ baseReg: expr.baseReg, offset: expr.offset });
        }
        const id = nodes.length;
        nodes.push({ kind: 'MEM', slot });
        return id;
      }
      if (expr.kind === 'ENTRY_REG') {
        let slot = scalarSlotMap.get(expr.reg);
        if (slot === undefined) {
          slot = scalarRegs.length;
          scalarSlotMap.set(expr.reg, slot);
          scalarRegs.push(expr.reg);
        }
        const id = nodes.length;
        nodes.push({ kind: 'SCALAR', slot });
        return id;
      }
      if (expr.kind === 'ADD' || expr.kind === 'SUB' || expr.kind === 'MUL' || expr.op === 'XOR' || expr.kind === 'XOR') {
        const a = compileExpr(expr.a);
        const b = compileExpr(expr.b);
        const id = nodes.length;
        nodes.push({ kind: expr.kind, a, b });
        return id;
      }
      const a = compileExpr(expr.a);
      const id = nodes.length;
      nodes.push({ kind: expr.kind, a, imm: expr.imm });
      return id;
    };

    const rootId = compileExpr(rootExpr);
    const computeNodes = nodes.filter((n) => n.kind !== 'MEM' && n.kind !== 'SCALAR').length;
    const signature = `${mode}|` + nodes.map((n) =>
      n.kind === 'MEM' ? `M${n.slot}` :
      n.kind === 'SCALAR' ? `S${n.slot}` :
      n.imm !== undefined ? `${n.kind}(${n.a},#${n.imm})` :
      `${n.kind}(${n.a},${n.b})`
    ).join(';');

    const patternId = hash64Str(signature);

    return {
      ok: true,
      mode,
      patternId,
      signature,
      dag: { nodes, rootId, opCount: Math.max(1, computeNodes) },
      memSlots,
      scalarRegs,
      outputStore,
      reduceReg,
      idxReg,
      limitReg,
      curIdx,
      limitVal,
      remainingIters,
      loopEndPC: branchPC + 1,
      writtenRegs: [...writtenRegs],
      finalEnv: env
    };
  }
}

/**
 * Evaluates a symbolic register expression at the final loop iteration so
 * every scratch register matches a sequential CPU bit-for-bit on loop exit.
 */
function evalFinalRegExpr(expr, finalIdx, baseRegs, mem) {
  switch (expr.kind) {
    case 'IDX':
      return finalIdx | 0;
    case 'ENTRY_REG':
      return baseRegs[expr.reg] | 0;
    case 'MEM_LOAD':
      return mem[(baseRegs[expr.baseReg] + finalIdx + expr.offset) | 0] | 0;
    case 'ADD':
      return (evalFinalRegExpr(expr.a, finalIdx, baseRegs, mem) + evalFinalRegExpr(expr.b, finalIdx, baseRegs, mem)) | 0;
    case 'SUB':
      return (evalFinalRegExpr(expr.a, finalIdx, baseRegs, mem) - evalFinalRegExpr(expr.b, finalIdx, baseRegs, mem)) | 0;
    case 'MUL':
      return Math.imul(evalFinalRegExpr(expr.a, finalIdx, baseRegs, mem), evalFinalRegExpr(expr.b, finalIdx, baseRegs, mem));
    case 'XOR':
      return (evalFinalRegExpr(expr.a, finalIdx, baseRegs, mem) ^ evalFinalRegExpr(expr.b, finalIdx, baseRegs, mem)) | 0;
    case 'ADDI':
      return (evalFinalRegExpr(expr.a, finalIdx, baseRegs, mem) + expr.imm) | 0;
    case 'MULI':
      return Math.imul(evalFinalRegExpr(expr.a, finalIdx, baseRegs, mem), expr.imm);
    case 'XORI':
      return (evalFinalRegExpr(expr.a, finalIdx, baseRegs, mem) ^ expr.imm) | 0;
    case 'SHRI':
      return evalFinalRegExpr(expr.a, finalIdx, baseRegs, mem) >> (expr.imm & 31);
    case 'SHLI':
      return evalFinalRegExpr(expr.a, finalIdx, baseRegs, mem) << (expr.imm & 31);
    default:
      throw new Error(`Unsupported final reg expr: ${expr.kind}`);
  }
}

// ---------------------------------------------------------------------------
// SAMBER 4-Chef Auto-Crystallizing Cluster (Clockwise Ring + Direct Highway)
// ---------------------------------------------------------------------------

class BoundedFridge {
  constructor(capacity) {
    this.capacity = capacity;
    this.map = new Map();
  }
  has(k) { return this.map.has(k); }
  get(k) {
    if (!this.map.has(k)) return undefined;
    const v = this.map.get(k);
    this.map.delete(k);
    this.map.set(k, v);
    return v;
  }
  set(k, v) {
    if (this.map.has(k)) this.map.delete(k);
    else if (this.map.size >= this.capacity) {
      this.map.delete(this.map.keys().next().value);
    }
    this.map.set(k, v);
  }
}

class SamberTile {
  constructor(id, cluster) {
    this.id = id;
    this.cluster = cluster;
    this.l1RecipeFridge = new BoundedFridge(8);
    this.l1DishFridge = new BoundedFridge(64);
    this.bayA = null;
    this.bayB = null;
  }

  receivePacket(pkt) {
    if (pkt.fromTile !== null && pkt.fromTile !== this.id) {
      if (pkt.fromSS !== true) {
        this.cluster.protocolViolations++;
        throw new Error(`Protocol violation: tile ${pkt.fromTile} bypassed S/S -> R boundary`);
      }
      this.cluster.ssToRTransfers++;
    }
    if (pkt.kind === 'RESULT_ACK') return null;
    return this.executeSlice(pkt);
  }

  executeSlice(pkt) {
    const { recipe, scalarVals, memRows, originTile } = pkt;
    let cycles = COST.C2_DISPATCH_LAT;
    let energy = 0;

    // Step 1: Check Amber Piece Seal (Gear 1 Reheat)
    const flatInputs = [];
    for (const row of memRows) flatInputs.push(...row);
    const sealKey = makeAmberSeal(recipe.patternId, scalarVals, flatInputs);

    let sealHit = false;
    let values = null;
    if (this.l1DishFridge.has(sealKey)) {
      values = this.l1DishFridge.get(sealKey).slice();
      cycles += COST.LOCAL_FRIDGE_LAT;
      energy += COST.E_FRIDGE_LOCAL;
      sealHit = true;
    } else {
      const hwDish = this.cluster.highwayLookupDish(this.id, sealKey);
      if (hwDish.hit) {
        values = hwDish.value.slice();
        this.l1DishFridge.set(sealKey, values.slice());
        cycles += COST.LOCAL_FRIDGE_LAT + COST.HIGHWAY_LAT;
        energy += COST.E_FRIDGE_LOCAL + COST.E_HIGHWAY_LOOKUP;
        sealHit = true;
      } else if (this.cluster.sharedDishFreezer.has(sealKey)) {
        values = this.cluster.sharedDishFreezer.get(sealKey).slice();
        this.l1DishFridge.set(sealKey, values.slice());
        cycles += COST.LOCAL_FRIDGE_LAT + COST.HIGHWAY_LAT + COST.SHARED_FREEZER_LAT;
        energy += COST.E_FRIDGE_LOCAL + COST.E_HIGHWAY_LOOKUP + COST.E_FREEZER_LOOKUP;
        sealHit = true;
      }
    }

    if (sealHit) {
      this.cluster.stats.gear1PieceHits++;
      this.cluster.stats.gear1ItersSaved += memRows.length;
    } else {
      this.cluster.stats.gear1PieceMisses++;
      cycles += COST.LOCAL_FRIDGE_LAT + COST.HIGHWAY_LAT + COST.SHARED_FREEZER_LAT;
      energy += COST.E_FRIDGE_LOCAL + COST.E_HIGHWAY_LOOKUP + COST.E_FREEZER_LOOKUP;

      // Step 2: Check Recipe Fridge (Info Highway reuse across cores/programs!)
      if (!this.l1RecipeFridge.has(recipe.patternId)) {
        const hwRec = this.cluster.highwayLookupRecipe(this.id, recipe.patternId);
        if (hwRec.hit) {
          this.l1RecipeFridge.set(recipe.patternId, hwRec.recipe);
          cycles += COST.HIGHWAY_LAT;
          energy += COST.E_HIGHWAY_LOOKUP;
          this.cluster.stats.highwayRecipeHits++;
        } else {
          this.l1RecipeFridge.set(recipe.patternId, recipe);
          cycles += COST.BAY_LOAD_LAT;
          energy += COST.E_BAY_LOAD;
        }
      }

      // Step 3: Gear 2 Pre-Done Kitchen executes the auto-discovered canonical DAG
      if (this.bayA !== recipe.patternId) {
        this.bayA = recipe.patternId;
        cycles += COST.BAY_LOAD_LAT;
        energy += COST.E_BAY_LOAD;
      }
      const fold = Math.max(1, Math.ceil(recipe.dag.opCount / COST.SPATIAL_NODES));
      cycles += recipe.dag.opCount + memRows.length * fold;
      energy += memRows.length * recipe.dag.opCount * COST.E_SPATIAL_OP;

      values = memRows.map((row) => evalCanonicalDag(recipe.dag, scalarVals, row));

      // Freeze Amber Piece Seal into L1 + L3 for future cross-program reuse
      this.l1DishFridge.set(sealKey, values.slice());
      this.cluster.sharedDishFreezer.set(sealKey, values.slice());
      this.cluster.stats.gear2Iters += memRows.length;
    }

    // Reduce locally if REDUCE_ADD
    let outPayload = values;
    if (recipe.mode === 'REDUCE_ADD') {
      let sum = 0;
      for (const v of values) sum = (sum + v) | 0;
      outPayload = [sum];
    }

    // Return via Direct Info Highway (S/S -> origin.R)
    if (originTile !== this.id) {
      this.cluster.tiles[originTile].receivePacket({
        fromTile: this.id,
        toTile: originTile,
        fromSS: true,
        kind: 'RESULT_ACK'
      });
      cycles += COST.HOP_MSG_LAT;
      energy += COST.E_HOP_MSG;
    }
    return { values: outPayload, cycles, energy };
  }
}

export class SamberAutoCluster {
  constructor() {
    this.tiles = [0, 1, 2, 3].map((id) => new SamberTile(id, this));
    this.sharedRecipeFreezer = new BoundedFridge(64);
    this.sharedDishFreezer = new BoundedFridge(512);
    this.ssToRTransfers = 0;
    this.protocolViolations = 0;
    this.stats = {
      gear1PieceHits: 0,
      gear1ItersSaved: 0,
      gear1PieceMisses: 0,
      gear2Iters: 0,
      highwayRecipeHits: 0
    };
  }

  highwayLookupRecipe(fromTileId, patternId) {
    for (const t of this.tiles) {
      if (t.id !== fromTileId && t.l1RecipeFridge.has(patternId)) {
        return { hit: true, recipe: t.l1RecipeFridge.get(patternId) };
      }
    }
    return { hit: false, recipe: null };
  }

  highwayLookupDish(fromTileId, sealKey) {
    for (const t of this.tiles) {
      if (t.id !== fromTileId && t.l1DishFridge.has(sealKey)) {
        return { hit: true, value: t.l1DishFridge.get(sealKey) };
      }
    }
    return { hit: false, value: undefined };
  }

  /**
   * Executes an unannotated scalar assembly program starting on entryCoreId.
   */
  runProgram(entryCoreId, program, initRegs, initMem) {
    const regs = new Int32Array(16);
    regs.set(initRegs);
    const mem = new Int32Array(initMem);
    const originTile = this.tiles[entryCoreId];

    // Reset per-run counters (keep fridges/freezers intact across runs!)
    this.stats.gear1PieceHits = 0;
    this.stats.gear1ItersSaved = 0;
    this.stats.gear1PieceMisses = 0;
    this.stats.gear2Iters = 0;
    this.stats.highwayRecipeHits = 0;

    let pc = 0;
    let totalCycles = 0;
    let totalEnergy = 0;
    let gear3Retired = 0;
    let crystallizeReport = null;

    const backwardCounts = new Map();
    const rejectedLoops = new Set();
    const ringOrder = [
      entryCoreId,
      [1, 3, 2, 0][entryCoreId],
      [3, 2, 0, 1][entryCoreId],
      [2, 0, 1, 3][entryCoreId]
    ];

    const maxSteps = 200000;
    let steps = 0;
    while (pc >= 0 && steps < maxSteps) {
      steps++;
      const inst = program[pc];
      const prevPC = pc;
      const nextPC = execOneScalar(inst, regs, mem, pc);
      gear3Retired++;

      // C/2 passively snoops backward BLT branches on Gear 3
      if (inst.op === 'BLT' && nextPC < prevPC && !rejectedLoops.has(nextPC)) {
        const count = (backwardCounts.get(nextPC) || 0) + 1;
        backwardCounts.set(nextPC, count);

        if (count === 2) {
          const analysis = HardwareCrystallizer.analyze(program, nextPC, prevPC, regs);
          if (!analysis.ok) {
            rejectedLoops.add(nextPC);
            crystallizeReport = { status: analysis.reason, patternId: null, mode: null };
          } else {
            // Crystallization succeeded! Check origin L1 / Info Highway / Shared L3 for Pattern ID
            let recipeLookupLat = 0;
            let recipeLookupEnergy = 0;
            let crossProgramRecipeHit = false;

            if (originTile.l1RecipeFridge.has(analysis.patternId)) {
              recipeLookupLat = COST.LOCAL_FRIDGE_LAT;
              recipeLookupEnergy = COST.E_FRIDGE_LOCAL;
            } else {
              const hw = this.highwayLookupRecipe(entryCoreId, analysis.patternId);
              if (hw.hit) {
                originTile.l1RecipeFridge.set(analysis.patternId, hw.recipe);
                recipeLookupLat = COST.LOCAL_FRIDGE_LAT + COST.HIGHWAY_LAT;
                recipeLookupEnergy = COST.E_FRIDGE_LOCAL + COST.E_HIGHWAY_LOOKUP;
                crossProgramRecipeHit = true;
                this.stats.highwayRecipeHits++;
              } else {
                originTile.l1RecipeFridge.set(analysis.patternId, analysis);
                this.sharedRecipeFreezer.set(analysis.patternId, analysis);
                recipeLookupLat = COST.CRYSTALLIZE_OVERHEAD_CYC;
                recipeLookupEnergy = COST.E_CRYSTALLIZE;
              }
            }

            // Extract loop-invariant scalar values & split remaining iterations across 4 chefs
            const scalarVals = analysis.scalarRegs.map((r) => regs[r] | 0);
            const startIter = analysis.curIdx;
            const totalRem = analysis.remainingIters;
            const sliceSize = Math.ceil(totalRem / 4);

            let maxWorkerFinish = 0;
            let splitEnergy = recipeLookupEnergy;
            const allOutValues = [];

            // Dispatch clockwise around ring: entry -> next1 -> next2 -> next3
            let activeWorkers = 0;
            for (let w = 0; w < 4; w++) {
              const iterLo = startIter + w * sliceSize;
              const iterHi = Math.min(analysis.limitVal, iterLo + sliceSize);
              if (iterLo >= iterHi) continue;
              activeWorkers++;

              const memRows = [];
              for (let idx = iterLo; idx < iterHi; idx++) {
                const row = analysis.memSlots.map((ms) => mem[(regs[ms.baseReg] + idx + ms.offset) | 0] | 0);
                memRows.push(row);
              }

              const workerId = ringOrder[w];
              let res;
              if (workerId === entryCoreId) {
                res = originTile.executeSlice({
                  recipe: analysis,
                  scalarVals,
                  memRows,
                  originTile: entryCoreId
                });
                maxWorkerFinish = Math.max(maxWorkerFinish, res.cycles);
              } else {
                // Strictly hop clockwise through Sender.S/S -> Receiver.R
                const hopDelay = w * (COST.SS_SERIALIZE_CYC + COST.HOP_MSG_LAT);
                res = this.tiles[workerId].receivePacket({
                  fromTile: entryCoreId,
                  toTile: workerId,
                  fromSS: true,
                  kind: 'TASK',
                  recipe: analysis,
                  scalarVals,
                  memRows,
                  originTile: entryCoreId
                });
                maxWorkerFinish = Math.max(maxWorkerFinish, hopDelay + res.cycles);
                splitEnergy += COST.E_HOP_MSG;
              }
              splitEnergy += res.energy;
              allOutValues.push({ iterLo, iterHi, values: res.values });
            }

            // Materialize final scratch register values for last iteration (bit-exact regfile!)
            const baseRegsSnapshot = new Int32Array(regs);
            const finalIdx = analysis.limitVal - 1;
            for (const wr of analysis.writtenRegs) {
              if (wr !== analysis.reduceReg) {
                regs[wr] = evalFinalRegExpr(analysis.finalEnv[wr], finalIdx, baseRegsSnapshot, mem);
              }
            }

            // Commit results to memory or reduction register & fast-forward PC
            if (analysis.mode === 'MAP') {
              const outBase = regs[analysis.outputStore.baseReg];
              const outOff = analysis.outputStore.offset;
              for (const piece of allOutValues) {
                for (let k = 0; k < piece.values.length; k++) {
                  const idx = piece.iterLo + k;
                  mem[(outBase + idx + outOff) | 0] = piece.values[k] | 0;
                }
              }
            } else if (analysis.mode === 'REDUCE_ADD') {
              let acc = regs[analysis.reduceReg] | 0;
              for (const piece of allOutValues) {
                acc = (acc + piece.values[0]) | 0;
              }
              regs[analysis.reduceReg] = acc;
            }

            regs[analysis.idxReg] = analysis.limitVal;
            const mergeCycles = (activeWorkers - 1) * COST.MERGE_LAT_PER_PIECE;
            totalCycles += recipeLookupLat + maxWorkerFinish + mergeCycles;
            totalEnergy += splitEnergy;

            crystallizeReport = {
              status: 'CRYSTALLIZED',
              patternId: analysis.patternId.toString(16),
              mode: analysis.mode,
              hijackedIters: totalRem,
              crossProgramRecipeHit,
              signature: analysis.signature
            };

            pc = analysis.loopEndPC;
            continue;
          }
        }
      }

      pc = nextPC;
    }

    assert.equal(pc, -1, 'SAMBER did not reach HALT');
    totalCycles += Math.ceil(gear3Retired / COST.BASELINE_MATH_IPC);
    totalEnergy += gear3Retired * COST.E_SCALAR_OP;

    return {
      regs,
      mem,
      cycles: totalCycles,
      energy: totalEnergy,
      gear3Retired,
      crystallizeReport,
      stats: { ...this.stats }
    };
  }
}

// ---------------------------------------------------------------------------
// 4 Unannotated Assembly Programs (Zero Hints, Zero Recipe Labels)
// ---------------------------------------------------------------------------

function buildProgA_Filter64() {
  // Registers: r1=&A, r2=&B, r3=&OUT, r4=idx, r5=N, r6=k1, r7=k2, r8=k3; temps r0, r10, r11, r12
  return [
    /* 0  */ { op: 'ADD',  rd: 10, rs1: 1, rs2: 4 },
    /* 1  */ { op: 'LOAD', rd: 10, rs1: 10, imm: 0 },     // a[i]
    /* 2  */ { op: 'ADD',  rd: 11, rs1: 2, rs2: 4 },
    /* 3  */ { op: 'LOAD', rd: 11, rs1: 11, imm: 0 },     // b[i]
    /* 4  */ { op: 'MUL',  rd: 12, rs1: 10, rs2: 6 },     // a[i]*k1
    /* 5  */ { op: 'MUL',  rd: 11, rs1: 11, rs2: 7 },     // b[i]*k2
    /* 6  */ { op: 'ADD',  rd: 12, rs1: 12, rs2: 11 },    // a[i]*k1 + b[i]*k2
    /* 7  */ { op: 'SHRI', rd: 10, rs1: 10, imm: 2 },     // a[i] >> 2
    /* 8  */ { op: 'XOR',  rd: 12, rs1: 12, rs2: 10 },    // (...) ^ (a[i] >> 2)
    /* 9  */ { op: 'ADD',  rd: 12, rs1: 12, rs2: 8 },     // + k3
    /* 10 */ { op: 'ADD',  rd: 0,  rs1: 3, rs2: 4 },
    /* 11 */ { op: 'STORE', rs1: 0, rs2: 12, imm: 0 },    // out[i]
    /* 12 */ { op: 'ADDI', rd: 4, rs1: 4, imm: 1 },
    /* 13 */ { op: 'BLT',  rs1: 4, rs2: 5, target: 0 },
    /* 14 */ { op: 'HALT' }
  ];
}

function buildProgB_DiffRegs() {
  // Completely different registers (r9..r15) and extra prefix instruction, SAME math!
  return [
    /* 0  */ { op: 'ADDI', rd: 15, rs1: 15, imm: 0 },     // Dummy scalar preamble before loop
    /* 1  */ { op: 'ADD',  rd: 13, rs1: 9,  rs2: 12 },
    /* 2  */ { op: 'LOAD', rd: 13, rs1: 13, imm: 0 },     // a[i]
    /* 3  */ { op: 'ADD',  rd: 14, rs1: 10, rs2: 12 },
    /* 4  */ { op: 'LOAD', rd: 14, rs1: 14, imm: 0 },     // b[i]
    /* 5  */ { op: 'MUL',  rd: 0,  rs1: 13, rs2: 1 },     // a[i]*k1
    /* 6  */ { op: 'MUL',  rd: 14, rs1: 14, rs2: 2 },     // b[i]*k2
    /* 7  */ { op: 'ADD',  rd: 0,  rs1: 0,  rs2: 14 },
    /* 8  */ { op: 'SHRI', rd: 13, rs1: 13, imm: 2 },
    /* 9  */ { op: 'XOR',  rd: 0,  rs1: 0,  rs2: 13 },
    /* 10 */ { op: 'ADD',  rd: 0,  rs1: 0,  rs2: 3 },
    /* 11 */ { op: 'ADD',  rd: 14, rs1: 11, rs2: 12 },
    /* 12 */ { op: 'STORE', rs1: 14, rs2: 0, imm: 0 },    // out[i]
    /* 13 */ { op: 'ADDI', rd: 12, rs1: 12, imm: 1 },
    /* 14 */ { op: 'BLT',  rs1: 12, rs2: 4, target: 1 },
    /* 15 */ { op: 'HALT' }
  ];
}

function buildProgC_UnsafeRecurrence() {
  // arr[i+1] = arr[i] * 3 + 1  (Loop-carried memory alias hazard!)
  return [
    /* 0 */ { op: 'ADD',  rd: 10, rs1: 1, rs2: 2 },
    /* 1 */ { op: 'LOAD', rd: 11, rs1: 10, imm: 0 },      // arr[i]
    /* 2 */ { op: 'MULI', rd: 11, rs1: 11, imm: 3 },
    /* 3 */ { op: 'ADDI', rd: 11, rs1: 11, imm: 1 },
    /* 4 */ { op: 'STORE', rs1: 10, rs2: 11, imm: 1 },    // arr[i + 1]
    /* 5 */ { op: 'ADDI', rd: 2,  rs1: 2,  imm: 1 },
    /* 6 */ { op: 'BLT',  rs1: 2,  rs2: 3, target: 0 },
    /* 7 */ { op: 'HALT' }
  ];
}

function buildProgD_AutoReduceSum() {
  // r4 = r4 + ((arr[i] * arr[i]) ^ 0x5A)
  return [
    /* 0 */ { op: 'ADD',  rd: 10, rs1: 1, rs2: 2 },
    /* 1 */ { op: 'LOAD', rd: 11, rs1: 10, imm: 0 },
    /* 2 */ { op: 'MUL',  rd: 11, rs1: 11, rs2: 11 },
    /* 3 */ { op: 'XORI', rd: 11, rs1: 11, imm: 0x5A },
    /* 4 */ { op: 'ADD',  rd: 4,  rs1: 4,  rs2: 11 },
    /* 5 */ { op: 'ADDI', rd: 2,  rs1: 2,  imm: 1 },
    /* 6 */ { op: 'BLT',  rs1: 2,  rs2: 3, target: 0 },
    /* 7 */ { op: 'HALT' }
  ];
}

// ---------------------------------------------------------------------------
// 5 Self-Checking End-to-End Proofs
// ---------------------------------------------------------------------------

const cluster = new SamberAutoCluster();
const summaryRows = [];

// Proof A: ProgA_Filter64_Fresh on Core 0
let patIdA = null;
{
  const progA = buildProgA_Filter64();
  const mem = new Int32Array(1024);
  for (let i = 0; i < 64; i++) {
    mem[0 + i] = (i * 17 + 5) | 0;
    mem[100 + i] = (i * 29 + 11) | 0;
  }
  const regs = new Int32Array(16);
  regs[1] = 0; regs[2] = 100; regs[3] = 200; regs[4] = 0; regs[5] = 64;
  regs[6] = 3; regs[7] = 5; regs[8] = 42;

  const gold = runNormalCpu(progA, regs, mem);
  const sam = cluster.runProgram(0, progA, regs, mem);

  assert.deepEqual(sam.mem, gold.mem, 'Proof A memory mismatch');
  assert.deepEqual(sam.regs, gold.regs, 'Proof A regs mismatch');
  assert.equal(sam.crystallizeReport.status, 'CRYSTALLIZED');
  assert.equal(sam.crystallizeReport.mode, 'MAP');
  assert.equal(sam.crystallizeReport.hijackedIters, 62);
  assert.equal(cluster.protocolViolations, 0);
  patIdA = sam.crystallizeReport.patternId;
  summaryRows.push({
    name: 'ProofA_ProgA_AutoMap64',
    baseCyc: gold.cycles, samCyc: sam.cycles,
    baseE: gold.energy, samE: sam.energy,
    note: `PatID=${patIdA} (hijacked 62/64 iters)`
  });
}

// Proof B1: ProgB_DiffRegs_Fresh on Core 2 (Core 2 L1 evicted by prior work -> fetches ProgA's recipe via Info Highway!)
{
  cluster.tiles[2].l1RecipeFridge.map.clear();
  const progB = buildProgB_DiffRegs();
  const mem = new Int32Array(1024);
  for (let i = 0; i < 64; i++) {
    mem[400 + i] = (i * 31 + 99) | 0;
    mem[500 + i] = (i * 41 + 19) | 0;
  }
  const regs = new Int32Array(16);
  regs[9] = 400; regs[10] = 500; regs[11] = 600; regs[12] = 0; regs[4] = 64;
  regs[1] = 7; regs[2] = 9; regs[3] = 100;

  const gold = runNormalCpu(progB, regs, mem);
  const sam = cluster.runProgram(2, progB, regs, mem);

  assert.deepEqual(sam.mem, gold.mem, 'Proof B1 memory mismatch');
  assert.deepEqual(sam.regs, gold.regs, 'Proof B1 regs mismatch');
  assert.equal(sam.crystallizeReport.patternId, patIdA, 'ProgB MUST strip regs to exact same Pattern ID as ProgA');
  assert.equal(sam.crystallizeReport.crossProgramRecipeHit, true, 'Core 2 MUST hit Core 0 recipe via Info Highway');
  assert.equal(cluster.protocolViolations, 0);
  summaryRows.push({
    name: 'ProofB1_DiffRegs_Highway',
    baseCyc: gold.cycles, samCyc: sam.cycles,
    baseE: gold.energy, samE: sam.energy,
    note: `Same PatID=${sam.crystallizeReport.patternId}, Highway recipe hit!`
  });
}

// Proof B2: ProgB_DiffRegs_SameData on Core 2 (different regs + SAME input values as A -> Amber Seal hits!)
{
  const progB = buildProgB_DiffRegs();
  const mem = new Int32Array(1024);
  for (let i = 0; i < 64; i++) {
    mem[700 + i] = (i * 17 + 5) | 0;
    mem[800 + i] = (i * 29 + 11) | 0;
  }
  const regs = new Int32Array(16);
  regs[9] = 700; regs[10] = 800; regs[11] = 900; regs[12] = 0; regs[4] = 64;
  regs[1] = 3; regs[2] = 5; regs[3] = 42;

  const gold = runNormalCpu(progB, regs, mem);
  const sam = cluster.runProgram(2, progB, regs, mem);

  assert.deepEqual(sam.mem, gold.mem, 'Proof B2 memory mismatch');
  assert.deepEqual(sam.regs, gold.regs, 'Proof B2 regs mismatch');
  assert.equal(sam.crystallizeReport.patternId, patIdA);
  assert.ok(sam.stats.gear1PieceHits === 4, 'Proof B2 MUST hit all 4 Amber Piece Seals frozen by ProgA!');
  assert.equal(cluster.protocolViolations, 0);
  summaryRows.push({
    name: 'ProofB2_DiffRegs_AmberHit',
    baseCyc: gold.cycles, samCyc: sam.cycles,
    baseE: gold.energy, samE: sam.energy,
    note: `Cross-program Gear 1 hits: ${sam.stats.gear1PieceHits}/4 slices!`
  });
}

// Proof C: Unsafe loop-carried alias recurrence -> hardware MUST reject safely!
{
  const progC = buildProgC_UnsafeRecurrence();
  const mem = new Int32Array(1024);
  mem[50] = 7;
  const regs = new Int32Array(16);
  regs[1] = 50; regs[2] = 0; regs[3] = 64;

  const gold = runNormalCpu(progC, regs, mem);
  const sam = cluster.runProgram(0, progC, regs, mem);

  assert.deepEqual(sam.mem, gold.mem, 'Proof C memory mismatch');
  assert.deepEqual(sam.regs, gold.regs, 'Proof C regs mismatch');
  assert.equal(sam.crystallizeReport.status, 'REJECTED:MEMORY_ALIAS_HAZARD');
  assert.equal(cluster.protocolViolations, 0);
  summaryRows.push({
    name: 'ProofC_UnsafeAlias_Guard',
    baseCyc: gold.cycles, samCyc: sam.cycles,
    baseE: gold.energy, samE: gold.energy,
    note: `${sam.crystallizeReport.status} -> safe Gear 3`
  });
}

// Proof D: Auto-detected REDUCE_ADD across 4 chefs
{
  const progD = buildProgD_AutoReduceSum();
  const mem = new Int32Array(1024);
  for (let i = 0; i < 64; i++) {
    mem[10 + i] = (i * 7 + 3) | 0;
  }
  const regs = new Int32Array(16);
  regs[1] = 10; regs[2] = 0; regs[3] = 64; regs[4] = 1000;

  const gold = runNormalCpu(progD, regs, mem);
  const sam = cluster.runProgram(0, progD, regs, mem);

  assert.deepEqual(sam.mem, gold.mem, 'Proof D memory mismatch');
  assert.deepEqual(sam.regs, gold.regs, 'Proof D regs mismatch');
  assert.equal(sam.crystallizeReport.status, 'CRYSTALLIZED');
  assert.equal(sam.crystallizeReport.mode, 'REDUCE_ADD');
  assert.equal(cluster.protocolViolations, 0);
  summaryRows.push({
    name: 'ProofD_AutoReduceSum64',
    baseCyc: gold.cycles, samCyc: sam.cycles,
    baseE: gold.energy, samE: sam.energy,
    note: `Auto REDUCE_ADD PatID=${sam.crystallizeReport.patternId}`
  });
}

// ---------------------------------------------------------------------------
// Output Report
// ---------------------------------------------------------------------------

console.log('=== SAMBER Wall #2: Hardware Auto-Crystallizer Proofs (Zero Programmer Hints) ===\n');
console.log(
  'Proof'.padEnd(28) +
  'NormCyc'.padStart(9) +
  'SamberCyc'.padStart(11) +
  'Speedup'.padStart(9) +
  'EnergySave'.padStart(12) +
  '  Outcome'
);
console.log('-'.repeat(110));
for (const r of summaryRows) {
  const sp = (r.baseCyc / r.samCyc).toFixed(2) + 'x';
  const es = ((1 - r.samE / r.baseE) * 100).toFixed(1) + '%';
  console.log(
    r.name.padEnd(28) +
    String(r.baseCyc).padStart(9) +
    String(r.samCyc).padStart(11) +
    sp.padStart(9) +
    es.padStart(12) +
    '  ' + r.note
  );
}
console.log(`\n[PASS] All 5 unannotated assembly proofs verified bit-exact (mem & r0..r15) with ${cluster.protocolViolations} S/S->R violations.`);
