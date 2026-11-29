import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../ui/lima_logo.dart';
import '../lock/lock_controller.dart';
import '../lock/lock_services.dart';
import '../onboarding/onboarding_store.dart';

/// Short launch animation continuing the native splash (same logo, same background): the sun rises over the logo,
/// "LiMa" and the tagline fade in, while the session and the lock settings load. Then: signed out → sign-in,
/// first run on this phone → setup, otherwise Hôm nay. Signed-in owners never see the sign-in page flash.
class SplashPage extends ConsumerStatefulWidget {
  const SplashPage({super.key, this.minDuration = const Duration(milliseconds: 1100)});
  final Duration minDuration;
  @override
  ConsumerState<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends ConsumerState<SplashPage> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1000))..forward();

  @override
  void initState() {
    super.initState();
    _route();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _route() async {
    final started = DateTime.now();
    final signedIn = ref.read(lockSignedInProvider)();
    var target = '/signin';
    if (signedIn) {
      try {
        await ref.read(lockControllerProvider.notifier).ready;
      } catch (_) {}
      target = await homeOrSetup(ref);
    }
    final wait = widget.minDuration - DateTime.now().difference(started);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
    if (mounted) context.go(target);
  }

  double _seg(double a, double b, [Curve c = Curves.easeOutCubic]) => c.transform(((_c.value - a) / (b - a)).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Scaffold(
      backgroundColor: p.bg,
      body: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final sun = _seg(0.1, 0.6, Curves.easeOutBack);
          final word = _seg(0.4, 0.8);
          final tag = _seg(0.6, 1.0);
          return Stack(fit: StackFit.expand, children: [
            Opacity(
              opacity: _seg(0, .5),
              child: DecoratedBox(
                decoration: BoxDecoration(gradient: RadialGradient(center: const Alignment(0, -.2), radius: .9, colors: [p.blobWarm, p.bg.withValues(alpha: 0)])),
              ),
            ),
            Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                // The sun rises from the logo's foot to its place.
                LimaLogo(key: const ValueKey('splash-logo'), size: 112, sun: sun),
                const SizedBox(height: LimaSpace.l),
                Opacity(
                  opacity: word,
                  child: Transform.translate(
                    offset: Offset(0, 12 * (1 - word)),
                    child: Text('LiMa', style: TextStyle(fontSize: 36, fontWeight: FontWeight.w800, letterSpacing: -1, color: p.ink)),
                  ),
                ),
                Opacity(opacity: tag, child: Text('Sống đúng nhịp của bạn', style: TextStyle(fontSize: LimaType.body, color: p.muted))),
              ]),
            ),
          ]);
        },
      ),
    );
  }
}
