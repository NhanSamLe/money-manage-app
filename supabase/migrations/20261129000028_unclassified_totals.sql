-- MoMa migration 028: unclassified money counts in every total (owner bug report 2026-11-29).
-- Rule: every money-out is spending and every money-in is income, whether or not it has a category yet. Money captured
-- without a category (UNKNOWN_DEBIT / UNKNOWN_CREDIT) is posted to the suspense accounts SYS_SUSPENSE_DEBIT /
-- SYS_SUSPENSE_CREDIT (class CLEARING), which the dashboard, budgets, insights, plans and monthly stats used to skip,
-- so monthly spending was too low until the owner picked a category.
-- Still excluded, unchanged: own-account transfers, debt principal, goal reservations, opening balances and
-- adjustments (SYS_ADJUSTMENT_*). A cancelled (VOID) transaction counts 0: its reversal journal nets it out. Choosing a
-- category later moves the amount from "Chưa phân loại" to that category (tx_reclassify, migration 015) without
-- changing the totals.
-- Functions redefined from their latest versions: pf_read_dashboard (003), pf_private.budget_spent (003),
-- pf_budget_history (020), pf_period_stats (008), pf_plan_months (021), pf_private.lc_month_stat and pf_month_stats
-- (022). pf_month_stat gains an "unclassified" flag so the unclassified bucket and the per-type total row (both have no
-- category) are told apart. Server role only.
begin;

-- The class a ledger line counts as for income / spending totals: suspense accounts count as spending / income.
create function pf_private.flow_class(p_class text, p_code text) returns text
language sql immutable set search_path = pg_catalog as $$
  select case p_code when 'SYS_SUSPENSE_DEBIT' then 'EXPENSE' when 'SYS_SUSPENSE_CREDIT' then 'INCOME' else p_class end
$$;

-- ---------------------------------------------------------------- dashboard
create or replace function public.pf_read_dashboard(p_owner uuid, p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare income numeric; expense numeric; assets numeric; liabilities numeric; unknown_n integer; by_cat jsonb; receivable numeric; payable numeric;
        unc_exp numeric; unc_exp_n integer; unc_inc numeric; unc_inc_n integer;
begin
  perform pf_private.assert_owner(p_owner);
  select coalesce(-sum(e.signed_amount::numeric) filter (where pf_private.flow_class(a.class::text, a.code) = 'INCOME'), 0),
         coalesce(sum(e.signed_amount::numeric) filter (where pf_private.flow_class(a.class::text, a.code) = 'EXPENSE'), 0)
    into income, expense
    from public.pf_entry e join public.pf_journal j on j.id = e.journal_id and j.posted
    join public.pf_ledger_account a on a.id = e.ledger_account_id
   where j.owner_id = p_owner and j.effective_at >= p_from and j.effective_at < p_to and a.code not in ('SYS_ADJUSTMENT_IN', 'SYS_ADJUSTMENT_OUT');
  -- unclassified money of the period (net per transaction, so a reclassified or cancelled one counts 0)
  select coalesce(sum(t.amt) filter (where t.code = 'SYS_SUSPENSE_DEBIT'), 0), count(*) filter (where t.code = 'SYS_SUSPENSE_DEBIT'),
         coalesce(-sum(t.amt) filter (where t.code = 'SYS_SUSPENSE_CREDIT'), 0), count(*) filter (where t.code = 'SYS_SUSPENSE_CREDIT')
    into unc_exp, unc_exp_n, unc_inc, unc_inc_n
    from (select a.code, j.tx_id, sum(e.signed_amount::numeric) as amt
            from public.pf_entry e join public.pf_journal j on j.id = e.journal_id and j.posted
            join public.pf_ledger_account a on a.id = e.ledger_account_id and a.code in ('SYS_SUSPENSE_DEBIT', 'SYS_SUSPENSE_CREDIT')
           where j.owner_id = p_owner and j.effective_at >= p_from and j.effective_at < p_to
           group by a.code, j.tx_id having sum(e.signed_amount::numeric) <> 0) t;
  select coalesce(sum(b.debit_net) filter (where b.class = 'ASSET'), 0), coalesce(-sum(b.debit_net) filter (where b.class = 'LIABILITY'), 0)
    into assets, liabilities
    from public.pf_account a join pf_private.ledger_balance b on b.id = a.ledger_account_id
   where a.owner_id = p_owner and a.baseline_known and not a.archived;
  select coalesce(sum(pf_private.debt_remaining(d.id)) filter (where d.direction = 'RECEIVABLE'), 0),
         coalesce(sum(pf_private.debt_remaining(d.id)) filter (where d.direction = 'PAYABLE'), 0)
    into receivable, payable from public.pf_debt d where d.owner_id = p_owner and d.state in ('OPEN', 'PARTIAL');
  select count(*) into unknown_n from public.pf_account where owner_id = p_owner and not baseline_known and not archived;
  select coalesce(jsonb_agg(x.j order by x.total desc), '[]'::jsonb) into by_cat from (
    select jsonb_build_object('category_id', c.id, 'name', c.name, 'icon', c.icon, 'amount', s.total::text, 'unclassified', false) as j, s.total
      from (select a.id as lid, sum(e.signed_amount::numeric) as total
              from public.pf_entry e join public.pf_journal j on j.id = e.journal_id and j.posted
              join public.pf_ledger_account a on a.id = e.ledger_account_id and a.class = 'EXPENSE' and a.code like 'CAT\_%' escape '\'
             where j.owner_id = p_owner and j.effective_at >= p_from and j.effective_at < p_to group by a.id having sum(e.signed_amount::numeric) <> 0) s
      join public.pf_category c on c.ledger_account_id = s.lid
    union all
    select jsonb_build_object('category_id', null, 'name', 'Chưa phân loại', 'icon', 'help', 'amount', unc_exp::text, 'unclassified', true), unc_exp
     where unc_exp <> 0) x;
  -- Net worth = known assets + receivables - liabilities - payables (docs/03 section 7); goals/reservations excluded.
  return jsonb_build_object('income', income::text, 'expense', expense::text, 'net_worth', (assets - liabilities + receivable - payable)::text,
    'receivable', receivable::text, 'payable', payable::text, 'accounts_unknown_baseline', unknown_n, 'expense_by_category', by_cat,
    'unclassified_expense', unc_exp::text, 'unclassified_expense_count', unc_exp_n,
    'unclassified_income', unc_inc::text, 'unclassified_income_count', unc_inc_n);
end $$;

-- ---------------------------------------------------------------- budgets
-- The overall budget (p_category null) counts unclassified money-out too; category budgets are unchanged.
create or replace function pf_private.budget_spent(p_owner uuid, p_category uuid, p_month date) returns numeric
language sql stable set search_path = pg_catalog, public as $$
  select coalesce(sum(e.signed_amount::numeric), 0)
    from public.pf_entry e
    join public.pf_journal j on j.id = e.journal_id and j.posted
    join public.pf_ledger_account a on a.id = e.ledger_account_id
   where j.owner_id = p_owner
     and j.effective_at >= (p_month::timestamp at time zone 'Asia/Ho_Chi_Minh')
     and j.effective_at <  ((p_month + interval '1 month')::timestamp at time zone 'Asia/Ho_Chi_Minh')
     and a.code not in ('SYS_ADJUSTMENT_OUT')
     and ((a.class = 'EXPENSE'
           and (p_category is null
                or a.id in (select c.ledger_account_id from public.pf_category c where c.owner_id = p_owner and (c.id = p_category or c.parent_id = p_category))))
          or (p_category is null and a.code = 'SYS_SUSPENSE_DEBIT'))
$$;

-- Budget history (020) + unclassified money-out as rows with category_id null (counted by the overall budget only).
create or replace function public.pf_budget_history(p_owner uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare t_from timestamptz; t_to timestamptz;
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 200 then perform pf_private.err('VALIDATION_FAILED'); end if;
  t_from := p_from::timestamp at time zone 'Asia/Ho_Chi_Minh';
  t_to := (p_to + 1)::timestamp at time zone 'Asia/Ho_Chi_Minh';
  return coalesce((
    with lines as (
      select j.tx_id, c.id as category_id, e.signed_amount::numeric as amt, j.effective_at
        from public.pf_entry e
        join public.pf_journal j on j.id = e.journal_id and j.posted
        join public.pf_ledger_account a on a.id = e.ledger_account_id and a.class = 'EXPENSE'
        join public.pf_category c on c.ledger_account_id = a.id and c.owner_id = p_owner
       where j.owner_id = p_owner and j.effective_at >= t_from and j.effective_at < t_to
         and a.code not in ('SYS_ADJUSTMENT_OUT')
      union all
      select j.tx_id, null::uuid, e.signed_amount::numeric, j.effective_at
        from public.pf_entry e
        join public.pf_journal j on j.id = e.journal_id and j.posted
        join public.pf_ledger_account a on a.id = e.ledger_account_id and a.code = 'SYS_SUSPENSE_DEBIT'
       where j.owner_id = p_owner and j.effective_at >= t_from and j.effective_at < t_to
    ), per_tx as (
      select tx_id, category_id, sum(amt) as amount, min(effective_at) as at
        from lines group by tx_id, category_id having sum(amt) > 0
    )
    select jsonb_agg(jsonb_build_object(
             'tx_id', p.tx_id,
             'day', to_char((p.at at time zone 'Asia/Ho_Chi_Minh')::date, 'YYYY-MM-DD'),
             'category_id', p.category_id,
             'amount', p.amount::text,
             'recurring', exists (select 1 from public.pf_occurrence o where o.matched_tx_id = p.tx_id)
                          or exists (select 1 from public.pf_split_application s
                                      where s.tx_id = p.tx_id and s.recurring_id is not null and s.state = 'APPLIED'))
           order by p.at, p.tx_id)
      from per_tx p), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- insights (008)
create or replace function public.pf_period_stats(p_owner uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare t_from timestamptz; t_to timestamptz; r jsonb;
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then perform pf_private.err('VALIDATION_FAILED'); end if;
  t_from := p_from::timestamp at time zone 'Asia/Ho_Chi_Minh';
  t_to := (p_to + 1)::timestamp at time zone 'Asia/Ho_Chi_Minh';
  with lines as (
    select (j.effective_at at time zone 'Asia/Ho_Chi_Minh')::date as day, pf_private.flow_class(a.class::text, a.code) as class,
           a.code, a.id as lid, e.signed_amount::numeric as amt
      from public.pf_entry e join public.pf_journal j on j.id = e.journal_id and j.posted
      join public.pf_ledger_account a on a.id = e.ledger_account_id
     where j.owner_id = p_owner and j.effective_at >= t_from and j.effective_at < t_to
       and pf_private.flow_class(a.class::text, a.code) in ('INCOME', 'EXPENSE') and a.code not in ('SYS_ADJUSTMENT_IN', 'SYS_ADJUSTMENT_OUT')
  ), cats as (
    select lid, sum(amt) as total from lines where class = 'EXPENSE' and code like 'CAT\_%' escape '\' group by lid having sum(amt) <> 0
  ), days as (
    select day, coalesce(-sum(amt) filter (where class = 'INCOME'), 0) as inc, coalesce(sum(amt) filter (where class = 'EXPENSE'), 0) as exp
      from lines group by day
  )
  select jsonb_build_object(
      'from', to_char(p_from, 'YYYY-MM-DD'), 'to', to_char(p_to, 'YYYY-MM-DD'),
      'income', (select coalesce(-sum(amt) filter (where class = 'INCOME'), 0) from lines)::text,
      'expense', (select coalesce(sum(amt) filter (where class = 'EXPENSE'), 0) from lines)::text,
      'unclassified_expense', (select coalesce(sum(amt), 0) from lines where code = 'SYS_SUSPENSE_DEBIT')::text,
      'by_category', (select coalesce(jsonb_agg(jsonb_build_object('category_id', c.id, 'name', c.name, 'parent_id', c.parent_id, 'amount', s.total::text)
                                                order by s.total desc, c.name), '[]'::jsonb)
                        from cats s join public.pf_category c on c.ledger_account_id = s.lid),
      'daily', (select coalesce(jsonb_agg(jsonb_build_object('day', to_char(d.day, 'YYYY-MM-DD'), 'income', d.inc::text, 'expense', d.exp::text) order by d.day), '[]'::jsonb)
                  from days d))
    into r;
  return r;
end $$;

-- ---------------------------------------------------------------- plans (021)
create or replace function public.pf_plan_months(p_owner uuid, p_months integer) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare n integer := least(greatest(coalesce(p_months, 12), 1), 36);
        cur date := date_trunc('month', now() at time zone 'Asia/Ho_Chi_Minh')::date;
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('month', to_char(m.m, 'YYYY-MM'), 'income', coalesce(x.income, 0)::text,
                     'expense', coalesce(x.expense, 0)::text, 'partial', m.m = cur) order by m.m)
    from generate_series(cur - make_interval(months => n - 1), cur, interval '1 month') as m(m)
    left join (
      select date_trunc('month', j.effective_at at time zone 'Asia/Ho_Chi_Minh')::date as mm,
             -sum(e.signed_amount::numeric) filter (where pf_private.flow_class(a.class::text, a.code) = 'INCOME') as income,
             sum(e.signed_amount::numeric) filter (where pf_private.flow_class(a.class::text, a.code) = 'EXPENSE') as expense
        from public.pf_entry e join public.pf_journal j on j.id = e.journal_id and j.posted
        join public.pf_ledger_account a on a.id = e.ledger_account_id
       where j.owner_id = p_owner and a.code not in ('SYS_ADJUSTMENT_IN', 'SYS_ADJUSTMENT_OUT')
         and j.effective_at >= (cur - make_interval(months => n - 1))::timestamp at time zone 'Asia/Ho_Chi_Minh'
       group by 1) x on x.mm = m.m::date), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- monthly stats (022)
alter table public.pf_month_stat add column unclassified boolean not null default false;
drop index public.pf_month_stat_uq;
create unique index pf_month_stat_uq on public.pf_month_stat(owner_id, month, type,
  coalesce(category_id, '00000000-0000-0000-0000-000000000000'::uuid), unclassified);

-- One row per category, one "Chưa phân loại" row per type (category_id null, unclassified = true) and one total row per
-- type (category_id null, unclassified = false) = classified + unclassified.
create or replace function pf_private.lc_month_stat(p_owner uuid, p_month date) returns integer
language plpgsql set search_path = pg_catalog, public as $$
declare n integer;
begin
  delete from public.pf_month_stat where owner_id = p_owner and month = p_month;
  with lines as (
    select c.id as cat, c.type::text as type, false as unc, j.tx_id, sum(e.signed_amount::numeric) as amt
      from public.pf_journal j
      join public.pf_entry e on e.journal_id = j.id
      join public.pf_category c on c.ledger_account_id = e.ledger_account_id
     where j.owner_id = p_owner and j.posted
       and j.effective_at >= (p_month::timestamp at time zone 'Asia/Ho_Chi_Minh')
       and j.effective_at < ((p_month + interval '1 month')::timestamp at time zone 'Asia/Ho_Chi_Minh')
     group by c.id, c.type, j.tx_id
    union all
    select null::uuid, case a.code when 'SYS_SUSPENSE_DEBIT' then 'EXPENSE' else 'INCOME' end, true, j.tx_id, sum(e.signed_amount::numeric)
      from public.pf_journal j
      join public.pf_entry e on e.journal_id = j.id
      join public.pf_ledger_account a on a.id = e.ledger_account_id and a.code in ('SYS_SUSPENSE_DEBIT', 'SYS_SUSPENSE_CREDIT')
     where j.owner_id = p_owner and j.posted
       and j.effective_at >= (p_month::timestamp at time zone 'Asia/Ho_Chi_Minh')
       and j.effective_at < ((p_month + interval '1 month')::timestamp at time zone 'Asia/Ho_Chi_Minh')
     group by a.code, j.tx_id),
  v as (
    select cat, type, unc, case when type = 'EXPENSE' then amt else -amt end as v from lines where amt <> 0),
  agg as (
    select cat, type, unc, count(*) filter (where v > 0) as cnt, sum(v) as total,
           coalesce(percentile_cont(0.5) within group (order by v) filter (where v > 0), 0) as p50
      from v group by grouping sets ((cat, type, unc), (type)))
  insert into public.pf_month_stat(owner_id, month, type, category_id, unclassified, tx_count, total, avg, p50)
    select p_owner, p_month, type, cat, coalesce(unc, false), cnt, round(total),
           case when cnt > 0 then round(total / cnt) else 0 end, round(p50)
      from agg where type is not null;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.pf_month_stats(p_owner uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('month', s.month, 'type', s.type, 'category_id', s.category_id,
                     'category', case when s.unclassified then 'Chưa phân loại' else c.name end, 'unclassified', s.unclassified,
                     'tx_count', s.tx_count, 'total', s.total::text, 'avg', s.avg::text, 'p50', s.p50::text)
                     order by s.month, s.type, s.total desc)
                     from public.pf_month_stat s left join public.pf_category c on c.id = s.category_id
                    where s.owner_id = p_owner and s.month between coalesce(p_from, '2000-01-01') and coalesce(p_to, '2999-12-01')),
                  '[]'::jsonb);
end $$;

-- Closed months already distilled are recomputed with the unclassified money on the next maintenance run.
update public.pf_lifecycle_state set month_stat_through = null;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'pf\_%' escape '\' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;
revoke all on all functions in schema pf_private from public, anon, authenticated, service_role;

commit;
