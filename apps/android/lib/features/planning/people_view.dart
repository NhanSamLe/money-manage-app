import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/moma_theme.dart';
import '../../app/theme/palette.dart';
import '../../core/brands/person_avatar.dart';
import '../../core/money/money.dart';
import '../../core/network/api_client.dart';
import '../../core/people.dart';
import '../../core/planning_models.dart';
import '../../core/planning_providers.dart';
import '../../core/providers.dart';
import '../../core/sheets.dart';
import '../../core/ui/labeled_field.dart';
import '../../core/ui/moma_switch.dart';
import '../../core/ui/text_format.dart';
import '../../core/widgets.dart';
import '../collect/collect.dart' show openReminder;
import 'debts_view.dart' show openDebt;

/// "nguyễn văn nam" typed or read in capitals -> "Nguyễn Văn Nam" (the owner can still change it).
String tidyName(String s) => s
    .trim()
    .split(RegExp(r'\s+'))
    .map(
      (w) => w.isEmpty || (w != w.toLowerCase() && w != w.toUpperCase())
          ? w
          : w[0].toUpperCase() + w.substring(1).toLowerCase(),
    )
    .join(' ');

/// Turns a typed, spoken or photographed name into exactly one saved person. A saved name or nickname is used at
/// once; otherwise the owner picks who it is, or checks the spelling and adds them. null = the owner closed it.
Future<Contact?> resolvePerson(
  BuildContext context,
  WidgetRef ref,
  String typed,
) async {
  if (typed.trim().isEmpty) return null;
  var contacts = const <Contact>[];
  try {
    contacts = await ref.read(contactsProvider.future);
  } catch (_) {}
  final found = findPeople(typed, contacts);
  if (found.exact != null) return found.exact;
  if (!context.mounted) return null;
  return showFormSheet<Contact>(
    context,
    (_) => _WhoSheet(typed: typed.trim(), candidates: found.candidates),
  );
}

class _WhoSheet extends ConsumerStatefulWidget {
  const _WhoSheet({required this.typed, required this.candidates});
  final String typed;
  final List<Contact> candidates;
  @override
  ConsumerState<_WhoSheet> createState() => _WhoSheetState();
}

class _WhoSheetState extends ConsumerState<_WhoSheet> {
  late final FormRunner _run = FormRunner(setState);
  late final _name = TextEditingController(text: tidyName(widget.typed));
  final _nick = TextEditingController();
  late bool _adding = widget.candidates.isEmpty;
  bool _remember = true;
  final String _cmd = ApiClient.newId();

  @override
  void dispose() {
    _name.dispose();
    _nick.dispose();
    super.dispose();
  }

  Future<void> _pick(Contact c) async {
    if (_remember) {
      // Remembering the nickname is a bonus: the choice stands even when saving it fails.
      await _run.run(() async {
        await ref.read(apiProvider).command('CONTACT_UPDATE', {
          'contact_id': c.id,
          'expected_version': c.version,
          'note': noteWithNicknames(c.note, [
            ...nicknamesOf(c.note),
            widget.typed,
          ]),
        }, commandId: ApiClient.newId());
        ref.invalidate(contactsProvider);
      });
    }
    if (mounted) Navigator.pop(context, c);
  }

  Future<void> _add() async {
    final name = _name.text.trim();
    if (name.isEmpty || name.length > 80) {
      setState(() => _run.error = 'Nhập tên người, tối đa 80 ký tự.');
      return;
    }
    final contacts = ref.read(contactsProvider).value ?? const <Contact>[];
    final same = findPeople(name, contacts).exact;
    if (same != null) {
      Navigator.pop(context, same);
      return;
    }
    Contact? made;
    await _run.run(() async {
      final note = noteWithNicknames(null, _nick.text.split(','));
      final r = await ref.read(apiProvider).command('CONTACT_CREATE', {
        'alias': name,
        if (note.isNotEmpty) 'note': note,
      }, commandId: _cmd);
      made = Contact(
        id: r['contact_id'] as String,
        alias: name,
        version: 1,
        note: note,
      );
      ref.invalidate(contactsProvider);
    });
    if (made != null && mounted) Navigator.pop(context, made);
  }

  @override
  Widget build(BuildContext context) {
    final title = Theme.of(context).textTheme.titleLarge
        ?.copyWith(fontWeight: FontWeight.w800);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_adding) ...[
          Text('"${widget.typed}" là ai?', style: title),
          const SizedBox(height: 8),
          for (final c in widget.candidates)
            ListTile(
              key: ValueKey('who-${c.id}'),
              contentPadding: EdgeInsets.zero,
              leading: PersonAvatar(name: c.alias, size: 40),
              title: Text(c.alias),
              subtitle: nicknamesOf(c.note).isEmpty
                  ? null
                  : Text(nicknamesOf(c.note).join(', ')),
              onTap: _run.busy ? null : () => _pick(c),
            ),
          Row(
            children: [
              const Expanded(child: Text('Nhớ cách gọi này cho lần sau')),
              MomaSwitch(
                value: _remember,
                onChanged: (v) => setState(() => _remember = v),
              ),
            ],
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('who-new'),
            onPressed: () => setState(() => _adding = true),
            icon: const Icon(Symbols.person_add_rounded),
            label: const Text('Người mới'),
          ),
        ] else ...[
          Text('Thêm người mới', style: title),
          const SizedBox(height: 4),
          Text(
            'Tên này đúng chưa? Sửa nếu cần.',
            style: TextStyle(color: context.pal.muted),
          ),
          const SizedBox(height: 12),
          LabeledField(
            key: const ValueKey('who-name'),
            label: 'Tên',
            hint: 'Nhập tên người',
            controller: _name,
            icon: Symbols.person_rounded,
            required: true,
          ),
          LabeledField(
            key: const ValueKey('who-nick'),
            label: 'Biệt danh',
            hint: 'Nhập cách gọi khác',
            helper: 'Nhiều cách gọi thì cách nhau bằng dấu phẩy',
            controller: _nick,
            icon: Symbols.badge_rounded,
          ),
          FormError(_run.error),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('who-add'),
            onPressed: _run.busy ? null : _add,
            child: const Text('Đúng, thêm người này'),
          ),
        ],
      ],
    );
  }
}

/// "Theo người": who owes what in total.
class PeopleList extends ConsumerWidget {
  const PeopleList({super.key, required this.debts});
  final List<Debt> debts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final contacts = ref.watch(contactsProvider);
    final people = balancesOf(contacts.value ?? const <Contact>[], debts);
    final owesMe = people.fold<int>(0, (s, p) => s + p.owesMe);
    final iOwe = people.fold<int>(0, (s, p) => s + p.iOwe);
    Widget total(String label, int v) => ListTile(
      title: Text(label),
      trailing: Text(
        formatVnd(v),
        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          margin: const EdgeInsets.only(bottom: 16),
          color: context.pal.tint,
          child: Column(
            children: [
              total('Mọi người nợ bạn', owesMe),
              total('Bạn nợ mọi người', iOwe),
            ],
          ),
        ),
        if (contacts.isLoading && people.isEmpty)
          const Center(child: CircularProgressIndicator())
        else if (people.isEmpty)
          const EmptyState(
            embedded: true,
            icon: Symbols.group_rounded,
            title: 'Chưa có người nào',
            hint: 'Thêm công nợ hoặc chia tiền, người liên quan sẽ hiện ở đây.',
          ),
        for (final p in people)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              key: ValueKey('person-${p.contact.id}'),
              onTap: () => showFormSheet<void>(
                context,
                (_) => _PersonSheet(contactId: p.contact.id),
              ),
              leading: PersonAvatar(name: p.contact.alias, size: 42),
              title: Text(
                p.contact.alias,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                [
                  if (nicknamesOf(p.contact.note).isNotEmpty)
                    nicknamesOf(p.contact.note).join(', '),
                  if (p.owesMe > 0) 'Nợ bạn ${formatVnd(p.owesMe)}',
                  if (p.iOwe > 0) 'Bạn nợ ${formatVnd(p.iOwe)}',
                  if (p.owesMe == 0 && p.iOwe == 0) 'Không còn nợ',
                ].join('\n'),
              ),
              trailing: const Icon(Symbols.chevron_right_rounded),
            ),
          ),
      ],
    );
  }
}

/// One person: name, nicknames, totals and every debt or shared bill with them.
class _PersonSheet extends ConsumerStatefulWidget {
  const _PersonSheet({required this.contactId});
  final String contactId;
  @override
  ConsumerState<_PersonSheet> createState() => _PersonSheetState();
}

class _PersonSheetState extends ConsumerState<_PersonSheet> {
  late final FormRunner _run = FormRunner(setState);
  final _name = TextEditingController();
  final _nick = TextEditingController();
  bool _filled = false;

  @override
  void dispose() {
    _name.dispose();
    _nick.dispose();
    super.dispose();
  }

  Future<void> _save(Contact c) async {
    final name = _name.text.trim();
    if (name.isEmpty || name.length > 80) {
      setState(() => _run.error = 'Nhập tên người, tối đa 80 ký tự.');
      return;
    }
    final ok = await _run.run(() async {
      await ref.read(apiProvider).command('CONTACT_UPDATE', {
        'contact_id': c.id,
        'expected_version': c.version,
        'alias': name,
        'note': noteWithNicknames(c.note, _nick.text.split(',')),
      }, commandId: ApiClient.newId());
    });
    if (ok && mounted) {
      refreshPlanning(ref);
      showSnack(context, 'Đã lưu.');
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final contacts = ref.watch(contactsProvider).value ?? const <Contact>[];
    final debts = ref.watch(debtsProvider).value ?? const <Debt>[];
    final p = balancesOf(
      contacts,
      debts,
    ).where((x) => x.contact.id == widget.contactId).firstOrNull;
    if (p == null) return const Center(child: CircularProgressIndicator());
    if (!_filled) {
      _filled = true;
      _name.text = p.contact.alias;
      _nick.text = nicknamesOf(p.contact.note).join(', ');
    }
    final list = [...p.debts]
      ..sort((a, b) => (b.isOpen ? 1 : 0).compareTo(a.isOpen ? 1 : 0));
    final remind = list.where((d) => d.isOpen && d.isReceivable).firstOrNull;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          p.contact.alias,
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 4),
        Text('Nợ bạn ${formatVnd(p.owesMe)}'),
        Text('Bạn nợ ${formatVnd(p.iOwe)}'),
        const SizedBox(height: 12),
        LabeledField(
          label: 'Tên',
          hint: 'Nhập tên người',
          controller: _name,
          icon: Symbols.person_rounded,
          required: true,
        ),
        LabeledField(
          key: const ValueKey('person-nick'),
          label: 'Biệt danh',
          hint: 'Nhập cách gọi khác',
          helper: 'Nhiều cách gọi thì cách nhau bằng dấu phẩy',
          controller: _nick,
          icon: Symbols.badge_rounded,
        ),
        FormError(_run.error),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('person-save'),
          onPressed: _run.busy ? null : () => _save(p.contact),
          child: const Text('Lưu'),
        ),
        if (remind != null) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => openReminder(context, remind.id),
            icon: const Icon(Symbols.send_rounded),
            label: const Text('Nhắc nợ'),
          ),
        ],
        if (list.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text(
            'Các khoản và lần chia tiền',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          for (final d in list)
            ListTile(
              contentPadding: EdgeInsets.zero,
              onTap: () => openDebt(context, d.id),
              leading: Icon(
                d.isReceivable
                    ? Symbols.south_west_rounded
                    : Symbols.north_east_rounded,
                color: d.isReceivable ? MomaColors.income : MomaColors.expense,
              ),
              title: Text(
                (d.note ?? '').trim().isNotEmpty
                    ? d.note!.trim()
                    : (d.isReceivable ? 'Cho vay' : 'Đi vay'),
              ),
              subtitle: Text(
                [
                  if (d.originatedAt != null)
                    isoDateVi(
                      d.originatedAt!.toIso8601String().substring(0, 10),
                    ),
                  d.isOpen ? 'Còn ${formatVnd(d.remaining)}' : 'Đã xong',
                ].join('\n'),
              ),
              trailing: Text(formatVnd(d.principal)),
            ),
        ],
      ],
    );
  }
}
