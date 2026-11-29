-- MoMa migration 023: LiMa (Life Manage) — the owner's life/time app on the same backend (D-029).
-- Time blocks (lf_event), to-dos (lf_task), habits + daily check-ins (lf_habit, lf_habit_log), quick journal lines
-- parsed from chat (lf_log), life goals (lf_goal) and weekly reviews (lf_review). Same rules as the finance side:
-- single owner, RLS on, server role only, SECURITY DEFINER RPCs with pf_private.assert_owner, client-chosen ids so
-- every write is idempotent (a retry with the same id updates the same row). No ledger tables are touched.
begin;

create table public.lf_event (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  title text not null check (length(title) between 1 and 120),
  kind text not null default 'OTHER' check (kind in ('WORK', 'STUDY', 'MEAL', 'COMMUTE', 'REST', 'SPORT', 'SLEEP', 'SOCIAL', 'OTHER')),
  start_at timestamptz not null,
  end_at timestamptz,
  place text check (length(place) <= 120),
  note text check (length(note) <= 500),
  -- TEMPLATE / RECURRING / AUTO (task or habit placed by the engine) / PLAN (MoMa event plan) rows are generated per
  -- day (gen_day) and replaced on regeneration unless the owner touched them (locked) or they are done/skipped.
  source text not null default 'MANUAL' check (source in ('AI', 'MANUAL', 'ROUTINE', 'LOG', 'TEMPLATE', 'RECURRING', 'AUTO', 'PLAN')),
  status text not null default 'PLANNED' check (status in ('PLANNED', 'DONE', 'SKIPPED')),
  plan_id uuid,            -- optional MoMa event plan (pf_event_plan) for "đi nhậu tối thứ 7"
  gen_day date,
  template_block_id uuid,
  recurring_id uuid,
  task_id uuid,
  habit_id uuid,
  flexible boolean not null default false,
  locked boolean not null default false,
  actual_start timestamptz,
  actual_end timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1,
  check (end_at is null or end_at > start_at),
  check (end_at is null or end_at - start_at <= interval '24 hours')
);
create index lf_event_owner_start_idx on public.lf_event(owner_id, start_at);
create index lf_event_gen_idx on public.lf_event(owner_id, gen_day) where gen_day is not null;

create table public.lf_task (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  title text not null check (length(title) between 1 and 160),
  note text check (length(note) <= 500),
  due_at timestamptz,
  priority smallint not null default 2 check (priority between 1 and 3), -- 1 cao, 2 vừa, 3 thấp
  estimate_min smallint not null default 30 check (estimate_min between 5 and 600),
  energy text not null default 'ANY' check (energy in ('HIGH', 'LOW', 'ANY')), -- việc cần tập trung / việc nhẹ
  placed_event_id uuid,    -- the AUTO block the engine reserved for it
  carried_count integer not null default 0,
  goal_id uuid,
  done_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1
);
create index lf_task_owner_idx on public.lf_task(owner_id, done_at, due_at);

create table public.lf_habit (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  name text not null check (length(name) between 1 and 80),
  kind text not null default 'OTHER' check (kind in ('WORK', 'STUDY', 'MEAL', 'COMMUTE', 'REST', 'SPORT', 'SLEEP', 'SOCIAL', 'OTHER')),
  target integer not null default 1 check (target between 1 and 100),
  period text not null default 'DAY' check (period in ('DAY', 'WEEK')),
  unit text check (length(unit) <= 20),
  usual_time time,         -- placed at this time each day when free (e.g. đọc sách 21:30)
  minutes smallint not null default 15 check (minutes between 5 and 240),
  archived boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1
);
create index lf_habit_owner_idx on public.lf_habit(owner_id, archived);

create table public.lf_habit_log (
  habit_id uuid not null references public.lf_habit(id) on delete cascade,
  owner_id uuid not null references public.pf_owner(user_id),
  day date not null,
  count integer not null default 0 check (count between 0 and 1000),
  updated_at timestamptz not null default now(),
  primary key (habit_id, day)
);
create index lf_habit_log_owner_idx on public.lf_habit_log(owner_id, day);

create table public.lf_log (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  text text not null check (length(text) between 1 and 500),
  at timestamptz not null default now(),
  parsed jsonb not null default '{}'::jsonb check (jsonb_typeof(parsed) = 'object'),
  event_id uuid references public.lf_event(id) on delete set null,
  created_at timestamptz not null default now()
);
create index lf_log_owner_idx on public.lf_log(owner_id, at desc);

create table public.lf_goal (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  title text not null check (length(title) between 1 and 120),
  area text not null default 'LIFE' check (area in ('STUDY', 'HEALTH', 'CAREER', 'LIFE')),
  target_date date,
  note text check (length(note) <= 500),
  money_goal_id uuid,      -- optional MoMa savings goal (pf_goal) when the goal costs money
  done_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1
);
create index lf_goal_owner_idx on public.lf_goal(owner_id, done_at);

create table public.lf_review (
  owner_id uuid not null references public.pf_owner(user_id),
  week_start date not null,
  stats jsonb not null default '{}'::jsonb,
  summary text not null default '' check (length(summary) <= 2000),
  suggestions jsonb not null default '[]'::jsonb check (jsonb_typeof(suggestions) = 'array'),
  created_at timestamptz not null default now(),
  primary key (owner_id, week_start)
);

-- Day templates ("Ngày thường", "Thứ 7", "Chủ nhật", custom): ISO weekdays 1..7 and their anchor blocks.
create table public.lf_template (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  name text not null check (length(name) between 1 and 60),
  days smallint[] not null check (days <@ array[1, 2, 3, 4, 5, 6, 7]::smallint[] and cardinality(days) between 1 and 7),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1
);
create index lf_template_owner_idx on public.lf_template(owner_id);

create table public.lf_template_block (
  id uuid primary key,
  template_id uuid not null references public.lf_template(id) on delete cascade,
  owner_id uuid not null references public.pf_owner(user_id),
  title text not null check (length(title) between 1 and 80),
  kind text not null default 'OTHER' check (kind in ('WORK', 'STUDY', 'MEAL', 'COMMUTE', 'REST', 'SPORT', 'SLEEP', 'SOCIAL', 'OTHER')),
  start_time time not null,
  end_time time not null,   -- end <= start means "next day" (sleep 23:00 → 06:30)
  flexible boolean not null default false, -- meals/commute may shift for a conflicting one-off event
  ord smallint not null default 0
);
create index lf_template_block_tpl_idx on public.lf_template_block(template_id);

-- Recurring events (RRULE-lite): weekly on ISO weekdays, every `interval_weeks` weeks from start_date until `until`.
create table public.lf_recurring (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  title text not null check (length(title) between 1 and 120),
  kind text not null default 'OTHER' check (kind in ('WORK', 'STUDY', 'MEAL', 'COMMUTE', 'REST', 'SPORT', 'SLEEP', 'SOCIAL', 'OTHER')),
  days smallint[] not null check (days <@ array[1, 2, 3, 4, 5, 6, 7]::smallint[] and cardinality(days) between 1 and 7),
  start_time time not null,
  end_time time not null,
  interval_weeks smallint not null default 1 check (interval_weeks between 1 and 8),
  start_date date not null,
  until date,
  place text check (length(place) <= 120),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1,
  check (until is null or until >= start_date)
);
create index lf_recurring_owner_idx on public.lf_recurring(owner_id, active);

-- One row per materialised day: when it was generated and whether an edit made it stale.
create table public.lf_day (
  owner_id uuid not null references public.pf_owner(user_id),
  day date not null,
  generated_at timestamptz not null default now(),
  dirty boolean not null default false,
  primary key (owner_id, day)
);

-- Carry-over history: unfinished tasks moved to the next day (nothing silently dropped).
create table public.lf_task_carry (
  id bigserial primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  task_id uuid not null references public.lf_task(id) on delete cascade,
  from_day date not null,
  to_day date not null,
  created_at timestamptz not null default now(),
  unique (task_id, from_day)
);

create table public.lf_settings (
  owner_id uuid primary key references public.pf_owner(user_id),
  lead_min smallint not null default 10 check (lead_min between 0 and 120),
  brief_time time,                       -- null = 15 minutes after the day's wake time
  checkin_time time not null default '21:30',
  auto_generate boolean not null default true,
  updated_at timestamptz not null default now()
);

do $$ declare t text; begin
  foreach t in array array['lf_event', 'lf_task', 'lf_habit', 'lf_habit_log', 'lf_log', 'lf_goal', 'lf_review',
                           'lf_template', 'lf_template_block', 'lf_recurring', 'lf_day', 'lf_task_carry', 'lf_settings'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated', t);
  end loop;
end $$;

-- ---------------------------------------------------------------- helpers
create function pf_private.life_text(p jsonb, k text, maxlen integer) returns text
language sql immutable set search_path = pg_catalog as $$
  select nullif(left(btrim(coalesce(p->>k, '')), maxlen), '')
$$;

create function pf_private.life_ts(p jsonb, k text) returns timestamptz
language plpgsql stable set search_path = pg_catalog as $$
begin
  if coalesce(p->>k, '') = '' then return null; end if;
  return (p->>k)::timestamptz;
exception when others then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function pf_private.life_event_json(e public.lf_event) returns jsonb
language sql stable set search_path = pg_catalog, public as $$
  select jsonb_build_object('id', e.id, 'title', e.title, 'kind', e.kind, 'start_at', e.start_at, 'end_at', e.end_at,
    'place', e.place, 'note', e.note, 'source', e.source, 'status', e.status, 'plan_id', e.plan_id,
    'gen_day', e.gen_day, 'template_block_id', e.template_block_id, 'recurring_id', e.recurring_id, 'task_id', e.task_id,
    'habit_id', e.habit_id, 'flexible', e.flexible, 'locked', e.locked, 'actual_start', e.actual_start, 'actual_end', e.actual_end,
    'version', e.version, 'updated_at', e.updated_at)
$$;

create function pf_private.life_task_json(t public.lf_task) returns jsonb
language sql stable set search_path = pg_catalog, public as $$
  select jsonb_build_object('id', t.id, 'title', t.title, 'note', t.note, 'due_at', t.due_at, 'priority', t.priority,
    'estimate_min', t.estimate_min, 'energy', t.energy, 'placed_event_id', t.placed_event_id, 'carried_count', t.carried_count,
    'goal_id', t.goal_id, 'done_at', t.done_at, 'done', t.done_at is not null, 'version', t.version, 'updated_at', t.updated_at)
$$;

-- Consecutive successful periods ending today (or yesterday, so an unfinished today does not break the streak).
create function pf_private.life_streak(p_habit uuid, p_today date) returns integer
language plpgsql stable set search_path = pg_catalog, public as $$
declare h public.lf_habit; d date; n integer := 0; got integer;
begin
  select * into h from public.lf_habit where id = p_habit;
  if not found then return 0; end if;
  if h.period = 'DAY' then
    d := p_today;
    select coalesce(sum(count), 0) into got from public.lf_habit_log where habit_id = h.id and day = d;
    if got < h.target then d := d - 1; end if;
    loop
      select coalesce(sum(count), 0) into got from public.lf_habit_log where habit_id = h.id and day = d;
      exit when got < h.target or n >= 3650;
      n := n + 1; d := d - 1;
    end loop;
  else
    d := date_trunc('week', p_today)::date;
    select coalesce(sum(count), 0) into got from public.lf_habit_log where habit_id = h.id and day between d and d + 6;
    if got < h.target then d := d - 7; end if;
    loop
      select coalesce(sum(count), 0) into got from public.lf_habit_log where habit_id = h.id and day between d and d + 6;
      exit when got < h.target or n >= 520;
      n := n + 1; d := d - 7;
    end loop;
  end if;
  return n;
end $$;

create function pf_private.life_habit_json(h public.lf_habit, p_today date) returns jsonb
language sql stable set search_path = pg_catalog, public as $$
  select jsonb_build_object(
      'id', h.id, 'name', h.name, 'kind', h.kind, 'target', h.target, 'period', h.period, 'unit', h.unit,
      'usual_time', to_char(h.usual_time, 'HH24:MI'), 'minutes', h.minutes, 'version', h.version,
      'today', coalesce((select l.count from public.lf_habit_log l where l.habit_id = h.id and l.day = p_today), 0),
      'this_week', coalesce((select sum(l.count) from public.lf_habit_log l where l.habit_id = h.id
                              and l.day between date_trunc('week', p_today)::date and p_today), 0),
      'streak', pf_private.life_streak(h.id, p_today),
      'last14', coalesce((select jsonb_agg(jsonb_build_object('day', l.day, 'count', l.count) order by l.day)
                            from public.lf_habit_log l where l.habit_id = h.id and l.day > p_today - 14 and l.day <= p_today), '[]'::jsonb))
$$;

-- A day becomes stale (regenerated on next read) after an edit that changes what the engine would place.
create function pf_private.life_touch(p_owner uuid, p_from date, p_to date) returns void
language sql set search_path = pg_catalog, public as $$
  update public.lf_day set dirty = true where owner_id = p_owner and day between p_from and p_to
$$;

-- ---------------------------------------------------------------- events
-- Insert or update by client id. Owner-only; optional expected version. Moving a generated block locks it (the
-- engine never overwrites it again); marking a task block DONE finishes the task (and back on undo).
create function public.pf_life_event_upsert(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare e public.lf_event; v_id uuid; v_start timestamptz; v_end timestamptz; v_title text; v_moved boolean; v_old_status text;
begin
  perform pf_private.assert_owner(p_owner);
  if jsonb_typeof(p) <> 'object' then perform pf_private.err('VALIDATION_FAILED'); end if;
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into e from public.lf_event where id = v_id for update;
  if found and e.owner_id <> p_owner then perform pf_private.err('NOT_FOUND'); end if;
  if found and p ? 'expected_version' and (p->>'expected_version')::integer <> e.version then perform pf_private.err('VERSION_CONFLICT'); end if;
  v_title := coalesce(pf_private.life_text(p, 'title', 120), e.title);
  v_start := coalesce(pf_private.life_ts(p, 'start_at'), e.start_at);
  v_end := case when p ? 'end_at' then pf_private.life_ts(p, 'end_at') else e.end_at end;
  if v_title is null or v_start is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  if v_end is not null and (v_end <= v_start or v_end - v_start > interval '24 hours') then perform pf_private.err('VALIDATION_FAILED'); end if;
  if e.id is null then
    insert into public.lf_event(id, owner_id, title, kind, start_at, end_at, place, note, source, status, plan_id,
                                gen_day, task_id, habit_id, flexible, locked, actual_start, actual_end)
      values (v_id, p_owner, v_title, coalesce(p->>'kind', 'OTHER'), v_start, v_end, pf_private.life_text(p, 'place', 120),
              pf_private.life_text(p, 'note', 500), coalesce(p->>'source', 'MANUAL'), coalesce(p->>'status', 'PLANNED'),
              nullif(p->>'plan_id', '')::uuid, nullif(p->>'gen_day', '')::date, nullif(p->>'task_id', '')::uuid,
              nullif(p->>'habit_id', '')::uuid, coalesce((p->>'flexible')::boolean, false), coalesce((p->>'locked')::boolean, false),
              pf_private.life_ts(p, 'actual_start'), pf_private.life_ts(p, 'actual_end'))
      returning * into e;
    v_old_status := null;
  else
    v_old_status := e.status;
    v_moved := v_start is distinct from e.start_at or v_end is distinct from e.end_at;
    update public.lf_event set
        title = v_title,
        kind = coalesce(p->>'kind', kind),
        start_at = v_start,
        end_at = v_end,
        place = case when p ? 'place' then pf_private.life_text(p, 'place', 120) else place end,
        note = case when p ? 'note' then pf_private.life_text(p, 'note', 500) else note end,
        status = coalesce(p->>'status', status),
        plan_id = case when p ? 'plan_id' then nullif(p->>'plan_id', '')::uuid else plan_id end,
        actual_start = case when p ? 'actual_start' then pf_private.life_ts(p, 'actual_start') else actual_start end,
        actual_end = case when p ? 'actual_end' then pf_private.life_ts(p, 'actual_end') else actual_end end,
        locked = coalesce((p->>'locked')::boolean, locked or (v_moved and source in ('TEMPLATE', 'RECURRING', 'AUTO', 'PLAN'))),
        version = version + 1, updated_at = now()
      where id = v_id returning * into e;
  end if;
  if e.task_id is not null and e.status is distinct from v_old_status then
    if e.status = 'DONE' then
      update public.lf_task set done_at = coalesce(done_at, now()), version = version + 1, updated_at = now() where id = e.task_id and owner_id = p_owner;
    elsif v_old_status = 'DONE' then
      update public.lf_task set done_at = null, version = version + 1, updated_at = now() where id = e.task_id and owner_id = p_owner;
    end if;
  end if;
  if e.source in ('MANUAL', 'AI', 'LOG') then
    perform pf_private.life_touch(p_owner, (e.start_at at time zone 'Asia/Ho_Chi_Minh')::date - 1, (e.start_at at time zone 'Asia/Ho_Chi_Minh')::date);
  end if;
  return pf_private.life_event_json(e);
exception when check_violation or invalid_text_representation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_event_delete(p_owner uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare e public.lf_event;
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.lf_event where id = p_id and owner_id = p_owner returning * into e;
  if e.id is not null then
    update public.lf_task set placed_event_id = null where owner_id = p_owner and placed_event_id = e.id;
    perform pf_private.life_touch(p_owner, (e.start_at at time zone 'Asia/Ho_Chi_Minh')::date - 1, (e.start_at at time zone 'Asia/Ho_Chi_Minh')::date);
  end if;
  return jsonb_build_object('deleted', e.id is not null);
end $$;

create function public.pf_life_events(p_owner uuid, p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to <= p_from or p_to - p_from > interval '400 days' then perform pf_private.err('VALIDATION_FAILED'); end if;
  return coalesce((select jsonb_agg(pf_private.life_event_json(e) order by e.start_at, e.id) from public.lf_event e
                    where e.owner_id = p_owner and e.start_at < p_to and coalesce(e.end_at, e.start_at) >= p_from), '[]'::jsonb);
end $$;

-- Text search over blocks (any time) and tasks: "sinh nhật", "họp".
create function public.pf_life_search(p_owner uuid, p_q text) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare q text := '%' || lower(btrim(coalesce(p_q, ''))) || '%';
begin
  perform pf_private.assert_owner(p_owner);
  if length(btrim(coalesce(p_q, ''))) < 2 then perform pf_private.err('VALIDATION_FAILED'); end if;
  return jsonb_build_object(
    'events', coalesce((select jsonb_agg(pf_private.life_event_json(e) order by e.start_at desc) from (
        select * from public.lf_event e where e.owner_id = p_owner and lower(concat_ws(' ', e.title, e.place, e.note)) like q
         order by e.start_at desc limit 40) e), '[]'::jsonb),
    'recurring', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title, 'days', r.days, 'start', to_char(r.start_time, 'HH24:MI')))
        from public.lf_recurring r where r.owner_id = p_owner and r.active and lower(concat_ws(' ', r.title, r.place)) like q), '[]'::jsonb),
    'tasks', coalesce((select jsonb_agg(pf_private.life_task_json(t) order by t.done_at nulls first, t.due_at) from (
        select * from public.lf_task t where t.owner_id = p_owner and lower(concat_ws(' ', t.title, t.note)) like q limit 40) t), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- tasks
create function public.pf_life_task_upsert(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare t public.lf_task; v_id uuid; v_title text;
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into t from public.lf_task where id = v_id for update;
  if found and t.owner_id <> p_owner then perform pf_private.err('NOT_FOUND'); end if;
  if found and p ? 'expected_version' and (p->>'expected_version')::integer <> t.version then perform pf_private.err('VERSION_CONFLICT'); end if;
  v_title := coalesce(pf_private.life_text(p, 'title', 160), t.title);
  if v_title is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  if t.id is null then
    insert into public.lf_task(id, owner_id, title, note, due_at, priority, estimate_min, energy, goal_id, done_at)
      values (v_id, p_owner, v_title, pf_private.life_text(p, 'note', 500), pf_private.life_ts(p, 'due_at'),
              coalesce((p->>'priority')::smallint, 2), coalesce((p->>'estimate_min')::smallint, 30), coalesce(p->>'energy', 'ANY'),
              nullif(p->>'goal_id', '')::uuid, case when (p->>'done')::boolean then now() end)
      returning * into t;
  else
    update public.lf_task set
        title = v_title,
        note = case when p ? 'note' then pf_private.life_text(p, 'note', 500) else note end,
        due_at = case when p ? 'due_at' then pf_private.life_ts(p, 'due_at') else due_at end,
        priority = coalesce((p->>'priority')::smallint, priority),
        estimate_min = coalesce((p->>'estimate_min')::smallint, estimate_min),
        energy = coalesce(p->>'energy', energy),
        goal_id = case when p ? 'goal_id' then nullif(p->>'goal_id', '')::uuid else goal_id end,
        done_at = case when p ? 'done' then (case when (p->>'done')::boolean then coalesce(done_at, now()) end) else done_at end,
        version = version + 1, updated_at = now()
      where id = v_id returning * into t;
  end if;
  -- the placed block follows the task: done task → block DONE; changed plan → day regenerates
  if t.placed_event_id is not null and t.done_at is not null then
    update public.lf_event set status = 'DONE', version = version + 1, updated_at = now() where id = t.placed_event_id and status = 'PLANNED';
  end if;
  perform pf_private.life_touch(p_owner, (now() at time zone 'Asia/Ho_Chi_Minh')::date, (now() at time zone 'Asia/Ho_Chi_Minh')::date + 14);
  return pf_private.life_task_json(t);
exception when check_violation or invalid_text_representation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_task_delete(p_owner uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare n integer;
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.lf_event where owner_id = p_owner and task_id = p_id and status = 'PLANNED';
  delete from public.lf_task where id = p_id and owner_id = p_owner;
  get diagnostics n = row_count;
  return jsonb_build_object('deleted', n > 0);
end $$;

-- Open tasks first (due date, priority), then the 30 most recently finished.
create function public.pf_life_tasks(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(j order by grp, ord1 nulls last, ord2, ord3) from (
      select pf_private.life_task_json(t) j, 0 grp, t.due_at ord1, t.priority::text ord2, t.created_at ord3
        from public.lf_task t where t.owner_id = p_owner and t.done_at is null
      union all
      select * from (select pf_private.life_task_json(t), 1, null::timestamptz, '', t.done_at
        from public.lf_task t where t.owner_id = p_owner and t.done_at is not null order by t.done_at desc limit 30) d) x), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- habits
create function public.pf_life_habit_upsert(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare h public.lf_habit; v_id uuid; v_name text;
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into h from public.lf_habit where id = v_id for update;
  if found and h.owner_id <> p_owner then perform pf_private.err('NOT_FOUND'); end if;
  v_name := coalesce(pf_private.life_text(p, 'name', 80), h.name);
  if v_name is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  if h.id is null then
    insert into public.lf_habit(id, owner_id, name, kind, target, period, unit, usual_time, minutes)
      values (v_id, p_owner, v_name, coalesce(p->>'kind', 'OTHER'), coalesce((p->>'target')::integer, 1),
              coalesce(p->>'period', 'DAY'), pf_private.life_text(p, 'unit', 20), nullif(p->>'usual_time', '')::time,
              coalesce((p->>'minutes')::smallint, 15))
      returning * into h;
  else
    update public.lf_habit set
        name = v_name, kind = coalesce(p->>'kind', kind), target = coalesce((p->>'target')::integer, target),
        period = coalesce(p->>'period', period), unit = case when p ? 'unit' then pf_private.life_text(p, 'unit', 20) else unit end,
        usual_time = case when p ? 'usual_time' then nullif(p->>'usual_time', '')::time else usual_time end,
        minutes = coalesce((p->>'minutes')::smallint, minutes),
        archived = coalesce((p->>'archived')::boolean, archived), version = version + 1, updated_at = now()
      where id = v_id returning * into h;
  end if;
  perform pf_private.life_touch(p_owner, (now() at time zone 'Asia/Ho_Chi_Minh')::date, (now() at time zone 'Asia/Ho_Chi_Minh')::date + 14);
  return pf_private.life_habit_json(h, (now() at time zone 'Asia/Ho_Chi_Minh')::date);
exception when check_violation or invalid_text_representation or invalid_datetime_format then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

-- Adds p_delta (may be negative, floor 0) to the day's count, or sets it when p_set is given.
create function public.pf_life_habit_check(p_owner uuid, p_habit uuid, p_day date, p_delta integer, p_set integer) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare h public.lf_habit; c integer;
begin
  perform pf_private.assert_owner(p_owner);
  select * into h from public.lf_habit where id = p_habit and owner_id = p_owner;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  if p_day is null or p_day > (now() at time zone 'Asia/Ho_Chi_Minh')::date + 1 then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.lf_habit_log(habit_id, owner_id, day, count)
    values (h.id, p_owner, p_day, greatest(0, least(1000, coalesce(p_set, p_delta, 1))))
    on conflict (habit_id, day) do update
      set count = greatest(0, least(1000, case when p_set is not null then p_set else public.lf_habit_log.count + coalesce(p_delta, 1) end)),
          updated_at = now()
    returning count into c;
  return jsonb_build_object('habit_id', h.id, 'day', p_day, 'count', c, 'target', h.target,
                            'streak', pf_private.life_streak(h.id, p_day));
end $$;

create function public.pf_life_habits(p_owner uuid, p_today date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(pf_private.life_habit_json(h, p_today) order by h.created_at)
                     from public.lf_habit h where h.owner_id = p_owner and not h.archived), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- logs, goals
create function public.pf_life_log_add(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare v_id uuid; r public.lf_log;
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null or pf_private.life_text(p, 'text', 500) is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.lf_log(id, owner_id, text, at, parsed, event_id)
    values (v_id, p_owner, pf_private.life_text(p, 'text', 500), coalesce(pf_private.life_ts(p, 'at'), now()),
            case when jsonb_typeof(p->'parsed') = 'object' then p->'parsed' else '{}'::jsonb end,
            nullif(p->>'event_id', '')::uuid)
    on conflict (id) do nothing;
  select * into r from public.lf_log where id = v_id and owner_id = p_owner;
  if not found then perform pf_private.err('NOT_FOUND'); end if;
  return jsonb_build_object('id', r.id, 'text', r.text, 'at', r.at, 'parsed', r.parsed, 'event_id', r.event_id);
end $$;

create function public.pf_life_goal_upsert(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare g public.lf_goal; v_id uuid; v_title text;
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into g from public.lf_goal where id = v_id for update;
  if found and g.owner_id <> p_owner then perform pf_private.err('NOT_FOUND'); end if;
  v_title := coalesce(pf_private.life_text(p, 'title', 120), g.title);
  if v_title is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  if g.id is null then
    insert into public.lf_goal(id, owner_id, title, area, target_date, note, money_goal_id)
      values (v_id, p_owner, v_title, coalesce(p->>'area', 'LIFE'), nullif(p->>'target_date', '')::date,
              pf_private.life_text(p, 'note', 500), nullif(p->>'money_goal_id', '')::uuid)
      returning * into g;
  else
    update public.lf_goal set title = v_title, area = coalesce(p->>'area', area),
        target_date = case when p ? 'target_date' then nullif(p->>'target_date', '')::date else target_date end,
        note = case when p ? 'note' then pf_private.life_text(p, 'note', 500) else note end,
        money_goal_id = case when p ? 'money_goal_id' then nullif(p->>'money_goal_id', '')::uuid else money_goal_id end,
        done_at = case when p ? 'done' then (case when (p->>'done')::boolean then coalesce(done_at, now()) end) else done_at end,
        version = version + 1, updated_at = now()
      where id = v_id returning * into g;
  end if;
  return jsonb_build_object('id', g.id, 'title', g.title, 'area', g.area, 'target_date', g.target_date, 'note', g.note,
                            'money_goal_id', g.money_goal_id, 'done', g.done_at is not null, 'version', g.version);
exception when check_violation or invalid_text_representation or invalid_datetime_format then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_goals(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'title', g.title, 'area', g.area, 'target_date', g.target_date,
      'note', g.note, 'money_goal_id', g.money_goal_id, 'done', g.done_at is not null, 'version', g.version)
      order by g.done_at nulls first, g.target_date nulls last, g.created_at) from public.lf_goal g where g.owner_id = p_owner), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- templates, recurring, settings
create function pf_private.life_template_json(t public.lf_template) returns jsonb
language sql stable set search_path = pg_catalog, public as $$
  select jsonb_build_object('id', t.id, 'name', t.name, 'days', to_jsonb(t.days), 'active', t.active, 'version', t.version,
    'blocks', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'title', b.title, 'kind', b.kind,
        'start', to_char(b.start_time, 'HH24:MI'), 'end', to_char(b.end_time, 'HH24:MI'), 'flexible', b.flexible) order by b.ord, b.start_time)
      from public.lf_template_block b where b.template_id = t.id), '[]'::jsonb))
$$;

-- Insert/update a template and replace its blocks when `blocks` is given.
create function public.pf_life_template_upsert(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare t public.lf_template; v_id uuid; b jsonb; k integer := 0; v_days smallint[];
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into t from public.lf_template where id = v_id for update;
  if found and t.owner_id <> p_owner then perform pf_private.err('NOT_FOUND'); end if;
  if p ? 'days' then
    select array_agg(distinct x::smallint order by x::smallint) into v_days from jsonb_array_elements_text(p->'days') x;
  end if;
  if t.id is null then
    if pf_private.life_text(p, 'name', 60) is null or v_days is null then perform pf_private.err('VALIDATION_FAILED'); end if;
    insert into public.lf_template(id, owner_id, name, days, active)
      values (v_id, p_owner, pf_private.life_text(p, 'name', 60), v_days, coalesce((p->>'active')::boolean, true)) returning * into t;
  else
    update public.lf_template set name = coalesce(pf_private.life_text(p, 'name', 60), name), days = coalesce(v_days, days),
        active = coalesce((p->>'active')::boolean, active), version = version + 1, updated_at = now()
      where id = v_id returning * into t;
  end if;
  if jsonb_typeof(p->'blocks') = 'array' then
    if jsonb_array_length(p->'blocks') > 30 then perform pf_private.err('VALIDATION_FAILED'); end if;
    delete from public.lf_template_block where template_id = t.id;
    for b in select * from jsonb_array_elements(p->'blocks') loop
      k := k + 1;
      insert into public.lf_template_block(id, template_id, owner_id, title, kind, start_time, end_time, flexible, ord)
        values (coalesce(nullif(b->>'id', '')::uuid, gen_random_uuid()), t.id, p_owner, left(btrim(b->>'title'), 80),
                coalesce(b->>'kind', 'OTHER'), (b->>'start')::time, (b->>'end')::time, coalesce((b->>'flexible')::boolean, false), k);
    end loop;
  end if;
  delete from public.lf_day where owner_id = p_owner and day >= (now() at time zone 'Asia/Ho_Chi_Minh')::date;
  return pf_private.life_template_json(t);
exception when check_violation or invalid_text_representation or invalid_datetime_format or not_null_violation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_template_delete(p_owner uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare n integer;
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.lf_template where id = p_id and owner_id = p_owner;
  get diagnostics n = row_count;
  delete from public.lf_day where owner_id = p_owner and day >= (now() at time zone 'Asia/Ho_Chi_Minh')::date;
  return jsonb_build_object('deleted', n > 0);
end $$;

create function public.pf_life_templates(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(pf_private.life_template_json(t) order by t.created_at) from public.lf_template t where t.owner_id = p_owner), '[]'::jsonb);
end $$;

create function pf_private.life_recurring_json(r public.lf_recurring) returns jsonb
language sql stable set search_path = pg_catalog, public as $$
  select jsonb_build_object('id', r.id, 'title', r.title, 'kind', r.kind, 'days', to_jsonb(r.days), 'start', to_char(r.start_time, 'HH24:MI'),
    'end', to_char(r.end_time, 'HH24:MI'), 'interval_weeks', r.interval_weeks, 'start_date', r.start_date, 'until', r.until,
    'place', r.place, 'active', r.active, 'version', r.version)
$$;

create function public.pf_life_recurring_upsert(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare r public.lf_recurring; v_id uuid; v_days smallint[];
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into r from public.lf_recurring where id = v_id for update;
  if found and r.owner_id <> p_owner then perform pf_private.err('NOT_FOUND'); end if;
  if p ? 'days' then
    select array_agg(distinct x::smallint order by x::smallint) into v_days from jsonb_array_elements_text(p->'days') x;
  end if;
  if r.id is null then
    insert into public.lf_recurring(id, owner_id, title, kind, days, start_time, end_time, interval_weeks, start_date, until, place, active)
      values (v_id, p_owner, pf_private.life_text(p, 'title', 120), coalesce(p->>'kind', 'OTHER'), v_days, (p->>'start')::time,
              (p->>'end')::time, coalesce((p->>'interval_weeks')::smallint, 1),
              coalesce(nullif(p->>'start_date', '')::date, (now() at time zone 'Asia/Ho_Chi_Minh')::date),
              nullif(p->>'until', '')::date, pf_private.life_text(p, 'place', 120), coalesce((p->>'active')::boolean, true))
      returning * into r;
  else
    update public.lf_recurring set
        title = coalesce(pf_private.life_text(p, 'title', 120), title), kind = coalesce(p->>'kind', kind), days = coalesce(v_days, days),
        start_time = coalesce(nullif(p->>'start', '')::time, start_time), end_time = coalesce(nullif(p->>'end', '')::time, end_time),
        interval_weeks = coalesce((p->>'interval_weeks')::smallint, interval_weeks),
        start_date = coalesce(nullif(p->>'start_date', '')::date, start_date),
        until = case when p ? 'until' then nullif(p->>'until', '')::date else until end,
        place = case when p ? 'place' then pf_private.life_text(p, 'place', 120) else place end,
        active = coalesce((p->>'active')::boolean, active), version = version + 1, updated_at = now()
      where id = v_id returning * into r;
  end if;
  delete from public.lf_day where owner_id = p_owner and day >= (now() at time zone 'Asia/Ho_Chi_Minh')::date;
  return pf_private.life_recurring_json(r);
exception when check_violation or invalid_text_representation or invalid_datetime_format or not_null_violation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_recurring_delete(p_owner uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare n integer;
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.lf_event where owner_id = p_owner and recurring_id = p_id and status = 'PLANNED' and start_at > now();
  delete from public.lf_recurring where id = p_id and owner_id = p_owner;
  get diagnostics n = row_count;
  delete from public.lf_day where owner_id = p_owner and day >= (now() at time zone 'Asia/Ho_Chi_Minh')::date;
  return jsonb_build_object('deleted', n > 0);
end $$;

create function public.pf_life_recurrings(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  return coalesce((select jsonb_agg(pf_private.life_recurring_json(r) order by r.created_at) from public.lf_recurring r where r.owner_id = p_owner), '[]'::jsonb);
end $$;

create function public.pf_life_settings(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare s public.lf_settings;
begin
  perform pf_private.assert_owner(p_owner);
  insert into public.lf_settings(owner_id) values (p_owner) on conflict (owner_id) do nothing;
  if jsonb_typeof(p) = 'object' and p <> '{}'::jsonb then
    update public.lf_settings set
        lead_min = coalesce((p->>'lead_min')::smallint, lead_min),
        brief_time = case when p ? 'brief_time' then nullif(p->>'brief_time', '')::time else brief_time end,
        checkin_time = coalesce(nullif(p->>'checkin_time', '')::time, checkin_time),
        auto_generate = coalesce((p->>'auto_generate')::boolean, auto_generate), updated_at = now()
      where owner_id = p_owner;
  end if;
  select * into s from public.lf_settings where owner_id = p_owner;
  return jsonb_build_object('lead_min', s.lead_min, 'brief_time', to_char(s.brief_time, 'HH24:MI'),
                            'checkin_time', to_char(s.checkin_time, 'HH24:MI'), 'auto_generate', s.auto_generate);
exception when check_violation or invalid_text_representation or invalid_datetime_format then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

-- ---------------------------------------------------------------- day engine I/O (the engine itself runs in the API)
-- Everything the engine needs for one day in one round trip: settings, templates, recurring, the day's blocks (and
-- the previous night), open tasks, habits, MoMa event plans of that day, and the materialisation row.
create function public.pf_life_day_inputs(p_owner uuid, p_day date) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare tz constant text := 'Asia/Ho_Chi_Minh'; f timestamptz; t timestamptz;
begin
  perform pf_private.assert_owner(p_owner);
  if p_day is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  insert into public.lf_settings(owner_id) values (p_owner) on conflict (owner_id) do nothing;
  f := (p_day::timestamp at time zone tz);
  t := ((p_day + 1)::timestamp at time zone tz);
  return jsonb_build_object(
    'day', p_day,
    'settings', public.pf_life_settings(p_owner, '{}'::jsonb),
    'templates', public.pf_life_templates(p_owner),
    'recurring', coalesce((select jsonb_agg(pf_private.life_recurring_json(r)) from public.lf_recurring r where r.owner_id = p_owner and r.active
                            and r.start_date <= p_day and (r.until is null or r.until >= p_day)), '[]'::jsonb),
    'events', coalesce((select jsonb_agg(pf_private.life_event_json(e) order by e.start_at) from public.lf_event e
                         where e.owner_id = p_owner and e.start_at < t and coalesce(e.end_at, e.start_at) > f - interval '12 hours'), '[]'::jsonb),
    'tasks', coalesce((select jsonb_agg(pf_private.life_task_json(x) order by x.due_at nulls last, x.priority, x.created_at) from public.lf_task x
                        where x.owner_id = p_owner and x.done_at is null), '[]'::jsonb),
    'habits', public.pf_life_habits(p_owner, p_day),
    'plans', coalesce((select jsonb_agg(jsonb_build_object('id', ep.id, 'title', ep.title, 'kind', ep.kind, 'starts_at', ep.starts_at, 'ends_at', ep.ends_at))
                        from public.pf_event_plan ep where ep.owner_id = p_owner and ep.state = 'PLANNED' and ep.starts_at < t and ep.ends_at > f), '[]'::jsonb),
    'materialised', (select jsonb_build_object('generated_at', d.generated_at, 'dirty', d.dirty) from public.lf_day d where d.owner_id = p_owner and d.day = p_day)
  );
end $$;

-- Replaces the day's generated blocks with the engine's new set: future, still-planned, untouched generated rows that
-- are not in the new set are removed; new/changed ones are upserted (locked, done or skipped rows are never
-- overwritten); task placements are recorded; the day is marked fresh.
create function public.pf_life_day_save(p_owner uuid, p_day date, p_events jsonb, p_places jsonb, p_now timestamptz) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare e jsonb; ids uuid[]; n_up integer := 0; n_del integer := 0; pl jsonb;
begin
  perform pf_private.assert_owner(p_owner);
  if p_day is null or jsonb_typeof(p_events) <> 'array' or jsonb_array_length(p_events) > 80 then perform pf_private.err('VALIDATION_FAILED'); end if;
  select coalesce(array_agg((x->>'id')::uuid), '{}') into ids from jsonb_array_elements(p_events) x;
  delete from public.lf_event where owner_id = p_owner and gen_day = p_day and source in ('TEMPLATE', 'RECURRING', 'AUTO', 'PLAN')
     and status = 'PLANNED' and not locked and start_at >= coalesce(p_now, now()) and not (id = any(ids));
  get diagnostics n_del = row_count;
  for e in select * from jsonb_array_elements(p_events) loop
    insert into public.lf_event(id, owner_id, title, kind, start_at, end_at, place, note, source, status, plan_id, gen_day,
                                template_block_id, recurring_id, task_id, habit_id, flexible)
      values ((e->>'id')::uuid, p_owner, left(e->>'title', 120), coalesce(e->>'kind', 'OTHER'), (e->>'start_at')::timestamptz,
              nullif(e->>'end_at', '')::timestamptz, pf_private.life_text(e, 'place', 120), pf_private.life_text(e, 'note', 500),
              e->>'source', 'PLANNED', nullif(e->>'plan_id', '')::uuid, p_day, nullif(e->>'template_block_id', '')::uuid,
              nullif(e->>'recurring_id', '')::uuid, nullif(e->>'task_id', '')::uuid, nullif(e->>'habit_id', '')::uuid,
              coalesce((e->>'flexible')::boolean, false))
      on conflict (id) do update set title = excluded.title, kind = excluded.kind, start_at = excluded.start_at, end_at = excluded.end_at,
          note = excluded.note, flexible = excluded.flexible, version = public.lf_event.version + 1, updated_at = now()
        where public.lf_event.owner_id = p_owner and not public.lf_event.locked and public.lf_event.status = 'PLANNED'
          and (public.lf_event.start_at, public.lf_event.end_at, public.lf_event.title) is distinct from (excluded.start_at, excluded.end_at, excluded.title);
    n_up := n_up + 1;
  end loop;
  update public.lf_task t set placed_event_id = null
   where t.owner_id = p_owner and t.placed_event_id is not null and not exists (select 1 from public.lf_event e where e.id = t.placed_event_id);
  if jsonb_typeof(p_places) = 'array' then
    for pl in select * from jsonb_array_elements(p_places) loop
      update public.lf_task set placed_event_id = (pl->>'event_id')::uuid where id = (pl->>'task_id')::uuid and owner_id = p_owner and done_at is null;
    end loop;
  end if;
  insert into public.lf_day(owner_id, day, generated_at, dirty) values (p_owner, p_day, now(), false)
    on conflict (owner_id, day) do update set generated_at = now(), dirty = false;
  return jsonb_build_object('day', p_day, 'upserted', n_up, 'removed', n_del);
exception when check_violation or invalid_text_representation or invalid_datetime_format or not_null_violation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

-- End of day: tasks whose block on p_day was not done move to the next day (history kept, block marked skipped with
-- a note). Idempotent: a task is carried once per day.
create function public.pf_life_carry(p_owner uuid, p_day date) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare r record; n integer := 0; out jsonb := '[]'::jsonb;
begin
  perform pf_private.assert_owner(p_owner);
  for r in select t.id as task_id, t.title, e.id as event_id
             from public.lf_task t join public.lf_event e on e.id = t.placed_event_id
            where t.owner_id = p_owner and t.done_at is null and e.gen_day = p_day and e.status <> 'DONE' loop
    insert into public.lf_task_carry(owner_id, task_id, from_day, to_day) values (p_owner, r.task_id, p_day, p_day + 1)
      on conflict (task_id, from_day) do nothing;
    if found then
      update public.lf_event set status = 'SKIPPED', note = left(concat_ws(' - ', nullif(note, ''), 'Chuyển sang ngày mai'), 500),
          version = version + 1, updated_at = now() where id = r.event_id and status = 'PLANNED';
      update public.lf_task set placed_event_id = null, carried_count = carried_count + 1, version = version + 1, updated_at = now() where id = r.task_id;
      n := n + 1;
      out := out || jsonb_build_object('task_id', r.task_id, 'title', r.title);
    end if;
  end loop;
  if n > 0 then perform pf_private.life_touch(p_owner, p_day + 1, p_day + 1); end if;
  return jsonb_build_object('day', p_day, 'carried', n, 'tasks', out);
end $$;

-- Inputs for any range (agenda / month / availability): rules are expanded in the API, only materialised rows are read.
-- Cross-app (read only): MoMa event plans, debts due and expected recurring bills in the range.
create function public.pf_life_agenda_inputs(p_owner uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare tz constant text := 'Asia/Ho_Chi_Minh'; f timestamptz; t timestamptz;
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then perform pf_private.err('VALIDATION_FAILED'); end if;
  f := (p_from::timestamp at time zone tz);
  t := ((p_to + 1)::timestamp at time zone tz);
  return jsonb_build_object(
    'templates', public.pf_life_templates(p_owner),
    'recurring', coalesce((select jsonb_agg(pf_private.life_recurring_json(r)) from public.lf_recurring r where r.owner_id = p_owner and r.active
                            and r.start_date <= p_to and (r.until is null or r.until >= p_from)), '[]'::jsonb),
    'events', coalesce((select jsonb_agg(pf_private.life_event_json(e) order by e.start_at) from public.lf_event e
                         where e.owner_id = p_owner and e.start_at < t and coalesce(e.end_at, e.start_at) >= f), '[]'::jsonb),
    'materialised', coalesce((select jsonb_agg(d.day order by d.day) from public.lf_day d where d.owner_id = p_owner and d.day between p_from and p_to), '[]'::jsonb),
    'tasks', coalesce((select jsonb_agg(pf_private.life_task_json(x) order by x.due_at) from public.lf_task x
                        where x.owner_id = p_owner and x.done_at is null and x.due_at >= f and x.due_at < t), '[]'::jsonb),
    'plans', coalesce((select jsonb_agg(jsonb_build_object('id', ep.id, 'title', ep.title, 'kind', ep.kind, 'starts_at', ep.starts_at, 'ends_at', ep.ends_at) order by ep.starts_at)
                        from public.pf_event_plan ep where ep.owner_id = p_owner and ep.state = 'PLANNED' and ep.starts_at < t and ep.ends_at > f), '[]'::jsonb),
    'debts', coalesce((select jsonb_agg(jsonb_build_object('id', dbt.id, 'direction', dbt.direction, 'due_date', dbt.due_date, 'principal', dbt.principal::text,
                          'who', c.alias, 'state', dbt.state) order by dbt.due_date)
                        from public.pf_debt dbt join public.pf_contact c on c.id = dbt.contact_id
                       where dbt.owner_id = p_owner and dbt.state in ('OPEN', 'PARTIAL') and dbt.due_date between p_from and p_to), '[]'::jsonb),
    'bills', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'name', rc.name, 'kind', rc.kind, 'amount', rc.amount::text, 'due_date', o.due_date) order by o.due_date)
                        from public.pf_occurrence o join public.pf_recurring rc on rc.id = o.recurring_id
                       where rc.owner_id = p_owner and o.state = 'EXPECTED' and o.due_date between p_from and p_to), '[]'::jsonb)
  );
end $$;

-- ---------------------------------------------------------------- week stats (input of the AI weekly review)
-- Minutes per kind, done/skipped counts, sleep and meal times, habit completion, tasks finished, and cross-app money
-- signals (late-night spending, ride-hailing) from the finance ledger (read only).
create function public.pf_life_week(p_owner uuid, p_week_start date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare f timestamptz; t timestamptz; tz constant text := 'Asia/Ho_Chi_Minh';
begin
  perform pf_private.assert_owner(p_owner);
  if p_week_start is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  f := (p_week_start::timestamp at time zone tz);
  t := ((p_week_start + 7)::timestamp at time zone tz);
  return jsonb_build_object(
    'week_start', p_week_start,
    'minutes', coalesce((select jsonb_object_agg(kind, mins) from (
        select e.kind, sum(extract(epoch from (coalesce(e.actual_end, e.end_at, e.start_at + interval '30 minutes') - coalesce(e.actual_start, e.start_at))) / 60)::integer mins
          from public.lf_event e where e.owner_id = p_owner and e.start_at >= f and e.start_at < t and e.status <> 'SKIPPED'
           and (e.status = 'DONE' or e.start_at < now())
         group by e.kind) k), '{}'::jsonb),
    'events', (select jsonb_build_object('planned', count(*) filter (where status = 'PLANNED'), 'done', count(*) filter (where status = 'DONE'),
                                         'skipped', count(*) filter (where status = 'SKIPPED'))
                 from public.lf_event where owner_id = p_owner and start_at >= f and start_at < t),
    'sleep', coalesce((select jsonb_agg(jsonb_build_object('day', (e.start_at at time zone tz)::date,
                 'bed', to_char(coalesce(e.actual_start, e.start_at) at time zone tz, 'HH24:MI'), 'wake', to_char(coalesce(e.actual_end, e.end_at) at time zone tz, 'HH24:MI'),
                 'hours', round((extract(epoch from (coalesce(e.actual_end, e.end_at) - coalesce(e.actual_start, e.start_at))) / 3600)::numeric, 1)) order by e.start_at)
                 from public.lf_event e where e.owner_id = p_owner and e.kind = 'SLEEP' and e.end_at is not null and e.status <> 'SKIPPED'
                  and e.start_at >= f - interval '6 hours' and e.start_at < t and e.start_at < now()), '[]'::jsonb),
    'meals', coalesce((select jsonb_agg(to_char(coalesce(e.actual_start, e.start_at) at time zone tz, 'Dy HH24:MI') order by e.start_at)
                 from public.lf_event e where e.owner_id = p_owner and e.kind = 'MEAL' and e.status <> 'SKIPPED' and e.start_at >= f and e.start_at < t and e.start_at < now()), '[]'::jsonb),
    'habits', coalesce((select jsonb_agg(jsonb_build_object('name', h.name, 'target', h.target, 'period', h.period,
                 'done', coalesce((select sum(l.count) from public.lf_habit_log l where l.habit_id = h.id and l.day >= p_week_start and l.day < p_week_start + 7), 0)))
                 from public.lf_habit h where h.owner_id = p_owner and not h.archived), '[]'::jsonb),
    'tasks_done', (select count(*) from public.lf_task where owner_id = p_owner and done_at >= f and done_at < t),
    'tasks_open', (select count(*) from public.lf_task where owner_id = p_owner and done_at is null),
    'carried', (select count(*) from public.lf_task_carry where owner_id = p_owner and from_day >= p_week_start and from_day < p_week_start + 7),
    'logs', (select count(*) from public.lf_log where owner_id = p_owner and at >= f and at < t),
    'money', (select jsonb_build_object(
        'late_night_count', count(*) filter (where extract(hour from x.effective_at at time zone tz) >= 22 or extract(hour from x.effective_at at time zone tz) < 4),
        'late_night_amount', coalesce(sum(x.amount) filter (where extract(hour from x.effective_at at time zone tz) >= 22 or extract(hour from x.effective_at at time zone tz) < 4), 0)::text,
        'rides', count(*) filter (where lower(concat_ws(' ', x.merchant, x.note)) ~ '(grab|xanh sm|gojek|\mbe\M)'),
        'rides_amount', coalesce(sum(x.amount) filter (where lower(concat_ws(' ', x.merchant, x.note)) ~ '(grab|xanh sm|gojek|\mbe\M)'), 0)::text,
        'expense_total', coalesce(sum(x.amount), 0)::text)
        from public.pf_tx x where x.owner_id = p_owner and x.status = 'POSTED' and x.kind in ('EXPENSE', 'UNKNOWN_DEBIT')
         and x.effective_at >= f and x.effective_at < t)
  );
end $$;

create function public.pf_life_review_save(p_owner uuid, p_week_start date, p_stats jsonb, p_summary text, p_suggestions jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  insert into public.lf_review(owner_id, week_start, stats, summary, suggestions)
    values (p_owner, p_week_start, coalesce(p_stats, '{}'::jsonb), left(coalesce(p_summary, ''), 2000),
            case when jsonb_typeof(p_suggestions) = 'array' then p_suggestions else '[]'::jsonb end)
    on conflict (owner_id, week_start) do update set stats = excluded.stats, summary = excluded.summary,
      suggestions = excluded.suggestions, created_at = now();
  return jsonb_build_object('week_start', p_week_start, 'saved', true);
end $$;

create function public.pf_life_review_get(p_owner uuid, p_week_start date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare r public.lf_review;
begin
  perform pf_private.assert_owner(p_owner);
  select * into r from public.lf_review where owner_id = p_owner and week_start = p_week_start;
  if not found then return null; end if;
  return jsonb_build_object('week_start', r.week_start, 'stats', r.stats, 'summary', r.summary, 'suggestions', r.suggestions, 'created_at', r.created_at);
end $$;

-- ---------------------------------------------------------------- private journal (end-to-end encrypted) + check-ins
-- Journal text, mood, place and photo keys are encrypted ON THE DEVICE; the server stores ciphertext only (plus the
-- coarse local day for listing). The data key is wrapped twice: by a key derived from the owner's "Mã nhật ký" and by
-- a one-time recovery key. Neither the passcode, the recovery key nor the data key ever reach the server. The AI
-- never reads entries (no RPC returns plaintext; there is none).
alter table public.lf_settings add column prefs jsonb not null default '{}'::jsonb check (jsonb_typeof(prefs) = 'object');

create table public.lf_journal_key (
  owner_id uuid primary key references public.pf_owner(user_id),
  kdf text not null check (kdf in ('PBKDF2-SHA256', 'ARGON2ID')),
  kdf_params jsonb not null check (jsonb_typeof(kdf_params) = 'object'),
  salt text not null check (length(salt) between 16 and 200),
  wrapped_key text not null check (length(wrapped_key) between 40 and 400),          -- data key sealed by the passcode key
  wrapped_key_recovery text not null check (length(wrapped_key_recovery) between 40 and 400),
  recovery_salt text not null check (length(recovery_salt) between 16 and 200),
  verifier text not null check (length(verifier) between 20 and 400),                -- a known constant sealed by the data key
  alg text not null default 'AES-256-GCM' check (alg in ('AES-256-GCM', 'XCHACHA20-POLY1305')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1
);

create table public.lf_journal (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  day date not null,                                  -- coarse local day, the only clear metadata
  ciphertext text not null check (length(ciphertext) between 24 and 400000),   -- base64(nonce || sealed json)
  alg text not null default 'AES-256-GCM' check (alg in ('AES-256-GCM', 'XCHACHA20-POLY1305')),
  key_version integer not null default 1,
  photo_keys text[] not null default '{}' check (cardinality(photo_keys) <= 10),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  version integer not null default 1
);
create index lf_journal_owner_day_idx on public.lf_journal(owner_id, day desc);

-- Check-ins: place + time. Coordinates are rounded to ~100 m (3 decimals) unless the owner opted into precise ones.
create table public.lf_checkin (
  id uuid primary key,
  owner_id uuid not null references public.pf_owner(user_id),
  at timestamptz not null,
  lat numeric(9, 6) not null check (lat between -90 and 90),
  lon numeric(9, 6) not null check (lon between -180 and 180),
  precise boolean not null default false,
  place_name text check (length(place_name) <= 160),
  place_type text check (length(place_type) <= 40),
  note text check (length(note) <= 300),
  created_at timestamptz not null default now()
);
create index lf_checkin_owner_at_idx on public.lf_checkin(owner_id, at desc);

do $$ declare t text; begin
  foreach t in array array['lf_journal_key', 'lf_journal', 'lf_checkin'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from public, anon, authenticated', t);
  end loop;
end $$;

create function pf_private.life_b64(p jsonb, k text, maxlen integer) returns text
language plpgsql immutable set search_path = pg_catalog as $$
declare v text := p->>k;
begin
  if v is null or length(v) > maxlen or v !~ '^[A-Za-z0-9+/_=-]+$' then perform pf_private.err('VALIDATION_FAILED'); end if;
  return v;
end $$;

-- The key envelope: created once (setup), replaced on passcode change (same data key, new wrapping).
create function public.pf_life_journal_key_put(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare k public.lf_journal_key;
begin
  perform pf_private.assert_owner(p_owner);
  select * into k from public.lf_journal_key where owner_id = p_owner for update;
  if found and coalesce((p->>'expected_version')::integer, -1) <> k.version then perform pf_private.err('VERSION_CONFLICT'); end if;
  insert into public.lf_journal_key(owner_id, kdf, kdf_params, salt, wrapped_key, wrapped_key_recovery, recovery_salt, verifier, alg)
    values (p_owner, p->>'kdf', coalesce(p->'kdf_params', '{}'::jsonb), pf_private.life_b64(p, 'salt', 200),
            pf_private.life_b64(p, 'wrapped_key', 400), pf_private.life_b64(p, 'wrapped_key_recovery', 400),
            pf_private.life_b64(p, 'recovery_salt', 200), pf_private.life_b64(p, 'verifier', 400), coalesce(p->>'alg', 'AES-256-GCM'))
    on conflict (owner_id) do update set kdf = excluded.kdf, kdf_params = excluded.kdf_params, salt = excluded.salt,
      wrapped_key = excluded.wrapped_key, wrapped_key_recovery = excluded.wrapped_key_recovery, recovery_salt = excluded.recovery_salt,
      verifier = excluded.verifier, alg = excluded.alg, version = public.lf_journal_key.version + 1, updated_at = now()
    returning * into k;
  return jsonb_build_object('version', k.version, 'updated_at', k.updated_at);
exception when check_violation or not_null_violation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_journal_key_get(p_owner uuid) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare k public.lf_journal_key;
begin
  perform pf_private.assert_owner(p_owner);
  select * into k from public.lf_journal_key where owner_id = p_owner;
  if not found then return null; end if;
  return jsonb_build_object('kdf', k.kdf, 'kdf_params', k.kdf_params, 'salt', k.salt, 'wrapped_key', k.wrapped_key,
    'wrapped_key_recovery', k.wrapped_key_recovery, 'recovery_salt', k.recovery_salt, 'verifier', k.verifier, 'alg', k.alg, 'version', k.version);
end $$;

create function public.pf_life_journal_put(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare j public.lf_journal; v_id uuid;
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null or nullif(p->>'day', '') is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  select * into j from public.lf_journal where id = v_id for update;
  if found and j.owner_id <> p_owner then perform pf_private.err('NOT_FOUND'); end if;
  if found and p ? 'expected_version' and (p->>'expected_version')::integer <> j.version then perform pf_private.err('VERSION_CONFLICT'); end if;
  insert into public.lf_journal(id, owner_id, day, ciphertext, alg, key_version, photo_keys)
    values (v_id, p_owner, (p->>'day')::date, pf_private.life_b64(p, 'ciphertext', 400000), coalesce(p->>'alg', 'AES-256-GCM'),
            coalesce((p->>'key_version')::integer, 1),
            coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(p->'photo_keys', '[]'::jsonb)) x), '{}'))
    on conflict (id) do update set day = excluded.day, ciphertext = excluded.ciphertext, alg = excluded.alg, key_version = excluded.key_version,
      photo_keys = excluded.photo_keys, version = public.lf_journal.version + 1, updated_at = now()
    returning * into j;
  return jsonb_build_object('id', j.id, 'day', j.day, 'version', j.version, 'updated_at', j.updated_at);
exception when check_violation or invalid_text_representation or invalid_datetime_format then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

create function public.pf_life_journal_list(p_owner uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then perform pf_private.err('VALIDATION_FAILED'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', j.id, 'day', j.day, 'ciphertext', j.ciphertext, 'alg', j.alg,
      'key_version', j.key_version, 'photo_keys', to_jsonb(j.photo_keys), 'version', j.version, 'updated_at', j.updated_at) order by j.day desc, j.created_at desc)
    from public.lf_journal j where j.owner_id = p_owner and j.day between p_from and p_to), '[]'::jsonb);
end $$;

create function public.pf_life_journal_delete(p_owner uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare keys text[];
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.lf_journal where id = p_id and owner_id = p_owner returning photo_keys into keys;
  return jsonb_build_object('deleted', keys is not null, 'photo_keys', to_jsonb(coalesce(keys, '{}')));
end $$;

create function public.pf_life_checkin_add(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare c public.lf_checkin; v_id uuid; v_precise boolean := coalesce((p->>'precise')::boolean, false); v_lat numeric; v_lon numeric;
begin
  perform pf_private.assert_owner(p_owner);
  begin v_id := (p->>'id')::uuid; exception when others then perform pf_private.err('VALIDATION_FAILED'); end;
  if v_id is null then perform pf_private.err('VALIDATION_FAILED'); end if;
  v_lat := (p->>'lat')::numeric;
  v_lon := (p->>'lon')::numeric;
  if not v_precise then v_lat := round(v_lat, 3); v_lon := round(v_lon, 3); end if;
  insert into public.lf_checkin(id, owner_id, at, lat, lon, precise, place_name, place_type, note)
    values (v_id, p_owner, coalesce(pf_private.life_ts(p, 'at'), now()), v_lat, v_lon, v_precise,
            pf_private.life_text(p, 'place_name', 160), pf_private.life_text(p, 'place_type', 40), pf_private.life_text(p, 'note', 300))
    on conflict (id) do update set place_name = excluded.place_name, place_type = excluded.place_type, note = excluded.note
    returning * into c;
  return jsonb_build_object('id', c.id, 'at', c.at, 'lat', c.lat, 'lon', c.lon, 'precise', c.precise, 'place_name', c.place_name,
                            'place_type', c.place_type, 'note', c.note);
exception when check_violation or invalid_text_representation or numeric_value_out_of_range or not_null_violation then
  perform pf_private.err('VALIDATION_FAILED');
  return null;
end $$;

-- A day's journey: check-ins, plus (read only, cross-app) the MoMa spending within ±60 minutes of each check-in.
create function public.pf_life_checkins(p_owner uuid, p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  perform pf_private.assert_owner(p_owner);
  if p_from is null or p_to is null or p_to <= p_from or p_to - p_from > interval '62 days' then perform pf_private.err('VALIDATION_FAILED'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'at', c.at, 'lat', c.lat, 'lon', c.lon, 'precise', c.precise,
      'place_name', c.place_name, 'place_type', c.place_type, 'note', c.note,
      'spending', coalesce((select jsonb_agg(jsonb_build_object('tx_id', x.id, 'amount', x.amount::text, 'at', x.effective_at,
                                'merchant', x.merchant, 'note', left(x.note, 80)) order by x.effective_at)
                              from public.pf_tx x where x.owner_id = p_owner and x.status = 'POSTED' and x.kind in ('EXPENSE', 'UNKNOWN_DEBIT')
                               and x.effective_at between c.at - interval '60 minutes' and c.at + interval '60 minutes'), '[]'::jsonb))
      order by c.at) from public.lf_checkin c where c.owner_id = p_owner and c.at >= p_from and c.at < p_to), '[]'::jsonb);
end $$;

create function public.pf_life_checkin_delete(p_owner uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare n integer;
begin
  perform pf_private.assert_owner(p_owner);
  delete from public.lf_checkin where id = p_id and owner_id = p_owner;
  get diagnostics n = row_count;
  return jsonb_build_object('deleted', n > 0);
end $$;

create function public.pf_life_prefs(p_owner uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public as $$
declare v jsonb;
begin
  perform pf_private.assert_owner(p_owner);
  insert into public.lf_settings(owner_id) values (p_owner) on conflict (owner_id) do nothing;
  if jsonb_typeof(p) = 'object' and p <> '{}'::jsonb then
    if length(p::text) > 8000 then perform pf_private.err('VALIDATION_FAILED'); end if;
    update public.lf_settings set prefs = prefs || p, updated_at = now() where owner_id = p_owner;
  end if;
  select prefs into v from public.lf_settings where owner_id = p_owner;
  return v;
end $$;

-- Rate limit for LiMa routes that call the AI (schedule, review, unclear quick logs): fixed windows in pf_rate_limit.
-- Returns true while the owner is within p_limit calls per p_window_sec seconds for the bucket.
create function public.pf_life_rate_hit(p_owner uuid, p_bucket text, p_limit integer, p_window_sec integer) returns boolean
language plpgsql security definer set search_path = pg_catalog, public as $$
declare w timestamptz; h text; n integer;
begin
  perform pf_private.assert_owner(p_owner);
  if coalesce(p_limit, 0) < 1 or coalesce(p_window_sec, 0) < 1 or length(coalesce(p_bucket, '')) not between 1 and 40 then perform pf_private.err('VALIDATION_FAILED'); end if;
  w := to_timestamp(floor(extract(epoch from now()) / p_window_sec) * p_window_sec);
  h := md5(p_owner::text || '|' || p_bucket);
  insert into public.pf_rate_limit(bucket_hash, window_start, count, expires_at) values (h, w, 1, w + make_interval(secs => p_window_sec))
    on conflict (bucket_hash, window_start) do update set count = public.pf_rate_limit.count + 1
    returning count into n;
  return n <= p_limit;
end $$;
-- ---------------------------------------------------------------- retention (policy table from migration 022)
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

do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'pf\_%' escape '\' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;
revoke all on all functions in schema pf_private from public, anon, authenticated, service_role;

commit;
