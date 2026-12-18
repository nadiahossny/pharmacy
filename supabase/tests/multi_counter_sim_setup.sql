create schema pharmacy_private;
create table pharmacy_private.entities(pharmacy_id uuid, id text, kind text, body jsonb, version int, primary key(pharmacy_id,id,kind));
create table pharmacy_private.devices(id uuid primary key, pharmacy_id uuid, active boolean default true, counter boolean default false, pending_count int default 0, last_seen timestamptz, counter_opt_out boolean default false);
create table pharmacy_private.pharmacy_settings(pharmacy_id uuid primary key, max_counters int);
create or replace function pharmacy_private.counter_limit(p_pharmacy uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select max_counters from pharmacy_private.pharmacy_settings where pharmacy_id = p_pharmacy),
    3
  )
$$;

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
