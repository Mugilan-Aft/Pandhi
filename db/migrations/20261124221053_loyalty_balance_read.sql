-- The balance is the sum of the ledger, including rows written earlier in the
-- same settlement. A stable function can keep the snapshot from before those rows.

create or replace function app.loyalty_balance(p_customer_id uuid)
returns integer
language sql
volatile
security definer
set search_path = ''
as $$
  select coalesce(sum(entry.points), 0)::integer
  from public.loyalty_ledger as entry
  where entry.customer_id = p_customer_id;
$$;

revoke all on function app.loyalty_balance(uuid) from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';
