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
