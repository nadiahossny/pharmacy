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
create policy "Public can read active medicines"
on public.medicines for select to anon
using (is_active = true);

-- Authenticated full access policies
create policy "Authenticated full access to orders"
on public.orders for all to authenticated, service_role
using (true) with check (true);

create policy "Authenticated full access to prescriptions"
on public.prescriptions for all to authenticated, service_role
using (true) with check (true);

create policy "Authenticated full access to medicines"
on public.medicines for all to authenticated, service_role
using (true) with check (true);

create policy "Authenticated full access to batches"
on public.medicine_batches for all to authenticated, service_role
using (true) with check (true);

create policy "Authenticated full access to substitutes"
on public.medicine_substitutes for all to authenticated, service_role
using (true) with check (true);

create policy "Authenticated full access to order items"
on public.order_items for all to authenticated, service_role
using (true) with check (true);

create policy "Authenticated full access to customers"
on public.customers for all to authenticated, service_role
using (true) with check (true);

create policy "Authenticated full access to suppliers"
on public.suppliers for all to authenticated, service_role
using (true) with check (true);

-- Enable Supabase Realtime publication for orders and prescriptions
alter publication supabase_realtime add table public.orders;
alter publication supabase_realtime add table public.prescriptions;
alter publication supabase_realtime add table public.order_items;
alter publication supabase_realtime add table public.medicines;
