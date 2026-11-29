// Local visual review only: renders LiMa screens to PNG with real fonts (Segoe UI standing in for Be Vietnam Pro,
// plus Material Symbols). Tagged `shots`, skipped by a plain `flutter test` (see dart_test.yaml). Run with:
//   flutter test test/_shots/shots_test.dart --update-goldens --run-skipped
// (or `flutter test --tags shots --update-goldens`). Output: test/_shots/out/*.png (gitignored).
@Tags(['shots'])
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/api.dart';
import 'package:lima/core/providers.dart';
import 'package:lima/features/auth/auth_service.dart';
import 'package:lima/features/launch/splash_page.dart';
import 'package:lima/features/lock/lock_screen.dart';
import 'package:lima/features/notifications/notifications_page.dart';
import 'package:lima/features/onboarding/onboarding_page.dart';
import 'package:lima/features/settings/about_page.dart';
import 'package:lima/features/settings/account_pages.dart';
import 'package:material_ui/material_ui.dart';

import '../lock_test.dart' as lk;
import '../screens_test.dart' as s;
import '../support.dart';

Future<void> _font(String family, List<String> files) async {
  final l = FontLoader(family);
  for (final f in files) {
    final b = File(f).readAsBytesSync();
    l.addFont(Future.value(ByteData.view(b.buffer)));
  }
  await l.load();
}

/// Like screens_test `host`, with the theme brightness and extra overrides.
Widget _host(LimaApi api, Widget page, Brightness b, [List<Override> extra = const []]) {
  final router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, _) => Scaffold(body: page)),
    GoRoute(path: '/:rest(.*)', builder: (_, st) => Scaffold(body: Text('route ${st.uri.path}'))),
  ]);
  return ProviderScope(
    overrides: [
      limaApiProvider.overrideWithValue(api),
      ownerAccountProvider.overrideWithValue(s.FakeOwner()),
      appVersionProvider.overrideWith((_) async => (name: '1.0.0', build: 1)),
      ...extra,
    ],
    retry: (_, _) => null,
    child: MaterialApp.router(theme: buildLimaTheme(b), debugShowCheckedModeBanner: false, routerConfig: router),
  );
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    const seg = ['C:/Windows/Fonts/segoeui.ttf', 'C:/Windows/Fonts/segoeuib.ttf', 'C:/Windows/Fonts/seguisb.ttf'];
    for (final f in ['Roboto', 'Be Vietnam Pro', 'BeVietnamPro', 'BeVietnamPro_regular', 'BeVietnamPro_500', 'BeVietnamPro_600', 'BeVietnamPro_700', 'BeVietnamPro_800']) {
      await _font(f, seg.where((p) => File(p).existsSync()).toList());
    }
    final sym = '${Platform.environment['LOCALAPPDATA']}/Pub/Cache/hosted/pub.dev/material_symbols_icons-4.2960.0/lib/fonts/';
    await _font('packages/material_symbols_icons/MaterialSymbolsRounded', ['${sym}MaterialSymbolsRounded.ttf']);
    await _font('packages/material_symbols_icons/MaterialSymbolsOutlined', ['${sym}MaterialSymbolsOutlined.ttf']);
    await _font('MaterialSymbolsRounded', ['${sym}MaterialSymbolsRounded.ttf']);
  });
  final now = DateTime(2026, 11, 30, 10);
  setUp(() => SelectedDate.now = () => now);
  tearDown(() => SelectedDate.now = DateTime.now);

  final pages = <String, Widget Function(DateTime)>{
    ...s.screens,
    'Cài đặt': (_) => const SettingsPage(),
    'Giới thiệu': (_) => const AboutPage(),
    'Thông báo': (n) => NotificationsPage(now: n),
    'Đăng nhập': (_) => const SignInPage(),
    'Khởi động': (_) => const SplashPage(),
    'Khóa': (_) => const LockScreen(),
    'Bắt đầu': (_) => const OnboardingPage(),
  };
  final lockOverrides = lk.overrides(store: lk.MemLockStorage(), bio: lk.FakeBio(available: false), clock: lk.Clock());

  Future<void> shot(WidgetTester t, String name) async {
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(seconds: 1));
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/${name.replaceAll(' ', '_')}.png'));
  }

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';
    for (final e in pages.entries) {
      testWidgets('shot ${e.key} $mode', (t) async {
        t.view.physicalSize = const Size(1080, 2400);
        t.view.devicePixelRatio = 2.75;
        addTearDown(t.view.reset);
        final w = s.World(now);
        await t.pumpWidget(_host(w.api(MemCache()), e.value(now), dark ? Brightness.dark : Brightness.light, lockOverrides));
        await t.pump(const Duration(milliseconds: 500));
        await shot(t, '${e.key}-$mode');
        // "Bơ điền giúp" forms: as opened (defaults tagged), then after one sentence (unsure field highlighted).
        Future<void> form(String open, String name, String sentence) async {
          final b = find.byTooltip(open).evaluate().isNotEmpty ? find.byTooltip(open) : find.text(open);
          if (b.evaluate().isEmpty) return;
          await t.tap(b.first);
          await t.pump(const Duration(milliseconds: 600));
          await shot(t, '$name-$mode');
          await t.enterText(find.byKey(const ValueKey('bo-sentence')), sentence);
          await t.testTextInput.receiveAction(TextInputAction.done);
          await t.pump(const Duration(milliseconds: 600));
          await shot(t, '${name}_Bo-$mode');
        }

        if (e.key == 'Lịch') {
          await form('Thêm vào đây', 'Them_vao_lich', 'đi Đà Lạt cuối tuần ở Hồ Xuân Hương');
          final bar = find.byKey(const ValueKey('bo-sentence-bar'));
          if (bar.evaluate().isNotEmpty) await Navigator.of(t.element(bar)).maybePop();
          await t.pump(const Duration(milliseconds: 600));
          for (final v in ['Tuần', 'Tháng']) {
            final m = find.text(v);
            if (m.evaluate().isEmpty) continue;
            await t.tap(m.first);
            await shot(t, 'Lich_${v == 'Tuần' ? 'tuan' : 'thang'}-$mode');
          }
        }
        if (e.key == 'Việc cần làm') await form('Thêm việc', 'Viec_moi', 'gửi báo cáo gấp trước 17h thứ 6');
        if (e.key == 'Thói quen') await form('Thêm thói quen', 'Thoi_quen_moi', 'đọc sách 30 phút mỗi tối');
        if (e.key == 'Bắt đầu') {
          for (var i = 2; i <= 5; i++) {
            final next = find.byKey(ValueKey(i == 2 ? 'onb-start' : 'onb-skip'));
            if (next.evaluate().isEmpty) break;
            await t.tap(next.first);
            await shot(t, 'Bat_dau_$i-$mode');
          }
        }
        if (e.key == 'Khởi động') await t.pump(const Duration(seconds: 5));
      });
    }
  }
}
