\set ON_ERROR_STOP 1
-- Seed: owner, counter device, supplier, two products, one posted invoice.
insert into pharmacy_private.members values ('00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-0000000000b1','owner','Owner',null);
insert into pharmacy_private.devices values ('00000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000a1',true,true,sha256(convert_to('proof','UTF8')));
insert into pharmacy_private.entities(pharmacy_id,id,kind,version,body) values
 ('00000000-0000-0000-0000-0000000000a1','sup1','supplier',1,'{"id":"sup1","name":"مخزن"}'),
 ('00000000-0000-0000-0000-0000000000a1','p1','product',2,'{"id":"p1","name":"صنف 1","pack_units":1,"price_minor":10000,"batches":[{"id":"b1","batch_number":"X","expiry_date":"2030-01-31","quantity":11,"cost_minor":6333.33,"purchase_id":"inv1"}]}'),
 ('00000000-0000-0000-0000-0000000000a1','p2','product',2,'{"id":"p2","name":"صنف 2","pack_units":1,"price_minor":10000,"batches":[{"id":"b2","batch_number":"Y","expiry_date":"2030-01-31","quantity":12,"cost_minor":7220,"purchase_id":"inv1"}]}'),
 ('00000000-0000-0000-0000-0000000000a1','inv1','document',1,'{"id":"inv1","type":"purchase","party_id":"sup1","reference":"R1","total_minor":163640,"paid_minor":0,"discount_minor":0,"lines":[
   {"product_id":"p1","quantity":10,"unit_size":1,"bonus":2,"unit_price_minor":7600,"discount_minor":0,"invoice_discount_minor":0,"net_minor":76000,"batch_id":"b1","batch_number":"X","expiry_date":"2030-01-31","base_quantity":12},
   {"product_id":"p2","quantity":10,"unit_size":1,"bonus":2,"unit_price_minor":8664,"discount_minor":0,"invoice_discount_minor":0,"net_minor":86640,"batch_id":"b2","batch_number":"Y","expiry_date":"2030-01-31","base_quantity":12}]}');
-- p1 sold 1 unit already (batch 11 of 12).

create or replace function cmd(p_id text, p_doc jsonb, p_voided boolean) returns jsonb language sql as $$
 select jsonb_build_object('id',p_id,'operation','purchase_edit','actor_id','00000000-0000-0000-0000-0000000000b1',
   'device_id','00000000-0000-0000-0000-0000000000d1','device_proof','proof','at',now(),
   'document',jsonb_build_object('id',p_id,'type','purchase_edit','original_id','inv1','voided',p_voided),
   'changes',jsonb_build_array(jsonb_build_object('kind','document','before_version',
      (select version from pharmacy_private.entities where id='inv1'),'record',p_doc)))
$$;

-- Case A: removing p1 (1 unit sold) must fail.
do $$ begin
  perform pharmacy_private.apply(cmd('10000000-0000-0000-0000-000000000001',
    (select body from pharmacy_private.entities where id='inv1') || jsonb_build_object('total_minor',86640,
      'lines', jsonb_build_array((select body->'lines'->1 from pharmacy_private.entities where id='inv1'))), false));
  raise exception 'A: expected failure';
exception when others then
  if sqlerrm not like 'Cannot remove item%' then raise; end if;
  raise notice 'A ok: %', sqlerrm;
end $$;

-- Case B: void must fail (sold units).
do $$ begin
  perform pharmacy_private.apply(cmd('10000000-0000-0000-0000-000000000002',
    (select body from pharmacy_private.entities where id='inv1') || '{"voided":true,"lines":[],"total_minor":0,"paid_minor":0}', true));
  raise exception 'B: expected failure';
exception when others then
  if sqlerrm not like 'Cannot remove item%' then raise; end if;
  raise notice 'B ok: %', sqlerrm;
end $$;

-- Case C: empty invoice without voiding must fail.
do $$ begin
  perform pharmacy_private.apply(cmd('10000000-0000-0000-0000-000000000003',
    (select body from pharmacy_private.entities where id='inv1') || '{"lines":[],"total_minor":0}', false));
  raise exception 'C: expected failure';
exception when others then
  if sqlerrm not like 'Purchase invoice cannot be saved empty%' then raise; end if;
  raise notice 'C ok: %', sqlerrm;
end $$;

-- Case D: reducing p1 below sold units (base 0 < 1 sold) is impossible; set qty 5 + bonus 0 (base 5 >= 1) and delete p2 (unsold): ok.
select pharmacy_private.apply(cmd('10000000-0000-0000-0000-000000000004',
  (select body from pharmacy_private.entities where id='inv1') || jsonb_build_object('total_minor',38000,
    'lines', jsonb_build_array((select body->'lines'->0 from pharmacy_private.entities where id='inv1')
       || '{"quantity":5,"bonus":0,"base_quantity":5,"net_minor":38000}')), false));
do $$ declare q bigint; n int; v int; begin
  select (body->'batches'->0->>'quantity')::bigint into q from pharmacy_private.entities where id='p1';
  if q <> 4 then raise exception 'D: p1 batch % <> 4', q; end if;
  select jsonb_array_length(body->'batches') into n from pharmacy_private.entities where id='p2';
  if n <> 0 then raise exception 'D: p2 batch not removed'; end if;
  select version into v from pharmacy_private.entities where id='inv1';
  if v <> 2 then raise exception 'D: version %', v; end if;
  raise notice 'D ok: p1=4, p2 batch removed, invoice v2, total=%', (select body->>'total_minor' from pharmacy_private.entities where id='inv1');
end $$;

-- Case E: quantity below sold units fails (sell 4 more -> batch 0, used 5; try base 3).
update pharmacy_private.entities set body = jsonb_set(body,'{batches,0,quantity}','0') where id='p1';
do $$ begin
  perform pharmacy_private.apply(cmd('10000000-0000-0000-0000-000000000005',
    (select body from pharmacy_private.entities where id='inv1') || jsonb_build_object('total_minor',22800,
      'lines', jsonb_build_array((select body->'lines'->0 from pharmacy_private.entities where id='inv1')
        || '{"quantity":3,"base_quantity":3,"net_minor":22800}')), false));
  raise exception 'E: expected failure';
exception when others then
  if sqlerrm not like 'Quantity below units already sold%' then raise; end if;
  raise notice 'E ok: %', sqlerrm;
end $$;

-- Case F: a fresh unsold invoice can be cancelled completely.
insert into pharmacy_private.entities(pharmacy_id,id,kind,version,body) values
 ('00000000-0000-0000-0000-0000000000a1','p3','product',1,'{"id":"p3","name":"صنف 3","pack_units":1,"price_minor":5000,"batches":[{"id":"b3","batch_number":"Z","expiry_date":"2030-01-31","quantity":4,"cost_minor":4000,"purchase_id":"inv2"}]}'),
 ('00000000-0000-0000-0000-0000000000a1','inv2','document',1,'{"id":"inv2","type":"purchase","party_id":"sup1","reference":"R2","total_minor":16000,"paid_minor":0,"discount_minor":0,"lines":[
   {"product_id":"p3","quantity":4,"unit_size":1,"bonus":0,"unit_price_minor":4000,"discount_minor":0,"invoice_discount_minor":0,"net_minor":16000,"batch_id":"b3","batch_number":"Z","expiry_date":"2030-01-31","base_quantity":4}]}');
select pharmacy_private.apply(jsonb_build_object('id','10000000-0000-0000-0000-000000000006','operation','purchase_edit','actor_id','00000000-0000-0000-0000-0000000000b1',
   'device_id','00000000-0000-0000-0000-0000000000d1','device_proof','proof','at',now(),
   'document',jsonb_build_object('id','10000000-0000-0000-0000-000000000006','type','purchase_edit','original_id','inv2','voided',true),
   'changes',jsonb_build_array(jsonb_build_object('kind','document','before_version',1,'record',
      (select body from pharmacy_private.entities where id='inv2') || '{"voided":true,"lines":[],"total_minor":0,"paid_minor":0}'))));
do $$ begin
  if (select jsonb_array_length(body->'batches') from pharmacy_private.entities where id='p3') <> 0 then raise exception 'F: batch kept'; end if;
  if (select body->>'voided' from pharmacy_private.entities where id='inv2') <> 'true' then raise exception 'F: not voided'; end if;
  raise notice 'F ok: invoice cancelled, stock reversed';
end $$;

-- Case G: adding a new line creates a new batch; retry is idempotent.
select pharmacy_private.apply(jsonb_build_object('id','10000000-0000-0000-0000-000000000007','operation','purchase_edit','actor_id','00000000-0000-0000-0000-0000000000b1',
   'device_id','00000000-0000-0000-0000-0000000000d1','device_proof','proof','at','2026-12-17T10:00:00Z',
   'document',jsonb_build_object('id','10000000-0000-0000-0000-000000000007','type','purchase_edit','original_id','inv1','voided',false),
   'changes',jsonb_build_array(jsonb_build_object('kind','document','before_version',2,'record',
      (select body from pharmacy_private.entities where id='inv1') || jsonb_build_object('total_minor',38000+20000,
        'lines', (select body->'lines' from pharmacy_private.entities where id='inv1') || '[{"product_id":"p2","quantity":2,"unit_size":1,"bonus":0,"unit_price_minor":10000,"discount_minor":0,"invoice_discount_minor":0,"net_minor":20000,"batch_id":"bnew","batch_number":"N","expiry_date":"2031-01-31","base_quantity":2}]'::jsonb)))));
do $$ begin
  if (select (body->'batches'->0->>'quantity')::int from pharmacy_private.entities where id='p2') <> 2 then raise exception 'G: new batch missing'; end if;
  raise notice 'G ok: new line added as new batch';
end $$;
select (pharmacy_private.apply(request))->>'duplicate' as g_retry_duplicate from pharmacy_private.commands where id='10000000-0000-0000-0000-000000000007';
-- Other operations still go to apply_core.
select pharmacy_private.apply('{"id":"20000000-0000-0000-0000-000000000001","operation":"sale"}') as routed_to_core;
