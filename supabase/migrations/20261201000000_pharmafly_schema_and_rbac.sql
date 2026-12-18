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
