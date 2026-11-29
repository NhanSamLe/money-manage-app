import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/providers.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../lock/lock_controller.dart';
import '../lock/lock_settings_page.dart';
import 'onboarding_store.dart';
import 'permissions.dart';
import 'rhythm.dart';

const onboardingSteps = ['Chào mừng', 'Bảo mật', 'Nhịp sinh hoạt', 'Quyền truy cập', 'Hoàn tất'];

/// One illustration per step, in order.
const onboardingArt = [
  LimaIllustrationKind.welcome,
  LimaIllustrationKind.secure,
  LimaIllustrationKind.rhythm,
  LimaIllustrationKind.permissions,
  LimaIllustrationKind.ready,
];

/// First-run setup after the first sign-in on this phone (once per account). Every step can be skipped and done
/// later in Cài đặt.
class OnboardingPage extends ConsumerStatefulWidget {
  const OnboardingPage({super.key});
  @override
  ConsumerState<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends ConsumerState<OnboardingPage> {
  int _step = 0;
  Rhythm _rhythm = const Rhythm();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    loadRhythm(ref.read(limaApiProvider)).then((r) {
      if (mounted && _rhythm.wake == null) setState(() => _rhythm = r);
    });
  }

  void _next() => setState(() => _step = (_step + 1).clamp(0, onboardingSteps.length - 1));

  Future<void> _finish() async {
    await ref.read(onboardingStoreProvider).markDone(ref.read(currentUserIdProvider)());
    if (mounted) context.go('/');
  }

  Future<void> _saveRhythm() async {
    if (!_rhythm.valid || _busy) return;
    setState(() => _busy = true);
    try {
      await saveRhythm(ref.read(limaApiProvider), _rhythm);
      ref.invalidate(dayProvider);
      _next();
    } on ApiException catch (e) {
      if (mounted) {
        await LimaDialog.show(context, title: 'Chưa lưu được', message: e.offline ? 'Không có kết nối mạng.\nBạn có thể làm bước này sau trong Cài đặt.' : e.message, primary: 'Đóng', tone: LimaTone.warning);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final last = _step == onboardingSteps.length - 1;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (did, _) {
        if (!did && _step > 0) setState(() => _step--);
      },
      child: Scaffold(
        body: LimaBackground(
          child: SafeArea(
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.m, LimaSpace.screen, 0),
                child: Row(children: [
                  for (var i = 0; i < onboardingSteps.length; i++) ...[
                    Expanded(
                      child: AnimatedContainer(
                        duration: LimaMotion.normal,
                        height: 4,
                        decoration: BoxDecoration(
                          gradient: i <= _step ? LimaGradients.button : null,
                          color: i <= _step ? null : p.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    if (i < onboardingSteps.length - 1) const SizedBox(width: LimaSpace.xs),
                  ],
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, 0),
                child: Row(children: [
                  Text('Bước ${_step + 1}/${onboardingSteps.length}', style: TextStyle(fontSize: LimaType.caption, color: p.muted, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  if (_step > 0 && !last)
                    TextButton(key: const ValueKey('onb-skip'), onPressed: _busy ? null : _next, child: Text('Để sau', style: TextStyle(color: p.muted, fontWeight: FontWeight.w700))),
                ]),
              ),
              Expanded(
                child: AnimatedSwitcher(
                  duration: LimaMotion.slow,
                  switchInCurve: LimaMotion.curve,
                  transitionBuilder: (child, a) => FadeTransition(
                    opacity: a,
                    child: SlideTransition(position: Tween(begin: const Offset(.06, 0), end: Offset.zero).animate(a), child: child),
                  ),
                  child: KeyedSubtree(key: ValueKey(_step), child: _body(context)),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _page({required LimaIllustrationKind art, required String title, required String detail, List<Widget> children = const [], required Widget action}) {
    final p = context.lima;
    return ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.xl, LimaSpace.screen, LimaSpace.xl), children: [
      Center(child: LimaIllustration(art, key: ValueKey('onb-art-${art.name}'), width: 200)),
      const SizedBox(height: LimaSpace.l),
      Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.rootTitle, fontWeight: FontWeight.w800, color: p.ink)),
      const SizedBox(height: LimaSpace.s),
      Text(detail, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.body, color: p.muted, height: 1.45)),
      const SizedBox(height: LimaSpace.xl),
      ...children,
      if (children.isNotEmpty) const SizedBox(height: LimaSpace.xl),
      action,
    ]);
  }

  Widget _body(BuildContext context) {
    switch (_step) {
      case 0:
        return _page(
          art: onboardingArt[0],
          title: 'Chào mừng đến LiMa',
          detail: 'Vài bước ngắn để LiMa xếp lịch đúng nhịp của bạn.\nBước nào cũng có thể làm sau.',
          action: LimaButton(key: const ValueKey('onb-start'), label: 'Bắt đầu', kind: LimaButtonKind.sunrise, onPressed: _next),
        );
      case 1:
        final lock = ref.watch(lockControllerProvider);
        return _page(
          art: onboardingArt[1],
          title: 'Bảo vệ LiMa',
          detail: 'Mã PIN 6 số khi mở ứng dụng.\nMở nhanh bằng vân tay hoặc khuôn mặt.',
          children: [
            if (lock.enabled)
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(Symbols.check_circle_rounded, color: context.lima.success),
                const SizedBox(width: LimaSpace.s),
                Text(lock.config.biometric ? 'Đã bật mã PIN và vân tay' : 'Đã bật mã PIN', style: TextStyle(fontWeight: FontWeight.w700, color: context.lima.success)),
              ]),
          ],
          action: lock.enabled
              ? LimaButton(label: 'Tiếp tục', onPressed: _next)
              : LimaButton(
                  key: const ValueKey('onb-pin'),
                  label: 'Tạo mã PIN',
                  icon: Symbols.pin_rounded,
                  onPressed: () async {
                    if (await setUpPinFlow(context, ref) && mounted) _next();
                  },
                ),
        );
      case 2:
        return _page(
          art: onboardingArt[2],
          title: 'Nhịp sinh hoạt',
          detail: 'LiMa đã điền sẵn theo giấc ngủ và lịch của bạn.\nKiểm tra rồi lưu.',
          children: [RhythmForm(value: _rhythm, onChanged: (r) => setState(() => _rhythm = r))],
          action: LimaButton(key: const ValueKey('onb-rhythm'), label: 'Lưu và tiếp tục', busy: _busy, onPressed: _rhythm.valid ? _saveRhythm : null),
        );
      case 3:
        return _page(
          art: onboardingArt[3],
          title: 'Quyền truy cập',
          detail: 'Chỉ cho phép những gì bạn cần.\nTắt lúc nào cũng được trong Cài đặt.',
          children: const [PermissionList()],
          action: LimaButton(key: const ValueKey('onb-perm-next'), label: 'Tiếp tục', onPressed: _next),
        );
      default:
        return _page(
          art: onboardingArt[4],
          title: 'Sẵn sàng',
          detail: 'LiMa đã sẵn sàng cho ngày của bạn.\nCác bước đã bỏ qua nằm trong Cài đặt.',
          action: LimaButton(key: const ValueKey('onb-done'), label: 'Vào LiMa', kind: LimaButtonKind.sunrise, onPressed: _finish),
        );
    }
  }
}
