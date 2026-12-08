// QA mermaid syntax anchor — runs the REAL parser (mermaid.parse) on a diagram text file.
// Usage: node mermaid-parse.mjs <input-diagram.txt> <result.json> [moduleOverride]
// Result JSON (written to <result.json>, also logged to stdout):
//   { ok: true,  diagramType, module }                    — parses cleanly
//   { ok: false, error, module }                          — parser rejects the diagram
//   { ok: null,  skipped: true, reason }                  — mermaid module not resolvable (caller records SKIP)
// Module resolution order: 3rd-arg override > MERMAID_MODULE env > DSH checkout default.
// mermaid 11.17.2 parse() needs no DOM (verified headless; negative controls bite on
// broken input — alt without end / garbage arrow lines).
import { readFileSync, writeFileSync } from 'node:fs';

const [, , inPath, outPath, modOverride] = process.argv;
if (!inPath || !outPath) {
  console.error('usage: node mermaid-parse.mjs <input.txt> <result.json> [moduleOverride]');
  process.exit(2);
}

const candidates = [];
if (modOverride) candidates.push(modOverride);
if (process.env.MERMAID_MODULE) candidates.push(process.env.MERMAID_MODULE);
candidates.push('file:///D:/YaphetHayate/projects/dsh/deepseek-harness-master/node_modules/mermaid/dist/mermaid.core.mjs');

const text = readFileSync(inPath, 'utf8');
let mermaid = null;
let used = null;
for (const c of candidates) {
  try {
    const m = await import(c);
    const cand = m.default ?? m;
    if (typeof cand.parse === 'function') { mermaid = cand; used = c; break; }
  } catch { /* try next candidate */ }
}

let result;
if (!mermaid) {
  result = { ok: null, skipped: true, reason: 'mermaid module not resolvable (' + candidates.length + ' candidates tried)' };
} else {
  try {
    const r = await mermaid.parse(text);
    result = { ok: true, diagramType: (r && r.diagramType) || null, module: used };
  } catch (e) {
    const msg = String((e && e.message) || e).split('\n').slice(0, 4).join(' | ');
    result = { ok: false, error: msg, module: used };
  }
}
writeFileSync(outPath, JSON.stringify(result), 'utf8');
console.log(JSON.stringify(result));
