begin;

select no_plan();

-- Acts as a seeded staff member until the next pg_temp.as_db().
create function pg_temp.act_as(p_user uuid)
returns void
language plpgsql
as $$
begin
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

-- The error text of a settle attempt for the whole total in cash, or 'settled'.
create function pg_temp.try_settle(p_bill uuid, p_total bigint, p_reason text default null)
returns text
language plpgsql
as $$
declare
  outcome jsonb;
begin
  if p_reason is null then
    -- No reason, as a till on 0.4.0 calls it.
    outcome := app.settle_bill(
      p_bill,
      jsonb_build_array(jsonb_build_object('method', 'cash', 'amount_paise', p_total))
    );
  else
    outcome := app.settle_bill(
      p_bill,
      jsonb_build_array(jsonb_build_object('method', 'cash', 'amount_paise', p_total)),
      p_change_reason => p_reason
    );
  end if;
  return outcome->>'status';
exception
  when others then
    return sqlerrm;
end;
$$;

create function pg_temp.print_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  manager uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  stranger uuid;
  lines jsonb := jsonb_build_array(
    jsonb_build_object(
      'variant_id', '11111111-1111-4111-8111-11111111aa04',
      'addon_ids', '[]'::jsonb,
      'qty', 1
    )
  );
  placed jsonb;
  state jsonb;
  bill uuid;
  total bigint;
  raised bigint;
  outcome text;
  stored public.bills%rowtype;
  counted bigint;
begin
  update public.restaurants set approval_policy = '{}'::jsonb where id = restaurant;
  select user_id into stranger
  from public.staff
  where restaurant_id = '22222222-2222-4222-8222-222222222222' and active
    and role in ('owner', 'manager', 'cashier')
  limit 1;

  perform pg_temp.act_as(cashier);
  perform app.open_shift(
    (select id from public.terminals
     where restaurant_id = restaurant and name = 'Annamithra till'),
    0
  );

  -- An open bill, printed once and then paid.
  placed := app.place_order(null, 'takeaway', lines, null, null, '{}'::uuid[]);
  bill := (placed->>'id')::uuid;
  total := (placed->>'total_paise')::bigint;
  state := app.bill_print_state(array[bill])->'bills'->0;
  return next ok((state->>'needs_print')::boolean, 'a new bill is waiting to be printed');
  return next ok(not (state->>'needs_approval')::boolean, 'a new bill needs no reason');
  state := app.record_bill_print(bill, total, true);
  return next ok(not (state->>'needs_print')::boolean, 'a printed bill needs no second print');
  return next is((state->>'printed_total_paise')::bigint, total, 'the printed total is stored');
  perform pg_temp.as_db();
  select * into stored from public.bills where id = bill;
  return next is(stored.printed_total_paise, total, 'the bill row holds the printed total');
  return next ok(stored.printed_at is not null, 'the bill row holds when it was printed');
  return next ok(
    exists (
      select 1 from public.bill_events
      where bill_id = bill and action = 'bill_printed' and actor_id = cashier
        and (after->>'printed')::boolean and (after->>'total_paise')::bigint = total
    ),
    'the print is in the audit log with who printed it'
  );
  perform pg_temp.act_as(cashier);
  return next is(pg_temp.try_settle(bill, total), 'settled', 'an unchanged printed bill settles');

  -- A reprint of a paid bill is logged and changes nothing on the bill.
  perform app.record_bill_print(bill, total, true);
  perform pg_temp.as_db();
  return next ok(
    (select printed_at from public.bills where id = bill) = stored.printed_at,
    'a settled bill is not touched by a reprint'
  );
  select count(*) into counted from public.bill_events
  where bill_id = bill and action = 'bill_printed';
  return next is(counted, 2::bigint, 'every print is logged, reprints too');

  -- The total changes after the print.
  perform pg_temp.act_as(cashier);
  placed := app.place_order(null, 'takeaway', lines, null, null, '{}'::uuid[]);
  bill := (placed->>'id')::uuid;
  total := (placed->>'total_paise')::bigint;
  perform app.record_bill_print(bill, total, true);
  raised := (app.add_items(bill, lines)->>'total_paise')::bigint;
  state := app.bill_print_state(array[bill])->'bills'->0;
  return next ok((state->>'needs_print')::boolean, 'a changed bill must be printed again');
  return next ok((state->>'needs_approval')::boolean, 'a changed bill needs a reason');
  perform pg_temp.as_db();
  return next ok(
    exists (
      select 1 from public.bill_events
      where bill_id = bill and action = 'changed_after_print' and actor_id = cashier
        and (before->>'printed_total_paise')::bigint = total
        and (before->>'total_paise')::bigint = total
        and (after->>'total_paise')::bigint = raised
    ),
    'the change after the print is in the audit log'
  );
  perform pg_temp.act_as(cashier);
  return next is(
    pg_temp.try_settle(bill, raised, 'Guest added items'),
    'The bill changed after it was printed. Print it again.',
    'the old printed bill cannot be settled, even with a reason'
  );
  state := app.record_bill_print(bill, raised, true);
  return next ok(
    (state->>'needs_approval')::boolean and not (state->>'needs_print')::boolean,
    'printing again does not hide the change'
  );
  return next is(
    pg_temp.try_settle(bill, raised, 'ok'), 'Say why the bill changed after it was printed',
    'a reason of two letters is refused'
  );
  return next is(
    pg_temp.try_settle(bill, raised, 'Guest added items'), 'settled', 'a reason settles it'
  );
  perform pg_temp.as_db();
  return next ok(
    exists (
      select 1 from public.bill_events
      where bill_id = bill and action = 'print_change_approved' and actor_id = cashier
        and reason = 'Guest added items'
        and (after->>'settled_by')::uuid = cashier
        and (after->>'total_paise')::bigint = raised
    ),
    'the change is logged with the cashier and the reason'
  );

  -- A bill that went up and back down still shows it was changed.
  perform pg_temp.act_as(cashier);
  placed := app.place_order(null, 'takeaway', lines, null, null, '{}'::uuid[]);
  bill := (placed->>'id')::uuid;
  total := (placed->>'total_paise')::bigint;
  perform app.record_bill_print(bill, total, true);
  perform pg_temp.as_db();
  perform set_config('app.bill_write', 'on', true);
  update public.bills set total_paise = total - 100 where id = bill;
  update public.bills set total_paise = total where id = bill;
  perform set_config('app.bill_write', 'off', true);
  perform pg_temp.act_as(cashier);
  state := app.bill_print_state(array[bill])->'bills'->0;
  return next ok(
    (state->>'needs_approval')::boolean and not (state->>'needs_print')::boolean,
    'a change that was undone still needs a reason'
  );

  -- The owner's old switch counts no more. A till on 0.4.0 sends no reason.
  perform pg_temp.as_db();
  update public.restaurants
  set approval_policy = '{"edit_after_print": false}'::jsonb
  where id = restaurant;
  perform pg_temp.act_as(cashier);
  raised := (app.add_items(bill, lines)->>'total_paise')::bigint;
  return next is(
    pg_temp.try_settle(bill, raised),
    'The bill changed after it was printed. Print it again.',
    'an older till must print a changed bill again too'
  );
  perform app.record_bill_print(bill, raised, true);
  return next is(
    pg_temp.try_settle(bill, raised), 'settled',
    'an older till can still take the payment'
  );
  perform pg_temp.as_db();
  return next ok(
    exists (
      select 1 from public.bill_events
      where bill_id = bill and action = 'print_change_approved'
        and actor_id = cashier and reason = 'Old till version'
    ),
    'and the log says that it came from an older till'
  );
  update public.restaurants set approval_policy = '{}'::jsonb where id = restaurant;

  -- The printer is out of order: logged, and payment goes on.
  perform pg_temp.act_as(cashier);
  placed := app.place_order(null, 'takeaway', lines, null, null, '{}'::uuid[]);
  bill := (placed->>'id')::uuid;
  total := (placed->>'total_paise')::bigint;
  state := app.record_bill_print(bill, total, false);
  return next ok(
    not (state->>'needs_print')::boolean and (state->>'print_failed')::boolean,
    'a failed print is enough to go on'
  );
  return next is(
    state->'printed_total_paise', 'null'::jsonb,
    'a failed print stores no printed total'
  );
  perform pg_temp.as_db();
  return next ok(
    exists (
      select 1 from public.bill_events
      where bill_id = bill and action = 'bill_print_failed' and actor_id = cashier
        and not (after->>'printed')::boolean
    ),
    'the failed print is logged as printed: no'
  );
  perform pg_temp.act_as(cashier);
  return next is(pg_temp.try_settle(bill, total), 'settled', 'a failed print never blocks payment');

  -- Printed, changed, and then the printer fails.
  placed := app.place_order(null, 'takeaway', lines, null, null, '{}'::uuid[]);
  bill := (placed->>'id')::uuid;
  total := (placed->>'total_paise')::bigint;
  perform app.record_bill_print(bill, total, true);
  raised := (app.add_items(bill, lines)->>'total_paise')::bigint;
  perform app.record_bill_print(bill, raised, false);
  return next is(
    pg_temp.try_settle(bill, raised, ''), 'Say why the bill changed after it was printed',
    'a failed second print does not skip the reason'
  );
  return next is(
    pg_temp.try_settle(bill, raised, 'Printer is out of paper'), 'settled',
    'a failed second print does not block the payment'
  );

  -- The bill changed while the old total was on its way to the printer.
  placed := app.place_order(null, 'takeaway', lines, null, null, '{}'::uuid[]);
  bill := (placed->>'id')::uuid;
  total := (placed->>'total_paise')::bigint;
  perform app.add_items(bill, lines);
  state := app.record_bill_print(bill, total, true);
  return next ok(
    (state->>'needs_print')::boolean and (state->>'needs_approval')::boolean,
    'paper with an old total counts as changed after print'
  );

  -- A bill nobody tried to print settles as before (tills not updated yet).
  placed := app.place_order(null, 'takeaway', lines, null, null, '{}'::uuid[]);
  return next is(
    pg_temp.try_settle((placed->>'id')::uuid, (placed->>'total_paise')::bigint),
    'settled',
    'a bill that was never printed settles as before'
  );

  -- One order, one bill for each counter: the total is added up here.
  state := app.bill_print_state(array[bill, (placed->>'id')::uuid]);
  return next is(
    (state->>'total_paise')::bigint,
    (select sum(total_paise)::bigint from public.bills
     where id in (bill, (placed->>'id')::uuid)),
    'the total of several bills comes from the server'
  );
  return next is(
    array[state->'bills'->0->>'id', state->'bills'->1->>'id'],
    array[bill::text, placed->>'id'],
    'the bills keep the order they were asked in'
  );
  begin
    perform app.bill_print_state('{}'::uuid[]);
    outcome := 'allowed';
  exception when others then
    outcome := sqlerrm;
  end;
  return next is(outcome, 'Bill was not found', 'an empty list is refused');

  -- Nobody outside the restaurant, and no direct writes.
  bill := (placed->>'id')::uuid;
  if stranger is not null then
    perform pg_temp.as_db();
    perform pg_temp.act_as(stranger);
    begin
      perform app.record_bill_print(bill, 100, true);
      outcome := 'allowed';
    exception when others then
      outcome := sqlerrm;
    end;
    return next is(outcome, 'Bill was not found', 'another restaurant cannot record a print');
  end if;
  perform pg_temp.as_db();
  return next ok(
    not has_function_privilege('anonymous', 'app.record_bill_print(uuid, bigint, boolean)', 'execute')
      and not has_function_privilege('anonymous', 'app.bill_print_state(uuid[])', 'execute')
      and not has_function_privilege('anonymous', 'app.settle_bill(uuid, jsonb, text, text, integer)', 'execute'),
    'guests cannot record prints or settle'
  );
  return next is(
    (select count(*) from pg_proc where proname = 'settle_bill'), 1::bigint,
    'there is one settle_bill'
  );
end;
$$;

select * from pg_temp.print_checks();

select * from finish();

rollback;
