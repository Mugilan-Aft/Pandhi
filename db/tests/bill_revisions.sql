-- Bill revisions: a printed, unpaid bill revised many times under the same
-- number (docs/bill-revisions.md).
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

create function pg_temp.line(p_variant uuid, p_qty integer)
returns jsonb
language sql
as $$
  select jsonb_build_object('variant_id', p_variant, 'addon_ids', '[]'::jsonb, 'qty', p_qty);
$$;

-- What the tickets of one kind say: "dish xqty", in name order.
create function pg_temp.ticket_text(p_bill uuid, p_kind text)
returns text
language sql
as $$
  select coalesce(string_agg(
    format('%s x%s', coalesce(line.item_name, item.item_name), item.qty),
    ', ' order by coalesce(line.item_name, item.item_name)
  ), '')
  from public.kots as kot
  join public.kot_items as item on item.kot_id = kot.id
  left join public.bill_lines as line on line.id = item.bill_line_id
  where kot.bill_id = p_bill and kot.kind = p_kind and kot.printed_at is null;
$$;

create function pg_temp.items(p_bill uuid)
returns text
language sql
as $$
  select string_agg(format('%s x%s', item_name, qty), ', ' order by item_name)
  from public.bill_lines where bill_id = p_bill and kind = 'item';
$$;

-- Revises as the signed-in person; returns the answer.
create function pg_temp.revise(
  p_bill uuid,
  p_expected integer,
  p_lines jsonb,
  p_reason text default 'Guest changed the order'
)
returns jsonb
language sql
as $$
  select app.revise_open_bill(
    p_bill, p_expected, p_lines, '{}'::uuid[], null, null,
    'customer_changed_mind', p_reason
  );
$$;

create function pg_temp.revision_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  manager uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  dosa uuid := '11111111-1111-4111-8111-11111111aa04';
  soda uuid := '11111111-1111-4111-8111-11111111aa13';
  espresso uuid := '11111111-1111-4111-8111-11111111d0c9';
  stranger uuid;
  till uuid;
  placed jsonb;
  answer jsonb;
  bill uuid;
  first_no text;
  first_total bigint;
  outcome text;
  request uuid;
  counted bigint;
begin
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

  -- ---------------------------------- several revisions, one number
  placed := app.place_order(
    null, 'takeaway',
    jsonb_build_array(pg_temp.line(dosa, 2), pg_temp.line(soda, 1)),
    null, till, '{}'::uuid[]
  );
  bill := (placed->>'id')::uuid;
  first_no := placed->>'bill_no';
  first_total := (placed->>'total_paise')::bigint;
  perform app.record_bill_print(bill, first_total, true);
  perform pg_temp.as_db();
  update public.kots set printed_at = now() where bill_id = bill;

  -- A cashier adds: saved at once, even after the print.
  perform pg_temp.act_as(cashier);
  answer := pg_temp.revise(
    bill, 1,
    jsonb_build_array(pg_temp.line(dosa, 3), pg_temp.line(soda, 1), pg_temp.line(espresso, 1))
  );
  perform pg_temp.as_db();
  return next is(answer->>'status', 'revised', 'cashier: adding after a print is saved at once');
  return next is(
    (select bill_no from public.bills where id = bill), first_no,
    'the bill number stays'
  );
  return next is(
    (select revision_no from public.bills where id = bill), 2,
    'the bill is at revision 2'
  );
  return next is(
    pg_temp.items(bill), 'Espresso x1, Lime soda x1, Masala dosa x3',
    'the bill has the revised items'
  );
  return next ok(
    (select total_paise > first_total from public.bills where id = bill),
    'the total is priced in Postgres, and higher'
  );
  return next is(
    (select status::text from public.bills where id = bill), 'open',
    'the bill stays open'
  );
  return next is(
    (select count(*) from public.bill_revisions where bill_id = bill), 2::bigint,
    'the original and the revision are kept'
  );
  return next is(
    (select total_paise from public.bill_revisions where bill_id = bill and revision_no = 1),
    first_total,
    'revision 1 is the bill as first printed'
  );
  return next is(
    (select jsonb_array_length(snapshot->'lines') from public.bill_revisions
     where bill_id = bill and revision_no = 2),
    3,
    'each revision keeps its lines'
  );
  return next is(
    (select changed_after_print from public.bills where id = bill), false,
    'the revision is the record: no second reason at payment'
  );

  -- The kitchen gets the difference, marked with the revision.
  return next is(
    pg_temp.ticket_text(bill, 'added'), 'Espresso x1, Masala dosa x1',
    'kitchen: one more dosa and the new espresso'
  );
  return next is(pg_temp.ticket_text(bill, 'cancel'), '', 'kitchen: nothing cancelled');
  return next is(pg_temp.ticket_text(bill, 'order'), '', 'kitchen: no full ticket again');
  return next is(
    (select min(revision_no) from public.kots where bill_id = bill and kind = 'added'),
    2,
    'the ticket says Rev 2'
  );

  -- A cashier lowers: waits for a manager, the bill is untouched.
  perform pg_temp.as_db();
  update public.kots set printed_at = now() where bill_id = bill;
  perform pg_temp.act_as(cashier);
  answer := pg_temp.revise(
    bill, 2, jsonb_build_array(pg_temp.line(dosa, 3), pg_temp.line(espresso, 1)),
    'Soda was not wanted'
  );
  perform pg_temp.as_db();
  return next is(answer->>'status', 'pending', 'cashier: lowering after a print waits');
  request := (answer->>'request_id')::uuid;
  return next is(
    (select revision_no from public.bills where id = bill), 2,
    'nothing changes until approved'
  );
  return next ok(
    exists (select 1 from public.notifications where action = 'edit_requested'
      and body like first_no || ' Rev 3:%'),
    'the managers are told, with both totals'
  );
  perform pg_temp.act_as(manager);
  answer := app.approve_bill_action(request, '');
  perform pg_temp.as_db();
  return next is(answer->>'status', 'revised', 'the manager approves it');
  return next is(
    pg_temp.items(bill), 'Espresso x1, Masala dosa x3',
    'the soda is gone'
  );
  return next ok(
    (select edited_by = cashier and approved_by = manager and request_id = request
     from public.bill_revisions where bill_id = bill and revision_no = 3),
    'the revision names the cashier and the approving manager'
  );
  return next is(
    pg_temp.ticket_text(bill, 'cancel'), 'Lime soda x1',
    'kitchen: the soda is cancelled'
  );
  return next ok(
    (select (after->'changes') @> '[{"item": "Lime soda", "from": 1, "to": 0}]'::jsonb
     from public.bill_events where bill_id = bill and action = 'revised'
       and (after->>'revision_no')::integer = 3),
    'the log has the item changes'
  );

  -- Another device saw revision 2: refused.
  perform pg_temp.act_as(manager);
  outcome := pg_temp.try(format(
    'select pg_temp.revise(%L, 2, %L::jsonb)', bill,
    jsonb_build_array(pg_temp.line(dosa, 1))
  ));
  return next is(
    outcome, 'This bill was changed on another device, reload it',
    'a stale revision is refused'
  );

  -- A payment against a stale revision is refused; the current one works.
  perform pg_temp.act_as(cashier);
  outcome := pg_temp.try(format(
    'select app.settle_bill(%L, %L::jsonb, p_expected_revision => 2)', bill,
    jsonb_build_array(jsonb_build_object(
      'method', 'cash',
      'amount_paise', (select total_paise from public.bills where id = bill)
    ))
  ));
  return next is(
    outcome, 'The bill was edited, review the new total',
    'settling a stale revision is refused'
  );
  perform app.record_bill_print(bill, (select total_paise from public.bills where id = bill), true);
  outcome := pg_temp.try(format(
    'select app.settle_bill(%L, %L::jsonb, p_expected_revision => 3)', bill,
    jsonb_build_array(jsonb_build_object(
      'method', 'cash',
      'amount_paise', (select total_paise from public.bills where id = bill)
    ))
  ));
  return next is(outcome, 'ok', 'settling the current revision works');
  outcome := pg_temp.try(format(
    'select pg_temp.revise(%L, 3, %L::jsonb)', bill,
    jsonb_build_array(pg_temp.line(dosa, 1))
  ));
  return next is(outcome, 'Only an open bill can be revised', 'a paid bill cannot be revised');
  perform pg_temp.as_db();
  return next is(
    (select count(*) from public.bill_revisions where bill_id = bill), 3::bigint,
    'and no revision is added'
  );

  -- Any payment blocks a revision.
  perform pg_temp.act_as(cashier);
  placed := app.place_order(
    null, 'takeaway', jsonb_build_array(pg_temp.line(dosa, 1)), null, till, '{}'::uuid[]
  );
  perform pg_temp.as_db();
  perform set_config('app.bill_write', 'on', true);
  insert into public.payments (restaurant_id, bill_id, amount_paise, method, status, source, channel_id)
  values (restaurant, (placed->>'id')::uuid, 100, 'upi', 'pending', 'cashier',
    '11111111-1111-4111-8111-11111111c0a1');
  perform set_config('app.bill_write', '', true);
  perform pg_temp.act_as(manager);
  outcome := pg_temp.try(format(
    'select pg_temp.revise(%L, 1, %L::jsonb)', placed->>'id',
    jsonb_build_array(pg_temp.line(soda, 1))
  ));
  return next is(
    outcome, 'This bill already has a payment, so it cannot be revised',
    'a bill with a payment cannot be revised'
  );

  -- Older tills settle without a revision: still allowed.
  perform pg_temp.act_as(cashier);
  placed := app.place_order(
    null, 'takeaway', jsonb_build_array(pg_temp.line(soda, 1)), null, till, '{}'::uuid[]
  );
  outcome := pg_temp.try(format(
    'select app.settle_bill(%L, %L::jsonb)', placed->>'id',
    jsonb_build_array(jsonb_build_object('method', 'cash', 'amount_paise', placed->'total_paise'))
  ));
  return next is(outcome, 'ok', 'a payment from an older till still works');

  -- ---------------------------------- the owner's "every revision" switch
  perform pg_temp.as_db();
  update public.restaurants set revise_needs_approval = true where id = restaurant;
  perform pg_temp.act_as(cashier);
  placed := app.place_order(
    null, 'takeaway', jsonb_build_array(pg_temp.line(dosa, 1)), null, till, '{}'::uuid[]
  );
  answer := pg_temp.revise((placed->>'id')::uuid, 1, jsonb_build_array(pg_temp.line(dosa, 2)));
  return next is(answer->>'status', 'revised', 'before the first print a cashier is free');
  perform app.record_bill_print(
    (placed->>'id')::uuid,
    (select total_paise from public.bills where id = (placed->>'id')::uuid),
    true
  );
  answer := pg_temp.revise((placed->>'id')::uuid, 2, jsonb_build_array(pg_temp.line(dosa, 3)));
  return next is(answer->>'status', 'pending', 'with the switch on, even adding waits');
  perform pg_temp.as_db();
  update public.restaurants set revise_needs_approval = false where id = restaurant;

  -- ---------------------------------- stock at KOT: the difference, once
  update public.restaurants set stock_deduct_on = 'kot' where id = restaurant;
  perform pg_temp.act_as(manager);
  placed := app.place_order(
    null, 'takeaway', jsonb_build_array(pg_temp.line(espresso, 2)), null, till, '{}'::uuid[]
  );
  bill := (placed->>'id')::uuid;
  perform pg_temp.as_db();
  first_total := (
    select -sum(movement.qty) from public.stock_movements as movement
    join public.bill_lines as line on line.id = movement.bill_line_id
    where line.bill_id = bill
  );
  return next ok(first_total > 0, 'stock at KOT: the order moved stock');
  perform pg_temp.act_as(manager);
  answer := pg_temp.revise(bill, 1, jsonb_build_array(pg_temp.line(espresso, 1)));
  perform pg_temp.as_db();
  return next is(
    (select -sum(movement.qty) from public.stock_movements as movement
     where movement.bill_id = bill
        or movement.bill_line_id in (select id from public.bill_lines where bill_id = bill)),
    first_total::numeric / 2,
    'one espresso fewer: half the stock'
  );
  perform pg_temp.act_as(manager);
  answer := pg_temp.revise(bill, 2, jsonb_build_array(pg_temp.line(espresso, 3)));
  perform pg_temp.as_db();
  return next is(
    (select -sum(movement.qty) from public.stock_movements as movement
     where movement.bill_id = bill
        or movement.bill_line_id in (select id from public.bill_lines where bill_id = bill)),
    first_total::numeric / 2 * 3,
    'three espressos: three portions, not more'
  );
  perform pg_temp.act_as(manager);
  answer := app.void_bill(bill, 'wrong_item', 'Test', '');
  perform pg_temp.as_db();
  return next is(
    (select coalesce(sum(movement.qty), 0) from public.stock_movements as movement
     where movement.bill_id = bill
        or movement.bill_line_id in (select id from public.bill_lines where bill_id = bill)),
    0::numeric,
    'a void gives all of it back'
  );
  update public.restaurants set stock_deduct_on = 'settle' where id = restaurant;

  -- ---------------------------------- the history cannot change
  outcome := pg_temp.try(
    'update public.bill_revisions set total_paise = 1'
  );
  return next is(outcome, 'Bill revisions cannot be changed or deleted', 'no update');
  outcome := pg_temp.try('delete from public.bill_revisions');
  return next is(outcome, 'Bill revisions cannot be changed or deleted', 'no delete');
  perform pg_temp.act_as(manager);
  outcome := pg_temp.try('insert into public.bill_revisions (restaurant_id, bill_id, revision_no, snapshot, total_paise) values (''11111111-1111-4111-8111-111111111111'', gen_random_uuid(), 9, ''{}'', 0)');
  return next ok(outcome <> 'ok', 'staff cannot write revisions directly');

  -- ---------------------------------- another restaurant
  perform pg_temp.act_as(stranger);
  select count(*) into counted from public.bill_revisions where restaurant_id = restaurant;
  return next is(counted, 0::bigint, 'another restaurant sees none of these revisions');
  outcome := pg_temp.try(format(
    'select pg_temp.revise(%L, 1, %L::jsonb)', bill,
    jsonb_build_array(pg_temp.line(dosa, 1))
  ));
  return next is(outcome, 'Bill was not found', 'another restaurant cannot revise');

  -- ---------------------------------- the report
  perform pg_temp.act_as(manager);
  answer := app.revised_bills_report(current_date - 1, current_date + 1);
  perform pg_temp.as_db();
  return next ok(
    exists (
      select 1 from jsonb_array_elements(answer->'rows') as listed
      where listed->>'billNo' = first_no and (listed->>'revisions')::integer = 2
    ),
    'Revised bills lists the bill with its two revisions'
  );
  return next is(
    (answer->>'flagAfter')::integer, 3,
    'bills above 3 revisions are flagged'
  );
end;
$$;

select * from pg_temp.revision_checks();

select * from finish();

rollback;
