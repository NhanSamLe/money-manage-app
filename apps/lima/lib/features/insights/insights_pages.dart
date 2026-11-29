import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/life_native.dart';
import '../../core/providers.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_offline.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_page.dart';
import 'insights_logic.dart';
import 'insights_service.dart';

/// "Thời gian dùng điện thoại": guided permission, toggle, delete history.
class UsagePage extends ConsumerStatefulWidget {
  const UsagePage({super.key});
  @override
  ConsumerState<UsagePage> createState() => _UsagePageState();
}

class _UsagePageState extends ConsumerState<UsagePage> with WidgetsBindingObserver {
  bool _on = false;
  bool _access = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from system settings: re-check the permission and sync once.
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _load(sync: true);
  }

  Future<void> _load({bool sync = false}) async {
    final svc = ref.read(usageSyncProvider);
    final on = await svc.enabled();
    final access = await ref.read(lifeNativeProvider).usageAccess();
    if (!mounted) return;
    setState(() {
      _on = on;
      _access = access;
    });
    if (sync && on && access) {
      await svc.sync().catchError((_) => 0);
      ref.invalidate(usageWeekProvider);
    }
  }

  Future<void> _toggle(bool v) async {
    final svc = ref.read(usageSyncProvider);
    if (!v) {
      final ok = await LimaDialog.show(context,
          title: 'Tắt và xóa lịch sử?', message: 'LiMa ngừng học thói quen dùng điện thoại và xóa số liệu đã lưu.', primary: 'Tắt và xóa', secondary: 'Giữ lại', tone: LimaTone.warning, icon: Symbols.delete_rounded);
      if (!ok) return;
      setState(() => _busy = true);
      try {
        await svc.disable();
        ref.invalidate(usageWeekProvider);
      } on ApiException catch (e) {
        if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
      }
      if (mounted) setState(() => _busy = false);
      return _load();
    }
    await svc.enable();
    if (!_access) await ref.read(lifeNativeProvider).openUsageSettings();
    await _load(sync: true);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final week = ref.watch(usageWeekProvider);
    return LimaSubPage(title: 'Thời gian dùng điện thoại', children: [
      LimaToggleRow(
        icon: Symbols.phone_android_rounded,
        title: 'Học thói quen dùng điện thoại',
        detail: 'Chỉ gửi số tổng theo ngày\nKhông gửi nội dung, không gửi từng lần mở ứng dụng',
        value: _on,
        onChanged: _busy ? null : _toggle,
      ),
      const SizedBox(height: LimaSpace.l),
      if (_on && !_access) ...[
        LimaCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Cấp quyền truy cập dữ liệu sử dụng', style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800, color: p.ink)),
            const SizedBox(height: LimaSpace.m),
            const LimaSteps(steps: ['Chạm Mở cài đặt', 'Tìm LiMa trong danh sách', 'Bật Cho phép truy cập dữ liệu sử dụng', 'Quay lại LiMa']),
            const SizedBox(height: LimaSpace.m),
            LimaButton(label: 'Mở cài đặt', icon: Symbols.open_in_new_rounded, onPressed: () => ref.read(lifeNativeProvider).openUsageSettings()),
          ]),
        ),
        const SizedBox(height: LimaSpace.l),
      ],
      const LimaSectionHeader(title: '7 ngày qua', info: 'Tính ngay trên điện thoại. Ứng dụng lạ chỉ được tính vào nhóm, không lưu tên.'),
      const SizedBox(height: LimaSpace.s),
      week.when(
        loading: () => const Padding(padding: EdgeInsets.all(LimaSpace.l), child: Center(child: CircularProgressIndicator())),
        error: (e, _) => LimaErrorView(error: e, what: 'số liệu', onRetry: () => ref.invalidate(usageWeekProvider)),
        data: (s) => s == null ? const LimaEmpty(icon: Symbols.hourglass_empty_rounded, title: 'Chưa có số liệu') : UsageInsightCard(summary: s),
      ),
    ]);
  }
}

/// Weekly usage lines (review page and usage page).
class UsageInsightCard extends StatelessWidget {
  const UsageInsightCard({super.key, required this.summary});
  final Map<String, Object?> summary;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final tip = usageSleepTip(summary);
    return LimaCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const LimaIconTile(icon: Symbols.phone_android_rounded, size: 32),
          const SizedBox(width: LimaSpace.m),
          Text('Điện thoại tuần này', style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800, color: p.ink)),
        ]),
        const SizedBox(height: LimaSpace.m),
        for (final l in usageInsightLines(summary))
          Padding(padding: const EdgeInsets.only(bottom: LimaSpace.xs), child: Text(l, style: TextStyle(fontSize: LimaType.body, color: p.ink))),
        if (tip != null) ...[
          const SizedBox(height: LimaSpace.s),
          Text(tip, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
        ],
      ]),
    );
  }
}

/// "Sức khỏe" (Health Connect): each permission optional, read only.
class HealthPage extends ConsumerStatefulWidget {
  const HealthPage({super.key});
  @override
  ConsumerState<HealthPage> createState() => _HealthPageState();
}

class _HealthPageState extends ConsumerState<HealthPage> {
  String _status = '';
  Set<String> _granted = {};
  bool _on = false;
  bool _busy = false;
  static const kinds = {'steps': 'Bước chân', 'sleep': 'Giấc ngủ', 'exercise': 'Vận động', 'heart': 'Nhịp tim (tùy chọn)'};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final n = ref.read(lifeNativeProvider);
    final st = await n.healthStatus();
    final g = st == 'ok' ? await n.healthGranted() : <String>{};
    final on = await ref.read(healthSyncProvider).enabled();
    if (mounted) {
      setState(() {
        _status = st;
        _granted = g;
        _on = on;
      });
    }
  }

  Future<void> _sync() async {
    setState(() => _busy = true);
    try {
      final done = await ref.read(healthSyncProvider).sync();
      refreshLife(ref);
      if (mounted) LimaToast.show(context, done.isEmpty ? 'Đã đồng bộ sức khỏe' : 'Đã tự đánh dấu ${done.length} thói quen');
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final n = ref.read(lifeNativeProvider);
    return LimaSubPage(title: 'Sức khỏe', children: [
      if (_status == 'unavailable')
        const LimaEmpty(icon: Symbols.health_and_safety_rounded, title: 'Máy chưa hỗ trợ Health Connect')
      else if (_status == 'needs_update')
        LimaEmpty(icon: Symbols.system_update_rounded, title: 'Cần cài hoặc cập nhật Health Connect', action: () => n.healthInstall(), actionLabel: 'Mở cửa hàng')
      else ...[
        LimaToggleRow(
          icon: Symbols.favorite_rounded,
          title: 'Dùng dữ liệu Health Connect',
          detail: 'Giấc ngủ, vận động thành khối thời gian thực tế\nTự đánh dấu thói quen như Đi bộ 6.000 bước',
          value: _on,
          onChanged: (v) async {
            await ref.read(healthSyncProvider).setEnabled(v);
            await _load();
          },
        ),
        const SizedBox(height: LimaSpace.l),
        LimaSectionHeader(title: 'Quyền đọc', info: 'Mỗi quyền là tùy chọn. LiMa chỉ đọc, không ghi vào Health Connect.'),
        const SizedBox(height: LimaSpace.s),
        for (final e in kinds.entries) ...[
          LimaToggleRow(
            title: e.value,
            value: _granted.contains(e.key),
            onChanged: !_on
                ? null
                : (v) async {
                    if (v) {
                      final g = await n.healthRequest({e.key});
                      if (mounted) setState(() => _granted = g);
                    } else {
                      LimaToast.show(context, 'Tắt quyền trong ứng dụng Health Connect');
                    }
                  },
          ),
          const SizedBox(height: LimaSpace.s),
        ],
        const SizedBox(height: LimaSpace.l),
        LimaButton(label: 'Đồng bộ ngay', busy: _busy, onPressed: _on && _granted.isNotEmpty ? _sync : null),
        const SizedBox(height: LimaSpace.m),
        Text(notMedical, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
      ],
    ]);
  }
}

/// "Năng lượng hôm nay": hourly bars, peak hours for deep work, a tooltip listing the inputs and the confidence.
class EnergyCard extends ConsumerWidget {
  const EnergyCard({super.key, this.now});
  final DateTime? now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final e = ref.watch(energyProvider);
    return e.maybeWhen(data: (c) => EnergyView(curve: c, now: now ?? DateTime.now()), orElse: () => const SizedBox.shrink());
  }
}

class EnergyView extends StatelessWidget {
  const EnergyView({super.key, required this.curve, required this.now});
  final EnergyCurve curve;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final info = [...curve.inputs, 'Độ tin cậy: ${curve.confidence}', notMedical].join('\n');
    String hh(int h) => '${h.toString().padLeft(2, '0')}:00';
    return LimaCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LimaSectionHeader(title: 'Năng lượng hôm nay', info: info),
        const SizedBox(height: LimaSpace.m),
        SizedBox(
          height: 64,
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (var h = 6; h < 24; h++)
              Expanded(
                child: Tooltip(
                  message: '${hh(h)}: ${curve.hours[h]}',
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 1),
                    height: 6 + curve.hours[h] * .58,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(3),
                      gradient: curve.peaks.any((x) => h == x || h == x + 1) ? const LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: LimaGradients.sunriseColors) : null,
                      color: h == now.hour ? p.primary : p.primarySoft,
                    ),
                  ),
                ),
              ),
          ]),
        ),
        const SizedBox(height: LimaSpace.xs),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          for (final h in const [6, 12, 18, 23]) Text(hh(h), style: TextStyle(fontSize: LimaType.label, color: p.muted)),
        ]),
        if (curve.peaks.isNotEmpty) ...[
          const SizedBox(height: LimaSpace.m),
          for (final x in curve.peaks) Text('Hợp việc cần tập trung: ${hh(x)} - ${hh(x + 2)}', style: TextStyle(fontSize: LimaType.body, color: p.ink)),
        ],
      ]),
    );
  }
}
