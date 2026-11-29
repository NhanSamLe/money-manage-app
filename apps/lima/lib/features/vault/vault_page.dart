import 'dart:async';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/life_native.dart';
import '../../core/providers.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_page.dart';
import '../../ui/lima_schedule.dart';
import '../journal/journal_page.dart' show SecureWindow;
import 'vault.dart';

/// "Két mật khẩu": its own master password, FLAG_SECURE, auto-lock 30 s in the background / 5 min idle, sensitive
/// clipboard cleared after 30 s, biometric unlock (Keystore), generator, strength meter, encrypted export.
class VaultPage extends ConsumerStatefulWidget {
  const VaultPage({super.key, this.repo, this.lockTimer});
  final VaultRepository? repo;
  final VaultLockTimer? lockTimer;
  @override
  ConsumerState<VaultPage> createState() => _VaultPageState();
}

class _VaultPageState extends ConsumerState<VaultPage> with WidgetsBindingObserver {
  late final VaultRepository _repo = widget.repo ?? VaultRepository(ref.read(limaApiProvider));
  late final VaultLockTimer _timer = widget.lockTimer ?? VaultLockTimer();
  late final SecureClipboard _clip;
  late final BiometricUnlock _bio = BiometricUnlock(ref.read(lifeNativeProvider), ref.read(limaApiProvider).store, 'vault');
  Timer? _tick;
  bool _loading = true;
  bool _exists = false;
  SecretKey? _key;
  List<VaultItem> _items = const [];
  String _q = '';
  String? _err;
  bool _busy = false;
  bool _bioOn = false;
  final _master = TextEditingController();
  final _master2 = TextEditingController();

  @override
  void initState() {
    super.initState();
    _clip = SecureClipboard(ref.read(lifeNativeProvider)); // eager: dispose() must not touch ref
    WidgetsBinding.instance.addObserver(this);
    SecureWindow.set(true);
    _tick = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_key != null && _timer.shouldLock()) _lock();
    });
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    _clip.clearNow();
    SecureWindow.set(false);
    _master.dispose();
    _master2.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused || s == AppLifecycleState.hidden) _timer.paused();
    if (s == AppLifecycleState.resumed) {
      if (_key != null && _timer.shouldLock()) _lock();
      _timer.resumed();
    }
  }

  void _lock() {
    _clip.clearNow();
    if (!mounted) return;
    setState(() {
      _key = null;
      _items = const [];
    });
  }

  Future<void> _load() async {
    try {
      final exists = await _repo.exists();
      final bio = await _bio.enabled();
      if (!mounted) return;
      setState(() {
        _exists = exists;
        _bioOn = bio;
        _loading = false;
      });
      if (exists && bio) _unlockBio();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _err = e.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _opened(SecretKey k) async {
    _timer.touch();
    _timer.resumed();
    final items = await _repo.items(k);
    if (!mounted) return;
    setState(() {
      _key = k;
      _items = items;
      _err = null;
    });
    _master.clear();
    _master2.clear();
  }

  Future<void> _setup() async {
    if (PasswordStrength.of(_master.text).score < 3) return setState(() => _err = 'Mật khẩu chính cần ở mức Mạnh trở lên');
    if (_master.text != _master2.text) return setState(() => _err = 'Hai lần nhập chưa khớp');
    final agree = await LimaDialog.show(context,
        title: 'Không ai khôi phục được thay bạn',
        message: 'LiMa không lưu mật khẩu chính. Mất cả mật khẩu chính và mã khôi phục thì không thể mở lại két.',
        primary: 'Tôi đã hiểu',
        secondary: 'Để sau',
        tone: LimaTone.warning,
        icon: Symbols.key_rounded);
    if (!agree) return;
    setState(() => _busy = true);
    try {
      final r = await _repo.setup(_master.text);
      if (!mounted) return;
      await LimaDialog.show(context, title: 'Lưu mã khôi phục', message: '${r.recoveryKey}\n\nChỉ hiện một lần. Hãy chép ra giấy và cất kỹ.', primary: 'Đã lưu', tone: LimaTone.warning, icon: Symbols.key_rounded);
      _exists = true;
      await _opened(r.key);
    } on ApiException catch (e) {
      setState(() => _err = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unlock({bool recovery = false}) async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await _opened(recovery ? await _repo.recover(_master.text) : await _repo.unlock(_master.text));
      if (recovery && mounted) _changeMaster();
    } on VaultLockedException {
      setState(() => _err = recovery ? 'Mã khôi phục không đúng' : 'Mật khẩu chính không đúng');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unlockBio() async {
    final r = await _bio.unlock();
    if (r.invalidated && mounted) {
      setState(() => _bioOn = false);
      LimaToast.show(context, 'Sinh trắc trên máy đã thay đổi, hãy nhập mật khẩu chính', tone: LimaTone.warning);
    }
    if (r.bytes == null) return;
    try {
      await _opened(await _repo.unlockWithKeyBytes(r.bytes!));
    } on VaultLockedException {
      await _bio.disable();
      if (mounted) setState(() => _bioOn = false);
    }
  }

  Future<void> _copy(String what, String value) async {
    _timer.touch();
    await _clip.copy(value);
    if (mounted) LimaToast.show(context, 'Đã chép $what, tự xóa sau 30 giây');
  }

  Future<void> _edit([VaultItem? item]) async {
    _timer.touch();
    final title = TextEditingController(text: item?.title);
    final user = TextEditingController(text: item?.username);
    final pass = TextEditingController(text: item?.password);
    final url = TextEditingController(text: item?.url);
    final note = TextEditingController(text: item?.note);
    String? err;
    final saved = await showLimaSheet<bool>(context,
        title: item == null ? 'Thêm mật khẩu' : 'Sửa mật khẩu',
        child: StatefulBuilder(builder: (c, set) {
          final s = PasswordStrength.of(pass.text);
          final p = c.lima;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            LimaTextField(label: 'Tên', placeholder: LimaTextField.nhap('tên dịch vụ'), controller: title, error: err),
            const SizedBox(height: LimaSpace.m),
            LimaTextField(label: 'Tên đăng nhập', placeholder: LimaTextField.nhap('tên đăng nhập'), controller: user),
            const SizedBox(height: LimaSpace.m),
            LimaTextField(
              label: 'Mật khẩu',
              placeholder: LimaTextField.nhap('mật khẩu'),
              controller: pass,
              obscure: true,
              onChanged: (_) => set(() {}),
              suffix: IconButton(
                tooltip: 'Tạo mật khẩu mạnh',
                icon: const Icon(Symbols.casino_rounded),
                onPressed: () => set(() => pass.text = PasswordGenerator().generate()),
              ),
            ),
            const SizedBox(height: LimaSpace.s),
            StrengthMeter(score: s.score, label: s.label),
            const SizedBox(height: LimaSpace.m),
            LimaTextField(label: 'Địa chỉ web', placeholder: LimaTextField.nhap('địa chỉ web'), controller: url, keyboard: TextInputType.url),
            const SizedBox(height: LimaSpace.m),
            LimaTextField(label: 'Ghi chú', placeholder: LimaTextField.nhap('ghi chú'), controller: note, maxLines: 3),
            const SizedBox(height: LimaSpace.xl),
            LimaButton(
              label: 'Lưu',
              onPressed: () {
                if (title.text.trim().isEmpty) return set(() => err = 'Bạn chưa nhập tên');
                Navigator.pop(c, true);
              },
            ),
            const SizedBox(height: LimaSpace.s),
            Text('Mã hóa ngay trên máy trước khi lưu', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
          ]);
        }));
    if (saved != true || _key == null) return;
    final base = item ?? VaultItem(id: LimaApi.newId(), title: '');
    final next = base.copyWith(title: title.text.trim(), username: user.text.trim(), password: pass.text, url: url.text.trim(), note: note.text.trim());
    try {
      await _repo.save(_key!, next);
      await _opened(_key!);
      if (mounted) LimaToast.show(context, 'Đã lưu ${next.title}');
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.code == 'VERSION_CONFLICT' ? 'Mục này vừa đổi trên máy khác, đã tải lại' : e.message, tone: LimaTone.danger);
      if (_key != null) await _opened(_key!);
    }
  }

  Future<void> _delete(VaultItem item) async {
    final ok = await LimaDialog.show(context, title: 'Xóa ${item.title}?', message: 'Không hoàn tác được.', primary: 'Xóa', secondary: 'Giữ lại', tone: LimaTone.danger, icon: Symbols.delete_rounded);
    if (!ok) return;
    await _repo.delete(item.id);
    if (_key != null) await _opened(_key!);
  }

  Future<void> _changeMaster() async {
    final a = TextEditingController(), b = TextEditingController();
    String? err;
    final go = await showLimaSheet<bool>(context,
        title: 'Đổi mật khẩu chính',
        child: StatefulBuilder(builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              LimaTextField(label: 'Mật khẩu chính mới', placeholder: LimaTextField.nhap('mật khẩu chính mới'), controller: a, obscure: true, error: err, onChanged: (_) => set(() {})),
              const SizedBox(height: LimaSpace.s),
              StrengthMeter(score: PasswordStrength.of(a.text).score, label: PasswordStrength.of(a.text).label),
              const SizedBox(height: LimaSpace.m),
              LimaTextField(label: 'Nhập lại', placeholder: LimaTextField.nhap('lại mật khẩu'), controller: b, obscure: true),
              const SizedBox(height: LimaSpace.xl),
              LimaButton(
                  label: 'Đổi mật khẩu',
                  onPressed: () {
                    if (PasswordStrength.of(a.text).score < 3) return set(() => err = 'Cần ở mức Mạnh trở lên');
                    if (a.text != b.text) return set(() => err = 'Hai lần nhập chưa khớp');
                    Navigator.pop(c, true);
                  }),
            ])));
    if (go != true || _key == null) return;
    try {
      await _repo.changeMaster(_key!, a.text);
      if (_bioOn) await _bio.disable();
      if (mounted) {
        setState(() => _bioOn = false);
        LimaToast.show(context, 'Đã đổi mật khẩu chính');
      }
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    }
  }

  Future<void> _export() async {
    final pw = TextEditingController();
    final go = await showLimaSheet<bool>(context,
        title: 'Xuất két đã mã hóa',
        apply: 'Xuất',
        onApply: () => true,
        child: LimaTextField(label: 'Mật khẩu cho tệp xuất', placeholder: LimaTextField.nhap('mật khẩu cho tệp'), controller: pw, obscure: true, info: 'Cần mật khẩu này để mở tệp. Tệp lưu trong bộ nhớ riêng của LiMa.'));
    if (go != true || pw.text.length < 8 || _key == null) return;
    final text = await _repo.exportEncrypted(_items, pw.text);
    final dir = await getApplicationDocumentsDirectory();
    final f = File('${dir.path}/lima-ket-${Fmt.iso(DateTime.now())}.json');
    await f.writeAsString(text, flush: true);
    if (mounted) LimaToast.show(context, 'Đã xuất ${_items.length} mục đã mã hóa');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    if (_loading) return const LimaSubPage(title: 'Két mật khẩu', children: [Padding(padding: EdgeInsets.all(LimaSpace.xl), child: Center(child: CircularProgressIndicator()))]);
    if (_key == null) {
      final first = !_exists;
      final s = PasswordStrength.of(_master.text);
      return LimaSubPage(title: 'Két mật khẩu', children: [
        const Center(child: LimaIconTile(icon: Symbols.encrypted_rounded, size: 64, sunrise: true)),
        const SizedBox(height: LimaSpace.l),
        Text(first ? 'Tạo mật khẩu chính' : 'Két đang khóa', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.subTitle, fontWeight: FontWeight.w800, color: p.ink)),
        const SizedBox(height: LimaSpace.xl),
        LimaTextField(
          label: first ? 'Mật khẩu chính' : 'Mật khẩu hoặc mã khôi phục',
          placeholder: LimaTextField.nhap('mật khẩu chính'),
          controller: _master,
          obscure: true,
          error: _err,
          onChanged: first ? (_) => setState(() {}) : null,
          info: 'Khác mật khẩu đăng nhập. Mã hóa ngay trên máy, máy chủ và Trợ lý không đọc được.',
        ),
        if (first) ...[
          const SizedBox(height: LimaSpace.s),
          StrengthMeter(score: s.score, label: s.label),
          const SizedBox(height: LimaSpace.m),
          LimaTextField(label: 'Nhập lại mật khẩu chính', placeholder: LimaTextField.nhap('lại mật khẩu chính'), controller: _master2, obscure: true),
        ],
        const SizedBox(height: LimaSpace.xl),
        LimaButton(label: first ? 'Tạo két' : 'Mở két', busy: _busy, onPressed: first ? _setup : () => _unlock()),
        if (!first) ...[
          if (_bioOn) ...[
            const SizedBox(height: LimaSpace.m),
            LimaButton(label: 'Mở bằng vân tay hoặc khuôn mặt', kind: LimaButtonKind.soft, icon: Symbols.fingerprint_rounded, height: 48, onPressed: _unlockBio),
          ],
          const SizedBox(height: LimaSpace.m),
          LimaButton(label: 'Dùng mã khôi phục', kind: LimaButtonKind.outline, height: 48, onPressed: () => _unlock(recovery: true)),
        ],
      ]);
    }
    final shown = _items.where((i) => _q.isEmpty || '${i.title} ${i.username} ${i.url}'.toLowerCase().contains(_q.toLowerCase())).toList();
    return Listener(
      onPointerDown: (_) => _timer.touch(),
      child: LimaSubPage(title: 'Két mật khẩu', subtitle: '${_items.length} mục', actionIcon: Symbols.lock_rounded, actionLabel: 'Khóa ngay', action: _lock, children: [
        LimaTextField(label: 'Tìm', placeholder: LimaTextField.nhap('tên hoặc tên đăng nhập'), onChanged: (v) => setState(() => _q = v)),
        const SizedBox(height: LimaSpace.m),
        LimaButton(label: 'Thêm mật khẩu', kind: LimaButtonKind.sunrise, icon: Symbols.add_rounded, onPressed: () => _edit()),
        const SizedBox(height: LimaSpace.l),
        if (shown.isEmpty) const LimaEmpty(icon: Symbols.key_rounded, title: 'Chưa có mật khẩu nào'),
        for (final i in shown) ...[
          LimaCard(
            onTap: () => _edit(i),
            child: Row(children: [
              const LimaIconTile(icon: Symbols.key_rounded, size: 36),
              const SizedBox(width: LimaSpace.m),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(i.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink)),
                  if (i.username.isNotEmpty) Text(i.username, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                ]),
              ),
              if (i.username.isNotEmpty) IconButton(tooltip: 'Chép tên đăng nhập', icon: const Icon(Symbols.person_rounded), onPressed: () => _copy('tên đăng nhập', i.username)),
              IconButton(tooltip: 'Chép mật khẩu', icon: const Icon(Symbols.content_copy_rounded), onPressed: () => _copy('mật khẩu', i.password)),
              IconButton(tooltip: 'Xóa', icon: const Icon(Symbols.delete_rounded), onPressed: () => _delete(i)),
            ]),
          ),
          const SizedBox(height: LimaSpace.s),
        ],
        const SizedBox(height: LimaSpace.xl),
        const LimaSectionHeader(title: 'Bảo mật'),
        const SizedBox(height: LimaSpace.s),
        LimaToggleRow(
          icon: Symbols.fingerprint_rounded,
          title: 'Mở bằng sinh trắc',
          detail: 'Tự tắt khi bạn thêm vân tay hoặc khuôn mặt mới',
          value: _bioOn,
          onChanged: (v) async {
            if (v) {
              final ok = await _bio.enable(_key!);
              if (!mounted || !context.mounted) return;
              if (!ok) LimaToast.show(context, 'Máy chưa bật vân tay hoặc khuôn mặt', tone: LimaTone.warning);
              setState(() => _bioOn = ok);
            } else {
              await _bio.disable();
              if (mounted) setState(() => _bioOn = false);
            }
          },
        ),
        const SizedBox(height: LimaSpace.s),
        SuggestionCard(icon: Symbols.password_rounded, title: 'Đổi mật khẩu chính', onTap: _changeMaster),
        const SizedBox(height: LimaSpace.s),
        SuggestionCard(icon: Symbols.ios_share_rounded, title: 'Xuất két đã mã hóa', detail: 'Để chuyển sang trình quản lý khác', onTap: _export),
        const SizedBox(height: LimaSpace.m),
        Text('Tự khóa sau 30 giây ở nền\nMật khẩu đã chép tự xóa sau 30 giây', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
      ]),
    );
  }
}

class StrengthMeter extends StatelessWidget {
  const StrengthMeter({super.key, required this.score, required this.label});
  final int score;
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final color = score <= 1 ? p.danger : score == 2 ? p.warning : p.success;
    return Row(children: [
      for (var i = 0; i < 4; i++)
        Expanded(
          child: Container(
            height: 4,
            margin: const EdgeInsets.only(right: LimaSpace.xs),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(2), color: i < score ? color : p.border),
          ),
        ),
      const SizedBox(width: LimaSpace.s),
      Text(label, style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w700, color: color)),
    ]);
  }
}
