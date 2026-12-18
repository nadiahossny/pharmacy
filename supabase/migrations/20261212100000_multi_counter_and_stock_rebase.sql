-- ============================================================================
-- Migration: 20261212100000_multi_counter_and_stock_rebase.sql
--
-- Why (owner decision, 2026-12-12): the pharmacy runs two cashier PCs at the
-- same time. Until now only ONE device per pharmacy could be "the counter"
-- (unique index one_pharmacy_counter + handover codes), so every other device
-- was review-only and could not sell, receive stock or import PharmaFly files.
--
-- What changes:
--   1. Several devices can be counters at once (default up to 3 per pharmacy,
--      editable in pharmacy_private.pharmacy_settings.max_counters).
--   2. A signed-in device takes a free counter slot automatically, so the
--      first owner device on a fresh setup is a counter with no extra steps.
--      A device that was deliberately "released" stays review-only until it
--      is activated again. A slot held by a device unseen for 3 days with
--      nothing waiting to upload (a wiped/reinstalled PC) is freed when a new
--      device needs it.
--   3. Stock stays correct when two counters change the same product:
--      pharmacy_private.apply() now rebases a stale stock command onto the
--      server's current stock (server-side deltas) instead of rejecting it with
--      "Version conflict". A sale that finds less stock than it expected is
--      still recorded (the goods already left the shelf); the missing part is
--      marked stock_override on the 'unrecorded-stock' virtual batch, exactly
--      like the cashier "sell anyway" button, so the owner can review it.
--      The original validator is kept unchanged as pharmacy_private.apply_core.
--   4. Re-applies the supplier-offers extension to the validator, which
--      20261212000000 dropped when it replaced apply() wholesale.
--
-- Safe to run more than once.
-- ============================================================================
begin;

-- 1. Settings: how many devices may be counters at once -----------------------
create table if not exists pharmacy_private.pharmacy_settings (
  pharmacy_id uuid primary key,
  max_counters integer not null default 3 check (max_counters between 1 and 20)
);
alter table pharmacy_private.pharmacy_settings enable row level security;
revoke all on pharmacy_private.pharmacy_settings from public, anon, authenticated;

create or replace function pharmacy_private.counter_limit(p_pharmacy uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select max_counters from pharmacy_private.pharmacy_settings where pharmacy_id = p_pharmacy),
    3
  )
$$;

alter table pharmacy_private.devices
  add column if not exists counter_opt_out boolean not null default false;

-- 2. Allow more than one active counter per pharmacy --------------------------
drop index if exists pharmacy_private.one_pharmacy_counter;

-- Caller must hold the pharmacy advisory lock.
create or replace function pharmacy_private.take_counter_slot(p_pharmacy uuid, p_device uuid)
returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_used integer;
  v_limit integer := pharmacy_private.counter_limit(p_pharmacy);
begin
  if exists(select 1 from pharmacy_private.devices
            where id = p_device and pharmacy_id = p_pharmacy and active and counter) then
    return true;
  end if;
  select count(*) into v_used from pharmacy_private.devices
  where pharmacy_id = p_pharmacy and counter and active;
  if v_used >= v_limit then
    -- Free slots held by devices that vanished (wiped or reinstalled PCs):
    -- unseen for 3 days and nothing pending. The offline window is 24 hours,
    -- so such a device cannot still be selling.
    update pharmacy_private.devices
    set counter = false
    where pharmacy_id = p_pharmacy and counter and active and id <> p_device
      and pending_count = 0
      and coalesce(last_seen, '-infinity'::timestamptz) < now() - interval '3 days';
    select count(*) into v_used from pharmacy_private.devices
    where pharmacy_id = p_pharmacy and counter and active;
  end if;
  if v_used >= v_limit then
    return false;
  end if;
  update pharmacy_private.devices
  set counter = true, counter_opt_out = false
  where id = p_device and pharmacy_id = p_pharmacy and active;
  return found;
end $$;

-- 3. access(): auto-takes a counter slot; aggregates work with many counters --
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

  if not d.counter and not d.counter_opt_out then
    perform pharmacy_private.take_counter_slot(m.pharmacy_id, p_device);
    select * into d from pharmacy_private.devices where id = p_device;
  end if;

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
      select max(last_seen) from pharmacy_private.devices
      where pharmacy_id = m.pharmacy_id and counter and active
    ),
    'counter_pending', (
      select coalesce(sum(pending_count), 0) from pharmacy_private.devices
      where pharmacy_id = m.pharmacy_id and counter and active
    ),
    'counters', (
      select count(*) from pharmacy_private.devices
      where pharmacy_id = m.pharmacy_id and counter and active
    ),
    'max_counters', pharmacy_private.counter_limit(m.pharmacy_id)
  );
end $$;

-- 4. Release / activate a counter by hand -------------------------------------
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

  if not d.counter or d.pending_count <> 0 then
    raise exception 'Synchronize the active counter first' using errcode = '23514';
  end if;

  insert into pharmacy_private.counter_transfers(pharmacy_id, from_device)
  values (m.pharmacy_id, p_device)
  returning id into ticket;

  -- counter_opt_out keeps access() from taking the slot back on the next sync.
  update pharmacy_private.devices set counter = false, counter_opt_out = true where id = p_device;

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
  if d.pending_count <> 0 then
    raise exception 'Resolve this device pending commands first' using errcode = '23514';
  end if;

  -- A handover code is optional now; if one is given it is marked as used.
  if p_code is not null then
    select * into ticket
    from pharmacy_private.counter_transfers
    where id = p_code and pharmacy_id = m.pharmacy_id
    for update;
    if ticket.id is not null and ticket.claimed_by is null then
      update pharmacy_private.counter_transfers
      set claimed_by = p_device, claimed_at = now()
      where id = p_code;
    end if;
  end if;

  if not pharmacy_private.take_counter_slot(m.pharmacy_id, p_device) then
    raise exception 'All counter slots are in use' using errcode = '23514';
  end if;
  return pharmacy_private.access(p_device, p_secret);
end $$;

-- 5. Keep the existing validator as apply_core --------------------------------
do $$
begin
  if to_regprocedure('pharmacy_private.apply_core(jsonb)') is null then
    alter function pharmacy_private.apply(jsonb) rename to apply_core;
  end if;
end $$;

-- 5a. Re-apply the supplier-offers extension (lost in 20261212000000).
do $$
declare f text;
begin
  select pg_get_functiondef('pharmacy_private.apply_core(jsonb)'::regprocedure) into f;
  if position('supplier_offers' in f) > 0 then
    return;
  end if;
  f := replace(f, E'\r\n', E'\n');  -- the function may have been created from a Windows (CRLF) file
  f := replace(f,
    $old$'reconciliation','verify_batch','attachment','adjustment','stock_receipt'$old$,
    $new$'reconciliation','verify_batch','attachment','adjustment','stock_receipt','supplier_offers'$new$);
  f := replace(f,
    $old$if m.role <> 'owner' and op not in ('sale','return','payment','mirror') and not (op = 'draft' and v_shortage_only) then$old$,
    $new$if m.role <> 'owner' and op not in ('sale','return','payment','mirror','supplier_offers') and not (op = 'draft' and v_shortage_only) then$new$);
  f := replace(f,
    $old$('product','document','supplier','customer','draft','mirror','attachment')$old$,
    $new$('product','document','supplier','customer','draft','mirror','attachment','supplier_offer')$new$);
  f := replace(f,
    $old$    if ch->>'kind' = 'product' then
      if jsonb_typeof(rec->'batches')$old$,
    $new$    if ch->>'kind' = 'supplier_offer' then
      if op <> 'supplier_offers' or nullif(rec->>'batch_id','') is null or nullif(trim(rec->>'drug_name'),'') is null or nullif(trim(rec->>'normalized_name'),'') is null then raise exception 'Invalid supplier offer' using errcode = '23514'; end if;
      if nullif(rec->>'discount_percentage','') is not null and ((rec->>'discount_percentage')::numeric < 0 or (rec->>'discount_percentage')::numeric > 100) then raise exception 'Invalid offer discount' using errcode = '23514'; end if;
      if nullif(rec->>'net_price','') is not null and (rec->>'net_price')::numeric < 0 then raise exception 'Invalid offer net price' using errcode = '23514'; end if;
      if nullif(rec->>'public_price','') is not null and (rec->>'public_price')::numeric < 0 then raise exception 'Invalid offer public price' using errcode = '23514'; end if;
      if nullif(rec->>'confidence','') is not null and ((rec->>'confidence')::numeric < 0 or (rec->>'confidence')::numeric > 1) then raise exception 'Invalid offer confidence' using errcode = '23514'; end if;
    elsif ch->>'kind' = 'product' then
      if jsonb_typeof(rec->'batches')$new$);
  f := replace(f,
    $old$  for ch in select value from jsonb_array_elements(p_command->'changes') loop
    rec := ch->'record'; product_id := rec->>'id';$old$,
    $new$  if op = 'supplier_offers' and (jsonb_array_length(p_command->'changes') > 2000 or exists(select 1 from jsonb_array_elements(p_command->'changes') c where c->>'kind' <> 'supplier_offer')) then raise exception 'Supplier offer batch must contain at most 2,000 supplier_offer records' using errcode = '23514'; end if;
  for ch in select value from jsonb_array_elements(p_command->'changes') loop
    rec := ch->'record'; product_id := rec->>'id';$new$);
  if position('supplier_offers' in f) = 0 or position('Invalid supplier offer' in f) = 0 then
    raise notice 'Supplier offers extension not re-applied: validator text did not match';
    return;
  end if;
  execute f;
end $$;

revoke all on function pharmacy_private.apply_core(jsonb) from public, anon, authenticated;

-- 6. Server-side stock deltas -------------------------------------------------
-- Rewrites the product changes of a stock command whose before_version is
-- behind the server (another counter changed the product meanwhile) so that
-- the command's own effect is applied on top of the current stock. Returns
-- the command unchanged when nothing is stale or the case is not handled;
-- apply_core then validates it exactly as before.
create or replace function pharmacy_private.rebase_stock_command(p_pharmacy uuid, p_command jsonb)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_op text := p_command->>'operation';
  v_cmd text := p_command->>'id';
  v_doc jsonb := p_command->'document';
  v_changes jsonb := p_command->'changes';
  v_out jsonb := '[]'::jsonb;
  v_rebased boolean := false;
  v_doc_changed boolean := false;
  v_day date;
  ch jsonb; rec jsonb; cur jsonb; bv integer; pid text;
  new_lines jsonb; line jsonb; allocs jsonb; a jsonb; batch jsonb;
  left_qty jsonb; new_batches jsonb; delta jsonb;
  want bigint; take bigint; avail bigint; short bigint;
  original jsonb; ol jsonb; qty bigint; returned bigint; base bigint;
  remaining bigint; used bigint; refund bigint;
  i integer; j integer;
begin
  if v_op is null or v_op not in ('sale','purchase','return','stock_receipt','catalog')
     or jsonb_typeof(v_changes) is distinct from 'array'
     or jsonb_typeof(v_doc) is distinct from 'object' then
    return p_command;
  end if;
  v_day := (p_command->>'at')::timestamptz::date;

  for i in 0 .. jsonb_array_length(v_changes) - 1 loop
    ch := v_changes->i;
    rec := ch->'record';
    pid := rec->>'id';
    if ch->>'kind' is distinct from 'product' or pid is null then
      v_out := v_out || jsonb_build_array(ch);
      continue;
    end if;
    select body, version into cur, bv
    from pharmacy_private.entities
    where pharmacy_id = p_pharmacy and id = pid and kind = 'product';
    if cur is null or ch->>'before_version' is null or bv = (ch->>'before_version')::integer then
      v_out := v_out || jsonb_build_array(ch);
      continue;
    end if;
    new_batches := null;

    if v_op = 'catalog' then
      -- Name/price edit made while another counter sold: keep the edit, keep the server's stock.
      v_out := v_out || jsonb_build_array(ch || jsonb_build_object(
        'before_version', bv,
        'record', rec || jsonb_build_object('batches', coalesce(cur->'batches', '[]'::jsonb), 'version', bv + 1)
      ));
      v_rebased := true;
      continue;

    elsif v_op = 'sale' then
      left_qty := coalesce((
        select jsonb_object_agg(b->>'id', coalesce((b->>'quantity')::bigint, 0))
        from jsonb_array_elements(coalesce(cur->'batches', '[]'::jsonb)) b
      ), '{}'::jsonb);
      new_lines := '[]'::jsonb;
      for j in 0 .. jsonb_array_length(v_doc->'lines') - 1 loop
        line := v_doc->'lines'->j;
        if line->>'product_id' is distinct from pid or line->'manual' = 'true'::jsonb then
          new_lines := new_lines || jsonb_build_array(line);
          continue;
        end if;
        allocs := '[]'::jsonb;
        short := 0;
        for a in select value from jsonb_array_elements(coalesce(line->'allocations', '[]'::jsonb)) loop
          want := (a->>'quantity')::bigint;
          if a->>'batch_id' = 'unrecorded-stock' then
            short := short + want;
            continue;
          end if;
          select value into batch
          from jsonb_array_elements(coalesce(cur->'batches', '[]'::jsonb))
          where value->>'id' = a->>'batch_id';
          take := 0;
          if batch is not null and (batch->>'expiry_date' is null or (batch->>'expiry_date')::date >= v_day) then
            avail := greatest(coalesce((left_qty->>(a->>'batch_id'))::bigint, 0), 0);
            take := least(want, avail);
          end if;
          if take > 0 then
            left_qty := jsonb_set(left_qty, array[a->>'batch_id'], to_jsonb(avail - take));
            allocs := allocs || jsonb_build_array(
              a || jsonb_build_object('quantity', take, 'expiry_date', batch->'expiry_date'));
          end if;
          short := short + (want - take);
        end loop;
        if short > 0 then
          allocs := allocs || jsonb_build_array(jsonb_build_object(
            'batch_id', 'unrecorded-stock', 'quantity', short, 'expiry_date', null, 'cost_minor', null));
          line := line || jsonb_build_object('stock_override', true);
        end if;
        new_lines := new_lines || jsonb_build_array(jsonb_set(line, '{allocations}', allocs));
      end loop;
      v_doc := jsonb_set(v_doc, '{lines}', new_lines);
      v_doc_changed := true;
      new_batches := coalesce((
        select jsonb_agg(b || jsonb_build_object('quantity', (left_qty->>(b->>'id'))::bigint) order by ord)
        from jsonb_array_elements(coalesce(cur->'batches', '[]'::jsonb)) with ordinality t(b, ord)
      ), '[]'::jsonb);

    elsif v_op = 'purchase' then
      new_batches := coalesce(cur->'batches', '[]'::jsonb) || coalesce((
        select jsonb_agg(b order by ord)
        from jsonb_array_elements(rec->'batches') with ordinality t(b, ord)
        where b->>'purchase_id' = v_cmd
          and not exists(select 1 from jsonb_array_elements(coalesce(cur->'batches', '[]'::jsonb)) c
                         where c->>'id' = b->>'id')
      ), '[]'::jsonb);

    elsif v_op = 'stock_receipt' then
      if jsonb_typeof(v_doc->'batch') = 'object' and not exists(
        select 1 from jsonb_array_elements(coalesce(cur->'batches', '[]'::jsonb)) c
        where c->>'id' = v_doc->>'batch_id'
      ) then
        new_batches := coalesce(cur->'batches', '[]'::jsonb) || jsonb_build_array(v_doc->'batch');
      end if;

    elsif v_op = 'return' then
      select body into original
      from pharmacy_private.entities
      where pharmacy_id = p_pharmacy and id = v_doc->>'original_id' and kind = 'document';
      ol := original->'lines'->((v_doc->>'line_index')::integer);
      qty := (v_doc->>'quantity')::bigint;
      delta := null;
      if ol is not null and original->>'type' = 'purchase' then
        delta := jsonb_build_object(ol->>'batch_id', -qty);
      elsif ol is not null and original->>'type' = 'sale' and v_doc->'saleable' = 'true'::jsonb then
        select coalesce(sum((body->>'quantity')::bigint), 0) into returned
        from pharmacy_private.entities
        where pharmacy_id = p_pharmacy and kind = 'document'
          and body->>'original_id' = v_doc->>'original_id'
          and body->>'line_index' = v_doc->>'line_index';
        delta := '{}'::jsonb;
        remaining := qty;
        base := returned;
        for a in select value from jsonb_array_elements(coalesce(ol->'allocations', '[]'::jsonb)) loop
          used := least(base, (a->>'quantity')::bigint);
          base := base - used;
          refund := least(remaining, (a->>'quantity')::bigint - used);
          remaining := remaining - refund;
          if refund > 0 and a->>'batch_id' <> 'unrecorded-stock' then
            delta := jsonb_set(delta, array[a->>'batch_id'],
              to_jsonb(coalesce((delta->>(a->>'batch_id'))::bigint, 0) + refund));
          end if;
        end loop;
      end if;
      if delta is not null and not exists(
        select 1 from jsonb_object_keys(delta) k
        where not exists(select 1 from jsonb_array_elements(coalesce(cur->'batches', '[]'::jsonb)) c
                         where c->>'id' = k)
      ) then
        new_batches := coalesce((
          select jsonb_agg(b || jsonb_build_object('quantity',
                   (b->>'quantity')::bigint + coalesce((delta->>(b->>'id'))::bigint, 0)) order by ord)
          from jsonb_array_elements(coalesce(cur->'batches', '[]'::jsonb)) with ordinality t(b, ord)
        ), '[]'::jsonb);
        if exists(select 1 from jsonb_array_elements(new_batches) b where (b->>'quantity')::bigint < 0) then
          new_batches := null;
        end if;
      end if;
    end if;

    if new_batches is null then
      -- Not a case we can rebase safely: leave it for apply_core to judge.
      v_out := v_out || jsonb_build_array(ch);
      continue;
    end if;
    v_out := v_out || jsonb_build_array(ch || jsonb_build_object(
      'before_version', bv,
      'record', cur || jsonb_build_object(
        'batches', new_batches,
        'version', bv + 1,
        'updated_by', rec->'updated_by',
        'updated_at', rec->'updated_at'
      )
    ));
    v_rebased := true;
  end loop;

  if not v_rebased then
    return p_command;
  end if;
  if v_doc_changed then
    -- The posted document travels twice (as `document` and as a change); keep both identical.
    v_out := (
      select jsonb_agg(case
        when c->>'kind' = 'document' and c->'record'->>'id' = v_cmd
          then c || jsonb_build_object('record', v_doc)
        else c end order by ord)
      from jsonb_array_elements(v_out) with ordinality t(c, ord)
    );
    p_command := jsonb_set(p_command, '{document}', v_doc);
  end if;
  return jsonb_set(p_command, '{changes}', v_out);
end $$;

revoke all on function pharmacy_private.rebase_stock_command(uuid, jsonb) from public, anon, authenticated;
revoke all on function pharmacy_private.take_counter_slot(uuid, uuid) from public, anon, authenticated;
revoke all on function pharmacy_private.counter_limit(uuid) from public, anon, authenticated;

-- 7. New apply(): idempotency check, rebase, then the unchanged validator -----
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

  -- A retried command is recognised by its original (client) content even if
  -- the stored copy was rebased.
  select request into v_prior from pharmacy_private.commands
  where pharmacy_id = m.pharmacy_id and id = v_cmd;
  if v_prior is not null then
    if v_prior = p_command or v_prior->'client_command' = p_command then
      return jsonb_build_object('id', v_cmd, 'duplicate', true);
    end if;
    raise exception 'Command ID reused with different content' using errcode = '23514';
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
