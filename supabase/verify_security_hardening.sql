-- ============================================================================
-- Read-Only Live Verification Queries for Target / Non-Production Supabase Project
-- Run in the Supabase SQL Editor AFTER applying all_migrations_combined.sql.
-- ============================================================================

-- 1. Confirm at most one active counter per pharmacy (expected: 0 rows)
select pharmacy_id, count(*) as active_counter_count
from pharmacy_private.devices
where active and counter
group by pharmacy_id
having count(*) > 1;

-- 2. Inspect any devices with pending_count <> 0 (reconcile before cutover)
select id, pharmacy_id, counter, active, pending_count, last_seen
from pharmacy_private.devices
where pending_count <> 0
order by pharmacy_id, last_seen desc;

-- 3. Confirm zero privileges remain for PUBLIC/anon/authenticated on legacy public.* tables (expected: 0 rows)
select grantee, table_name, privilege_type
from information_schema.role_table_grants
where table_schema = 'public'
  and table_name = any(array[
    'orders', 'prescriptions', 'medicines', 'medicine_batches',
    'medicine_substitutes', 'order_items', 'customers', 'suppliers'
  ])
  and grantee in ('PUBLIC', 'anon', 'authenticated');

-- 4. Confirm zero RLS policies remain on legacy public.* tables (expected: 0 rows)
select tablename, policyname, roles, cmd, qual, with_check
from pg_policies
where schemaname = 'public'
  and tablename = any(array[
    'orders', 'prescriptions', 'medicines', 'medicine_batches',
    'medicine_substitutes', 'order_items', 'customers', 'suppliers'
  ]);

-- 5. Confirm legacy public.* tables are removed from supabase_realtime (expected: 0 rows)
select schemaname, tablename
from pg_publication_tables
where pubname = 'supabase_realtime'
  and schemaname = 'public'
  and tablename = any(array[
    'orders', 'prescriptions', 'medicines', 'medicine_batches',
    'medicine_substitutes', 'order_items', 'customers', 'suppliers'
  ]);

-- 6. Confirm both storage buckets are private (public = false)
select id, public
from storage.buckets
where id in ('prescriptions', 'pharmacy_documents')
order by id;

-- 7. Inspect ALL storage.objects policies: verify no preexisting broad policy (e.g. WITH CHECK (true))
--    permits access to 'prescriptions', and verify pharmacy_documents policies remain intact.
select policyname, roles, cmd, qual, with_check
from pg_policies
where schemaname = 'storage' and tablename = 'objects'
order by policyname;
