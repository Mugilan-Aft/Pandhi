begin;

select no_plan();

create function pg_temp.customer_abuse_checks()
returns setof text
language plpgsql
set search_path = extensions, public, app, pg_temp
as $$
declare
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  harbour_restaurant_id uuid := '11111111-1111-4111-8111-111111111111';
  variant uuid := '11111111-1111-4111-8111-11111111aa04';
  table_h1 uuid;
  table_h2 uuid;
  table_h3 uuid;
  token_h2 text;
  token_h3 text;
  rotated_token text;
  opened jsonb;
  response jsonb;
  duplicate_response jsonb;
  before_count bigint;
  allowed boolean;
  enabled_before boolean;
  ip_action text;
  ip_limit integer;
  i integer;
begin
  select id into table_h1 from public.dining_tables where qr_token = 'harbour-table-1';
  select id, qr_token into table_h2, token_h2
  from public.dining_tables where qr_token = 'harbour-table-2';
  select id, qr_token into table_h3, token_h3
  from public.dining_tables where qr_token = 'harbour-table-3';

  for i in 1..3 loop
    allowed := app.consume_customer_table_action(table_h1, harbour_restaurant_id, 'call_staff');
    return next ok(allowed, 'call-staff request is allowed within the table limit');
  end loop;
  allowed := app.consume_customer_table_action(table_h1, harbour_restaurant_id, 'call_staff');
  return next ok(not allowed, 'call-staff request is throttled after three per table');

  allowed := app.consume_customer_table_action(table_h1, harbour_restaurant_id, 'request_bill');
  return next ok(allowed, 'first bill request is allowed');
  allowed := app.consume_customer_table_action(table_h1, harbour_restaurant_id, 'request_bill');
  return next ok(not allowed, 'second bill request is throttled within five minutes');

  for i in 1..5 loop
    allowed := app.consume_customer_table_action(table_h1, harbour_restaurant_id, 'customer_order');
    return next ok(allowed, 'customer order is allowed within the table limit');
  end loop;
  allowed := app.consume_customer_table_action(table_h1, harbour_restaurant_id, 'customer_order');
  return next ok(not allowed, 'sixth customer order is throttled within ten minutes');

  for ip_action, ip_limit in
    select limits.action, limits.action_limit
    from (values
      ('place_customer_order', 20),
      ('call_staff', 30),
      ('request_bill', 30),
      ('customer_feedback', 10)
    ) as limits(action, action_limit)
  loop
    for i in 1..ip_limit loop
      allowed := app.consume_customer_action_ip_rate(
        ip_action,
        repeat('a', 64)
      );
      if not allowed then
        return next ok(false, ip_action || ' IP allowance ended too early');
        exit;
      end if;
    end loop;
    allowed := app.consume_customer_action_ip_rate(ip_action, repeat('a', 64));
    return next ok(not allowed, ip_action || ' is throttled at its hourly IP limit');
  end loop;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  opened := app.open_table(table_h3);
  execute 'reset role';

  select count(*) into before_count
  from public.service_requests
  where table_id = table_h3 and kind = 'call_staff';
  perform set_config('request.jwt.claims', '{}', true);
  perform set_config('request.jwt.claim.sub', '', true);
  execute 'reset role';
  response := app.customer_service_request(token_h3, 'call_staff', '192.0.2.11');
  duplicate_response := app.customer_service_request(token_h3, 'call_staff', '192.0.2.11');
  execute 'reset role';
  return next is(response->>'ok', 'true', 'first call-staff request succeeds');
  return next is(
    duplicate_response->>'error',
    'Staff have already been notified.',
    'pending call-staff request returns the friendly duplicate error'
  );
  return next is(
    (select count(*) from public.service_requests
     where table_id = table_h3 and kind = 'call_staff'),
    before_count + 1,
    'repeated call-staff request does not create another request'
  );

  select count(*) into before_count
  from public.bill_events
  where bill_id = (opened->>'id')::uuid
    and action = 'bill_requested';
  execute 'reset role';
  response := app.customer_service_request(token_h3, 'request_bill', '192.0.2.11');
  duplicate_response := app.customer_service_request(token_h3, 'request_bill', '192.0.2.11');
  execute 'reset role';
  return next is(response->>'ok', 'true', 'first bill request succeeds');
  return next is(
    duplicate_response->>'error',
    'Staff have already been notified.',
    'pending bill request returns the friendly duplicate error'
  );
  return next is(
    (select count(*) from public.bill_events
     where bill_id = (opened->>'id')::uuid
       and action = 'bill_requested'),
    before_count + 1,
    'repeated bill request does not create another event'
  );
  return next is(
    (select count(*) from public.service_requests
     where table_id = table_h3 and kind = 'request_bill'),
    1::bigint,
    'repeated bill request does not create another notification'
  );

  select count(*) into before_count
  from public.customer_orders where table_id = table_h2;
  execute 'reset role';
  for i in 1..6 loop
    response := app.place_customer_order(
      token_h2,
      jsonb_build_array(jsonb_build_object(
        'variant_id', variant,
        'addon_ids', '[]'::jsonb,
        'qty', 1
      )),
      '198.51.100.12'
    );
    if i <= 5 then
      return next ok(not (response ? 'error'), 'customer order within the table limit succeeds');
    else
      return next is(
        response->>'error',
        'Too many requests. Wait a moment and try again.',
        'sixth customer order returns a friendly throttle error'
      );
    end if;
  end loop;
  execute 'reset role';
  return next is(
    (select count(*) from public.customer_orders where table_id = table_h2),
    before_count + 5,
    'throttled customer order creates no bill or kitchen ticket'
  );

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  rotated_token := app.rotate_table_qr(table_h2);
  execute 'reset role';

  execute 'reset role';
  begin
    perform app.customer_service_request(token_h2, 'call_staff', '192.0.2.13');
    return next ok(false, 'request with a rotated QR token is rejected');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'request with a rotated QR token is rejected');
  end;
  begin
    perform app.customer_service_request(token_h2, 'request_bill', '192.0.2.13');
    return next ok(false, 'bill request with a rotated QR token is rejected');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'bill request with a rotated QR token is rejected');
  end;
  begin
    perform app.request_bill(token_h2);
    return next ok(false, 'direct bill request with a rotated QR token is rejected');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'direct bill request with a rotated QR token is rejected');
  end;
  begin
    perform app.place_customer_order(
      token_h2,
      jsonb_build_array(jsonb_build_object(
        'variant_id', variant,
        'addon_ids', '[]'::jsonb,
        'qty', 1
      )),
      '198.51.100.13'
    );
    return next ok(false, 'order with a rotated QR token is rejected');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'order with a rotated QR token is rejected');
  end;
  execute 'reset role';

  update public.dining_tables set active = false where id = table_h2;
  execute 'reset role';
  begin
    perform app.customer_service_request(rotated_token, 'call_staff', '192.0.2.14');
    return next ok(false, 'request on an inactive table is rejected');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'request on an inactive table is rejected');
  end;
  begin
    perform app.customer_service_request(rotated_token, 'request_bill', '192.0.2.14');
    return next ok(false, 'bill request on an inactive table is rejected');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'bill request on an inactive table is rejected');
  end;
  begin
    perform app.request_bill(rotated_token);
    return next ok(false, 'direct bill request on an inactive table is rejected');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'direct bill request on an inactive table is rejected');
  end;
  begin
    perform app.place_customer_order(
      rotated_token,
      jsonb_build_array(jsonb_build_object(
        'variant_id', variant,
        'addon_ids', '[]'::jsonb,
        'qty', 1
      )),
      '198.51.100.14'
    );
    return next ok(false, 'order on an inactive table is rejected');
  exception
    when others then
      return next is(sqlerrm, 'This table link is not valid', 'order on an inactive table is rejected');
  end;
  execute 'reset role';
  update public.dining_tables set active = true where id = table_h2;

  select enabled into enabled_before
  from public.feature_flags
  where public.feature_flags.restaurant_id = harbour_restaurant_id
    and key = 'aggregators';
  update public.feature_flags
  set enabled = true
  where public.feature_flags.restaurant_id = harbour_restaurant_id
    and key = 'aggregators';
  perform set_config('request.jwt.claims', '{}', true);
  perform set_config('request.jwt.claim.sub', '', true);
  execute 'reset role';
  response := app.record_aggregator_event(
    harbour_restaurant_id,
    '{"event_id":" customer-abuse-test-event "}'::jsonb
  );
  duplicate_response := app.record_aggregator_event(
    harbour_restaurant_id,
    '{"event_id":"customer-abuse-test-event"}'::jsonb
  );
  execute 'reset role';
  return next is(response->>'stored', 'true', 'aggregator event is stored once');
  return next is(duplicate_response->>'duplicate', 'true', 'normalized aggregator event ID rejects replay');
  return next is(
    (select count(*) from public.aggregator_events
     where public.aggregator_events.restaurant_id = harbour_restaurant_id
       and event_id = 'customer-abuse-test-event'),
    1::bigint,
    'aggregator replay does not add another event'
  );
  update public.feature_flags
  set enabled = coalesce(enabled_before, false)
  where public.feature_flags.restaurant_id = harbour_restaurant_id
    and key = 'aggregators';

  return;
end;
$$;

select * from pg_temp.customer_abuse_checks();

select * from finish();

rollback;
