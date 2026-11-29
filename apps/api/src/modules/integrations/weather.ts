// Weather for the owner's saved places: Open-Meteo (free, no key, fair use). Fixed host only (no SSRF surface).
// Raw forecasts are cached for one hour in Workers KV (never in Postgres), keyed by rounded coordinates + hour, so
// at most 24 calls per place per day. Advice is computed in code: rain warning before commute, good-weather run
// suggestion, extra commute minutes on rainy days (fed to the LiMa schedule engine).

export interface WeatherKv {
  get(key: string): Promise<string | null>;
  put(key: string, value: string, options?: { expirationTtl?: number }): Promise<void>;
}

export interface HourlyForecast {
  time: string[]; // local ISO "2026-11-30T07:00" (Asia/Ho_Chi_Minh)
  precipitation_probability: number[];
  precipitation: number[];
  temperature_2m: number[];
  weather_code: number[];
}

const HOST = "https://api.open-meteo.com/v1/forecast";

export function forecastUrl(lat: number, lon: number): string {
  if (!Number.isFinite(lat) || !Number.isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) throw new Error("BAD_COORDS");
  const p = new URLSearchParams({
    latitude: lat.toFixed(2),
    longitude: lon.toFixed(2),
    hourly: "precipitation_probability,precipitation,temperature_2m,weather_code",
    timezone: "Asia/Ho_Chi_Minh",
    forecast_days: "2",
  });
  return `${HOST}?${p.toString()}`;
}

export function cacheKey(lat: number, lon: number, now: Date): string {
  const hour = new Date(now.getTime() + 7 * 3_600_000).toISOString().slice(0, 13);
  return `wx:${lat.toFixed(2)}:${lon.toFixed(2)}:${hour}`;
}

/** Cached forecast fetch: one upstream request per place per hour at most. */
export async function getForecast(kv: WeatherKv | undefined, lat: number, lon: number, now: Date, fetcher: typeof fetch = (u, i) => fetch(u, i)): Promise<HourlyForecast | null> {
  const key = cacheKey(lat, lon, now);
  if (kv) {
    const hit = await kv.get(key).catch(() => null);
    if (hit) return JSON.parse(hit) as HourlyForecast;
  }
  const res = await fetcher(forecastUrl(lat, lon), { signal: AbortSignal.timeout(8_000), redirect: "error" }).catch(() => null);
  if (!res || !res.ok) return null;
  const body = (await res.json().catch(() => null)) as { hourly?: HourlyForecast } | null;
  const h = body?.hourly;
  if (!h || !Array.isArray(h.time)) return null;
  const slim: HourlyForecast = {
    time: h.time.slice(0, 48),
    precipitation_probability: (h.precipitation_probability ?? []).slice(0, 48),
    precipitation: (h.precipitation ?? []).slice(0, 48),
    temperature_2m: (h.temperature_2m ?? []).slice(0, 48),
    weather_code: (h.weather_code ?? []).slice(0, 48),
  };
  if (kv) await kv.put(key, JSON.stringify(slim), { expirationTtl: 3600 }).catch(() => undefined);
  return slim;
}

export interface WeatherAdvice {
  rainAt: string | null; // "17:30"-style local hour when rain is likely during a commute window
  rainMessage: string | null; // "Mang áo mưa: mưa lúc 17:00"
  commuteBufferMin: number; // extra minutes for the schedule engine
  runSuggestion: string | null; // "Trời đẹp lúc 06:00, hợp để chạy bộ"
  hottest: number | null;
}

const RAIN_CODES = new Set([51, 53, 55, 61, 63, 65, 80, 81, 82, 95, 96, 99]);

/** Advice for one day. `commuteHours` = local hours the owner usually travels (e.g. [7, 17]). */
export function adviseDay(f: HourlyForecast, dayIso: string, commuteHours: number[] = [7, 17]): WeatherAdvice {
  const rows = f.time
    .map((t, i) => ({ t, hour: Number(t.slice(11, 13)), prob: f.precipitation_probability[i] ?? 0, mm: f.precipitation[i] ?? 0, temp: f.temperature_2m[i] ?? null, code: f.weather_code[i] ?? 0 }))
    .filter((r) => r.t.startsWith(dayIso));
  const rainy = (r: (typeof rows)[number]) => r.prob >= 60 || r.mm >= 0.5 || RAIN_CODES.has(r.code);
  let rainAt: string | null = null;
  for (const h of commuteHours) {
    const window = rows.filter((r) => r.hour >= h - 1 && r.hour <= h + 1);
    const hit = window.find(rainy);
    if (hit) { rainAt = `${String(hit.hour).padStart(2, "0")}:00`; break; }
  }
  const heavy = rows.some((r) => r.mm >= 5 || r.code >= 95);
  const morning = rows.find((r) => r.hour >= 5 && r.hour <= 7 && !rainy(r) && r.temp !== null && r.temp >= 18 && r.temp <= 30);
  const temps = rows.map((r) => r.temp).filter((t): t is number => t !== null);
  return {
    rainAt,
    rainMessage: rainAt ? `Mang áo mưa: mưa lúc ${rainAt}` : null,
    commuteBufferMin: rainAt ? (heavy ? 20 : 10) : 0,
    runSuggestion: morning ? `Trời đẹp lúc ${String(morning.hour).padStart(2, "0")}:00, hợp để chạy bộ` : null,
    hottest: temps.length ? Math.round(Math.max(...temps)) : null,
  };
}
