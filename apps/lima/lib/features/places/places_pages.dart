import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/bo/bo_assist.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../integrations/integrations_api.dart';
import '../../integrations/integrations_page.dart' show integrationsNativeProvider, integrationsServiceProvider;
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_offline.dart';
import '../../ui/lima_page.dart';
import '../checkin/geo.dart';
import 'auto_places.dart';
import 'place_engine.dart';

final placesNativeProvider = Provider<PlacesNative>((ref) => const ChannelPlacesNative());

/// The detector, wired to the API, the native sampler, OSM (cached on the phone) and the geofence places.
final autoPlacesProvider = Provider<AutoPlacesService>((ref) {
  final api = ref.watch(limaApiProvider);
  final ints = ref.watch(integrationsServiceProvider);
  return AutoPlacesService(
    api: api,
    native: ref.watch(placesNativeProvider),
    geo: NominatimClient(cache: StoreGeoCache(api.store)),
    geofenceOn: () async => (ints.settings ?? await ints.load()).on(IntKind.geofence),
    registerGeofences: () async => ints.geofence.register(),
  );
});

/// The same detector for the background engine (no geofence re-registration there: done on the next app open).
AutoPlacesService backgroundAutoPlaces(LimaApi api) => AutoPlacesService(
      api: api,
      native: const ChannelPlacesNative(),
      geo: NominatimClient(cache: StoreGeoCache(api.store)),
      geofenceOn: () async => (await IntegrationsApi(api).settings()).on(IntKind.geofence),
    );

final autoPlacesStateProvider = FutureProvider.autoDispose<AutoPlacesState>((ref) => ref.watch(autoPlacesProvider).load());

final autoPlacesStatusProvider = FutureProvider.autoDispose<({AutoPlacesSettings settings, bool always})>((ref) async {
  final svc = ref.watch(autoPlacesProvider);
  return (settings: await svc.settings(), always: await ref.watch(integrationsNativeProvider).locationAlways());
});

/// Places visited (memories backend, built from check-ins), most recent first.
final visitedPlacesProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final d = await ref.watch(limaApiProvider).get('/life/places', query: {'sort': 'last', 'limit': '100'});
  return [for (final x in ((d as Map?)?['items'] as List?) ?? const []) (x as Map).cast<String, dynamic>()];
});

/// Kind → icon and label (one fact per line in lists).
({IconData icon, String label}) placeKindMeta(String kind) => switch (kind) {
      'HOME' => (icon: Symbols.home_rounded, label: 'Nhà'),
      'WORK' => (icon: Symbols.work_rounded, label: 'Nơi làm việc'),
      'SCHOOL' => (icon: Symbols.school_rounded, label: 'Trường'),
      'FOOD' => (icon: Symbols.restaurant_rounded, label: 'Quán ăn'),
      'CAFE' => (icon: Symbols.local_cafe_rounded, label: 'Cà phê'),
      'SHOP' => (icon: Symbols.shopping_bag_rounded, label: 'Mua sắm'),
      'TRAVEL' => (icon: Symbols.luggage_rounded, label: 'Đi chơi'),
      _ => (icon: Symbols.location_on_rounded, label: 'Nơi khác'),
    };

/// Google Maps links (free: an intent / URL, no API key).
Uri mapsGeoUri(double lat, double lon, String name) => Uri.parse('geo:$lat,$lon?q=$lat,$lon(${Uri.encodeComponent(name)})');
Uri mapsWebUri(double lat, double lon) => Uri.https('www.google.com', '/maps/search/', {'api': '1', 'query': '$lat,$lon'});

Future<void> openInMaps(double lat, double lon, String name) async {
  try {
    if (await launchUrl(mapsGeoUri(lat, lon, name), mode: LaunchMode.externalApplication)) return;
  } catch (_) {}
  try {
    await launchUrl(mapsWebUri(lat, lon), mode: LaunchMode.externalApplication);
  } catch (_) {}
}

class _Attribution extends StatelessWidget {
  const _Attribution();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: LimaSpace.l),
        child: Text(NominatimClient.attribution, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: context.lima.muted)),
      );
}

/// Hành trình → Nơi đã đến: every place LiMa recorded by itself.
class VisitedPlacesPage extends ConsumerWidget {
  const VisitedPlacesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final list = ref.watch(visitedPlacesProvider);
    return LimaSubPage(title: 'Nơi đã đến', subtitle: 'Bơ tự ghi lại, bạn không cần nhập', children: [
      const LimaOfflineBanner(),
      ...list.when(
        loading: () => const [Padding(padding: EdgeInsets.all(LimaSpace.xl), child: Center(child: CircularProgressIndicator()))],
        error: (e, _) => [LimaErrorView(error: e, what: 'nơi đã đến', onRetry: () => ref.invalidate(visitedPlacesProvider))],
        data: (items) => items.isEmpty
            ? const [LimaEmpty(art: LimaIllustrationKind.emptyPlaces, title: 'LiMa sẽ tự ghi lại nơi bạn đến', detail: 'Bật "Tự nhận diện địa điểm" trong Kết nối')]
            : [
                for (final x in items) ...[
                  _PlaceTile(place: x, ink: p.ink, muted: p.muted, onRename: x['id'] == null ? null : () => showPlaceRenameSheet(context, x, all: items)),
                  const SizedBox(height: LimaSpace.m),
                ],
                const _Attribution(),
              ],
      ),
    ]);
  }
}

class _PlaceTile extends StatelessWidget {
  const _PlaceTile({required this.place, required this.ink, required this.muted, this.onRename});
  final Map<String, dynamic> place;
  final Color ink;
  final Color muted;
  final VoidCallback? onRename;

  @override
  Widget build(BuildContext context) {
    final kind = placeKindMeta('${place['kind'] ?? 'OTHER'}');
    final name = '${place['name'] ?? 'Nơi chưa rõ tên'}';
    final visits = (place['visits'] as num?)?.toInt() ?? (place['visit_count'] as num?)?.toInt() ?? 0;
    final last = place['last_visit'] is String ? Fmt.date(Fmt.parseIsoDate(place['last_visit'] as String)) : null;
    final lat = (place['lat'] as num?)?.toDouble(), lon = (place['lon'] as num?)?.toDouble();
    return LimaCard(
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Tooltip(message: kind.label, child: LimaIconTile(icon: kind.icon)),
        const SizedBox(width: LimaSpace.m),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // Names come from OSM / notifications: plain text only.
            Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: ink)),
            Text(kind.label, style: TextStyle(fontSize: LimaType.caption, color: muted)),
            Text('$visits lần ghé', style: TextStyle(fontSize: LimaType.caption, color: muted)),
            if (last != null) Text('Lần cuối $last', style: TextStyle(fontSize: LimaType.caption, color: muted)),
            Wrap(children: [
              if (onRename != null)
                TextButton.icon(
                  key: ValueKey('place-rename-${place['id']}'),
                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: LimaSpace.s), minimumSize: const Size(0, LimaSpace.touch)),
                  onPressed: onRename,
                  icon: const Icon(Symbols.edit_rounded, size: 18),
                  label: const Text('Đổi tên'),
                ),
              if (lat != null && lon != null)
                TextButton.icon(
                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: LimaSpace.s), minimumSize: const Size(0, LimaSpace.touch)),
                  onPressed: () => openInMaps(lat, lon, name),
                  icon: const Icon(Symbols.map_rounded, size: 18),
                  label: const Text('Mở trong Google Maps'),
                ),
            ]),
          ]),
        ),
      ]),
    );
  }
}

/// Completes when the owner comes back from a system settings screen (or after 2 minutes).
Future<void> _waitResume() {
  final done = Completer<void>();
  late final AppLifecycleListener l;
  l = AppLifecycleListener(onResume: () {
    if (!done.isCompleted) done.complete();
  });
  return done.future.timeout(const Duration(minutes: 2), onTimeout: () {}).whenComplete(l.dispose);
}

/// Turning "Tự nhận diện địa điểm" on: location while in use first, then the reason, then "Luôn cho phép".
/// Returns true when detection is running.
Future<bool> enableAutoPlaces(BuildContext context, WidgetRef ref) async {
  final native = ref.read(integrationsNativeProvider);
  final svc = ref.read(autoPlacesProvider);
  try {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      if (context.mounted) LimaToast.show(context, 'Bơ cần quyền vị trí để nhận ra nơi bạn đến', tone: LimaTone.danger);
      return false;
    }
  } catch (_) {}
  if (!await native.locationAlways()) {
    if (!context.mounted) return false;
    final go = await LimaDialog.show(context,
        title: 'Vị trí "Luôn cho phép"',
        message: 'Để Bơ tự nhận ra nhà, nơi làm và quán quen cả khi LiMa đóng.\nVị trí thô chỉ nằm trên máy 7 ngày.\nChỉ gửi lượt ghé đã xong, làm tròn khoảng 100 m.',
        primary: 'Tiếp tục',
        secondary: 'Để sau',
        icon: Symbols.where_to_vote_rounded);
    if (!go) return false;
    await native.requestLocationAlways();
    // Wait only while the system settings screen is really in front. If the owner is already back, say so at once.
    await Future<void>.delayed(const Duration(milliseconds: 600));
    final state = WidgetsBinding.instance.lifecycleState;
    if (!await native.locationAlways() && state != null && state != AppLifecycleState.resumed) await _waitResume();
  }
  if (!await native.locationAlways()) {
    if (context.mounted) LimaToast.show(context, 'Chưa có vị trí "Luôn cho phép" nên Bơ chưa tự nhận diện được', tone: LimaTone.danger);
    await svc.setEnabled(true); // stays on: starts by itself once the permission is granted
    return false;
  }
  await svc.setEnabled(true);
  return true;
}

Future<void> toggleAutoPlaces(BuildContext context, WidgetRef ref, bool on) async {
  if (on) {
    final ok = await enableAutoPlaces(context, ref);
    if (ok && context.mounted) LimaToast.show(context, 'Đã bật, Bơ sẽ tự ghi lại nơi bạn đến');
  } else {
    await ref.read(autoPlacesProvider).setEnabled(false);
    if (context.mounted) LimaToast.show(context, 'Đã tắt tự nhận diện địa điểm');
  }
  ref.invalidate(autoPlacesStatusProvider);
}

/// "Chọn loại nơi" picker. Returns HOME / WORK / SCHOOL, 'OTHER' or null (closed).
Future<String?> pickPlaceLabel(BuildContext context, {String? current}) {
  final p = context.lima;
  return showLimaSheet<String>(
    context,
    title: 'Chọn loại nơi',
    child: Column(children: [
      for (final l in const ['HOME', 'WORK', 'SCHOOL', 'OTHER'])
        ListTile(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(LimaRadius.m)),
          leading: Icon(placeKindMeta(l).icon, color: p.primary),
          title: Text(placeKindMeta(l).label, style: TextStyle(color: p.ink, fontSize: LimaType.body)),
          trailing: l == current ? Icon(Symbols.check_rounded, color: p.primary) : null,
          onTap: () => Navigator.pop(context, l),
        ),
    ]),
  );
}

/// Toggle row in Cài đặt → Kết nối → "Địa điểm và thời tiết"; tapping the text opens the details.
class AutoPlacesRow extends ConsumerWidget {
  const AutoPlacesRow({super.key, required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final st = ref.watch(autoPlacesStatusProvider).value;
    final on = (st?.settings.enabled ?? false) && (st?.always ?? false);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: LimaSpace.s),
      child: Row(children: [
        Expanded(
          child: InkWell(
            key: const ValueKey('auto-places-open'),
            onTap: onOpen,
            borderRadius: BorderRadius.circular(LimaRadius.m),
            child: Row(children: [
              const LimaIconTile(icon: Symbols.where_to_vote_rounded),
              const SizedBox(width: LimaSpace.m),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Flexible(child: Text('Tự nhận diện địa điểm', style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink))),
                    const SizedBox(width: LimaSpace.xs + 2),
                    const LimaInfo(message: 'Bơ tự nhận ra nhà, nơi làm, quán quen. Bạn không cần nhập gì.'),
                  ]),
                  if ((st?.settings.enabled ?? false) && !(st?.always ?? false))
                    Text('Chưa có vị trí "Luôn cho phép"\nBật công tắc để mở Cài đặt',style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w700, color: p.primaryInk))
                  else
                    Text('Nhà, nơi làm, nơi đã đến', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                ]),
              ),
            ]),
          ),
        ),
        Switch(key: const ValueKey('auto-places-switch'), value: on, onChanged: st == null ? null : (v) => toggleAutoPlaces(context, ref, v)),
      ]),
    );
  }
}

/// Cài đặt → Kết nối → Địa điểm.
class AutoPlacesSettingsPage extends ConsumerStatefulWidget {
  const AutoPlacesSettingsPage({super.key});
  @override
  ConsumerState<AutoPlacesSettingsPage> createState() => _AutoPlacesSettingsPageState();
}

class _AutoPlacesSettingsPageState extends ConsumerState<AutoPlacesSettingsPage> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() f, {String? done}) async {
    setState(() => _busy = true);
    try {
      await f();
      if (mounted && done != null) LimaToast.show(context, done);
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    } finally {
      ref.invalidate(autoPlacesStateProvider);
      ref.invalidate(autoPlacesStatusProvider);
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final status = ref.watch(autoPlacesStatusProvider).value;
    final state = ref.watch(autoPlacesStateProvider).value;
    final enabled = status?.settings.enabled ?? false;
    final svc = ref.read(autoPlacesProvider);
    final known = [
      for (final l in const ['HOME', 'WORK', 'SCHOOL']) ?state?.labelled(l),
    ];
    return LimaSubPage(title: 'Địa điểm', subtitle: 'Bơ tự nhận ra, bạn không cần nhập', children: [
      LimaToggleRow(
        icon: Symbols.where_to_vote_rounded,
        title: 'Tự nhận diện địa điểm',
        detail: 'Vị trí thô chỉ nằm trên máy 7 ngày\nChỉ gửi lượt ghé từ 10 phút, làm tròn khoảng 100 m',
        value: enabled && (status?.always ?? false),
        onChanged: status == null || _busy ? null : (v) => toggleAutoPlaces(context, ref, v),
      ),
      if (enabled && status?.always == false) ...[
        const SizedBox(height: LimaSpace.m),
        LimaCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Cần vị trí "Luôn cho phép"', style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
            Text('Để Bơ ghi lại cả khi LiMa đóng', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
            const SizedBox(height: LimaSpace.s),
            LimaButton(label: 'Cho phép', kind: LimaButtonKind.soft, height: 44, onPressed: () => toggleAutoPlaces(context, ref, true)),
          ]),
        ),
      ],
      const SizedBox(height: LimaSpace.l),
      LimaSectionHeader(title: 'Nơi Bơ đã nhận ra', info: 'Đổi hoặc bấm "Không phải" nếu Bơ nhận nhầm'),
      const SizedBox(height: LimaSpace.s),
      if (known.isEmpty)
        LimaCard(
          child: Row(children: [
            const LimaIconTile(icon: Symbols.travel_explore_rounded),
            const SizedBox(width: LimaSpace.m),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Bơ đang tìm hiểu', style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
                Text('Sau vài ngày Bơ sẽ nhận ra nhà và nơi làm', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
              ]),
            ),
          ]),
        ),
      for (final c in known) ...[
        LimaCard(
          key: ValueKey('known-${c.label}'),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              LimaIconTile(icon: placeKindMeta(c.label!).icon, sunrise: true),
              const SizedBox(width: LimaSpace.m),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(labelName(c.label!), style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
                  if (c.name ?? c.address case final n?) Text(n, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                  Text(c.labelAuto ? 'Bơ tự nhận ra' : 'Bạn đã xác nhận', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                ]),
              ),
            ]),
            const SizedBox(height: LimaSpace.s),
            Row(children: [
              Expanded(
                child: LimaButton(
                  label: 'Đổi',
                  kind: LimaButtonKind.soft,
                  height: 40,
                  onPressed: _busy
                      ? null
                      : () async {
                          final l = await pickPlaceLabel(context, current: c.label);
                          if (l == null || l == c.label) return;
                          await _run(() => svc.changeLabel(c.id, l == 'OTHER' ? null : l), done: 'Đã đổi');
                        },
                ),
              ),
              const SizedBox(width: LimaSpace.s),
              Expanded(
                child: LimaButton(
                    label: 'Không phải',
                    kind: LimaButtonKind.outline,
                    height: 40,
                    onPressed: _busy ? null : () => _run(() => svc.notThis(c.id), done: 'Bơ sẽ không nhận nhầm nơi này nữa')),
              ),
            ]),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => openInMaps(round3(c.lat), round3(c.lon), labelName(c.label!)),
                icon: const Icon(Symbols.map_rounded, size: 18),
                label: const Text('Mở trong Google Maps'),
              ),
            ),
          ]),
        ),
        const SizedBox(height: LimaSpace.m),
      ],
      const SizedBox(height: LimaSpace.s),
      LimaToggleRow(
        icon: Symbols.my_location_rounded,
        title: 'Tọa độ chính xác',
        detail: 'Mặc định tắt\nLượt ghé được làm tròn khoảng 100 m',
        value: status?.settings.precise ?? false,
        onChanged: status == null || _busy ? null : (v) => _run(() => svc.setPrecise(v)),
      ),
      const SizedBox(height: LimaSpace.l),
      LimaButton(
        key: const ValueKey('auto-places-wipe'),
        label: 'Xóa lịch sử vị trí trên máy',
        kind: LimaButtonKind.outline,
        icon: Symbols.delete_rounded,
        onPressed: _busy
            ? null
            : () async {
                final ok = await LimaDialog.show(context,
                    title: 'Xóa lịch sử vị trí trên máy?',
                    message: 'Xóa vị trí thô và lượt ghé lưu trên máy.\nNhà, nơi làm vẫn giữ.\nNơi đã đến trên LiMa không đổi.',
                    primary: 'Xóa',
                    secondary: 'Hủy',
                    tone: LimaTone.danger);
                if (ok) await _run(svc.wipeLocal, done: 'Đã xóa lịch sử vị trí trên máy');
              },
      ),
      const _Attribution(),
    ]);
  }
}

/// Hôm nay: "Bơ nhận ra đây là Nhà của bạn" (Hoàn tác / Đổi) or a one-tap question.
class AutoPlaceCards extends ConsumerWidget {
  const AutoPlaceCards({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(autoPlacesStateProvider).value;
    final cards = [for (final c in st?.cards ?? const <PlaceCard>[]) if (st!.clusters.containsKey(c.clusterId)) c];
    return AnimatedSize(
      duration: LimaMotion.normal,
      curve: LimaMotion.curve,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final c in cards) ...[const SizedBox(height: LimaSpace.m), _PlaceCardView(card: c, cluster: st!.clusters[c.clusterId]!, moving: st.labelled(c.label) != null)],
      ]),
    );
  }
}

class _PlaceCardView extends ConsumerWidget {
  const _PlaceCardView({required this.card, required this.cluster, required this.moving});
  final PlaceCard card;
  final PlaceCluster cluster;

  /// A different place already holds this label (moved house / new job).
  final bool moving;

  Future<void> _do(BuildContext context, WidgetRef ref, Future<void> Function() f, String done) async {
    try {
      await f();
      if (context.mounted) LimaToast.show(context, done);
    } on ApiException catch (e) {
      if (context.mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    }
    ref.invalidate(autoPlacesStateProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final svc = ref.read(autoPlacesProvider);
    final name = labelName(card.label);
    final where = cluster.name ?? cluster.address;
    final title = card.applied
        ? 'Bơ nhận ra đây là $name của bạn'
        : moving && card.label == 'HOME'
            ? 'Bạn chuyển nhà rồi à?'
            : 'Đây có phải $name của bạn?';
    final why = card.label == 'HOME' ? 'Bơ thấy bạn hay ở đây buổi tối' : 'Bơ thấy bạn hay ở đây giờ hành chính';
    return LimaCard(
      key: ValueKey('place-card-${card.id}'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          LimaIconTile(icon: placeKindMeta(card.label).icon, sunrise: true),
          const SizedBox(width: LimaSpace.m),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
              if (where != null) Text(where, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
              Text(card.applied ? 'Bơ sẽ tự ghi lại khi bạn đến đây' : why, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
            ]),
          ),
          if (card.applied)
            IconButton(
              tooltip: 'Đã hiểu',
              icon: Icon(Symbols.close_rounded, color: p.muted),
              onPressed: () async {
                await svc.dismissCard(card.id);
                ref.invalidate(autoPlacesStateProvider);
              },
            ),
        ]),
        const SizedBox(height: LimaSpace.m),
        Row(children: [
          Expanded(
            child: card.applied
                ? LimaButton(
                    key: const ValueKey('place-undo'),
                    label: 'Hoàn tác',
                    kind: LimaButtonKind.soft,
                    height: 40,
                    onPressed: () => _do(context, ref, () => svc.rejectCard(card.id), 'Đã hoàn tác'))
                : LimaButton(
                    key: const ValueKey('place-yes'),
                    label: 'Đúng rồi',
                    height: 40,
                    onPressed: () => _do(context, ref, () => svc.confirmCard(card.id), 'Đã lưu $name')),
          ),
          const SizedBox(width: LimaSpace.s),
          Expanded(
            child: card.applied
                ? LimaButton(
                    key: const ValueKey('place-change'),
                    label: 'Đổi',
                    kind: LimaButtonKind.outline,
                    height: 40,
                    onPressed: () async {
                      final l = await pickPlaceLabel(context, current: card.label);
                      if (l == null || !context.mounted) return;
                      await _do(context, ref, () => svc.changeLabel(cluster.id, l == 'OTHER' ? null : l), 'Đã đổi');
                    })
                : LimaButton(
                    key: const ValueKey('place-no'),
                    label: 'Không phải',
                    kind: LimaButtonKind.outline,
                    height: 40,
                    onPressed: () => _do(context, ref, () => svc.rejectCard(card.id), 'Bơ ghi nhớ rồi')),
          ),
        ]),
      ]),
    );
  }
}

/// Place kinds the owner can pick (memories kinds).
const placeKinds = ['HOME', 'WORK', 'SCHOOL', 'FOOD', 'CAFE', 'SHOP', 'TRAVEL', 'OTHER'];

/// "Đổi tên": name and kind of a visited place. Saved only when the owner taps Lưu.
Future<void> showPlaceRenameSheet(BuildContext context, Map<String, dynamic> place, {List<Map<String, dynamic>> all = const []}) =>
    showLimaSheet<void>(context, title: 'Đổi tên địa điểm', child: PlaceRenameForm(place: place, all: all));

class PlaceRenameForm extends ConsumerStatefulWidget {
  const PlaceRenameForm({super.key, required this.place, this.all = const []});
  final Map<String, dynamic> place;

  /// Every visited place: names used before for places nearby become chips.
  final List<Map<String, dynamic>> all;

  @override
  ConsumerState<PlaceRenameForm> createState() => _PlaceRenameFormState();
}

class _PlaceRenameFormState extends ConsumerState<PlaceRenameForm> {
  late final _name = TextEditingController(text: '${widget.place['name'] ?? ''}');
  late String _kind = placeKinds.contains(widget.place['kind']) ? '${widget.place['kind']}' : 'OTHER';
  final _marks = BoMarks();
  String? _err;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _marks.dispose();
    super.dispose();
  }

  /// Names of other places within 300 m (the same building, a renamed shop...).
  List<String> get _nearby {
    final lat = (widget.place['lat'] as num?)?.toDouble(), lon = (widget.place['lon'] as num?)?.toDouble();
    if (lat == null || lon == null) return const [];
    final out = <String>[];
    for (final x in widget.all) {
      final a = (x['lat'] as num?)?.toDouble(), b = (x['lon'] as num?)?.toDouble();
      final n = '${x['name'] ?? ''}'.trim();
      if (x['id'] == widget.place['id'] || a == null || b == null || n.length < 2 || out.contains(n)) continue;
      if (distanceM(lat, lon, a, b) <= 300) out.add(n);
    }
    return out.take(3).toList();
  }

  void _fill(BoFill r, BoForm _) {
    setState(() {
      if (r.get<String>('name') case final n?) _name.text = n;
      if (r.fields.containsKey('kind')) _kind = boPlaceKind(r.fields['kind']);
      _err = null;
    });
    boMarkFrom(_marks, r, 'name');
    boMarkFrom(_marks, r, 'kind', label: (v) => placeKindMeta(boPlaceKind(v)).label);
  }

  Future<void> _save() async {
    final n = _name.text.trim();
    if (n.isEmpty) return setState(() => _err = 'Bạn chưa nhập tên địa điểm');
    setState(() => _busy = true);
    try {
      await ref.read(limaApiProvider).post(
        '/life/places/${widget.place['id']}',
        {'name': n.length > 60 ? n.substring(0, 60) : n, 'kind': _kind, 'expected_version': ?widget.place['version']},
        queueOffline: false,
      );
      ref.invalidate(visitedPlacesProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.offline ? 'Không có kết nối mạng. Thử lại khi có mạng.' : e.message, tone: LimaTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      BoSentenceBar(form: BoForm.placeRename, example: 'đây là quán phở Thìn', onFill: _fill),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'name',
        child: LimaTextField(key: const ValueKey('place-name'), label: 'Tên địa điểm', placeholder: LimaTextField.nhap('tên địa điểm'), controller: _name, error: _err, onChanged: (_) => _marks.clear('name')),
      ),
      BoChips(
        label: 'Gần đây',
        items: [for (final n in _nearby) BoAlt(n, n)],
        selected: _name.text.trim(),
        onPick: (v) => setState(() {
          _name.text = '$v';
          _marks.clear('name');
        }),
      ),
      const SizedBox(height: LimaSpace.l),
      Text('Loại nơi', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
      const SizedBox(height: LimaSpace.s),
      BoField(
        marks: _marks,
        field: 'kind',
        onAlternative: (v) => setState(() {
          _kind = boPlaceKind(v);
          _marks.clear('kind');
        }),
        child: Wrap(spacing: LimaSpace.s, runSpacing: LimaSpace.s, children: [
          for (final k in placeKinds)
            BoChip(
              key: ValueKey('place-kind-$k'),
              label: placeKindMeta(k).label,
              icon: placeKindMeta(k).icon,
              selected: _kind == k,
              onTap: () => setState(() {
                _kind = k;
                _marks.clear('kind');
              }),
            ),
        ]),
      ),
      const SizedBox(height: LimaSpace.xl),
      LimaButton(label: 'Lưu', busy: _busy, onPressed: _save),
    ]);
  }
}
