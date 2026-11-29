-- MoMa: XÓA TOÀN BỘ DỮ LIỆU THỬ NGHIỆM của chủ sở hữu, giữ lại tài khoản đăng nhập.
-- Chạy MỘT lần trong Supabase SQL Editor khi muốn thiết lập lại từ đầu. KHÔNG hoàn tác được.
--
-- Giữ lại: tài khoản đăng nhập (auth), chủ sở hữu (pf_owner: tên hiển thị), thiết lập ban đầu (pf_setup),
--          thiết bị đã đăng ký (pf_device), cài đặt (pf_settings), cài đặt nhắc nhở (pf_reminder_settings),
--          lịch sử chi phí AI (pf_ai_usage).
-- Xóa: tài khoản tiền, giao dịch, sổ cái, danh mục, công nợ, người liên hệ, ngân sách, mục tiêu, định kỳ,
--      liên kết ngân hàng SePay, sự kiện ngân hàng, phân tích, ghi nhớ của Trợ lý, nhật ký lệnh/đồng bộ,
--      hộp thông báo, cặp chuyển khoản nội bộ, ảnh chứng từ (chỉ dòng dữ liệu; ảnh trên R2 không bị ảnh hưởng)...
-- Sau khi xóa: tạo lại danh mục mặc định và tài khoản sổ cái hệ thống (như lúc mới đăng ký).
-- Sau khi chạy: mở app, kéo xuống để làm mới; app tự mở các bước thiết lập ban đầu. Liên kết lại TPBank
-- trong Cài đặt → Kết nối ngân hàng.
begin;

-- Bỏ qua trigger bảo vệ sổ cái (chỉ cho phép ghi thêm) và kiểm tra khóa ngoại trong giao dịch này.
set local session_replication_role = replica;

do $$
declare
  o uuid;
  t text;
  n bigint;
  -- Every owner-scoped table to wipe (tables from later migrations are skipped if they don't exist yet).
  owned text[] := array[
    'pf_tx_tag', 'pf_tag', 'pf_event_link', 'pf_event_revision', 'pf_source_event', 'pf_inbound_event',
    'pf_account_link', 'pf_connection', 'pf_device_source', 'pf_import_row', 'pf_import', 'pf_attachment',
    'pf_reconciliation', 'pf_balance_snapshot', 'pf_review', 'pf_reminder', 'pf_reminder_skip', 'pf_push_log',
    'pf_insight', 'pf_ai_memory', 'pf_ai_proposal', 'pf_rule', 'pf_job', 'pf_change', 'pf_command', 'pf_audit',
    'pf_notification', 'pf_same_payment', 'pf_transfer_pair', 'pf_tx_attachment', 'pf_tx_classification',
    -- migration 022: distilled stats, capacity history and the lifecycle watermark restart with the data
    'pf_month_stat', 'pf_audit_month', 'pf_capacity_snapshot', 'pf_lifecycle_state',
    'pf_debt_settle', 'pf_debt_collect', 'pf_contact_bank', 'pf_goal_proposal', 'pf_goal_milestone',
    'pf_split_application', 'pf_recurring_split', 'pf_event_plan', 'pf_life_plan',
    -- migration 032: LiMa memories (places, moments, period summaries); check-ins are kept and re-linked below
    'lf_period_summary', 'lf_moment', 'lf_place_tx', 'lf_place_link', 'lf_place_month', 'lf_place',
    -- migration 023: LiMa (life app) data
    'lf_log', 'lf_habit_log', 'lf_event', 'lf_task', 'lf_habit', 'lf_goal', 'lf_review',
    -- migration 029: LiMa phase 2 (usage aggregates, health totals, moods, focus, password vault ciphertext)
    'lf_usage_day', 'lf_health_day', 'lf_mood', 'lf_focus', 'lf_vault_item', 'lf_vault_key',
    -- migration 024: market knowledge, news notebook and interest profile (news itself is only in KV)
    'kn_price', 'kn_macro', 'kn_watch', 'kn_saved', 'kn_interest',
    -- migration 025: integrations (receipts reference pf_tx; place events reference places)
    'int_place_event', 'int_place', 'int_receipt', 'int_calendar_event', 'int_ics_feed', 'int_secret', 'int_setting',
    'pf_tx', 'pf_journal', 'pf_debt', 'pf_contact', 'pf_goal', 'pf_budget', 'pf_recurring',
    'pf_account', 'pf_category', 'pf_ledger_account'];
begin
  select count(*) into n from public.pf_owner;
  if n <> 1 then raise exception 'Cần đúng 1 chủ sở hữu, đang có %', n; end if;
  select user_id into o from public.pf_owner;

  -- Child tables without owner_id: delete through their parents first.
  delete from public.pf_entry where journal_id in (select id from public.pf_journal where owner_id = o);
  get diagnostics n = row_count; raise notice 'pf_entry: % dòng', n;
  delete from public.pf_debt_payment where debt_id in (select id from public.pf_debt where owner_id = o);
  get diagnostics n = row_count; raise notice 'pf_debt_payment: % dòng', n;
  delete from public.pf_allocation where goal_id in (select id from public.pf_goal where owner_id = o);
  get diagnostics n = row_count; raise notice 'pf_allocation: % dòng', n;
  delete from public.pf_occurrence where recurring_id in (select id from public.pf_recurring where owner_id = o);
  get diagnostics n = row_count; raise notice 'pf_occurrence: % dòng', n;
  if to_regclass('public.pf_event_revision') is not null then
    delete from public.pf_event_revision where event_id in (select id from public.pf_source_event where owner_id = o);
  end if;
  if to_regclass('public.pf_event_link') is not null then
    delete from public.pf_event_link where event_id in (select id from public.pf_source_event where owner_id = o);
  end if;

  foreach t in array owned loop
    if to_regclass('public.' || t) is null then continue; end if;
    if not exists (select 1 from information_schema.columns
                    where table_schema = 'public' and table_name = t and column_name = 'owner_id') then continue; end if;
    execute format('delete from public.%I where owner_id = $1', t) using o;
    get diagnostics n = row_count;
    raise notice '%: % dòng', t, n;
  end loop;

  -- migration 032: kept check-ins lose their (deleted) place and are linked again by the next places sync.
  if to_regclass('public.lf_place') is not null then
    update public.lf_checkin set place_id = null, mem_done = false where owner_id = o;
    update public.int_place_event set mem_done = false where owner_id = o;
  end if;

  -- Fresh default categories + system ledger accounts, exactly like a new sign-up.
  perform pf_private.seed_owner(o);
  raise notice 'Đã tạo lại danh mục mặc định cho chủ sở hữu %', o;
end $$;

commit;
