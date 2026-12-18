-- Supplier offer history is an ordinary offline-ledger entity: devices keep it
-- locally, the outbox applies it, and snapshots return it to all pharmacy staff.
create table if not exists pharmacy_private.supplier_offer_history (
  pharmacy_id uuid not null,
  id text not null,
  batch_id uuid not null,
  drug_name text not null,
  normalized_name text not null,
  product_id text,
  supplier_name text not null default '',
  source_app text not null default '',
  discount_percentage numeric(6,2) check (discount_percentage between 0 and 100),
  net_price numeric(12,2) check (net_price >= 0),
  public_price numeric(12,2) check (public_price >= 0),
  bonus_offer text not null default '',
  effective_net_price numeric(12,4) check (effective_net_price >= 0),
  confidence numeric(4,3) check (confidence between 0 and 1),
  recorded_at timestamptz not null default now(),
  recorded_by text not null default '',
  primary key (pharmacy_id, id)
);
create index if not exists supplier_offer_name_history_idx on pharmacy_private.supplier_offer_history(pharmacy_id, normalized_name, recorded_at desc);
create index if not exists supplier_offer_product_history_idx on pharmacy_private.supplier_offer_history(pharmacy_id, product_id, recorded_at desc);
alter table pharmacy_private.supplier_offer_history enable row level security;
revoke all on pharmacy_private.supplier_offer_history from public, anon, authenticated;

create or replace function pharmacy_private.project_supplier_offer() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.kind <> 'supplier_offer' then return new; end if;
  insert into pharmacy_private.supplier_offer_history(
    pharmacy_id,id,batch_id,drug_name,normalized_name,product_id,supplier_name,source_app,
    discount_percentage,net_price,public_price,bonus_offer,effective_net_price,confidence,recorded_at,recorded_by
  ) values (
    new.pharmacy_id,new.id,(new.body->>'batch_id')::uuid,
    coalesce(new.body->>'drug_name',''),coalesce(new.body->>'normalized_name',''),nullif(new.body->>'product_id',''),
    coalesce(new.body->>'supplier_name',''),coalesce(new.body->>'source_app',''),
    nullif(new.body->>'discount_percentage','')::numeric,nullif(new.body->>'net_price','')::numeric,
    nullif(new.body->>'public_price','')::numeric,coalesce(new.body->>'bonus_offer',''),
    nullif(new.body->>'effective_net_price','')::numeric,nullif(new.body->>'confidence','')::numeric,
    coalesce(nullif(new.body->>'recorded_at','')::timestamptz,now()),coalesce(new.body->>'recorded_by','')
  ) on conflict(pharmacy_id,id) do update set
    drug_name=excluded.drug_name,normalized_name=excluded.normalized_name,product_id=excluded.product_id,
    supplier_name=excluded.supplier_name,source_app=excluded.source_app,discount_percentage=excluded.discount_percentage,
    net_price=excluded.net_price,public_price=excluded.public_price,bonus_offer=excluded.bonus_offer,
    effective_net_price=excluded.effective_net_price,confidence=excluded.confidence,recorded_at=excluded.recorded_at,
    recorded_by=excluded.recorded_by;
  return new;
end $$;
drop trigger if exists supplier_offer_projection on pharmacy_private.entities;
create trigger supplier_offer_projection after insert or update of body,kind on pharmacy_private.entities
for each row execute function pharmacy_private.project_supplier_offer();

-- Extend the existing hardened ledger validator in place, preserving its
-- member, device, command-ID, and revision checks.
do $$
declare f text;
begin
  select pg_get_functiondef('pharmacy_private.apply(jsonb)'::regprocedure) into f;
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
    $old$and (m.role='owner' or e.kind in ('product','customer') or$old$,
    $new$and (m.role='owner' or e.kind in ('product','customer','supplier_offer') or$new$);
  f := replace(f,
    $old$  for ch in select value from jsonb_array_elements(p_command->'changes') loop
    rec := ch->'record'; product_id := rec->>'id';$old$,
    $new$  if op = 'supplier_offers' and (jsonb_array_length(p_command->'changes') > 2000 or exists(select 1 from jsonb_array_elements(p_command->'changes') c where c->>'kind' <> 'supplier_offer')) then raise exception 'Supplier offer batch must contain at most 2,000 supplier_offer records' using errcode = '23514'; end if;
  for ch in select value from jsonb_array_elements(p_command->'changes') loop
    rec := ch->'record'; product_id := rec->>'id';$new$);
  if position('supplier_offers' in f) = 0 or position('Invalid supplier offer' in f) = 0 then
    raise exception 'Could not safely extend pharmacy_private.apply for supplier offers';
  end if;
  execute f;
end $$;

do $$
declare f text;
begin
  select pg_get_functiondef('pharmacy_private.snapshot(uuid,text,text,integer)'::regprocedure) into f;
  -- Whitespace-tolerant: the live snapshot may be formatted compactly
  -- ('product','customer') or with spaces ('product', 'customer').
  f := regexp_replace(f,
    $re$e\.kind in \('product',\s*'customer'\)$re$,
    $new$e.kind in ('product','customer','supplier_offer')$new$);
  f := regexp_replace(f,
    $re$\s+order by e\.change_seq$re$,
    $new$
    and (e.kind <> 'supplier_offer' or (e.body->>'recorded_at')::timestamptz >= now() - interval '90 days')
  order by e.change_seq$new$);
  if position('supplier_offer' in f) = 0 or position('90 days' in f) = 0 then
    raise exception 'Could not safely add supplier offers to device snapshots';
  end if;
  execute f;
end $$;

create or replace function public.pharmacy_offer_history(p_normalized text[], p_days integer default 180)
returns table(normalized_name text,drug_name text,supplier_name text,source_app text,discount_percentage numeric,
  net_price numeric,public_price numeric,bonus_offer text,effective_net_price numeric,recorded_at timestamptz)
language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  m := pharmacy_private.member(true);
  return query select distinct on (h.normalized_name) h.normalized_name,h.drug_name,h.supplier_name,h.source_app,
    h.discount_percentage,h.net_price,h.public_price,h.bonus_offer,h.effective_net_price,h.recorded_at
  from pharmacy_private.supplier_offer_history h
  where h.pharmacy_id=m.pharmacy_id and h.normalized_name=any(p_normalized)
    and h.recorded_at >= now() - make_interval(days => least(greatest(coalesce(p_days,180),1),3650))
  order by h.normalized_name,h.effective_net_price asc nulls last,h.discount_percentage desc nulls last,h.recorded_at desc;
end $$;
revoke all on function public.pharmacy_offer_history(text[],integer) from public,anon;
grant execute on function public.pharmacy_offer_history(text[],integer) to authenticated;
