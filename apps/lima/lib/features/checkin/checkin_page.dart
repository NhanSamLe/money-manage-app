import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_offline.dart';
import '../../ui/lima_feedback.dart';
import 'geo.dart';

final locationSourceProvider = Provider<LocationSource>((ref) => DeviceLocation());
final nominatimProvider = Provider<NominatimClient>((ref) => NominatimClient());

final checkinsProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final d = await ref.watch(limaApiProvider).get('/life/checkins', query: {'date': todayIso()});
  return [for (final e in (d as List? ?? const [])) (e as Map).cast<String, dynamic>()];
});

/// One tap: current place (permission explained first) + free OSM place name → saved check-in (rounded to ~100 m).
Future<Map<String, dynamic>?> doCheckin({required LocationSource location, required NominatimClient geo, required LimaApi api}) async {
  final loc = await location.current();
  if (loc == null) return null;
  final name = await geo.reverse(loc.lat, loc.lon);
  final r = await api.post('/life/checkins', {
    'id': LimaApi.newId(),
    'lat': loc.lat,
    'lon': loc.lon,
    'at': DateTime.now().toUtc().toIso8601String(),
    'place_name': ?name,
  });
  return r is Map ? r.cast<String, dynamic>() : {};
}

class CheckinPage extends ConsumerStatefulWidget {
  const CheckinPage({super.key, this.showMap = true});
  final bool showMap;
  @override
  ConsumerState<CheckinPage> createState() => _CheckinPageState();
}

class _CheckinPageState extends ConsumerState<CheckinPage> {
  bool _busy = false;

  Future<void> _go() async {
    final ok = await LimaDialog.show(context,
        title: 'Dùng vị trí hiện tại?', message: 'LiMa lưu nơi bạn check-in để vẽ hành trình hôm nay. Tọa độ được làm tròn khoảng 100 m.', primary: 'Đồng ý', secondary: 'Để sau');
    if (!ok) return;
    setState(() => _busy = true);
    try {
      final r = await doCheckin(location: ref.read(locationSourceProvider), geo: ref.read(nominatimProvider), api: ref.read(limaApiProvider));
      if (!mounted) return;
      if (r == null) {
        LimaToast.show(context, 'Chưa lấy được vị trí. Bạn bật định vị rồi thử lại.', tone: LimaTone.danger);
      } else {
        ref.invalidate(checkinsProvider);
        LimaToast.show(context, 'Đã check-in${r['place_name'] != null ? ': ${r['place_name']}' : ''}');
      }
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final list = ref.watch(checkinsProvider);
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: Column(children: [
            const LimaHeader(title: 'Hành trình hôm nay'),
            const LimaOfflineBanner(),
            Expanded(
              child: list.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => LimaErrorView(error: e, what: 'hành trình', onRetry: () => ref.invalidate(checkinsProvider)),
                data: (items) => ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, 40), children: [
                  LimaButton(label: 'Check-in tại đây', icon: Symbols.my_location_rounded, kind: LimaButtonKind.sunrise, busy: _busy, onPressed: _go),
                  const SizedBox(height: LimaSpace.m),
                  LimaCard(
                    key: const ValueKey('checkin-places'),
                    onTap: () => context.push('/places'),
                    child: Row(children: [
                      const LimaIconTile(icon: Symbols.pin_drop_rounded),
                      const SizedBox(width: LimaSpace.m),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Nơi đã đến', style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
                          Text('Bơ tự ghi lại, bạn không cần nhập', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                        ]),
                      ),
                      Icon(Symbols.chevron_right_rounded, color: p.muted),
                    ]),
                  ),
                  const SizedBox(height: LimaSpace.l),
                  if (widget.showMap && items.isNotEmpty)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(LimaRadius.card),
                      child: SizedBox(
                        height: 220,
                        child: FlutterMap(
                          options: MapOptions(initialCenter: LatLng((items.last['lat'] as num).toDouble(), (items.last['lon'] as num).toDouble()), initialZoom: 14),
                          children: [
                            TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'vn.lima.app'),
                            MarkerLayer(markers: [
                              for (final c in items)
                                Marker(point: LatLng((c['lat'] as num).toDouble(), (c['lon'] as num).toDouble()), child: Icon(Symbols.location_on_rounded, color: p.accent, size: 32)),
                            ]),
                            const SimpleAttributionWidget(source: Text('© OpenStreetMap')),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: LimaSpace.l),
                  if (items.isEmpty) const LimaEmpty(art: LimaIllustrationKind.emptyPlaces, title: 'Chưa có check-in hôm nay'),
                  for (final c in items) ...[
                    LimaCard(
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const LimaIconTile(icon: Symbols.location_on_rounded),
                        const SizedBox(width: LimaSpace.m),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('${c['place_name'] ?? 'Không rõ tên nơi'}', style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
                            Text(Fmt.time(DateTime.parse('${c['at']}').toLocal()), style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                            for (final s in (c['spending'] as List? ?? const []))
                              Text('Chi ${Fmt.money((s as Map)['amount'] ?? 0)}', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                          ]),
                        ),
                      ]),
                    ),
                    const SizedBox(height: LimaSpace.m),
                  ],
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
