import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_page.dart';
import '../../ui/lima_settings.dart';
import 'lock_controller.dart';
import 'lock_screen.dart';
import 'lock_services.dart';
import 'pin_pad.dart';

/// Whether this phone can use fingerprint / face (cached for the session).
final biometricAvailableProvider = FutureProvider<bool>((ref) => ref.read(biometricProvider).isAvailable());

/// Creates a PIN (enter + confirm) and turns the lock on; then offers fingerprint / face. Used by Settings and the
/// first-run setup. True when the lock is now on.
Future<bool> setUpPinFlow(BuildContext context, WidgetRef ref) async {
  final pin = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const PinSetupPage()));
  if (pin == null || !context.mounted) return false;
  await ref.read(lockControllerProvider.notifier).enable(pin);
  if (!context.mounted) return true;
  if (await ref.read(biometricAvailableProvider.future) && context.mounted) {
    final use = await LimaDialog.show(
      context,
      title: 'Dùng vân tay hoặc khuôn mặt?',
      message: 'Mở LiMa nhanh hơn.\nMã PIN vẫn dùng được khi cần.',
      primary: 'Dùng',
      secondary: 'Để sau',
      icon: Symbols.fingerprint_rounded,
    );
    if (use) await ref.read(lockControllerProvider.notifier).enableBiometric();
  }
  return true;
}

/// "Khóa ứng dụng": PIN on / off, fingerprint / face, auto-lock delay, change PIN, hide in recents.
class LockSettingsPage extends ConsumerStatefulWidget {
  const LockSettingsPage({super.key});
  @override
  ConsumerState<LockSettingsPage> createState() => _LockSettingsPageState();
}

class _LockSettingsPageState extends ConsumerState<LockSettingsPage> {
  bool _busy = false;

  LockController get _c => ref.read(lockControllerProvider.notifier);

  Future<void> _guard(Future<void> Function() fn) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await fn();
    } on Object {
      if (mounted) await LimaDialog.show(context, title: 'Chưa lưu được', message: 'Không lưu được cài đặt khóa.\nThử lại nhé.', primary: 'Đóng', tone: LimaTone.warning);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _verify(String heading) async =>
      await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => PinVerifyPage(heading: heading))) == true;

  Future<void> _toggle(bool on) => _guard(() async {
        if (on) {
          await setUpPinFlow(context, ref);
        } else {
          if (!await _verify('Nhập mã PIN để tắt khóa')) return;
          await _c.disable();
          if (mounted) LimaToast.show(context, 'Đã tắt khóa ứng dụng');
        }
      });

  Future<void> _bio(bool on) => _guard(() async {
        if (!on) return _c.disableBiometric();
        final ok = await _c.enableBiometric();
        if (!ok && mounted) LimaToast.show(context, 'Chưa bật được vân tay hoặc khuôn mặt', tone: LimaTone.danger);
      });

  Future<void> _changePin() => _guard(() async {
        if (!await _verify('Nhập mã PIN hiện tại')) return;
        if (!mounted) return;
        final pin = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const PinSetupPage(title: 'Đổi mã PIN')));
        if (pin == null) return;
        await _c.changePin(pin);
        if (mounted) LimaToast.show(context, 'Đã đổi mã PIN');
      });

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(lockControllerProvider);
    final bioAvailable = ref.watch(biometricAvailableProvider).value ?? false;
    final cfg = s.config;
    if (!s.loaded) return const LimaSubPage(title: 'Khóa ứng dụng', children: [Padding(padding: EdgeInsets.all(LimaSpace.xl), child: Center(child: CircularProgressIndicator()))]);
    return LimaSubPage(title: 'Khóa ứng dụng', children: [
      LimaSettingsGroup(label: 'Mã PIN', children: [
        LimaSettingsToggle(icon: Symbols.verified_user_rounded, title: 'Khóa ứng dụng', subtitle: 'Hỏi mã PIN khi mở LiMa', value: cfg.enabled, onChanged: _busy ? null : _toggle),
        if (cfg.enabled && bioAvailable)
          LimaSettingsToggle(icon: Symbols.fingerprint_rounded, title: 'Dùng vân tay hoặc khuôn mặt', value: cfg.biometric, onChanged: _busy ? null : _bio),
        if (cfg.enabled) LimaSettingsItem(icon: Symbols.password_rounded, title: 'Đổi mã PIN', onTap: _busy ? null : _changePin),
      ]),
      if (cfg.enabled) ...[
        const SizedBox(height: LimaSpace.l),
        LimaSelect<LockDelay>(
          label: 'Tự khóa khi rời ứng dụng',
          placeholder: LimaSelect.chon('thời gian tự khóa'),
          options: {for (final d in LockDelay.values) d: d.label},
          value: cfg.delay,
          onChanged: (d) => _guard(() => _c.setDelay(d)),
        ),
        const SizedBox(height: LimaSpace.xs),
        Row(children: [
          const LimaInfo(message: 'Chuyển qua ứng dụng khác một lúc rồi quay lại thì không cần nhập lại mã PIN.'),
          const SizedBox(width: LimaSpace.xs),
          Expanded(child: Text('Mở lại LiMa sau thời gian này sẽ hỏi mã PIN', style: TextStyle(fontSize: LimaType.caption, color: context.lima.muted))),
        ]),
      ],
      LimaSettingsGroup(label: 'Riêng tư', children: [
        LimaSettingsToggle(
          icon: Symbols.visibility_off_rounded,
          title: 'Ẩn nội dung khi chuyển ứng dụng',
          subtitle: cfg.enabled ? 'Luôn bật khi có khóa ứng dụng' : 'Chặn chụp màn hình trong LiMa',
          value: cfg.hideRecents || cfg.enabled,
          onChanged: _busy || cfg.enabled ? null : (v) => _guard(() => _c.setHideRecents(v)),
        ),
      ]),
    ]);
  }
}

/// Create a 6-digit PIN: enter, then confirm. Pops with the PIN (never stored here).
class PinSetupPage extends StatefulWidget {
  const PinSetupPage({super.key, this.title = 'Tạo mã PIN'});
  final String title;
  @override
  State<PinSetupPage> createState() => _PinSetupPageState();
}

class _PinSetupPageState extends State<PinSetupPage> {
  String? _first;

  Future<String?> _done(String pin) async {
    if (_first == null) {
      setState(() => _first = pin);
      return null;
    }
    if (pin == _first) {
      Navigator.of(context).pop(pin);
      return null;
    }
    setState(() => _first = null);
    return 'Mã PIN không khớp. Nhập lại từ đầu.';
  }

  @override
  Widget build(BuildContext context) => PinPage(title: widget.title, heading: _first == null ? 'Nhập mã PIN gồm 6 số' : 'Nhập lại mã PIN', child: PinEntry(onCompleted: _done));
}

/// Asks for the current PIN (same throttling as the lock screen). Pops true when correct.
class PinVerifyPage extends StatelessWidget {
  const PinVerifyPage({super.key, required this.heading});
  final String heading;
  @override
  Widget build(BuildContext context) => PinPage(title: 'Khóa ứng dụng', heading: heading, child: PinChallenge(onSuccess: () => Navigator.of(context).pop(true)));
}

class PinPage extends StatelessWidget {
  const PinPage({super.key, required this.title, required this.heading, required this.child});
  final String title;
  final String heading;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: Column(children: [
            LimaHeader(title: title),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: LimaSpace.xl),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    AnimatedSwitcher(
                      duration: LimaMotion.normal,
                      child: Text(heading, key: ValueKey(heading), textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.subTitle, fontWeight: FontWeight.w800, color: p.ink)),
                    ),
                    const SizedBox(height: LimaSpace.xl),
                    child,
                  ]),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
