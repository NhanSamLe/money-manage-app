import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../app/theme/lima_tokens.dart';
import '../core/api.dart';
import '../core/format.dart';
import '../core/providers.dart';
import 'art/art.dart';
import 'lima_basics.dart';

/// What went wrong, in the owner's words: offline, server trouble or not signed in (each with its own message).
enum LimaErrorKind { offline, server, signedOut, other }

LimaErrorKind errorKindOf(Object? e) {
  if (e is ApiException) {
    if (e.offline) return LimaErrorKind.offline;
    if (e.signedOut) return LimaErrorKind.signedOut;
    if (e.serverTrouble) return LimaErrorKind.server;
  }
  return LimaErrorKind.other;
}

({IconData icon, LimaIllustrationKind art, String title, String detail}) describeError(Object? e, {String what = 'dữ liệu'}) => switch (errorKindOf(e)) {
      LimaErrorKind.offline => (icon: Symbols.cloud_off_rounded, art: LimaIllustrationKind.offline, title: 'Không có kết nối mạng', detail: 'Chưa có bản lưu $what trên máy.\nKết nối mạng rồi thử lại.'),
      LimaErrorKind.server => (icon: Symbols.dns_rounded, art: LimaIllustrationKind.error, title: 'Máy chủ đang gặp sự cố', detail: 'Chưa tải được $what.\nThử lại sau ít phút.'),
      LimaErrorKind.signedOut => (icon: Symbols.lock_person_rounded, art: LimaIllustrationKind.error, title: 'Phiên đăng nhập đã hết hạn', detail: 'Hãy đăng nhập lại để tiếp tục.'),
      LimaErrorKind.other => (icon: Symbols.error_rounded, art: LimaIllustrationKind.error, title: 'Chưa tải được $what', detail: e is ApiException && e.message.isNotEmpty ? e.message : 'Thử lại sau ít phút.'),
    };

/// Error state with the right message and "Thử lại" (never a bare error, never an endless spinner).
class LimaErrorView extends StatelessWidget {
  const LimaErrorView({super.key, required this.error, required this.onRetry, this.what = 'dữ liệu'});
  final Object? error;
  final VoidCallback onRetry;
  final String what;

  @override
  Widget build(BuildContext context) {
    final d = describeError(error, what: what);
    return Center(
      child: SingleChildScrollView(child: LimaEmpty(art: d.art, title: d.title, detail: d.detail, action: onRetry, actionLabel: 'Thử lại')),
    );
  }
}

/// Thin banner while LiMa shows saved data: "Đang ngoại tuyến" / "Máy chủ đang bận", then "Dữ liệu lúc HH:mm", and
/// "Thử lại". Hidden while data is live.
class LimaOfflineBanner extends ConsumerWidget {
  const LimaOfflineBanner({super.key, this.onRetry});
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(limaApiProvider);
    return ValueListenableBuilder<Freshness>(
      valueListenable: api.freshness,
      builder: (context, f, _) => AnimatedSize(
        duration: LimaMotion.normal,
        curve: LimaMotion.curve,
        child: !f.stale ? const SizedBox(width: double.infinity) : _Banner(f: f, onRetry: onRetry ?? () => _retry(ref)),
      ),
    );
  }

  /// Same probe as app resume: `/health` across both server addresses (the primary first when on the fallback).
  static Future<void> _retry(WidgetRef ref) async {
    final api = ref.read(limaApiProvider);
    try {
      await api.probe();
    } catch (_) {}
    try {
      await api.flush();
    } catch (_) {}
    refreshLife(ref);
    ref.invalidate(reviewProvider);
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.f, required this.onRetry});
  final Freshness f;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final at = f.savedAt;
    final when = at == null ? null : (DateUtils.isSameDay(at, DateTime.now()) ? 'Dữ liệu lúc ${Fmt.time(at)}' : 'Dữ liệu lúc ${Fmt.time(at)} ${Fmt.date(at)}');
    return Padding(
      padding: const EdgeInsets.fromLTRB(LimaSpace.screen, 0, LimaSpace.screen, LimaSpace.s),
      child: Container(
        key: const ValueKey('offline-banner'),
        padding: const EdgeInsets.fromLTRB(LimaSpace.m, LimaSpace.s, LimaSpace.xs, LimaSpace.s),
        decoration: BoxDecoration(color: p.warning.withValues(alpha: .14), borderRadius: BorderRadius.circular(LimaRadius.m)),
        child: Row(children: [
          f.reason == 'OFFLINE' ? LimaIcon(LimaIcons.offline, size: 20, color: p.warning) : Icon(Symbols.dns_rounded, size: 20, color: p.warning),
          const SizedBox(width: LimaSpace.s),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(f.reason == 'OFFLINE' ? 'Đang ngoại tuyến' : 'Máy chủ đang bận', style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w700, color: p.ink)),
              if (when != null) Text(when, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
            ]),
          ),
          TextButton(onPressed: onRetry, child: Text('Thử lại', style: TextStyle(fontWeight: FontWeight.w700, color: p.primary))),
        ]),
      ),
    );
  }
}
