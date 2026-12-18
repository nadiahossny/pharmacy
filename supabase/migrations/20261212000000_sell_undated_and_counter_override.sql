-- Sell undated stock + counter "sell anyway" override.
--
-- Why: PharmaFly item/stock reports carry balances without an expiry date.
-- They were stored as batches with expiry_date = null, and both the app and
-- this function refused to dispense them, so almost every imported item looked
-- "unavailable for sale". The new rule (owner decision, 2026-12-12):
--   * expiry_date < sale date  -> hard block (unchanged)
--   * expiry_date is null       -> sellable, flagged "needs review" in the app
--   * no stock recorded at all  -> the cashier may sell anyway; the line is
--     marked stock_override = true and allocated to the virtual batch
--     'unrecorded-stock' so the owner can correct the count later.
-- Only the dispensing-batch check of pharmacy_private.apply() changes. RLS,
-- MFA (aal2), roles and every other validation are copied unchanged from
-- 20261204000000_smart_nawakes_and_vendor_invoice_importer.sql.
begin;
create or replace function pharmacy_private.apply(p_command jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m pharmacy_private.members; d pharmacy_private.devices; prior_request jsonb;
  cmd uuid; op text; doc jsonb; ch jsonb; rec jsonb; old jsonb;
  original jsonb; l jsonb; b jsonb; a jsonb; source_batch jsonb; new_batch jsonb;
  total bigint:=0; discounts bigint:=0; line_net bigint; qty bigint; base bigint;
  returned bigint; refund bigint; remaining bigint; expected bigint;
  changed_count integer:=0; line_count integer:=0; idx integer; bv integer;
  product_id text; return_product text; customer_return boolean; change_ids text[]:='{}';
  existing_kind text;
  v_actor_label text;
  v_shortage_only boolean := false;
  v_import_mode text;
  v_purchase_doc jsonb;
begin
  m := pharmacy_private.member(true);
  v_actor_label := coalesce(nullif(m.display_name, ''), nullif(m.email, ''), nullif(auth.jwt()->>'email', ''), m.user_id::text);
  cmd := (p_command->>'id')::uuid;
  op := p_command->>'operation';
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

  select request into prior_request from pharmacy_private.commands where pharmacy_id = m.pharmacy_id and id = cmd;
  if prior_request is not null then
    if prior_request <> p_command then
      raise exception 'Command ID reused with different content' using errcode = '23514';
    end if;
    return jsonb_build_object('id', cmd, 'duplicate', true);
  end if;

  if jsonb_typeof(doc) is distinct from 'object' or doc->>'id' is distinct from cmd::text then
    raise exception 'Document/command identity mismatch' using errcode = '23514';
  end if;
  if op is null or op not in (
    'catalog','supplier','draft','sale','purchase','return','payment',
    'import','pharmafly_import','smart_invoice_import','mirror',
    'reconciliation','verify_batch','attachment','adjustment','stock_receipt'
  ) then
    raise exception 'Unsupported command' using errcode = '23514';
  end if;
  if op in (
    'sale','purchase','return','payment','import','pharmafly_import',
    'mirror','reconciliation','verify_batch','adjustment','stock_receipt'
  ) and not d.counter then
    raise exception 'Physical transactions require the registered counter' using errcode = '42501';
  end if;
  if jsonb_typeof(p_command->'changes') is distinct from 'array' or jsonb_array_length(p_command->'changes') > 10000 then
    raise exception 'Invalid changes' using errcode = '23514';
  end if;

  if op = 'draft' then
    v_shortage_only := jsonb_array_length(p_command->'changes') > 0 and not exists(
      select 1 from jsonb_array_elements(p_command->'changes') c
      where c->>'kind' is distinct from 'draft' or (c->'record'->>'type') is distinct from 'shortage_request'
    );
  end if;

  if op = 'smart_invoice_import' then
    v_import_mode := coalesce(doc->>'import_mode', '');
    if v_import_mode not in ('nawakes', 'vendor_invoice') then
      raise exception 'Invalid smart_invoice_import mode' using errcode = '23514';
    end if;
    if v_import_mode = 'vendor_invoice' then
      if not d.counter then
        raise exception 'Physical transactions require the registered counter' using errcode = '42501';
      end if;
      if m.role <> 'owner' then
        raise exception 'Owner permission required' using errcode = '42501';
      end if;
    else
      v_shortage_only := jsonb_array_length(p_command->'changes') > 0 and not exists(
        select 1 from jsonb_array_elements(p_command->'changes') c
        where c->>'kind' not in ('draft', 'invoice_import')
          or (c->>'kind' = 'draft' and (c->'record'->>'type') is distinct from 'shortage_request')
      );
      if m.role <> 'owner' and not v_shortage_only then
        raise exception 'Owner permission required' using errcode = '42501';
      end if;
    end if;

    if jsonb_array_length(p_command->'changes') = 0 then
      raise exception 'Invalid changes' using errcode = '23514';
    end if;

    -- Validate and apply atomic batch for smart_invoice_import
    for ch in select value from jsonb_array_elements(p_command->'changes') loop
      rec := ch->'record';
      product_id := rec->>'id';
      if product_id is null or product_id = any(change_ids) then
        raise exception 'Missing or duplicate record ID' using errcode = '23514';
      end if;
      change_ids := array_append(change_ids, product_id);
      if ch->>'kind' not in ('product', 'supplier', 'draft', 'document', 'invoice_import') then
        raise exception 'Invalid smart import record kind' using errcode = '23514';
      end if;

      select body, kind, version into old, existing_kind, bv
      from pharmacy_private.entities
      where pharmacy_id = m.pharmacy_id and id = product_id;

      if old is not null and existing_kind <> ch->>'kind' then
        raise exception 'Record kind is immutable' using errcode = '23514';
      end if;
      if coalesce(bv, 0) <> pharmacy_private.nonnegative(ch->'before_version') then
        raise exception 'Version conflict: %', product_id using errcode = '40001';
      end if;
      if pharmacy_private.nonnegative(rec->'version') <> coalesce(bv, 0) + 1 then
        raise exception 'Revision must increase by one' using errcode = '23514';
      end if;

      if ch->>'kind' = 'product' then
        if jsonb_typeof(rec->'batches') is distinct from 'array' or
           pharmacy_private.nonnegative(rec->'price_minor') is null or
           pharmacy_private.nonnegative(rec->'pack_units') = 0 or
           nullif(trim(rec->>'name'), '') is null then
          raise exception 'Invalid product record in smart import' using errcode = '23514';
        end if;
        if rec->>'pack_price_minor' is not null then perform pharmacy_private.nonnegative(rec->'pack_price_minor'); end if;
        if rec->>'strip_price_minor' is not null then perform pharmacy_private.nonnegative(rec->'strip_price_minor'); end if;
        if (select count(*) from jsonb_array_elements(rec->'batches')) <> (select count(distinct value->>'id') from jsonb_array_elements(rec->'batches')) then
          raise exception 'Duplicate batch ID' using errcode = '23514';
        end if;
        for b in select value from jsonb_array_elements(rec->'batches') loop
          perform pharmacy_private.nonnegative(b->'quantity');
        end loop;
        if v_import_mode = 'nawakes' and coalesce(old->'batches', '[]'::jsonb) <> rec->'batches' then
          raise exception 'Nawakes import cannot alter stock batches' using errcode = '23514';
        end if;
        rec := rec || jsonb_build_object(
          'created_by', coalesce(nullif(old->>'created_by', ''), nullif(rec->>'created_by', ''), v_actor_label),
          'updated_by', coalesce(nullif(rec->>'updated_by', ''), v_actor_label),
          'updated_at', now()
        );
      elsif ch->>'kind' = 'supplier' then
        if nullif(trim(rec->>'name'), '') is null then
          raise exception 'Supplier name required' using errcode = '23514';
        end if;
      elsif ch->>'kind' = 'draft' then
        if rec->>'type' is distinct from 'shortage_request' then
          raise exception 'Smart import draft must be shortage_request' using errcode = '23514';
        end if;
        rec := rec || jsonb_build_object(
          'created_by', coalesce(nullif(old->>'created_by', ''), nullif(rec->>'created_by', ''), v_actor_label),
          'updated_by', coalesce(nullif(rec->>'updated_by', ''), v_actor_label),
          'updated_at', now()
        );
      elsif ch->>'kind' = 'document' then
        if v_import_mode <> 'vendor_invoice' or old is not null or rec->>'type' is distinct from 'purchase' then
          raise exception 'Smart import posted document must be a new purchase invoice' using errcode = '23514';
        end if;
        if nullif(trim(rec->>'reference'), '') is null or nullif(rec->>'party_id', '') is null then
          raise exception 'Supplier and invoice reference required' using errcode = '23514';
        end if;
        if exists(
          select 1 from pharmacy_private.entities
          where pharmacy_id = m.pharmacy_id
            and kind = 'document'
            and body->>'type' = 'purchase'
            and body->>'party_id' = rec->>'party_id'
            and body->>'reference' = rec->>'reference'
        ) then
          raise exception 'Supplier invoice already posted' using errcode = '23514';
        end if;
        v_purchase_doc := rec;
        total := 0;
        for l in select value from jsonb_array_elements(coalesce(rec->'lines', '[]'::jsonb)) loop
          qty := pharmacy_private.nonnegative(l->'quantity');
          if qty = 0 then raise exception 'Positive quantity required' using errcode = '23514'; end if;
          perform pharmacy_private.nonnegative(coalesce(l->'bonus', '0'));
          base := pharmacy_private.nonnegative(coalesce(l->'unit_size', '1'));
          if pharmacy_private.nonnegative(l->'base_quantity') <> qty * base + coalesce((l->>'bonus')::bigint, 0) or
             nullif(l->>'batch_number', '') is null or
             nullif(l->>'expiry_date', '') is null or
             (l->>'expiry_date')::date < (p_command->>'at')::timestamptz::date then
            raise exception 'Invalid received batch in smart import' using errcode = '23514';
          end if;
          total := total + pharmacy_private.nonnegative(l->'net_minor');
        end loop;
        if total <> pharmacy_private.nonnegative(rec->'total_minor') or
           pharmacy_private.nonnegative(coalesce(rec->'paid_minor', '0')) > total then
          raise exception 'Invoice/payment total mismatch' using errcode = '23514';
        end if;
        rec := rec || jsonb_build_object(
          'actor_id', m.user_id,
          'device_id', d.id,
          'created_by', coalesce(nullif(rec->>'created_by', ''), v_actor_label),
          'updated_by', coalesce(nullif(rec->>'updated_by', ''), v_actor_label),
          'updated_at', now()
        );
      end if;

      insert into pharmacy_private.entities(pharmacy_id, id, kind, version, body)
      values(m.pharmacy_id, product_id, ch->>'kind', (rec->>'version')::integer, rec)
      on conflict(pharmacy_id, id) do update set
        body = excluded.body,
        version = excluded.version,
        change_seq = nextval('pharmacy_private.entity_changes');

      perform pharmacy_private.sync_projection(m.pharmacy_id, ch->>'kind', rec, v_actor_label);
    end loop;

    if v_import_mode = 'vendor_invoice' and v_purchase_doc is null then
      raise exception 'Vendor invoice import requires a purchase document' using errcode = '23514';
    end if;

    insert into pharmacy_private.invoice_imports(
      pharmacy_id, id, import_mode, vendor_name, invoice_reference, file_name, source_kind,
      imported_by, imported_by_label, device_id,
      total_items, total_units, total_bonus, total_net_minor,
      price_change_count, short_dated_count, new_items_created, nawakes_fulfilled, summary
    ) values (
      m.pharmacy_id,
      cmd,
      v_import_mode,
      coalesce(doc->>'vendor_name', ''),
      coalesce(doc->>'invoice_reference', ''),
      coalesce(doc->>'file_name', ''),
      case when coalesce(doc->>'source_kind', '') = 'image' then 'image' else 'spreadsheet' end,
      m.user_id,
      v_actor_label,
      d.id,
      pharmacy_private.nonnegative(coalesce(doc->'total_items', '0'))::integer,
      pharmacy_private.nonnegative(coalesce(doc->'total_units', '0'))::integer,
      pharmacy_private.nonnegative(coalesce(doc->'total_bonus', '0'))::integer,
      pharmacy_private.nonnegative(coalesce(doc->'total_net_minor', '0')),
      pharmacy_private.nonnegative(coalesce(doc->'price_change_count', '0'))::integer,
      pharmacy_private.nonnegative(coalesce(doc->'short_dated_count', '0'))::integer,
      pharmacy_private.nonnegative(coalesce(doc->'new_items_created', '0'))::integer,
      pharmacy_private.nonnegative(coalesce(doc->'nawakes_fulfilled', '0'))::integer,
      coalesce(doc->'summary', '{}'::jsonb)
    )
    on conflict (pharmacy_id, id) do nothing;

    insert into pharmacy_private.commands values(m.pharmacy_id, cmd, m.user_id, d.id, op, p_command, now());
    return jsonb_build_object('id', cmd, 'duplicate', false, 'import_mode', v_import_mode);
  end if;

  if m.role <> 'owner' and op not in ('sale','return','payment','mirror') and not (op = 'draft' and v_shortage_only) then
    raise exception 'Owner permission required' using errcode = '42501';
  end if;

  -- Fast batched PharmaFly Upsert Import (Owner + Counter only)
  if op = 'pharmafly_import' then
    if jsonb_array_length(p_command->'changes') = 0 then
      raise exception 'Invalid changes' using errcode = '23514';
    end if;

    for ch in select value from jsonb_array_elements(p_command->'changes') loop
      rec := ch->'record';
      product_id := rec->>'id';
      if product_id is null or product_id = any(change_ids) then
        raise exception 'Missing or duplicate record ID' using errcode = '23514';
      end if;
      change_ids := array_append(change_ids, product_id);
      if ch->>'kind' not in ('product','supplier','customer','document') then
        raise exception 'Invalid PharmaFly import record kind' using errcode = '23514';
      end if;
      if ch->>'kind' = 'product' then
        if jsonb_typeof(rec->'batches') is distinct from 'array' or
           pharmacy_private.nonnegative(rec->'price_minor') is null or
           pharmacy_private.nonnegative(rec->'pack_units') = 0 or
           nullif(rec->>'name', '') is null then
          raise exception 'Invalid PharmaFly product record' using errcode = '23514';
        end if;
        if (select count(*) from jsonb_array_elements(rec->'batches')) <> (select count(distinct value->>'id') from jsonb_array_elements(rec->'batches')) then
          raise exception 'Duplicate batch ID' using errcode = '23514';
        end if;
        for b in select value from jsonb_array_elements(rec->'batches') loop
          perform pharmacy_private.nonnegative(b->'quantity');
        end loop;
      elsif ch->>'kind' = 'document' then
        if rec->>'type' not in ('pharmafly_sale','pharmafly_purchase','opening_balance','historical_archive') then
          raise exception 'Invalid PharmaFly document type' using errcode = '23514';
        end if;
      end if;

      select body, kind, version into old, existing_kind, bv
      from pharmacy_private.entities
      where pharmacy_id = m.pharmacy_id and id = product_id;

      if old is not null and existing_kind <> ch->>'kind' then
        raise exception 'Record kind is immutable' using errcode = '23514';
      end if;

      bv := coalesce(bv, 0) + 1;
      rec := rec || jsonb_build_object(
        'version', bv,
        'created_by', coalesce(nullif(old->>'created_by', ''), nullif(rec->>'created_by', ''), v_actor_label),
        'updated_by', coalesce(nullif(rec->>'updated_by', ''), v_actor_label),
        'updated_at', now()
      );
      if ch->>'kind' = 'product' and old is not null then
        rec := rec || jsonb_build_object(
          'aliases',
          coalesce((select jsonb_agg(distinct val) from (
            select jsonb_array_elements_text(coalesce(old->'aliases', '[]'::jsonb)) as val
            union
            select jsonb_array_elements_text(coalesce(rec->'aliases', '[]'::jsonb)) as val
          ) t), '[]'::jsonb)
        );
      end if;

      insert into pharmacy_private.entities(pharmacy_id, id, kind, version, body)
      values(m.pharmacy_id, product_id, ch->>'kind', bv, rec)
      on conflict(pharmacy_id, id) do update set
        body = excluded.body,
        version = excluded.version,
        change_seq = nextval('pharmacy_private.entity_changes');

      perform pharmacy_private.sync_projection(m.pharmacy_id, ch->>'kind', rec, v_actor_label);
    end loop;

    insert into pharmacy_private.commands values(m.pharmacy_id, cmd, m.user_id, d.id, op, p_command, now());
    return jsonb_build_object('id', cmd, 'duplicate', false, 'upserted', coalesce(array_length(change_ids, 1), 0));
  end if;

  if op in ('sale','purchase') then
    if doc->>'type' is distinct from op or jsonb_typeof(doc->'lines') is distinct from 'array' or jsonb_array_length(doc->'lines') = 0 then
      raise exception 'Invoice lines required' using errcode = '23514';
    end if;
    for l in select value from jsonb_array_elements(doc->'lines') loop
      line_count := line_count + 1;
      qty := pharmacy_private.nonnegative(l->'quantity');
      if qty = 0 then raise exception 'Positive quantity required' using errcode = '23514'; end if;
      line_net := qty * pharmacy_private.nonnegative(l->'unit_price_minor') -
        pharmacy_private.nonnegative(coalesce(l->'discount_minor', '0')) -
        pharmacy_private.nonnegative(coalesce(l->'invoice_discount_minor', '0'));
      if line_net <> pharmacy_private.nonnegative(l->'net_minor') then
        raise exception 'Invoice line total mismatch' using errcode = '23514';
      end if;
      discounts := discounts + pharmacy_private.nonnegative(coalesce(l->'invoice_discount_minor', '0'));
      total := total + line_net;
      product_id := l->>'product_id';
      if op = 'sale' and l->'manual' = 'true'::jsonb then
        if m.role <> 'owner' or nullif(trim(l->>'name'), '') is null or
           nullif(trim(l->>'manual_reason'), '') is null or nullif(product_id, '') is not null or
           pharmacy_private.nonnegative(l->'unit_price_minor') = 0 or
           pharmacy_private.nonnegative(l->'unit_size') <> 1 or l->'allocations' is distinct from '[]'::jsonb then
          raise exception 'Invalid manual sale item' using errcode = '23514';
        end if;
        continue;
      end if;
      select body into old from pharmacy_private.entities where pharmacy_id = m.pharmacy_id and id = product_id and kind = 'product';
      if old is null then raise exception 'Product missing' using errcode = '23514'; end if;
      if op = 'sale' then
        base := pharmacy_private.nonnegative(l->'unit_size');
        if base = 0 or (base <> 1 and base <> coalesce((old->>'pack_units')::bigint, 1) and base <> coalesce((old->>'strip_units')::bigint, 0)) then
          raise exception 'Invalid dispensing unit' using errcode = '23514';
        end if;
        if m.role = 'staff' and (l->>'unit_price_minor')::bigint <> (
          case when base = 1 then (old->>'price_minor')::bigint
               when base = (old->>'pack_units')::bigint then coalesce((old->>'pack_price_minor')::bigint, (old->>'price_minor')::bigint * base)
               else coalesce((old->>'strip_price_minor')::bigint, (old->>'price_minor')::bigint * base) end
        ) then
          raise exception 'Price override requires owner permission' using errcode = '42501';
        end if;
        remaining := 0;
        for a in select value from jsonb_array_elements(l->'allocations') loop
          if a->>'batch_id' = 'unrecorded-stock' then
            -- Counter override: stock was not recorded yet. Must be flagged on the line.
            if l->'stock_override' is distinct from 'true'::jsonb or a->>'expiry_date' is not null then
              raise exception 'Unflagged stock override' using errcode = '23514';
            end if;
          else
            select value into source_batch from jsonb_array_elements(old->'batches') where value->>'id' = a->>'batch_id';
            if source_batch is null or
               (source_batch->>'expiry_date' is null and a->>'expiry_date' is not null) or
               (source_batch->>'expiry_date' is not null and (
                 (source_batch->>'expiry_date')::date < (p_command->>'at')::timestamptz::date or
                 source_batch->>'expiry_date' is distinct from a->>'expiry_date')) then
              raise exception 'Expired or unverified dispensing batch' using errcode = '23514';
            end if;
          end if;
          remaining := remaining + pharmacy_private.nonnegative(a->'quantity');
        end loop;
        if remaining <> qty * base then raise exception 'Batch allocation mismatch' using errcode = '23514'; end if;
      else
        perform pharmacy_private.nonnegative(coalesce(l->'bonus', '0'));
        base := pharmacy_private.nonnegative(coalesce(l->'unit_size', '1'));
        if base = 0 or (base <> 1 and base <> coalesce((old->>'pack_units')::bigint, 1) and base <> coalesce((old->>'strip_units')::bigint, 0)) then
          raise exception 'Unknown purchase unit' using errcode = '23514';
        end if;
        if pharmacy_private.nonnegative(l->'base_quantity') <> qty * base + coalesce((l->>'bonus')::bigint, 0) or
           nullif(l->>'batch_number', '') is null or nullif(l->>'expiry_date', '') is null or
           (l->>'expiry_date')::date < (p_command->>'at')::timestamptz::date then
          raise exception 'Invalid received batch' using errcode = '23514';
        end if;
      end if;
    end loop;
    if op = 'sale' then total := total + pharmacy_private.nonnegative(coalesce(doc->'delivery_minor', '0')); end if;
    if total <> pharmacy_private.nonnegative(doc->'total_minor') or
       discounts <> pharmacy_private.nonnegative(coalesce(doc->'discount_minor', '0')) or
       pharmacy_private.nonnegative(doc->'paid_minor') > total then
      raise exception 'Invoice/payment total mismatch' using errcode = '23514';
    end if;
    if op = 'sale' and (doc->>'method' not in ('cash','card','vodafone_cash','deferred') or
       ((doc->>'paid_minor')::bigint < total and nullif(doc->>'party_id', '') is null)) then
      raise exception 'Named account needed for credit' using errcode = '23514';
    end if;
    if op = 'purchase' then
      if m.role <> 'owner' or nullif(doc->>'reference', '') is null or
         not exists(select 1 from pharmacy_private.entities where pharmacy_id = m.pharmacy_id and id = doc->>'party_id' and kind = 'supplier') then
        raise exception 'Supplier and invoice reference required' using errcode = '23514';
      end if;
      if exists(select 1 from pharmacy_private.entities where pharmacy_id = m.pharmacy_id and kind = 'document' and body->>'type' = 'purchase' and body->>'party_id' = doc->>'party_id' and body->>'reference' = doc->>'reference') then
        raise exception 'Supplier invoice already posted' using errcode = '23514';
      end if;
    end if;
  elsif op = 'stock_receipt' then
    if doc->>'type' is distinct from 'stock_receipt' or m.role <> 'owner' or
      pharmacy_private.nonnegative(doc->'quantity') = 0 or pharmacy_private.nonnegative(doc->'unit_size') = 0 or
      nullif(doc->>'expiry_date', '') is null or (doc->>'expiry_date')::date < (p_command->>'at')::timestamptz::date then
      raise exception 'Invalid stock receipt' using errcode = '23514';
    end if;
    if doc->>'unit_cost_minor' is not null then perform pharmacy_private.nonnegative(doc->'unit_cost_minor'); end if;
  elsif op = 'return' then
    select body into original from pharmacy_private.entities where pharmacy_id = m.pharmacy_id and id = doc->>'original_id' and kind = 'document';
    if original is null or original->>'type' not in ('sale','purchase') then raise exception 'Original invoice required' using errcode = '23514'; end if;
    customer_return := original->>'type' = 'sale';
    if jsonb_typeof(doc->'saleable') is distinct from 'boolean' then raise exception 'Return disposition required' using errcode = '23514'; end if;
    if not customer_return and m.role <> 'owner' then raise exception 'Owner permission required' using errcode = '42501'; end if;
    if m.role = 'staff' and original->>'actor_id' <> m.user_id::text then raise exception 'Original invoice access denied' using errcode = '42501'; end if;
    idx := pharmacy_private.nonnegative(doc->'line_index'); l := original->'lines'->idx;
    if l is null or nullif(doc->>'reason', '') is null or doc->>'type' <> (case when customer_return then 'customer_return' else 'supplier_return' end) then
      raise exception 'Invalid return details' using errcode = '23514';
    end if;
    if l->'manual' = 'true'::jsonb and doc->'saleable' = 'true'::jsonb then
      raise exception 'Manual returns cannot add inventory' using errcode = '23514';
    end if;
    return_product := l->>'product_id'; qty := pharmacy_private.nonnegative(doc->'quantity');
    base := case when customer_return then (l->>'quantity')::bigint * (l->>'unit_size')::bigint else (l->>'base_quantity')::bigint end;
    select coalesce(sum((body->>'quantity')::bigint), 0) into returned from pharmacy_private.entities
      where pharmacy_id = m.pharmacy_id and kind = 'document' and body->>'original_id' = doc->>'original_id' and body->>'line_index' = doc->>'line_index';
    if qty = 0 or returned + qty > base then raise exception 'Return exceeds original quantity' using errcode = '23514'; end if;
    if doc ? 'prior_quantity' and pharmacy_private.nonnegative(doc->'prior_quantity') <> returned then raise exception 'Return position mismatch' using errcode = '23514'; end if;
    refund := (l->>'net_minor')::bigint * (returned + qty) / base - (l->>'net_minor')::bigint * returned / base;
    if refund <> pharmacy_private.nonnegative(doc->'total_minor') or doc->'party_id' is distinct from original->'party_id' then
      raise exception 'Return amount/account mismatch' using errcode = '23514';
    end if;
  elsif op = 'payment' then
    if pharmacy_private.nonnegative(doc->'total_minor') = 0 or nullif(doc->>'reason', '') is null or nullif(doc->>'party_id', '') is null or
       doc->>'type' not in ('supplier_payment','customer_payment','expense','customer_refund','supplier_refund') then
      raise exception 'Invalid cash movement' using errcode = '23514';
    end if;
    if m.role = 'staff' and doc->>'type' <> 'customer_payment' then raise exception 'Owner permission required' using errcode = '42501'; end if;
    if nullif(doc->>'original_id', '') is not null then
      select body into original from pharmacy_private.entities where pharmacy_id = m.pharmacy_id and id = doc->>'original_id' and kind = 'document';
      if original is null or original->>'type' <> (case doc->>'type' when 'supplier_payment' then 'purchase' when 'customer_payment' then 'sale' when 'customer_refund' then 'customer_return' when 'supplier_refund' then 'supplier_return' else '' end) or
         (original->>'party_id' is not null and original->>'party_id' <> doc->>'party_id') then
        raise exception 'Invalid payment allocation' using errcode = '23514';
      end if;
      if m.role = 'staff' and original->>'actor_id' <> m.user_id::text then raise exception 'Original invoice access denied' using errcode = '42501'; end if;
      select coalesce(sum((body->>'total_minor')::bigint), 0) into total from pharmacy_private.entities
      where pharmacy_id = m.pharmacy_id and kind = 'document' and body->>'original_id' = doc->>'original_id'
        and (body->>'type' = doc->>'type' or body->>'type' in ('customer_return','supplier_return'));
      if (doc->>'total_minor')::bigint > (original->>'total_minor')::bigint - coalesce((original->>'paid_minor')::bigint, 0) - total then
        raise exception 'Payment/refund exceeds unallocated amount' using errcode = '23514';
      end if;
    end if;
  end if;

  for ch in select value from jsonb_array_elements(p_command->'changes') loop
    rec := ch->'record'; product_id := rec->>'id';
    if product_id is null or product_id = any(change_ids) then raise exception 'Missing or duplicate record ID' using errcode = '23514'; end if;
    change_ids := array_append(change_ids, product_id);
    if ch->>'kind' not in ('product','document','supplier','customer','draft','mirror','attachment') then raise exception 'Invalid record kind' using errcode = '23514'; end if;
    select body, version into old, bv from pharmacy_private.entities where pharmacy_id = m.pharmacy_id and id = product_id;
    if old is not null and (select kind from pharmacy_private.entities where pharmacy_id = m.pharmacy_id and id = product_id) <> ch->>'kind' then
      raise exception 'Record kind is immutable' using errcode = '23514';
    end if;
    if coalesce(bv, 0) <> pharmacy_private.nonnegative(ch->'before_version') then
      raise exception 'Version conflict: %', product_id using errcode = '40001';
    end if;
    if pharmacy_private.nonnegative(rec->'version') <> coalesce(bv, 0) + 1 then
      raise exception 'Revision must increase by one' using errcode = '23514';
    end if;

    if ch->>'kind' = 'product' then
      if jsonb_typeof(rec->'batches') is distinct from 'array' then raise exception 'Batch array required' using errcode = '23514'; end if;
      if op not in ('catalog','sale','purchase','return','import','verify_batch','adjustment','stock_receipt') then
        raise exception 'Unexpected stock change' using errcode = '23514';
      end if;
      perform pharmacy_private.nonnegative(rec->'price_minor');
      if rec->>'pack_price_minor' is not null then perform pharmacy_private.nonnegative(rec->'pack_price_minor'); end if;
      if rec->>'strip_price_minor' is not null then perform pharmacy_private.nonnegative(rec->'strip_price_minor'); end if;
      if pharmacy_private.nonnegative(rec->'pack_units') = 0 or nullif(rec->>'name', '') is null then
        raise exception 'Invalid product' using errcode = '23514';
      end if;
      if (select count(*) from jsonb_array_elements(rec->'batches')) <> (select count(distinct value->>'id') from jsonb_array_elements(rec->'batches')) then
        raise exception 'Duplicate batch ID' using errcode = '23514';
      end if;
      for b in select value from jsonb_array_elements(rec->'batches') loop
        perform pharmacy_private.nonnegative(b->'quantity');
      end loop;
      if op = 'catalog' and coalesce(old->'batches', '[]') <> rec->'batches' then
        raise exception 'Catalog edit cannot change stock' using errcode = '23514';
      end if;
      if op = 'stock_receipt' then
        changed_count := changed_count + 1;
        if old is null or product_id is distinct from doc->>'product_id' or
           (old - 'batches' - 'version' - 'updated_by' - 'updated_at') is distinct from (rec - 'batches' - 'version' - 'updated_by' - 'updated_at') or
           jsonb_array_length(rec->'batches') <> jsonb_array_length(old->'batches') + 1 then
          raise exception 'Invalid receipt stock effects' using errcode = '23514';
        end if;
        base := pharmacy_private.nonnegative(doc->'unit_size');
        if base <> 1 and base <> coalesce((old->>'pack_units')::bigint, 1) and base <> coalesce((old->>'strip_units')::bigint, 0) then
          raise exception 'Invalid receipt unit' using errcode = '23514';
        end if;
        for source_batch in select value from jsonb_array_elements(old->'batches') loop
          select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id' = source_batch->>'id';
          if source_batch is distinct from new_batch then raise exception 'Existing batch changed' using errcode = '23514'; end if;
        end loop;
        select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id' = doc->>'batch_id';
        if new_batch is null or exists(select 1 from jsonb_array_elements(old->'batches') where value->>'id' = doc->>'batch_id') or
           new_batch is distinct from doc->'batch' or new_batch->>'receipt_id' is distinct from cmd::text or
           nullif(new_batch->>'batch_number', '') is null or new_batch->>'expiry_date' is distinct from doc->>'expiry_date' or
           pharmacy_private.nonnegative(new_batch->'quantity') <> pharmacy_private.nonnegative(doc->'quantity') * base then
          raise exception 'Receipt batch mismatch' using errcode = '23514';
        end if;
        if doc->>'unit_cost_minor' is null then
          if new_batch->>'cost_minor' is not null then raise exception 'Unknown cost must remain unknown' using errcode = '23514'; end if;
        elsif (new_batch->>'cost_minor')::numeric is null or
              abs((new_batch->>'cost_minor')::numeric - (doc->>'unit_cost_minor')::numeric / base) > 0.000001 then
          raise exception 'Receipt cost mismatch' using errcode = '23514';
        end if;
      end if;
      if op = 'adjustment' then
        changed_count := changed_count + 1;
        if old is null or not exists(select 1 from jsonb_array_elements(old->'batches') where value->>'id' = doc->>'batch_id') then
          raise exception 'Existing batch required' using errcode = '23514';
        end if;
        if product_id <> doc->>'product_id' or nullif(doc->>'reason', '') is null or
           (old - 'batches' - 'version' - 'updated_by' - 'updated_at') <> (rec - 'batches' - 'version' - 'updated_by' - 'updated_at') or
           jsonb_array_length(old->'batches') <> jsonb_array_length(rec->'batches') then
          raise exception 'Invalid stock count' using errcode = '23514';
        end if;
        for source_batch in select value from jsonb_array_elements(old->'batches') loop
          select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id' = source_batch->>'id';
          if source_batch->>'id' = doc->>'batch_id' then
            if (source_batch - 'quantity') <> (new_batch - 'quantity') or
               (source_batch->>'quantity')::bigint <> pharmacy_private.nonnegative(doc->'before_quantity') or
               (new_batch->>'quantity')::bigint <> pharmacy_private.nonnegative(doc->'counted_quantity') then
              raise exception 'Count does not match the selected batch' using errcode = '23514';
            end if;
          elsif source_batch <> new_batch then raise exception 'Unrelated batch changed' using errcode = '23514'; end if;
        end loop;
      end if;
      if op = 'verify_batch' then
        changed_count := changed_count + 1;
        if old is null or not exists(select 1 from jsonb_array_elements(old->'batches') where value->>'id' = doc->>'batch_id') then
          raise exception 'Existing batch required' using errcode = '23514';
        end if;
        if product_id <> doc->>'product_id' or nullif(doc->>'reason', '') is null or
           (old - 'batches' - 'version' - 'updated_by' - 'updated_at') <> (rec - 'batches' - 'version' - 'updated_by' - 'updated_at') or
           jsonb_array_length(old->'batches') <> jsonb_array_length(rec->'batches') then
          raise exception 'Invalid batch verification' using errcode = '23514';
        end if;
        for source_batch in select value from jsonb_array_elements(old->'batches') loop
          select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id' = source_batch->>'id';
          if source_batch->>'id' = doc->>'batch_id' then
            if source_batch->>'expiry_date' is not null or nullif(new_batch->>'expiry_date', '') is null or
               (source_batch - 'expiry_date' - 'cost_minor') <> (new_batch - 'expiry_date' - 'cost_minor') then
              raise exception 'Verification cannot change known expiry or stock quantity' using errcode = '23514';
            end if;
            perform (new_batch->>'expiry_date')::date;
          elsif source_batch <> new_batch then raise exception 'Unrelated batch changed' using errcode = '23514'; end if;
        end loop;
      end if;
      if op = 'import' then
        if doc->>'kind' = 'stockSnapshot' and exists(select 1 from pharmacy_private.entities where pharmacy_id = m.pharmacy_id and kind = 'document' and body->>'type' in ('sale','purchase')) then
          raise exception 'Opening snapshot cannot overwrite trading stock' using errcode = '23514';
        end if;
        if doc->>'kind' <> 'stockSnapshot' and coalesce(old->'batches', '[]') <> rec->'batches' then
          raise exception 'Catalog import cannot change stock' using errcode = '23514';
        end if;
      end if;
      if op in ('sale','purchase','return') then
        changed_count := changed_count + 1;
        if old is null then raise exception 'Existing product required' using errcode = '23514'; end if;
        if (old - 'batches' - 'version' - 'cost_minor' - 'cost_price' - 'updated_by' - 'updated_at') <> (rec - 'batches' - 'version' - 'cost_minor' - 'cost_price' - 'updated_by' - 'updated_at') then
          raise exception 'Stock command altered product metadata' using errcode = '23514';
        end if;
        rec := rec || jsonb_build_object('cost_minor', old->'cost_minor', 'cost_price', old->'cost_price');
        if op = 'return' and product_id <> return_product then raise exception 'Wrong return product' using errcode = '23514'; end if;
        if op in ('sale','purchase') then select value into l from jsonb_array_elements(doc->'lines') where value->>'product_id' = product_id; end if;
        if l is null then raise exception 'Stock change without invoice line' using errcode = '23514'; end if;
        if op <> 'purchase' and jsonb_array_length(old->'batches') <> jsonb_array_length(rec->'batches') then
          raise exception 'Unexpected batch change' using errcode = '23514';
        end if;
        if op = 'purchase' and jsonb_array_length(rec->'batches') <> jsonb_array_length(old->'batches') +
           (select count(*) from jsonb_array_elements(doc->'lines') where value->>'product_id' = product_id) then
          raise exception 'Received batch count mismatch' using errcode = '23514';
        end if;
        for source_batch in select value from jsonb_array_elements(old->'batches') loop
          select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id' = source_batch->>'id';
          if new_batch is null or (new_batch - 'quantity' - 'cost_minor') <> (source_batch - 'quantity' - 'cost_minor') then
            raise exception 'Batch metadata changed' using errcode = '23514';
          end if;
          expected := (source_batch->>'quantity')::bigint;
          if op = 'sale' then
            expected := expected - coalesce((select sum((allocation->>'quantity')::bigint)
              from jsonb_array_elements(doc->'lines') line, jsonb_array_elements(line->'allocations') allocation
              where line->>'product_id' = product_id and allocation->>'batch_id' = source_batch->>'id'), 0);
          elsif op = 'return' and not customer_return and source_batch->>'id' = l->>'batch_id' then
            expected := expected - qty;
          elsif op = 'return' and customer_return and (doc->>'saleable')::boolean then
            remaining := qty; base := returned;
            for a in select value from jsonb_array_elements(l->'allocations') loop
              idx := least(base, (a->>'quantity')::bigint); base := base - idx;
              refund := least(remaining, (a->>'quantity')::bigint - idx); remaining := remaining - refund;
              if a->>'batch_id' = source_batch->>'id' then
                if refund > 0 and (source_batch->>'expiry_date')::date < (p_command->>'at')::timestamptz::date then
                  raise exception 'Expired return must be quarantined' using errcode = '23514';
                end if;
                expected := expected + refund;
              end if;
            end loop;
          end if;
          if expected <> (new_batch->>'quantity')::bigint then raise exception 'Stock movement does not match document' using errcode = '23514'; end if;
        end loop;
        if op <> 'purchase' then
          rec := jsonb_set(rec, '{batches}', (select jsonb_agg((v - 'cost_minor') || jsonb_build_object('cost_minor',
            (select value->'cost_minor' from jsonb_array_elements(old->'batches') where value->>'id' = v->>'id')))
            from jsonb_array_elements(rec->'batches') v));
        end if;
        if op = 'purchase' then
          for l in select value from jsonb_array_elements(doc->'lines') where value->>'product_id' = product_id loop
            select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id' = l->>'batch_id';
            if new_batch is null or new_batch->>'cost_minor' is null or new_batch->>'purchase_id' <> cmd::text or
               new_batch->>'expiry_date' <> l->>'expiry_date' or new_batch->>'batch_number' <> l->>'batch_number' or
               (new_batch->>'quantity')::bigint <> (l->>'base_quantity')::bigint or
               abs((new_batch->>'cost_minor')::numeric - (l->>'net_minor')::numeric / (l->>'base_quantity')::numeric) > 0.000001 then
              raise exception 'Received batch mismatch' using errcode = '23514';
            end if;
          end loop;
        end if;
      end if;
      rec := rec || jsonb_build_object(
        'created_by', coalesce(nullif(old->>'created_by', ''), nullif(rec->>'created_by', ''), v_actor_label),
        'updated_by', coalesce(nullif(rec->>'updated_by', ''), v_actor_label),
        'updated_at', now()
      );
    elsif ch->>'kind' = 'document' then
      if old is not null then raise exception 'Posted documents are immutable' using errcode = '23514'; end if;
      if op = 'import' then
        if rec->>'type' not in ('opening_balance','historical_archive') then raise exception 'Invalid legacy record' using errcode = '23514'; end if;
      elsif op not in ('sale','purchase','return','payment','reconciliation','verify_batch','adjustment','stock_receipt') or rec <> doc then
        raise exception 'Unexpected posted document' using errcode = '23514';
      end if;
      rec := rec || jsonb_build_object(
        'actor_id', m.user_id,
        'device_id', d.id,
        'created_by', coalesce(nullif(rec->>'created_by', ''), v_actor_label),
        'updated_by', coalesce(nullif(rec->>'updated_by', ''), v_actor_label),
        'updated_at', now()
      );
      if op = 'sale' then
        rec := jsonb_set(rec, '{lines}', (select jsonb_agg(line || jsonb_build_object('allocations',
          coalesce((select jsonb_agg(allocation || jsonb_build_object('cost_minor',
            (select batch->'cost_minor' from pharmacy_private.entities ep,
              jsonb_array_elements(ep.body->'batches') batch
              where ep.pharmacy_id = m.pharmacy_id and ep.id = line->>'product_id' and batch->>'id' = allocation->>'batch_id')))
           from jsonb_array_elements(line->'allocations') allocation), '[]'::jsonb))) from jsonb_array_elements(rec->'lines') line));
      end if;
    elsif ch->>'kind' = 'attachment' then
      if op <> 'attachment' or old is not null or rec ? 'bytes' or
         coalesce(rec->>'sha256', '') !~ '^[0-9a-f]{64}$' or pharmacy_private.nonnegative(rec->'size') > 10485760 or
         rec->>'storage_path' <> m.pharmacy_id::text || '/' || m.user_id::text || '/' || product_id or
         not exists(select 1 from storage.objects where bucket_id = 'pharmacy_documents' and name = rec->>'storage_path') then
        raise exception 'Upload the private attachment before committing metadata' using errcode = '23514';
      end if;
    elsif (ch->>'kind' = 'supplier' and op not in ('supplier','import')) or
          (ch->>'kind' = 'customer' and op <> 'import') or
          (ch->>'kind' = 'draft' and op <> 'draft') or
          (ch->>'kind' = 'mirror' and op <> 'mirror') then
      raise exception 'Unexpected record change' using errcode = '23514';
    end if;

    if ch->>'kind' = 'mirror' and m.role = 'staff' and not exists(
      select 1 from pharmacy_private.entities
      where pharmacy_id = m.pharmacy_id and id = rec->>'document_id' and kind = 'document' and body->>'actor_id' = m.user_id::text
    ) then
      raise exception 'Cannot mirror another staff account document' using errcode = '42501';
    end if;

    insert into pharmacy_private.entities(pharmacy_id, id, kind, version, body)
    values(m.pharmacy_id, product_id, ch->>'kind', (rec->>'version')::integer, rec)
    on conflict(pharmacy_id, id) do update set
      body = excluded.body,
      version = excluded.version,
      change_seq = nextval('pharmacy_private.entity_changes');

    perform pharmacy_private.sync_projection(m.pharmacy_id, ch->>'kind', rec, v_actor_label);
  end loop;

  if op in ('sale','purchase') and changed_count <> (select count(distinct value->>'product_id') from jsonb_array_elements(doc->'lines') where value->'manual' is distinct from 'true'::jsonb) then
    raise exception 'Missing stock effects' using errcode = '23514';
  end if;
  if op = 'return' and changed_count <> (case when not customer_return or (doc->>'saleable')::boolean then 1 else 0 end) then
    raise exception 'Missing return stock effects' using errcode = '23514';
  end if;
  if op in ('adjustment','verify_batch','stock_receipt') and changed_count <> 1 then
    raise exception 'Missing batch effects' using errcode = '23514';
  end if;
  if op in ('sale','purchase','return','payment','reconciliation','verify_batch','adjustment','stock_receipt') and not (cmd::text = any(change_ids)) then
    raise exception 'Missing posted document' using errcode = '23514';
  end if;

  insert into pharmacy_private.commands values(m.pharmacy_id, cmd, m.user_id, d.id, op, p_command, now());
  return jsonb_build_object('id', cmd, 'duplicate', false);
end $$;

commit;
