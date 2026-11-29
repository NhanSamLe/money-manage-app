-- MoMa migration 030: transaction search with ledger totals, one transaction by id, and safe fixes for money MoMa
-- recorded automatically (product review 2026-11-29: TX-01, TX-02, TX-04, AUTO-04).
--
-- 1. pf_private.tx_json: one row shape for every transaction read (pf_read_transactions 015 fields) plus
--    pair_id (the automatic / accepted own-account transfer this transaction is), merge_id (the merge that kept it),
--    flow ('in' / 'out' for adjustments and opening balances) and excluded (taken out of income / spending, see 5).
-- 2. pf_tx_search: server-side filters, search, keyset paging, totals and per-type counts. Rule (TX-02): totals never
--    count a cancelled (VOID) transaction or the original of an edited one (also VOID); include_void only shows them
--    in the list. Totals come from the ledger with the same rule as the dashboard (migration 028): money-out /
--    money-in with or without a category, adjustments excluded.
-- 3. pf_tx_get: one transaction by id plus the one in effect now (after an edit, a pairing, a merge or an undo).
-- 4. Reversing (TX_REVERSE, and TX_CORRECT which reverses first) a transaction that is the result of an automatic /
--    accepted transfer pairing or the kept side of a merge is refused: TRANSFER_PAIRED / SAME_PAYMENT_MERGED. Those
--    have their own "Tách ra" (undo); voiding the transfer alone lost both sides and the balance drifted from the
--    bank. pf_transfer_undo itself reverses the transfer, so it runs with a transaction-local flag.
-- 5. pf_tx_exclude ("Không tính vào thu chi"): the money really moved, so the account balance must keep matching the
--    bank. The transaction is replaced (same id chain as an edit: related_tx_id) by an ADJUSTMENT that posts the same
--    amount on the same account against SYS_ADJUSTMENT_IN / SYS_ADJUSTMENT_OUT. Every total (dashboard, budgets,
--    insights, plans, monthly stats, search) already skips those accounts, and the balance does not move. Undo =
--    TX_CORRECT of the adjustment back to money-in / money-out.
-- 6. pf_same_payment_manual / pf_transfer_manual ("Trùng với khoản khác" / "Chuyển giữa tài khoản của tôi"): the
--    owner picks the other copy / the other side, booked like an accepted suggestion (CONFIRMED, same undo).
--    *_candidates list what can be picked.
-- Server role only.
begin;

-- ---------------------------------------------------------------- 1. row shape
create function pf_private.tx_json(t public.pf_tx) returns jsonb
language sql stable set search_path = pg_catalog, public as $$
  select jsonb_build_object(
    'id', t.id, 'kind', t.kind, 'status', t.status, 'effective_at', t.effective_at, 'amount', t.amount::text,
    'fee', t.fee::text, 'account_id', t.account_id, 'to_account_id', t.to_account_id, 'category_id', t.category_id,
    'merchant', t.merchant, 'note', t.note, 'version', t.version, 'related_tx_id', t.related_tx_id,
    'contact_id', t.contact_id, 'source', t.source,
    'debt_linked', exists (select 1 from public.pf_debt d where d.origin_tx_id = t.id)
                   or exists (select 1 from public.pf_debt_payment dp where dp.tx_id = t.id),
    'debt_id', coalesce((select d.id from public.pf_debt d where d.origin_tx_id = t.id),
                        (select dp.debt_id from public.pf_debt_payment dp where dp.tx_id = t.id limit 1)),
    'ai', (select jsonb_build_object('status', k.status, 'category_id', k.category_id, 'confidence', k.confidence,
                                     'method', k.method, 'merchant', k.merchant)
             from public.pf_tx_classification k where k.tx_id = t.id),
    'pair_id', (select p.id from public.pf_transfer_pair p
                 where p.transfer_tx = t.id and p.state in ('AUTO', 'CONFIRMED') limit 1),
    'merge_id', (select s.id from public.pf_same_payment s
                  where s.keep_tx = t.id and s.state in ('AUTO', 'CONFIRMED') limit 1),
    'flow', case when t.kind in ('ADJUSTMENT', 'OPENING') then
              (select case when e.signed_amount::numeric >= 0 then 'in' else 'out' end
                 from public.pf_entry e join public.pf_account a on a.ledger_account_id = e.ledger_account_id
                where e.journal_id = t.current_journal_id and a.id = t.account_id limit 1) end,
    'excluded', t.kind = 'ADJUSTMENT' and t.related_tx_id is not null)
$$;

create or replace function public.pf_read_transactions(p_owner uuid, p_limit integer, p_before_at timestamptz default null, p_before_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare lim integer := least(greatest(coalesce(p_limit, 50), 1), 100);
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(pf_private.tx_json(x) order by x.effective_at desc, x.id desc)
    from public.pf_tx x
   where x.id in (select t.id from public.pf_tx t
                   where t.owner_id = p_owner and t.status in ('POSTED', 'VOID')
                     and (p_before_at is null or (t.effective_at, t.id) < (p_before_at, p_before_id))
                   order by t.effective_at desc, t.id desc limit lim)), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- 2. search
-- p: {from?, to? (timestamps, to exclusive), kinds? ['EXPENSE' (+ unclassified money-out), 'INCOME' (+ money-in),
--     'TRANSFER', any other kind], categories? (a parent also matches its children), accounts? (either side),
--     sources?, q? (merchant, note, category, account; 3+ digits also match the amount), include_void?,
--     oldest_first?, cursor_at?, cursor_id?, limit? (1-100, default 50)}
-- Returns {items, has_more, next: {at, id} | null, totals: {income, expense, count (posted rows counted)},
-- counts: {all, expense, income, transfer}} (rows listed, cancelled included only with include_void; counts ignore
-- the kinds filter, for the type chips).
create function public.pf_tx_search(p_owner uuid, p jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare
  lim integer := least(greatest(coalesce((p->>'limit')::integer, 50), 1), 100);
  t_from timestamptz := nullif(p->>'from', '')::timestamptz;
  t_to timestamptz := nullif(p->>'to', '')::timestamptz;
  kinds text[]; cats uuid[]; accs uuid[]; srcs text[];
  q text := nullif(btrim(coalesce(p->>'q', '')), '');
  qn text; qd text;
  with_void boolean := coalesce((p->>'include_void')::boolean, false);
  asc_order boolean := coalesce((p->>'oldest_first')::boolean, false);
  c_at timestamptz := nullif(p->>'cursor_at', '')::timestamptz;
  c_id uuid := nullif(p->>'cursor_id', '')::uuid;
  bids uuid[]; ids uuid[]; page uuid[]; more boolean; last public.pf_tx; res jsonb;
begin
  perform pf_private.assert_owner(p_owner);
  if t_from is not null and t_to is not null and t_to < t_from then perform pf_private.err('VALIDATION_FAILED'); end if;
  if (c_at is null) <> (c_id is null) then perform pf_private.err('VALIDATION_FAILED'); end if;
  if jsonb_typeof(p->'kinds') = 'array' and jsonb_array_length(p->'kinds') > 0 then
    select array_agg(distinct k) into kinds
      from jsonb_array_elements_text(p->'kinds') g(v)
      cross join lateral unnest(case g.v when 'EXPENSE' then array['EXPENSE', 'UNKNOWN_DEBIT']
                                         when 'INCOME' then array['INCOME', 'UNKNOWN_CREDIT'] else array[g.v] end) k;
  end if;
  if jsonb_typeof(p->'categories') = 'array' and jsonb_array_length(p->'categories') > 0 then
    select array_agg(v::uuid) into cats from jsonb_array_elements_text(p->'categories') v;
  end if;
  if jsonb_typeof(p->'accounts') = 'array' and jsonb_array_length(p->'accounts') > 0 then
    select array_agg(v::uuid) into accs from jsonb_array_elements_text(p->'accounts') v;
  end if;
  if jsonb_typeof(p->'sources') = 'array' and jsonb_array_length(p->'sources') > 0 then
    select array_agg(v) into srcs from jsonb_array_elements_text(p->'sources') v;
  end if;
  if q is not null then
    qn := pf_private.ai_norm(q);
    qd := regexp_replace(q, '[^0-9]', '', 'g');
    if length(qd) < 3 then qd := null; end if;
    if coalesce(qn, '') = '' and qd is null then q := null; end if;
  end if;

  -- every transaction matching the filters except the type (for the chips), then the type
  select coalesce(array_agg(x.id), '{}') into bids
    from public.pf_tx x
    left join public.pf_category c on c.id = x.category_id
    left join public.pf_account a on a.id = x.account_id
    left join public.pf_account a2 on a2.id = x.to_account_id
   where x.owner_id = p_owner and x.status in ('POSTED', 'VOID') and x.kind <> 'OPENING'
     and (with_void or x.status = 'POSTED')
     and (t_from is null or x.effective_at >= t_from) and (t_to is null or x.effective_at < t_to)
     and (cats is null or x.category_id = any(cats) or c.parent_id = any(cats))
     and (accs is null or x.account_id = any(accs) or x.to_account_id = any(accs))
     and (srcs is null or x.source = any(srcs))
     and (q is null
          or (coalesce(qn, '') <> '' and position(qn in pf_private.ai_norm(concat_ws(' ', x.merchant, x.note, c.name,
                a.name, a.institution, a2.name, a2.institution))) > 0)
          or (qd is not null and x.amount::text like '%' || qd || '%'));

  select coalesce(array_agg(b.id), '{}') into ids from public.pf_tx b
   where b.id = any(bids) and (kinds is null or b.kind::text = any(kinds));

  select coalesce(array_agg(s.id order by s.n), '{}') into page from (
    select b.id, row_number() over (order by
             case when asc_order then b.effective_at end asc, case when asc_order then b.id end asc,
             case when not asc_order then b.effective_at end desc, case when not asc_order then b.id end desc) as n
      from public.pf_tx b
     where b.id = any(ids)
       and (c_at is null or (asc_order and (b.effective_at, b.id) > (c_at, c_id))
                         or (not asc_order and (b.effective_at, b.id) < (c_at, c_id)))) s
   where s.n <= lim + 1;
  more := coalesce(array_length(page, 1), 0) > lim;
  if more then page := page[1:lim]; end if;
  if coalesce(array_length(page, 1), 0) > 0 then
    select * into last from public.pf_tx where id = page[array_length(page, 1)];
  end if;

  select jsonb_build_object(
    'items', coalesce((select jsonb_agg(pf_private.tx_json(x) order by array_position(page, x.id))
                         from public.pf_tx x where x.id = any(page)), '[]'::jsonb),
    'has_more', more,
    'next', case when more then jsonb_build_object('at', last.effective_at, 'id', last.id) end,
    'totals', (select jsonb_build_object(
                 'income', coalesce(-sum(e.signed_amount::numeric) filter (where f.cls = 'INCOME'), 0)::text,
                 'expense', coalesce(sum(e.signed_amount::numeric) filter (where f.cls = 'EXPENSE'), 0)::text)
                 from public.pf_tx t
                 join public.pf_journal j on j.tx_id = t.id and j.posted
                 join public.pf_entry e on e.journal_id = j.id
                 join public.pf_ledger_account a on a.id = e.ledger_account_id
                 cross join lateral (select case a.code when 'SYS_SUSPENSE_DEBIT' then 'EXPENSE'
                                                        when 'SYS_SUSPENSE_CREDIT' then 'INCOME' else a.class::text end as cls) f
                where t.id = any(ids) and t.status = 'POSTED'
                  and a.code not in ('SYS_ADJUSTMENT_IN', 'SYS_ADJUSTMENT_OUT'))
              || jsonb_build_object('count', (select count(*) from public.pf_tx t where t.id = any(ids) and t.status = 'POSTED')),
    'counts', (select jsonb_build_object(
                 'all', count(*),
                 'expense', count(*) filter (where b.kind in ('EXPENSE', 'UNKNOWN_DEBIT')),
                 'income', count(*) filter (where b.kind in ('INCOME', 'UNKNOWN_CREDIT')),
                 'transfer', count(*) filter (where b.kind = 'TRANSFER'))
                 from public.pf_tx b where b.id = any(bids)))
    into res;
  return res;
end $$;

-- ---------------------------------------------------------------- 3. one transaction
-- {tx, current}: current follows a cancelled transaction to what replaced it (edit, pairing, merge, undo), preferring
-- one still posted. Null when the id is not the owner's.
create function public.pf_tx_get(p_owner uuid, p_tx uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare t public.pf_tx; cur public.pf_tx; nxt uuid; seen uuid[] := '{}'; i integer := 0;
begin
  perform pf_private.assert_owner(p_owner);
  select * into t from public.pf_tx where id = p_tx and owner_id = p_owner and status in ('POSTED', 'VOID');
  if not found then return null; end if;
  cur := t;
  while cur.status = 'VOID' and i < 10 loop
    i := i + 1;
    seen := seen || cur.id;
    select x.id into nxt from public.pf_tx x
     where x.owner_id = p_owner and x.status in ('POSTED', 'VOID') and not (x.id = any(seen)) and x.id in (
             select y.id from public.pf_tx y where y.owner_id = p_owner and y.related_tx_id = cur.id
             union all
             select p.transfer_tx from public.pf_transfer_pair p
              where p.owner_id = p_owner and p.state in ('AUTO', 'CONFIRMED') and cur.id in (p.out_tx, p.in_tx)
             union all
             select s.keep_tx from public.pf_same_payment s
              where s.owner_id = p_owner and s.state in ('AUTO', 'CONFIRMED') and s.dup_tx = cur.id
             union all
             select unnest(array[p.restored_out, p.restored_in]) from public.pf_transfer_pair p
              where p.owner_id = p_owner and p.state = 'REJECTED' and p.transfer_tx = cur.id
             union all
             select s.restored_dup from public.pf_same_payment s
              where s.owner_id = p_owner and s.state = 'REJECTED' and s.dup_tx = cur.id)
     order by (x.status = 'POSTED') desc, x.effective_at desc, x.id
     limit 1;
    exit when nxt is null;
    select * into cur from public.pf_tx where id = nxt;
    nxt := null;
  end loop;
  return jsonb_build_object('tx', pf_private.tx_json(t), 'current', pf_private.tx_json(cur));
end $$;

-- ---------------------------------------------------------------- 4. no plain reversal of a pairing / merge result
-- Migration 003's body + the two refusals (skipped while pf_transfer_undo reverses the transfer it owns).
create or replace function pf_private.cmd_tx_reverse(p_owner uuid, p jsonb) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare t public.pf_tx; rj uuid; lines jsonb; seq bigint; reason text := coalesce(p->>'reason', '');
begin
  if length(btrim(reason)) = 0 then perform pf_private.err('REASON_REQUIRED'); end if;
  select * into t from public.pf_tx where id = (p->>'tx_id')::uuid and owner_id = p_owner for update;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if t.version <> (p->>'expected_version')::integer then perform pf_private.err('VERSION_CONFLICT'); end if;
  if t.status <> 'POSTED' or t.current_journal_id is null then perform pf_private.err('INVALID_STATE'); end if;
  if exists (select 1 from public.pf_debt where origin_tx_id = t.id) or exists (select 1 from public.pf_debt_payment where tx_id = t.id) then
    perform pf_private.err('DEBT_LINKED');
  end if;
  if coalesce(current_setting('moma.pair_undo', true), '') <> 'on' then
    if exists (select 1 from public.pf_transfer_pair where transfer_tx = t.id and state in ('AUTO', 'CONFIRMED')) then
      perform pf_private.err('TRANSFER_PAIRED');
    end if;
    if exists (select 1 from public.pf_same_payment where keep_tx = t.id and state in ('AUTO', 'CONFIRMED')) then
      perform pf_private.err('SAME_PAYMENT_MERGED');
    end if;
  end if;
  select jsonb_agg(jsonb_build_object('ledger_account_id', ledger_account_id, 'signed_amount', (-signed_amount)::text, 'memo', 'Đảo bút toán') order by line_no)
    into lines from public.pf_entry where journal_id = t.current_journal_id;
  rj := pf_private.post_journal(p_owner, t.id, (select effective_at from public.pf_journal where id = t.current_journal_id), 'REVERSAL', lines, t.current_journal_id);
  update public.pf_tx set status = 'VOID', version = version + 1, updated_at = now() where id = t.id returning version into t.version;
  insert into public.pf_audit(owner_id, actor, action, target_id, after_safe) values (p_owner, 'owner', 'TX_REVERSE', t.id, jsonb_build_object('reason', left(reason, 200)));
  seq := pf_private.touch_change(p_owner, 'transaction', t.id, t.version);
  return jsonb_build_object('tx_id', t.id, 'reversal_journal_id', rj, 'change_seq', seq);
end $$;

-- Migration 010's undo, with the flag around its own reversal of the transfer.
create or replace function public.pf_transfer_undo(p_owner uuid, p_pair uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare p public.pf_transfer_pair; t public.pf_tx; o public.pf_tx; i public.pf_tx; ro uuid; ri uuid;
begin
  perform pf_private.assert_owner(p_owner);
  perform pg_advisory_xact_lock(hashtext('moma-transfer-pair'), hashtext(p_owner::text));
  select * into p from public.pf_transfer_pair where id = p_pair and owner_id = p_owner for update;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if p.state not in ('AUTO', 'CONFIRMED') then perform pf_private.err('INVALID_STATE'); end if;
  select * into t from public.pf_tx where id = p.transfer_tx and owner_id = p_owner for update;
  if not found or t.status <> 'POSTED' then perform pf_private.err('INVALID_STATE'); end if;
  perform set_config('moma.pair_undo', 'on', true);
  perform pf_private.cmd_tx_reverse(p_owner, jsonb_build_object('tx_id', t.id, 'reason', 'Tách lại thành hai giao dịch', 'expected_version', t.version));
  perform set_config('moma.pair_undo', 'off', true);
  if p.out_tx is not null then
    select * into o from public.pf_tx where id = p.out_tx;
    ro := pf_private.transfer_restore(p_owner, o);
  end if;
  if p.in_tx is not null then
    select * into i from public.pf_tx where id = p.in_tx;
    ri := pf_private.transfer_restore(p_owner, i);
  end if;
  update public.pf_transfer_pair set state = 'REJECTED', restored_out = ro, restored_in = ri, decided_at = now() where id = p.id;
  insert into public.pf_audit(owner_id, actor, action, target_id, after_safe)
    values (p_owner, 'owner', 'TRANSFER_PAIR_UNDO', p.id, jsonb_build_object('transfer_tx', t.id, 'out_tx', ro, 'in_tx', ri));
  return jsonb_build_object('pair_id', p.id, 'state', 'REJECTED', 'voided_transfer_tx_id', t.id, 'out_tx_id', ro, 'in_tx_id', ri);
end $$;

-- ---------------------------------------------------------------- 5. "Không tính vào thu chi"
create function public.pf_tx_exclude(p_owner uuid, p_tx uuid, p_version integer) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare t public.pf_tx; acc public.pf_account; line bigint; nt uuid := gen_random_uuid(); j uuid; seq bigint;
begin
  perform pf_private.assert_owner(p_owner);
  perform pg_advisory_xact_lock(hashtext('moma-transfer-pair'), hashtext(p_owner::text));
  select * into t from public.pf_tx where id = p_tx and owner_id = p_owner for update;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if t.kind not in ('EXPENSE', 'INCOME', 'UNKNOWN_DEBIT', 'UNKNOWN_CREDIT') then perform pf_private.err('INVALID_STATE'); end if;
  -- refusals (version, state, debt, split, pairing, merge) come from the reversal
  perform pf_private.cmd_tx_reverse(p_owner, jsonb_build_object('tx_id', t.id, 'reason', 'Không tính vào thu chi', 'expected_version', p_version));
  select * into acc from public.pf_account where id = t.account_id;
  line := case when t.kind in ('INCOME', 'UNKNOWN_CREDIT') then t.amount else -t.amount end;
  insert into public.pf_tx(id, owner_id, kind, status, effective_at, account_id, amount, note, merchant, contact_id, related_tx_id, source)
    values (nt, p_owner, 'ADJUSTMENT', 'DRAFT', t.effective_at, t.account_id, t.amount, t.note, t.merchant, t.contact_id, t.id, t.source);
  j := pf_private.post_journal(p_owner, nt, t.effective_at, 'ORIGINAL', jsonb_build_array(
    jsonb_build_object('ledger_account_id', acc.ledger_account_id, 'signed_amount', line::text),
    jsonb_build_object('ledger_account_id', pf_private.sys_ledger(p_owner, case when line > 0 then 'SYS_ADJUSTMENT_IN' else 'SYS_ADJUSTMENT_OUT' end),
                       'signed_amount', (-line)::text)));
  update public.pf_tx set status = 'POSTED', current_journal_id = j, version = version + 1 where id = nt;
  update public.pf_tx_attachment set tx_id = nt where tx_id = t.id and owner_id = p_owner; -- pictures stay with the live row
  insert into public.pf_audit(owner_id, actor, action, target_id, after_safe)
    values (p_owner, 'owner', 'TX_EXCLUDE', nt, jsonb_build_object('voided_tx', t.id));
  seq := pf_private.touch_change(p_owner, 'transaction', nt, 2);
  return jsonb_build_object('tx_id', nt, 'voided_tx_id', t.id, 'change_seq', seq);
end $$;

-- ---------------------------------------------------------------- 6. owner-picked merge / transfer
-- Other copies of p_tx the owner can merge with: same direction and amount, within 3 days, mergeable.
create function public.pf_same_payment_manual_candidates(p_owner uuid, p_tx uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare x public.pf_tx;
begin
  perform pf_private.assert_owner(p_owner);
  select * into x from public.pf_tx where id = p_tx and owner_id = p_owner;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if not pf_private.same_leg_ok(x) then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(pf_private.tx_json(y) order by abs(extract(epoch from y.effective_at - x.effective_at)), y.id)
    from (select y.* from public.pf_tx y
           where y.owner_id = p_owner and y.id <> x.id and y.amount = x.amount
             and (y.kind in ('EXPENSE', 'UNKNOWN_DEBIT')) = (x.kind in ('EXPENSE', 'UNKNOWN_DEBIT'))
             and y.effective_at between x.effective_at - interval '3 days' and x.effective_at + interval '3 days'
             and pf_private.same_leg_ok(y)
           order by abs(extract(epoch from y.effective_at - x.effective_at)), y.id limit 10) y), '[]'::jsonb);
end $$;

create function public.pf_same_payment_manual(p_owner uuid, p_a uuid, p_b uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare x public.pf_tx; y public.pf_tx; k uuid; d uuid; res jsonb; sid uuid;
begin
  perform pf_private.assert_owner(p_owner);
  if p_a is null or p_b is null or p_a = p_b then perform pf_private.err('VALIDATION_FAILED'); end if;
  perform pg_advisory_xact_lock(hashtext('moma-transfer-pair'), hashtext(p_owner::text));
  select * into x from public.pf_tx where id = p_a and owner_id = p_owner;
  select * into y from public.pf_tx where id = p_b and owner_id = p_owner;
  if x.id is null or y.id is null then perform pf_private.err('NOT_FOUND'); end if;
  if pf_private.same_keep_first(x, y) then k := x.id; d := y.id; else k := y.id; d := x.id; end if;
  res := pf_private.same_merge(p_owner, k, d); -- INVALID_STATE: different amount / direction, or not mergeable
  insert into public.pf_same_payment(owner_id, keep_tx, dup_tx, state, score, hints, keep_before, keep_after, moved_attachments, decided_at)
    values (p_owner, k, d, 'CONFIRMED', 100, array['manual'], res->'keep_before', res->'keep_after',
            coalesce((select array_agg(value::uuid) from jsonb_array_elements_text(res->'moved')), '{}'), now())
    on conflict (keep_tx, dup_tx) do update set state = 'CONFIRMED', score = 100, hints = array['manual'],
      keep_before = excluded.keep_before, keep_after = excluded.keep_after, moved_attachments = excluded.moved_attachments,
      restored_dup = null, decided_at = now()
    returning id into sid;
  update public.pf_same_payment set state = 'REJECTED', decided_at = now()
   where owner_id = p_owner and state = 'SUGGESTED' and id <> sid and (keep_tx in (k, d) or dup_tx in (k, d));
  insert into public.pf_audit(owner_id, actor, action, target_id, after_safe)
    values (p_owner, 'owner', 'SAME_PAYMENT_MANUAL', k, jsonb_build_object('dup_tx', d));
  return jsonb_build_object('id', sid, 'state', 'CONFIRMED', 'keep_tx_id', k, 'dup_tx_id', d);
end $$;

-- The other side of an own-account transfer the owner can pick: opposite direction, same amount, another account,
-- within 3 days, not already paired.
create function public.pf_transfer_manual_candidates(p_owner uuid, p_tx uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare x public.pf_tx;
begin
  perform pf_private.assert_owner(p_owner);
  select * into x from public.pf_tx where id = p_tx and owner_id = p_owner;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if not pf_private.transfer_leg_ok(x) then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(pf_private.tx_json(y) order by abs(extract(epoch from y.effective_at - x.effective_at)), y.id)
    from (select y.* from public.pf_tx y
           where y.owner_id = p_owner and y.id <> x.id and y.amount = x.amount and y.account_id <> x.account_id
             and (y.kind in ('EXPENSE', 'UNKNOWN_DEBIT')) <> (x.kind in ('EXPENSE', 'UNKNOWN_DEBIT'))
             and y.effective_at between x.effective_at - interval '3 days' and x.effective_at + interval '3 days'
             and pf_private.transfer_leg_ok(y)
             and not exists (select 1 from public.pf_transfer_pair p where p.state in ('AUTO', 'CONFIRMED') and y.id in (p.out_tx, p.in_tx))
           order by abs(extract(epoch from y.effective_at - x.effective_at)), y.id limit 10) y), '[]'::jsonb);
end $$;

-- p: {other_tx_id} (both sides were recorded) or {account_id} (only this side was: the other is that own account).
create function public.pf_transfer_manual(p_owner uuid, p_tx uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare x public.pf_tx; y public.pf_tx; o uuid; i uuid; tid uuid; pid uuid; other uuid := nullif(p->>'account_id', '')::uuid;
        x_in boolean;
begin
  perform pf_private.assert_owner(p_owner);
  perform pg_advisory_xact_lock(hashtext('moma-transfer-pair'), hashtext(p_owner::text));
  select * into x from public.pf_tx where id = p_tx and owner_id = p_owner;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  x_in := x.kind in ('INCOME', 'UNKNOWN_CREDIT');
  if nullif(p->>'other_tx_id', '') is not null then
    select * into y from public.pf_tx where id = (p->>'other_tx_id')::uuid and owner_id = p_owner;
    if not found then perform pf_private.err('NOT_FOUND'); end if;
    if x_in then o := y.id; i := x.id; else o := x.id; i := y.id; end if;
    tid := pf_private.transfer_convert(p_owner, o, i); -- INVALID_STATE: same direction / amount / account
    insert into public.pf_transfer_pair(owner_id, out_tx, in_tx, transfer_tx, state, score, hints, decided_at)
      values (p_owner, o, i, tid, 'CONFIRMED', 100, array['manual'], now())
      on conflict (out_tx, in_tx) do update set state = 'CONFIRMED', transfer_tx = tid, score = 100, hints = array['manual'],
        restored_out = null, restored_in = null, decided_at = now()
      returning id into pid;
    update public.pf_transfer_pair set state = 'REJECTED', decided_at = now()
     where owner_id = p_owner and state = 'SUGGESTED' and id <> pid and (out_tx in (o, i) or in_tx in (o, i));
  elsif other is not null then
    if not exists (select 1 from public.pf_account where id = other and owner_id = p_owner and not archived) then
      perform pf_private.err('NOT_FOUND');
    end if;
    tid := pf_private.transfer_convert_single(p_owner, x.id, other); -- INVALID_STATE: same account / not a money-in/out
    insert into public.pf_transfer_pair(owner_id, out_tx, in_tx, synth_account, transfer_tx, state, score, hints, decided_at)
      values (p_owner, case when x_in then null else x.id end, case when x_in then x.id else null end, other, tid,
              'CONFIRMED', 100, array['manual', 'single_leg'], now())
      returning id into pid;
    update public.pf_transfer_pair set state = 'REJECTED', decided_at = now()
     where owner_id = p_owner and state = 'SUGGESTED' and id <> pid and x.id in (out_tx, in_tx);
  else
    perform pf_private.err('VALIDATION_FAILED');
  end if;
  insert into public.pf_audit(owner_id, actor, action, target_id, after_safe)
    values (p_owner, 'owner', 'TRANSFER_PAIR_MANUAL', pid, jsonb_build_object('transfer_tx', tid));
  return jsonb_build_object('pair_id', pid, 'state', 'CONFIRMED', 'transfer_tx_id', tid);
end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'pf\_%' escape '\' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;
revoke all on all functions in schema pf_private from public, anon, authenticated, service_role;

commit;
