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

-- >>> 20261124181712_fix_reconcile_import_id.sql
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
  opened_import uuid;
  row_amount bigint;
  row_paid_at timestamptz;
  row_utr text;
  row_reference text;
  matched_payment uuid;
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
  returning id into opened_import;

  for row_value in select value from jsonb_array_elements(p_rows)
  loop
    if coalesce(row_value->>'amount_paise', '') !~ '^[0-9]+$' then
      perform app.restore_bill_write(previous);
      raise exception 'Statement amount must be a number of paise' using errcode = '23514';
    end if;
    row_amount := (row_value->>'amount_paise')::bigint;
    row_paid_at := nullif(row_value->>'paid_at', '')::timestamptz;
    row_utr := nullif(row_value->>'utr', '');
    row_reference := nullif(row_value->>'reference', '');
    matched_payment := null;
    if row_paid_at is not null and row_utr is not null and length(row_utr) >= 4 then
      select payment.id into matched_payment
      from public.payments as payment
      join public.bills as bill on bill.id = payment.bill_id
      where payment.restaurant_id = actor.restaurant_id
        and payment.status = 'captured'
        and bill.business_date = p_business_date
        and payment.amount_paise = row_amount
        and payment.utr_last4 = right(row_utr, 4)
        and payment.created_at between row_paid_at - interval '2 hours' and row_paid_at + interval '2 hours'
        and not exists (
          select 1
          from public.statement_rows as taken
          where taken.import_id = opened_import
            and taken.matched_payment_id = payment.id
        )
      order by abs(extract(epoch from (payment.created_at - row_paid_at)))
      limit 1;
    end if;
    insert into public.statement_rows (
      restaurant_id, import_id, amount_paise, paid_at, utr, reference, matched_payment_id
    )
    values (
      actor.restaurant_id,
      opened_import,
      row_amount,
      row_paid_at,
      row_utr,
      row_reference,
      matched_payment
    );
  end loop;
  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'import_id', opened_import,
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
            where taken.import_id = opened_import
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
        where statement.import_id = opened_import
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

notify pgrst, 'reload schema';

-- >>> 20261124182700_bill_controls.sql
-- Edit voids and reissues. Return writes a credit note. Delete voids.
-- A settled bill cannot be hard-deleted. Cashier requests, manager PIN approves, owner acts directly.

create type public.bill_reason_code as enum (
  'wrong_item',
  'wrong_table',
  'customer_changed_mind',
  'quality',
  'duplicate',
  'other'
);

alter table public.bills
add column replaces_bill_id uuid references public.bills (id),
add column credits_bill_id uuid references public.bills (id);

create index bills_replaces_bill_id_idx on public.bills (replaces_bill_id);
create index bills_credits_bill_id_idx on public.bills (credits_bill_id);

create table public.bill_action_requests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  bill_id uuid not null references public.bills (id),
  action text not null,
  reason_code public.bill_reason_code not null,
  reason text not null,
  status text not null default 'pending',
  requested_by uuid not null references auth.users (id),
  resolved_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint bill_action_requests_action_chk check (action in ('void', 'return', 'edit')),
  constraint bill_action_requests_status_chk check (status in ('pending', 'approved', 'rejected')),
  constraint bill_action_requests_reason_chk check (btrim(reason) <> '')
);

create index bill_action_requests_restaurant_id_idx
on public.bill_action_requests (restaurant_id);

create trigger bill_action_requests_touch_updated_at
before update on public.bill_action_requests
for each row execute function app.touch_updated_at();

create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  user_id uuid not null references auth.users (id),
  bill_id uuid references public.bills (id),
  action text not null,
  title text not null,
  body text not null,
  amount_paise bigint,
  read_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index notifications_restaurant_id_idx on public.notifications (restaurant_id);
create index notifications_user_id_idx on public.notifications (user_id, read_at);

create trigger notifications_touch_updated_at
before update on public.notifications
for each row execute function app.touch_updated_at();

alter table public.notifications replica identity full;

alter table public.bill_action_requests enable row level security;
alter table public.notifications enable row level security;
alter table public.bill_action_requests force row level security;
alter table public.notifications force row level security;

create policy tenant_read on public.bill_action_requests
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.notifications
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and user_id = (select auth.uid())
);

grant select on table public.bill_action_requests, public.notifications to authenticated;
revoke all on table public.bill_action_requests, public.notifications from anon, public;
grant select on table public.bill_action_requests, public.notifications to service_role;

-- Live updates now come from public.live_ticks (20261203100000_live_ticks.sql).

create or replace function app.guard_financial_write()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' and tg_table_name = 'bills'
    and old.status::text in ('settled', 'void', 'returned')
  then
    raise exception 'A settled bill cannot be deleted' using errcode = '42501';
  end if;
  if tg_op = 'DELETE' and tg_table_name in ('bill_lines', 'payments')
    and exists (
      select 1
      from public.bills as bill
      where bill.id = old.bill_id
        and bill.status::text in ('settled', 'void', 'returned')
    )
  then
    raise exception 'A settled bill cannot be deleted' using errcode = '42501';
  end if;

  if coalesce(pg_catalog.current_setting('app.bill_write', true), '') <> 'on' then
    raise exception 'Bills are changed only through billing functions'
      using errcode = '42501';
  end if;

  if tg_op = 'UPDATE' and tg_table_name = 'bills' then
    if old.status::text in ('settled', 'void', 'returned')
      and (
        new.subtotal_paise is distinct from old.subtotal_paise
        or new.discount_paise is distinct from old.discount_paise
        or new.tax_breakup is distinct from old.tax_breakup
        or new.round_off_paise is distinct from old.round_off_paise
        or new.total_paise is distinct from old.total_paise
        or new.bill_no is distinct from old.bill_no
        or new.fy is distinct from old.fy
      )
    then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_table_name = 'bill_lines' and tg_op in ('UPDATE', 'DELETE') then
    if exists (
      select 1
      from public.bills as bill
      where bill.id = old.bill_id
        and bill.status::text <> 'open'
    ) then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_table_name = 'payments' and tg_op = 'UPDATE' then
    if old.bill_id is not null
      and exists (
        select 1
        from public.bills as bill
        where bill.id = old.bill_id
          and bill.status::text in ('settled', 'void', 'returned')
      )
      and (
        new.amount_paise is distinct from old.amount_paise
        or new.method::text is distinct from old.method::text
        or new.status::text is distinct from old.status::text
      )
    then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

create or replace function app.raise_bill_notice(
  p_restaurant_id uuid,
  p_bill_id uuid,
  p_action text,
  p_title text,
  p_body text,
  p_amount_paise bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  notices jsonb;
begin
  with inserted as (
    insert into public.notifications (
      restaurant_id, user_id, bill_id, action, title, body, amount_paise
    )
    select
      p_restaurant_id,
      staff.user_id,
      p_bill_id,
      p_action,
      p_title,
      p_body,
      p_amount_paise
    from public.staff as staff
    where staff.restaurant_id = p_restaurant_id
      and staff.active
      and staff.role in ('owner'::public.staff_role, 'manager'::public.staff_role)
    returning user_id, action, title, body
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'user_id', inserted.user_id,
    'action', inserted.action,
    'title', inserted.title,
    'body', inserted.body
  )), '[]'::jsonb)
  into notices
  from inserted;
  return notices;
end;
$$;

create or replace function app.require_bill_authority(p_pin text)
returns public.staff
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  approver uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if actor.role = 'cashier' then
    raise exception 'A cashier submits a request. A manager approves it.'
      using errcode = '42501';
  end if;
  if actor.role = 'manager' then
    approver := app.manager_approver(p_pin);
    if approver is null then
      raise exception 'A manager PIN is required' using errcode = '42501';
    end if;
  end if;
  return actor;
end;
$$;