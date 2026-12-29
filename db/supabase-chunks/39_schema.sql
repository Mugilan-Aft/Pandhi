-- Reuse an open ticket only while it has not been printed. After arrival
-- print, the next QR append creates a new kot with only the new lines.
CREATE OR REPLACE FUNCTION app.capture_kot_line()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  station uuid;
  ticket uuid;
  next_no integer;
  origin text;
begin
  if new.kind::text <> 'item' or new.menu_item_id is null or new.kitchen_hold then
    return new;
  end if;
  if coalesce(pg_catalog.current_setting('app.bill_write', true), '') <> 'on'
    and coalesce(pg_catalog.current_setting('app.kot_write', true), '') <> 'on' then
    raise exception 'Tickets are created only with a bill' using errcode = '42501';
  end if;
  select item.station_id into station
  from public.menu_items as item
  where item.id = new.menu_item_id
    and item.restaurant_id = new.restaurant_id;
  if station is null then
    raise exception 'Item has no station' using errcode = '23502';
  end if;
  origin := case
    when new.customer_order_id is not null then 'customer_qr'
    else coalesce(
      nullif(pg_catalog.current_setting('app.kot_source', true), ''),
      'counter'
    )
  end;
  select kot.id into ticket
  from public.kots as kot
  where kot.bill_id = new.bill_id
    and kot.station_id = station
    and kot.source = origin
    and kot.printed_at is null
    and exists (
      select 1
      from public.kot_items as item
      where item.kot_id = kot.id
        and item.status <> 'served'
    )
  order by kot.created_at desc
  limit 1;
  if ticket is null then
    select coalesce(pg_catalog.max(kot.kot_no), 0) + 1 into next_no
    from public.kots as kot
    where kot.restaurant_id = new.restaurant_id;
    insert into public.kots (restaurant_id, bill_id, station_id, kot_no, source)
    values (new.restaurant_id, new.bill_id, station, next_no, origin)
    returning id into ticket;
  end if;
  insert into public.kot_items (
    restaurant_id, kot_id, bill_line_id, station_id, status
  )
  values (new.restaurant_id, ticket, new.id, station, 'new');
  perform app.post_line_stock(new.id, 'kot');
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION app.release_held_lines(p_order_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  held public.bill_lines%rowtype;
  station uuid;
  ticket uuid;
  next_no integer;
  previous text;
  origin text;
begin
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  for held in
    select * from public.bill_lines
    where customer_order_id = p_order_id
      and kitchen_hold
      and kind = 'item'
  loop
    select item.station_id into station
    from public.menu_items as item
    where item.id = held.menu_item_id
      and item.restaurant_id = held.restaurant_id;
    if station is null then
      continue;
    end if;
    origin := case
      when held.customer_order_id is not null then 'customer_qr'
      else coalesce(
        nullif(pg_catalog.current_setting('app.kot_source', true), ''),
        'counter'
      )
    end;
    select kot.id into ticket
    from public.kots as kot
    where kot.bill_id = held.bill_id
      and kot.station_id = station
      and kot.source = origin
      and kot.printed_at is null
      and exists (
        select 1 from public.kot_items as kot_item
        where kot_item.kot_id = kot.id and kot_item.status <> 'served'
      )
    order by kot.created_at desc
    limit 1;
    if ticket is null then
      select coalesce(pg_catalog.max(kot.kot_no), 0) + 1 into next_no
      from public.kots as kot
      where kot.restaurant_id = held.restaurant_id;
      insert into public.kots (restaurant_id, bill_id, station_id, kot_no, source)
      values (held.restaurant_id, held.bill_id, station, next_no, origin)
      returning id into ticket;
    end if;
    insert into public.kot_items (
      restaurant_id, kot_id, bill_line_id, station_id, status
    )
    values (held.restaurant_id, ticket, held.id, station, 'new');
    perform app.post_line_stock(held.id, 'kot');
    update public.bill_lines set kitchen_hold = false where id = held.id;
  end loop;
  perform app.restore_bill_write(previous);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

-- Staff marks a ticket printed only after the till job succeeds.
CREATE OR REPLACE FUNCTION app.mark_kot_printed(p_kot_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  ticket public.kots%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role
  );
  select * into ticket
  from public.kots
  where id = p_kot_id
    and restaurant_id = actor.restaurant_id
  for update;
  if ticket.id is null then
    return jsonb_build_object('error', 'Kitchen ticket was not found.');
  end if;
  if ticket.printed_at is not null then
    return jsonb_build_object('ok', true, 'printed_at', ticket.printed_at);
  end if;
  update public.kots
  set printed_at = clock_timestamp(),
      updated_at = clock_timestamp()
  where id = ticket.id
  returning * into ticket;
  return jsonb_build_object('ok', true, 'printed_at', ticket.printed_at);
end;
$function$;

revoke all on function app.mark_kot_printed(uuid) from public;
grant execute on function app.mark_kot_printed(uuid) to authenticated;

-- Guest order view: bill request state for the QR menu confirmation sheet.
CREATE OR REPLACE FUNCTION app.customer_order_view(p_order public.customer_orders)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  bill public.bills%rowtype;
  kitchen text;
  lines jsonb;
  bill_requested boolean;
begin
  select * into bill from public.bills where id = p_order.bill_id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', line.item_name,
    'variant', line.variant_name,
    'qty', line.qty,
    'lineTotalPaise', line.line_total_paise
  ) order by line.sort_order), '[]'::jsonb)
  into lines
  from public.bill_lines as line
  where line.bill_id = bill.id
    and line.kind = 'item';
  kitchen := app.derive_bill_kitchen_status(bill.id)::text;
  bill_requested := exists (
    select 1
    from public.bill_events as event
    where event.bill_id = bill.id
      and event.action = 'bill_requested'
      and event.handled_at is null
  );
  return jsonb_build_object(
    'orderRef', p_order.order_ref,
    'billNo', bill.bill_no,
    'state', case
      when bill.status = 'settled' then 'settled'
      when p_order.status = 'waiting' then 'waiting'
      when kitchen is null then 'received'
      else kitchen
    end,
    'billRequested', bill_requested,
    'totalPaise', bill.total_paise,
    'lines', lines,
    'canRate', bill.status = 'settled' and not exists (
      select 1 from public.bill_feedback as feedback where feedback.bill_id = bill.id
    ),
    'rated', exists (
      select 1 from public.bill_feedback as feedback where feedback.bill_id = bill.id
    )
  );
end;
$function$;

-- >>> 20261209100000_delete_staff_member.sql
-- Delete a team member (owner only).
--
-- A person who appears anywhere in the records (bills, payments, shifts,
-- attendance, stock, audit, ...) is archived: inactive, dated, without a PIN,
-- and hidden from the Team screen. Their row stays, so old records keep a
-- name. A person who appears nowhere is deleted.
--
-- The caller (src/lib/auth/actions.ts) closes the Neon Auth login afterwards.

alter table public.staff add column archived_at timestamptz;

alter table public.staff
  add constraint staff_archived_inactive_chk
  check (archived_at is null or not active);

comment on column public.staff.archived_at is
  'When the owner deleted this person. The row is kept for the records.';

alter table public.settings_events
  drop constraint settings_events_action_check;
alter table public.settings_events
  add constraint settings_events_action_check check (action in (
    'logo_changed', 'logo_removed', 'print_logo_changed',
    'approval_policy_changed', 'staff_archived', 'staff_deleted'
  ));

-- As before, plus: an archived row never changes again. Their login is
-- closed, so "reactivating" one would only look as if it worked.
create or replace function app.guard_staff_last_owner()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.archived_at is not null then
    raise exception 'This person was deleted. Add them again instead.'
      using errcode = '42501';
  end if;
  if old.role = 'owner'::public.staff_role
    and old.active
    and (not new.active or new.role <> 'owner'::public.staff_role)
  then
    if not exists (
      select 1
      from public.staff as other
      where other.restaurant_id = old.restaurant_id
        and other.id <> old.id
        and other.role = 'owner'::public.staff_role
        and other.active
    ) then
      raise exception 'Cannot deactivate or demote the last active owner'
        using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

-- Whether any record names this user. Read from the foreign keys, so a table
-- added later counts without changing this function. Not counted: their staff
-- row, and their own inbox.
create or replace function app.user_has_history(p_user_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  ref record;
  is_named boolean;
begin
  for ref in
    select key.conrelid::pg_catalog.regclass as table_name, col.attname
    from pg_catalog.pg_constraint as key
    join pg_catalog.pg_class as tbl on tbl.oid = key.conrelid
    join pg_catalog.pg_namespace as nsp on nsp.oid = tbl.relnamespace
    join pg_catalog.pg_attribute as col
      on col.attrelid = key.conrelid and col.attnum = key.conkey[1]
    where key.contype = 'f'
      and key.confrelid = 'auth.users'::pg_catalog.regclass
      and nsp.nspname in ('public', 'app')
      and key.conrelid not in (
        'public.staff'::pg_catalog.regclass,
        'public.notifications'::pg_catalog.regclass
      )
  loop
    execute pg_catalog.format(
      'select exists (select 1 from %s where %I = $1)',
      ref.table_name, ref.attname
    ) into is_named using p_user_id;
    if is_named then
      return true;
    end if;
  end loop;
  return false;
end;
$$;

revoke all on function app.user_has_history(uuid)
  from public, anon, authenticated;

create or replace function app.delete_staff_member(p_staff_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller uuid := (select auth.uid());
  restaurant uuid;
  person public.staff;
  outcome text;
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can delete staff' using errcode = '42501';
  end if;
  restaurant := (select app.current_restaurant_id());

  -- One at a time: two owners deleting each other must not both succeed.
  perform 1
  from public.staff as member
  where member.restaurant_id = restaurant
    and (member.role = 'owner'::public.staff_role or member.id = p_staff_id)
  order by member.id
  for update;

  if not exists (
    select 1
    from public.staff as me
    where me.user_id = caller
      and me.restaurant_id = restaurant
      and me.role = 'owner'::public.staff_role
      and me.active
  ) then
    raise exception 'only the owner can delete staff' using errcode = '42501';
  end if;

  select * into person
  from public.staff as member
  where member.id = p_staff_id
    and member.restaurant_id = restaurant
    and member.archived_at is null;
  if not found then
    raise exception 'Team member not found' using errcode = 'P0002';
  end if;

  if person.role = 'owner'::public.staff_role
    and person.active
    and not exists (
      select 1
      from public.staff as other
      where other.restaurant_id = restaurant
        and other.id <> person.id
        and other.role = 'owner'::public.staff_role
        and other.active
    )
  then
    raise exception 'Cannot delete the last active owner'
      using errcode = '42501';
  end if;
  if person.user_id = caller then
    raise exception 'You cannot delete yourself' using errcode = '42501';
  end if;

  if app.user_has_history(person.user_id) then
    outcome := 'archived';
    update public.staff
    set active = false, archived_at = pg_catalog.now(), pin_hash = null
    where id = person.id;
  else
    outcome := 'deleted';
    delete from public.notifications where user_id = person.user_id;
    delete from public.staff where id = person.id;
  end if;

  insert into public.settings_events (
    restaurant_id, actor_id, action, before, after
  )
  values (
    restaurant,
    caller,
    'staff_' || outcome,
    pg_catalog.jsonb_build_object(
      'staff_id', person.id,
      'user_id', person.user_id,
      'display_name', person.display_name,
      'role', person.role,
      'active', person.active
    ),
    null
  );

  return pg_catalog.jsonb_build_object(
    'outcome', outcome,
    'user_id', person.user_id
  );
end;
$$;

revoke all on function app.delete_staff_member(uuid) from public, anon;
grant execute on function app.delete_staff_member(uuid) to authenticated;

-- As before, without the archived people.
create or replace function app.team_directory()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  restaurant uuid;
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can read the team directory'
      using errcode = '42501';
  end if;

  restaurant := (select app.current_restaurant_id());
  if restaurant is null then
    return '[]'::jsonb;
  end if;

  return coalesce((
    select jsonb_agg(
      jsonb_build_object(
        'id', member.id,
        'userId', member.user_id,
        'displayName', coalesce(
          nullif(btrim(member.display_name), ''),
          initcap(member.role::text)
        ),
        'email', coalesce(account.email, ''),
        'role', member.role,
        'active', member.active,
        'lastSignInAt', (
          select max(sess.created_at)
          from auth.sessions as sess
          where sess.user_id = account.id
        ),
        'hasPin', member.pin_hash is not null
      )
      order by member.active desc, member.role, member.display_name, account.email
    )
    from public.staff as member
    join auth.users as account on account.id = member.user_id
    where member.restaurant_id = restaurant
      and member.archived_at is null
  ), '[]'::jsonb);
end;
$$;

-- >>> 20261209110000_print_before_payment.sql
-- The bill is printed before it is paid.
--
-- bills.printed_total_paise and printed_at hold the last total put on paper
-- for an open bill. When the total changes after that, the bill is marked
-- (and stays marked, so a second print cannot hide the change), settle_bill
-- asks for a new print, and a manager must approve unless the owner turned
-- the "edit_after_print" switch off. Every print, failed print and change
-- is a bill_events row. Nothing is removed and old tills keep working.

alter table public.bills
  add column printed_total_paise bigint check (printed_total_paise >= 0),
  add column printed_at timestamptz,
  add column changed_after_print boolean not null default false;

comment on column public.bills.printed_total_paise is
  'The total on the last bill printed for the guest before payment.';
comment on column public.bills.changed_after_print is
  'The total changed after a print. Never cleared: settling needs a manager.';

-- ---------------------------------------------------------------------------
-- The approval switch. The others are off until turned on; this one is on
-- until the owner turns it off.
-- ---------------------------------------------------------------------------

create or replace function app.approval_policy_valid(p_policy jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select pg_catalog.jsonb_typeof(p_policy) = 'object'
    and not exists (
      select 1
      from pg_catalog.jsonb_each(p_policy) as entry
      where entry.key not in (
          'discount', 'bill_edit', 'bill_delete', 'refund', 'upi_without_utr',
          'wastage', 'edit_after_print'
        )
        or pg_catalog.jsonb_typeof(entry.value) <> 'boolean'
    );
$$;

create or replace function app.approval_required(p_restaurant_id uuid, p_action text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (
      select (restaurant.approval_policy ->> p_action)::boolean
      from public.restaurants as restaurant
      where restaurant.id = p_restaurant_id
    ),
    p_action = 'edit_after_print'
  );
$$;

-- ---------------------------------------------------------------------------
-- A change after the print.
-- ---------------------------------------------------------------------------

create function app.mark_changed_after_print()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.changed_after_print := true;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    old.restaurant_id,
    old.id,
    (select auth.uid()),
    'changed_after_print',
    jsonb_build_object(
      'printed_total_paise', old.printed_total_paise,
      'printed_at', old.printed_at,
      'total_paise', old.total_paise
    ),
    jsonb_build_object('total_paise', new.total_paise)
  );
  return new;
end;
$$;

revoke all on function app.mark_changed_after_print() from public, anon, authenticated;

create trigger bills_mark_changed_after_print
before update of total_paise on public.bills
for each row
when (
  old.status = 'open'
  and old.printed_total_paise is not null
  and new.total_paise is distinct from old.total_paise
)
execute function app.mark_changed_after_print();

-- ---------------------------------------------------------------------------
-- What printing still asks of a bill.
-- ---------------------------------------------------------------------------

create function app.bill_print_checks(p_bill public.bills)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  failed boolean;
begin
  -- Tried at this total and the printer said no, since the last good print.
  failed := exists (
    select 1
    from public.bill_events as event
    where event.bill_id = p_bill.id
      and event.action = 'bill_print_failed'
      and (event.after->>'total_paise')::bigint = p_bill.total_paise
      and (p_bill.printed_at is null or event.at >= p_bill.printed_at)
  ) and p_bill.printed_total_paise is distinct from p_bill.total_paise;
  return jsonb_build_object(
    'id', p_bill.id,
    'bill_no', p_bill.bill_no,
    'status', p_bill.status,
    'total_paise', p_bill.total_paise,
    'printed_total_paise', p_bill.printed_total_paise,
    'printed_at', p_bill.printed_at,
    'print_failed', failed,
    'needs_print', p_bill.status = 'open'
      and not failed
      and p_bill.printed_total_paise is distinct from p_bill.total_paise,
    'needs_approval', p_bill.status = 'open'
      and p_bill.changed_after_print
      and app.approval_required(p_bill.restaurant_id, 'edit_after_print')
  );
end;
$$;

revoke all on function app.bill_print_checks(public.bills) from public, anon, authenticated;

-- One order can be several bills (one for each counter), so this takes a
-- list and adds the totals up here, not in the till.
create function app.bill_print_state(p_bill_ids uuid[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  wanted uuid[];
  states jsonb := '[]'::jsonb;
  total bigint := 0;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select coalesce(array_agg(distinct id), '{}'::uuid[]) into wanted
  from unnest(p_bill_ids) as id;
  for bill in
    select * from public.bills
    where id = any (wanted)
      and restaurant_id = actor.restaurant_id
    order by array_position(p_bill_ids, id)
  loop
    states := states || jsonb_build_array(app.bill_print_checks(bill));
    total := total + bill.total_paise;
  end loop;
  if cardinality(wanted) = 0 or jsonb_array_length(states) <> cardinality(wanted) then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  return jsonb_build_object('total_paise', total, 'bills', states);
end;
$$;

revoke all on function app.bill_print_state(uuid[]) from public, anon;
grant execute on function app.bill_print_state(uuid[]) to authenticated;

-- One call for each bill sent to the printer. p_total_paise is the total on
-- that paper: a bill that changed on the way counts as changed after print.
create function app.record_bill_print(
  p_bill_id uuid,
  p_total_paise bigint,
  p_printed boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_printed is null or p_total_paise is null then
    raise exception 'Say which total was printed' using errcode = '22023';
  end if;
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;

  previous := app.with_bill_write(
    pg_catalog.current_setting('app.bill_write', true)
  );
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    case when p_printed then 'bill_printed' else 'bill_print_failed' end,
    case
      when bill.printed_total_paise is null then null
      else jsonb_build_object('printed_total_paise', bill.printed_total_paise)
    end,
    jsonb_build_object(
      'printed', p_printed,
      'status', bill.status,
      'total_paise', p_total_paise
    )
  );
  -- A paid bill never changes: its reprints are only logged.
  if p_printed and bill.status = 'open' then
    update public.bills
    set
      printed_total_paise = p_total_paise,
      printed_at = pg_catalog.now(),
      changed_after_print =
        changed_after_print or p_total_paise is distinct from total_paise
    where id = bill.id
    returning * into bill;
  end if;
  perform app.restore_bill_write(previous);
  return app.bill_print_checks(bill);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

revoke all on function app.record_bill_print(uuid, bigint, boolean) from public, anon;
grant execute on function app.record_bill_print(uuid, bigint, boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- settle_bill, as before, plus the print checks and an optional manager PIN.
-- Calls with two arguments still work.
-- ---------------------------------------------------------------------------

drop function app.settle_bill(uuid, jsonb);