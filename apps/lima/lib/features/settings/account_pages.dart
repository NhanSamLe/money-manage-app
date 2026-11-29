import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/providers.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_page.dart';
import '../../ui/lima_settings.dart';
import '../auth/auth_service.dart';
import '../lock/lock_controller.dart';
import '../profile/avatar.dart';
import 'about_page.dart';
import 'profile_pages.dart';

export '../../core/validators.dart' show validateEmail, validatePassword;
export '../auth/auth_pages.dart' show SignInPage;

/// Cài đặt: same grouping and wording as MoMa where it applies (profile card, Dữ liệu, Ứng dụng, Đăng xuất). LiMa's
/// settings are its own; only the account (name, email, password, devices) is shared with MoMa.
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final account = ref.watch(ownerAccountProvider);
    final name = (ref.watch(profileProvider).value?['display_name'] as String?)?.trim() ?? '';
    final lock = ref.watch(lockControllerProvider).config;
    final theme = ref.watch(themeModeProvider);
    final version = ref.watch(appVersionProvider).value;
    return LimaSubPage(title: 'Cài đặt', headerArt: LimaHeaderKind.settings, children: [
      LimaCard(
        key: const ValueKey('settings-profile'),
        onTap: () => context.push('/profile'),
        child: Row(children: [
          const OwnerAvatar(size: 52),
          const SizedBox(width: LimaSpace.m),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name.isNotEmpty ? name : 'Chủ sở hữu', style: TextStyle(fontSize: LimaType.section, fontWeight: FontWeight.w800, color: p.ink)),
              if ((account.email ?? '').isNotEmpty) Text(account.email!, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
              Text('Tài khoản dùng chung với MoMa', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
            ]),
          ),
          Icon(Symbols.chevron_right_rounded, color: p.muted),
        ]),
      ),
      LimaSettingsGroup(label: 'Dữ liệu', children: [
        LimaSettingsItem(icon: Symbols.checklist_rounded, title: 'Việc cần làm', subtitle: 'LiMa tự xếp vào chỗ trống', onTap: () => context.push('/tasks')),
        LimaSettingsItem(icon: Symbols.schedule_rounded, title: 'Nhịp sinh hoạt', subtitle: 'Giờ thức, giờ ngủ, giờ làm hoặc học', onTap: () => context.push('/settings/rhythm')),
        LimaSettingsItem(icon: Symbols.menu_book_rounded, title: 'Nhật ký', subtitle: 'Mã hóa ngay trên máy', onTap: () => context.push('/journal')),
        LimaSettingsItem(icon: Symbols.pin_drop_rounded, title: 'Hành trình hôm nay', subtitle: 'Check-in nơi bạn đến', onTap: () => context.push('/checkin')),
        LimaSettingsItem(icon: Symbols.encrypted_rounded, title: 'Két mật khẩu', subtitle: 'Mật khẩu chính riêng\nMã hóa ngay trên máy', onTap: () => context.push('/vault')),
        LimaSettingsItem(icon: Symbols.self_improvement_rounded, title: 'Rèn luyện tư duy', subtitle: '3 điều tốt, nhìn lại suy nghĩ, tập trung', onTap: () => context.push('/mindset')),
        LimaSettingsItem(icon: Symbols.favorite_rounded, title: 'Sức khỏe', subtitle: 'Bước chân, giấc ngủ từ Health Connect', onTap: () => context.push('/health')),
        LimaSettingsItem(icon: Symbols.phone_android_rounded, title: 'Thời gian dùng điện thoại', subtitle: 'Chỉ số tổng theo ngày', onTap: () => context.push('/usage')),
        LimaSettingsItem(icon: Symbols.hub_rounded, title: 'Kết nối', subtitle: 'Lịch, thời tiết, âm lịch, tin nhắn', onTap: () => context.push('/integrations')),
        LimaSettingsItem(icon: Symbols.dark_mode_rounded, title: 'Ngày âm lịch của bạn', subtitle: 'Giỗ, sinh nhật âm lịch', onTap: () => context.push('/lunar')),
      ]),
      LimaSettingsGroup(label: 'Bơ', children: [
        LimaSettingsItem(icon: Symbols.bubble_chart_rounded, title: 'Bơ nổi trên màn hình', subtitle: 'Bơ ở mép màn hình, trên mọi ứng dụng', onTap: () => context.push('/settings/bo')),
      ]),
      LimaSettingsGroup(label: 'Ứng dụng', children: [
        LimaSettingsItem(icon: Symbols.notifications_rounded, title: 'Nhắc nhở & thông báo', subtitle: 'Loại nhắc, giờ yên tĩnh, số lần mỗi ngày', onTap: () => context.push('/settings/notifications')),
        LimaSettingsItem(
          key: const ValueKey('settings-lock'),
          icon: Symbols.verified_user_rounded,
          title: 'Khóa ứng dụng',
          subtitle: !lock.enabled ? 'Đang tắt' : (lock.biometric ? 'Mã PIN, vân tay / khuôn mặt\n${lock.delay.label}' : 'Mã PIN\n${lock.delay.label}'),
          onTap: () => context.push('/settings/lock'),
        ),
        LimaSettingsItem(icon: Symbols.devices_rounded, title: 'Thiết bị & bảo mật', subtitle: 'Thu hồi thiết bị đã đăng nhập', onTap: () => context.push('/settings/devices')),
        LimaSettingsItem(icon: Symbols.verified_user_rounded, title: 'Quyền truy cập', subtitle: 'Thông báo, vị trí, sức khỏe', onTap: () => context.push('/settings/permissions')),
        LimaSettingsItem(icon: Symbols.widgets_rounded, title: 'Tiện ích màn hình chính', subtitle: 'Ẩn chi tiết trên tiện ích', onTap: () => context.push('/widgets')),
        LimaSettingsItem(icon: Symbols.cloud_download_rounded, title: 'Dữ liệu ngoại tuyến', subtitle: 'Dùng khi không có mạng, tự đồng bộ lại', onTap: () => showOfflineDataSheet(context, ref)),
        LimaSettingsItem(icon: Symbols.brightness_6_rounded, title: 'Giao diện', subtitle: themeLabels[theme], onTap: () => _pickTheme(context, ref)),
        LimaSettingsItem(icon: Symbols.flag_rounded, title: 'Hướng dẫn bắt đầu', subtitle: 'Làm lại các bước thiết lập', onTap: () => context.push('/setup')),
        LimaSettingsItem(icon: Symbols.info_rounded, title: 'Giới thiệu LiMa', subtitle: version == null ? 'Phiên bản và thông tin ứng dụng' : 'Phiên bản ${version.name}', onTap: () => context.push('/about')),
        LimaSettingsItem(icon: Symbols.system_update_rounded, title: 'Kiểm tra cập nhật', subtitle: 'Tải và cài phiên bản LiMa mới nhất', onTap: () => checkForUpdate(context, ref)),
      ]),
      const SizedBox(height: LimaSpace.xl),
      LimaButton(key: const ValueKey('settings-signout'), label: 'Đăng xuất khỏi LiMa', kind: LimaButtonKind.outline, icon: Symbols.logout_rounded, onPressed: () => confirmSignOut(context, ref)),
    ]);
  }

  Future<void> _pickTheme(BuildContext context, WidgetRef ref) async {
    final p = context.lima;
    final cur = ref.read(themeModeProvider);
    final v = await showLimaSheet<ThemeMode>(
      context,
      title: 'Giao diện',
      child: Column(children: [
        for (final e in themeLabels.entries)
          ListTile(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(LimaRadius.m)),
            leading: Icon(switch (e.key) { ThemeMode.light => Symbols.light_mode_rounded, ThemeMode.dark => Symbols.dark_mode_rounded, _ => Symbols.brightness_6_rounded }, color: p.primary),
            title: Text(e.value, style: TextStyle(color: p.ink, fontSize: LimaType.body)),
            trailing: e.key == cur ? Icon(Symbols.check_rounded, color: p.primary) : null,
            onTap: () => Navigator.pop(context, e.key),
          ),
      ]),
    );
    if (v != null) await ref.read(themeModeProvider.notifier).set(v);
  }
}

/// "Dữ liệu ngoại tuyến": what waits to be sent, send now, clear saved copies.
Future<void> showOfflineDataSheet(BuildContext context, WidgetRef ref) async {
  final api = ref.read(limaApiProvider);
  final pending = await api.pendingCount();
  if (!context.mounted) return;
  final p = context.lima;
  await showLimaSheet<void>(
    context,
    title: 'Dữ liệu ngoại tuyến',
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('LiMa lưu bản sao lịch, thói quen, tổng kết trên máy để dùng khi không có mạng.', style: TextStyle(fontSize: LimaType.body, color: p.muted, height: 1.45)),
      const SizedBox(height: LimaSpace.m),
      Text(pending == 0 ? 'Không có thay đổi chờ gửi' : '$pending thay đổi chờ gửi', style: TextStyle(fontSize: LimaType.body, fontWeight: FontWeight.w700, color: p.ink)),
      const SizedBox(height: LimaSpace.l),
      LimaButton(
        label: 'Gửi ngay',
        icon: Symbols.sync_rounded,
        onPressed: pending == 0
            ? null
            : () async {
                final n = await api.flush();
                refreshLife(ref);
                if (context.mounted) {
                  Navigator.pop(context);
                  LimaToast.show(context, n == pending ? 'Đã gửi hết' : 'Chưa gửi được, sẽ thử lại khi có mạng', tone: n == pending ? LimaTone.success : LimaTone.danger);
                }
              },
      ),
      const SizedBox(height: LimaSpace.m),
      LimaButton(
        label: 'Xóa bản sao trên máy',
        kind: LimaButtonKind.outline,
        onPressed: () async {
          final ok = await LimaDialog.show(context,
              title: 'Xóa bản sao trên máy?', message: 'Thay đổi chưa gửi cũng bị xóa.\nDữ liệu trên máy chủ vẫn giữ nguyên.', primary: 'Xóa', secondary: 'Hủy', tone: LimaTone.danger);
          if (!ok) return;
          await api.cache?.clear();
          if (context.mounted) {
            Navigator.pop(context);
            LimaToast.show(context, 'Đã xóa bản sao trên máy');
          }
        },
      ),
    ]),
  );
}
