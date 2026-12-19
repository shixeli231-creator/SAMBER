#!/usr/bin/env node
// SAMBER v0.5 Zero-Dependency Assembler
// Usage: node tools/samber_asm.mjs <input.sasm> <output.hex> [--pad 1024]
//
// Encodes all 21 SAMBER v0.5 instructions (32-bit fixed width):
//   [31:28] opcode | [27:24] rd | [23:20] rs1 | [19:16] rs2 | [15:0] imm16
//   0x0 HALT
//   0x1 LOAD  rd, rs1, imm         (or LOAD  rd, imm(rs1))
//   0x2 STORE rs1, rs2, imm        (or STORE rs2, imm(rs1))
//   0x3 ADD   rd, rs1, rs2
//   0x4 SUB   rd, rs1, rs2
//   0x5 MUL   rd, rs1, rs2
//   0x6 XOR   rd, rs1, rs2
//   0x7 ADDI  rd, rs1, imm
//   0x8 MULI  rd, rs1, imm
//   0x9 XORI  rd, rs1, imm
//   0xA SHRI  rd, rs1, imm
//   0xB SHLI  rd, rs1, imm
//   0xC BLT   rs1, rs2, label
//   0xD ALU_EXT: AND/OR/SLT/SLL/SRA rd, rs1, rs2  (imm16[3:0] = 0..4)
//   0xE BR_EXT:  BEQ/BNE/BGE rs1, rs2, label      (rd[2:0]    = 0..2)
//   0xF CTRL:    JMP label | CALL [rd,] label | RET [rs1] (imm16[15:14] = 00/01/10)
// Pseudo-ops:
//   NOP, MOV rd, rs1, LI rd, imm

import fs from 'node:fs';
import path from 'node:path';

const OP = {
  HALT: 0x0,
  LOAD: 0x1,
  STORE: 0x2,
  ADD: 0x3,
  SUB: 0x4,
  MUL: 0x5,
  XOR: 0x6,
  ADDI: 0x7,
  MULI: 0x8,
  XORI: 0x9,
  SHRI: 0xA,
  SHLI: 0xB,
  BLT: 0xC,
  ALU_EXT: 0xD,
  BR_EXT: 0xE,
  CTRL: 0xF,
};

const ALU_EXT_SUB = { AND: 0, OR: 1, SLT: 2, SLL: 3, SRA: 4 };
const BR_EXT_COND = { BEQ: 0, BNE: 1, BGE: 2 };

function parseReg(tok, lineNo) {
  const m = /^[rR](\d+)$/.exec(tok.trim());
  if (!m) throw new Error(`Line ${lineNo}: expected register (r0..r15), got "${tok}"`);
  const n = Number(m[1]);
  if (n < 0 || n > 15) throw new Error(`Line ${lineNo}: register out of range: "${tok}"`);
  return n;
}

function parseImm(tok, lineNo, signed16 = true) {
  const s = tok.trim();
  const val = /^-?0[xX][0-9a-fA-F]+$/.test(s)
    ? parseInt(s, 16)
    : /^-?\d+$/.test(s)
      ? parseInt(s, 10)
      : NaN;
  if (!Number.isInteger(val)) throw new Error(`Line ${lineNo}: invalid immediate "${tok}"`);
  if (signed16) {
    if (val < -32768 || val > 65535) {
      throw new Error(`Line ${lineNo}: immediate out of 16-bit range: ${val}`);
    }
  } else if (val < 0 || val > 0x3FFF) {
    throw new Error(`Line ${lineNo}: target address out of 14-bit range: ${val}`);
  }
  return val & 0xFFFF;
}

function encode(op, rd, rs1, rs2, imm16) {
  return (((op & 0xF) << 28) | ((rd & 0xF) << 24) | ((rs1 & 0xF) << 20) | ((rs2 & 0xF) << 16) | (imm16 & 0xFFFF)) >>> 0;
}

function stripComment(raw) {
  return raw.replace(/(\/\/|#|;).*$/, '').trim();
}

function splitOperands(rest) {
  return rest.length ? rest.split(',').map((s) => s.trim()).filter(Boolean) : [];
}

function resolveTarget(tok, labels, lineNo) {
  if (Object.prototype.hasOwnProperty.call(labels, tok)) {
    return labels[tok] & 0x3FFF;
  }
  return parseImm(tok, lineNo, false);
}

export function assemble(source) {
  const rawLines = source.split(/\r?\n/);
  const labels = {};
  const instrs = [];

  // Pass 1: collect labels & instructions
  for (let idx = 0; idx < rawLines.length; idx++) {
    const lineNo = idx + 1;
    let line = stripComment(rawLines[idx]);
    if (!line) continue;

    while (true) {
      const lm = /^([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(.*)$/.exec(line);
      if (!lm) break;
      const lbl = lm[1];
      if (Object.prototype.hasOwnProperty.call(labels, lbl)) {
        throw new Error(`Line ${lineNo}: duplicate label "${lbl}"`);
      }
      labels[lbl] = instrs.length;
      line = lm[2].trim();
      if (!line) break;
    }
    if (!line) continue;

    const mm = /^([A-Za-z]+)(?:\s+(.*))?$/.exec(line);
    if (!mm) throw new Error(`Line ${lineNo}: syntax error "${line}"`);
    instrs.push({ lineNo, mnem: mm[1].toUpperCase(), args: splitOperands(mm[2] || '') });
  }

  // Pass 2: encode words
  const words = [];
  for (const ins of instrs) {
    const { lineNo, mnem, args } = ins;
    let w;

    if (mnem === 'HALT') {
      w = encode(OP.HALT, 0, 0, 0, 0);
    } else if (mnem === 'NOP') {
      w = encode(OP.ADDI, 0, 0, 0, 0);
    } else if (mnem === 'MOV') {
      if (args.length !== 2) throw new Error(`Line ${lineNo}: MOV expects rd, rs1`);
      w = encode(OP.ADDI, parseReg(args[0], lineNo), parseReg(args[1], lineNo), 0, 0);
    } else if (mnem === 'LI') {
      if (args.length !== 2) throw new Error(`Line ${lineNo}: LI expects rd, imm`);
      w = encode(OP.ADDI, parseReg(args[0], lineNo), 0, 0, parseImm(args[1], lineNo));
    } else if (mnem === 'LOAD') {
      if (args.length === 2) {
        const bm = /^(-?(?:0[xX][0-9a-fA-F]+|\d+))\(([rR]\d+)\)$/.exec(args[1]);
        if (!bm) throw new Error(`Line ${lineNo}: invalid LOAD syntax "${args[1]}"`);
        w = encode(OP.LOAD, parseReg(args[0], lineNo), parseReg(bm[2], lineNo), 0, parseImm(bm[1], lineNo));
      } else if (args.length === 3) {
        w = encode(OP.LOAD, parseReg(args[0], lineNo), parseReg(args[1], lineNo), 0, parseImm(args[2], lineNo));
      } else {
        throw new Error(`Line ${lineNo}: LOAD expects rd, rs1, imm  OR  rd, imm(rs1)`);
      }
    } else if (mnem === 'STORE') {
      if (args.length === 2) {
        const bm = /^(-?(?:0[xX][0-9a-fA-F]+|\d+))\(([rR]\d+)\)$/.exec(args[1]);
        if (!bm) throw new Error(`Line ${lineNo}: invalid STORE syntax "${args[1]}"`);
        w = encode(OP.STORE, 0, parseReg(bm[2], lineNo), parseReg(args[0], lineNo), parseImm(bm[1], lineNo));
      } else if (args.length === 3) {
        w = encode(OP.STORE, 0, parseReg(args[0], lineNo), parseReg(args[1], lineNo), parseImm(args[2], lineNo));
      } else {
        throw new Error(`Line ${lineNo}: STORE expects rs1, rs2, imm  OR  rs2, imm(rs1)`);
      }
    } else if (mnem === 'ADD' || mnem === 'SUB' || mnem === 'MUL' || mnem === 'XOR') {
      if (args.length !== 3) throw new Error(`Line ${lineNo}: ${mnem} expects rd, rs1, rs2`);
      w = encode(OP[mnem], parseReg(args[0], lineNo), parseReg(args[1], lineNo), parseReg(args[2], lineNo), 0);
    } else if (Object.prototype.hasOwnProperty.call(ALU_EXT_SUB, mnem)) {
      if (args.length !== 3) throw new Error(`Line ${lineNo}: ${mnem} expects rd, rs1, rs2`);
      w = encode(OP.ALU_EXT, parseReg(args[0], lineNo), parseReg(args[1], lineNo), parseReg(args[2], lineNo), ALU_EXT_SUB[mnem]);
    } else if (mnem === 'ADDI' || mnem === 'MULI' || mnem === 'XORI' || mnem === 'SHRI' || mnem === 'SHLI') {
      if (args.length !== 3) throw new Error(`Line ${lineNo}: ${mnem} expects rd, rs1, imm`);
      w = encode(OP[mnem], parseReg(args[0], lineNo), parseReg(args[1], lineNo), 0, parseImm(args[2], lineNo));
    } else if (mnem === 'BLT') {
      if (args.length !== 3) throw new Error(`Line ${lineNo}: BLT expects rs1, rs2, label`);
      w = encode(OP.BLT, 0, parseReg(args[0], lineNo), parseReg(args[1], lineNo), resolveTarget(args[2], labels, lineNo));
    } else if (Object.prototype.hasOwnProperty.call(BR_EXT_COND, mnem)) {
      if (args.length !== 3) throw new Error(`Line ${lineNo}: ${mnem} expects rs1, rs2, label`);
      w = encode(OP.BR_EXT, BR_EXT_COND[mnem], parseReg(args[0], lineNo), parseReg(args[1], lineNo), resolveTarget(args[2], labels, lineNo));
    } else if (mnem === 'JMP') {
      if (args.length !== 1) throw new Error(`Line ${lineNo}: JMP expects label`);
      w = encode(OP.CTRL, 0, 0, 0, (0b00 << 14) | resolveTarget(args[0], labels, lineNo));
    } else if (mnem === 'CALL') {
      if (args.length === 1) {
        w = encode(OP.CTRL, 15, 0, 0, (0b01 << 14) | resolveTarget(args[0], labels, lineNo));
      } else if (args.length === 2) {
        w = encode(OP.CTRL, parseReg(args[0], lineNo), 0, 0, (0b01 << 14) | resolveTarget(args[1], labels, lineNo));
      } else {
        throw new Error(`Line ${lineNo}: CALL expects [rd,] label`);
      }
    } else if (mnem === 'RET') {
      const reg = args.length === 1 ? parseReg(args[0], lineNo) : 15;
      if (args.length > 1) throw new Error(`Line ${lineNo}: RET expects optional rs1`);
      w = encode(OP.CTRL, 0, reg, 0, (0b10 << 14));
    } else {
      throw new Error(`Line ${lineNo}: unknown mnemonic "${mnem}"`);
    }

    words.push(w);
  }

  return { words, labels };
}

// CLI execution when invoked directly
const isMain = process.argv[1] && path.resolve(process.argv[1]) === path.resolve(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1'));
if (isMain) {
  const args = process.argv.slice(2);
  if (args.length < 2) {
    console.error('Usage: node tools/samber_asm.mjs <input.sasm> <output.hex> [--pad N]');
    process.exit(1);
  }
  const inFile = args[0];
  const outFile = args[1];
  let pad = 0;
  const pi = args.indexOf('--pad');
  if (pi !== -1 && args[pi + 1]) pad = Number(args[pi + 1]);

  const src = fs.readFileSync(inFile, 'utf8');
  const { words } = assemble(src);
  if (pad > 0 && words.length > pad) {
    console.error(`Error: program length (${words.length}) exceeds --pad (${pad})`);
    process.exit(1);
  }
  const outLines = words.map((w) => w.toString(16).toUpperCase().padStart(8, '0'));
  while (outLines.length < pad) outLines.push('00000000');

  fs.mkdirSync(path.dirname(path.resolve(outFile)), { recursive: true });
  fs.writeFileSync(outFile, outLines.join('\n') + '\n', 'utf8');
  console.log(`Assembled ${inFile} -> ${outFile} (${words.length} instructions, padded to ${outLines.length})`);
}
