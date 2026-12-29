begin;

select no_plan();

create extension if not exists dblink with schema extensions;

create function pg_temp.concurrent_bill_numbers()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  -- scripts/db-test.mjs passes the test branch's connection string.
  conn text := current_setting('pgtap.dblink_conn');
  order_sql text := $sql$
    select (app.place_order(
      (select id from public.dining_tables
        where restaurant_id = '11111111-1111-4111-8111-111111111111'
        limit 1),
      'dine_in',
      '[{"variant_id":"11111111-1111-4111-8111-11111111aa04","addon_ids":[],"qty":1,"unit_price":1,"total":1}]'::jsonb,
      null,
      null,
      '{}'::uuid[]
    )->>'id')
  $sql$;
  session_sql text := $cfg$
    do $body$
    begin
      -- Load pg_session_jwt before the claims are set (see scripts/db-test.mjs).
      perform auth.uid();
      perform set_config(
        'request.jwt.claims',
        '{"sub":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3","role":"authenticated"}',
        false
      );
      perform set_config(
        'request.jwt.claim.sub',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3',
        false
      );
    end
    $body$
  $cfg$;
  first_id uuid;
  second_id uuid;
  first_no text;
  second_no text;
  first_total bigint;
  second_total bigint;
begin
  perform dblink_connect('bill_a', conn);
  perform dblink_connect('bill_b', conn);
  perform dblink_exec('bill_a', session_sql);
  perform dblink_exec('bill_b', session_sql);
  perform dblink_exec('bill_a', 'set role authenticated');
  perform dblink_exec('bill_b', 'set role authenticated');
  perform dblink_send_query('bill_a', order_sql);
  perform dblink_send_query('bill_b', order_sql);

  select id::uuid into first_id from dblink_get_result('bill_a') as result (id text);
  select id::uuid into second_id from dblink_get_result('bill_b') as result (id text);
  -- The async connection stays busy until the empty trailing result is read.
  perform id from dblink_get_result('bill_a') as result (id text);
  perform id from dblink_get_result('bill_b') as result (id text);

  select bill_no, total_paise into first_no, first_total
  from public.bills
  where id = first_id;
  select bill_no, total_paise into second_no, second_total
  from public.bills
  where id = second_id;

  return next is(first_total, 12000::bigint, 'a concurrent order ignores the tampered price');
  return next is(second_total, 12000::bigint, 'the other concurrent order ignores the tampered price');
  return next ok(
    first_no <> second_no
      and abs(right(first_no, 6)::integer - right(second_no, 6)::integer) = 1,
    format('concurrent bill numbers are consecutive (%s and %s)', first_no, second_no)
  );

  perform dblink_exec('bill_a', 'reset role');
  perform dblink_exec(
    'bill_a',
    'do $body$ begin perform set_config(''app.bill_write'', ''on'', false); end $body$'
  );
  perform dblink_exec(
    'bill_a',
    format(
      'delete from public.bill_events where bill_id in (%L, %L)',
      first_id,
      second_id
    )
  );
  perform dblink_exec(
    'bill_a',
    format(
      'delete from public.bill_lines where bill_id in (%L, %L)',
      first_id,
      second_id
    )
  );
  perform dblink_exec(
    'bill_a',
    format(
      'delete from public.bills where id in (%L, %L)',
      first_id,
      second_id
    )
  );
  perform dblink_disconnect('bill_a');
  perform dblink_disconnect('bill_b');
exception
  when others then
    begin
      perform dblink_disconnect('bill_a');
      perform dblink_disconnect('bill_b');
    exception
      when others then
        null;
    end;
    return next ok(false, sqlerrm);
end;
$$;

select * from pg_temp.concurrent_bill_numbers();

select * from finish();

rollback;
