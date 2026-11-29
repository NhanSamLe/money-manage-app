import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../app/theme/lima_tokens.dart';
import 'lima_basics.dart';

/// "HH:mm" helpers (24 h, always two digits: 07:30).
String hhmm(int minutes) {
  final m = ((minutes % 1440) + 1440) % 1440;
  return '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
}

int? minutesOf(String? v) {
  final m = RegExp(r'^(\d{2}):(\d{2})$').firstMatch(v ?? '');
  if (m == null) return null;
  final h = int.parse(m.group(1)!), mi = int.parse(m.group(2)!);
  if (h > 23 || mi > 59) return null;
  return h * 60 + mi;
}

/// Time picker field: label above, placeholder "Chọn giờ" (no example value), opens LiMa's own wheel sheet.
class LimaTimeField extends StatelessWidget {
  const LimaTimeField({super.key, required this.label, required this.value, required this.onChanged, this.placeholder = 'Chọn giờ', this.error, this.info, this.step = 5});
  final String label;

  /// "HH:mm" or null.
  final String? value;
  final ValueChanged<String> onChanged;
  final String placeholder;
  final String? error;
  final String? info;

  /// Minute step on the wheel.
  final int step;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Flexible(child: Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink))),
        if (info != null) ...[const SizedBox(width: 6), LimaInfo(message: info!)],
      ]),
      const SizedBox(height: LimaSpace.s),
      Semantics(
        button: true,
        label: label,
        child: InkWell(
          borderRadius: BorderRadius.circular(LimaRadius.input),
          onTap: () async {
            final v = await showLimaTimeSheet(context, title: label, initial: value, step: step);
            if (v != null) onChanged(v);
          },
          child: Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: LimaSpace.l),
            decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(LimaRadius.input), border: Border.all(color: error != null ? p.danger : p.border, width: 1.5)),
            child: Row(children: [
              Expanded(child: Text(value ?? placeholder, maxLines: 1, style: TextStyle(fontSize: LimaType.body, color: value == null ? p.muted : p.ink))),
              Icon(Symbols.schedule_rounded, color: p.muted, size: 20),
            ]),
          ),
        ),
      ),
      if (error != null) ...[const SizedBox(height: 6), Text(error!, style: TextStyle(color: p.danger, fontSize: LimaType.caption))],
    ]);
  }
}

/// Hour and minute wheels in a bottom sheet. Returns "HH:mm" or null when dismissed.
Future<String?> showLimaTimeSheet(BuildContext context, {required String title, String? initial, int step = 5}) {
  final p = context.lima;
  final start = minutesOf(initial) ?? 7 * 60 + 30;
  var h = start ~/ 60;
  var mIndex = (start % 60) ~/ step;
  final minutes = [for (var m = 0; m < 60; m += step) m];
  if (mIndex >= minutes.length) mIndex = minutes.length - 1;
  Widget wheel(int count, int initialItem, String Function(int) label, ValueChanged<int> onSel) => SizedBox(
        width: 88,
        height: 180,
        child: ListWheelScrollView.useDelegate(
          controller: FixedExtentScrollController(initialItem: initialItem),
          itemExtent: 44,
          physics: const FixedExtentScrollPhysics(),
          diameterRatio: 1.6,
          onSelectedItemChanged: onSel,
          childDelegate: ListWheelChildBuilderDelegate(
            childCount: count,
            builder: (_, i) => Center(child: Text(label(i), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: p.ink))),
          ),
        ),
      );
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: p.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(LimaRadius.card))),
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.m, LimaSpace.screen, LimaSpace.l),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: p.border, borderRadius: BorderRadius.circular(2)))),
          const SizedBox(height: LimaSpace.m),
          Text(title, style: TextStyle(fontSize: LimaType.subTitle, fontWeight: FontWeight.w800, color: p.ink)),
          const SizedBox(height: LimaSpace.s),
          Stack(alignment: Alignment.center, children: [
            Container(height: 44, decoration: BoxDecoration(color: p.primarySoft, borderRadius: BorderRadius.circular(LimaRadius.m))),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              wheel(24, h, (i) => i.toString().padLeft(2, '0'), (i) => h = i),
              Text(':', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: p.ink)),
              wheel(minutes.length, mIndex, (i) => minutes[i].toString().padLeft(2, '0'), (i) => mIndex = i),
            ]),
          ]),
          const SizedBox(height: LimaSpace.l),
          LimaButton(key: const ValueKey('time-sheet-done'), label: 'Xong', onPressed: () => Navigator.pop(c, hhmm(h * 60 + minutes[mIndex]))),
        ]),
      ),
    ),
  );
}
