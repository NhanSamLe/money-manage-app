#!/usr/bin/env node
// Weekly review list: facts whose review_by is within 14 days (or past), and facts already past valid_until (the API
// hides those by itself). Prints a Markdown issue body to stdout, or nothing when there is nothing to review.
// Usage: node scripts/review.mjs [--today YYYY-MM-DD] [--days 14]

import fs from "node:fs";
import path from "node:path";
import { PKG, addDays, checkAll, readFactFiles, todayVn } from "./lib.mjs";

const arg = (name) => {
  const i = process.argv.indexOf(name);
  return i > 0 ? process.argv[i + 1] : undefined;
};
const today = arg("--today") ?? todayVn();
const days = Number(arg("--days") ?? 14);
const horizon = addDays(today, days);

const schema = JSON.parse(fs.readFileSync(path.join(PKG, "schema.json"), "utf8"));
const { facts, errors } = checkAll(readFactFiles(), schema);
if (errors.length) {
  console.error(`knowledge: ${errors.length} problem(s)\n${errors.map((e) => `  - ${e}`).join("\n")}`);
  process.exit(1);
}

const due = facts.filter((f) => f.review_by <= horizon).sort((a, b) => a.review_by.localeCompare(b.review_by) || a.id.localeCompare(b.id));
const expired = facts.filter((f) => f.valid_until && f.valid_until < today);
if (!due.length && !expired.length) process.exit(0);

const row = (f) => `| \`${f.id}\` | ${f.kind} | ${f.review_by} | ${f.valid_until ?? ""} | [${f.source.publisher}](${f.source.url}) | ${f.source.checked} |`;
const lines = [
  `Tự động từ workflow \`knowledge-review\` ngày ${today}. Mục có \`review_by\` trong ${days} ngày tới hoặc đã quá hạn.`,
  "",
  "Cách xử lý: mở nguồn, đối chiếu số liệu, sửa `packages/knowledge/facts/<domain>.json` (cập nhật `source.checked`, `review_by`),",
  "chạy `node packages/knowledge/scripts/build.mjs`, commit cả `dist/pack.json` và `apps/api/src/knowledge/pack.generated.ts`.",
  "Đường dây nóng (`kind: hotline`): gọi thử xác minh, rà soát 3 tháng/lần.",
  "",
];
if (due.length) {
  lines.push(`### Cần rà soát (${due.length})`, "", "| id | loại | review_by | valid_until | nguồn | đã kiểm |", "|---|---|---|---|---|---|", ...due.map(row), "");
}
if (expired.length) {
  lines.push(`### Đã hết hiệu lực, bot đang ẩn (${expired.length})`, "", "| id | loại | review_by | valid_until | nguồn | đã kiểm |", "|---|---|---|---|---|---|", ...expired.map(row), "");
}
process.stdout.write(`${lines.join("\n")}\n`);
