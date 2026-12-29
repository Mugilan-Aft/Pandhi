-- Who may do what without a PIN: each action, for each role.
begin;

select no_plan();

-- Acts as a seeded staff member until the next pg_temp.as_db().
create function pg_temp.act_as(p_user uuid)
returns void
language plpgsql
as $$
begin
  execute 'reset role';
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  execute 'set local role authenticated';
end;
$$;

create function pg_temp.as_db()
returns void
language plpgsql
as $$
begin
  execute 'reset role';
end;
$$;

-- 'ok', or the error text.
create function pg_temp.try(p_sql text)
returns text
language plpgsql
as $$
begin
  execute p_sql;
  return 'ok';
exception
  when others then
    return sqlerrm;
end;
$$;

create function pg_temp.approval_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  owner_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  manager uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  variant uuid := '11111111-1111-4111-8111-11111111aa04';
  manager_rule uuid := '11111111-1111-4111-8111-11111111aa0f';
  plain_rule uuid := '11111111-1111-4111-8111-11111111aa0e';
  phonepe uuid := '11111111-1111-4111-8111-11111111c0a1';
  coffee uuid := '11111111-1111-4111-8111-11111111f302';
  refused text := 'A manager must approve the discount Manager special first';
  till uuid;
  stranger uuid;
  free_table uuid;
  line_id uuid;
  lines jsonb := jsonb_build_array(
    jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1)
  );
  person uuid;
  who text;
  placed jsonb;
  asked jsonb;
  second jsonb;
  result jsonb;
  bill uuid;
  payment uuid;
  outcome text;
  place text;
  counted bigint;
  summary jsonb;
  row_data jsonb;
begin
  -- Whatever the owner's old switches say, they count no more.
  update public.restaurants
  set approval_policy = '{"discount": false, "bill_edit": true, "bill_delete": true, "refund": true, "upi_without_utr": true, "wastage": false, "edit_after_print": false}'::jsonb
  where id = restaurant;
  select user_id into stranger
  from public.staff
  where restaurant_id = '22222222-2222-4222-8222-222222222222'
    and active and role in ('owner', 'manager')
  limit 1;

  select id into till from public.terminals
  where restaurant_id = restaurant and name = 'Annamithra till';

  perform pg_temp.act_as(cashier);
  begin
    perform app.open_shift(till, 0);
  exception when others then
    null;
  end;

  -- ------------------------------------------ discount marked for approval
  place := format(
    'select app.place_register(null, %L, %L::jsonb, null, null, array[%L]::uuid[], array[null]::text[], null)',
    'takeaway', lines, manager_rule
  );
  foreach person in array array[owner_id, manager]
  loop
    perform pg_temp.as_db();
    select role::text into who from public.staff where user_id = person;
    perform pg_temp.act_as(person);
    placed := app.place_order(null, 'takeaway', lines, null, null, array[manager_rule]);
    perform pg_temp.as_db();
    return next ok(
      (select discount_paise > 0 from public.bills where id = (placed->>'id')::uuid),
      format('%s: the discount applies at once', who)
    );
  end loop;

  perform pg_temp.act_as(cashier);
  return next is(pg_temp.try(place), refused, 'cashier: the order is refused without approval');
  return next is(
    pg_temp.try(format(
      'select app.place_order(null, %L, %L::jsonb, null, null, array[%L]::uuid[])',
      'takeaway', lines, manager_rule
    )),
    refused, 'cashier: also when the order is placed another way'
  );
  return next is(
    pg_temp.try(replace(place, manager_rule::text, plain_rule::text)),
    'ok', 'cashier: a normal discount applies at once'
  );
  return next is(
    pg_temp.try(format('select app.request_discount(%L, %L, 100, %L)', manager_rule, 'tab-1', ' 12 ')),
    'Say why, in at least 3 letters', 'a request needs a reason'
  );
  return next is(
    pg_temp.try(format('select app.request_discount(%L, %L, 100, %L)', plain_rule, 'tab-1', 'Regular guest')),
    'Discount was not found', 'a normal discount needs no request'
  );
  asked := app.request_discount(manager_rule, 'tab-1', 12000, 'நல்ல வாடிக்கையாளர்');
  return next ok(asked->>'id' is not null, 'cashier: sends a request, with a reason in any language');
  return next is(
    app.request_discount(manager_rule, 'tab-1', 12000, 'Pressed twice')->>'id',
    asked->>'id', 'asking twice for one order is one request'
  );
  return next is(pg_temp.try(place), refused, 'cashier: asking is not yet approval');
  return next isnt(
    pg_temp.try(format('select app.decide_discount(%L, true)', asked->>'id')),
    'ok', 'cashier: cannot approve their own request'
  );
  return next isnt(
    pg_temp.try(format(
      'insert into public.discount_requests (restaurant_id, rule_id, order_ref, subtotal_paise, reason, status, requested_by) values (%L, %L, %L, 1, %L, %L, %L)',
      restaurant, manager_rule, 'x', 'Forged', 'approved', cashier
    )),
    'ok', 'cashier: cannot write an approved request'
  );
  outcome := pg_temp.try(format(
    'update public.discount_requests set status = %L where id = %L', 'approved', asked->>'id'
  ));
  perform pg_temp.as_db();
  return next is(
    (select status from public.discount_requests where id = (asked->>'id')::uuid),
    'pending', 'cashier: cannot change a request'
  );
  return next ok(
    exists (
      select 1 from public.notifications
      where user_id = manager and action = 'discount_requested'
    ),
    'the manager gets a notice'
  );
  perform pg_temp.act_as(stranger);
  return next is(
    pg_temp.try(format('select app.decide_discount(%L, true)', asked->>'id')),
    'That request is not waiting for approval',
    'a manager of another restaurant cannot answer it'
  );
  select count(*) into counted from public.discount_requests where restaurant_id = restaurant;
  return next is(counted, 0::bigint, 'and does not see it');

  perform pg_temp.act_as(manager);
  result := app.decide_discount((asked->>'id')::uuid, true);
  return next is(result->>'status', 'approved', 'manager: approves from their own sign-in');
  return next is(
    pg_temp.try(format('select app.decide_discount(%L, false)', asked->>'id')),
    'That request is not waiting for approval', 'a request is answered once'
  );
  perform pg_temp.act_as(cashier);
  second := app.request_discount(manager_rule, 'tab-2', 12000, 'Second guest');
  perform pg_temp.act_as(owner_id);
  perform app.decide_discount((second->>'id')::uuid, true);
  -- Everything here is one transaction, so give the two approvals an order.
  perform pg_temp.as_db();
  update app.discount_approvals
  set created_at = now() - interval '1 minute'
  where request_id = (asked->>'id')::uuid;

  perform pg_temp.act_as(cashier);
  placed := app.place_register(
    null, 'takeaway', lines, null, null, array[manager_rule], array[null]::text[], null
  );
  bill := (placed->>'id')::uuid;
  perform pg_temp.as_db();
  return next ok(
    (select discount_paise > 0 from public.bills where id = bill),
    'cashier: the approved discount applies'
  );
  return next ok(
    exists (
      select 1 from public.bill_events
      where bill_id = bill and action = 'discount_approved' and actor_id = manager
        and (after->>'requested_by')::uuid = cashier
        and reason like 'Manager special. %'
    ),
    'the bill says who approved it, for whom and why'
  );
  return next is(
    (select status from public.discount_requests where id = (asked->>'id')::uuid),
    'used', 'the request is used up'
  );
  return next is(
    (select status from public.discount_requests where id = (second->>'id')::uuid),
    'approved', 'the approval for the other guest is still there'
  );
  -- A later order is another transaction: its time is not the same.
  update app.discount_approvals
  set used_at = now() - interval '1 second'
  where used_at is not null;

  perform pg_temp.act_as(cashier);
  result := app.add_items(bill, lines);
  perform pg_temp.as_db();
  return next ok(
    (select cardinality(discount_rule_ids) = 1 and discount_paise > 0 from public.bills where id = bill),
    'items can be added later without asking again'
  );

  -- Splitting keeps the discount, and does not use up another approval.
  select id into line_id from public.bill_lines
  where bill_id = bill and kind = 'item' order by sort_order limit 1;
  select seat.id into free_table from public.dining_tables as seat
  where seat.restaurant_id = restaurant
    and not exists (
      select 1 from public.bills as busy
      where busy.table_id = seat.id and busy.status = 'open'
    )
  limit 1;
  perform pg_temp.act_as(cashier);
  return next is(
    pg_temp.try(format(
      'select app.split_bill(%L, array[%L]::uuid[], %L)', bill, line_id, free_table
    )),
    'ok', 'cashier: a bill with an approved discount can be split'
  );
  return next is(pg_temp.try(place), 'ok', 'cashier: the second approval works once');
  perform pg_temp.as_db();
  update app.discount_approvals
  set used_at = now() - interval '1 second'
  where used_at is not null;
  perform pg_temp.act_as(cashier);
  return next is(pg_temp.try(place), refused, 'cashier: and not twice');

  -- Declined, and too old.
  asked := app.request_discount(manager_rule, 'tab-3', 12000, 'Cold food');
  perform pg_temp.act_as(manager);
  perform app.decide_discount((asked->>'id')::uuid, false);
  perform pg_temp.act_as(cashier);
  return next is(pg_temp.try(place), refused, 'cashier: a declined discount does not apply');
  return next ok(
    exists (
      select 1 from public.notifications
      where user_id = cashier and action = 'discount_declined'
    ),
    'the cashier gets the answer'
  );
  asked := app.request_discount(manager_rule, 'tab-4', 12000, 'Late guest');
  perform pg_temp.act_as(manager);
  perform app.decide_discount((asked->>'id')::uuid, true);
  perform pg_temp.as_db();
  update app.discount_approvals
  set expires_at = now() - interval '1 second'
  where request_id = (asked->>'id')::uuid;
  perform pg_temp.act_as(cashier);
  return next is(pg_temp.try(place), refused, 'cashier: an approval ends after an hour');

  -- ------------------------------------------------------ UPI without a UTR
  foreach person in array array[owner_id, manager, cashier]
  loop
    perform pg_temp.as_db();
    select role::text into who from public.staff where user_id = person;
    perform pg_temp.act_as(cashier);
    placed := app.place_order(null, 'takeaway', lines, null, till, '{}'::uuid[]);
    bill := (placed->>'id')::uuid;
    perform pg_temp.act_as(person);
    return next is(
      pg_temp.try(format(
        'select app.settle_bill(%L, %L::jsonb)', bill,
        jsonb_build_array(jsonb_build_object(
          'method', 'upi', 'channel_id', phonepe, 'amount_paise', (placed->>'total_paise')::bigint
        ))
      )),
      'Choose why there is no UTR', format('%s: UPI without a UTR needs a reason', who)
    );
    result := app.settle_bill(bill, jsonb_build_array(jsonb_build_object(
      'method', 'upi', 'channel_id', phonepe,
      'amount_paise', (placed->>'total_paise')::bigint,
      'manager_pin', '0000',
      'no_utr_reason', 'Merchant app is slow'
    )));
    perform pg_temp.as_db();
    return next is(result->>'status', 'settled', format('%s: the reason is enough for UPI without a UTR', who));
    return next ok(
      exists (
        select 1 from public.bill_events
        where bill_id = bill and action = 'upi_confirmed_without_utr'
          and actor_id = person and reason = 'Merchant app is slow'
      ),
      format('%s: it is logged with the name and the reason', who)
    );
  end loop;

  -- -------------------------------------- edit, delete, return and refund
  foreach person in array array[owner_id, manager]
  loop
    perform pg_temp.as_db();
    select role::text into who from public.staff where user_id = person;
    perform pg_temp.act_as(cashier);
    placed := app.place_order(null, 'takeaway', lines, null, till, '{}'::uuid[]);
    perform pg_temp.act_as(person);
    return next is(
      pg_temp.try(format('select app.void_bill(%L, %L, %L, null)', placed->>'id', 'duplicate', '')),
      'A reason is required', format('%s: a delete needs a reason', who)
    );
    return next is(
      pg_temp.try(format('select app.void_bill(%L, %L, %L, null)', placed->>'id', 'duplicate', 'Duplicate')),
      'ok', format('%s: deletes a bill', who)
    );
    perform pg_temp.act_as(cashier);
    placed := app.place_order(null, 'takeaway', lines, null, till, '{}'::uuid[]);
    perform app.settle_bill((placed->>'id')::uuid, jsonb_build_array(
      jsonb_build_object('method', 'cash', 'amount_paise', (placed->>'total_paise')::bigint)
    ));
    perform pg_temp.as_db();
    select id into payment from public.payments where bill_id = (placed->>'id')::uuid;
    perform pg_temp.act_as(person);
    perform app.record_refund(payment, 100, 'Overcharged', '', null);
    perform pg_temp.as_db();
    return next ok(
      exists (
        select 1 from public.payment_refunds
        where payment_id = payment and created_by = person and approved_by = person
      ),
      format('%s: refunds with a reason, under their own name', who)
    );
    perform pg_temp.act_as(person);
    return next is(
      pg_temp.try(format('select app.return_bill(%L, %L, %L, %L)', placed->>'id', 'quality', 'Cold', '0000')),
      'ok', format('%s: returns a bill; a PIN from an older till is ignored', who)
    );
    perform pg_temp.act_as(cashier);
    placed := app.place_order(null, 'takeaway', lines, null, till, '{}'::uuid[]);
    perform pg_temp.act_as(person);
    result := app.reissue_bill((placed->>'id')::uuid, 'wrong_item', 'Wrong item', null);
    return next ok(result->>'linked_bill_no' is not null, format('%s: edits a bill', who));
  end loop;

  perform pg_temp.act_as(cashier);
  placed := app.place_order(null, 'takeaway', lines, null, till, '{}'::uuid[]);
  bill := (placed->>'id')::uuid;
  perform app.settle_bill(bill, jsonb_build_array(
    jsonb_build_object('method', 'cash', 'amount_paise', (placed->>'total_paise')::bigint)
  ));
  perform pg_temp.as_db();
  select id into payment from public.payments where bill_id = bill;
  perform pg_temp.act_as(cashier);
  -- 2222 is the seeded manager's PIN. It opens nothing any more.
  foreach outcome in array array['void_bill', 'return_bill', 'reissue_bill']
  loop
    return next is(
      pg_temp.try(format('select app.%I(%L, %L, %L, %L)', outcome, bill, 'quality', 'Cold', '2222')),
      'A cashier submits a request. A manager approves it.',
      format('cashier: %s is refused, also with a manager PIN', outcome)
    );
  end loop;
  return next isnt(
    pg_temp.try(format('select app.record_refund(%L, 100, %L, %L, %L)', payment, 'Overcharged', '', '2222')),
    'ok', 'cashier: a refund is refused'
  );
  perform app.request_bill_action(bill, 'return', 'quality', 'Cold food');
  perform pg_temp.as_db();
  select id into payment from public.bill_action_requests
  where bill_id = bill and status = 'pending';
  perform pg_temp.act_as(manager);
  return next is(
    pg_temp.try(format('select app.approve_bill_action(%L, null)', payment)),
    'ok', 'manager: approves a cashier''s request without a PIN'
  );

  -- ------------------------------------------------ wastage above the limit
  foreach person in array array[owner_id, manager]
  loop
    perform pg_temp.act_as(person);
    result := app.record_wastage(coffee, '300', 'spillage', '', null, null);
    return next is(result->>'pending', 'false', 'owner and manager: large wastage is recorded at once');
  end loop;
  perform pg_temp.act_as(cashier);
  result := app.record_wastage(coffee, '300', 'spillage', '', null, '2222');
  return next is(result->>'pending', 'true', 'cashier: large wastage waits, also with a manager PIN');
  result := app.record_wastage(coffee, '1', 'other', 'Dropped the tin', null, null);
  return next is(result->>'pending', 'false', 'cashier: small wastage is recorded');
  perform pg_temp.as_db();
  select id into payment from public.wastage_requests
  where requested_by = cashier and status = 'pending'
  order by created_at desc limit 1;
  perform pg_temp.act_as(cashier);
  return next isnt(
    pg_temp.try(format('select app.approve_wastage(%L, %L)', payment, '2222')),
    'ok', 'cashier: cannot approve wastage'
  );
  perform pg_temp.act_as(manager);
  return next is(
    pg_temp.try(format('select app.approve_wastage(%L, null)', payment)),
    'ok', 'manager: approves it without a PIN'
  );

  -- -------------------------------------------- bill changed after its print
  foreach person in array array[owner_id, manager, cashier]
  loop
    perform pg_temp.as_db();
    select role::text into who from public.staff where user_id = person;
    perform pg_temp.act_as(cashier);
    placed := app.place_order(null, 'takeaway', lines, null, till, '{}'::uuid[]);
    bill := (placed->>'id')::uuid;
    -- Paper with 5 rupees more, then the right one.
    perform app.record_bill_print(bill, (placed->>'total_paise')::bigint + 500, true);
    perform app.record_bill_print(bill, (placed->>'total_paise')::bigint, true);
    perform pg_temp.act_as(person);
    place := format(
      'select app.settle_bill(%L, %L::jsonb, p_change_reason => ', bill,
      jsonb_build_array(jsonb_build_object(
        'method', 'cash', 'amount_paise', (placed->>'total_paise')::bigint
      ))
    );
    return next is(
      pg_temp.try(place || quote_literal(' .. ') || ')'),
      'Say why the bill changed after it was printed',
      format('%s: a changed bill needs a reason', who)
    );
    return next is(
      pg_temp.try(place || quote_literal('Guest sent one back') || ')'), 'ok',
      format('%s: the reason is enough', who)
    );
    perform pg_temp.as_db();
    return next ok(
      exists (
        select 1 from public.bill_events
        where bill_id = bill and action = 'print_change_approved'
          and actor_id = person and reason = 'Guest sent one back'
      ),
      format('%s: it is logged with the name and the reason', who)
    );
  end loop;

  -- -------------------------------------------------------------- exceptions
  perform pg_temp.act_as(cashier);
  return next isnt(
    pg_temp.try('select app.exception_summary(current_date - 1, current_date + 1)'),
    'ok', 'a cashier cannot read the exceptions'
  );
  perform pg_temp.act_as(manager);
  summary := app.exception_summary(current_date - 1, current_date + 1, true);
  select value into row_data from jsonb_array_elements(summary->'rows')
  where value->>'staffId' = cashier::text;
  return next is(
    (row_data->>'printChangeCount')::int, 1,
    'exceptions count bills changed after print, per cashier'
  );
  return next is(
    (row_data->>'printChangePaise')::int, 500,
    'with how much less was paid than printed'
  );
  return next ok((row_data->>'upiNoUtrCount')::int >= 1, 'exceptions count UPI without a UTR');
  return next ok((row_data->>'wastageCount')::int >= 1, 'exceptions count wastage');
  select value into row_data from jsonb_array_elements(summary->'rows')
  where value->>'staffId' = manager::text;
  return next ok(
    (row_data->>'deleteCount')::int >= 1
      and (row_data->>'refundPaise')::int >= 100
      and (row_data->>'returnCount')::int >= 1
      and (row_data->>'editCount')::int >= 1,
    'exceptions count what a manager deletes, refunds, returns and edits'
  );
  summary := app.exception_summary(current_date - 1, current_date + 1);
  return next ok(
    jsonb_array_length(summary->'rows') > 0 and not exists (
      select 1 from jsonb_array_elements(summary->'rows') where value ? 'printChangeCount'
    ),
    'an older till gets the report it knows'
  );

  -- -------------------------------------------------------------- attendance
  perform pg_temp.as_db();
  delete from public.attendance_corrections where restaurant_id = restaurant;
  delete from public.attendance_entries where restaurant_id = restaurant;
  delete from public.attendance_settings where restaurant_id = restaurant;
  perform pg_temp.act_as(manager);
  perform app.clock_in(null, null, null, null, cashier);
  perform pg_temp.act_as(cashier);
  perform app.clock_out('9999', null, null, null, cashier);
  perform app.clock_in(null, null, null, null, cashier);
  perform pg_temp.as_db();
  select count(*) into counted from public.attendance_entries
  where user_id = cashier and recorded_by = manager and clock_out_recorded_by = cashier;
  return next is(counted, 1::bigint, 'attendance needs no PIN and keeps who was signed in');
  perform pg_temp.act_as(cashier);
  return next is(
    pg_temp.try(format('select app.clock_in(null, null, null, null, %L)', cashier)),
    'Clock out before clocking in again', 'nobody clocks in twice'
  );
  return next is(
    pg_temp.try(format('select app.clock_in(null, null, null, null, %L)', stranger)),
    'Team member was not found', 'nor for another restaurant'
  );
  return next is(
    pg_temp.try(format('select app.clock_out(null, null, null, null, %L)', manager)),
    'That person is not clocked in', 'nobody clocks out who is not in'
  );
  perform pg_temp.act_as(manager);
  result := app.attendance_month(
    extract(year from current_date)::int, extract(month from current_date)::int, true
  );
  select value->'recordedBy' into row_data from jsonb_array_elements(result->'people')
  where value->>'userId' = cashier::text;
  return next is(
    jsonb_array_length(row_data), 1, 'the month report names the other person'
  );
  return next is((row_data->0->>'count')::int, 1, 'and how often');
  result := app.attendance_month(
    extract(year from current_date)::int, extract(month from current_date)::int
  );
  return next ok(
    jsonb_array_length(result->'people') > 0 and not exists (
      select 1 from jsonb_array_elements(result->'people') where value ? 'recordedBy'
    ),
    'an older till gets the month it knows'
  );
  perform pg_temp.as_db();
  insert into public.attendance_settings (restaurant_id, allowed_cidrs)
  values (restaurant, array['10.0.0.0/8']::cidr[]);
  perform pg_temp.act_as(cashier);
  return next isnt(
    pg_temp.try(format('select app.clock_out(null, %L, null, null, %L)', '8.8.8.8', cashier)),
    'ok', 'the network check stays'
  );
  perform pg_temp.as_db();
end;
$$;

select * from pg_temp.approval_checks();

select * from finish();

rollback;
