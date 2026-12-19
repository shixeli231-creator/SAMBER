#!/usr/bin/env node
// Zero-dependency RV32IM machine-code emitter for unbiased PicoRV32 vs SAMBER benchmarks.
// Generates standard 32-bit hex word files in bench/ for Icarus Verilog $readmemh.

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const mask = (v, bits) => v & ((1 << bits) - 1);

function checkSigned(v, bits, name) {
  const min = -(1 << (bits - 1));
  const max = (1 << (bits - 1)) - 1;
  if (v < min || v > max) {
    throw new Error(`${name}: immediate ${v} out of signed ${bits}-bit range [${min}, ${max}]`);
  }
}

// RV32I / RV32M encoders
const R = (funct7, rs2, rs1, funct3, rd, opcode) =>
  ((funct7 & 0x7f) << 25) | ((rs2 & 0x1f) << 20) | ((rs1 & 0x1f) << 15) |
  ((funct3 & 0x7) << 12) | ((rd & 0x1f) << 7) | (opcode & 0x7f);

const I = (imm, rs1, funct3, rd, opcode) => {
  checkSigned(imm, 12, "I-imm");
  return ((imm & 0xfff) << 20) | ((rs1 & 0x1f) << 15) |
    ((funct3 & 0x7) << 12) | ((rd & 0x1f) << 7) | (opcode & 0x7f);
};

const S = (imm, rs2, rs1, funct3, opcode) => {
  checkSigned(imm, 12, "S-imm");
  const u = imm & 0xfff;
  return (((u >> 5) & 0x7f) << 25) | ((rs2 & 0x1f) << 20) | ((rs1 & 0x1f) << 15) |
    ((funct3 & 0x7) << 12) | ((u & 0x1f) << 7) | (opcode & 0x7f);
};

const B = (off, rs2, rs1, funct3, opcode = 0x63) => {
  if (off & 1) throw new Error(`B-imm ${off} not 2-byte aligned`);
  checkSigned(off, 13, "B-imm");
  const u = off & 0x1fff;
  return (((u >> 12) & 1) << 31) | (((u >> 5) & 0x3f) << 25) | ((rs2 & 0x1f) << 20) |
    ((rs1 & 0x1f) << 15) | ((funct3 & 0x7) << 12) | (((u >> 1) & 0xf) << 8) |
    (((u >> 11) & 1) << 7) | (opcode & 0x7f);
};

const U = (imm20, rd, opcode) => ((imm20 & 0xfffff) << 12) | ((rd & 0x1f) << 7) | (opcode & 0x7f);

const J = (off, rd, opcode = 0x6f) => {
  if (off & 1) throw new Error(`J-imm ${off} not 2-byte aligned`);
  checkSigned(off, 21, "J-imm");
  const u = off & 0x1fffff;
  return (((u >> 20) & 1) << 31) | (((u >> 1) & 0x3ff) << 21) | (((u >> 11) & 1) << 20) |
    (((u >> 12) & 0xff) << 12) | ((rd & 0x1f) << 7) | (opcode & 0x7f);
};

// Instructions
const LUI    = (rd, imm20)         => U(imm20, rd, 0x37);
const ADDI   = (rd, rs1, imm)      => I(imm, rs1, 0x0, rd, 0x13);
const SLLI   = (rd, rs1, sh)       => R(0x00, sh, rs1, 0x1, rd, 0x13);
const SRAI   = (rd, rs1, sh)       => R(0x20, sh, rs1, 0x5, rd, 0x13);
const ADD    = (rd, rs1, rs2)      => R(0x00, rs2, rs1, 0x0, rd, 0x33);
const SLL    = (rd, rs1, rs2)      => R(0x00, rs2, rs1, 0x1, rd, 0x33);
const SLT    = (rd, rs1, rs2)      => R(0x00, rs2, rs1, 0x2, rd, 0x33);
const XOR    = (rd, rs1, rs2)      => R(0x00, rs2, rs1, 0x4, rd, 0x33);
const SRA    = (rd, rs1, rs2)      => R(0x20, rs2, rs1, 0x5, rd, 0x33);
const OR     = (rd, rs1, rs2)      => R(0x00, rs2, rs1, 0x6, rd, 0x33);
const AND    = (rd, rs1, rs2)      => R(0x00, rs2, rs1, 0x7, rd, 0x33);
const MUL    = (rd, rs1, rs2)      => R(0x01, rs2, rs1, 0x0, rd, 0x33);
const LW     = (rd, rs1, imm)      => I(imm, rs1, 0x2, rd, 0x03);
const SW     = (rs2, rs1, imm)     => S(imm, rs2, rs1, 0x2, 0x23);
const BEQ    = (rs1, rs2, off)     => B(off, rs2, rs1, 0x0);
const BNE    = (rs1, rs2, off)     => B(off, rs2, rs1, 0x1);
const BLT    = (rs1, rs2, off)     => B(off, rs2, rs1, 0x4);
const BGE    = (rs1, rs2, off)     => B(off, rs2, rs1, 0x5);
const JAL    = (rd, off)           => J(off, rd);
const JALR   = (rd, rs1, imm)      => I(imm, rs1, 0x0, rd, 0x67);
const EBREAK = ()                  => 0x00100073;

function emitHex(filename, words, pad = 64) {
  const lines = [];
  for (let i = 0; i < pad; i++) {
    const w = (i < words.length ? words[i] : 0) >>> 0;
    lines.push(w.toString(16).padStart(8, "0"));
  }
  const outPath = path.join(__dirname, filename);
  fs.writeFileSync(outPath, lines.join("\n") + "\n", "utf8");
  console.log(`Emitted ${filename}: ${words.length} instructions (padded to ${pad})`);
}

function assemble(ops) {
  const labels = new Map();
  let pc = 0;
  for (const op of ops) {
    if (typeof op === "string") {
      labels.set(op, pc);
    } else {
      pc += 4;
    }
  }
  const words = [];
  pc = 0;
  for (const op of ops) {
    if (typeof op === "string") continue;
    words.push(typeof op === "function" ? op(pc, labels) : op);
    pc += 4;
  }
  return words;
}

// 1. image_blend_256: a@0x1000, b@0x1800, out@0x2000 (256 words)
//    out[i] = (((a[i]*3) + (b[i]*5)) ^ (a[i] >>> 2)) + 42
const imgBlend = assemble([
  LUI(1, 1),          // x1 = 0x1000 (a)
  LUI(2, 2),          // x2 = 0x2000
  ADDI(2, 2, -2048),  // x2 = 0x1800 (b)
  LUI(3, 2),          // x3 = 0x2000 (out)
  ADDI(4, 1, 1024),   // x4 = 0x1400 (end_a)
  ADDI(5, 0, 3),      // x5 = 3
  ADDI(6, 0, 5),      // x6 = 5
  "loop",
  LW(7, 1, 0),        // a[i]
  LW(8, 2, 0),        // b[i]
  MUL(9, 7, 5),       // a*3
  MUL(10, 8, 6),      // b*5
  ADD(9, 9, 10),      // a*3 + b*5
  SRAI(11, 7, 2),     // a >>> 2
  XOR(9, 9, 11),      // ^ (a >>> 2)
  ADDI(9, 9, 42),     // + 42
  SW(9, 3, 0),        // out[i]
  ADDI(1, 1, 4),
  ADDI(2, 2, 4),
  ADDI(3, 3, 4),
  (pc, L) => BLT(1, 4, L.get("loop") - pc),
  EBREAK(),
]);
emitHex("rv32_image_blend_256.hex", imgBlend);

// 2. ai_dot_512: w@0x1000, x@0x2000, sum@0x3000 (512 words)
const aiDot = assemble([
  LUI(1, 1),          // x1 = 0x1000 (w)
  LUI(2, 2),          // x2 = 0x2000 (x)
  LUI(3, 2),          // x3 = 0x2000
  ADDI(3, 3, -2048),  // x3 = 0x1800 (end_w = 0x1000 + 512*4)
  ADDI(4, 0, 0),      // x4 = sum = 0
  "loop",
  LW(5, 1, 0),        // w[i]
  LW(6, 2, 0),        // x[i]
  MUL(7, 5, 6),       // w[i] * x[i]
  ADD(4, 4, 7),       // sum += w[i] * x[i]
  ADDI(1, 1, 4),
  ADDI(2, 2, 4),
  (pc, L) => BLT(1, 3, L.get("loop") - pc),
  LUI(8, 3),          // x8 = 0x3000
  SW(4, 8, 0),        // [0x3000] = sum
  EBREAK(),
]);
emitHex("rv32_ai_dot_512.hex", aiDot);

// 3. progc_recurrence_64: arr@0x1000, arr[i+1] = arr[i]*3 + 1 (64 iters, non-crystallizable)
const progC = assemble([
  LUI(1, 1),          // x1 = 0x1000
  ADDI(2, 1, 256),    // x2 = 0x1100 (64*4)
  ADDI(3, 0, 3),      // x3 = 3
  "loop",
  LW(4, 1, 0),        // arr[i]
  MUL(4, 4, 3),       // arr[i]*3
  ADDI(4, 4, 1),      // + 1
  SW(4, 1, 4),        // arr[i+1]
  ADDI(1, 1, 4),
  (pc, L) => BLT(1, 2, L.get("loop") - pc),
  EBREAK(),
]);
emitHex("rv32_progc_recurrence_64.hex", progC);

// 4. func_branch_test: exact mirror of programs/func_branch_test.sasm -> outputs at 0x2000..0x2014
const funcBr = assemble([
  LUI(1, 2),          // x1 = 0x2000 (out)
  LUI(2, 1),          // x2 = 0x1000
  ADDI(2, 2, -241),   // x2 = 0x0F0F (4096 - 241 = 3855 = 0x0F0F)
  ADDI(3, 0, 255),    // x3 = 0x00FF
  AND(4, 2, 3),       // 0x000F
  OR(5, 2, 3),        // 0x0FFF
  SW(4, 1, 0),        // [0x2000] = 0x000F
  SW(5, 1, 4),        // [0x2004] = 0x0FFF
  ADDI(6, 0, -8),     // x6 = -8
  ADDI(7, 0, 2),      // x7 = 2
  SLT(8, 6, 7),       // 1
  SLL(9, 7, 7),       // 8
  SRA(10, 6, 7),      // -2 (0xFFFFFFFE)
  SW(8, 1, 8),        // [0x2008] = 1
  SW(9, 1, 12),       // [0x200C] = 8
  SW(10, 1, 16),      // [0x2010] = -2
  ADDI(11, 0, 10),    // x11 = 10
  (pc, L) => JAL(14, L.get("add_triple") - pc),
  (pc, L) => BEQ(11, 11, L.get("ok_beq") - pc),
  ADDI(11, 0, 999),
  "ok_beq",
  (pc, L) => BNE(11, 0, L.get("ok_bne") - pc),
  ADDI(11, 0, 888),
  "ok_bne",
  (pc, L) => BGE(11, 7, L.get("ok_bge") - pc),
  ADDI(11, 0, 777),
  "ok_bge",
  (pc, L) => JAL(14, L.get("add_triple") - pc),
  (pc, L) => JAL(0, L.get("store_done") - pc),
  "add_triple",
  ADDI(11, 11, 3),
  JALR(0, 14, 0),
  "store_done",
  SW(11, 1, 20),      // [0x2014] = 16
  EBREAK(),
]);
emitHex("rv32_func_branch_test.hex", funcBr);

// Unused helper reference silence check
void mask;
void SLLI;
