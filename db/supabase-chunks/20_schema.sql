insert into public.attendance_corrections (
  id, restaurant_id, entry_id, before, after, reason, actor_id
)
select
  seed.id,
  seed.restaurant_id,
  seed.entry_id,
  seed.before,
  seed.after,
  seed.reason,
  seed.actor_id
from (
  values
    (
      '11111111-1111-4111-8111-11111111e801'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111e701'::uuid,
      '{"clockInAt":"2026-11-24T03:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
      '{"clockInAt":"2026-11-24T04:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
      'Seed correction',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222e801'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222e701'::uuid,
      '{"clockInAt":"2026-11-24T03:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
      '{"clockInAt":"2026-11-24T04:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
      'Seed correction',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, entry_id, before, after, reason, actor_id)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
  and exists (
    select 1 from public.attendance_entries as e where e.id = seed.entry_id
  )
  and exists (
    select 1 from auth.users as u where u.id = seed.actor_id
  )
on conflict (id) do nothing;

notify pgrst, 'reload schema';

-- >>> 20261125144821_upi_channel_rules.sql
-- Tightens the existing PhonePe and GPay channels. It does not replace settlement.

create type public.payment_source as enum ('cashier', 'webhook', 'statement_match');

alter table public.payments
  add column source public.payment_source not null default 'cashier';

alter table public.statement_imports
  add column channel_id uuid references public.payment_channels (id);

alter table public.payments
  add constraint payments_upi_channel_chk check (
    method <> 'upi'
    or source = 'webhook'
    or provider_order_id is not null
    or provider_payment_id is not null
    or (
      channel_id is not null
      and (
        status <> 'captured'
        or utr_last4 is not null
        or confirmed_by is not null
      )
    )
  ) not valid;

-- A UPI row needs its channel. A captured row needs the UTR, a manager, or the provider webhook.
create or replace function app.guard_upi_payment()
returns trigger
language plpgsql
set search_path = ''
as $$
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
  if new.status = 'captured'
    and new.utr_last4 is null
    and new.confirmed_by is null
    and new.source is distinct from 'webhook'
  then
    raise exception 'Enter the last 4 digits of the UTR, or a manager PIN'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

drop trigger if exists payments_guard_upi on public.payments;
create trigger payments_guard_upi
  before insert or update on public.payments
  for each row
  execute function app.guard_upi_payment();

-- Void and return keep the payment. The UPI amount is marked with a manual refund reference.
create or replace function app.record_manual_upi_refund()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  target uuid;
  refund_reference text;
  refund_reason text;
begin
  if tg_op = 'UPDATE'
    and new.status = 'void'
    and old.status is distinct from 'void'
  then
    target := new.id;
    refund_reference := 'manual-void:' || new.bill_no;
    refund_reason := 'Void';
  elsif tg_op = 'INSERT'
    and new.status = 'returned'
    and new.credits_bill_id is not null
  then
    target := new.credits_bill_id;
    refund_reference := 'manual-return:' || new.bill_no;
    refund_reason := 'Return';
  else
    return new;
  end if;

  insert into public.payment_refunds (
    restaurant_id,
    payment_id,
    amount_paise,
    reason,
    reference,
    created_by
  )
  select
    payment.restaurant_id,
    payment.id,
    payment.amount_paise,
    refund_reason,
    refund_reference,
    coalesce((select auth.uid()), new.created_by)
  from public.payments as payment
  where payment.bill_id = target
    and payment.method = 'upi'
    and payment.status = 'captured'
    and not exists (
      select 1
      from public.payment_refunds as refund
      where refund.payment_id = payment.id
        and refund.reference = refund_reference
    );
  return new;
end;
$$;

drop trigger if exists bills_manual_upi_refund on public.bills;
create trigger bills_manual_upi_refund
  after insert or update of status on public.bills
  for each row
  execute function app.record_manual_upi_refund();

create or replace function app.settle_if_covered(p_bill_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  bill public.bills%rowtype;
  captured bigint;
  waiting integer;
  previous text;
  opened_shift uuid;
  channel_note text;
begin
  select * into bill from public.bills where id = p_bill_id for update;
  if bill.id is null or bill.status = 'settled' then
    return bill.status = 'settled';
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
  opened_shift := app.open_shift_id(bill.id);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills
  set
    status = 'settled',
    settled_by = coalesce((select auth.uid()), bill.created_by),
    shift_id = opened_shift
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
    jsonb_build_object(
      'status', 'settled',
      'total_paise', bill.total_paise,
      'paid_paise', captured,
      'shift_id', opened_shift,
      'channels', coalesce(
        (
          select jsonb_agg(
            jsonb_build_object(
              'method', payment.method,
              'channel_id', payment.channel_id,
              'source', payment.source,
              'amount_paise', payment.amount_paise
            )
            order by payment.created_at
          )
          from public.payments as payment
          where payment.bill_id = bill.id
        ),
        '[]'::jsonb
      )
    )
  );
  perform app.post_bill_stock(bill.id);
  perform app.apply_customer_settlement(bill.id);
  select string_agg(labelled.channel_label, ', ' order by labelled.channel_label)
  into channel_note
  from (
    select distinct coalesce(channel.label, payment.method::text) as channel_label
    from public.payments as payment
    left join public.payment_channels as channel on channel.id = payment.channel_id
    where payment.bill_id = bill.id
  ) as labelled;
  update public.loyalty_ledger
  set reason = left(reason || ' via ' || coalesce(channel_note, 'none'), 200)
  where bill_id = bill.id
    and kind in ('earn', 'redeem')
    and reason not like '% via %';
  perform app.restore_bill_write(previous);
  return true;
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.shift_report(p_shift_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.shifts%rowtype;
  till public.terminals%rowtype;
  cash_paid bigint;
  dropped bigint;
  spent bigint;
  expected bigint;
  counted bigint;
  variance bigint;
  mix jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select * into saved
  from public.shifts
  where id = p_shift_id
    and restaurant_id = actor.restaurant_id;
  if saved.id is null then
    raise exception 'Shift was not found' using errcode = 'P0002';
  end if;
  select * into till from public.terminals where id = saved.terminal_id;
  if saved.status = 'closed' then
    expected := saved.expected_cash_paise;
    counted := saved.counted_cash_paise;
    variance := saved.variance_paise;
  else
    expected := app.expected_cash(saved.id);
    counted := null;
    variance := null;
  end if;
  select coalesce(sum(payment.amount_paise), 0)
  into cash_paid
  from public.payments as payment
  join public.bills as bill on bill.id = payment.bill_id
  where bill.shift_id = saved.id
    and bill.status = 'settled'
    and payment.method = 'cash'
    and payment.status = 'captured';
  select coalesce(sum(drop_row.amount_paise), 0)
  into dropped
  from public.cash_drops as drop_row
  where drop_row.shift_id = saved.id;
  select coalesce(sum(expense.amount_paise), 0)
  into spent
  from public.expenses as expense
  where expense.shift_id = saved.id
    and expense.payment_mode = 'cash'
    and expense.status = 'approved'
    and not expense.is_template;
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'method', grouped.method,
        'channelLabel', grouped.channel_label,
        'amountPaise', grouped.amount_paise
      )
      order by grouped.method, grouped.channel_label
    ),
    '[]'::jsonb
  )
  into mix
  from (
    select
      payment.method,
      channel.label as channel_label,
      sum(payment.amount_paise) as amount_paise
    from public.payments as payment
    join public.bills as bill on bill.id = payment.bill_id
    left join public.payment_channels as channel on channel.id = payment.channel_id
    where bill.shift_id = saved.id
      and bill.status = 'settled'
      and payment.status = 'captured'
    group by payment.method, channel.label
  ) as grouped;
  return jsonb_build_object(
    'shiftId', saved.id,
    'terminalId', saved.terminal_id,
    'terminalName', till.name,
    'status', saved.status,
    'businessDate', saved.business_date,
    'openedAt', saved.opened_at,
    'closedAt', saved.closed_at,
    'openingCashPaise', saved.opening_cash_paise,
    'cashPaymentsPaise', cash_paid,
    'cashDropsPaise', dropped,
    'cashExpensesPaise', spent,
    'expectedCashPaise', expected,
    'countedCashPaise', counted,
    'variancePaise', variance,
    'handoverNote', saved.handover_note,
    'paymentMix', mix
  );
end;
$$;

create or replace function app.save_statement_map(
  p_channel_id uuid,
  p_amount text,
  p_time text,
  p_utr text,
  p_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.payment_channels%rowtype;
  mapped jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if nullif(btrim(coalesce(p_amount, '')), '') is null
    or nullif(btrim(coalesce(p_time, '')), '') is null
    or nullif(btrim(coalesce(p_utr, '')), '') is null
  then
    raise exception 'Map the amount, time, and UTR columns' using errcode = '23514';
  end if;
  mapped := jsonb_build_object(
    'amount', left(btrim(p_amount), 80),
    'time', left(btrim(p_time), 80),
    'utr', left(btrim(p_utr), 80),
    'status', nullif(left(btrim(coalesce(p_status, '')), 80), '')
  );
  update public.payment_channels
  set config = config || jsonb_build_object('statement', mapped)
  where id = p_channel_id
    and restaurant_id = actor.restaurant_id
  returning * into saved;
  if saved.id is null then
    raise exception 'Channel was not found' using errcode = 'P0002';
  end if;
  return jsonb_build_object('channelId', saved.id, 'statement', mapped);
end;
$$;

create or replace function app.reconcile_statement(
  p_business_date date,
  p_rows jsonb,
  p_channel_id uuid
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
  if p_channel_id is not null and not exists (
    select 1
    from public.payment_channels
    where id = p_channel_id
      and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Channel was not found' using errcode = 'P0002';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.statement_imports (
    restaurant_id, business_date, created_by, channel_id
  )
  values (actor.restaurant_id, p_business_date, actor.user_id, p_channel_id)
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
        and payment.method = 'upi'
        and bill.business_date = p_business_date
        and (p_channel_id is null or payment.channel_id = p_channel_id)
        and payment.amount_paise = amount
        and payment.utr_last4 = right(utr, 4)
        and payment.created_at between paid_at - interval '2 hours'
          and paid_at + interval '2 hours'
        and not exists (
          select 1
          from public.statement_rows as taken
          where taken.import_id = import_id
            and taken.matched_payment_id = payment.id
        )
      order by abs(extract(epoch from (payment.created_at - paid_at)))
      limit 1;
    end if;
    if payment_id is not null then
      update public.payments
      set source = 'statement_match'
      where id = payment_id
        and source = 'cashier';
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
    'matched', coalesce(
      (
        select jsonb_agg(jsonb_build_object(
          'payment_id', payment.id,
          'amount_paise', payment.amount_paise,
          'utr_last4', payment.utr_last4,
          'channel_id', payment.channel_id,
          'paid_at', statement.paid_at,
          'utr', statement.utr
        ))
        from public.statement_rows as statement
        join public.payments as payment on payment.id = statement.matched_payment_id
        where statement.import_id = import_id
      ),
      '[]'::jsonb
    ),
    'unmatched_payments', coalesce(
      (
        select jsonb_agg(jsonb_build_object(
          'payment_id', payment.id,
          'amount_paise', payment.amount_paise,
          'utr_last4', payment.utr_last4,
          'method', payment.method,
          'channel_id', payment.channel_id,
          'created_at', payment.created_at
        ) order by payment.created_at)
        from public.payments as payment
        join public.bills as bill on bill.id = payment.bill_id
        where payment.restaurant_id = actor.restaurant_id
          and payment.status = 'captured'
          and payment.method = 'upi'
          and bill.business_date = p_business_date
          and (p_channel_id is null or payment.channel_id = p_channel_id)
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

drop function app.reconcile_statement(date, jsonb);

create function app.reconcile_statement(
  p_business_date date,
  p_rows jsonb
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select app.reconcile_statement(p_business_date, p_rows, null);
$$;

revoke all on function app.guard_upi_payment() from public, anon, authenticated, service_role;
revoke all on function app.record_manual_upi_refund() from public, anon, authenticated, service_role;
revoke all on function app.save_statement_map(uuid, text, text, text, text) from public;
revoke all on function app.reconcile_statement(date, jsonb, uuid) from public;
revoke all on function app.reconcile_statement(date, jsonb) from public;

grant execute on function app.save_statement_map(uuid, text, text, text, text) to authenticated, service_role;
grant execute on function app.reconcile_statement(date, jsonb, uuid) to authenticated, service_role;
grant execute on function app.reconcile_statement(date, jsonb) to authenticated, service_role;

notify pgrst, 'reload schema';

-- >>> 20261125150000_fix_upi_reconcile_names.sql
-- The first version named a variable import_id, which clashes with statement_rows.import_id.

create or replace function app.reconcile_statement(
  p_business_date date,
  p_rows jsonb,
  p_channel_id uuid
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
  if p_channel_id is not null and not exists (
    select 1
    from public.payment_channels
    where id = p_channel_id
      and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Channel was not found' using errcode = 'P0002';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.statement_imports (
    restaurant_id, business_date, created_by, channel_id
  )
  values (actor.restaurant_id, p_business_date, actor.user_id, p_channel_id)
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
        and payment.method = 'upi'
        and bill.business_date = p_business_date
        and (p_channel_id is null or payment.channel_id = p_channel_id)
        and payment.amount_paise = row_amount
        and payment.utr_last4 = right(row_utr, 4)
        and payment.created_at between row_paid_at - interval '2 hours'
          and row_paid_at + interval '2 hours'
        and not exists (
          select 1
          from public.statement_rows as taken
          where taken.import_id = opened_import
            and taken.matched_payment_id = payment.id
        )
      order by abs(extract(epoch from (payment.created_at - row_paid_at)))
      limit 1;
    end if;
    if matched_payment is not null then
      update public.payments
      set source = 'statement_match'
      where id = matched_payment
        and source = 'cashier';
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
    'matched', coalesce(
      (
        select jsonb_agg(jsonb_build_object(
          'payment_id', payment.id,
          'amount_paise', payment.amount_paise,
          'utr_last4', payment.utr_last4,
          'channel_id', payment.channel_id,
          'paid_at', statement.paid_at,
          'utr', statement.utr
        ))
        from public.statement_rows as statement
        join public.payments as payment on payment.id = statement.matched_payment_id
        where statement.import_id = opened_import
      ),
      '[]'::jsonb
    ),
    'unmatched_payments', coalesce(
      (
        select jsonb_agg(jsonb_build_object(
          'payment_id', payment.id,
          'amount_paise', payment.amount_paise,
          'utr_last4', payment.utr_last4,
          'method', payment.method,
          'channel_id', payment.channel_id,
          'created_at', payment.created_at
        ) order by payment.created_at)
        from public.payments as payment
        join public.bills as bill on bill.id = payment.bill_id
        where payment.restaurant_id = actor.restaurant_id
          and payment.status = 'captured'
          and payment.method = 'upi'
          and bill.business_date = p_business_date
          and (p_channel_id is null or payment.channel_id = p_channel_id)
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

-- >>> 20261125151356_reports_dashboard.sql
-- Dashboard and reports. Money stays in these functions. Settled bills are the only revenue.

create index if not exists bills_settled_day_idx
  on public.bills (restaurant_id, business_date)
  where status = 'settled';

create index if not exists bills_day_status_idx
  on public.bills (restaurant_id, business_date, status);

create index if not exists bills_day_terminal_idx
  on public.bills (restaurant_id, business_date, terminal_id);

create index if not exists bills_day_settled_by_idx
  on public.bills (restaurant_id, business_date, settled_by);

create index if not exists payments_bill_status_idx
  on public.payments (bill_id, status);

create index if not exists expenses_day_idx
  on public.expenses (restaurant_id, business_date, status);

create index if not exists goods_receipts_received_idx
  on public.goods_receipts (restaurant_id, received_at);

create index if not exists stock_wastage_created_idx
  on public.stock_wastage (restaurant_id, created_at);

create or replace function app.business_day(p_restaurant_id uuid, p_at timestamptz)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select (p_at at time zone restaurant.timezone)::date
  from public.restaurants as restaurant
  where restaurant.id = p_restaurant_id;
$$;

create or replace function app.report_settled(
  p_restaurant_id uuid,
  p_from date,
  p_to date,
  p_terminal_id uuid,
  p_staff_id uuid
)
returns table (
  bill_id uuid,
  bill_no text,
  business_date date,
  total_paise bigint,
  discount_paise bigint,
  subtotal_paise bigint,
  order_type public.order_type,
  terminal_id uuid,
  settled_by uuid,
  shift_id uuid,
  created_at timestamptz,
  tax_breakup jsonb
)
language sql
volatile
security definer
set search_path = ''
as $$
  select
    bill.id,
    bill.bill_no,
    bill.business_date,
    bill.total_paise,
    bill.discount_paise,
    bill.subtotal_paise,
    bill.order_type,
    bill.terminal_id,
    bill.settled_by,
    bill.shift_id,
    bill.created_at,
    bill.tax_breakup
  from public.bills as bill
  where bill.restaurant_id = p_restaurant_id
    and bill.status = 'settled'
    and bill.business_date between p_from and p_to
    and (p_terminal_id is null or bill.terminal_id = p_terminal_id)
    and (p_staff_id is null or bill.settled_by = p_staff_id);
$$;

create or replace function app.report_cogs_paise(
  p_restaurant_id uuid,
  p_from date,
  p_to date,
  p_terminal_id uuid,
  p_staff_id uuid
)
returns bigint
language sql
volatile
security definer
set search_path = ''
as $$
  select coalesce(sum(portion.cost_paise), 0)::bigint
  from (
    select round(
      line.qty::numeric
      * recipe_line.qty_base
      * (10000 + recipe_line.wastage_bp)::numeric / 10000
      * item.avg_cost_paise
      / item.conversion_factor
    )::bigint as cost_paise
    from app.report_settled(
      p_restaurant_id, p_from, p_to, p_terminal_id, p_staff_id
    ) as settled
    join public.bill_lines as line on line.bill_id = settled.bill_id
    join public.recipes as recipe
      on recipe.restaurant_id = p_restaurant_id
     and recipe.variant_id = line.variant_id
    join public.recipe_lines as recipe_line on recipe_line.recipe_id = recipe.id
    join public.inventory_items as item on item.id = recipe_line.item_id
    where line.kind = 'item'
    union all
    select round(
      line.qty::numeric
      * recipe_line.qty_base
      * (10000 + recipe_line.wastage_bp)::numeric / 10000
      * item.avg_cost_paise
      / item.conversion_factor
    )::bigint
    from app.report_settled(
      p_restaurant_id, p_from, p_to, p_terminal_id, p_staff_id
    ) as settled
    join public.bill_lines as line on line.bill_id = settled.bill_id
    join public.recipes as recipe
      on recipe.restaurant_id = p_restaurant_id
     and recipe.menu_item_id = line.menu_item_id
    join public.recipe_lines as recipe_line on recipe_line.recipe_id = recipe.id
    join public.inventory_items as item on item.id = recipe_line.item_id
    where line.kind = 'item'
      and not exists (
        select 1
        from public.recipes as variant_recipe
        where variant_recipe.restaurant_id = p_restaurant_id
          and variant_recipe.variant_id = line.variant_id
      )
    union all
    select round(
      line.qty::numeric
      * recipe_line.qty_base
      * (10000 + recipe_line.wastage_bp)::numeric / 10000
      * item.avg_cost_paise
      / item.conversion_factor
    )::bigint
    from app.report_settled(
      p_restaurant_id, p_from, p_to, p_terminal_id, p_staff_id
    ) as settled
    join public.bill_lines as line on line.bill_id = settled.bill_id
    cross join lateral jsonb_array_elements(line.addon_snapshot) as addon
    join public.recipes as recipe
      on recipe.restaurant_id = p_restaurant_id
     and recipe.addon_id = (addon->>'addon_id')::uuid
    join public.recipe_lines as recipe_line on recipe_line.recipe_id = recipe.id
    join public.inventory_items as item on item.id = recipe_line.item_id
    where line.kind = 'item'
      and coalesce(addon->>'addon_id', '') ~ '^[0-9a-fA-F-]{36}$'
  ) as portion;
$$;