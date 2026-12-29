alter table public.restaurants
  add column require_upi_confirmation boolean not null default true;

alter table public.payments
  add column confirmed_without_utr boolean not null default false,
  add constraint payments_confirmed_without_utr_chk check (
    not confirmed_without_utr
    or (
      method = 'upi'
      and status = 'captured'
      and utr_last4 is null
      and confirmed_by is not null
    )
  );

create or replace function app.guard_upi_payment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  require_confirmation boolean;
begin
  if new.method <> 'upi' then
    return new;
  end if;

  if new.channel_id is null
    and new.provider_order_id is null
    and new.provider_payment_id is null
    and new.source is distinct from 'webhook'
  then
    raise exception 'Choose a UPI channel' using errcode = '23514';
  end if;
  if new.provider_payment_id is not null then
    new.source := 'webhook';
  end if;

  select restaurant.require_upi_confirmation into require_confirmation
  from public.restaurants as restaurant
  where restaurant.id = new.restaurant_id;
  require_confirmation := coalesce(require_confirmation, true);

  if new.status = 'pending'
    and new.utr_last4 is null
    and new.confirmed_by is null
    and new.source is distinct from 'webhook'
    and not require_confirmation
    and auth.uid() is not null
  then
    new.status := 'captured';
    new.confirmed_by := auth.uid();
    new.confirmed_at := pg_catalog.now();
    new.confirmed_without_utr := true;
  end if;

  if new.status = 'captured'
    and new.utr_last4 is null
    and new.confirmed_by is null
    and new.source is distinct from 'webhook'
  then
    raise exception 'Enter the last 4 digits of the UTR, or a manager PIN'
      using errcode = '23514';
  end if;

  if new.confirmed_without_utr then
    if require_confirmation
      or new.status <> 'captured'
      or new.utr_last4 is not null
      or new.confirmed_by is null
    then
      raise exception 'UPI confirmation without a UTR is not allowed'
        using errcode = '42501';
    end if;
    if tg_op = 'INSERT' then
      insert into public.bill_events (
        restaurant_id, bill_id, actor_id, action, after
      )
      values (
        new.restaurant_id,
        new.bill_id,
        new.confirmed_by,
        'upi_confirmed_without_utr',
        jsonb_build_object(
          'payment_id', new.id,
          'confirmed_without_utr', true,
          'confirmed_by', new.confirmed_by
        )
      );
    end if;
  end if;

  return new;
end;
$$;

create or replace function app.get_upi_confirmation_setting()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  required boolean;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select restaurant.require_upi_confirmation into required
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id;
  return coalesce(required, true);
end;
$$;

create or replace function app.save_upi_confirmation_setting(p_required boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved boolean;
begin
  actor := app.billing_actor('owner'::public.staff_role);
  if p_required is null then
    raise exception 'Choose whether UPI confirmation is required'
      using errcode = '23514';
  end if;
  update public.restaurants
  set require_upi_confirmation = p_required
  where id = actor.restaurant_id
  returning require_upi_confirmation into saved;
  return saved;
end;
$$;

create or replace function app.loyalty_redemption_quote(
  p_customer_id uuid,
  p_bill_total_paise bigint
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  person public.customers%rowtype;
  program public.loyalty_programs%rowtype;
  available_points integer;
  redeem_points integer := 0;
  redemption_paise bigint := 0;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_bill_total_paise is null or p_bill_total_paise < 0 then
    raise exception 'Bill total is not valid' using errcode = '23514';
  end if;
  select * into person
  from public.customers
  where id = p_customer_id
    and restaurant_id = actor.restaurant_id
    and deleted_at is null;
  if person.id is null then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if person.phone_verified_until is null
    or person.phone_verified_until <= pg_catalog.now()
  then
    raise exception 'Verify the phone before redeeming points'
      using errcode = '42501';
  end if;
  select * into program
  from public.loyalty_programs
  where restaurant_id = actor.restaurant_id
    and active;
  available_points := app.loyalty_balance(person.id);
  if program.id is not null and available_points > 0 then
    redeem_points := least(
      available_points,
      (p_bill_total_paise / program.redeem_value_paise)::integer
    );
    redemption_paise := redeem_points * program.redeem_value_paise;
  end if;
  return jsonb_build_object(
    'points', redeem_points,
    'amountPaise', redemption_paise,
    'duePaise', p_bill_total_paise - redemption_paise
  );
end;
$$;

create or replace function app.attach_customer_to_open_bill(
  p_bill_id uuid,
  p_customer_id uuid
)
returns void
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
  if not exists (
    select 1
    from public.customers as person
    where person.id = p_customer_id
      and person.restaurant_id = actor.restaurant_id
      and person.deleted_at is null
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null or bill.status <> 'open' then
    raise exception 'Only an open bill can be linked to a customer'
      using errcode = '42501';
  end if;
  previous := app.with_bill_write(
    pg_catalog.current_setting('app.bill_write', true)
  );
  update public.bills
  set customer_id = p_customer_id
  where id = bill.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    'customer_attached',
    jsonb_build_object('customer_id', bill.customer_id),
    jsonb_build_object('customer_id', p_customer_id)
  );
  perform app.restore_bill_write(previous);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.daily_upi_confirmation_summary(
  p_from date,
  p_to date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  flagged_count integer;
  flagged_amount bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'Choose a valid business date range'
      using errcode = '23514';
  end if;
  select count(*)::integer, coalesce(sum(payment.amount_paise), 0)
  into flagged_count, flagged_amount
  from public.payments as payment
  join public.bills as bill on bill.id = payment.bill_id
  where payment.restaurant_id = actor.restaurant_id
    and payment.confirmed_without_utr
    and payment.status = 'captured'
    and bill.status = 'settled'
    and bill.business_date between p_from and p_to;
  return jsonb_build_object(
    'count', flagged_count,
    'amountPaise', flagged_amount
  );
end;
$$;

revoke all on function app.get_upi_confirmation_setting() from public;
revoke all on function app.save_upi_confirmation_setting(boolean) from public;
revoke all on function app.loyalty_redemption_quote(uuid, bigint) from public;
revoke all on function app.attach_customer_to_open_bill(uuid, uuid) from public;
revoke all on function app.daily_upi_confirmation_summary(date, date) from public;

grant execute on function app.get_upi_confirmation_setting()
  to authenticated, service_role;
grant execute on function app.save_upi_confirmation_setting(boolean)
  to authenticated, service_role;
grant execute on function app.loyalty_redemption_quote(uuid, bigint)
  to authenticated, service_role;
grant execute on function app.attach_customer_to_open_bill(uuid, uuid)
  to authenticated, service_role;
grant execute on function app.daily_upi_confirmation_summary(date, date)
  to authenticated, service_role;
