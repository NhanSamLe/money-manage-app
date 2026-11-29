import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/palette.dart';
import '../../core/network/api_client.dart';
import '../../core/providers.dart';
import '../../core/ui/header.dart';
import '../../core/widgets.dart';

/// Settings > Thiết bị & bảo mật (audit 2026-11-29): signed-in devices with "Thu hồi" (M-02), amounts hidden in
/// push notifications (OneSignal residual risk) and the optional AI fuse (M-03, off by default per D-015).
Future<void> openDevicesPage(BuildContext context) =>
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const DevicesPage()));

final devicesProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((
  ref,
) async {
  final data = await ref.watch(apiProvider).get('/devices');
  return (data as List).cast<Map<String, dynamic>>();
});

final _pushPrivacyProvider = FutureProvider.autoDispose<bool>((ref) async {
  final data = await ref.watch(apiProvider).get('/push/privacy');
  return (data as Map<String, dynamic>)['hide_amounts'] == true;
});

final _aiGuardProvider = FutureProvider.autoDispose<Map<String, dynamic>>((
  ref,
) async {
  final data = await ref.watch(apiProvider).get('/ai/guard');
  return data as Map<String, dynamic>;
});

/// "07:30 29/11/2026" in Vietnam local time; null when never seen.
String? deviceSeenText(String? iso) {
  if (iso == null) return null;
  final t = DateTime.tryParse(iso)?.toUtc().add(const Duration(hours: 7));
  if (t == null) return null;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)} ${two(t.day)}/${two(t.month)}/${t.year}';
}

class DevicesPage extends ConsumerStatefulWidget {
  const DevicesPage({super.key});
  @override
  ConsumerState<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends ConsumerState<DevicesPage> {
  bool _busy = false;

  Future<void> _revoke(Map<String, dynamic> d) async {
    final label = '${d['label'] ?? 'Thiết bị'}';
    final ok = await showConfirmDialog(
      context,
      title: 'Thu hồi $label?',
      message: 'Thiết bị này sẽ bị đăng xuất vĩnh viễn và không dùng lại phiên cũ được nữa.\nMuốn dùng lại thì đăng nhập bằng mật khẩu.',
      confirmLabel: 'Thu hồi',
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).command('DEVICE_REVOKE', {
        'device_id': d['id'],
        if (d['version'] is int) 'expected_version': d['version'],
      }, commandId: ApiClient.newId());
      if (mounted) showSnack(context, 'Đã thu hồi $label.');
      ref.invalidate(devicesProvider);
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPushPrivacy(bool v) async {
    try {
      await ref.read(apiProvider).put('/push/privacy', {'hide_amounts': v});
      ref.invalidate(_pushPrivacyProvider);
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  Future<void> _setFuse(bool v, int cap) async {
    try {
      await ref.read(apiProvider).put('/ai/guard', {
        'enabled': v,
        'daily_cap_micro': cap,
      });
      ref.invalidate(_aiGuardProvider);
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(devicesProvider);
    final privacy = ref.watch(_pushPrivacyProvider);
    final guard = ref.watch(_aiGuardProvider);
    return Scaffold(
      body: MomaPage(
        title: 'Thiết bị & bảo mật',
        showBack: true,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            const _Title('Thiết bị đã đăng nhập'),
            devices.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (e, _) => _Note('Chưa tải được danh sách thiết bị.\n$e'),
              data: (list) => Card(
                child: Column(
                  children: [
                    for (final d in list)
                      _DeviceTile(d, busy: _busy, onRevoke: () => _revoke(d)),
                    if (list.isEmpty) const _Note('Chưa có thiết bị nào.'),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            const _Title('Thông báo'),
            Card(
              child: SwitchListTile(
                secondary: const Icon(Symbols.visibility_off_rounded),
                title: const Text('Ẩn số tiền trong thông báo'),
                subtitle: const Text(
                  'Thông báo trên màn hình khóa không hiện số tiền, nơi chi, nội dung chuyển khoản.\nMở MoMa để xem đầy đủ.',
                ),
                value: privacy.value ?? false,
                onChanged: privacy.hasValue ? _setPushPrivacy : null,
              ),
            ),
            const SizedBox(height: 16),
            const _Title('Chi phí AI'),
            Card(
              child: guard.when(
                loading: () => const _Note('Đang tải...'),
                error: (e, _) => _Note('Chưa tải được cài đặt.\n$e'),
                data: (g) {
                  final cap =
                      (g['daily_cap_micro'] as num?)?.toInt() ?? 2000000;
                  final usd = (cap / 1000000)
                      .toStringAsFixed(2)
                      .replaceAll('.', ',');
                  return SwitchListTile(
                    secondary: const Icon(Symbols.electric_bolt_rounded),
                    title: const Text('Cầu chì AI'),
                    subtitle: Text(
                      'Tạm dừng AI khi chi phí trong ngày vượt $usd USD.\nMặc định tắt: AI không bị giới hạn.',
                    ),
                    value: g['fuse_enabled'] == true,
                    onChanged: (v) => _setFuse(v, cap),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile(this.d, {required this.busy, required this.onRevoke});
  final Map<String, dynamic> d;
  final bool busy;
  final VoidCallback onRevoke;
  @override
  Widget build(BuildContext context) {
    final active = d['active'] == true;
    final current = d['current'] == true;
    final seen = deviceSeenText(d['last_seen_at'] as String?);
    final lines = <String>[
      if (current) 'Thiết bị này',
      if (!active) 'Đã thu hồi',
      if (active && seen != null) 'Dùng lần cuối $seen',
    ];
    return ListTile(
      leading: Icon(
        current ? Symbols.smartphone_rounded : Symbols.devices_rounded,
        color: active ? null : context.pal.muted,
      ),
      title: Text('${d['label'] ?? 'Thiết bị'}'),
      subtitle: lines.isEmpty ? null : Text(lines.join('\n')),
      trailing: active && !current
          ? TextButton(
              onPressed: busy ? null : onRevoke,
              child: const Text('Thu hồi'),
            )
          : null,
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 0, 8),
    child: Text(
      text,
      style: TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: 13,
        color: context.pal.muted,
      ),
    ),
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;
  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.all(16), child: Text(text));
}
