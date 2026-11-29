import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/life_native.dart';
import '../../core/providers.dart';
import '../../core/reminders.dart';
import '../../integrations/integrations_page.dart' show integrationsNativeProvider;
import '../../integrations/native_bridge.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_page.dart';
import '../insights/insights_service.dart';
import '../places/auto_places.dart';
import '../places/places_pages.dart' show autoPlacesProvider;

/// The permissions LiMa may ask for, each with the reason shown before the system prompt.
enum LimaPermission {
  notifications(Symbols.notifications_rounded, 'Thông báo', 'Nhắc trước mỗi việc, bản tin sáng, nhìn lại buổi tối.'),
  location(Symbols.location_on_rounded, 'Vị trí khi dùng ứng dụng', 'Check-in nơi bạn đến và thời tiết nơi bạn ở.\nChỉ khi bạn đang mở LiMa.'),
  autoPlaces(Symbols.where_to_vote_rounded, 'Tự nhận diện địa điểm',
      'Bơ tự nhận ra nhà, nơi làm, quán quen, bạn không cần nhập.\nCần vị trí "Luôn cho phép".\nVị trí thô chỉ nằm trên máy 7 ngày.'),
  usage(Symbols.phone_android_rounded, 'Thời gian dùng điện thoại', 'Tổng thời gian theo ngày, tính ngay trên máy.\nKhông lưu tên ứng dụng lạ.'),
  notificationAccess(Symbols.mark_chat_unread_rounded, 'Đọc thông báo', 'Nhắc trả lời tin nhắn quan trọng.\nNội dung tin nhắn không rời máy.'),
  health(Symbols.favorite_rounded, 'Health Connect', 'Bước chân, giấc ngủ, vận động.\nChỉ đọc, không ghi.');

  const LimaPermission(this.icon, this.title, this.reason);
  final IconData icon;
  final String title;
  final String reason;
}

/// Checks and asks one permission at a time. An interface so tests can fake it.
abstract class PermissionGateway {
  Future<bool> granted(LimaPermission p);

  /// Shows the system prompt (or the right settings screen). Returns the state afterwards.
  Future<bool> request(LimaPermission p);
}

class DevicePermissions implements PermissionGateway {
  DevicePermissions(this._native, this._ints, this._health, [this._places]);
  final LifeNative _native;
  final IntegrationsNative _ints;
  final HealthSync _health;
  final AutoPlacesService? _places;
  static const _healthKinds = {'steps', 'sleep', 'exercise'};

  @override
  Future<bool> granted(LimaPermission p) async {
    try {
      return switch (p) {
        LimaPermission.notifications => await LimaReminders.permitted(),
        LimaPermission.location => switch (await Geolocator.checkPermission()) {
            LocationPermission.whileInUse || LocationPermission.always => true,
            _ => false,
          },
        LimaPermission.autoPlaces => (await _places?.settings())?.enabled == true && await _ints.locationAlways(),
        LimaPermission.usage => await _native.usageAccess(),
        LimaPermission.notificationAccess => await _ints.notificationAccess(),
        LimaPermission.health => await _native.healthStatus() == 'ok' && (await _native.healthGranted()).isNotEmpty,
      };
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> request(LimaPermission p) async {
    try {
      switch (p) {
        case LimaPermission.notifications:
          await LimaReminders.requestPermission();
        case LimaPermission.location:
          // "While in use" only. Background location is asked later, only when check-in by place is turned on.
          var s = await Geolocator.checkPermission();
          if (s == LocationPermission.denied) s = await Geolocator.requestPermission();
          if (s == LocationPermission.deniedForever) await Geolocator.openAppSettings();
        case LimaPermission.autoPlaces:
          // On by default: foreground location first, then "Luôn cho phép" (the row's text is the reason).
          var s = await Geolocator.checkPermission();
          if (s == LocationPermission.denied) s = await Geolocator.requestPermission();
          if (s == LocationPermission.whileInUse || s == LocationPermission.always) await _ints.requestLocationAlways();
          await _places?.setEnabled(true);
        case LimaPermission.usage:
          await _native.openUsageSettings();
        case LimaPermission.notificationAccess:
          await _ints.openNotificationAccess();
        case LimaPermission.health:
          final st = await _native.healthStatus();
          if (st != 'ok') {
            await _native.healthInstall();
          } else if ((await _native.healthRequest(_healthKinds)).isNotEmpty) {
            await _health.setEnabled(true);
          }
      }
    } catch (_) {}
    return granted(p);
  }
}

final permissionGatewayProvider = Provider<PermissionGateway>(
  (ref) => DevicePermissions(ref.read(lifeNativeProvider), ref.read(integrationsNativeProvider), HealthSync(ref.read(limaApiProvider), ref.read(lifeNativeProvider)),
      ref.read(autoPlacesProvider)),
);

/// The permission list (setup step 4 and Cài đặt > Quyền truy cập): reason first, one "Cho phép" per row, re-checked
/// when the owner comes back from a settings screen.
class PermissionList extends ConsumerStatefulWidget {
  const PermissionList({super.key});
  @override
  ConsumerState<PermissionList> createState() => _PermissionListState();
}

class _PermissionListState extends ConsumerState<PermissionList> with WidgetsBindingObserver {
  final _state = <LimaPermission, bool>{};
  LimaPermission? _asking;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final g = ref.read(permissionGatewayProvider);
    for (final p in LimaPermission.values) {
      final v = await g.granted(p);
      if (mounted) setState(() => _state[p] = v);
    }
  }

  Future<void> _ask(LimaPermission p) async {
    if (_asking != null) return;
    setState(() => _asking = p);
    final v = await ref.read(permissionGatewayProvider).request(p);
    if (mounted) {
      setState(() {
        _state[p] = v;
        _asking = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.lima;
    return Column(children: [
      for (final p in LimaPermission.values) ...[
        LimaCard(
          key: ValueKey('perm-${p.name}'),
          padding: const EdgeInsets.all(LimaSpace.l),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            LimaIconTile(icon: p.icon, size: 40),
            const SizedBox(width: LimaSpace.m),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.title, style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: c.ink)),
                const SizedBox(height: 2),
                Text(p.reason, style: TextStyle(fontSize: LimaType.caption, color: c.muted, height: 1.4)),
                const SizedBox(height: LimaSpace.s),
                AnimatedSwitcher(
                  duration: LimaMotion.normal,
                  child: _state[p] == true
                      ? Row(key: const ValueKey('ok'), children: [
                          Icon(Symbols.check_circle_rounded, size: 18, color: c.success),
                          const SizedBox(width: LimaSpace.xs),
                          Text('Đã cho phép', style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w700, color: c.success)),
                        ])
                      : Align(
                          key: const ValueKey('ask'),
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            width: 140,
                            child: LimaButton(label: 'Cho phép', kind: LimaButtonKind.soft, height: 40, busy: _asking == p, onPressed: _asking == null ? () => _ask(p) : null),
                          ),
                        ),
                ),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: LimaSpace.m),
      ],
    ]);
  }
}

/// Cài đặt > Quyền truy cập.
class PermissionsPage extends StatelessWidget {
  const PermissionsPage({super.key});
  @override
  Widget build(BuildContext context) => const LimaSubPage(title: 'Quyền truy cập', subtitle: 'Bật khi bạn cần, tắt lúc nào cũng được', children: [SizedBox(height: LimaSpace.s), PermissionList()]);
}
