-- MoMa migration 024: market knowledge P1 + news notebook + news interest profile (D-030).
-- News itself is NEVER stored here (owner rule): each news run lives in Workers KV with a 48 h TTL. Postgres keeps only:
--   kn_price    one row per symbol per Vietnam day (gold SJC / rings, world XAU, FX, VN indices, watchlist closes)
--   kn_macro    a few reference rows (CPI, mortgage / deposit rates, apartment prices) — manual rows win over automatic
--   kn_watch    the owner's stock watchlist (≤ 20 symbols)
--   kn_saved    items the owner tapped "Lưu" (title + ≤ 2 sentences + link only)
--   kn_interest the learned interest profile (topic weights + counters, previous weight kept for one-tap undo)
-- Heavy fetching / parsing / AI runs in GitHub Actions; the Worker only ingests compact results and serves reads.
-- Server role only.
begin;

create table public.kn_price (
  owner_id uuid not null references public.pf_owner(user_id),
  symbol text not null check (symbol ~ '^[A-Z0-9_.]{1,20}$'),
  day date not null,
  value numeric(20, 4) not null check (value > 0),
  buy numeric(20, 4) check (buy is null or buy > 0),
  sell numeric(20, 4) check (sell is null or sell > 0),
  unit text not null check (length(unit) between 1 and 20),
  source text not null check (length(source) between 1 and 40),
  verified boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (owner_id, symbol, day)
);
alter table public.kn_price enable row level security;
revoke all on table public.kn_price from public, anon, authenticated;

create table public.kn_macro (
  owner_id uuid not null references public.pf_owner(user_id),
  kind text not null check (kind in ('CPI_MOM', 'CPI_YOY', 'CPI_AVG_YTD', 'CORE_INFLATION_YOY', 'MORTGAGE_RATE',
                                     'DEPOSIT_RATE', 'APT_PRICE_M2', 'APT_PRICE_YOY')),
  period text not null check (period ~ '^\d{4}(-(0[1-9]|1[0-2])|-Q[1-4])?$'),
  region text not null default 'VN' check (length(region) between 1 and 20),
  value numeric(14, 4) not null,
  unit text not null check (length(unit) between 1 and 20),
  source text not null check (length(source) between 1 and 80),
  url text check (url is null or (url ~ '^https?://' and length(url) <= 500)),
  verified boolean not null default false,
  manual boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (owner_id, kind, period, region)
);
alter table public.kn_macro enable row level security;
revoke all on table public.kn_macro from public, anon, authenticated;

create table public.kn_watch (
  owner_id uuid not null references public.pf_owner(user_id),
  symbol text not null check (symbol ~ '^[A-Z0-9]{2,10}$'),
  added_at timestamptz not null default now(),
  primary key (owner_id, symbol)
);
alter table public.kn_watch enable row level security;
revoke all on table public.kn_watch from public, anon, authenticated;

create table public.kn_saved (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.pf_owner(user_id),
  title text not null check (length(title) between 1 and 200),
  summary text not null default '' check (length(summary) <= 400),
  url text not null check (url ~ '^https?://' and length(url) <= 500),
  source text not null check (length(source) between 1 and 60),
  topic text not null check (topic ~ '^[a-z_]{2,30}$'),
  saved_at timestamptz not null default now(),
  unique (owner_id, url)
);
alter table public.kn_saved enable row level security;
revoke all on table public.kn_saved from public, anon, authenticated;
create index kn_saved_owner_idx on public.kn_saved(owner_id, saved_at desc);

create table public.kn_interest (
  owner_id uuid not null references public.pf_owner(user_id),
  topic text not null check (topic ~ '^[a-z_]{2,30}$'),
  weight numeric(4, 3) not null check (weight between 0 and 1),
  prev_weight numeric(4, 3) check (prev_weight is null or prev_weight between 0 and 1),
  opens integer not null default 0 check (opens >= 0),
  saves integer not null default 0 check (saves >= 0),
  skips integer not null default 0 check (skips >= 0),
  changed_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (owner_id, topic)
);
alter table public.kn_interest enable row level security;
revoke all on table public.kn_interest from public, anon, authenticated;

-- ------------------------------------------------------------------ prices
-- Upserts a batch of daily rows. The latest value of a day replaces the earlier one (one row per symbol per day).
create function public.pf_kn_price_upsert(p_owner uuid, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare r jsonb; n integer := 0;
begin
  perform pf_private.assert_owner(p_owner);
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 100 then perform pf_private.err('VALIDATION_FAILED'); end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    insert into public.kn_price(owner_id, symbol, day, value, buy, sell, unit, source, verified, updated_at)
      values (p_owner, r->>'symbol', (r->>'day')::date, (r->>'value')::numeric, nullif(r->>'buy', '')::numeric,
              nullif(r->>'sell', '')::numeric, coalesce(r->>'unit', 'VND'), coalesce(r->>'source', '?'),
              coalesce((r->>'verified')::boolean, false), now())
    on conflict (owner_id, symbol, day) do update set
      value = excluded.value, buy = excluded.buy, sell = excluded.sell, unit = excluded.unit,
      source = excluded.source, verified = excluded.verified, updated_at = now();
    n := n + 1;
  end loop;
  return jsonb_build_object('upserted', n);
end $$;

-- Daily series per symbol for the last p_days (≤ 800), oldest first; p_symbols null = every symbol.
create function public.pf_kn_market(p_owner uuid, p_days integer, p_symbols text[]) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare d integer := least(greatest(coalesce(p_days, 90), 1), 800);
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((
    select jsonb_object_agg(s.symbol, s.rows) from (
      select k.symbol, jsonb_agg(jsonb_build_object('day', k.day, 'value', k.value, 'buy', k.buy, 'sell', k.sell,
               'unit', k.unit, 'source', k.source, 'verified', k.verified, 'updated_at', k.updated_at) order by k.day) as rows
        from public.kn_price k
       where k.owner_id = p_owner and k.day >= (now() at time zone 'Asia/Ho_Chi_Minh')::date - d
         and (p_symbols is null or k.symbol = any(p_symbols))
       group by k.symbol) s), '{}'::jsonb);
end $$;

-- ------------------------------------------------------------------ macro reference rows
-- Automatic rows never overwrite a row the owner entered by hand.
create function public.pf_kn_macro_upsert(p_owner uuid, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare r jsonb; n integer := 0; k integer;
begin
  perform pf_private.assert_owner(p_owner);
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 50 then perform pf_private.err('VALIDATION_FAILED'); end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    insert into public.kn_macro(owner_id, kind, period, region, value, unit, source, url, verified, manual, updated_at)
      values (p_owner, r->>'kind', r->>'period', coalesce(nullif(r->>'region', ''), 'VN'), (r->>'value')::numeric,
              coalesce(r->>'unit', '%'), coalesce(r->>'source', '?'), nullif(r->>'url', ''),
              coalesce((r->>'verified')::boolean, false), coalesce((r->>'manual')::boolean, false), now())
    on conflict (owner_id, kind, period, region) do update set
      value = excluded.value, unit = excluded.unit, source = excluded.source, url = excluded.url,
      verified = excluded.verified, manual = excluded.manual, updated_at = now()
     where not public.kn_macro.manual or excluded.manual;
    get diagnostics k = row_count;
    n := n + k;
  end loop;
  return jsonb_build_object('upserted', n);
end $$;

create function public.pf_kn_macro_list(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('kind', m.kind, 'period', m.period, 'region', m.region,
           'value', m.value, 'unit', m.unit, 'source', m.source, 'url', m.url, 'verified', m.verified, 'manual', m.manual,
           'updated_at', m.updated_at) order by m.kind, m.period desc, m.region)
    from public.kn_macro m where m.owner_id = p_owner), '[]'::jsonb);
end $$;

-- ------------------------------------------------------------------ watchlist
create function public.pf_kn_watch_set(p_owner uuid, p_symbols text[]) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if coalesce(cardinality(p_symbols), 0) > 20 then perform pf_private.err('VALIDATION_FAILED'); end if;
  delete from public.kn_watch where owner_id = p_owner and not (symbol = any(coalesce(p_symbols, '{}')));
  insert into public.kn_watch(owner_id, symbol)
    select p_owner, upper(s) from unnest(coalesce(p_symbols, '{}')) s on conflict do nothing;
  return to_jsonb(coalesce((select array_agg(symbol order by symbol) from public.kn_watch where owner_id = p_owner), '{}'));
end $$;

create function public.pf_kn_watch_list(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return to_jsonb(coalesce((select array_agg(symbol order by symbol) from public.kn_watch where owner_id = p_owner), '{}'));
end $$;

-- ------------------------------------------------------------------ notebook ("Lưu")
create function public.pf_kn_saved_add(p_owner uuid, p_title text, p_summary text, p_url text, p_source text, p_topic text)
returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare r public.kn_saved;
begin
  perform pf_private.assert_owner(p_owner);
  insert into public.kn_saved(owner_id, title, summary, url, source, topic)
    values (p_owner, left(btrim(p_title), 200), left(coalesce(btrim(p_summary), ''), 400), p_url, left(p_source, 60), p_topic)
  on conflict (owner_id, url) do update set title = excluded.title, summary = excluded.summary
  returning * into r;
  -- bounded notebook: keep the newest 1000
  delete from public.kn_saved where owner_id = p_owner and id in (
    select id from public.kn_saved where owner_id = p_owner order by saved_at desc, id desc offset 1000);
  return jsonb_build_object('id', r.id, 'title', r.title, 'summary', r.summary, 'url', r.url, 'source', r.source,
                            'topic', r.topic, 'saved_at', r.saved_at);
end $$;

create function public.pf_kn_saved_list(p_owner uuid, p_limit integer) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'title', s.title, 'summary', s.summary, 'url', s.url,
           'source', s.source, 'topic', s.topic, 'saved_at', s.saved_at) order by s.saved_at desc, s.id desc)
    from (select * from public.kn_saved where owner_id = p_owner order by saved_at desc, id desc
           limit least(greatest(coalesce(p_limit, 100), 1), 500)) s), '[]'::jsonb);
end $$;

create function public.pf_kn_saved_delete(p_owner uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.kn_saved where owner_id = p_owner and id = p_id;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  return jsonb_build_object('deleted', true);
end $$;

-- ------------------------------------------------------------------ interest profile
create function public.pf_kn_interest_list(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('topic', i.topic, 'weight', i.weight, 'prev_weight', i.prev_weight,
           'opens', i.opens, 'saves', i.saves, 'skips', i.skips, 'changed_at', i.changed_at) order by i.topic)
    from public.kn_interest i where i.owner_id = p_owner), '[]'::jsonb);
end $$;

-- One reader signal (open / save / skip). p_default is the starting weight when the topic has no row yet.
create function public.pf_kn_interest_signal(p_owner uuid, p_topic text, p_action text, p_default numeric) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_action not in ('open', 'save', 'skip') then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.kn_interest(owner_id, topic, weight, opens, saves, skips)
    values (p_owner, p_topic, least(greatest(coalesce(p_default, 0.5), 0), 1),
            (p_action = 'open')::int, (p_action = 'save')::int, (p_action = 'skip')::int)
  on conflict (owner_id, topic) do update set
    opens = public.kn_interest.opens + (p_action = 'open')::int,
    saves = public.kn_interest.saves + (p_action = 'save')::int,
    skips = public.kn_interest.skips + (p_action = 'skip')::int,
    updated_at = now();
  return jsonb_build_object('topic', p_topic, 'action', p_action);
end $$;

-- Applies new weights (weekly adaptation or the owner's own edit): the old weight is kept for one-tap undo and the
-- counters restart. p_rows: [{topic, weight}].
create function public.pf_kn_interest_apply(p_owner uuid, p_rows jsonb, p_reset boolean) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare r jsonb; n integer := 0;
begin
  perform pf_private.assert_owner(p_owner);
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 60 then perform pf_private.err('VALIDATION_FAILED'); end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    insert into public.kn_interest(owner_id, topic, weight, changed_at)
      values (p_owner, r->>'topic', least(greatest((r->>'weight')::numeric, 0), 1), now())
    on conflict (owner_id, topic) do update set
      prev_weight = public.kn_interest.weight, weight = excluded.weight, changed_at = now(), updated_at = now(),
      opens = case when coalesce(p_reset, true) then 0 else public.kn_interest.opens end,
      saves = case when coalesce(p_reset, true) then 0 else public.kn_interest.saves end,
      skips = case when coalesce(p_reset, true) then 0 else public.kn_interest.skips end
     where public.kn_interest.weight <> excluded.weight;
    n := n + 1;
  end loop;
  return jsonb_build_object('applied', n);
end $$;

create function public.pf_kn_interest_undo(p_owner uuid, p_topic text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare w numeric;
begin
  perform pf_private.assert_owner(p_owner);
  update public.kn_interest set weight = prev_weight, prev_weight = null, changed_at = now(), updated_at = now()
   where owner_id = p_owner and topic = p_topic and prev_weight is not null returning weight into w;
  if w is null then perform pf_private.err('NOT_FOUND'); end if;
  return jsonb_build_object('topic', p_topic, 'weight', w);
end $$;

-- ------------------------------------------------------------------ retention (policy table of migration 022)
insert into pf_private.retention_policy(tbl, action, ts_col, keep_for, extra_where, batch, why) values
  ('kn_price', 'DELETE', 'day', '730 days', 'extract(day from day) <> 1', 1000,
   'Giá theo ngày giữ 2 năm; sau đó chỉ giữ ngày đầu tháng làm chuỗi theo tháng'),
  ('kn_macro', 'KEEP', null, null, null, 500, 'Vài chục dòng tham chiếu/năm, dùng cho kế hoạch dài hạn'),
  ('kn_watch', 'KEEP', null, null, null, 500, 'Danh sách mã theo dõi do chủ sở hữu chọn'),
  ('kn_saved', 'KEEP', null, null, null, 500, 'Mục chủ sở hữu bấm Lưu (đã giới hạn 1000 mục mới nhất)'),
  ('kn_interest', 'KEEP', null, null, null, 500, 'Hồ sơ quan tâm đã học — thứ làm bản tin ngày càng đúng')
on conflict (tbl) do nothing;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'pf\_%' escape '\' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;

commit;
