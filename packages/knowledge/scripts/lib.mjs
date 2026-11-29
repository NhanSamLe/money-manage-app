// Shared helpers of the knowledge pack scripts (no dependencies: runs on plain Node 22 in CI).
// The tokenizer MUST stay identical to apps/api/src/modules/knowledge/tokenize.ts (a unit test in the API rebuilds the
// index with the TS tokenizer and compares it with the generated one).

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const PKG = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const ROOT = path.resolve(PKG, "..", "..");

/** Lowercase, no Vietnamese diacritics, đ -> d, a-z0-9 words separated by one space (same as normalizeKey in the API). */
export function fold(s) {
  return String(s ?? "")
    .normalize("NFD")
    .replace(/\p{M}/gu, "")
    .replace(/[đĐ]/g, "d")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, " ")
    .trim();
}

/** Function words that carry no topic (folded). Only words whose folded form cannot collide with a content word: "dang" (đang/đăng kiểm), "toi" (tôi/tối), "the" (thể/thẻ), "lai" (lại/lãi) stay indexed. */
export const STOP = new Set(
  "la va cua cac mot nhung trong nay se hoac neu nao gi ai minh oi nhe nha vay sao khong duoc cung".split(" "),
);

/** Index terms of a text: unigrams (not stop words) + bigrams of adjacent non-stop words ("thay_nhot"). */
export function terms(text) {
  const words = fold(text).split(" ").filter(Boolean);
  const out = [];
  for (let i = 0; i < words.length; i++) {
    const w = words[i];
    if (STOP.has(w)) continue;
    out.push(w);
    const n = words[i + 1];
    if (n && !STOP.has(n)) out.push(`${w}_${n}`);
  }
  return out;
}

/** Field weights: tags count 3x, title 2x, text and the owner note 1x. */
export const FIELD_WEIGHTS = { tags: 3, title_vi: 2, text_vi: 1, note_vi: 1 };

export function docTerms(f) {
  const tf = new Map();
  const add = (text, w) => {
    for (const t of terms(text)) tf.set(t, (tf.get(t) ?? 0) + w);
  };
  for (const tag of f.tags ?? []) add(tag, FIELD_WEIGHTS.tags);
  add(f.title_vi, FIELD_WEIGHTS.title_vi);
  add(f.text_vi, FIELD_WEIGHTS.text_vi);
  if (f.note_vi) add(f.note_vi, FIELD_WEIGHTS.note_vi);
  return tf;
}

export function readFactFiles() {
  const dir = path.join(PKG, "facts");
  return fs
    .readdirSync(dir)
    .filter((f) => f.endsWith(".json"))
    .sort()
    .map((name) => ({ name, file: path.join(dir, name), json: JSON.parse(fs.readFileSync(path.join(dir, name), "utf8")) }));
}

// ------------------------------------------------------------------ minimal JSON Schema validator (the subset schema.json uses)
function resolveRef(root, ref) {
  if (!ref.startsWith("#/")) throw new Error(`unsupported $ref ${ref}`);
  return ref
    .slice(2)
    .split("/")
    .reduce((o, k) => o[k], root);
}
function typeOf(v) {
  if (v === null) return "null";
  if (Array.isArray(v)) return "array";
  if (Number.isInteger(v)) return "integer";
  return typeof v;
}
function isDate(s) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(s)) return false;
  const d = new Date(`${s}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().startsWith(s);
}

export function validate(schema, value, root = schema, at = "$") {
  const errs = [];
  if (schema.$ref) return validate(resolveRef(root, schema.$ref), value, root, at);
  const t = typeOf(value);
  if (schema.type) {
    const types = Array.isArray(schema.type) ? schema.type : [schema.type];
    const okType = types.some((x) => x === t || (x === "number" && t === "integer"));
    if (!okType) return [`${at}: expected ${types.join("|")}, got ${t}`];
  }
  if (schema.enum && !schema.enum.includes(value)) errs.push(`${at}: ${JSON.stringify(value)} not in enum`);
  if (t === "string") {
    if (schema.minLength !== undefined && value.length < schema.minLength) errs.push(`${at}: shorter than ${schema.minLength}`);
    if (schema.maxLength !== undefined && value.length > schema.maxLength) errs.push(`${at}: longer than ${schema.maxLength}`);
    if (schema.pattern && !new RegExp(schema.pattern, "u").test(value)) errs.push(`${at}: does not match ${schema.pattern}`);
    if (schema.format === "date" && !isDate(value)) errs.push(`${at}: not a real date`);
  }
  if (t === "array") {
    if (schema.minItems !== undefined && value.length < schema.minItems) errs.push(`${at}: fewer than ${schema.minItems} items`);
    if (schema.maxItems !== undefined && value.length > schema.maxItems) errs.push(`${at}: more than ${schema.maxItems} items`);
    if (schema.items) value.forEach((v, i) => errs.push(...validate(schema.items, v, root, `${at}[${i}]`)));
  }
  if (t === "object") {
    for (const k of schema.required ?? []) if (!(k in value)) errs.push(`${at}: missing ${k}`);
    const props = schema.properties ?? {};
    for (const [k, v] of Object.entries(value)) {
      if (props[k]) errs.push(...validate(props[k], v, root, `${at}.${k}`));
      else if (schema.additionalProperties === false) errs.push(`${at}: unknown field ${k}`);
    }
  }
  return errs;
}

/** Schema + cross-field rules for every file. Returns { facts, errors }. */
export function checkAll(files, schema) {
  const errors = [];
  const facts = [];
  const ids = new Map();
  for (const { name, json } of files) {
    errors.push(...validate(schema, json).map((e) => `${name}: ${e}`));
    if (!json || !Array.isArray(json.facts)) continue;
    if (`${json.domain}.json` !== name) errors.push(`${name}: file name must be <domain>.json`);
    for (const f of json.facts) {
      const where = `${name}: ${f?.id ?? "?"}`;
      if (!f || typeof f !== "object") continue;
      if (f.domain !== json.domain) errors.push(`${where}: domain ${f.domain} != file domain ${json.domain}`);
      if (ids.has(f.id)) errors.push(`${where}: duplicate id (also in ${ids.get(f.id)})`);
      ids.set(f.id, name);
      if (f.confidence !== "high" && !(typeof f.confidence_note === "string" && f.confidence_note.trim())) errors.push(`${where}: confidence_note is required when confidence is not high`);
      if (f.source?.checked && f.review_by && f.review_by < f.source.checked) errors.push(`${where}: review_by is before source.checked`);
      if (f.valid_from && f.valid_until && f.valid_until < f.valid_from) errors.push(`${where}: valid_until is before valid_from`);
      if (f.kind === "hotline" && !(f.numbers && typeof f.numbers.phone === "string" && /^\d{3,12}$/.test(f.numbers.phone))) errors.push(`${where}: hotline needs numbers.phone (digits only)`);
      if (f.kind === "hotline" && f.review_by && f.source?.checked && monthsBetween(f.source.checked, f.review_by) > 3.1) errors.push(`${where}: hotlines are reviewed at least every 3 months`);
      if (/\b(?:aff|affiliate|utm_|ref=|clickid|accesstrade|shopee\.vn\/universal-link)\b/i.test(f.source?.url ?? "")) errors.push(`${where}: affiliate / tracking links are not allowed`);
      facts.push(f);
    }
  }
  return { facts, errors };
}

function monthsBetween(a, b) {
  return (Date.parse(`${b}T00:00:00Z`) - Date.parse(`${a}T00:00:00Z`)) / (30.44 * 86_400_000);
}

export function todayVn(now = new Date()) {
  return new Date(now.getTime() + 7 * 3_600_000).toISOString().slice(0, 10);
}
export function addDays(date, n) {
  return new Date(Date.parse(`${date}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);
}
