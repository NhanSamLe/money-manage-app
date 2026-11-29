import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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
import 'vault_autofill.dart';

/// "Két mật khẩu": its own master password, FLAG_SECURE, auto-lock 30 s in the background / 5 min idle, sensitive
/// clipboard cleared after 45 s, biometric unlock (Keystore), generator, strength meter, encrypted export, Android
/// autofill (vault_autofill.dart + kotlin/.../autofill), CSV import, weak / reused password checks (local only).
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
  late final AutofillBridge _af;
  late final BiometricUnlock _bio = BiometricUnlock(ref.read(lifeNativeProvider), ref.read(limaApiProvider).store, 'vault');
  Timer? _tick;
  bool _loading = true;
  bool _exists = false;
  SecretKey? _key;
  List<VaultItem> _items = const [];
  PasswordAudit _audit = const PasswordAudit({}, {});
  Map<String, ({String name, Uint8List? icon})> _apps = const {};
  AutofillStatus _afStatus = const AutofillStatus();
  String _q = '';
  String? _err;
  bool _busy = false;
  bool _bioOn = false;
  final _master = TextEditingController();
  final _master2 = TextEditingController();

  @override
  void initState() {
    super.initState();
    _clip = SecureClipboard(ref.read(lifeNativeProvider), clearAfter: const Duration(seconds: 45)); // eager: dispose() must not touch ref
    _af = ref.read(autofillBridgeProvider);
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
      _refreshStatus(); // back from the system autofill settings
    }
  }

  void _lock() {
    _clip.clearNow();
    _af.lock();
    if (!mounted) return;
    setState(() {
      _key = null;
      _items = const [];
      _audit = const PasswordAudit({}, {});
    });
  }

  Future<void> _refreshStatus() async {
    final s = await _af.status();
    if (mounted) setState(() => _afStatus = s);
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
      if (exists) {
        // logins saved by autofill go up as ciphertext; the offline copy for autofill comes down
        unawaited(VaultAutofillSync(_repo, _af).run().then((_) => _refreshStatus()));
        if (bio) unawaited(_pushBioBlob());
      }
      unawaited(_refreshStatus());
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

  /// Autofill unlocks with the same Keystore-wrapped copy of the data key as the app (never the key itself).
  Future<void> _pushBioBlob() async => _af.setBioBlob(await ref.read(limaApiProvider).store.read('bio_vault'));

  Future<void> _opened(SecretKey k) async {
    _timer.touch();
    _timer.resumed();
    final items = await _repo.items(k);
    if (!mounted) return;
    setState(() {
      _key = k;
      _items = items;
      _audit = PasswordAudit.of(items);
      _err = null;
    });
    _master.clear();
    _master2.clear();
    unawaited(_afterOpen(k, items));
  }

  Future<void> _afterOpen(SecretKey k, List<VaultItem> items) async {
    await _af.sync(envelope: _repo.envelope, rows: _repo.lastRows);
    await _af.unlocked(await k.extractBytes());
    final pkgs = {for (final i in items) for (final a in i.apps) a.package}.toList();
    final apps = await _af.appInfo(pkgs);
    if (mounted) setState(() => _apps = apps);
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
    } on VaultTamperedException catch (e) {
      setState(() => _err = '$e');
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
      unawaited(_af.setBioBlob(null));
      LimaToast.show(context, 'Sinh trắc trên máy đã thay đổi, hãy nhập mật khẩu chính', tone: LimaTone.warning);
    }
    if (r.bytes == null) return;
    try {
      await _opened(await _repo.unlockWithKeyBytes(r.bytes!));
    } on VaultLockedException {
      await _bio.disable();
      unawaited(_af.setBioBlob(null));
      if (mounted) setState(() => _bioOn = false);
    }
  }

  Future<void> _copy(String what, String value) async {
    _timer.touch();
    await _clip.copy(value);
    if (mounted) LimaToast.show(context, 'Đã chép $what, tự xóa sau 45 giây');
  }

  Future<void> _edit([VaultItem? item]) async {
    _timer.touch();
    final title = TextEditingController(text: item?.title);
    final user = TextEditingController(text: item?.username);
    final pass = TextEditingController(text: item?.password);
    final url = TextEditingController(text: item?.url);
    final domains = TextEditingController(text: item?.domains.join('\n'));
    final note = TextEditingController(text: item?.note);
    var apps = List<VaultApp>.of(item?.apps ?? const []);
    var length = 20;
    var symbols = true;
    String? err;
    String? domainErr;
    final saved = await showLimaSheet<bool>(context,
        title: item == null ? 'Thêm mật khẩu' : 'Sửa mật khẩu',
        child: StatefulBuilder(builder: (c, set) {
          final s = PasswordStrength.of(pass.text);
          final p = c.lima;
          final reused = pass.text.isNotEmpty && _items.any((i) => i.id != item?.id && i.password == pass.text);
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
                onPressed: () => set(() => pass.text = PasswordGenerator().generate(length: length, useSymbols: symbols)),
              ),
            ),
            const SizedBox(height: LimaSpace.s),
            StrengthMeter(score: s.score, label: s.label),
            if (reused) ...[
              const SizedBox(height: LimaSpace.s),
              const _Flag(icon: Symbols.content_copy_rounded, label: 'Đang dùng cho mục khác', tooltip: 'Mỗi tài khoản nên có mật khẩu riêng', warning: true),
            ],
            const SizedBox(height: LimaSpace.m),
            Text('Độ dài khi tạo', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
            const SizedBox(height: LimaSpace.s),
            LimaSegmented<int>(values: const [12, 16, 20, 32], labels: const ['12', '16', '20', '32'], selected: length, onChanged: (v) => set(() => length = v)),
            const SizedBox(height: LimaSpace.s),
            LimaToggleRow(title: 'Có ký hiệu', detail: 'Ví dụ ! @ # \$', value: symbols, onChanged: (v) => set(() => symbols = v)),
            const SizedBox(height: LimaSpace.m),
            LimaTextField(label: 'Địa chỉ web', placeholder: LimaTextField.nhap('địa chỉ web'), controller: url, keyboard: TextInputType.url),
            const SizedBox(height: LimaSpace.m),
            LimaTextField(
              label: 'Tên miền tự động điền',
              placeholder: LimaTextField.nhap('tên miền'),
              controller: domains,
              keyboard: TextInputType.url,
              maxLines: 3,
              error: domainErr,
              info: 'Mỗi dòng một tên miền. LiMa chỉ gợi ý trên đúng trang đó và các trang con.',
            ),
            if (apps.isNotEmpty) ...[
              const SizedBox(height: LimaSpace.m),
              Text('Ứng dụng đã liên kết', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
              const SizedBox(height: LimaSpace.s),
              for (final a in apps)
                Padding(
                  padding: const EdgeInsets.only(bottom: LimaSpace.s),
                  child: Row(children: [
                    _AppIcon(info: _apps[a.package]),
                    const SizedBox(width: LimaSpace.m),
                    Expanded(child: Text(_apps[a.package]?.name ?? a.package, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: LimaType.body, color: p.ink))),
                    IconButton(tooltip: 'Bỏ liên kết', icon: const Icon(Symbols.link_off_rounded), onPressed: () => set(() => apps = [for (final x in apps) if (x != a) x])),
                  ]),
                ),
            ],
            const SizedBox(height: LimaSpace.m),
            LimaTextField(label: 'Ghi chú', placeholder: LimaTextField.nhap('ghi chú'), controller: note, maxLines: 3),
            const SizedBox(height: LimaSpace.xl),
            LimaButton(
              label: 'Lưu',
              onPressed: () {
                if (title.text.trim().isEmpty) return set(() => err = 'Bạn chưa nhập tên');
                final bad = _lines(domains.text).where((d) => VaultDomains.registrable(d) == null).toList();
                if (bad.isNotEmpty) return set(() => domainErr = 'Tên miền chưa đúng: ${bad.first}');
                Navigator.pop(c, true);
              },
            ),
            const SizedBox(height: LimaSpace.s),
            Text('Mã hóa ngay trên máy trước khi lưu', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
          ]);
        }));
    if (saved != true || _key == null) return;
    var hosts = {for (final d in _lines(domains.text)) ?VaultDomains.normalizeHost(d)}.toList();
    if (hosts.isEmpty && item == null) hosts = [?VaultDomains.normalizeHost(url.text)].where((h) => VaultDomains.registrable(h) != null).toList();
    final base = item ?? VaultItem(id: LimaApi.newId(), title: '');
    final next = base.copyWith(title: title.text.trim(), username: user.text.trim(), password: pass.text, url: url.text.trim(), note: note.text.trim(), apps: apps, domains: hosts);
    try {
      await _repo.save(_key!, next);
      await _opened(_key!);
      if (mounted) LimaToast.show(context, 'Đã lưu ${next.title}');
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.code == 'VERSION_CONFLICT' ? 'Mục này vừa đổi trên máy khác, đã tải lại' : e.message, tone: LimaTone.danger);
      if (_key != null) await _opened(_key!);
    }
  }

  static List<String> _lines(String s) => [for (final l in s.split(RegExp(r'[\n,]'))) if (l.trim().isNotEmpty) l.trim()];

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
      await _af.setBioBlob(null);
      await _af.sync(envelope: _repo.envelope, rows: _repo.lastRows); // autofill unlocks with the new master password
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

  /// CSV from Google Password Manager / Chrome: parsed in memory, sealed on the phone, only ciphertext uploaded.
  /// Offline or over the server's write limit → the sealed rows wait in the autofill offline copy and upload later.
  Future<void> _importCsv() async {
    _timer.touch();
    final f = await _af.pickCsv();
    if (f == null || _key == null || !mounted) return;
    final found = CsvImport.parse(f.text, newId: LimaApi.newId);
    final fresh = [for (final x in found) if (!vaultHasLogin(_items, x)) x];
    var uploaded = 0, queued = 0;
    if (fresh.isNotEmpty) {
      setState(() => _busy = true);
      var online = true;
      for (final x in fresh) {
        final ct = '${(await _repo.wirePayload(_key!, x))['ciphertext']}';
        if (online) {
          try {
            await _repo.putCiphertext(x.id, ct);
            uploaded++;
            continue;
          } on ApiException {
            online = false;
          }
        }
        await _af.queue(x.id, ct);
        queued++;
      }
      if (_key != null) await _opened(_key!);
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    final lines = [
      if (found.length > fresh.length) '${found.length - fresh.length} mục đã có trong két',
      if (queued > 0) '$queued mục sẽ tải lên khi có mạng',
      'Tệp CSV chứa mật khẩu chưa mã hóa. Hãy xóa tệp.',
    ];
    final del = await LimaDialog.show(context,
        title: 'Đã nhập ${uploaded + queued} mật khẩu', message: lines.join('\n'), primary: 'Xóa tệp CSV', secondary: 'Để sau', tone: LimaTone.warning, icon: Symbols.upload_file_rounded);
    if (!del) return;
    final ok = await _af.deleteDocument(f.uri);
    if (mounted) LimaToast.show(context, ok ? 'Đã xóa tệp CSV' : 'Chưa xóa được, hãy xóa trong ứng dụng Tệp', tone: ok ? LimaTone.info : LimaTone.warning);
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
    final q = _q.toLowerCase();
    final shown = _items.where((i) => q.isEmpty || '${i.title} ${i.username} ${i.url} ${i.domains.join(' ')} ${[for (final a in i.apps) _apps[a.package]?.name ?? a.package].join(' ')}'.toLowerCase().contains(q)).toList();
    return Listener(
      onPointerDown: (_) => _timer.touch(),
      child: LimaSubPage(title: 'Két mật khẩu', subtitle: '${_items.length} mục', actionIcon: Symbols.lock_rounded, actionLabel: 'Khóa ngay', action: _lock, children: [
        LimaTextField(label: 'Tìm', placeholder: LimaTextField.nhap('tên, tên miền hoặc app'), onChanged: (v) => setState(() => _q = v)),
        const SizedBox(height: LimaSpace.m),
        LimaButton(label: 'Thêm mật khẩu', kind: LimaButtonKind.sunrise, icon: Symbols.add_rounded, busy: _busy, onPressed: () => _edit()),
        const SizedBox(height: LimaSpace.l),
        if (shown.isEmpty) const LimaEmpty(icon: Symbols.key_rounded, title: 'Chưa có mật khẩu nào'),
        for (final i in shown) ...[
          LimaCard(
            onTap: () => _edit(i),
            child: Row(children: [
              i.apps.isNotEmpty && _apps[i.apps.first.package]?.icon != null ? _AppIcon(info: _apps[i.apps.first.package], size: 36) : const LimaIconTile(icon: Symbols.key_rounded, size: 36),
              const SizedBox(width: LimaSpace.m),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(i.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink)),
                  if (i.username.isNotEmpty) Text(i.username, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                  if (_audit.weak.contains(i.id)) const _Flag(icon: Symbols.warning_rounded, label: 'Mật khẩu yếu', tooltip: 'Dễ đoán. Hãy tạo mật khẩu mạnh.', warning: false),
                  if (_audit.reused.contains(i.id)) const _Flag(icon: Symbols.content_copy_rounded, label: 'Dùng lại', tooltip: 'Mật khẩu này dùng cho nhiều mục', warning: true),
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
        LimaSectionHeader(title: 'Tự động điền', info: 'LiMa gợi ý đúng mật khẩu cho từng app và trang web. Bạn luôn chạm để chọn.'),
        const SizedBox(height: LimaSpace.s),
        _AutofillCard(
          status: _afStatus,
          onOpenSettings: () async {
            await _af.openSettings();
          },
          onLockMinutes: (m) async {
            await _af.setLockMinutes(m);
            await _refreshStatus();
          },
          onClearNever: () async {
            await _af.clearNever();
            await _refreshStatus();
          },
        ),
        const SizedBox(height: LimaSpace.s),
        SuggestionCard(icon: Symbols.upload_file_rounded, title: 'Nhập từ tệp CSV', detail: 'Từ Google hoặc Chrome', onTap: _importCsv),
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
              if (ok) await _pushBioBlob();
              if (!mounted || !context.mounted) return;
              if (!ok) LimaToast.show(context, 'Máy chưa bật vân tay hoặc khuôn mặt', tone: LimaTone.warning);
              setState(() => _bioOn = ok);
            } else {
              await _bio.disable();
              await _af.setBioBlob(null);
              if (mounted) setState(() => _bioOn = false);
            }
          },
        ),
        const SizedBox(height: LimaSpace.s),
        SuggestionCard(icon: Symbols.password_rounded, title: 'Đổi mật khẩu chính', onTap: _changeMaster),
        const SizedBox(height: LimaSpace.s),
        SuggestionCard(icon: Symbols.ios_share_rounded, title: 'Xuất két đã mã hóa', detail: 'Để chuyển sang trình quản lý khác', onTap: _export),
        const SizedBox(height: LimaSpace.m),
        Text('Tự khóa sau 30 giây ở nền\nMật khẩu đã chép tự xóa sau 45 giây', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
      ]),
    );
  }
}

/// "Tự động điền": whether LiMa is the system autofill service, the button to choose it, the auto-lock window and
/// the "never save" list.
class _AutofillCard extends StatelessWidget {
  const _AutofillCard({required this.status, required this.onOpenSettings, required this.onLockMinutes, required this.onClearNever});
  final AutofillStatus status;
  final VoidCallback onOpenSettings;
  final ValueChanged<int> onLockMinutes;
  final VoidCallback onClearNever;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final on = status.enabled;
    final lock = const [1, 5, 15].contains(status.lockMinutes) ? status.lockMinutes : 5;
    return LimaCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          LimaIconTile(icon: on ? Symbols.verified_user_rounded : Symbols.password_rounded, size: 36),
          const SizedBox(width: LimaSpace.m),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Tự động điền', style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink)),
              Text(on ? 'Đang dùng LiMa' : 'Chưa chọn LiMa', style: TextStyle(fontSize: LimaType.caption, color: on ? p.success : p.muted)),
            ]),
          ),
        ]),
        const SizedBox(height: LimaSpace.m),
        LimaButton(label: on ? 'Mở cài đặt tự động điền' : 'Chọn LiMa để tự động điền', kind: on ? LimaButtonKind.outline : LimaButtonKind.primary, height: 48, onPressed: onOpenSettings),
        const SizedBox(height: LimaSpace.m),
        Row(children: [
          Text('Tự khóa sau', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
          const SizedBox(width: LimaSpace.xs),
          const LimaInfo(message: 'Sau khi mở két, LiMa điền được trong khoảng này. Tắt màn hình là khóa ngay.'),
        ]),
        const SizedBox(height: LimaSpace.s),
        LimaSegmented<int>(values: const [1, 5, 15], labels: const ['1 phút', '5 phút', '15 phút'], selected: lock, onChanged: onLockMinutes),
        if (status.never > 0) ...[
          const SizedBox(height: LimaSpace.m),
          Row(children: [
            Expanded(child: Text('Không lưu cho ${status.never} app hoặc trang', style: TextStyle(fontSize: LimaType.caption, color: p.muted))),
            TextButton(onPressed: onClearNever, child: const Text('Bỏ chặn')),
          ]),
        ],
      ]),
    );
  }
}

class _AppIcon extends StatelessWidget {
  const _AppIcon({required this.info, this.size = 24});
  final ({String name, Uint8List? icon})? info;
  final double size;

  @override
  Widget build(BuildContext context) {
    final png = info?.icon;
    if (png == null) return LimaIconTile(icon: Symbols.apps_rounded, size: size);
    return ClipRRect(borderRadius: BorderRadius.circular(size / 4), child: Image.memory(png, width: size, height: size, gaplessPlayback: true));
  }
}

/// A small warning line under an item (one fact, details in the tooltip).
class _Flag extends StatelessWidget {
  const _Flag({required this.icon, required this.label, required this.tooltip, required this.warning});
  final IconData icon;
  final String label;
  final String tooltip;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final c = warning ? p.warning : p.danger;
    return Padding(
      padding: const EdgeInsets.only(top: LimaSpace.xs),
      child: Tooltip(
        message: tooltip,
        triggerMode: TooltipTriggerMode.tap,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: c),
          const SizedBox(width: LimaSpace.xs),
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w700, color: c))),
        ]),
      ),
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
