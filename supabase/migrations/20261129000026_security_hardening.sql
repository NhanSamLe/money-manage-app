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
begin;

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

commit;
