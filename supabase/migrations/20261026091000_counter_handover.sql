-- One active stock writer. Releasing client must invalidate its local unlock first.
create table pharmacy_private.counter_transfers (
  id uuid primary key default gen_random_uuid(), pharmacy_id uuid not null,
  from_device uuid not null, expires_at timestamptz not null default now()+interval '10 minutes',
  claimed_by uuid, claimed_at timestamptz
);
alter table pharmacy_private.counter_transfers enable row level security;
revoke all on pharmacy_private.counter_transfers from public,anon,authenticated;

create function pharmacy_private.release_counter(p_device uuid,p_secret text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members; d pharmacy_private.devices; ticket uuid;
begin
  m:=pharmacy_private.member();
  if m.role<>'owner' then raise exception 'Pharmacy account required' using errcode='42501'; end if;
  perform pharmacy_private.access(p_device,p_secret);
  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text,0));
  select * into d from pharmacy_private.devices where id=p_device and pharmacy_id=m.pharmacy_id and active for update;
  if not d.counter or d.pending_count<>0 then raise exception 'Synchronize the active counter first' using errcode='23514'; end if;
  update pharmacy_private.counter_transfers set expires_at=now() where pharmacy_id=m.pharmacy_id and claimed_by is null;
  insert into pharmacy_private.counter_transfers(pharmacy_id,from_device) values(m.pharmacy_id,p_device) returning id into ticket;
  update pharmacy_private.devices set counter=false where id=p_device;
  return jsonb_build_object('code',ticket,'expires_in_minutes',10);
end $$;

create function pharmacy_private.claim_counter(p_device uuid,p_secret text,p_code uuid default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members; d pharmacy_private.devices; ticket pharmacy_private.counter_transfers;
begin
  m:=pharmacy_private.member();
  if m.role<>'owner' then raise exception 'Pharmacy account required' using errcode='42501'; end if;
  perform pharmacy_private.access(p_device,p_secret);
  perform pg_advisory_xact_lock(hashtextextended(m.pharmacy_id::text,0));
  select * into d from pharmacy_private.devices where id=p_device and pharmacy_id=m.pharmacy_id and active for update;
  if d.counter then return pharmacy_private.access(p_device,p_secret); end if;
  if exists(select 1 from pharmacy_private.devices where pharmacy_id=m.pharmacy_id and counter and active) then
    raise exception 'Release the other counter before switching apps' using errcode='23514'; end if;
  if d.pending_count<>0 then raise exception 'Resolve this device pending commands first' using errcode='23514'; end if;
  if p_code is not null then
    select * into ticket from pharmacy_private.counter_transfers where id=p_code and pharmacy_id=m.pharmacy_id for update;
    if ticket.id is null or ticket.claimed_by is not null or ticket.expires_at<now() then
      raise exception 'Handover code is expired or already used' using errcode='23514'; end if;
    update pharmacy_private.counter_transfers set claimed_by=p_device,claimed_at=now() where id=p_code;
  elsif exists(select 1 from pharmacy_private.counter_transfers where pharmacy_id=m.pharmacy_id and claimed_by is null and expires_at>now()) then
    raise exception 'Enter the handover code from the previous app' using errcode='23514';
  end if;
  update pharmacy_private.devices set counter=true where id=p_device;
  return pharmacy_private.access(p_device,p_secret);
end $$;

create function public.pharmacy_release_counter(p_device uuid,p_secret text) returns jsonb
language sql security invoker set search_path='' as $$select pharmacy_private.release_counter(p_device,p_secret)$$;
create function public.pharmacy_claim_counter(p_device uuid,p_secret text,p_code uuid default null) returns jsonb
language sql security invoker set search_path='' as $$select pharmacy_private.claim_counter(p_device,p_secret,p_code)$$;
revoke all on function pharmacy_private.release_counter(uuid,text),pharmacy_private.claim_counter(uuid,text,uuid),
  public.pharmacy_release_counter(uuid,text),public.pharmacy_claim_counter(uuid,text,uuid) from public,anon;
grant execute on function pharmacy_private.release_counter(uuid,text),pharmacy_private.claim_counter(uuid,text,uuid),
  public.pharmacy_release_counter(uuid,text),public.pharmacy_claim_counter(uuid,text,uuid) to authenticated;
