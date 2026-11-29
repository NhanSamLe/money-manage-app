import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import 'art_model.dart';
import 'lima_art_data.g.dart';

export 'lima_art_data.g.dart' show CompanionState;

/// Accent of the shared companion: sunrise for LiMa, emerald for MoMa.
enum CompanionAccent { sunrise, emerald }

/// The shared MoMa + LiMa companion. `Companion(state: CompanionState.wave, size: 96, accent: CompanionAccent.sunrise)`.
///
/// Idle loop: a slow breath (4 s) with a blink near its end and floating props. A state change plays a 280 ms bounce.
/// With animations disabled (or [animate] false) it is a still image.
class Companion extends StatefulWidget {
  const Companion({
    super.key,
    this.state = CompanionState.idle,
    this.size = 96,
    this.accent = CompanionAccent.sunrise,
    this.animate = true,
    this.semanticLabel,
  });
  final CompanionState state;
  final double size;
  final CompanionAccent accent;
  final bool animate;
  final String? semanticLabel;

  @override
  State<Companion> createState() => _CompanionState();
}

class _CompanionState extends State<Companion> with TickerProviderStateMixin {
  late final AnimationController _idle = AnimationController(vsync: this, duration: const Duration(seconds: 4));
  late final AnimationController _bounce = AnimationController(vsync: this, duration: const Duration(milliseconds: 280), value: 1);
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(Companion old) {
    super.didUpdateWidget(old);
    _sync();
    if (old.state != widget.state && !_still) _bounce.forward(from: 0);
  }

  void _sync() {
    _still = !widget.animate || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (_still) {
      _idle
        ..stop()
        ..value = 0;
      _bounce.value = 1;
    } else if (!_idle.isAnimating) {
      _idle.repeat();
    }
  }

  @override
  void dispose() {
    _idle.dispose();
    _bounce.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pose = widget.accent == CompanionAccent.sunrise ? widget.state.sunrise : widget.state.emerald;
    final p = context.lima;
    final style = ArtStyle(
      ink: p.ink,
      knock: p.surface,
      sun: LimaGradients.sunrise,
      roles: context.brightness == Brightness.dark ? artRolesDark : artRolesLight,
    );
    final art = SizedBox.square(
      dimension: widget.size,
      child: CustomPaint(painter: _CompanionPainter(pose, style, _idle, _bounce)),
    );
    return Semantics(
      label: widget.semanticLabel,
      image: widget.semanticLabel != null,
      child: ExcludeSemantics(child: art),
    );
  }
}

class _CompanionPainter extends CustomPainter {
  _CompanionPainter(this.pose, this.style, this.idle, this.bounce) : super(repaint: Listenable.merge([idle, bounce]));
  final CompanionPose pose;
  final ArtStyle style;
  final Animation<double> idle;
  final Animation<double> bounce;

  static final _bounceCurve = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: .9, end: 1.06).chain(CurveTween(curve: Curves.easeOut)), weight: 55),
    TweenSequenceItem(tween: Tween(begin: 1.06, end: 1.0).chain(CurveTween(curve: Curves.easeInOut)), weight: 45),
  ]);

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.shortestSide / 120;
    final t = idle.value;
    final breath = math.sin(t * 2 * math.pi);
    final b = _bounceCurve.transform(bounce.value);
    // blink: eyes close and open between 90 % and 96 % of the loop
    final blink = pose.blinks && t > .9 && t < .96 ? 1 - math.sin((t - .9) / .06 * math.pi) * .9 : 1.0;

    canvas.save();
    canvas.scale(k);
    // bounce + breath around the feet (60, 104)
    canvas.translate(60, 104);
    canvas.scale(b * (1 - .012 * breath), b * (1 + .025 * breath));
    canvas.translate(-60, -104);
    drawArt(canvas, pose.body, style);
    drawArt(canvas, pose.face, style);
    canvas.save();
    canvas.translate(0, pose.eyeY);
    canvas.scale(1, blink);
    canvas.translate(0, -pose.eyeY);
    drawArt(canvas, pose.eyes, style);
    canvas.restore();
    canvas.restore();

    canvas.save();
    canvas.scale(k);
    canvas.translate(0, -2 * (breath + 1) / 2);
    drawArt(canvas, pose.props, style);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CompanionPainter old) => old.pose != pose || old.style != style;
}
