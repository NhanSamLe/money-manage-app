import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../core/validators.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_offline.dart';
import '../../ui/lima_page.dart';
import '../../ui/lima_settings.dart';
import '../auth/auth_pages.dart';
import '../auth/auth_service.dart';

/// Confirms and signs out (wipes LiMa's local copies; MoMa on this phone keeps its own sign-in).
Future<void> confirmSignOut(BuildContext context, WidgetRef ref) async {
  final ok = await LimaDialog.show(
    context,
    title: 'Đăng xuất?',
    message: 'Dữ liệu tạm của LiMa trên máy sẽ được xóa.\nMoMa trên máy này vẫn giữ đăng nhập.',
    primary: 'Đăng xuất',
    secondary: 'Ở lại',
    tone: LimaTone.danger,
    icon: Symbols.logout_rounded,
  );
  if (!ok) return;
  try {
    await ref.read(ownerAccountProvider).signOut();
  } catch (_) {
    if (context.mounted) await LimaDialog.show(context, title: 'Chưa đăng xuất được', message: 'Vui lòng thử lại.', primary: 'Đóng', tone: LimaTone.warning);
  }
}

/// "Hồ sơ": display name (shared with MoMa, PROFILE_UPDATE), sign-in email (read only), member since, change password,
/// sign out.
class ProfilePage extends ConsumerStatefulWidget {
  const ProfilePage({super.key});
  @override
  ConsumerState<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends ConsumerState<ProfilePage> {
  final _name = TextEditingController();
  bool _loaded = false;
  bool _dirty = false;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save(Map<String, dynamic> profile) async {
    final wanted = _name.text.trim();
    if (validateDisplayName(wanted) != null) return;
    if (wanted == ((profile['display_name'] as String?)?.trim() ?? '')) {
      LimaToast.show(context, 'Đã cập nhật hồ sơ');
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(limaApiProvider).command('PROFILE_UPDATE', {'expected_version': profile['version'], 'display_name': wanted});
      ref.invalidate(profileProvider);
      if (mounted) LimaToast.show(context, 'Đã cập nhật hồ sơ');
    } on ApiException catch (e) {
      if (mounted) {
        await LimaDialog.show(context, title: 'Chưa lưu được', message: e.offline ? 'Không có kết nối mạng.\nThử lại khi có mạng.' : e.message, primary: 'Đóng', tone: LimaTone.warning);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final account = ref.watch(ownerAccountProvider);
    final async = ref.watch(profileProvider);
    final profile = async.value;
    if (!_loaded && profile != null) {
      _name.text = (profile['display_name'] as String?) ?? '';
      _loaded = true;
    }
    final email = account.email ?? '';
    final since = DateTime.tryParse('${profile?['created_at'] ?? account.createdAt ?? ''}')?.toLocal();
    final nameErr = _dirty ? validateDisplayName(_name.text) : null;
    return LimaSubPage(title: 'Hồ sơ', children: [
      const LimaOfflineBanner(),
      const SizedBox(height: LimaSpace.s),
      const Center(child: LimaIconTile(icon: Symbols.person_rounded, size: 88, sunrise: true)),
      const SizedBox(height: LimaSpace.m),
      Text(
        (profile?['display_name'] as String?)?.trim().isNotEmpty == true ? (profile!['display_name'] as String).trim() : 'Chủ sở hữu',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: LimaType.subTitle, fontWeight: FontWeight.w800, color: p.ink),
      ),
      if (since != null) Text('Thành viên từ ${Fmt.date(since)}', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
      LimaSettingsGroup(label: 'Thông tin cá nhân', children: [
        Padding(
          padding: const EdgeInsets.all(LimaSpace.l),
          child: profile == null
              ? (async.hasError
                  ? LimaErrorView(error: async.error, what: 'hồ sơ', onRetry: () => ref.invalidate(profileProvider))
                  : const Center(child: CircularProgressIndicator()))
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  LimaTextField(
                    label: 'Tên hiển thị',
                    info: 'Tên này dùng chung cho MoMa và LiMa.',
                    placeholder: LimaTextField.nhap('tên hiển thị'),
                    controller: _name,
                    error: nameErr,
                    onChanged: (_) => setState(() => _dirty = true),
                  ),
                  const SizedBox(height: LimaSpace.l),
                  Text('Email đăng nhập', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
                  const SizedBox(height: LimaSpace.s),
                  Row(children: [
                    Expanded(child: Text(email, style: TextStyle(fontSize: LimaType.body, color: p.muted))),
                    IconButton(
                      tooltip: 'Sao chép email',
                      onPressed: email.isEmpty
                          ? null
                          : () async {
                              await Clipboard.setData(ClipboardData(text: email));
                              if (context.mounted) LimaToast.show(context, 'Đã sao chép email');
                            },
                      icon: Icon(Symbols.content_copy_rounded, size: 18, color: p.muted),
                    ),
                  ]),
                  const SizedBox(height: LimaSpace.l),
                  LimaButton(label: 'Lưu', busy: _saving, onPressed: validateDisplayName(_name.text) == null ? () => _save(profile) : null),
                ]),
        ),
      ]),
      LimaSettingsGroup(label: 'Bảo mật', children: [
        LimaSettingsItem(
          icon: Symbols.key_rounded,
          title: 'Đổi mật khẩu',
          subtitle: 'Cần mật khẩu hiện tại để xác nhận',
          onTap: () => showLimaSheet<void>(context, title: 'Đổi mật khẩu', child: const ChangePasswordForm()),
        ),
      ]),
      const SizedBox(height: LimaSpace.xl),
      LimaButton(label: 'Đăng xuất', kind: LimaButtonKind.outline, icon: Symbols.logout_rounded, onPressed: () => confirmSignOut(context, ref)),
    ]);
  }
}

/// Password change: verifies the current password (signs in again), then sets the new one. Applies to MoMa too.
class ChangePasswordForm extends ConsumerStatefulWidget {
  const ChangePasswordForm({super.key});
  @override
  ConsumerState<ChangePasswordForm> createState() => _ChangePasswordFormState();
}

class _ChangePasswordFormState extends ConsumerState<ChangePasswordForm> with SecureScreen, FormDirt {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _again = TextEditingController();
  bool _hide = true;
  bool _busy = false;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _again.dispose();
    super.dispose();
  }

  String? get _nextError => validateNewPassword(_next.text) ?? (_next.text == _current.text ? 'Mật khẩu mới cần khác mật khẩu hiện tại' : null);
  bool get _valid => validateCurrentPassword(_current.text) == null && _nextError == null && validateSame(_again.text, _next.text) == null;

  Future<void> _submit() async {
    if (!_valid || _busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(ownerAccountProvider).changePassword(current: _current.text, next: _next.text);
      if (!mounted) return;
      final nav = Navigator.of(context);
      LimaToast.show(context, 'Đã đổi mật khẩu');
      nav.pop();
    } catch (e) {
      if (mounted) {
        await LimaDialog.show(context, title: 'Chưa đổi được', message: e is ApiException ? e.message : 'Vui lòng thử lại.', primary: 'Đóng', tone: LimaTone.warning);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget eye() => IconButton(
        tooltip: _hide ? 'Hiện mật khẩu' : 'Ẩn mật khẩu',
        onPressed: () => setState(() => _hide = !_hide),
        icon: Icon(_hide ? Symbols.visibility_rounded : Symbols.visibility_off_rounded));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LimaTextField(
        label: 'Mật khẩu hiện tại',
        placeholder: LimaTextField.nhap('mật khẩu hiện tại'),
        controller: _current,
        obscure: _hide,
        suffix: eye(),
        autofill: const [AutofillHints.password],
        error: shown('current', validateCurrentPassword(_current.text)),
        onChanged: (_) => touch('current'),
      ),
      const SizedBox(height: LimaSpace.l),
      LimaTextField(
        label: 'Mật khẩu mới',
        info: 'Ít nhất 8 ký tự, có cả chữ và số.\nMật khẩu mới dùng cho cả MoMa và LiMa.',
        placeholder: LimaTextField.nhap('mật khẩu mới'),
        controller: _next,
        obscure: _hide,
        autofill: const [AutofillHints.newPassword],
        error: shown('next', _nextError),
        onChanged: (_) => touch('next'),
      ),
      const SizedBox(height: LimaSpace.l),
      LimaTextField(
        label: 'Nhập lại mật khẩu mới',
        placeholder: LimaTextField.nhap('lại mật khẩu mới'),
        controller: _again,
        obscure: _hide,
        onSubmitted: (_) => _submit(),
        error: shown('again', validateSame(_again.text, _next.text)),
        onChanged: (_) => touch('again'),
      ),
      const SizedBox(height: LimaSpace.xl),
      Row(children: [
        Expanded(child: LimaButton(label: 'Hủy', kind: LimaButtonKind.outline, height: 48, onPressed: _busy ? null : () => Navigator.pop(context))),
        const SizedBox(width: LimaSpace.m),
        Expanded(child: LimaButton(key: const ValueKey('change-password-submit'), label: 'Đổi mật khẩu', height: 48, busy: _busy, onPressed: _valid ? _submit : null)),
      ]),
    ]);
  }
}

final devicesProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final data = await ref.watch(limaApiProvider).get('/devices');
  return [for (final e in (data as List? ?? const [])) (e as Map).cast<String, dynamic>()];
});

/// "07:30 29/11/2026" in Vietnam time; null when never seen.
String? deviceSeenText(String? iso) {
  if (iso == null) return null;
  final t = DateTime.tryParse(iso)?.toUtc().add(const Duration(hours: 7));
  if (t == null) return null;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)} ${two(t.day)}/${two(t.month)}/${t.year}';
}

/// "Thiết bị": every signed-in device of the shared account (MoMa and LiMa), with "Thu hồi" (DEVICE_REVOKE).
class DevicesPage extends ConsumerStatefulWidget {
  const DevicesPage({super.key});
  @override
  ConsumerState<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends ConsumerState<DevicesPage> {
  bool _busy = false;

  Future<void> _revoke(Map<String, dynamic> d) async {
    final label = '${d['label'] ?? 'Thiết bị'}';
    final ok = await LimaDialog.show(
      context,
      title: 'Thu hồi $label?',
      message: 'Thiết bị này sẽ bị đăng xuất vĩnh viễn.\nMuốn dùng lại thì đăng nhập bằng mật khẩu.',
      primary: 'Thu hồi',
      secondary: 'Hủy',
      tone: LimaTone.danger,
      icon: Symbols.phonelink_erase_rounded,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(limaApiProvider).command('DEVICE_REVOKE', {'device_id': d['id'], if (d['version'] is int) 'expected_version': d['version']});
      if (mounted) LimaToast.show(context, 'Đã thu hồi $label');
      ref.invalidate(devicesProvider);
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.offline ? 'Không có kết nối mạng' : e.message, tone: LimaTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final devices = ref.watch(devicesProvider);
    return LimaSubPage(title: 'Thiết bị', subtitle: 'Dùng chung cho MoMa và LiMa', children: [
      const LimaOfflineBanner(),
      devices.when(
        loading: () => const Padding(padding: EdgeInsets.all(LimaSpace.xl), child: Center(child: CircularProgressIndicator())),
        error: (e, _) => LimaErrorView(error: e, what: 'danh sách thiết bị', onRetry: () => ref.invalidate(devicesProvider)),
        data: (list) => list.isEmpty
            ? const LimaEmpty(icon: Symbols.devices_rounded, title: 'Chưa có thiết bị nào')
            : LimaSettingsGroup(label: 'Thiết bị đã đăng nhập', children: [
                for (final d in list)
                  Builder(builder: (context) {
                    final active = d['active'] != false;
                    final current = d['current'] == true;
                    final seen = deviceSeenText(d['last_seen_at'] as String?);
                    final lines = [if (current) 'Thiết bị này', if (!active) 'Đã thu hồi', if (active && seen != null) 'Dùng lần cuối $seen'];
                    return LimaSettingsItem(
                      icon: current ? Symbols.smartphone_rounded : Symbols.devices_rounded,
                      title: '${d['label'] ?? 'Thiết bị'}',
                      subtitle: lines.join('\n'),
                      trailing: active && !current
                          ? TextButton(onPressed: _busy ? null : () => _revoke(d), child: Text('Thu hồi', style: TextStyle(color: p.danger, fontWeight: FontWeight.w700)))
                          : const SizedBox.shrink(),
                    );
                  }),
              ]),
      ),
    ]);
  }
}
