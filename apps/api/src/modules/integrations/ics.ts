// iCalendar (RFC 5545) import/export for LiMa, without OAuth.
// Import: the owner's secret iCal address (Google Calendar "Địa chỉ bí mật ở định dạng iCal") is fetched by the Worker.
// Security (D-031): https only, allowlisted hosts (+ hosts the owner explicitly confirmed), no IP literals or private
// names, no credentials/ports, manual redirects re-validated (max 2), 10 s timeout, 2 MB cap. ICS text is untrusted
// data: it is only parsed into events, never sent to the AI or used to trigger actions.

export const ICS_DEFAULT_HOSTS = ["calendar.google.com", "www.google.com", "outlook.office365.com", "outlook.live.com", "p.calendar.yahoo.com"];
export const ICS_MAX_BYTES = 2 * 1024 * 1024;

export class IcsUrlError extends Error {}

function isPrivateHost(host: string): boolean {
  const h = host.toLowerCase().replace(/^\[|\]$/g, "");
  if (h === "localhost" || h.endsWith(".localhost") || h.endsWith(".local") || h.endsWith(".internal") || h.endsWith(".lan")) return true;
  // Any IP literal (v4 or v6) is refused outright: legitimate calendar hosts use names.
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(h) || h.includes(":")) return true;
  if (/^\d+$/.test(h) || /^0x[0-9a-f]+$/i.test(h)) return true; // decimal / hex encoded IPv4
  return false;
}

/** Validates an iCal URL. `extraHosts` = hosts the owner explicitly confirmed. Returns the normalized URL. */
export function validateIcsUrl(raw: string, extraHosts: string[] = []): URL {
  let u: URL;
  try {
    u = new URL(raw.trim().replace(/^webcal:\/\//i, "https://"));
  } catch {
    throw new IcsUrlError("INVALID_URL");
  }
  if (u.protocol !== "https:") throw new IcsUrlError("HTTPS_ONLY");
  if (u.username || u.password) throw new IcsUrlError("CREDENTIALS_NOT_ALLOWED");
  if (u.port && u.port !== "443") throw new IcsUrlError("PORT_NOT_ALLOWED");
  const host = u.hostname.toLowerCase();
  if (isPrivateHost(host)) throw new IcsUrlError("PRIVATE_HOST");
  const allowed = [...ICS_DEFAULT_HOSTS, ...extraHosts.map((h) => h.toLowerCase())];
  if (!allowed.includes(host)) throw new IcsUrlError("HOST_NOT_ALLOWED");
  if (host === "www.google.com" && !u.pathname.startsWith("/calendar/ical/")) throw new IcsUrlError("HOST_NOT_ALLOWED");
  u.hash = "";
  return u;
}

export type FetchLike = (url: string, init: RequestInit) => Promise<Response>;

/** Fetches an ICS feed with SSRF guards (every redirect target re-validated). */
export async function fetchIcs(url: string, extraHosts: string[], fetcher: FetchLike = (u, i) => fetch(u, i)): Promise<string> {
  let target = validateIcsUrl(url, extraHosts).toString();
  for (let hop = 0; hop < 3; hop++) {
    const res = await fetcher(target, { redirect: "manual", signal: AbortSignal.timeout(10_000), headers: { accept: "text/calendar" } });
    if (res.status >= 300 && res.status < 400) {
      const loc = res.headers.get("location");
      if (!loc || hop === 2) throw new IcsUrlError("TOO_MANY_REDIRECTS");
      target = validateIcsUrl(new URL(loc, target).toString(), extraHosts).toString();
      continue;
    }
    if (!res.ok) throw new IcsUrlError(`HTTP_${res.status}`);
    const len = Number(res.headers.get("content-length") ?? "0");
    if (len > ICS_MAX_BYTES) throw new IcsUrlError("TOO_LARGE");
    const body = await res.text();
    if (body.length > ICS_MAX_BYTES) throw new IcsUrlError("TOO_LARGE");
    if (!body.includes("BEGIN:VCALENDAR")) throw new IcsUrlError("NOT_ICS");
    return body;
  }
  throw new IcsUrlError("TOO_MANY_REDIRECTS");
}

// ---------------------------------------------------------------- parsing
export interface IcsEvent {
  uid: string;
  title: string;
  location: string | null;
  start: Date;
  end: Date | null;
  allDay: boolean;
  rrule: string | null;
  exdates: number[];
  recurrenceId: number | null;
  status: string | null;
}

function unfold(text: string): string[] {
  return text.replace(/\r\n/g, "\n").replace(/\n[ \t]/g, "").split("\n");
}

function unescapeText(v: string): string {
  return v.replace(/\\n/gi, " ").replace(/\\,/g, ",").replace(/\\;/g, ";").replace(/\\\\/g, "\\").trim();
}

/** Parses DTSTART-like values. TZID-qualified local times are treated as Asia/Ho_Chi_Minh unless the TZID is UTC. */
export function parseIcsDate(value: string, params: Record<string, string>): { date: Date; allDay: boolean } | null {
  const v = value.trim();
  if (params.VALUE === "DATE" || /^\d{8}$/.test(v)) {
    const m = /^(\d{4})(\d{2})(\d{2})$/.exec(v);
    if (!m) return null;
    return { date: new Date(Date.UTC(+m[1]!, +m[2]! - 1, +m[3]!) - 7 * 3_600_000), allDay: true };
  }
  const m = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})(Z?)$/.exec(v);
  if (!m) return null;
  const utc = Date.UTC(+m[1]!, +m[2]! - 1, +m[3]!, +m[4]!, +m[5]!, +m[6]!);
  if (m[7] === "Z" || /^(UTC|Etc\/UTC|GMT)$/i.test(params.TZID ?? "")) return { date: new Date(utc), allDay: false };
  // Floating or TZID local time: Vietnam has no DST; other zones are approximated as Vietnam time (documented).
  return { date: new Date(utc - 7 * 3_600_000), allDay: false };
}

export function parseIcs(text: string, maxEvents = 2000): IcsEvent[] {
  const out: IcsEvent[] = [];
  let cur: Partial<IcsEvent> & { exdates?: number[] } | null = null;
  for (const line of unfold(text)) {
    if (line === "BEGIN:VEVENT") {
      cur = { exdates: [], location: null, end: null, rrule: null, recurrenceId: null, status: null, allDay: false };
      continue;
    }
    if (line === "END:VEVENT") {
      if (cur && cur.uid && cur.start && out.length < maxEvents) {
        out.push({ uid: cur.uid, title: cur.title ?? "Sự kiện", location: cur.location ?? null, start: cur.start, end: cur.end ?? null, allDay: !!cur.allDay,
          rrule: cur.rrule ?? null, exdates: cur.exdates ?? [], recurrenceId: cur.recurrenceId ?? null, status: cur.status ?? null });
      }
      cur = null;
      continue;
    }
    if (!cur) continue;
    const idx = line.indexOf(":");
    if (idx < 0) continue;
    const head = line.slice(0, idx);
    const value = line.slice(idx + 1);
    const [name, ...rawParams] = head.split(";");
    const params: Record<string, string> = {};
    for (const p of rawParams) {
      const [k, v] = p.split("=");
      if (k && v) params[k.toUpperCase()] = v.replace(/^"|"$/g, "");
    }
    switch ((name ?? "").toUpperCase()) {
      case "UID": cur.uid = value.trim().slice(0, 300); break;
      case "SUMMARY": cur.title = unescapeText(value).slice(0, 120) || "Sự kiện"; break;
      case "LOCATION": cur.location = unescapeText(value).slice(0, 120) || null; break;
      case "STATUS": cur.status = value.trim().toUpperCase(); break;
      case "RRULE": cur.rrule = value.trim(); break;
      case "DTSTART": { const d = parseIcsDate(value, params); if (d) { cur.start = d.date; cur.allDay = d.allDay; } break; }
      case "DTEND": { const d = parseIcsDate(value, params); if (d) cur.end = d.date; break; }
      case "EXDATE": for (const v of value.split(",")) { const d = parseIcsDate(v, params); if (d) cur.exdates!.push(d.date.getTime()); } break;
      case "RECURRENCE-ID": { const d = parseIcsDate(value, params); if (d) cur.recurrenceId = d.date.getTime(); break; }
    }
  }
  return out;
}

// ---------------------------------------------------------------- RRULE expansion (subset used by calendars)
const DAY_CODES = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"];

export interface Occurrence {
  uid: string;
  title: string;
  location: string | null;
  start: Date;
  end: Date | null;
  allDay: boolean;
}

/** Expands events into concrete occurrences inside [from, to). Supports FREQ DAILY/WEEKLY/MONTHLY/YEARLY, INTERVAL,
 *  COUNT, UNTIL, BYDAY (weekly), EXDATE and RECURRENCE-ID overrides. Cancelled events are dropped. */
export function expandEvents(events: IcsEvent[], from: Date, to: Date, maxOccurrences = 3000): Occurrence[] {
  const overrides = new Map<string, Set<number>>();
  for (const e of events) if (e.recurrenceId !== null) {
    if (!overrides.has(e.uid)) overrides.set(e.uid, new Set());
    overrides.get(e.uid)!.add(e.recurrenceId);
  }
  const out: Occurrence[] = [];
  const push = (e: IcsEvent, start: Date) => {
    if (out.length >= maxOccurrences) return;
    const dur = e.end ? e.end.getTime() - e.start.getTime() : 0;
    const end = e.end ? new Date(start.getTime() + dur) : null;
    if (start < to && (end ?? start) >= from) out.push({ uid: e.uid, title: e.title, location: e.location, start, end, allDay: e.allDay });
  };
  for (const e of events) {
    if (e.status === "CANCELLED") continue;
    if (!e.rrule || e.recurrenceId !== null) { push(e, e.start); continue; }
    const rule: Record<string, string> = {};
    for (const part of e.rrule.split(";")) { const [k, v] = part.split("="); if (k && v) rule[k.toUpperCase()] = v; }
    const freq = rule.FREQ;
    const interval = Math.max(1, Math.min(366, parseInt(rule.INTERVAL ?? "1", 10) || 1));
    const count = rule.COUNT ? Math.min(5000, parseInt(rule.COUNT, 10)) : Infinity;
    const until = rule.UNTIL ? parseIcsDate(rule.UNTIL, {})?.date ?? null : null;
    const skip = new Set([...e.exdates, ...(overrides.get(e.uid) ?? [])]);
    const byday = (rule.BYDAY ?? "").split(",").map((d) => DAY_CODES.indexOf(d.replace(/^[+-]?\d+/, ""))).filter((d) => d >= 0);
    let n = 0;
    const accept = (d: Date): boolean => {
      if (until && d > until) return false;
      if (n >= count) return false;
      n++;
      if (!skip.has(d.getTime())) push(e, d);
      return true;
    };
    const DAY = 86_400_000;
    // Iterate in Vietnam-local day space (UTC+7, no DST) so weekly rules land on the right weekday.
    const local = (d: Date) => new Date(d.getTime() + 7 * 3_600_000);
    const fromLocal = (l: Date) => new Date(l.getTime() - 7 * 3_600_000);
    const s = local(e.start);
    for (let i = 0; i < 3000 && out.length < maxOccurrences; i++) {
      let periodOk = true;
      if (freq === "DAILY") {
        const d = fromLocal(new Date(s.getTime() + i * interval * DAY));
        if (d >= to) break;
        periodOk = accept(d);
      } else if (freq === "WEEKLY") {
        const weekStart = new Date(s.getTime() - s.getUTCDay() * DAY + i * interval * 7 * DAY);
        const days = byday.length ? byday : [s.getUTCDay()];
        let stop = false;
        for (const wd of [...days].sort()) {
          const l = new Date(weekStart.getTime() + wd * DAY);
          if (l < s) continue;
          const d = fromLocal(l);
          if (d >= to) { stop = true; break; }
          if (!accept(d)) { stop = true; break; }
        }
        if (stop) break;
        continue;
      } else if (freq === "MONTHLY") {
        const l = new Date(Date.UTC(s.getUTCFullYear(), s.getUTCMonth() + i * interval, s.getUTCDate(), s.getUTCHours(), s.getUTCMinutes()));
        if (l.getUTCDate() !== s.getUTCDate()) continue; // e.g. 31st in a 30-day month: skipped (RFC behaviour)
        const d = fromLocal(l);
        if (d >= to) break;
        periodOk = accept(d);
      } else if (freq === "YEARLY") {
        const l = new Date(Date.UTC(s.getUTCFullYear() + i * interval, s.getUTCMonth(), s.getUTCDate(), s.getUTCHours(), s.getUTCMinutes()));
        if (l.getUTCDate() !== s.getUTCDate()) continue;
        const d = fromLocal(l);
        if (d >= to) break;
        periodOk = accept(d);
      } else {
        push(e, e.start);
        break;
      }
      if (!periodOk) break;
    }
  }
  return out.sort((a, b) => a.start.getTime() - b.start.getTime());
}

// ---------------------------------------------------------------- export
function fmtUtc(d: Date): string {
  return d.toISOString().replace(/[-:]/g, "").replace(/\.\d{3}/, "");
}

function escapeText(v: string): string {
  return v.replace(/\\/g, "\\\\").replace(/;/g, "\\;").replace(/,/g, "\\,").replace(/\r?\n/g, "\\n");
}

/** Folds content lines to 75 octets (RFC 5545 §3.1). */
function fold(line: string): string {
  const bytes = new TextEncoder().encode(line);
  if (bytes.length <= 75) return line;
  const parts: string[] = [];
  let cur = "";
  let curLen = 0;
  for (const ch of line) {
    const l = new TextEncoder().encode(ch).length;
    if (curLen + l > (parts.length ? 74 : 75)) { parts.push(cur); cur = ""; curLen = 0; }
    cur += ch;
    curLen += l;
  }
  parts.push(cur);
  return parts.join("\r\n ");
}

export interface ExportEvent {
  id: string;
  title: string;
  start: Date;
  end: Date | null;
  place?: string | null | undefined;
  updated?: Date | undefined;
}

export function buildIcs(events: ExportEvent[], calName = "LiMa", now = new Date()): string {
  const lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//LiMa//Life Manage//VI", "CALSCALE:GREGORIAN", "METHOD:PUBLISH",
    `X-WR-CALNAME:${escapeText(calName)}`, "X-WR-TIMEZONE:Asia/Ho_Chi_Minh", "REFRESH-INTERVAL;VALUE=DURATION:PT1H", "X-PUBLISHED-TTL:PT1H"];
  for (const e of events) {
    lines.push("BEGIN:VEVENT", `UID:${e.id}@lima`, `DTSTAMP:${fmtUtc(e.updated ?? now)}`, `DTSTART:${fmtUtc(e.start)}`,
      `DTEND:${fmtUtc(e.end ?? new Date(e.start.getTime() + 30 * 60_000))}`, `SUMMARY:${escapeText(e.title)}`);
    if (e.place) lines.push(`LOCATION:${escapeText(e.place)}`);
    lines.push("END:VEVENT");
  }
  lines.push("END:VCALENDAR");
  return lines.map(fold).join("\r\n") + "\r\n";
}
