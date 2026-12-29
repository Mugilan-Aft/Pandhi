-- Payment channels, UPI confirmation, refunds, and provider capture.
-- Amounts stay integer paise. A bill settles only when captured payments equal its stored total.

create type public.payment_channel_type as enum (
  'upi_manual',
  'phonepe_static',
  'razorpay'
);

create table public.payment_channels (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  type public.payment_channel_type not null,
  label text not null,
  vpa text,
  enabled boolean not null default true,
  config jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint payment_channels_label_chk check (btrim(label) <> ''),
  constraint payment_channels_vpa_chk check (
    type <> 'upi_manual'
    or (vpa is not null and btrim(vpa) <> '')
  ),
  constraint payment_channels_config_chk check (
    jsonb_typeof(config) = 'object'
    and not (
      config ? 'secret'
      or config ? 'password'
      or config ? 'token'
      or config ? 'key'
    )
  ),
  constraint payment_channels_id_restaurant_unique unique (id, restaurant_id)
);

create index payment_channels_restaurant_id_idx
on public.payment_channels (restaurant_id);

create trigger payment_channels_touch_updated_at
before update on public.payment_channels
for each row execute function app.touch_updated_at();

alter table public.payments
add column channel_id uuid,
add column utr_last4 text,
add column confirmed_by uuid references auth.users (id),
add column confirmed_at timestamptz,
add column provider_payment_id text,
add column provider_order_id text,
add constraint payments_utr_last4_chk check (
  utr_last4 is null or utr_last4 ~ '^[0-9]{4}$'
),
add constraint payments_channel_same_restaurant_fkey
  foreign key (channel_id, restaurant_id)
  references public.payment_channels (id, restaurant_id);

create unique index payments_provider_payment_uidx
on public.payments (restaurant_id, provider_payment_id)
where provider_payment_id is not null;

create unique index payments_provider_order_uidx
on public.payments (restaurant_id, provider_order_id)
where provider_order_id is not null;

create index payments_channel_id_idx on public.payments (channel_id);

create table public.payment_refunds (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  payment_id uuid not null references public.payments (id),
  amount_paise bigint not null,
  reason text not null,
  reference text,
  provider_refund_id text,
  approved_by uuid references auth.users (id),
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint payment_refunds_amount_chk check (amount_paise > 0),
  constraint payment_refunds_reason_chk check (btrim(reason) <> '')
);

create index payment_refunds_restaurant_id_idx
on public.payment_refunds (restaurant_id);

create index payment_refunds_payment_id_idx
on public.payment_refunds (payment_id);

create unique index payment_refunds_provider_uidx
on public.payment_refunds (restaurant_id, provider_refund_id)
where provider_refund_id is not null;

create trigger payment_refunds_touch_updated_at
before update on public.payment_refunds
for each row execute function app.touch_updated_at();

create trigger guard_financial_write
before insert or update or delete on public.payment_refunds
for each row execute function app.guard_financial_write();

create table public.statement_imports (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  business_date date not null,
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint statement_imports_id_restaurant_unique unique (id, restaurant_id)
);

create index statement_imports_restaurant_id_idx
on public.statement_imports (restaurant_id);

create trigger statement_imports_touch_updated_at
before update on public.statement_imports
for each row execute function app.touch_updated_at();

create table public.statement_rows (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  import_id uuid not null references public.statement_imports (id),
  amount_paise bigint not null,
  paid_at timestamptz,
  utr text,
  reference text,
  matched_payment_id uuid references public.payments (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint statement_rows_amount_chk check (amount_paise >= 0),
  constraint statement_rows_import_same_restaurant_fkey
    foreign key (import_id, restaurant_id)
    references public.statement_imports (id, restaurant_id)
);

create index statement_rows_restaurant_id_idx
on public.statement_rows (restaurant_id);

create trigger statement_rows_touch_updated_at
before update on public.statement_rows
for each row execute function app.touch_updated_at();

alter table public.payment_channels enable row level security;
alter table public.payment_refunds enable row level security;
alter table public.statement_imports enable row level security;
alter table public.statement_rows enable row level security;

alter table public.payment_channels force row level security;
alter table public.payment_refunds force row level security;
alter table public.statement_imports force row level security;
alter table public.statement_rows force row level security;

create policy tenant_read on public.payment_channels
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.payment_refunds
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.statement_imports
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.statement_rows
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

grant select on table
  public.payment_channels,
  public.payment_refunds
to authenticated;

grant select on table
  public.statement_imports,
  public.statement_rows
to authenticated;

revoke all on table
  public.payment_channels,
  public.payment_refunds,
  public.statement_imports,
  public.statement_rows
from anon, public;

grant select on table
  public.payment_channels,
  public.payment_refunds,
  public.statement_imports,
  public.statement_rows
to service_role;

create or replace function app.manager_approver(p_pin text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller uuid := (select auth.uid());
  restaurant uuid := (select app.current_restaurant_id());
  failures integer;
  approver uuid;
begin
  if caller is null or restaurant is null then
    return null;
  end if;
  select count(*) into failures
  from app.pin_attempts as attempt
  where attempt.restaurant_id = restaurant
    and attempt.caller_user_id = caller
    and attempt.succeeded = false
    and attempt.created_at > pg_catalog.now() - interval '10 minutes';
  if failures >= 5 then
    return null;
  end if;
  if p_pin is null or p_pin !~ '^[0-9]{4,6}$' then
    insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
    values (restaurant, caller, false);
    return null;
  end if;
  select s.user_id into approver
  from public.staff as s
  where s.restaurant_id = restaurant
    and s.role in ('owner'::public.staff_role, 'manager'::public.staff_role)
    and s.active
    and s.pin_hash is not null
    and s.pin_hash = extensions.crypt(p_pin, s.pin_hash)
  limit 1;
  insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
  values (restaurant, caller, approver is not null);
  return approver;
end;
$$;

create or replace function app.payment_rows(p_bill_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', payment.id,
        'method', payment.method,
        'amount_paise', payment.amount_paise,
        'status', payment.status,
        'channel_id', payment.channel_id,
        'channel_label', channel.label,
        'utr_last4', payment.utr_last4,
        'reference', payment.reference,
        'vpa', channel.vpa,
        'payee_name', channel.config->>'payee_name'
      )
      order by payment.created_at
    ),
    '[]'::jsonb
  )
  from public.payments as payment
  left join public.payment_channels as channel
    on channel.id = payment.channel_id
  where payment.bill_id = p_bill_id;
$$;

-- Settles an open bill once captured payments equal the stored total and none are pending.
create or replace function app.settle_if_covered(p_bill_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  bill public.bills%rowtype;
  captured bigint;
  waiting bigint;
  previous text;
begin
  select * into bill
  from public.bills
  where id = p_bill_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if bill.status = 'settled' then
    return true;
  end if;
  if bill.status <> 'open' then
    return false;
  end if;
  select
    coalesce(sum(amount_paise) filter (where status = 'captured'), 0),
    count(*) filter (where status = 'pending')
  into captured, waiting
  from public.payments
  where bill_id = bill.id;
  if waiting > 0 or captured <> bill.total_paise then
    return false;
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills
  set status = 'settled', settled_by = coalesce((select auth.uid()), bill.created_by)
  where id = bill.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    bill.restaurant_id,
    bill.id,
    coalesce((select auth.uid()), bill.created_by),
    'settled',
    jsonb_build_object('status', 'open', 'total_paise', bill.total_paise),
    jsonb_build_object('status', 'settled', 'total_paise', bill.total_paise, 'paid_paise', captured)
  );
  perform app.restore_bill_write(previous);
  return true;
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.settle_bill(p_bill_id uuid, p_payments jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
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
  reference text;
  approver uuid;
  next_status public.payment_status;
  confirmed uuid;
  chosen_channel uuid;
  previous text;
  settled boolean;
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

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  for payment in select value from jsonb_array_elements(p_payments)
  loop
    method := payment->>'method';
    amount := (payment->>'amount_paise')::bigint;
    utr := nullif(payment->>'utr_last4', '');
    reference := nullif(payment->>'reference', '');
    pin := nullif(payment->>'manager_pin', '');
    approver := null;
    confirmed := null;
    next_status := 'captured';
    chosen_channel := nullif(payment->>'channel_id', '')::uuid;
    if method = 'upi' then
      if utr is not null then
        confirmed := actor.user_id;
      elsif pin is not null then
        approver := app.manager_approver(pin);
        if approver is null then
          perform app.restore_bill_write(previous);
          raise exception 'Manager PIN was not accepted' using errcode = '42501';
        end if;
        confirmed := approver;
      else
        next_status := 'pending';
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
      confirmed_at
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
      case when next_status = 'captured' then pg_catalog.now() else null end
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
$$;

create or replace function app.confirm_upi_payment(
  p_payment_id uuid,
  p_amount_paise bigint,
  p_utr_last4 text,
  p_manager_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  payment public.payments%rowtype;
  bill public.bills%rowtype;
  channel public.payment_channels%rowtype;
  utr text := nullif(btrim(coalesce(p_utr_last4, '')), '');
  approver uuid;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select * into payment
  from public.payments
  where id = p_payment_id
    and restaurant_id = actor.restaurant_id
  for update;
  if payment.id is null then
    raise exception 'Payment was not found' using errcode = 'P0002';
  end if;
  if payment.method <> 'upi' or payment.status <> 'pending' then
    raise exception 'This UPI payment is not waiting for confirmation' using errcode = '42501';
  end if;
  select * into bill
  from public.bills
  where id = payment.bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.status <> 'open' then
    raise exception 'Only an open bill can be settled' using errcode = '42501';
  end if;
  if p_amount_paise is distinct from payment.amount_paise then
    raise exception 'The amount does not match this payment' using errcode = '23514';
  end if;
  if payment.channel_id is not null then
    select * into channel
    from public.payment_channels
    where id = payment.channel_id;
    if channel.type = 'phonepe_static' then
      raise exception 'NOT_CONFIGURED' using errcode = '0A000';
    end if;
  end if;
  if utr is not null and utr !~ '^[0-9]{4}$' then
    raise exception 'Enter the last 4 digits of the UTR' using errcode = '23514';
  end if;
  if utr is null then
    approver := app.manager_approver(p_manager_pin);
    if approver is null then
      raise exception 'Enter the last 4 digits of the UTR, or a manager PIN' using errcode = '42501';
    end if;
  else
    approver := actor.user_id;
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.payments
  set
    status = 'captured',
    utr_last4 = utr,
    confirmed_by = approver,
    confirmed_at = pg_catalog.now()
  where id = payment.id;
  perform app.restore_bill_write(previous);
  perform app.settle_if_covered(bill.id);
  select status into bill.status from public.bills where id = bill.id;
  return jsonb_build_object(
    'id', bill.id,
    'bill_no', bill.bill_no,
    'status', bill.status,
    'total_paise', bill.total_paise,
    'payments', app.payment_rows(bill.id)
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.record_refund(
  p_payment_id uuid,
  p_amount_paise bigint,
  p_reason text,
  p_reference text,
  p_manager_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  payment public.payments%rowtype;
  channel public.payment_channels%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  approver uuid;
  already bigint;
  previous text;
  refund_id uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  if p_amount_paise is null or p_amount_paise <= 0 then
    raise exception 'Refund amount must be a positive number of paise' using errcode = '23514';
  end if;
  select * into payment
  from public.payments
  where id = p_payment_id
    and restaurant_id = actor.restaurant_id
  for update;
  if payment.id is null or payment.status <> 'captured' then
    raise exception 'Payment was not found' using errcode = 'P0002';
  end if;
  if payment.channel_id is not null then
    select * into channel from public.payment_channels where id = payment.channel_id;
    if channel.type = 'razorpay' then
      raise exception 'Refund a Razorpay payment through Razorpay' using errcode = '42501';
    end if;
  end if;
  if payment.method in ('cash', 'upi') then
    approver := app.manager_approver(p_manager_pin);
    if approver is null then
      raise exception 'A manager PIN is required' using errcode = '42501';
    end if;
  else
    approver := actor.user_id;
  end if;
  select coalesce(sum(amount_paise), 0) into already
  from public.payment_refunds
  where payment_id = payment.id;
  if already + p_amount_paise > payment.amount_paise then
    raise exception 'The refund is larger than the payment' using errcode = '23514';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.payment_refunds (
    restaurant_id, payment_id, amount_paise, reason, reference, approved_by, created_by
  )
  values (
    actor.restaurant_id,
    payment.id,
    p_amount_paise,
    reason,
    nullif(btrim(coalesce(p_reference, '')), ''),
    approver,
    actor.user_id
  )
  returning id into refund_id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, reason, after
  )
  values (
    actor.restaurant_id,
    payment.bill_id,
    actor.user_id,
    'refund_recorded',
    reason,
    jsonb_build_object(
      'payment_id', payment.id,
      'amount_paise', p_amount_paise,
      'reference', nullif(btrim(coalesce(p_reference, '')), '')
    )
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object('id', refund_id, 'amount_paise', p_amount_paise);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.razorpay_enabled(p_restaurant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (
      select enabled
      from public.feature_flags
      where restaurant_id = p_restaurant_id
        and key = 'razorpay'
    ),
    false
  );
$$;

create or replace function app.open_bill_for_token(p_qr_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
  bill public.bills%rowtype;
begin
  if p_qr_token is null or btrim(p_qr_token) = '' then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  select * into seated
  from public.dining_tables
  where qr_token = p_qr_token;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  if not app.razorpay_enabled(seated.restaurant_id) then
    raise exception 'Razorpay is not enabled' using errcode = '42501';
  end if;
  select * into bill
  from public.bills
  where table_id = seated.id
    and restaurant_id = seated.restaurant_id
    and status = 'open'
  order by created_at
  limit 1;
  if bill.id is null then
    raise exception 'This table has no open bill' using errcode = 'P0002';
  end if;
  return jsonb_build_object(
    'bill_id', bill.id,
    'bill_no', bill.bill_no,
    'total_paise', bill.total_paise,
    'restaurant_id', bill.restaurant_id
  );
end;
$$;

create or replace function app.hold_provider_order(
  p_bill_id uuid,
  p_provider_order_id text,
  p_amount_paise bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  bill public.bills%rowtype;
  existing public.payments%rowtype;
  channel_id uuid;
  previous text;
begin
  if p_provider_order_id is null or btrim(p_provider_order_id) = '' then
    raise exception 'Provider order is required' using errcode = '23514';
  end if;
  select * into bill from public.bills where id = p_bill_id for update;
  if bill.id is null or bill.status <> 'open' then
    raise exception 'Only an open bill can be paid' using errcode = '42501';
  end if;
  if not app.razorpay_enabled(bill.restaurant_id) then
    raise exception 'Razorpay is not enabled' using errcode = '42501';
  end if;
  if p_amount_paise is distinct from bill.total_paise then
    raise exception 'The amount does not match this bill' using errcode = '23514';
  end if;
  select * into existing
  from public.payments
  where bill_id = bill.id
    and provider_order_id is not null
    and status = 'pending'
  limit 1;
  if existing.id is not null then
    return jsonb_build_object(
      'payment_id', existing.id,
      'provider_order_id', existing.provider_order_id,
      'amount_paise', existing.amount_paise
    );
  end if;
  select id into channel_id
  from public.payment_channels
  where restaurant_id = bill.restaurant_id
    and type = 'razorpay'
    and enabled
  limit 1;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.payments (
    restaurant_id, bill_id, amount_paise, method, status, channel_id, provider_order_id
  )
  values (
    bill.restaurant_id, bill.id, bill.total_paise, 'upi', 'pending', channel_id, p_provider_order_id
  )
  returning * into existing;
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'payment_id', existing.id,
    'provider_order_id', existing.provider_order_id,
    'amount_paise', existing.amount_paise
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.capture_provider_payment(
  p_provider_payment_id text,
  p_provider_order_id text,
  p_amount_paise bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing public.payments%rowtype;
  bill public.bills%rowtype;
  previous text;
  settled boolean;
begin
  if p_provider_payment_id is null or btrim(p_provider_payment_id) = '' then
    raise exception 'Provider payment is required' using errcode = '23514';
  end if;
  select * into existing
  from public.payments
  where provider_payment_id = p_provider_payment_id
  limit 1;
  if existing.id is not null then
    return jsonb_build_object(
      'payment_id', existing.id,
      'bill_id', existing.bill_id,
      'status', 'captured',
      'duplicate', true
    );
  end if;
  select * into existing
  from public.payments
  where provider_order_id = p_provider_order_id
    and status = 'pending'
  for update;
  if existing.id is null then
    raise exception 'Payment was not found' using errcode = 'P0002';
  end if;
  select * into bill from public.bills where id = existing.bill_id for update;
  if not app.razorpay_enabled(bill.restaurant_id) then
    raise exception 'Razorpay is not enabled' using errcode = '42501';
  end if;
  if p_amount_paise is distinct from existing.amount_paise
    or existing.amount_paise is distinct from bill.total_paise
  then
    raise exception 'The amount does not match this bill' using errcode = '23514';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.payments
  set
    status = 'captured',
    provider_payment_id = p_provider_payment_id,
    confirmed_at = pg_catalog.now()
  where id = existing.id;
  perform app.restore_bill_write(previous);
  settled := app.settle_if_covered(bill.id);
  return jsonb_build_object(
    'payment_id', existing.id,
    'bill_id', bill.id,
    'status', case when settled then 'settled' else 'captured' end,
    'duplicate', false
  );
exception
  when unique_violation then
    select * into existing
    from public.payments
    where provider_payment_id = p_provider_payment_id;
    return jsonb_build_object(
      'payment_id', existing.id,
      'bill_id', existing.bill_id,
      'status', 'captured',
      'duplicate', true
    );
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.record_provider_refund(
  p_provider_payment_id text,
  p_provider_refund_id text,
  p_amount_paise bigint,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  payment public.payments%rowtype;
  channel public.payment_channels%rowtype;
  existing public.payment_refunds%rowtype;
  previous text;
  refund_id uuid;
begin
  if p_provider_refund_id is null or btrim(p_provider_refund_id) = '' then
    raise exception 'Provider refund is required' using errcode = '23514';
  end if;
  select * into existing
  from public.payment_refunds
  where provider_refund_id = p_provider_refund_id
  limit 1;
  if existing.id is not null then
    return jsonb_build_object('id', existing.id, 'duplicate', true);
  end if;
  select * into payment
  from public.payments
  where provider_payment_id = p_provider_payment_id
  for update;
  if payment.id is null then
    raise exception 'Payment was not found' using errcode = 'P0002';
  end if;
  select * into channel from public.payment_channels where id = payment.channel_id;
  if channel.type is distinct from 'razorpay' then
    raise exception 'Refund a Razorpay payment through Razorpay' using errcode = '42501';
  end if;
  if p_amount_paise is null or p_amount_paise <= 0 or p_amount_paise > payment.amount_paise then
    raise exception 'The refund is larger than the payment' using errcode = '23514';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.payment_refunds (
    restaurant_id,
    payment_id,
    amount_paise,
    reason,
    provider_refund_id,
    created_by
  )
  values (
    payment.restaurant_id,
    payment.id,
    p_amount_paise,
    coalesce(nullif(btrim(p_reason), ''), 'Razorpay refund'),
    p_provider_refund_id,
    coalesce((select auth.uid()), payment.confirmed_by, (select created_by from public.bills where id = payment.bill_id))
  )
  returning id into refund_id;
  perform app.restore_bill_write(previous);
  return jsonb_build_object('id', refund_id, 'duplicate', false);
exception
  when unique_violation then
    select * into existing
    from public.payment_refunds
    where provider_refund_id = p_provider_refund_id;
    return jsonb_build_object('id', existing.id, 'duplicate', true);
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.reconcile_statement(
  p_business_date date,
  p_rows jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  row_value jsonb;
  import_id uuid;
  amount bigint;
  paid_at timestamptz;
  utr text;
  reference text;
  payment_id uuid;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_business_date is null then
    raise exception 'A business date is required' using errcode = '23514';
  end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'Statement rows are required' using errcode = '23514';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.statement_imports (restaurant_id, business_date, created_by)
  values (actor.restaurant_id, p_business_date, actor.user_id)
  returning id into import_id;

  for row_value in select value from jsonb_array_elements(p_rows)
  loop
    if coalesce(row_value->>'amount_paise', '') !~ '^[0-9]+$' then
      perform app.restore_bill_write(previous);
      raise exception 'Statement amount must be a number of paise' using errcode = '23514';
    end if;
    amount := (row_value->>'amount_paise')::bigint;
    paid_at := nullif(row_value->>'paid_at', '')::timestamptz;
    utr := nullif(row_value->>'utr', '');
    reference := nullif(row_value->>'reference', '');
    payment_id := null;
    if paid_at is not null and utr is not null and length(utr) >= 4 then
      select payment.id into payment_id
      from public.payments as payment
      join public.bills as bill on bill.id = payment.bill_id
      where payment.restaurant_id = actor.restaurant_id
        and payment.status = 'captured'
        and bill.business_date = p_business_date
        and payment.amount_paise = amount
        and payment.utr_last4 = right(utr, 4)
        and payment.created_at between paid_at - interval '2 hours' and paid_at + interval '2 hours'
        and not exists (
          select 1
          from public.statement_rows as taken
          where taken.import_id = import_id
            and taken.matched_payment_id = payment.id
        )
      order by abs(extract(epoch from (payment.created_at - paid_at)))
      limit 1;
    end if;
    insert into public.statement_rows (
      restaurant_id, import_id, amount_paise, paid_at, utr, reference, matched_payment_id
    )
    values (
      actor.restaurant_id, import_id, amount, paid_at, utr, reference, payment_id
    );
  end loop;
  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'import_id', import_id,
    'unmatched_payments', coalesce(
      (
        select jsonb_agg(jsonb_build_object(
          'payment_id', payment.id,
          'amount_paise', payment.amount_paise,
          'utr_last4', payment.utr_last4,
          'method', payment.method,
          'created_at', payment.created_at
        ) order by payment.created_at)
        from public.payments as payment
        join public.bills as bill on bill.id = payment.bill_id
        where payment.restaurant_id = actor.restaurant_id
          and payment.status = 'captured'
          and bill.business_date = p_business_date
          and not exists (
            select 1
            from public.statement_rows as taken
            where taken.import_id = import_id
              and taken.matched_payment_id = payment.id
          )
      ),
      '[]'::jsonb
    ),
    'unmatched_rows', coalesce(
      (
        select jsonb_agg(jsonb_build_object(
          'amount_paise', statement.amount_paise,
          'paid_at', statement.paid_at,
          'utr', statement.utr,
          'reference', statement.reference
        ))
        from public.statement_rows as statement
        where statement.import_id = import_id
          and statement.matched_payment_id is null
      ),
      '[]'::jsonb
    )
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

revoke all on function app.manager_approver(text) from public, anon, authenticated, service_role;
revoke all on function app.payment_rows(uuid) from public, anon, authenticated, service_role;
revoke all on function app.settle_if_covered(uuid) from public, anon, authenticated, service_role;
revoke all on function app.confirm_upi_payment(uuid, bigint, text, text) from public;
revoke all on function app.record_refund(uuid, bigint, text, text, text) from public;
revoke all on function app.razorpay_enabled(uuid) from public;
revoke all on function app.open_bill_for_token(text) from public;
revoke all on function app.hold_provider_order(uuid, text, bigint) from public;
revoke all on function app.capture_provider_payment(text, text, bigint) from public;
revoke all on function app.record_provider_refund(text, text, bigint, text) from public;
revoke all on function app.reconcile_statement(date, jsonb) from public;

grant execute on function app.confirm_upi_payment(uuid, bigint, text, text) to authenticated, service_role;
grant execute on function app.record_refund(uuid, bigint, text, text, text) to authenticated, service_role;
grant execute on function app.razorpay_enabled(uuid) to authenticated, service_role;
grant execute on function app.open_bill_for_token(text) to anon, authenticated, service_role;
grant execute on function app.hold_provider_order(uuid, text, bigint) to service_role;
grant execute on function app.capture_provider_payment(text, text, bigint) to service_role;
grant execute on function app.record_provider_refund(text, text, bigint, text) to service_role;
grant execute on function app.reconcile_statement(date, jsonb) to authenticated, service_role;

-- Channels for restaurants that already exist. A fresh database fills the same rows from seed.
insert into public.payment_channels (id, restaurant_id, type, label, vpa, enabled, config)
select *
from (
  values
    (
      '11111111-1111-4111-8111-11111111c0a1'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'upi_manual'::public.payment_channel_type,
      'PhonePe QR',
      'harbour@ybl',
      true,
      '{"payee_name":"Harbour Cafe"}'::jsonb
    ),
    (
      '11111111-1111-4111-8111-11111111c0a2'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'upi_manual'::public.payment_channel_type,
      'GPay QR',
      'harbour@okaxis',
      true,
      '{"payee_name":"Harbour Cafe"}'::jsonb
    ),
    (
      '22222222-2222-4222-8222-22222222c0a1'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'upi_manual'::public.payment_channel_type,
      'PhonePe QR',
      'test@ybl',
      true,
      '{"payee_name":"Test Cafe"}'::jsonb
    ),
    (
      '22222222-2222-4222-8222-22222222c0a2'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'upi_manual'::public.payment_channel_type,
      'GPay QR',
      'test@okaxis',
      true,
      '{"payee_name":"Test Cafe"}'::jsonb
    )
) as channel(id, restaurant_id, type, label, vpa, enabled, config)
where exists (
  select 1 from public.restaurants as restaurant where restaurant.id = channel.restaurant_id
)
on conflict (id) do nothing;

insert into public.feature_flags (restaurant_id, key, enabled)
select restaurant.id, 'razorpay', false
from public.restaurants as restaurant
where restaurant.id in (
  '11111111-1111-4111-8111-111111111111',
  '22222222-2222-4222-8222-222222222222'
)
on conflict (restaurant_id, key) do nothing;

-- Rows the isolation test expects, when the seed users and payments are already present.
select set_config('app.bill_write', 'on', true);

insert into public.payment_refunds (
  id, restaurant_id, payment_id, amount_paise, reason, created_by
)
select
  '11111111-1111-4111-8111-11111111c0d1',
  payment.restaurant_id,
  payment.id,
  100,
  'Opening balance',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
from public.payments as payment
where payment.restaurant_id = '11111111-1111-4111-8111-111111111111'
  and exists (
    select 1 from auth.users where id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
  )
order by payment.created_at
limit 1
on conflict (id) do nothing;

insert into public.payment_refunds (
  id, restaurant_id, payment_id, amount_paise, reason, created_by
)
select
  '22222222-2222-4222-8222-22222222c0d1',
  payment.restaurant_id,
  payment.id,
  100,
  'Opening balance',
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
from public.payments as payment
where payment.restaurant_id = '22222222-2222-4222-8222-222222222222'
  and exists (
    select 1 from auth.users where id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
  )
order by payment.created_at
limit 1
on conflict (id) do nothing;

insert into public.statement_imports (id, restaurant_id, business_date, created_by)
select *
from (
  values
    (
      '11111111-1111-4111-8111-11111111c0b1'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '2026-11-24'::date,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222c0b1'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '2026-11-24'::date,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as imported(id, restaurant_id, business_date, created_by)
where exists (select 1 from auth.users where id = imported.created_by)
on conflict (id) do nothing;

insert into public.statement_rows (
  id, restaurant_id, import_id, amount_paise, utr, reference
)
select *
from (
  values
    (
      '11111111-1111-4111-8111-11111111c0c1'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111c0b1'::uuid,
      100::bigint,
      '0000',
      'seed'
    ),
    (
      '22222222-2222-4222-8222-22222222c0c1'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222c0b1'::uuid,
      100::bigint,
      '0000',
      'seed'
    )
) as statement(id, restaurant_id, import_id, amount_paise, utr, reference)
where exists (
  select 1 from public.statement_imports as imported where imported.id = statement.import_id
)
on conflict (id) do nothing;

select set_config('app.bill_write', 'off', true);

create or replace function app.table_for_token(p_qr_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
begin
  if p_qr_token is null or btrim(p_qr_token) = '' then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  select * into seated
  from public.dining_tables
  where qr_token = p_qr_token;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'name', seated.name,
    'status', seated.status,
    'razorpay', app.razorpay_enabled(seated.restaurant_id)
  );
end;
$$;

revoke all on function app.table_for_token(text) from public;
grant execute on function app.table_for_token(text) to anon, authenticated, service_role;
