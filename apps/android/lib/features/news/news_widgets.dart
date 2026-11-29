import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/moma_theme.dart';
import '../../app/theme/palette.dart';
import '../../core/widgets.dart';
import 'news_data.dart';
import '../../core/ui/text_format.dart';

/// Opens an article. Until the app has a link opener, the default copies the link.
typedef OpenLink = Future<void> Function(BuildContext context, String url);

Future<void> copyLinkFallback(BuildContext context, String url) async {
  await Clipboard.setData(ClipboardData(text: url));
  if (context.mounted) showSnack(context, 'Đã sao chép link bài viết.');
}

/// Home card "Bản tin": top items of the latest runs + the market sentence.
class NewsHomeCard extends ConsumerWidget {
  const NewsHomeCard({
    super.key,
    this.max = 3,
    this.onOpenAll,
    this.onOpenLink = copyLinkFallback,
  });

  final int max;
  final VoidCallback? onOpenAll;
  final OpenLink onOpenLink;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = context.pal;
    final feed = ref.watch(newsTodayProvider).value;
    if (feed == null || !feed.available || feed.items.isEmpty) {
      return const SizedBox.shrink();
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      decoration: BoxDecoration(
        color: pal.surface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Symbols.newspaper_rounded, color: pal.accentInk),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Bản tin',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                    color: pal.ink,
                  ),
                ),
              ),
              if (onOpenAll != null)
                TextButton(
                  onPressed: onOpenAll,
                  child: const Text('Xem tất cả'),
                ),
            ],
          ),
          if (feed.marketNote.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              feed.marketNote,
              style: TextStyle(fontSize: 13, color: pal.muted, height: 1.4),
            ),
          ],
          const SizedBox(height: 6),
          for (final i in feed.items.take(max))
            NewsTile(item: i, compact: true, onOpenLink: onOpenLink),
        ],
      ),
    );
  }
}

/// Full list with "IT" and "Đời sống & tài chính" sections.
class NewsPage extends ConsumerWidget {
  const NewsPage({super.key, this.onOpenLink = copyLinkFallback});

  final OpenLink onOpenLink;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = context.pal;
    final async = ref.watch(newsTodayProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Bản tin hôm nay')),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(
          error: e,
          onRetry: () => ref.invalidate(newsTodayProvider),
        ),
        data: (feed) {
          if (!feed.available || feed.items.isEmpty) {
            return const EmptyState(
              icon: Symbols.newspaper_rounded,
              title: 'Chưa có bản tin',
              hint: 'Bản tin được tổng hợp lúc 6:30, 11:30 và 17:30 (cuối tuần 8:00 và 18:00).',
            );
          }
          return RefreshIndicator(
            onRefresh: () async => ref.invalidate(newsTodayProvider),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                if (feed.marketNote.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      feed.marketNote,
                      style: TextStyle(color: pal.muted, height: 1.4),
                    ),
                  ),
                if (feed.itItems.isNotEmpty) ...[
                  _Header('Công nghệ & lập trình', Symbols.code_rounded),
                  for (final i in feed.itItems)
                    NewsTile(item: i, onOpenLink: onOpenLink),
                ],
                if (feed.otherItems.isNotEmpty) ...[
                  _Header(
                    'Tài chính, đời sống, sức khỏe',
                    Symbols.public_rounded,
                  ),
                  for (final i in feed.otherItems)
                    NewsTile(item: i, onOpenLink: onOpenLink),
                ],
                const SizedBox(height: 8),
                Text(
                  'Tin chỉ được giữ 48 giờ. Bấm "Lưu" để giữ lại trong sổ tay.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: pal.hint),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text, this.icon);
  final String text;
  final IconData icon;
  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 14, 2, 8),
      child: Row(
        children: [
          Icon(icon, size: 20, color: pal.accentInk),
          const SizedBox(width: 8),
          Text(
            text,
            style: TextStyle(fontWeight: FontWeight.w800, color: pal.ink),
          ),
        ],
      ),
    );
  }
}

class NewsTile extends ConsumerStatefulWidget {
  const NewsTile({
    super.key,
    required this.item,
    this.compact = false,
    this.onOpenLink = copyLinkFallback,
  });

  final NewsItem item;
  final bool compact;
  final OpenLink onOpenLink;

  @override
  ConsumerState<NewsTile> createState() => _NewsTileState();
}

class _NewsTileState extends ConsumerState<NewsTile> {
  bool _saved = false;
  bool _hidden = false;

  Future<void> _open() async {
    await sendNewsSignal(ref, widget.item.topic, 'open');
    if (mounted) await widget.onOpenLink(context, widget.item.url);
  }

  Future<void> _save() async {
    final ok = await saveNewsItem(ref, widget.item);
    if (!mounted) return;
    setState(() => _saved = ok || _saved);
    showSnack(
      context,
      ok ? 'Đã lưu vào sổ tay.' : 'Chưa lưu được, thử lại sau.',
    );
  }

  Future<void> _skip() async {
    setState(() => _hidden = true);
    await sendNewsSignal(ref, widget.item.topic, 'skip');
  }

  @override
  Widget build(BuildContext context) {
    if (_hidden) return const SizedBox.shrink();
    final pal = context.pal;
    final i = widget.item;
    final meta = [
      i.source,
      i.topicLabel,
      if (i.verified && i.also > 0) '${i.also + 1} nguồn',
    ].where((s) => s.isNotEmpty).join(' - ');
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: widget.compact ? Colors.transparent : pal.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: _open,
        child: Padding(
          padding: EdgeInsets.all(widget.compact ? 6 : 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i.title,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                  color: pal.ink,
                ),
              ),
              if (i.summary.isNotEmpty && !widget.compact) ...[
                const SizedBox(height: 4),
                Text(
                  i.summary,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: pal.muted,
                    height: 1.4,
                  ),
                ),
              ],
              const SizedBox(height: 4),
              Text(meta, style: TextStyle(fontSize: 12, color: pal.hint)),
              if (i.note != null && !widget.compact)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    i.note!,
                    style: TextStyle(fontSize: 12, color: pal.warnInk),
                  ),
                ),
              if (!widget.compact)
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton.icon(
                      onPressed: _skip,
                      icon: const Icon(
                        Symbols.visibility_off_rounded,
                        size: 18,
                      ),
                      label: const Text('Bỏ qua'),
                    ),
                    TextButton.icon(
                      onPressed: _saved ? null : _save,
                      icon: Icon(
                        _saved
                            ? Symbols.bookmark_added_rounded
                            : Symbols.bookmark_add_rounded,
                        size: 18,
                      ),
                      label: Text(_saved ? 'Đã lưu' : 'Lưu'),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact market strip for the planning screen: SJC, world gold, USD, VN-Index with day change.
class MarketStrip extends ConsumerWidget {
  const MarketStrip({
    super.key,
    this.symbols = const ['GOLD_SJC', 'XAU', 'USDVND', 'VNINDEX'],
  });

  final List<String> symbols;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = context.pal;
    final view = ref.watch(marketProvider).value;
    if (view == null) return const SizedBox.shrink();
    final shown = [
      for (final s in symbols) ...view.indicators.where((i) => i.symbol == s),
    ];
    if (shown.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [for (final i in shown) _MarketChip(i)],
        ),
        const SizedBox(height: 6),
        Text(
          view.disclaimer,
          style: TextStyle(fontSize: 11.5, color: pal.hint),
        ),
      ],
    );
  }
}

class _MarketChip extends StatelessWidget {
  const _MarketChip(this.i);
  final MarketIndicator i;
  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final ch = i.change1d;
    final color = ch == null || ch == 0
        ? pal.muted
        : ch > 0
        ? MomaColors.income
        : MomaColors.expense;
    final sign = ch == null ? '' : (ch > 0 ? '+' : '');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: pal.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(i.label, style: TextStyle(fontSize: 12, color: pal.muted)),
          Text(
            i.display,
            style: TextStyle(fontWeight: FontWeight.w800, color: pal.ink),
          ),
          if (ch != null)
            Text(
              facts([
                '$sign${percentVi(ch, maxFrac: 2)}',
                if (!i.verified) '1 nguồn',
              ]),
              style: TextStyle(fontSize: 12, color: color),
            ),
        ],
      ),
    );
  }
}

/// "Sở thích tin tức": learned topic weights with one-tap undo of the last weekly change.
class NewsInterestsSection extends ConsumerWidget {
  const NewsInterestsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = context.pal;
    final list =
        ref.watch(newsInterestsProvider).value ?? const <NewsInterest>[];
    if (list.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Sở thích tin tức',
          style: TextStyle(fontWeight: FontWeight.w800, color: pal.ink),
        ),
        const SizedBox(height: 4),
        Text(
          'MoMa tự điều chỉnh mỗi tối Chủ nhật theo tin bạn mở, lưu hoặc bỏ qua.',
          style: TextStyle(fontSize: 12.5, color: pal.muted),
        ),
        const SizedBox(height: 8),
        for (final i in list)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Expanded(
                  flex: 5,
                  child: Text(i.label, style: TextStyle(color: pal.ink)),
                ),
                Expanded(
                  flex: 4,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: i.weight.clamp(0, 1),
                      minHeight: 8,
                      backgroundColor: pal.surfaceAlt,
                      color: pal.accentInk,
                    ),
                  ),
                ),
                SizedBox(
                  width: 92,
                  child: i.canUndo
                      ? TextButton(
                          onPressed: () => undoNewsInterest(ref, i.topic),
                          child: const Text('Hoàn tác'),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
