import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/api.dart';
import 'package:lima/features/profile/avatar.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

/// The whole phone copy in memory (photo, version, queued change).
class MemoryAvatarStore extends AvatarStore {
  AvatarCache c = AvatarCache.empty;
  @override
  Future<Uint8List?> load() async => c.bytes;
  @override
  Future<AvatarCache> read() async => c;
  @override
  Future<void> write(AvatarCache v) async => c = v;
  @override
  Future<void> clear() async => c = AvatarCache.empty;
}

/// The server: one photo + version; [offline] makes every call fail like the API client does.
class FakeRemote implements AvatarRemote {
  Uint8List? bytes;
  String? ver;
  bool offline = false;
  int uploads = 0, downloads = 0, removes = 0, n = 0;

  void _net() {
    if (offline) throw ApiException('OFFLINE', 'offline', retryable: true);
  }

  @override
  Future<String?> version() async {
    _net();
    return ver;
  }

  @override
  Future<Uint8List> download() async {
    _net();
    downloads++;
    return bytes!;
  }

  @override
  Future<String> upload(Uint8List jpeg) async {
    _net();
    uploads++;
    bytes = jpeg;
    return ver = 'v${++n}';
  }

  @override
  Future<void> remove() async {
    _net();
    removes++;
    bytes = null;
    ver = null;
  }
}

final a = Uint8List.fromList([0xff, 0xd8, 0xff, 1]);
final b = Uint8List.fromList([0xff, 0xd8, 0xff, 2]);

/// A real 8 x 8 PNG so MemoryImage can paint it in widget tests.
final png = Uint8List.fromList(img.encodePng(img.Image(width: 8, height: 8)));

void main() {
  late MemoryAvatarStore store;
  late FakeRemote server;
  late AvatarSync sync;
  setUp(() {
    store = MemoryAvatarStore();
    server = FakeRemote();
    sync = AvatarSync(store, server);
  });

  group('sync rules (same as MoMa)', () {
    test('a newer server version (a photo changed in MoMa) replaces the cached photo', () async {
      store.c = AvatarCache(bytes: a, version: 'v1');
      server
        ..bytes = b
        ..ver = 'v2';
      expect((await sync.run()).bytes, b);
      expect(store.c.version, 'v2');
      await sync.run();
      expect(server.downloads, 1); // unchanged version: nothing downloaded again
    });

    test('a photo only on this phone is uploaded once', () async {
      store.c = AvatarCache(bytes: a);
      expect((await sync.run()).version, 'v1');
      await sync.run();
      expect(server.bytes, a);
      expect(server.uploads, 1);
    });

    test('a photo removed in MoMa is removed here', () async {
      store.c = AvatarCache(bytes: a, version: 'v1');
      expect((await sync.run()).bytes, isNull);
      expect(store.c.bytes, isNull);
    });

    test('a pick while offline is queued and uploaded when back online', () async {
      server.offline = true;
      await sync.setPhoto(a);
      expect((await sync.run()).bytes, a);
      expect(store.c.pending, AvatarPending.upload);
      server.offline = false;
      await sync.run();
      expect(server.bytes, a);
      expect(store.c.pending, AvatarPending.none);
      expect(store.c.version, server.ver);
    });

    test('remove is queued offline and deletes on the server later', () async {
      server
        ..bytes = a
        ..ver = 'v1';
      store.c = AvatarCache(bytes: a, version: 'v1');
      server.offline = true;
      await sync.removePhoto();
      expect((await sync.run()).bytes, isNull);
      expect(store.c.pending, AvatarPending.delete);
      server.offline = false;
      await sync.run();
      expect(server.removes, 1);
      expect(server.bytes, isNull);
      expect(store.c.pending, AvatarPending.none);
    });
  });

  test('ApiAvatarRemote speaks /v1/profile/avatar with the owner headers and never uses a saved copy', () async {
    final reqs = <http.Request>[];
    String? ver;
    Uint8List? stored;
    final client = MockClient((r) async {
      reqs.add(r);
      expect(r.headers['authorization'], 'Bearer t');
      final path = r.url.path;
      Map<String, Object?> data(Object? d) => {'data': d};
      if (r.method == 'GET' && path == '/v1/profile/avatar/meta') {
        return http.Response(jsonEncode(data(ver == null ? null : {'version': ver})), 200);
      }
      if (r.method == 'PUT' && path == '/v1/profile/avatar') {
        stored = r.bodyBytes;
        ver = 'x1';
        return http.Response(jsonEncode(data({'version': ver, 'updated_at': '2026-11-29T00:00:00Z'})), 200);
      }
      if (r.method == 'GET' && path == '/v1/profile/avatar') return http.Response.bytes(stored!, 200, headers: {'etag': '"$ver"'});
      if (r.method == 'DELETE') {
        ver = null;
        return http.Response(jsonEncode(data({'deleted': true})), 200);
      }
      return http.Response('{}', 404);
    });
    final api = LimaApi(FakeStore(), client: client, cache: MemCache(), base: 'https://api.test/v1', token: () => 't');
    final remote = ApiAvatarRemote(api);
    expect(await remote.version(), isNull);
    expect(await remote.upload(a), 'x1');
    expect(reqs.last.headers['content-type'], 'image/jpeg');
    expect(await remote.version(), 'x1');
    expect(await remote.download(), a);
    await remote.remove();
    expect(await remote.version(), isNull);
  });

  test('squareAvatarJpeg makes a centred 512 x 512 JPEG well under 512 KB', () {
    final src = img.Image(width: 768, height: 1024);
    img.fill(src, color: img.ColorRgb8(255, 122, 107));
    final out = squareAvatarJpeg(img.encodeJpg(src, quality: 95));
    final back = img.decodeJpg(out)!;
    expect((back.width, back.height), (512, 512));
    expect(out.length, lessThan(512 * 1024));
    expect(() => squareAvatarJpeg(Uint8List.fromList([1, 2, 3])), throwsFormatException);
  });

  group('OwnerAvatarEditor', () {
    Future<ProviderContainer> pump(WidgetTester t) async {
      await t.pumpWidget(ProviderScope(
        overrides: [
          avatarStoreProvider.overrideWithValue(store),
          avatarRemoteProvider.overrideWithValue(server),
          avatarCanSyncProvider.overrideWithValue(() => true),
        ],
        child: MaterialApp(theme: buildLimaTheme(), home: const Scaffold(body: Center(child: OwnerAvatarEditor()))),
      ));
      await t.pumpAndSettle();
      return ProviderScope.containerOf(t.element(find.byType(OwnerAvatarEditor)));
    }

    testWidgets('silhouette in a sunrise ring, never initials; picker sheet offers camera and gallery', (t) async {
      await pump(t);
      expect(find.byKey(const ValueKey('avatar-placeholder')), findsOneWidget);
      expect(find.text('Xóa ảnh'), findsNothing);
      await t.tap(find.byKey(const ValueKey('avatar-change')));
      await t.pumpAndSettle();
      expect(find.text('Chọn ảnh đại diện'), findsOneWidget);
      expect(find.text('Chụp ảnh'), findsOneWidget);
      expect(find.text('Chọn từ thư viện'), findsOneWidget);
    });

    testWidgets('opening the profile downloads the photo changed in MoMa; Xóa ảnh asks, then removes everywhere', (t) async {
      server
        ..bytes = png
        ..ver = 'm1';
      final c = await pump(t);
      expect(c.read(avatarProvider).value, png);
      expect(find.byKey(const ValueKey('avatar-photo')), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('avatar-remove')));
      await t.pumpAndSettle();
      expect(find.text('Xóa ảnh đại diện?'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('lima-dialog-primary')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('avatar-placeholder')), findsOneWidget);
      expect(server.removes, 1);
      expect(store.c.bytes, isNull);
    });
  });
}
