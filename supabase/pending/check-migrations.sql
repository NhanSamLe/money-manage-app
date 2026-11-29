-- Kiểm tra migration nào đã có trên Supabase (chỉ đọc, không thay đổi gì). Chạy rồi gửi lại kết quả.
select m.n as migration,
       case when m.ok then 'CÓ' else 'THIẾU' end as trang_thai
  from (values
    ('013', to_regclass('public.pf_tx_attachment') is not null),
    ('014', to_regprocedure('pf_private.debt_void_tx(uuid,uuid,text)') is not null
            or exists (select 1 from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'pf_private' and p.proname = 'debt_void_tx')),
    ('015', to_regclass('public.pf_tx_classification') is not null),
    ('016', to_regclass('public.pf_recurring_split') is not null),
    ('018', to_regclass('public.pf_same_payment') is not null),
    ('019', to_regclass('public.pf_debt_collect') is not null),
    ('020', exists (select 1 from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'public' and p.proname = 'pf_budget_history')),
    ('021', to_regclass('public.pf_event_plan') is not null),
    ('022', to_regclass('pf_private.retention_policy') is not null),
    ('023', to_regclass('public.lf_event') is not null),
    ('024', to_regclass('public.kn_price') is not null),
    ('025', to_regclass('public.int_setting') is not null),
    ('026', to_regclass('public.pf_revoked_session') is not null),
    ('027', exists (select 1 from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'public' and p.proname = 'pf_transfer_undo_as')),
    ('028', exists (select 1 from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'pf_private' and p.proname = 'flow_class')),
    ('029', to_regclass('public.lf_usage_day') is not null),
    ('030', exists (select 1 from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'pf_private' and p.proname = 'tx_json')),
    ('031', exists (select 1 from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'pf_private' and p.proname = 'tx_link')),
    ('032', to_regclass('public.lf_period_summary') is not null)
  ) as m(n, ok)
 order by m.n;
