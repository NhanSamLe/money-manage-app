// Vietnamese lunar calendar (Âm lịch) and public holidays, computed locally (no network).
// Algorithm: Hồ Ngọc Đức's widely used astronomical conversion (new moons and sun longitude after Jean Meeus,
// "Astronomical Algorithms"), evaluated at UTC+7. The same algorithm is mirrored in the LiMa app
// (apps/lima/lib/integrations/lunar.dart); both are tested against known Tết dates.

const TZ = 7;

function jdFromDate(dd: number, mm: number, yy: number): number {
  const a = Math.floor((14 - mm) / 12);
  const y = yy + 4800 - a;
  const m = mm + 12 * a - 3;
  let jd = dd + Math.floor((153 * m + 2) / 5) + 365 * y + Math.floor(y / 4) - Math.floor(y / 100) + Math.floor(y / 400) - 32045;
  if (jd < 2299161) jd = dd + Math.floor((153 * m + 2) / 5) + 365 * y + Math.floor(y / 4) - 32083;
  return jd;
}

function jdToDate(jd: number): [number, number, number] {
  let a: number;
  let b: number;
  let c: number;
  if (jd > 2299160) {
    a = jd + 32044;
    b = Math.floor((4 * a + 3) / 146097);
    c = a - Math.floor((b * 146097) / 4);
  } else {
    b = 0;
    c = jd + 32082;
  }
  const d = Math.floor((4 * c + 3) / 1461);
  const e = c - Math.floor((1461 * d) / 4);
  const m = Math.floor((5 * e + 2) / 153);
  const day = e - Math.floor((153 * m + 2) / 5) + 1;
  const month = m + 3 - 12 * Math.floor(m / 10);
  const year = b * 100 + d - 4800 + Math.floor(m / 10);
  return [day, month, year];
}

function newMoon(k: number): number {
  const T = k / 1236.85;
  const T2 = T * T;
  const T3 = T2 * T;
  const dr = Math.PI / 180;
  let Jd1 = 2415020.75933 + 29.53058868 * k + 0.0001178 * T2 - 0.000000155 * T3;
  Jd1 += 0.00033 * Math.sin((166.56 + 132.87 * T - 0.009173 * T2) * dr);
  const M = 359.2242 + 29.10535608 * k - 0.0000333 * T2 - 0.00000347 * T3;
  const Mpr = 306.0253 + 385.81691806 * k + 0.0107306 * T2 + 0.00001236 * T3;
  const F = 21.2964 + 390.67050646 * k - 0.0016528 * T2 - 0.00000239 * T3;
  let C1 = (0.1734 - 0.000393 * T) * Math.sin(M * dr) + 0.0021 * Math.sin(2 * dr * M);
  C1 = C1 - 0.4068 * Math.sin(Mpr * dr) + 0.0161 * Math.sin(dr * 2 * Mpr);
  C1 = C1 - 0.0004 * Math.sin(dr * 3 * Mpr);
  C1 = C1 + 0.0104 * Math.sin(dr * 2 * F) - 0.0051 * Math.sin(dr * (M + Mpr));
  C1 = C1 - 0.0074 * Math.sin(dr * (M - Mpr)) + 0.0004 * Math.sin(dr * (2 * F + M));
  C1 = C1 - 0.0004 * Math.sin(dr * (2 * F - M)) - 0.0006 * Math.sin(dr * (2 * F + Mpr));
  C1 = C1 + 0.001 * Math.sin(dr * (2 * F - Mpr)) + 0.0005 * Math.sin(dr * (2 * Mpr + M));
  const deltat = T < -11 ? 0.001 + 0.000839 * T + 0.0002261 * T2 - 0.00000845 * T3 - 0.000000081 * T * T3 : -0.000278 + 0.000265 * T + 0.000262 * T2;
  return Jd1 + C1 - deltat;
}

function sunLongitude(jdn: number): number {
  const T = (jdn - 2451545.0) / 36525;
  const T2 = T * T;
  const dr = Math.PI / 180;
  const M = 357.5291 + 35999.0503 * T - 0.0001559 * T2 - 0.00000048 * T * T2;
  const L0 = 280.46645 + 36000.76983 * T + 0.0003032 * T2;
  let DL = (1.9146 - 0.004817 * T - 0.000014 * T2) * Math.sin(dr * M);
  DL = DL + (0.019993 - 0.000101 * T) * Math.sin(dr * 2 * M) + 0.00029 * Math.sin(dr * 3 * M);
  let L = (L0 + DL) * dr;
  L = L - Math.PI * 2 * Math.floor(L / (Math.PI * 2));
  return L;
}

const newMoonDay = (k: number) => Math.floor(newMoon(k) + 0.5 + TZ / 24);
const sunLongitudeSector = (jdn: number) => Math.floor((sunLongitude(jdn - 0.5 - TZ / 24) / Math.PI) * 6);

function lunarMonth11(yy: number): number {
  const off = jdFromDate(31, 12, yy) - 2415021;
  const k = Math.floor(off / 29.530588853);
  let nm = newMoonDay(k);
  if (sunLongitudeSector(nm) >= 9) nm = newMoonDay(k - 1);
  return nm;
}

function leapMonthOffset(a11: number): number {
  const k = Math.floor((a11 - 2415021.076998695) / 29.530588853 + 0.5);
  let last: number;
  let i = 1;
  let arc = sunLongitudeSector(newMoonDay(k + i));
  do {
    last = arc;
    i++;
    arc = sunLongitudeSector(newMoonDay(k + i));
  } while (arc !== last && i < 14);
  return i - 1;
}

export interface LunarDate {
  day: number;
  month: number;
  year: number;
  leap: boolean;
}

export function solarToLunar(dd: number, mm: number, yy: number): LunarDate {
  const dayNumber = jdFromDate(dd, mm, yy);
  const k = Math.floor((dayNumber - 2415021.076998695) / 29.530588853);
  let monthStart = newMoonDay(k + 1);
  if (monthStart > dayNumber) monthStart = newMoonDay(k);
  let a11 = lunarMonth11(yy);
  let b11 = a11;
  let lunarYear: number;
  if (a11 >= monthStart) {
    lunarYear = yy;
    a11 = lunarMonth11(yy - 1);
  } else {
    lunarYear = yy + 1;
    b11 = lunarMonth11(yy + 1);
  }
  const lunarDay = dayNumber - monthStart + 1;
  const diff = Math.floor((monthStart - a11) / 29);
  let leap = false;
  let lunarMonth = diff + 11;
  if (b11 - a11 > 365) {
    const leapDiff = leapMonthOffset(a11);
    if (diff >= leapDiff) {
      lunarMonth = diff + 10;
      if (diff === leapDiff) leap = true;
    }
  }
  if (lunarMonth > 12) lunarMonth -= 12;
  if (lunarMonth >= 11 && diff < 4) lunarYear -= 1;
  return { day: lunarDay, month: lunarMonth, year: lunarYear, leap };
}

export function lunarToSolar(lunarDay: number, lunarMonth: number, lunarYear: number, leap = false): [number, number, number] | null {
  let a11: number;
  let b11: number;
  if (lunarMonth < 11) {
    a11 = lunarMonth11(lunarYear - 1);
    b11 = lunarMonth11(lunarYear);
  } else {
    a11 = lunarMonth11(lunarYear);
    b11 = lunarMonth11(lunarYear + 1);
  }
  const k = Math.floor(0.5 + (a11 - 2415021.076998695) / 29.530588853);
  let off = lunarMonth - 11;
  if (off < 0) off += 12;
  if (b11 - a11 > 365) {
    const leapOff = leapMonthOffset(a11);
    let leapMonth = leapOff - 2;
    if (leapMonth < 0) leapMonth += 12;
    if (leap && lunarMonth !== leapMonth) return null;
    if (leap || off >= leapOff) off += 1;
  } else if (leap) {
    return null;
  }
  const monthStart = newMoonDay(k + off);
  return jdToDate(monthStart + lunarDay - 1);
}

export interface Holiday {
  date: string; // YYYY-MM-DD (solar)
  name: string;
  kind: "PUBLIC" | "LUNAR_TRADITION" | "LUNAR_MONTHLY";
  dayOff: boolean;
}

const iso = (d: number, m: number, y: number) => `${y}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;

/** Holidays + rằm / mùng 1 between two solar dates (inclusive, at most ~2 years). */
export function holidaysBetween(fromIso: string, toIso: string): Holiday[] {
  const from = Date.parse(`${fromIso}T00:00:00Z`);
  const to = Date.parse(`${toIso}T00:00:00Z`);
  if (!(to >= from) || to - from > 800 * 86_400_000) return [];
  const out: Holiday[] = [];
  const add = (h: Holiday) => {
    const t = Date.parse(`${h.date}T00:00:00Z`);
    if (t >= from && t <= to) out.push(h);
  };
  const y0 = new Date(from).getUTCFullYear();
  const y1 = new Date(to).getUTCFullYear();
  for (let y = y0 - 1; y <= y1 + 1; y++) {
    add({ date: iso(1, 1, y), name: "Tết Dương lịch", kind: "PUBLIC", dayOff: true });
    add({ date: iso(30, 4, y), name: "Ngày Giải phóng miền Nam", kind: "PUBLIC", dayOff: true });
    add({ date: iso(1, 5, y), name: "Ngày Quốc tế Lao động", kind: "PUBLIC", dayOff: true });
    add({ date: iso(2, 9, y), name: "Quốc khánh", kind: "PUBLIC", dayOff: true });
    const tet = lunarToSolar(1, 1, y);
    if (tet) {
      const tetMs = Date.UTC(tet[2], tet[1] - 1, tet[0]);
      const eve = new Date(tetMs - 86_400_000);
      add({ date: iso(eve.getUTCDate(), eve.getUTCMonth() + 1, eve.getUTCFullYear()), name: "Giao thừa", kind: "LUNAR_TRADITION", dayOff: true });
      for (let i = 0; i < 3; i++) {
        const d = new Date(tetMs + i * 86_400_000);
        add({ date: iso(d.getUTCDate(), d.getUTCMonth() + 1, d.getUTCFullYear()), name: `Mùng ${i + 1} Tết`, kind: "LUNAR_TRADITION", dayOff: true });
      }
    }
    const lunarFixed: [number, number, string, boolean][] = [
      [10, 3, "Giỗ Tổ Hùng Vương", true],
      [15, 1, "Rằm tháng Giêng", false],
      [15, 7, "Rằm tháng Bảy (Vu Lan)", false],
      [15, 8, "Tết Trung thu", false],
      [23, 12, "Ông Công ông Táo", false],
      [5, 5, "Tết Đoan ngọ", false],
    ];
    for (const [d, m, name, off] of lunarFixed) {
      const s = lunarToSolar(d, m, y);
      if (s) add({ date: iso(s[0], s[1], s[2]), name, kind: off ? "PUBLIC" : "LUNAR_TRADITION", dayOff: off });
    }
  }
  // Monthly rằm / mùng 1 (skipping those already named above).
  const named = new Set(out.map((h) => h.date));
  for (let t = from; t <= to; t += 86_400_000) {
    const d = new Date(t);
    const l = solarToLunar(d.getUTCDate(), d.getUTCMonth() + 1, d.getUTCFullYear());
    if (l.day !== 1 && l.day !== 15) continue;
    const date = iso(d.getUTCDate(), d.getUTCMonth() + 1, d.getUTCFullYear());
    if (named.has(date)) continue;
    out.push({ date, name: l.day === 1 ? `Mùng 1 tháng ${l.month}${l.leap ? " nhuận" : ""}` : `Rằm tháng ${l.month}${l.leap ? " nhuận" : ""}`, kind: "LUNAR_MONTHLY", dayOff: false });
  }
  return out.sort((a, b) => a.date.localeCompare(b.date) || a.name.localeCompare(b.name));
}
