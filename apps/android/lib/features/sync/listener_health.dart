import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/palette.dart';

// SYNC-01 (D-034): MIUI and other battery savers silently stop the notification listener, so VCB / MoMo stop being
// recorded and the owner does not notice. The native listener keeps "last seen" times per bank app (time only, never
// the text) and asks Android to rebind it when it is disconnected; this card warns on the home screen when nothing
// was read for more than a day and opens the settings that keep it alive.

const _ch = MethodChannel('moma/notify_capture');

/// How long without any bank / wallet notification before the warning shows.
const listenerSilenceLimit = Duration(hours: 24);

class ListenerHealth {
  const ListenerHealth({
    required this.enabled,
    required this.apps,
    this.connectedAt,
    this.disconnectedAt,
    this.lastAny,
    this.miui = false,
  });

  /// From the native "health" call; null times are "never".
  factory ListenerHealth.fromMap(
    Map<dynamic, dynamic> m, {
    required bool enabled,
    required int apps,
  }) {
    DateTime? t(Object? v) {
      final ms = v is int ? v : int.tryParse('$v') ?? 0;
      return ms > 0 ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
    }

    return ListenerHealth(
      enabled: enabled,
      apps: apps,
      connectedAt: t(m['connected_at']),
      disconnectedAt: t(m['disconnected_at']),
      lastAny: t(m['last_any']),
      miui: m['miui'] == true,
    );
  }

  final bool enabled;
  final int apps;
  final DateTime? connectedAt;
  final DateTime? disconnectedAt;
  final DateTime? lastAny;
  final bool miui;

  /// The listener was cut off after its last connection (MIUI killed it).
  bool get disconnected =>
      disconnectedAt != null &&
      (connectedAt == null || disconnectedAt!.isAfter(connectedAt!));

  /// Warn: reading is on, a supported app is installed, and nothing was read for more than a day (or since the
  /// listener was connected more than a day ago), or the listener is disconnected.
  bool needsAttention(DateTime now) {
    if (!enabled || apps == 0) return false;
    if (disconnected) return true;
    final since = lastAny ?? connectedAt;
    if (since == null) return false;
    return now.difference(since) > listenerSilenceLimit;
  }
}

/// "28/11/2026, 07:30" / "Chưa đọc được lần nào".
String lastReadLabel(DateTime? t) {
  if (t == null) return 'Chưa đọc được lần nào';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.day)}/${two(t.month)}/${t.year}, ${two(t.hour)}:${two(t.minute)}';
}

final listenerHealthProvider = FutureProvider.autoDispose<ListenerHealth?>((
  ref,
) async {
  try {
    final enabled =
        await _ch.invokeMethod<bool>('isPermissionGranted') ?? false;
    final apps =
        (await _ch.invokeMethod<List<dynamic>>('installedSupportedApps') ??
                const [])
            .length;
    final m =
        await _ch.invokeMethod<Map<dynamic, dynamic>>('health') ?? const {};
    final h = ListenerHealth.fromMap(m, enabled: enabled, apps: apps);
    if (h.enabled && h.disconnected) {
      await _ch.invokeMethod<void>('requestRebind');
    }
    return h;
  } catch (_) {
    return null; // not Android / older native side
  }
});

Future<void> _open(String method) async {
  try {
    await _ch.invokeMethod<bool>(method);
  } catch (_) {}
}

/// Home card, hidden while everything works.
class ListenerHealthCard extends ConsumerWidget {
  const ListenerHealthCard({
    super.key,
    this.margin = EdgeInsets.zero,
    this.now,
  });
  final EdgeInsets margin;
  final DateTime? now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final h = ref.watch(listenerHealthProvider).value;
    if (h == null || !h.needsAttention(now ?? DateTime.now())) {
      return const SizedBox.shrink();
    }
    final pal = context.pal;
    return Padding(
      padding: margin,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        decoration: BoxDecoration(
          color: pal.warnBg,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Symbols.notifications_off_rounded, color: pal.warnInk),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'MoMa chưa đọc được thông báo ngân hàng',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                      color: pal.warnInk,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Lần đọc gần nhất: ${lastReadLabel(h.lastAny)}',
              style: TextStyle(fontSize: 12, color: pal.warnInk),
            ),
            Text(
              h.miui
                  ? 'Máy Xiaomi hay tắt quyền đọc thông báo. Bật Tự khởi chạy và chọn Không hạn chế pin cho MoMa.'
                  : 'Hãy cho MoMa chạy nền không hạn chế pin để không bỏ sót giao dịch.',
              style: TextStyle(fontSize: 12, color: pal.warnInk),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (h.miui)
                  TextButton.icon(
                    onPressed: () => _open('openAutostart'),
                    icon: const Icon(Symbols.rocket_launch_rounded, size: 18),
                    label: const Text('Tự khởi chạy'),
                  ),
                TextButton.icon(
                  onPressed: () => _open('openBatterySettings'),
                  icon: const Icon(Symbols.battery_full_rounded, size: 18),
                  label: const Text('Pin không hạn chế'),
                ),
                TextButton.icon(
                  onPressed: () async {
                    await _open('openPermissionSettings');
                    ref.invalidate(listenerHealthProvider);
                  },
                  icon: const Icon(
                    Symbols.notifications_active_rounded,
                    size: 18,
                  ),
                  label: const Text('Quyền đọc thông báo'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
