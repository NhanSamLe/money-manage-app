import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// Vector art compiled from `assets/brand/src` (see `lima_art_data.g.dart`). Every shape is a path of absolute ops:
/// 0 = moveTo(x, y), 1 = lineTo(x, y), 2 = cubicTo(x1, y1, x2, y2, x, y), 3 = quadraticBezierTo(x1, y1, x, y), 4 = close.
class ArtDrawing {
  const ArtDrawing(this.width, this.height, this.shapes, {this.gradients = const []});
  final double width;
  final double height;
  final List<ArtShape> shapes;
  final List<ArtGradient> gradients;
}

class ArtShape {
  const ArtShape(this.ops, {this.fill, this.stroke, this.strokeWidth = 0, this.opacity = 1, this.strokeOpacity = 1});
  final List<double> ops;
  final ArtPaint? fill;
  final ArtPaint? stroke;
  final double strokeWidth;
  final double opacity;

  /// Extra opacity of the stroke only (soft outlines).
  final double strokeOpacity;
}

/// One companion state, layered for animation: [body] breathes, [eyes] blink around [eyeY], [props] float.
class CompanionPose {
  const CompanionPose({required this.body, required this.eyes, required this.face, required this.props, required this.eyeY, required this.blinks});
  final ArtDrawing body;
  final ArtDrawing eyes;
  final ArtDrawing face;
  final ArtDrawing props;
  final double eyeY;
  final bool blinks;
}

/// One sky of [LimaBackdrop]: vertical base gradient plus soft glow blobs.
class BackdropFrame {
  const BackdropFrame({required this.top, required this.bottom, required this.blobs, this.stars = false});
  final int top;
  final int bottom;
  final List<BackdropBlob> blobs;
  final bool stars;
}

/// A glow at ([x], [y]) (fractions of the canvas) with radius [r] (fraction of the longest side), colour ARGB.
class BackdropBlob {
  const BackdropBlob(this.x, this.y, this.r, this.color);
  final double x;
  final double y;
  final double r;
  final int color;
}

/// Colour roles resolved at paint time. Icons: [ink], [duo], [accent], [knock]. Scenes: [paper], [line], [shade], [mist].
enum ArtRole { ink, duo, accent, knock, paper, line, shade, mist }

class ArtPaint {
  const ArtPaint.color(int this.color)
      : gradient = null,
        role = null;
  const ArtPaint.gradient(int this.gradient)
      : color = null,
        role = null;
  const ArtPaint.role(ArtRole this.role)
      : color = null,
        gradient = null;
  final int? color;
  final int? gradient;
  final ArtRole? role;
}

class ArtGradient {
  const ArtGradient.linear(this.coords, this.colors, this.stops) : radial = false;
  const ArtGradient.radial(this.coords, this.colors, this.stops) : radial = true;
  final bool radial;

  /// linear: x1, y1, x2, y2. radial: cx, cy, r (drawing units).
  final List<double> coords;
  final List<int> colors;
  final List<double> stops;

  ui.Shader shader(double opacity) {
    final cs = [for (final c in colors) _fade(Color(c), opacity)];
    return radial
        ? ui.Gradient.radial(Offset(coords[0], coords[1]), coords[2], cs, stops)
        : ui.Gradient.linear(Offset(coords[0], coords[1]), Offset(coords[2], coords[3]), cs, stops);
  }
}

Color _fade(Color c, double o) => o >= 1 ? c : c.withValues(alpha: c.a * o);

/// How the roles of a drawing are coloured.
class ArtStyle {
  const ArtStyle({
    required this.ink,
    required this.knock,
    required this.sun,
    this.duoOpacity = .35,
    this.duotone = true,
    this.roles = const {},
    this.strokeScale = 1,
    this.duoColor,
  });

  final Color ink;
  final Color knock;

  /// Gradient used by [ArtRole.duo] and [ArtRole.accent], laid over the drawing's box.
  final Gradient sun;
  final double duoOpacity;
  final bool duotone;

  /// Scene roles (ARGB).
  final Map<ArtRole, int> roles;

  /// Multiplies every stroke width (icon styles draw thinner or bolder lines than the 1.75 px source).
  final double strokeScale;

  /// When set, [ArtRole.duo] is this flat colour (at [duoOpacity]) instead of the sunrise gradient.
  final Color? duoColor;

  @override
  bool operator ==(Object other) =>
      other is ArtStyle && other.ink == ink && other.knock == knock && other.sun == sun && other.duoOpacity == duoOpacity && other.duotone == duotone && identical(other.roles, roles) &&
      other.strokeScale == strokeScale && other.duoColor == duoColor;

  @override
  int get hashCode => Object.hash(ink, knock, sun, duoOpacity, duotone, identityHashCode(roles), strokeScale, duoColor);
}

final _paths = Expando<Path>('artPath');

Path artPath(ArtShape s) => _paths[s] ??= _build(s.ops);

Path _build(List<double> o) {
  final p = Path();
  var i = 0;
  while (i < o.length) {
    switch (o[i].toInt()) {
      case 0:
        p.moveTo(o[i + 1], o[i + 2]);
        i += 3;
      case 1:
        p.lineTo(o[i + 1], o[i + 2]);
        i += 3;
      case 2:
        p.cubicTo(o[i + 1], o[i + 2], o[i + 3], o[i + 4], o[i + 5], o[i + 6]);
        i += 7;
      case 3:
        p.quadraticBezierTo(o[i + 1], o[i + 2], o[i + 3], o[i + 4]);
        i += 5;
      default:
        p.close();
        i += 1;
    }
  }
  return p;
}

/// Paints an [ArtDrawing] scaled to fit (contain) or fill (cover, cropped) the canvas.
class ArtPainter extends CustomPainter {
  ArtPainter(this.art, this.style, {this.fit = BoxFit.contain, this.alignment = Alignment.center});
  final ArtDrawing art;
  final ArtStyle style;
  final BoxFit fit;
  final Alignment alignment;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final sx = size.width / art.width, sy = size.height / art.height;
    final k = switch (fit) {
      BoxFit.cover => sx > sy ? sx : sy,
      BoxFit.fill => 0.0,
      _ => sx < sy ? sx : sy,
    };
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    if (k == 0) {
      canvas.scale(sx, sy);
    } else {
      final dw = art.width * k, dh = art.height * k;
      canvas.translate((size.width - dw) / 2 * (1 + alignment.x), (size.height - dh) / 2 * (1 + alignment.y));
      canvas.scale(k);
    }
    drawArt(canvas, art, style);
    canvas.restore();
  }

  @override
  bool shouldRepaint(ArtPainter old) => old.art != art || old.style != style || old.fit != fit || old.alignment != alignment;
}

/// Draws [art] in its own units (the caller sets up the transform).
void drawArt(Canvas canvas, ArtDrawing art, ArtStyle style) {
  final box = Rect.fromLTWH(art.width * .125, art.height * .125, art.width * .75, art.height * .75);
  for (final s in art.shapes) {
    final f = s.fill, st = s.stroke;
    if (f != null) _draw(canvas, art, style, s, f, PaintingStyle.fill, box);
    if (st != null) _draw(canvas, art, style, s, st, PaintingStyle.stroke, box);
  }
}

void _draw(Canvas canvas, ArtDrawing art, ArtStyle style, ArtShape s, ArtPaint p, PaintingStyle mode, Rect box) {
    final paint = Paint()
      ..style = mode
      ..isAntiAlias = true;
    if (mode == PaintingStyle.stroke) {
      paint
        ..strokeWidth = s.strokeWidth * style.strokeScale
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
    }
    var o = mode == PaintingStyle.stroke ? s.opacity * s.strokeOpacity : s.opacity;
    if (p.gradient != null) {
      paint.shader = art.gradients[p.gradient!].shader(o);
    } else if (p.color != null) {
      paint.color = _fade(Color(p.color!), o);
    } else {
      switch (p.role!) {
        case ArtRole.ink:
          paint.color = _fade(style.ink, o);
        case ArtRole.knock:
          paint.color = _fade(style.knock, o);
        case ArtRole.duo:
          if (!style.duotone) return;
          o *= style.duoOpacity;
          if (style.duoColor != null) {
            paint.color = _fade(style.duoColor!, o);
          } else {
            paint.shader = style.sun.withOpacity(o).createShader(box);
          }
        case ArtRole.accent:
          paint.shader = style.sun.withOpacity(o).createShader(box);
        case ArtRole.paper || ArtRole.line || ArtRole.shade || ArtRole.mist:
          paint.color = _fade(Color(style.roles[p.role] ?? 0x00000000), o);
      }
    }
    canvas.drawPath(artPath(s), paint);
}
