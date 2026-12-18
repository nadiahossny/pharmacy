-- PharmaSys: edit / cancel posted purchase invoices + allow shared barcodes.
-- Idempotent: safe to run more than once. Paste the whole file into the
-- Supabase SQL editor and run it.
--
-- 1. Different products may share one barcode (the app shows a picker).
-- 2. New ledger command `purchase_edit` (owner + registered counter only):
--    * edit lines (qty / bonus / cost / expiry / batch), add lines, remove lines
--    * cancel a whole invoice (`voided`), never save an empty one
--    * the server recomputes every stock batch itself from its own data
--    * blocked when a change goes below units already sold or returned,
--      or below payments / supplier returns already recorded on the invoice.

begin;

-- 1. Legacy unique barcode constraint ------------------------------------
do $$
begin
  if to_regclass('public.medicines') is not null then
    alter table public.medicines drop constraint if exists medicines_barcode_key;
  end if;
end $$;
drop index if exists public.medicines_barcode_key;

-- 2. purchase_edit validator / writer -------------------------------------
create or replace function pharmacy_private.apply_purchase_edit(p_command jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m pharmacy_private.members;
  d pharmacy_private.devices;
  v_label text;
  cmd uuid;
  doc jsonb;
  v_pid text;
  old_doc jsonb; old_ver integer;
  new_doc jsonb; ch jsonb;
  voiding boolean;
  v_day date;
  l jsonb; ol jsonb; prod jsonb; pv integer; batches jsonb; b jsonb;
  qty bigint; unit bigint; base bigint; net bigint; used bigint;
  total bigint := 0; discounts bigint := 0;
  v_paid bigint; v_payments bigint; v_returned bigint; v_has_returns boolean;
  old_batch_ids text[]; new_batch_ids text[] := '{}';
  v_product text;
  v_now timestamptz := now();
begin
  m := pharmacy_private.member(true);
  v_label := coalesce(nullif(m.display_name, ''), nullif(m.email, ''), nullif(auth.jwt()->>'email', ''), m.user_id::text);
  cmd := (p_command->>'id')::uuid;
  doc := p_command->'document';
  if p_command->>'actor_id' is distinct from m.user_id::text then
    raise exception 'Actor mismatch' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text, 0));
  select * into d from pharmacy_private.devices
  where id = (p_command->>'device_id')::uuid and pharmacy_id = m.pharmacy_id and active
  for share;
  if d.id is null or d.secret_hash is distinct from sha256(convert_to(p_command->>'device_proof', 'UTF8')) then
    raise exception 'Device not authorized' using errcode = '42501';
  end if;
  if not d.counter then
    raise exception 'Physical transactions require the registered counter' using errcode = '42501';
  end if;
  if m.role <> 'owner' then
    raise exception 'Owner permission required' using errcode = '42501';
  end if;
  if jsonb_typeof(doc) is distinct from 'object' or doc->>'id' is distinct from cmd::text
     or doc->>'type' is distinct from 'purchase_edit' then
    raise exception 'Document/command identity mismatch' using errcode = '23514';
  end if;
  if jsonb_typeof(p_command->'changes') is distinct from 'array' or jsonb_array_length(p_command->'changes') > 2000 then
    raise exception 'Invalid changes' using errcode = '23514';
  end if;
  v_pid := doc->>'original_id';
  v_day := coalesce((p_command->>'at')::timestamptz, v_now)::date;

  select body, version into old_doc, old_ver from pharmacy_private.entities
  where pharmacy_id = m.pharmacy_id and id = v_pid and kind = 'document';
  if old_doc is null or old_doc->>'type' is distinct from 'purchase' then
    raise exception 'Purchase invoice not found' using errcode = '23514';
  end if;
  if old_doc->'voided' = 'true'::jsonb then
    raise exception 'Purchase invoice already cancelled' using errcode = '23514';
  end if;

  -- Only the purchase document and its products may appear in the changes.
  if exists(select 1 from jsonb_array_elements(p_command->'changes') c
            where c->>'kind' not in ('document','product')
               or (c->>'kind' = 'document' and c->'record'->>'id' is distinct from v_pid)) then
    raise exception 'Unexpected record change' using errcode = '23514';
  end if;
  select value into ch from jsonb_array_elements(p_command->'changes') c
  where c->>'kind' = 'document' and c->'record'->>'id' = v_pid;
  if ch is null then raise exception 'Missing posted document' using errcode = '23514'; end if;
  if coalesce((ch->>'before_version')::integer, -1) <> old_ver then
    raise exception 'Version conflict: %', v_pid using errcode = '40001';
  end if;
  new_doc := ch->'record';
  voiding := coalesce(doc->'voided' = 'true'::jsonb, false);
  if new_doc->>'type' is distinct from 'purchase' or new_doc->>'id' is distinct from v_pid
     or jsonb_typeof(new_doc->'lines') is distinct from 'array'
     or voiding is distinct from coalesce(new_doc->'voided' = 'true'::jsonb, false) then
    raise exception 'Invalid purchase edit' using errcode = '23514';
  end if;
  if not voiding and jsonb_array_length(new_doc->'lines') = 0 then
    raise exception 'Purchase invoice cannot be saved empty; cancel it instead' using errcode = '23514';
  end if;
  if voiding and jsonb_array_length(new_doc->'lines') <> 0 then
    raise exception 'Cancelled invoice must have no lines' using errcode = '23514';
  end if;
  if nullif(trim(new_doc->>'reference'), '') is null or
     not exists(select 1 from pharmacy_private.entities where pharmacy_id = m.pharmacy_id and id = new_doc->>'party_id' and kind = 'supplier') then
    raise exception 'Supplier and invoice reference required' using errcode = '23514';
  end if;
  if exists(select 1 from pharmacy_private.entities
            where pharmacy_id = m.pharmacy_id and kind = 'document' and id <> v_pid
              and body->>'type' = 'purchase' and body->'voided' is distinct from 'true'::jsonb
              and body->>'party_id' = new_doc->>'party_id' and body->>'reference' = new_doc->>'reference') then
    raise exception 'Supplier invoice already posted' using errcode = '23514';
  end if;

  select coalesce(sum(case when body->>'type' = 'supplier_payment' then pharmacy_private.nonnegative(body->'total_minor') else 0 end), 0),
         coalesce(sum(case when body->>'type' = 'supplier_return' then pharmacy_private.nonnegative(body->'total_minor') else 0 end), 0),
         coalesce(bool_or(body->>'type' = 'supplier_return'), false)
    into v_payments, v_returned, v_has_returns
  from pharmacy_private.entities
  where pharmacy_id = m.pharmacy_id and kind = 'document' and body->>'original_id' = v_pid;

  old_batch_ids := coalesce((select array_agg(value->>'batch_id') from jsonb_array_elements(old_doc->'lines')), '{}');

  -- Validate every new line.
  for l in select value from jsonb_array_elements(new_doc->'lines') loop
    qty := pharmacy_private.nonnegative(l->'quantity');
    if qty = 0 then raise exception 'Positive quantity required' using errcode = '23514'; end if;
    net := qty * pharmacy_private.nonnegative(l->'unit_price_minor')
      - pharmacy_private.nonnegative(coalesce(l->'discount_minor', '0'))
      - pharmacy_private.nonnegative(coalesce(l->'invoice_discount_minor', '0'));
    if net <> pharmacy_private.nonnegative(l->'net_minor') then
      raise exception 'Invoice line total mismatch' using errcode = '23514';
    end if;
    total := total + net;
    discounts := discounts + pharmacy_private.nonnegative(coalesce(l->'invoice_discount_minor', '0'));
    select body into prod from pharmacy_private.entities
    where pharmacy_id = m.pharmacy_id and id = l->>'product_id' and kind = 'product';
    if prod is null then raise exception 'Product missing' using errcode = '23514'; end if;
    unit := pharmacy_private.nonnegative(coalesce(l->'unit_size', '1'));
    if unit = 0 or (unit <> 1 and unit <> coalesce((prod->>'pack_units')::bigint, 1) and unit <> coalesce((prod->>'strip_units')::bigint, 0)) then
      raise exception 'Unknown purchase unit' using errcode = '23514';
    end if;
    if nullif(l->>'batch_id', '') is null or l->>'batch_id' = any(new_batch_ids) or
       pharmacy_private.nonnegative(l->'base_quantity') <> qty * unit + pharmacy_private.nonnegative(coalesce(l->'bonus', '0')) or
       pharmacy_private.nonnegative(l->'base_quantity') = 0 or
       nullif(l->>'batch_number', '') is null or nullif(l->>'expiry_date', '') is null then
      raise exception 'Invalid received batch' using errcode = '23514';
    end if;
    perform (l->>'expiry_date')::date;
    new_batch_ids := array_append(new_batch_ids, l->>'batch_id');
    if l->>'batch_id' = any(old_batch_ids) then
      select value into ol from jsonb_array_elements(old_doc->'lines') where value->>'batch_id' = l->>'batch_id';
      if ol->>'product_id' is distinct from l->>'product_id' then
        raise exception 'Edited line changed product' using errcode = '23514';
      end if;
    else
      if (l->>'expiry_date')::date < v_day then
        raise exception 'Invalid received batch' using errcode = '23514';
      end if;
      if exists(select 1 from pharmacy_private.entities e, jsonb_array_elements(coalesce(e.body->'batches', '[]'::jsonb)) eb
                where e.pharmacy_id = m.pharmacy_id and e.kind = 'product' and eb->>'id' = l->>'batch_id') then
        raise exception 'Duplicate batch ID' using errcode = '23514';
      end if;
    end if;
  end loop;

  if total <> pharmacy_private.nonnegative(new_doc->'total_minor') or
     discounts <> pharmacy_private.nonnegative(coalesce(new_doc->'discount_minor', '0')) then
    raise exception 'Invoice/payment total mismatch' using errcode = '23514';
  end if;
  v_paid := pharmacy_private.nonnegative(coalesce(new_doc->'paid_minor', '0'));
  if v_paid > total then
    raise exception 'Invoice/payment total mismatch' using errcode = '23514';
  end if;
  if v_has_returns and exists(select 1 from unnest(old_batch_ids) ob where not (ob = any(new_batch_ids))) then
    raise exception 'Invoice has supplier returns: lines cannot be removed' using errcode = '23514';
  end if;
  if voiding and (v_payments > 0 or v_returned > 0) then
    raise exception 'Invoice has payments or returns: cannot cancel' using errcode = '23514';
  end if;
  if total < v_paid + v_payments + v_returned then
    raise exception 'Invoice total below paid and returned amounts' using errcode = '23514';
  end if;

  -- Stock: recompute each affected product from the server's own batches.
  for v_product in
    select distinct x from (
      select value->>'product_id' x from jsonb_array_elements(old_doc->'lines')
      union select value->>'product_id' from jsonb_array_elements(new_doc->'lines')
    ) s where x is not null
  loop
    select body, version into prod, pv from pharmacy_private.entities
    where pharmacy_id = m.pharmacy_id and id = v_product and kind = 'product';
    if prod is null then raise exception 'Product missing' using errcode = '23514'; end if;
    batches := coalesce(prod->'batches', '[]'::jsonb);
    for ol in select value from jsonb_array_elements(old_doc->'lines') where value->>'product_id' = v_product loop
      select value into b from jsonb_array_elements(batches) where value->>'id' = ol->>'batch_id';
      used := greatest(0, pharmacy_private.nonnegative(coalesce(ol->'base_quantity', '0'))
                          - coalesce((b->>'quantity')::bigint, 0));
      select value into l from jsonb_array_elements(new_doc->'lines') where value->>'batch_id' = ol->>'batch_id';
      if l is null then
        if used > 0 then
          raise exception 'Cannot remove item: units already sold or returned from its batch' using errcode = '23514';
        end if;
        batches := coalesce((select jsonb_agg(value order by ord) from jsonb_array_elements(batches) with ordinality t(value, ord)
                             where value->>'id' is distinct from ol->>'batch_id'), '[]'::jsonb);
      else
        base := (l->>'base_quantity')::bigint;
        if base < used then
          raise exception 'Quantity below units already sold or returned' using errcode = '23514';
        end if;
        b := coalesce(b, jsonb_build_object('id', l->>'batch_id')) || jsonb_build_object(
          'batch_number', l->>'batch_number',
          'expiry_date', l->>'expiry_date',
          'quantity', base - used,
          'cost_minor', (l->>'net_minor')::numeric / base,
          'purchase_id', v_pid);
        if exists(select 1 from jsonb_array_elements(batches) where value->>'id' = l->>'batch_id') then
          batches := (select jsonb_agg(case when value->>'id' = l->>'batch_id' then b else value end order by ord)
                      from jsonb_array_elements(batches) with ordinality t(value, ord));
        else
          batches := batches || jsonb_build_array(b);
        end if;
      end if;
    end loop;
    for l in select value from jsonb_array_elements(new_doc->'lines')
             where value->>'product_id' = v_product and not (value->>'batch_id' = any(old_batch_ids)) loop
      base := (l->>'base_quantity')::bigint;
      batches := batches || jsonb_build_array(jsonb_build_object(
        'id', l->>'batch_id',
        'batch_number', l->>'batch_number',
        'expiry_date', l->>'expiry_date',
        'quantity', base,
        'cost_minor', (l->>'net_minor')::numeric / base,
        'purchase_id', v_pid));
    end loop;
    prod := prod || jsonb_build_object('batches', batches, 'version', pv + 1,
                                       'updated_by', v_label, 'updated_at', v_now);
    update pharmacy_private.entities
    set body = prod, version = pv + 1, change_seq = nextval('pharmacy_private.entity_changes')
    where pharmacy_id = m.pharmacy_id and id = v_product;
    perform pharmacy_private.sync_projection(m.pharmacy_id, 'product', prod, v_label);
  end loop;

  -- The invoice keeps its identity and author; the edit is stamped on top.
  new_doc := new_doc || jsonb_build_object(
    'version', old_ver + 1,
    'actor_id', old_doc->'actor_id',
    'device_id', old_doc->'device_id',
    'created_by', coalesce(old_doc->'created_by', to_jsonb(v_label)),
    'at', old_doc->'at',
    'updated_by', v_label,
    'last_modified_by', v_label,
    'updated_at', v_now);
  update pharmacy_private.entities
  set body = new_doc, version = old_ver + 1, change_seq = nextval('pharmacy_private.entity_changes')
  where pharmacy_id = m.pharmacy_id and id = v_pid;
  perform pharmacy_private.sync_projection(m.pharmacy_id, 'document', new_doc, v_label);

  insert into pharmacy_private.commands values(m.pharmacy_id, cmd, m.user_id, d.id, 'purchase_edit', p_command, v_now);
  return jsonb_build_object('id', cmd, 'duplicate', false);
end $$;

revoke all on function pharmacy_private.apply_purchase_edit(jsonb) from public, anon, authenticated;

-- 3. apply(): route purchase_edit, everything else unchanged -----------------
create or replace function pharmacy_private.apply(p_command jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m pharmacy_private.members;
  v_cmd uuid;
  v_prior jsonb;
  v_rebased jsonb;
begin
  m := pharmacy_private.member(true);
  v_cmd := (p_command->>'id')::uuid;
  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text, 0));

  select request into v_prior from pharmacy_private.commands
  where pharmacy_id = m.pharmacy_id and id = v_cmd;
  if v_prior is not null then
    if v_prior = p_command or v_prior->'client_command' = p_command then
      return jsonb_build_object('id', v_cmd, 'duplicate', true);
    end if;
    raise exception 'Command ID reused with different content' using errcode = '23514';
  end if;

  if p_command->>'operation' = 'purchase_edit' then
    return pharmacy_private.apply_purchase_edit(p_command);
  end if;

  begin
    v_rebased := pharmacy_private.rebase_stock_command(m.pharmacy_id, p_command);
  exception when others then
    v_rebased := p_command;
  end;
  if v_rebased is distinct from p_command then
    v_rebased := v_rebased || jsonb_build_object('client_command', p_command);
  end if;
  return pharmacy_private.apply_core(v_rebased);
end $$;

revoke all on function pharmacy_private.apply(jsonb) from public, anon;
grant execute on function pharmacy_private.apply(jsonb) to authenticated;

commit;
