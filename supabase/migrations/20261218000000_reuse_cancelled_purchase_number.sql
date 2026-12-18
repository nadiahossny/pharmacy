-- PharmaSys: a cancelled (voided) purchase invoice no longer blocks its number.
-- The owner can re-enter the same supplier invoice with the SAME number as on
-- the paper after cancelling a wrong entry. A duplicate of an ACTIVE invoice
-- for the same supplier is still refused.
-- Idempotent: safe to run more than once. Paste the whole file into the
-- Supabase SQL editor and run it (after 20261217000000_purchase_edit_and_void.sql).

begin;

do $$
declare f text; n int := 0;
begin
  select pg_get_functiondef('pharmacy_private.apply_core(jsonb)'::regprocedure) into f;
  f := replace(f, E'\r\n', E'\n');
  if position($m$voided_number_reuse$m$ in f) > 0 then
    raise notice 'Already applied.';
    return;
  end if;

  -- Normal purchase command.
  if position($old$and body->>'party_id' = doc->>'party_id' and body->>'reference' = doc->>'reference') then$old$ in f) > 0 then
    f := replace(f,
      $old$and body->>'party_id' = doc->>'party_id' and body->>'reference' = doc->>'reference') then$old$,
      $new$and body->>'party_id' = doc->>'party_id' and body->>'reference' = doc->>'reference' and body->'voided' is distinct from 'true'::jsonb /* voided_number_reuse */) then$new$);
    n := n + 1;
  end if;

  -- Smart import posting a vendor invoice.
  -- (E'' strings: the editor may paste this file with CRLF line endings.)
  if position(E'            and body->>\'reference\' = rec->>\'reference\'\n        ) then' in f) > 0 then
    f := replace(f,
      E'            and body->>\'reference\' = rec->>\'reference\'\n        ) then',
      E'            and body->>\'reference\' = rec->>\'reference\'\n            and body->\'voided\' is distinct from \'true\'::jsonb /* voided_number_reuse */\n        ) then');
    n := n + 1;
  end if;

  if n <> 2 then
    raise exception 'Purchase number check not found (% of 2 matched); nothing changed.', n;
  end if;
  execute f;
end $$;

revoke all on function pharmacy_private.apply_core(jsonb) from public, anon, authenticated;

commit;
