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
