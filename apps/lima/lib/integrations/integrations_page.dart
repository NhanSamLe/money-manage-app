import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../app/theme/lima_tokens.dart';
import '../core/api.dart';
import '../core/format.dart';
import '../core/providers.dart';
import '../features/places/places_pages.dart' show AutoPlacesRow;
import '../ui/lima_basics.dart';
import '../ui/lima_offline.dart';
import '../ui/lima_feedback.dart';
import '../ui/lima_inputs.dart';
import 'integrations_api.dart';
import 'integrations_service.dart';
import 'lunar.dart';
import 'mail_digest.dart';
import 'native_bridge.dart';
import 'notices.dart';
import 'reply_suggest.dart';
import 'reply_tracker.dart';
import 'timetable_ocr.dart';
import '../features/today/integration_cards.dart' show recentTransferTo;

/// Mounted by the LiMa app (Cài đặt → Kết nối). Tests override with a fake native bridge.
final integrationsNativeProvider = Provider<IntegrationsNative>((ref) => const ChannelNative());
final integrationsServiceProvider = Provider<IntegrationsService>((ref) {
  final api = ref.watch(limaApiProvider);
  return IntegrationsService(api: IntegrationsApi(api), native: ref.watch(integrationsNativeProvider), local: IntegrationsLocal(api.store));
});

const consentText = 'Khi bạn mở một cuộc trò chuyện để xem gợi ý, LiMa gửi vài tin nhắn gần nhất của cuộc trò chuyện đó tới AI '
    'chỉ để soạn 3 câu trả lời. Nội dung không được lưu, không ghi nhật ký. Không áp dụng cho nhóm, nhóm công việc, '
    'tin nhắn có mã OTP, ngân hàng hoặc bảo mật. LiMa không bao giờ tự gửi: chỉ gửi khi bạn chạm vào câu trả lời.';

/// "Kết nối": every integration is OFF until the owner turns it on; each permission is asked only then, after a
/// short rationale; turning a toggle off deletes that feature's data (on the phone and on the server).
class IntegrationsPage extends ConsumerStatefulWidget {
  const IntegrationsPage({super.key});
  @override
  ConsumerState<IntegrationsPage> createState() => _IntegrationsPageState();
}

class _IntegrationsPageState extends ConsumerState<IntegrationsPage> {
  IntSettings? _s;
  Object? _error;
  bool _busy = false;
  final _ical = TextEditingController();
  final _gmail = TextEditingController();
  final _workGroup = TextEditingController();
  Set<String> _workGroups = {};
  int _delay = 180;

  IntegrationsService get _svc => ref.read(integrationsServiceProvider);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _ical.dispose();
    _gmail.dispose();
    _workGroup.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final s = await _svc.load();
      final wg = await _svc.local.workGroups();
      final d = await _svc.local.delayMinutes();
      if (!mounted) return;
      setState(() {
        _s = s;
        _workGroups = wg;
        _delay = d;
        _gmail.text = '${s.config[IntKind.receipts]?['forward_from'] ?? ''}';
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _run(Future<void> Function() f, {String? done}) async {
    setState(() => _busy = true);
    try {
      await f();
      await _load();
      if (mounted && done != null) LimaToast.show(context, done);
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Completes when the owner comes back from a system settings screen (or after 2 minutes).
  Future<void> _resumed() {
    final done = Completer<void>();
    late final AppLifecycleListener l;
    l = AppLifecycleListener(onResume: () {
      if (!done.isCompleted) done.complete();
    });
    return done.future.timeout(const Duration(minutes: 2), onTimeout: () {}).whenComplete(l.dispose);
  }

  /// Rationale first, then the system permission screen. Returns true when the permission is in place.
  Future<bool> _permission(IntKind k) async {
    final native = _svc.native;
    switch (k) {
      case IntKind.mailDigest || IntKind.replyReminder:
        if (await native.notificationAccess()) return true;
        if (!mounted) return false;
        final go = await LimaDialog.show(context,
            title: 'Cho phép đọc thông báo',
            message: 'LiMa chỉ đọc thông báo của Gmail, Messenger và Zalo.\nMọi xử lý diễn ra trên điện thoại.\nTắt tính năng là xóa dữ liệu đã lưu.',
            primary: 'Mở cài đặt',
            secondary: 'Để sau',
            icon: Symbols.notifications_rounded);
        if (go) {
          await native.openNotificationAccess();
          await _resumed();
        }
        return native.notificationAccess();
      case IntKind.geofence:
        if (await native.locationAlways()) return true;
        if (!mounted) return false;
        final go = await LimaDialog.show(context,
            title: 'Vị trí "Luôn cho phép"',
            message: 'Cần để tự ghi nhận khi bạn đến nhà, trường hoặc nơi làm việc.\nVị trí chỉ dùng cho các địa điểm bạn đã lưu.',
            primary: 'Tiếp tục',
            secondary: 'Để sau',
            icon: Symbols.location_on_rounded);
        if (go) {
          await native.requestLocationAlways();
          if (!await native.locationAlways()) await _resumed();
        }
        return native.locationAlways();
      default:
        return true;
    }
  }

  Future<void> _toggle(IntKind k, bool value) async {
    if (value) {
      if (k == IntKind.replySuggest) {
        final ok = await LimaDialog.show(context, title: 'Gợi ý trả lời', message: consentText, primary: 'Đồng ý', secondary: 'Không', icon: Symbols.chat_rounded);
        if (!ok) return;
        return _run(() => _svc.setEnabled(k, true, config: {'consent': true}), done: 'Đã bật gợi ý trả lời');
      }
      if (!await _permission(k)) {
        if (mounted) LimaToast.show(context, 'Chưa có quyền nên chưa bật', tone: LimaTone.danger);
        return;
      }
      return _run(() => _svc.setEnabled(k, true), done: 'Đã bật');
    }
    if (!mounted) return;
    final ok = await LimaDialog.show(context,
        title: 'Tắt và xóa dữ liệu?', message: 'Dữ liệu của tính năng này sẽ bị xóa.', primary: 'Tắt', secondary: 'Giữ', tone: LimaTone.warning);
    if (ok) await _run(() => _svc.setEnabled(k, false), done: 'Đã tắt và xóa dữ liệu');
  }

  Widget _switchRow(IntKind k, String title, String subtitle, IconData icon, {String? info}) {
    final p = context.lima;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: LimaSpace.s),
      child: Row(children: [
        LimaIconTile(icon: icon),
        const SizedBox(width: LimaSpace.m),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(child: Text(title, style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink))),
              if (info != null) ...[const SizedBox(width: 6), LimaInfo(message: info)],
            ]),
            Text(subtitle, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
          ]),
        ),
        Switch(value: _s?.on(k) ?? false, onChanged: _busy ? null : (v) => _toggle(k, v)),
      ]),
    );
  }

  Widget _card(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: LimaSpace.l),
    child: LimaCard(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [LimaSectionHeader(title: title), ...children])),
  );

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final s = _s;
    final lunar = Lunar.fromSolar(DateTime.now());
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: Column(children: [
            const LimaHeader(title: 'Kết nối', subtitle: 'Mặc định đều tắt'),
            Expanded(
              child: s == null
                  ? (_error == null
                      ? const Center(child: CircularProgressIndicator())
                      : LimaErrorView(error: _error, what: 'kết nối', onRetry: _load))
                  : ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, LimaSpace.xl), children: [
                      _card('Lịch', [
                        _switchRow(IntKind.calendarImport, 'Nhập Google Lịch', s.icalHint ?? 'Dán địa chỉ iCal bí mật', Symbols.event_rounded,
                            info: 'Google Lịch → Cài đặt → Địa chỉ bí mật ở định dạng iCal. Đồng bộ mỗi 30 phút.'),
                        if (s.on(IntKind.calendarImport) || s.icalHint == null) ...[
                          LimaTextField(label: 'Địa chỉ iCal', placeholder: LimaTextField.nhap('địa chỉ iCal bí mật'), controller: _ical, obscure: true),
                          const SizedBox(height: LimaSpace.s),
                          Row(children: [
                            Expanded(
                                child: LimaButton(
                                    label: 'Lưu',
                                    height: 44,
                                    busy: _busy,
                                    onPressed: () => _run(() async {
                                          await _svc.api.saveIcal(_ical.text.trim());
                                          _ical.clear();
                                        }, done: 'Đã lưu và đồng bộ'))),
                            const SizedBox(width: LimaSpace.m),
                            Expanded(
                                child: LimaButton(
                                    label: 'Đồng bộ ngay',
                                    kind: LimaButtonKind.outline,
                                    height: 44,
                                    onPressed: s.on(IntKind.calendarImport) ? () => _run(_svc.api.syncCalendar, done: 'Đã đồng bộ') : null)),
                          ]),
                        ],
                        const SizedBox(height: LimaSpace.s),
                        _switchRow(IntKind.calendarExport, 'Xuất lịch LiMa', 'Đăng ký trong Google Lịch', Symbols.ios_share_rounded,
                            info: 'Google Lịch chỉ làm mới vài giờ một lần.'),
                        if (!s.on(IntKind.calendarExport))
                          LimaButton(label: 'Tạo địa chỉ đăng ký', kind: LimaButtonKind.soft, height: 44, onPressed: _busy ? null : _createFeed),
                        const SizedBox(height: LimaSpace.s),
                        LimaButton(label: 'Nhập thời khóa biểu', kind: LimaButtonKind.outline, height: 44, icon: Symbols.school_rounded, onPressed: _timetable),
                      ]),
                      _card('Địa điểm và thời tiết', [
                        AutoPlacesRow(onOpen: () => context.push('/integrations/places')),
                        _switchRow(IntKind.geofence, 'Tự ghi nhận khi đến nơi', 'Nhà, trường, nơi làm việc', Symbols.where_to_vote_rounded),
                        _switchRow(IntKind.weather, 'Thời tiết', 'Báo mưa, gợi ý giờ chạy bộ', Symbols.partly_cloudy_day_rounded),
                      ]),
                      _card('Âm lịch', [
                        _switchRow(IntKind.lunar, 'Âm lịch và ngày lễ', 'Hôm nay: $lunar âm lịch', Symbols.dark_mode_rounded,
                            info: 'Tính trên điện thoại. Nhắc rằm, mùng 1, ngày lễ và ngày giỗ.'),
                      ]),
                      _card('Hóa đơn qua email', [
                        _switchRow(IntKind.receipts, 'Hóa đơn tự động', 'Shopee, Lazada, Grab, EVN...', Symbols.receipt_long_rounded,
                            info: 'Gmail chuyển tiếp hóa đơn tới địa chỉ riêng của LiMa. Chỉ đề xuất, bạn xác nhận mới ghi.'),
                        if (s.on(IntKind.receipts)) ...[
                          LimaTextField(label: 'Gmail chuyển tiếp', placeholder: LimaTextField.nhap('địa chỉ Gmail'), controller: _gmail, keyboard: TextInputType.emailAddress),
                          const SizedBox(height: LimaSpace.s),
                          LimaButton(
                              label: 'Lưu',
                              height: 44,
                              onPressed: () => _run(() => _svc.setEnabled(IntKind.receipts, true, config: {'forward_from': _gmail.text.trim()}), done: 'Đã lưu')),
                        ],
                      ]),
                      _card('Tin nhắn và thư', [
                        _switchRow(IntKind.mailDigest, 'Thư cần chú ý', 'Chỉ thư quan trọng, giữ 7 ngày', Symbols.mark_email_unread_rounded,
                            info: 'Chấm điểm trên điện thoại. Không lưu thư có mã OTP.'),
                        _switchRow(IntKind.replyReminder, 'Nhắc trả lời tin nhắn', 'Messenger và Zalo, chỉ chat riêng', Symbols.forum_rounded,
                            info: 'Không lưu nội dung tin nhắn. Không nhắc từ 23:00 đến 07:00.'),
                        if (s.on(IntKind.replyReminder)) ...[
                          const SizedBox(height: LimaSpace.s),
                          LimaSegmented<int>(
                            values: const [60, 180, 360],
                            labels: const ['Sau 1 giờ', 'Sau 3 giờ', 'Sau 6 giờ'],
                            selected: _delay,
                            onChanged: (v) => _run(() async {
                              await _svc.local.saveDelayMinutes(v);
                              await _svc.configureNative();
                            }),
                          ),
                          const SizedBox(height: LimaSpace.m),
                          Text('Nhóm công việc (không nhắc)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
                          const SizedBox(height: LimaSpace.s),
                          Wrap(spacing: LimaSpace.s, runSpacing: LimaSpace.s, children: [
                            for (final g in _workGroups) LimaChip(label: g, icon: Symbols.close_rounded, onTap: () => _saveGroups({..._workGroups}..remove(g))),
                          ]),
                          const SizedBox(height: LimaSpace.s),
                          LimaTextField(
                            label: 'Thêm nhóm',
                            placeholder: LimaTextField.nhap('tên nhóm'),
                            controller: _workGroup,
                            suffix: IconButton(
                              icon: const Icon(Symbols.add_rounded),
                              onPressed: () {
                                final g = _workGroup.text.trim();
                                if (g.isEmpty) return;
                                _workGroup.clear();
                                _saveGroups({..._workGroups, g});
                              },
                            ),
                          ),
                        ],
                        _switchRow(IntKind.replySuggest, 'Gợi ý trả lời', 'Bạn chạm mới gửi', Symbols.auto_awesome_rounded,
                            info: 'Chỉ khi bạn mở thẻ gợi ý. Không dùng cho nhóm, OTP, ngân hàng.'),
                      ]),
                      _card('Giọng nói', [
                        _switchRow(IntKind.voice, 'Nói với Bơ', 'Ô cài đặt nhanh và lối tắt', Symbols.mic_rounded),
                        Text('Thêm ô "Nói với Bơ" khi kéo thanh thông báo', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                        Text('Nhấn giữ biểu tượng LiMa để chọn "Nói"', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                        Text('Hoặc nói "Hey Google, mở LiMa"', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                      ]),
                    ]),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _saveGroups(Set<String> g) => _run(() async {
        await _svc.local.saveWorkGroups(g);
        await _svc.configureNative();
      });

  Future<void> _createFeed() async {
    setState(() => _busy = true);
    try {
      final url = await _svc.api.createFeed();
      await _load();
      if (!mounted) return;
      await showLimaSheet<void>(context,
          title: 'Địa chỉ đăng ký',
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SelectableText(url, style: TextStyle(fontSize: LimaType.body, color: context.lima.ink)),
            const SizedBox(height: LimaSpace.m),
            Text('Chỉ hiện một lần', style: TextStyle(fontSize: LimaType.caption, color: context.lima.muted)),
            Text('Google Lịch chỉ làm mới vài giờ một lần', style: TextStyle(fontSize: LimaType.caption, color: context.lima.muted)),
            Text('Tắt "Xuất lịch LiMa" để thu hồi', style: TextStyle(fontSize: LimaType.caption, color: context.lima.muted)),
          ]));
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Paste the timetable text (or OCR text from a photo) → AI proposes classes → the owner confirms → import.
  Future<void> _timetable() async {
    final text = TextEditingController();
    final go = await showLimaSheet<bool>(context,
        title: 'Thời khóa biểu',
        apply: 'Đọc',
        onApply: () => true,
        child: StatefulBuilder(
            builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Expanded(
                        child: LimaButton(
                            label: 'Chụp ảnh',
                            kind: LimaButtonKind.soft,
                            height: 44,
                            icon: Symbols.photo_camera_rounded,
                            onPressed: () async {
                              final t = await TimetableOcr().pick(camera: true).catchError((_) => null);
                              if (t != null) set(() => text.text = t);
                            })),
                    const SizedBox(width: LimaSpace.s),
                    Expanded(
                        child: LimaButton(
                            label: 'Chọn ảnh',
                            kind: LimaButtonKind.soft,
                            height: 44,
                            icon: Symbols.image_rounded,
                            onPressed: () async {
                              final t = await TimetableOcr().pick(camera: false).catchError((_) => null);
                              if (t != null) set(() => text.text = t);
                            })),
                  ]),
                  const SizedBox(height: LimaSpace.m),
                  LimaTextField(
                      label: 'Nội dung',
                      placeholder: LimaTextField.nhap('thời khóa biểu'),
                      controller: text,
                      maxLines: 6,
                      info: 'Ảnh được đọc ngay trên điện thoại, chỉ gửi phần chữ để AI đề xuất. Bạn xác nhận trước khi thêm.'),
                ])));
    if (go != true || text.text.trim().length < 10) return;
    try {
      final classes = await _svc.api.parseTimetable(text.text.trim());
      if (!mounted) return;
      if (classes.isEmpty) return LimaToast.show(context, 'Không đọc được môn nào', tone: LimaTone.danger);
      final ok = await LimaDialog.show(context,
          title: 'Thêm ${classes.length} môn?',
          message: [for (final c in classes.take(8)) '${Fmt.weekdaysShort[((c['weekday'] as num).toInt() - 1).clamp(0, 6)]} ${c['start']} - ${c['end']} ${c['title']}'].join('\n'),
          primary: 'Thêm',
          secondary: 'Hủy');
      if (!ok) return;
      final now = DateTime.now();
      await _run(() async {
        await _svc.api.importTimetable(from: Fmt.iso(now), to: Fmt.iso(now.add(const Duration(days: 120))), classes: [for (final c in classes) c.cast()]);
      }, done: 'Đã thêm thời khóa biểu');
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    }
  }
}

/// "Chưa trả lời": one line per chat; tapping opens the suggestion sheet (when "Gợi ý trả lời" is on).
class PendingChatsCard extends ConsumerWidget {
  const PendingChatsCard({super.key, required this.chats});
  final List<PendingChat> chats;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    if (chats.isEmpty) return const SizedBox.shrink();
    return LimaCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const LimaSectionHeader(title: 'Chưa trả lời'),
        for (final c in chats)
          InkWell(
            onTap: () => showReplySheet(context, ref, c),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: LimaSpace.s),
              child: Row(children: [
                LimaIconTile(icon: Symbols.chat_bubble_rounded, size: 32),
                const SizedBox(width: LimaSpace.m),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(c.sender, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, color: p.ink)),
                    Text('${noticeAppLabel(c.app)} - từ ${Fmt.time(c.since)}', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                  ]),
                ),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// Suggestion sheet. FLAG_SECURE while open (message previews). ONE server call when it opens; a reply is sent only
/// when the owner taps it.
Future<void> showReplySheet(BuildContext context, WidgetRef ref, PendingChat chat) async {
  final svc = ref.read(integrationsServiceProvider);
  final suggester = await svc.suggester();
  if (!context.mounted) return;
  await svc.native.secure(true);
  try {
    if (!context.mounted) return;
    await showLimaSheet<void>(context, title: chat.sender, child: _ReplySuggestions(chat: chat, suggester: suggester, svc: svc));
  } finally {
    await svc.native.secure(false);
  }
}

class _ReplySuggestions extends StatefulWidget {
  const _ReplySuggestions({required this.chat, required this.suggester, required this.svc});
  final PendingChat chat;
  final ReplySuggester suggester;
  final IntegrationsService svc;
  @override
  State<_ReplySuggestions> createState() => _ReplySuggestionsState();
}

class _ReplySuggestionsState extends State<_ReplySuggestions> {
  late final Future<SuggestResult> _future = _fetch();

  Future<SuggestResult> _fetch() async {
    var ctx = const ReplyContext();
    try {
      final now = DateTime.now();
      ctx = ReplyContext.fromCalendar(await widget.svc.api.calendarEvents(now.subtract(const Duration(hours: 4)), now.add(const Duration(hours: 1))), now);
    } catch (_) {}
    // MoMa hook (read-only): a recent outgoing payment to this contact lets a reply say "mình chuyển rồi nhé".
    final paid = await recentTransferTo(widget.svc.api.api, widget.chat.sender);
    if (paid != null) ctx = ctx.withTransfer(paid, widget.chat.sender);
    return widget.suggester.suggest(widget.chat, context: ctx);
  }

  Future<void> _send(String text) async {
    final out = await widget.suggester.send(widget.chat, text);
    await widget.svc.local.saveStyle(widget.suggester.style);
    if (!mounted) return;
    Navigator.of(context).pop();
    LimaToast.show(context, out == SendOutcome.sent ? 'Đã gửi' : 'Đã sao chép, dán vào cuộc trò chuyện để gửi');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return FutureBuilder<SuggestResult>(
      future: _future,
      builder: (context, snap) {
        if (!snap.hasData) return const Padding(padding: EdgeInsets.all(LimaSpace.l), child: Center(child: CircularProgressIndicator()));
        final r = snap.data!;
        final note = switch (r.status) {
          SuggestStatus.consentOff => 'Bật "Gợi ý trả lời" trong Kết nối để xem gợi ý',
          SuggestStatus.excluded => 'Không gợi ý cho nhóm công việc',
          SuggestStatus.sensitive => 'Tin nhắn có mã hoặc thông tin bảo mật, LiMa không gợi ý',
          SuggestStatus.noMessages => 'Thông báo đã đóng, mở ứng dụng để trả lời',
          SuggestStatus.unavailable => 'Chưa lấy được gợi ý, thử lại sau',
          SuggestStatus.ok => r.replies.isEmpty ? 'Không có gợi ý phù hợp' : null,
        };
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (note != null) Text(note, style: TextStyle(fontSize: LimaType.body, color: p.muted)),
          for (final t in r.replies)
            Padding(
              padding: const EdgeInsets.only(bottom: LimaSpace.s),
              child: LimaCard(onTap: () => _send(t), child: Text(t, style: TextStyle(fontSize: LimaType.body, color: p.ink))),
            ),
          if (r.replies.isNotEmpty) Text('Chạm vào một câu để gửi', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
        ]);
      },
    );
  }
}

/// "Thư cần chú ý" list: sender and subject on separate lines; mark not important to learn.
class MailDigestCard extends ConsumerWidget {
  const MailDigestCard({super.key, required this.items, this.onChanged});
  final List<MailItem> items;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    if (items.isEmpty) return const SizedBox.shrink();
    return LimaCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const LimaSectionHeader(title: 'Thư cần chú ý'),
        for (final m in items)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: LimaSpace.s),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(m.sender, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, color: p.ink)),
                  Text(m.subject, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: LimaType.body, color: p.ink)),
                  Text(Fmt.time(m.at), style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                ]),
              ),
              IconButton(
                tooltip: 'Không quan trọng',
                icon: const Icon(Symbols.thumb_down_rounded),
                onPressed: () async {
                  await ref.read(integrationsServiceProvider).markMail(m, important: false);
                  onChanged?.call();
                },
              ),
            ]),
          ),
      ]),
    );
  }
}

/// Geofence transitions get a client id once, natively; kept here for callers that add places manually.
String newPlaceId() => const Uuid().v4();
