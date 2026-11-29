-- MoMa migration 027: "Đây không phải chuyển khoản" in one step.
-- An automatic own-account transfer (migration 010: a pair, or one leg with the other side synthesized) that is really
-- a purchase (e.g. a VCB debit "MOMO ... Ăn trưa" booked as VCB -> MoMo) is split back exactly like pf_transfer_undo
-- (the transfer reversed, the original legs re-created, the pair REJECTED so it is never paired again) and, in the same
-- transaction, the leg the owner keeps gets the category / merchant / note they chose (in place, TX_ANNOTATE rules of
-- migration 015, same id). Optionally the other re-created leg is reversed too, when it was only the wallet's copy of
-- the same payment (not real money in). Ledger moves go through the existing command functions only. Server role only.
begin;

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

commit;
