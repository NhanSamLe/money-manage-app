import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/providers.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_page.dart';
import '../../ui/lima_settings.dart';

/// Installed version "1.0.0 (bản 1)".
final appVersionProvider = FutureProvider<({String name, int build})>((ref) async {
  try {
    final i = await PackageInfo.fromPlatform();
    return (name: i.version, build: int.tryParse(i.buildNumber) ?? 0);
  } catch (_) {
    return (name: '1.0.0', build: 0);
  }
});

/// A LiMa release on GitHub: tag "lima-v1.0.1+2" (or "v1.0.1+2") with an asset named "LiMa-*.apk".
class LimaRelease {
  const LimaRelease(this.versionName, this.build, this.apkUrl);
  final String versionName;
  final int build;
  final String apkUrl;

  /// The newest usable LiMa release in a GitHub releases list, or null.
  static LimaRelease? pick(List<Object?> releases) {
    LimaRelease? best;
    for (final r in releases) {
      if (r is! Map || r['draft'] == true || r['prerelease'] == true) continue;
      final m = RegExp(r'^(?:lima-)?v?(\d+\.\d+\.\d+)\+(\d+)$').firstMatch('${r['tag_name'] ?? ''}'.trim());
      if (m == null) continue;
      String? url;
      for (final a in (r['assets'] as List? ?? const [])) {
        final name = '${(a as Map)['name'] ?? ''}';
        final u = '${a['browser_download_url'] ?? ''}';
        if (name.startsWith('LiMa-') && name.toLowerCase().endsWith('.apk') && u.startsWith('https://')) url = u;
      }
      if (url == null) continue;
      final rel = LimaRelease(m.group(1)!, int.parse(m.group(2)!), url);
      if (best == null || rel.build > best.build) best = rel;
    }
    return best;
  }
}

const _releasesUrl = 'https://api.github.com/repos/NhanSamLe/money-manage-app/releases?per_page=30';

/// "Kiểm tra cập nhật": asks GitHub Releases for a newer LiMa build and opens its download in the browser.
Future<void> checkForUpdate(BuildContext context, WidgetRef ref, {http.Client? client}) async {
  final installed = await ref.read(appVersionProvider.future);
  LimaRelease? rel;
  try {
    final res = await (client ?? http.Client())
        .get(Uri.parse(_releasesUrl), headers: const {'accept': 'application/vnd.github+json', 'user-agent': 'LiMa-Android'}).timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) throw ApiException('SERVER', 'Không kiểm tra được bản cập nhật (mã ${res.statusCode}).');
    rel = LimaRelease.pick(jsonDecode(utf8.decode(res.bodyBytes)) as List<Object?>);
  } on ApiException catch (e) {
    if (context.mounted) await LimaDialog.show(context, title: 'Chưa kiểm tra được', message: e.message, primary: 'Đóng', tone: LimaTone.warning);
    return;
  } catch (_) {
    if (context.mounted) {
      await LimaDialog.show(context, title: 'Chưa kiểm tra được', message: 'Không kết nối được máy chủ cập nhật.\nKiểm tra mạng rồi thử lại.', primary: 'Đóng', tone: LimaTone.warning);
    }
    return;
  }
  if (!context.mounted) return;
  if (rel == null || rel.build <= installed.build) {
    await LimaDialog.show(context, title: 'Bạn đang dùng bản mới nhất', message: 'LiMa ${installed.name}', primary: 'Đóng', tone: LimaTone.success);
    return;
  }
  final go = await LimaDialog.show(
    context,
    title: 'Có bản LiMa mới',
    message: 'Phiên bản ${rel.versionName}\nTải về rồi mở tệp để cài.',
    primary: 'Tải về',
    secondary: 'Để sau',
    icon: Symbols.system_update_rounded,
  );
  if (go) await launchUrl(Uri.parse(rel.apkUrl), mode: LaunchMode.externalApplication);
}

/// "Giới thiệu LiMa": version, what LiMa is, privacy facts, update check.
class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final v = ref.watch(appVersionProvider).value;
    return LimaSubPage(title: 'Giới thiệu LiMa', children: [
      const SizedBox(height: LimaSpace.m),
      const Center(child: LimaIconTile(icon: Symbols.wb_sunny_rounded, size: 88, sunrise: true)),
      const SizedBox(height: LimaSpace.m),
      Text('LiMa', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.rootTitle, fontWeight: FontWeight.w800, color: p.ink)),
      Text('Quản lý thời gian và cuộc sống', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.body, color: p.muted)),
      if (v != null) Text('Phiên bản ${v.name} (bản ${v.build})', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
      LimaSettingsGroup(label: 'Thông tin', children: const [
        LimaSettingsItem(icon: Symbols.link_rounded, title: 'Dùng chung tài khoản với MoMa', subtitle: 'Cài đặt của LiMa riêng với MoMa'),
        LimaSettingsItem(icon: Symbols.encrypted_rounded, title: 'Nhật ký và két mật khẩu', subtitle: 'Mã hóa ngay trên máy\nKhóa không bao giờ rời máy'),
      ]),
      LimaSettingsGroup(label: 'Cập nhật', children: [
        LimaSettingsItem(icon: Symbols.system_update_rounded, title: 'Kiểm tra cập nhật', subtitle: 'Tải phiên bản LiMa mới nhất', onTap: () => checkForUpdate(context, ref)),
      ]),
    ]);
  }
}

/// Sáng / Tối / Theo hệ thống, stored on this phone (LiMa's own setting).
class ThemeModeNotifier extends Notifier<ThemeMode> {
  static ThemeMode initial = ThemeMode.system;
  @override
  ThemeMode build() => initial;

  Future<void> set(ThemeMode m) async {
    state = m;
    try {
      await ref.read(limaApiProvider).store.write('theme_mode', m.name);
    } catch (_) {}
  }

  static ThemeMode parse(String? v) => ThemeMode.values.firstWhere((m) => m.name == v, orElse: () => ThemeMode.system);
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(ThemeModeNotifier.new);

const themeLabels = {ThemeMode.light: 'Sáng', ThemeMode.dark: 'Tối', ThemeMode.system: 'Theo hệ thống'};
