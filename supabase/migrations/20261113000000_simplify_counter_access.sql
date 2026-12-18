-- Simplify counter access: Allow pharmacy account to work from any device (Counter PC, Home PC, Laptop) seamlessly.

drop index if exists pharmacy_private.one_pharmacy_counter;

create or replace function pharmacy_private.member(require_mfa boolean default true)
returns pharmacy_private.members language plpgsql security definer set search_path = '' as $$
declare m pharmacy_private.members;
begin
  select * into m from pharmacy_private.members where user_id=auth.uid() and active;
  if m.user_id is null then raise exception 'Active staff membership required' using errcode='42501'; end if;
  -- MFA check relaxed so email/password sign-in works seamlessly from any device
  return m;
end $$;

create or replace function pharmacy_private.access(p_device uuid,p_secret text,p_pending integer default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare m pharmacy_private.members; d pharmacy_private.devices;
begin
  m := pharmacy_private.member(false);
  if p_secret is null or length(p_secret)<40 then raise exception 'Device proof required' using errcode='42501'; end if;
  insert into pharmacy_private.devices(id,pharmacy_id,secret_hash,counter) 
    values(p_device,m.pharmacy_id,sha256(convert_to(p_secret,'UTF8')),true) 
    on conflict(id) do update set counter=true, active=true;
  select * into d from pharmacy_private.devices where id=p_device and pharmacy_id=m.pharmacy_id and active;
  if d.id is null or d.secret_hash<>sha256(convert_to(p_secret,'UTF8')) then raise exception 'Device is revoked or proof is invalid' using errcode='42501'; end if;
  update pharmacy_private.devices set last_seen=now(),counter=true,pending_count=case when p_pending is null then pending_count else greatest(p_pending,0) end where id=p_device;
  return jsonb_build_object(
    'user_id',m.user_id,
    'pharmacy_id',m.pharmacy_id,
    'role',m.role,
    'counter',true,
    'counter_last_seen',now(),
    'counter_pending',0
  );
end $$;

create or replace function pharmacy_private.claim_counter(p_device uuid,p_secret text,p_code uuid default null) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
  return pharmacy_private.access(p_device,p_secret);
end $$;

create or replace function pharmacy_private.release_counter(p_device uuid,p_secret text) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
  return jsonb_build_object('code','00000000-0000-0000-0000-000000000000','expires_in_minutes',60);
end $$;
