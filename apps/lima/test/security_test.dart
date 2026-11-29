import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/features/assistant/assistant_page.dart';
import 'package:lima/features/checkin/checkin_page.dart';
import 'package:lima/features/checkin/geo.dart';
import 'package:lima/features/journal/journal_crypto.dart';

import 'support.dart';

// Small Argon2id parameters keep the test fast; production uses m = 19 MiB, t = 2, p = 1.
JournalCrypto fastCrypto() => JournalCrypto(argonMemoryKiB: 64, argonIterations: 1);

void main() {
  group('journal end-to-end encryption', () {
    test('round trip; wrong passcode fails; recovery key works; passcode change keeps entries', () async {
      final c = fastCrypto();
      final s = await c.setup('mat-ma-123');
      final entry = JournalEntry(text: 'Hôm nay hơi mệt nhưng vui', mood: 4, at: DateTime(2026, 11, 30, 21), place: 'Quận 1');
      final ct = await c.encryptEntry(s.dataKey, entry);
      final again = await c.decryptEntry(await c.unlock('mat-ma-123', s.envelope), ct);
      expect(again.text, entry.text);
      expect(again.mood, 4);
      expect(again.place, 'Quận 1');
      await expectLater(c.unlock('sai-ma', s.envelope), throwsA(isA<JournalLockedException>()));
      expect(s.recoveryKey, matches(RegExp(r'^([A-Z2-9]{4}-){7}[A-Z2-9]{4}$')));
      final viaRecovery = await c.recover(s.recoveryKey.toLowerCase().replaceAll('-', ' '), s.envelope);
      expect((await c.decryptEntry(viaRecovery, ct)).text, entry.text);
      await expectLater(c.recover('AAAA-BBBB-CCCC-DDDD-EEEE-FFFF-GGGG-HHHH', s.envelope), throwsA(isA<JournalLockedException>()));
      final env2 = await c.rewrap(viaRecovery, 'ma-moi-456', s.envelope);
      expect((await c.decryptEntry(await c.unlock('ma-moi-456', env2), ct)).mood, 4);
      await expectLater(c.unlock('mat-ma-123', env2), throwsA(isA<JournalLockedException>()));
    });

    test('server payloads carry ciphertext only (no plaintext, no key material)', () async {
      final c = fastCrypto();
      final s = await c.setup('mat-ma-123');
      final ct = await c.encryptEntry(s.dataKey, JournalEntry(text: 'bí mật riêng tư', mood: 1, at: DateTime(2026, 11, 30)));
      final envelopeJson = jsonEncode(s.envelope);
      expect(envelopeJson.contains('mat-ma-123'), isFalse);
      expect(envelopeJson.contains(s.recoveryKey), isFalse);
      expect(envelopeJson.contains(base64Encode(await s.dataKey.extractBytes())), isFalse);
      expect(utf8.decode(base64Decode(ct), allowMalformed: true).contains('bí mật'), isFalse);
      expect(s.envelope['kdf'], 'ARGON2ID');
      // Two encryptions of the same entry differ (random nonce).
      final e = JournalEntry(text: 'x', mood: 3, at: DateTime(2026));
      expect(await c.encryptEntry(s.dataKey, e), isNot(await c.encryptEntry(s.dataKey, e)));
      // Photo bytes too.
      final sealed = await c.sealBytes(s.dataKey, utf8.encode('PHOTO'));
      expect(utf8.decode(await c.openBytes(s.dataKey, sealed)), 'PHOTO');
    });

    test('production KDF parameters meet the OWASP Argon2id minimum', () {
      final c = JournalCrypto();
      expect(c.argonMemoryKiB, greaterThanOrEqualTo(19456));
      expect(c.argonIterations, greaterThanOrEqualTo(2));
    });
  });

  group('Nominatim (free OSM reverse geocoding)', () {
    test('≤ 1 request per second, identifying User-Agent, results cached per ~100 m', () async {
      final calls = <http.Request>[];
      var now = DateTime(2026, 11, 30, 10);
      final waits = <Duration>[];
      final client = MockClient((req) async {
        calls.add(req);
        return http.Response.bytes(utf8.encode(jsonEncode({'name': 'Nhà thờ Đức Bà', 'address': {}})), 200);
      });
      final n = NominatimClient(client: client, clock: () => now, sleep: (d) async {
        waits.add(d);
        now = now.add(d);
      });
      final a = await n.reverse(10.776889, 106.700806);
      final b = await n.reverse(10.777001, 106.700999); // same ~100 m cell → cache
      final c = await n.reverse(10.780000, 106.700806);
      expect([a, b, c], ['Nhà thờ Đức Bà', 'Nhà thờ Đức Bà', 'Nhà thờ Đức Bà']);
      expect(calls, hasLength(2));
      expect(calls.first.headers['User-Agent'], NominatimClient.userAgent);
      expect(NominatimClient.userAgent.contains('@'), isFalse);
      expect(waits.single.inMilliseconds, 1000);
    });
    test('network failure → null, never throws', () async {
      final n = NominatimClient(client: MockClient((_) async => throw http.ClientException('x')));
      expect(await n.reverse(10, 106), isNull);
    });
  });

  test('check-in with a fake location posts coordinates and the place name only', () async {
    final server = FakeServer();
    Map<String, dynamic>? sent;
    server.routes['POST /life/checkins'] = (r) => sent = (jsonDecode(r.body) as Map).cast<String, dynamic>();
    final geo = NominatimClient(client: MockClient((_) async => http.Response.bytes(utf8.encode(jsonEncode({'name': 'Công viên'})), 200)));
    final r = await doCheckin(location: _FakeLoc(), geo: geo, api: server.api());
    expect(r, isNotNull);
    expect(sent!.keys.toSet(), {'id', 'lat', 'lon', 'at', 'place_name'});
    expect(sent!['place_name'], 'Công viên');
    expect(await doCheckin(location: _NoLoc(), geo: geo, api: server.api()), isNull); // permission denied → nothing sent
  });
  test('assistant calls are fenced to /life and memory endpoints', () {
    expect(allowedCall('POST', '/life/events'), isTrue);
    expect(allowedCall('DELETE', '/life/events/abc'), isTrue);
    expect(allowedCall('POST', '/commands'), isFalse);
    expect(allowedCall('POST', '/devices/revoke'), isFalse);
    expect(allowedCall('GET', '/life/day'), isFalse);
    expect(allowedCall('POST', '/life/../commands'), isFalse);
  });
}

class _FakeLoc implements LocationSource {
  @override
  Future<({double lat, double lon})?> current() async => (lat: 10.776889, lon: 106.700806);
}

class _NoLoc implements LocationSource {
  @override
  Future<({double lat, double lon})?> current() async => null;
}
