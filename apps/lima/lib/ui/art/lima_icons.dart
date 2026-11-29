import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import 'art_model.dart';
import 'lima_art_data.g.dart';

export 'lima_art_data.g.dart' show LimaIcons;

/// A LiMa line icon: 24 px grid, round [LimaIconSpec.stroke]. Optional sunrise [duotone] fill (art gallery), flat
/// [flatFill] and the sun [dot] (list tiles).
///
/// `LimaIcon(LimaIcons.journal)` uses the ambient [IconTheme] (size, colour) and falls back to the LiMa ink.
/// [gradient] replaces the sunrise used by the duotone and by active nav icons; [knockColor] is the cut-out colour of
/// active nav icons (defaults to the surface colour).
class LimaIcon extends StatelessWidget {
  const LimaIcon(this.icon, {super.key, this.size, this.color, this.gradient, this.duotone, this.duoOpacity, this.knockColor, this.semanticLabel, this.dot = false, this.flatFill});

  final LimaIcons icon;
  final double? size;
  final Color? color;
  final Gradient? gradient;
  /// Sunrise duotone fill behind the lines (off unless asked for).
  final bool? duotone;

  /// Draw the small sunrise dot at the icon's anchor ([LimaIcons.dot]); list tiles turn it on.
  final bool dot;

  /// Flat fill of the icon colour behind the lines (opacity); null = none.
  final double? flatFill;
  final double? duoOpacity;
  final Color? knockColor;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final theme = IconTheme.of(context);
    final s = size ?? theme.size ?? 24;
    final dark = context.brightness == Brightness.dark;
    final ink = color ?? theme.color ?? p.ink;
    final flat = flatFill != null;
    final duo = flat || (duotone ?? false);
    final style = ArtStyle(
      ink: ink,
      knock: knockColor ?? p.surface,
      sun: gradient ?? LimaGradients.sunrise,
      duotone: duo,
      duoOpacity: duoOpacity ?? (flat ? flatFill! : (dark ? .42 : .32)),
      duoColor: flat ? ink : null,
      strokeScale: LimaIconSpec.strokeScale,
    );
    final art = SizedBox.square(
      dimension: s,
      child: CustomPaint(
        painter: ArtPainter(icon.art, style),
        foregroundPainter: dot ? _SunDot(icon.dot, LimaIconSpec.dotColor(context.brightness)) : null,
      ),
    );
    if (semanticLabel == null) return ExcludeSemantics(child: art);
    return Semantics(
      label: semanticLabel,
      image: true,
      child: ExcludeSemantics(child: art),
    );
  }
}

/// The logo's sun as a small dot at the icon's anchor (24 px grid, may sit just outside it: the tile has room).
class _SunDot extends CustomPainter {
  _SunDot(this.at, this.color);
  final ({double x, double y}) at;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.shortestSide / 24;
    canvas.drawCircle(Offset(at.x * k, at.y * k), LimaIconSpec.dotRadius * k, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_SunDot old) => old.at != at || old.color != color;
}
