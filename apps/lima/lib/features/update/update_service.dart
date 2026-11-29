import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'update_check.dart';

/// Every release of the shared repo (MoMa and LiMa); LiMa's are `--latest=false`, so never `/releases/latest`.
const releasesUrl = 'https://api.github.com/repos/NhanSamLe/money-manage-app/releases?per_page=30';
const _lastCheckKey = 'lima_update_last_check_ms';
const autoCheckInterval = Duration(hours: 12);
const _maxRedirects = 5;

class UpdateException implements Exception {
  UpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Installed version as the check sees it (package_info, or a test value).
class InstalledVersion {
  const InstalledVersion(this.version, this.buildNumber);
  final String version;
  final String buildNumber;
}

/// Result of a check: [release] is set only when it is newer than the installed build.
class UpdateStatus {
  const UpdateStatus({required this.installed, this.release});
  final InstalledVersion installed;
  final LimaRelease? release;
}

enum InstallOutcome { started, needsPermission, wrongPackage, failed }

/// GitHub Releases based self-update (same flow as MoMa): check, download the APK into LiMa's cache, verify it,
/// hand it to the system installer.
class UpdateService {
  UpdateService({http.Client? client, FlutterSecureStorage? storage, Future<InstalledVersion> Function()? installed, MethodChannel? channel})
      : _http = client ?? http.Client(),
        _store = storage ?? const FlutterSecureStorage(),
        _installed = installed ?? _platformVersion,
        _channel = channel ?? const MethodChannel('lima/updater');

  final http.Client _http;
  final FlutterSecureStorage _store;
  final Future<InstalledVersion> Function() _installed;
  final MethodChannel _channel;

  static Future<InstalledVersion> _platformVersion() async {
    final i = await PackageInfo.fromPlatform();
    return InstalledVersion(i.version, i.buildNumber);
  }

  /// True when the automatic check (Hôm nay) is due: at most once per [autoCheckInterval].
  Future<bool> autoCheckDue() async {
    try {
      final last = int.tryParse(await _store.read(key: _lastCheckKey) ?? '');
      if (last == null) return true;
      final at = DateTime.fromMillisecondsSinceEpoch(last);
      return DateTime.now().difference(at) >= autoCheckInterval || DateTime.now().isBefore(at); // clock moved back
    } catch (_) {
      return true;
    }
  }

  Future<void> _markChecked() async {
    try {
      await _store.write(key: _lastCheckKey, value: '${DateTime.now().millisecondsSinceEpoch}');
    } catch (_) {}
  }

  /// Lists the repo's releases and keeps the newest LiMa one. Unauthenticated (60 requests/hour per IP).
  Future<UpdateStatus> check() async {
    final info = await _installed();
    http.Response res;
    try {
      res = await _http.get(Uri.parse(releasesUrl), headers: const {
        'accept': 'application/vnd.github+json',
        'x-github-api-version': '2022-11-28',
        'user-agent': 'LiMa-Android',
      }).timeout(const Duration(seconds: 15));
    } on Exception {
      throw UpdateException('Không kết nối được máy chủ cập nhật.\nKiểm tra mạng rồi thử lại.');
    }
    await _markChecked();
    if (res.statusCode == 404) return UpdateStatus(installed: info);
    final limited = res.statusCode == 429 || (res.statusCode == 403 && res.headers['x-ratelimit-remaining'] == '0');
    if (limited) throw UpdateException('Máy chủ cập nhật đang giới hạn số lần kiểm tra.\nThử lại sau khoảng một giờ.');
    if (res.statusCode != 200) throw UpdateException('Không kiểm tra được bản cập nhật (mã ${res.statusCode}).');
    final LimaRelease? release;
    try {
      release = LimaRelease.pick(jsonDecode(utf8.decode(res.bodyBytes)) as List<Object?>);
    } catch (_) {
      throw UpdateException('Thông tin bản cập nhật không hợp lệ.');
    }
    if (release == null || !isNewerBuild(release, info.buildNumber)) return UpdateStatus(installed: info);
    return UpdateStatus(installed: info, release: release);
  }

  /// GET that follows redirects itself so every hop is checked against [trustedUpdateHosts] (HTTPS only).
  Future<http.StreamedResponse> _sendTrusted(String url) async {
    var u = url;
    for (var i = 0; i <= _maxRedirects; i++) {
      if (!isTrustedUpdateUrl(u)) throw UpdateException('Nguồn tải bản cập nhật không đáng tin cậy.');
      final req = http.Request('GET', Uri.parse(u))
        ..followRedirects = false
        ..headers['user-agent'] = 'LiMa-Android';
      final http.StreamedResponse res;
      try {
        res = await _http.send(req).timeout(const Duration(seconds: 30));
      } on Exception {
        throw UpdateException('Không tải được bản cập nhật.\nKiểm tra mạng rồi thử lại.');
      }
      if (res.isRedirect || (res.statusCode >= 300 && res.statusCode < 400)) {
        final loc = res.headers['location'];
        await res.stream.drain<void>().catchError((_) {});
        if (loc == null) break;
        u = Uri.parse(u).resolve(loc).toString();
        continue;
      }
      return res;
    }
    throw UpdateException('Không tải được bản cập nhật.\nBạn thử lại nhé.');
  }

  /// Streams the APK into LiMa's `<cache>/updates/` as `LiMa-<ver>-<build>.apk`, reporting progress 0..1 (null while
  /// the size is unknown). The file must have exactly the asset's size and, when GitHub reports one, its SHA-256.
  Future<File> download(LimaRelease r, {void Function(double? progress)? onProgress}) async {
    final dirPath = await _channel.invokeMethod<String>('updateDir');
    if (dirPath == null) throw UpdateException('Không tìm thấy thư mục tạm.');
    final dir = Directory(dirPath);
    if (dir.existsSync()) {
      for (final f in dir.listSync()) {
        try {
          f.deleteSync(recursive: true);
        } catch (_) {}
      }
    } else {
      dir.createSync(recursive: true);
    }
    final file = File('${dir.path}/LiMa-${r.versionName}-${r.build}.apk');
    final res = await _sendTrusted(r.apkUrl);
    if (res.statusCode != 200) {
      await res.stream.drain<void>().catchError((_) {});
      throw UpdateException('Không tải được bản cập nhật (mã ${res.statusCode}).');
    }
    final total = r.apkSize > 0 ? r.apkSize : res.contentLength;
    if (r.apkSize > 0 && res.contentLength != null && res.contentLength != r.apkSize) {
      await res.stream.drain<void>().catchError((_) {});
      throw UpdateException('File tải về không đúng dung lượng.\nBạn thử lại nhé.');
    }
    final sink = file.openWrite();
    final digestOut = _DigestSink();
    final hasher = crypto.sha256.startChunkedConversion(digestOut);
    var received = 0;
    void discard() {
      try {
        file.deleteSync();
      } catch (_) {}
    }

    try {
      await for (final chunk in res.stream.timeout(const Duration(seconds: 60))) {
        received += chunk.length;
        if (r.apkSize > 0 && received > r.apkSize) throw const FormatException('too large');
        sink.add(chunk);
        hasher.add(chunk);
        onProgress?.call(total == null || total <= 0 ? null : received / total);
      }
      await sink.flush();
    } on Exception {
      await sink.close();
      discard();
      throw UpdateException('Tải bản cập nhật bị gián đoạn.\nBạn thử lại nhé.');
    }
    await sink.close();
    hasher.close();
    if (r.apkSize <= 0 || received != r.apkSize) {
      discard();
      throw UpdateException('File tải về không đầy đủ.\nBạn thử lại nhé.');
    }
    if (r.sha256 != null && digestOut.value?.toString() != r.sha256) {
      discard();
      throw UpdateException('File tải về bị lỗi kiểm tra.\nBạn thử lại nhé.');
    }
    return file;
  }

  /// Opens the system installer for [apk]. The native side refuses an APK of another package; Android itself
  /// also checks the package name and signing key.
  Future<InstallOutcome> install(File apk) async {
    try {
      final r = await _channel.invokeMethod<String>('install', {'path': apk.path});
      return switch (r) {
        'started' => InstallOutcome.started,
        'needs_permission' => InstallOutcome.needsPermission,
        'wrong_package' => InstallOutcome.wrongPackage,
        _ => InstallOutcome.failed,
      };
    } on PlatformException {
      return InstallOutcome.failed;
    } on MissingPluginException {
      return InstallOutcome.failed;
    }
  }

  /// "Cài ứng dụng không rõ nguồn gốc" settings page for LiMa.
  Future<void> openInstallPermissionSettings() async {
    try {
      await _channel.invokeMethod<bool>('openInstallSettings');
    } catch (_) {}
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}
