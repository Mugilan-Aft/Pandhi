-- Table-freeing actions: cancel empty bills, clear bill requests without deleting
-- history, record table audit events on reservations/bill actions, and derive
-- dining_tables.status solely inside app.refresh_table_status.

alter table public.bill_events
  alter column bill_id drop not null,
  add column if not exists table_id uuid references public.dining_tables (id),
  add column if not exists handled_at timestamptz,
  add column if not exists handled_by uuid references auth.users (id);

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'bill_events_target_check'
      and conrelid = 'public.bill_events'::regclass
  ) then
    alter table public.bill_events
      add constraint bill_events_target_check
      check (bill_id is not null or table_id is not null);
  end if;
end $$;

create index if not exists bill_events_table_id_idx
  on public.bill_events (table_id)
  where table_id is not null;

create or replace function app.refresh_table_status(p_table_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  next_status public.table_status;
begin
  if p_table_id is null then
    return;
  end if;

  if exists (
    select 1
    from public.bills as bill
    join public.bill_events as event on event.bill_id = bill.id
    where bill.table_id = p_table_id
      and bill.status = 'open'
      and event.action = 'bill_requested'
      and event.handled_at is null
  ) then
    next_status := 'bill_requested';
  elsif exists (
    select 1
    from public.bills as bill
    where bill.table_id = p_table_id
      and bill.status = 'open'
  ) then
    next_status := 'occupied';
  elsif exists (
    select 1
    from public.reservations as reservation
    where reservation.table_id = p_table_id
      and reservation.status = 'active'
  ) or exists (
    select 1
    from app.table_reservations as legacy
    where legacy.table_id = p_table_id
      and legacy.active
  ) then
    next_status := 'reserved';
  else
    next_status := 'free';
  end if;

  update public.dining_tables
  set status = next_status
  where id = p_table_id
    and status is distinct from next_status;
end;
$$;

create or replace function app.touch_table_from_bill_event()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  seated uuid;
begin
  if new.bill_id is not null then
    select table_id into seated
    from public.bills
    where id = new.bill_id;
  end if;
  perform app.refresh_table_status(coalesce(seated, new.table_id));
  return new;
end;
$$;

create or replace function app.cancel_empty_bill(p_bill_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  previous text;
  next_table_status public.table_status;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;

  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if bill.status <> 'open' then
    raise exception 'Only an open bill can be cancelled' using errcode = '42501';
  end if;
  if exists (
    select 1
    from public.bill_lines as line
    where line.bill_id = bill.id
  ) or bill.total_paise <> 0 or exists (
    select 1
    from public.payments as payment
    where payment.bill_id = bill.id
  ) then
    raise exception 'Bills with items cannot be cancelled without settling or manager void'
      using errcode = '42501';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));

  update public.bills
  set status = 'void'
  where id = bill.id;

  insert into public.bill_events (
    restaurant_id, bill_id, table_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    bill.id,
    bill.table_id,
    actor.user_id,
    'empty_bill_cancelled',
    jsonb_build_object(
      'status', bill.status,
      'total_paise', bill.total_paise,
      'table_id', bill.table_id
    ),
    jsonb_build_object(
      'status', 'void',
      'total_paise', bill.total_paise,
      'table_id', bill.table_id
    ),
    'Empty bill cancelled'
  );

  if bill.table_id is not null then
    perform app.refresh_table_status(bill.table_id);
    select status into next_table_status
    from public.dining_tables
    where id = bill.table_id;
  end if;

  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'id', bill.id,
    'bill_no', bill.bill_no,
    'status', 'void',
    'table_id', bill.table_id,
    'table_status', next_table_status::text
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.clear_bill_request(p_table_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  seated public.dining_tables%rowtype;
  open_bill public.bills%rowtype;
  cleared_count integer := 0;
  bill_cleared integer := 0;
  handled_ts timestamptz := pg_catalog.now();
  previous text;
  next_table_status public.table_status;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  select * into seated
  from public.dining_tables
  where id = p_table_id
    and restaurant_id = actor.restaurant_id
  for update;

  if seated.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));

  for open_bill in
    select *
    from public.bills as bill
    where bill.table_id = seated.id
      and bill.restaurant_id = actor.restaurant_id
      and bill.status = 'open'
    for update
  loop
    update public.bill_events as event
    set handled_at = handled_ts,
        handled_by = actor.user_id
    where event.bill_id = open_bill.id
      and event.action = 'bill_requested'
      and event.handled_at is null;

    get diagnostics bill_cleared = row_count;
    if bill_cleared > 0 then
      cleared_count := cleared_count + bill_cleared;
      insert into public.bill_events (
        restaurant_id, bill_id, table_id, actor_id, action, before, after, reason
      )
      values (
        actor.restaurant_id,
        open_bill.id,
        seated.id,
        actor.user_id,
        'bill_request_cleared',
        jsonb_build_object(
          'status', seated.status,
          'total_paise', open_bill.total_paise,
          'table_id', seated.id
        ),
        jsonb_build_object(
          'status', 'occupied',
          'total_paise', open_bill.total_paise,
          'table_id', seated.id,
          'cleared', bill_cleared
        ),
        'Bill request cleared'
      );
    end if;
  end loop;

  if cleared_count = 0 then
    perform app.restore_bill_write(previous);
    raise exception 'No active bill request on this table' using errcode = 'P0002';
  end if;

  perform app.refresh_table_status(seated.id);
  select status into next_table_status
  from public.dining_tables
  where id = seated.id;

  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'table_id', seated.id,
    'status', next_table_status::text,
    'cleared', cleared_count
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.release_table(p_table_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  seated public.dining_tables%rowtype;
  next_table_status public.table_status;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  select * into seated
  from public.dining_tables
  where id = p_table_id
    and restaurant_id = actor.restaurant_id
  for update;

  if seated.id is null then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;

  update public.reservations
  set status = 'cancelled',
      released_at = pg_catalog.now()
  where table_id = seated.id
    and restaurant_id = actor.restaurant_id
    and status = 'active';

  update app.table_reservations
  set active = false
  where table_id = seated.id
    and restaurant_id = actor.restaurant_id
    and active;

  perform app.refresh_table_status(seated.id);
  select status into next_table_status
  from public.dining_tables
  where id = seated.id;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_events (
    restaurant_id, bill_id, table_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    null,
    seated.id,
    actor.user_id,
    'reservation_cleared',
    jsonb_build_object('status', seated.status, 'table_id', seated.id),
    jsonb_build_object('status', next_table_status::text, 'table_id', seated.id),
    'Reservation cleared'
  );
  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'table_id', seated.id,
    'status', next_table_status::text
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

revoke all on function app.refresh_table_status(uuid) from public, anon, authenticated;
revoke all on function app.touch_table_from_bill_event() from public, anon, authenticated;
revoke all on function app.cancel_empty_bill(uuid) from public, anon;
grant execute on function app.cancel_empty_bill(uuid) to authenticated, service_role;
revoke all on function app.clear_bill_request(uuid) from public, anon;
grant execute on function app.clear_bill_request(uuid) to authenticated, service_role;
revoke all on function app.release_table(uuid) from public, anon;
grant execute on function app.release_table(uuid) to authenticated, service_role;
