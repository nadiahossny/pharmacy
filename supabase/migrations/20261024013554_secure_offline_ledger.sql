-- Additive replacement ledger. Run only after inspecting the intended project.
-- The legacy customer website is deliberately disabled until its later release.
create schema if not exists pharmacy_private;
revoke all on schema pharmacy_private from public;
grant usage on schema pharmacy_private to authenticated;

create table pharmacy_private.members (
  user_id uuid primary key references auth.users(id),
  pharmacy_id uuid not null,
  role text not null check(role in ('owner','staff')),
  active boolean not null default true
);
create table pharmacy_private.devices (
  id uuid primary key, pharmacy_id uuid not null,
  secret_hash bytea not null,
  last_seen timestamptz,
  pending_count integer not null default 0,
  counter boolean not null default false, active boolean not null default true
);
create unique index one_pharmacy_counter on pharmacy_private.devices(pharmacy_id) where counter and active;
create sequence pharmacy_private.entity_changes;
create table pharmacy_private.entities (
  pharmacy_id uuid not null, id text not null, kind text not null,
  version integer not null check(version > 0), body jsonb not null,
  change_seq bigint not null default nextval('pharmacy_private.entity_changes'),
  primary key(pharmacy_id,id)
);
create index pharmacy_entity_delta on pharmacy_private.entities(pharmacy_id,change_seq);
create table pharmacy_private.commands (
  pharmacy_id uuid not null, id uuid not null, actor_id uuid not null,
  device_id uuid not null, operation text not null, request jsonb not null,
  received_at timestamptz not null default now(), primary key(pharmacy_id,id)
);
alter table pharmacy_private.members enable row level security;
alter table pharmacy_private.devices enable row level security;
alter table pharmacy_private.entities enable row level security;
alter table pharmacy_private.commands enable row level security;
revoke all on all tables in schema pharmacy_private from public, anon, authenticated;

create function pharmacy_private.member(require_mfa boolean default true)
returns pharmacy_private.members language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  select * into m from pharmacy_private.members where user_id=auth.uid() and active;
  if m.user_id is null then raise exception 'Active staff membership required' using errcode='42501'; end if;
  if require_mfa and m.role='owner' and coalesce(auth.jwt()->>'aal','') <> 'aal2' then
    raise exception 'Owner authenticator verification required' using errcode='42501';
  end if;
  return m;
end $$;

create function pharmacy_private.access(p_device uuid,p_secret text,p_pending integer default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members; d pharmacy_private.devices;
begin
  m := pharmacy_private.member(false);
  if p_secret is null or length(p_secret)<40 then raise exception 'Device proof required' using errcode='42501'; end if;
  insert into pharmacy_private.devices(id,pharmacy_id,secret_hash) values(p_device,m.pharmacy_id,sha256(convert_to(p_secret,'UTF8'))) on conflict do nothing;
  select * into d from pharmacy_private.devices where id=p_device and pharmacy_id=m.pharmacy_id and active;
  if d.id is null or d.secret_hash<>sha256(convert_to(p_secret,'UTF8')) then raise exception 'Device is revoked or proof is invalid' using errcode='42501'; end if;
  update pharmacy_private.devices set last_seen=now(),pending_count=case when p_pending is null then pending_count else greatest(p_pending,0) end where id=p_device;
  return jsonb_build_object('user_id',m.user_id,'pharmacy_id',m.pharmacy_id,'role',m.role,'counter',d.counter,
    'counter_last_seen',(select last_seen from pharmacy_private.devices where pharmacy_id=m.pharmacy_id and counter and active),
    'counter_pending',(select pending_count from pharmacy_private.devices where pharmacy_id=m.pharmacy_id and counter and active));
end $$;

create function pharmacy_private.snapshot(p_device uuid,p_secret text,p_after text,p_limit integer)
returns table(id text,kind text,body jsonb,cursor text) language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members;
begin
  m := pharmacy_private.member();
  perform pharmacy_private.access(p_device,p_secret);
  return query select e.id,e.kind,
    case when m.role='staff' and e.kind='product' then
      (e.body - 'cost_minor' - 'cost_price') || jsonb_build_object('batches',
        coalesce((select jsonb_agg(b-'cost_minor') from jsonb_array_elements(e.body->'batches') b),'[]'::jsonb))
      when m.role='staff' and e.kind='document' and e.body->>'type'='sale' then
        e.body||jsonb_build_object('lines',(select jsonb_agg(l||jsonb_build_object('allocations',
          (select jsonb_agg(a-'cost_minor') from jsonb_array_elements(l->'allocations') a))) from jsonb_array_elements(e.body->'lines') l))
      else e.body end,e.change_seq::text
  from pharmacy_private.entities e
  where e.pharmacy_id=m.pharmacy_id and e.change_seq>coalesce(nullif(p_after,''),'0')::bigint
    and (m.role='owner' or e.kind in ('product','customer') or
      (e.kind='document' and e.body->>'actor_id'=m.user_id::text and e.body->>'type' in ('sale','customer_return','customer_payment')))
  order by e.change_seq limit least(greatest(p_limit,1),200);
end $$;

-- Monetary values are integral piastres, quantities integral base units.
create function pharmacy_private.nonnegative(v jsonb) returns bigint
language plpgsql immutable set search_path='' as $$
declare n numeric;
begin
  if v is null or jsonb_typeof(v)<>'number' then raise exception 'Integer required' using errcode='23514'; end if;
  n := v::text::numeric;
  if n<0 or n<>trunc(n) or n>9007199254740991 then raise exception 'Invalid nonnegative integer' using errcode='23514'; end if;
  return n::bigint;
end $$;

create function pharmacy_private.apply(p_command jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  m pharmacy_private.members; d pharmacy_private.devices; prior_request jsonb;
  cmd uuid; op text; doc jsonb; ch jsonb; rec jsonb; old jsonb;
  original jsonb; l jsonb; b jsonb; a jsonb; source_batch jsonb; new_batch jsonb;
  total bigint:=0; discounts bigint:=0; line_net bigint; qty bigint; base bigint;
  returned bigint; refund bigint; remaining bigint; expected bigint;
  changed_count integer:=0; line_count integer:=0; idx integer; bv integer;
  product_id text; return_product text; customer_return boolean; change_ids text[]:='{}';
begin
  m:=pharmacy_private.member();
  cmd:=(p_command->>'id')::uuid; op:=p_command->>'operation'; doc:=p_command->'document';
  if p_command->>'actor_id' is distinct from m.user_id::text then raise exception 'Actor mismatch' using errcode='42501'; end if;
  select * into d from pharmacy_private.devices where id=(p_command->>'device_id')::uuid and pharmacy_id=m.pharmacy_id and active;
  if d.id is null or d.secret_hash is distinct from sha256(convert_to(p_command->>'device_proof','UTF8')) then raise exception 'Device not authorized' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text,0));
  select request into prior_request from pharmacy_private.commands where pharmacy_id=m.pharmacy_id and id=cmd;
  if prior_request is not null then
    if prior_request<>p_command then raise exception 'Command ID reused with different content' using errcode='23514'; end if;
    return jsonb_build_object('id',cmd,'duplicate',true);
  end if;
  if jsonb_typeof(doc) is distinct from 'object' or doc->>'id' is distinct from cmd::text then raise exception 'Document/command identity mismatch' using errcode='23514'; end if;
  if op is null or op not in ('catalog','supplier','draft','sale','purchase','return','payment','import','mirror','reconciliation','verify_batch','attachment','adjustment') then
    raise exception 'Unsupported command' using errcode='23514'; end if;
  if op in ('sale','purchase','return','payment','import','mirror','reconciliation','verify_batch','adjustment') and not d.counter then
    raise exception 'Physical transactions require the registered counter' using errcode='42501'; end if;
  if m.role<>'owner' and op not in ('sale','return','payment','mirror') then raise exception 'Owner permission required' using errcode='42501'; end if;
  if jsonb_typeof(p_command->'changes') is distinct from 'array' or jsonb_array_length(p_command->'changes')>10000 then
    raise exception 'Invalid changes' using errcode='23514'; end if;

  if op in ('sale','purchase') then
    if doc->>'type' is distinct from op or jsonb_typeof(doc->'lines') is distinct from 'array' or jsonb_array_length(doc->'lines')=0 then raise exception 'Invoice lines required' using errcode='23514'; end if;
    for l in select value from jsonb_array_elements(doc->'lines') loop
      line_count:=line_count+1;
      qty:=pharmacy_private.nonnegative(l->'quantity');
      if qty=0 then raise exception 'Positive quantity required' using errcode='23514'; end if;
      line_net:=qty*pharmacy_private.nonnegative(l->'unit_price_minor')-
        pharmacy_private.nonnegative(coalesce(l->'discount_minor','0'))-
        pharmacy_private.nonnegative(coalesce(l->'invoice_discount_minor','0'));
      if line_net<>pharmacy_private.nonnegative(l->'net_minor') then raise exception 'Invoice line total mismatch' using errcode='23514'; end if;
      discounts:=discounts+pharmacy_private.nonnegative(coalesce(l->'invoice_discount_minor','0'));
      total:=total+line_net;
      product_id:=l->>'product_id';
      select body into old from pharmacy_private.entities where pharmacy_id=m.pharmacy_id and id=product_id and kind='product';
      if old is null then raise exception 'Product missing' using errcode='23514'; end if;
      if op='sale' then
        base:=pharmacy_private.nonnegative(l->'unit_size');
        if base=0 or (base<>1 and base<>coalesce((old->>'pack_units')::bigint,1) and base<>coalesce((old->>'strip_units')::bigint,0)) then
          raise exception 'Invalid dispensing unit' using errcode='23514'; end if;
        if m.role='staff' and (l->>'unit_price_minor')::bigint<>(case when base=1 then (old->>'price_minor')::bigint
          when base=(old->>'pack_units')::bigint then coalesce((old->>'pack_price_minor')::bigint,(old->>'price_minor')::bigint*base)
          else coalesce((old->>'strip_price_minor')::bigint,(old->>'price_minor')::bigint*base) end) then
          raise exception 'Price override requires owner permission' using errcode='42501'; end if;
        remaining:=0;
        for a in select value from jsonb_array_elements(l->'allocations') loop
          select value into source_batch from jsonb_array_elements(old->'batches') where value->>'id'=a->>'batch_id';
          if source_batch is null or source_batch->>'expiry_date' is null or
            (source_batch->>'expiry_date')::date<(p_command->>'at')::timestamptz::date or
            source_batch->>'expiry_date'<>a->>'expiry_date' then raise exception 'Expired or unverified dispensing batch' using errcode='23514'; end if;
          remaining:=remaining+pharmacy_private.nonnegative(a->'quantity');
        end loop;
        if remaining<>qty*base then raise exception 'Batch allocation mismatch' using errcode='23514'; end if;
      else
        perform pharmacy_private.nonnegative(coalesce(l->'bonus','0'));
        base:=pharmacy_private.nonnegative(coalesce(l->'unit_size','1'));
        if base=0 or (base<>1 and base<>coalesce((old->>'pack_units')::bigint,1) and base<>coalesce((old->>'strip_units')::bigint,0)) then raise exception 'Unknown purchase unit' using errcode='23514'; end if;
        if pharmacy_private.nonnegative(l->'base_quantity')<>qty*base+coalesce((l->>'bonus')::bigint,0) or
          nullif(l->>'batch_number','') is null or nullif(l->>'expiry_date','') is null or (l->>'expiry_date')::date<(p_command->>'at')::timestamptz::date then
          raise exception 'Invalid received batch' using errcode='23514'; end if;
      end if;
    end loop;
    if op='sale' then total:=total+pharmacy_private.nonnegative(coalesce(doc->'delivery_minor','0')); end if;
    if total<>pharmacy_private.nonnegative(doc->'total_minor') or discounts<>pharmacy_private.nonnegative(coalesce(doc->'discount_minor','0')) or
      pharmacy_private.nonnegative(doc->'paid_minor')>total then raise exception 'Invoice/payment total mismatch' using errcode='23514'; end if;
    if op='sale' and (doc->>'method' not in ('cash','card','vodafone_cash','deferred') or
      ((doc->>'paid_minor')::bigint<total and nullif(doc->>'party_id','') is null)) then raise exception 'Named account needed for credit' using errcode='23514'; end if;
    if op='purchase' then
      if m.role<>'owner' or nullif(doc->>'reference','') is null or not exists(select 1 from pharmacy_private.entities where pharmacy_id=m.pharmacy_id and id=doc->>'party_id' and kind='supplier') then
        raise exception 'Supplier and invoice reference required' using errcode='23514'; end if;
      if exists(select 1 from pharmacy_private.entities where pharmacy_id=m.pharmacy_id and kind='document' and body->>'type'='purchase' and body->>'party_id'=doc->>'party_id' and body->>'reference'=doc->>'reference') then
        raise exception 'Supplier invoice already posted' using errcode='23514'; end if;
    end if;
  elsif op='return' then
    select body into original from pharmacy_private.entities where pharmacy_id=m.pharmacy_id and id=doc->>'original_id' and kind='document';
    if original is null or original->>'type' not in ('sale','purchase') then raise exception 'Original invoice required' using errcode='23514'; end if;
    customer_return:=original->>'type'='sale';
    if jsonb_typeof(doc->'saleable') is distinct from 'boolean' then raise exception 'Return disposition required' using errcode='23514'; end if;
    if not customer_return and m.role<>'owner' then raise exception 'Owner permission required' using errcode='42501'; end if;
    if m.role='staff' and original->>'actor_id'<>m.user_id::text then raise exception 'Original invoice access denied' using errcode='42501'; end if;
    idx:=pharmacy_private.nonnegative(doc->'line_index'); l:=original->'lines'->idx;
    if l is null or nullif(doc->>'reason','') is null or doc->>'type'<>(case when customer_return then 'customer_return' else 'supplier_return' end) then
      raise exception 'Invalid return details' using errcode='23514'; end if;
    return_product:=l->>'product_id'; qty:=pharmacy_private.nonnegative(doc->'quantity');
    base:=case when customer_return then (l->>'quantity')::bigint*(l->>'unit_size')::bigint else (l->>'base_quantity')::bigint end;
    select coalesce(sum((body->>'quantity')::bigint),0) into returned from pharmacy_private.entities
      where pharmacy_id=m.pharmacy_id and kind='document' and body->>'original_id'=doc->>'original_id' and body->>'line_index'=doc->>'line_index';
    if qty=0 or returned+qty>base then raise exception 'Return exceeds original quantity' using errcode='23514'; end if;
    if doc ? 'prior_quantity' and pharmacy_private.nonnegative(doc->'prior_quantity')<>returned then raise exception 'Return position mismatch' using errcode='23514'; end if;
    refund:=(l->>'net_minor')::bigint*(returned+qty)/base-(l->>'net_minor')::bigint*returned/base;
    if refund<>pharmacy_private.nonnegative(doc->'total_minor') or doc->'party_id' is distinct from original->'party_id' then
      raise exception 'Return amount/account mismatch' using errcode='23514'; end if;
  elsif op='payment' then
    if pharmacy_private.nonnegative(doc->'total_minor')=0 or nullif(doc->>'reason','') is null or nullif(doc->>'party_id','') is null or
      doc->>'type' not in ('supplier_payment','customer_payment','expense','customer_refund','supplier_refund') then
      raise exception 'Invalid cash movement' using errcode='23514'; end if;
    if m.role='staff' and doc->>'type'<>'customer_payment' then raise exception 'Owner permission required' using errcode='42501'; end if;
    if nullif(doc->>'original_id','') is not null then
      select body into original from pharmacy_private.entities where pharmacy_id=m.pharmacy_id and id=doc->>'original_id' and kind='document';
      if original is null or original->>'type'<>(case doc->>'type' when 'supplier_payment' then 'purchase' when 'customer_payment' then 'sale' when 'customer_refund' then 'customer_return' when 'supplier_refund' then 'supplier_return' else '' end) or
        (original->>'party_id' is not null and original->>'party_id'<>doc->>'party_id') then raise exception 'Invalid payment allocation' using errcode='23514'; end if;
      if m.role='staff' and original->>'actor_id'<>m.user_id::text then raise exception 'Original invoice access denied' using errcode='42501'; end if;
      select coalesce(sum((body->>'total_minor')::bigint),0) into total from pharmacy_private.entities where pharmacy_id=m.pharmacy_id and kind='document' and body->>'original_id'=doc->>'original_id'
        and (body->>'type'=doc->>'type' or body->>'type' in ('customer_return','supplier_return'));
      if (doc->>'total_minor')::bigint>(original->>'total_minor')::bigint-coalesce((original->>'paid_minor')::bigint,0)-total then
        raise exception 'Payment/refund exceeds unallocated amount' using errcode='23514'; end if;
    end if;
  end if;

  for ch in select value from jsonb_array_elements(p_command->'changes') loop
    rec:=ch->'record'; product_id:=rec->>'id';
    if product_id is null or product_id=any(change_ids) then raise exception 'Missing or duplicate record ID' using errcode='23514'; end if;
    change_ids:=array_append(change_ids,product_id);
    if ch->>'kind' not in ('product','document','supplier','customer','draft','mirror','attachment') then raise exception 'Invalid record kind' using errcode='23514'; end if;
    select body,version into old,bv from pharmacy_private.entities where pharmacy_id=m.pharmacy_id and id=product_id;
    if old is not null and (select kind from pharmacy_private.entities where pharmacy_id=m.pharmacy_id and id=product_id)<>ch->>'kind' then
      raise exception 'Record kind is immutable' using errcode='23514'; end if;
    if coalesce(bv,0)<>pharmacy_private.nonnegative(ch->'before_version') then raise exception 'Version conflict: %',product_id using errcode='40001'; end if;
    if pharmacy_private.nonnegative(rec->'version')<>coalesce(bv,0)+1 then raise exception 'Revision must increase by one' using errcode='23514'; end if;
    if ch->>'kind'='product' then
      if jsonb_typeof(rec->'batches') is distinct from 'array' then raise exception 'Batch array required' using errcode='23514'; end if;
      if op not in ('catalog','sale','purchase','return','import','verify_batch','adjustment') then raise exception 'Unexpected stock change' using errcode='23514'; end if;
      perform pharmacy_private.nonnegative(rec->'price_minor');
      if rec->>'pack_price_minor' is not null then perform pharmacy_private.nonnegative(rec->'pack_price_minor'); end if;
      if rec->>'strip_price_minor' is not null then perform pharmacy_private.nonnegative(rec->'strip_price_minor'); end if;
      if pharmacy_private.nonnegative(rec->'pack_units')=0 or nullif(rec->>'name','') is null then raise exception 'Invalid product' using errcode='23514'; end if;
      if (select count(*) from jsonb_array_elements(rec->'batches'))<>(select count(distinct value->>'id') from jsonb_array_elements(rec->'batches')) then raise exception 'Duplicate batch ID' using errcode='23514'; end if;
      for b in select value from jsonb_array_elements(rec->'batches') loop
        perform pharmacy_private.nonnegative(b->'quantity');
      end loop;
      if op='catalog' and coalesce(old->'batches','[]')<>rec->'batches' then raise exception 'Catalog edit cannot change stock' using errcode='23514'; end if;
      if op='adjustment' then
        changed_count:=changed_count+1;
        if old is null or not exists(select 1 from jsonb_array_elements(old->'batches') where value->>'id'=doc->>'batch_id') then raise exception 'Existing batch required' using errcode='23514'; end if;
        if product_id<>doc->>'product_id' or nullif(doc->>'reason','') is null or
          (old-'batches'-'version')<>(rec-'batches'-'version') or jsonb_array_length(old->'batches')<>jsonb_array_length(rec->'batches') then
          raise exception 'Invalid stock count' using errcode='23514'; end if;
        for source_batch in select value from jsonb_array_elements(old->'batches') loop
          select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id'=source_batch->>'id';
          if source_batch->>'id'=doc->>'batch_id' then
            if (source_batch-'quantity')<>(new_batch-'quantity') or
              (source_batch->>'quantity')::bigint<>pharmacy_private.nonnegative(doc->'before_quantity') or
              (new_batch->>'quantity')::bigint<>pharmacy_private.nonnegative(doc->'counted_quantity') then
              raise exception 'Count does not match the selected batch' using errcode='23514'; end if;
          elsif source_batch<>new_batch then raise exception 'Unrelated batch changed' using errcode='23514'; end if;
        end loop;
      end if;
      if op='verify_batch' then
        changed_count:=changed_count+1;
        if old is null or not exists(select 1 from jsonb_array_elements(old->'batches') where value->>'id'=doc->>'batch_id') then raise exception 'Existing batch required' using errcode='23514'; end if;
        if product_id<>doc->>'product_id' or nullif(doc->>'reason','') is null or (old-'batches'-'version')<>(rec-'batches'-'version') or
          jsonb_array_length(old->'batches')<>jsonb_array_length(rec->'batches') then raise exception 'Invalid batch verification' using errcode='23514'; end if;
        for source_batch in select value from jsonb_array_elements(old->'batches') loop
          select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id'=source_batch->>'id';
          if source_batch->>'id'=doc->>'batch_id' then
            if source_batch->>'expiry_date' is not null or nullif(new_batch->>'expiry_date','') is null or
              (source_batch-'expiry_date'-'cost_minor')<>(new_batch-'expiry_date'-'cost_minor') then
              raise exception 'Verification cannot change known expiry or stock quantity' using errcode='23514'; end if;
            perform (new_batch->>'expiry_date')::date;
          elsif source_batch<>new_batch then raise exception 'Unrelated batch changed' using errcode='23514'; end if;
        end loop;
      end if;
      if op='import' then
        if doc->>'kind'='stockSnapshot' and exists(select 1 from pharmacy_private.entities where pharmacy_id=m.pharmacy_id and kind='document' and body->>'type' in ('sale','purchase')) then
          raise exception 'Opening snapshot cannot overwrite trading stock' using errcode='23514'; end if;
        if doc->>'kind'<>'stockSnapshot' and coalesce(old->'batches','[]')<>rec->'batches' then raise exception 'Catalog import cannot change stock' using errcode='23514'; end if;
      end if;
      if op in ('sale','purchase','return') then
        changed_count:=changed_count+1;
        if old is null then raise exception 'Existing product required' using errcode='23514'; end if;
        -- Stock documents cannot alter the catalog or batch identity/expiry/cost.
        if (old-'batches'-'version'-'cost_minor'-'cost_price')<>(rec-'batches'-'version'-'cost_minor'-'cost_price') then raise exception 'Stock command altered product metadata' using errcode='23514'; end if;
        rec:=rec||jsonb_build_object('cost_minor',old->'cost_minor','cost_price',old->'cost_price');
        if op='return' and product_id<>return_product then raise exception 'Wrong return product' using errcode='23514'; end if;
        if op in ('sale','purchase') then select value into l from jsonb_array_elements(doc->'lines') where value->>'product_id'=product_id; end if;
        if l is null then raise exception 'Stock change without invoice line' using errcode='23514'; end if;
        if op<>'purchase' and jsonb_array_length(old->'batches')<>jsonb_array_length(rec->'batches') then raise exception 'Unexpected batch change' using errcode='23514'; end if;
        if op='purchase' and jsonb_array_length(rec->'batches')<>jsonb_array_length(old->'batches')+
          (select count(*) from jsonb_array_elements(doc->'lines') where value->>'product_id'=product_id) then raise exception 'Received batch count mismatch' using errcode='23514'; end if;
        for source_batch in select value from jsonb_array_elements(old->'batches') loop
          select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id'=source_batch->>'id';
          if new_batch is null or (new_batch-'quantity'-'cost_minor')<>(source_batch-'quantity'-'cost_minor') then raise exception 'Batch metadata changed' using errcode='23514'; end if;
          expected:=(source_batch->>'quantity')::bigint;
          if op='sale' then
            expected:=expected-coalesce((select sum((allocation->>'quantity')::bigint)
              from jsonb_array_elements(doc->'lines') line,jsonb_array_elements(line->'allocations') allocation
              where line->>'product_id'=product_id and allocation->>'batch_id'=source_batch->>'id'),0);
          elsif op='return' and not customer_return and source_batch->>'id'=l->>'batch_id' then expected:=expected-qty;
          elsif op='return' and customer_return and (doc->>'saleable')::boolean then
            remaining:=qty; base:=returned;
            for a in select value from jsonb_array_elements(l->'allocations') loop
              idx:=least(base,(a->>'quantity')::bigint); base:=base-idx;
              refund:=least(remaining,(a->>'quantity')::bigint-idx); remaining:=remaining-refund;
              if a->>'batch_id'=source_batch->>'id' then
                if refund>0 and (source_batch->>'expiry_date')::date<(p_command->>'at')::timestamptz::date then raise exception 'Expired return must be quarantined' using errcode='23514'; end if;
                expected:=expected+refund;
              end if;
            end loop;
          end if;
          if expected<>(new_batch->>'quantity')::bigint then raise exception 'Stock movement does not match document' using errcode='23514'; end if;
        end loop;
        if op<>'purchase' then
          rec:=jsonb_set(rec,'{batches}',(select jsonb_agg((v-'cost_minor')||jsonb_build_object('cost_minor',
            (select value->'cost_minor' from jsonb_array_elements(old->'batches') where value->>'id'=v->>'id')))
            from jsonb_array_elements(rec->'batches') v));
        end if;
        if op='purchase' then
          for l in select value from jsonb_array_elements(doc->'lines') where value->>'product_id'=product_id loop
          select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id'=l->>'batch_id';
          if new_batch is null or new_batch->>'cost_minor' is null or new_batch->>'purchase_id'<>cmd::text or new_batch->>'expiry_date'<>l->>'expiry_date' or
            new_batch->>'batch_number'<>l->>'batch_number' or (new_batch->>'quantity')::bigint<>(l->>'base_quantity')::bigint or
            abs((new_batch->>'cost_minor')::numeric-(l->>'net_minor')::numeric/(l->>'base_quantity')::numeric)>0.000001 then
            raise exception 'Received batch mismatch' using errcode='23514'; end if;
          end loop;
        end if;
      end if;
    elsif ch->>'kind'='document' then
      if old is not null then raise exception 'Posted documents are immutable' using errcode='23514'; end if;
      if op='import' then
        if rec->>'type' not in ('opening_balance','historical_archive') then raise exception 'Invalid legacy record' using errcode='23514'; end if;
      elsif op not in ('sale','purchase','return','payment','reconciliation','verify_batch','adjustment') or rec<>doc then raise exception 'Unexpected posted document' using errcode='23514'; end if;
      rec:=rec||jsonb_build_object('actor_id',m.user_id,'device_id',d.id);
      if op='sale' then
        rec:=jsonb_set(rec,'{lines}',(select jsonb_agg(line||jsonb_build_object('allocations',
          (select jsonb_agg(allocation||jsonb_build_object('cost_minor',
            (select batch->'cost_minor' from pharmacy_private.entities ep,
              jsonb_array_elements(ep.body->'batches') batch
              where ep.pharmacy_id=m.pharmacy_id and ep.id=line->>'product_id' and batch->>'id'=allocation->>'batch_id')))
           from jsonb_array_elements(line->'allocations') allocation))) from jsonb_array_elements(rec->'lines') line));
      end if;
    elsif ch->>'kind'='attachment' then
      if op<>'attachment' or old is not null or rec ? 'bytes' or
        coalesce(rec->>'sha256','')!~'^[0-9a-f]{64}$' or pharmacy_private.nonnegative(rec->'size')>10485760 or
        rec->>'storage_path'<>m.pharmacy_id::text||'/'||m.user_id::text||'/'||product_id or
        not exists(select 1 from storage.objects where bucket_id='pharmacy_documents' and name=rec->>'storage_path') then
        raise exception 'Upload the private attachment before committing metadata' using errcode='23514'; end if;
    elsif (ch->>'kind'='supplier' and op not in ('supplier','import')) or (ch->>'kind'='customer' and op<>'import') or (ch->>'kind'='draft' and op<>'draft') or (ch->>'kind'='mirror' and op<>'mirror') then
      raise exception 'Unexpected record change' using errcode='23514';
    end if;
    if ch->>'kind'='mirror' and m.role='staff' and not exists(select 1 from pharmacy_private.entities where pharmacy_id=m.pharmacy_id and id=rec->>'document_id' and kind='document' and body->>'actor_id'=m.user_id::text) then
      raise exception 'Cannot mirror another staff account document' using errcode='42501'; end if;
    insert into pharmacy_private.entities(pharmacy_id,id,kind,version,body) values(m.pharmacy_id,product_id,ch->>'kind',(rec->>'version')::integer,rec)
      on conflict(pharmacy_id,id) do update set body=excluded.body,version=excluded.version,change_seq=excluded.change_seq;
  end loop;
  if op in ('sale','purchase') and changed_count<>(select count(distinct value->>'product_id') from jsonb_array_elements(doc->'lines')) then raise exception 'Missing stock effects' using errcode='23514'; end if;
  if op='return' and changed_count<>(case when not customer_return or (doc->>'saleable')::boolean then 1 else 0 end) then raise exception 'Missing return stock effects' using errcode='23514'; end if;
  if op in ('adjustment','verify_batch') and changed_count<>1 then raise exception 'Missing batch effects' using errcode='23514'; end if;
  if op in ('sale','purchase','return','payment','reconciliation','verify_batch','adjustment') and not(cmd::text=any(change_ids)) then raise exception 'Missing posted document' using errcode='23514'; end if;
  insert into pharmacy_private.commands values(m.pharmacy_id,cmd,m.user_id,d.id,op,p_command,now());
  return jsonb_build_object('id',cmd,'duplicate',false);
end $$;

create function public.pharmacy_access(p_device uuid,p_secret text,p_pending integer default null) returns jsonb language sql security invoker set search_path='' as $$select pharmacy_private.access(p_device,p_secret,p_pending)$$;
create function public.pharmacy_health() returns boolean language sql security invoker set search_path='' as $$select (pharmacy_private.member()).active$$;
create function public.pharmacy_snapshot(p_device uuid,p_secret text,p_after text default '',p_limit integer default 200) returns table(id text,kind text,body jsonb,cursor text)
language sql security invoker set search_path='' as $$select * from pharmacy_private.snapshot(p_device,p_secret,p_after,p_limit)$$;
create function public.pharmacy_apply(p_command jsonb) returns jsonb language sql security invoker set search_path='' as $$select pharmacy_private.apply(p_command)$$;

create function pharmacy_private.usage(p_device uuid,p_secret text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members; storage_bytes bigint;
begin
  m:=pharmacy_private.member(); perform pharmacy_private.access(p_device,p_secret);
  if m.role<>'owner' then raise exception 'Owner permission required' using errcode='42501'; end if;
  select coalesce(sum((metadata->>'size')::bigint),0) into storage_bytes from storage.objects;
  return jsonb_build_object('database_bytes',pg_database_size(current_database()),'storage_bytes',storage_bytes,
    'database_budget_bytes',524288000,'storage_budget_bytes',1073741824,'at',now());
end $$;
create function public.pharmacy_usage(p_device uuid,p_secret text) returns jsonb language sql security invoker set search_path='' as $$select pharmacy_private.usage(p_device,p_secret)$$;

create function pharmacy_private.file_access(path text,writing boolean) returns boolean
language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members;
begin
  m:=pharmacy_private.member();
  return m.role='owner' and split_part(path,'/',1)=m.pharmacy_id::text and
    (not writing or split_part(path,'/',2)=m.user_id::text);
end $$;

revoke all on all functions in schema pharmacy_private from public,anon,authenticated;
grant execute on function pharmacy_private.access(uuid,text,integer),pharmacy_private.member(boolean),pharmacy_private.snapshot(uuid,text,text,integer),pharmacy_private.apply(jsonb) to authenticated;
revoke all on function public.pharmacy_access(uuid,text,integer),public.pharmacy_health(),public.pharmacy_snapshot(uuid,text,text,integer),public.pharmacy_apply(jsonb) from public,anon;
grant execute on function public.pharmacy_access(uuid,text,integer),public.pharmacy_health(),public.pharmacy_snapshot(uuid,text,text,integer),public.pharmacy_apply(jsonb) to authenticated;
grant execute on function pharmacy_private.usage(uuid,text) to authenticated;
revoke all on function public.pharmacy_usage(uuid,text) from public,anon;
grant execute on function public.pharmacy_usage(uuid,text) to authenticated;
grant execute on function pharmacy_private.file_access(text,boolean) to authenticated;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('pharmacy_documents','pharmacy_documents',false,10485760,array['image/jpeg','image/png','image/webp'])
on conflict(id) do update set public=false,file_size_limit=excluded.file_size_limit,allowed_mime_types=excluded.allowed_mime_types;
-- Hosted Storage owns this table and already enables RLS. Only enable it for
-- self-hosted/test databases where it is not enabled yet.
do $$ begin
  if not (select relrowsecurity from pg_class where oid='storage.objects'::regclass) then
    alter table storage.objects enable row level security;
  end if;
end $$;
grant select,insert,update on storage.objects to authenticated;
create policy pharmacy_files_read on storage.objects for select to authenticated
using(bucket_id='pharmacy_documents' and pharmacy_private.file_access(name,false));
create policy pharmacy_files_insert on storage.objects for insert to authenticated
with check(bucket_id='pharmacy_documents' and pharmacy_private.file_access(name,true));
create policy pharmacy_files_update on storage.objects for update to authenticated
using(bucket_id='pharmacy_documents' and pharmacy_private.file_access(name,true))
with check(bucket_id='pharmacy_documents' and pharmacy_private.file_access(name,true));

-- Remove permissive legacy policies, including public prescription uploads.
do $$ declare t text; p record;
begin
  foreach t in array array['orders','prescriptions','medicines','medicine_batches','medicine_substitutes','order_items','customers','suppliers'] loop
    if to_regclass('public.'||t) is not null then
      execute format('revoke all on public.%I from anon, authenticated',t);
      for p in select policyname from pg_policies where schemaname='public' and tablename=t loop
        execute format('drop policy %I on public.%I',p.policyname,t);
      end loop;
    end if;
  end loop;
end $$;
update storage.buckets set public=false where id='prescriptions';
drop policy if exists "Public can upload prescription images" on storage.objects;
-- No client gets automatic legacy-file access; reconcile ownership before adding policies.
