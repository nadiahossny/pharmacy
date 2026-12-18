\set ON_ERROR_STOP 1
create or replace function sim_apply(p uuid, cmd jsonb) returns jsonb language plpgsql as $$
declare c jsonb; ch jsonb; v int;
begin
  c := pharmacy_private.rebase_stock_command(p, cmd);
  for ch in select value from jsonb_array_elements(c->'changes') loop
    if ch->>'kind'='product' then
      select version into v from pharmacy_private.entities where pharmacy_id=p and id=ch->'record'->>'id' and kind='product';
      if v <> (ch->>'before_version')::int then raise exception 'stale % (server % vs %)', ch->'record'->>'id', v, ch->>'before_version'; end if;
      update pharmacy_private.entities set body=ch->'record', version=v+1 where pharmacy_id=p and id=ch->'record'->>'id' and kind='product';
    end if;
  end loop;
  insert into pharmacy_private.entities values (p, c->'document'->>'id','document', c->'document', 1);
  return c;
end $$;

-- ===== counter slots: 3 devices on one owner account, 4th refused =====
insert into pharmacy_private.pharmacy_settings values ('00000000-0000-0000-0000-000000000001', 3);
insert into pharmacy_private.devices(id,pharmacy_id,last_seen) select ('00000000-0000-0000-0000-00000000010'||g)::uuid,'00000000-0000-0000-0000-000000000001', now() from generate_series(1,4) g;
select g as device, pharmacy_private.take_counter_slot('00000000-0000-0000-0000-000000000001', ('00000000-0000-0000-0000-00000000010'||g)::uuid) as got_slot from generate_series(1,4) g;
select pharmacy_private.take_counter_slot('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000102') as device2_again;

-- ===== product with 5 units, two counters each sell 3 offline from version 1 =====
insert into pharmacy_private.entities values ('00000000-0000-0000-0000-000000000001','prod-1','product',
 '{"id":"prod-1","version":1,"batches":[{"id":"b1","quantity":5,"expiry_date":"2028-01-01"}]}',1);
select sim_apply('00000000-0000-0000-0000-000000000001', '{"id":"sale-A","operation":"sale","at":"2026-12-13T10:00:00Z",
 "document":{"id":"sale-A","type":"sale","lines":[{"product_id":"prod-1","quantity":3,"unit_size":1,"allocations":[{"batch_id":"b1","quantity":3,"expiry_date":"2028-01-01"}]}]},
 "changes":[{"kind":"product","before_version":1,"record":{"id":"prod-1","version":2,"batches":[{"id":"b1","quantity":2,"expiry_date":"2028-01-01"}]}},
            {"kind":"document","record":{"id":"sale-A"}}]}') is not null as device_a_synced;
select sim_apply('00000000-0000-0000-0000-000000000001', '{"id":"sale-B","operation":"sale","at":"2026-12-13T10:01:00Z",
 "document":{"id":"sale-B","type":"sale","lines":[{"product_id":"prod-1","quantity":3,"unit_size":1,"allocations":[{"batch_id":"b1","quantity":3,"expiry_date":"2028-01-01"}]}]},
 "changes":[{"kind":"product","before_version":1,"record":{"id":"prod-1","version":2,"batches":[{"id":"b1","quantity":2,"expiry_date":"2028-01-01"}]}},
            {"kind":"document","record":{"id":"sale-B"}}]}')->'document'->'lines'->0 as device_b_line_after_rebase;
select body->'batches'->0->>'quantity' as final_stock, version from pharmacy_private.entities where id='prod-1';

-- ===== a third counter returns 1 unit of sale-A (stale version too) =====
select sim_apply('00000000-0000-0000-0000-000000000001', '{"id":"ret-1","operation":"return","at":"2026-12-13T10:05:00Z",
 "document":{"id":"ret-1","original_id":"sale-A","line_index":0,"quantity":1,"saleable":true},
 "changes":[{"kind":"product","before_version":2,"record":{"id":"prod-1","version":3,"batches":[{"id":"b1","quantity":3,"expiry_date":"2028-01-01"}]}}]}') is not null as return_synced;
select body->'batches'->0->>'quantity' as stock_after_return, version from pharmacy_private.entities where id='prod-1';

-- ===== device 2 "مزامنة وقفل الكاشير" (release_counter's effect) frees a slot for device 4 =====
update pharmacy_private.devices set counter=false, counter_opt_out=true where id='00000000-0000-0000-0000-000000000102' and pending_count=0;
select pharmacy_private.take_counter_slot('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000104') as device4_after_release;
