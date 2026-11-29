import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_offline.dart';
import '../../ui/art/art.dart';
import 'review_data.dart';

enum ReviewPeriod { week, month, quarter, year }

const _periodLabels = {ReviewPeriod.week: 'Tuần', ReviewPeriod.month: 'Tháng', ReviewPeriod.quarter: 'Quý', ReviewPeriod.year: 'Năm'};

/// "Tổng kết": period switcher, hero (headline, score ring, change), time breakdown, metric cards with sparklines,
/// spending from MoMa, LiMa's review with suggestions, comparison row. Month / quarter / year wait for the memories
/// backend (/v1/life/compare) and are shown disabled until it exists.
class ReviewPage extends ConsumerStatefulWidget {
  const ReviewPage({super.key, this.now});
  final DateTime? now;
  @override
  ConsumerState<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends ConsumerState<ReviewPage> {
  late DateTime _start = weekStartOf(widget.now ?? DateTime.now());
  bool _busy = false;

  DateTime get _thisWeek => weekStartOf(widget.now ?? DateTime.now());

  Future<void> _generate() async {
    setState(() => _busy = true);
    try {
      await ref.read(limaApiProvider).post('/life/review', {'week_start': Fmt.iso(_start)}, queueOffline: false);
      ref.invalidate(weekSummaryProvider(_start));
    } on ApiException catch (e) {
      if (mounted) {
        LimaToast.show(context, e.offline ? 'Không có kết nối mạng' : e.message, tone: LimaTone.danger);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final data = ref.watch(weekSummaryProvider(_start));
    final label = weekLabel(_start);
    final canNext = _start.isBefore(_thisWeek);
    return LimaBackground(
      child: SafeArea(
        bottom: false,
        child: Column(children: [
          const LimaHeader(root: true, title: 'Tổng kết'),
          Padding(
            padding: const EdgeInsets.fromLTRB(LimaSpace.l, LimaSpace.xs, LimaSpace.l, 0),
            child: LimaSegmented<ReviewPeriod>(
              key: const ValueKey('review-period'),
              values: ReviewPeriod.values,
              labels: [for (final v in ReviewPeriod.values) _periodLabels[v]!],
              selected: ReviewPeriod.week,
              onChanged: (v) {
                if (v != ReviewPeriod.week) {
                  LimaToast.show(context, 'Tổng kết ${_periodLabels[v]!.toLowerCase()} sắp có', tone: LimaTone.info);
                }
              },
            ),
          ),
          const SizedBox(height: LimaSpace.m),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: LimaSpace.l),
            child: Container(
              key: const ValueKey('review-nav'),
              padding: const EdgeInsets.all(LimaSpace.xs),
              decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(LimaRadius.block), border: Border.all(color: p.border)),
              child: Row(children: [
                _NavArrow(icon: Symbols.chevron_left_rounded, tooltip: 'Tuần trước', onTap: () => setState(() => _start = _start.subtract(const Duration(days: 7)))),
                Expanded(
                  child: Column(children: [
                    Text(label.title, key: const ValueKey('review-week'), style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800, color: p.ink)),
                    const SizedBox(height: 2),
                    Text(label.range, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                  ]),
                ),
                _NavArrow(icon: Symbols.chevron_right_rounded, tooltip: 'Tuần sau', onTap: canNext ? () => setState(() => _start = _start.add(const Duration(days: 7))) : null),
              ]),
            ),
          ),
          const SizedBox(height: LimaSpace.s),
          const LimaOfflineBanner(),
          Expanded(
            child: AnimatedSwitcher(
              duration: LimaMotion.normal,
              child: data.when(
                loading: () => const Center(key: ValueKey('loading'), child: CircularProgressIndicator()),
                error: (e, _) => LimaErrorView(key: const ValueKey('error'), error: e, what: 'tổng kết', onRetry: () => ref.invalidate(weekSummaryProvider(_start))),
                data: (s) => s.empty ? _Empty(key: ValueKey('empty-$_start')) : _Body(key: ValueKey('body-$_start'), s: s, busy: _busy, onGenerate: _generate),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Round 40 px arrow in the week navigator; muted and not tappable for a future week.
class _NavArrow extends StatelessWidget {
  const _NavArrow({required this.icon, required this.tooltip, this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final on = onTap != null;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: on ? p.primarySoft : Colors.transparent,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(width: 40, height: 40, child: Icon(icon, color: on ? p.primaryInk : p.border)),
        ),
      ),
    );
  }
}

/// The art set's empty-review illustration.
class ReviewArtSlot extends StatelessWidget {
  const ReviewArtSlot(this.name, {super.key, this.size = 160});
  final String name;
  final double size;
  @override
  Widget build(BuildContext context) =>
      KeyedSubtree(key: ValueKey('illustration-$name'), child: LimaIllustration(LimaIllustrationKind.emptySchedule, width: size));
}

class _Empty extends ConsumerWidget {
  const _Empty({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    return ListView(padding: EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.xl, LimaSpace.screen, shellBottom(context)), children: [
      const Center(child: ReviewArtSlot('no_review')),
      const SizedBox(height: LimaSpace.l),
      Text('Chưa đủ dữ liệu tuần này', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.section, fontWeight: FontWeight.w800, color: p.ink)),
      const SizedBox(height: LimaSpace.xs),
      Text('Đánh dấu việc đã xong hoặc ghi nhanh một việc.\nLiMa sẽ tổng kết cho bạn.', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.body, color: p.muted, height: 1.45)),
      const SizedBox(height: LimaSpace.xl),
      LimaButton(key: const ValueKey('empty-today'), label: 'Mở lịch hôm nay', onPressed: () => context.go('/')),
      const SizedBox(height: LimaSpace.m),
      LimaButton(key: const ValueKey('empty-log'), label: 'Ghi nhanh một việc', kind: LimaButtonKind.outline, onPressed: () => context.push('/assistant')),
    ]);
  }
}

class _Body extends StatelessWidget {
  const _Body({super.key, required this.s, required this.busy, required this.onGenerate});
  final WeekSummary s;
  final bool busy;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    const cards = [
      ('sleep', 'Giấc ngủ', Symbols.bedtime_rounded),
      ('steps', 'Bước chân', Symbols.directions_walk_rounded),
      ('mood', 'Tâm trạng', Symbols.sentiment_satisfied_rounded),
      ('focus', 'Tập trung', Symbols.center_focus_strong_rounded),
      ('habits', 'Thói quen', Symbols.repeat_rounded),
      ('phone', 'Điện thoại', Symbols.phone_android_rounded),
    ];
    final shown = [for (final c in cards) if (s.metrics[c.$1] != null) c];
    return ListView(padding: EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, shellBottom(context)), children: [
      _Hero(s: s),
      if (s.totalMinutes > 0) ...[
        const SizedBox(height: LimaSpace.xl),
        const LimaSectionHeader(title: 'Thời gian', info: 'Tính từ các khối lịch đã xong và việc bạn ghi lại.'),
        const SizedBox(height: LimaSpace.s),
        _Breakdown(minutes: s.minutes),
      ],
      if (shown.isNotEmpty) ...[
        const SizedBox(height: LimaSpace.xl),
        const LimaSectionHeader(title: 'Chỉ số'),
        const SizedBox(height: LimaSpace.s),
        LayoutBuilder(builder: (context, c) {
          final w = (c.maxWidth - LimaSpace.m) / 2;
          return Wrap(spacing: LimaSpace.m, runSpacing: LimaSpace.m, children: [
            for (final m in shown) SizedBox(width: w, child: _MetricCard(id: m.$1, title: m.$2, icon: m.$3, m: s.metrics[m.$1]!)),
          ]);
        }),
      ],
      if (s.expenseTotal != null && s.expenseTotal! > 0) ...[
        const SizedBox(height: LimaSpace.xl),
        LimaCard(
          child: Row(children: [
            const LimaIconTile(icon: Symbols.account_balance_wallet_rounded, size: 40),
            const SizedBox(width: LimaSpace.m),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Chi tiêu tuần', style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
                Text(Fmt.money(s.expenseTotal!), style: TextStyle(fontSize: LimaType.metric, fontWeight: FontWeight.w800, color: p.ink)),
                Text('Từ MoMa', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
              ]),
            ),
          ]),
        ),
      ],
      const SizedBox(height: LimaSpace.xl),
      LimaCard(
        key: const ValueKey('review-ai'),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const LimaIconTile(icon: Symbols.auto_awesome_rounded, size: 32, sunrise: true),
            const SizedBox(width: LimaSpace.s),
            Expanded(child: Text('LiMa nhận xét', style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800, color: p.ink))),
            busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : TextButton(
                    key: const ValueKey('review-generate'),
                    onPressed: onGenerate,
                    child: Text(s.hasReview ? 'Làm mới' : 'Tạo nhận xét', style: TextStyle(fontWeight: FontWeight.w700, color: p.primary)),
                  ),
          ]),
          const SizedBox(height: LimaSpace.s),
          Text(s.summary ?? 'Chưa có nhận xét cho tuần này.', style: TextStyle(fontSize: LimaType.body, height: 1.5, color: s.summary == null ? p.muted : p.ink)),
          if (s.suggestions.isNotEmpty) ...[
            const SizedBox(height: LimaSpace.m),
            Wrap(spacing: LimaSpace.s, runSpacing: LimaSpace.s, children: [for (final x in s.suggestions) _SuggestionChip(text: x)]),
          ],
        ]),
      ),
      const SizedBox(height: LimaSpace.xl),
      const LimaSectionHeader(title: 'So sánh với', info: 'Các con số trên đã so với tuần trước. So với cùng kỳ năm trước sắp có.'),
      const SizedBox(height: LimaSpace.s),
      LimaSegmented<int>(
        key: const ValueKey('review-compare'),
        values: const [0, 1],
        labels: const ['Tuần trước', 'Cùng kỳ năm trước'],
        selected: 0,
        onChanged: (v) {
          if (v == 1) {
            LimaToast.show(context, 'So sánh cùng kỳ năm trước sắp có', tone: LimaTone.info);
          }
        },
      ),
    ]);
  }
}

class _SuggestionChip extends StatelessWidget {
  const _SuggestionChip({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: LimaSpace.m, vertical: LimaSpace.s),
      decoration: BoxDecoration(color: p.primarySoft, borderRadius: BorderRadius.circular(LimaRadius.m)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Symbols.tips_and_updates_rounded, size: 16, color: p.primaryInk),
        const SizedBox(width: LimaSpace.xs),
        Flexible(child: Text(text, style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w600, color: p.primaryInk))),
      ]),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.s});
  final WeekSummary s;
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final d = s.scoreDelta;
    return Container(
      key: const ValueKey('review-hero'),
      padding: const EdgeInsets.all(LimaSpace.l + 2),
      decoration: BoxDecoration(gradient: dark ? LimaGradients.heroDark : LimaGradients.sunrise, borderRadius: BorderRadius.circular(LimaRadius.card)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.headline, style: const TextStyle(color: Colors.white, fontSize: LimaType.section, fontWeight: FontWeight.w800, height: 1.3)),
            if (d != null) ...[
              const SizedBox(height: LimaSpace.s),
              Text(d == 0 ? 'Bằng tuần trước' : '${d > 0 ? '▲' : '▼'} ${d.abs()} điểm so với tuần trước',
                  style: const TextStyle(color: Colors.white, fontSize: LimaType.caption, fontWeight: FontWeight.w700)),
            ],
          ]),
        ),
        if (s.score != null) ...[
          const SizedBox(width: LimaSpace.m),
          Tooltip(
            message: 'Điểm tuần: thói quen đã làm và việc trong lịch đã xong',
            triggerMode: TooltipTriggerMode.tap,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: s.score! / 100),
              duration: LimaMotion.slow,
              curve: LimaMotion.curve,
              builder: (_, v, _) => SizedBox(
                width: 76,
                height: 76,
                child: CustomPaint(
                  painter: _RingPainter(v),
                  child: Center(child: Text('${s.score}%', style: const TextStyle(color: Colors.white, fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800))),
                ),
              ),
            ),
          ),
        ],
      ]),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.v);
  final double v;
  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTWH(4, 4, size.width - 8, size.height - 8);
    final base = Paint()
      ..color = Colors.white.withValues(alpha: .3)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7;
    canvas.drawArc(r, 0, math.pi * 2, false, base);
    canvas.drawArc(r, -math.pi / 2, math.pi * 2 * v.clamp(0, 1), false, base..color = Colors.white..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(_RingPainter o) => o.v != v;
}

/// One stacked bar of minutes per kind; the legend lists every kind with its time (zero kinds muted, no tiles).
class _Breakdown extends StatelessWidget {
  const _Breakdown({required this.minutes});
  final Map<String, int> minutes;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final total = minutes.values.fold(0, (a, b) => a + b);
    final b = context.brightness;
    return LimaCard(
      key: const ValueKey('review-breakdown'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(LimaRadius.s),
          child: SizedBox(
            height: 16,
            child: Row(children: [
              for (final e in minutes.entries)
                if (e.value > 0) Expanded(flex: (e.value * 1000 ~/ total).clamp(1, 1000), child: Container(color: LimaActivity.of(e.key, b).bar)),
            ]),
          ),
        ),
        const SizedBox(height: LimaSpace.m),
        for (final e in minutes.entries)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(children: [
              Container(width: 10, height: 10, decoration: BoxDecoration(shape: BoxShape.circle, color: e.value > 0 ? LimaActivity.of(e.key, b).bar : p.border)),
              const SizedBox(width: LimaSpace.s),
              Expanded(child: Text(reviewKinds[e.key]!, style: TextStyle(fontSize: LimaType.body, color: e.value > 0 ? p.ink : p.muted))),
              Text(e.value > 0 ? Fmt.duration(e.value) : 'Chưa có',
                  key: ValueKey('legend-${e.key}'), style: TextStyle(fontSize: LimaType.body, fontWeight: e.value > 0 ? FontWeight.w700 : FontWeight.w400, color: e.value > 0 ? p.ink : p.muted)),
            ]),
          ),
      ]),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.id, required this.title, required this.icon, required this.m});
  final String id;
  final String title;
  final IconData icon;
  final Metric m;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final d = m.delta;
    final good = d == null ? null : (d.up == m.upIsGood);
    return LimaCard(
      key: ValueKey('metric-$id'),
      padding: const EdgeInsets.all(LimaSpace.m + 2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          LimaIconTile(icon: icon, size: 28),
          const SizedBox(width: LimaSpace.s),
          Expanded(child: Text(title, style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w700, color: p.muted))),
        ]),
        const SizedBox(height: LimaSpace.s),
        Text(m.value, style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800, color: p.ink)),
        if (m.detail != null) Text(m.detail!, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
        if (d != null) Text(d.text, style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w700, color: good! ? p.up : p.down)),
        if (m.series.whereType<double>().length >= 2) ...[
          const SizedBox(height: LimaSpace.s),
          SizedBox(height: 28, width: double.infinity, child: CustomPaint(painter: _Sparkline(m.series, p.primary))),
        ],
      ]),
    );
  }
}

class _Sparkline extends CustomPainter {
  _Sparkline(this.values, this.color);
  final List<double?> values;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final v = values.whereType<double>();
    final lo = v.reduce(math.min), hi = v.reduce(math.max);
    final span = hi - lo == 0 ? 1 : hi - lo;
    final path = Path();
    var started = false;
    for (var i = 0; i < values.length; i++) {
      final y = values[i];
      if (y == null) continue;
      final x = size.width * i / (values.length - 1);
      final yy = size.height - (y - lo) / span * (size.height - 4) - 2;
      started ? path.lineTo(x, yy) : path.moveTo(x, yy);
      started = true;
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_Sparkline o) => o.values != values;
}
