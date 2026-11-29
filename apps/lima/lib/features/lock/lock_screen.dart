import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_feedback.dart';
import 'lock_controller.dart';
import 'lock_services.dart';
import 'pin_pad.dart';

/// PIN entry wired to [LockController.checkPin] with the wrong-attempt countdown. [unlock] also clears the app lock on
/// success (lock screen); otherwise it only verifies (settings).
class PinChallenge extends ConsumerStatefulWidget {
  const PinChallenge({super.key, required this.onSuccess, this.unlock = false, this.onBrand = false, this.extraKey});
  final VoidCallback onSuccess;
  final bool unlock;
  final bool onBrand;
  final Widget? extraKey;

  @override
  ConsumerState<PinChallenge> createState() => _PinChallengeState();
}

class _PinChallengeState extends ConsumerState<PinChallenge> {
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _ensureTicker() {
    _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final until = ref.read(lockControllerProvider).coolUntil;
      if (until == null || !until.isAfter(ref.read(lockClockProvider)())) {
        _tick?.cancel();
        _tick = null;
      }
      setState(() {});
    });
  }

  Future<String?> _submit(String pin) async {
    final c = ref.read(lockControllerProvider.notifier);
    final r = widget.unlock ? await c.unlockWithPin(pin) : await c.checkPin(pin);
    if (r.ok) {
      widget.onSuccess();
      return null;
    }
    if (r.relogin) return 'Bạn đã nhập sai quá nhiều lần.\nHãy đăng nhập lại bằng mật khẩu.';
    if (r.waitUntil != null) {
      _ensureTicker();
      return 'Bạn đã nhập sai nhiều lần';
    }
    return 'Mã PIN không đúng. Còn ${r.remaining} lần thử.';
  }

  @override
  Widget build(BuildContext context) {
    final until = ref.watch(lockControllerProvider.select((s) => s.coolUntil));
    final now = ref.read(lockClockProvider)();
    final cooling = until != null && until.isAfter(now);
    if (cooling) _ensureTicker();
    final secs = cooling ? (until.difference(now).inMilliseconds / 1000).ceil() : 0;
    return PinEntry(onCompleted: _submit, enabled: !cooling, message: cooling ? 'Thử lại sau $secs giây' : null, onBrand: widget.onBrand, extraKey: widget.extraKey);
  }
}

/// Full-screen lock on the sunrise gradient: logo, "Nhập mã PIN để mở LiMa", keypad, biometric key (prompts once by
/// itself), "Quên mã PIN?".
class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key, this.onDone});

  /// Standalone use (quick-log overlay): true when unlocked, false after "Quên mã PIN?" or "Hủy". Null inside the
  /// app gate, which hides the screen by itself when the state unlocks.
  final ValueChanged<bool>? onDone;

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ref.read(lockControllerProvider).config.biometric) _bio();
    });
  }

  Future<void> _bio() async {
    final r = await ref.read(lockControllerProvider.notifier).unlockWithBiometric();
    if (!mounted) return;
    if (r == BioResult.ok) {
      widget.onDone?.call(true);
    } else if (r == BioResult.invalidated) {
      await LimaDialog.show(
        context,
        title: 'Vân tay hoặc khuôn mặt đã thay đổi',
        message: 'Hãy mở bằng mã PIN.\nBạn có thể bật lại trong Cài đặt.',
        primary: 'Đã hiểu',
        tone: LimaTone.warning,
        icon: Symbols.fingerprint_rounded,
      );
    }
  }

  Future<void> _forgot() async {
    final ok = await LimaDialog.show(
      context,
      title: 'Quên mã PIN?',
      message: 'Bạn cần đăng xuất rồi đăng nhập lại bằng mật khẩu.\nKhóa ứng dụng sẽ tắt, bạn có thể bật lại trong Cài đặt.',
      primary: 'Đăng xuất',
      secondary: 'Hủy',
      tone: LimaTone.danger,
      icon: Symbols.logout_rounded,
    );
    if (!ok || !mounted) return;
    await ref.read(lockControllerProvider.notifier).forgotPin();
    if (mounted) widget.onDone?.call(false);
  }

  @override
  Widget build(BuildContext context) {
    final bio = ref.watch(lockControllerProvider.select((s) => s.config.biometric));
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(gradient: dark ? LimaGradients.heroDark : LimaGradients.sunrise),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: LimaSpace.l),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (widget.onDone != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(onPressed: () => widget.onDone!(false), style: TextButton.styleFrom(foregroundColor: Colors.white), child: const Text('Hủy')),
                  ),
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: .22), borderRadius: BorderRadius.circular(24)),
                  child: const LimaIcon(LimaIcons.sun, color: Colors.white, size: 40, duotone: false),
                ),
                const SizedBox(height: LimaSpace.l),
                const Text('Nhập mã PIN để mở LiMa', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: LimaType.subTitle, fontWeight: FontWeight.w800)),
                const SizedBox(height: LimaSpace.xl),
                PinChallenge(
                  unlock: true,
                  onBrand: true,
                  onSuccess: () => widget.onDone?.call(true),
                  extraKey: bio
                      ? PinKey(
                          key: const ValueKey('pin-key-bio'),
                          onBrand: true,
                          filled: false,
                          semanticLabel: 'Dùng vân tay hoặc khuôn mặt',
                          onTap: _bio,
                          child: const LimaIcon(LimaIcons.fingerprint, color: Colors.white, size: 32, duotone: false, semanticLabel: 'Vân tay'),
                        )
                      : null,
                ),
                const SizedBox(height: LimaSpace.m),
                TextButton(onPressed: _forgot, style: TextButton.styleFrom(foregroundColor: Colors.white), child: const Text('Quên mã PIN?', style: TextStyle(fontWeight: FontWeight.w700))),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Puts the lock screen above the whole router when LiMa is locked (wrap the `MaterialApp.router` builder child).
/// Waits while the splash plays.
class LockGate extends ConsumerStatefulWidget {
  const LockGate({super.key, required this.child, this.router});
  final Widget child;
  final GoRouter? router;

  @override
  ConsumerState<LockGate> createState() => _LockGateState();
}

class _LockGateState extends ConsumerState<LockGate> with WidgetsBindingObserver {
  late bool _signedIn;
  bool _showing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.router?.routerDelegate.addListener(_onRoute);
    _signedIn = ref.read(lockSignedInProvider)();
  }

  @override
  void didUpdateWidget(LockGate old) {
    super.didUpdateWidget(old);
    if (old.router != widget.router) {
      old.router?.routerDelegate.removeListener(_onRoute);
      widget.router?.routerDelegate.addListener(_onRoute);
    }
  }

  @override
  void dispose() {
    widget.router?.routerDelegate.removeListener(_onRoute);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onRoute() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => ref.read(lockControllerProvider.notifier).onLifecycle(state);

  /// Back while locked must not pop the pages hidden underneath.
  @override
  Future<bool> didPopRoute() async => _showing;

  bool get _onSplash {
    final r = widget.router;
    if (r == null) return false;
    final path = r.routerDelegate.currentConfiguration.uri.path;
    return path.isEmpty || path == '/splash';
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(lockControllerProvider);
    final signedIn = ref.read(lockSignedInProvider)();
    if (signedIn != _signedIn) {
      _signedIn = signedIn;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(lockControllerProvider.notifier).onAuthChanged();
      });
    }
    final show = signedIn && !_onSplash && (s.locked || !s.loaded);
    _showing = show;
    final p = context.lima;
    return Stack(fit: StackFit.expand, children: [
      ExcludeSemantics(excluding: show, child: widget.child),
      if (show) Positioned.fill(child: s.loaded ? const _LockLayer() : ColoredBox(color: p.bg)),
    ]);
  }
}

/// Own navigator so the lock screen's dialogs draw above it.
class _LockLayer extends StatelessWidget {
  const _LockLayer();
  @override
  Widget build(BuildContext context) => HeroControllerScope.none(
        child: Navigator(onGenerateRoute: (_) => PageRouteBuilder<void>(pageBuilder: (_, _, _) => const LockScreen(), transitionDuration: Duration.zero)),
      );
}

/// For screens outside the main app (home-screen quick log): asks for the PIN when the lock is on and LiMa was not
/// unlocked within the chosen delay. True = go ahead.
Future<bool> ensureUnlocked(BuildContext context) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final c = container.read(lockControllerProvider.notifier);
  await c.ready;
  if (!container.read(lockControllerProvider).enabled) return true;
  if (!container.read(lockSignedInProvider)()) return true;
  if (await c.recentlyActive()) return true;
  if (!context.mounted) return false;
  final ok = await Navigator.of(context, rootNavigator: true).push<bool>(
    PageRouteBuilder<bool>(
      opaque: true,
      transitionDuration: Duration.zero,
      pageBuilder: (ctx, _, _) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) Navigator.of(ctx).pop(false);
        },
        child: LockScreen(onDone: (v) => Navigator.of(ctx).pop(v)),
      ),
    ),
  );
  return ok ?? false;
}
