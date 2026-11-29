/// Pure parsing for LiMa's in-app update check (GitHub Releases), kept free of Flutter so it is unit-testable.
///
/// LiMa shares the GitHub repo with MoMa. LiMa releases are tagged `lima-v<versionName>+<build>` (e.g.
/// `lima-v1.0.1+2`), carry one `LiMa-*.apk` asset and are published with `--latest=false`, so the check lists
/// `/releases` and picks the newest LiMa one instead of asking for `/releases/latest` (that is MoMa's).
library;

/// Hosts an update may be downloaded from (HTTPS only). GitHub redirects release assets from github.com to its
/// asset CDN (objects.githubusercontent.com, release-assets.githubusercontent.com on newer releases).
const trustedUpdateHosts = {'github.com', 'objects.githubusercontent.com', 'release-assets.githubusercontent.com'};

/// True when [url] is HTTPS on one of [trustedUpdateHosts].
bool isTrustedUpdateUrl(String url) {
  final u = Uri.tryParse(url);
  return u != null && u.scheme == 'https' && trustedUpdateHosts.contains(u.host.toLowerCase());
}

/// A LiMa release on GitHub that can be installed.
class LimaRelease {
  const LimaRelease(this.versionName, this.build, this.apkUrl, {this.tag = '', this.notes = '', this.apkSize = 0, this.sha256, this.pageUrl = ''});
  final String versionName;
  final int build;
  final String apkUrl;
  final String tag;
  final String notes;

  /// Asset size in bytes from the API; the download must match it exactly.
  final int apkSize;

  /// Lower-case hex SHA-256 from the asset's `digest` ("sha256:…") when GitHub reports one.
  final String? sha256;
  final String pageUrl;

  /// One release JSON object as a LiMa release, or null when it is not one: draft / pre-release, a MoMa tag, no
  /// `LiMa-*.apk` asset, an untrusted download URL or an unknown size.
  static LimaRelease? fromGitHub(Object? j) {
    if (j is! Map || j['draft'] == true || j['prerelease'] == true) return null;
    final tag = '${j['tag_name'] ?? ''}'.trim();
    final parsed = parseLimaTag(tag);
    if (parsed == null) return null;
    Map? apk;
    for (final a in (j['assets'] is List ? j['assets'] as List : const [])) {
      if (a is! Map) continue;
      final name = '${a['name'] ?? ''}';
      if (name.startsWith('LiMa-') && name.toLowerCase().endsWith('.apk')) apk = a;
    }
    if (apk == null) return null;
    final url = '${apk['browser_download_url'] ?? ''}';
    final size = (apk['size'] as num?)?.toInt() ?? 0;
    if (!isTrustedUpdateUrl(url) || size <= 0) return null;
    final digest = '${apk['digest'] ?? ''}'.toLowerCase();
    final sha = RegExp(r'^sha256:([0-9a-f]{64})$').firstMatch(digest)?.group(1);
    return LimaRelease(
      parsed.versionName,
      parsed.build,
      url,
      tag: tag,
      notes: stripMarkdown('${j['body'] ?? ''}'),
      apkSize: size,
      sha256: sha,
      pageUrl: '${j['html_url'] ?? ''}',
    );
  }

  /// The newest usable LiMa release (highest build) in a GitHub releases list, or null. MoMa releases (`v…` tags,
  /// `MoMa-*.apk` assets) are ignored.
  static LimaRelease? pick(List<Object?> releases) {
    LimaRelease? best;
    for (final r in releases) {
      final rel = fromGitHub(r);
      if (rel != null && (best == null || rel.build > best.build)) best = rel;
    }
    return best;
  }
}

/// `lima-v1.0.1+2` -> (versionName: 1.0.1, build: 2). Null for any other tag (MoMa's `v1.3.1+8` included).
({String versionName, int build})? parseLimaTag(String tag) {
  final m = RegExp(r'^lima-v(\d+\.\d+\.\d+)\+(\d+)$').firstMatch(tag.trim());
  if (m == null) return null;
  return (versionName: m.group(1)!, build: int.parse(m.group(2)!));
}

/// True when [release] is a newer build than the installed [installedBuild] (package_info buildNumber).
bool isNewerBuild(LimaRelease release, String installedBuild) {
  final current = int.tryParse(installedBuild.trim());
  if (current == null) return false;
  return release.build > current;
}

/// "24,5 MB" (one decimal, Vietnamese comma).
String formatMegabytes(int bytes) {
  final mb = bytes / (1024 * 1024);
  final r = (mb * 10).round() / 10;
  final s = r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toStringAsFixed(1);
  return '${s.replaceAll('.', ',')} MB';
}

/// Release notes as plain text: headings, emphasis, code marks, links and images reduced to their text,
/// list markers turned into "- ", blank-line runs collapsed (same as MoMa).
String stripMarkdown(String md) {
  var s = md.replaceAll('\r\n', '\n');
  s = s.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
  s = s.replaceAll(RegExp(r'```[^\n]*\n?'), '');
  s = s.replaceAllMapped(RegExp(r'!\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1)!);
  s = s.replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m.group(1)!);
  s = s.replaceAll(RegExp(r'<[^>\n]+>'), '');
  final lines = <String>[];
  for (var line in s.split('\n')) {
    line = line.replaceFirst(RegExp(r'^\s{0,3}#{1,6}\s+'), '');
    line = line.replaceFirst(RegExp(r'^\s{0,3}>\s?'), '');
    line = line.replaceFirstMapped(RegExp(r'^(\s*)[*+-]\s+'), (m) => '${m.group(1)}- ');
    if (RegExp(r'^\s*([-*_])(\s*\1){2,}\s*$').hasMatch(line)) line = '';
    line = line
        .replaceAllMapped(RegExp(r'(\*\*|__)(.+?)\1'), (m) => m.group(2)!)
        .replaceAllMapped(RegExp(r'(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?!\w)'), (m) => m.group(1)!)
        .replaceAllMapped(RegExp(r'~~(.+?)~~'), (m) => m.group(1)!)
        .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1)!);
    lines.add(line.trimRight());
  }
  return lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}
