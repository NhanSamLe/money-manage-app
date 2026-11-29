import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import 'art_model.dart';
import 'lima_art_data.g.dart';

export 'lima_art_data.g.dart' show BackdropPhase;

/// A resolved sky: base gradient, glows and star visibility.
class BackdropSky {
  const BackdropSky(this.top, this.bottom, this.blobs, this.stars);
  final Color top;
  final Color bottom;
  final List<({Offset at, double r, Color color})> blobs;
  final double stars;

  factory BackdropSky.of(BackdropFrame f) =>
      BackdropSky(Color(f.top), Color(f.bottom), [for (final b in f.blobs) (at: Offset(b.x, b.y), r: b.r, color: Color(b.color))], f.stars ? 1 : 0);

  static BackdropSky lerp(BackdropSky a, BackdropSky b, double t) => BackdropSky(Color.lerp(a.top, b.top, t)!, Color.lerp(a.bottom, b.bottom, t)!, [
    for (var i = 0; i < a.blobs.length; i++)
      (
        at: Offset.lerp(a.blobs[i].at, b.blobs[i].at, t)!,
        r: ui.lerpDouble(a.blobs[i].r, b.blobs[i].r, t)!,
        color: Color.lerp(a.blobs[i].color, b.blobs[i].color, t)!,
      ),
  ], ui.lerpDouble(a.stars, b.stars, t)!);

  /// The sky for an hour of the day (0..24): each phase holds after its key hour, then blends into the next one over
  /// (at most) the 3 hours before it.
  static BackdropSky at(double hour, Brightness b) {
    final keys = [...BackdropPhase.values]..sort((x, y) => x.hour.compareTo(y.hour));
    BackdropSky frame(BackdropPhase p) => BackdropSky.of(b == Brightness.dark ? p.dark : p.light);
    var i = keys.lastIndexWhere((k) => k.hour <= hour);
    if (i < 0) i = keys.length - 1;
    final k0 = keys[i], k1 = keys[(i + 1) % keys.length];
    final span = (k1.hour - k0.hour + 24) % 24;
    final into = (hour - k0.hour + 24) % 24;
    final blend = span * .5 < 3 ? span * .5 : 3.0; // hours spent blending, ending at the next key hour
    final t = ((into - (span - blend)) / blend).clamp(0.0, 1.0);
    return lerp(frame(k0), frame(k1), t * t * (3 - 2 * t));
  }

  static BackdropSky phase(BackdropPhase p, Brightness b) => BackdropSky.of(b == Brightness.dark ? p.dark : p.light);
}

/// Animated ambient sunrise background: slow drifting glows that follow the time of day (warm dawn, bright midday,
/// pink sunset, deep violet night) plus a subtle grain. Cheap (one CustomPainter, ~15 fps repaint, grain cached as a
/// picture) and still when animations are disabled.
///
/// `LimaBackdrop(child: ...)`; [phase] pins a key frame, [time] pins the clock. By default ([glow]) the sky is only a
/// light glow over the top [LimaBackdropSpec.height] of the screen fading into `bg`; `glow: false` paints the full sky
/// (art gallery previews).
class LimaBackdrop extends StatefulWidget {
  const LimaBackdrop({super.key, this.child, this.phase, this.time, this.animate = true, this.grain = true, this.glow = true});
  final bool glow;
  final Widget? child;
  final BackdropPhase? phase;
  final DateTime? time;
  final bool animate;
  final bool grain;

  @override
  State<LimaBackdrop> createState() => _LimaBackdropState();
}

class _LimaBackdropState extends State<LimaBackdrop> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 48));
  final _tick = ValueNotifier<double>(0);
  final _cache = _GrainCache();
  Duration _last = Duration.zero;
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _c.addListener(() {
      final now = _c.lastElapsedDuration ?? Duration.zero;
      if ((now - _last).abs() >= const Duration(milliseconds: 66)) {
        _last = now;
        _tick.value = _c.value;
      }
    });
    // The sky follows the clock: refresh every few minutes when the time is not pinned.
    _clock = Timer.periodic(const Duration(minutes: 5), (_) {
      if (mounted && widget.time == null && widget.phase == null) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(LimaBackdrop old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final still = !widget.animate || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (still) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    _c.dispose();
    _tick.dispose();
    _cache.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final b = context.brightness;
    final now = widget.time ?? DateTime.now();
    final sky = widget.phase != null ? BackdropSky.phase(widget.phase!, b) : BackdropSky.at(now.hour + now.minute / 60, b);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _BackdropPainter(sky, _tick, _cache, grain: widget.grain, dark: b == Brightness.dark, glow: widget.glow ? context.lima.bg : null),
            ),
          ),
        ),
        if (widget.child != null) widget.child! else const SizedBox.expand(),
      ],
    );
  }
}

class _GrainCache {
  Size? size;
  ui.Picture? grain;
  Float32List? stars;

  void dispose() {
    grain?.dispose();
    grain = null;
  }

  void ensure(Size s, bool dark) {
    if (size == s && grain != null) return;
    dispose();
    size = s;
    final rnd = math.Random(7);
    final n = (s.width * s.height / 140).clamp(0, 6000).toInt() * 2;
    final light = Float32List(n), shade = Float32List(n);
    for (var i = 0; i < n; i += 2) {
      light[i] = rnd.nextDouble() * s.width;
      light[i + 1] = rnd.nextDouble() * s.height;
      shade[i] = rnd.nextDouble() * s.width;
      shade[i + 1] = rnd.nextDouble() * s.height;
    }
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRawPoints(
      ui.PointMode.points,
      light,
      Paint()
        ..color = const Color(0x0FFFFFFF)
        ..strokeWidth = 1,
    );
    c.drawRawPoints(
      ui.PointMode.points,
      shade,
      Paint()
        ..color = const Color(0x0A1B1630)
        ..strokeWidth = 1,
    );
    grain = rec.endRecording();
    final st = Float32List(80);
    for (var i = 0; i < st.length; i += 2) {
      st[i] = rnd.nextDouble() * s.width;
      st[i + 1] = rnd.nextDouble() * s.height * .6;
    }
    stars = st;
  }
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter(this.sky, this.tick, this.cache, {required this.grain, required this.dark, this.glow}) : super(repaint: tick);

  /// Page background under a top-only glow; null = the full sky.
  final Color? glow;
  final BackdropSky sky;
  final ValueNotifier<double> tick;
  final _GrainCache cache;
  final bool grain;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    canvas.clipRect(rect);
    final glow = this.glow;
    if (glow != null) {
      // Light glow: the sky only in the top part of the page, faded into the page background.
      canvas.drawRect(rect, Paint()..color = glow);
      canvas.saveLayer(rect, Paint());
    }
    canvas.drawRect(rect, Paint()..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, [sky.top, sky.bottom]));
    final m = math.max(size.width, size.height);
    final a = tick.value * 2 * math.pi;
    for (var i = 0; i < sky.blobs.length; i++) {
      final b = sky.blobs[i];
      final c = Offset(
        b.at.dx * size.width + math.sin(a * (1 + i % 2) + i * 1.3) * size.width * .05,
        b.at.dy * size.height + math.cos(a + i * 2.1) * size.height * .035,
      );
      final r = b.r * m * (1 + .05 * math.sin(a + i));
      final col = b.color;
      canvas.drawCircle(
        c,
        r,
        Paint()..shader = ui.Gradient.radial(c, r, [col, col.withValues(alpha: col.a * .45), col.withValues(alpha: 0)], const [0, .45, 1]),
      );
    }
    cache.ensure(size, dark);
    if (sky.stars > 0 && cache.stars != null) {
      final twinkle = .55 + .2 * math.sin(a * 3);
      canvas.drawRawPoints(
        ui.PointMode.points,
        cache.stars!,
        Paint()
          ..color = Colors.white.withValues(alpha: sky.stars * twinkle)
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round,
      );
    }
    if (glow != null) {
      final k = dark ? LimaBackdropSpec.dark : LimaBackdropSpec.light;
      final h = size.height * LimaBackdropSpec.height;
      canvas.drawRect(
        rect,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = ui.Gradient.linear(Offset.zero, Offset(0, h), [Color.fromRGBO(0, 0, 0, k), Color.fromRGBO(0, 0, 0, k * .45), const Color(0x00000000)], const [0, .5, 1]),
      );
      canvas.restore();
      return; // no grain or stars on the plain page
    }
    if (grain && cache.grain != null) canvas.drawPicture(cache.grain!);
  }

  @override
  bool shouldRepaint(_BackdropPainter old) => old.sky != sky || old.grain != grain || old.dark != dark || old.glow != glow;
}
