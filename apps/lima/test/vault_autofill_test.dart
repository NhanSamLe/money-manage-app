import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/api.dart';
import 'package:lima/core/providers.dart';
import 'package:lima/features/vault/vault.dart';
import 'package:lima/features/vault/vault_autofill.dart';
import 'package:lima/features/vault/vault_page.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

VaultCrypto fastVault() => VaultCrypto(argonMemoryKiB: 1024, argonIterations: 1);

Map<String, Object?> _fixture(String name) => (jsonDecode(File('test/fixtures/$name').readAsStringSync()) as Map).cast<String, Object?>();

class FakeAutofill implements AutofillBridge {
  final calls = <String>[];
  final pendingRows = <PendingRow>[];
  final queued = <String, String>{};
  List<Object?>? syncedRows;
  Map<String, Object?>? syncedEnvelope;
  List<int>? key;
  ({String uri, String text})? csv;
  AutofillStatus st = const AutofillStatus(supported: true);
  @override
  Future<void> ack(String id, int version, String ciphertext) async {
    calls.add('ack:$id:$version');
    pendingRows.removeWhere((p) => p.id == id && p.ciphertext == ciphertext);
  }

  @override
  Future<Map<String, ({Uint8List? icon, String name})>> appInfo(List<String> packages) async => {for (final p in packages) p: (name: 'App $p', icon: null)};
  @override
  Future<void> clearNever() async => calls.add('clearNever');
  @override
  Future<bool> deleteDocument(String uri) async {
    calls.add('delete:$uri');
    return true;
  }

  @override
  Future<void> lock() async {
    calls.add('lock');
    key = null;
  }

  @override
  Future<void> openSettings() async => calls.add('openSettings');
  @override
  Future<List<PendingRow>> pending() async => List.of(pendingRows);
  @override
  Future<({String text, String uri})?> pickCsv() async => csv;
  @override
  Future<void> queue(String id, String ciphertext) async => queued[id] = ciphertext;
  @override
  Future<void> setBioBlob(String? blob) async => calls.add('bio:${blob != null}');
  @override
  Future<void> setLockMinutes(int minutes) async => calls.add('lockMinutes:$minutes');
  @override
  Future<AutofillStatus> status() async => st;
  @override
  Future<void> sync({Map<String, Object?>? envelope, required List<Object?> rows}) async {
    calls.add('sync');
    syncedEnvelope = envelope;
    syncedRows = rows;
  }

  @override
  Future<void> unlocked(List<int> key) async {
    calls.add('unlocked');
    this.key = key;
  }
}

/// A fake vault server with versions and the expected_version guard (409 VERSION_CONFLICT like the API).
class VaultServer {
  Map<String, Object?>? key;
  final items = <String, Map<String, Object?>>{};
  final puts = <String>[];
  bool offline = false;
  late final client = MockClient((req) async {
    if (offline) throw http.ClientException('offline');
    http.Response ok(Object? data) => http.Response.bytes(utf8.encode(jsonEncode({'data': data})), 200, headers: {'content-type': 'application/json'});
    final path = '${req.method} ${req.url.path.replaceFirst('/v1', '')}';
    switch (path) {
      case 'GET /life/vault/key':
        return ok(key);
      case 'PUT /life/vault/key':
        key = {...(jsonDecode(req.body) as Map).cast<String, Object?>(), 'version': 1};
        return ok(key);
      case 'GET /life/vault/items':
        return ok(items.values.toList());
      case 'PUT /life/vault/items':
        final b = (jsonDecode(req.body) as Map).cast<String, Object?>();
        puts.add(req.body);
        final v = (items['${b['id']}']?['version'] as int?) ?? 0;
        if (b['expected_version'] != null && b['expected_version'] != v) {
          return http.Response.bytes(utf8.encode(jsonEncode({'error': {'code': 'VERSION_CONFLICT', 'message': 'Đã đổi ở nơi khác'}})), 409, headers: {'content-type': 'application/json'});
        }
        items['${b['id']}'] = {'id': b['id'], 'ciphertext': b['ciphertext'], 'deleted': false, 'version': v + 1};
        return ok({'id': b['id'], 'version': v + 1});
    }
    return http.Response.bytes(utf8.encode(jsonEncode({'error': {'code': 'NOT_FOUND', 'message': 'Không tìm thấy'}})), 404);
  });
  LimaApi api({LimaCache? cache}) => LimaApi(FakeStore(), client: client, cache: cache, base: 'https://api.test/v1', token: () => 't');
}

void main() {
  group('domain matching (shared fixture with the Kotlin service)', () {
    final f = _fixture('autofill_domains.json');
    test('registrable domain (eTLD+1, IDN → punycode, fail closed)', () {
      for (final row in f['registrable'] as List) {
        expect(VaultDomains.registrable(row[0] as String), row[1], reason: 'registrable(${row[0]})');
      }
    });
    test('same site: subdomains yes; lookalikes, homographs, other suffixes and shared hosts no', () {
      for (final row in f['sameSite'] as List) {
        expect(VaultDomains.sameSite(row[0] as String, row[1] as String), row[2], reason: 'sameSite(${row[0]}, ${row[1]})');
      }
    });
    test('punycode encoder (RFC 3492 sample)', () {
      expect(VaultDomains.punycode('bücher'), 'bcher-kva');
      expect(VaultDomains.punycode('ü'), 'tda');
    });
  });

  group('item JSON schema (inside the ciphertext)', () {
    const cert = 'f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83';
    test('apps and domains round trip; unknown keys survive; unsafe links dropped', () {
      final i = VaultItem.fromJson('a', 3, {
        'title': 'Zalo',
        'username': '0901',
        'password': 'p',
        'apps': [
          {'package': 'com.zing.zalo', 'cert_sha256': cert.toUpperCase()},
          {'package': 'com.no.cert'},
          {'package': 'not a package', 'cert_sha256': cert},
          'junk',
        ],
        'domains': ['Chat.Zalo.me', 'chat.zalo.me', 'bad host!', 42],
        'future_field': {'x': 1},
      });
      expect(i.apps, [const VaultApp('com.zing.zalo', cert)]);
      expect(i.domains, ['chat.zalo.me']);
      final j = i.toJson();
      expect(j.keys.toSet(), {'title', 'username', 'password', 'url', 'note', 'updated', 'apps', 'domains', 'future_field'});
      expect(j['apps'], [
        {'package': 'com.zing.zalo', 'cert_sha256': cert},
      ]);
      expect(j['future_field'], {'x': 1});
      final back = VaultItem.fromJson('a', 3, (jsonDecode(jsonEncode(j)) as Map).cast<String, Object?>());
      expect(back.apps, i.apps);
      expect(back.domains, i.domains);
      expect(back.copyWith(password: 'q').toJson()['future_field'], {'x': 1});
    });
    test('items written before autofill (no apps / domains, wrong types) still open', () {
      final i = VaultItem.fromJson('b', 1, {'title': 'Cũ', 'password': 'x', 'apps': 'nope', 'domains': null});
      expect(i.apps, isEmpty);
      expect(i.domains, isEmpty);
      expect(i.password, 'x');
    });
  });

  group('crypto', () {
    test('round trip with apps / domains; the Kotlin test vector opens in Dart too', () async {
      final c = fastVault();
      final s = await c.setup('Ngựa-vằn-tím-2026!');
      const item = VaultItem(id: 'a', title: 'Bank', username: 'sam', password: 'Pa55', apps: [VaultApp('vn.abc.bank', 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')], domains: ['abc.com.vn']);
      final ct = await c.sealString(s.dataKey, jsonEncode(item.toJson()));
      expect(ct, isNot(contains('Pa55')));
      expect(ct, isNot(contains('abc.com.vn')));
      final back = VaultItem.fromJson('a', 1, (jsonDecode(await c.openString(s.dataKey, ct)) as Map).cast<String, Object?>());
      expect(back.apps.single.package, 'vn.abc.bank');

      final v = _fixture('vault_autofill_vector.json');
      final env = (v['envelope'] as Map).cast<String, Object?>();
      final k = await VaultCrypto().unlock(v['master'] as String, env);
      expect(base64Encode(await k.extractBytes()), v['data_key_b64']);
      final opened = VaultItem.fromJson('a', 1, (jsonDecode(await c.openString(k, v['item_ciphertext'] as String)) as Map).cast<String, Object?>());
      expect(opened.password, v['item_password']);
      expect(opened.domains, ['abc.com.vn']);
    });
    test('KDF parameters from the server are bounded (PR-L-03)', () async {
      final s = await fastVault().setup('Ngựa-vằn-tím-2026!');
      for (final bad in [
        {'m': 4194304, 't': 3, 'p': 1},
        {'m': 65536, 't': 1000, 'p': 1},
        {'m': 65536, 't': 3, 'p': 64},
      ]) {
        await expectLater(VaultCrypto().unlock('Ngựa-vằn-tím-2026!', {...s.envelope, 'kdf_params': bad}), throwsA(isA<VaultTamperedException>()));
      }
    });
  });

  group('generator and local checks', () {
    test('generator: chosen length, symbols on / off, every class present', () {
      final g = PasswordGenerator();
      for (final n in [12, 16, 20, 32]) {
        final p = g.generate(length: n, useSymbols: false);
        expect(p, hasLength(n));
        expect(p, isNot(matches(RegExp(r'[^A-Za-z0-9]'))));
        expect(p, matches(RegExp(r'[a-z]')));
        expect(p, matches(RegExp(r'[A-Z]')));
        expect(p, matches(RegExp(r'\d')));
      }
      expect(g.generate(length: 32), matches(RegExp(r'[!@#$%^&*\-_=+?]')));
      expect(g.generate(length: 200), hasLength(64));
    });
    test('weak and reused passwords (computed on the phone)', () {
      final a = PasswordAudit.of(const [
        VaultItem(id: '1', title: 'a', password: '123456'),
        VaultItem(id: '2', title: 'b', password: 'Ngựa-vằn-tím-2026!'),
        VaultItem(id: '3', title: 'c', password: 'Ngựa-vằn-tím-2026!'),
        VaultItem(id: '4', title: 'd', password: 'xK9#mP2\$vL7!qR4&'),
        VaultItem(id: '5', title: 'e', password: ''),
      ]);
      expect(a.weak, {'1'});
      expect(a.reused, {'2', '3'});
    });
  });

  group('CSV import (Google Password Manager / Chrome)', () {
    var n = 0;
    String id() => 'id${n++}';
    test('header, quotes, commas and line breaks in fields, app links, duplicates, empty passwords', () {
      const csv = '﻿name,url,username,password,note\r\n'
          'Google,https://accounts.google.com/signin,sam@gmail.com,"pa,ss ""1""",\r\n'
          'Google,https://accounts.google.com/signin,sam@gmail.com,"pa,ss ""1""",\r\n'
          'Ngân hàng,https://ebank.abc.com.vn/login,sam,p2,"dòng 1\ndòng 2"\r\n'
          'Zalo,android://8P1sW0EPJcslw7UzRsiXL64w-O50Ed-RBICtay1g24M=@com.zing.zalo/,0901,p3,\r\n'
          'Trống,https://x.vn,u,,\r\n'
          'Lạ,https://bücher.example.com.vn,u,p4,\r\n';
      final items = CsvImport.parse(csv, newId: id);
      expect(items, hasLength(4));
      expect(items[0].password, 'pa,ss "1"');
      expect(items[0].domains, ['accounts.google.com']);
      expect(items[1].note, 'dòng 1\ndòng 2');
      expect(items[1].domains, ['ebank.abc.com.vn']);
      expect(items[2].apps, [const VaultApp('com.zing.zalo', 'f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83')]);
      expect(items[2].domains, isEmpty);
      expect(items[3].domains, ['xn--bcher-kva.example.com.vn']);
      expect(vaultHasLogin(items, items[0]), isTrue);
      expect(vaultHasLogin(items.sublist(1), items[0]), isFalse);
    });
    test('no header → name,url,username,password order', () {
      final items = CsvImport.parse('Tiki,https://tiki.vn,sam,p1\n', newId: id);
      expect(items.single.title, 'Tiki');
      expect(items.single.domains, ['tiki.vn']);
    });
    test('android:// links need a 32-byte certificate', () {
      expect(androidAppFromUrl('android://abc@com.x.y/'), isNull);
      expect(androidAppFromUrl('https://com.x.y/'), isNull);
    });
  });

  group('autofill sync', () {
    test('uploads ciphertext saved by autofill (conflict → last write wins), then refreshes the offline copy', () async {
      final vs = VaultServer();
      final api = vs.api();
      final repo = VaultRepository(api, crypto: fastVault());
      final s = await repo.setup('Ngựa-vằn-tím-2026!');
      await repo.save(s.key, const VaultItem(id: 'a', title: 'A', password: 'old'));
      await repo.save(s.key, const VaultItem(id: 'a', title: 'A', password: 'newer-on-web', version: 1)); // server now v2
      final af = FakeAutofill();
      final sealed = await repo.crypto.sealString(s.key, jsonEncode(const VaultItem(id: 'a', title: 'A', password: 'from-autofill').toJson()));
      af.pendingRows.add((id: 'a', version: 1, ciphertext: sealed));
      final b = await repo.crypto.sealString(s.key, jsonEncode(const VaultItem(id: 'b', title: 'B', password: 'new').toJson()));
      af.pendingRows.add((id: 'b', version: 0, ciphertext: b));
      expect(await VaultAutofillSync(repo, af).run(), 2);
      expect(af.pendingRows, isEmpty);
      expect(af.calls, containsAllInOrder(['ack:a:3', 'ack:b:1', 'sync']));
      final items = await repo.items(s.key);
      expect(items.firstWhere((i) => i.id == 'a').password, 'from-autofill');
      expect(af.syncedRows, hasLength(2));
      final pushed = jsonEncode({'rows': af.syncedRows, 'env': af.syncedEnvelope});
      for (final secret in ['from-autofill', 'Ngựa-vằn-tím-2026!', base64Encode(await s.key.extractBytes())]) {
        expect(pushed, isNot(contains(secret)));
      }
    });
    test('offline: nothing is lost, rows stay pending', () async {
      final vs = VaultServer();
      final repo = VaultRepository(vs.api(), crypto: fastVault());
      final af = FakeAutofill()..pendingRows.add((id: 'x', version: 0, ciphertext: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'));
      vs.offline = true;
      expect(await VaultAutofillSync(repo, af).run(), 0);
      expect(af.pendingRows, hasLength(1));
    });
  });

  group('vault page', () {
    Widget app(VaultServer server, Widget home, FakeAutofill af) => ProviderScope(
          overrides: [
            limaApiProvider.overrideWithValue(server.api(cache: MemCache())),
            autofillBridgeProvider.overrideWithValue(af),
          ],
          child: MaterialApp(theme: buildLimaTheme(), home: home),
        );

    testWidgets('unlock hands the key to autofill; weak / reused flags; autofill card; CSV import uploads only ciphertext', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 3200 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final vs = VaultServer();
      final crypto = fastVault();
      late SecretKey dataKey;
      await tester.runAsync(() async {
        final s = await crypto.setup('Ngựa-vằn-tím-2026!');
        dataKey = s.dataKey;
        vs.key = {...s.envelope, 'version': 1};
        for (final (id, title, pw) in [('a', 'Ngân hàng ABC', '123456'), ('b', 'Email', 'Trùng-lặp-2026!x'), ('c', 'Shop', 'Trùng-lặp-2026!x')]) {
          vs.items[id] = {'id': id, 'ciphertext': await crypto.sealString(s.dataKey, jsonEncode({'title': title, 'username': 'sam', 'password': pw})), 'version': 1, 'deleted': false};
        }
      });
      final af = FakeAutofill()
        ..st = const AutofillStatus(supported: true, enabled: false, never: 2)
        ..csv = (uri: 'content://x/1', text: 'name,url,username,password\nTiki,https://tiki.vn,sam,Bí-mật-CSV-1\nNgân hàng ABC,,sam,123456\n');
      await tester.pumpWidget(app(vs, VaultPage(repo: VaultRepository(vs.api(), crypto: crypto)), af));
      await tester.pumpAndSettle();
      expect(af.calls, contains('sync')); // offline copy refreshed even while locked
      await tester.enterText(find.byType(TextField).first, 'Ngựa-vằn-tím-2026!');
      await tester.runAsync(() async {
        await tester.tap(find.text('Mở két'));
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pumpAndSettle();
      expect(find.text('Ngân hàng ABC'), findsOneWidget);
      expect(af.key, await tester.runAsync(() => dataKey.extractBytes()));
      expect(find.text('Mật khẩu yếu'), findsOneWidget);
      expect(find.text('Dùng lại'), findsNWidgets(2));
      expect(find.text('Chưa chọn LiMa'), findsOneWidget);
      await tester.tap(find.text('Chọn LiMa để tự động điền'));
      await tester.pumpAndSettle();
      expect(af.calls, contains('openSettings'));
      await tester.tap(find.text('15 phút'));
      await tester.pumpAndSettle();
      expect(af.calls, contains('lockMinutes:15'));
      expect(find.text('Không lưu cho 2 app hoặc trang'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.text('Nhập từ tệp CSV'));
        await Future<void>.delayed(const Duration(seconds: 1));
      });
      await tester.pumpAndSettle();
      expect(find.text('Đã nhập 1 mật khẩu'), findsOneWidget);
      expect(find.textContaining('1 mục đã có trong két'), findsOneWidget);
      expect(vs.puts.join(), isNot(contains('Bí-mật-CSV-1')));
      expect(vs.puts.join(), isNot(contains('tiki.vn')));
      await tester.tap(find.text('Xóa tệp CSV'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200))); // the import runs in the real-async zone
      await tester.pumpAndSettle();
      expect(af.calls, contains('delete:content://x/1'));
      expect(find.text('Tiki'), findsOneWidget);
      expect(find.textContaining('·'), findsNothing);

      await tester.tap(find.byIcon(Symbols.lock_rounded));
      await tester.pumpAndSettle();
      expect(af.calls.last, 'lock');
      expect(af.key, isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  test('API errors keep their codes for the sync loop', () {
    expect(ApiException('OFFLINE', 'x').offline, isTrue);
  });
}
