begin;

select no_plan();

create function pg_temp.payment_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  variant uuid := '11111111-1111-4111-8111-11111111aa04';
  phonepe uuid := '11111111-1111-4111-8111-11111111c0a1';
  gpay uuid := '11111111-1111-4111-8111-11111111c0a2';
  lines jsonb := jsonb_build_array(
    jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)
  );
  placed jsonb;
  settled jsonb;
  confirmed jsonb;
  bill uuid;
  table_id uuid;
  outcome text;
  stored bigint;
  payment_count bigint;
  pending_id uuid;
  captured_at timestamptz;
  opened jsonb;
  expected bigint;
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  opened := app.open_shift(
    (
      select id
      from public.terminals
      where restaurant_id = restaurant
        and name = 'Annamithra till'
    ),
    0
  );
  select id into table_id
  from public.dining_tables
  where restaurant_id = restaurant
    and name = 'H3';
  placed := app.place_order(table_id, 'dine_in', lines, null, null, '{}'::uuid[]);
  bill := (placed->>'id')::uuid;
  begin
    perform app.settle_bill(
      bill,
      jsonb_build_array(
        jsonb_build_object('method', 'upi', 'amount_paise', 12000, 'utr_last4', '1111')
      )
    );
    return next ok(false, 'a UPI payment without a channel is rejected');
  exception
    when others then
      return next is(sqlstate, '23514', 'a UPI payment without a channel is rejected');
  end;
  settled := app.settle_bill(
    bill,
    jsonb_build_array(
      jsonb_build_object('method', 'cash', 'amount_paise', 4000, 'reference', 'drawer-1'),
      jsonb_build_object(
        'method', 'upi', 'amount_paise', 4000, 'channel_id', phonepe, 'utr_last4', '1111'
      ),
      jsonb_build_object(
        'method', 'upi', 'amount_paise', 4000, 'channel_id', gpay, 'utr_last4', '2222'
      )
    )
  );
  execute 'reset role';
  return next is(settled->>'status', 'settled', 'cash plus two QR channels settles the bill');
  expected := app.expected_cash((opened->>'shiftId')::uuid);
  return next is(expected, 4000::bigint, 'expected cash counts cash payments only');
  select count(*) into payment_count
  from public.payments
  where bill_id = bill
    and status = 'captured';
  return next is(payment_count, 3::bigint, 'the split stores three captured payments');
  return next ok(
    exists (
      select 1
      from public.payments
      where bill_id = bill
        and channel_id = phonepe
        and utr_last4 = '1111'
        and confirmed_by = cashier
        and confirmed_at is not null
    ),
    'PhonePe stores the channel, UTR and who confirmed it'
  );

  -- A UPI payment that waits, as tills before 0.5.0 could leave one.
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  placed := app.place_order(table_id, 'dine_in', lines, null, null, '{}'::uuid[]);
  bill := (placed->>'id')::uuid;
  execute 'reset role';
  perform set_config('app.bill_write', 'on', true);
  insert into public.payments (
    restaurant_id, bill_id, amount_paise, method, status, channel_id, confirmed_by, confirmed_at
  )
  values
    (restaurant, bill, 4000, 'cash', 'captured', null, cashier, now()),
    (restaurant, bill, 8000, 'upi', 'pending', phonepe, null, null);
  perform set_config('app.bill_write', 'off', true);
  return next ok(not app.settle_if_covered(bill), 'an unconfirmed UPI payment leaves the bill open');
  select status into outcome from public.bills where id = bill;
  return next is(outcome, 'open', 'the stored bill stays open');

  select id into pending_id
  from public.payments
  where bill_id = bill
    and status = 'pending';

  begin
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', cashier, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', cashier::text, true);
    execute 'set local role authenticated';
    perform app.confirm_upi_payment(pending_id, 100, '3333', null);
    execute 'reset role';
    return next ok(false, 'a mismatched amount was confirmed');
  exception
    when others then
      execute 'reset role';
      return next is(sqlstate, '23514', 'an amount mismatch blocks confirmation');
  end;
  select status into outcome from public.bills where id = bill;
  return next is(outcome, 'open', 'a rejected confirmation leaves the bill open');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  confirmed := app.confirm_upi_payment(pending_id, 8000, '3333', null);
  execute 'reset role';
  return next is(confirmed->>'status', 'settled', 'the matching UTR settles the open bill');

  execute 'reset role';
  update public.feature_flags
  set enabled = true
  where restaurant_id = restaurant
    and key = 'razorpay';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  placed := app.place_order(table_id, 'dine_in', lines, null, null, '{}'::uuid[]);
  bill := (placed->>'id')::uuid;
  execute 'reset role';
  select total_paise into stored from public.bills where id = bill;
  if stored <> 12000 then
    raise exception 'expected a 12000 paise bill, got %', stored;
  end if;

  execute 'reset role';
  perform app.hold_provider_order(bill, 'order_test_1', stored);
  perform app.capture_provider_payment('pay_test_1', 'order_test_1', stored);
  perform app.capture_provider_payment('pay_test_1', 'order_test_1', stored);
  execute 'reset role';
  select count(*) into payment_count
  from public.payments
  where provider_payment_id = 'pay_test_1';
  return next is(payment_count, 1::bigint, 'replaying a provider payment records one row');
  select status into outcome from public.bills where id = bill;
  return next is(outcome, 'settled', 'the provider payment settles the bill after verification');

  select created_at into captured_at
  from public.payments
  where bill_id = bill
    and provider_payment_id = 'pay_test_1';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2', 'role', 'authenticated')::text,
    true
  );
  perform set_config(
    'request.jwt.claim.sub',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2',
    true
  );
  execute 'set local role authenticated';
  perform app.reconcile_statement(
    (select business_date from public.bills where id = bill),
    jsonb_build_array(
      jsonb_build_object(
        'amount_paise', stored,
        'paid_at', captured_at,
        'utr', 'no-match-utr',
        'reference', 'csv-1'
      )
    )
  );
  execute 'reset role';
  return next ok(true, 'a manager can upload a statement');
end;
$$;

select * from pg_temp.payment_checks();

select * from finish();

rollback;
