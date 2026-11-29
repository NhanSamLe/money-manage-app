-- MoMa: áp dụng migration 024 -> 031 (DB đã có 001 -> 023), kèm dòng giữ dữ liệu LiMa của 023.
-- Chạy MỘT lần trong SQL Editor của project dedjaugwvhipnxbwxaav. Một transaction: lỗi thì không ghi gì.
begin;

do $$ begin
  if to_regclass('pf_private.retention_policy') is null or to_regclass('public.lf_event') is null then
    raise exception 'Chưa có 022 hoặc 023: dừng, không thay đổi gì.';
  end if;
  if to_regclass('public.kn_price') is not null then
    raise exception 'Migration 024 đã có: file này đã chạy rồi. Dừng, không thay đổi gì.';
  end if;
end $$;

-- ===================== 023: dòng giữ dữ liệu LiMa (bỏ qua lúc 023 chạy trước 022) =====================
do $$ begin
  if to_regclass('pf_private.retention_policy') is not null then
    insert into pf_private.retention_policy(tbl, action, ts_col, keep_for, extra_where, batch, why) values
      ('lf_log', 'DELETE', 'at', '180 days', null, 1000, 'Dòng nhật ký nhanh: đã chuyển thành lịch trình; giữ 6 tháng'),
      ('lf_event', 'DELETE', 'start_at', '730 days', null, 1000, 'Lịch trình chi tiết giữ 2 năm; tổng kết tuần (lf_review) giữ lại'),
      ('lf_task', 'DELETE', 'done_at', '365 days', 'done_at is not null', 1000, 'Việc đã xong hơn 1 năm'),
      ('lf_habit_log', 'DELETE', 'day', '730 days', null, 2000, 'Lần thực hiện thói quen giữ 2 năm (chuỗi ngày chỉ cần gần đây)'),
      ('lf_task_carry', 'DELETE', 'created_at', '365 days', null, 1000, 'Lịch sử chuyển việc sang ngày sau giữ 1 năm'),
      ('lf_day', 'DELETE', 'generated_at', '90 days', null, 1000, 'Dấu ngày đã sinh lịch: chỉ cần cho ngày gần'),
      ('lf_checkin', 'DELETE', 'at', '730 days', null, 1000, 'Lịch sử check-in giữ 2 năm'),
      ('lf_journal', 'KEEP', null, null, null, 500, 'Nhật ký riêng tư (đã mã hóa): chỉ chủ sở hữu xóa'),
      ('lf_review', 'KEEP', null, null, null, 500, 'Tổng kết tuần: dữ liệu cô đặc, giữ lâu dài')
    on conflict (tbl) do nothing;
  end if;
end $$;

-- ===================== 20261129000024_knowledge.sql =====================
-- MoMa migration 024: market knowledge P1 + news notebook + news interest profile (D-030).
-- News itself is NEVER stored here (owner rule): each news run lives in Workers KV with a 48 h TTL. Postgres keeps only:
--   kn_price    one row per symbol per Vietnam day (gold SJC / rings, world XAU, FX, VN indices, watchlist closes)
--   kn_macro    a few reference rows (CPI, mortgage / deposit rates, apartment prices) — manual rows win over automatic
--   kn_watch    the owner's stock watchlist (≤ 20 symbols)
--   kn_saved    items the owner tapped "Lưu" (title + ≤ 2 sentences + link only)
--   kn_interest the learned interest profile (topic weights + counters, previous weight kept for one-tap undo)
-- Heavy fetching / parsing / AI runs in GitHub Actions; the Worker only ingests compact results and serves reads.
-- Server role only.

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



-- ===================== 20261129000025_integrations.sql =====================
-- MoMa/LiMa migration 025: integrations (D-031). Free services only, on-device first, minimal storage.
--   int_setting       per-integration toggle + small non-secret config (default OFF: no row = off)
--   int_secret        secrets encrypted by the Worker (AES-GCM, key in Worker secret INTEGRATIONS_KEY): ciphertext only
--   int_calendar_event  events imported from the owner's iCal address (replaced on each sync, expanded occurrences)
--   int_ics_feed      the secret, revocable LiMa ICS export URL (only a SHA-256 of the token is stored)
--   int_receipt       fields extracted from forwarded receipt/booking emails (raw email never stored)
--   int_place / int_place_event  places for geofence check-in + weather, and enter/exit events
-- Messenger/Zalo/Gmail notification data never reaches the server (on-device only). Server role only.

create table public.int_setting (
  owner_id uuid not null references public.pf_owner(user_id),
  kind text not null check (kind in ('GEOFENCE', 'CALENDAR_IMPORT', 'CALENDAR_EXPORT', 'WEATHER', 'LUNAR', 'RECEIPTS',
                                     'MAIL_DIGEST', 'REPLY_REMINDER', 'REPLY_SUGGEST', 'VOICE')),
  enabled boolean not null default false,
  config jsonb not null default '{}'::jsonb check (jsonb_typeof(config) = 'object' and pg_column_size(config) <= 8192),
  updated_at timestamptz not null default now(),
  primary key (owner_id, kind)
);

create table public.int_secret (
  owner_id uuid not null references public.pf_owner(user_id),
  kind text not null check (kind in ('ICAL_URL')),
  cipher text not null check (length(cipher) <= 8000),
  iv text not null check (length(iv) <= 64),
  hint text check (length(hint) <= 120),
  updated_at timestamptz not null default now(),
  primary key (owner_id, kind)
);

create table public.int_calendar_event (
  owner_id uuid not null references public.pf_owner(user_id),
  source text not null check (source in ('ICAL', 'TIMETABLE')),
  uid text not null check (length(uid) between 1 and 300),
  starts_at timestamptz not null,
  ends_at timestamptz,
  all_day boolean not null default false,
  title text not null check (length(title) between 1 and 120),
  location text check (length(location) <= 120),
  synced_at timestamptz not null default now(),
  primary key (owner_id, source, uid, starts_at)
);
create index int_calendar_event_time_idx on public.int_calendar_event(owner_id, starts_at);

create table public.int_ics_feed (
  owner_id uuid primary key references public.pf_owner(user_id),
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default now()
);

create table public.int_receipt (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.pf_owner(user_id),
  dedupe_key text not null check (dedupe_key ~ '^[0-9a-f]{64}$'),
  kind text not null check (kind in ('PURCHASE', 'BILL', 'BOOKING')),
  merchant text not null check (length(merchant) between 1 and 80),
  sender_domain text not null check (length(sender_domain) <= 80),
  total bigint check (total is null or (total > 0 and total < 10000000000)),
  order_ref text check (length(order_ref) <= 40),
  occurred_at timestamptz,
  category text check (length(category) <= 40),
  booking jsonb check (booking is null or (jsonb_typeof(booking) = 'object' and pg_column_size(booking) <= 2048)),
  method text not null check (method in ('RULE', 'AI')),
  -- PROPOSED until the owner confirms; a matching bank/notification expense is only a suggestion (suggested_tx).
  state text not null default 'PROPOSED' check (state in ('PROPOSED', 'CONFIRMED', 'DISMISSED')),
  suggested_tx uuid references public.pf_tx(id),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  unique (owner_id, dedupe_key)
);
create index int_receipt_owner_idx on public.int_receipt(owner_id, state, created_at desc);

create table public.int_place (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  name text not null check (length(name) between 1 and 60),
  kind text not null default 'OTHER' check (kind in ('HOME', 'WORK', 'SCHOOL', 'OTHER')),
  lat numeric(8, 5) not null check (lat between -90 and 90),
  lon numeric(8, 5) not null check (lon between -180 and 180),
  radius_m integer not null default 150 check (radius_m between 50 and 1000),
  created_at timestamptz not null default now()
);
create index int_place_owner_idx on public.int_place(owner_id);

create table public.int_place_event (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  place_id uuid not null references public.int_place(id) on delete cascade,
  kind text not null check (kind in ('ENTER', 'EXIT')),
  at timestamptz not null,
  created_at timestamptz not null default now()
);
create index int_place_event_owner_idx on public.int_place_event(owner_id, at desc);

alter table public.int_setting enable row level security;
alter table public.int_secret enable row level security;
alter table public.int_calendar_event enable row level security;
alter table public.int_ics_feed enable row level security;
alter table public.int_receipt enable row level security;
alter table public.int_place enable row level security;
alter table public.int_place_event enable row level security;
revoke all on table public.int_setting, public.int_secret, public.int_calendar_event, public.int_ics_feed, public.int_receipt,
  public.int_place, public.int_place_event from public, anon, authenticated;

-- ---------------------------------------------------------------- settings
create function public.pf_int_settings(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return jsonb_build_object(
    'settings', coalesce((select jsonb_object_agg(s.kind, jsonb_build_object('enabled', s.enabled, 'config', s.config, 'updated_at', s.updated_at))
                            from public.int_setting s where s.owner_id = p_owner), '{}'::jsonb),
    'secrets', coalesce((select jsonb_object_agg(x.kind, jsonb_build_object('hint', x.hint, 'updated_at', x.updated_at))
                           from public.int_secret x where x.owner_id = p_owner), '{}'::jsonb),
    'ics_feed', exists (select 1 from public.int_ics_feed f where f.owner_id = p_owner));
end $$;

-- Turning an integration OFF deletes the data it produced (least privilege / data minimisation).
create function public.pf_int_setting_set(p_owner uuid, p_kind text, p_enabled boolean, p_config jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_enabled is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.int_setting(owner_id, kind, enabled, config, updated_at)
    values (p_owner, p_kind, p_enabled, coalesce(p_config, '{}'::jsonb), now())
    on conflict (owner_id, kind) do update set enabled = excluded.enabled,
      config = case when p_config is null then public.int_setting.config else excluded.config end, updated_at = now();
  if not p_enabled then
    if p_kind = 'CALENDAR_IMPORT' then
      delete from public.int_secret where owner_id = p_owner and kind = 'ICAL_URL';
      delete from public.int_calendar_event where owner_id = p_owner;
    elsif p_kind = 'CALENDAR_EXPORT' then
      delete from public.int_ics_feed where owner_id = p_owner;
    elsif p_kind = 'RECEIPTS' then
      delete from public.int_receipt where owner_id = p_owner and state = 'PROPOSED';
    elsif p_kind = 'GEOFENCE' then
      delete from public.int_place_event where owner_id = p_owner;
    end if;
  end if;
  return jsonb_build_object('kind', p_kind, 'enabled', p_enabled);
exception when check_violation then
  perform pf_private.err('VALIDATION_FAILED');
end $$;

create function public.pf_int_secret_put(p_owner uuid, p_kind text, p_cipher text, p_iv text, p_hint text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  insert into public.int_secret(owner_id, kind, cipher, iv, hint, updated_at) values (p_owner, p_kind, p_cipher, p_iv, left(p_hint, 120), now())
    on conflict (owner_id, kind) do update set cipher = excluded.cipher, iv = excluded.iv, hint = excluded.hint, updated_at = now();
  return jsonb_build_object('kind', p_kind, 'hint', left(p_hint, 120));
exception when check_violation then
  perform pf_private.err('VALIDATION_FAILED');
end $$;

-- Ciphertext only (decrypted inside the Worker). Never exposed by any app-facing route.
create function public.pf_int_secret_get(p_owner uuid, p_kind text) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare s public.int_secret;
begin
  perform pf_private.assert_owner(p_owner);
  select * into s from public.int_secret where owner_id = p_owner and kind = p_kind;
  if not found then return null; end if;
  return jsonb_build_object('cipher', s.cipher, 'iv', s.iv);
end $$;

-- ---------------------------------------------------------------- calendar
create function public.pf_int_calendar_replace(p_owner uuid, p_source text, p_events jsonb, p_from timestamptz, p_to timestamptz) returns integer
language plpgsql security definer set search_path = pg_catalog, public as $$
declare n integer;
begin
  perform pf_private.assert_owner(p_owner);
  if jsonb_typeof(p_events) <> 'array' or jsonb_array_length(p_events) > 3000 then perform pf_private.err('VALIDATION_FAILED'); end if;
  delete from public.int_calendar_event where owner_id = p_owner and source = p_source and starts_at >= p_from and starts_at < p_to;
  insert into public.int_calendar_event(owner_id, source, uid, starts_at, ends_at, all_day, title, location)
    select p_owner, p_source, left(e->>'uid', 300), (e->>'start')::timestamptz, nullif(e->>'end', '')::timestamptz,
           coalesce((e->>'all_day')::boolean, false), left(coalesce(nullif(e->>'title', ''), 'Sự kiện'), 120), left(nullif(e->>'location', ''), 120)
      from jsonb_array_elements(p_events) e
    on conflict (owner_id, source, uid, starts_at) do update set ends_at = excluded.ends_at, title = excluded.title,
      location = excluded.location, all_day = excluded.all_day, synced_at = now();
  get diagnostics n = row_count;
  return n;
exception when check_violation or invalid_datetime_format or datetime_field_overflow then
  perform pf_private.err('VALIDATION_FAILED');
end $$;

create function public.pf_int_calendar_events(p_owner uuid, p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_to <= p_from or p_to - p_from > interval '400 days' then perform pf_private.err('VALIDATION_FAILED'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('source', e.source, 'uid', e.uid, 'start', e.starts_at, 'end', e.ends_at,
                     'all_day', e.all_day, 'title', e.title, 'location', e.location) order by e.starts_at)
                     from public.int_calendar_event e where e.owner_id = p_owner and e.starts_at < p_to and coalesce(e.ends_at, e.starts_at) >= p_from), '[]'::jsonb);
end $$;

create function public.pf_int_ics_feed_set(p_owner uuid, p_token_hash text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  insert into public.int_ics_feed(owner_id, token_hash) values (p_owner, p_token_hash)
    on conflict (owner_id) do update set token_hash = excluded.token_hash, created_at = now();
  return jsonb_build_object('ok', true);
exception when check_violation or unique_violation then
  perform pf_private.err('VALIDATION_FAILED');
end $$;

create function public.pf_int_ics_feed_revoke(p_owner uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.int_ics_feed where owner_id = p_owner;
  return jsonb_build_object('ok', true);
end $$;

-- Public feed lookup by the token's hash (the token itself is never stored).
create function public.pf_int_ics_owner(p_token_hash text) returns uuid
language sql stable security definer set search_path = pg_catalog, public as $$
  select owner_id from public.int_ics_feed where token_hash = p_token_hash
$$;

-- ---------------------------------------------------------------- receipts
-- Idempotent on dedupe_key. Suggests (never posts) the bank / notification expense with the same amount within 3 days.
create function public.pf_int_receipt_add(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare r public.int_receipt; v_total bigint := nullif(p->>'total', '')::bigint; v_at timestamptz := nullif(p->>'occurred_at', '')::timestamptz; v_tx uuid;
begin
  perform pf_private.assert_owner(p_owner);
  if v_total is not null and p->>'kind' in ('PURCHASE', 'BILL') then
    select t.id into v_tx from public.pf_tx t
     where t.owner_id = p_owner and t.status = 'POSTED' and t.kind in ('EXPENSE', 'UNKNOWN_DEBIT') and t.amount = v_total
       and t.effective_at between coalesce(v_at, now()) - interval '3 days' and coalesce(v_at, now()) + interval '3 days'
     order by abs(extract(epoch from (t.effective_at - coalesce(v_at, now())))) limit 1;
  end if;
  insert into public.int_receipt(owner_id, dedupe_key, kind, merchant, sender_domain, total, order_ref, occurred_at, category, booking, method, suggested_tx)
    values (p_owner, p->>'dedupe_key', p->>'kind', left(p->>'merchant', 80), left(p->>'sender_domain', 80), v_total, left(nullif(p->>'order_ref', ''), 40),
            v_at, left(nullif(p->>'category', ''), 40), case when jsonb_typeof(p->'booking') = 'object' then p->'booking' end, p->>'method', v_tx)
    on conflict (owner_id, dedupe_key) do nothing
    returning * into r;
  if r.id is null then return jsonb_build_object('status', 'DUPLICATE'); end if;
  return jsonb_build_object('status', 'PROPOSED', 'id', r.id, 'suggested_tx', r.suggested_tx);
exception when check_violation or invalid_text_representation or invalid_datetime_format or numeric_value_out_of_range then
  perform pf_private.err('VALIDATION_FAILED');
end $$;

create function public.pf_int_receipts(p_owner uuid, p_state text, p_limit integer) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'kind', r.kind, 'merchant', r.merchant, 'total', r.total::text,
                     'order_ref', r.order_ref, 'occurred_at', r.occurred_at, 'category', r.category, 'booking', r.booking, 'method', r.method,
                     'state', r.state, 'suggested_tx', r.suggested_tx, 'created_at', r.created_at) order by r.created_at desc)
                     from (select * from public.int_receipt where owner_id = p_owner and (p_state is null or state = p_state)
                            order by created_at desc limit least(greatest(coalesce(p_limit, 50), 1), 200)) r), '[]'::jsonb);
end $$;

create function public.pf_int_receipt_decide(p_owner uuid, p_id uuid, p_accept boolean) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare r public.int_receipt;
begin
  perform pf_private.assert_owner(p_owner);
  update public.int_receipt set state = case when p_accept then 'CONFIRMED' else 'DISMISSED' end, decided_at = now()
   where id = p_id and owner_id = p_owner and state = 'PROPOSED' returning * into r;
  if r.id is null then perform pf_private.err('NOT_FOUND'); end if;
  return jsonb_build_object('id', r.id, 'state', r.state, 'suggested_tx', r.suggested_tx, 'kind', r.kind, 'merchant', r.merchant,
                            'total', r.total::text, 'category', r.category, 'booking', r.booking);
end $$;

-- ---------------------------------------------------------------- places (geofence + weather)
create function public.pf_int_place_upsert(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare pl public.int_place;
begin
  perform pf_private.assert_owner(p_owner);
  if (select count(*) from public.int_place where owner_id = p_owner and id <> (p->>'id')::uuid) >= 20 then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.int_place(id, owner_id, name, kind, lat, lon, radius_m)
    values ((p->>'id')::uuid, p_owner, btrim(p->>'name'), coalesce(p->>'kind', 'OTHER'), (p->>'lat')::numeric, (p->>'lon')::numeric, coalesce((p->>'radius_m')::integer, 150))
    on conflict (id) do update set name = excluded.name, kind = excluded.kind, lat = excluded.lat, lon = excluded.lon, radius_m = excluded.radius_m
    where public.int_place.owner_id = p_owner
    returning * into pl;
  if pl.id is null then perform pf_private.err('NOT_FOUND'); end if;
  return jsonb_build_object('id', pl.id, 'name', pl.name, 'kind', pl.kind, 'lat', pl.lat, 'lon', pl.lon, 'radius_m', pl.radius_m);
exception when check_violation or invalid_text_representation or not_null_violation or numeric_value_out_of_range then
  perform pf_private.err('VALIDATION_FAILED');
end $$;

create function public.pf_int_places(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'kind', p.kind, 'lat', p.lat, 'lon', p.lon, 'radius_m', p.radius_m) order by p.created_at)
                     from public.int_place p where p.owner_id = p_owner), '[]'::jsonb);
end $$;

create function public.pf_int_place_delete(p_owner uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare n integer;
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.int_place where id = p_id and owner_id = p_owner;
  get diagnostics n = row_count;
  if n = 0 then perform pf_private.err('NOT_FOUND'); end if;
  return jsonb_build_object('deleted', true);
end $$;

-- Enter/exit from the device geofence (idempotent by client id). Returns the place for the LiMa check-in.
create function public.pf_int_place_event_add(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare pl public.int_place; v_n integer;
begin
  perform pf_private.assert_owner(p_owner);
  select * into pl from public.int_place where id = (p->>'place_id')::uuid and owner_id = p_owner;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  insert into public.int_place_event(id, owner_id, place_id, kind, at) values ((p->>'id')::uuid, p_owner, pl.id, p->>'kind', (p->>'at')::timestamptz)
    on conflict (id) do nothing;
  get diagnostics v_n = row_count;
  return jsonb_build_object('new', v_n > 0, 'place', jsonb_build_object('id', pl.id, 'name', pl.name, 'kind', pl.kind, 'lat', pl.lat, 'lon', pl.lon));
exception when check_violation or invalid_text_representation or invalid_datetime_format then
  perform pf_private.err('VALIDATION_FAILED');
end $$;

-- ---------------------------------------------------------------- retention (migration 022 policy table)
insert into pf_private.retention_policy(tbl, action, ts_col, keep_for, extra_where, batch, why) values
  ('int_place_event', 'DELETE', 'at', '180 days', null, 1000, 'Sự kiện ra/vào vùng: lịch thực tế đã ghi vào LiMa'),
  ('int_calendar_event', 'DELETE', 'starts_at', '60 days', null, 1000, 'Lịch nhập từ iCal: chỉ cần quanh hiện tại, đồng bộ lại được'),
  ('int_receipt', 'DELETE', 'created_at', '120 days', $$state = 'DISMISSED'$$, 500, 'Hóa đơn email đã bỏ qua')
on conflict (tbl) do nothing;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'pf\_%' escape '\' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;



-- ===================== 20261129000026_security_hardening.sql =====================
-- MoMa migration 026: security hardening (audit docs/security/audit-2026-11-29.md).
--   H-01  Automatic debt settlement only from SePay money (source BANK): a bank-app notification, an email or typed
--         text can never close a debt on its own (suggestion only). Same-payment merges run automatically only when
--         both legs are authenticated captures (BANK / allow-listed app NOTIFICATION).
--   M-02  DEVICE_REVOKE: revoke a lost device; its session can never be re-registered; pf_device_check lets the API
--         verify device + session on every owner request.
--   M-04  pf_rate_hit: fixed-window rate limiter on the existing pf_rate_limit table.
--   M-03  Dormant AI "cầu chì" (fuse, default OFF — the owner chose no cap, D-015) + daily anomaly check.
--   L-05  Schema-wide revoke from anon/authenticated + default privileges, so a future table/function is never exposed.
-- Requires migrations 006 (ai reserve), 016 (dispatcher), 018 (same payment), 019 (collect), 022 (pf_ai_reserve 6-arg).
-- Server role only.

-- ======================================================================= H-01: collect only from SePay money
create or replace function pf_private.collect_try(p_owner uuid, p_tx uuid) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare n integer; b_debt uuid; b_score integer; b_hints text[]; strong_contacts integer; sid uuid; rid uuid; k integer := 0; c record;
        src text;
begin
  perform pg_advisory_xact_lock(hashtext('moma-debt-collect'), hashtext(p_owner::text));
  if exists (select 1 from public.pf_debt_settle where money_tx = p_tx and state in ('AUTO', 'CONFIRMED')) then
    return jsonb_build_object('status', 'NONE');
  end if;
  select count(*) into n from pf_private.collect_candidates(p_owner, p_tx);
  if n = 0 then return jsonb_build_object('status', 'NONE'); end if;
  -- Only money reported by SePay (authenticated webhook / API) may settle a debt without the owner: a phone
  -- notification, an email or typed text can be authored by the debtor (memo code and name included).
  select t.source into src from public.pf_tx t where t.id = p_tx and t.owner_id = p_owner;
  if src = 'BANK' then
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

-- ======================================================================= H-01: same-payment AUTO only for captures
create or replace function pf_private.try_same_payment(p_owner uuid, p_tx uuid) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare n integer; back integer; best record; c record; sid uuid; res jsonb; k integer := 0; captured boolean;
begin
  perform pg_advisory_xact_lock(hashtext('moma-transfer-pair'), hashtext(p_owner::text));
  select count(*) into n from pf_private.same_candidates(p_owner, p_tx);
  if n = 0 then return jsonb_build_object('status', 'NONE'); end if;
  if n = 1 then
    select * into best from pf_private.same_candidates(p_owner, p_tx);
    select count(*) into back from pf_private.same_candidates(p_owner, best.c_tx);
    -- Both legs must be authenticated captures: a typed / assistant / imported / email-confirmed leg is only suggested.
    select count(*) = 2 into captured from public.pf_tx t
     where t.id in (best.c_keep, best.c_dup) and t.owner_id = p_owner and t.source in ('BANK', 'NOTIFICATION');
    if best.c_auto and back = 1 and captured then
      res := pf_private.same_merge(p_owner, best.c_keep, best.c_dup);
      insert into public.pf_same_payment(owner_id, keep_tx, dup_tx, state, score, hints, keep_before, keep_after, moved_attachments, decided_at)
        values (p_owner, best.c_keep, best.c_dup, 'AUTO', best.c_score, best.c_hints, res->'keep_before', res->'keep_after',
                coalesce((select array_agg(value::uuid) from jsonb_array_elements_text(res->'moved')), '{}'), now())
        on conflict (keep_tx, dup_tx) do update set state = 'AUTO', score = excluded.score, hints = excluded.hints,
          keep_before = excluded.keep_before, keep_after = excluded.keep_after, moved_attachments = excluded.moved_attachments,
          decided_at = now()
        returning id into sid;
      return jsonb_build_object('status', 'AUTO', 'same_id', sid, 'keep_tx_id', best.c_keep);
    end if;
  end if;
  for c in select * from pf_private.same_candidates(p_owner, p_tx) order by c_score desc, c_seconds, c_tx limit 3 loop
    sid := null;
    insert into public.pf_same_payment(owner_id, keep_tx, dup_tx, state, score, hints)
      values (p_owner, c.c_keep, c.c_dup, 'SUGGESTED', c.c_score, c.c_hints)
      on conflict (keep_tx, dup_tx) do nothing returning id into sid;
    if sid is not null then k := k + 1; end if;
  end loop;
  return jsonb_build_object('status', case when k > 0 then 'SUGGESTED' else 'NONE' end, 'suggested', k);
end $$;

-- ======================================================================= M-02: device revocation
-- A revoked device's session stays revoked: refreshing its token or re-registering with it is refused, so a lost
-- phone needs a fresh sign-in (password / emailed code) to come back.
create table public.pf_revoked_session (
  session_id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  device_id uuid references public.pf_device(id),
  revoked_at timestamptz not null default now()
);
alter table public.pf_revoked_session enable row level security;
revoke all on table public.pf_revoked_session from public, anon, authenticated;

create or replace function public.pf_device_register(p_owner uuid, p_session uuid, p_device uuid, p_label text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare d public.pf_device;
begin
  perform pf_private.assert_owner(p_owner);
  if exists (select 1 from public.pf_revoked_session where session_id = p_session) then perform pf_private.err('DEVICE_REVOKED'); end if;
  select * into d from public.pf_device where id = p_device for update;
  if found then
    if d.owner_id <> p_owner then perform pf_private.err('IDENTITY_CONFLICT'); end if;
    update public.pf_device set session_id = p_session, label = left(p_label, 80), active = true, revoked_at = null,
      last_seen_at = now(), version = version + 1 where id = p_device returning * into d;
  else
    insert into public.pf_device(id, owner_id, label, session_id, last_seen_at) values (p_device, p_owner, left(p_label, 80), p_session, now()) returning * into d;
  end if;
  return jsonb_build_object('device_id', d.id, 'config_version', d.config_version, 'version', d.version);
end $$;

-- Every owner request: OK only for an active, non-revoked device bound to this exact session.
-- {status: OK | UNKNOWN | REVOKED}. last_seen_at is refreshed at most every 10 minutes.
create function public.pf_device_check(p_owner uuid, p_device uuid, p_session uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare d public.pf_device;
begin
  perform pf_private.assert_owner(p_owner);
  if exists (select 1 from public.pf_revoked_session where session_id = p_session) then
    return jsonb_build_object('status', 'REVOKED');
  end if;
  select * into d from public.pf_device where id = p_device and owner_id = p_owner;
  if not found then return jsonb_build_object('status', 'UNKNOWN'); end if;
  -- a different session on a known device is a normal re-sign-in (registerDevice updates it); only revocation blocks
  if not d.active or d.revoked_at is not null then
    return jsonb_build_object('status', 'REVOKED');
  end if;
  if d.last_seen_at is null or d.last_seen_at < now() - interval '10 minutes' then
    update public.pf_device set last_seen_at = now() where id = d.id;
  end if;
  return jsonb_build_object('status', 'OK');
end $$;

create function public.pf_device_list(p_owner uuid, p_current uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'label', d.label, 'active', d.active and d.revoked_at is null,
                     'last_seen_at', d.last_seen_at, 'created_at', d.created_at, 'revoked_at', d.revoked_at,
                     'version', d.version, 'current', d.id = p_current) order by (d.id = p_current) desc, d.last_seen_at desc nulls last)
                     from public.pf_device d where d.owner_id = p_owner), '[]'::jsonb);
end $$;

-- DEVICE_REVOKE {device_id, expected_version?}
create function pf_private.cmd_device_revoke(p_owner uuid, p jsonb) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare d public.pf_device;
begin
  select * into d from public.pf_device where id = (p->>'device_id')::uuid and owner_id = p_owner for update;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if p ? 'expected_version' and d.version <> (p->>'expected_version')::integer then perform pf_private.err('VERSION_CONFLICT'); end if;
  if d.revoked_at is null then
    update public.pf_device set active = false, revoked_at = now(), version = version + 1 where id = d.id returning * into d;
  end if;
  insert into public.pf_revoked_session(session_id, owner_id, device_id) values (d.session_id, p_owner, d.id)
    on conflict (session_id) do nothing;
  insert into public.pf_audit(owner_id, actor, action, target_id, after_safe)
    values (p_owner, 'owner', 'DEVICE_REVOKE', d.id, jsonb_build_object('label', d.label));
  return jsonb_build_object('device_id', d.id, 'revoked_at', d.revoked_at, 'version', d.version);
end $$;

-- Dispatcher: migration 016 + DEVICE_REVOKE.
create or replace function public.pf_execute_command(p_owner uuid, p_session uuid, p_device uuid, p_command_id uuid, p_hash text, p_command jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public as $$
declare r public.pf_command; ctype text := p_command->>'command_type'; payload jsonb := p_command->'payload'; res jsonb; d public.pf_device;
begin
  perform pf_private.assert_owner(p_owner);
  if p_device is not null then
    select * into d from public.pf_device where id = p_device and owner_id = p_owner;
    if not found or not d.active or d.revoked_at is not null or d.session_id is distinct from p_session then perform pf_private.err('DEVICE_REVOKED'); end if;
  end if;
  if exists (select 1 from public.pf_revoked_session where session_id = p_session) then perform pf_private.err('DEVICE_REVOKED'); end if;
  if (p_command->>'command_id')::uuid is distinct from p_command_id or (p_command->>'schema_version')::int <> 1 then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.pf_command(owner_id, command_id, request_hash) values (p_owner, p_command_id, p_hash) on conflict do nothing;
  select * into r from public.pf_command where owner_id = p_owner and command_id = p_command_id for update;
  if r.request_hash <> p_hash then perform pf_private.err('DUPLICATE_KEY_MISMATCH'); end if;
  if r.result is not null then return r.result || jsonb_build_object('status', 'REPLAYED'); end if;
  res := case ctype
    when 'ACCOUNT_CREATE'   then pf_private.cmd_account_create(p_owner, payload)
    when 'ACCOUNT_UPDATE'   then pf_private.cmd_account_update(p_owner, payload)
    when 'TX_CREATE'        then pf_private.cmd_tx_create(p_owner, payload)
    when 'TX_REVERSE'       then pf_private.cmd_tx_reverse(p_owner, payload)
    when 'TX_ANNOTATE'      then pf_private.cmd_tx_annotate(p_owner, payload)
    when 'TX_CORRECT'       then pf_private.cmd_tx_correct(p_owner, payload)
    when 'PROFILE_UPDATE'   then pf_private.cmd_profile_update(p_owner, payload)
    when 'CONTACT_CREATE'   then pf_private.cmd_contact_create(p_owner, payload)
    when 'CONTACT_UPDATE'   then pf_private.cmd_contact_update(p_owner, payload)
    when 'DEBT_CREATE'      then pf_private.cmd_debt_create(p_owner, payload)
    when 'DEBT_REPAY'       then pf_private.cmd_debt_repay(p_owner, payload)
    when 'DEBT_WRITE_OFF'   then pf_private.cmd_debt_write_off(p_owner, payload)
    when 'DEBT_UPDATE'      then pf_private.cmd_debt_update(p_owner, payload)
    when 'DEBT_PAYMENT_REVERSE' then pf_private.cmd_debt_payment_reverse(p_owner, payload)
    when 'DEBT_CANCEL'      then pf_private.cmd_debt_cancel(p_owner, payload)
    when 'GOAL_CREATE'      then pf_private.cmd_goal_create(p_owner, payload)
    when 'GOAL_ALLOCATE'    then pf_private.cmd_goal_allocate(p_owner, payload)
    when 'GOAL_RELEASE'     then pf_private.cmd_goal_release(p_owner, payload)
    when 'BUDGET_UPSERT'    then pf_private.cmd_budget_upsert(p_owner, payload)
    when 'CATEGORY_UPSERT'  then pf_private.cmd_category_upsert(p_owner, payload)
    when 'RECURRING_UPSERT' then pf_private.cmd_recurring_upsert(p_owner, payload)
    when 'OCCURRENCE_MATCH' then pf_private.cmd_occurrence_match(p_owner, payload)
    when 'RECURRING_SPLIT_UPSERT' then pf_private.cmd_recurring_split_upsert(p_owner, payload)
    when 'SPLIT_APPLY'      then pf_private.cmd_split_apply(p_owner, payload)
    when 'SPLIT_UNDO'       then pf_private.cmd_split_undo(p_owner, payload)
    when 'SPLIT_DISMISS'    then pf_private.cmd_split_dismiss(p_owner, payload)
    when 'DEVICE_REVOKE'    then pf_private.cmd_device_revoke(p_owner, payload)
    else null end;
  if res is null then perform pf_private.err('NOT_IMPLEMENTED'); end if;
  res := res || jsonb_build_object('status', 'COMMITTED');
  update public.pf_command set result = res where owner_id = p_owner and command_id = p_command_id;
  return res;
end $$;

-- ======================================================================= M-04: rate limiting
-- One fixed window per (bucket, window start). Returns {allowed, count, retry_after}. p_bucket is a hash computed by
-- the API (never raw IPs or tokens).
create function public.pf_rate_hit(p_bucket text, p_window_seconds integer, p_limit integer) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare win integer := least(greatest(coalesce(p_window_seconds, 60), 1), 3600);
        ws timestamptz; n integer;
begin
  if coalesce(p_bucket, '') !~ '^[a-f0-9]{16,128}$' or coalesce(p_limit, 0) < 1 then perform pf_private.err('VALIDATION_FAILED'); end if;
  ws := to_timestamp(floor(extract(epoch from now()) / win) * win);
  insert into public.pf_rate_limit(bucket_hash, window_start, count, expires_at)
    values (p_bucket, ws, 1, ws + make_interval(secs => win))
    on conflict (bucket_hash, window_start) do update set count = public.pf_rate_limit.count + 1
    returning count into n;
  return jsonb_build_object('allowed', n <= p_limit, 'count', n,
    'retry_after', case when n <= p_limit then 0 else ceil(extract(epoch from (ws + make_interval(secs => win) - now())))::integer end);
end $$;

-- ======================================================================= M-03: dormant AI fuse + anomaly check
create table public.pf_ai_guard (
  owner_id uuid primary key references public.pf_owner(user_id),
  fuse_enabled boolean not null default false,          -- D-015: no cap unless the owner turns this on
  daily_cap_micro bigint not null default 2000000 check (daily_cap_micro between 1000 and 1000000000),
  last_alert_day date,
  updated_at timestamptz not null default now()
);
alter table public.pf_ai_guard enable row level security;
revoke all on table public.pf_ai_guard from public, anon, authenticated;

create function public.pf_ai_guard_get(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare g public.pf_ai_guard;
begin
  perform pf_private.assert_owner(p_owner);
  select * into g from public.pf_ai_guard where owner_id = p_owner;
  return jsonb_build_object('fuse_enabled', coalesce(g.fuse_enabled, false), 'daily_cap_micro', coalesce(g.daily_cap_micro, 2000000),
    'today_micro', (select coalesce(sum(case when state = 'SETTLED' then spent_micro_usd else reserved_micro_usd end), 0)
                      from public.pf_ai_usage where owner_id = p_owner and state <> 'RELEASED'
                       and created_at >= date_trunc('day', now() at time zone 'Asia/Ho_Chi_Minh') at time zone 'Asia/Ho_Chi_Minh'));
end $$;

create function public.pf_ai_guard_set(p_owner uuid, p_enabled boolean, p_daily_cap_micro bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_enabled is null or p_daily_cap_micro is null or p_daily_cap_micro not between 1000 and 1000000000 then
    perform pf_private.err('VALIDATION_FAILED');
  end if;
  insert into public.pf_ai_guard(owner_id, fuse_enabled, daily_cap_micro, updated_at) values (p_owner, p_enabled, p_daily_cap_micro, now())
    on conflict (owner_id) do update set fuse_enabled = excluded.fuse_enabled, daily_cap_micro = excluded.daily_cap_micro, updated_at = now();
  insert into public.pf_audit(owner_id, actor, action, target_id, after_safe)
    values (p_owner, 'owner', 'AI_GUARD_SET', p_owner, jsonb_build_object('enabled', p_enabled, 'daily_cap_micro', p_daily_cap_micro));
  return public.pf_ai_guard_get(p_owner);
end $$;

-- 022's tagged reserve + the fuse (only when the owner enabled it): today's committed spend + this estimate must stay
-- under the daily cap.
create or replace function public.pf_ai_reserve(p_owner uuid, p_estimate bigint, p_cap bigint, p_provider text, p_model text, p_feature text)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public as $$
declare res jsonb; g public.pf_ai_guard; today bigint;
begin
  perform pf_private.assert_owner(p_owner);
  select * into g from public.pf_ai_guard where owner_id = p_owner;
  if coalesce(g.fuse_enabled, false) then
    select coalesce(sum(case when state = 'SETTLED' then spent_micro_usd else reserved_micro_usd end), 0) into today
      from public.pf_ai_usage where owner_id = p_owner and state <> 'RELEASED'
       and created_at >= date_trunc('day', now() at time zone 'Asia/Ho_Chi_Minh') at time zone 'Asia/Ho_Chi_Minh';
    if today + p_estimate > g.daily_cap_micro then perform pf_private.err('AI_BUDGET_EXCEEDED'); end if;
  end if;
  res := public.pf_ai_reserve(p_owner, p_estimate, p_cap, p_provider, p_model);
  if p_feature ~ '^[a-z_]{1,20}$' then
    update public.pf_ai_usage set feature = p_feature where id = (res->>'id')::uuid;
  end if;
  return res;
end $$;

-- Once a day at most: {alert: true} when today's AI spend is above 5x the average day of the last 30 days (and above
-- a small floor so a quiet month doesn't trigger on a single chat).
create function public.pf_ai_anomaly_check(p_owner uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare today_start timestamptz := date_trunc('day', now() at time zone 'Asia/Ho_Chi_Minh') at time zone 'Asia/Ho_Chi_Minh';
        today bigint; avg30 numeric; vnday date := (now() at time zone 'Asia/Ho_Chi_Minh')::date; g public.pf_ai_guard;
begin
  perform pf_private.assert_owner(p_owner);
  select coalesce(sum(case when state = 'SETTLED' then spent_micro_usd else reserved_micro_usd end), 0) into today
    from public.pf_ai_usage where owner_id = p_owner and state <> 'RELEASED' and created_at >= today_start;
  select coalesce(sum(case when state = 'SETTLED' then spent_micro_usd else reserved_micro_usd end), 0) / 30.0 into avg30
    from public.pf_ai_usage where owner_id = p_owner and state <> 'RELEASED'
     and created_at >= today_start - interval '30 days' and created_at < today_start;
  select * into g from public.pf_ai_guard where owner_id = p_owner;
  if today > greatest(avg30 * 5, 200000) and g.last_alert_day is distinct from vnday then
    insert into public.pf_ai_guard(owner_id, last_alert_day) values (p_owner, vnday)
      on conflict (owner_id) do update set last_alert_day = vnday;
    return jsonb_build_object('alert', true, 'today_micro', today, 'avg_micro', round(avg30));
  end if;
  return jsonb_build_object('alert', false, 'today_micro', today, 'avg_micro', round(avg30));
end $$;

-- ======================================================================= OneSignal residual risk: private pushes
-- OneSignal identity verification is not available for the Flutter SDK, so anyone who learns the owner's external id
-- could log a device into it and receive pushes. Mitigation: when the owner hides amounts, pushes carry no amount,
-- merchant or memo (the in-app inbox keeps the full text).
create table public.pf_push_pref (
  owner_id uuid primary key references public.pf_owner(user_id),
  hide_amounts boolean not null default false,
  updated_at timestamptz not null default now()
);
alter table public.pf_push_pref enable row level security;
revoke all on table public.pf_push_pref from public, anon, authenticated;

create function public.pf_push_pref_get(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return jsonb_build_object('hide_amounts', coalesce((select hide_amounts from public.pf_push_pref where owner_id = p_owner), false));
end $$;

create function public.pf_push_pref_set(p_owner uuid, p_hide boolean) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_hide is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.pf_push_pref(owner_id, hide_amounts, updated_at) values (p_owner, p_hide, now())
    on conflict (owner_id) do update set hide_amounts = excluded.hide_amounts, updated_at = now();
  return public.pf_push_pref_get(p_owner);
end $$;

-- ======================================================================= L-05: schema-wide grants
-- Nothing in public is reachable with the publishable (anon) key or a signed-in user's JWT: only service_role.
revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
revoke all on all functions in schema public from public, anon, authenticated;
grant execute on all functions in schema public to service_role;
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke all on functions from public, anon, authenticated;
alter default privileges in schema public grant execute on functions to service_role;
-- EXECUTE for PUBLIC on new functions is a global default that a per-schema rule cannot remove (PostgreSQL docs):
-- revoke it globally for the role that runs migrations, so a future helper is never callable by anon/authenticated.
alter default privileges revoke execute on functions from public;
-- explicit, as named in the audit (bank links and raw inbound events are the most sensitive tables)
revoke all on table public.pf_account_link, public.pf_inbound_event from public, anon, authenticated;

-- retention for the new tables (022 policy table)
insert into pf_private.retention_policy(tbl, action, ts_col, keep_for, extra_where, batch, why) values
  ('pf_revoked_session', 'KEEP', null, null, null, 1, 'Phiên đã thu hồi: giữ để không bao giờ đăng ký lại được'),
  ('pf_ai_guard', 'KEEP', null, null, null, 1, 'Cài đặt cầu chì AI'),
  ('pf_push_pref', 'KEEP', null, null, null, 1, 'Cài đặt ẩn số tiền trong thông báo')
on conflict (tbl) do nothing;

revoke all on all functions in schema pf_private from public, anon, authenticated, service_role;



-- ===================== 20261129000027_tx_edit.sql =====================
-- MoMa migration 027: "Đây không phải chuyển khoản" in one step.
-- An automatic own-account transfer (migration 010: a pair, or one leg with the other side synthesized) that is really
-- a purchase (e.g. a VCB debit "MOMO ... Ăn trưa" booked as VCB -> MoMo) is split back exactly like pf_transfer_undo
-- (the transfer reversed, the original legs re-created, the pair REJECTED so it is never paired again) and, in the same
-- transaction, the leg the owner keeps gets the category / merchant / note they chose (in place, TX_ANNOTATE rules of
-- migration 015, same id). Optionally the other re-created leg is reversed too, when it was only the wallet's copy of
-- the same payment (not real money in). Ledger moves go through the existing command functions only. Server role only.

-- p: {keep: 'out' | 'in' (default: the side that exists, out first), category_id?, merchant?, note?, drop_other?: boolean}
create function public.pf_transfer_undo_as(p_owner uuid, p_pair uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare res jsonb; keep text; kept uuid; other uuid; t public.pf_tx; args jsonb; dropped boolean := false;
begin
  perform pf_private.assert_owner(p_owner);
  if p is null or jsonb_typeof(p) <> 'object' then perform pf_private.err('VALIDATION_FAILED'); end if;
  keep := coalesce(nullif(p->>'keep', ''), 'out');
  if keep not in ('out', 'in') then perform pf_private.err('VALIDATION_FAILED'); end if;

  res := public.pf_transfer_undo(p_owner, p_pair);   -- NOT_FOUND / INVALID_STATE propagate unchanged
  kept := nullif(res->>(keep || '_tx_id'), '')::uuid;
  other := nullif(res->>(case when keep = 'out' then 'in' else 'out' end || '_tx_id'), '')::uuid;
  if kept is null then
    -- one-leg transfer: only the real side exists, whatever the client guessed
    kept := other; other := null;
    keep := case when keep = 'out' then 'in' else 'out' end;
  end if;
  if kept is null then perform pf_private.err('INVALID_STATE'); end if;

  if p ? 'category_id' or p ? 'merchant' or p ? 'note' then
    select * into t from public.pf_tx where id = kept and owner_id = p_owner;
    args := jsonb_build_object('tx_id', t.id, 'expected_version', t.version);
    if nullif(p->>'category_id', '') is not null then args := args || jsonb_build_object('category_id', p->>'category_id'); end if;
    if p ? 'merchant' then args := args || jsonb_build_object('merchant', left(coalesce(p->>'merchant', ''), 120)); end if;
    if p ? 'note' then args := args || jsonb_build_object('note', left(coalesce(p->>'note', ''), 1000)); end if;
    perform pf_private.cmd_tx_annotate(p_owner, args);   -- CATEGORY_MISMATCH when the category type does not fit the leg
  end if;

  if coalesce((p->>'drop_other')::boolean, false) and other is not null then
    select * into t from public.pf_tx where id = other and owner_id = p_owner;
    perform pf_private.cmd_tx_reverse(p_owner, jsonb_build_object('tx_id', t.id, 'expected_version', t.version,
      'reason', 'Bản sao của cùng một khoản thanh toán, đã bỏ khi tách chuyển khoản'));
    dropped := true;
  end if;

  insert into public.pf_audit(owner_id, actor, action, target_id, after_safe)
    values (p_owner, 'owner', 'TRANSFER_UNDO_AS', p_pair,
            jsonb_build_object('kept_tx', kept, 'keep', keep, 'dropped_tx', case when dropped then other end));
  return res || jsonb_build_object('kept_tx_id', kept, 'keep', keep, 'dropped_tx_id', case when dropped then other end);
end $$;

revoke all on function public.pf_transfer_undo_as(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.pf_transfer_undo_as(uuid, uuid, jsonb) to service_role;



-- ===================== 20261129000028_unclassified_totals.sql =====================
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



-- ===================== 20261129000029_life_phase2.sql =====================
-- MoMa migration 029: LiMa phase 2 (D-033).
--   lf_usage_day   phone usage learned ON THE DEVICE (UsageStatsManager): only daily aggregates per app category, unlock
--                  count, late-night minutes, first / last use. No per-event log, no message content, no browsing data.
--   lf_health_day  Health Connect daily totals (steps, sleep, exercise minutes); sleep / exercise sessions become actual
--                  time blocks (lf_event source HEALTH) through pf_life_event_upsert.
--   lf_mood        one-tap mood check-ins (widget / app). Only the 1..5 value: the journal text stays end-to-end encrypted.
--   lf_focus       focus sessions (Pomodoro-style): planned / actual minutes, distraction count, optional task.
--   lf_vault_key   "Két mật khẩu" envelope: the vault data key WRAPPED by the master password (Argon2id) and by a one-time
--                  recovery key. lf_vault_item: one ciphertext per item. Zero-knowledge: the server never sees a master
--                  password, a key or a single plaintext field; it only stores and returns opaque base64 blobs.
--   lf_goal        + why / next_step (goal clarity), set through pf_life_goal_clarity.
-- Same rules as 023: RLS on, server role only, SECURITY DEFINER RPCs with pf_private.assert_owner, client ids.

-- Health Connect blocks are recorded as actual time (done) with their own source.
alter table public.lf_event drop constraint if exists lf_event_source_check;
alter table public.lf_event add constraint lf_event_source_check
  check (source in ('AI', 'MANUAL', 'ROUTINE', 'LOG', 'TEMPLATE', 'RECURRING', 'AUTO', 'PLAN', 'HEALTH'));

alter table public.lf_goal add column if not exists why text check (why is null or length(why) <= 300);
alter table public.lf_goal add column if not exists next_step text check (next_step is null or length(next_step) <= 160);

create table public.lf_usage_day (
  owner_id uuid not null references public.pf_owner(user_id),
  day date not null,
  -- {"social": 95, "video": 140, ...} minutes per category (fixed category set, see check)
  minutes jsonb not null default '{}'::jsonb check (jsonb_typeof(minutes) = 'object'),
  -- [{"label": "TikTok", "category": "video", "minutes": 120}] at most 8 well-known apps (labels from LiMa's own list)
  top_apps jsonb not null default '[]'::jsonb check (jsonb_typeof(top_apps) = 'array' and jsonb_array_length(top_apps) <= 8),
  total_min integer not null default 0 check (total_min between 0 and 1440),
  unlocks integer not null default 0 check (unlocks between 0 and 2000),
  late_night_min integer not null default 0 check (late_night_min between 0 and 1440),  -- 23:00 - 02:00
  first_use time,
  last_use time,
  updated_at timestamptz not null default now(),
  primary key (owner_id, day)
);

create table public.lf_health_day (
  owner_id uuid not null references public.pf_owner(user_id),
  day date not null,
  steps integer not null default 0 check (steps between 0 and 200000),
  sleep_min integer not null default 0 check (sleep_min between 0 and 1440),
  sleep_start timestamptz,
  sleep_end timestamptz,
  exercise_min integer not null default 0 check (exercise_min between 0 and 1440),
  updated_at timestamptz not null default now(),
  primary key (owner_id, day)
);

create table public.lf_mood (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  at timestamptz not null default now(),
  mood smallint not null check (mood between 1 and 5),
  source text not null default 'APP' check (source in ('APP', 'WIDGET', 'JOURNAL')),
  created_at timestamptz not null default now()
);
create index lf_mood_owner_idx on public.lf_mood(owner_id, at desc);

create table public.lf_focus (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  label text check (label is null or length(label) <= 120),
  task_id uuid,
  started_at timestamptz not null,
  ended_at timestamptz,
  planned_min smallint not null default 25 check (planned_min between 5 and 240),
  actual_min smallint check (actual_min is null or actual_min between 0 and 600),
  distractions smallint not null default 0 check (distractions between 0 and 200),
  created_at timestamptz not null default now(),
  check (ended_at is null or ended_at >= started_at)
);
create index lf_focus_owner_idx on public.lf_focus(owner_id, started_at desc);

create table public.lf_vault_key (
  owner_id uuid primary key references public.pf_owner(user_id),
  kdf text not null check (kdf = 'ARGON2ID'),
  kdf_params jsonb not null check (jsonb_typeof(kdf_params) = 'object'),
  salt text not null check (length(salt) between 16 and 200),
  wrapped_key text not null check (length(wrapped_key) between 40 and 400),
  wrapped_key_recovery text not null check (length(wrapped_key_recovery) between 40 and 400),
  recovery_salt text not null check (length(recovery_salt) between 16 and 200),
  verifier text not null check (length(verifier) between 20 and 400),
  alg text not null default 'AES-256-GCM' check (alg = 'AES-256-GCM'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1
);

create table public.lf_vault_item (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  ciphertext text check (ciphertext is null or length(ciphertext) between 24 and 65536),  -- null = deleted (tombstone)
  deleted boolean not null default false,
  updated_at timestamptz not null default now(),
  version integer not null default 1,
  check (deleted or ciphertext is not null)
);
create index lf_vault_item_owner_idx on public.lf_vault_item(owner_id, updated_at);

alter table public.lf_usage_day enable row level security;
alter table public.lf_health_day enable row level security;
alter table public.lf_mood enable row level security;
alter table public.lf_focus enable row level security;
alter table public.lf_vault_key enable row level security;
alter table public.lf_vault_item enable row level security;
revoke all on table public.lf_usage_day, public.lf_health_day, public.lf_mood, public.lf_focus, public.lf_vault_key,
  public.lf_vault_item from public, anon, authenticated;

-- ---------------------------------------------------------------- phone usage (aggregates only)
create function public.pf_life_usage_put(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare d date; k text; cats constant text[] := array['social', 'video', 'game', 'chat', 'study', 'work', 'music', 'shopping', 'news', 'other'];
begin
  perform pf_private.assert_owner(p_owner);
  if jsonb_typeof(p) <> 'object' or jsonb_typeof(coalesce(p->'minutes', '{}'::jsonb)) <> 'object' then perform pf_private.err('VALIDATION_FAILED'); end if;
  begin d := (p->>'day')::date; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if d is null or d > current_date + 1 or d < current_date - 60 then perform pf_private.err('VALIDATION_FAILED'); end if;
  for k in select jsonb_object_keys(coalesce(p->'minutes', '{}'::jsonb)) loop
    if not (k = any(cats)) or jsonb_typeof(p->'minutes'->k) <> 'number' or (p->'minutes'->>k)::numeric not between 0 and 1440 then
      perform pf_private.err('VALIDATION_FAILED');
    end if;
  end loop;
  insert into public.lf_usage_day(owner_id, day, minutes, top_apps, total_min, unlocks, late_night_min, first_use, last_use, updated_at)
    values (p_owner, d, coalesce(p->'minutes', '{}'::jsonb), coalesce(p->'top_apps', '[]'::jsonb),
            coalesce((p->>'total_min')::integer, 0), coalesce((p->>'unlocks')::integer, 0),
            coalesce((p->>'late_night_min')::integer, 0), nullif(p->>'first_use', '')::time, nullif(p->>'last_use', '')::time, now())
  on conflict (owner_id, day) do update set minutes = excluded.minutes, top_apps = excluded.top_apps, total_min = excluded.total_min,
    unlocks = excluded.unlocks, late_night_min = excluded.late_night_min, first_use = excluded.first_use,
    last_use = excluded.last_use, updated_at = now();
  return jsonb_build_object('day', d, 'saved', true);
exception when check_violation or invalid_text_representation or invalid_datetime_format or numeric_value_out_of_range then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_usage(p_owner uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then perform pf_private.err('VALIDATION_FAILED'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('day', u.day, 'minutes', u.minutes, 'top_apps', u.top_apps, 'total_min', u.total_min,
      'unlocks', u.unlocks, 'late_night_min', u.late_night_min, 'first_use', to_char(u.first_use, 'HH24:MI'),
      'last_use', to_char(u.last_use, 'HH24:MI')) order by u.day)
    from public.lf_usage_day u where u.owner_id = p_owner and u.day between p_from and p_to), '[]'::jsonb);
end $$;

-- Turning the feature off deletes the history (owner's choice, "Xóa dữ liệu").
create function public.pf_life_usage_clear(p_owner uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare n integer;
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.lf_usage_day where owner_id = p_owner;
  get diagnostics n = row_count;
  return jsonb_build_object('deleted', n);
end $$;

-- ---------------------------------------------------------------- Health Connect daily totals
create function public.pf_life_health_put(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare d date;
begin
  perform pf_private.assert_owner(p_owner);
  if jsonb_typeof(p) <> 'object' then perform pf_private.err('VALIDATION_FAILED'); end if;
  begin d := (p->>'day')::date; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if d is null or d > current_date + 1 or d < current_date - 60 then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.lf_health_day(owner_id, day, steps, sleep_min, sleep_start, sleep_end, exercise_min, updated_at)
    values (p_owner, d, coalesce((p->>'steps')::integer, 0), coalesce((p->>'sleep_min')::integer, 0),
            pf_private.life_ts(p, 'sleep_start'), pf_private.life_ts(p, 'sleep_end'), coalesce((p->>'exercise_min')::integer, 0), now())
  on conflict (owner_id, day) do update set steps = excluded.steps, sleep_min = excluded.sleep_min, sleep_start = excluded.sleep_start,
    sleep_end = excluded.sleep_end, exercise_min = excluded.exercise_min, updated_at = now();
  return jsonb_build_object('day', d, 'saved', true);
exception when check_violation or invalid_text_representation or invalid_datetime_format or numeric_value_out_of_range then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_health(p_owner uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then perform pf_private.err('VALIDATION_FAILED'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('day', h.day, 'steps', h.steps, 'sleep_min', h.sleep_min, 'sleep_start', h.sleep_start,
      'sleep_end', h.sleep_end, 'exercise_min', h.exercise_min) order by h.day)
    from public.lf_health_day h where h.owner_id = p_owner and h.day between p_from and p_to), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- mood (value only)
create function public.pf_life_mood_add(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare m public.lf_mood; v_id uuid;
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.lf_mood(id, owner_id, at, mood, source)
    values (v_id, p_owner, coalesce(pf_private.life_ts(p, 'at'), now()), (p->>'mood')::smallint, coalesce(p->>'source', 'APP'))
  on conflict (id) do nothing;
  select * into m from public.lf_mood where id = v_id and owner_id = p_owner;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  return jsonb_build_object('id', m.id, 'at', m.at, 'mood', m.mood, 'source', m.source);
exception when check_violation or invalid_text_representation or numeric_value_out_of_range then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_moods(p_owner uuid, p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'at', m.at, 'mood', m.mood, 'source', m.source) order by m.at)
    from (select * from public.lf_mood where owner_id = p_owner and at >= p_from and at < p_to order by at desc limit 500) m), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- focus sessions
create function public.pf_life_focus_put(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare f public.lf_focus; v_id uuid;
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null or pf_private.life_ts(p, 'started_at') is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into f from public.lf_focus where id = v_id;
  if found and f.owner_id <> p_owner then perform pf_private.err('NOT_FOUND'); end if;
  insert into public.lf_focus(id, owner_id, label, task_id, started_at, ended_at, planned_min, actual_min, distractions)
    values (v_id, p_owner, pf_private.life_text(p, 'label', 120), nullif(p->>'task_id', '')::uuid, pf_private.life_ts(p, 'started_at'),
            pf_private.life_ts(p, 'ended_at'), coalesce((p->>'planned_min')::smallint, 25), (p->>'actual_min')::smallint,
            coalesce((p->>'distractions')::smallint, 0))
  on conflict (id) do update set ended_at = excluded.ended_at, actual_min = excluded.actual_min, distractions = excluded.distractions,
    label = coalesce(excluded.label, public.lf_focus.label)
  returning * into f;
  return jsonb_build_object('id', f.id, 'label', f.label, 'task_id', f.task_id, 'started_at', f.started_at, 'ended_at', f.ended_at,
    'planned_min', f.planned_min, 'actual_min', f.actual_min, 'distractions', f.distractions);
exception when check_violation or invalid_text_representation or numeric_value_out_of_range then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_focus_list(p_owner uuid, p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'label', f.label, 'task_id', f.task_id, 'started_at', f.started_at,
      'ended_at', f.ended_at, 'planned_min', f.planned_min, 'actual_min', f.actual_min, 'distractions', f.distractions) order by f.started_at)
    from (select * from public.lf_focus where owner_id = p_owner and started_at >= p_from and started_at < p_to
           order by started_at desc limit 500) f), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- goal clarity
create function public.pf_life_goal_clarity(p_owner uuid, p_goal uuid, p_why text, p_next text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare g public.lf_goal;
begin
  perform pf_private.assert_owner(p_owner);
  update public.lf_goal set why = nullif(btrim(left(coalesce(p_why, ''), 300)), ''), next_step = nullif(btrim(left(coalesce(p_next, ''), 160)), ''),
         version = version + 1, updated_at = now()
   where id = p_goal and owner_id = p_owner returning * into g;
  if g.id is null then perform pf_private.err('NOT_FOUND'); end if;
  return jsonb_build_object('id', g.id, 'title', g.title, 'area', g.area, 'why', g.why, 'next_step', g.next_step, 'version', g.version);
end $$;

create function public.pf_life_goal_clarity_list(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'title', g.title, 'area', g.area, 'target_date', g.target_date,
      'why', g.why, 'next_step', g.next_step, 'done', g.done_at is not null, 'version', g.version) order by g.created_at)
    from public.lf_goal g where g.owner_id = p_owner and g.done_at is null), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- energy model inputs
-- Everything the on-device energy model needs for one day: how well focused blocks went per hour (last 28 days), last
-- nights' sleep, recent moods and late-night phone use. The model itself runs on the phone.
create function public.pf_life_energy_inputs(p_owner uuid, p_day date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_day is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  return jsonb_build_object(
    'by_hour', coalesce((select jsonb_agg(jsonb_build_object('hour', x.h, 'done', x.done, 'skipped', x.skipped) order by x.h) from (
        select extract(hour from e.start_at at time zone 'Asia/Ho_Chi_Minh')::int as h,
               count(*) filter (where e.status = 'DONE') as done, count(*) filter (where e.status = 'SKIPPED') as skipped
          from public.lf_event e
         where e.owner_id = p_owner and e.kind in ('WORK', 'STUDY') and e.status in ('DONE', 'SKIPPED')
           and e.start_at >= (p_day - 28)::timestamp at time zone 'Asia/Ho_Chi_Minh'
           and e.start_at < p_day::timestamp at time zone 'Asia/Ho_Chi_Minh'
         group by 1) x), '[]'::jsonb),
    'focus_by_hour', coalesce((select jsonb_agg(jsonb_build_object('hour', x.h, 'minutes', x.m, 'distractions', x.d) order by x.h) from (
        select extract(hour from f.started_at at time zone 'Asia/Ho_Chi_Minh')::int as h, sum(coalesce(f.actual_min, 0))::int as m,
               sum(f.distractions)::int as d
          from public.lf_focus f where f.owner_id = p_owner and f.started_at >= (p_day - 28)::timestamp at time zone 'Asia/Ho_Chi_Minh'
         group by 1) x), '[]'::jsonb),
    'health', coalesce((select jsonb_agg(jsonb_build_object('day', h.day, 'sleep_min', h.sleep_min, 'sleep_start', h.sleep_start,
        'sleep_end', h.sleep_end, 'steps', h.steps) order by h.day)
        from public.lf_health_day h where h.owner_id = p_owner and h.day between p_day - 3 and p_day), '[]'::jsonb),
    'moods', coalesce((select jsonb_agg(jsonb_build_object('at', m.at, 'mood', m.mood) order by m.at)
        from public.lf_mood m where m.owner_id = p_owner and m.at >= (p_day - 3)::timestamp at time zone 'Asia/Ho_Chi_Minh'), '[]'::jsonb),
    'usage', coalesce((select jsonb_agg(jsonb_build_object('day', u.day, 'late_night_min', u.late_night_min, 'total_min', u.total_min) order by u.day)
        from public.lf_usage_day u where u.owner_id = p_owner and u.day between p_day - 3 and p_day), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- password vault (zero-knowledge)
create function public.pf_life_vault_key_get(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare k public.lf_vault_key;
begin
  perform pf_private.assert_owner(p_owner);
  select * into k from public.lf_vault_key where owner_id = p_owner;
  if not found then return null; end if;
  return jsonb_build_object('kdf', k.kdf, 'kdf_params', k.kdf_params, 'salt', k.salt, 'wrapped_key', k.wrapped_key,
    'wrapped_key_recovery', k.wrapped_key_recovery, 'recovery_salt', k.recovery_salt, 'verifier', k.verifier, 'alg', k.alg,
    'version', k.version, 'updated_at', k.updated_at);
end $$;

-- First setup (no expected_version) or a re-wrap after a master password change (expected_version must match).
create function public.pf_life_vault_key_put(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare k public.lf_vault_key;
begin
  perform pf_private.assert_owner(p_owner);
  if jsonb_typeof(p) <> 'object' then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into k from public.lf_vault_key where owner_id = p_owner for update;
  if found then
    if not (p ? 'expected_version') or (p->>'expected_version')::integer <> k.version then perform pf_private.err('VERSION_CONFLICT'); end if;
    update public.lf_vault_key set kdf = p->>'kdf', kdf_params = p->'kdf_params', salt = pf_private.life_b64(p, 'salt', 200),
        wrapped_key = pf_private.life_b64(p, 'wrapped_key', 400), wrapped_key_recovery = pf_private.life_b64(p, 'wrapped_key_recovery', 400),
        recovery_salt = pf_private.life_b64(p, 'recovery_salt', 200), verifier = pf_private.life_b64(p, 'verifier', 400),
        version = version + 1, updated_at = now()
      where owner_id = p_owner returning * into k;
  else
    insert into public.lf_vault_key(owner_id, kdf, kdf_params, salt, wrapped_key, wrapped_key_recovery, recovery_salt, verifier, alg)
      values (p_owner, p->>'kdf', p->'kdf_params', pf_private.life_b64(p, 'salt', 200), pf_private.life_b64(p, 'wrapped_key', 400),
              pf_private.life_b64(p, 'wrapped_key_recovery', 400), pf_private.life_b64(p, 'recovery_salt', 200),
              pf_private.life_b64(p, 'verifier', 400), coalesce(p->>'alg', 'AES-256-GCM'))
      returning * into k;
  end if;
  return public.pf_life_vault_key_get(p_owner);
exception when check_violation or not_null_violation or invalid_text_representation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

-- Items changed since p_since (null = all), tombstones included so other devices drop deleted items.
create function public.pf_life_vault_items(p_owner uuid, p_since timestamptz) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'ciphertext', v.ciphertext, 'deleted', v.deleted,
      'updated_at', v.updated_at, 'version', v.version) order by v.updated_at)
    from public.lf_vault_item v where v.owner_id = p_owner and (p_since is null or v.updated_at > p_since)), '[]'::jsonb);
end $$;

create function public.pf_life_vault_item_put(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare v public.lf_vault_item; v_id uuid; c text;
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  c := pf_private.life_b64(p, 'ciphertext', 65536);
  if v_id is null or c is null or length(c) < 24 then perform pf_private.err('VALIDATION_FAILED'); end if;
  if (select count(*) from public.lf_vault_item where owner_id = p_owner and not deleted) >= 2000
     and not exists (select 1 from public.lf_vault_item where id = v_id) then
    perform pf_private.err('VALIDATION_FAILED');
  end if;
  select * into v from public.lf_vault_item where id = v_id for update;
  if found and v.owner_id <> p_owner then perform pf_private.err('NOT_FOUND'); end if;
  if found and p ? 'expected_version' and (p->>'expected_version')::integer <> v.version then perform pf_private.err('VERSION_CONFLICT'); end if;
  if found then
    update public.lf_vault_item set ciphertext = c, deleted = false, version = version + 1, updated_at = now() where id = v_id returning * into v;
  else
    insert into public.lf_vault_item(id, owner_id, ciphertext) values (v_id, p_owner, c) returning * into v;
  end if;
  return jsonb_build_object('id', v.id, 'version', v.version, 'updated_at', v.updated_at);
exception when check_violation or invalid_text_representation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_vault_item_delete(p_owner uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare v public.lf_vault_item;
begin
  perform pf_private.assert_owner(p_owner);
  update public.lf_vault_item set ciphertext = null, deleted = true, version = version + 1, updated_at = now()
   where id = p_id and owner_id = p_owner and not deleted returning * into v;
  return jsonb_build_object('deleted', v.id is not null);
end $$;

-- ---------------------------------------------------------------- retention (policy table from migration 022)
do $$ begin
  if to_regclass('pf_private.retention_policy') is not null then
    insert into pf_private.retention_policy(tbl, action, ts_col, keep_for, extra_where, batch, why) values
      ('lf_usage_day', 'DELETE', 'updated_at', '400 days', null, 1000, 'Thời gian dùng điện thoại (số tổng theo ngày) giữ khoảng 13 tháng'),
      ('lf_health_day', 'DELETE', 'updated_at', '730 days', null, 1000, 'Bước chân, giấc ngủ theo ngày giữ 2 năm'),
      ('lf_mood', 'DELETE', 'at', '730 days', null, 2000, 'Tâm trạng theo ngày giữ 2 năm'),
      ('lf_focus', 'DELETE', 'started_at', '400 days', null, 1000, 'Phiên tập trung giữ khoảng 13 tháng'),
      ('lf_vault_item', 'DELETE', 'updated_at', '30 days', 'deleted', 1000, 'Bản ghi xóa của két mật khẩu: chỉ cần để đồng bộ'),
      ('lf_vault_key', 'KEEP', null, null, null, 1, 'Khóa két mật khẩu (đã bọc): chỉ chủ sở hữu thay')
    on conflict (tbl) do nothing;
  end if;
end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'pf\_%' escape '\' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;
revoke all on all functions in schema pf_private from public, anon, authenticated, service_role;



-- ===================== 20261129000030_tx_search_safe_fix.sql =====================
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



-- ===================== 20261129000031_review_fixes.sql =====================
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
