import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/bo/bo_assist.dart';
import '../../core/life_native.dart';
import '../../core/providers.dart';
import '../../integrations/lunar.dart';
import '../../core/reminders.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_page.dart';
import '../../ui/lima_schedule.dart';
import '../today/integration_cards.dart';
import 'widget_sync.dart';

/// "Widget màn hình chính": what exists, how to add, privacy toggle.
class WidgetsPage extends ConsumerStatefulWidget {
  const WidgetsPage({super.key});
  @override
  ConsumerState<WidgetsPage> createState() => _WidgetsPageState();
}

class _WidgetsPageState extends ConsumerState<WidgetsPage> {
  bool _private = false;
  late final WidgetSync _sync = WidgetSync(ref.read(limaApiProvider), ref.read(lifeNativeProvider));

  @override
  void initState() {
    super.initState();
    _sync.private().then((v) => mounted ? setState(() => _private = v) : null);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    Widget item(IconData i, String t, String d) =>
        Padding(padding: const EdgeInsets.only(bottom: LimaSpace.s), child: SuggestionCard(icon: i, title: t, detail: d));
    return LimaSubPage(title: 'Widget màn hình chính', children: [
      LimaToggleRow(
        icon: Symbols.visibility_off_rounded,
        title: 'Ẩn chi tiết trên widget',
        detail: 'Widget chỉ hiện giờ và tiến độ\nKhông hiện tên việc, tên thói quen',
        value: _private,
        onChanged: (v) async {
          await _sync.setPrivate(v);
          setState(() => _private = v);
          try {
            await _sync.push(await ref.read(dayProvider(todayIso()).future));
          } catch (_) {} // offline: the next day load pushes the masked payload
          if (context.mounted) LimaToast.show(context, v ? 'Đã ẩn chi tiết trên widget' : 'Widget hiện đầy đủ');
        },
      ),
      const SizedBox(height: LimaSpace.l),
      const LimaSectionHeader(title: 'Các widget', info: 'Giữ lâu trên màn hình chính, chọn Tiện ích, tìm LiMa.'),
      const SizedBox(height: LimaSpace.s),
      item(Symbols.skip_next_rounded, 'Tiếp theo', 'Việc sắp tới\nChạm Xong hoặc Dời 15 phút'),
      item(Symbols.donut_large_rounded, 'Hôm nay', 'Vòng tiến độ và 3 việc sắp tới'),
      item(Symbols.check_circle_rounded, 'Thói quen', 'Chạm dấu cộng để đánh dấu'),
      item(Symbols.edit_note_rounded, 'Ghi nhanh', 'Gõ hoặc nói, dùng được khi mất mạng'),
      item(Symbols.mood_rounded, 'Tâm trạng', 'Một chạm, chỉ lưu mức tâm trạng'),
      item(Symbols.pin_drop_rounded, 'Check-in', 'Một chạm để check-in nơi bạn đang ở'),
      item(Symbols.sentiment_satisfied_rounded, 'Bơ', 'Bơ trò chuyện với bạn mỗi ngày\nCả chi tiêu bên MoMa và lịch bên LiMa'),
      const SizedBox(height: LimaSpace.m),
      SuggestionCard(icon: Symbols.pin_drop_rounded, title: 'Ô Cài đặt nhanh Check-in', detail: 'Kéo thanh thông báo, chạm Sửa, kéo ô Check-in vào'),
      const SizedBox(height: LimaSpace.m),
      SuggestionCard(icon: Symbols.bubble_chart_rounded, title: 'Bơ nổi trên màn hình', detail: 'Tắt sẵn\nBật trong Cài đặt Bơ', onTap: () => context.push('/settings/bo')),
      const SizedBox(height: LimaSpace.m),
      Text('Chạm trên widget được lưu ngay trên máy và gửi khi có mạng, kể cả khi chưa mở LiMa.', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
    ]);
  }
}

/// "Ngày giỗ, sinh nhật âm lịch": kept on the phone; reminders the evening before and that morning.
class LunarDaysPage extends ConsumerStatefulWidget {
  const LunarDaysPage({super.key});
  @override
  ConsumerState<LunarDaysPage> createState() => _LunarDaysPageState();
}

class _LunarDaysPageState extends ConsumerState<LunarDaysPage> {
  late final LunarLocal _local = LunarLocal(ref.read(limaApiProvider).store);
  List<LunarAnniversary> _items = const [];

  @override
  void initState() {
    super.initState();
    _local.load().then((v) => mounted ? setState(() => _items = v) : null);
  }

  Future<void> _save(List<LunarAnniversary> l) async {
    await _local.save(l);
    setState(() => _items = l);
    await LimaReminders.setExtras('lunar', lunarReminders(DateTime.now(), personal: l));
  }

  Future<void> _add() async {
    final a = await showLimaSheet<LunarAnniversary>(context, title: 'Thêm ngày âm lịch', child: const LunarDayForm());
    if (a == null) return;
    await _save([..._items, a]);
  }

  @override
  Widget build(BuildContext context) {
    return LimaSubPage(title: 'Ngày âm lịch của bạn', actionIcon: Symbols.add_rounded, actionLabel: 'Thêm', action: _add, children: [
      if (_items.isEmpty) const LimaEmpty(icon: Symbols.dark_mode_rounded, title: 'Chưa có ngày giỗ hay sinh nhật âm lịch'),
      for (final (i, a) in _items.indexed) ...[
        SuggestionCard(
          icon: Symbols.dark_mode_rounded,
          title: a.name,
          detail: 'Ngày ${a.day} tháng ${a.month} âm lịch',
          trailing: IconButton(tooltip: 'Xóa', icon: const Icon(Symbols.delete_rounded), onPressed: () => _save([..._items]..removeAt(i))),
        ),
        const SizedBox(height: LimaSpace.s),
      ],
    ]);
  }
}

/// Name, lunar day and lunar month. "Bơ điền giúp" reads them from one sentence with rules on the phone only (the
/// lunar days never leave the phone).
class LunarDayForm extends StatefulWidget {
  const LunarDayForm({super.key});
  @override
  State<LunarDayForm> createState() => _LunarDayFormState();
}

class _LunarDayFormState extends State<LunarDayForm> {
  final _name = TextEditingController();
  final _marks = BoMarks();
  int? _day, _month;
  String? _err;

  @override
  void dispose() {
    _name.dispose();
    _marks.dispose();
    super.dispose();
  }

  void _fill(BoFill r, BoForm _) {
    setState(() {
      if (r.get<String>('name') case final n?) _name.text = n;
      _day = r.get<int>('lunar_day') ?? _day;
      _month = r.get<int>('lunar_month') ?? _month;
      _err = null;
    });
    boMarkFrom(_marks, r, 'name');
    boMarkFrom(_marks, r, 'lunar_day', markAs: 'day');
    boMarkFrom(_marks, r, 'lunar_month', markAs: 'month');
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      BoSentenceBar(form: BoForm.lunar, allowAi: false, example: 'giỗ ông nội 15/7 âm', onFill: _fill, context: () async => BoContext(today: DateTime.now())),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'name',
        child: LimaTextField(key: const ValueKey('lunar-name'), label: 'Tên', placeholder: LimaTextField.nhap('tên ngày'), controller: _name, error: _err, onChanged: (_) => _marks.clear('name')),
      ),
      BoChips(
        items: const [BoAlt('Giỗ', 'name:Giỗ'), BoAlt('Sinh nhật âm', 'name:Sinh nhật'), BoAlt('Rằm', 'day:15'), BoAlt('Mùng 1', 'day:1')],
        onPick: (v) => setState(() {
          final (k, x) = ('$v'.split(':').first, '$v'.split(':').last);
          if (k == 'name') {
            _name.text = _name.text.trim().isEmpty ? x : '$x ${_name.text.trim()}';
            _marks.clear('name');
          } else {
            _day = int.parse(x);
            _marks.clear('day');
          }
        }),
      ),
      const SizedBox(height: LimaSpace.m),
      BoField(
        marks: _marks,
        field: 'day',
        child: LimaSelect<int>(
          label: 'Ngày âm lịch',
          placeholder: LimaSelect.chon('ngày'),
          options: {for (var i = 1; i <= 30; i++) i: 'Ngày $i'},
          value: _day,
          onChanged: (v) => setState(() {
            _day = v;
            _marks.clear('day');
          }),
        ),
      ),
      const SizedBox(height: LimaSpace.m),
      BoField(
        marks: _marks,
        field: 'month',
        child: LimaSelect<int>(
          label: 'Tháng âm lịch',
          placeholder: LimaSelect.chon('tháng'),
          options: {for (var i = 1; i <= 12; i++) i: 'Tháng $i'},
          value: _month,
          onChanged: (v) => setState(() {
            _month = v;
            _marks.clear('month');
          }),
        ),
      ),
      const SizedBox(height: LimaSpace.xl),
      LimaButton(
        label: 'Lưu',
        onPressed: () {
          final n = _name.text.trim();
          if (n.isEmpty || _day == null || _month == null) return setState(() => _err = 'Bạn chưa nhập đủ tên, ngày, tháng');
          Navigator.pop(context, LunarAnniversary(name: n.length > 60 ? n.substring(0, 60) : n, day: _day!, month: _month!));
        },
      ),
    ]);
  }
}
