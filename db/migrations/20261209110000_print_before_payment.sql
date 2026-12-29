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

revoke all on function app.mark_changed_after_print() from public, anonymous, authenticated;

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

revoke all on function app.bill_print_checks(public.bills) from public, anonymous, authenticated;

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

revoke all on function app.bill_print_state(uuid[]) from public, anonymous;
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

revoke all on function app.record_bill_print(uuid, bigint, boolean) from public, anonymous;
grant execute on function app.record_bill_print(uuid, bigint, boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- settle_bill, as before, plus the print checks and an optional manager PIN.
-- Calls with two arguments still work.
-- ---------------------------------------------------------------------------

drop function app.settle_bill(uuid, jsonb);

CREATE OR REPLACE FUNCTION app.settle_bill(
  p_bill_id uuid,
  p_payments jsonb,
  p_manager_pin text default null
)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  payment jsonb;
  channel public.payment_channels%rowtype;
  method text;
  amount bigint;
  paid bigint := 0;
  utr text;
  pin text;
  no_utr boolean;
  no_utr_reason text;
  reference text;
  approver uuid;
  next_status public.payment_status;
  confirmed uuid;
  chosen_channel uuid;
  previous text;
  settled boolean;
  print_state jsonb;
  change_approver uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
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
    raise exception 'Only an open bill can be settled' using errcode = '42501';
  end if;
  if exists (
    select 1 from public.payments where bill_id = bill.id
  ) then
    raise exception 'This bill already has payments' using errcode = '42501';
  end if;
  if p_payments is null or jsonb_typeof(p_payments) <> 'array' or jsonb_array_length(p_payments) = 0 then
    raise exception 'At least one payment is required' using errcode = '23514';
  end if;

  for payment in select value from jsonb_array_elements(p_payments)
  loop
    method := payment->>'method';
    if method not in ('cash', 'card', 'upi', 'wallet', 'loyalty', 'other') then
      raise exception 'Payment method is not recognised' using errcode = '22023';
    end if;
    if coalesce(payment->>'amount_paise', '') !~ '^[1-9][0-9]*$' then
      raise exception 'Payment amount must be a positive number of paise' using errcode = '23514';
    end if;
    paid := paid + (payment->>'amount_paise')::bigint;
    if method = 'upi' then
      utr := nullif(payment->>'utr_last4', '');
      if utr is not null and utr !~ '^[0-9]{4}$' then
        raise exception 'Enter the last 4 digits of the UTR' using errcode = '23514';
      end if;
      if nullif(payment->>'channel_id', '') is not null then
        select * into channel
        from public.payment_channels
        where id = (payment->>'channel_id')::uuid
          and restaurant_id = actor.restaurant_id
          and enabled;
        if not found then
          raise exception 'Payment channel was not found' using errcode = 'P0002';
        end if;
        if channel.type = 'phonepe_static' then
          raise exception 'NOT_CONFIGURED' using errcode = '0A000';
        end if;
        if channel.type = 'razorpay' then
          raise exception 'Razorpay is confirmed by the payment provider' using errcode = '42501';
        end if;
      end if;
    end if;
  end loop;
  if paid <> bill.total_paise then
    raise exception 'Payments must equal the bill total' using errcode = '23514';
  end if;

  -- The guest holds paper with another total: print again, and a manager
  -- approves. A failed print counts as tried, so the printer never blocks.
  print_state := app.bill_print_checks(bill);
  if bill.printed_total_paise is not null and (print_state->>'needs_print')::boolean then
    raise exception 'The bill changed after it was printed. Print it again.'
      using errcode = '42501';
  end if;
  if (print_state->>'needs_approval')::boolean then
    change_approver := app.require_approval(
      actor.restaurant_id, 'edit_after_print', p_manager_pin
    );
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  if change_approver is not null then
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, before, after
    )
    values (
      actor.restaurant_id,
      bill.id,
      change_approver,
      'print_change_approved',
      jsonb_build_object('printed_total_paise', bill.printed_total_paise),
      jsonb_build_object('total_paise', bill.total_paise, 'settled_by', actor.user_id)
    );
  end if;
  for payment in select value from jsonb_array_elements(p_payments)
  loop
    method := payment->>'method';
    amount := (payment->>'amount_paise')::bigint;
    utr := nullif(payment->>'utr_last4', '');
    reference := nullif(payment->>'reference', '');
    pin := nullif(payment->>'manager_pin', '');
    approver := null;
    confirmed := null;
    no_utr := false;
    next_status := 'captured';
    chosen_channel := nullif(payment->>'channel_id', '')::uuid;
    if method = 'upi' then
      if utr is not null then
        confirmed := actor.user_id;
      elsif app.approval_required(actor.restaurant_id, 'upi_without_utr') and pin is null then
        -- The policy asks for a PIN and none was given: wait for confirmation.
        next_status := 'pending';
      else
        if app.approval_required(actor.restaurant_id, 'upi_without_utr') then
          approver := app.manager_approver(pin);
          if approver is null then
            perform app.restore_bill_write(previous);
            raise exception 'Manager PIN was not accepted' using errcode = '42501';
          end if;
          confirmed := approver;
        else
          confirmed := actor.user_id;
        end if;
        no_utr := true;
        no_utr_reason := btrim(coalesce(payment->>'no_utr_reason', ''));
        if no_utr_reason = '' or char_length(no_utr_reason) > 200 then
          perform app.restore_bill_write(previous);
          raise exception 'Choose why there is no UTR' using errcode = '23514';
        end if;
        perform pg_catalog.set_config('app.no_utr_reason', no_utr_reason, true);
      end if;
    else
      confirmed := actor.user_id;
    end if;
    insert into public.payments (
      restaurant_id,
      bill_id,
      amount_paise,
      method,
      reference,
      status,
      channel_id,
      utr_last4,
      confirmed_by,
      confirmed_at,
      confirmed_without_utr
    )
    values (
      actor.restaurant_id,
      bill.id,
      amount,
      method::public.payment_method,
      reference,
      next_status,
      chosen_channel,
      case when next_status = 'captured' then utr else null end,
      case when next_status = 'captured' then confirmed else null end,
      case when next_status = 'captured' then pg_catalog.now() else null end,
      next_status = 'captured' and no_utr
    );
  end loop;
  perform app.restore_bill_write(previous);
  settled := app.settle_if_covered(bill.id);
  select status into bill.status from public.bills where id = bill.id;
  return jsonb_build_object(
    'id', bill.id,
    'bill_no', bill.bill_no,
    'status', bill.status,
    'total_paise', bill.total_paise,
    'settled', settled,
    'payments', app.payment_rows(bill.id)
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

revoke all on function app.settle_bill(uuid, jsonb, text) from public, anonymous;
grant execute on function app.settle_bill(uuid, jsonb, text) to authenticated;
