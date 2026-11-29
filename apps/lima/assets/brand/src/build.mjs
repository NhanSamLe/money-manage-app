#!/usr/bin/env node
// Builds LiMa's art from the hand-written sources in this folder:
//   assets/brand/{icons,illustrations,headers}/*.svg   standalone SVG files (design source of truth, web, store)
//   lib/ui/art/lima_art_data.g.dart                    the same geometry as const path ops for the Flutter renderer
//   <html path> (optional argument)                    a self-contained preview page
// Usage (from apps/lima): node assets/brand/src/build.mjs [preview.html]
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { applyTransform, normalize, num, opsToD, parseTransform } from "./kit.mjs";
import { ICON_DOTS, ICON_GROUPS, ICONS } from "./icons.mjs";
import { HEADERS, ILLUSTRATIONS } from "./scenes.mjs";
import { FEATURES } from "./features.mjs";
import { BACKDROP } from "./backdrop.mjs";
import { ACCENTS, COMPANION, COMPANION_NAMES, resolveCompanion } from "./companion.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const BRAND = path.resolve(HERE, "..");
const APP = path.resolve(BRAND, "..", "..");
const SUN = [["0", "#FFC24B"], [".38", "#FF7A6B"], [".7", "#FF4FA0"], ["1", "#9B5CFF"]];
const STROKE = 1.75;
const DUO_OPACITY = 0.35;

/** Scene roles: colour per brightness ([hex, alpha]). */
const ROLES = {
  paper: { light: ["#FFFFFF", 1], dark: ["#2C2550", 1] },
  line: { light: ["#E7DEF6", 1], dark: ["#463C78", 1] },
  shade: { light: ["#6D43F0", 0.1], dark: ["#000000", 0.3] },
  mist: { light: ["#F3EEFF", 1], dark: ["#262040", 1] },
};

const errors = [];
const camelToKebab = (s) => s.replace(/([a-z0-9])([A-Z])/g, "$1-$2").toLowerCase();
const esc = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/"/g, "&quot;");

function shapeOps(el, name, w, h) {
  let ops = normalize(el.d);
  if (el.t) ops = applyTransform(ops, parseTransform(el.t));
  for (const o of ops)
    for (let i = 1; i < o.length; i++) {
      if (!Number.isFinite(o[i])) errors.push(`${name}: non-finite number`);
      const lim = i % 2 ? w : h;
      if (o[i] < -lim * 0.5 || o[i] > lim * 1.5) errors.push(`${name}: point ${num(o[i])} far outside ${w}x${h}`);
    }
  return ops;
}

// ---------------------------------------------------------------- icons

function iconSvg(name, els, { forHtml = false } = {}) {
  const parts = els.map((el) => {
    const d = el.t ? opsToD(applyTransform(normalize(el.d), parseTransform(el.t))) : el.d;
    const op = el.opacity != null ? ` opacity="${el.opacity}"` : "";
    const sw = el.width ?? STROKE;
    if (el.role === "ink") return el.mode === "stroke" ? `<path d="${d}" stroke="currentColor" stroke-width="${sw}"${op}/>` : `<path d="${d}" fill="currentColor"${op}/>`;
    if (el.role === "duo") return `<path class="duo" d="${d}" fill="url(#lima-sun)" fill-opacity="${num(DUO_OPACITY * (el.opacity ?? 1))}"/>`;
    if (el.role === "accent") return el.mode === "stroke" ? `<path d="${d}" stroke="url(#lima-sun)" stroke-width="${sw}"/>` : `<path d="${d}" fill="url(#lima-sun)"/>`;
    // knock: surface-coloured cut-out
    const knock = forHtml ? ` style="${el.mode === "stroke" ? "stroke" : "fill"}:var(--surface)"` : "";
    return el.mode === "stroke" ? `<path data-role="knock" d="${d}" stroke="#FFFFFF" stroke-width="${sw}"${knock}/>` : `<path data-role="knock" d="${d}" fill="#FFFFFF"${knock}/>`;
  });
  const usesSun = els.some((e) => e.role === "duo" || e.role === "accent");
  const defs =
    usesSun && !forHtml
      ? `<defs><linearGradient id="lima-sun" gradientUnits="userSpaceOnUse" x1="3" y1="3" x2="21" y2="21">${SUN.map(([o, c]) => `<stop offset="${o}" stop-color="${c}"/>`).join("")}</linearGradient></defs>`
      : "";
  const size = forHtml ? "" : ` width="24" height="24"`;
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"${size} fill="none" stroke-linecap="round" stroke-linejoin="round">${defs}${parts.join("")}</svg>`;
}

// ---------------------------------------------------------------- scenes

function sceneParts(name, els, w, h) {
  const grads = [];
  const gradId = (g) => {
    let i = grads.indexOf(g);
    if (i < 0) i = grads.push(g) - 1;
    return i;
  };
  const shapes = els.map((el, k) => {
    const ops = shapeOps(el, `${name}[${k}]`, w, h);
    const paint = (v) => {
      if (v == null || v === "none") return null;
      if (typeof v === "object") return { gradient: gradId(v) };
      if (v.startsWith("@")) {
        if (!ROLES[v.slice(1)]) errors.push(`${name}: unknown role ${v}`);
        return { role: v.slice(1) };
      }
      if (!/^#[0-9A-Fa-f]{6}$/.test(v)) errors.push(`${name}: bad colour ${v}`);
      return { color: v };
    };
    return { el, ops, fill: paint(el.fill), stroke: paint(el.stroke), sw: el.sw ?? 0, op: el.op ?? 1, so: el.so ?? 1 };
  });
  return { shapes, grads };
}

function sceneSvg(name, els, w, h, { forHtml = false } = {}) {
  const { shapes, grads } = sceneParts(name, els, w, h);
  const id = (i) => `${camelToKebab(name)}-g${i}`;
  const paintAttr = (p, attr) => {
    if (!p) return attr === "fill" ? ` fill="none"` : "";
    if (p.gradient != null) return ` ${attr}="url(#${id(p.gradient)})"`;
    if (p.role) {
      const [hex, a] = ROLES[p.role].light;
      const style = forHtml ? ` style="${attr}:var(--r-${p.role})"` : "";
      return ` ${attr}="${hex}"${a < 1 ? ` ${attr}-opacity="${a}"` : ""}${style}`;
    }
    return ` ${attr}="${p.color}"`;
  };
  const defs = grads.map((g, i) => {
    const stops = g.stops.map(([o, c, a = 1]) => `<stop offset="${num(o)}" stop-color="${c}"${a < 1 ? ` stop-opacity="${num(a)}"` : ""}/>`).join("");
    return g.type === "linear"
      ? `<linearGradient id="${id(i)}" gradientUnits="userSpaceOnUse" x1="${num(g.x1)}" y1="${num(g.y1)}" x2="${num(g.x2)}" y2="${num(g.y2)}">${stops}</linearGradient>`
      : `<radialGradient id="${id(i)}" gradientUnits="userSpaceOnUse" cx="${num(g.cx)}" cy="${num(g.cy)}" r="${num(g.r)}">${stops}</radialGradient>`;
  });
  const body = shapes.map((s) => {
    const d = s.el.t ? opsToD(s.ops) : s.el.d;
    const stroke = s.stroke ? `${paintAttr(s.stroke, "stroke")} stroke-width="${num(s.sw)}"${s.so < 1 ? ` stroke-opacity="${num(s.so)}"` : ""}` : "";
    const op = s.op < 1 ? ` opacity="${num(s.op)}"` : "";
    return `<path d="${d}"${paintAttr(s.fill, "fill")}${stroke}${op}/>`;
  });
  const size = forHtml ? "" : ` width="${w}" height="${h}"`;
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${w} ${h}"${size} fill="none" stroke-linecap="round" stroke-linejoin="round">${defs.length ? `<defs>${defs.join("")}</defs>` : ""}${body.join("")}</svg>`;
}

// ---------------------------------------------------------------- dart

const argb = (hex, a = 1) => `0x${Math.round(a * 255).toString(16).padStart(2, "0").toUpperCase()}${hex.slice(1).toUpperCase()}`;
const OPC = { M: 0, L: 1, C: 2, Q: 3, Z: 4 };
const dartOps = (ops) => `[${ops.flatMap((o) => [OPC[o[0]], ...o.slice(1).map(num)]).join(", ")}]`;

function dartIcon(name, els) {
  const shapes = els.map((el) => {
    const ops = shapeOps(el, name, 24, 24);
    const role = `ArtPaint.role(ArtRole.${el.role})`;
    const a = [dartOps(ops)];
    if (el.mode === "fill") a.push(`fill: ${role}`);
    else a.push(`stroke: ${role}`, `strokeWidth: ${num(el.width ?? STROKE)}`);
    if (el.opacity != null) a.push(`opacity: ${num(el.opacity)}`);
    return `ArtShape(${a.join(", ")})`;
  });
  return `ArtDrawing(24, 24, [${shapes.join(", ")}])`;
}

/** Sun-dot anchor of an icon (style C echoes the logo's sun): the clear spot nearest the top-right corner, at least
 * [DOT_CLEAR] units from every line of the glyph. `ICON_DOTS` in icons.mjs overrides it per icon. */
const DOT_TARGET = [21, 3];
const DOT_CLEAR = 3.4;
function iconPoints(els) {
  const pts = [];
  for (const el of els) {
    let ops = normalize(el.d);
    if (el.t) ops = applyTransform(ops, parseTransform(el.t));
    let x = 0, y = 0, sx = 0, sy = 0;
    const line = (x1, y1) => {
      const n = Math.max(1, Math.ceil(Math.hypot(x1 - x, y1 - y) / 0.25));
      for (let i = 1; i <= n; i++) pts.push([x + ((x1 - x) * i) / n, y + ((y1 - y) * i) / n]);
    };
    for (const o of ops) {
      if (o[0] === "M") { x = sx = o[1]; y = sy = o[2]; pts.push([x, y]); }
      else if (o[0] === "L") { line(o[1], o[2]); x = o[1]; y = o[2]; }
      else if (o[0] === "Z") { line(sx, sy); x = sx; y = sy; }
      else {
        const c = o[0] === "C" ? [x, y, o[1], o[2], o[3], o[4], o[5], o[6]] : [x, y, o[1], o[2], o[1], o[2], o[3], o[4]];
        for (let i = 1; i <= 24; i++) {
          const t = i / 24, u = 1 - t;
          pts.push([u * u * u * c[0] + 3 * u * u * t * c[2] + 3 * u * t * t * c[4] + t * t * t * c[6], u * u * u * c[1] + 3 * u * u * t * c[3] + 3 * u * t * t * c[5] + t * t * t * c[7]]);
        }
        x = c[6]; y = c[7];
      }
    }
  }
  return pts;
}
function iconDot(name, els) {
  if (ICON_DOTS[name]) return ICON_DOTS[name];
  const pts = iconPoints(els);
  const clear = (cx, cy) => Math.min(...pts.map(([x, y]) => Math.hypot(x - cx, y - cy)));
  let best = null;
  for (let cy = 0.5; cy <= 14; cy += 0.25)
    for (let cx = 23.5; cx >= 10; cx -= 0.25) {
      if (clear(cx, cy) < DOT_CLEAR) continue;
      const d = Math.hypot(cx - DOT_TARGET[0], cy - DOT_TARGET[1]);
      if (!best || d < best.d) best = { d, at: [cx, cy] };
    }
  if (!best) errors.push(`${name}: no room for the sun dot`);
  return best ? best.at : DOT_TARGET;
}

function dartScene(name, els, w, h) {
  const { shapes, grads } = sceneParts(name, els, w, h);
  const paint = (p) => (p.gradient != null ? `ArtPaint.gradient(${p.gradient})` : p.role ? `ArtPaint.role(ArtRole.${p.role})` : `ArtPaint.color(${argb(p.color)})`);
  const sh = shapes.map((s) => {
    const a = [dartOps(s.ops)];
    if (s.fill) a.push(`fill: ${paint(s.fill)}`);
    if (s.stroke) a.push(`stroke: ${paint(s.stroke)}`, `strokeWidth: ${num(s.sw)}`);
    if (s.op < 1) a.push(`opacity: ${num(s.op)}`);
    if (s.so < 1) a.push(`strokeOpacity: ${num(s.so)}`);
    return `ArtShape(${a.join(", ")})`;
  });
  const gr = grads.map((g) => {
    const colors = g.stops.map(([, c, al = 1]) => argb(c, al)).join(", ");
    const stops = g.stops.map(([o]) => num(o)).join(", ");
    return g.type === "linear"
      ? `ArtGradient.linear([${num(g.x1)}, ${num(g.y1)}, ${num(g.x2)}, ${num(g.y2)}], [${colors}], [${stops}])`
      : `ArtGradient.radial([${num(g.cx)}, ${num(g.cy)}, ${num(g.r)}], [${colors}], [${stops}])`;
  });
  return `ArtDrawing(${w}, ${h}, [${sh.join(", ")}], gradients: [${gr.join(", ")}])`;
}

function dartBackdrop() {
  const frame = (f) =>
    `BackdropFrame(top: ${argb(f.top)}, bottom: ${argb(f.bottom)}, stars: ${f.stars}, blobs: [${f.blobs
      .map(([x, y, r, c, a]) => `BackdropBlob(${num(x)}, ${num(y)}, ${num(r)}, ${argb(c, a)})`)
      .join(", ")}])`;
  return Object.entries(BACKDROP)
    .map(([k, v]) => `  ${k}(${num(v.hour)}, ${frame(v.light)}, ${frame(v.dark)})`)
    .join(",\n");
}

function buildDart() {
  const icons = Object.entries(ICONS).map(([k, v]) => { const [x, y] = iconDot(k, v); return `  ${k}(${dartIcon(k, v)}, (x: ${num(x)}, y: ${num(y)}))`; }).join(",\n");
  const ill = Object.entries(ILLUSTRATIONS).map(([k, v]) => `  ${k}(${dartScene(k, v, 240, 200)})`).join(",\n");
  const hdr = Object.entries(HEADERS).map(([k, v]) => `  ${k}(${dartScene(k, v, 360, 140)})`).join(",\n");
  const feat = Object.entries(FEATURES).map(([k, v]) => `  ${k}(${dartScene(k, v, 48, 48)})`).join(",\n");
  const pose = (k, accent) => {
    const L = resolveCompanion(COMPANION[k], accent);
    const n = `${k}-${accent}`;
    return `CompanionPose(body: ${dartScene(n, L.body, 120, 120)}, eyes: ${dartScene(n, L.eyes, 120, 120)}, face: ${dartScene(n, L.face, 120, 120)}, props: ${dartScene(n, L.props, 120, 120)}, eyeY: ${num(COMPANION[k].eyeY)}, blinks: ${COMPANION[k].blinks})`;
  };
  const comp = Object.keys(COMPANION).map((k) => `  ${k}(sunrise: ${pose(k, "sunrise")}, emerald: ${pose(k, "emerald")})`).join(",\n");
  const roles = (b) => Object.entries(ROLES).map(([k, v]) => `ArtRole.${k}: ${argb(v[b][0], v[b][1])}`).join(", ");
  return `// GENERATED by assets/brand/src/build.mjs from the hand-written art sources. Do not edit by hand.
// ignore_for_file: lines_longer_than_80_chars

import 'art_model.dart';

/// LiMa icon set (24 px grid, 1.75 px round stroke, optional sunrise duotone).
enum LimaIcons {
${icons};

  const LimaIcons(this.art, this.dot);
  final ArtDrawing art;

  /// Centre of the small sun dot (24 px grid) drawn by the "dot" icon style, clear of the glyph's lines.
  final ({double x, double y}) dot;
}

/// Empty-state and onboarding illustrations (240 x 200).
enum LimaIllustrationKind {
${ill};

  const LimaIllustrationKind(this.art);
  final ArtDrawing art;
}

/// Feature icons (48 x 48): colourful flat illustrated icons for feature entry points (LimaFeatureIcon).
enum LimaFeatureArt {
${feat};

  const LimaFeatureArt(this.art);
  final ArtDrawing art;
}

/// Static header art (360 x 140, transparent, weighted to the right).
enum LimaHeaderKind {
${hdr};

  const LimaHeaderKind(this.art);
  final ArtDrawing art;
}

/// Sky key frames for LimaBackdrop.
enum BackdropPhase {
${dartBackdrop()};

  const BackdropPhase(this.hour, this.light, this.dark);
  final double hour;
  final BackdropFrame light;
  final BackdropFrame dark;
}

/// The shared MoMa + LiMa companion (120 x 120, layered for animation).
enum CompanionState {
${comp};

  const CompanionState({required this.sunrise, required this.emerald});
  final CompanionPose sunrise;
  final CompanionPose emerald;
}

/// Theme colours of the scene roles (ARGB).
const artRolesLight = <ArtRole, int>{${roles("light")}};
const artRolesDark = <ArtRole, int>{${roles("dark")}};
`;
}

// ---------------------------------------------------------------- html preview

function buildHtml() {
  const sunDefs = `<svg width="0" height="0" style="position:absolute" aria-hidden="true"><defs><linearGradient id="lima-sun" gradientUnits="userSpaceOnUse" x1="3" y1="3" x2="21" y2="21">${SUN.map(([o, c]) => `<stop offset="${o}" stop-color="${c}"/>`).join("")}</linearGradient></defs></svg>`;
  const iconCell = (k) => `<figure class="ic"><div class="ig">${iconSvg(k, ICONS[k], { forHtml: true })}</div><figcaption>${esc(k)}</figcaption></figure>`;
  const iconSections = ICON_GROUPS.map(([title, names]) => `<h3>${esc(title)}</h3><div class="icons">${names.map(iconCell).join("")}</div>`).join("");
  const navItems = [["navToday", "Hôm nay"], ["navCalendar", "Lịch"], ["navHabits", "Thói quen"], ["navReview", "Tổng kết"]];
  const navBtn = ([k, label], i) =>
    `<button class="nv${i === 0 ? " on" : ""}" data-i="${i}"><span class="off">${iconSvg(k, ICONS[k], { forHtml: true })}</span><span class="act">${iconSvg(k + "Active", ICONS[k + "Active"], { forHtml: true })}</span><span>${label}</span></button>`;
  const nav = `<div class="nav">${navItems.slice(0, 2).map(navBtn).join("")}<div class="fab">${iconSvg("sparkle", [{ role: "ink", mode: "stroke", d: ICONS.sparkle[1].d }, { role: "ink", mode: "stroke", d: ICONS.sparkle[2].d }], { forHtml: true })}</div>${navItems
    .slice(2)
    .map((n, i) => navBtn(n, i + 2))
    .join("")}</div>`;
  const ill = Object.keys(ILLUSTRATIONS)
    .map((k) => `<figure class="il">${sceneSvg(k, ILLUSTRATIONS[k], 240, 200, { forHtml: true })}<figcaption>${k}</figcaption></figure>`)
    .join("");
  const headerTitles = { today: "Hôm nay", habits: "Thói quen", journal: "Nhật ký", memories: "Kỷ niệm", settings: "Cài đặt" };
  const hdr = Object.keys(HEADERS)
    .map((k) => `<figure class="hd"><div class="hdbox">${sceneSvg(k, HEADERS[k], 360, 140, { forHtml: true })}<b>${headerTitles[k]}</b></div><figcaption>${k}</figcaption></figure>`)
    .join("");
  const rgba = (hex, a) => `rgba(${parseInt(hex.slice(1, 3), 16)},${parseInt(hex.slice(3, 5), 16)},${parseInt(hex.slice(5, 7), 16)},${a})`;
  const sky = (f, cls) =>
    `<div class="sky ${cls}" style="background:linear-gradient(180deg,${f.top},${f.bottom})">${f.blobs
      .map(([x, y, r, c, a], i) => `<i class="bl b${i}" style="left:${x * 100}%;top:${y * 100}%;width:${r * 200}cqmax;height:${r * 200}cqmax;background:radial-gradient(circle,${rgba(c, a)} 0,${rgba(c, a * 0.45)} 35%,${rgba(c, 0)} 70%)"></i>`)
      .join("")}${f.stars ? `<div class="stars"></div>` : ""}</div>`;
  const phaseNames = { dawn: "Bình minh", midday: "Buổi trưa", sunset: "Hoàng hôn", night: "Ban đêm" };
  const sky4 = Object.entries(BACKDROP)
    .map(([k, v]) => `<figure class="bd"><div class="bdbox">${sky(v.light, "lt")}${sky(v.dark, "dk")}<div class="grain"></div></div><figcaption>${phaseNames[k]} ${String(Math.floor(v.hour)).padStart(2, "0")}:${v.hour % 1 ? "30" : "00"}</figcaption></figure>`)
    .join("");
  const cmp = (k, accent, cls = "") => {
    const L = resolveCompanion(COMPANION[k], accent);
    const n = `c-${k}-${accent}`;
    const svg = (layer) => sceneSvg(`${n}-${layer}`, L[layer], 120, 120, { forHtml: true });
    return `<div class="cmp ${cls}"><div class="br">${svg("body")}${svg("face")}<div class="bk${COMPANION[k].blinks ? " on" : ""}">${svg("eyes")}</div></div><div class="pr">${svg("props")}</div></div>`;
  };
  const stateNames = { idle: "Vui vẻ", wave: "Chào buổi sáng", thinking: "Suy nghĩ", talking: "Trò chuyện", celebrate: "Ăn mừng", sleepy: "Buồn ngủ", concerned: "Lo lắng", curious: "Tò mò", proud: "Tự hào", supportive: "Đồng cảm", listening: "Lắng nghe", offline: "Ngoại tuyến" };
  const compRows = Object.keys(ACCENTS)
    .map((a) => `<h3>${a === "sunrise" ? "LiMa, bình minh" : "MoMa, ngọc lục bảo"}</h3><div class="cmps">${Object.keys(COMPANION).map((k) => `<figure class="cf">${cmp(k, a)}<figcaption>${stateNames[k]}<br><span>${k}</span></figcaption></figure>`).join("")}</div>`)
    .join("");
  const chips = (a) => `<div class="chips ${a}"><span>Phở bò</span><span>Bánh mì</span><span>Để sau</span></div>`;
  const widgets = Object.keys(ACCENTS)
    .map(
      (a) => `<div class="wrow"><div class="wg w22 ${a}">${cmp("wave", a, "wcmp")}<p>Chào buổi sáng! Sáng nay ăn gì nè?</p>${chips(a)}</div><div class="wg w42 ${a}">${cmp("wave", a, "wcmp")}<div><p>Chào buổi sáng! Sáng nay ăn gì nè?</p>${chips(a)}</div></div></div>`,
    )
    .join("");
  const names = COMPANION_NAMES.map(([n, d]) => `<li><b>${esc(n)}</b><span>${esc(d)}</span></li>`).join("");
  const roleVars = (b) => Object.entries(ROLES).map(([k, v]) => `--r-${k}:${rgba(v[b][0], v[b][1])}`).join(";");
  const toggleIcons = `<span class="tl">${iconSvg("sun", ICONS.sun, { forHtml: true })}</span><span class="td">${iconSvg("sleep", ICONS.sleep, { forHtml: true })}</span>`;
  const grainSvg = encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="160" height="160"><filter id="n"><feTurbulence type="fractalNoise" baseFrequency=".9" numOctaves="2" stitchTiles="stitch"/><feColorMatrix values="0 0 0 0 .5 0 0 0 0 .5 0 0 0 0 .5 0 0 0 .9 0"/></filter><rect width="160" height="160" filter="url(#n)"/></svg>`);
  return `<!doctype html>
<html lang="vi"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>LiMa Art Kit</title>
<style>
:root{--bg:#FFF7F2;--surface:#FFFFFF;--surface2:#F3EEFF;--border:#EDE4DD;--ink:#1B1630;--muted:#5E5873;--primary:#6D43F0;--duo:${DUO_OPACITY};${roleVars("light")};color-scheme:light}
:root[data-theme=dark]{--bg:#120F1F;--surface:#1C1830;--surface2:#262040;--border:#2E2850;--ink:#F4F1FF;--muted:#B7AFD3;--primary:#A68BFF;${roleVars("dark")};color-scheme:dark}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.5 "Be Vietnam Pro","Segoe UI",system-ui,sans-serif;transition:background .3s,color .3s}
main{max-width:1040px;margin:0 auto;padding:24px 16px 64px}
header{display:flex;align-items:center;gap:12px;margin-bottom:8px}
.logo{width:40px;height:40px;border-radius:12px;background:linear-gradient(135deg,#FFC24B,#FF7A6B 38%,#FF4FA0 70%,#9B5CFF);flex:none}
h1{font-size:22px;margin:0;flex:1}
h2{font-size:18px;margin:40px 0 4px}
h3{font-size:13px;font-weight:600;color:var(--muted);margin:24px 0 10px}
.btn{display:flex;align-items:center;gap:6px;height:44px;padding:0 14px;border-radius:999px;border:1px solid var(--border);background:var(--surface);color:var(--ink);font:inherit;cursor:pointer;transition:transform .15s}
.btn:active{transform:scale(.96)}
.btn svg{width:22px;height:22px}
:root .td,:root[data-theme=dark] .tl{display:none}:root[data-theme=dark] .td{display:inline-flex}
.row{display:flex;gap:8px;flex-wrap:wrap;align-items:center}
.icons{display:grid;grid-template-columns:repeat(auto-fill,minmax(84px,1fr));gap:10px}
.ic{margin:0;background:var(--surface);border:1px solid var(--border);border-radius:18px;padding:14px 4px 8px;text-align:center}
.ig{color:var(--ink);display:flex;justify-content:center}
.ig svg{width:32px;height:32px}
.ic figcaption,.il figcaption,.hd figcaption,.bd figcaption{font-size:11px;color:var(--muted);margin-top:6px;word-break:break-word}
.duo{fill-opacity:var(--duo);transition:fill-opacity .2s}
body.flat .duo{fill-opacity:0}
.nav{position:relative;display:flex;align-items:center;height:72px;max-width:420px;margin:12px 0;background:var(--surface);border:1px solid var(--border);border-radius:28px;box-shadow:0 10px 28px rgba(109,67,240,.12)}
.nv{flex:1;display:flex;flex-direction:column;align-items:center;gap:2px;background:none;border:0;color:var(--muted);font:600 11px/1.2 inherit;font-family:inherit;cursor:pointer;height:100%;justify-content:center}
.nv svg{width:24px;height:24px}
.nv .act{display:none}.nv.on .act{display:flex}.nv.on .off{display:none}.nv.on{color:var(--primary);font-weight:700}
.nv .act,.nv .off{transition:transform .2s}.nv.on .act{animation:pop .22s ease-out}
@keyframes pop{from{transform:scale(.8)}to{transform:scale(1)}}
.fab{width:56px;height:56px;margin:-36px 8px 0;border-radius:20px;background:linear-gradient(135deg,#FFC24B,#FF7A6B 38%,#FF4FA0 70%,#9B5CFF);display:flex;align-items:center;justify-content:center;color:#fff;box-shadow:0 12px 24px rgba(255,79,160,.35)}
.fab svg{width:28px;height:28px}
.ills{display:grid;grid-template-columns:repeat(auto-fill,minmax(220px,1fr));gap:14px}
.il{margin:0;background:var(--surface);border:1px solid var(--border);border-radius:24px;padding:12px;text-align:center}
.il svg{width:100%;height:auto;display:block}
.hds{display:grid;grid-template-columns:repeat(auto-fill,minmax(300px,1fr));gap:14px}
.hd{margin:0}
.hdbox{position:relative;border-radius:24px;overflow:hidden;background:var(--surface2);border:1px solid var(--border)}
.hdbox svg{display:block;width:100%;height:auto}
.hdbox b{position:absolute;left:20px;top:22px;font-size:22px}
.bds{display:grid;grid-template-columns:repeat(auto-fill,minmax(170px,1fr));gap:14px}
.bd{margin:0}
.bdbox{position:relative;aspect-ratio:9/16;border-radius:24px;overflow:hidden;border:1px solid var(--border);container-type:size}
.sky{position:absolute;inset:0}
.dk{display:none}:root[data-theme=dark] .dk{display:block}:root[data-theme=dark] .lt{display:none}
.bl{position:absolute;border-radius:50%;transform:translate(-50%,-50%);animation:drift 22s ease-in-out infinite alternate}
.b1{animation-duration:27s;animation-delay:-6s}.b2{animation-duration:31s;animation-delay:-12s}.b3{animation-duration:25s;animation-delay:-3s}
@keyframes drift{0%{transform:translate(-50%,-50%)}50%{transform:translate(-44%,-56%)}100%{transform:translate(-56%,-47%)}}
.stars{position:absolute;inset:0;background-image:radial-gradient(1.2px 1.2px at 18% 14%,#fff,transparent),radial-gradient(1px 1px at 62% 9%,#fff,transparent),radial-gradient(1.4px 1.4px at 80% 26%,#fff,transparent),radial-gradient(1px 1px at 34% 33%,#fff,transparent),radial-gradient(1px 1px at 72% 45%,#fff,transparent),radial-gradient(1.2px 1.2px at 12% 52%,#fff,transparent);opacity:.55}
.grain{position:absolute;inset:0;background-image:url("data:image/svg+xml,${grainSvg}");opacity:.07;mix-blend-mode:overlay;pointer-events:none}
.note{color:var(--muted);font-size:13px;margin:0}
.cmps{display:grid;grid-template-columns:repeat(auto-fill,minmax(112px,1fr));gap:10px}
.cf{margin:0;background:var(--surface);border:1px solid var(--border);border-radius:20px;padding:10px 6px 8px;text-align:center}
.cf figcaption{font-size:12px;color:var(--ink);margin-top:4px;line-height:1.3}.cf figcaption span{font-size:11px;color:var(--muted)}
.cmp{position:relative;width:96px;aspect-ratio:1;margin:0 auto}
.cmp svg{position:absolute;inset:0;width:100%;height:100%}
.cmp .br,.cmp .bk,.cmp .pr{position:absolute;inset:0}
.cmp .br{transform-origin:50% 86%;animation:breathe 4s ease-in-out infinite}
.cmp .bk.on{transform-origin:50% 56.7%;animation:blink 4s infinite}
.cmp .pr{animation:float 4s ease-in-out infinite}
@keyframes breathe{0%,100%{transform:scale(1,1)}50%{transform:scale(.988,1.025)}}
@keyframes blink{0%,90%,96%,100%{transform:scaleY(1)}93%{transform:scaleY(.1)}}
@keyframes float{0%,100%{transform:translateY(0)}50%{transform:translateY(-2px)}}
.wrow{display:flex;flex-wrap:wrap;gap:14px;margin-bottom:14px}
.wg{border-radius:26px;padding:14px;color:#1B1630;box-shadow:0 10px 28px rgba(0,0,0,.12);display:flex;gap:10px}
.wg.sunrise{background:linear-gradient(160deg,#FFE6D6,#FFF1EC 55%,#F1E8FF)}
.wg.emerald{background:linear-gradient(160deg,#DDF3E6,#F3F8F5 55%,#E3F1EB);color:#0B2A1F}
:root[data-theme=dark] .wg.sunrise{background:linear-gradient(160deg,#2A1826,#1C1830 60%,#231a3d);color:#F4F1FF}
:root[data-theme=dark] .wg.emerald{background:linear-gradient(160deg,#15312a,#15231E 60%,#1C2D27);color:#E8F2ED}
.wg p{margin:0;font-size:14px;font-weight:600;line-height:1.35}
.w22{width:170px;height:170px;flex-direction:column;align-items:flex-start;justify-content:space-between;padding:12px}
.w22 .wcmp{width:64px;margin:0}.w22 p{font-size:13px}.w22 .chips span:nth-child(n+3){display:none}
.w42{width:350px;max-width:100%;height:170px;align-items:center}
.w42 .wcmp{width:112px;flex:none;margin:0}.w42>div{display:flex;flex-direction:column;gap:10px}
.chips{display:flex;gap:6px;flex-wrap:wrap}
.chips span{font-size:12px;font-weight:600;padding:6px 10px;border-radius:999px;background:rgba(255,255,255,.75);border:1px solid rgba(0,0,0,.06)}
.chips.sunrise span:first-child{background:linear-gradient(90deg,#FF7A6B,#FF4FA0);color:#fff;border:0}
.chips.emerald span:first-child{background:#21896E;color:#fff;border:0}
:root[data-theme=dark] .chips span{background:rgba(255,255,255,.1);border-color:rgba(255,255,255,.08)}
.names{padding-left:20px;margin:0}.names li{margin-bottom:8px}.names b{display:inline-block;min-width:64px}.names span{color:var(--muted);font-size:14px}
@media (prefers-reduced-motion:reduce){.bl,.nv.on .act,.cmp .br,.cmp .bk,.cmp .pr{animation:none}}
</style></head>
<body>
${sunDefs}
<main>
<header><div class="logo"></div><h1>LiMa Art Kit</h1>
<button class="btn" id="duo" aria-pressed="true" title="Bật tắt lớp màu">${iconSvg("sparkle", ICONS.sparkle, { forHtml: true })}</button>
<button class="btn" id="theme" title="Sáng hoặc tối">${toggleIcons}</button></header>
<p class="note">${Object.keys(ICONS).length} biểu tượng, ${Object.keys(ILLUSTRATIONS).length} minh họa, ${Object.keys(HEADERS).length} ảnh đầu trang, nền động theo giờ.</p>

<h2>Thanh điều hướng</h2>
${nav}

<h2>Biểu tượng</h2>
${iconSections}

<h2>Minh họa</h2>
<div class="ills">${ill}</div>

<h2>Ảnh đầu trang</h2>
<div class="hds">${hdr}</div>

<h2>Bạn đồng hành</h2>
<p class="note">Một nhân vật dùng chung cho MoMa và LiMa: thân màu kem trung tính, mầm trên đầu và má đổi theo màu ứng dụng.</p>
${compRows}
<h3>Tiện ích màn hình chính, 2x2 và 4x2</h3>
${widgets}
<h3>Gợi ý tên</h3>
<ol class="names">${names}</ol>

<h2>Nền động theo giờ</h2>
<div class="bds">${sky4}</div>
</main>
<script>
(function(){
  var root=document.documentElement;
  var dark=window.matchMedia&&matchMedia('(prefers-color-scheme: dark)').matches;
  try{var s=localStorage.getItem('lima-art-theme');if(s)dark=s==='dark';}catch(e){}
  var q=/[?&]theme=(dark|light)/.exec(location.search);if(q)dark=q[1]==='dark';
  function apply(){root.setAttribute('data-theme',dark?'dark':'light');}
  apply();
  document.getElementById('theme').onclick=function(){dark=!dark;apply();try{localStorage.setItem('lima-art-theme',dark?'dark':'light');}catch(e){}};
  var duo=document.getElementById('duo');
  duo.onclick=function(){var flat=document.body.classList.toggle('flat');duo.setAttribute('aria-pressed',String(!flat));};
  document.querySelectorAll('.nv').forEach(function(b){b.onclick=function(){document.querySelectorAll('.nv').forEach(function(x){x.classList.toggle('on',x===b);});};});
})();
</script>
</body></html>
`;
}

// ---------------------------------------------------------------- write

function writeDir(dir, files) {
  fs.mkdirSync(dir, { recursive: true });
  for (const f of fs.readdirSync(dir)) if (f.endsWith(".svg") && !files[f]) fs.unlinkSync(path.join(dir, f));
  for (const [f, s] of Object.entries(files)) fs.writeFileSync(path.join(dir, f), s + "\n");
}

const iconFiles = Object.fromEntries(Object.entries(ICONS).map(([k, v]) => [`${camelToKebab(k)}.svg`, iconSvg(k, v)]));
const illFiles = Object.fromEntries(Object.entries(ILLUSTRATIONS).map(([k, v]) => [`${camelToKebab(k)}.svg`, sceneSvg(k, v, 240, 200)]));
const featFiles = Object.fromEntries(Object.entries(FEATURES).map(([k, v]) => [`feature-${camelToKebab(k)}.svg`, sceneSvg(k, v, 48, 48)]));
const hdrFiles = Object.fromEntries(Object.entries(HEADERS).map(([k, v]) => [`header-${camelToKebab(k)}.svg`, sceneSvg(k, v, 360, 140)]));
const compFiles = Object.fromEntries(
  Object.keys(COMPANION).flatMap((k) =>
    Object.keys(ACCENTS).map((a) => {
      const L = resolveCompanion(COMPANION[k], a);
      return [`${camelToKebab(k)}-${a}.svg`, sceneSvg(`${k}-${a}`, [...L.body, ...L.face, ...L.eyes, ...L.props], 120, 120)];
    }),
  ),
);
const dart = buildDart();
const grouped = new Set(ICON_GROUPS.flatMap(([, n]) => n));
for (const k of Object.keys(ICONS)) if (!grouped.has(k)) errors.push(`icon ${k} missing from ICON_GROUPS`);

if (errors.length) {
  console.error([...new Set(errors)].join("\n"));
  process.exit(1);
}
writeDir(path.join(BRAND, "icons"), iconFiles);
writeDir(path.join(BRAND, "illustrations"), illFiles);
writeDir(path.join(BRAND, "features"), featFiles);
writeDir(path.join(BRAND, "headers"), hdrFiles);
writeDir(path.join(BRAND, "companion"), compFiles);
fs.writeFileSync(path.join(APP, "lib", "ui", "art", "lima_art_data.g.dart"), dart);
const html = buildHtml();
if (html.includes("·")) {
  console.error("preview contains a middle dot");
  process.exit(1);
}
if (process.argv[2]) {
  fs.mkdirSync(path.dirname(process.argv[2]), { recursive: true });
  fs.writeFileSync(process.argv[2], html);
}
const size = [...Object.values(iconFiles), ...Object.values(illFiles), ...Object.values(featFiles), ...Object.values(hdrFiles), ...Object.values(compFiles)].reduce((n, s) => n + Buffer.byteLength(s) + 1, 0);
console.log(`icons ${Object.keys(iconFiles).length}, illustrations ${Object.keys(illFiles).length}, features ${Object.keys(featFiles).length}, headers ${Object.keys(hdrFiles).length}, companion ${Object.keys(compFiles).length}, svg bytes ${size}, dart bytes ${Buffer.byteLength(dart)}, html bytes ${Buffer.byteLength(html)}`);
