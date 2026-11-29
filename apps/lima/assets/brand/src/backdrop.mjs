// LimaBackdrop key frames: one sky per time of day and brightness. Blob = [x, y, radius, colour, alpha], where
// x, y are fractions of the canvas and radius a fraction of its longest side. Shared by Flutter and the HTML preview.
import { C } from "./scenes.mjs";

export const BACKDROP = {
  // hour of day at which this key frame is exact (the widget blends between neighbours)
  dawn: {
    hour: 6.5,
    light: { top: "#FFE6D6", bottom: "#FFF7F2", stars: false, blobs: [[0.12, 0.06, 0.55, C.amber, 0.5], [0.92, 0.2, 0.5, C.coral, 0.32], [0.25, 0.78, 0.6, C.pink, 0.12], [0.88, 0.9, 0.5, C.violet, 0.12]] },
    dark: { top: "#2A1826", bottom: "#120F1F", stars: false, blobs: [[0.12, 0.06, 0.55, C.amber, 0.24], [0.92, 0.2, 0.5, C.coral, 0.26], [0.25, 0.78, 0.6, C.pink, 0.12], [0.88, 0.9, 0.5, C.violet, 0.22]] },
  },
  midday: {
    hour: 12.5,
    light: { top: "#FFF6E8", bottom: "#FFF7F2", stars: false, blobs: [[0.55, -0.04, 0.6, C.amber, 0.42], [0.06, 0.42, 0.5, C.coral, 0.14], [0.94, 0.58, 0.55, C.lilac, 0.34], [0.3, 0.96, 0.5, C.pink, 0.08]] },
    dark: { top: "#1C1834", bottom: "#120F1F", stars: false, blobs: [[0.55, -0.04, 0.6, C.violet, 0.3], [0.06, 0.42, 0.5, C.amber, 0.12], [0.94, 0.58, 0.55, "#A68BFF", 0.18], [0.3, 0.96, 0.5, C.pink, 0.1]] },
  },
  sunset: {
    hour: 18,
    light: { top: "#FFE2EA", bottom: "#FFF5F3", stars: false, blobs: [[0.88, 0.1, 0.55, C.pink, 0.32], [0.08, 0.24, 0.5, C.coral, 0.34], [0.62, 0.72, 0.6, C.violet, 0.16], [0.14, 0.96, 0.45, C.amber, 0.16]] },
    dark: { top: "#2C1432", bottom: "#140F22", stars: false, blobs: [[0.88, 0.1, 0.55, C.pink, 0.3], [0.08, 0.24, 0.5, C.coral, 0.22], [0.62, 0.72, 0.6, C.violet, 0.26], [0.14, 0.96, 0.45, C.amber, 0.1]] },
  },
  night: {
    hour: 21.5,
    light: { top: "#EFE8FF", bottom: "#FFF7F2", stars: false, blobs: [[0.18, 0.08, 0.55, C.violet, 0.28], [0.9, 0.32, 0.5, C.indigo, 0.14], [0.5, 0.92, 0.6, C.pink, 0.1], [0.82, 0.78, 0.4, C.lilac, 0.28]] },
    dark: { top: "#0B0919", bottom: "#120F1F", stars: true, blobs: [[0.18, 0.08, 0.55, C.violet, 0.3], [0.9, 0.32, 0.5, C.indigo, 0.3], [0.5, 0.92, 0.6, C.pink, 0.08], [0.82, 0.78, 0.4, C.blue, 0.12]] },
  },
};
