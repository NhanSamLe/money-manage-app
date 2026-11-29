import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/providers.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_schedule.dart';

/// Validation rules shared by the sign-in form (and its tests).
String? validateEmail(String v) {
  final t = v.trim();
  if (t.isEmpty) return 'Bạn chưa nhập email';
  if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(t)) return 'Email chưa đúng định dạng';
  return null;
}

String? validatePassword(String v) => v.isEmpty ? 'Bạn chưa nhập mật khẩu' : (v.length < 6 ? 'Mật khẩu có ít nhất 6 ký tự' : null);

/// Sign in with the SAME account as MoMa (same owner). LiMa registers its own device row ("LiMa").
class SignInPage extends ConsumerStatefulWidget {
  const SignInPage({super.key});
  @override
  ConsumerState<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends ConsumerState<SignInPage> {
  final _email = TextEditingController();
  final _pass = TextEditingController();
  String? _eErr;
  String? _pErr;
  String? _err;
  bool _busy = false;

  bool get _valid => validateEmail(_email.text) == null && validatePassword(_pass.text) == null;

  Future<void> _submit() async {
    setState(() {
      _eErr = validateEmail(_email.text);
      _pErr = validatePassword(_pass.text);
      _err = null;
    });
    if (!_valid) return;
    setState(() => _busy = true);
    try {
      await Supabase.instance.client.auth.signInWithPassword(email: _email.text.trim(), password: _pass.text);
      final api = ref.read(limaApiProvider);
      await api.post('/devices/register', {'device_id': await api.store.deviceId(), 'label': 'LiMa'}, queueOffline: false);
      if (mounted) context.go('/');
    } on AuthException {
      setState(() => _err = 'Email hoặc mật khẩu chưa đúng');
    } on ApiException catch (e) {
      setState(() => _err = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: ListView(padding: const EdgeInsets.all(LimaSpace.xl), children: [
            const SizedBox(height: LimaSpace.xl),
            const Center(child: LimaIconTile(icon: Symbols.wb_sunny_rounded, size: 72, sunrise: true)),
            const SizedBox(height: LimaSpace.l),
            Text('LiMa', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.rootTitle, fontWeight: FontWeight.w800, color: p.ink)),
            Text('Đăng nhập bằng tài khoản MoMa', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
            const SizedBox(height: LimaSpace.xl),
            LimaTextField(label: 'Email', placeholder: LimaTextField.nhap('email'), controller: _email, keyboard: TextInputType.emailAddress, error: _eErr, onChanged: (_) => setState(() => _eErr = null)),
            const SizedBox(height: LimaSpace.l),
            LimaTextField(label: 'Mật khẩu', placeholder: LimaTextField.nhap('mật khẩu'), controller: _pass, obscure: true, error: _pErr, onChanged: (_) => setState(() => _pErr = null)),
            if (_err != null) Padding(padding: const EdgeInsets.only(top: LimaSpace.m), child: Text(_err!, style: TextStyle(color: p.danger, fontSize: LimaType.caption))),
            const SizedBox(height: LimaSpace.xl),
            LimaButton(label: 'Đăng nhập', busy: _busy, onPressed: _valid ? _submit : null),
          ]),
        ),
      ),
    );
  }
}

/// LiMa-only settings (stored in lf_settings / prefs; nothing changes MoMa's settings).
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});
  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  int? _lead;

  @override
  void initState() {
    super.initState();
    ref.read(limaApiProvider).get('/life/settings').then((s) {
      if (mounted && s is Map) setState(() => _lead = (s['lead_min'] as num?)?.toInt());
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    String email = '';
    try {
      email = Supabase.instance.client.auth.currentUser?.email ?? '';
    } catch (_) {}
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: Column(children: [
            const LimaHeader(title: 'Cài đặt'),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, 40), children: [
                SuggestionCard(icon: Symbols.person_rounded, title: 'Tài khoản', detail: email.isEmpty ? 'Chung với MoMa' : '$email\nChung với MoMa'),
                const SizedBox(height: LimaSpace.m),
                SuggestionCard(icon: Symbols.checklist_rounded, title: 'Việc cần làm', detail: 'LiMa tự xếp vào chỗ trống', onTap: () => context.push('/tasks')),
                const SizedBox(height: LimaSpace.m),
                SuggestionCard(icon: Symbols.menu_book_rounded, title: 'Nhật ký', detail: 'Mã hóa ngay trên máy', onTap: () => context.push('/journal')),
                const SizedBox(height: LimaSpace.m),
                SuggestionCard(icon: Symbols.pin_drop_rounded, title: 'Hành trình hôm nay', detail: 'Check-in nơi bạn đến', onTap: () => context.push('/checkin')),
                const SizedBox(height: LimaSpace.m),
                SuggestionCard(icon: Symbols.encrypted_rounded, title: 'Két mật khẩu', detail: 'Mật khẩu chính riêng\nMã hóa ngay trên máy', onTap: () => context.push('/vault')),
                const SizedBox(height: LimaSpace.m),
                SuggestionCard(icon: Symbols.self_improvement_rounded, title: 'Rèn luyện tư duy', detail: '3 điều tốt, nhìn lại suy nghĩ, tập trung', onTap: () => context.push('/mindset')),
                const SizedBox(height: LimaSpace.m),
                SuggestionCard(icon: Symbols.favorite_rounded, title: 'Sức khỏe', detail: 'Bước chân, giấc ngủ từ Health Connect', onTap: () => context.push('/health')),
                const SizedBox(height: LimaSpace.m),
                SuggestionCard(icon: Symbols.phone_android_rounded, title: 'Thời gian dùng điện thoại', detail: 'Chỉ số tổng theo ngày', onTap: () => context.push('/usage')),
                const SizedBox(height: LimaSpace.m),
                SuggestionCard(icon: Symbols.hub_rounded, title: 'Kết nối', detail: 'Lịch, thời tiết, âm lịch, tin nhắn', onTap: () => context.push('/integrations')),
                const SizedBox(height: LimaSpace.m),
                SuggestionCard(icon: Symbols.widgets_rounded, title: 'Widget màn hình chính', detail: 'Ẩn chi tiết trên widget', onTap: () => context.push('/widgets')),
                const SizedBox(height: LimaSpace.m),
                SuggestionCard(icon: Symbols.dark_mode_rounded, title: 'Ngày âm lịch của bạn', detail: 'Giỗ, sinh nhật âm lịch', onTap: () => context.push('/lunar')),
                const SizedBox(height: LimaSpace.xl),
                LimaSelect<int>(
                  label: 'Nhắc trước mỗi việc',
                  placeholder: LimaSelect.chon('thời gian nhắc'),
                  options: const {0: 'Đúng giờ', 5: '5 phút', 10: '10 phút', 15: '15 phút', 30: '30 phút'},
                  value: _lead,
                  onChanged: (v) async {
                    setState(() => _lead = v);
                    await ref.read(limaApiProvider).post('/life/settings', {'lead_min': v});
                    ref.invalidate(dayProvider);
                  },
                ),
                const SizedBox(height: LimaSpace.xl),
                LimaButton(
                  label: 'Đăng xuất khỏi LiMa',
                  kind: LimaButtonKind.outline,
                  onPressed: () async {
                    final ok = await LimaDialog.show(context, title: 'Đăng xuất?', message: 'MoMa trên máy này vẫn giữ đăng nhập.', primary: 'Đăng xuất', secondary: 'Ở lại', tone: LimaTone.warning);
                    if (!ok) return;
                    await ref.read(limaApiProvider).cache?.clear();
                    await Supabase.instance.client.auth.signOut();
                    if (context.mounted) context.go('/signin');
                  },
                ),
                const SizedBox(height: LimaSpace.m),
                Text('Phiên bản 0.1.0', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
