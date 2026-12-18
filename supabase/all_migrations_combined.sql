create extension if not exists pgcrypto;

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  customer_name text not null check (char_length(trim(customer_name)) >= 2),
  phone text not null check (
    char_length(regexp_replace(phone, '\D', '', 'g')) between 7 and 20
  ),
  delivery_address text not null check (char_length(trim(delivery_address)) >= 8),
  notes text,
  status text not null default 'new' check (
    status in (
      'new',
      'confirmed',
      'preparing',
      'out_for_delivery',
      'delivered',
      'cancelled'
    )
  ),
  whatsapp_confirmation_url text not null,
  telegram_alert_status text not null default 'pending',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.prescriptions (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  storage_bucket text not null default 'prescriptions',
  storage_path text not null,
  public_url text not null,
  original_file_name text not null,
  file_size_bytes bigint not null check (file_size_bytes > 0),
  mime_type text not null check (
    mime_type in ('image/jpeg', 'image/png', 'image/webp', 'image/heic', 'image/heif')
  ),
  created_at timestamptz not null default now(),
  unique (storage_bucket, storage_path)
);

create index if not exists orders_created_at_idx on public.orders (created_at desc);
create index if not exists prescriptions_order_id_idx on public.prescriptions (order_id);

create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists set_orders_updated_at on public.orders;
create trigger set_orders_updated_at
before update on public.orders
for each row
execute function public.set_updated_at();

alter table public.orders enable row level security;
alter table public.prescriptions enable row level security;

revoke all on public.orders from anon, authenticated;
revoke all on public.prescriptions from anon, authenticated;

grant insert (
  id,
  customer_name,
  phone,
  delivery_address,
  notes,
  status,
  whatsapp_confirmation_url
) on public.orders to anon, authenticated;

grant insert (
  order_id,
  storage_bucket,
  storage_path,
  public_url,
  original_file_name,
  file_size_bytes,
  mime_type
) on public.prescriptions to anon, authenticated;

drop policy if exists "Public can create orders" on public.orders;
create policy "Public can create orders"
on public.orders
for insert
to anon, authenticated
with check (status = 'new');

drop policy if exists "Public can create prescription metadata" on public.prescriptions;
create policy "Public can create prescription metadata"
on public.prescriptions
for insert
to anon, authenticated
with check (storage_bucket = 'prescriptions');

insert into storage.buckets (
  id,
  name,
  public,
  file_size_limit,
  allowed_mime_types
)
values (
  'prescriptions',
  'prescriptions',
  true,
  10485760,
  array['image/jpeg', 'image/png', 'image/webp', 'image/heic', 'image/heif']
)
on conflict (id) do update
set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Public can upload prescription images" on storage.objects;
create policy "Public can upload prescription images"
on storage.objects
for insert
to anon, authenticated
with check (bucket_id = 'prescriptions');


-- ============================================================================
-- Migration: 0002_pharmacy_management_system.sql
-- Pharmafly-Grade Pharmacy Management System (Desktop & Mobile Admin)
-- ============================================================================

-- 1. Extend orders table with POS, pricing, and dispatch columns
alter table public.orders
  add column if not exists total_amount numeric not null default 0,
  add column if not exists delivery_fee numeric not null default 0,
  add column if not exists discount numeric not null default 0,
  add column if not exists assigned_driver text,
  add column if not exists admin_notes text,
  add column if not exists payment_method text not null default 'cash', -- 'cash', 'card', 'vodafone_cash', 'deferred'
  add column if not exists payment_status text not null default 'unpaid'; -- 'unpaid', 'paid', 'refunded'

-- 2. Medicines / Products catalog (with active ingredients & shelf locations)
create table if not exists public.medicines (
  id uuid primary key default gen_random_uuid(),
  name text not null,                       -- Brand Name (e.g., Panadol Extra)
  name_ar text,                             -- Arabic Name (e.g., بنادول إكسترا)
  generic_name text not null,               -- Active Ingredient (e.g., Paracetamol 500mg + Caffeine 65mg)
  category text not null default 'General', -- Category (Analgesics, Antibiotics, Chronic, OTC, Supplies, etc.)
  dosage_form text not null default 'Tablets', -- Tablets, Syrup, Injection, Cream, Drops, Inhaler, etc.
  barcode text unique,                      -- Barcode for quick scanner lookup
  shelf_location text,                      -- Shelf position (e.g., "A-12", "Fridge", "Chronic Section")
  price numeric not null check (price >= 0),
  cost_price numeric not null default 0 check (cost_price >= 0),
  stock_quantity integer not null default 0,
  min_stock_alert integer not null default 5, -- Reorder threshold (حد الطلب / النواقص)
  requires_prescription boolean not null default false,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 3. Batches & Expiry Dates Tracking (تتبع الصلاحيات والباتشات)
create table if not exists public.medicine_batches (
  id uuid primary key default gen_random_uuid(),
  medicine_id uuid not null references public.medicines(id) on delete cascade,
  batch_number text not null,
  expiry_date date not null,
  quantity integer not null default 0 check (quantity >= 0),
  created_at timestamptz not null default now()
);

-- 4. Medicine Substitutes / Alternatives (البدائل والمثائل - لنقص الأدوية)
create table if not exists public.medicine_substitutes (
  id uuid primary key default gen_random_uuid(),
  medicine_id uuid not null references public.medicines(id) on delete cascade,
  substitute_medicine_id uuid not null references public.medicines(id) on delete cascade,
  relation_type text not null default 'identical' check (relation_type in ('identical', 'therapeutic_alternative')),
  notes text,
  created_at timestamptz not null default now(),
  unique (medicine_id, substitute_medicine_id)
);

-- 5. Order Items (Items dispensed per customer order)
create table if not exists public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  medicine_id uuid references public.medicines(id) on delete set null,
  medicine_name text not null,
  dosage_form text,
  quantity integer not null default 1 check (quantity > 0),
  unit_price numeric not null check (unit_price >= 0),
  total_price numeric not null check (total_price >= 0),
  instructions text,                         -- e.g. "1 قرص كل 8 ساعات بعد الأكل"
  created_at timestamptz not null default now()
);

-- 6. Customers Directory (حسابات العملاء، المرضى المزمنين، الآجل)
create table if not exists public.customers (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text unique not null,
  address text,
  chronic_notes text,                       -- Chronic disease notes (ضغط، سكر، حساسية بنسلين)
  credit_balance numeric not null default 0, -- Deferred balance (الديون / الآجل)
  loyalty_points integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 7. Suppliers & Distributors Directory (الموردين وشركات الأدوية)
create table if not exists public.suppliers (
  id uuid primary key default gen_random_uuid(),
  name text not null,                       -- e.g. Ibnsina Pharma, United, Pharma Overseas
  phone text,
  rep_name text,                            -- Sales representative name (المندوب)
  rep_phone text,
  balance_due numeric not null default 0,   -- Money owed to supplier
  created_at timestamptz not null default now()
);

-- 8. Indexes for lightning-fast search
create index if not exists medicines_name_idx on public.medicines (name);
create index if not exists medicines_name_ar_idx on public.medicines (name_ar);
create index if not exists medicines_generic_idx on public.medicines (generic_name);
create index if not exists medicines_barcode_idx on public.medicines (barcode);
create index if not exists batches_expiry_idx on public.medicine_batches (expiry_date);
create index if not exists order_items_order_id_idx on public.order_items (order_id);
create index if not exists customers_phone_idx on public.customers (phone);

-- 9. Trigger for updated_at on medicines and customers
drop trigger if exists set_medicines_updated_at on public.medicines;
create trigger set_medicines_updated_at
before update on public.medicines
for each row
execute function public.set_updated_at();

drop trigger if exists set_customers_updated_at on public.customers;
create trigger set_customers_updated_at
before update on public.customers
for each row
execute function public.set_updated_at();

-- 10. Security & Permissions (RLS Policies for Admin and Public)
alter table public.medicines enable row level security;
alter table public.medicine_batches enable row level security;
alter table public.medicine_substitutes enable row level security;
alter table public.order_items enable row level security;
alter table public.customers enable row level security;
alter table public.suppliers enable row level security;

-- Admin access: Authenticated users have full CRUD access
grant all on public.orders to authenticated, service_role;
grant all on public.prescriptions to authenticated, service_role;
grant all on public.medicines to authenticated, service_role;
grant all on public.medicine_batches to authenticated, service_role;
grant all on public.medicine_substitutes to authenticated, service_role;
grant all on public.order_items to authenticated, service_role;
grant all on public.customers to authenticated, service_role;
grant all on public.suppliers to authenticated, service_role;

-- Allow public (website) to read active medicines catalog (for online browsing/search)
grant select on public.medicines to anon;
drop policy if exists "Public can read active medicines" on public.medicines; create policy "Public can read active medicines"
on public.medicines for select to anon
using (is_active = true);

-- Authenticated full access policies
drop policy if exists "Authenticated full access to orders" on public.orders; create policy "Authenticated full access to orders"
on public.orders for all to authenticated, service_role
using (true) with check (true);

drop policy if exists "Authenticated full access to prescriptions" on public.prescriptions; create policy "Authenticated full access to prescriptions"
on public.prescriptions for all to authenticated, service_role
using (true) with check (true);

drop policy if exists "Authenticated full access to medicines" on public.medicines; create policy "Authenticated full access to medicines"
on public.medicines for all to authenticated, service_role
using (true) with check (true);

drop policy if exists "Authenticated full access to batches" on public.medicine_batches; create policy "Authenticated full access to batches"
on public.medicine_batches for all to authenticated, service_role
using (true) with check (true);

drop policy if exists "Authenticated full access to substitutes" on public.medicine_substitutes; create policy "Authenticated full access to substitutes"
on public.medicine_substitutes for all to authenticated, service_role
using (true) with check (true);

drop policy if exists "Authenticated full access to order items" on public.order_items; create policy "Authenticated full access to order items"
on public.order_items for all to authenticated, service_role
using (true) with check (true);

drop policy if exists "Authenticated full access to customers" on public.customers; create policy "Authenticated full access to customers"
on public.customers for all to authenticated, service_role
using (true) with check (true);

drop policy if exists "Authenticated full access to suppliers" on public.suppliers; create policy "Authenticated full access to suppliers"
on public.suppliers for all to authenticated, service_role
using (true) with check (true);

-- Enable Supabase Realtime publication for orders and prescriptions
do $$ begin alter publication supabase_realtime add table public.orders; exception when duplicate_object then null; end $$;
do $$ begin alter publication supabase_realtime add table public.prescriptions; exception when duplicate_object then null; end $$;
do $$ begin alter publication supabase_realtime add table public.order_items; exception when duplicate_object then null; end $$;
do $$ begin alter publication supabase_realtime add table public.medicines; exception when duplicate_object then null; end $$;


-- Additive replacement ledger. Run only after inspecting the intended project.
-- The legacy customer website is deliberately disabled until its later release.
create schema if not exists pharmacy_private;
revoke all on schema pharmacy_private from public;
grant usage on schema pharmacy_private to authenticated;

create table if not exists pharmacy_private.members (
  user_id uuid primary key references auth.users(id),
  pharmacy_id uuid not null,
  role text not null check(role in ('owner','staff')),
  active boolean not null default true
);
create table if not exists pharmacy_private.devices (
  id uuid primary key, pharmacy_id uuid not null,
  secret_hash bytea not null,
  last_seen timestamptz,
  pending_count integer not null default 0,
  counter boolean not null default false, active boolean not null default true
);
create unique index if not exists one_pharmacy_counter on pharmacy_private.devices(pharmacy_id) where counter and active;
create sequence if not exists pharmacy_private.entity_changes;
create table if not exists pharmacy_private.entities (
  pharmacy_id uuid not null, id text not null, kind text not null,
  version integer not null check(version > 0), body jsonb not null,
  change_seq bigint not null default nextval('pharmacy_private.entity_changes'),
  primary key(pharmacy_id,id)
);
create index if not exists pharmacy_entity_delta on pharmacy_private.entities(pharmacy_id,change_seq);
create table if not exists pharmacy_private.commands (
  pharmacy_id uuid not null, id uuid not null, actor_id uuid not null,
  device_id uuid not null, operation text not null, request jsonb not null,
  received_at timestamptz not null default now(), primary key(pharmacy_id,id)
);
alter table pharmacy_private.members enable row level security;
alter table pharmacy_private.devices enable row level security;
alter table pharmacy_private.entities enable row level security;
alter table pharmacy_private.commands enable row level security;
revoke all on all tables in schema pharmacy_private from public, anon, authenticated;

create or replace function pharmacy_private.member(require_mfa boolean default true)
returns pharmacy_private.members language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  select * into m from pharmacy_private.members where user_id=auth.uid() and active;
  if m.user_id is null then raise exception 'Active staff membership required' using errcode='42501'; end if;
-- MFA check removed for simple login
  return m;
end $$;

create or replace function pharmacy_private.access(p_device uuid,p_secret text,p_pending integer default null) returns jsonb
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

create or replace function pharmacy_private.snapshot(p_device uuid,p_secret text,p_after text,p_limit integer)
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
create or replace function pharmacy_private.nonnegative(v jsonb) returns bigint
language plpgsql immutable set search_path='' as $$
declare n numeric;
begin
  if v is null or jsonb_typeof(v)<>'number' then raise exception 'Integer required' using errcode='23514'; end if;
  n := v::text::numeric;
  if n<0 or n<>trunc(n) or n>9007199254740991 then raise exception 'Invalid nonnegative integer' using errcode='23514'; end if;
  return n::bigint;
end $$;

create or replace function pharmacy_private.apply(p_command jsonb) returns jsonb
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

create or replace function public.pharmacy_access(p_device uuid,p_secret text,p_pending integer default null) returns jsonb language sql security invoker set search_path='' as $$select pharmacy_private.access(p_device,p_secret,p_pending)$$;
create or replace function public.pharmacy_health() returns boolean language sql security invoker set search_path='' as $$select (pharmacy_private.member()).active$$;
create or replace function public.pharmacy_snapshot(p_device uuid,p_secret text,p_after text default '',p_limit integer default 200) returns table(id text,kind text,body jsonb,cursor text)
language sql security invoker set search_path='' as $$select * from pharmacy_private.snapshot(p_device,p_secret,p_after,p_limit)$$;
create or replace function public.pharmacy_apply(p_command jsonb) returns jsonb language sql security invoker set search_path='' as $$select pharmacy_private.apply(p_command)$$;

create or replace function pharmacy_private.usage(p_device uuid,p_secret text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members; storage_bytes bigint;
begin
  m:=pharmacy_private.member(); perform pharmacy_private.access(p_device,p_secret);
  if m.role<>'owner' then raise exception 'Owner permission required' using errcode='42501'; end if;
  select coalesce(sum((metadata->>'size')::bigint),0) into storage_bytes from storage.objects;
  return jsonb_build_object('database_bytes',pg_database_size(current_database()),'storage_bytes',storage_bytes,
    'database_budget_bytes',524288000,'storage_budget_bytes',1073741824,'at',now());
end $$;
create or replace function public.pharmacy_usage(p_device uuid,p_secret text) returns jsonb language sql security invoker set search_path='' as $$select pharmacy_private.usage(p_device,p_secret)$$;

create or replace function pharmacy_private.file_access(path text,writing boolean) returns boolean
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
drop policy if exists pharmacy_files_read on storage.objects;
create policy pharmacy_files_read on storage.objects for select to authenticated
using(bucket_id='pharmacy_documents' and pharmacy_private.file_access(name,false));
drop policy if exists pharmacy_files_insert on storage.objects;
create policy pharmacy_files_insert on storage.objects for insert to authenticated
with check(bucket_id='pharmacy_documents' and pharmacy_private.file_access(name,true));
drop policy if exists pharmacy_files_update on storage.objects;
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


-- Explicit manual lines have no stock allocations. Existing stock validations remain in force.
create or replace function pharmacy_private.apply(p_command jsonb) returns jsonb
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
  if op is null or op not in ('catalog','supplier','draft','sale','purchase','return','payment','import','mirror','reconciliation','verify_batch','attachment','adjustment','stock_receipt') then
    raise exception 'Unsupported command' using errcode='23514'; end if;
  if op in ('sale','purchase','return','payment','import','mirror','reconciliation','verify_batch','adjustment','stock_receipt') and not d.counter then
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
      if op='sale' and l->'manual'='true'::jsonb then
        if m.role<>'owner' or nullif(trim(l->>'name'),'') is null or
          nullif(trim(l->>'manual_reason'),'') is null or nullif(product_id,'') is not null or
          pharmacy_private.nonnegative(l->'unit_price_minor')=0 or
          pharmacy_private.nonnegative(l->'unit_size')<>1 or l->'allocations' is distinct from '[]'::jsonb then
          raise exception 'Invalid manual sale item' using errcode='23514'; end if;
        continue;
      end if;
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
  elsif op='stock_receipt' then
    if doc->>'type' is distinct from 'stock_receipt' or m.role<>'owner' or
      pharmacy_private.nonnegative(doc->'quantity')=0 or pharmacy_private.nonnegative(doc->'unit_size')=0 or
      nullif(doc->>'expiry_date','') is null or (doc->>'expiry_date')::date<(p_command->>'at')::timestamptz::date then
      raise exception 'Invalid stock receipt' using errcode='23514'; end if;
    if doc->>'unit_cost_minor' is not null then perform pharmacy_private.nonnegative(doc->'unit_cost_minor'); end if;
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
    if l->'manual'='true'::jsonb and doc->'saleable'='true'::jsonb then
      raise exception 'Manual returns cannot add inventory' using errcode='23514'; end if;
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
      if op not in ('catalog','sale','purchase','return','import','verify_batch','adjustment','stock_receipt') then raise exception 'Unexpected stock change' using errcode='23514'; end if;
      perform pharmacy_private.nonnegative(rec->'price_minor');
      if rec->>'pack_price_minor' is not null then perform pharmacy_private.nonnegative(rec->'pack_price_minor'); end if;
      if rec->>'strip_price_minor' is not null then perform pharmacy_private.nonnegative(rec->'strip_price_minor'); end if;
      if pharmacy_private.nonnegative(rec->'pack_units')=0 or nullif(rec->>'name','') is null then raise exception 'Invalid product' using errcode='23514'; end if;
      if (select count(*) from jsonb_array_elements(rec->'batches'))<>(select count(distinct value->>'id') from jsonb_array_elements(rec->'batches')) then raise exception 'Duplicate batch ID' using errcode='23514'; end if;
      for b in select value from jsonb_array_elements(rec->'batches') loop
        perform pharmacy_private.nonnegative(b->'quantity');
      end loop;
      if op='catalog' and coalesce(old->'batches','[]')<>rec->'batches' then raise exception 'Catalog edit cannot change stock' using errcode='23514'; end if;
      if op='stock_receipt' then
        changed_count:=changed_count+1;
        if old is null or product_id is distinct from doc->>'product_id' or
          (old-'batches'-'version') is distinct from (rec-'batches'-'version') or
          jsonb_array_length(rec->'batches')<>jsonb_array_length(old->'batches')+1 then
          raise exception 'Invalid receipt stock effects' using errcode='23514'; end if;
        base:=pharmacy_private.nonnegative(doc->'unit_size');
        if base<>1 and base<>coalesce((old->>'pack_units')::bigint,1) and base<>coalesce((old->>'strip_units')::bigint,0) then
          raise exception 'Invalid receipt unit' using errcode='23514'; end if;
        for source_batch in select value from jsonb_array_elements(old->'batches') loop
          select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id'=source_batch->>'id';
          if source_batch is distinct from new_batch then raise exception 'Existing batch changed' using errcode='23514'; end if;
        end loop;
        select value into new_batch from jsonb_array_elements(rec->'batches') where value->>'id'=doc->>'batch_id';
        if new_batch is null or exists(select 1 from jsonb_array_elements(old->'batches') where value->>'id'=doc->>'batch_id') or
          new_batch is distinct from doc->'batch' or new_batch->>'receipt_id' is distinct from cmd::text or
          nullif(new_batch->>'batch_number','') is null or new_batch->>'expiry_date' is distinct from doc->>'expiry_date' or
          pharmacy_private.nonnegative(new_batch->'quantity')<>pharmacy_private.nonnegative(doc->'quantity')*base then
          raise exception 'Receipt batch mismatch' using errcode='23514'; end if;
        if doc->>'unit_cost_minor' is null then
          if new_batch->>'cost_minor' is not null then raise exception 'Unknown cost must remain unknown' using errcode='23514'; end if;
        elsif (new_batch->>'cost_minor')::numeric is null or
          abs((new_batch->>'cost_minor')::numeric-(doc->>'unit_cost_minor')::numeric/base)>0.000001 then
          raise exception 'Receipt cost mismatch' using errcode='23514'; end if;
      end if;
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
      elsif op not in ('sale','purchase','return','payment','reconciliation','verify_batch','adjustment','stock_receipt') or rec<>doc then raise exception 'Unexpected posted document' using errcode='23514'; end if;
      rec:=rec||jsonb_build_object('actor_id',m.user_id,'device_id',d.id);
      if op='sale' then
        rec:=jsonb_set(rec,'{lines}',(select jsonb_agg(line||jsonb_build_object('allocations',
          coalesce((select jsonb_agg(allocation||jsonb_build_object('cost_minor',
            (select batch->'cost_minor' from pharmacy_private.entities ep,
              jsonb_array_elements(ep.body->'batches') batch
              where ep.pharmacy_id=m.pharmacy_id and ep.id=line->>'product_id' and batch->>'id'=allocation->>'batch_id')))
           from jsonb_array_elements(line->'allocations') allocation),'[]'::jsonb))) from jsonb_array_elements(rec->'lines') line));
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
  if op in ('sale','purchase') and changed_count<>(select count(distinct value->>'product_id') from jsonb_array_elements(doc->'lines') where value->'manual' is distinct from 'true'::jsonb) then raise exception 'Missing stock effects' using errcode='23514'; end if;
  if op='return' and changed_count<>(case when not customer_return or (doc->>'saleable')::boolean then 1 else 0 end) then raise exception 'Missing return stock effects' using errcode='23514'; end if;
  if op in ('adjustment','verify_batch','stock_receipt') and changed_count<>1 then raise exception 'Missing batch effects' using errcode='23514'; end if;
  if op in ('sale','purchase','return','payment','reconciliation','verify_batch','adjustment','stock_receipt') and not(cmd::text=any(change_ids)) then raise exception 'Missing posted document' using errcode='23514'; end if;
  insert into pharmacy_private.commands values(m.pharmacy_id,cmd,m.user_id,d.id,op,p_command,now());
  return jsonb_build_object('id',cmd,'duplicate',false);
end $$;



-- One active stock writer. Releasing client must invalidate its local unlock first.
create table if not exists pharmacy_private.counter_transfers (
  id uuid primary key default gen_random_uuid(), pharmacy_id uuid not null,
  from_device uuid not null, expires_at timestamptz not null default now()+interval '10 minutes',
  claimed_by uuid, claimed_at timestamptz
);
alter table pharmacy_private.counter_transfers enable row level security;
revoke all on pharmacy_private.counter_transfers from public,anon,authenticated;

create or replace function pharmacy_private.release_counter(p_device uuid,p_secret text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members; d pharmacy_private.devices; ticket uuid;
begin
  m:=pharmacy_private.member();
  if m.role<>'owner' then raise exception 'Pharmacy account required' using errcode='42501'; end if;
  perform pharmacy_private.access(p_device,p_secret);
  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text,0));
  select * into d from pharmacy_private.devices where id=p_device and pharmacy_id=m.pharmacy_id and active for update;
  if not d.counter or d.pending_count<>0 then raise exception 'Synchronize the active counter first' using errcode='23514'; end if;
  update pharmacy_private.counter_transfers set expires_at=now() where pharmacy_id=m.pharmacy_id and claimed_by is null;
  insert into pharmacy_private.counter_transfers(pharmacy_id,from_device) values(m.pharmacy_id,p_device) returning id into ticket;
  update pharmacy_private.devices set counter=false where id=p_device;
  return jsonb_build_object('code',ticket,'expires_in_minutes',10);
end $$;

create or replace function pharmacy_private.claim_counter(p_device uuid,p_secret text,p_code uuid default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members; d pharmacy_private.devices; ticket pharmacy_private.counter_transfers;
begin
  m:=pharmacy_private.member();
  if m.role<>'owner' then raise exception 'Pharmacy account required' using errcode='42501'; end if;
  perform pharmacy_private.access(p_device,p_secret);
  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text,0));
  select * into d from pharmacy_private.devices where id=p_device and pharmacy_id=m.pharmacy_id and active for update;
  if d.counter then return pharmacy_private.access(p_device,p_secret); end if;
  if exists(select 1 from pharmacy_private.devices where pharmacy_id=m.pharmacy_id and counter and active) then
    raise exception 'Release the other counter before switching apps' using errcode='23514'; end if;
  if d.pending_count<>0 then raise exception 'Resolve this device pending commands first' using errcode='23514'; end if;
  if p_code is not null then
    select * into ticket from pharmacy_private.counter_transfers where id=p_code and pharmacy_id=m.pharmacy_id for update;
    if ticket.id is null or ticket.claimed_by is not null or ticket.expires_at<now() then
      raise exception 'Handover code is expired or already used' using errcode='23514'; end if;
    update pharmacy_private.counter_transfers set claimed_by=p_device,claimed_at=now() where id=p_code;
  elsif exists(select 1 from pharmacy_private.counter_transfers where pharmacy_id=m.pharmacy_id and claimed_by is null and expires_at>now()) then
    raise exception 'Enter the handover code from the previous app' using errcode='23514';
  end if;
  update pharmacy_private.devices set counter=true where id=p_device;
  return pharmacy_private.access(p_device,p_secret);
end $$;

create or replace function public.pharmacy_release_counter(p_device uuid,p_secret text) returns jsonb
language sql security invoker set search_path='' as $$select pharmacy_private.release_counter(p_device,p_secret)$$;
create or replace function public.pharmacy_claim_counter(p_device uuid,p_secret text,p_code uuid default null) returns jsonb
language sql security invoker set search_path='' as $$select pharmacy_private.claim_counter(p_device,p_secret,p_code)$$;
revoke all on function pharmacy_private.release_counter(uuid,text),pharmacy_private.claim_counter(uuid,text,uuid),
  public.pharmacy_release_counter(uuid,text),public.pharmacy_claim_counter(uuid,text,uuid) from public,anon;
grant execute on function pharmacy_private.release_counter(uuid,text),pharmacy_private.claim_counter(uuid,text,uuid),
  public.pharmacy_release_counter(uuid,text),public.pharmacy_claim_counter(uuid,text,uuid) to authenticated;


-- Simplify counter access: Allow pharmacy account to work from any device (Counter PC, Home PC, Laptop) seamlessly.

drop index if exists pharmacy_private.one_pharmacy_counter;

create or replace function pharmacy_private.access(p_device uuid,p_secret text,p_pending integer default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members; d pharmacy_private.devices;
begin
  m := pharmacy_private.member(false);
  if p_secret is null or length(p_secret)<40 then raise exception 'Device proof required' using errcode='42501'; end if;
  insert into pharmacy_private.devices(id,pharmacy_id,secret_hash,counter) 
    values(p_device,m.pharmacy_id,sha256(convert_to(p_secret,'UTF8')),true) 
    on conflict(id) do update set counter=true, active=true;
  select * into d from pharmacy_private.devices where id=p_device and pharmacy_id=m.pharmacy_id and active;
  if d.id is null or d.secret_hash<>sha256(convert_to(p_secret,'UTF8')) then raise exception 'Device is revoked or proof is invalid' using errcode='42501'; end if;
  update pharmacy_private.devices set last_seen=now(),counter=true,pending_count=case when p_pending is null then pending_count else greatest(p_pending,0) end where id=p_device;
  return jsonb_build_object(
    'user_id',m.user_id,
    'pharmacy_id',m.pharmacy_id,
    'role',m.role,
    'counter',true,
    'counter_last_seen',now(),
    'counter_pending',0
  );
end $$;

create or replace function pharmacy_private.claim_counter(p_device uuid,p_secret text,p_code uuid default null) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
  return pharmacy_private.access(p_device,p_secret);
end $$;

create or replace function pharmacy_private.release_counter(p_device uuid,p_secret text) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
  return jsonb_build_object('code','00000000-0000-0000-0000-000000000000','expires_in_minutes',60);
end $$;

-- ============================================================================
-- Migration: 20261201000000_pharmafly_schema_and_rbac.sql
-- PharmaFly-Compatible Cloud Schema, Audit Tracking, Derived Reports & RBAC
-- ============================================================================

-- 1. Extend pharmacy_private.members with email, display_name, and timestamps
alter table pharmacy_private.members
  add column if not exists email text,
  add column if not exists display_name text,
  add column if not exists created_at timestamptz not null default now(),
  add column if not exists updated_at timestamptz not null default now();

-- 2. Member lookup & Access RPC (preserves device revocation and returns role/email)
create or replace function pharmacy_private.member(require_mfa boolean default true)
returns pharmacy_private.members
language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  select * into m from pharmacy_private.members where user_id = auth.uid() and active;
  if m.user_id is null then
    raise exception 'Active staff membership required' using errcode = '42501';
  end if;
  return m;
end $$;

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
  m := pharmacy_private.member(false);
  if p_secret is null or length(p_secret) < 40 then
    raise exception 'Device proof required' using errcode = '42501';
  end if;
  insert into pharmacy_private.devices(id, pharmacy_id, secret_hash, counter, active)
  values (p_device, m.pharmacy_id, sha256(convert_to(p_secret, 'UTF8')), true, true)
  on conflict(id) do nothing;

  select * into d
  from pharmacy_private.devices
  where id = p_device and pharmacy_id = m.pharmacy_id and active;

  if d.id is null or d.secret_hash <> sha256(convert_to(p_secret, 'UTF8')) then
    raise exception 'Device is revoked or proof is invalid' using errcode = '42501';
  end if;

  update pharmacy_private.devices
  set last_seen = now(),
      counter = true,
      pending_count = case when p_pending is null then pending_count else greatest(p_pending, 0) end
  where id = p_device;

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
    'counter', true,
    'counter_last_seen', now(),
    'counter_pending', 0
  );
end $$;

-- 3. PharmaFly Cloud Projection Tables (RLS enabled, scoped to pharmacy_id)
drop view if exists
  public.takreer_el_asnaf,
  public.tkreer_el_makhzoon,
  public.takreer_enteha2_el_sala7eiia,
  public.el_mabee3at,
  public.takrer_moshtaraiat,
  public.takreer_el_nawa2es,
  public.asnaf_matba3etsh_mn_90_youm;

create table if not exists pharmacy_private.pharmafly_items (
  pharmacy_id uuid not null,
  id text not null,
  code text not null default '',
  name text not null,
  name_ar text,
  detail_name text not null default '',
  sales_price numeric(12,2) not null default 0,
  primary_vendor text not null default '',
  last_supplier text not null default '',
  discount_pct numeric(8,3) not null default 0,
  extra_discount numeric(8,3) not null default 0,
  tax numeric(8,3) not null default 0,
  category text not null default 'General',
  units_per_pack integer not null default 1,
  current_packs integer not null default 0,
  current_units integer not null default 0,
  avg_cost numeric(12,4),
  avg_cost_pct numeric(8,3),
  sales_value numeric(14,2) not null default 0,
  cost_value numeric(14,2),
  avg_profit numeric(14,2),
  profit_pct numeric(8,3),
  notes text not null default '',
  flag_t text not null default '',
  flag_n text not null default '',
  barcode text not null default '',
  min_stock_alert integer not null default 5,
  warehouse text not null default 'Main',
  created_by text,
  updated_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (pharmacy_id, id)
);
alter table pharmacy_private.pharmafly_items
  add column if not exists detail_name text not null default '',
  add column if not exists sales_value numeric(14,2) not null default 0,
  add column if not exists cost_value numeric(14,2),
  add column if not exists avg_profit numeric(14,2),
  add column if not exists profit_pct numeric(8,3),
  add column if not exists notes text not null default '',
  add column if not exists flag_t text not null default '',
  add column if not exists flag_n text not null default '',
  alter column discount_pct type numeric(8,3),
  alter column extra_discount type numeric(8,3),
  alter column tax type numeric(8,3),
  alter column avg_cost_pct type numeric(8,3);
create index if not exists pf_items_code_idx on pharmacy_private.pharmafly_items(pharmacy_id, code);
create index if not exists pf_items_barcode_idx on pharmacy_private.pharmafly_items(pharmacy_id, barcode);

create table if not exists pharmacy_private.pharmafly_batches (
  pharmacy_id uuid not null,
  id text not null,
  item_id text not null,
  item_code text not null default '',
  item_name text not null default '',
  detail_name text not null default '',
  sales_price numeric(12,2) not null default 0,
  batch_number text not null default '',
  packs integer not null default 0,
  units integer not null default 0,
  base_quantity integer not null default 0,
  actual_expiry text not null default '',
  default_expiry text not null default '',
  expiry_date date,
  sales_value numeric(14,2) not null default 0,
  cost_value numeric(14,2),
  avg_profit numeric(14,2),
  profit_pct numeric(8,3),
  primary_vendor text not null default '',
  last_supplier text not null default '',
  category text not null default 'General',
  warehouse text not null default 'Main',
  updated_at timestamptz not null default now(),
  primary key (pharmacy_id, id)
);
alter table pharmacy_private.pharmafly_batches
  add column if not exists detail_name text not null default '',
  add column if not exists sales_price numeric(12,2) not null default 0,
  add column if not exists primary_vendor text not null default '',
  add column if not exists category text not null default 'General',
  alter column profit_pct type numeric(8,3);
create index if not exists pf_batches_item_idx on pharmacy_private.pharmafly_batches(pharmacy_id, item_id);
create index if not exists pf_batches_expiry_idx on pharmacy_private.pharmafly_batches(pharmacy_id, actual_expiry);

create table if not exists pharmacy_private.pharmafly_sales (
  pharmacy_id uuid not null,
  id text not null,
  sale_id text not null default '',
  transaction_type text not null default 'مبيعات',
  payment_type text not null default 'نقدية',
  customer_id text,
  customer_name text not null default '',
  profit_1 text not null default '',
  profit_2 text not null default '',
  sale_date date,
  sale_time text not null default '',
  duration_mins numeric(8,2) default 0,
  total numeric(14,2) not null default 0,
  discount numeric(14,2) not null default 0,
  paid numeric(14,2) not null default 0,
  remaining numeric(14,2) not null default 0,
  source text not null default 'POS',
  delivery_rep text not null default '',
  user_role text not null default '',
  seller_name text not null default '',
  warehouse text not null default 'Main',
  lines jsonb not null default '[]'::jsonb,
  created_by text,
  updated_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (pharmacy_id, id)
);
alter table pharmacy_private.pharmafly_sales
  alter column profit_1 type text using coalesce(profit_1::text, ''),
  alter column profit_1 set default '',
  alter column profit_2 type text using coalesce(profit_2::text, ''),
  alter column profit_2 set default '';
create index if not exists pf_sales_date_idx on pharmacy_private.pharmafly_sales(pharmacy_id, sale_date desc);

create table if not exists pharmacy_private.pharmafly_purchases (
  pharmacy_id uuid not null,
  id text not null,
  invoice_number text not null default '',
  invoice_date date,
  operation_type text not null default 'مشتريات',
  supplier_name text not null default '',
  printed_total numeric(14,2) not null default 0,
  tax_1_pct numeric(12,3) not null default 0,
  lines jsonb not null default '[]'::jsonb,
  created_by text,
  last_modified_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (pharmacy_id, id)
);
alter table pharmacy_private.pharmafly_purchases
  alter column tax_1_pct type numeric(12,3);
create index if not exists pf_purchases_inv_idx on pharmacy_private.pharmafly_purchases(pharmacy_id, invoice_number);

alter table pharmacy_private.pharmafly_items enable row level security;
alter table pharmacy_private.pharmafly_batches enable row level security;
alter table pharmacy_private.pharmafly_sales enable row level security;
alter table pharmacy_private.pharmafly_purchases enable row level security;

revoke all on pharmacy_private.pharmafly_items, pharmacy_private.pharmafly_batches,
  pharmacy_private.pharmafly_sales, pharmacy_private.pharmafly_purchases
  from public, anon, authenticated;

-- 4. Projection Sync Helper
create or replace function pharmacy_private.sync_projection(
  p_pharmacy_id uuid,
  p_kind text,
  p_rec jsonb,
  p_actor text
) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_id text;
  v_pack integer;
  v_stock bigint := 0;
  v_packs integer := 0;
  v_units integer := 0;
  v_sales_price numeric(12,2);
  v_b jsonb;
  v_bqty integer;
  v_bp integer;
  v_bu integer;
  v_exp_date date;
  v_actual_exp text;
  v_sales_val numeric(14,2);
  v_cost_val numeric(14,2);
  v_avg_profit numeric(14,2);
  v_profit_pct numeric(8,3);
  v_item_sales_val numeric(14,2);
  v_item_cost_val numeric(14,2);
  v_item_avg_profit numeric(14,2);
  v_item_profit_pct numeric(8,3);
  v_item_avg_cost numeric(12,4);
  v_doc_type text;
  v_sale_date date;
begin
  v_id := p_rec->>'id';
  if v_id is null then return; end if;

  if p_kind = 'product' then
    v_pack := greatest(coalesce(nullif(p_rec->>'pack_units', '')::integer, 1), 1);
    select coalesce(sum(nullif(b->>'quantity', '')::bigint), 0) into v_stock
    from jsonb_array_elements(coalesce(p_rec->'batches', '[]'::jsonb)) b;
    v_packs := (v_stock / v_pack)::integer;
    v_units := (v_stock % v_pack)::integer;
    v_sales_price := coalesce(
      nullif(p_rec->>'pack_price_minor', '')::numeric / 100.0,
      (nullif(p_rec->>'price_minor', '')::numeric / 100.0) * v_pack,
      0
    );
    v_item_avg_cost := coalesce(
      nullif(p_rec->>'avg_cost', '')::numeric,
      (nullif(p_rec->>'cost_minor', '')::numeric * v_pack) / 100.0
    );
    v_item_sales_val := coalesce(
      nullif(p_rec->>'sales_value', '')::numeric,
      round((v_sales_price * (v_stock::numeric / v_pack))::numeric, 2)
    );
    v_item_cost_val := coalesce(
      nullif(p_rec->>'cost_value', '')::numeric,
      case when v_item_avg_cost is not null then round((v_item_avg_cost * (v_stock::numeric / v_pack))::numeric, 2) else null end
    );
    v_item_avg_profit := coalesce(
      nullif(p_rec->>'average_profit', '')::numeric,
      case when v_item_cost_val is not null then v_item_sales_val - v_item_cost_val else null end
    );
    v_item_profit_pct := coalesce(
      nullif(p_rec->>'profit_percent', '')::numeric,
      case when v_item_avg_profit is not null and v_item_sales_val > 0 then round(((v_item_avg_profit / v_item_sales_val) * 100.0)::numeric, 3) else null end
    );

    insert into pharmacy_private.pharmafly_items(
      pharmacy_id, id, code, name, name_ar, detail_name, sales_price,
      primary_vendor, last_supplier, discount_pct, extra_discount, tax,
      category, units_per_pack, current_packs, current_units,
      avg_cost, avg_cost_pct, sales_value, cost_value, avg_profit, profit_pct,
      notes, flag_t, flag_n, barcode, min_stock_alert, warehouse,
      created_by, updated_by, updated_at
    ) values (
      p_pharmacy_id, v_id,
      coalesce(nullif(p_rec->>'source_id', ''), v_id),
      coalesce(p_rec->>'name', ''),
      p_rec->>'name_ar',
      coalesce(p_rec->>'detail_name', ''),
      v_sales_price,
      coalesce(p_rec->>'primary_vendor', p_rec->>'supplier', p_rec->>'manufacturer', ''),
      coalesce(p_rec->>'last_supplier', p_rec->>'last_vendor', p_rec->>'supplier', ''),
      coalesce(nullif(p_rec->>'discount_pct', '')::numeric, 0),
      coalesce(nullif(p_rec->>'extra_discount', '')::numeric, 0),
      coalesce(nullif(p_rec->>'tax', '')::numeric, 0),
      coalesce(nullif(p_rec->>'category', ''), 'General'),
      v_pack, v_packs, v_units,
      v_item_avg_cost,
      nullif(p_rec->>'avg_cost_pct', '')::numeric,
      v_item_sales_val, v_item_cost_val, v_item_avg_profit, v_item_profit_pct,
      coalesce(p_rec->>'notes', ''),
      coalesce(p_rec->>'flag_t', ''),
      coalesce(p_rec->>'flag_n', ''),
      coalesce(p_rec->>'barcode', ''),
      coalesce(nullif(p_rec->>'min_stock_alert', '')::integer, 5),
      coalesce(nullif(p_rec->>'warehouse', ''), 'Main'),
      coalesce(nullif(p_rec->>'created_by', ''), p_actor),
      p_actor,
      now()
    )
    on conflict (pharmacy_id, id) do update set
      code = excluded.code,
      name = excluded.name,
      name_ar = excluded.name_ar,
      detail_name = excluded.detail_name,
      sales_price = excluded.sales_price,
      primary_vendor = excluded.primary_vendor,
      last_supplier = excluded.last_supplier,
      discount_pct = excluded.discount_pct,
      extra_discount = excluded.extra_discount,
      tax = excluded.tax,
      category = excluded.category,
      units_per_pack = excluded.units_per_pack,
      current_packs = excluded.current_packs,
      current_units = excluded.current_units,
      avg_cost = coalesce(excluded.avg_cost, pharmacy_private.pharmafly_items.avg_cost),
      avg_cost_pct = coalesce(excluded.avg_cost_pct, pharmacy_private.pharmafly_items.avg_cost_pct),
      sales_value = excluded.sales_value,
      cost_value = coalesce(excluded.cost_value, pharmacy_private.pharmafly_items.cost_value),
      avg_profit = coalesce(excluded.avg_profit, pharmacy_private.pharmafly_items.avg_profit),
      profit_pct = coalesce(excluded.profit_pct, pharmacy_private.pharmafly_items.profit_pct),
      notes = excluded.notes,
      flag_t = excluded.flag_t,
      flag_n = excluded.flag_n,
      barcode = excluded.barcode,
      min_stock_alert = excluded.min_stock_alert,
      warehouse = excluded.warehouse,
      updated_by = excluded.updated_by,
      updated_at = now();

    delete from pharmacy_private.pharmafly_batches where pharmacy_id = p_pharmacy_id and item_id = v_id;
    for v_b in select value from jsonb_array_elements(coalesce(p_rec->'batches', '[]'::jsonb)) loop
      v_bqty := coalesce(nullif(v_b->>'quantity', '')::integer, 0);
      v_bp := v_bqty / v_pack;
      v_bu := v_bqty % v_pack;
      v_exp_date := null;
      if coalesce(v_b->>'expiry_date', '') ~ '^\d{4}-\d{2}-\d{2}$' then
        v_exp_date := (v_b->>'expiry_date')::date;
      end if;
      v_actual_exp := coalesce(
        nullif(v_b->>'actual_expiry', ''),
        case when v_exp_date is not null then to_char(v_exp_date, 'YYYY/MM') else '' end
      );
      v_sales_val := coalesce(
        nullif(v_b->>'sales_value', '')::numeric,
        round((v_sales_price * (v_bqty::numeric / v_pack))::numeric, 2)
      );
      v_cost_val := coalesce(
        nullif(v_b->>'cost_value', '')::numeric,
        case when nullif(v_b->>'cost_minor', '') is not null then round(((v_b->>'cost_minor')::numeric * v_bqty / 100.0)::numeric, 2) else null end
      );
      v_avg_profit := case when v_cost_val is not null then v_sales_val - v_cost_val else null end;
      v_profit_pct := case when v_avg_profit is not null and v_sales_val > 0 then round(((v_avg_profit / v_sales_val) * 100.0)::numeric, 3) else null end;

      insert into pharmacy_private.pharmafly_batches(
        pharmacy_id, id, item_id, item_code, item_name, detail_name, sales_price, batch_number,
        packs, units, base_quantity, actual_expiry, default_expiry, expiry_date,
        sales_value, cost_value, avg_profit, profit_pct, primary_vendor, last_supplier, category, warehouse, updated_at
      ) values (
        p_pharmacy_id,
        coalesce(v_b->>'id', v_id || '-b'),
        v_id,
        coalesce(nullif(p_rec->>'source_id', ''), v_id),
        coalesce(p_rec->>'name', ''),
        coalesce(nullif(p_rec->>'detail_name', ''), p_rec->>'name', ''),
        v_sales_price,
        coalesce(v_b->>'batch_number', ''),
        v_bp, v_bu, v_bqty,
        v_actual_exp,
        coalesce(nullif(v_b->>'default_expiry', ''), v_actual_exp),
        v_exp_date,
        v_sales_val, v_cost_val, v_avg_profit, v_profit_pct,
        coalesce(p_rec->>'primary_vendor', p_rec->>'supplier', ''),
        coalesce(v_b->>'last_supplier', p_rec->>'last_supplier', p_rec->>'supplier', ''),
        coalesce(nullif(p_rec->>'category', ''), 'General'),
        coalesce(nullif(v_b->>'warehouse', ''), nullif(p_rec->>'warehouse', ''), 'Main'),
        now()
      )
      on conflict (pharmacy_id, id) do update set
        detail_name = excluded.detail_name,
        sales_price = excluded.sales_price,
        packs = excluded.packs,
        units = excluded.units,
        base_quantity = excluded.base_quantity,
        actual_expiry = excluded.actual_expiry,
        default_expiry = excluded.default_expiry,
        expiry_date = excluded.expiry_date,
        sales_value = excluded.sales_value,
        cost_value = excluded.cost_value,
        avg_profit = excluded.avg_profit,
        profit_pct = excluded.profit_pct,
        primary_vendor = excluded.primary_vendor,
        last_supplier = excluded.last_supplier,
        category = excluded.category,
        warehouse = excluded.warehouse,
        updated_at = now();
    end loop;

  elsif p_kind = 'document' then
    v_doc_type := p_rec->>'type';
    if v_doc_type in ('sale', 'customer_return', 'pharmafly_sale') then
      v_sale_date := coalesce(
        case when coalesce(p_rec->>'sale_date', '') ~ '^\d{4}-\d{2}-\d{2}' then left(p_rec->>'sale_date', 10)::date else null end,
        case when coalesce(p_rec->>'at', '') ~ '^\d{4}-\d{2}-\d{2}' then left(p_rec->>'at', 10)::date else null end
      );
      insert into pharmacy_private.pharmafly_sales(
        pharmacy_id, id, sale_id, transaction_type, payment_type,
        customer_id, customer_name, profit_1, profit_2,
        sale_date, sale_time, duration_mins, total, discount, paid, remaining,
        source, delivery_rep, user_role, seller_name, warehouse, lines,
        created_by, updated_by, updated_at
      ) values (
        p_pharmacy_id, v_id,
        coalesce(nullif(p_rec->>'sale_id', ''), nullif(p_rec->>'reference', ''), v_id),
        coalesce(nullif(p_rec->>'transaction_type', ''), case when v_doc_type = 'customer_return' then 'مرتجعات' else 'مبيعات' end),
        coalesce(nullif(p_rec->>'payment_type', ''), nullif(p_rec->>'method', ''), 'نقدية'),
        coalesce(p_rec->>'customer_id', p_rec->>'party_id'),
        coalesce(p_rec->>'customer_name', ''),
        coalesce(p_rec->>'profit_1', ''),
        coalesce(p_rec->>'profit_2', ''),
        v_sale_date,
        coalesce(p_rec->>'sale_time', ''),
        coalesce(nullif(p_rec->>'duration_mins', '')::numeric, 0),
        coalesce(nullif(p_rec->>'total', '')::numeric, nullif(p_rec->>'total_minor', '')::numeric / 100.0, 0),
        coalesce(nullif(p_rec->>'discount', '')::numeric, nullif(p_rec->>'discount_minor', '')::numeric / 100.0, 0),
        coalesce(nullif(p_rec->>'paid', '')::numeric, nullif(p_rec->>'paid_minor', '')::numeric / 100.0, 0),
        coalesce(nullif(p_rec->>'remaining', '')::numeric, nullif(p_rec->>'remaining_minor', '')::numeric / 100.0, 0),
        coalesce(nullif(p_rec->>'source', ''), 'POS'),
        coalesce(p_rec->>'delivery_rep', ''),
        coalesce(p_rec->>'user_role', ''),
        coalesce(p_rec->>'seller_name', p_rec->>'seller', ''),
        coalesce(nullif(p_rec->>'warehouse', ''), 'Main'),
        coalesce(p_rec->'lines', '[]'::jsonb),
        coalesce(nullif(p_rec->>'created_by', ''), p_actor),
        coalesce(nullif(p_rec->>'updated_by', ''), p_actor),
        now()
      )
      on conflict (pharmacy_id, id) do update set
        sale_id = excluded.sale_id,
        transaction_type = excluded.transaction_type,
        payment_type = excluded.payment_type,
        customer_id = excluded.customer_id,
        customer_name = excluded.customer_name,
        profit_1 = excluded.profit_1,
        profit_2 = excluded.profit_2,
        sale_date = excluded.sale_date,
        sale_time = excluded.sale_time,
        duration_mins = excluded.duration_mins,
        total = excluded.total,
        discount = excluded.discount,
        paid = excluded.paid,
        remaining = excluded.remaining,
        source = excluded.source,
        delivery_rep = excluded.delivery_rep,
        user_role = excluded.user_role,
        seller_name = excluded.seller_name,
        warehouse = excluded.warehouse,
        lines = excluded.lines,
        updated_by = excluded.updated_by,
        updated_at = now();

    elsif v_doc_type in ('purchase', 'supplier_return', 'pharmafly_purchase') then
      v_sale_date := coalesce(
        case when coalesce(p_rec->>'invoice_date', '') ~ '^\d{4}-\d{2}-\d{2}' then left(p_rec->>'invoice_date', 10)::date else null end,
        case when coalesce(p_rec->>'at', '') ~ '^\d{4}-\d{2}-\d{2}' then left(p_rec->>'at', 10)::date else null end
      );
      insert into pharmacy_private.pharmafly_purchases(
        pharmacy_id, id, invoice_number, invoice_date, operation_type,
        supplier_name, printed_total, tax_1_pct, lines,
        created_by, last_modified_by, updated_at
      ) values (
        p_pharmacy_id, v_id,
        coalesce(nullif(p_rec->>'invoice_number', ''), nullif(p_rec->>'reference', ''), v_id),
        v_sale_date,
        coalesce(nullif(p_rec->>'operation_type', ''), case when v_doc_type = 'supplier_return' then 'مرتجع مشتريات' else 'مشتريات' end),
        coalesce(p_rec->>'supplier_name', p_rec->>'supplier', ''),
        coalesce(nullif(p_rec->>'printed_total', '')::numeric, nullif(p_rec->>'printed_total_minor', '')::numeric / 100.0, nullif(p_rec->>'total_minor', '')::numeric / 100.0, 0),
        coalesce(nullif(p_rec->>'tax_1_pct', '')::numeric, nullif(p_rec->>'tax_1_pct_minor', '')::numeric / 100.0, nullif(p_rec->>'tax_minor', '')::numeric / 100.0, 0),
        coalesce(p_rec->'lines', '[]'::jsonb),
        coalesce(nullif(p_rec->>'created_by', ''), p_actor),
        coalesce(nullif(p_rec->>'last_modified_by', ''), nullif(p_rec->>'updated_by', ''), p_actor),
        now()
      )
      on conflict (pharmacy_id, id) do update set
        invoice_number = excluded.invoice_number,
        invoice_date = excluded.invoice_date,
        operation_type = excluded.operation_type,
        supplier_name = excluded.supplier_name,
        printed_total = excluded.printed_total,
        tax_1_pct = excluded.tax_1_pct,
        lines = excluded.lines,
        last_modified_by = excluded.last_modified_by,
        updated_at = now();
    end if;
  end if;
end $$;

-- 5. Updated snapshot RPC (strips cost/profit for staff and shares shortage_request drafts)
create or replace function pharmacy_private.snapshot(
  p_device uuid,
  p_secret text,
  p_after text,
  p_limit integer
)
returns table(id text, kind text, body jsonb, cursor text)
language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  m := pharmacy_private.member();
  perform pharmacy_private.access(p_device, p_secret);
  return query
  select
    e.id,
    e.kind,
    case
      when m.role = 'staff' and e.kind = 'product' then
        (e.body - 'cost_minor' - 'cost_price' - 'cost_value' - 'avg_cost' - 'avg_cost_pct'
                - 'average_profit' - 'avg_profit' - 'profit_margin' - 'profit_percent' - 'profit_pct'
                - 'discount_pct' - 'extra_discount')
        || jsonb_build_object(
          'batches',
          coalesce(
            (select jsonb_agg(b - 'cost_minor' - 'cost_value' - 'avg_profit' - 'profit_pct')
             from jsonb_array_elements(coalesce(e.body->'batches', '[]'::jsonb)) b),
            '[]'::jsonb
          )
        )
      when m.role = 'staff' and e.kind = 'document' and e.body->>'type' = 'sale' then
        e.body || jsonb_build_object(
          'lines',
          coalesce(
            (select jsonb_agg(
               l || jsonb_build_object(
                 'allocations',
                 coalesce((select jsonb_agg(a - 'cost_minor') from jsonb_array_elements(coalesce(l->'allocations', '[]'::jsonb)) a), '[]'::jsonb)
               )
             ) from jsonb_array_elements(coalesce(e.body->'lines', '[]'::jsonb)) l),
            '[]'::jsonb
          )
        )
      else e.body
    end,
    e.change_seq::text
  from pharmacy_private.entities e
  where e.pharmacy_id = m.pharmacy_id
    and e.change_seq > coalesce(nullif(p_after, ''), '0')::bigint
    and (
      m.role = 'owner'
      or e.kind in ('product', 'customer')
      or (e.kind = 'draft' and e.body->>'type' = 'shortage_request')
      or (e.kind = 'document' and e.body->>'actor_id' = m.user_id::text and e.body->>'type' in ('sale', 'customer_return', 'customer_payment'))
    )
  order by e.change_seq
  limit least(greatest(p_limit, 1), 200);
end $$;

-- 6. Updated apply RPC (adds pharmafly_import upsert, staff shortage_request, audit stamping, projection sync)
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
  v_actor_label text;
  v_shortage_only boolean := false;
begin
  m := pharmacy_private.member();
  v_actor_label := coalesce(nullif(m.display_name, ''), nullif(m.email, ''), nullif(auth.jwt()->>'email', ''), m.user_id::text);
  cmd := (p_command->>'id')::uuid;
  op := p_command->>'operation';
  doc := p_command->'document';

  if p_command->>'actor_id' is distinct from m.user_id::text then
    raise exception 'Actor mismatch' using errcode = '42501';
  end if;
  select * into d from pharmacy_private.devices
  where id = (p_command->>'device_id')::uuid and pharmacy_id = m.pharmacy_id and active;
  if d.id is null or d.secret_hash is distinct from sha256(convert_to(p_command->>'device_proof', 'UTF8')) then
    raise exception 'Device not authorized' using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text, 0));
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
    v_shortage_only := not exists(
      select 1 from jsonb_array_elements(p_command->'changes') c
      where c->>'kind' is distinct from 'draft' or (c->'record'->>'type') is distinct from 'shortage_request'
    );
  end if;

  if m.role <> 'owner' and op not in ('sale','return','payment','mirror') and not (op = 'draft' and v_shortage_only) then
    raise exception 'Owner permission required' using errcode = '42501';
  end if;

  -- Fast batched PharmaFly Upsert Import (Owner only)
  if op = 'pharmafly_import' then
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
      elsif ch->>'kind' = 'document' then
        if rec->>'type' not in ('pharmafly_sale','pharmafly_purchase','opening_balance','historical_archive') then
          raise exception 'Invalid PharmaFly document type' using errcode = '23514';
        end if;
      end if;

      select body, version into old, bv from pharmacy_private.entities where pharmacy_id = m.pharmacy_id and id = product_id;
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
    return jsonb_build_object('id', cmd, 'duplicate', false, 'upserted', array_length(change_ids, 1));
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

-- 7. Derived Cloud Report RPCs (Scoped to pharmacy_id, RBAC-enforced)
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
  m := pharmacy_private.member(false);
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
  m := pharmacy_private.member(false);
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
  m := pharmacy_private.member(false);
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

-- 8. Owner-Only Staff Management RPCs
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
  m := pharmacy_private.member(false);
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
  m := pharmacy_private.member(false);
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

revoke all on function
  pharmacy_private.sync_projection(uuid, text, jsonb, text),
  public.pharmacy_report_shortages(),
  public.pharmacy_report_stagnant_90d(),
  public.pharmacy_report_expiry_grouped(),
  public.pharmacy_list_members(),
  public.pharmacy_upsert_member(text, text, boolean, text)
from public, anon;

grant execute on function
  public.pharmacy_report_shortages(),
  public.pharmacy_report_stagnant_90d(),
  public.pharmacy_report_expiry_grouped(),
  public.pharmacy_list_members(),
  public.pharmacy_upsert_member(text, text, boolean, text)
to authenticated;

-- 9. Exact 1:1 PharmaFly-Labeled Views (RBAC & pharmacy-scoped via security_barrier)
create view public.takreer_el_asnaf with (security_barrier = true) as
select
  i.code as "كود",
  i.name as "اسم الصنف",
  i.sales_price as "سعر البيع",
  i.primary_vendor as "اسم المورد",
  case when m.role = 'owner' then i.discount_pct else null end as "نسبة الخصم",
  case when m.role = 'owner' then i.extra_discount else null end as "خصم اضافى",
  i.tax as "الضريبة",
  i.category as "تصنيف الصنف",
  i.units_per_pack as "عدد الاجزاء",
  (i.current_packs::text || ':' || i.current_units::text) as "الرصيد الحالى",
  case when m.role = 'owner' then i.avg_cost else null end as "متوسط التكلفة",
  case when m.role = 'owner' then i.avg_cost_pct else null end as "%متوسط التكلفة",
  i.barcode as "الباركود الدولى"
from pharmacy_private.pharmafly_items i
join pharmacy_private.members m
  on m.pharmacy_id = i.pharmacy_id and m.user_id = auth.uid() and m.active;

create view public.tkreer_el_makhzoon with (security_barrier = true) as
select
  i.code as "ID",
  i.name as "Name",
  i.sales_price as "Sales Price",
  i.current_packs as "Packs",
  i.current_units as "Units",
  i.primary_vendor as "Primary Vendor",
  i.category as "Category",
  i.sales_value as "Sales Value",
  case when m.role = 'owner' then i.cost_value else null end as "Cost Value",
  case when m.role = 'owner' then i.avg_profit else null end as "Average Profit",
  case when m.role = 'owner' then i.profit_pct else null end as "نسبة المكسب",
  i.last_supplier as "اخر مورد",
  i.warehouse as "المخزن"
from pharmacy_private.pharmafly_items i
join pharmacy_private.members m
  on m.pharmacy_id = i.pharmacy_id and m.user_id = auth.uid() and m.active;

create view public.takreer_enteha2_el_sala7eiia with (security_barrier = true) as
select
  b.item_code as "ID",
  b.item_name as "اسم الصنف",
  b.detail_name as "اسم الصنف التفصيلى",
  b.sales_price as "سعر البيع",
  b.actual_expiry as "الصلاحية الفعلية",
  b.packs as "العبوات",
  b.units as "الوحدات",
  b.sales_value as "القيمة",
  b.primary_vendor as "المورد الأساسى",
  b.category as "فئة التصنيف",
  b.warehouse as "المخزن",
  b.default_expiry as "الصلاحية الافتراضية"
from pharmacy_private.pharmafly_batches b
join pharmacy_private.members m
  on m.pharmacy_id = b.pharmacy_id and m.user_id = auth.uid() and m.active;

create view public.el_mabee3at with (security_barrier = true) as
select
  s.sale_id as "كود البيع",
  s.transaction_type as "مبيعات؟",
  s.payment_type as "نوعية البيع",
  s.customer_id as "كود العميل",
  s.customer_name as "اسم العميل",
  s.profit_1 as "المنتسب 1",
  s.profit_2 as "المنتسب 2",
  s.sale_date as "التاريخ",
  s.sale_time as "الوقت",
  s.duration_mins as "الوقت بالدقائق لانهاء العملية",
  s.total as "المجموع",
  s.discount as "الخصم",
  s.paid as "المدفوع",
  s.remaining as "الباقى",
  s.source as "بواسطة",
  s.delivery_rep as "مندوب توصيل الطلبات",
  s.user_role as "المستخدم",
  s.seller_name as "اسم البائع",
  s.warehouse as "المخزن"
from pharmacy_private.pharmafly_sales s
join pharmacy_private.members m
  on m.pharmacy_id = s.pharmacy_id and m.user_id = auth.uid() and m.active
where m.role = 'owner' or s.created_by = coalesce(nullif(m.display_name, ''), nullif(m.email, ''), m.user_id::text);

create view public.takrer_moshtaraiat with (security_barrier = true) as
select
  p.invoice_number as "رقم الفاتورة",
  p.invoice_date as "تاريخ الفاتورة",
  p.operation_type as "العملية",
  p.supplier_name as "اسم المورد",
  p.printed_total as "المجموع المطبوع",
  p.tax_1_pct as "1% ضريبة",
  p.created_by as "اول ادخال للفاتورة كان بواسطة",
  p.last_modified_by as "اخر تعديل للفاتورة بواسطة"
from pharmacy_private.pharmafly_purchases p
join pharmacy_private.members m
  on m.pharmacy_id = p.pharmacy_id and m.user_id = auth.uid() and m.active
where m.role = 'owner';

create view public.takreer_el_nawa2es with (security_barrier = true) as
with last_p as (
  select distinct on (p.pharmacy_id, l->>'product_id')
    p.pharmacy_id,
    l->>'product_id' as item_id,
    p.supplier_name,
    coalesce(nullif(l->>'discount_pct', '')::numeric, 0) as disc_pct
  from pharmacy_private.pharmafly_purchases p,
    jsonb_array_elements(p.lines) l
  order by p.pharmacy_id, l->>'product_id', p.invoice_date desc nulls last, p.updated_at desc
)
select
  i.code as "الكود",
  i.name as "الاسم",
  greatest(0, ceil((i.min_stock_alert * 2)::numeric / greatest(i.units_per_pack, 1)) - (i.current_packs::numeric + i.current_units::numeric / greatest(i.units_per_pack, 1))) as "المطلوب",
  i.flag_t as "ط",
  i.sales_price as "السعر",
  round((i.current_packs::numeric + i.current_units::numeric / greatest(i.units_per_pack, 1))::numeric, 2) as "الموجود",
  round((i.min_stock_alert::numeric * 2 / greatest(i.units_per_pack, 1))::numeric, 2) as "المتوسط",
  i.primary_vendor as "المورد",
  i.notes as "ملاحظات",
  i.flag_n as "ن",
  coalesce(lp.supplier_name, i.last_supplier, '') as "اخر شراء",
  case when m.role = 'owner' then coalesce(lp.disc_pct, i.discount_pct, 0) else null end as "نسبة خصم اخر شراء"
from pharmacy_private.pharmafly_items i
join pharmacy_private.members m
  on m.pharmacy_id = i.pharmacy_id and m.user_id = auth.uid() and m.active
left join last_p lp
  on lp.pharmacy_id = i.pharmacy_id and lp.item_id = i.id
where (i.current_packs * i.units_per_pack + i.current_units) <= i.min_stock_alert;

create view public.asnaf_matba3etsh_mn_90_youm with (security_barrier = true) as
with recent_sold as (
  select distinct
    s.pharmacy_id,
    coalesce(l->>'product_id', l->>'code', '') as item_ref
  from pharmacy_private.pharmafly_sales s,
    jsonb_array_elements(s.lines) l
  where s.sale_date >= (current_date - interval '90 days')
)
select
  i.code as "ID",
  i.name as "Name",
  i.sales_price as "SalesPrice",
  round((i.current_packs::numeric + i.current_units::numeric / greatest(i.units_per_pack, 1))::numeric, 2) as "Qnt",
  round((i.sales_price * (i.current_packs::numeric + i.current_units::numeric / greatest(i.units_per_pack, 1)))::numeric, 2) as "القيمة",
  i.primary_vendor as "المورد",
  i.category as "فئة التصنيف"
from pharmacy_private.pharmafly_items i
join pharmacy_private.members m
  on m.pharmacy_id = i.pharmacy_id and m.user_id = auth.uid() and m.active
where m.role = 'owner'
  and (i.current_packs * i.units_per_pack + i.current_units) > 0
  and not exists (
    select 1 from recent_sold rs
    where rs.pharmacy_id = i.pharmacy_id
      and (rs.item_ref = i.id or rs.item_ref = i.code)
  );

revoke all on
  public.takreer_el_asnaf,
  public.tkreer_el_makhzoon,
  public.takreer_enteha2_el_sala7eiia,
  public.el_mabee3at,
  public.takrer_moshtaraiat,
  public.takreer_el_nawa2es,
  public.asnaf_matba3etsh_mn_90_youm
from public, anon;

grant select on
  public.takreer_el_asnaf,
  public.tkreer_el_makhzoon,
  public.takreer_enteha2_el_sala7eiia,
  public.el_mabee3at,
  public.takrer_moshtaraiat,
  public.takreer_el_nawa2es,
  public.asnaf_matba3etsh_mn_90_youm
to authenticated;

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

-- ============================================================================
-- Seed Initial Pharmacy Owner (Run once after creating your Owner user in Supabase Auth)
-- Replace <OWNER_AUTH_USER_UUID> with your user's UUID from Authentication -> Users
-- ============================================================================
-- insert into pharmacy_private.members (user_id, pharmacy_id, role, active, email, display_name)
-- values (
--   '<OWNER_AUTH_USER_UUID>'::uuid,
--   '11111111-1111-1111-1111-111111111111'::uuid,
--   'owner',
--   true,
--   'owner@example.com',
--   'Pharmacy Manager'
-- )
-- on conflict (user_id) do update set role = 'owner', active = true;


-- ============================================================================
-- Migration: 20261204000000_smart_nawakes_and_vendor_invoice_importer.sql
-- Smart Nawakes & Vendor Invoice Importer:
--   1. pharmacy_private.invoice_imports audit table + pharmacy_private.nawakes projection
--   2. Sync projection extension for shortage_request drafts & invoice_import records
--   3. Atomic smart_invoice_import operation in pharmacy_private.apply()
--   4. Read RPC public.pharmacy_list_invoice_imports() with MFA/RBAC enforcement
-- ============================================================================

-- 1. Audit table for Smart Nawakes & Vendor Invoice Imports
create table if not exists pharmacy_private.invoice_imports (
  pharmacy_id uuid not null,
  id uuid not null,
  import_mode text not null check (import_mode in ('nawakes', 'vendor_invoice')),
  vendor_name text not null default '',
  invoice_reference text not null default '',
  file_name text not null default '',
  source_kind text not null default 'spreadsheet' check (source_kind in ('spreadsheet', 'image')),
  imported_by uuid not null,
  imported_by_label text not null default '',
  device_id uuid not null,
  total_items integer not null default 0 check (total_items >= 0),
  total_units integer not null default 0 check (total_units >= 0),
  total_bonus integer not null default 0 check (total_bonus >= 0),
  total_net_minor bigint not null default 0 check (total_net_minor >= 0),
  price_change_count integer not null default 0 check (price_change_count >= 0),
  short_dated_count integer not null default 0 check (short_dated_count >= 0),
  new_items_created integer not null default 0 check (new_items_created >= 0),
  nawakes_fulfilled integer not null default 0 check (nawakes_fulfilled >= 0),
  summary jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  primary key (pharmacy_id, id)
);

create index if not exists invoice_imports_created_idx
  on pharmacy_private.invoice_imports(pharmacy_id, created_at desc);

alter table pharmacy_private.invoice_imports enable row level security;
revoke all on pharmacy_private.invoice_imports from public, anon, authenticated;

-- 2. Structured Nawakes (Shortages) table synchronized from shortage_request drafts
create table if not exists pharmacy_private.nawakes (
  pharmacy_id uuid not null,
  id text not null,
  product_id text,
  code text not null default '',
  name text not null,
  requested_qty numeric(12,3) not null default 0 check (requested_qty >= 0),
  preferred_vendor text not null default '',
  public_price numeric(12,2),
  status text not null default 'open' check (status in ('open', 'fulfilled', 'cleared')),
  notes text not null default '',
  source_import_id uuid,
  fulfilled_by_import_id uuid,
  fulfilled_at timestamptz,
  created_by text,
  updated_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (pharmacy_id, id)
);

create index if not exists nawakes_status_idx
  on pharmacy_private.nawakes(pharmacy_id, status, updated_at desc);

alter table pharmacy_private.nawakes enable row level security;
revoke all on pharmacy_private.nawakes from public, anon, authenticated;

-- Backfill existing shortage_request drafts into pharmacy_private.nawakes
insert into pharmacy_private.nawakes (
  pharmacy_id, id, product_id, code, name, requested_qty, preferred_vendor,
  status, notes, created_by, updated_by, updated_at
)
select
  e.pharmacy_id,
  e.id,
  nullif(e.body->>'product_id', ''),
  coalesce(e.body->>'code', ''),
  coalesce(nullif(e.body->>'name', ''), 'Unnamed item'),
  greatest(0, coalesce(nullif(e.body->>'requested', '')::numeric, 0)),
  coalesce(e.body->>'supplier', e.body->>'preferred_vendor', ''),
  case
    when coalesce((e.body->>'fulfilled')::boolean, false) then 'fulfilled'
    when coalesce(nullif(e.body->>'requested', '')::numeric, 0) <= 0 then 'cleared'
    else 'open'
  end,
  coalesce(e.body->>'notes', ''),
  e.body->>'created_by',
  e.body->>'updated_by',
  now()
from pharmacy_private.entities e
where e.kind = 'draft' and e.body->>'type' = 'shortage_request'
on conflict (pharmacy_id, id) do nothing;

-- 3. Extend sync_projection to maintain pharmacy_private.nawakes alongside PharmaFly projections
create or replace function pharmacy_private.sync_projection(
  p_pharmacy_id uuid,
  p_kind text,
  p_rec jsonb,
  p_actor text
) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_id text;
  v_pack integer;
  v_stock bigint := 0;
  v_packs integer := 0;
  v_units integer := 0;
  v_sales_price numeric(12,2);
  v_b jsonb;
  v_bqty integer;
  v_bp integer;
  v_bu integer;
  v_exp_date date;
  v_actual_exp text;
  v_sales_val numeric(14,2);
  v_cost_val numeric(14,2);
  v_avg_profit numeric(14,2);
  v_profit_pct numeric(8,3);
  v_item_sales_val numeric(14,2);
  v_item_cost_val numeric(14,2);
  v_item_avg_profit numeric(14,2);
  v_item_profit_pct numeric(8,3);
  v_item_avg_cost numeric(12,4);
  v_doc_type text;
  v_sale_date date;
  v_req_qty numeric(12,3);
  v_status text;
begin
  v_id := p_rec->>'id';
  if v_id is null then return; end if;

  if p_kind = 'product' then
    v_pack := greatest(coalesce(nullif(p_rec->>'pack_units', '')::integer, 1), 1);
    select coalesce(sum(nullif(b->>'quantity', '')::bigint), 0) into v_stock
    from jsonb_array_elements(coalesce(p_rec->'batches', '[]'::jsonb)) b;
    v_packs := (v_stock / v_pack)::integer;
    v_units := (v_stock % v_pack)::integer;
    v_sales_price := coalesce(
      nullif(p_rec->>'pack_price_minor', '')::numeric / 100.0,
      (nullif(p_rec->>'price_minor', '')::numeric / 100.0) * v_pack,
      0
    );
    v_item_avg_cost := coalesce(
      nullif(p_rec->>'avg_cost', '')::numeric,
      (nullif(p_rec->>'cost_minor', '')::numeric * v_pack) / 100.0
    );
    v_item_sales_val := coalesce(
      nullif(p_rec->>'sales_value', '')::numeric,
      round((v_sales_price * (v_stock::numeric / v_pack))::numeric, 2)
    );
    v_item_cost_val := coalesce(
      nullif(p_rec->>'cost_value', '')::numeric,
      case when v_item_avg_cost is not null then round((v_item_avg_cost * (v_stock::numeric / v_pack))::numeric, 2) else null end
    );
    v_item_avg_profit := coalesce(
      nullif(p_rec->>'average_profit', '')::numeric,
      case when v_item_cost_val is not null then v_item_sales_val - v_item_cost_val else null end
    );
    v_item_profit_pct := coalesce(
      nullif(p_rec->>'profit_percent', '')::numeric,
      case when v_item_avg_profit is not null and v_item_sales_val > 0 then round(((v_item_avg_profit / v_item_sales_val) * 100.0)::numeric, 3) else null end
    );

    insert into pharmacy_private.pharmafly_items(
      pharmacy_id, id, code, name, name_ar, detail_name, sales_price,
      primary_vendor, last_supplier, discount_pct, extra_discount, tax,
      category, units_per_pack, current_packs, current_units,
      avg_cost, avg_cost_pct, sales_value, cost_value, avg_profit, profit_pct,
      notes, flag_t, flag_n, barcode, min_stock_alert, warehouse,
      created_by, updated_by, updated_at
    ) values (
      p_pharmacy_id, v_id,
      coalesce(nullif(p_rec->>'source_id', ''), v_id),
      coalesce(p_rec->>'name', ''),
      p_rec->>'name_ar',
      coalesce(p_rec->>'detail_name', ''),
      v_sales_price,
      coalesce(p_rec->>'primary_vendor', p_rec->>'supplier', p_rec->>'manufacturer', ''),
      coalesce(p_rec->>'last_supplier', p_rec->>'last_vendor', p_rec->>'supplier', ''),
      coalesce(nullif(p_rec->>'discount_pct', '')::numeric, 0),
      coalesce(nullif(p_rec->>'extra_discount', '')::numeric, 0),
      coalesce(nullif(p_rec->>'tax', '')::numeric, 0),
      coalesce(nullif(p_rec->>'category', ''), 'General'),
      v_pack, v_packs, v_units,
      v_item_avg_cost,
      nullif(p_rec->>'avg_cost_pct', '')::numeric,
      v_item_sales_val, v_item_cost_val, v_item_avg_profit, v_item_profit_pct,
      coalesce(p_rec->>'notes', ''),
      coalesce(p_rec->>'flag_t', ''),
      coalesce(p_rec->>'flag_n', ''),
      coalesce(p_rec->>'barcode', ''),
      coalesce(nullif(p_rec->>'min_stock_alert', '')::integer, 5),
      coalesce(nullif(p_rec->>'warehouse', ''), 'Main'),
      coalesce(nullif(p_rec->>'created_by', ''), p_actor),
      p_actor,
      now()
    )
    on conflict (pharmacy_id, id) do update set
      code = excluded.code,
      name = excluded.name,
      name_ar = excluded.name_ar,
      detail_name = excluded.detail_name,
      sales_price = excluded.sales_price,
      primary_vendor = excluded.primary_vendor,
      last_supplier = excluded.last_supplier,
      discount_pct = excluded.discount_pct,
      extra_discount = excluded.extra_discount,
      tax = excluded.tax,
      category = excluded.category,
      units_per_pack = excluded.units_per_pack,
      current_packs = excluded.current_packs,
      current_units = excluded.current_units,
      avg_cost = coalesce(excluded.avg_cost, pharmacy_private.pharmafly_items.avg_cost),
      avg_cost_pct = coalesce(excluded.avg_cost_pct, pharmacy_private.pharmafly_items.avg_cost_pct),
      sales_value = excluded.sales_value,
      cost_value = coalesce(excluded.cost_value, pharmacy_private.pharmafly_items.cost_value),
      avg_profit = coalesce(excluded.avg_profit, pharmacy_private.pharmafly_items.avg_profit),
      profit_pct = coalesce(excluded.profit_pct, pharmacy_private.pharmafly_items.profit_pct),
      notes = excluded.notes,
      flag_t = excluded.flag_t,
      flag_n = excluded.flag_n,
      barcode = excluded.barcode,
      min_stock_alert = excluded.min_stock_alert,
      warehouse = excluded.warehouse,
      updated_by = excluded.updated_by,
      updated_at = now();

    delete from pharmacy_private.pharmafly_batches where pharmacy_id = p_pharmacy_id and item_id = v_id;
    for v_b in select value from jsonb_array_elements(coalesce(p_rec->'batches', '[]'::jsonb)) loop
      v_bqty := coalesce(nullif(v_b->>'quantity', '')::integer, 0);
      v_bp := v_bqty / v_pack;
      v_bu := v_bqty % v_pack;
      v_exp_date := null;
      if coalesce(v_b->>'expiry_date', '') ~ '^\d{4}-\d{2}-\d{2}$' then
        v_exp_date := (v_b->>'expiry_date')::date;
      end if;
      v_actual_exp := coalesce(
        nullif(v_b->>'actual_expiry', ''),
        case when v_exp_date is not null then to_char(v_exp_date, 'YYYY/MM') else '' end
      );
      v_sales_val := coalesce(
        nullif(v_b->>'sales_value', '')::numeric,
        round((v_sales_price * (v_bqty::numeric / v_pack))::numeric, 2)
      );
      v_cost_val := coalesce(
        nullif(v_b->>'cost_value', '')::numeric,
        case when nullif(v_b->>'cost_minor', '') is not null then round(((v_b->>'cost_minor')::numeric * v_bqty / 100.0)::numeric, 2) else null end
      );
      v_avg_profit := case when v_cost_val is not null then v_sales_val - v_cost_val else null end;
      v_profit_pct := case when v_avg_profit is not null and v_sales_val > 0 then round(((v_avg_profit / v_sales_val) * 100.0)::numeric, 3) else null end;

      insert into pharmacy_private.pharmafly_batches(
        pharmacy_id, id, item_id, item_code, item_name, detail_name, sales_price, batch_number,
        packs, units, base_quantity, actual_expiry, default_expiry, expiry_date,
        sales_value, cost_value, avg_profit, profit_pct, primary_vendor, last_supplier, category, warehouse, updated_at
      ) values (
        p_pharmacy_id,
        coalesce(v_b->>'id', v_id || '-b'),
        v_id,
        coalesce(nullif(p_rec->>'source_id', ''), v_id),
        coalesce(p_rec->>'name', ''),
        coalesce(nullif(p_rec->>'detail_name', ''), p_rec->>'name', ''),
        v_sales_price,
        coalesce(v_b->>'batch_number', ''),
        v_bp, v_bu, v_bqty,
        v_actual_exp,
        coalesce(nullif(v_b->>'default_expiry', ''), v_actual_exp),
        v_exp_date,
        v_sales_val, v_cost_val, v_avg_profit, v_profit_pct,
        coalesce(p_rec->>'primary_vendor', p_rec->>'supplier', ''),
        coalesce(v_b->>'last_supplier', p_rec->>'last_supplier', p_rec->>'supplier', ''),
        coalesce(nullif(p_rec->>'category', ''), 'General'),
        coalesce(nullif(v_b->>'warehouse', ''), nullif(p_rec->>'warehouse', ''), 'Main'),
        now()
      )
      on conflict (pharmacy_id, id) do update set
        detail_name = excluded.detail_name,
        sales_price = excluded.sales_price,
        packs = excluded.packs,
        units = excluded.units,
        base_quantity = excluded.base_quantity,
        actual_expiry = excluded.actual_expiry,
        default_expiry = excluded.default_expiry,
        expiry_date = excluded.expiry_date,
        sales_value = excluded.sales_value,
        cost_value = excluded.cost_value,
        avg_profit = excluded.avg_profit,
        profit_pct = excluded.profit_pct,
        primary_vendor = excluded.primary_vendor,
        last_supplier = excluded.last_supplier,
        category = excluded.category,
        warehouse = excluded.warehouse,
        updated_at = now();
    end loop;

  elsif p_kind = 'draft' and p_rec->>'type' = 'shortage_request' then
    v_req_qty := greatest(0, coalesce(nullif(p_rec->>'requested', '')::numeric, 0));
    v_status := case
      when coalesce((p_rec->>'fulfilled')::boolean, false) then 'fulfilled'
      when v_req_qty <= 0 then 'cleared'
      else 'open'
    end;
    insert into pharmacy_private.nawakes(
      pharmacy_id, id, product_id, code, name, requested_qty, preferred_vendor,
      public_price, status, notes, source_import_id, fulfilled_by_import_id, fulfilled_at,
      created_by, updated_by, updated_at
    ) values (
      p_pharmacy_id,
      v_id,
      nullif(p_rec->>'product_id', ''),
      coalesce(p_rec->>'code', ''),
      coalesce(nullif(p_rec->>'name', ''), 'Unnamed item'),
      v_req_qty,
      coalesce(p_rec->>'supplier', p_rec->>'preferred_vendor', ''),
      nullif(p_rec->>'price', '')::numeric,
      v_status,
      coalesce(p_rec->>'notes', ''),
      case when coalesce(p_rec->>'source_import_id', '') ~* '^[0-9a-f-]{36}$' then (p_rec->>'source_import_id')::uuid else null end,
      case when coalesce(p_rec->>'fulfilled_by_import_id', '') ~* '^[0-9a-f-]{36}$' then (p_rec->>'fulfilled_by_import_id')::uuid else null end,
      case when coalesce(p_rec->>'fulfilled_at', '') <> '' then (p_rec->>'fulfilled_at')::timestamptz else null end,
      coalesce(nullif(p_rec->>'created_by', ''), p_actor),
      coalesce(nullif(p_rec->>'updated_by', ''), p_actor),
      now()
    )
    on conflict (pharmacy_id, id) do update set
      product_id = coalesce(excluded.product_id, pharmacy_private.nawakes.product_id),
      code = excluded.code,
      name = excluded.name,
      requested_qty = excluded.requested_qty,
      preferred_vendor = excluded.preferred_vendor,
      public_price = coalesce(excluded.public_price, pharmacy_private.nawakes.public_price),
      status = excluded.status,
      notes = excluded.notes,
      source_import_id = coalesce(excluded.source_import_id, pharmacy_private.nawakes.source_import_id),
      fulfilled_by_import_id = coalesce(excluded.fulfilled_by_import_id, pharmacy_private.nawakes.fulfilled_by_import_id),
      fulfilled_at = coalesce(excluded.fulfilled_at, pharmacy_private.nawakes.fulfilled_at),
      updated_by = excluded.updated_by,
      updated_at = now();

  elsif p_kind = 'document' then
    v_doc_type := p_rec->>'type';
    if v_doc_type in ('sale', 'customer_return', 'pharmafly_sale') then
      v_sale_date := coalesce(
        case when coalesce(p_rec->>'sale_date', '') ~ '^\d{4}-\d{2}-\d{2}' then left(p_rec->>'sale_date', 10)::date else null end,
        case when coalesce(p_rec->>'at', '') ~ '^\d{4}-\d{2}-\d{2}' then left(p_rec->>'at', 10)::date else null end
      );
      insert into pharmacy_private.pharmafly_sales(
        pharmacy_id, id, sale_id, transaction_type, payment_type,
        customer_id, customer_name, profit_1, profit_2,
        sale_date, sale_time, duration_mins, total, discount, paid, remaining,
        source, delivery_rep, user_role, seller_name, warehouse, lines,
        created_by, updated_by, updated_at
      ) values (
        p_pharmacy_id, v_id,
        coalesce(nullif(p_rec->>'sale_id', ''), nullif(p_rec->>'reference', ''), v_id),
        coalesce(nullif(p_rec->>'transaction_type', ''), case when v_doc_type = 'customer_return' then 'مرتجعات' else 'مبيعات' end),
        coalesce(nullif(p_rec->>'payment_type', ''), nullif(p_rec->>'method', ''), 'نقدية'),
        coalesce(p_rec->>'customer_id', p_rec->>'party_id'),
        coalesce(p_rec->>'customer_name', ''),
        coalesce(p_rec->>'profit_1', ''),
        coalesce(p_rec->>'profit_2', ''),
        v_sale_date,
        coalesce(p_rec->>'sale_time', ''),
        coalesce(nullif(p_rec->>'duration_mins', '')::numeric, 0),
        coalesce(nullif(p_rec->>'total', '')::numeric, nullif(p_rec->>'total_minor', '')::numeric / 100.0, 0),
        coalesce(nullif(p_rec->>'discount', '')::numeric, nullif(p_rec->>'discount_minor', '')::numeric / 100.0, 0),
        coalesce(nullif(p_rec->>'paid', '')::numeric, nullif(p_rec->>'paid_minor', '')::numeric / 100.0, 0),
        coalesce(nullif(p_rec->>'remaining', '')::numeric, nullif(p_rec->>'remaining_minor', '')::numeric / 100.0, 0),
        coalesce(nullif(p_rec->>'source', ''), 'POS'),
        coalesce(p_rec->>'delivery_rep', ''),
        coalesce(p_rec->>'user_role', ''),
        coalesce(p_rec->>'seller_name', p_rec->>'seller', ''),
        coalesce(nullif(p_rec->>'warehouse', ''), 'Main'),
        coalesce(p_rec->'lines', '[]'::jsonb),
        coalesce(nullif(p_rec->>'created_by', ''), p_actor),
        coalesce(nullif(p_rec->>'updated_by', ''), p_actor),
        now()
      )
      on conflict (pharmacy_id, id) do update set
        sale_id = excluded.sale_id,
        transaction_type = excluded.transaction_type,
        payment_type = excluded.payment_type,
        customer_id = excluded.customer_id,
        customer_name = excluded.customer_name,
        profit_1 = excluded.profit_1,
        profit_2 = excluded.profit_2,
        sale_date = excluded.sale_date,
        sale_time = excluded.sale_time,
        duration_mins = excluded.duration_mins,
        total = excluded.total,
        discount = excluded.discount,
        paid = excluded.paid,
        remaining = excluded.remaining,
        source = excluded.source,
        delivery_rep = excluded.delivery_rep,
        user_role = excluded.user_role,
        seller_name = excluded.seller_name,
        warehouse = excluded.warehouse,
        lines = excluded.lines,
        updated_by = excluded.updated_by,
        updated_at = now();

    elsif v_doc_type in ('purchase', 'supplier_return', 'pharmafly_purchase') then
      v_sale_date := coalesce(
        case when coalesce(p_rec->>'invoice_date', '') ~ '^\d{4}-\d{2}-\d{2}' then left(p_rec->>'invoice_date', 10)::date else null end,
        case when coalesce(p_rec->>'at', '') ~ '^\d{4}-\d{2}-\d{2}' then left(p_rec->>'at', 10)::date else null end
      );
      insert into pharmacy_private.pharmafly_purchases(
        pharmacy_id, id, invoice_number, invoice_date, operation_type,
        supplier_name, printed_total, tax_1_pct, lines,
        created_by, last_modified_by, updated_at
      ) values (
        p_pharmacy_id, v_id,
        coalesce(nullif(p_rec->>'invoice_number', ''), nullif(p_rec->>'reference', ''), v_id),
        v_sale_date,
        coalesce(nullif(p_rec->>'operation_type', ''), case when v_doc_type = 'supplier_return' then 'مرتجع مشتريات' else 'مشتريات' end),
        coalesce(p_rec->>'supplier_name', p_rec->>'supplier', ''),
        coalesce(nullif(p_rec->>'printed_total', '')::numeric, nullif(p_rec->>'printed_total_minor', '')::numeric / 100.0, nullif(p_rec->>'total_minor', '')::numeric / 100.0, 0),
        coalesce(nullif(p_rec->>'tax_1_pct', '')::numeric, nullif(p_rec->>'tax_1_pct_minor', '')::numeric / 100.0, nullif(p_rec->>'tax_minor', '')::numeric / 100.0, 0),
        coalesce(p_rec->'lines', '[]'::jsonb),
        coalesce(nullif(p_rec->>'created_by', ''), p_actor),
        coalesce(nullif(p_rec->>'last_modified_by', ''), nullif(p_rec->>'updated_by', ''), p_actor),
        now()
      )
      on conflict (pharmacy_id, id) do update set
        invoice_number = excluded.invoice_number,
        invoice_date = excluded.invoice_date,
        operation_type = excluded.operation_type,
        supplier_name = excluded.supplier_name,
        printed_total = excluded.printed_total,
        tax_1_pct = excluded.tax_1_pct,
        lines = excluded.lines,
        last_modified_by = excluded.last_modified_by,
        updated_at = now();
    end if;
  end if;
end $$;

-- 4. Extend pharmacy_private.apply() with atomic smart_invoice_import operation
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

-- 5. Audit history query RPC for Smart Nawakes & Vendor Invoice Imports
create or replace function public.pharmacy_list_invoice_imports(p_limit integer default 50)
returns table(
  id uuid,
  import_mode text,
  vendor_name text,
  invoice_reference text,
  file_name text,
  source_kind text,
  imported_by_label text,
  total_items integer,
  total_units integer,
  total_bonus integer,
  total_net_minor bigint,
  price_change_count integer,
  short_dated_count integer,
  new_items_created integer,
  nawakes_fulfilled integer,
  created_at timestamptz
)
language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  m := pharmacy_private.member(true);
  return query
  select
    ii.id,
    ii.import_mode,
    ii.vendor_name,
    ii.invoice_reference,
    ii.file_name,
    ii.source_kind,
    ii.imported_by_label,
    ii.total_items,
    ii.total_units,
    array_length_safe.bonus_val,
    case when m.role = 'owner' then ii.total_net_minor else 0::bigint end,
    ii.price_change_count,
    ii.short_dated_count,
    ii.new_items_created,
    ii.nawakes_fulfilled,
    ii.created_at
  from pharmacy_private.invoice_imports ii
  cross join lateral (select ii.total_bonus as bonus_val) array_length_safe
  where ii.pharmacy_id = m.pharmacy_id
  order by ii.created_at desc
  limit least(greatest(coalesce(p_limit, 50), 1), 200);
end $$;

revoke all on function public.pharmacy_list_invoice_imports(integer) from public, anon;
grant execute on function public.pharmacy_list_invoice_imports(integer) to authenticated;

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

-- ===== 20261212200000_projection_numeric_overflow.sql =====
-- ============================================================================
-- Migration: 20261212200000_projection_numeric_overflow.sql
--
-- Why: after a full PharmaFly re-import every sync failed with
--   "numeric field overflow" (22003, precision 8 scale 3)
-- The PharmaFly catalog has nonsense percentages (e.g. discount 103266.667%,
-- average-cost 220373.12%) that do not fit numeric(8,3) in the reporting
-- tables (pharmacy_private.pharmafly_*). Because the report tables are filled
-- inside pharmacy_apply, one such product rejected the whole import command
-- and every command queued after it.
--
-- What changes:
--   1. Every bounded numeric column of the pharmafly_* report tables becomes
--      plain numeric (the public report views that read them are recreated
--      unchanged, with the same options and grants).
--   2. The same for the bounded local variables of sync_projection().
--   3. sync_projection() can no longer reject a ledger command: if filling a
--      report row ever fails, the command is still saved and a warning is
--      logged. The ledger (pharmacy_private.entities) stays the source of truth.
--
-- Safe to run more than once.
-- ============================================================================
begin;

-- 1. Widen columns, recreating dependent public views -------------------------
do $$
declare
  v record;
  c record;
  views jsonb := '[]'::jsonb;
  g record;
begin
  -- Remember every view that reads a pharmafly_* table.
  for v in
    select distinct vc.oid, vn.nspname, vc.relname, vc.reloptions,
           pg_get_viewdef(vc.oid) as def
    from pg_depend d
    join pg_rewrite r on r.oid = d.objid
    join pg_class vc on vc.oid = r.ev_class and vc.relkind = 'v'
    join pg_namespace vn on vn.oid = vc.relnamespace
    join pg_class t on t.oid = d.refobjid
    join pg_namespace tn on tn.oid = t.relnamespace
    where tn.nspname = 'pharmacy_private' and t.relname like 'pharmafly\_%' and vc.oid <> t.oid
  loop
    views := views || jsonb_build_array(jsonb_build_object(
      'schema', v.nspname, 'name', v.relname, 'def', v.def,
      'options', coalesce(array_to_string(v.reloptions, ', '), ''),
      'grants', coalesce((
        select jsonb_agg(jsonb_build_object('grantee', a.grantee::regrole::text, 'privilege', a.privilege_type))
        from aclexplode((select relacl from pg_class where oid = v.oid)) a
        where a.grantee <> 0 and a.grantee <> (select relowner from pg_class where oid = v.oid)
      ), '[]'::jsonb)
    ));
    execute format('drop view %I.%I', v.nspname, v.relname);
  end loop;

  for c in
    select table_name, column_name
    from information_schema.columns
    where table_schema = 'pharmacy_private' and table_name like 'pharmafly\_%'
      and data_type = 'numeric' and numeric_precision is not null
  loop
    execute format('alter table pharmacy_private.%I alter column %I type numeric', c.table_name, c.column_name);
  end loop;

  for v in select value as j from jsonb_array_elements(views) loop
    execute format('create view %I.%I %s as %s',
      v.j->>'schema', v.j->>'name',
      case when v.j->>'options' <> '' then 'with (' || (v.j->>'options') || ')' else '' end,
      v.j->>'def');
    for g in select value as x from jsonb_array_elements(v.j->'grants') loop
      execute format('grant %s on %I.%I to %s', g.x->>'privilege', v.j->>'schema', v.j->>'name', g.x->>'grantee');
    end loop;
  end loop;
end $$;

-- 2 + 3. sync_projection: unbounded locals, and never blocks the ledger ------
do $$
declare f text;
begin
  if to_regprocedure('pharmacy_private.sync_projection_core(uuid,text,jsonb,text)') is null then
    alter function pharmacy_private.sync_projection(uuid, text, jsonb, text) rename to sync_projection_core;
  end if;
  select pg_get_functiondef('pharmacy_private.sync_projection_core(uuid,text,jsonb,text)'::regprocedure) into f;
  f := regexp_replace(f, 'numeric\(\s*\d+\s*,\s*\d+\s*\)', 'numeric', 'g');
  execute f;
end $$;

revoke all on function pharmacy_private.sync_projection_core(uuid, text, jsonb, text) from public, anon, authenticated;

create or replace function pharmacy_private.sync_projection(
  p_pharmacy_id uuid, p_kind text, p_rec jsonb, p_actor text
) returns void
language plpgsql security definer set search_path = '' as $$
begin
  begin
    perform pharmacy_private.sync_projection_core(p_pharmacy_id, p_kind, p_rec, p_actor);
  exception when others then
    -- The report tables are a convenience copy; the ledger row is already saved.
    raise warning 'sync_projection skipped % %: % (%)', p_kind, p_rec->>'id', sqlerrm, sqlstate;
  end;
end $$;

revoke all on function pharmacy_private.sync_projection(uuid, text, jsonb, text) from public, anon, authenticated;

commit;
