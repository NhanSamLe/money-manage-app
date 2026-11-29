import 'package:material_ui/material_ui.dart';

import '../app/theme/lima_tokens.dart';

/// The LiMa logo, drawn as vectors with the launcher icon's geometry (512-unit space,
/// `android/app/src/main/res/drawable/ic_launcher_foreground.xml`): a white "L" rising at the foot with a small cream
/// sun dot, on the sunrise rounded tile. The only logo in the app (About, sign-in, splash, lock screen).
///
/// [tile] false draws the mark alone (white on a sunrise or dark surface, e.g. the lock screen). [sun] 0..1 lifts the
/// sun dot from the L's foot to its place (splash animation); 1 = at rest.
class LimaLogo extends StatelessWidget {
  const LimaLogo({super.key, this.size = 88, this.tile = true, this.sun = 1, this.semanticLabel = 'LiMa'});
  final double size;
  final bool tile;
  final double sun;
  final String? semanticLabel;

  /// Tile corner radius as a fraction of the size (the brand sheet's 116 / 512).
  static const cornerRadius = 116 / 512;

  /// Sun dot colour (brand sheet: #FFF6C7).
  static const sunColor = Color(0xFFFFF6C7);

  @override
  Widget build(BuildContext context) {
    final art = SizedBox.square(dimension: size, child: CustomPaint(painter: _LogoPainter(tile: tile, sun: sun.clamp(0, 1).toDouble())));
    if (semanticLabel == null) return ExcludeSemantics(child: art);
    return Semantics(label: semanticLabel, image: true, child: ExcludeSemantics(child: art));
  }
}

class _LogoPainter extends CustomPainter {
  _LogoPainter({required this.tile, required this.sun});
  final bool tile;
  final double sun;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.shortestSide / 512;
    canvas.scale(k);
    if (tile) {
      const box = Rect.fromLTWH(0, 0, 512, 512);
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(512 * LimaLogo.cornerRadius)),
        Paint()..shader = LimaGradients.sunrise.createShader(box),
      );
    }
    final l = Path()
      ..moveTo(176, 128)
      ..lineTo(176, 330)
      ..cubicTo(176, 362, 192, 376, 226, 376)
      ..lineTo(300, 376)
      ..cubicTo(340, 376, 366, 356, 384, 318);
    canvas.drawPath(
      l,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 58
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    if (sun > 0) {
      // Rises from the foot of the L (384, 318) to its place (392, 150).
      final c = Offset.lerp(const Offset(384, 318), const Offset(392, 150), sun)!;
      canvas.drawCircle(c, 40, Paint()..color = LimaLogo.sunColor.withValues(alpha: sun));
    }
  }

  @override
  bool shouldRepaint(_LogoPainter old) => old.tile != tile || old.sun != sun;
}
