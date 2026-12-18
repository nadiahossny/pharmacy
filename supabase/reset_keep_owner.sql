-- مسح كل بيانات الصيدلية من السحابة والإبقاء على حساب المالك بس.
-- Wipes all pharmacy data on Supabase and keeps only the Owner account,
-- its membership, the registered devices and the database schema/functions.
--
-- How to run: Supabase → SQL Editor → paste this whole file → Run.
-- Irreversible. Take a backup first if anything here matters.
-- After it runs, delete the local app data on every device (see the report).

begin;

-- Ledger (products, batches, invoices, shortages, suppliers, customers…),
-- PharmaFly import staging and other import history. Tables that do not
-- exist in this project are skipped.
do $$
declare t text;
begin
  foreach t in array array[
    'commands','entities','counter_transfers',
    'pharmafly_items','pharmafly_batches','pharmafly_sales',
    'pharmafly_purchases','nawakes','invoice_imports','supplier_offer_history'
  ] loop
    if to_regclass('pharmacy_private.' || t) is not null then
      execute format('delete from pharmacy_private.%I', t);
    end if;
  end loop;
end $$;

-- Devices: nothing is pending any more after the wipe.
update pharmacy_private.devices set pending_count = 0;

-- Staff: keep only owner memberships. Staff logins in auth.users are left in
-- place (they can no longer open the pharmacy); delete them from
-- Authentication → Users if you want them gone.
delete from pharmacy_private.members where role <> 'owner';

-- Legacy website tables (only if they exist in this project)
do $$
declare t text;
begin
  foreach t in array array[
    'order_items','orders','prescriptions','medicine_substitutes',
    'medicine_batches','medicines','customers','suppliers'
  ] loop
    if to_regclass('public.' || t) is not null then
      execute format('delete from public.%I', t);
    end if;
  end loop;
end $$;

commit;

-- Check: every count should be 0 except owners (1) and devices.
select 'entities' as what, count(*) from pharmacy_private.entities
union all select 'commands', count(*) from pharmacy_private.commands
union all select 'owners', count(*) from pharmacy_private.members where role = 'owner'
union all select 'staff', count(*) from pharmacy_private.members where role <> 'owner'
union all select 'devices', count(*) from pharmacy_private.devices;
