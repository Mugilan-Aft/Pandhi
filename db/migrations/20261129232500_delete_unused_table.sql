-- Delete an unused dining table (only when the table has never had a bill).

create or replace function app.delete_table(p_table_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.dining_tables%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );

  select * into saved
  from public.dining_tables
  where id = p_table_id
    and restaurant_id = actor.restaurant_id
  for update;
  if saved.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;

  if exists (
    select 1
    from public.bills
    where restaurant_id = actor.restaurant_id
      and table_id = saved.id
  ) then
    raise exception 'This table has bills and must be deactivated instead of deleted'
      using errcode = '23514';
  end if;

  if saved.status <> 'free' or exists (
    select 1
    from public.reservations
    where restaurant_id = actor.restaurant_id
      and table_id = saved.id
      and status = 'active'
  ) then
    raise exception 'Clear the table status or active reservation before deleting'
      using errcode = '23514';
  end if;

  update public.bill_events
  set table_id = null
  where restaurant_id = actor.restaurant_id
    and table_id = saved.id;

  delete from app.table_reservations
  where restaurant_id = actor.restaurant_id
    and table_id = saved.id;

  delete from public.reservations
  where restaurant_id = actor.restaurant_id
    and table_id = saved.id;

  delete from public.service_requests
  where restaurant_id = actor.restaurant_id
    and table_id = saved.id;

  delete from public.dining_tables
  where id = saved.id
    and restaurant_id = actor.restaurant_id;
end;
$$;

create or replace function app.tables_with_bills()
returns uuid[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  return coalesce((
    select array_agg(t.id)
    from public.dining_tables as t
    where t.restaurant_id = actor.restaurant_id
      and exists (
        select 1
        from public.bills as b
        where b.restaurant_id = actor.restaurant_id
          and b.table_id = t.id
      )
  ), '{}'::uuid[]);
end;
$$;

revoke all on function app.delete_table(uuid) from public, anon;
revoke all on function app.tables_with_bills() from public, anon;
grant execute on function app.delete_table(uuid) to authenticated, service_role;
grant execute on function app.tables_with_bills() to authenticated, service_role;

notify pgrst, 'reload schema';
