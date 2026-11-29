import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/providers.dart';
import '../../core/secure_window.dart';
import '../../core/validators.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../onboarding/onboarding_store.dart';
import 'auth_service.dart';

/// FLAG_SECURE while a password screen is open (no screenshots, blank recents thumbnail).
mixin SecureScreen<T extends StatefulWidget> on State<T> {
  late final String _secureReason = 'password_${identityHashCode(this)}';
  @override
  void initState() {
    super.initState();
    SecureWindow.hold(_secureReason);
  }

  @override
  void dispose() {
    SecureWindow.release(_secureReason);
    super.dispose();
  }
}

/// Simple form state: a field shows its error once it was edited; submit stays disabled until everything is valid.
mixin FormDirt<T extends StatefulWidget> on State<T> {
  final dirty = <String>{};
  String? shown(String field, String? error) => dirty.contains(field) ? error : null;
  void touch(String field) => setState(() => dirty.add(field));
}

class _AuthScaffold extends StatelessWidget {
  const _AuthScaffold({required this.title, required this.subtitle, required this.children, this.onBack});
  final String title;
  final String subtitle;
  final List<Widget> children;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.xl, LimaSpace.m, LimaSpace.xl, LimaSpace.xl), children: [
            Align(
              alignment: Alignment.centerLeft,
              child: onBack == null ? const SizedBox(height: LimaSpace.touch) : LimaSquareButton(icon: Symbols.arrow_back_rounded, label: 'Quay lại', onTap: onBack),
            ),
            const SizedBox(height: LimaSpace.m),
            const Center(child: LimaIconTile(icon: Symbols.wb_sunny_rounded, size: 72, sunrise: true)),
            const SizedBox(height: LimaSpace.l),
            Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.rootTitle, fontWeight: FontWeight.w800, color: p.ink)),
            const SizedBox(height: LimaSpace.xs),
            Text(subtitle, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.body, color: p.muted)),
            const SizedBox(height: LimaSpace.xl),
            ...children,
          ]),
        ),
      ),
    );
  }
}

Widget _eye(bool hidden, VoidCallback toggle) =>
    IconButton(tooltip: hidden ? 'Hiện mật khẩu' : 'Ẩn mật khẩu', onPressed: toggle, icon: Icon(hidden ? Symbols.visibility_rounded : Symbols.visibility_off_rounded));

Future<void> _showError(BuildContext context, Object e, {String title = 'Chưa thực hiện được'}) => LimaDialog.show(
      context,
      title: title,
      message: e is ApiException ? e.message : 'Có lỗi xảy ra.\nVui lòng thử lại.',
      primary: 'Đóng',
      tone: LimaTone.warning,
    );

/// Sign in with the account shared by MoMa and LiMa. LiMa registers its own device row ("LiMa").
class SignInPage extends ConsumerStatefulWidget {
  const SignInPage({super.key});
  @override
  ConsumerState<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends ConsumerState<SignInPage> with SecureScreen, FormDirt {
  final _email = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;
  bool _hide = true;

  @override
  void dispose() {
    _email.dispose();
    _pass.dispose();
    super.dispose();
  }

  bool get _valid => validateEmail(_email.text) == null && validatePassword(_pass.text) == null;

  Future<void> _submit() async {
    if (!_valid || _busy) return;
    setState(() => _busy = true);
    try {
      await LimaAccount(ref.read(limaApiProvider)).signIn(_email.text, _pass.text);
      if (!mounted) return;
      context.go(await homeOrSetup(ref));
    } catch (e) {
      if (mounted) await _showError(context, e, title: 'Chưa đăng nhập được');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return _AuthScaffold(title: 'Đăng nhập LiMa', subtitle: 'Một tài khoản dùng chung cho MoMa và LiMa', children: [
      LimaTextField(
        label: 'Email',
        placeholder: LimaTextField.nhap('email'),
        controller: _email,
        keyboard: TextInputType.emailAddress,
        action: TextInputAction.next,
        autofill: const [AutofillHints.email],
        error: shown('email', validateEmail(_email.text)),
        onChanged: (_) => touch('email'),
      ),
      const SizedBox(height: LimaSpace.l),
      LimaTextField(
        label: 'Mật khẩu',
        placeholder: LimaTextField.nhap('mật khẩu'),
        controller: _pass,
        obscure: _hide,
        autofill: const [AutofillHints.password],
        onSubmitted: (_) => _submit(),
        suffix: _eye(_hide, () => setState(() => _hide = !_hide)),
        error: shown('pass', validatePassword(_pass.text)),
        onChanged: (_) => touch('pass'),
      ),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton(onPressed: _busy ? null : () => context.push('/forgot'), child: Text('Quên mật khẩu?', style: TextStyle(fontWeight: FontWeight.w700, color: p.primary))),
      ),
      const SizedBox(height: LimaSpace.s),
      LimaButton(key: const ValueKey('signin-submit'), label: 'Đăng nhập', busy: _busy, onPressed: _valid ? _submit : null),
      const SizedBox(height: LimaSpace.xl),
      Text('Chưa có tài khoản MoMa hay LiMa?', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
      const SizedBox(height: LimaSpace.s),
      LimaButton(label: 'Tạo tài khoản', kind: LimaButtonKind.outline, onPressed: _busy ? null : () => context.push('/register')),
    ]);
  }
}

/// "Tạo tài khoản" (same owner flow as MoMa): step 1 email / name / password and an emailed code, step 2 the code.
/// The server only accepts the owner email this service is set up for; the account then works in MoMa and LiMa.
class SignUpPage extends ConsumerStatefulWidget {
  const SignUpPage({super.key});
  @override
  ConsumerState<SignUpPage> createState() => _SignUpPageState();
}

class _SignUpPageState extends ConsumerState<SignUpPage> with SecureScreen, FormDirt {
  final _email = TextEditingController();
  final _name = TextEditingController();
  final _pass = TextEditingController();
  final _again = TextEditingController();
  final _code = TextEditingController();
  int _step = 0;
  bool _busy = false;
  bool _hide = true;

  @override
  void dispose() {
    for (final c in [_email, _name, _pass, _again, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _validInfo =>
      validateEmail(_email.text) == null && validateDisplayName(_name.text) == null && validateNewPassword(_pass.text) == null && validateSame(_again.text, _pass.text) == null;

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } catch (e) {
      if (mounted) await _showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send() => _run(() async {
        await LimaAccount(ref.read(limaApiProvider)).startSignup(_email.text);
        if (!mounted) return;
        setState(() {
          _step = 1;
          _code.clear();
          dirty.remove('code');
        });
        LimaToast.show(context, 'Đã gửi mã xác nhận tới email');
      });

  Future<void> _finish() => _run(() async {
        await LimaAccount(ref.read(limaApiProvider)).completeSetup(email: _email.text, code: _code.text, password: _pass.text, displayName: _name.text);
        if (mounted) context.go('/setup');
      });

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    if (_step == 1) {
      return _AuthScaffold(
        title: 'Xác nhận email',
        subtitle: 'Nhập mã trong thư vừa gửi tới\n${_email.text.trim()}',
        onBack: () => setState(() => _step = 0),
        children: [
          LimaTextField(
            label: 'Mã xác nhận',
            placeholder: LimaTextField.nhap('mã trong thư'),
            controller: _code,
            keyboard: TextInputType.number,
            autofocus: true,
            onSubmitted: (_) => validateOtp(_code.text) == null ? _finish() : null,
            error: shown('code', validateOtp(_code.text)),
            onChanged: (_) => touch('code'),
          ),
          const SizedBox(height: LimaSpace.xl),
          LimaButton(label: 'Xác nhận', busy: _busy, onPressed: validateOtp(_code.text) == null ? _finish : null),
          const SizedBox(height: LimaSpace.s),
          TextButton(onPressed: _busy ? null : _send, child: Text('Gửi lại mã', style: TextStyle(fontWeight: FontWeight.w700, color: p.primary))),
        ],
      );
    }
    return _AuthScaffold(
      title: 'Tạo tài khoản',
      subtitle: 'Tài khoản dùng chung cho MoMa và LiMa',
      onBack: () => context.canPop() ? context.pop() : context.go('/signin'),
      children: [
        LimaTextField(
          label: 'Email',
          info: 'Dùng email chủ sở hữu đã đăng ký cho dịch vụ.',
          placeholder: LimaTextField.nhap('email'),
          controller: _email,
          keyboard: TextInputType.emailAddress,
          action: TextInputAction.next,
          error: shown('email', validateEmail(_email.text)),
          onChanged: (_) => touch('email'),
        ),
        const SizedBox(height: LimaSpace.l),
        LimaTextField(
          label: 'Tên hiển thị',
          placeholder: LimaTextField.nhap('tên của bạn'),
          controller: _name,
          action: TextInputAction.next,
          error: shown('name', validateDisplayName(_name.text)),
          onChanged: (_) => touch('name'),
        ),
        const SizedBox(height: LimaSpace.l),
        LimaTextField(
          label: 'Mật khẩu',
          info: 'Ít nhất 8 ký tự, có cả chữ và số.',
          placeholder: LimaTextField.nhap('mật khẩu'),
          controller: _pass,
          obscure: _hide,
          action: TextInputAction.next,
          autofill: const [AutofillHints.newPassword],
          suffix: _eye(_hide, () => setState(() => _hide = !_hide)),
          error: shown('pass', validateNewPassword(_pass.text)),
          onChanged: (_) => touch('pass'),
        ),
        const SizedBox(height: LimaSpace.l),
        LimaTextField(
          label: 'Nhập lại mật khẩu',
          placeholder: LimaTextField.nhap('lại mật khẩu'),
          controller: _again,
          obscure: _hide,
          error: shown('again', validateSame(_again.text, _pass.text)),
          onChanged: (_) => touch('again'),
        ),
        const SizedBox(height: LimaSpace.xl),
        LimaButton(label: 'Tiếp tục', busy: _busy, onPressed: _validInfo ? _send : null),
        const SizedBox(height: LimaSpace.s),
        TextButton(onPressed: _busy ? null : () => context.go('/signin'), child: Text('Đã có tài khoản? Đăng nhập', style: TextStyle(fontWeight: FontWeight.w700, color: p.primary))),
      ],
    );
  }
}

/// Password recovery with the emailed code (no deep links); Supabase Auth owns the reset. Works for MoMa too.
class ForgotPage extends ConsumerStatefulWidget {
  const ForgotPage({super.key});
  @override
  ConsumerState<ForgotPage> createState() => _ForgotPageState();
}

class _ForgotPageState extends ConsumerState<ForgotPage> with SecureScreen, FormDirt {
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _pass = TextEditingController();
  bool _sent = false;
  bool _busy = false;
  bool _hide = true;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } catch (e) {
      if (mounted) await _showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send() => _run(() async {
        await LimaAccount(ref.read(limaApiProvider)).sendReset(_email.text);
        if (!mounted) return;
        setState(() => _sent = true);
        LimaToast.show(context, 'Đã gửi mã xác nhận tới email');
      });

  Future<void> _reset() => _run(() async {
        await LimaAccount(ref.read(limaApiProvider)).resetWithCode(email: _email.text, code: _code.text, password: _pass.text);
        if (!mounted) return;
        LimaToast.show(context, 'Đã đặt mật khẩu mới');
        context.go(await homeOrSetup(ref));
      });

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final validReset = validateOtp(_code.text) == null && validateNewPassword(_pass.text) == null;
    return _AuthScaffold(
      title: 'Quên mật khẩu',
      subtitle: _sent ? 'Nhập mã trong thư và đặt mật khẩu mới.\nMật khẩu mới dùng cho cả MoMa và LiMa.' : 'LiMa sẽ gửi mã xác nhận tới email của bạn.',
      onBack: () => context.canPop() ? context.pop() : context.go('/signin'),
      children: [
        LimaTextField(
          label: 'Email',
          placeholder: LimaTextField.nhap('email'),
          controller: _email,
          enabled: !_sent,
          keyboard: TextInputType.emailAddress,
          error: shown('email', validateEmail(_email.text)),
          onChanged: (_) => touch('email'),
        ),
        if (_sent) ...[
          const SizedBox(height: LimaSpace.l),
          LimaTextField(
            label: 'Mã xác nhận',
            placeholder: LimaTextField.nhap('mã trong thư'),
            controller: _code,
            keyboard: TextInputType.number,
            error: shown('code', validateOtp(_code.text)),
            onChanged: (_) => touch('code'),
          ),
          const SizedBox(height: LimaSpace.l),
          LimaTextField(
            label: 'Mật khẩu mới',
            info: 'Ít nhất 8 ký tự, có cả chữ và số.',
            placeholder: LimaTextField.nhap('mật khẩu mới'),
            controller: _pass,
            obscure: _hide,
            autofill: const [AutofillHints.newPassword],
            suffix: _eye(_hide, () => setState(() => _hide = !_hide)),
            error: shown('pass', validateNewPassword(_pass.text)),
            onChanged: (_) => touch('pass'),
          ),
        ],
        const SizedBox(height: LimaSpace.xl),
        if (!_sent)
          LimaButton(label: 'Gửi mã', busy: _busy, onPressed: validateEmail(_email.text) == null ? _send : null)
        else ...[
          LimaButton(label: 'Đặt mật khẩu mới', busy: _busy, onPressed: validReset ? _reset : null),
          const SizedBox(height: LimaSpace.s),
          TextButton(onPressed: _busy ? null : _send, child: Text('Gửi lại mã', style: TextStyle(fontWeight: FontWeight.w700, color: p.primary))),
        ],
      ],
    );
  }
}
