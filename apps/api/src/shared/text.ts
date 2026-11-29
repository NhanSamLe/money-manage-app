// Owner's UI rule: never join facts with "·"; one fact per line. Empty parts are dropped.

/** One fact per line: ["Đã ghi 50.000 ₫", null, "Chạm để xem"] -> "Đã ghi 50.000 ₫\nChạm để xem". */
export function facts(parts: ReadonlyArray<string | null | undefined | false>): string {
  return parts.filter((p): p is string => typeof p === "string" && p.trim().length > 0).join("\n");
}

/** When a single line is truly required (button labels, short titles): "A - B". */
export function inline(parts: ReadonlyArray<string | null | undefined | false>): string {
  return parts.filter((p): p is string => typeof p === "string" && p.trim().length > 0).join(" - ");
}

/** Vietnamese decimal: 12.5 -> "12,5", 7 -> "7", 1.234 (maxFrac 2) -> "1,23". Thousands use ".": 1234.5 -> "1.234,5". */
export function decimalVi(n: number, maxFrac = 1): string {
  if (!Number.isFinite(n)) return "0";
  const neg = n < 0;
  const [int, frac] = Math.abs(n).toFixed(maxFrac).split(".");
  const i = int!.replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  const f = (frac ?? "").replace(/0+$/, "");
  return `${neg ? "-" : ""}${i}${f ? `,${f}` : ""}`;
}
