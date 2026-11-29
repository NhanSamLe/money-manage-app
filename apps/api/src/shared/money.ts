// Integer VND as bigint; wire format is a decimal string. Never Number/float.
export const MAX_VND = 9_000_000_000_000_000n;

export function parseMoney(input: string, opts: { positive: boolean }): bigint {
  if (!/^-?\d{1,16}$/.test(input)) throw new RangeError("INVALID_AMOUNT");
  const v = BigInt(input);
  if (v > MAX_VND || v < -MAX_VND || (opts.positive && v <= 0n)) throw new RangeError("INVALID_AMOUNT");
  return v;
}

/**
 * The one VND formatter of the API (owner's UI rule): "1.020.000 ₫", "-65.000 ₫". Never "20k", "1,5tr" or "đ".
 * Accepts the wire string, a bigint, or a number (rounded to whole đồng; non-finite becomes 0).
 */
export function formatVnd(v: bigint | number | string): string {
  let b: bigint;
  if (typeof v === "bigint") b = v;
  else if (typeof v === "string" && /^-?\d+$/.test(v.trim())) b = BigInt(v.trim());
  else {
    const n = Math.round(Number(v));
    b = BigInt(Number.isFinite(n) ? n : 0);
  }
  const neg = b < 0n;
  const s = (neg ? -b : b).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  return `${neg ? "-" : ""}${s} ₫`;
}

/** "+1.500.000 ₫" for amounts that need an explicit sign (money in / out). */
export function formatSignedVnd(v: bigint | number | string, sign: "+" | "-"): string {
  const s = formatVnd(v);
  return `${sign}${s.startsWith("-") ? s.slice(1) : s}`;
}
