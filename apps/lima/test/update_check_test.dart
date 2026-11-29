import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/features/update/update_check.dart';
import 'package:lima/features/update/update_service.dart';

Map<String, dynamic> _release({
  String tag = 'lima-v1.0.1+2',
  String body = '',
  bool prerelease = false,
  bool draft = false,
  List<Map<String, dynamic>>? assets,
}) =>
    {
      'tag_name': tag,
      'draft': draft,
      'prerelease': prerelease,
      'body': body,
      'html_url': 'https://github.com/NhanSamLe/money-manage-app/releases/tag/$tag',
      'assets': assets ??
          [
            {'name': 'LiMa-1.0.1-2.apk', 'size': 1234, 'browser_download_url': 'https://github.com/x/LiMa-1.0.1-2.apk'},
          ],
    };

Map<String, dynamic> _moma(String tag) => {
      'tag_name': tag,
      'draft': false,
      'prerelease': false,
      'body': '',
      'assets': [
        {'name': 'MoMa-$tag.apk', 'size': 99, 'browser_download_url': 'https://github.com/x/MoMa.apk'},
      ],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('parseLimaTag: only lima-v tags', () {
    expect(parseLimaTag('lima-v1.0.1+2'), (versionName: '1.0.1', build: 2));
    expect(parseLimaTag(' lima-v1.10.3+120 '), (versionName: '1.10.3', build: 120));
    expect(parseLimaTag('v1.3.1+8'), isNull); // MoMa
    expect(parseLimaTag('lima-v1.0.1'), isNull);
    expect(parseLimaTag('latest'), isNull);
  });

  test('fromGitHub picks the LiMa APK asset, ignores MoMa assets, compares builds', () {
    final r = LimaRelease.fromGitHub(_release(assets: [
      {'name': 'checksums.txt', 'size': 10, 'browser_download_url': 'https://github.com/x/checksums.txt'},
      {'name': 'MoMa-1.3.1+8.apk', 'size': 1, 'browser_download_url': 'https://github.com/x/MoMa.apk'},
      {
        'name': 'LiMa-1.0.1-2.apk',
        'size': 1234,
        'digest': 'sha256:${'ab' * 32}',
        'browser_download_url': 'https://github.com/x/LiMa.apk',
      },
    ]))!;
    expect(r.versionName, '1.0.1');
    expect(r.build, 2);
    expect(r.apkUrl, 'https://github.com/x/LiMa.apk');
    expect(r.apkSize, 1234);
    expect(r.sha256, 'ab' * 32);
    expect(isNewerBuild(r, '1'), isTrue);
    expect(isNewerBuild(r, '2'), isFalse);
    expect(isNewerBuild(r, '3'), isFalse);
    expect(isNewerBuild(r, ''), isFalse);
  });

  test('unusable releases are ignored', () {
    expect(LimaRelease.fromGitHub(_release(prerelease: true)), isNull);
    expect(LimaRelease.fromGitHub(_release(draft: true)), isNull);
    expect(LimaRelease.fromGitHub(_release(tag: 'lima-v1.0.1')), isNull);
    expect(LimaRelease.fromGitHub(_release(assets: [])), isNull);
    // A MoMa APK on a LiMa tag is never picked.
    expect(LimaRelease.fromGitHub(_release(assets: [
      {'name': 'MoMa-1.0.1.apk', 'size': 5, 'browser_download_url': 'https://github.com/x/MoMa.apk'},
    ])), isNull);
    // Untrusted host, plain HTTP, unknown size.
    expect(LimaRelease.fromGitHub(_release(assets: [
      {'name': 'LiMa-1.apk', 'size': 5, 'browser_download_url': 'https://evil.example/LiMa.apk'},
    ])), isNull);
    expect(LimaRelease.fromGitHub(_release(assets: [
      {'name': 'LiMa-1.apk', 'size': 5, 'browser_download_url': 'http://github.com/x/LiMa.apk'},
    ])), isNull);
    expect(LimaRelease.fromGitHub(_release(assets: [
      {'name': 'LiMa-1.apk', 'browser_download_url': 'https://github.com/x/LiMa.apk'},
    ])), isNull);
  });

  test('pick: newest LiMa release among mixed MoMa / LiMa releases', () {
    final r = LimaRelease.pick([
      _moma('v1.3.1+8'),
      _release(tag: 'lima-v1.0.1+2'),
      _moma('v1.4.0+9'),
      _release(tag: 'lima-v1.1.0+4', assets: [
        {'name': 'LiMa-1.1.0-4.apk', 'size': 7, 'browser_download_url': 'https://github.com/x/LiMa-4.apk'},
      ]),
      _release(tag: 'lima-v1.2.0+5', prerelease: true),
      _release(tag: 'lima-v1.0.0+1'),
    ])!;
    expect(r.tag, 'lima-v1.1.0+4');
    expect(r.build, 4);
    expect(r.apkUrl, 'https://github.com/x/LiMa-4.apk');
    expect(LimaRelease.pick([_moma('v1.3.1+8'), _moma('v1.4.0+9')]), isNull);
  });

  test('trusted hosts and sizes', () {
    expect(isTrustedUpdateUrl('https://github.com/a'), isTrue);
    expect(isTrustedUpdateUrl('https://objects.githubusercontent.com/a'), isTrue);
    expect(isTrustedUpdateUrl('http://objects.githubusercontent.com/a'), isFalse);
    expect(isTrustedUpdateUrl('https://github.com.evil.example/a'), isFalse);
    expect(formatMegabytes(25690112), '24,5 MB');
    expect(formatMegabytes(1048576), '1 MB');
  });

  test('stripMarkdown keeps readable text', () {
    const md = '## Có gì mới\r\n\r\n'
        '* **Lịch** tự xếp\r\n'
        '- Sửa lỗi `thói quen` ([#12](https://github.com/x/pull/12))\r\n\r\n\r\n'
        '> Ghi chú: *cần* cập nhật\r\n'
        '---\r\n'
        '![logo](https://x/logo.png)';
    expect(stripMarkdown(md), 'Có gì mới\n\n- Lịch tự xếp\n- Sửa lỗi thói quen (#12)\n\nGhi chú: cần cập nhật\n\nlogo');
  });

  group('UpdateService', () {
    late Directory tmp;
    const channel = MethodChannel('lima/updater-test');
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('lima_update');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'updateDir') return '${tmp.path}/updates';
        if (call.method == 'install') return 'wrong_package';
        return null;
      });
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      tmp.deleteSync(recursive: true);
    });

    UpdateService svc(MockClient c) => UpdateService(client: c, channel: channel, installed: () async => const InstalledVersion('1.0.0', '1'));

    test('check lists /releases (never /latest) and returns the newer LiMa build', () async {
      Uri? asked;
      final s = svc(MockClient((req) async {
        asked = req.url;
        return http.Response.bytes(utf8.encode(jsonEncode([_moma('v1.4.0+9'), _release()])), 200);
      }));
      final st = await s.check();
      expect(asked.toString(), releasesUrl);
      expect(asked!.path.endsWith('/latest'), isFalse);
      expect(st.release?.build, 2);
      final none = await UpdateService(
        client: MockClient((_) async => http.Response(jsonEncode([_release()]), 200)),
        channel: channel,
        installed: () async => const InstalledVersion('1.0.1', '2'),
      ).check();
      expect(none.release, isNull);
    });

    test('download follows trusted redirects, checks size and SHA-256, names the file LiMa-<ver>-<build>.apk', () async {
      final bytes = List<int>.generate(1234, (i) => i % 251);
      final sha = sha256.convert(bytes).toString();
      final hosts = <String>[];
      final client = MockClient((req) async {
        hosts.add(req.url.host);
        if (req.url.host == 'github.com') return http.Response('', 302, headers: {'location': 'https://objects.githubusercontent.com/f'});
        return http.Response.bytes(bytes, 200);
      });
      final rel = LimaRelease.fromGitHub(_release(assets: [
        {'name': 'LiMa-1.0.1-2.apk', 'size': 1234, 'digest': 'sha256:$sha', 'browser_download_url': 'https://github.com/x/LiMa.apk'},
      ]))!;
      final progress = <double?>[];
      final f = await svc(client).download(rel, onProgress: progress.add);
      expect(hosts, ['github.com', 'objects.githubusercontent.com']);
      expect(f.path.endsWith('LiMa-1.0.1-2.apk'), isTrue);
      expect(f.lengthSync(), 1234);
      expect(progress.last, 1.0);
      expect(await svc(client).install(f), InstallOutcome.wrongPackage);
    });

    test('download refuses untrusted redirects, wrong size and wrong SHA-256', () async {
      final rel = LimaRelease.fromGitHub(_release())!; // size 1234
      final evil = MockClient((req) async =>
          req.url.host == 'github.com' ? http.Response('', 302, headers: {'location': 'https://evil.example/f'}) : http.Response.bytes(List.filled(1234, 1), 200));
      await expectLater(svc(evil).download(rel), throwsA(isA<UpdateException>()));
      final short = MockClient((_) async => http.Response.bytes(List.filled(1000, 1), 200));
      await expectLater(svc(short).download(rel), throwsA(isA<UpdateException>()));
      final shaRel = LimaRelease.fromGitHub(_release(assets: [
        {'name': 'LiMa-1.apk', 'size': 4, 'digest': 'sha256:${'0' * 64}', 'browser_download_url': 'https://github.com/x/LiMa.apk'},
      ]))!;
      final bad = MockClient((_) async => http.Response.bytes([1, 2, 3, 4], 200));
      await expectLater(svc(bad).download(shaRel), throwsA(isA<UpdateException>()));
      expect(Directory('${tmp.path}/updates').listSync(), isEmpty);
    });
  });
}
