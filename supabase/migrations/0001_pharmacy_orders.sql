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
