-- Migration: 20261213000000_free_stale_counter_slots.sql
--
-- Counter slots stayed taken by devices that were closed long ago (old builds,
-- debug runs, a reinstalled PC), so a new device saw "All counter slots are in
-- use". Open apps sync every 30 seconds, so:
--   1. When the slots are full, a slot held by a device unseen for 10 minutes
--      with nothing pending is freed automatically (was 3 days).
--   2. The owner can free every slot held by a device that is not open right
--      now (unseen for 2 minutes) from the counter card. A freed device that
--      comes back takes a slot again by itself while one is free.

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
    update pharmacy_private.devices
    set counter = false
    where pharmacy_id = p_pharmacy and counter and active and id <> p_device
      and pending_count = 0
      and coalesce(last_seen, '-infinity'::timestamptz) < now() - interval '10 minutes';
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

create or replace function pharmacy_private.free_counter_slots(p_device uuid, p_secret text)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  m pharmacy_private.members;
  v_freed integer;
begin
  m := pharmacy_private.member(true);
  if m.role <> 'owner' then
    raise exception 'Pharmacy account required' using errcode = '42501';
  end if;
  perform pharmacy_private.access(p_device, p_secret);
  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text, 0));
  update pharmacy_private.devices
  set counter = false
  where pharmacy_id = m.pharmacy_id and counter and active and id <> p_device
    and coalesce(last_seen, '-infinity'::timestamptz) < now() - interval '2 minutes';
  get diagnostics v_freed = row_count;
  return v_freed;
end $$;

create or replace function public.pharmacy_free_counter_slots(p_device uuid, p_secret text) returns integer
language sql security invoker set search_path = '' as $$select pharmacy_private.free_counter_slots(p_device, p_secret)$$;

revoke all on function pharmacy_private.free_counter_slots(uuid, text),
  public.pharmacy_free_counter_slots(uuid, text) from public, anon;
grant execute on function pharmacy_private.free_counter_slots(uuid, text),
  public.pharmacy_free_counter_slots(uuid, text) to authenticated;
revoke all on function pharmacy_private.take_counter_slot(uuid, uuid) from public, anon, authenticated;
