-- MoMa migration 032: LiMa memories (D-035) - places visited, a memory timeline with moments, and month / quarter / year
-- summaries that can be compared with any earlier period (1 to 6+ years back) even after raw data has been trimmed.
--
-- New tables (all: RLS on, no grants to public/anon/authenticated, SECURITY DEFINER RPCs with pf_private.assert_owner,
-- execute granted to service_role only):
--   lf_place           one row per distinct place (auto from check-ins, geofence enters, MoMa spending); owner can
--                      rename, change kind, star, hide, merge, delete. Coordinates always rounded to 3 decimals (~100 m).
--   lf_place_month     visit days per place per month as a 31-bit day mask (idempotent, mergeable, durable): visits,
--                      first / last visit and "places visited in a period" survive check-in retention (730 days).
--   lf_place_tx        MoMa expense linked to a place (check-in within +-60 min, or a known merchant -> place link).
--   lf_place_link      NAME aliases (after merge / rename) and MERCHANT -> place links. Data only, never instructions.
--   lf_moment          a moment on the timeline: END-TO-END ENCRYPTED ciphertext (title, text, tags, local photo ids
--                      are all inside it), plus clear day / optional time / optional place. Photos never reach the
--                      server or R2 (owner decision, D-035): they stay on the phone, backed up by an encrypted export.
--   lf_period_summary  MONTH / QUARTER / YEAR stats, computed by the maintenance job for every closed period BEFORE the
--                      raw retention runs (pf_lifecycle_run is redefined below to do that first and to hold back the
--                      deletes of the source tables while summaries are behind). KEEP forever.
-- Changed: lf_checkin + place_id, mem_done; int_place_event + mem_done; pf_tx index (owner, created_at, id) for the
-- incremental linker; pf_lifecycle_state + memories watermarks. A check-in deleted by the owner clears its visit day
-- (trigger); a check-in deleted by retention keeps it (the visit already counted).
--
-- Storage estimate (one owner, heavy use; Postgres row + index overhead included):
--   lf_period_summary  17 rows/year x ~1.5 KB                                   ~ 26 KB/year
--   lf_place           ~150 new places/year x ~300 B                             ~ 45 KB/year
--   lf_place_month     ~40 places/month x 12 x ~80 B                             ~ 40 KB/year
--   lf_place_tx        ~700 linked expenses/year x ~100 B                        ~ 70 KB/year
--   lf_place_link      ~100 x ~130 B                                             ~ 13 KB/year
--   lf_moment          2 moments/day x 365 x ~0.8 KB (ciphertext, no photos)     ~ 600 KB/year
--   pf_tx index        ~5.500 tx/year x ~45 B                                    ~ 250 KB/year
--   lf_checkin columns +17 B/row (rows still deleted after 730 days)            ~ 10 KB
--   Total                                                                        ~ 1,0-1,1 MB/year (0,2% of 500 MB)
-- Summaries are tiny and kept forever, so a comparison with 6 (or 20) years ago never needs raw rows.
-- Server role only.
begin;

-- ---------------------------------------------------------------- tables
create table public.lf_place (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.pf_owner(user_id),
  name text not null check (length(name) between 1 and 160),
  norm_name text not null check (length(norm_name) <= 160),
  kind text not null default 'OTHER' check (kind in ('FOOD', 'CAFE', 'SHOP', 'WORK', 'SCHOOL', 'HOME', 'TRAVEL', 'OTHER')),
  kind_locked boolean not null default false,          -- owner chose the kind: auto rules never change it
  lat numeric(9, 6) not null check (lat between -90 and 90),
  lon numeric(9, 6) not null check (lon between -180 and 180),
  source text not null default 'CHECKIN' check (source in ('CHECKIN', 'GEOFENCE')),
  starred boolean not null default false,
  hidden boolean not null default false,
  first_visit date,
  last_visit date,
  visit_count integer not null default 0,               -- distinct days visited
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1
);
create index lf_place_owner_norm_idx on public.lf_place(owner_id, norm_name);
create index lf_place_owner_last_idx on public.lf_place(owner_id, last_visit desc);

create table public.lf_place_month (
  place_id uuid not null references public.lf_place(id) on delete cascade,
  owner_id uuid not null references public.pf_owner(user_id),
  month date not null check (extract(day from month) = 1),
  days integer not null default 0,                      -- bit (d - 1) set = visited on day d (Vietnam time)
  primary key (place_id, month)
);
create index lf_place_month_owner_idx on public.lf_place_month(owner_id, month);

create table public.lf_place_tx (
  tx_id uuid primary key references public.pf_tx(id) on delete cascade,
  owner_id uuid not null references public.pf_owner(user_id),
  place_id uuid not null references public.lf_place(id) on delete cascade,
  at timestamptz not null,
  how text not null check (how in ('CHECKIN', 'MERCHANT')),
  created_at timestamptz not null default now()
);
create index lf_place_tx_place_idx on public.lf_place_tx(place_id, at desc);
create index lf_place_tx_owner_idx on public.lf_place_tx(owner_id, at);

create table public.lf_place_link (
  id bigint generated always as identity primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  kind text not null check (kind in ('NAME', 'MERCHANT')),
  key text not null check (length(key) between 1 and 160),   -- normalized name / merchant
  lat numeric(9, 6),
  lon numeric(9, 6),
  place_id uuid not null references public.lf_place(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index lf_place_link_key_idx on public.lf_place_link(owner_id, kind, key);
create unique index lf_place_link_merchant_uq on public.lf_place_link(owner_id, key) where kind = 'MERCHANT';

create table public.lf_moment (
  id uuid primary key,                                  -- client uuid
  owner_id uuid not null references public.pf_owner(user_id),
  day date not null,                                    -- coarse local day (clear, for the timeline)
  at timestamptz,                                       -- optional time (clear)
  place_id uuid references public.lf_place(id) on delete set null,
  ciphertext text not null check (length(ciphertext) between 24 and 32768),   -- base64(nonce || sealed json)
  alg text not null default 'AES-256-GCM' check (alg in ('AES-256-GCM', 'XCHACHA20-POLY1305')),
  key_version integer not null default 1 check (key_version between 1 and 1000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1
);
create index lf_moment_owner_day_idx on public.lf_moment(owner_id, day desc, created_at desc);

create table public.lf_period_summary (
  owner_id uuid not null references public.pf_owner(user_id),
  period_kind text not null check (period_kind in ('MONTH', 'QUARTER', 'YEAR')),
  period_start date not null check (extract(day from period_start) = 1),
  stats jsonb not null check (jsonb_typeof(stats) = 'object' and length(stats::text) <= 16000),
  narrative text check (narrative is null or length(narrative) <= 2000),
  narrative_at timestamptz,
  computed_at timestamptz not null default now(),
  primary key (owner_id, period_kind, period_start)
);

alter table public.lf_checkin
  add column place_id uuid references public.lf_place(id) on delete set null,
  add column mem_done boolean not null default false;
create index lf_checkin_mem_todo_idx on public.lf_checkin(owner_id, at) where not mem_done;
create index lf_checkin_place_idx on public.lf_checkin(place_id, at) where place_id is not null;
alter table public.int_place_event add column mem_done boolean not null default false;
create index if not exists pf_tx_owner_created_idx on public.pf_tx(owner_id, created_at, id);
alter table public.pf_lifecycle_state
  add column mem_month_through date,                    -- last closed month summarized (in order)
  add column mem_tx_at timestamptz,                     -- linker cursor over pf_tx (created_at, id)
  add column mem_tx_id uuid;

do $$ declare t text; begin
  foreach t in array array['lf_place', 'lf_place_month', 'lf_place_tx', 'lf_place_link', 'lf_moment', 'lf_period_summary'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated', t);
  end loop;
end $$;

-- ---------------------------------------------------------------- helpers
-- Vietnamese-insensitive key: NFC, both cases of every accented letter folded, punctuation to spaces.
create function pf_private.mem_norm(p text) returns text
language sql immutable set search_path = pg_catalog as $$
  select left(btrim(regexp_replace(regexp_replace(lower(translate(normalize(coalesce(p, ''), NFC),
    'àáảãạăằắẳẵặâầấẩẫậèéẻẽẹêềếểễệìíỉĩịòóỏõọôồốổỗộơờớởỡợùúủũụưừứửữựỳýỷỹỵđÀÁẢÃẠĂẰẮẲẴẶÂẦẤẨẪẬÈÉẺẼẸÊỀẾỂỄỆÌÍỈĨỊÒÓỎÕỌÔỒỐỔỖỘƠỜỚỞỠỢÙÚỦŨỤƯỪỨỬỮỰỲÝỶỸỴĐ',
    repeat('a', 17) || repeat('e', 11) || repeat('i', 5) || repeat('o', 17) || repeat('u', 11) || repeat('y', 5) || 'd'
    || repeat('a', 17) || repeat('e', 11) || repeat('i', 5) || repeat('o', 17) || repeat('u', 11) || repeat('y', 5) || 'd')),
    '[^a-z0-9]+', ' ', 'g'), '\s+', ' ', 'g')), 160)
$$;

-- Kind from the check-in type (geofence kind, OSM-like type) or, failing that, words in the name. Name text is data:
-- it only selects one of the fixed kinds.
create function pf_private.mem_kind(p_type text, p_norm text) returns text
language plpgsql immutable set search_path = pg_catalog as $$
declare t text := lower(coalesce(p_type, '')); n text := coalesce(p_norm, '');
begin
  if t = 'geofence_home' then return 'HOME'; end if;
  if t = 'geofence_work' then return 'WORK'; end if;
  if t = 'geofence_school' then return 'SCHOOL'; end if;
  if t ~ '(cafe|coffee)' then return 'CAFE'; end if;
  if t ~ '(restaurant|fast_food|food|bar|pub|ice_cream|biergarten)' then return 'FOOD'; end if;
  if t ~ '(shop|supermarket|mall|marketplace|convenience|department_store)' then return 'SHOP'; end if;
  if t ~ '(school|university|college|kindergarten)' then return 'SCHOOL'; end if;
  if t ~ '(office|company|workplace)' then return 'WORK'; end if;
  if t ~ '(hotel|guest_house|hostel|resort|attraction|museum|tourism|airport|station|viewpoint|beach)' then return 'TRAVEL'; end if;
  if n ~ '\m(ca phe|cafe|caphe|coffee|tra sua|highlands|starbucks|phuc long|katinat|cong ca phe)\M' then return 'CAFE'; end if;
  if n ~ '\m(quan|nha hang|pho|bun|com|banh mi|lau|nuong|oc|restaurant|bbq|kfc|lotteria|jollibee|mcdonald|pizza|bia|an vat|buffet)\M' then return 'FOOD'; end if;
  if n ~ '\m(sieu thi|cho|cua hang|shop|mart|winmart|bach hoa xanh|circle k|ministop|aeon|vincom|lotte|go|emart|tap hoa)\M' then return 'SHOP'; end if;
  if n ~ '\m(truong|dai hoc|hoc vien|school|university|trung tam ngoai ngu)\M' then return 'SCHOOL'; end if;
  if n ~ '\m(cong ty|van phong|office|toa nha)\M' then return 'WORK'; end if;
  if n ~ '\m(khach san|hotel|resort|homestay|san bay|ben xe|nha ga|bai bien)\M' then return 'TRAVEL'; end if;
  if n ~ '^(nha|nha rieng|nha minh|home)$' then return 'HOME'; end if;
  return 'OTHER';
end $$;

create function pf_private.mem_dist_m(a_lat numeric, a_lon numeric, b_lat numeric, b_lon numeric) returns double precision
language sql immutable set search_path = pg_catalog as $$
  select 111320.0 * sqrt(power((a_lat - b_lat)::double precision, 2)
                       + power(((a_lon - b_lon)::double precision) * cos(radians(((a_lat + b_lat) / 2)::double precision)), 2))
$$;

create function pf_private.mem_day(p timestamptz) returns date
language sql stable set search_path = pg_catalog as $$
  select (p at time zone 'Asia/Ho_Chi_Minh')::date
$$;

-- Number of visit days in a mask.
create function pf_private.mem_bits(p integer) returns integer
language sql immutable set search_path = pg_catalog as $$
  select bit_count(coalesce(p, 0)::bit(32))::integer
$$;

-- Visit days of a month mask that fall between p_from and p_to (inclusive).
create function pf_private.mem_bits_in(p_days integer, p_month date, p_from date, p_to date) returns integer
language plpgsql immutable set search_path = pg_catalog as $$
declare lo integer; hi integer; last date := (p_month + interval '1 month')::date - 1;
begin
  if p_to < p_month or p_from > last then return 0; end if;
  lo := extract(day from greatest(p_from, p_month))::integer;
  hi := extract(day from least(p_to, last))::integer;
  return bit_count(((coalesce(p_days, 0)::bigint & (((1::bigint << hi) - 1) & ~((1::bigint << (lo - 1)) - 1))))::bit(64))::integer;
end $$;

create function pf_private.mem_place_refresh(p_place uuid) returns void
language sql set search_path = pg_catalog, public as $$
  update public.lf_place p
     set visit_count = coalesce(s.n, 0), first_visit = s.f, last_visit = s.l
    from (select sum(pf_private.mem_bits(m.days))::integer as n,
                 min(m.month + (select min(g) from generate_series(0, 30) g where m.days & (1 << g) <> 0)) as f,
                 max(m.month + (select max(g) from generate_series(0, 30) g where m.days & (1 << g) <> 0)) as l
            from public.lf_place_month m where m.place_id = p_place and m.days <> 0) s
   where p.id = p_place
$$;

create function pf_private.mem_mark(p_owner uuid, p_place uuid, p_day date) returns void
language plpgsql set search_path = pg_catalog, public as $$
begin
  insert into public.lf_place_month(place_id, owner_id, month, days)
    values (p_place, p_owner, date_trunc('month', p_day::timestamp)::date, 1 << (extract(day from p_day)::integer - 1))
  on conflict (place_id, month) do update set days = public.lf_place_month.days | excluded.days;
  perform pf_private.mem_place_refresh(p_place);
end $$;

-- The place for a named point: same normalized name within ~150 m, else a NAME alias within ~150 m, else a new place.
-- Without a name: the nearest known place within ~80 m, else none.
create function pf_private.mem_place_for(p_owner uuid, p_name text, p_type text, p_lat numeric, p_lon numeric, p_source text) returns uuid
language plpgsql set search_path = pg_catalog, public as $$
declare v_norm text := pf_private.mem_norm(p_name); v uuid; v_name text := left(btrim(coalesce(p_name, '')), 160);
begin
  if p_lat is null or p_lon is null then return null; end if;
  if v_norm = '' then
    select id into v from public.lf_place where owner_id = p_owner and abs(lat - p_lat) < 0.002 and abs(lon - p_lon) < 0.002
       and pf_private.mem_dist_m(lat, lon, p_lat, p_lon) <= 80
     order by pf_private.mem_dist_m(lat, lon, p_lat, p_lon) limit 1;
    return v;
  end if;
  select id into v from public.lf_place where owner_id = p_owner and norm_name = v_norm
     and pf_private.mem_dist_m(lat, lon, p_lat, p_lon) <= 150
   order by pf_private.mem_dist_m(lat, lon, p_lat, p_lon) limit 1;
  if v is not null then return v; end if;
  select place_id into v from public.lf_place_link where owner_id = p_owner and kind = 'NAME' and key = v_norm
     and lat is not null and pf_private.mem_dist_m(lat, lon, p_lat, p_lon) <= 150
   order by pf_private.mem_dist_m(lat, lon, p_lat, p_lon) limit 1;
  if v is not null then return v; end if;
  insert into public.lf_place(owner_id, name, norm_name, kind, lat, lon, source)
    values (p_owner, v_name, v_norm, pf_private.mem_kind(p_type, v_norm), round(p_lat, 3), round(p_lon, 3), p_source)
    returning id into v;
  return v;
end $$;

-- One MoMa expense: known merchant -> place, else the nearest check-in (+-60 min) whose place matches the merchant
-- (or any non home/work/school place when the expense has no merchant). Returns true when linked.
create function pf_private.mem_link_tx(p_owner uuid, t public.pf_tx) returns boolean
language plpgsql set search_path = pg_catalog, public as $$
declare m text := pf_private.mem_norm(t.merchant); v uuid; v_how text := 'MERCHANT';
begin
  if t.kind::text not in ('EXPENSE', 'UNKNOWN_DEBIT') or t.status not in ('POSTED', 'DRAFT') then return false; end if;
  if exists (select 1 from public.lf_place_tx where tx_id = t.id) then return false; end if;
  if m <> '' then
    select place_id into v from public.lf_place_link where owner_id = p_owner and kind = 'MERCHANT' and key = m limit 1;
  end if;
  if v is null then
    select c.place_id into v
      from public.lf_checkin c join public.lf_place p on p.id = c.place_id
     where c.owner_id = p_owner and c.at between t.effective_at - interval '60 minutes' and t.effective_at + interval '60 minutes'
       and ((m = '' and p.kind not in ('HOME', 'WORK', 'SCHOOL'))
            or (length(m) >= 3 and length(p.norm_name) >= 3 and (position(m in p.norm_name) > 0 or position(p.norm_name in m) > 0)))
     order by abs(extract(epoch from c.at - t.effective_at)) limit 1;
    v_how := 'CHECKIN';
    if v is not null and m <> '' then
      insert into public.lf_place_link(owner_id, kind, key, place_id) values (p_owner, 'MERCHANT', left(m, 160), v)
        on conflict (owner_id, key) where kind = 'MERCHANT' do nothing;
    end if;
  end if;
  if v is null then return false; end if;
  insert into public.lf_place_tx(tx_id, owner_id, place_id, at, how) values (t.id, p_owner, v, t.effective_at, v_how)
    on conflict (tx_id) do nothing;
  perform pf_private.mem_mark(p_owner, v, pf_private.mem_day(t.effective_at));
  return true;
end $$;

create function pf_private.mem_link_checkin(c public.lf_checkin) returns uuid
language plpgsql set search_path = pg_catalog, public as $$
declare v uuid; t public.pf_tx;
begin
  v := pf_private.mem_place_for(c.owner_id, c.place_name, c.place_type, c.lat, c.lon,
                                case when c.place_type like 'GEOFENCE\_%' escape '\' then 'GEOFENCE' else 'CHECKIN' end);
  update public.lf_checkin set place_id = v, mem_done = true where id = c.id;
  if v is not null then
    perform pf_private.mem_mark(c.owner_id, v, pf_private.mem_day(c.at));
    -- expenses already recorded around this check-in (the check-in may arrive after the money, offline outbox)
    for t in select * from public.pf_tx x where x.owner_id = c.owner_id
                and x.effective_at between c.at - interval '60 minutes' and c.at + interval '60 minutes'
                and x.kind in ('EXPENSE', 'UNKNOWN_DEBIT')
                and not exists (select 1 from public.lf_place_tx l where l.tx_id = x.id) loop
      perform pf_private.mem_link_tx(c.owner_id, t);
    end loop;
  end if;
  return v;
end $$;

-- Incremental, bounded place sync: unlinked check-ins, geofence enters without a check-in, new expenses (cursor).
create function pf_private.mem_sync(p_owner uuid, p_budget integer) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare c public.lf_checkin; e record; t public.pf_tx; n_c integer := 0; n_e integer := 0; n_t integer := 0; n_l integer := 0;
        cur_at timestamptz; cur_id uuid; v uuid;
begin
  for c in select * from public.lf_checkin where owner_id = p_owner and not mem_done order by at limit p_budget loop
    perform pf_private.mem_link_checkin(c);
    n_c := n_c + 1;
  end loop;
  for e in select ev.id, ev.at, ip.name, ip.kind, ip.lat, ip.lon from public.int_place_event ev join public.int_place ip on ip.id = ev.place_id
            where ev.owner_id = p_owner and ev.kind = 'ENTER' and not ev.mem_done order by ev.at limit p_budget loop
    if not exists (select 1 from public.lf_checkin where id = e.id) then
      v := pf_private.mem_place_for(p_owner, e.name, 'GEOFENCE_' || e.kind, e.lat, e.lon, 'GEOFENCE');
      if v is not null then perform pf_private.mem_mark(p_owner, v, pf_private.mem_day(e.at)); end if;
    end if;
    update public.int_place_event set mem_done = true where id = e.id;
    n_e := n_e + 1;
  end loop;
  insert into public.pf_lifecycle_state(owner_id) values (p_owner) on conflict do nothing;
  select mem_tx_at, mem_tx_id into cur_at, cur_id from public.pf_lifecycle_state where owner_id = p_owner for update;
  for t in select * from public.pf_tx where owner_id = p_owner
              and (created_at, id) > (coalesce(cur_at, '-infinity'::timestamptz), coalesce(cur_id, '00000000-0000-0000-0000-000000000000'::uuid))
            order by created_at, id limit p_budget loop
    if pf_private.mem_link_tx(p_owner, t) then n_l := n_l + 1; end if;
    cur_at := t.created_at; cur_id := t.id; n_t := n_t + 1;
  end loop;
  update public.pf_lifecycle_state set mem_tx_at = cur_at, mem_tx_id = cur_id where owner_id = p_owner;
  return jsonb_build_object('checkins', n_c, 'geofence', n_e, 'tx_scanned', n_t, 'tx_linked', n_l,
                            'more', n_c >= p_budget or n_e >= p_budget or n_t >= p_budget);
end $$;

-- A check-in the OWNER deletes takes its visit day away unless something else proves that visit. Retention deletes
-- (inside pf_lifecycle_run, flag moma.lifecycle) keep the day: the visit already happened and is counted.
create function pf_private.mem_checkin_deleted() returns trigger
language plpgsql set search_path = pg_catalog, public as $$
declare d date;
begin
  if old.place_id is null or coalesce(current_setting('moma.lifecycle', true), '') = 'on' then return old; end if;
  d := pf_private.mem_day(old.at);
  if not exists (select 1 from public.lf_checkin c where c.place_id = old.place_id and c.id <> old.id
                    and c.at >= (d::timestamp at time zone 'Asia/Ho_Chi_Minh') and c.at < ((d + 1)::timestamp at time zone 'Asia/Ho_Chi_Minh'))
     and not exists (select 1 from public.lf_place_tx x where x.place_id = old.place_id and pf_private.mem_day(x.at) = d) then
    update public.lf_place_month set days = days & ~(1 << (extract(day from d)::integer - 1))
     where place_id = old.place_id and month = date_trunc('month', d::timestamp)::date;
    perform pf_private.mem_place_refresh(old.place_id);
  end if;
  return old;
end $$;
create trigger lf_checkin_mem_delete after delete on public.lf_checkin for each row execute function pf_private.mem_checkin_deleted();

-- ---------------------------------------------------------------- summaries
create function pf_private.mem_period_end(p_kind text, p_start date) returns date
language sql immutable set search_path = pg_catalog as $$
  select (p_start + case p_kind when 'MONTH' then interval '1 month' when 'QUARTER' then interval '3 months' else interval '1 year' end)::date
$$;

create function pf_private.mem_period_ok(p_kind text, p_start date) returns boolean
language sql immutable set search_path = pg_catalog as $$
  select p_kind in ('MONTH', 'QUARTER', 'YEAR') and p_start is not null and extract(day from p_start) = 1
     and (p_kind = 'MONTH' or (p_kind = 'QUARTER' and extract(month from p_start)::integer % 3 = 1) or (p_kind = 'YEAR' and extract(month from p_start) = 1))
     and p_start between date '2000-01-01' and date '2999-12-01'
$$;

-- True while month p_month of table p_tbl is still complete (its oldest day is newer than the retention cutoff).
create function pf_private.mem_raw_ok(p_tbl text, p_month date) returns boolean
language sql stable set search_path = pg_catalog, public as $$
  select coalesce((select p_month >= ((now() - r.keep_for) at time zone 'Asia/Ho_Chi_Minh')::date
                     from pf_private.retention_policy r where r.tbl = p_tbl and r.action = 'DELETE' and r.keep_for is not null), true)
$$;

-- Income / spending of a period with the ledger rules of migration 028 (suspense counts, adjustments and transfers do
-- not, a cancelled transaction nets to 0), plus the top 5 spending categories ("Chưa phân loại" included).
create function pf_private.mem_money(p_owner uuid, p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql stable set search_path = pg_catalog, public as $$
declare v_exp numeric; v_inc numeric; v_top jsonb;
begin
  with l as (
    select pf_private.flow_class(a.class::text, a.code) as fc, a.code, c.id as cid, c.name as cname, sum(e.signed_amount::numeric) as amt
      from public.pf_entry e join public.pf_journal j on j.id = e.journal_id and j.posted
      join public.pf_ledger_account a on a.id = e.ledger_account_id
      left join public.pf_category c on c.ledger_account_id = a.id
     where j.owner_id = p_owner and j.effective_at >= p_from and j.effective_at < p_to
       and a.code not in ('SYS_ADJUSTMENT_IN', 'SYS_ADJUSTMENT_OUT')
       and pf_private.flow_class(a.class::text, a.code) in ('EXPENSE', 'INCOME')
     group by 1, 2, 3, 4)
  select coalesce(sum(amt) filter (where fc = 'EXPENSE'), 0), coalesce(-sum(amt) filter (where fc = 'INCOME'), 0),
         coalesce((select jsonb_agg(jsonb_build_object('name', x.name, 'amount', x.total::text) order by x.total desc)
                     from (select coalesce(l2.cname, 'Chưa phân loại') as name, sum(l2.amt) as total from l l2
                            where l2.fc = 'EXPENSE' and (l2.cid is not null or l2.code = 'SYS_SUSPENSE_DEBIT')
                            group by 1 having sum(l2.amt) > 0 order by 2 desc limit 5) x), '[]'::jsonb)
    into v_exp, v_inc, v_top from l;
  return jsonb_build_object('expense', round(v_exp)::text, 'income', round(v_inc)::text,
    'savings_rate', case when v_inc > 0 then round(100 * (v_inc - v_exp) / v_inc, 1) end, 'top_categories', v_top);
end $$;

-- Metrics that only exist in raw rows trimmed by retention (check-ins, health, mood, focus, habits, phone usage) for one
-- month. A metric whose rows may already be trimmed is null ("chưa có dữ liệu"), never a made-up zero.
create function pf_private.mem_month_raw(p_owner uuid, p_month date) returns jsonb
language plpgsql stable set search_path = pg_catalog, public as $$
declare tz constant text := 'Asia/Ho_Chi_Minh'; f timestamptz; t timestamptz; e date; today date; r jsonb := '{}'::jsonb;
        a numeric; b numeric; n integer; m integer;
begin
  f := p_month::timestamp at time zone tz;
  e := (p_month + interval '1 month')::date;
  t := e::timestamp at time zone tz;
  today := (now() at time zone tz)::date;
  r := r || jsonb_build_object('checkins', case when pf_private.mem_raw_ok('lf_checkin', p_month) then
          (select count(*) from public.lf_checkin where owner_id = p_owner and at >= f and at < t) end);
  if pf_private.mem_raw_ok('lf_health_day', p_month) then
    select sum(sleep_min) filter (where sleep_min > 0), count(*) filter (where sleep_min > 0),
           sum(steps) filter (where steps > 0), count(*) filter (where steps > 0)
      into a, n, b, m from public.lf_health_day where owner_id = p_owner and day >= p_month and day < e;
    r := r || jsonb_build_object('sleep', jsonb_build_object('sum', coalesce(a, 0), 'days', n, 'avg_min', case when n > 0 then round(a / n) end),
                                 'steps', jsonb_build_object('sum', coalesce(b, 0), 'days', m, 'avg', case when m > 0 then round(b / m) end));
  else
    r := r || jsonb_build_object('sleep', null, 'steps', null);
  end if;
  if pf_private.mem_raw_ok('lf_mood', p_month) then
    select sum(mood), count(*) into a, n from public.lf_mood where owner_id = p_owner and at >= f and at < t;
    r := r || jsonb_build_object('mood', jsonb_build_object('sum', coalesce(a, 0), 'n', n, 'avg', case when n > 0 then round(a / n, 1) end));
  else
    r := r || jsonb_build_object('mood', null);
  end if;
  if pf_private.mem_raw_ok('lf_focus', p_month) then
    select coalesce(sum(coalesce(actual_min, 0)), 0), count(*) into a, n from public.lf_focus
     where owner_id = p_owner and started_at >= f and started_at < t and ended_at is not null;
    r := r || jsonb_build_object('focus', jsonb_build_object('minutes', a, 'sessions', n));
  else
    r := r || jsonb_build_object('focus', null);
  end if;
  if pf_private.mem_raw_ok('lf_habit_log', p_month) then
    select coalesce(sum(greatest(0, least(e - 1, today,
              case when h.archived then (h.updated_at at time zone tz)::date else e - 1 end)
              - greatest(p_month, (h.created_at at time zone tz)::date) + 1)), 0)
      into a from public.lf_habit h where h.owner_id = p_owner and h.period = 'DAY';
    select count(*) into n from public.lf_habit_log l join public.lf_habit h on h.id = l.habit_id
     where l.owner_id = p_owner and h.period = 'DAY' and l.day >= p_month and l.day < e and l.count >= h.target;
    r := r || jsonb_build_object('habits', jsonb_build_object('done', n, 'due', a, 'pct', case when a > 0 then least(100, round(100 * n / a)) end));
  else
    r := r || jsonb_build_object('habits', null);
  end if;
  if pf_private.mem_raw_ok('lf_usage_day', p_month) then
    select sum(total_min), count(*), coalesce(sum(late_night_min), 0) into a, n, b
      from public.lf_usage_day where owner_id = p_owner and day >= p_month and day < e;
    r := r || jsonb_build_object('usage', jsonb_build_object('sum', coalesce(a, 0), 'days', n, 'avg_min_per_day', case when n > 0 then round(a / n) end,
                                 'late_night_min', b, 'late_night_avg', case when n > 0 then round(b / n) end));
  else
    r := r || jsonb_build_object('usage', null);
  end if;
  return r;
end $$;

-- Metrics from durable tables (places, moments, ledger): always recomputed live, any period, any age.
create function pf_private.mem_durable(p_owner uuid, p_from date, p_to date) returns jsonb
language plpgsql stable set search_path = pg_catalog, public as $$
declare tz constant text := 'Asia/Ho_Chi_Minh';
begin
  return jsonb_build_object(
    'places', jsonb_build_object(
      'visited', (select count(distinct m.place_id) from public.lf_place_month m where m.owner_id = p_owner and m.month >= p_from and m.month < p_to and m.days <> 0),
      'new', (select count(*) from public.lf_place p where p.owner_id = p_owner and p.first_visit >= p_from and p.first_visit < p_to),
      'top', coalesce((select jsonb_agg(jsonb_build_object('place_id', x.id, 'name', x.name, 'kind', x.kind, 'visits', x.v) order by x.v desc, x.name)
                         from (select p.id, p.name, p.kind, sum(pf_private.mem_bits(m.days))::integer as v
                                 from public.lf_place_month m join public.lf_place p on p.id = m.place_id
                                where m.owner_id = p_owner and m.month >= p_from and m.month < p_to and m.days <> 0 and not p.hidden
                                group by p.id, p.name, p.kind order by v desc, p.name limit 5) x), '[]'::jsonb)),
    'moments', (select count(*) from public.lf_moment where owner_id = p_owner and day >= p_from and day < p_to),
    'money', pf_private.mem_money(p_owner, p_from::timestamp at time zone tz, p_to::timestamp at time zone tz));
end $$;

-- Full stats of a period. Raw metrics come from the stored MONTH summaries (or the raw rows when a month has none, or
-- always when p_fresh); durable metrics are recomputed. Sums are null when any month is unknown; averages use the
-- months that are known.
create function pf_private.mem_stats(p_owner uuid, p_kind text, p_start date, p_fresh boolean) returns jsonb
language plpgsql stable set search_path = pg_catalog, public as $$
declare e date := pf_private.mem_period_end(p_kind, p_start); m date := p_start; ms jsonb; d jsonb;
        ck bigint := 0; ck_ok boolean := true;
        sl_s numeric := 0; sl_n integer := 0; st_s numeric := 0; st_n integer := 0; mo_s numeric := 0; mo_n integer := 0;
        fo_m numeric := 0; fo_n integer := 0; fo_ok boolean := true; ha_d numeric := 0; ha_u numeric := 0; ha_any boolean := false;
        us_s numeric := 0; us_n integer := 0; us_l numeric := 0; us_ok boolean := true; any_raw boolean := false;
        today date := (now() at time zone 'Asia/Ho_Chi_Minh')::date;
begin
  while m < e loop
    ms := null;
    if not p_fresh then
      select stats into ms from public.lf_period_summary where owner_id = p_owner and period_kind = 'MONTH' and period_start = m;
    end if;
    if ms is null then ms := pf_private.mem_month_raw(p_owner, m); end if;
    if m > today then ms := null; end if;  -- future months: nothing to add
    if ms is not null then
      if jsonb_typeof(ms->'checkins') = 'number' then ck := ck + (ms->>'checkins')::bigint; else ck_ok := false; end if;
      if jsonb_typeof(ms->'sleep') = 'object' then sl_s := sl_s + (ms#>>'{sleep,sum}')::numeric; sl_n := sl_n + (ms#>>'{sleep,days}')::integer; end if;
      if jsonb_typeof(ms->'steps') = 'object' then st_s := st_s + (ms#>>'{steps,sum}')::numeric; st_n := st_n + (ms#>>'{steps,days}')::integer; end if;
      if jsonb_typeof(ms->'mood') = 'object' then mo_s := mo_s + (ms#>>'{mood,sum}')::numeric; mo_n := mo_n + (ms#>>'{mood,n}')::integer; end if;
      if jsonb_typeof(ms->'focus') = 'object' then fo_m := fo_m + (ms#>>'{focus,minutes}')::numeric; fo_n := fo_n + (ms#>>'{focus,sessions}')::integer; else fo_ok := false; end if;
      if jsonb_typeof(ms->'habits') = 'object' then ha_d := ha_d + (ms#>>'{habits,done}')::numeric; ha_u := ha_u + (ms#>>'{habits,due}')::numeric; ha_any := true; end if;
      if jsonb_typeof(ms->'usage') = 'object' then us_s := us_s + (ms#>>'{usage,sum}')::numeric; us_n := us_n + (ms#>>'{usage,days}')::integer; us_l := us_l + (ms#>>'{usage,late_night_min}')::numeric; else us_ok := false; end if;
    end if;
    m := (m + interval '1 month')::date;
  end loop;
  d := pf_private.mem_durable(p_owner, p_start, e);
  any_raw := (ck_ok and ck > 0) or sl_n > 0 or st_n > 0 or mo_n > 0 or fo_n > 0 or us_n > 0;
  return jsonb_build_object(
    'kind', p_kind, 'start', p_start, 'end', e - 1,
    'has_data', any_raw or (d#>>'{places,visited}')::integer > 0 or (d->>'moments')::integer > 0
                or (d#>>'{money,expense}')::numeric > 0 or (d#>>'{money,income}')::numeric > 0,
    'places', d->'places', 'moments', d->'moments', 'money', d->'money',
    'checkins', case when ck_ok then ck end,
    'sleep', jsonb_build_object('sum', sl_s, 'days', sl_n, 'avg_min', case when sl_n > 0 then round(sl_s / sl_n) end),
    'steps', jsonb_build_object('sum', st_s, 'days', st_n, 'avg', case when st_n > 0 then round(st_s / st_n) end),
    'mood', jsonb_build_object('sum', mo_s, 'n', mo_n, 'avg', case when mo_n > 0 then round(mo_s / mo_n, 1) end),
    'focus', case when fo_ok then jsonb_build_object('minutes', fo_m, 'sessions', fo_n) end,
    'habits', case when ha_any then jsonb_build_object('done', ha_d, 'due', ha_u, 'pct', case when ha_u > 0 then least(100, round(100 * ha_d / ha_u)) end) end,
    'usage', case when us_ok then jsonb_build_object('sum', us_s, 'days', us_n, 'avg_min_per_day', case when us_n > 0 then round(us_s / us_n) end,
                                                     'late_night_min', us_l, 'late_night_avg', case when us_n > 0 then round(us_l / us_n) end) end);
end $$;

-- First month with anything to summarize (life data, places, moments or income / spending).
create function pf_private.mem_first_month(p_owner uuid) returns date
language sql stable set search_path = pg_catalog, public as $$
  select date_trunc('month', least(
    (select min(pf_private.mem_day(at)) from public.lf_checkin where owner_id = p_owner),
    (select min(day) from public.lf_health_day where owner_id = p_owner),
    (select min(pf_private.mem_day(at)) from public.lf_mood where owner_id = p_owner),
    (select min(day) from public.lf_usage_day where owner_id = p_owner),
    (select min(pf_private.mem_day(started_at)) from public.lf_focus where owner_id = p_owner),
    (select min(day) from public.lf_habit_log where owner_id = p_owner),
    (select min(day) from public.lf_moment where owner_id = p_owner),
    (select min(month) from public.lf_place_month where owner_id = p_owner),
    (select min(pf_private.mem_day(effective_at)) from public.pf_tx where owner_id = p_owner and status = 'POSTED'
        and kind in ('EXPENSE', 'INCOME', 'UNKNOWN_DEBIT', 'UNKNOWN_CREDIT'))))::date
$$;

create function pf_private.mem_store(p_owner uuid, p_kind text, p_start date, p_fresh boolean) returns void
language sql set search_path = pg_catalog, public as $$
  insert into public.lf_period_summary(owner_id, period_kind, period_start, stats, computed_at)
    values (p_owner, p_kind, p_start, pf_private.mem_stats(p_owner, p_kind, p_start, p_fresh), now())
  on conflict (owner_id, period_kind, period_start) do update set stats = excluded.stats, computed_at = now()
$$;

-- Bounded summary step: closed months in order from the first data month (late captures: the previous month is
-- refreshed once a day during the first 10 days), then every closed quarter / year whose months are all summarized.
create function pf_private.mem_summarize(p_owner uuid, p_budget integer) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare tz constant text := 'Asia/Ho_Chi_Minh'; vn timestamp := now() at time zone tz; cur date; prev date; thr date; m date;
        n integer := 0; np integer := 0; first_m date; r record; more boolean := false;
begin
  cur := date_trunc('month', vn)::date;
  prev := (cur - interval '1 month')::date;
  insert into public.pf_lifecycle_state(owner_id) values (p_owner) on conflict do nothing;
  select mem_month_through into thr from public.pf_lifecycle_state where owner_id = p_owner for update;
  if thr is null then
    first_m := pf_private.mem_first_month(p_owner);
    if first_m is null then return jsonb_build_object('months', 0, 'periods', 0, 'more', false); end if;
    m := first_m;
  else
    m := (thr + interval '1 month')::date;
  end if;
  while m <= prev and n < p_budget loop
    perform pf_private.mem_store(p_owner, 'MONTH', m, true);
    thr := m;
    update public.pf_lifecycle_state set mem_month_through = m where owner_id = p_owner;
    n := n + 1;
    m := (m + interval '1 month')::date;
  end loop;
  if m <= prev then more := true; end if;
  if n = 0 and thr >= prev and extract(day from vn) <= 10
     and coalesce((select computed_at from public.lf_period_summary where owner_id = p_owner and period_kind = 'MONTH' and period_start = prev), 'epoch')
         < now() - interval '20 hours' then
    perform pf_private.mem_store(p_owner, 'MONTH', prev, true);
    -- the quarter / year holding it is recomputed below
    delete from public.lf_period_summary where owner_id = p_owner and narrative is null and
      ((period_kind = 'QUARTER' and period_start = date_trunc('quarter', prev::timestamp)::date) or (period_kind = 'YEAR' and period_start = date_trunc('year', prev::timestamp)::date));
    n := 1;
  end if;
  if thr is not null then
    select min(period_start) into first_m from public.lf_period_summary where owner_id = p_owner and period_kind = 'MONTH';
    for r in select k.kind, k.s from (
               select 'QUARTER' as kind, g::date as s from generate_series(date_trunc('quarter', first_m::timestamp), date_trunc('quarter', thr::timestamp), interval '3 months') g
               union all
               select 'YEAR', g::date from generate_series(date_trunc('year', first_m::timestamp), date_trunc('year', thr::timestamp), interval '1 year') g) k
             where pf_private.mem_period_end(k.kind, k.s) <= (thr + interval '1 month')::date
               and pf_private.mem_period_end(k.kind, k.s) <= cur
               and not exists (select 1 from public.lf_period_summary x where x.owner_id = p_owner and x.period_kind = k.kind and x.period_start = k.s)
             order by k.s, k.kind loop
      if np >= p_budget then more := true; exit; end if;
      perform pf_private.mem_store(p_owner, r.kind, r.s, false);
      np := np + 1;
    end loop;
  end if;
  return jsonb_build_object('months', n, 'periods', np, 'through', thr, 'more', more);
end $$;

create function pf_private.mem_maintain(p_owner uuid) returns jsonb
language plpgsql set search_path = pg_catalog, public as $$
declare s jsonb; r jsonb;
begin
  s := pf_private.mem_sync(p_owner, 1000);
  r := pf_private.mem_summarize(p_owner, 24);
  return jsonb_build_object('sync', s, 'summaries', r,
                            'caught_up', not coalesce((s->>'more')::boolean, false) and not coalesce((r->>'more')::boolean, false));
end $$;

-- ---------------------------------------------------------------- lifecycle: memories first, then retention
-- Same as migration 022 plus: (1) place sync + period summaries run BEFORE any delete, (2) while they are behind, the
-- deletes of their source tables are held back (more = true, the job calls again), (3) retention deletes of check-ins
-- are flagged so the delete trigger keeps the visit days.
create or replace function public.pf_lifecycle_run(p_owner uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare p pf_private.retention_policy; n integer; res jsonb := '{}'::jsonb; more boolean := false;
        cur date; prev date; m date; first_m date; through date; done_months integer := 0; stats integer := 0; vn timestamp;
        mem jsonb; hold boolean;
begin
  perform pf_private.assert_owner(p_owner);
  perform pg_advisory_xact_lock(hashtext('moma-lifecycle'), hashtext(p_owner::text));
  perform set_config('moma.lifecycle', 'on', true);
  mem := pf_private.mem_maintain(p_owner);
  hold := not coalesce((mem->>'caught_up')::boolean, false);
  if hold then more := true; end if;
  for p in select * from pf_private.retention_policy where action <> 'KEEP' order by tbl loop
    if hold and p.tbl in ('lf_checkin', 'int_place_event', 'lf_health_day', 'lf_mood', 'lf_usage_day', 'lf_focus', 'lf_habit_log') then
      continue;
    end if;
    n := pf_private.lc_apply(p_owner, p);
    if n > 0 then res := res || jsonb_build_object(p.tbl, n); end if;
    if n >= p.batch then more := true; end if;
  end loop;

  vn := now() at time zone 'Asia/Ho_Chi_Minh';
  cur := date_trunc('month', vn)::date;
  prev := (cur - interval '1 month')::date;
  insert into public.pf_lifecycle_state(owner_id) values (p_owner) on conflict do nothing;
  select month_stat_through into through from public.pf_lifecycle_state where owner_id = p_owner for update;
  select date_trunc('month', min(j.effective_at) at time zone 'Asia/Ho_Chi_Minh')::date into first_m
    from public.pf_journal j
   where j.owner_id = p_owner and j.posted
     and exists (select 1 from public.pf_entry e join public.pf_category c on c.ledger_account_id = e.ledger_account_id
                  where e.journal_id = j.id);
  if first_m is not null then
    m := greatest(first_m, coalesce((through + interval '1 month')::date, first_m));
    while m <= prev and done_months < 3 loop
      stats := stats + pf_private.lc_month_stat(p_owner, m);
      update public.pf_lifecycle_state set month_stat_through = m where owner_id = p_owner;
      through := m;
      done_months := done_months + 1;
      m := (m + interval '1 month')::date;
    end loop;
    if m <= prev then more := true; end if;
    if done_months = 0 and through >= prev and extract(day from vn) <= 10
       and coalesce((select max(computed_at) from public.pf_month_stat where owner_id = p_owner and month = prev), 'epoch')
           < now() - interval '20 hours' then
      stats := stats + pf_private.lc_month_stat(p_owner, prev);
      done_months := 1;
    end if;
  end if;

  res := jsonb_build_object('tables', res, 'month_stats', stats, 'months', done_months, 'more', more, 'at', now(), 'memories', mem);
  update public.pf_lifecycle_state set last_run_at = now(), last_result = res, runs = runs + 1 where owner_id = p_owner;
  return res;
end $$;

-- ---------------------------------------------------------------- RPCs: places
create function pf_private.mem_place_json(p public.lf_place) returns jsonb
language sql stable set search_path = pg_catalog, public as $$
  select jsonb_build_object('id', p.id, 'name', p.name, 'kind', p.kind, 'lat', p.lat, 'lon', p.lon, 'source', p.source,
    'starred', p.starred, 'hidden', p.hidden, 'first_visit', p.first_visit, 'last_visit', p.last_visit, 'visit_count', p.visit_count,
    'total_spent', coalesce((select sum(x.amount) from public.lf_place_tx l join public.pf_tx x on x.id = l.tx_id
                              where l.place_id = p.id and x.status = 'POSTED'), 0)::text,
    'version', p.version, 'updated_at', p.updated_at)
$$;

create function public.pf_life_places_sync(p_owner uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return pf_private.mem_sync(p_owner, 300);
end $$;

-- List with filters (kind, period by day, search) and sort (visits / last visit / spent). Visits and spent are for
-- the period when one is given.
create function public.pf_life_places(p_owner uuid, p jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare v_kind text := p->>'kind'; v_q text := pf_private.mem_norm(p->>'q'); v_sort text := coalesce(p->>'sort', 'visits');
        v_from date; v_to date; v_lim integer; v_off integer; v_hidden boolean := coalesce((p->>'include_hidden')::boolean, false);
        tz constant text := 'Asia/Ho_Chi_Minh'; out jsonb; total integer;
begin
  perform pf_private.assert_owner(p_owner);
  begin
    v_from := nullif(p->>'from', '')::date; v_to := nullif(p->>'to', '')::date;
    v_lim := least(greatest(coalesce((p->>'limit')::integer, 50), 1), 100);
    v_off := least(greatest(coalesce((p->>'offset')::integer, 0), 0), 5000);
  exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_sort not in ('visits', 'last', 'spent', 'name') or (v_kind is not null and v_kind not in ('FOOD', 'CAFE', 'SHOP', 'WORK', 'SCHOOL', 'HOME', 'TRAVEL', 'OTHER'))
     or (v_from is null) <> (v_to is null) or v_to < v_from then
    perform pf_private.err('VALIDATION_FAILED');
  end if;
  with base as (
    select pl as r, pl.name, pl.starred, pl.last_visit,
      case when v_from is null then pl.visit_count else coalesce((select sum(pf_private.mem_bits_in(m.days, m.month, v_from, v_to)) from public.lf_place_month m
             where m.place_id = pl.id and m.month >= date_trunc('month', v_from::timestamp)::date and m.month <= v_to), 0)::integer end as v,
      coalesce((select sum(x.amount) from public.lf_place_tx l join public.pf_tx x on x.id = l.tx_id
                 where l.place_id = pl.id and x.status = 'POSTED'
                   and (v_from is null or (l.at >= v_from::timestamp at time zone tz and l.at < (v_to + 1)::timestamp at time zone tz))), 0) as spent
      from public.lf_place pl
     where pl.owner_id = p_owner and (v_hidden or not pl.hidden)
       and (v_kind is null or pl.kind = v_kind)
       and (v_q = '' or pl.norm_name like '%' || v_q || '%')),
  f as (select * from base where v_from is null or v > 0)
  select (select count(*) from f),
         coalesce((select jsonb_agg(pf_private.mem_place_json(x.r) || jsonb_build_object('visits', x.v, 'spent', x.spent::text)
                     order by x.starred desc,
                       case v_sort when 'visits' then x.v::numeric when 'spent' then x.spent else null end desc nulls last,
                       case when v_sort = 'last' then x.last_visit end desc nulls last, x.name)
                     from (select * from f
                            order by f.starred desc,
                              case v_sort when 'visits' then f.v::numeric when 'spent' then f.spent else null end desc nulls last,
                              case when v_sort = 'last' then f.last_visit end desc nulls last, f.name
                            limit v_lim offset v_off) x), '[]'::jsonb)
    into total, out;
  return jsonb_build_object('items', out, 'total', total, 'limit', v_lim, 'offset', v_off);
end $$;

create function public.pf_life_place(p_owner uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare pl public.lf_place;
begin
  perform pf_private.assert_owner(p_owner);
  select * into pl from public.lf_place where id = p_id and owner_id = p_owner;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  return pf_private.mem_place_json(pl) || jsonb_build_object(
    'months', coalesce((select jsonb_agg(jsonb_build_object('month', to_char(m.month, 'YYYY-MM'), 'visits', pf_private.mem_bits(m.days),
                 'days', (select jsonb_agg(g + 1 order by g) from generate_series(0, 30) g where m.days & (1 << g) <> 0)) order by m.month desc)
               from public.lf_place_month m where m.place_id = pl.id and m.days <> 0), '[]'::jsonb),
    'checkins', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'at', c.at, 'note', c.note) order by c.at desc)
               from (select * from public.lf_checkin where place_id = pl.id order by at desc limit 50) c), '[]'::jsonb),
    'spending', jsonb_build_object(
       'count', (select count(*) from public.lf_place_tx l join public.pf_tx x on x.id = l.tx_id where l.place_id = pl.id and x.status = 'POSTED'),
       'by_month', coalesce((select jsonb_agg(jsonb_build_object('month', s.mo, 'amount', s.total::text) order by s.mo desc)
               from (select to_char(l.at at time zone 'Asia/Ho_Chi_Minh', 'YYYY-MM') as mo, sum(x.amount) as total
                       from public.lf_place_tx l join public.pf_tx x on x.id = l.tx_id
                      where l.place_id = pl.id and x.status = 'POSTED' group by 1) s), '[]'::jsonb),
       'recent', coalesce((select jsonb_agg(jsonb_build_object('tx_id', r.id, 'amount', r.amount::text, 'at', r.effective_at, 'merchant', r.merchant, 'how', r.how) order by r.effective_at desc)
               from (select x.id, x.amount, x.effective_at, x.merchant, l.how from public.lf_place_tx l join public.pf_tx x on x.id = l.tx_id
                      where l.place_id = pl.id and x.status = 'POSTED' order by x.effective_at desc limit 20) r), '[]'::jsonb)),
    'merchants', coalesce((select jsonb_agg(k.key order by k.key) from public.lf_place_link k where k.place_id = pl.id and k.kind = 'MERCHANT'), '[]'::jsonb));
end $$;

-- Owner edits: name, kind (locks it), starred, hidden, a known merchant name for MoMa spending. A rename keeps the old
-- name as an alias so later check-ins with the old map name still land here.
create function public.pf_life_place_patch(p_owner uuid, p_id uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare pl public.lf_place; v_name text; v_norm text; v_m text; t public.pf_tx;
begin
  perform pf_private.assert_owner(p_owner);
  select * into pl from public.lf_place where id = p_id and owner_id = p_owner for update;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if p ? 'expected_version' and (p->>'expected_version')::integer <> pl.version then perform pf_private.err('VERSION_CONFLICT'); end if;
  if p ? 'name' then
    v_name := left(btrim(coalesce(p->>'name', '')), 160);
    v_norm := pf_private.mem_norm(v_name);
    if v_norm = '' then perform pf_private.err('VALIDATION_FAILED'); end if;
    if v_norm <> pl.norm_name then
      insert into public.lf_place_link(owner_id, kind, key, lat, lon, place_id) values (p_owner, 'NAME', pl.norm_name, pl.lat, pl.lon, pl.id);
    end if;
    pl.name := v_name; pl.norm_name := v_norm;
  end if;
  if p ? 'kind' then pl.kind := p->>'kind'; pl.kind_locked := true; end if;
  if p ? 'starred' then pl.starred := coalesce((p->>'starred')::boolean, false); end if;
  if p ? 'hidden' then pl.hidden := coalesce((p->>'hidden')::boolean, false); end if;
  update public.lf_place set name = pl.name, norm_name = pl.norm_name, kind = pl.kind, kind_locked = pl.kind_locked,
         starred = pl.starred, hidden = pl.hidden, version = version + 1, updated_at = now()
   where id = pl.id returning * into pl;
  if nullif(p->>'add_merchant', '') is not null then
    v_m := pf_private.mem_norm(p->>'add_merchant');
    if v_m = '' then perform pf_private.err('VALIDATION_FAILED'); end if;
    insert into public.lf_place_link(owner_id, kind, key, place_id) values (p_owner, 'MERCHANT', v_m, pl.id)
      on conflict (owner_id, key) where kind = 'MERCHANT' do update set place_id = excluded.place_id;
    -- earlier unlinked expenses with that merchant (last 2 years) join the place
    for t in select * from public.pf_tx x where x.owner_id = p_owner and x.merchant is not null and x.effective_at > now() - interval '730 days'
                and x.kind in ('EXPENSE', 'UNKNOWN_DEBIT') and not exists (select 1 from public.lf_place_tx l where l.tx_id = x.id)
                and pf_private.mem_norm(x.merchant) = v_m limit 500 loop
      perform pf_private.mem_link_tx(p_owner, t);
    end loop;
    select * into pl from public.lf_place where id = pl.id;
  end if;
  return pf_private.mem_place_json(pl);
exception when check_violation or invalid_text_representation or not_null_violation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

-- Merges p_id INTO p_into: visit days (OR), linked spending, check-ins, moments and aliases move; p_id is removed and
-- its name stays as an alias of p_into.
create function public.pf_life_place_merge(p_owner uuid, p_id uuid, p_into uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare a public.lf_place; b public.lf_place;
begin
  perform pf_private.assert_owner(p_owner);
  if p_id is null or p_into is null or p_id = p_into then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into a from public.lf_place where id = p_id and owner_id = p_owner for update;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  select * into b from public.lf_place where id = p_into and owner_id = p_owner for update;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  insert into public.lf_place_month(place_id, owner_id, month, days)
    select b.id, p_owner, month, days from public.lf_place_month where place_id = a.id
  on conflict (place_id, month) do update set days = public.lf_place_month.days | excluded.days;
  update public.lf_place_tx set place_id = b.id where place_id = a.id;
  update public.lf_checkin set place_id = b.id where place_id = a.id;
  update public.lf_moment set place_id = b.id where place_id = a.id;
  update public.lf_place_link set place_id = b.id where place_id = a.id;
  insert into public.lf_place_link(owner_id, kind, key, lat, lon, place_id) values (p_owner, 'NAME', a.norm_name, a.lat, a.lon, b.id);
  delete from public.lf_place where id = a.id;
  update public.lf_place set starred = b.starred or a.starred, version = version + 1, updated_at = now() where id = b.id;
  perform pf_private.mem_place_refresh(b.id);
  select * into b from public.lf_place where id = b.id;
  return pf_private.mem_place_json(b);
end $$;

-- Removes the place (its visit days, spending links and aliases). Check-ins and moments stay (place cleared); the
-- check-ins are already processed, so the place is not re-created from them.
create function public.pf_life_place_delete(p_owner uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare n integer;
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.lf_place where id = p_id and owner_id = p_owner;
  get diagnostics n = row_count;
  if n = 0 then perform pf_private.err('NOT_FOUND'); end if;
  return jsonb_build_object('deleted', true);
end $$;

-- ---------------------------------------------------------------- RPCs: moments (ciphertext only)
create function pf_private.mem_moment_json(m public.lf_moment) returns jsonb
language sql stable set search_path = pg_catalog, public as $$
  select jsonb_build_object('id', m.id, 'day', m.day, 'at', m.at, 'place_id', m.place_id,
    'place', (select jsonb_build_object('id', p.id, 'name', p.name, 'kind', p.kind) from public.lf_place p where p.id = m.place_id),
    'ciphertext', m.ciphertext, 'alg', m.alg, 'key_version', m.key_version, 'version', m.version,
    'created_at', m.created_at, 'updated_at', m.updated_at)
$$;

-- Create (id new) or update (expected_version required). Replaying the same create returns the stored row.
create function public.pf_life_moment_put(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare m public.lf_moment; v_id uuid; v_day date; v_at timestamptz; v_place uuid; v_ct text; created boolean := false;
begin
  perform pf_private.assert_owner(p_owner);
  begin
    v_id := (p->>'id')::uuid; v_day := (p->>'day')::date; v_at := nullif(p->>'at', '')::timestamptz; v_place := nullif(p->>'place_id', '')::uuid;
  exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null or v_day is null or v_day < date '2000-01-01' or v_day > (now() at time zone 'Asia/Ho_Chi_Minh')::date + 1 then
    perform pf_private.err('VALIDATION_FAILED');
  end if;
  if v_at is not null and abs(pf_private.mem_day(v_at) - v_day) > 1 then perform pf_private.err('VALIDATION_FAILED'); end if;
  if v_place is not null and not exists (select 1 from public.lf_place where id = v_place and owner_id = p_owner) then
    perform pf_private.err('VALIDATION_FAILED');
  end if;
  v_ct := pf_private.life_b64(p, 'ciphertext', 32768);
  select * into m from public.lf_moment where id = v_id for update;
  if found then
    if m.owner_id <> p_owner then perform pf_private.err('NOT_FOUND'); end if;
    if not (p ? 'expected_version') then
      if m.ciphertext = v_ct and m.day = v_day then return pf_private.mem_moment_json(m) || jsonb_build_object('created', false); end if;
      perform pf_private.err('VERSION_CONFLICT');
    end if;
    if (p->>'expected_version')::integer <> m.version then perform pf_private.err('VERSION_CONFLICT'); end if;
    update public.lf_moment set day = v_day, at = v_at, place_id = v_place, ciphertext = v_ct, alg = coalesce(p->>'alg', 'AES-256-GCM'),
           key_version = coalesce((p->>'key_version')::integer, 1), version = version + 1, updated_at = now()
     where id = v_id returning * into m;
  else
    insert into public.lf_moment(id, owner_id, day, at, place_id, ciphertext, alg, key_version)
      values (v_id, p_owner, v_day, v_at, v_place, v_ct, coalesce(p->>'alg', 'AES-256-GCM'), coalesce((p->>'key_version')::integer, 1))
      returning * into m;
    created := true;
  end if;
  return pf_private.mem_moment_json(m) || jsonb_build_object('created', created);
exception when check_violation or invalid_text_representation or not_null_violation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_moments(p_owner uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then perform pf_private.err('VALIDATION_FAILED'); end if;
  return coalesce((select jsonb_agg(pf_private.mem_moment_json(m) order by m.day desc, m.at desc nulls last, m.created_at desc)
                     from public.lf_moment m where m.owner_id = p_owner and m.day between p_from and p_to), '[]'::jsonb);
end $$;

create function public.pf_life_moment_get(p_owner uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare m public.lf_moment;
begin
  perform pf_private.assert_owner(p_owner);
  select * into m from public.lf_moment where id = p_id and owner_id = p_owner;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  return pf_private.mem_moment_json(m);
end $$;

create function public.pf_life_moment_delete(p_owner uuid, p_id uuid, p_expected integer) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare m public.lf_moment;
begin
  perform pf_private.assert_owner(p_owner);
  select * into m from public.lf_moment where id = p_id and owner_id = p_owner for update;
  if not found then return jsonb_build_object('deleted', false); end if;
  if p_expected is not null and p_expected <> m.version then perform pf_private.err('VERSION_CONFLICT'); end if;
  delete from public.lf_moment where id = p_id;
  return jsonb_build_object('deleted', true);
end $$;

-- ---------------------------------------------------------------- RPC: timeline
-- Days (newest first, keyset by day) between p_from and p_to with: check-ins (+ place), moments (ciphertext), journal
-- entry refs, the day's largest expense (>= 100.000 ₫), new places, steps record (best of the previous 90 days, >= 8.000),
-- long sleep (>= 8 h 30), habit streak milestones, mood average.
create function public.pf_life_timeline(p_owner uuid, p_from date, p_to date, p_cursor date, p_limit integer) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare tz constant text := 'Asia/Ho_Chi_Minh'; v_to date; v_lim integer; f timestamptz; t timestamptz; ms jsonb; ds date[]; n integer; out jsonb;
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then perform pf_private.err('VALIDATION_FAILED'); end if;
  v_lim := least(greatest(coalesce(p_limit, 14), 1), 31);
  v_to := case when p_cursor is null then p_to else least(p_to, p_cursor - 1) end;
  if v_to < p_from then return jsonb_build_object('days', '[]'::jsonb, 'next_cursor', null); end if;
  f := p_from::timestamp at time zone tz;
  t := (v_to + 1)::timestamp at time zone tz;

  -- habit streak milestones (DAY habits; the run may start up to 400 days before p_from)
  with s as (
    select h.id, h.name, l.day, l.day - (row_number() over (partition by h.id order by l.day))::integer as grp
      from public.lf_habit h join public.lf_habit_log l on l.habit_id = h.id
     where h.owner_id = p_owner and h.period = 'DAY' and l.count >= h.target and l.day between p_from - 400 and v_to),
  r as (select id, name, day, row_number() over (partition by id, grp order by day) as k from s)
  select coalesce(jsonb_agg(jsonb_build_object('d', day, 'habit_id', id, 'name', name, 'streak', k)), '[]'::jsonb) into ms
    from r where day between p_from and v_to and k in (7, 14, 21, 30, 50, 100, 150, 200, 365, 500, 730, 1000);

  select array_agg(d order by d desc) into ds from (
    select distinct d from (
      select pf_private.mem_day(at) as d from public.lf_checkin where owner_id = p_owner and at >= f and at < t
      union all select day from public.lf_moment where owner_id = p_owner and day between p_from and v_to
      union all select day from public.lf_journal where owner_id = p_owner and day between p_from and v_to
      union all select pf_private.mem_day(effective_at) from public.pf_tx where owner_id = p_owner and status = 'POSTED'
                  and kind in ('EXPENSE', 'UNKNOWN_DEBIT') and amount >= 100000 and effective_at >= f and effective_at < t
      union all select day from public.lf_health_day where owner_id = p_owner and day between p_from and v_to and (steps >= 8000 or sleep_min >= 510)
      union all select pf_private.mem_day(at) from public.lf_mood where owner_id = p_owner and at >= f and at < t
      union all select first_visit from public.lf_place where owner_id = p_owner and not hidden and first_visit between p_from and v_to
      union all select (x->>'d')::date from jsonb_array_elements(ms) x) a
    order by d desc limit v_lim + 1) b;
  n := coalesce(array_length(ds, 1), 0);
  if n = 0 then return jsonb_build_object('days', '[]'::jsonb, 'next_cursor', null); end if;
  if n > v_lim then ds := ds[1:v_lim]; end if;

  with items as (
    select pf_private.mem_day(c.at) as d, c.at as k, jsonb_build_object('type', 'CHECKIN', 'id', c.id, 'at', c.at, 'place_name', c.place_name, 'note', c.note,
             'place', case when p.id is null then null else jsonb_build_object('id', p.id, 'name', p.name, 'kind', p.kind, 'hidden', p.hidden) end) as j
      from public.lf_checkin c left join public.lf_place p on p.id = c.place_id
     where c.owner_id = p_owner and c.at >= f and c.at < t and pf_private.mem_day(c.at) = any(ds)
    union all
    select m.day, coalesce(m.at, (m.day::timestamp + interval '12 hours') at time zone tz), pf_private.mem_moment_json(m) || jsonb_build_object('type', 'MOMENT')
      from public.lf_moment m where m.owner_id = p_owner and m.day = any(ds)
    union all
    select j.day, null, jsonb_build_object('type', 'JOURNAL', 'id', j.id, 'version', j.version)
      from public.lf_journal j where j.owner_id = p_owner and j.day = any(ds)
    union all
    select x.d, x.effective_at, jsonb_build_object('type', 'SPEND', 'tx_id', x.id, 'amount', x.amount::text, 'at', x.effective_at, 'merchant', x.merchant,
             'place', (select jsonb_build_object('id', p.id, 'name', p.name, 'kind', p.kind) from public.lf_place_tx l join public.lf_place p on p.id = l.place_id where l.tx_id = x.id))
      from (select distinct on (pf_private.mem_day(effective_at)) pf_private.mem_day(effective_at) as d, id, amount, effective_at, merchant
              from public.pf_tx where owner_id = p_owner and status = 'POSTED' and kind in ('EXPENSE', 'UNKNOWN_DEBIT') and amount >= 100000
               and effective_at >= f and effective_at < t
             order by pf_private.mem_day(effective_at), amount desc, effective_at) x
     where x.d = any(ds)
    union all
    select p.first_visit, null, jsonb_build_object('type', 'NEW_PLACE', 'place', jsonb_build_object('id', p.id, 'name', p.name, 'kind', p.kind))
      from public.lf_place p where p.owner_id = p_owner and not p.hidden and p.first_visit = any(ds)
    union all
    select hd.day, null, jsonb_build_object('type', 'STEPS_RECORD', 'steps', hd.steps)
      from (select day, steps, max(steps) over (order by day range between interval '90 days' preceding and interval '1 day' preceding) as best
              from public.lf_health_day where owner_id = p_owner and day between p_from - 90 and v_to) hd
     where hd.day = any(ds) and hd.steps >= 8000 and hd.steps > coalesce(hd.best, 0)
    union all
    select day, null, jsonb_build_object('type', 'LONG_SLEEP', 'sleep_min', sleep_min)
      from public.lf_health_day where owner_id = p_owner and day = any(ds) and sleep_min >= 510
    union all
    select (x->>'d')::date, null, jsonb_build_object('type', 'HABIT_STREAK', 'habit_id', x->'habit_id', 'name', x->'name', 'streak', x->'streak')
      from jsonb_array_elements(ms) x where (x->>'d')::date = any(ds)
    union all
    select pf_private.mem_day(at), null, jsonb_build_object('type', 'MOOD', 'avg', round(avg(mood), 1), 'n', count(*))
      from public.lf_mood where owner_id = p_owner and at >= f and at < t and pf_private.mem_day(at) = any(ds)
     group by pf_private.mem_day(at))
  select jsonb_agg(jsonb_build_object('day', g.d, 'items', g.items) order by g.d desc) into out
    from (select d, jsonb_agg(j order by k nulls last, j->>'type') as items from items group by d) g;
  return jsonb_build_object('days', coalesce(out, '[]'::jsonb), 'next_cursor', case when n > v_lim then ds[v_lim] end);
end $$;

-- ---------------------------------------------------------------- RPCs: period summaries
-- Stats for several periods of one kind (compare). Closed periods: stored raw parts + live durable parts; the current
-- period is computed on demand and not stored; a future period is reported as FUTURE (no data).
create function public.pf_life_period_stats(p_owner uuid, p_kind text, p_starts date[]) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare s date; out jsonb := '[]'::jsonb; cur date; v_row public.lf_period_summary; st jsonb; status text;
begin
  perform pf_private.assert_owner(p_owner);
  if p_starts is null or coalesce(array_length(p_starts, 1), 0) not between 1 and 12 then perform pf_private.err('VALIDATION_FAILED'); end if;
  cur := (now() at time zone 'Asia/Ho_Chi_Minh')::date;
  foreach s in array p_starts loop
    if not pf_private.mem_period_ok(p_kind, s) then perform pf_private.err('VALIDATION_FAILED'); end if;
    v_row := null;
    select * into v_row from public.lf_period_summary where owner_id = p_owner and period_kind = p_kind and period_start = s;
    if s > cur then
      st := null; status := 'FUTURE';
    else
      st := pf_private.mem_stats(p_owner, p_kind, s, false);
      status := case when pf_private.mem_period_end(p_kind, s) > cur then 'LIVE' when v_row.period_start is not null then 'STORED' else 'COMPUTED' end;
      if not coalesce((st->>'has_data')::boolean, false) then status := 'NO_DATA'; end if;
    end if;
    out := out || jsonb_build_array(jsonb_build_object('kind', p_kind, 'start', s, 'status', status, 'stats', st,
      'narrative', v_row.narrative, 'narrative_at', v_row.narrative_at, 'computed_at', v_row.computed_at));
  end loop;
  return out;
end $$;

-- Stored summaries of a kind in a range (charts), newest first, at most 120.
create function public.pf_life_period_summaries(p_owner uuid, p_kind text, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_kind not in ('MONTH', 'QUARTER', 'YEAR') or p_from is null or p_to is null or p_to < p_from then perform pf_private.err('VALIDATION_FAILED'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('kind', s.period_kind, 'start', s.period_start, 'stats', s.stats, 'narrative', s.narrative,
                     'computed_at', s.computed_at) order by s.period_start desc)
                     from (select * from public.lf_period_summary where owner_id = p_owner and period_kind = p_kind
                              and period_start between p_from and p_to order by period_start desc limit 120) s), '[]'::jsonb);
end $$;

-- Saves an AI narrative on a stored (closed) period. Returns false when the period is not stored (open period).
create function public.pf_life_period_narrative(p_owner uuid, p_kind text, p_start date, p_text text) returns boolean
language plpgsql security definer set search_path = pg_catalog, public as $$
declare n integer;
begin
  perform pf_private.assert_owner(p_owner);
  if p_text is null or length(p_text) not between 1 and 2000 then perform pf_private.err('VALIDATION_FAILED'); end if;
  update public.lf_period_summary set narrative = p_text, narrative_at = now()
   where owner_id = p_owner and period_kind = p_kind and period_start = p_start;
  get diagnostics n = row_count;
  return n > 0;
end $$;

-- Maintenance step on demand (tests, owner "Tính lại"): one bounded memories pass without retention.
create function public.pf_life_memories_maintain(p_owner uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  perform pg_advisory_xact_lock(hashtext('moma-lifecycle'), hashtext(p_owner::text));
  return pf_private.mem_maintain(p_owner);
end $$;

-- ---------------------------------------------------------------- retention (migration 022 policy table)
do $$ begin
  if to_regclass('pf_private.retention_policy') is not null then
    insert into pf_private.retention_policy(tbl, action, ts_col, keep_for, extra_where, batch, why) values
      ('lf_place', 'KEEP', null, null, null, 1, 'Nơi đã đến: gọn, giữ lâu dài; chủ sở hữu xóa được'),
      ('lf_place_month', 'KEEP', null, null, null, 1, 'Ngày đến từng nơi theo tháng: giữ để so sánh nhiều năm sau khi check-in bị xóa'),
      ('lf_place_tx', 'KEEP', null, null, null, 1, 'Liên kết chi tiêu MoMa với nơi đến (sổ cái giữ mãi)'),
      ('lf_place_link', 'KEEP', null, null, null, 1, 'Tên gọi khác và tên nơi chi đã học của từng nơi'),
      ('lf_moment', 'KEEP', null, null, null, 1, 'Khoảnh khắc (đã mã hóa đầu-cuối): chỉ chủ sở hữu xóa'),
      ('lf_period_summary', 'KEEP', null, null, null, 1, 'Tổng kết tháng/quý/năm: dữ liệu cô đặc, giữ mãi để so sánh nhiều năm')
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

commit;
