#!/usr/bin/env node
// UI string guard (owner's mandatory UI rules, review UI-01/UI-02/NOTI-02/PLAN-01).
// Fails when a user-visible string literal contains:
//   - the middle dot "·" or a spaced bullet " • " used as a separator (one fact per line, or " - "),
//   - an abbreviated amount: "20k", "1,5tr", "${x}k" (always formatVnd: "1.020.000 ₫"),
//   - "đ" written after an amount ("535.000đ", "${x} đ"): the unit is " ₫".
// Scans string literals only (comments are ignored) in: Dart lib/ of both apps, API src/, Kotlin widget code,
// Android res/values*/strings.xml; and separators in website/ pages.
// A literal that must keep such text (e.g. an example of what the owner may type, "ăn trưa 65k") is allowed with a
// "ui-guard-allow" comment on the same line or the line above.
// Usage: node scripts/check-ui-strings.mjs   (exit 1 on any finding)

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const ALLOW = "ui-guard-allow";

const RULES = [
  { id: "middle-dot", re: /·/u, msg: 'separator "·": put one fact per line, or use " - "' },
  { id: "bullet-separator", re: / • /u, msg: 'separator " • ": put one fact per line, or use " - "' },
  { id: "money-abbreviation", re: /(?:\d|\})(?:[.,]\d+)?\s?(?:k|tr)(?![\p{L}\d_])/u, msg: 'abbreviated amount: use formatVnd ("1.020.000 ₫")' },
  { id: "money-unit-d", re: /(?:\d|\}|\$[A-Za-z_]\w*)\s?đ(?![\p{L}\d_])/u, msg: 'amount with "đ": use formatVnd ("1.020.000 ₫")' },
];
const SEPARATOR_RULES = RULES.slice(0, 2);

function walk(dir, exts, out = []) {
  if (!fs.existsSync(dir)) return out;
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (e.name.startsWith(".") || e.name === "node_modules" || e.name === "build") continue;
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p, exts, out);
    else if (exts.some((x) => e.name.endsWith(x))) out.push(p);
  }
  return out;
}

/**
 * String literals of a C-like source (Dart, TypeScript, Kotlin) with the line each starts on. Handles line and
 * block comments, '…', "…", `…` (TS), Dart/Kotlin triple quotes, Dart raw strings, and `${…}` interpolation (nested literals inside
 * an interpolation are reported on their own).
 */
export function literals(src, lang) {
  const out = [];
  let i = 0;
  let line = 1;
  const n = src.length;
  // Stack of open strings; each { quote, raw, start, line, text, depth } where depth counts braces of an
  // interpolation currently open inside it (0 = we are in the string text).
  const stack = [];
  const top = () => stack[stack.length - 1];
  const step = (k = 1) => {
    for (let j = 0; j < k; j++) if (src[i + j] === "\n") line++;
    i += k;
  };
  const openString = () => {
    let raw = false;
    if (lang === "dart" && src[i] === "r" && (src[i + 1] === "'" || src[i + 1] === '"')) {
      raw = true;
      step();
    }
    const triple = (lang === "dart" || lang === "kotlin") && src.startsWith(src[i].repeat(3), i) ? src[i].repeat(3) : null;
    const quote = triple ?? src[i];
    stack.push({ quote, raw, line, text: "", depth: 0 });
    step(quote.length);
  };
  while (i < n) {
    const t = top();
    const inCode = !t || t.depth > 0;
    if (inCode) {
      if (src.startsWith("//", i)) {
        while (i < n && src[i] !== "\n") step();
        continue;
      }
      if (src.startsWith("/*", i)) {
        const end = src.indexOf("*/", i + 2);
        step((end < 0 ? n : end + 2) - i);
        continue;
      }
      const c = src[i];
      if (c === "'" || c === '"' || (lang === "ts" && c === "`") || (lang === "dart" && c === "r" && (src[i + 1] === "'" || src[i + 1] === '"') && !/[\w$]/.test(src[i - 1] ?? ""))) {
        if (lang === "kotlin" && c === "'") {
          // Kotlin char literal: skip it.
          const end = src.indexOf("'", i + (src[i + 1] === "\\" ? 3 : 2));
          step((end < 0 ? n : end + 1) - i);
          continue;
        }
        openString();
        continue;
      }
      if (t) {
        // Interpolation code stays in the parent's text so "${x}k" / "${x}đ" are still caught.
        if (c === "{") t.depth++;
        if (c === "}") t.depth--;
        t.text += c;
      }
      step();
      continue;
    }
    // Inside string text.
    if (!t.raw && src[i] === "\\") {
      t.text += src.slice(i, i + 2);
      step(2);
      continue;
    }
    if (src.startsWith(t.quote, i)) {
      stack.pop();
      out.push({ line: t.line, text: t.text });
      const parent = top();
      if (parent) parent.text += "\u0000"; // nested literal: the parent sees a placeholder
      step(t.quote.length);
      continue;
    }
    if (!t.raw && src[i] === "$" && src[i + 1] === "{") {
      t.text += "${";
      t.depth = 1;
      step(2);
      continue;
    }
    if (t.quote.length === 1 && t.quote !== "`" && src[i] === "\n") {
      // Unterminated single-line string: give up on it (keeps the scanner in sync on odd code).
      stack.pop();
      out.push({ line: t.line, text: t.text });
      step();
      continue;
    }
    t.text += src[i];
    step();
  }
  return out;
}

function allowed(lines, lineNo) {
  return (lines[lineNo - 1] ?? "").includes(ALLOW) || (lines[lineNo - 2] ?? "").includes(ALLOW);
}

const findings = [];
function report(file, line, rule, text) {
  findings.push(`${path.relative(ROOT, file).replace(/\\/g, "/")}:${line}: ${rule.msg}\n    ${text.trim().slice(0, 140)}`);
}

function scanCode(file, lang) {
  const src = fs.readFileSync(file, "utf8");
  const lines = src.split("\n");
  for (const lit of literals(src, lang)) {
    // Interpolations ("${…}") stay in the text so "${x}k" is caught; a nested literal is a \u0000 placeholder.
    for (const rule of RULES) {
      if (rule.re.test(lit.text) && !allowed(lines, lit.line)) report(file, lit.line, rule, lit.text);
    }
  }
}

function scanXml(file) {
  const src = fs.readFileSync(file, "utf8");
  const lines = src.split("\n");
  const re = /<string\b[^>]*>([\s\S]*?)<\/string>/g;
  for (let m; (m = re.exec(src)); ) {
    const line = src.slice(0, m.index).split("\n").length;
    for (const rule of RULES) if (rule.re.test(m[1]) && !allowed(lines, line)) report(file, line, rule, m[1]);
  }
}

function scanPage(file) {
  const src = fs.readFileSync(file, "utf8");
  const lines = src.split("\n");
  lines.forEach((l, k) => {
    for (const rule of SEPARATOR_RULES) if (rule.re.test(l) && !allowed(lines, k + 1)) report(file, k + 1, rule, l);
  });
}

function main() {
  const r = (p) => path.join(ROOT, p);
  for (const f of [...walk(r("apps/android/lib"), [".dart"]), ...walk(r("apps/lima/lib"), [".dart"])]) scanCode(f, "dart");
  for (const f of walk(r("apps/api/src"), [".ts"])) scanCode(f, "ts");
  for (const f of walk(r("apps/android/android/app/src/main/kotlin"), [".kt"])) scanCode(f, "kotlin");
  const res = r("apps/android/android/app/src/main/res");
  if (fs.existsSync(res)) {
    for (const d of fs.readdirSync(res).filter((d) => d.startsWith("values"))) {
      for (const f of walk(path.join(res, d), [".xml"])) scanXml(f);
    }
  }
  for (const f of walk(r("website"), [".html", ".js"])) scanPage(f);

  if (findings.length) {
    console.error(`UI string guard: ${findings.length} finding(s)\n`);
    for (const f of findings) console.error(f);
    console.error(`\nFix the text (see docs/review/product-review-2026-11-29.md UI-01/UI-02), or mark a deliberate example with a "${ALLOW}" comment.`);
    process.exit(1);
  }
  console.log("UI string guard: ok");
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) main();
