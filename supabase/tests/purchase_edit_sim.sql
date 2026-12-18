-- Local-only simulation of the purchase_edit command
-- (migrations/20261217000000_purchase_edit_and_void.sql).
-- Run on a throwaway local Postgres, never on production:
--   psql -p <port> -U postgres -d <scratch_db> -f tests/purchase_edit_sim.sql
\set ON_ERROR_STOP 1
create schema if not exists auth;
create or replace function auth.jwt() returns jsonb language sql as $$ select '{}'::jsonb $$;
create schema pharmacy_private;
create sequence pharmacy_private.entity_changes;
create table pharmacy_private.members(pharmacy_id uuid, user_id uuid, role text, display_name text, email text);
create table pharmacy_private.devices(id uuid primary key, pharmacy_id uuid, active boolean, counter boolean, secret_hash bytea);
create table pharmacy_private.entities(pharmacy_id uuid, id text, kind text, version int, body jsonb,
  change_seq bigint not null default nextval('pharmacy_private.entity_changes'), primary key(pharmacy_id,id));
create table pharmacy_private.commands(pharmacy_id uuid, id uuid, actor_id uuid, device_id uuid, operation text, request jsonb, received_at timestamptz, primary key(pharmacy_id,id));
create or replace function pharmacy_private.member(require_mfa boolean default true) returns pharmacy_private.members
language sql as $$ select * from pharmacy_private.members limit 1 $$;
create or replace function pharmacy_private.nonnegative(v jsonb) returns bigint language plpgsql as $$
begin if v is null or jsonb_typeof(v) <> 'number' or (v::text)::numeric < 0 or (v::text)::numeric <> trunc((v::text)::numeric) then
  raise exception 'Invalid nonnegative value'; end if; return (v::text)::bigint; end $$;
create or replace function pharmacy_private.sync_projection(uuid, text, jsonb, text) returns void language sql as $$ select $$;
create or replace function pharmacy_private.rebase_stock_command(uuid, jsonb) returns jsonb language sql as $$ select $2 $$;
create or replace function pharmacy_private.apply_core(jsonb) returns jsonb language sql as $$ select '{"core":true}'::jsonb $$;
