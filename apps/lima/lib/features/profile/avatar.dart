import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthChangeEvent, Supabase;

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/providers.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_settings.dart';

// The owner's profile photo, shared by LiMa and MoMa (one account, two apps). The server keeps one copy behind the
// owner-authenticated API (`/v1/profile/avatar`, R2, never a public URL); LiMa keeps its own cached copy in its
// Keystore-backed storage so the photo shows at once and offline. MoMa has the same sync rules in its own
// `features/profile/avatar.dart`. Never sent to home-screen widgets or shown on the lock screen.

/// What is waiting to be sent to the server.
enum AvatarPending { none, upload, delete }

/// The phone's copy: the photo bytes, the server version they match (null = never synced), and a queued change.
@immutable
class AvatarCache {
  const AvatarCache({this.bytes, this.version, this.pending = AvatarPending.none});
  static const empty = AvatarCache();
  final Uint8List? bytes;
  final String? version;
  final AvatarPending pending;
}

/// LiMa's cached photo in the Keystore-backed secure storage (base64, 30-80 KB); own keys, separate from MoMa.
class AvatarStore {
  AvatarStore([FlutterSecureStorage? storage]) : _s = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;
  static const _key = 'lima_owner_avatar_v1';
  static const _versionKey = 'lima_owner_avatar_version_v1';
  static const _pendingKey = 'lima_owner_avatar_pending_v1';

  Future<Uint8List?> load() async {
    final raw = await _s.read(key: _key);
    if (raw == null || raw.isEmpty) return null;
    try {
      return base64Decode(raw);
    } on FormatException {
      return null;
    }
  }

  Future<AvatarCache> read() async {
    final p = await _s.read(key: _pendingKey);
    return AvatarCache(
      bytes: await load(),
      version: await _s.read(key: _versionKey),
      pending: AvatarPending.values.firstWhere((e) => e.name == p, orElse: () => AvatarPending.none),
    );
  }

  Future<void> write(AvatarCache c) async {
    final b = c.bytes;
    b == null ? await _s.delete(key: _key) : await _s.write(key: _key, value: base64Encode(b));
    final v = c.version;
    v == null ? await _s.delete(key: _versionKey) : await _s.write(key: _versionKey, value: v);
    c.pending == AvatarPending.none ? await _s.delete(key: _pendingKey) : await _s.write(key: _pendingKey, value: c.pending.name);
  }

  /// Sign-out: the photo, its version and any queued change.
  Future<void> clear() async {
    await _s.delete(key: _key);
    await _s.delete(key: _versionKey);
    await _s.delete(key: _pendingKey);
  }
}

/// The owner-authenticated API for the shared photo.
abstract class AvatarRemote {
  /// The server's version, or null when the owner has no photo there.
  Future<String?> version();
  Future<Uint8List> download();

  /// Returns the new version.
  Future<String> upload(Uint8List jpeg);
  Future<void> remove();
}

class ApiAvatarRemote implements AvatarRemote {
  ApiAvatarRemote(this._api);
  final LimaApi _api;
  static const _path = '/profile/avatar';

  @override
  Future<String?> version() async {
    // Live only: a saved answer must never decide what to replace.
    final d = await _api.getLive('$_path/meta');
    return d is Map ? d['version'] as String? : null;
  }

  @override
  Future<Uint8List> download() => _api.getBytes(_path);

  @override
  Future<String> upload(Uint8List jpeg) async => ((await _api.putBytes(_path, jpeg)) as Map)['version'] as String;

  @override
  Future<void> remove() async => _api.delete(_path);
}

/// The sync rules, shared word for word with MoMa:
/// 1. A queued change goes first (upload of a photo picked offline, or a removal); offline it stays queued.
/// 2. Then the server decides: a different version replaces the cached photo; no photo on the server removes the
///    cached one, except a photo never synced, which is uploaded once instead.
/// Every step is serialised, so a pick during a sync is never overwritten by that sync.
class AvatarSync {
  AvatarSync(this.store, this.remote);
  final AvatarStore store;
  final AvatarRemote remote;
  Future<void> _tail = Future<void>.value();

  Future<T> _locked<T>(Future<T> Function() f) {
    final r = _tail.then((_) => f());
    _tail = r.then((_) {}, onError: (_) {});
    return r;
  }

  /// A newly picked photo: shown at once, uploaded by the next [run].
  Future<void> setPhoto(Uint8List jpeg) => _locked(() => store.write(AvatarCache(bytes: jpeg, pending: AvatarPending.upload)));

  /// Removed on the phone at once; on the server by the next [run].
  Future<void> removePhoto() => _locked(() => store.write(const AvatarCache(pending: AvatarPending.delete)));

  /// One sync pass. Never throws for network or server trouble: what is queued stays queued.
  Future<AvatarCache> run() => _locked(() async {
        var c = await store.read();
        try {
          if (c.pending == AvatarPending.upload && c.bytes != null) {
            c = AvatarCache(bytes: c.bytes, version: await remote.upload(c.bytes!));
            await store.write(c);
          } else if (c.pending != AvatarPending.none) {
            if (c.pending == AvatarPending.delete) await remote.remove();
            c = AvatarCache.empty;
            await store.write(c);
          }
          final server = await remote.version();
          if (server == null) {
            if (c.bytes != null && c.version == null) {
              c = AvatarCache(bytes: c.bytes, version: await remote.upload(c.bytes!)); // only on this phone: share it once
              await store.write(c);
            } else if (c.bytes != null) {
              c = AvatarCache.empty; // removed in the other app
              await store.write(c);
            }
          } else if (server != c.version) {
            c = AvatarCache(bytes: await remote.download(), version: server);
            await store.write(c);
          }
        } on Exception {
          // Offline or server trouble: keep the cached photo and the queue for the next pass.
        }
        return c;
      });
}

/// Square 512 x 512 JPEG at about q85 (centre crop, EXIF orientation applied): 30-80 KB, well under the 512 KB
/// server cap. Runs in an isolate ([compute]).
Uint8List squareAvatarJpeg(Uint8List source) {
  img.Image? decoded;
  try {
    decoded = img.decodeImage(source);
  } catch (_) {
    decoded = null; // the decoders throw RangeError on short or broken files
  }
  if (decoded == null) throw const FormatException('not an image');
  final im = img.bakeOrientation(decoded);
  final side = math.min(im.width, im.height);
  final square = img.copyCrop(im, x: (im.width - side) ~/ 2, y: (im.height - side) ~/ 2, width: side, height: side);
  final out = img.copyResize(square, width: 512, height: 512, interpolation: img.Interpolation.average);
  var q = 85;
  var jpg = img.encodeJpg(out, quality: q);
  while (jpg.length > 480 * 1024 && q > 40) {
    q -= 15;
    jpg = img.encodeJpg(out, quality: q);
  }
  return jpg;
}

final avatarStoreProvider = Provider<AvatarStore>((_) => AvatarStore());
final avatarRemoteProvider = Provider<AvatarRemote>((ref) => ApiAvatarRemote(ref.watch(limaApiProvider)));
final avatarSyncProvider = Provider<AvatarSync>((ref) => AvatarSync(ref.watch(avatarStoreProvider), ref.watch(avatarRemoteProvider)));

bool _supabaseSignedIn() {
  try {
    return Supabase.instance.client.auth.currentSession != null;
  } catch (_) {
    return false; // Supabase not initialised (tests)
  }
}

/// Whether the photo may talk to the server now (signed in). Tests override it.
final avatarCanSyncProvider = Provider<bool Function()>((_) => _supabaseSignedIn);

/// The owner's photo bytes, or null when none is set (callers then show the silhouette).
/// Syncs when first shown, on resume, when the connection comes back, on sign-in and when the profile page opens.
class AvatarNotifier extends AsyncNotifier<Uint8List?> {
  int _edits = 0;

  @override
  Future<Uint8List?> build() async {
    _listen();
    Uint8List? bytes;
    try {
      bytes = await ref.read(avatarStoreProvider).load();
    } catch (_) {
      bytes = null; // storage unavailable: the silhouette until the server answers
    }
    scheduleMicrotask(refresh);
    return bytes;
  }

  void _listen() {
    try {
      final l = AppLifecycleListener(onResume: refresh);
      ref.onDispose(l.dispose);
    } catch (_) {}
    final fresh = ref.read(limaApiProvider).freshness;
    var wasStale = fresh.value.stale;
    void net() {
      final stale = fresh.value.stale;
      if (wasStale && !stale) refresh();
      wasStale = stale;
    }

    fresh.addListener(net);
    ref.onDispose(() => fresh.removeListener(net));
    try {
      final sub = Supabase.instance.client.auth.onAuthStateChange.listen((e) {
        if (e.event == AuthChangeEvent.signedOut) {
          _edits++;
          state = const AsyncData(null);
        } else if (e.event == AuthChangeEvent.signedIn) {
          refresh();
        }
      });
      ref.onDispose(sub.cancel);
    } catch (_) {}
  }

  /// Asks the server for a newer photo and sends anything queued. Quiet: errors keep what is shown.
  Future<void> refresh() async {
    if (!ref.mounted || !ref.read(avatarCanSyncProvider)()) return;
    final edits = _edits;
    final c = await ref.read(avatarSyncProvider).run();
    // A pick or removal made meanwhile is newer than this pass; its own pass updates the screen.
    if (!ref.mounted || edits != _edits) return;
    if (!listEquals(state.value, c.bytes)) state = AsyncData(c.bytes);
  }

  /// Opens the camera or gallery; returns false when the person cancelled.
  Future<bool> pick(ImageSource source) async {
    final file = await ImagePicker().pickImage(source: source, maxWidth: 1024, maxHeight: 1024, imageQuality: 92, preferredCameraDevice: CameraDevice.front);
    if (file == null) return false;
    await set(await compute(squareAvatarJpeg, await file.readAsBytes()));
    return true;
  }

  /// Shows [jpeg] at once, keeps it on the phone and uploads it (queued while offline).
  Future<void> set(Uint8List jpeg) async {
    _edits++;
    state = AsyncData(jpeg);
    await ref.read(avatarSyncProvider).setPhoto(jpeg);
    unawaited(refresh());
  }

  /// Removes the photo here at once and on the server (queued while offline).
  Future<void> remove() async {
    _edits++;
    state = const AsyncData(null);
    await ref.read(avatarSyncProvider).removePhoto();
    unawaited(refresh());
  }
}

final avatarProvider = AsyncNotifierProvider<AvatarNotifier, Uint8List?>(AvatarNotifier.new);

/// Circular owner avatar, same rules as MoMa: the photo, otherwise a person silhouette (never initials). In LiMa's
/// style the silhouette sits on the soft primary tint inside a sunrise ring.
class OwnerAvatar extends ConsumerWidget {
  const OwnerAvatar({super.key, this.size = 48});
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final photo = ref.watch(avatarProvider).value;
    final ring = math.max(2.0, (size / 24).roundToDouble());
    return Semantics(
      image: true,
      label: 'Ảnh đại diện',
      child: AnimatedSwitcher(
        duration: LimaMotion.normal,
        child: photo != null
            ? Container(
                key: const ValueKey('avatar-photo'),
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: p.surface, width: ring),
                  image: DecorationImage(image: MemoryImage(photo), fit: BoxFit.cover),
                ),
              )
            : Container(
                key: const ValueKey('avatar-placeholder'),
                width: size,
                height: size,
                padding: EdgeInsets.all(ring),
                decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LimaGradients.sunrise),
                child: Container(
                  decoration: BoxDecoration(shape: BoxShape.circle, color: p.primarySoft),
                  child: ClipOval(
                    // Head and shoulders: the icon sits low so the shoulders are cut by the circle edge.
                    child: Transform.translate(
                      offset: Offset(0, size * 0.12),
                      child: Icon(Symbols.person_rounded, fill: 1, size: size * 0.8, color: p.primary),
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

enum _PhotoSource { camera, gallery }

/// Profile page block: the avatar (tap to change) with "Đổi ảnh" and, when there is a photo, "Xóa ảnh".
class OwnerAvatarEditor extends ConsumerStatefulWidget {
  const OwnerAvatarEditor({super.key, this.size = 96});
  final double size;
  @override
  ConsumerState<OwnerAvatarEditor> createState() => _OwnerAvatarEditorState();
}

class _OwnerAvatarEditorState extends ConsumerState<OwnerAvatarEditor> {
  @override
  void initState() {
    super.initState();
    // The photo may have changed in MoMa: ask the server (cheap when unchanged).
    Future.microtask(() => ref.read(avatarProvider.notifier).refresh());
  }

  Future<void> _change() async {
    final source = await showLimaSheet<_PhotoSource>(
      context,
      title: 'Chọn ảnh đại diện',
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        LimaSettingsItem(icon: Symbols.photo_camera_rounded, title: 'Chụp ảnh', onTap: () => Navigator.pop(context, _PhotoSource.camera)),
        LimaSettingsItem(icon: Symbols.photo_library_rounded, title: 'Chọn từ thư viện', onTap: () => Navigator.pop(context, _PhotoSource.gallery)),
        const SizedBox(height: LimaSpace.s),
        Text('Ảnh dùng chung cho LiMa và MoMa.', style: TextStyle(fontSize: LimaType.caption, color: context.lima.muted)),
      ]),
    );
    if (source == null || !mounted) return;
    try {
      final picked = await ref.read(avatarProvider.notifier).pick(source == _PhotoSource.camera ? ImageSource.camera : ImageSource.gallery);
      if (picked && mounted) LimaToast.show(context, 'Đã cập nhật ảnh đại diện');
    } on PlatformException catch (e) {
      if (!mounted) return;
      await LimaDialog.show(
        context,
        title: 'Chưa lấy được ảnh',
        message: e.code.contains('access_denied') ? 'LiMa chưa được cấp quyền dùng máy ảnh hoặc thư viện ảnh.' : 'Vui lòng thử lại.',
        primary: 'Đóng',
        tone: LimaTone.warning,
      );
    } on Exception {
      if (mounted) await LimaDialog.show(context, title: 'Chưa lưu được ảnh', message: 'Vui lòng thử lại với ảnh khác.', primary: 'Đóng', tone: LimaTone.warning);
    }
  }

  Future<void> _remove() async {
    final ok = await LimaDialog.show(
      context,
      title: 'Xóa ảnh đại diện?',
      message: 'Ảnh sẽ được xóa ở cả LiMa và MoMa.',
      primary: 'Xóa ảnh',
      secondary: 'Giữ lại',
      tone: LimaTone.danger,
    );
    if (!ok || !mounted) return;
    await ref.read(avatarProvider.notifier).remove();
    if (mounted) LimaToast.show(context, 'Đã xóa ảnh đại diện');
  }

  @override
  Widget build(BuildContext context) {
    final has = ref.watch(avatarProvider).value != null;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Tooltip(
        message: 'Đổi ảnh đại diện',
        child: Semantics(
          button: true,
          child: GestureDetector(onTap: _change, child: OwnerAvatar(size: widget.size)),
        ),
      ),
      const SizedBox(height: LimaSpace.m),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        LimaButton(key: const ValueKey('avatar-change'), label: 'Đổi ảnh', kind: LimaButtonKind.soft, icon: Symbols.photo_camera_rounded, height: 40, onPressed: _change),
        if (has) ...[
          const SizedBox(width: LimaSpace.s),
          LimaButton(key: const ValueKey('avatar-remove'), label: 'Xóa ảnh', kind: LimaButtonKind.outline, icon: Symbols.delete_rounded, height: 40, onPressed: _remove),
        ],
      ]),
    ]);
  }
}
