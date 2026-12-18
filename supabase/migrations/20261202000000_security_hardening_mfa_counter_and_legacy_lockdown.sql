-- ============================================================================
-- Migration: 20261202000000_security_hardening_mfa_counter_and_legacy_lockdown.sql
-- Security Hardening:
--   1. Enforce owner AAL2 (TOTP MFA) unconditionally in pharmacy_private.member
--   2. Restore single active counter constraint and controlled handover RPCs
--   3. Harden apply(), usage(), report RPCs, and staff management RPCs
--   4. Lock down legacy patient-ordering tables, realtime publication, and
--      the prescriptions storage bucket
-- ============================================================================

-- 1. Unconditional owner MFA (aal2) enforcement across all RPCs
create or replace function pharmacy_private.member(require_mfa boolean default true)
returns pharmacy_private.members
language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  select * into m from pharmacy_private.members where user_id = auth.uid() and active;
  if m.user_id is null then
    raise exception 'Active staff membership required' using errcode = '42501';
  end if;
  if m.role = 'owner' and coalesce(auth.jwt()->>'aal', '') <> 'aal2' then
    raise exception 'Owner authenticator verification required' using errcode = '42501';
  end if;
  return m;
end $$;

-- 2. Normalize active counter devices & restore single-counter unique partial index
do $$
begin
  if exists (
    select 1
    from pharmacy_private.devices
    where counter and active and pending_count > 0
    group by pharmacy_id
    having count(*) > 1
  ) then
    raise exception 'Cannot enforce single counter while multiple active counters have pending_count > 0. Synchronize all devices before applying this migration.'
      using errcode = '23514';
  end if;
end $$;

with ranked as (
  select id, row_number() over (
    partition by pharmacy_id
    order by
      case when pending_count > 0 then 0 else 1 end asc,
      coalesce(last_seen, '-infinity'::timestamptz) desc,
      id desc
  ) as rn
  from pharmacy_private.devices
  where counter and active
)
update pharmacy_private.devices d
set counter = false
from ranked r
where d.id = r.id and r.rn > 1;

create unique index if not exists one_pharmacy_counter
  on pharmacy_private.devices(pharmacy_id)
  where counter and active;

-- 3. Hardened access RPC: registers non-counter devices (counter = false),
--    never re-activates revoked devices, and returns server-authoritative counter status
create or replace function pharmacy_private.access(
  p_device uuid,
  p_secret text,
  p_pending integer default null
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m pharmacy_private.members;
  d pharmacy_private.devices;
  v_email text;
begin
  m := pharmacy_private.member(true);
  if p_secret is null or length(p_secret) < 40 then
    raise exception 'Device proof required' using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text, 0));

  insert into pharmacy_private.devices(id, pharmacy_id, secret_hash, counter, active)
  values (p_device, m.pharmacy_id, sha256(convert_to(p_secret, 'UTF8')), false, true)
  on conflict(id) do nothing;

  select * into d
  from pharmacy_private.devices
  where id = p_device and pharmacy_id = m.pharmacy_id and active
  for update;

  if d.id is null or d.secret_hash <> sha256(convert_to(p_secret, 'UTF8')) then
    raise exception 'Device is revoked or proof is invalid' using errcode = '42501';
  end if;

  update pharmacy_private.devices
  set last_seen = now(),
      pending_count = case
        when p_pending is null or not counter then pending_count
        else greatest(p_pending, 0)
      end
  where id = p_device
  returning * into d;

  v_email := coalesce(nullif(m.email, ''), nullif(auth.jwt()->>'email', ''), '');
  if coalesce(m.email, '') = '' and v_email <> '' then
    update pharmacy_private.members set email = v_email, updated_at = now() where user_id = m.user_id;
  end if;

  return jsonb_build_object(
    'user_id', m.user_id,
    'pharmacy_id', m.pharmacy_id,
    'role', m.role,
    'email', v_email,
    'display_name', coalesce(nullif(m.display_name, ''), v_email),
    'counter', d.counter,
    'counter_last_seen', (
      select last_seen from pharmacy_private.devices
      where pharmacy_id = m.pharmacy_id and counter and active
    ),
    'counter_pending', (
      select pending_count from pharmacy_private.devices
      where pharmacy_id = m.pharmacy_id and counter and active
    )
  );
end $$;

-- 4. Restore single-writer counter handover RPCs
create or replace function pharmacy_private.release_counter(
  p_device uuid,
  p_secret text
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m pharmacy_private.members;
  d pharmacy_private.devices;
  ticket uuid;
begin
  m := pharmacy_private.member(true);
  if m.role <> 'owner' then
    raise exception 'Pharmacy account required' using errcode = '42501';
  end if;
  perform pharmacy_private.access(p_device, p_secret);
  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text, 0));

  select * into d
  from pharmacy_private.devices
  where id = p_device and pharmacy_id = m.pharmacy_id and active
  for update;

  -- pending_count = 0 is a cooperative guardrail (the server cannot inspect an
  -- offline client's local SQLite outbox); once counter = false commits below,
  -- pharmacy_apply rejects any subsequent physical command from this device (42501).
  if not d.counter or d.pending_count <> 0 then
    raise exception 'Synchronize the active counter first' using errcode = '23514';
  end if;

  update pharmacy_private.counter_transfers
  set expires_at = now()
  where pharmacy_id = m.pharmacy_id and claimed_by is null;

  insert into pharmacy_private.counter_transfers(pharmacy_id, from_device)
  values (m.pharmacy_id, p_device)
  returning id into ticket;

  update pharmacy_private.devices set counter = false where id = p_device;

  return jsonb_build_object('code', ticket, 'expires_in_minutes', 10);
end $$;

create or replace function pharmacy_private.claim_counter(
  p_device uuid,
  p_secret text,
  p_code uuid default null
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m pharmacy_private.members;
  d pharmacy_private.devices;
  ticket pharmacy_private.counter_transfers;
begin
  m := pharmacy_private.member(true);
  if m.role <> 'owner' then
    raise exception 'Pharmacy account required' using errcode = '42501';
  end if;
  perform pharmacy_private.access(p_device, p_secret);
  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text, 0));

  select * into d
  from pharmacy_private.devices
  where id = p_device and pharmacy_id = m.pharmacy_id and active
  for update;

  if d.counter then
    return pharmacy_private.access(p_device, p_secret);
  end if;

  if exists(
    select 1 from pharmacy_private.devices
    where pharmacy_id = m.pharmacy_id and counter and active
  ) then
    raise exception 'Release the other counter before switching apps' using errcode = '23514';
  end if;

  if d.pending_count <> 0 then
    raise exception 'Resolve this device pending commands first' using errcode = '23514';
  end if;

  if p_code is not null then
    select * into ticket
    from pharmacy_private.counter_transfers
    where id = p_code and pharmacy_id = m.pharmacy_id
    for update;

    if ticket.id is null or ticket.claimed_by is not null or ticket.expires_at < now() then
      raise exception 'Handover code is expired or already used' using errcode = '23514';
    end if;

    update pharmacy_private.counter_transfers
    set claimed_by = p_device, claimed_at = now()
    where id = p_code;
  elsif exists(
    select 1 from pharmacy_private.counter_transfers
    where pharmacy_id = m.pharmacy_id and claimed_by is null and expires_at > now()
  ) then
    raise exception 'Enter the handover code from the previous app' using errcode = '23514';
  end if;

  update pharmacy_private.devices set counter = true where id = p_device;
  return pharmacy_private.access(p_device, p_secret);
end $$;

-- 5. Hardened apply() RPC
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
  if op is null or op not in ('catalog','supplier','draft','sale','purchase','return','payment','import','pharmafly_import','mirror','reconciliation','verify_batch','attachment','adjustment','stock_receipt') then
    raise exception 'Unsupported command' using errcode = '23514';
  end if;
  if op in ('sale','purchase','return','payment','import','pharmafly_import','mirror','reconciliation','verify_batch','adjustment','stock_receipt') and not d.counter then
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
        -- Merge existing aliases when upserting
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
          select value into source_batch from jsonb_array_elements(old->'batches') where value->>'id' = a->>'batch_id';
          if source_batch is null or source_batch->>'expiry_date' is null or
             (source_batch->>'expiry_date')::date < (p_command->>'at')::timestamptz::date or
             source_batch->>'expiry_date' <> a->>'expiry_date' then
            raise exception 'Expired or unverified dispensing batch' using errcode = '23514';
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

-- 6. Hardened usage() RPC scoped to the caller's pharmacy
create or replace function pharmacy_private.usage(p_device uuid, p_secret text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m pharmacy_private.members;
  storage_bytes bigint;
begin
  m := pharmacy_private.member(true);
  perform pharmacy_private.access(p_device, p_secret);
  if m.role <> 'owner' then
    raise exception 'Owner permission required' using errcode = '42501';
  end if;
  select coalesce(sum((metadata->>'size')::bigint), 0) into storage_bytes
  from storage.objects
  where bucket_id = 'pharmacy_documents'
    and split_part(name, '/', 1) = m.pharmacy_id::text;
  return jsonb_build_object(
    'database_bytes', pg_database_size(current_database()),
    'storage_bytes', storage_bytes,
    'database_budget_bytes', 524288000,
    'storage_budget_bytes', 1073741824,
    'at', now()
  );
end $$;

-- 7. Enforce owner MFA (member(true)) across all report & staff management RPCs
drop function if exists public.pharmacy_report_shortages();
create or replace function public.pharmacy_report_shortages()
returns table(
  code text,
  name text,
  required_qty numeric,
  flag_t text,
  price numeric,
  available numeric,
  average numeric,
  vendor text,
  notes text,
  flag_n text,
  last_purchase_supplier text,
  last_purchase_discount_pct numeric
)
language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  m := pharmacy_private.member(true);
  return query
  with last_p as (
    select distinct on (l->>'product_id')
      l->>'product_id' as item_id,
      p.supplier_name,
      coalesce(nullif(l->>'discount_pct', '')::numeric, 0) as disc_pct
    from pharmacy_private.pharmafly_purchases p,
      jsonb_array_elements(p.lines) l
    where p.pharmacy_id = m.pharmacy_id
    order by l->>'product_id', p.invoice_date desc nulls last, p.updated_at desc
  )
  select
    i.code,
    i.name,
    greatest(0, ceil((i.min_stock_alert * 2)::numeric / greatest(i.units_per_pack, 1)) - (i.current_packs::numeric + i.current_units::numeric / greatest(i.units_per_pack, 1))) as required_qty,
    i.flag_t,
    i.sales_price as price,
    round((i.current_packs::numeric + i.current_units::numeric / greatest(i.units_per_pack, 1))::numeric, 2) as available,
    round((i.min_stock_alert::numeric * 2 / greatest(i.units_per_pack, 1))::numeric, 2) as average,
    i.primary_vendor as vendor,
    i.notes,
    i.flag_n,
    coalesce(lp.supplier_name, i.last_supplier, '') as last_purchase_supplier,
    case when m.role = 'owner' then coalesce(lp.disc_pct, i.discount_pct, 0) else null end as last_purchase_discount_pct
  from pharmacy_private.pharmafly_items i
  left join last_p lp on lp.item_id = i.id
  where i.pharmacy_id = m.pharmacy_id
    and (i.current_packs * i.units_per_pack + i.current_units) <= i.min_stock_alert
  order by available asc, i.name asc;
end $$;

drop function if exists public.pharmacy_report_stagnant_90d();
create or replace function public.pharmacy_report_stagnant_90d()
returns table(
  code text,
  name text,
  sales_price numeric,
  qnt numeric,
  stock_value numeric,
  vendor text,
  category text
)
language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  m := pharmacy_private.member(true);
  if m.role <> 'owner' then
    raise exception 'Owner permission required' using errcode = '42501';
  end if;
  return query
  with recent_sold as (
    select distinct coalesce(l->>'product_id', l->>'code', '') as item_ref
    from pharmacy_private.pharmafly_sales s,
      jsonb_array_elements(s.lines) l
    where s.pharmacy_id = m.pharmacy_id
      and s.sale_date >= (current_date - interval '90 days')
  )
  select
    i.code,
    i.name,
    i.sales_price,
    round((i.current_packs::numeric + i.current_units::numeric / greatest(i.units_per_pack, 1))::numeric, 2) as qnt,
    round((i.sales_price * (i.current_packs::numeric + i.current_units::numeric / greatest(i.units_per_pack, 1)))::numeric, 2) as stock_value,
    i.primary_vendor as vendor,
    i.category
  from pharmacy_private.pharmafly_items i
  where i.pharmacy_id = m.pharmacy_id
    and (i.current_packs * i.units_per_pack + i.current_units) > 0
    and not exists (
      select 1 from recent_sold rs
      where rs.item_ref = i.id or rs.item_ref = i.code
    )
  order by stock_value desc, i.name asc;
end $$;

revoke all on function
  public.pharmacy_report_shortages(),
  public.pharmacy_report_stagnant_90d()
from public, anon;

grant execute on function
  public.pharmacy_report_shortages(),
  public.pharmacy_report_stagnant_90d()
to authenticated;

create or replace function public.pharmacy_report_expiry_grouped()
returns table(
  expiry_month text,
  batch_count bigint,
  total_packs bigint,
  total_units bigint,
  total_sales_value numeric,
  total_cost_value numeric
)
language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  m := pharmacy_private.member(true);
  return query
  select
    coalesce(nullif(b.actual_expiry, ''), 'Unknown') as expiry_month,
    count(*)::bigint as batch_count,
    coalesce(sum(b.packs), 0)::bigint as total_packs,
    coalesce(sum(b.units), 0)::bigint as total_units,
    coalesce(sum(b.sales_value), 0) as total_sales_value,
    case when m.role = 'owner' then coalesce(sum(b.cost_value), 0) else null end as total_cost_value
  from pharmacy_private.pharmafly_batches b
  where b.pharmacy_id = m.pharmacy_id
    and b.base_quantity > 0
  group by coalesce(nullif(b.actual_expiry, ''), 'Unknown')
  order by expiry_month asc;
end $$;

create or replace function public.pharmacy_list_members()
returns table(
  user_id uuid,
  email text,
  display_name text,
  role text,
  active boolean,
  created_at timestamptz
)
language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  m := pharmacy_private.member(true);
  if m.role <> 'owner' then
    raise exception 'Owner permission required' using errcode = '42501';
  end if;
  return query
  select
    pm.user_id,
    coalesce(nullif(pm.email, ''), au.email, '') as email,
    coalesce(nullif(pm.display_name, ''), coalesce(au.email, '')) as display_name,
    pm.role,
    pm.active,
    pm.created_at
  from pharmacy_private.members pm
  left join auth.users au on au.id = pm.user_id
  where pm.pharmacy_id = m.pharmacy_id
  order by pm.role asc, pm.created_at asc;
end $$;

create or replace function public.pharmacy_upsert_member(
  p_email text,
  p_role text,
  p_active boolean default true,
  p_display_name text default null
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m pharmacy_private.members;
  v_target_uid uuid;
  v_email text;
  v_active_owners integer;
begin
  m := pharmacy_private.member(true);
  if m.role <> 'owner' then
    raise exception 'Owner permission required' using errcode = '42501';
  end if;

  v_email := lower(trim(coalesce(p_email, '')));
  if v_email = '' then
    raise exception 'Email address is required' using errcode = '23514';
  end if;
  if p_role not in ('owner', 'staff') then
    raise exception 'Role must be owner or staff' using errcode = '23514';
  end if;

  select id into v_target_uid from auth.users where lower(email) = v_email limit 1;
  if v_target_uid is null then
    raise exception 'User account not found in Supabase Auth. Create the user in Authentication first.' using errcode = '23514';
  end if;

  if exists(select 1 from pharmacy_private.members where user_id = v_target_uid and pharmacy_id <> m.pharmacy_id) then
    raise exception 'User already belongs to another pharmacy' using errcode = '42501';
  end if;

  if v_target_uid = m.user_id and (p_role <> 'owner' or not p_active) then
    select count(*) into v_active_owners
    from pharmacy_private.members
    where pharmacy_id = m.pharmacy_id and role = 'owner' and active and user_id <> v_target_uid;
    if v_active_owners = 0 then
      raise exception 'Cannot demote or deactivate the last active pharmacy manager' using errcode = '23514';
    end if;
  end if;

  insert into pharmacy_private.members(user_id, pharmacy_id, role, active, email, display_name, updated_at)
  values (v_target_uid, m.pharmacy_id, p_role, coalesce(p_active, true), v_email, nullif(trim(coalesce(p_display_name, '')), ''), now())
  on conflict (user_id) do update set
    role = excluded.role,
    active = excluded.active,
    email = excluded.email,
    display_name = coalesce(excluded.display_name, pharmacy_private.members.display_name),
    updated_at = now();

  return jsonb_build_object(
    'user_id', v_target_uid,
    'email', v_email,
    'role', p_role,
    'active', coalesce(p_active, true),
    'display_name', coalesce(nullif(trim(coalesce(p_display_name, '')), ''), v_email)
  );
end $$;

-- 8. Idempotent lockdown of legacy patient-ordering tables, realtime publication & prescriptions bucket
do $$ declare t text; p record;
begin
  foreach t in array array['orders','prescriptions','medicines','medicine_batches','medicine_substitutes','order_items','customers','suppliers'] loop
    if to_regclass('public.' || t) is not null then
      execute format('alter table public.%I enable row level security', t);
      execute format('revoke all on public.%I from public, anon, authenticated', t);
      for p in select policyname from pg_policies where schemaname = 'public' and tablename = t loop
        execute format('drop policy %I on public.%I', p.policyname, t);
      end loop;
      if exists(
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t
      ) then
        execute format('alter publication supabase_realtime drop table public.%I', t);
      end if;
    end if;
  end loop;
end $$;

update storage.buckets set public = false where id = 'prescriptions';
drop policy if exists "Public can upload prescription images" on storage.objects;
do $$ declare p record;
begin
  for p in
    select policyname from pg_policies
    where schemaname = 'storage' and tablename = 'objects'
      and (coalesce(qual, '') ilike '%prescriptions%' or coalesce(with_check, '') ilike '%prescriptions%')
  loop
    execute format('drop policy %I on storage.objects', p.policyname);
  end loop;
end $$;
