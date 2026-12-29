-- Edit bill items before payment: void and reissue in one transaction, with
-- only what changed sent to the kitchen (docs/bill-edit-before-payment.md).
begin;

select no_plan();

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

-- An order line for app.place_order and app.edit_open_bill.
create function pg_temp.line(p_variant uuid, p_qty integer)
returns jsonb
language sql
as $$
  select jsonb_build_object('variant_id', p_variant, 'addon_ids', '[]'::jsonb, 'qty', p_qty);
$$;

-- What a ticket says: "dish xqty" for each item, in order.
create function pg_temp.ticket_text(p_bill uuid, p_kind text)
returns text
language sql
as $$
  select coalesce(string_agg(
    format('%s x%s', line.item_name, coalesce(item.qty, line.qty)),
    ', ' order by line.item_name
  ), '')
  from public.kots as kot
  join public.kot_items as item on item.kot_id = kot.id
  join public.bill_lines as line on line.id = item.bill_line_id
  where kot.bill_id = p_bill and kot.kind = p_kind;
$$;

create function pg_temp.edit_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  owner_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  manager uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  dosa uuid := '11111111-1111-4111-8111-11111111aa04';
  soda uuid := '11111111-1111-4111-8111-11111111aa13';
  espresso uuid := '11111111-1111-4111-8111-11111111d0c9';
  stranger uuid;
  placed jsonb;
  edited jsonb;
  again jsonb;
  asked jsonb;
  approved jsonb;
  old_bill uuid;
  old_no text;
  fresh uuid;
  request uuid;
  outcome text;
  counted bigint;
  event jsonb;
begin
  select user_id into stranger
  from public.staff
  where restaurant_id = '22222222-2222-4222-8222-222222222222'
    and active and role in ('owner', 'manager')
  limit 1;

  -- ------------------------------------------------ an open printed bill
  perform pg_temp.act_as(manager);
  placed := app.place_order(
    null, 'takeaway',
    jsonb_build_array(pg_temp.line(dosa, 2), pg_temp.line(soda, 1)),
    null, null, '{}'::uuid[]
  );
  old_bill := (placed->>'id')::uuid;
  old_no := placed->>'bill_no';
  perform app.record_bill_print(old_bill, (placed->>'total_paise')::bigint, true);
  -- The kitchen printed the order.
  perform pg_temp.as_db();
  update public.kots set printed_at = now() where bill_id = old_bill;

  perform pg_temp.act_as(manager);
  edited := app.edit_open_bill(
    old_bill,
    jsonb_build_array(pg_temp.line(dosa, 3), pg_temp.line(espresso, 1)),
    '{}'::uuid[], array['', '']::text[], null,
    'wrong_item', 'Guest wanted one more dosa, no soda'
  );
  fresh := (edited->>'id')::uuid;
  perform pg_temp.as_db();

  return next is(
    (select status::text from public.bills where id = old_bill),
    'void',
    'the printed bill is voided'
  );
  return next is(
    (select bill_no from public.bills where id = old_bill),
    old_no,
    'the voided number stays in the series'
  );
  return next ok(
    edited->>'bill_no' <> old_no,
    'the new bill has a new number'
  );
  return next is(
    (select replaces_bill_id from public.bills where id = fresh),
    old_bill,
    'the new bill points at the old one'
  );
  return next is(
    (select status::text from public.bills where id = fresh),
    'open',
    'the new bill is open, waiting for its print and payment'
  );
  return next is(
    (select printed_at from public.bills where id = fresh),
    null,
    'the new bill must be printed before payment'
  );
  return next is(
    (select string_agg(format('%s x%s', item_name, qty), ', ' order by item_name)
     from public.bill_lines where bill_id = fresh and kind = 'item'),
    'Espresso x1, Masala dosa x3',
    'the new bill has the corrected items'
  );
  return next ok(
    (select total_paise = (edited->>'total_paise')::bigint
       and total_paise > 0
       and total_paise <> (placed->>'total_paise')::bigint
     from public.bills where id = fresh),
    'the total is priced in Postgres'
  );

  -- The kitchen gets only what changed.
  return next is(
    pg_temp.ticket_text(fresh, 'added'),
    'Espresso x1, Masala dosa x1',
    'added: one more dosa and the new espresso'
  );
  return next is(
    pg_temp.ticket_text(fresh, 'cancel'),
    'Lime soda x1',
    'cancelled: the soda'
  );
  return next is(
    pg_temp.ticket_text(fresh, 'order'),
    '',
    'no full ticket is sent again'
  );

  -- Who, when, why, both numbers and both totals.
  select after into event
  from public.bill_events
  where bill_id = old_bill and action = 'voided';
  return next ok(
    event->>'linked_bill_no' = edited->>'bill_no'
      and (event->>'new_total_paise')::bigint = (edited->>'total_paise')::bigint
      and (event->>'total_paise')::bigint = (placed->>'total_paise')::bigint
      and event->>'reason_code' = 'wrong_item'
      and (event->>'edited_before_payment')::boolean,
    'the void is logged with both bills and both totals'
  );
  return next is(
    (select actor_id from public.bill_events where bill_id = old_bill and action = 'voided'),
    manager,
    'the void is logged with who did it'
  );
  return next is(
    (select reason from public.bill_events where bill_id = old_bill and action = 'voided'),
    'Guest wanted one more dosa, no soda',
    'the void is logged with the reason'
  );
  return next ok(
    exists (select 1 from public.bill_events where bill_id = old_bill and action = 'reissued'),
    'the reissue is logged on the old bill'
  );

  -- ------------------------------------------ editing the same bill twice
  perform pg_temp.as_db();
  update public.kots set printed_at = now() where bill_id = fresh;
  perform pg_temp.act_as(owner_id);
  again := app.edit_open_bill(
    fresh,
    jsonb_build_array(pg_temp.line(dosa, 1), pg_temp.line(espresso, 1)),
    '{}'::uuid[], null, null,
    'customer_changed_mind', 'Two dosas fewer'
  );
  perform pg_temp.as_db();
  return next is(
    pg_temp.ticket_text((again->>'id')::uuid, 'cancel'),
    'Masala dosa x2',
    'a second edit counts what the kitchen got from both bills'
  );
  return next is(
    pg_temp.ticket_text((again->>'id')::uuid, 'added'),
    '',
    'nothing new for the kitchen'
  );

  -- A ticket the kitchen never printed is not counted as made.
  perform pg_temp.act_as(manager);
  placed := app.place_order(
    null, 'takeaway', jsonb_build_array(pg_temp.line(dosa, 2)), null, null, '{}'::uuid[]
  );
  edited := app.edit_open_bill(
    (placed->>'id')::uuid,
    jsonb_build_array(pg_temp.line(dosa, 3)),
    '{}'::uuid[], null, null, 'wrong_item', 'One more'
  );
  perform pg_temp.as_db();
  return next is(
    pg_temp.ticket_text((edited->>'id')::uuid, 'added'),
    'Masala dosa x3',
    'not printed yet: the whole order goes to the kitchen'
  );

  -- ------------------------------------------------------------ refusals
  perform pg_temp.act_as(cashier);
  placed := app.place_order(
    null, 'takeaway', jsonb_build_array(pg_temp.line(dosa, 1)), null, null, '{}'::uuid[]
  );
  outcome := pg_temp.try(format(
    'select app.edit_open_bill(%L, %L::jsonb, null, null, null, %L, %L)',
    placed->>'id', jsonb_build_array(pg_temp.line(soda, 1)), 'wrong_item', 'Wrong drink'
  ));
  return next is(outcome, 'A cashier asks a manager to edit a bill', 'cashier: refused');

  -- A UPI payment waiting for confirmation, as the till leaves it.
  perform pg_temp.as_db();
  perform set_config('app.bill_write', 'on', true);
  insert into public.payments (restaurant_id, bill_id, amount_paise, method, status, source, channel_id)
  values (restaurant, (placed->>'id')::uuid, 100, 'upi', 'pending', 'cashier', '11111111-1111-4111-8111-11111111c0a1');
  perform set_config('app.bill_write', '', true);
  perform pg_temp.act_as(manager);
  outcome := pg_temp.try(format(
    'select app.edit_open_bill(%L, %L::jsonb, null, null, null, %L, %L)',
    placed->>'id', jsonb_build_array(pg_temp.line(soda, 1)), 'wrong_item', 'Wrong drink'
  ));
  return next is(
    outcome,
    'This bill already has a payment, so it cannot be edited',
    'a bill with any payment cannot be edited'
  );
  perform pg_temp.as_db();
  return next is(
    (select status::text from public.bills where id = (placed->>'id')::uuid),
    'open',
    'and it is left as it was'
  );

  perform pg_temp.act_as(manager);
  outcome := pg_temp.try(format(
    'select app.edit_open_bill(%L, %L::jsonb, null, null, null, %L, %L)',
    old_bill, jsonb_build_array(pg_temp.line(soda, 1)), 'wrong_item', 'Again'
  ));
  return next is(
    outcome,
    'Only an open bill can be edited before payment',
    'a voided bill cannot be edited'
  );
  outcome := pg_temp.try(format(
    'select app.edit_open_bill(%L, %L::jsonb, null, null, null, %L, %L)',
    fresh, '[]', 'wrong_item', 'Nothing'
  ));
  return next is(outcome, 'Add at least one item', 'an empty bill is refused');
  outcome := pg_temp.try(format(
    'select app.edit_open_bill(%L, %L::jsonb, null, null, null, %L, %L)',
    fresh, jsonb_build_array(pg_temp.line(soda, 1)), 'wrong_item', ''
  ));
  return next is(outcome, 'A reason is required', 'a reason is required');

  -- Another restaurant cannot see the bill, let alone edit it.
  perform pg_temp.act_as(manager);
  placed := app.place_order(
    null, 'takeaway', jsonb_build_array(pg_temp.line(dosa, 1)), null, null, '{}'::uuid[]
  );
  perform pg_temp.act_as(stranger);
  outcome := pg_temp.try(format(
    'select app.edit_open_bill(%L, %L::jsonb, null, null, null, %L, %L)',
    placed->>'id', jsonb_build_array(pg_temp.line(soda, 1)), 'wrong_item', 'Not mine'
  ));
  return next is(outcome, 'Bill was not found', 'another restaurant: not found');
  outcome := pg_temp.try(format(
    'select app.request_bill_action(%L, %L, %L, %L, %L::jsonb)',
    placed->>'id', 'edit', 'wrong_item', 'Not mine',
    jsonb_build_object('lines', jsonb_build_array(pg_temp.line(soda, 1)))
  ));
  return next is(outcome, 'Bill was not found', 'another restaurant: no request either');
  perform pg_temp.as_db();
  return next is(
    (select status::text from public.bills where id = (placed->>'id')::uuid),
    'open',
    'the bill is untouched'
  );

  -- ------------------------------------------ a cashier asks, a manager approves
  perform pg_temp.act_as(cashier);
  asked := app.request_bill_action(
    (placed->>'id')::uuid, 'edit', 'wrong_item', 'Soda, not dosa',
    jsonb_build_object(
      'lines', jsonb_build_array(pg_temp.line(soda, 2)),
      'discount_ids', '[]'::jsonb,
      'notes', jsonb_build_array('No ice'),
      'order_note', 'Quick'
    )
  );
  request := (asked->>'id')::uuid;
  perform pg_temp.as_db();
  return next is(
    (select status::text from public.bills where id = (placed->>'id')::uuid),
    'open',
    'the request alone changes nothing'
  );
  perform pg_temp.act_as(manager);
  approved := app.approve_bill_action(request, '');
  perform pg_temp.as_db();
  return next is(
    (select string_agg(format('%s x%s %s', item_name, qty, note), ', ')
     from public.bill_lines
     where bill_id = (approved->>'id')::uuid and kind = 'item'),
    'Lime soda x2 No ice',
    'the approval issues the bill the cashier asked for'
  );
  return next is(
    (select status from public.bill_action_requests where id = request),
    'approved',
    'the request is marked approved'
  );
  return next is(
    (select created_by from public.bills where id = (approved->>'id')::uuid),
    manager,
    'issued by the manager who approved it'
  );

  -- Older tills still send four arguments.
  perform pg_temp.act_as(cashier);
  outcome := pg_temp.try(format(
    'select app.request_bill_action(%L, %L, %L, %L)',
    approved->>'id', 'edit', 'wrong_item', 'Old till'
  ));
  return next is(outcome, 'ok', 'a request without a proposed order still works');

  -- --------------------------------------------- stock moves exactly once
  perform pg_temp.as_db();
  update public.restaurants set stock_deduct_on = 'kot' where id = restaurant;
  perform pg_temp.act_as(manager);
  placed := app.place_order(
    null, 'takeaway', jsonb_build_array(pg_temp.line(espresso, 2)), null, null, '{}'::uuid[]
  );
  edited := app.edit_open_bill(
    (placed->>'id')::uuid,
    jsonb_build_array(pg_temp.line(espresso, 1)),
    '{}'::uuid[], null, null, 'customer_changed_mind', 'One espresso only'
  );
  perform pg_temp.as_db();
  select count(*) into counted
  from public.stock_movements as movement
  join public.bill_lines as line on line.id = movement.bill_line_id
  where line.bill_id = (placed->>'id')::uuid;
  return next ok(counted > 0, 'the first order moved stock');
  return next is(
    (select sum(movement.qty)
     from public.stock_movements as movement
     join public.bill_lines as line on line.id = movement.bill_line_id
     where line.bill_id = (placed->>'id')::uuid),
    0::numeric,
    'the void gave it all back'
  );
  return next is(
    (select sum(movement.qty)
     from public.stock_movements as movement
     join public.bill_lines as line on line.id = movement.bill_line_id
     where line.bill_id = (edited->>'id')::uuid)
    * 2,
    (select -sum(movement.qty)
     from public.stock_movements as movement
     join public.bill_lines as line on line.id = movement.bill_line_id
     where line.bill_id = (placed->>'id')::uuid and movement.movement_type = 'void'),
    'the new bill takes one espresso: half of the two given back'
  );

  -- -------------------------- a settled bill's edit sends nothing to the kitchen
  perform pg_temp.act_as(manager);
  placed := app.place_order(
    null, 'takeaway', jsonb_build_array(pg_temp.line(dosa, 1)), null, null, '{}'::uuid[]
  );
  perform pg_temp.as_db();
  update public.restaurants set stock_deduct_on = 'settle' where id = restaurant;
  perform pg_temp.act_as(manager);
  approved := app.reissue_bill((placed->>'id')::uuid, 'wrong_item', 'Copy it', '');
  perform pg_temp.as_db();
  return next is(
    (select count(*) from public.kots where bill_id = (approved->>'linked_bill_id')::uuid),
    0::bigint,
    'a reissued copy makes no kitchen tickets'
  );
end;
$$;

select * from pg_temp.edit_checks();

select * from finish();

rollback;
