import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import 'art_model.dart';
import 'lima_art_data.g.dart';

export 'lima_art_data.g.dart' show LimaFeatureArt, LimaHeaderKind, LimaIllustrationKind;

ArtStyle _sceneStyle(BuildContext context) {
  final p = context.lima;
  return ArtStyle(ink: p.ink, knock: p.surface, sun: LimaGradients.sunrise, roles: context.brightness == Brightness.dark ? artRolesDark : artRolesLight);
}

/// Empty-state / onboarding illustration (240 x 200 art). `LimaIllustration(LimaIllustrationKind.emptyJournal)`.
/// Fades and lifts in once (220 ms) unless animations are disabled.
class LimaIllustration extends StatelessWidget {
  const LimaIllustration(this.kind, {super.key, this.width = 200, this.semanticLabel, this.animate = true});
  final LimaIllustrationKind kind;
  final double width;
  final String? semanticLabel;
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final art = kind.art;
    Widget child = SizedBox(
      width: width,
      height: width * art.height / art.width,
      child: CustomPaint(painter: ArtPainter(art, _sceneStyle(context))),
    );
    final still = !animate || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (!still) {
      child = TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: LimaMotion.normal,
        curve: LimaMotion.curve,
        builder: (_, t, c) => Opacity(
          opacity: t,
          child: Transform.translate(offset: Offset(0, 8 * (1 - t)), child: c),
        ),
        child: child,
      );
    }
    if (semanticLabel == null) return ExcludeSemantics(child: child);
    return Semantics(
      label: semanticLabel,
      image: true,
      child: ExcludeSemantics(child: child),
    );
  }
}

/// Static header art (360 x 140, transparent, art on the right): fills the width, cropped to [height].
/// `LimaHeaderArt(LimaHeaderKind.today)`.
class LimaHeaderArt extends StatelessWidget {
  const LimaHeaderArt(this.kind, {super.key, this.height = 140});
  final LimaHeaderKind kind;
  final double height;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: ArtPainter(kind.art, _sceneStyle(context), fit: BoxFit.cover, alignment: Alignment.centerRight),
      ),
    ),
  );
}
