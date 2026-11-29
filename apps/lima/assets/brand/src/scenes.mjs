// LiMa illustrations (240 x 200) and header art (360 x 140), hand-written in the icon language: soft sunrise
// gradients, rounded geometry, a round "sun buddy" character. No text inside images.
// Colours that must follow the theme use roles: @paper (cards, pages), @line (lines drawn on paper),
// @shade (ground shadow), @mist (soft fills that should stay quiet on both backgrounds).
import { blob, circle, ellipse, rect, sparkle } from "./kit.mjs";

export const C = {
  amber: "#FFC24B",
  coral: "#FF7A6B",
  pink: "#FF4FA0",
  violet: "#9B5CFF",
  indigo: "#6D43F0",
  deep: "#2B1F55",
  lilac: "#C9B8FF",
  peach: "#FFD3BE",
  white: "#FFFFFF",
  blue: "#6E9BFF",
  mint: "#3DD68C",
};

/** Linear / radial gradient (user space). stops: [offset, colour, opacity?]. */
export const lin = (x1, y1, x2, y2, stops) => ({ type: "linear", x1, y1, x2, y2, stops });
export const rad = (cx, cy, r, stops) => ({ type: "radial", cx, cy, r, stops });
const sunrise = (x1, y1, x2, y2) => lin(x1, y1, x2, y2, [[0, C.amber], [0.38, C.coral], [0.7, C.pink], [1, C.violet]]);
const warm = (x1, y1, x2, y2) => lin(x1, y1, x2, y2, [[0, C.amber], [1, C.coral]]);
const dusk = (x1, y1, x2, y2) => lin(x1, y1, x2, y2, [[0, C.pink], [1, C.violet]]);
const night = (x1, y1, x2, y2) => lin(x1, y1, x2, y2, [[0, C.violet], [1, C.indigo]]);

const P = (d, fill, o = {}) => ({ d, fill, ...o });
const St = (d, stroke, sw, o = {}) => ({ d, stroke, sw, ...o });

// ---------------------------------------------------------------- shared pieces
const halo = (cx = 120, cy = 96, r = 92) =>
  P(circle(cx, cy, r), rad(cx, cy, r, [[0, C.coral, 0.3], [0.55, C.pink, 0.13], [1, C.violet, 0]]));
const ground = (cx = 120, cy = 174, rx = 66, ry = 7) => P(ellipse(cx, cy, rx, ry), "@shade");
const twinkle = (x, y, r, color = C.amber, op = 1) => P(sparkle(x, y, r, 0.26), color, { op });
const dot = (x, y, r, color, op = 1) => P(circle(x, y, r), color, { op });

/** The round sun buddy. mood: happy | calm | sleep | worried | cheer */
function buddy(cx, cy, r, mood = "calm") {
  const s = r / 30;
  const out = [
    P(circle(cx, cy, r), lin(cx - r, cy - r, cx + r, cy + r, [[0, C.amber], [0.5, C.coral], [1, C.pink]])),
    P(ellipse(cx - 11 * s, cy - 14 * s, 8 * s, 4.5 * s), C.white, { op: 0.45, t: `rotate(-32 ${cx - 11 * s} ${cy - 14 * s})` }),
    P(ellipse(cx - 15 * s, cy + 6 * s, 4.5 * s, 2.8 * s) + ellipse(cx + 15 * s, cy + 6 * s, 4.5 * s, 2.8 * s), C.pink, { op: 0.45 }),
  ];
  const ex = 9 * s, ey = cy - 2 * s;
  const eye = (x) => {
    if (mood === "happy" || mood === "cheer") return St(`M${x - 3.6 * s} ${ey + 1 * s}q${3.6 * s} ${-5 * s} ${7.2 * s} 0`, C.deep, 2.6 * s);
    if (mood === "sleep") return St(`M${x - 3.6 * s} ${ey - 0.5 * s}q${3.6 * s} ${4 * s} ${7.2 * s} 0`, C.deep, 2.4 * s);
    return P(ellipse(x, ey, 2.4 * s, 3.1 * s), C.deep);
  };
  out.push(eye(cx - ex), eye(cx + ex));
  if (mood === "worried") out.push(St(`M${cx - 13 * s} ${cy - 10 * s}l${6 * s} ${-2.5 * s}M${cx + 13 * s} ${cy - 10 * s}l${-6 * s} ${-2.5 * s}`, C.deep, 2.2 * s));
  const my = cy + 9 * s;
  if (mood === "happy") out.push(St(`M${cx - 6 * s} ${my}q${6 * s} ${6 * s} ${12 * s} 0`, C.deep, 2.6 * s));
  if (mood === "cheer") out.push(P(`M${cx - 7 * s} ${my - 1 * s}h${14 * s}c0 ${5 * s} ${-3 * s} ${7.5 * s} ${-7 * s} ${7.5 * s}s${-7 * s} ${-2.5 * s} ${-7 * s} ${-7.5 * s}z`, C.deep));
  if (mood === "calm") out.push(St(`M${cx - 4.5 * s} ${my}q${4.5 * s} ${3.6 * s} ${9 * s} 0`, C.deep, 2.4 * s));
  if (mood === "sleep") out.push(P(ellipse(cx, my + 1 * s, 2.4 * s, 2 * s), C.deep));
  if (mood === "worried") out.push(St(`M${cx - 5 * s} ${my + 2 * s}q${2.5 * s} ${-3 * s} ${5 * s} 0t${5 * s} 0`, C.deep, 2.4 * s));
  return out;
}

const confetti = (items) =>
  items.map(([x, y, rot, color]) => P(rect(x - 2.5, y - 6, 5, 12, 2.5), color, { t: `rotate(${rot} ${x} ${y})` }));

// ---------------------------------------------------------------- illustrations
export const ILLUSTRATIONS = {
  // ---------- empty states
  emptySchedule: [
    halo(),
    P(circle(176, 52, 22), warm(156, 32, 196, 72)),
    ground(),
    P(rect(62, 54, 116, 112, 20), "@paper"),
    P("M82 54h76a20 20 0 0 1 20 20v8H62v-8a20 20 0 0 1 20-20z", sunrise(62, 54, 178, 82)),
    P(rect(88, 42, 9, 22, 4.5) + rect(143, 42, 9, 22, 4.5), night(88, 42, 152, 64)),
    ...[0, 1, 2, 3].flatMap((i) => [0, 1, 2].map((j) => dot(86 + i * 22.6, 102 + j * 20, 4, "@line"))),
    P(circle(108.6, 122, 8.5), "none", { stroke: C.coral, sw: 3 }),
    P(circle(172, 152, 17), dusk(155, 135, 189, 169)),
    St("M172 145v14M165 152h14", C.white, 3.5),
    twinkle(50, 70, 7, C.amber),
    twinkle(198, 104, 5, C.violet, 0.7),
  ],

  emptyHabits: [
    halo(),
    ground(120, 176, 54, 6),
    P(circle(120, 98, 58), "none", { stroke: "@line", sw: 10 }),
    P("M120 40a58 58 0 0 1 50.2 29", "none", { stroke: sunrise(120, 40, 170, 69), sw: 10 }),
    P("M98 118h44l-5 34a8 8 0 0 1-8 7h-18a8 8 0 0 1-8-7z", sunrise(98, 118, 142, 159)),
    P(rect(94, 112, 52, 11, 5.5), dusk(94, 112, 146, 123)),
    St("M120 112V86", C.coral, 4),
    P("M120 96c-3-13-14-19-26-17 2 12 12 19 26 17z", warm(94, 79, 120, 96)),
    P("M120 88c3-14 14-21 28-19-2 13-13 21-28 19z", dusk(120, 69, 148, 88)),
    twinkle(181, 58, 7, C.amber),
    twinkle(56, 132, 5, C.pink, 0.8),
  ],

  emptyJournal: [
    halo(),
    ground(120, 174, 72, 7),
    P("M46 66q37-9 74 2 37-11 74-2v94q-37-9-74 2-37-11-74-2z", sunrise(46, 60, 194, 166)),
    P("M52 62q34-8 68 4v92q-34-12-68-4z", "@paper"),
    P("M188 62q-34-8-68 4v92q34-12 68-4z", "@paper"),
    St("M120 66v92", "@line", 2),
    St("M64 86q24-5 44 1M64 104q24-5 44 1M64 122q16-3 30 0", "@line", 3),
    P("M150 106c-6-7-16-1-10 7l10 9 10-9c6-8-4-14-10-7z", dusk(140, 100, 160, 122)),
    P("M168 30l14 8-38 66-9 4 1-10z", night(150, 30, 182, 108)),
    P("M168 30l14 8 3-6a4 4 0 0 0-1.5-5.5l-5-3a4 4 0 0 0-5.5 1.5z", C.amber),
    twinkle(60, 44, 6, C.amber),
  ],

  emptyMoments: [
    halo(),
    ground(120, 176, 70, 7),
    P(rect(58, 50, 84, 100, 10), "@paper", { t: "rotate(-10 100 100)" }),
    P(rect(66, 58, 68, 62, 6), lin(66, 58, 66, 120, [[0, C.lilac], [1, C.violet, 0.8]]), { t: "rotate(-10 100 100)" }),
    P(rect(100, 44, 88, 106, 10), "@paper", { t: "rotate(8 144 97)" }),
    P(rect(108, 52, 72, 66, 6), lin(108, 52, 108, 118, [[0, C.amber], [0.55, C.coral], [1, C.pink]]), { t: "rotate(8 144 97)" }),
    P(circle(150, 86, 12), C.white, { op: 0.85, t: "rotate(8 144 97)" }),
    P("M108 106q18-16 36-6t36-4v16a6 6 0 0 1-6 6h-60a6 6 0 0 1-6-6z", night(108, 96, 180, 124), { t: "rotate(8 144 97)" }),
    P(rect(120, 128, 40, 5, 2.5), "@line", { t: "rotate(8 144 97)" }),
    twinkle(196, 46, 8, C.amber),
    twinkle(46, 120, 5, C.violet, 0.7),
  ],

  emptyPlaces: [
    halo(),
    ground(120, 176, 74, 7),
    P("M40 74l46-14 52 14 62-14v92l-62 14-52-14-46 14z", "@paper"),
    P("M86 60l52 14v92l-52-14z", "@mist"),
    St("M40 74l46-14 52 14 62-14v92l-62 14-52-14-46 14z", "@line", 2),
    ...[[58, 136], [72, 128], [86, 124], [100, 122], [114, 120]].map(([x, y]) => dot(x, y, 3, C.coral, 0.75)),
    P("M146 132s-26-21-26-43a26 26 0 0 1 52 0c0 22-26 43-26 43z", sunrise(120, 63, 172, 132)),
    P(circle(146, 89, 10), C.white),
    P(ellipse(146, 136, 12, 3.5), "@shade"),
    twinkle(186, 46, 7, C.amber),
  ],

  noNotifications: [
    halo(),
    ground(118, 174, 50, 6),
    P("M84 136v-38a34 34 0 0 1 68 0v38l10 12H74z", sunrise(74, 64, 162, 148)),
    P(ellipse(104, 86, 7, 13), C.white, { op: 0.35, t: "rotate(20 104 86)" }),
    P(rect(110, 52, 16, 12, 6), dusk(110, 52, 126, 64)),
    P("M106 152a12 12 0 0 0 24 0z", night(106, 152, 130, 164)),
    St("M168 52h14l-14 16h14", C.violet, 4, { op: 0.85 }),
    St("M188 30h9l-9 10h9", C.violet, 3, { op: 0.55 }),
    P("M58 60a14 14 0 1 0 16 18 11 11 0 0 1-16-18z", C.amber),
  ],

  offline: [
    halo(),
    ground(120, 174, 64, 6),
    P("M78 148a30 30 0 0 1-4-59.7A42 42 0 0 1 154 80a34 34 0 0 1 4 68z", lin(70, 50, 170, 150, [[0, C.lilac], [1, C.violet]])),
    P(ellipse(98, 92, 14, 7), C.white, { op: 0.4, t: "rotate(-20 98 92)" }),
    St("M102 114q6 5 12 0M126 114q6 5 12 0", C.deep, 3.2),
    P(ellipse(120, 128, 3.5, 3), C.deep),
    St("M176 62a26 26 0 0 1 22 12M182 52a40 40 0 0 1 30 18", C.coral, 4, { op: 0.4 }),
    St("M172 44l40 40", C.coral, 4),
    twinkle(48, 64, 6, C.amber, 0.8),
  ],

  error: [
    halo(),
    ground(120, 176, 46, 6),
    ...buddy(120, 112, 46, "worried"),
    P("M172 84c0-6 6-12 6-12s6 6 6 12a6 6 0 0 1-12 0z", C.blue, { op: 0.85 }),
    St("M58 52a20 20 0 1 0 20-4", C.violet, 4.5),
    P("M80 38l2 14-13-4z", C.violet),
    twinkle(190, 140, 5, C.amber),
  ],

  allDone: [
    halo(),
    ground(120, 178, 44, 6),
    ...buddy(120, 106, 46, "cheer"),
    P(circle(162, 66, 17), lin(145, 49, 179, 83, [[0, C.mint], [1, "#1F9D55"]])),
    St("M154 66l6 6 11-12", C.white, 4),
    ...confetti([[56, 52, 20, C.amber], [74, 30, -30, C.pink], [186, 120, 40, C.violet], [196, 40, -15, C.coral], [44, 112, 60, C.violet], [140, 24, 10, C.amber]]),
  ],

  // ---------- onboarding
  welcome: [
    halo(120, 112, 100),
    P(circle(120, 110, 40), sunrise(80, 70, 160, 150)),
    P(circle(120, 110, 54), rad(120, 110, 54, [[0.7, C.amber, 0.25], [1, C.amber, 0]])),
    St("M120 42v-14M76 62l-10-10M164 62l10-10M52 104H38M188 104h14", C.amber, 5, { op: 0.8 }),
    P("M22 158c0-5 3-8 8-10 32-12 60-14 94-3 34 10 58 0 84-9 6-2 12 2 12 8v22a8 8 0 0 1-8 8H30a8 8 0 0 1-8-8z", dusk(20, 120, 220, 176)),
    P("M22 168c0-4 3-7 7-8 34-10 72-12 110-4 30 6 50 2 70-4 6-2 11 2 11 7v8a8 8 0 0 1-8 8H30a8 8 0 0 1-8-8z", night(20, 150, 220, 176)),
    P(ellipse(120, 182, 92, 5), "@shade"),
    P(ellipse(60, 54, 16, 6) + ellipse(72, 49, 10, 6), C.white, { op: 0.6 }),
    twinkle(196, 74, 6, C.white, 0.9),
  ],

  secure: [
    halo(),
    ground(120, 178, 56, 7),
    P("M120 30l52 20v38c0 34-22 62-52 72-30-10-52-38-52-72V50z", sunrise(68, 30, 172, 160)),
    P("M120 40l42 16v32c0 28-18 51-42 60z", C.white, { op: 0.14 }),
    St("M98 116a26 26 0 0 1 46-22", C.white, 4.5),
    St("M106 130c-3-7-4-14-4-22a18 18 0 0 1 36 0c0 3 0 6-.5 9", C.white, 4.5),
    St("M120 108c0 12 2.5 22 7.5 30", C.white, 4.5),
    P(rect(160, 126, 40, 32, 10), "@paper"),
    ...[0, 1, 2].map((i) => dot(170 + i * 10, 142, 3.4, i < 2 ? C.indigo : "@line")),
    twinkle(52, 60, 7, C.amber),
  ],

  rhythm: [
    halo(),
    P(circle(120, 100, 62), "@paper"),
    P("M120 50a50 50 0 0 1 43.3 25", "none", { stroke: C.amber, sw: 12 }),
    P("M163.3 75a50 50 0 0 1 0 50", "none", { stroke: C.blue, sw: 12 }),
    P("M163.3 125a50 50 0 0 1-23.3 20.8", "none", { stroke: C.mint, sw: 12 }),
    P("M120 150a50 50 0 0 1-43.3-25", "none", { stroke: C.pink, sw: 12, op: 0.85 }),
    P("M76.7 125a50 50 0 0 1 0-50", "none", { stroke: C.indigo, sw: 12 }),
    St("M120 100l20-20", C.deep, 4.5),
    St("M120 100v-28", C.coral, 4.5),
    P(circle(120, 100, 6), C.deep),
    P(circle(120, 28, 13), warm(107, 15, 133, 41)),
    P("M200 104a14 14 0 1 0 0 18 10 10 0 0 1 0-18z", C.violet),
    twinkle(44, 70, 6, C.amber),
  ],

  permissions: [
    halo(),
    ground(120, 178, 46, 6),
    P(rect(86, 28, 68, 140, 16), night(86, 28, 154, 168)),
    P(rect(92, 36, 56, 124, 11), "@paper"),
    P(rect(100, 52, 40, 8, 4) + rect(100, 66, 28, 6, 3), "@line"),
    P(circle(58, 66, 20), sunrise(38, 46, 78, 86)),
    St("M52 72v-7a6 6 0 0 1 12 0v7l2 3H50zM56 79h4", C.white, 2.8),
    P(circle(184, 82, 20), dusk(164, 62, 204, 102)),
    P("M184 94s-8-6.5-8-13a8 8 0 0 1 16 0c0 6.5-8 13-8 13z", C.white),
    P(circle(176, 146, 16), warm(160, 130, 192, 162)),
    St("M169 146l5 5 9-10", C.white, 3.2),
    St("M78 70l14 4M164 86l-12 2M162 140l-10-4", "@line", 3),
  ],

  ready: [
    halo(120, 90, 96),
    P(circle(120, 66, 28), sunrise(92, 38, 148, 94)),
    P("M20 96h200v6H20z", "@mist"),
    P("M108 102h24l46 72H62z", lin(120, 102, 120, 174, [[0, C.lilac, 0.6], [1, C.violet, 0.9]])),
    St("M120 112v8M120 132v12M120 156v14", C.white, 4, { op: 0.9 }),
    St("M170 120v-34", C.deep, 3),
    P("M170 86l22 8-22 8z", sunrise(170, 86, 192, 102)),
    ...confetti([[52, 54, 24, C.amber], [70, 30, -20, C.pink], [188, 48, 35, C.violet], [206, 140, -30, C.coral]]),
    twinkle(44, 124, 6, C.violet, 0.8),
  ],
};

// ---------------------------------------------------------------- header art (transparent, art weighted to the right)
const hHalo = (cx, cy, r, c1 = C.coral, c2 = C.violet) => P(circle(cx, cy, r), rad(cx, cy, r, [[0, c1, 0.28], [0.6, c2, 0.1], [1, c2, 0]]));

export const HEADERS = {
  today: [
    hHalo(290, 92, 112, C.amber, C.pink),
    P(circle(290, 104, 34), sunrise(256, 70, 324, 138)),
    St("M290 52v-12M252 70l-9-8M328 70l9-8", C.amber, 4.5, { op: 0.7 }),
    P("M170 140q60-46 120-24t70-6v30z", dusk(170, 100, 360, 140), { op: 0.9 }),
    P("M220 140q50-24 90-14t50-4v18z", night(220, 120, 360, 140)),
    P(ellipse(212, 44, 18, 6) + ellipse(226, 39, 11, 6), C.white, { op: 0.55 }),
    twinkle(160, 30, 5, C.amber, 0.7),
  ],
  habits: [
    hHalo(286, 70, 110),
    P(circle(286, 72, 44), "none", { stroke: "@line", sw: 9 }),
    P("M286 28a44 44 0 0 1 41.8 57.6", "none", { stroke: sunrise(286, 28, 330, 86), sw: 9 }),
    P(circle(286, 72, 26), "none", { stroke: "@line", sw: 7 }),
    P("M286 46a26 26 0 0 1 0 52", "none", { stroke: dusk(286, 46, 312, 98), sw: 7 }),
    P(circle(286, 72, 9), warm(277, 63, 295, 81)),
    P(circle(212, 110, 14), "none", { stroke: C.amber, sw: 5, op: 0.6 }),
    twinkle(344, 22, 6, C.amber),
    twinkle(196, 40, 4, C.violet, 0.6),
  ],
  journal: [
    hHalo(280, 74, 116, C.pink, C.violet),
    P(rect(232, 30, 74, 92, 12), "@paper", { t: "rotate(-8 269 76)" }),
    P(rect(262, 22, 74, 92, 12), "@paper", { t: "rotate(6 299 68)" }),
    St("M276 50h44M276 64h44M276 78h30", "@line", 3.5, { t: "rotate(6 299 68)" }),
    P("M332 70l10 6-26 46-7 3 1-8z", night(300, 96, 340, 160)),
    St("M178 112q20-16 40-4t40-6", C.coral, 3.5, { op: 0.55 }),
    twinkle(204, 34, 6, C.amber),
  ],
  memories: [
    hHalo(286, 78, 116, C.coral, C.pink),
    P(rect(228, 34, 62, 72, 8), "@paper", { t: "rotate(-9 259 70)" }),
    P(rect(234, 40, 50, 44, 5), lin(234, 40, 234, 84, [[0, C.lilac], [1, C.violet]]), { t: "rotate(-9 259 70)" }),
    P(rect(280, 30, 62, 72, 8), "@paper", { t: "rotate(7 311 66)" }),
    P(rect(286, 36, 50, 44, 5), lin(286, 36, 286, 80, [[0, C.amber], [1, C.pink]]), { t: "rotate(7 311 66)" }),
    P(circle(318, 52, 7), C.white, { op: 0.85, t: "rotate(7 311 66)" }),
    ...[[188, 118], [202, 112], [216, 110], [230, 112]].map(([x, y]) => dot(x, y, 2.6, C.coral, 0.6)),
    P("M252 132s-14-11-14-23a14 14 0 0 1 28 0c0 12-14 23-14 23z", sunrise(238, 95, 266, 132)),
    P(circle(252, 109, 5), C.white),
  ],
  settings: [
    hHalo(288, 70, 110, C.violet, C.pink),
    P(rect(232, 34, 96, 26, 13), "@paper"),
    P(circle(315, 47, 9), sunrise(306, 38, 324, 56)),
    P(rect(214, 74, 96, 26, 13), "@paper"),
    P(circle(227, 87, 9), "@line"),
    St("M248 122h92", "@line", 5),
    St("M248 122h50", dusk(248, 122, 298, 122), 5),
    P(circle(298, 122, 8), warm(290, 114, 306, 130)),
    P(blob(186, 40, [12, 10, 13, 9, 12, 11], 0.4), C.amber, { op: 0.35 }),
    twinkle(346, 100, 5, C.amber),
  ],
};
