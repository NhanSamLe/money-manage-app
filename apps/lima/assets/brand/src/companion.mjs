// The shared MoMa + LiMa companion: a small cream "sunrise sprout" spirit. Neutral body, accent crest/cheeks/props.
// 120 x 120 art in four layers so Flutter can animate them: body (breathes), eyes (blink), face, props (float).
// Accent tokens ($a1..$a4 light to deep) are swapped per accent: sunrise (LiMa) or emerald (MoMa).
import { circle, ellipse, sparkle } from "./kit.mjs";
import { lin } from "./scenes.mjs";

export const ACCENTS = {
  sunrise: { $a1: "#FFC24B", $a2: "#FF7A6B", $a3: "#FF4FA0", $a4: "#9B5CFF" },
  emerald: { $a1: "#B1E5B6", $a2: "#5CC79B", $a3: "#2FA383", $a4: "#21896E" },
};

const INK = "#2A2238";
const CREAM = lin(60, 36, 60, 104, [[0, "#FFF9F1"], [1, "#F1DFCD"]]);
const accentGrad = (x1, y1, x2, y2) => lin(x1, y1, x2, y2, [[0, "$a1"], [0.5, "$a2"], [1, "$a4"]]);

const P = (d, fill, o = {}) => ({ d, fill, ...o });
const St = (d, stroke, sw, o = {}) => ({ d, stroke, sw, ...o });
const outlined = (d, o = {}) => ({ d, fill: CREAM, stroke: INK, sw: 2, so: 0.16, ...o });

// ---------------------------------------------------------------- parts
const BODY = "M60 36c22 0 36 16 36 36 0 18-14 28-36 28S24 90 24 72c0-20 14-36 36-36z";
const feet = [P(ellipse(47, 100.5, 8, 4.5) + ellipse(73, 100.5, 8, 4.5), "#E6D0BC")];
const crest = [
  P("M60 37c-2.5-9-10-14-18-12.5 1.5 8.5 9 13.5 18 12.5z", accentGrad(42, 25, 60, 37)),
  P("M60 37c1-11 9.5-18.5 21-17-1 10.5-9.5 17.5-21 17z", accentGrad(81, 20, 60, 37)),
];
const arm = (cx, cy, rot) => outlined(ellipse(cx, cy, 6, 9.5), { t: `rotate(${rot} ${cx} ${cy})` });
const armsDown = [arm(25.5, 79, 24), arm(94.5, 79, -24)];
const body = (arms = armsDown, extra = []) => [...feet, outlined(BODY), ...crest, ...extra, ...arms];

const cheeks = P(ellipse(41.5, 77, 5.5, 3.2) + ellipse(78.5, 77, 5.5, 3.2), "$a3", { op: 0.4 });
const glint = (x, y) => P(circle(x + 1.6, y - 2.3, 1.7), "#FFFFFF");
const eyesOpen = (dx = 0, dy = 0, rl = 1, rr = 1) => [
  P(ellipse(49 + dx, 68 + dy, 4.6 * rl, 6 * rl) + ellipse(71 + dx, 68 + dy, 4.6 * rr, 6 * rr), INK),
  glint(49 + dx, 68 + dy),
  glint(71 + dx, 68 + dy),
];
const eyesHappy = [St("M44 69q5-7 10 0M66 69q5-7 10 0", INK, 3)];
const eyesClosed = [St("M44 67q5 5 10 0M66 67q5 5 10 0", INK, 3)];
const smile = St("M55 78q5 5 10 0", INK, 2.6);
const bigSmile = P("M53 77h14c0 5-3 8.5-7 8.5s-7-3.5-7-8.5z", INK);
const tongue = P("M56.5 83.5q3.5-3 7 0q-3.5 2.5-7 0z", "$a3");

// ---------------------------------------------------------------- states
const S = (layers, o = {}) => ({ eyeY: 68, blinks: true, ...o, ...layers });

export const COMPANION = {
  idle: S({ body: body(), eyes: eyesOpen(), face: [cheeks, smile], props: [] }),

  wave: S({
    body: body([arm(25.5, 79, 24), arm(97, 54, -38)]),
    eyes: eyesOpen(),
    face: [cheeks, bigSmile, tongue],
    props: [
      St("M106 40q5 6 2 13M111 35q8 9 3 20", "$a2", 2.4, { op: 0.8 }),
      P(circle(20, 30, 7), accentGrad(13, 23, 27, 37)),
      St("M20 18v3M8 30h3M11.5 21.5l2 2M28.5 21.5l-2 2", "$a1", 2.2),
    ],
  }),

  thinking: S({
    body: body([arm(25.5, 79, 24), arm(70, 86, 40)]),
    eyes: eyesOpen(2, -2),
    face: [cheeks, St("M55 80q5-3 9-.5", INK, 2.6)],
    props: [P(circle(90, 42, 3), "$a2", { op: 0.5 }), P(circle(98, 31, 4.5), "$a2", { op: 0.6 }), P(circle(108, 17, 7), "$a3", { op: 0.7 })],
  }),

  talking: S({
    body: body(),
    eyes: eyesOpen(),
    face: [cheeks, P("M54.5 77h11c0 4.5-2.5 7.5-5.5 7.5s-5.5-3-5.5-7.5z", INK), tongue],
    props: [St("M101 60l7-4M103 68h8.5M101 76l7 4", "$a3", 2.6)],
  }),

  celebrate: S(
    {
      body: body([arm(24, 54, 36), arm(96, 54, -36)]),
      eyes: eyesHappy,
      face: [cheeks, bigSmile, tongue],
      props: [
        P(sparkle(16, 28, 7, 0.26), "$a1"),
        P(sparkle(104, 22, 8, 0.26), "$a2"),
        P(sparkle(108, 92, 5, 0.26), "$a4"),
        ...[[34, 18, 20, "$a3"], [84, 12, -30, "$a1"], [12, 62, 50, "$a4"], [110, 62, -20, "$a2"]].map(([x, y, r, c]) =>
          P(`M${x - 2.2} ${y - 5}h4.4v10h-4.4z`, c, { t: `rotate(${r} ${x} ${y})` }),
        ),
      ],
    },
    { blinks: false },
  ),

  sleepy: S(
    {
      body: body(),
      eyes: eyesClosed,
      face: [cheeks, P(ellipse(60, 80, 2.6, 2.2), INK)],
      props: [
        St("M90 34h8l-8 9h8", "$a4", 2.6),
        St("M102 18h6l-6 7h6", "$a4", 2.2, { op: 0.6 }),
        P("M22 26a9 9 0 1 0 10 12 7 7 0 0 1-10-12z", "$a1"),
      ],
    },
    { blinks: false },
  ),

  concerned: S({
    body: body([arm(25.5, 79, 24), arm(94.5, 79, -24)]),
    eyes: eyesOpen(0, 1),
    face: [cheeks, St("M43 59.5l9.5-3M77 59.5l-9.5-3", INK, 2.4), St("M54 81q3-3 6 0t6 0", INK, 2.4)],
    props: [P("M91 50c0-4 4-8.5 4-8.5s4 4.5 4 8.5a4 4 0 0 1-8 0z", "#6E9BFF", { op: 0.85 })],
  }),

  curious: S({
    body: body([arm(25.5, 79, 24), arm(94.5, 79, -24)]),
    eyes: eyesOpen(1, 0, 1.12, 0.92),
    face: [cheeks, St("M66 57l9.5-2.5", INK, 2.4), P(ellipse(60, 80, 3, 3.2), INK)],
    props: [
      P("M88 16h20a7 7 0 0 1 7 7v8a7 7 0 0 1-7 7h-12l-6 5v-5h-2a7 7 0 0 1-7-7v-8a7 7 0 0 1 7-7z", accentGrad(81, 16, 115, 43)),
      P(circle(91, 27, 2) + circle(98, 27, 2) + circle(105, 27, 2), "#FFFFFF"),
    ],
  }),

  proud: S(
    {
      body: body([arm(25.5, 79, 24), arm(66, 85, 50)], [P(sparkle(52, 88, 7, 0.32), accentGrad(45, 81, 59, 95))]),
      eyes: eyesHappy,
      face: [cheeks, St("M54 77q6 6 12 0", INK, 2.6)],
      props: [P(sparkle(18, 40, 6, 0.26), "$a1"), P(sparkle(102, 30, 7, 0.26), "$a2"), P(sparkle(96, 12, 3.5, 0.26), "$a4")],
    },
    { blinks: false },
  ),

  supportive: S({
    body: body([arm(44, 88, 60), arm(76, 88, -60)], []),
    eyes: eyesOpen(0, 1, 0.95, 0.95),
    face: [cheeks, St("M44 58l9-3M76 58l-9-3", INK, 2.2), St("M56 79q4 3 8 0", INK, 2.4), P("M38 74c0-2.5 2-5 2-5s2 2.5 2 5a2 2 0 0 1-4 0z", "#6E9BFF", { op: 0.8 })],
    props: [P("M60 98c-7-4.5-12-8.5-12-13.5a5.5 5.5 0 0 1 12-2 5.5 5.5 0 0 1 12 2c0 5-5 9-12 13.5z", accentGrad(48, 80, 72, 98))],
  }),

  listening: S({
    body: body([arm(25.5, 79, 24), arm(96, 62, -60)]),
    eyes: eyesOpen(-1.5, -1.5),
    face: [cheeks, smile],
    props: [St("M104 56a10 10 0 0 1 0 14M110 50a18 18 0 0 1 0 26", "$a3", 2.6), St("M115.5 45a26 26 0 0 1 0 36", "$a3", 2.6, { op: 0.45 })],
  }),

  offline: S(
    {
      body: body(),
      eyes: eyesClosed,
      face: [cheeks, P(ellipse(60, 80, 2.4, 2), INK)],
      props: [
        P("M20 112a10 10 0 0 1 1-20 15 15 0 0 1 27-6 13 13 0 0 1 22 1 12 12 0 0 1 22 5 10 10 0 0 1 9 20z", lin(20, 84, 20, 112, [[0, "#ECE7F6"], [1, "#CFC6E4"]])),
        St("M20 112h81", "#B9AED6", 2),
        St("M92 30h8l-8 9h8", "$a4", 2.6, { op: 0.7 }),
      ],
    },
    { blinks: false },
  ),
};

export const COMPANION_NAMES = [
  ["Nắng", "Ấm áp, dậy sớm nhất nhà, luôn là người chào bạn buổi sáng."],
  ["Mầm", "Kiên nhẫn, thích nhìn từng thói quen nhỏ và từng khoản tiết kiệm lớn lên."],
  ["Đốm", "Tò mò, hay hỏi, nhớ dai từng quán bạn ghé và từng món bạn mua."],
  ["Sương", "Dịu dàng, nói ít, nghe nhiều, hợp những tối cần một người ngồi cạnh."],
  ["Bơ", "Lém lỉnh, hay đùa, nhắc chi tiêu mà không làm bạn thấy bị la."],
];

/** Elements of a state with accent tokens resolved. */
export function resolveCompanion(layers, accent) {
  const map = ACCENTS[accent];
  const col = (v) => (typeof v === "string" && v.startsWith("$") ? map[v] : v);
  const grad = (g) => (g && typeof g === "object" ? { ...g, stops: g.stops.map(([o, c, a]) => (a == null ? [o, col(c)] : [o, col(c), a])) } : col(g));
  const fix = (els) => els.map((e) => ({ ...e, fill: grad(e.fill), stroke: grad(e.stroke) }));
  return { body: fix(layers.body), eyes: fix(layers.eyes), face: fix(layers.face), props: fix(layers.props) };
}
