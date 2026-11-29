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
begin;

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

commit;
