import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import 'art_model.dart';
import 'lima_art_data.g.dart';

export 'lima_art_data.g.dart' show LimaIcons;

/// A LiMa icon: 24 px grid, 1.75 px round stroke, optional sunrise duotone.
///
/// `LimaIcon(LimaIcons.journal)` uses the ambient [IconTheme] (size, colour) and falls back to the LiMa ink.
/// [gradient] replaces the sunrise used by the duotone and by active nav icons; [knockColor] is the cut-out colour of
/// active nav icons (defaults to the surface colour).
class LimaIcon extends StatelessWidget {
  const LimaIcon(this.icon, {super.key, this.size, this.color, this.gradient, this.duotone = true, this.duoOpacity, this.knockColor, this.semanticLabel});

  final LimaIcons icon;
  final double? size;
  final Color? color;
  final Gradient? gradient;
  final bool duotone;
  final double? duoOpacity;
  final Color? knockColor;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final theme = IconTheme.of(context);
    final s = size ?? theme.size ?? 24;
    final dark = context.brightness == Brightness.dark;
    final style = ArtStyle(
      ink: color ?? theme.color ?? p.ink,
      knock: knockColor ?? p.surface,
      sun: gradient ?? LimaGradients.sunrise,
      duotone: duotone,
      duoOpacity: duoOpacity ?? (dark ? .42 : .32),
    );
    final art = SizedBox.square(
      dimension: s,
      child: CustomPaint(painter: ArtPainter(icon.art, style)),
    );
    if (semanticLabel == null) return ExcludeSemantics(child: art);
    return Semantics(
      label: semanticLabel,
      image: true,
      child: ExcludeSemantics(child: art),
    );
  }
}
