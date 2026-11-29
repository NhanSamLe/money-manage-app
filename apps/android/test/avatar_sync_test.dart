import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:moma/core/network/api_client.dart';
import 'package:moma/features/profile/avatar.dart';

/// The whole phone copy in memory (photo, version, queued change).
class MemoryCacheStore extends AvatarStore {
  AvatarCache c = AvatarCache.empty;
  @override
  Future<Uint8List?> load() async => c.bytes;
  @override
  Future<void> save(Uint8List b) async =>
      c = AvatarCache(bytes: b, version: c.version, pending: c.pending);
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

void main() {
  late MemoryCacheStore store;
  late FakeRemote server;
  late AvatarSync sync;
  setUp(() {
    store = MemoryCacheStore();
    server = FakeRemote();
    sync = AvatarSync(store, server);
  });

  test('a newer server version replaces the cached photo', () async {
    store.c = AvatarCache(bytes: a, version: 'v1');
    server
      ..bytes = b
      ..ver = 'v2';
    final c = await sync.run();
    expect(c.bytes, b);
    expect(store.c.version, 'v2');
    expect(server.downloads, 1);
    // Same version next time: nothing is downloaded.
    await sync.run();
    expect(server.downloads, 1);
  });

  test('a photo only on this phone (before sharing) is uploaded once', () async {
    store.c = AvatarCache(bytes: a);
    final c = await sync.run();
    expect(server.bytes, a);
    expect(c.version, 'v1');
    expect(store.c.version, 'v1');
    await sync.run();
    expect(server.uploads, 1);
    expect(server.downloads, 0);
  });

  test('a photo removed in the other app is removed here', () async {
    store.c = AvatarCache(bytes: a, version: 'v1');
    final c = await sync.run();
    expect(c.bytes, isNull);
    expect(store.c.bytes, isNull);
    expect(server.uploads, 0);
  });

  test('a pick while offline is queued and uploaded when back online', () async {
    server.offline = true;
    await sync.setPhoto(a);
    var c = await sync.run();
    expect(c.bytes, a); // still shown
    expect(store.c.pending, AvatarPending.upload);
    server.offline = false;
    c = await sync.run();
    expect(server.bytes, a);
    expect(store.c.pending, AvatarPending.none);
    expect(store.c.version, server.ver);
  });

  test('the queued pick wins over an older server photo', () async {
    server
      ..bytes = b
      ..ver = 'old';
    await sync.setPhoto(a);
    final c = await sync.run();
    expect(c.bytes, a);
    expect(server.bytes, a);
    expect(server.downloads, 0);
  });

  test('remove deletes here at once and on the server, queued while offline', () async {
    server
      ..bytes = a
      ..ver = 'v1';
    store.c = AvatarCache(bytes: a, version: 'v1');
    server.offline = true;
    await sync.removePhoto();
    expect(store.c.bytes, isNull);
    var c = await sync.run();
    expect(c.bytes, isNull);
    expect(store.c.pending, AvatarPending.delete);
    expect(server.bytes, isNotNull);
    server.offline = false;
    c = await sync.run();
    expect(server.removes, 1);
    expect(server.bytes, isNull);
    expect(c.bytes, isNull);
    expect(store.c.pending, AvatarPending.none);
  });

  test('the notifier shows a pick at once and uploads it', () async {
    final container = ProviderContainer(
      overrides: [
        avatarStoreProvider.overrideWithValue(store),
        avatarRemoteProvider.overrideWithValue(server),
        avatarCanSyncProvider.overrideWithValue(() => true),
      ],
    );
    addTearDown(container.dispose);
    server
      ..bytes = b
      ..ver = 'v9';
    expect(await container.read(avatarProvider.future), isNull);
    await container.read(avatarProvider.notifier).refresh();
    expect(container.read(avatarProvider).value, b); // downloaded from the server

    await container.read(avatarProvider.notifier).set(a);
    expect(container.read(avatarProvider).value, a);
    await container.read(avatarProvider.notifier).refresh();
    expect(server.bytes, a);

    await container.read(avatarProvider.notifier).remove();
    await container.read(avatarProvider.notifier).refresh();
    expect(container.read(avatarProvider).value, isNull);
    expect(server.bytes, isNull);
  });

  test('squareAvatarJpeg makes a centred 512 x 512 JPEG well under 512 KB', () {
    final src = img.Image(width: 1024, height: 768);
    img.fill(src, color: img.ColorRgb8(200, 120, 40));
    final out = squareAvatarJpeg(img.encodeJpg(src, quality: 95));
    expect(out.sublist(0, 3), [0xff, 0xd8, 0xff]);
    final back = img.decodeJpg(out)!;
    expect(back.width, 512);
    expect(back.height, 512);
    expect(out.length, lessThan(512 * 1024));
    expect(() => squareAvatarJpeg(Uint8List.fromList([1, 2, 3])), throwsFormatException);
  });
}
