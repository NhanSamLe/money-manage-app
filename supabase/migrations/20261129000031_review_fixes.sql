-- MoMa migration 031: logic fixes from the product review of 2026-11-29 (docs/review/product-review-2026-11-29.md, D-034).
--
-- AUTO-01  A duplicate copy / a transfer leg may be merged or paired although one side is linked (recurring occurrence,
--          recurring / bill split). Only the side that goes away must be "clean"; its link moves to the side that stays
--          (same-payment) or is released (own-account transfer: a transfer is never "tiền nhà"). A leg linked to a
--          recurring payment is only SUGGESTED as a transfer, never paired automatically.
-- AUTO-02  Debt auto-settle waits for the 15-minute pairing window of captured money: inside the window collect_try
--          only suggests, the 15-minute sweep books the certain match afterwards. (The recurring split does the same
--          in the API: pf_split_context now returns created_at.)
-- AUTO-03  DEBT_CREATE / DEBT_REPAY accept from_tx_id: the captured transaction is reversed and booked again as the debt
--          principal / the repayment (same account, amount and time), never a second money movement.
-- CLS-01   (server side is migration 030 tx-edit: pf_transfer_manual, pf_tx_exclude; the transfer wrappers below make
--          a recurring-linked leg pairable there too.)
-- RPT-01   pf_report_period: per-day totals and income / spending by category for a period, from the ledger with the
--          same rules as pf_read_dashboard (028): suspense counts, adjustments and transfers do not, a split bill counts
--          only the owner's share, fees count.
-- AUTO-06  pf_push_allow: a daily cap (default 6) for pushes that are not money events, nothing non-urgent during the
--          quiet hours 23:00-06:59 (the item still lands in the in-app inbox).
--
-- Technique: functions whose behaviour only needs a guard or a post-step are renamed to *_core and wrapped under their
-- old name (PL/pgSQL resolves callees by name at run time, so every existing caller gets the wrapper). Redefined in
-- full: same_leg_ok (018), transfer_leg_ok (010), try_single_leg (018), pf_split_context (016). Server role only.
begin;

-- ======================================================================= link state of a money transaction
-- NONE | PROPOSED (a split proposal) | OCCURRENCE (settles a recurring occurrence) | SPLIT (an applied split: debts
-- were taken out of its cost) | LOCKED (debt principal / repayment, or a split whose debts already received money).
create function pf_private.tx_link(t public.pf_tx) returns text
language sql stable set search_path = pg_catalog, public as $$
  select case
    when exists (select 1 from public.pf_debt d where d.origin_tx_id = t.id)
      or exists (select 1 from public.pf_debt_payment p where p.tx_id = t.id) then 'LOCKED'
    when exists (select 1 from public.pf_split_application a
                  where a.tx_id = t.id and a.state = 'APPLIED'
                    and exists (select 1 from jsonb_array_elements(a.shares) x
                                  join public.pf_debt dd on dd.id = nullif(x->>'debt_id', '')::uuid
                                 where exists (select 1 from pf_private.debt_active_payments(dd.id)))) then 'LOCKED'
    when exists (select 1 from public.pf_split_application a where a.tx_id = t.id and a.state = 'APPLIED') then 'SPLIT'
    when exists (select 1 from public.pf_occurrence o where o.matched_tx_id = t.id) then 'OCCURRENCE'
    when exists (select 1 from public.pf_split_application a where a.tx_id = t.id and a.state = 'PROPOSED') then 'PROPOSED'
    else 'NONE' end
$$;

-- Drops the soft links of a transaction that is about to be reversed and booked as something else (transfer, debt,
-- excluded): its recurring occurrence is expected again, split proposals are dismissed. An applied split is refused.
create function pf_private.tx_release_links(p_owner uuid, p_tx uuid) returns void
language plpgsql set search_path = pg_catalog, public as $$
declare o public.pf_occurrence;
begin
  if exists (select 1 from public.pf_split_application a where a.tx_id = p_tx and a.state = 'APPLIED') then
    perform pf_private.err('SPLIT_LINKED');
  end if;
  update public.pf_split_application set state = 'DISMISSED', decided_at = now(), version = version + 1
   where tx_id = p_tx and owner_id = p_owner and state = 'PROPOSED';
  for o in update public.pf_occurrence set state = 'EXPECTED', matched_tx_id = null, version = version + 1
            where matched_tx_id = p_tx returning * loop
    perform pf_private.touch_change(p_owner, 'occurrence', o.id, o.version);
  end loop;
end $$;

-- ======================================================================= AUTO-01 same payment
-- The leg check no longer refuses occurrence / split links (the pair-level rules below decide); debt money and splits
-- whose debts were already repaid stay untouchable.
create or replace function pf_private.same_leg_ok(t public.pf_tx) returns boolean
language sql stable set search_path = pg_catalog, public as $$
  select t.status = 'POSTED'
     and t.kind in ('EXPENSE', 'UNKNOWN_DEBIT', 'INCOME', 'UNKNOWN_CREDIT')
     and t.source in ('BANK', 'NOTIFICATION', 'MANUAL', 'AI', 'IMPORT')
     and t.account_id is not null and t.amount is not null
     and pf_private.tx_link(t) <> 'LOCKED'
     and not exists (select 1 from public.pf_transfer_pair p where p.state <> 'REJECTED' and t.id in (p.out_tx, p.in_tx))
     and not exists (select 1 from public.pf_same_payment s where s.state in ('AUTO', 'CONFIRMED') and t.id in (s.keep_tx, s.dup_tx))
     and exists (select 1 from public.pf_account a where a.id = t.account_id and not a.archived)
$$;

alter function pf_private.same_candidates(uuid, uuid) rename to same_candidates_core;

-- Both sides linked (two occurrences / splits): never the same payment. The copy that goes away carries an applied
-- split: suggested only (the split is re-created on the kept side when the owner agrees). An occurrence just moves.
create function pf_private.same_candidates(p_owner uuid, p_tx uuid)
returns table (c_tx uuid, c_keep uuid, c_dup uuid, c_seconds numeric, c_hints text[], c_score integer, c_auto boolean)
language plpgsql stable set search_path = pg_catalog, public as $$
declare r record; lk text; ld text;
begin
  for r in select * from pf_private.same_candidates_core(p_owner, p_tx) loop
    select pf_private.tx_link(t) into lk from public.pf_tx t where t.id = r.c_keep;
    select pf_private.tx_link(t) into ld from public.pf_tx t where t.id = r.c_dup;
    if lk in ('OCCURRENCE', 'SPLIT') and ld in ('OCCURRENCE', 'SPLIT') then continue; end if;
    c_tx := r.c_tx; c_keep := r.c_keep; c_dup := r.c_dup; c_seconds := r.c_seconds; c_hints := r.c_hints;
    c_score := r.c_score; c_auto := r.c_auto and ld <> 'SPLIT';
    return next;
  end loop;
end $$;

alter function pf_private.same_merge(uuid, uuid, uuid) rename to same_merge_core;

-- Merge with links: proposals on the copy are dismissed, an applied split (on either side) is undone before and
-- applied again on the kept transaction after the merge (same people, amounts, category, occurrence), the copy's
-- recurring occurrence and waiting debt suggestions point at the kept transaction.
create function pf_private.same_merge(p_owner uuid, p_keep uuid, p_dup uuid) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare k public.pf_tx; d public.pf_tx; app public.pf_split_application; res jsonb; o public.pf_occurrence;
begin
  perform 1 from public.pf_tx where id in (p_keep, p_dup) and owner_id = p_owner order by id for update;
  select * into k from public.pf_tx where id = p_keep and owner_id = p_owner;
  select * into d from public.pf_tx where id = p_dup and owner_id = p_owner;
  if k.id is null or d.id is null then perform pf_private.err('NOT_FOUND'); end if;
  if pf_private.tx_link(k) in ('OCCURRENCE', 'SPLIT') and pf_private.tx_link(d) in ('OCCURRENCE', 'SPLIT') then
    perform pf_private.err('INVALID_STATE');
  end if;
  update public.pf_split_application set state = 'DISMISSED', decided_at = now(), version = version + 1
   where tx_id = d.id and state = 'PROPOSED';
  select * into app from public.pf_split_application where tx_id in (k.id, d.id) and state = 'APPLIED' limit 1;
  if app.id is not null then
    perform pf_private.cmd_split_undo(p_owner, jsonb_build_object('application_id', app.id));
  end if;
  for o in update public.pf_occurrence set matched_tx_id = k.id, version = version + 1
            where matched_tx_id = d.id and not exists (select 1 from public.pf_occurrence x where x.matched_tx_id = k.id)
            returning * loop
    perform pf_private.touch_change(p_owner, 'occurrence', o.id, o.version);
  end loop;
  delete from public.pf_debt_settle s where s.money_tx = d.id and s.state = 'SUGGESTED'
     and exists (select 1 from public.pf_debt_settle x where x.money_tx = k.id and x.debt_id = s.debt_id);
  update public.pf_debt_settle set money_tx = k.id where money_tx = d.id and state = 'SUGGESTED';
  res := pf_private.same_merge_core(p_owner, p_keep, p_dup);
  if app.id is not null then
    perform pf_private.cmd_split_apply(p_owner, jsonb_strip_nulls(jsonb_build_object(
      'tx_id', k.id,
      'shares', (select coalesce(jsonb_agg(jsonb_build_object('contact_id', x->>'contact_id', 'name', x->>'name', 'amount', x->>'amount')), '[]'::jsonb)
                   from jsonb_array_elements(app.shares) x),
      'category_id', app.category_id, 'recurring_id', app.recurring_id, 'occurrence_id', app.occurrence_id,
      'source', app.source, 'confidence', app.confidence, 'note', app.note, 'hints', app.hints)));
    res := res || jsonb_build_object('split_moved', true);
  end if;
  return res;
end $$;

-- ======================================================================= AUTO-01 own-account transfers
-- A leg linked to a recurring occurrence may be paired (its link is released); an applied split never.
create or replace function pf_private.transfer_leg_ok(t public.pf_tx) returns boolean
language sql stable set search_path = pg_catalog, public as $$
  select t.status = 'POSTED'
     and t.kind in ('EXPENSE', 'UNKNOWN_DEBIT', 'INCOME', 'UNKNOWN_CREDIT')
     and t.source in ('BANK', 'NOTIFICATION', 'MANUAL', 'AI', 'IMPORT')
     and t.account_id is not null and t.amount is not null
     and pf_private.tx_link(t) not in ('SPLIT', 'LOCKED')
     and exists (select 1 from public.pf_account a where a.id = t.account_id and not a.archived)
$$;

alter function pf_private.transfer_candidates(uuid, uuid) rename to transfer_candidates_core;

-- A pair where one leg settles a recurring payment is never certain: shown as a suggestion ("Đây là chuyển nội bộ?").
create function pf_private.transfer_candidates(p_owner uuid, p_tx uuid)
returns table (c_tx uuid, c_out uuid, c_in uuid, c_seconds numeric, c_hints text[], c_score integer, c_ref boolean)
language plpgsql stable set search_path = pg_catalog, public as $$
declare r record; linked boolean;
begin
  for r in select * from pf_private.transfer_candidates_core(p_owner, p_tx) loop
    linked := exists (select 1 from public.pf_occurrence o where o.matched_tx_id in (r.c_out, r.c_in));
    c_tx := r.c_tx; c_out := r.c_out; c_in := r.c_in; c_seconds := r.c_seconds;
    c_hints := case when linked then r.c_hints || array['recurring'] else r.c_hints end;
    c_score := case when linked then least(r.c_score, pf_private.transfer_auto_min() - 1) else r.c_score end;
    c_ref := r.c_ref and not linked;
    return next;
  end loop;
end $$;

alter function pf_private.transfer_convert(uuid, uuid, uuid) rename to transfer_convert_core;
create function pf_private.transfer_convert(p_owner uuid, p_out uuid, p_in uuid) returns uuid
language plpgsql set search_path = pg_catalog, public as $$
begin
  perform 1 from public.pf_tx where id in (p_out, p_in) and owner_id = p_owner order by id for update;
  perform pf_private.tx_release_links(p_owner, p_out);
  perform pf_private.tx_release_links(p_owner, p_in);
  return pf_private.transfer_convert_core(p_owner, p_out, p_in);
end $$;

alter function pf_private.transfer_convert_single(uuid, uuid, uuid) rename to transfer_convert_single_core;
create function pf_private.transfer_convert_single(p_owner uuid, p_leg uuid, p_other uuid) returns uuid
language plpgsql set search_path = pg_catalog, public as $$
begin
  perform 1 from public.pf_tx where id = p_leg and owner_id = p_owner for update;
  perform pf_private.tx_release_links(p_owner, p_leg);
  return pf_private.transfer_convert_single_core(p_owner, p_leg, p_other);
end $$;

-- The late leg of a one-leg transfer: only when it is not tied to a recurring payment (absorbing reverses it).
alter function pf_private.transfer_absorb(uuid, public.pf_tx) rename to transfer_absorb_core;
create function pf_private.transfer_absorb(p_owner uuid, x public.pf_tx) returns uuid
language plpgsql set search_path = pg_catalog, public as $$
begin
  if pf_private.tx_link(x) <> 'NONE' then return null; end if;
  return pf_private.transfer_absorb_core(p_owner, x);
end $$;

-- 018 version + a leg linked to anything (occurrence, split proposal) is never booked as a transfer on its own.
create or replace function pf_private.try_single_leg(p_owner uuid, p_tx uuid) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare x public.pf_tx; other uuid; tid uuid; pid uuid; x_in boolean;
begin
  perform pg_advisory_xact_lock(hashtext('moma-transfer-pair'), hashtext(p_owner::text));
  select * into x from public.pf_tx where id = p_tx and owner_id = p_owner;
  if not found or not pf_private.transfer_leg_ok(x) or x.source not in ('BANK', 'NOTIFICATION')
     or x.effective_at > now() - interval '15 minutes' or pf_private.tx_link(x) <> 'NONE' then
    return jsonb_build_object('status', 'NONE');
  end if;
  if exists (select 1 from public.pf_transfer_pair p where x.id in (p.out_tx, p.in_tx, p.restored_out, p.restored_in))
     or exists (select 1 from pf_private.transfer_candidates(p_owner, x.id))
     or exists (select 1 from public.pf_same_payment s where x.id in (s.keep_tx, s.dup_tx, s.restored_dup))
     or exists (select 1 from pf_private.same_candidates(p_owner, x.id)) then
    return jsonb_build_object('status', 'NONE');
  end if;
  if x.kind in ('EXPENSE', 'UNKNOWN_DEBIT') and pf_private.same_has_any(
       ' ' || pf_private.ai_norm(concat_ws(' ', x.note, x.merchant)) || ' ', pf_private.same_payment_words())
     and not pf_private.same_has_any(' ' || pf_private.ai_norm(concat_ws(' ', x.note, x.merchant)) || ' ', pf_private.same_topup_words()) then
    return jsonb_build_object('status', 'NONE');
  end if;
  other := pf_private.transfer_own_counterpart(p_owner, x);
  if other is null then return jsonb_build_object('status', 'NONE'); end if;
  x_in := x.kind in ('INCOME', 'UNKNOWN_CREDIT');
  tid := pf_private.transfer_convert_single(p_owner, x.id, other);
  insert into public.pf_transfer_pair(owner_id, out_tx, in_tx, synth_account, transfer_tx, state, score, hints, decided_at)
    values (p_owner, case when x_in then null else x.id end, case when x_in then x.id else null end, other, tid, 'AUTO', 80,
            array['single_leg'] || pf_private.transfer_hints(p_owner, x.id, x.id), now())
    returning id into pid;
  return jsonb_build_object('status', 'AUTO', 'single', true, 'pair_id', pid, 'transfer_tx_id', tid);
end $$;

-- ======================================================================= AUTO-02 pairing window for debt auto-settle
-- Captured money that MoMa learned about less than 15 minutes ago may still be one leg of an own-account transfer or
-- a copy of another payment: it is only SUGGESTED as a repayment then. The 15-minute sweep (pf_collect_sweep) asks
-- again once the window has passed and books a certain match (memo code / full name + amount) automatically.
create function pf_private.pairing_window() returns interval language sql immutable as $$ select interval '15 minutes' $$;

-- 026 version (BANK-only automatic settlement) + the pairing window.
create or replace function pf_private.collect_try(p_owner uuid, p_tx uuid) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare n integer; b_debt uuid; b_score integer; b_hints text[]; strong_contacts integer; sid uuid; rid uuid; k integer := 0; c record;
        src text; fresh boolean;
begin
  perform pg_advisory_xact_lock(hashtext('moma-debt-collect'), hashtext(p_owner::text));
  if exists (select 1 from public.pf_debt_settle where money_tx = p_tx and state in ('AUTO', 'CONFIRMED')) then
    return jsonb_build_object('status', 'NONE');
  end if;
  select count(*) into n from pf_private.collect_candidates(p_owner, p_tx);
  if n = 0 then return jsonb_build_object('status', 'NONE'); end if;
  -- Only money reported by SePay (authenticated webhook / API) may settle a debt without the owner: a phone
  -- notification, an email or typed text can be authored by the debtor (memo code and name included).
  select t.source, t.created_at > now() - pf_private.pairing_window() into src, fresh
    from public.pf_tx t where t.id = p_tx and t.owner_id = p_owner;
  -- AUTO-02 (031): inside the pairing window the money may still be a transfer leg / a copy: suggestions only; the
  -- 15-minute sweep calls this again and books the certain match then.
  if src = 'BANK' and not coalesce(fresh, false) then
    -- memo code: certain
    select count(*) into n from pf_private.collect_candidates(p_owner, p_tx) where 'memo' = any(c_hints);
    if n = 1 then
      select c_debt, c_score, c_hints into b_debt, b_score, b_hints
        from pf_private.collect_candidates(p_owner, p_tx) where 'memo' = any(c_hints);
    else
      -- full name + full amount, one person: oldest debt of that person first
      select count(distinct c_contact) into strong_contacts from pf_private.collect_candidates(p_owner, p_tx)
       where 'name' = any(c_hints) and 'amount_full' = any(c_hints);
      if strong_contacts = 1 then
        select c_debt, c_score, c_hints into b_debt, b_score, b_hints from pf_private.collect_candidates(p_owner, p_tx)
         where 'name' = any(c_hints) and 'amount_full' = any(c_hints) order by c_originated, c_debt limit 1;
      end if;
    end if;
  end if;
  if b_debt is not null then
    rid := pf_private.collect_apply(p_owner, p_tx, b_debt);
    insert into public.pf_debt_settle(owner_id, debt_id, money_tx, repay_tx, amount, state, score, hints, decided_at)
      select p_owner, b_debt, p_tx, rid, t.amount, 'AUTO', b_score, b_hints, now() from public.pf_tx t where t.id = p_tx
      on conflict (money_tx, debt_id) do update set repay_tx = excluded.repay_tx, state = 'AUTO', score = excluded.score,
        hints = excluded.hints, decided_at = now()
      returning id into sid;
    update public.pf_debt_settle set state = 'REJECTED', decided_at = now()
     where money_tx = p_tx and id <> sid and state = 'SUGGESTED';
    return jsonb_build_object('status', 'AUTO', 'settle_id', sid, 'repay_tx_id', rid, 'debt_id', b_debt);
  end if;
  for c in select * from pf_private.collect_candidates(p_owner, p_tx) order by c_score desc, c_originated, c_debt limit 3 loop
    sid := null;
    insert into public.pf_debt_settle(owner_id, debt_id, money_tx, amount, state, score, hints)
      select p_owner, c.c_debt, p_tx, t.amount, 'SUGGESTED', c.c_score, c.c_hints from public.pf_tx t where t.id = p_tx
      on conflict (money_tx, debt_id) do nothing returning id into sid;
    if sid is not null then k := k + 1; end if;
  end loop;
  return jsonb_build_object('status', case when k > 0 then 'SUGGESTED' else 'NONE' end, 'suggested', k);
end $$;

-- The sweeps also look at money MoMa learned about recently even when it happened earlier (a late SePay poll): such
-- money waited for its pairing window too and must still be decided.
create or replace function public.pf_split_recent_debits(p_owner uuid, p_hours integer) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare since timestamptz := now() - make_interval(hours => least(greatest(coalesce(p_hours, 72), 1), 24 * 40));
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(t.id order by t.effective_at) from public.pf_tx t
    where t.owner_id = p_owner and t.status = 'POSTED' and t.kind in ('EXPENSE', 'UNKNOWN_DEBIT')
      and (t.effective_at > since or t.created_at > since)
      and not exists (select 1 from public.pf_split_application a where a.tx_id = t.id)
      and not exists (select 1 from public.pf_occurrence o where o.matched_tx_id = t.id)), '[]'::jsonb);
end $$;

create or replace function public.pf_collect_sweep(p_owner uuid, p_hours integer) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare r record; res jsonb; checked integer := 0; auto integer := 0; suggested integer := 0; repaired integer := 0; failed integer := 0;
        since timestamptz := now() - make_interval(hours => least(greatest(coalesce(p_hours, 72), 1), 168));
begin
  perform pf_private.assert_owner(p_owner);
  for r in select t.id from public.pf_tx t
            where t.owner_id = p_owner and t.status = 'POSTED'
              and t.kind in ('INCOME', 'UNKNOWN_CREDIT', 'EXPENSE', 'UNKNOWN_DEBIT')
              and t.source in ('BANK', 'NOTIFICATION', 'IMPORT')
              and (t.effective_at >= since or t.created_at >= since)
            order by t.effective_at, t.id loop
    checked := checked + 1;
    begin
      res := pf_private.collect_try(p_owner, r.id);
      if res->>'status' = 'AUTO' then auto := auto + 1;
      elsif res->>'status' = 'SUGGESTED' then suggested := suggested + coalesce((res->>'suggested')::integer, 0); end if;
    exception when others then failed := failed + 1;
    end;
  end loop;
  repaired := pf_private.collect_repair(p_owner);
  return jsonb_build_object('checked', checked, 'auto', auto, 'suggested', suggested, 'repaired', repaired, 'failed', failed);
end $$;

-- 016 version + created_at (the API holds an automatic split back during the pairing window).
create or replace function public.pf_split_context(p_owner uuid, p_tx uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare t public.pf_tx;
begin
  perform pf_private.assert_owner(p_owner);
  select * into t from public.pf_tx where id = p_tx and owner_id = p_owner;
  if not found then return null; end if;
  return jsonb_build_object(
    'tx', jsonb_build_object('id', t.id, 'kind', t.kind, 'status', t.status, 'amount', t.amount::text, 'account_id', t.account_id,
                             'effective_at', t.effective_at, 'note', t.note, 'merchant', t.merchant, 'category_id', t.category_id,
                             'source', t.source, 'created_at', t.created_at),
    'live', (select jsonb_build_object('id', a.id, 'state', a.state) from public.pf_split_application a
              where a.tx_id = t.id and a.state in ('PROPOSED', 'APPLIED')),
    'matched_occurrence', exists (select 1 from public.pf_occurrence o where o.matched_tx_id = t.id),
    'dismissed_rules', coalesce((select jsonb_agg(distinct a.recurring_id) from public.pf_split_application a
                                  where a.tx_id = t.id and a.state = 'DISMISSED' and a.recurring_id is not null), '[]'::jsonb),
    'rules', pf_private.split_rules(p_owner, t.effective_at - interval '45 days', t.effective_at + interval '45 days'));
end $$;

-- ======================================================================= AUTO-03 debts from an existing transaction
-- A transaction that can become a debt principal / a repayment. p_flow: OUT = money left the owner (lend, repay a
-- payable), IN = money came in (borrow, a receivable paid back).
create function pf_private.debt_source_ok(t public.pf_tx, p_flow text) returns boolean
language sql stable set search_path = pg_catalog, public as $$
  select t.status = 'POSTED'
     and ((p_flow = 'OUT' and t.kind in ('EXPENSE', 'UNKNOWN_DEBIT')) or (p_flow = 'IN' and t.kind in ('INCOME', 'UNKNOWN_CREDIT')))
     and t.source in ('BANK', 'NOTIFICATION', 'MANUAL', 'AI', 'IMPORT')
     and t.account_id is not null and t.amount is not null and t.amount > 0
     and pf_private.tx_link(t) not in ('SPLIT', 'LOCKED')
$$;

alter function pf_private.cmd_debt_create(uuid, jsonb) rename to cmd_debt_create_core;

-- DEBT_CREATE {..., from_tx_id}: the captured / typed money-out (lend) or money-in (borrow) becomes the principal.
create function pf_private.cmd_debt_create(p_owner uuid, p jsonb) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare x public.pf_tx; res jsonb; tid uuid; v integer; nt text;
begin
  if nullif(p->>'from_tx_id', '') is null then return pf_private.cmd_debt_create_core(p_owner, p); end if;
  if coalesce((p->>'historical')::boolean, false) then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into x from public.pf_tx where id = (p->>'from_tx_id')::uuid and owner_id = p_owner for update;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if not pf_private.debt_source_ok(x, case p->>'direction' when 'RECEIVABLE' then 'OUT' when 'PAYABLE' then 'IN' end) then
    perform pf_private.err('INVALID_STATE');
  end if;
  if nullif(p->>'principal', '') is not null and pf_private.parse_money(p->>'principal') <> x.amount then
    perform pf_private.err('VALIDATION_FAILED');
  end if;
  perform pf_private.tx_release_links(p_owner, x.id);
  perform pf_private.cmd_tx_reverse(p_owner, jsonb_build_object('tx_id', x.id, 'expected_version', x.version,
    'reason', case when p->>'direction' = 'RECEIVABLE' then 'Ghi thành cho vay' else 'Ghi thành đi vay' end));
  nt := coalesce(nullif(btrim(p->>'note'), ''), x.note);
  res := pf_private.cmd_debt_create_core(p_owner, (p - 'from_tx_id' - 'historical') || jsonb_strip_nulls(jsonb_build_object(
    'account_id', x.account_id, 'principal', x.amount::text, 'originated_at', x.effective_at, 'note', left(nt, 500))));
  tid := (res->>'tx_id')::uuid;
  update public.pf_tx set source = x.source, merchant = x.merchant, note = left(nt, 1000), version = version + 1, updated_at = now()
   where id = tid returning version into v;
  perform pf_private.touch_change(p_owner, 'transaction', tid, v);
  update public.pf_tx_attachment set tx_id = tid where tx_id = x.id and owner_id = p_owner;
  insert into public.pf_audit(owner_id, actor, action, target_id, after_safe)
    values (p_owner, 'owner', 'DEBT_FROM_TX', (res->>'debt_id')::uuid, jsonb_build_object('from_tx', x.id, 'tx', tid));
  return res || jsonb_build_object('from_tx_id', x.id);
end $$;

alter function pf_private.cmd_debt_repay(uuid, jsonb) rename to cmd_debt_repay_core;

-- DEBT_REPAY {..., from_tx_id}: the money-in (a receivable paid back) / money-out (a payable repaid) is the repayment,
-- exactly like an accepted debt suggestion (collect_apply); recorded CONFIRMED so it can be undone the same way.
create function pf_private.cmd_debt_repay(p_owner uuid, p jsonb) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare x public.pf_tx; d public.pf_debt; rid uuid; seq bigint;
begin
  if nullif(p->>'from_tx_id', '') is null then return pf_private.cmd_debt_repay_core(p_owner, p); end if;
  if nullif(p->>'interest', '') is not null and pf_private.parse_money(p->>'interest', false) > 0 then
    perform pf_private.err('VALIDATION_FAILED');
  end if;
  select * into d from public.pf_debt where id = (p->>'debt_id')::uuid and owner_id = p_owner;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if d.version <> (p->>'expected_version')::integer then perform pf_private.err('VERSION_CONFLICT'); end if;
  select * into x from public.pf_tx where id = (p->>'from_tx_id')::uuid and owner_id = p_owner for update;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if not pf_private.debt_source_ok(x, case d.direction when 'RECEIVABLE' then 'IN' else 'OUT' end) then
    perform pf_private.err('INVALID_STATE');
  end if;
  if nullif(p->>'principal', '') is not null and pf_private.parse_money(p->>'principal') <> x.amount then
    perform pf_private.err('VALIDATION_FAILED');
  end if;
  if x.amount > pf_private.debt_remaining(d.id) then perform pf_private.err('INSUFFICIENT_PRINCIPAL'); end if;
  perform pf_private.tx_release_links(p_owner, x.id);
  rid := pf_private.collect_apply(p_owner, x.id, d.id);
  insert into public.pf_debt_settle(owner_id, debt_id, money_tx, repay_tx, amount, state, score, hints, decided_at)
    values (p_owner, d.id, x.id, rid, x.amount, 'CONFIRMED', 100, array['owner'], now())
    on conflict (money_tx, debt_id) do update set repay_tx = excluded.repay_tx, state = 'CONFIRMED', decided_at = now();
  update public.pf_debt_settle set state = 'REJECTED', decided_at = now()
   where money_tx = x.id and debt_id <> d.id and state = 'SUGGESTED';
  update public.pf_tx_attachment set tx_id = rid where tx_id = x.id and owner_id = p_owner;
  select * into d from public.pf_debt where id = d.id;
  seq := pf_private.touch_change(p_owner, 'debt', d.id, d.version);
  return jsonb_build_object('debt_id', d.id, 'tx_id', rid, 'remaining', pf_private.debt_remaining(d.id)::text,
                            'state', d.state, 'from_tx_id', x.id, 'change_seq', seq);
end $$;

-- "Dùng giao dịch đã có": transactions that could be this debt / repayment, nearest first. p_flow OUT | IN; p_amount
-- (optional) must match exactly; within 2 days of p_at (default now).
create function public.pf_debt_source_candidates(p_owner uuid, p_flow text, p_amount bigint, p_at timestamptz) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare at timestamptz := coalesce(p_at, now());
begin
  perform pf_private.assert_owner(p_owner);
  if p_flow not in ('OUT', 'IN') or (p_amount is not null and p_amount <= 0) then perform pf_private.err('VALIDATION_FAILED'); end if;
  return coalesce((select jsonb_agg(x.j order by x.dist, x.id) from (
    select t.id, abs(extract(epoch from (t.effective_at - at))) as dist,
           jsonb_build_object('tx_id', t.id, 'kind', t.kind, 'amount', t.amount::text, 'effective_at', t.effective_at,
                              'note', t.note, 'merchant', t.merchant, 'source', t.source, 'account_id', t.account_id,
                              'account_name', coalesce(nullif(a.name, ''), a.institution), 'linked', pf_private.tx_link(t) <> 'NONE') as j
      from public.pf_tx t join public.pf_account a on a.id = t.account_id
     where t.owner_id = p_owner and t.status = 'POSTED'
       and t.effective_at between at - interval '2 days' and at + interval '2 days'
       and (p_amount is null or t.amount = p_amount)
       and pf_private.debt_source_ok(t, p_flow)
     order by abs(extract(epoch from (t.effective_at - at))), t.id
     limit 10) x), '[]'::jsonb);
end $$;

-- ======================================================================= RPT-01 report of a period from the ledger
-- Same rules as pf_read_dashboard (028): suspense counts as income / spending ("Chưa phân loại"), SYS_ADJUSTMENT_* and
-- transfers / debt principal do not, a split bill counts only the owner's share (the debts took the rest out of the
-- category), fees and interest count under their own ledger account name.
create function public.pf_report_period(p_owner uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare t_from timestamptz; t_to timestamptz; r jsonb;
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then perform pf_private.err('VALIDATION_FAILED'); end if;
  t_from := p_from::timestamp at time zone 'Asia/Ho_Chi_Minh';
  t_to := (p_to + 1)::timestamp at time zone 'Asia/Ho_Chi_Minh';
  with lines as (
    select (j.effective_at at time zone 'Asia/Ho_Chi_Minh')::date as day, pf_private.flow_class(a.class::text, a.code) as class,
           a.code, a.id as lid, a.name as lname, e.signed_amount::numeric as amt
      from public.pf_entry e join public.pf_journal j on j.id = e.journal_id and j.posted
      join public.pf_ledger_account a on a.id = e.ledger_account_id
     where j.owner_id = p_owner and j.effective_at >= t_from and j.effective_at < t_to
       and pf_private.flow_class(a.class::text, a.code) in ('INCOME', 'EXPENSE') and a.code not in ('SYS_ADJUSTMENT_IN', 'SYS_ADJUSTMENT_OUT')
  ), groups as (
    select class, lid, min(code) as code, min(lname) as lname,
           case when class = 'INCOME' then -sum(amt) else sum(amt) end as total
      from lines group by class, lid having sum(amt) <> 0
  ), named as (
    select g.class, g.total, c.id as category_id, c.icon,
           coalesce(c.name, case when g.code in ('SYS_SUSPENSE_DEBIT', 'SYS_SUSPENSE_CREDIT') then 'Chưa phân loại' else g.lname end) as name,
           g.code in ('SYS_SUSPENSE_DEBIT', 'SYS_SUSPENSE_CREDIT') as unclassified
      from groups g left join public.pf_category c on c.ledger_account_id = g.lid and c.owner_id = p_owner
  ), days as (
    select day, coalesce(-sum(amt) filter (where class = 'INCOME'), 0) as inc, coalesce(sum(amt) filter (where class = 'EXPENSE'), 0) as exp
      from lines group by day
  )
  select jsonb_build_object(
      'from', to_char(p_from, 'YYYY-MM-DD'), 'to', to_char(p_to, 'YYYY-MM-DD'),
      'income', (select coalesce(-sum(amt) filter (where class = 'INCOME'), 0) from lines)::text,
      'expense', (select coalesce(sum(amt) filter (where class = 'EXPENSE'), 0) from lines)::text,
      'expense_by_category', (select coalesce(jsonb_agg(jsonb_build_object('category_id', n.category_id, 'name', n.name, 'icon', n.icon,
                                'amount', n.total::text, 'unclassified', n.unclassified) order by n.total desc, n.name), '[]'::jsonb)
                                from named n where n.class = 'EXPENSE'),
      'income_by_category', (select coalesce(jsonb_agg(jsonb_build_object('category_id', n.category_id, 'name', n.name, 'icon', n.icon,
                               'amount', n.total::text, 'unclassified', n.unclassified) order by n.total desc, n.name), '[]'::jsonb)
                               from named n where n.class = 'INCOME'),
      'daily', (select coalesce(jsonb_agg(jsonb_build_object('day', to_char(d.day, 'YYYY-MM-DD'), 'income', d.inc::text, 'expense', d.exp::text)
                                          order by d.day), '[]'::jsonb) from days d))
    into r;
  return r;
end $$;

-- ======================================================================= AUTO-06 daily push cap + quiet hours
alter table public.pf_push_pref add column if not exists daily_cap integer not null default 6 check (daily_cap between 0 and 30);

create table public.pf_push_quota (
  owner_id uuid not null references public.pf_owner(user_id),
  day date not null,
  sent integer not null default 0,
  primary key (owner_id, day)
);
alter table public.pf_push_quota enable row level security;
revoke all on table public.pf_push_quota from public, anon, authenticated;

-- true = deliver now. Urgent pushes (money events, security, capacity) always pass; others not between 23:00 and 06:59
-- (Vietnam) and at most daily_cap per local day. The inbox keeps every item either way. p_at: the moment the caller
-- acts for (a cron tick's scheduled time), default now.
create function public.pf_push_allow(p_owner uuid, p_urgent boolean, p_at timestamptz default null) returns boolean
language plpgsql security definer set search_path = pg_catalog, public as $$
declare loc timestamp := coalesce(p_at, now()) at time zone 'Asia/Ho_Chi_Minh'; cap integer; n integer;
begin
  perform pf_private.assert_owner(p_owner);
  if coalesce(p_urgent, false) then return true; end if;
  if extract(hour from loc) >= 23 or extract(hour from loc) < 7 then return false; end if;
  cap := coalesce((select daily_cap from public.pf_push_pref where owner_id = p_owner), 6);
  if cap <= 0 then return false; end if;
  insert into public.pf_push_quota(owner_id, day, sent) values (p_owner, loc::date, 1)
    on conflict (owner_id, day) do update set sent = public.pf_push_quota.sent + 1 where public.pf_push_quota.sent < cap
    returning sent into n;
  return n is not null;
end $$;

create function public.pf_push_cap_get(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare loc date := (now() at time zone 'Asia/Ho_Chi_Minh')::date;
begin
  perform pf_private.assert_owner(p_owner);
  return jsonb_build_object('daily_cap', coalesce((select daily_cap from public.pf_push_pref where owner_id = p_owner), 6),
                            'sent_today', coalesce((select sent from public.pf_push_quota where owner_id = p_owner and day = loc), 0));
end $$;

create function public.pf_push_cap_set(p_owner uuid, p_cap integer) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_cap is null or p_cap < 0 or p_cap > 30 then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.pf_push_pref(owner_id, daily_cap, updated_at) values (p_owner, p_cap, now())
    on conflict (owner_id) do update set daily_cap = excluded.daily_cap, updated_at = now();
  return public.pf_push_cap_get(p_owner);
end $$;

insert into pf_private.retention_policy(tbl, action, ts_col, keep_for, extra_where, batch, why) values
  ('pf_push_quota', 'DELETE', 'day', '7 days', null, 1000, 'Bộ đếm thông báo theo ngày')
on conflict (tbl) do nothing;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'pf\_%' escape '\' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;
revoke all on all functions in schema pf_private from public, anon, authenticated, service_role;

commit;
