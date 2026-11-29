import 'dart:math' as math;

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../app/theme/lima_tokens.dart';
import '../core/format.dart';
import 'art/art.dart';
import 'lima_basics.dart';

/// Timeline block: time column + coloured block (stripe, title line, detail line). Violet ring = happening now,
/// check = done, struck through = skipped. One fact per line.
class TimelineBlock extends StatelessWidget {
  const TimelineBlock({super.key, required this.kind, required this.title, required this.start, this.end, this.detail, this.status = 'PLANNED', this.now, this.onTap, this.onDone, this.allDay = false});
  final String kind;
  final String title;
  final DateTime start;
  final DateTime? end;
  final String? detail;
  final String status;
  final DateTime? now;
  final VoidCallback? onTap;
  final VoidCallback? onDone;

  /// No time: the time column stays empty and the block says "Cả ngày".
  final bool allDay;

  bool get _live {
    final n = now ?? DateTime.now();
    return !allDay && status == 'PLANNED' && !n.isBefore(start) && end != null && n.isBefore(end!);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final c = LimaActivity.of(kind, context.brightness);
    final done = status == 'DONE';
    final skipped = status == 'SKIPPED';
    final live = _live;
    final n = now ?? DateTime.now();
    final second = allDay ? 'Cả ngày' : live && end != null ? 'Đang diễn ra - còn ${Fmt.duration(end!.difference(n).inMinutes.clamp(1, 1440))}' : Fmt.range(start, end);
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        width: 44,
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(allDay ? '' : Fmt.time(start), style: TextStyle(fontSize: LimaType.caption, fontWeight: live ? FontWeight.w800 : FontWeight.w600, color: live ? p.primary : p.muted)),
        ),
      ),
      const SizedBox(width: LimaSpace.m),
      Expanded(
        child: Opacity(
          opacity: skipped ? .55 : 1,
          child: Material(
            color: c.bg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(LimaRadius.block),
              side: live ? BorderSide(color: p.primary, width: 2) : BorderSide.none,
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(LimaRadius.block),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: IntrinsicHeight(
                  child: Row(children: [
                    Container(width: 6, decoration: BoxDecoration(color: c.bar, borderRadius: BorderRadius.circular(3))),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        Text(title,
                            style: TextStyle(
                              fontSize: LimaType.cardTitleSmall,
                              fontWeight: FontWeight.w700,
                              color: c.ink,
                              decoration: done || skipped ? TextDecoration.lineThrough : null,
                            )),
                        const SizedBox(height: 2),
                        Text(second, style: TextStyle(fontSize: LimaType.caption, color: c.sub)),
                        if (detail != null && detail!.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(detail!, style: TextStyle(fontSize: LimaType.caption, color: c.sub)),
                        ],
                      ]),
                    ),
                    if (done)
                      Container(width: 28, height: 28, decoration: BoxDecoration(color: c.bar, shape: BoxShape.circle), child: const Icon(Symbols.check_rounded, size: 16, color: Colors.white))
                    else if (onDone != null && !skipped)
                      Tooltip(
                        message: 'Đánh dấu xong',
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: onDone,
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: c.bar, width: 2)),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// Free slot row in the full-day view: tappable "Thêm vào đây".
class FreeSlot extends StatelessWidget {
  const FreeSlot({super.key, required this.start, required this.end, required this.minutes, this.onAdd});
  final String start;
  final String end;
  final int minutes;
  final VoidCallback? onAdd;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Row(children: [
      SizedBox(width: 44, child: Text(start, style: TextStyle(fontSize: LimaType.caption, color: p.muted))),
      const SizedBox(width: LimaSpace.m),
      Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(LimaRadius.block),
          onTap: onAdd,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(LimaRadius.block), border: Border.all(color: p.border, width: 1.5)),
            child: Row(children: [
              Icon(Symbols.add_rounded, size: 18, color: p.primary),
              const SizedBox(width: LimaSpace.s),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Thêm vào đây', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.primary)),
                  Text('$start - $end', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                  Text('Trống ${Fmt.duration(minutes)}', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                ]),
              ),
            ]),
          ),
        ),
      ),
    ]);
  }
}

/// Habit progress ring (sunrise stroke, animated).
class HabitRing extends StatelessWidget {
  const HabitRing({super.key, required this.value, required this.target, this.size = 96, this.onWhite = false});
  final int value;
  final int target;
  final double size;
  final bool onWhite;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final f = target <= 0 ? 0.0 : (value / target).clamp(0.0, 1.0);
    return Semantics(
      label: Fmt.ratio(value, target),
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: f),
        duration: LimaMotion.slow,
        curve: LimaMotion.curve,
        builder: (_, v, _) => CustomPaint(
          size: Size.square(size),
          painter: _RingPainter(v, onWhite ? Colors.white.withValues(alpha: .28) : p.primarySoft, onWhite),
          child: SizedBox.square(
            dimension: size,
            child: Center(
              child: Text(Fmt.ratio(value, target),
                  style: TextStyle(fontSize: size * .21, fontWeight: FontWeight.w800, color: onWhite ? Colors.white : p.ink)),
            ),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.f, this.track, this.white);
  final double f;
  final Color track;
  final bool white;
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * .12;
    final r = Rect.fromLTWH(stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);
    canvas.drawArc(r, 0, math.pi * 2, false, Paint()..style = PaintingStyle.stroke..strokeWidth = stroke..color = track);
    if (f <= 0) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    if (white) {
      paint.color = Colors.white;
    } else {
      paint.shader = LimaGradients.ring.createShader(r);
    }
    canvas.drawArc(r, -math.pi / 2, math.pi * 2 * f, false, paint);
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) => old.f != f || old.track != track;
}

/// "Nhập tin nhắn cho Bơ" bar with mic and send.
class QuickLogBar extends StatefulWidget {
  const QuickLogBar({super.key, required this.onSend, this.onMic, this.busy = false});
  final Future<void> Function(String text) onSend;
  final VoidCallback? onMic;
  final bool busy;
  static const placeholder = 'Nhập tin nhắn cho Bơ';
  @override
  State<QuickLogBar> createState() => _QuickLogBarState();
}

class _QuickLogBarState extends State<QuickLogBar> {
  final _c = TextEditingController();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final t = _c.text.trim();
    if (t.isEmpty || widget.busy) return;
    await widget.onSend(t);
    _c.clear();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Container(
      height: 56,
      padding: const EdgeInsets.only(left: 18, right: 6),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(LimaRadius.pill),
        border: Border.all(color: p.border, width: 1.5),
        boxShadow: LimaShadow.raised(p),
      ),
      child: Row(children: [
        Expanded(
          child: TextField(
            controller: _c,
            onSubmitted: (_) => _send(),
            textInputAction: TextInputAction.send,
            style: TextStyle(fontSize: LimaType.body, color: p.ink),
            decoration: InputDecoration(border: InputBorder.none, hintText: QuickLogBar.placeholder, hintStyle: TextStyle(color: p.muted, fontSize: LimaType.body), isDense: true),
          ),
        ),
        if (widget.onMic != null)
          _Round(icon: Symbols.mic_rounded, label: 'Nói', onTap: widget.onMic, color: p.primarySoft, iconColor: p.primaryInk),
        const SizedBox(width: 6),
        _Round(
          icon: Symbols.arrow_forward_rounded,
          label: 'Gửi',
          onTap: _send,
          gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFFFF7A6B), Color(0xFF9B5CFF)]),
          iconColor: Colors.white,
          busy: widget.busy,
        ),
      ]),
    );
  }
}

class _Round extends StatelessWidget {
  const _Round({required this.icon, required this.label, this.onTap, this.color, this.gradient, required this.iconColor, this.busy = false});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final Gradient? gradient;
  final Color iconColor;
  final bool busy;
  @override
  Widget build(BuildContext context) => Tooltip(
        message: label,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(shape: BoxShape.circle, color: color, gradient: gradient),
            child: busy
                ? Padding(padding: const EdgeInsets.all(12), child: CircularProgressIndicator(strokeWidth: 2, color: iconColor))
                : Center(child: LimaGlyph(icon, size: 20, color: iconColor, semanticLabel: label, duotone: false)),
          ),
        ),
      );
}

/// Stat card: label line, value line, change line (always words, not only colour).
class StatCard extends StatelessWidget {
  const StatCard({super.key, required this.label, required this.value, this.change, this.up, this.colors});
  final String label;
  final String value;
  final String? change;
  final bool? up;
  final ActivityColors? colors;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: colors?.bg ?? p.primarySoft, borderRadius: BorderRadius.circular(LimaRadius.tile)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w700, color: colors?.ink ?? p.primaryInk)),
        const SizedBox(height: 2),
        Text(value, style: TextStyle(fontSize: LimaType.metric, fontWeight: FontWeight.w800, color: p.ink)),
        if (change != null) Text(change!, style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w600, color: up == false ? p.down : p.up)),
      ]),
    );
  }
}

/// Suggestion / insight item: its own small card, icon tile + title line + detail line.
class SuggestionCard extends StatelessWidget {
  const SuggestionCard({super.key, required this.icon, required this.title, this.detail, this.colors, this.onTap, this.trailing});
  final IconData icon;
  final String title;
  final String? detail;
  final ActivityColors? colors;
  final VoidCallback? onTap;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return LimaCard(
      padding: const EdgeInsets.symmetric(horizontal: LimaSpace.l, vertical: 14),
      onTap: onTap,
      child: Row(children: [
        LimaIconTile(icon: icon, colors: colors, sunrise: colors == null),
        const SizedBox(width: LimaSpace.m),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
            if (detail != null) ...[const SizedBox(height: 2), Text(detail!, style: TextStyle(fontSize: LimaType.caption, color: p.muted))],
          ]),
        ),
        ?trailing,
      ]),
    );
  }
}

/// Bottom navigation (LiMa nav icons, filled when active) with the raised sunrise Bơ button in the middle.
class LimaBottomNav extends StatelessWidget {
  const LimaBottomNav({super.key, required this.index, required this.onTap, required this.onAssistant});
  final int index;
  final ValueChanged<int> onTap;
  final VoidCallback onAssistant;
  static const items = [
    (LimaIcons.navToday, LimaIcons.navTodayActive, 'Hôm nay'),
    (LimaIcons.navCalendar, LimaIcons.navCalendarActive, 'Lịch'),
    (LimaIcons.navHabits, LimaIcons.navHabitsActive, 'Thói quen'),
    (LimaIcons.navReview, LimaIcons.navReviewActive, 'Tổng kết'),
  ];
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    Widget item(int i) {
      final sel = i == index;
      final (icon, active, label) = items[i];
      return Expanded(
        child: InkWell(
          onTap: () => onTap(i),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            AnimatedSwitcher(
              duration: MediaQuery.maybeDisableAnimationsOf(context) ?? false ? Duration.zero : LimaMotion.fast,
              child: LimaIcon(sel ? active : icon, key: ValueKey('nav-$i-$sel'), size: 24, color: sel ? p.primary : p.muted, knockColor: p.surface),
            ),
            const SizedBox(height: 2),
            Text(label, maxLines: 1, style: TextStyle(fontSize: LimaType.label, fontWeight: sel ? FontWeight.w700 : FontWeight.w600, color: sel ? p.primary : p.muted)),
          ]),
        ),
      );
    }

    return Container(
      height: 72,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(LimaRadius.nav), border: Border.all(color: p.border), boxShadow: LimaShadow.raised(p)),
      child: Row(children: [
        item(0),
        item(1),
        SizedBox(
          width: 72,
          child: Transform.translate(
            offset: const Offset(0, -18),
            child: Center(
              child: Tooltip(
                message: 'Bơ',
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: onAssistant,
                  child: Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(gradient: LimaGradients.sunrise, borderRadius: BorderRadius.circular(20), boxShadow: LimaShadow.assistantButton),
                    alignment: Alignment.center,
                    child: const LimaIcon(LimaIcons.sparkle, color: Colors.white, size: 26, duotone: false, semanticLabel: 'Bơ'),
                  ),
                ),
              ),
            ),
          ),
        ),
        item(2),
        item(3),
      ]),
    );
  }
}

class ChatBubble extends StatelessWidget {
  const ChatBubble({super.key, required this.text, required this.mine});
  final String text;
  final bool mine;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * .78),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: mine ? p.primary : p.surface,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(18),
            topRight: const Radius.circular(18),
            bottomLeft: Radius.circular(mine ? 18 : 6),
            bottomRight: Radius.circular(mine ? 6 : 18),
          ),
          boxShadow: mine ? null : LimaShadow.card(p),
        ),
        child: Text(text, style: TextStyle(fontSize: LimaType.body, height: 1.45, color: mine ? Colors.white : p.ink)),
      ),
    );
  }
}
