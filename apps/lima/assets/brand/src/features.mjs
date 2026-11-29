// LiMa feature icons (48 x 48): colourful flat illustrated icons for feature entry points (feature grids, onboarding,
// empty states, Today shortcuts), drawn on a soft neutral blob by LimaFeatureIcon. List and settings rows use the line
// icons (icons.mjs) instead. Owner-approved set (Hôm nay ... Tài sản) plus Tổng kết, Bơ, Địa điểm, Thông báo.
import { circle, ellipse, rect } from "./kit.mjs";

const P = (d, fill, o = {}) => ({ d, fill, ...o });
const St = (d, stroke, sw, o = {}) => ({ d, stroke, sw, ...o });

const amber = "#FFC24B";
const coral = "#FF7A6B";
const pink = "#FF4FA0";
const violet = "#9B5CFF";
const indigo = "#6D43F0";
const lilac = "#B98CFF";
const mist = "#E7DEF7";
const white = "#FFFFFF";
const green = "#1F9D55";
const ink = "#1B1630";

export const FEATURES = {
  today: [
    P("M4 34c6-7 14-10 20-10s14 3 20 10z", "#FF8FB8"),
    P(circle(24, 22, 9), coral),
    P(circle(24, 22, 5), amber),
    St("M24 7v4M12 12l3 3M36 12l-3 3", amber, 2.4),
    P("M30 30h12a4 4 0 0 0-4-5 5 5 0 0 0-8 5z", white),
  ],
  calendar: [
    P(rect(8, 11, 32, 28, 6), white),
    P("M8 17a6 6 0 0 1 6-6h20a6 6 0 0 1 6 6v3H8z", pink),
    P(rect(15, 7, 4, 8, 2), violet),
    P(rect(29, 7, 4, 8, 2), violet),
    P(rect(14, 25, 5, 5, 1.5), mist),
    P(rect(21.5, 25, 5, 5, 1.5), coral),
    P(rect(29, 25, 5, 5, 1.5), mist),
    P(rect(14, 32, 5, 4, 1.5), mist),
  ],
  habits: [
    P("M24 40c-8 0-13-5-13-12 0-6 5-10 7-16 2 4 4 5 6 5 0-4 2-7 5-9 1 6 8 10 8 20 0 7-5 12-13 12z", coral),
    P("M24 40c-4 0-7-3-7-7 0-4 4-6 5-10 2 3 4 4 5 4 1 3 4 4 4 7 0 4-3 6-7 6z", amber),
    P(circle(36, 35, 7), green),
    St("M32.8 35l2.2 2.2 4.2-4.4", white, 2.2),
  ],
  journal: [
    P(rect(11, 7, 26, 34, 4), violet),
    P(rect(14, 7, 23, 34, 3), lilac),
    P(rect(17, 12, 15, 10, 2), white, { op: 0.9 }),
    P("M29 7h5v12l-2.5-2-2.5 2z", pink),
    P("M33 30l7-7 3 3-7 7-4 1z", amber),
    St("M40 23l3 3", coral, 2.4),
  ],
  vault: [
    St("M16 21v-4a8 8 0 0 1 16 0v4", amber, 4),
    P(rect(10, 20, 28, 21, 6), indigo),
    P(circle(18, 31, 2.2) + circle(24, 31, 2.2) + circle(30, 31, 2.2), white),
    P(circle(37, 14, 5), pink),
    St("M35 14h4M37 12v4", white, 1.8),
  ],
  memories: [
    P(rect(8, 12, 20, 24, 3), lilac, { t: "rotate(-10 18 24)" }),
    P(rect(18, 10, 21, 25, 3), white, { t: "rotate(8 28 22)" }),
    P(rect(21, 13, 15, 12, 2), amber, { t: "rotate(8 28 19)" }),
    P(circle(31, 17, 2.4), white),
    P("M28 40s-6-3.6-6-8a3.3 3.3 0 0 1 6-1.8A3.3 3.3 0 0 1 34 32c0 4.4-6 8-6 8z", pink),
  ],
  health: [
    P("M24 40S9 31 9 19a8 8 0 0 1 15-4 8 8 0 0 1 15 4c0 12-15 21-15 21z", "#FF5C7A"),
    St("M12 24h7l3-5 4 9 3-5h7", white, 2.4),
  ],
  assets: [
    P(circle(14, 33, 6), ink, { op: 0.85 }),
    P(circle(34, 33, 6), ink, { op: 0.85 }),
    P(circle(14, 33, 2.4) + circle(34, 33, 2.4), amber),
    St("M14 33l6-11h9l5 11", coral, 3.2),
    St("M20 22h-5M27 16h5l2 6", violet, 3),
  ],
  // ---- matching additions
  review: [
    P(rect(9, 27, 8, 13, 3), amber),
    P(rect(20, 19, 8, 21, 3), coral),
    P(rect(31, 11, 8, 29, 3), violet),
    St("M10 20l9-6 7 4 11-10", pink, 2.4),
    P(circle(37, 8, 2.6), pink),
  ],
  companion: [
    P("M24 10c-1-4 1-7 5-8 0 4-2 7-5 8z", "#3DD68C"),
    P("M23 10c-3-2-7-2-9 1 3 2 6 2 9-1z", green),
    P(circle(24, 27, 14), "#FFF1DE"),
    P(ellipse(24, 30, 9, 8), "#FFD9A8"),
    P(circle(19, 24, 1.8) + circle(29, 24, 1.8), ink),
    P(circle(15.5, 29, 2.4) + circle(32.5, 29, 2.4), "#FF8FB8", { op: 0.8 }),
    St("M21.5 29.5c1.4 1.4 3.6 1.4 5 0", ink, 1.8),
    P(circle(24, 33.5, 3.6), coral, { op: 0.9 }),
  ],
  places: [
    P(ellipse(24, 41, 11, 3), lilac, { op: 0.55 }),
    P("M24 41s-13-10.5-13-22a13 13 0 0 1 26 0c0 11.5-13 22-13 22z", pink),
    P(circle(24, 19, 5.5), white),
    P(circle(24, 19, 2.6), amber),
    P(circle(37.5, 9, 3.4), amber),
  ],
  notifications: [
    P("M12.5 33V22a11.5 11.5 0 0 1 23 0v11l3 4h-29z", amber),
    St("M17.5 21a6.5 6.5 0 0 1 4.5-6", white, 2.4, { so: 0.8 }),
    P(circle(24, 40.5, 3.4), coral),
    P(circle(36, 11, 5.5), pink),
    P(circle(36, 11, 2), white),
  ],
};
