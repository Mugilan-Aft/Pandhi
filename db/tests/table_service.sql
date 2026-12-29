begin;

select no_plan();

create function pg_temp.table_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  owner uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  manager uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  kitchen uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4';
  captain uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa5';
  inventory uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa6';
  variant uuid := '11111111-1111-4111-8111-11111111aa04';
  table_h1 uuid;
  table_h2 uuid;
  table_h3 uuid;
  empty_bill jsonb;
  token_h2 text;
  total_due bigint;
  opened jsonb;
  continued jsonb;
  request_response jsonb;
  left_bill jsonb;
  right_bill jsonb;
  split_bill jsonb;
  line_id uuid;
  extra_line uuid;
  token text;
  table_state public.table_status;
  stored_price bigint;
  affected bigint;
  line jsonb := jsonb_build_array(
    jsonb_build_object(
      'variant_id', '11111111-1111-4111-8111-11111111aa04',
      'addon_ids', '[]'::jsonb,
      'qty', 1,
      'unit_price', 1,
      'total', 1
    )
  );
begin
  select id into table_h1 from public.dining_tables where qr_token = 'harbour-table-1';
  select id into table_h2 from public.dining_tables where qr_token = 'harbour-table-2';
  select id into table_h3 from public.dining_tables where qr_token = 'harbour-table-3';

  perform set_config('request.jwt.claims', '{"role":"anonymous"}', true);
  perform set_config('request.jwt.claim.sub', '', true);
  execute 'set local role anonymous';
  begin
    perform app.request_bill('not-a-real-token');
    return next ok(false, 'an unknown token requested a bill');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'a request without a valid token is rejected');
  end;
  begin
    perform app.table_for_token('harbour-table-1-retired');
    return next ok(false, 'an unknown token was accepted');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'an unknown token is rejected');
  end;
  execute 'reset role';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  token := app.rotate_table_qr(table_h1);
  execute 'reset role';
  return next ok(token <> 'harbour-table-1', 'rotation replaces the token');

  execute 'set local role anonymous';
  begin
    perform app.table_for_token('harbour-table-1');
    return next ok(false, 'the rotated token still worked');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'rotating a token invalidates the old QR');
  end;
  return next is(
    app.table_for_token(token)->>'name',
    'H1',
    'the new token resolves the same table'
  );
  execute 'reset role';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  update public.dining_tables set qr_token = 'cashier-wrote-this' where id = table_h1;
  get diagnostics affected = row_count;
  execute 'reset role';
  return next is(affected, 0::bigint, 'a cashier cannot replace a table token directly');
  return next is(
    (select qr_token from public.dining_tables where id = table_h1),
    token,
    'the rotated token is unchanged after a direct write'
  );

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', kitchen, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', kitchen::text, true);
  execute 'set local role authenticated';
  begin
    perform app.open_table(table_h1);
    return next ok(false, 'kitchen opened a table');
  exception
    when others then
      return next is(sqlstate, '42501', 'kitchen cannot open a table');
  end;
  execute 'reset role';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  opened := app.open_table(table_h1);
  continued := app.open_table(table_h1);
  execute 'reset role';
  select dining_tables.status into table_state from public.dining_tables where id = table_h1;
  return next is(table_state::text, 'occupied', 'opening a table marks it occupied');
  return next is((continued->>'id'), opened->>'id', 'tapping an open table continues its bill');

  execute 'set local role anonymous';
  perform app.request_bill(token);
  execute 'reset role';
  select dining_tables.status into table_state from public.dining_tables where id = table_h1;
  return next is(table_state::text, 'bill_requested', 'a valid token can request the bill');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', owner, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', owner::text, true);
  execute 'set local role authenticated';
  perform app.void_bill((opened->>'id')::uuid, 'other', 'Test clear', null);
  execute 'reset role';
  select dining_tables.status into table_state from public.dining_tables where id = table_h1;
  return next is(table_state::text, 'free', 'voiding the bill frees the table');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  perform app.reserve_table(table_h1, 'Priya', '9876543210', 4, pg_catalog.now() + interval '1 hour');
  execute 'reset role';
  select dining_tables.status into table_state from public.dining_tables where id = table_h1;
  return next is(table_state::text, 'reserved', 'a reservation marks the table reserved');

  update public.reservations
  set reserved_for = pg_catalog.now() - interval '30 minutes',
      grace_minutes = 15
  where table_id = table_h1
    and status = 'active';
  perform app.expire_stale_reservations(
    (select restaurant_id from public.dining_tables where id = table_h1)
  );
  select dining_tables.status into table_state from public.dining_tables where id = table_h1;
  return next is(table_state::text, 'free', 'expired reservation auto-releases after grace period');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  perform app.reserve_table(table_h1, 'Window', '9876543211', 2, pg_catalog.now() + interval '1 hour');
  left_bill := app.place_order(table_h2, 'dine_in', line, null, null, '{}'::uuid[]);
  right_bill := app.place_order(table_h3, 'dine_in', line, null, null, '{}'::uuid[]);
  perform app.merge_tables((left_bill->>'id')::uuid, (right_bill->>'id')::uuid);
  execute 'reset role';

  select unit_price_paise into stored_price
  from public.bill_lines
  where bill_id = (left_bill->>'id')::uuid
    and kind = 'item'
  order by sort_order
  limit 1;
  return next is(stored_price, 12000::bigint, 'merging tables keeps the snapshotted price');
  select dining_tables.status into table_state from public.dining_tables where id = table_h3;
  return next is(table_state::text, 'free', 'the merged table is free');
  return next is(
    (select count(*) from public.bill_lines where bill_id = (left_bill->>'id')::uuid and kind = 'item'),
    2::bigint,
    'both items sit on the remaining bill'
  );

  select id into line_id
  from public.bill_lines
  where bill_id = (left_bill->>'id')::uuid
    and kind = 'item'
  order by sort_order
  limit 1;
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  split_bill := app.split_bill((left_bill->>'id')::uuid, array[line_id], table_h3);
  perform app.add_items(
    (left_bill->>'id')::uuid,
    jsonb_build_array(jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 1, 'unit_price', 1))
  );
  select id into extra_line
  from public.bill_lines
  where bill_id = (left_bill->>'id')::uuid
    and kind = 'item'
  order by sort_order desc
  limit 1;
  perform app.transfer_lines(
    (left_bill->>'id')::uuid,
    (split_bill->>'id')::uuid,
    array[extra_line]
  );
  execute 'reset role';

  return next is(
    (
      select count(*)
      from public.bill_lines
      where kind = 'item'
        and unit_price_paise <> 12000
        and bill_id in ((left_bill->>'id')::uuid, (split_bill->>'id')::uuid)
    ),
    0::bigint,
    'split and transfer ignore a tampered price'
  );
  select dining_tables.status into table_state from public.dining_tables where id = table_h1;
  return next is(table_state::text, 'reserved', 'the reserved table stays reserved while other bills move');

  -- Inactive table cannot be deactivated with an open bill, can be deactivated once cleared.
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', manager, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', manager::text, true);
  execute 'set local role authenticated';
  begin
    perform app.set_table_active(table_h3, false);
    return next ok(false, 'deactivated a table that still has an open bill');
  exception
    when others then
      return next is(
        sqlerrm,
        'Settle or move the open bill before deactivating this table',
        'cannot deactivate a table with an open bill'
      );
  end;
  perform app.void_bill((split_bill->>'id')::uuid, 'other', 'Clear table before deactivation', '2222');
  perform app.set_table_active(table_h3, false);
  execute 'reset role';

  return next is(
    (select active from public.dining_tables where id = table_h3),
    false,
    'manager can deactivate an empty table'
  );

  -- Reactivate H3 and verify Cancel empty bill (owner/manager/cashier/captain allowed, kitchen/inventory denied)
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', manager, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', manager::text, true);
  execute 'set local role authenticated';
  perform app.set_table_active(table_h3, true);
  execute 'reset role';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', captain, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', captain::text, true);
  execute 'set local role authenticated';
  empty_bill := app.open_table(table_h3);
  execute 'reset role';

  select dining_tables.status into table_state from public.dining_tables where id = table_h3;
  return next is(table_state::text, 'occupied', 'empty open bill marks table occupied');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', kitchen, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', kitchen::text, true);
  execute 'set local role authenticated';
  begin
    perform app.cancel_empty_bill((empty_bill->>'id')::uuid);
    return next ok(false, 'kitchen cancelled empty bill');
  exception
    when others then
      return next is(sqlstate, '42501', 'kitchen cannot cancel empty bill');
  end;
  execute 'reset role';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', inventory, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', inventory::text, true);
  execute 'set local role authenticated';
  begin
    perform app.cancel_empty_bill((empty_bill->>'id')::uuid);
    return next ok(false, 'inventory cancelled empty bill');
  exception
    when others then
      return next is(sqlstate, '42501', 'inventory cannot cancel empty bill');
  end;
  execute 'reset role';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', captain, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', captain::text, true);
  execute 'set local role authenticated';
  perform app.cancel_empty_bill((empty_bill->>'id')::uuid);
  execute 'reset role';

  select dining_tables.status into table_state from public.dining_tables where id = table_h3;
  return next is(table_state::text, 'free', 'captain cancelling empty bill frees table');
  return next is(
    (select status::text from public.bills where id = (empty_bill->>'id')::uuid),
    'void',
    'cancelling empty bill marks bill void'
  );
  return next is(
    (
      select count(*)
      from public.bill_events
      where bill_id = (empty_bill->>'id')::uuid
        and action = 'empty_bill_cancelled'
    ),
    1::bigint,
    'cancelling empty bill writes an audit event'
  );

  -- Non-empty bill cannot be cancelled via cancel_empty_bill
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', owner, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', owner::text, true);
  execute 'set local role authenticated';
  begin
    perform app.cancel_empty_bill((left_bill->>'id')::uuid);
    return next ok(false, 'cancelled a non-empty bill without settling or voiding');
  exception
    when others then
      return next is(sqlstate, '42501', 'cannot cancel a bill that has items');
  end;
  execute 'reset role';

  -- Clear bill request: handled_at preserves history, writes audit event, keeps table occupied, allows re-request
  select qr_token into token_h2 from public.dining_tables where id = table_h2;
  execute 'set local role anonymous';
  perform app.request_bill(token_h2);
  execute 'reset role';

  select dining_tables.status into table_state from public.dining_tables where id = table_h2;
  return next is(table_state::text, 'bill_requested', 'requesting bill on H2 marks table bill_requested');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', kitchen, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', kitchen::text, true);
  execute 'set local role authenticated';
  begin
    perform app.clear_bill_request(table_h2);
    return next ok(false, 'kitchen cleared a bill request');
  exception
    when others then
      return next is(sqlstate, '42501', 'kitchen cannot clear a bill request');
  end;
  execute 'reset role';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  perform app.clear_bill_request(table_h2);
  execute 'reset role';

  select dining_tables.status into table_state from public.dining_tables where id = table_h2;
  return next is(table_state::text, 'occupied', 'clearing bill request keeps open bill table occupied');
  return next is(
    (
      select count(*)
      from public.bill_events
      where bill_id = (left_bill->>'id')::uuid
        and action = 'bill_requested'
        and handled_at is not null
        and handled_by = cashier
    ),
    1::bigint,
    'bill_requested history row is kept and marked handled'
  );
  return next is(
    (
      select count(*)
      from public.bill_events
      where bill_id = (left_bill->>'id')::uuid
        and action = 'bill_request_cleared'
    ),
    1::bigint,
    'clearing bill request writes an audit event'
  );

  execute 'set local role anonymous';
  request_response := app.request_bill(token_h2);
  execute 'reset role';
  select dining_tables.status into table_state from public.dining_tables where id = table_h2;
  return next is(
    request_response->>'error',
    'Staff have already been notified.',
    'a repeated bill request is throttled within its five-minute window'
  );
  return next is(
    table_state::text,
    'occupied',
    'a throttled bill request does not change the table status'
  );

  update app.customer_table_action_throttle
  set window_start = pg_catalog.clock_timestamp() - interval '6 minutes'
  where table_id = table_h2
    and action = 'request_bill';
  execute 'set local role anonymous';
  perform app.request_bill(token_h2);
  execute 'reset role';
  select dining_tables.status into table_state from public.dining_tables where id = table_h2;
  return next is(
    table_state::text,
    'bill_requested',
    'a bill request is allowed after its throttle window expires'
  );

  -- Clear reservation writes an audit event and frees table_h1
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', captain, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', captain::text, true);
  execute 'set local role authenticated';
  perform app.release_table(table_h1);
  execute 'reset role';

  select dining_tables.status into table_state from public.dining_tables where id = table_h1;
  return next is(table_state::text, 'free', 'clearing reservation frees the table');
  return next is(
    (
      select count(*)
      from public.bill_events
      where table_id = table_h1
        and action = 'reservation_cleared'
        and actor_id = captain
    ),
    1::bigint,
    'clearing reservation writes a reservation_cleared audit event'
  );

  -- Settle open bill frees table_h2 cleanly via trigger + refresh_table_status
  select total_paise into total_due from public.bills where id = (left_bill->>'id')::uuid;
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  perform app.open_shift(
    (
      select id
      from public.terminals
      where restaurant_id = '11111111-1111-4111-8111-111111111111'
        and name = 'Annamithra till'
    ),
    0
  );
  perform app.settle_bill(
    (left_bill->>'id')::uuid,
    jsonb_build_array(jsonb_build_object('method', 'cash', 'amount_paise', total_due))
  );
  execute 'reset role';

  select dining_tables.status into table_state from public.dining_tables where id = table_h2;
  return next is(table_state::text, 'free', 'settling open bill frees the table');

  -- Update reservation, mark no-show, and acknowledge service requests (with role checks + audit events)
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', captain, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', captain::text, true);
  execute 'set local role authenticated';
  empty_bill := app.reserve_table(table_h1, 'Kavya', '9876500001', 2, pg_catalog.now() + interval '2 hours');
  perform app.update_reservation(
    (empty_bill->>'id')::uuid,
    table_h2,
    'Kavya Nair',
    '9876500002',
    4,
    pg_catalog.now() + interval '3 hours'
  );
  execute 'reset role';

  select dining_tables.status into table_state from public.dining_tables where id = table_h1;
  return next is(table_state::text, 'free', 'moving reservation frees previous table');
  select dining_tables.status into table_state from public.dining_tables where id = table_h2;
  return next is(table_state::text, 'reserved', 'moving reservation marks new table reserved');
  return next is(
    (select count(*) from public.bill_events where table_id = table_h2 and action = 'reservation_updated'),
    1::bigint,
    'updating reservation writes a reservation_updated audit event'
  );

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', kitchen, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', kitchen::text, true);
  execute 'set local role authenticated';
  begin
    perform app.mark_reservation_no_show((empty_bill->>'id')::uuid);
    return next ok(false, 'kitchen marked reservation no-show');
  exception
    when others then
      return next is(sqlstate, '42501', 'kitchen cannot mark reservation no-show');
  end;
  execute 'reset role';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  perform app.mark_reservation_no_show((empty_bill->>'id')::uuid);
  execute 'reset role';

  select dining_tables.status into table_state from public.dining_tables where id = table_h2;
  return next is(table_state::text, 'free', 'marking reservation no-show frees the table');
  return next is(
    (select status from public.reservations where id = (empty_bill->>'id')::uuid),
    'no_show',
    'reservation status becomes no_show'
  );
  return next is(
    (select count(*) from public.bill_events where table_id = table_h2 and action = 'reservation_no_show'),
    1::bigint,
    'marking reservation no-show writes an audit event'
  );

  perform app.customer_service_request(token, 'call_staff', '127.0.0.1');
  select id into extra_line
  from public.service_requests
  where table_id = table_h1
    and status = 'open'
  order by created_at desc
  limit 1;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', inventory, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', inventory::text, true);
  execute 'set local role authenticated';
  begin
    perform app.acknowledge_service_request(extra_line);
    return next ok(false, 'inventory acknowledged service request');
  exception
    when others then
      return next is(sqlstate, '42501', 'inventory cannot acknowledge service request');
  end;
  execute 'reset role';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', captain, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', captain::text, true);
  execute 'set local role authenticated';
  perform app.acknowledge_service_request(extra_line);
  execute 'reset role';

  return next is(
    (select acknowledged_at is not null from public.service_requests where id = extra_line),
    true,
    'captain can acknowledge an open service request'
  );

  -- Delete unused table (no bills) vs table with bills.
  declare
    unused_table_row public.dining_tables;
    unused_id uuid;
  begin
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', manager, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', manager::text, true);
    execute 'set local role authenticated';
    unused_table_row := app.save_table(
      null,
      (select floor_id from public.dining_tables where id = table_h1),
      'TEMP-DEL-1',
      4
    );
    unused_id := unused_table_row.id;

    begin
      perform app.delete_table(table_h1);
      return next ok(false, 'table with bills must not be deleted');
    exception
      when others then
        return next is(sqlstate, '23514', 'table with bills cannot be deleted');
    end;

    perform app.delete_table(unused_id);
    execute 'reset role';

    return next is(
      (select count(*)::integer from public.dining_tables where id = unused_id),
      0,
      'manager deletes an unused table cleanly'
    );
  end;
end;
$$;

select * from pg_temp.table_checks();

select * from finish();

rollback;
