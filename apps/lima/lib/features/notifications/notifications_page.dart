import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/bo/bo_assist.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../core/reminders.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_page.dart';
import '../../ui/lima_settings.dart';
import '../../ui/lima_time_field.dart';
import 'notices.dart';

/// "Hôm nay" / "Hôm qua" / "Thứ Hai, 30/11/2026".
String inboxDayLabel(DateTime d, DateTime now) {
  final day = DateTime(d.year, d.month, d.day), today = DateTime(now.year, now.month, now.day);
  if (day == today) return 'Hôm nay';
  if (day == today.subtract(const Duration(days: 1))) return 'Hôm qua';
  return '${Fmt.weekdays[d.weekday - 1]}, ${Fmt.date(d)}';
}

/// "Thông báo": everything LiMa showed on this phone, grouped by day, with a filter per type, mark all read, swipe
/// to delete; a tap opens where the reminder points.
class NotificationsPage extends ConsumerStatefulWidget {
  const NotificationsPage({super.key, this.now});
  final DateTime? now;
  @override
  ConsumerState<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends ConsumerState<NotificationsPage> {
  NoticeType? _filter;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final now = widget.now ?? DateTime.now();
    final async = ref.watch(inboxProvider);
    final all = async.value ?? const <InboxEntry>[];
    final types = {for (final e in all) e.type}.toList()..sort((a, b) => a.index.compareTo(b.index));
    final shown = _filter == null ? all : all.where((e) => e.type == _filter).toList();
    final unread = all.any((e) => !e.read);
    final groups = <String, List<InboxEntry>>{};
    for (final e in shown) {
      (groups[inboxDayLabel(e.at, now)] ??= []).add(e);
    }
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: Column(
            children: [
              LimaHeader(
                title: 'Thông báo',
                actionIcon: Symbols.done_all_rounded,
                actionLabel: 'Đánh dấu đã đọc tất cả',
                action: unread
                    ? () async {
                        await ref.read(inboxProvider.notifier).markAllRead();
                        if (context.mounted) LimaToast.show(context, 'Đã đánh dấu đã đọc');
                      }
                    : null,
                extra: LimaSquareButton(icon: Symbols.tune_rounded, label: 'Cài đặt thông báo', onTap: () => context.push('/settings/notifications')),
              ),
              if (types.length > 1)
                SizedBox(
                  height: 48,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: LimaSpace.screen, vertical: LimaSpace.xs),
                    child: Row(
                      children: [
                        LimaChip(label: 'Tất cả', selected: _filter == null, onTap: () => setState(() => _filter = null)),
                        for (final t in types) ...[
                          const SizedBox(width: LimaSpace.s),
                          LimaChip(label: t.label, icon: t.icon, selected: _filter == t, onTap: () => setState(() => _filter = _filter == t ? null : t)),
                        ],
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: async.isLoading && all.isEmpty
                    ? const Center(child: CircularProgressIndicator())
                    : shown.isEmpty
                    ? const Center(
                        child: LimaEmpty(
                          art: LimaIllustrationKind.noNotifications,
                          title: 'Chưa có thông báo',
                          detail: 'Lời nhắc LiMa đã hiện trên máy sẽ nằm ở đây',
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: () => ref.read(inboxProvider.notifier).refresh(),
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, LimaSpace.xxl),
                          children: [
                            for (final g in groups.entries) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(LimaSpace.xs, LimaSpace.m, 0, LimaSpace.s),
                                child: Text(
                                  g.key,
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.muted),
                                ),
                              ),
                              for (final e in g.value) _InboxTile(entry: e),
                            ],
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InboxTile extends ConsumerWidget {
  const _InboxTile({required this.entry});
  final InboxEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    return Padding(
      padding: const EdgeInsets.only(bottom: LimaSpace.s),
      child: Dismissible(
        key: ValueKey('inbox-${entry.key}'),
        direction: DismissDirection.endToStart,
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: LimaSpace.xl),
          decoration: BoxDecoration(color: p.danger, borderRadius: BorderRadius.circular(LimaRadius.card)),
          child: const Icon(Symbols.delete_rounded, color: Colors.white),
        ),
        onDismissed: (_) {
          ref.read(inboxProvider.notifier).remove(entry.key);
          LimaToast.show(context, 'Đã xóa thông báo');
        },
        child: LimaCard(
          color: entry.read ? null : p.primarySoft,
          padding: const EdgeInsets.all(LimaSpace.l),
          onTap: () async {
            await ref.read(inboxProvider.notifier).open(entry);
            if (context.mounted) context.push(entry.route);
          },
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LimaIconTile(icon: entry.type.icon, size: 40),
              const SizedBox(width: LimaSpace.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w800, color: p.ink),
                    ),
                    if (entry.body.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        entry.body,
                        style: TextStyle(fontSize: LimaType.caption, color: p.muted, height: 1.4),
                      ),
                    ],
                    const SizedBox(height: LimaSpace.xs),
                    Text(
                      Fmt.time(entry.at),
                      style: TextStyle(fontSize: LimaType.caption, color: p.muted, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
              if (!entry.read)
                Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(top: 6),
                  decoration: BoxDecoration(color: p.primary, shape: BoxShape.circle),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Cài đặt > Thông báo: on/off per type, quiet hours, daily cap of optional nudges (shared with the server's cap),
/// and the time settings of the schedule reminders (lead time, morning brief, evening check-in).
class NotificationSettingsPage extends ConsumerStatefulWidget {
  const NotificationSettingsPage({super.key});
  @override
  ConsumerState<NotificationSettingsPage> createState() => _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends ConsumerState<NotificationSettingsPage> {
  NoticePrefs? _p;
  int? _lead;
  String? _brief;
  String? _checkin;
  bool _serverCap = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final store = ref.read(noticeStoreProvider);
    var prefs = await store.prefs();
    final api = ref.read(limaApiProvider);
    final cap = await loadServerCap(api);
    if (cap != null) {
      prefs = prefs.copyWith(dailyCap: cap);
      _serverCap = true;
    }
    Map? s;
    try {
      s = await api.get('/life/settings') as Map?;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _p = prefs;
      _lead = (s?['lead_min'] as num?)?.toInt();
      _brief = s?['brief_time'] as String?;
      _checkin = s?['checkin_time'] as String?;
    });
  }

  Future<void> _save(NoticePrefs p) async {
    setState(() => _p = p);
    await ref.read(noticeStoreProvider).savePrefs(p);
    await LimaReminders.reapply();
  }

  Future<void> _setting(Map<String, Object?> body) async {
    try {
      await ref.read(limaApiProvider).post('/life/settings', body);
      ref.invalidate(dayProvider);
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    }
  }

  Future<void> _cap(int v) async {
    await _save(_p!.copyWith(dailyCap: v));
    try {
      await saveServerCap(ref.read(limaApiProvider), v);
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.offline ? 'Đã lưu trên máy, chưa đồng bộ vì không có mạng' : e.message, tone: LimaTone.danger);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    if (p == null) {
      return const LimaSubPage(
        title: 'Thông báo',
        children: [
          Padding(
            padding: EdgeInsets.all(LimaSpace.xl),
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      );
    }
    final quietErr = p.quietStart == p.quietEnd ? 'Giờ bắt đầu và kết thúc cần khác nhau' : null;
    return LimaSubPage(
      title: 'Thông báo',
      subtitle: 'Riêng cho LiMa',
      children: [
        LimaSettingsGroup(
          label: 'Loại nhắc',
          children: [
            for (final t in NoticeType.values.where((t) => t != NoticeType.replies))
              LimaSettingsToggle(
                key: ValueKey('notice-${t.name}'),
                icon: t.icon,
                title: t.label,
                subtitle: t.detail,
                value: p.enabled(t),
                onChanged: (v) => _save(p.copyWith(off: v ? ({...p.off}..remove(t)) : {...p.off, t})),
              ),
            LimaSettingsItem(
              icon: NoticeType.replies.icon,
              title: NoticeType.replies.label,
              subtitle: 'Bật hoặc tắt trong Kết nối',
              onTap: () => context.push('/integrations'),
            ),
          ],
        ),
        LimaSettingsGroup(
          label: 'Giờ yên tĩnh',
          children: [
            LimaSettingsToggle(
              icon: Symbols.bedtime_rounded,
              title: 'Không nhắc trong giờ yên tĩnh',
              subtitle: '${p.quietStart} - ${p.quietEnd}',
              value: p.quietOn,
              onChanged: (v) => _save(p.copyWith(quietOn: v)),
            ),
          ],
        ),
        if (p.quietOn) ...[
          const SizedBox(height: LimaSpace.m),
          Row(
            children: [
              Expanded(
                child: LimaTimeField(
                  label: 'Bắt đầu',
                  value: p.quietStart,
                  step: 1,
                  error: quietErr,
                  onChanged: (v) => _save(p.copyWith(quietStart: v)),
                ),
              ),
              const SizedBox(width: LimaSpace.m),
              Expanded(
                child: LimaTimeField(
                  label: 'Kết thúc',
                  value: p.quietEnd,
                  step: 1,
                  onChanged: (v) => _save(p.copyWith(quietEnd: v)),
                ),
              ),
            ],
          ),
          BoChips(
            items: const [BoAlt('22:00 đến 07:00', ('22:00', '07:00')), BoAlt('23:00 đến 06:30', ('23:00', '06:30'))],
            selected: (p.quietStart, p.quietEnd),
            onPick: (v) {
              final (a, b) = v as (String, String);
              _save(p.copyWith(quietStart: a, quietEnd: b));
            },
          ),
        ],
        const SizedBox(height: LimaSpace.l),
        LimaSelect<int>(
          label: 'Số lời nhắc phụ tối đa mỗi ngày',
          placeholder: LimaSelect.chon('số lời nhắc'),
          options: {
            for (final n in const [0, 3, 6, 10, 15, 30]) n: n == 0 ? 'Không nhắc' : '$n lời nhắc',
          },
          value: p.dailyCap,
          onChanged: _cap,
        ),
        const SizedBox(height: LimaSpace.xs),
        Row(
          children: [
            LimaInfo(
              message: _serverCap
                  ? 'Áp dụng cho thói quen, nhìn lại, thời tiết, âm lịch.\nCùng giới hạn với thông báo từ máy chủ của MoMa.'
                  : 'Áp dụng cho thói quen, nhìn lại, thời tiết, âm lịch.',
            ),
            const SizedBox(width: LimaSpace.xs),
            Expanded(
              child: Text('Lịch trình và bữa ăn luôn được nhắc', style: TextStyle(fontSize: LimaType.caption, color: context.lima.muted)),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(LimaSpace.xs, LimaSpace.xl, 0, LimaSpace.s),
          child: Text(
            'Thời gian nhắc',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: context.lima.muted),
          ),
        ),
        LimaSelect<int>(
          label: 'Nhắc trước mỗi việc',
          placeholder: LimaSelect.chon('thời gian nhắc'),
          options: const {0: 'Đúng giờ', 5: '5 phút', 10: '10 phút', 15: '15 phút', 30: '30 phút'},
          value: _lead,
          onChanged: (v) {
            setState(() => _lead = v);
            _setting({'lead_min': v});
          },
        ),
        BoChips(
          items: boMinuteChips(const [5, 10, 15, 30]),
          selected: _lead,
          onPick: (v) {
            setState(() => _lead = v as int);
            _setting({'lead_min': v});
          },
        ),
        const SizedBox(height: LimaSpace.l),
        LimaTimeField(
          label: 'Bản tin sáng',
          info: 'Chưa chọn thì LiMa nhắc 15 phút sau giờ thức dậy.',
          value: _brief,
          onChanged: (v) {
            setState(() => _brief = v);
            _setting({'brief_time': v});
          },
        ),
        const SizedBox(height: LimaSpace.l),
        LimaTimeField(
          label: 'Nhìn lại buổi tối',
          value: _checkin,
          onChanged: (v) {
            setState(() => _checkin = v);
            _setting({'checkin_time': v});
          },
        ),
      ],
    );
  }
}
