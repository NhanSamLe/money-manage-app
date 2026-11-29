import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/palette.dart';
import '../../core/money/money.dart';
import '../../core/money/money_input.dart';
import '../../core/planning_models.dart';
import '../../core/planning_providers.dart';
import '../../core/providers.dart' show apiProvider;
import '../../core/sheets.dart';
import '../../core/ui/moma_switch.dart';
import '../../core/ui/select_field.dart';
import '../../core/widgets.dart';
import '../../core/bo/bo_assist.dart';
import '../../core/quick_parse.dart' show foldVietnamese;
import '../transactions/tx_attachments.dart';
import 'bill_people.dart';
import '../../core/people.dart';
import '../planning/people_view.dart' show resolvePerson;
import 'split_api.dart';
import 'split_models.dart';

class _Person {
  _Person({this.contactId, required this.name, int? amount})
    : amount = TextEditingController(
        text: amount == null
            ? ''
            : formatVnd(amount).replaceAll(' ₫', '').replaceAll('₫', '').trim(),
      );
  final String? contactId;
  final String name;
  final TextEditingController amount;
}

class _PhotoState {
  const _PhotoState.reading() : reading = true, count = 0, mismatch = false;
  const _PhotoState.none() : reading = false, count = 0, mismatch = false;
  const _PhotoState.found(this.count, {this.mismatch = false})
    : reading = false;
  final bool reading;
  final int count;
  final bool mismatch;
}

String roundingLabel(int r) => switch (r) {
  0 => 'Không làm tròn',
  1000 => '1.000',
  5000 => '5.000',
  _ => '10.000',
};

/// Pick people (contacts, or a new name), equal shares with rounding (live preview) or own amounts, then confirm.
/// Used for manual splits and to edit / complete a proposal. One apply call creates every debt.
class SplitSheet extends ConsumerStatefulWidget {
  const SplitSheet({
    super.key,
    required this.txId,
    required this.total,
    this.applicationId,
    this.categoryId,
    this.initial = const [],
    this.preselect = const [],
  });
  final String txId;
  final int total;
  final String? applicationId;
  final String? categoryId;
  final List<SplitShare> initial;

  /// Contact ids selected when the sheet opens ("Nhóm hay đi").
  final List<String> preselect;

  @override
  ConsumerState<SplitSheet> createState() => _SplitSheetState();
}

class _SplitSheetState extends ConsumerState<SplitSheet> {
  late final FormRunner _run = FormRunner(setState);
  final List<_Person> _people = [];
  final _newName = TextEditingController();
  int _rounding = 5000;
  bool _ownerShare = true;

  /// Own amounts per person instead of equal shares.
  bool _custom = false;

  /// What Bơ is doing with the attached bill photo(s): null = nothing to say.
  _PhotoState? _photo;

  /// People Bơ put in the list from the photo ("Bỏ gợi ý" removes exactly these).
  final List<_Person> _suggested = [];

  /// Reads the bill photos of this transaction (cached bytes, else downloaded), OCR on the phone, rules on the
  /// phone first and the server only when they find nobody. Never blocks the sheet and never saves anything:
  /// offline or any failure leaves the manual flow. The photo text is data only.
  Future<void> _readPhotos() async {
    try {
      final api = ref.read(apiProvider);
      final files = ref.read(attachmentFilesProvider);
      final read = ref.read(billTextReaderProvider);
      final split = ref.read(splitApiProvider);
      final list = await api.get('/transactions/${widget.txId}/attachments');
      final items = [
        for (final e in (list as List? ?? const []))
          TxAttachment.fromJson((e as Map).cast<String, dynamic>()),
      ];
      if (items.isEmpty || !mounted) return;
      setState(() => _photo = const _PhotoState.reading());
      final texts = <String>[];
      for (final a in items.take(3)) {
        try {
          var bytes = await files.readCached(a.id);
          if (bytes == null) {
            bytes = Uint8List.fromList(
              await api.getBytes('/attachments/${a.id}'),
            );
            await files.writeCached(a.id, bytes);
          }
          texts.add(await read(bytes));
        } catch (_) {}
        if (!mounted) return;
      }
      var contacts = const <Contact>[];
      try {
        contacts = await ref.read(contactsProvider.future);
      } catch (_) {}
      // Without the owner's name the owner could end up as a debtor: a failure here means no suggestion.
      final profile = await api.get('/profile') as Map;
      final owner = '${profile['display_name'] ?? ''}'.trim();
      final text = texts.join('\n').trim();
      var r = parseBillPeople(
        text,
        total: widget.total,
        ownerName: owner,
        contactNames: [
          for (final c in contacts) ...[c.alias, ...nicknamesOf(c.note)],
        ],
      );
      if (r.people.isEmpty && text.isNotEmpty) {
        try {
          final folded = foldVietnamese(text);
          final found = await split.previewBillPeople(widget.txId, text);
          r = billPeopleFrom(
            // Only names that really are in the text.
            [
              for (final p in found)
                if (folded.contains(foldVietnamese(p.name))) p,
            ],
            total: widget.total,
            ownerName: owner,
          );
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        if (r.people.isEmpty) {
          _photo = const _PhotoState.none();
          return;
        }
        // The owner already chose people while Bơ was reading: their choice stands.
        if (_people.isNotEmpty) {
          _photo = null;
          return;
        }
        for (final bp in r.people) {
          final known = findPeople(bp.name, contacts).exact;
          _suggested.add(
            known != null
                ? _Person(
                    contactId: known.id,
                    name: known.alias,
                    amount: bp.amount,
                  )
                : _Person(name: bp.name, amount: bp.amount),
          );
        }
        _people.addAll(_suggested);
        _custom = r.useAmounts;
        _ownerShare = r.ownerNamed;
        _photo = _PhotoState.found(r.count, mismatch: r.mismatch);
      });
    } catch (_) {
      if (mounted) setState(() => _photo = null);
    }
  }

  void _dismissPhoto() => setState(() {
    for (final p in _suggested) {
      if (_people.remove(p)) p.amount.dispose();
    }
    _suggested.clear();
    _custom = false;
    _ownerShare = true;
    _photo = null;
  });

  Widget _photoBanner(BuildContext context) {
    final pal = context.pal;
    final s = _photo;
    if (s == null) return const SizedBox.shrink();
    Widget box(List<Widget> children) => Container(
      key: const ValueKey('split-photo-banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: pal.tintSoft,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    final style = TextStyle(color: pal.ink, fontSize: 13);
    if (s.reading) {
      return box([
        Text('Bơ đang đọc ảnh chứng từ.', style: style),
        const SizedBox(height: 8),
        const LinearProgressIndicator(minHeight: 2),
      ]);
    }
    if (s.count == 0) {
      return box([
        Text(
          'Bơ không đọc được tên người cần chia trong ảnh. Bạn nói hoặc chọn người bên dưới.',
          key: const ValueKey('split-photo-none'),
          style: style,
        ),
      ]);
    }
    return box([
      Text(
        'Bơ đọc từ ảnh chứng từ: ${s.count} người',
        style: style.copyWith(fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 2),
      Text('Kiểm tra rồi bấm Xác nhận chia.', style: style),
      if (s.mismatch) ...[
        const SizedBox(height: 2),
        Text(
          'Số tiền từng người trên ảnh không khớp tổng, Bơ chia đều.',
          style: style,
        ),
      ],
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          key: const ValueKey('split-photo-dismiss'),
          onPressed: _dismissPhoto,
          child: const Text('Bỏ gợi ý'),
        ),
      ),
    ]);
  }

  @override
  void initState() {
    super.initState();
    for (final s in widget.initial) {
      _people.add(
        _Person(contactId: s.contactId, name: s.name, amount: s.amount),
      );
    }
    _custom =
        widget.initial.isNotEmpty &&
        widget.initial.map((s) => s.amount).toSet().length > 1;
    if (widget.initial.isEmpty && widget.preselect.isEmpty) {
      Future.microtask(_readPhotos);
    }
  }

  @override
  void dispose() {
    _newName.dispose();
    for (final p in _people) {
      p.amount.dispose();
    }
    super.dispose();
  }

  void _toggle(Contact c) => setState(() {
    final i = _people.indexWhere((p) => p.contactId == c.id);
    if (i >= 0) {
      _people.removeAt(i).amount.dispose();
    } else {
      _people.add(_Person(contactId: c.id, name: c.alias));
    }
  });

  /// "lẩu với Nam, Hùng và Lan": everyone named joins the split (the owner reviews before confirming).
  void _applyBo(BoFill r, BoForm form, {required bool fromPhoto}) {
    final names = r.get<List<String>>('people') ?? const <String>[];
    () async {
      for (final n in names) {
        if (!mounted) return;
        await _addPerson(n);
      }
    }();
  }

  Future<void> _addName() async {
    final n = _newName.text.trim();
    if (n.isEmpty) return;
    _newName.clear();
    await _addPerson(n);
  }

  /// A saved name or nickname joins at once; anyone else is checked with the owner first.
  Future<void> _addPerson(String name) async {
    final who = await resolvePerson(context, ref, name);
    if (who == null || !mounted) return;
    setState(() {
      if (!_people.any((p) => p.contactId == who.id)) {
        _people.add(_Person(contactId: who.id, name: who.alias));
      }
    });
  }

  /// A person read from a photo and not saved yet: pick who they are, or check the name and add them.
  Future<void> _checkPerson(_Person person) async {
    final who = await resolvePerson(context, ref, person.name);
    if (who == null || !mounted) return;
    final i = _people.indexOf(person);
    if (i < 0) return;
    setState(() {
      if (_people.any((p) => p.contactId == who.id)) {
        _people.removeAt(i);
      } else {
        final next = _Person(contactId: who.id, name: who.alias);
        next.amount.text = person.amount.text;
        _people[i] = next;
        final s = _suggested.indexOf(person);
        if (s >= 0) _suggested[s] = next;
      }
    });
  }

  List<int> get _amounts {
    if (_custom) {
      return [for (final p in _people) parseVndInput(p.amount.text) ?? 0];
    }
    return computeShares(
      widget.total,
      [for (final _ in _people) (mode: 'EQUAL', value: null)],
      ownerShare: _ownerShare,
      rounding: _rounding,
    ).shares;
  }

  Future<void> _submit() async {
    // Nobody is saved under a name the owner has not checked.
    for (final person in [..._people.where((p) => p.contactId == null)]) {
      await _checkPerson(person);
      if (!mounted || _people.any((p) => identical(p, person))) return;
    }
    final amounts = _amounts;
    final sum = amounts.fold<int>(0, (a, b) => a + b);
    if (_people.isEmpty) {
      setState(() => _run.error = 'Chọn ít nhất một người.');
      return;
    }
    if (amounts.any((a) => a <= 0)) {
      setState(() => _run.error = 'Mỗi người cần một số tiền lớn hơn 0.');
      return;
    }
    if (sum > widget.total) {
      setState(
        () => _run.error =
            'Tổng phần chia (${formatVnd(sum)}) lớn hơn số tiền của khoản chi.',
      );
      return;
    }
    final ok = await _run.run(
      () => ref
          .read(splitApiProvider)
          .apply(
            txId: widget.txId,
            applicationId: widget.applicationId,
            categoryId: widget.categoryId,
            shares: [
              for (var i = 0; i < _people.length; i++)
                SplitShare(
                  contactId: _people[i].contactId,
                  name: _people[i].name,
                  amount: amounts[i],
                ),
            ],
          ),
    );
    if (ok && mounted) {
      refreshSplits(ref, widget.txId);
      Navigator.pop(context);
      showSnack(context, 'Đã chia tiền.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final contacts = ref.watch(contactsProvider).value ?? const <Contact>[];
    if (widget.preselect.isNotEmpty && _people.isEmpty && contacts.isNotEmpty) {
      for (final id in widget.preselect) {
        final c = contacts.where((x) => x.id == id).firstOrNull;
        if (c != null) _people.add(_Person(contactId: c.id, name: c.alias));
      }
    }
    final amounts = _amounts;
    final owner = widget.total - amounts.fold<int>(0, (a, b) => a + b);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Chia ${formatVnd(widget.total)}',
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 4),
        Text(
          'Mỗi người được chọn sẽ nợ bạn phần của họ.',
          style: TextStyle(color: pal.muted, fontSize: 13),
        ),
        const SizedBox(height: 12),
        _photoBanner(context),
        BoSentenceBar(
          form: BoForm.split,
          onFill: _applyBo,
          example: 'chia với Nam, Hùng và Lan',
          extraHelp: 'Khoản này có ảnh chứng từ thì Bơ tự đọc ảnh và điền người chia, bạn chỉ cần kiểm tra.',
        ),
        const SizedBox(height: 12),
        if (contacts.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final c in contacts)
                FilterChip(
                  label: Text(c.alias),
                  selected: _people.any((p) => p.contactId == c.id),
                  onSelected: (_) => _toggle(c),
                ),
            ],
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _newName,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _addName(),
                decoration: const InputDecoration(
                  labelText: 'Thêm người khác',
                  hintText: 'Nhập tên',
                ),
              ),
            ),
            IconButton(
              tooltip: 'Thêm',
              onPressed: _addName,
              icon: const Icon(Symbols.person_add_rounded),
            ),
          ],
        ),
        if (_people.isNotEmpty) ...[
          const SizedBox(height: 12),
          PillTabs<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Chia đều')),
              ButtonSegment(value: true, label: Text('Tự nhập')),
            ],
            selected: {_custom},
            onSelectionChanged: (s) => setState(() {
              final next = s.first;
              if (next && !_custom) {
                final cur = _amounts;
                for (var i = 0; i < _people.length; i++) {
                  _people[i].amount.text = formatVnd(cur[i])
                      .replaceAll(' ₫', '')
                      .replaceAll('₫', '')
                      .trim();
                }
              }
              _custom = next;
            }),
          ),
          const SizedBox(height: 10),
          if (!_custom) ...[
            Text(
              'Làm tròn lên',
              style: TextStyle(color: pal.muted, fontSize: 13),
            ),
            const SizedBox(height: 6),
            PillTabs<int>(
              segments: [
                for (final r in kRoundings)
                  ButtonSegment(
                    value: r,
                    label: Text(r == 0 ? 'Không' : roundingLabel(r)),
                  ),
              ],
              selected: {_rounding},
              onSelectionChanged: (s) => setState(() => _rounding = s.first),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Tính cả phần của bạn',
                    style: TextStyle(color: pal.ink),
                  ),
                ),
                MomaSwitch(
                  value: _ownerShare,
                  onChanged: (v) => setState(() => _ownerShare = v),
                ),
              ],
            ),
          ],
          const SizedBox(height: 6),
          for (var i = 0; i < _people.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _people[i].contactId == null
                              ? '${_people[i].name} (mới)'
                              : _people[i].name,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: pal.ink,
                          ),
                        ),
                        if (_people[i].contactId == null)
                          TextButton(
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(0, 32),
                            ),
                            onPressed: () => _checkPerson(_people[i]),
                            child: const Text('Kiểm tra tên'),
                          ),
                      ],
                    ),
                  ),
                  if (_custom)
                    SizedBox(
                      width: 140,
                      child: TextField(
                        controller: _people[i].amount,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.end,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          ThousandsFormatter(),
                        ],
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          suffixText: '₫',
                          isDense: true,
                        ),
                      ),
                    )
                  else
                    Text(
                      formatVnd(amounts[i]),
                      style: TextStyle(color: pal.ink),
                    ),
                  IconButton(
                    tooltip: 'Bỏ ${_people[i].name}',
                    onPressed: () =>
                        setState(() => _people.removeAt(i).amount.dispose()),
                    icon: const Icon(Symbols.close_rounded, size: 18),
                  ),
                ],
              ),
            ),
          Text(
            splitPreviewLine(
              [for (final p in _people) p.name],
              amounts,
              owner < 0 ? 0 : owner,
            ),
            key: const Key('split-preview'),
            style: TextStyle(color: pal.accentInk, fontWeight: FontWeight.w700),
          ),
        ],
        FormError(_run.error),
        const SizedBox(height: 14),
        FilledButton(
          onPressed: _run.busy || _people.isEmpty ? null : _submit,
          child: const Text('Xác nhận chia'),
        ),
      ],
    );
  }
}
