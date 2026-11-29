// LiMa art kit: shape helpers used by the hand-written icon and scene sources, plus an SVG path-data normaliser.
// Every shape ends up as a <path>; the Flutter renderer replays the normalised ops (M L C Q Z, absolute).

const r3 = (n) => Math.round(n * 1000) / 1000;
export const num = (n) => {
  const v = r3(n);
  return Object.is(v, -0) ? "0" : String(v);
};

/** Circle as two arcs. */
export const circle = (cx, cy, r) => `M${num(cx - r)} ${num(cy)}a${num(r)} ${num(r)} 0 1 0 ${num(2 * r)} 0a${num(r)} ${num(r)} 0 1 0 ${num(-2 * r)} 0z`;
export const ellipse = (cx, cy, rx, ry) =>
  `M${num(cx - rx)} ${num(cy)}a${num(rx)} ${num(ry)} 0 1 0 ${num(2 * rx)} 0a${num(rx)} ${num(ry)} 0 1 0 ${num(-2 * rx)} 0z`;
/** Rounded rectangle. */
export const rect = (x, y, w, h, r = 0) => {
  r = Math.min(r, w / 2, h / 2);
  if (!r) return `M${num(x)} ${num(y)}h${num(w)}v${num(h)}h${num(-w)}z`;
  return (
    `M${num(x + r)} ${num(y)}h${num(w - 2 * r)}a${num(r)} ${num(r)} 0 0 1 ${num(r)} ${num(r)}v${num(h - 2 * r)}` +
    `a${num(r)} ${num(r)} 0 0 1 ${num(-r)} ${num(r)}h${num(-(w - 2 * r))}a${num(r)} ${num(r)} 0 0 1 ${num(-r)} ${num(-r)}` +
    `v${num(-(h - 2 * r))}a${num(r)} ${num(r)} 0 0 1 ${num(r)} ${num(-r)}z`
  );
};
/** Four-point sparkle centred on (cx, cy): outer radius r, waist k (0..1). */
export const sparkle = (cx, cy, r, k = 0.22) => {
  const w = r * k;
  return (
    `M${num(cx)} ${num(cy - r)}C${num(cx + w * 0.4)} ${num(cy - w)} ${num(cx + w)} ${num(cy - w * 0.4)} ${num(cx + r)} ${num(cy)}` +
    `C${num(cx + w)} ${num(cy + w * 0.4)} ${num(cx + w * 0.4)} ${num(cy + w)} ${num(cx)} ${num(cy + r)}` +
    `C${num(cx - w * 0.4)} ${num(cy + w)} ${num(cx - w)} ${num(cy + w * 0.4)} ${num(cx - r)} ${num(cy)}` +
    `C${num(cx - w)} ${num(cy - w * 0.4)} ${num(cx - w * 0.4)} ${num(cy - w)} ${num(cx)} ${num(cy - r)}z`
  );
};
/** Soft blob through n points around (cx, cy) with radii rs (closed Catmull-Rom spline). */
export const blob = (cx, cy, rs, rot = 0) => {
  const n = rs.length;
  const pts = rs.map((r, i) => {
    const a = rot + (i / n) * Math.PI * 2;
    return [cx + Math.cos(a) * r, cy + Math.sin(a) * r];
  });
  let d = `M${num(pts[0][0])} ${num(pts[0][1])}`;
  for (let i = 0; i < n; i++) {
    const p0 = pts[(i - 1 + n) % n], p1 = pts[i], p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n];
    const c1 = [p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6];
    const c2 = [p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6];
    d += `C${num(c1[0])} ${num(c1[1])} ${num(c2[0])} ${num(c2[1])} ${num(p2[0])} ${num(p2[1])}`;
  }
  return d + "z";
};

// ---------------------------------------------------------------- path data normaliser

function tokenize(d) {
  const re = /([MmLlHhVvCcSsQqTtAaZz])|(-?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)/g;
  const out = [];
  let m;
  while ((m = re.exec(d))) out.push(m[1] ? m[1] : parseFloat(m[2]));
  return out;
}

const ARGC = { M: 2, L: 2, H: 1, V: 1, C: 6, S: 4, Q: 4, T: 2, A: 7, Z: 0 };

/** Arc endpoint parameterisation -> cubic segments (absolute). */
function arcToCubics(x1, y1, rx, ry, phiDeg, fa, fs, x2, y2) {
  if (rx === 0 || ry === 0) return [[x1, y1, x2, y2, x2, y2]];
  const phi = (phiDeg * Math.PI) / 180, cos = Math.cos(phi), sin = Math.sin(phi);
  const dx = (x1 - x2) / 2, dy = (y1 - y2) / 2;
  const x1p = cos * dx + sin * dy, y1p = -sin * dx + cos * dy;
  rx = Math.abs(rx); ry = Math.abs(ry);
  const lam = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry);
  if (lam > 1) { rx *= Math.sqrt(lam); ry *= Math.sqrt(lam); }
  const num_ = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p;
  const den = rx * rx * y1p * y1p + ry * ry * x1p * x1p;
  let co = Math.sqrt(Math.max(0, num_ / den));
  if (fa === fs) co = -co;
  const cxp = (co * rx * y1p) / ry, cyp = (-co * ry * x1p) / rx;
  const cx = cos * cxp - sin * cyp + (x1 + x2) / 2, cy = sin * cxp + cos * cyp + (y1 + y2) / 2;
  const ang = (ux, uy, vx, vy) => {
    const a = Math.atan2(ux * vy - uy * vx, ux * vx + uy * vy);
    return a;
  };
  let t1 = ang(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry);
  let dt = ang((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry);
  if (!fs && dt > 0) dt -= 2 * Math.PI;
  if (fs && dt < 0) dt += 2 * Math.PI;
  const segs = Math.ceil(Math.abs(dt) / (Math.PI / 2) - 1e-9);
  const out = [];
  const step = dt / segs;
  const k = (4 / 3) * Math.tan(step / 4);
  const pt = (t) => [cx + rx * Math.cos(t) * cos - ry * Math.sin(t) * sin, cy + rx * Math.cos(t) * sin + ry * Math.sin(t) * cos];
  const der = (t) => [-rx * Math.sin(t) * cos - ry * Math.cos(t) * sin, -rx * Math.sin(t) * sin + ry * Math.cos(t) * cos];
  for (let i = 0; i < segs; i++) {
    const a = t1 + i * step, b = a + step;
    const p0 = pt(a), p3 = pt(b), d0 = der(a), d3 = der(b);
    out.push([p0[0] + k * d0[0], p0[1] + k * d0[1], p3[0] - k * d3[0], p3[1] - k * d3[1], p3[0], p3[1]]);
  }
  return out;
}

/** Normalise SVG path data to absolute [op, ...args] with op in M L C Q Z. */
export function normalize(d) {
  const t = tokenize(d);
  const ops = [];
  let i = 0, cmd = null, cx = 0, cy = 0, sx = 0, sy = 0, lastC = null, lastQ = null;
  while (i < t.length) {
    if (typeof t[i] === "string") cmd = t[i++];
    else if (cmd === null) throw new Error(`path data must start with a command: ${d}`);
    const up = cmd.toUpperCase(), rel = cmd !== up;
    if (up === "Z") {
      ops.push(["Z"]); cx = sx; cy = sy; lastC = lastQ = null;
      continue;
    }
    const a = t.slice(i, i + ARGC[up]);
    if (a.length < ARGC[up] || a.some((v) => typeof v !== "number")) throw new Error(`bad args for ${cmd} in: ${d}`);
    i += ARGC[up];
    const ox = rel ? cx : 0, oy = rel ? cy : 0;
    let nc = null, nq = null;
    switch (up) {
      case "M":
        cx = a[0] + ox; cy = a[1] + oy; sx = cx; sy = cy; ops.push(["M", cx, cy]);
        cmd = rel ? "l" : "L";
        break;
      case "L": cx = a[0] + ox; cy = a[1] + oy; ops.push(["L", cx, cy]); break;
      case "H": cx = a[0] + (rel ? cx : 0); ops.push(["L", cx, cy]); break;
      case "V": cy = a[0] + (rel ? cy : 0); ops.push(["L", cx, cy]); break;
      case "C": {
        const c = [a[0] + ox, a[1] + oy, a[2] + ox, a[3] + oy, a[4] + ox, a[5] + oy];
        ops.push(["C", ...c]); nc = [c[2], c[3]]; cx = c[4]; cy = c[5];
        break;
      }
      case "S": {
        const r = lastC ? [2 * cx - lastC[0], 2 * cy - lastC[1]] : [cx, cy];
        const c = [r[0], r[1], a[0] + ox, a[1] + oy, a[2] + ox, a[3] + oy];
        ops.push(["C", ...c]); nc = [c[2], c[3]]; cx = c[4]; cy = c[5];
        break;
      }
      case "Q": {
        const c = [a[0] + ox, a[1] + oy, a[2] + ox, a[3] + oy];
        ops.push(["Q", ...c]); nq = [c[0], c[1]]; cx = c[2]; cy = c[3];
        break;
      }
      case "T": {
        const r = lastQ ? [2 * cx - lastQ[0], 2 * cy - lastQ[1]] : [cx, cy];
        const c = [r[0], r[1], a[0] + ox, a[1] + oy];
        ops.push(["Q", ...c]); nq = r; cx = c[2]; cy = c[3];
        break;
      }
      case "A": {
        const x2 = a[5] + ox, y2 = a[6] + oy;
        for (const c of arcToCubics(cx, cy, a[0], a[1], a[2], a[3] ? 1 : 0, a[4] ? 1 : 0, x2, y2)) ops.push(["C", ...c]);
        cx = x2; cy = y2;
        break;
      }
    }
    lastC = nc; lastQ = nq;
  }
  return ops;
}

/** 2x3 affine from an SVG transform list (translate, scale, rotate, matrix). */
export function parseTransform(s) {
  let m = [1, 0, 0, 1, 0, 0];
  const mul = (a, b) => [a[0] * b[0] + a[2] * b[1], a[1] * b[0] + a[3] * b[1], a[0] * b[2] + a[2] * b[3], a[1] * b[2] + a[3] * b[3], a[0] * b[4] + a[2] * b[5] + a[4], a[1] * b[4] + a[3] * b[5] + a[5]];
  const re = /(\w+)\(([^)]*)\)/g;
  let x;
  while ((x = re.exec(s || ""))) {
    const v = x[2].split(/[\s,]+/).filter(Boolean).map(Number);
    let t;
    if (x[1] === "translate") t = [1, 0, 0, 1, v[0], v[1] || 0];
    else if (x[1] === "scale") t = [v[0], 0, 0, v[1] ?? v[0], 0, 0];
    else if (x[1] === "rotate") {
      const a = (v[0] * Math.PI) / 180, c = Math.cos(a), s2 = Math.sin(a), px = v[1] || 0, py = v[2] || 0;
      t = [c, s2, -s2, c, px - c * px + s2 * py, py - s2 * px - c * py];
    } else if (x[1] === "matrix") t = v;
    else throw new Error(`unsupported transform ${x[1]}`);
    m = mul(m, t);
  }
  return m;
}

export function applyTransform(ops, m) {
  const p = (x, y) => [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]];
  return ops.map((o) => {
    if (o[0] === "Z") return o;
    const out = [o[0]];
    for (let i = 1; i < o.length; i += 2) out.push(...p(o[i], o[i + 1]));
    return out;
  });
}

export const opsToD = (ops) => ops.map((o) => o[0] + o.slice(1).map(num).join(" ")).join("");
