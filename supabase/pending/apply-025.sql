-- MoMa/LiMa migration 025: integrations (D-031). Free services only, on-device first, minimal storage.
--   int_setting       per-integration toggle + small non-secret config (default OFF: no row = off)
--   int_secret        secrets encrypted by the Worker (AES-GCM, key in Worker secret INTEGRATIONS_KEY): ciphertext only
--   int_calendar_event  events imported from the owner's iCal address (replaced on each sync, expanded occurrences)
--   int_ics_feed      the secret, revocable LiMa ICS export URL (only a SHA-256 of the token is stored)
--   int_receipt       fields extracted from forwarded receipt/booking emails (raw email never stored)
--   int_place / int_place_event  places for geofence check-in + weather, and enter/exit events
-- Messenger/Zalo/Gmail notification data never reaches the server (on-device only). Server role only.
begin;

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

commit;
