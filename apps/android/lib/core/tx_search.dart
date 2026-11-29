import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'models.dart';
import 'money/money.dart';
import 'network/api_client.dart';
import 'outbox.dart';
import 'providers.dart';

/// What the "Giao dịch" screen asks the server for (GET /transactions with filters, migration 030). Days are the
/// owner's local days, both ends included.
class TxQuery {
  const TxQuery({
    this.kind = 'ALL',
    this.from,
    this.to,
    this.categoryId = '',
    this.accountId = '',
    this.q = '',
    this.showVoid = false,
    this.oldestFirst = false,
  });

  final String kind; // ALL EXPENSE INCOME TRANSFER
  final DateTime? from;
  final DateTime? to;
  final String categoryId;
  final String accountId;
  final String q;
  final bool showVoid;
  final bool oldestFirst;

  Map<String, String> toParams() {
    final p = <String, String>{'include_void': showVoid ? '1' : '0'};
    if (kind != 'ALL') p['kinds'] = kind;
    final f = from, t = to;
    if (f != null) {
      p['from'] = DateTime(f.year, f.month, f.day).toUtc().toIso8601String();
    }
    if (t != null) {
      p['to'] = DateTime(t.year, t.month, t.day + 1).toUtc().toIso8601String();
    }
    if (categoryId.isNotEmpty) p['categories'] = categoryId;
    if (accountId.isNotEmpty) p['accounts'] = accountId;
    if (q.trim().isNotEmpty) p['q'] = q.trim();
    if (oldestFirst) p['oldest_first'] = '1';
    return p;
  }

  String get _key => jsonEncode(toParams());
  @override
  bool operator ==(Object other) => other is TxQuery && other._key == _key;
  @override
  int get hashCode => _key.hashCode;
}

/// One loaded result. [serverFiltered] false: the server could not search (offline or an older server), [items] is
/// then the plain newest-first list and the screen filters and totals it itself.
class TxSearch {
  const TxSearch({
    required this.items,
    required this.hasMore,
    required this.serverFiltered,
    this.nextCursor,
    this.income = 0,
    this.expense = 0,
    this.counts = const {},
  });
  final List<MomaTx> items;
  final bool hasMore;
  final bool serverFiltered;
  final String? nextCursor;

  /// Ledger totals of everything matching (not only the loaded page); cancelled rows never count.
  final int income;
  final int expense;

  /// Rows matching per type chip: all / expense / income / transfer.
  final Map<String, int> counts;

  TxSearch withMore(TxSearch next) => TxSearch(
    items: [...items, ...next.items],
    hasMore: next.hasMore,
    serverFiltered: serverFiltered,
    nextCursor: next.nextCursor,
    income: income,
    expense: expense,
    counts: counts,
  );
}

const _page = 50;

class TxSearchNotifier extends AsyncNotifier<TxSearch> {
  TxSearchNotifier(this.query);
  final TxQuery query;

  @override
  Future<TxSearch> build() async {
    try {
      return await _fetch(null);
    } on ApiException {
      // Offline / older server: the cached plain list, filtered on the phone (as before migration 030).
      final local = await ref.watch(transactionsProvider.future);
      return TxSearch(
        items: local.items,
        hasMore: local.hasMore,
        serverFiltered: false,
      );
    }
  }

  Future<TxSearch> _fetch(String? cursor) async {
    final params = {...query.toParams(), 'limit': '$_page'};
    if (cursor != null) params['cursor'] = cursor;
    final r = await ref
        .read(apiProvider)
        .getWithMeta('/transactions', query: params);
    if (r.meta['server_filter'] != true) {
      throw ApiException('NOT_SUPPORTED', 'Máy chủ chưa hỗ trợ tìm kiếm.');
    }
    final totals = (r.meta['totals'] as Map?)?.cast<String, dynamic>() ?? {};
    final counts = (r.meta['counts'] as Map?)?.cast<String, dynamic>() ?? {};
    final next = r.meta['next_cursor'] as String?;
    final pending = cursor == null && !query.oldestFirst
        ? pendingTransactions(ref.read(outboxProvider))
        : const <MomaTx>[];
    return TxSearch(
      items: [
        ...pending,
        for (final e in (r.data as List<dynamic>? ?? const []))
          MomaTx.fromJson((e as Map).cast<String, dynamic>()),
      ],
      hasMore: next != null,
      nextCursor: next,
      serverFiltered: true,
      income: parseVnd('${totals['income'] ?? '0'}'),
      expense: parseVnd('${totals['expense'] ?? '0'}'),
      counts: {
        for (final e in counts.entries) e.key: (e.value as num?)?.toInt() ?? 0,
      },
    );
  }

  Future<void> loadMore() async {
    final current = state.value;
    if (current == null || !current.hasMore) return;
    if (!current.serverFiltered) {
      await ref.read(transactionsProvider.notifier).loadMore();
      final local = ref.read(transactionsProvider).value;
      if (local != null) {
        state = AsyncData(
          TxSearch(
            items: local.items,
            hasMore: local.hasMore,
            serverFiltered: false,
          ),
        );
      }
      return;
    }
    state = AsyncData(current.withMore(await _fetch(current.nextCursor)));
  }
}

final txSearchProvider = AsyncNotifierProvider.autoDispose
    .family<TxSearchNotifier, TxSearch, TxQuery>(TxSearchNotifier.new);

/// One transaction by id and the one in effect now (GET /transactions/:id): opening a push or an old link shows the
/// transaction even when it is not in the loaded list, and an edited / merged one leads to what replaced it.
final txByIdProvider = FutureProvider.autoDispose
    .family<({MomaTx tx, MomaTx current})?, String>((ref, id) async {
      final data = await ref.watch(apiProvider).get('/transactions/$id');
      if (data is! Map) return null;
      final m = data.cast<String, dynamic>();
      final tx = MomaTx.fromJson((m['tx'] as Map).cast<String, dynamic>());
      final cur = m['current'] is Map
          ? MomaTx.fromJson((m['current'] as Map).cast<String, dynamic>())
          : tx;
      return (tx: tx, current: cur);
    });
