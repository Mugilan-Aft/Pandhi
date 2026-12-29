begin;

select no_plan();

create function pg_temp.pos_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  manager_rule uuid := '11111111-1111-4111-8111-11111111aa0f';
  variant uuid := '11111111-1111-4111-8111-11111111aa04';
  table_h3 uuid;
  preview jsonb;
  approval jsonb;
  placed jsonb;
  held jsonb;
  recalled jsonb;
  customer jsonb;
  again jsonb;
  line jsonb := jsonb_build_array(
    jsonb_build_object(
      'variant_id', '11111111-1111-4111-8111-11111111aa04',
      'addon_ids', '[]'::jsonb,
      'qty', 1
    )
  );
begin
  select id into table_h3 from public.dining_tables where qr_token = 'harbour-table-3';
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  begin
    perform app.place_order(table_h3, 'dine_in', line, null, null, array[manager_rule]);
    return next ok(false, 'a cashier used a manager discount without approval');
  exception
    when others then
      return next is(
        sqlerrm, 'A manager must approve the discount Manager special first',
        'a manager discount needs approval'
      );
  end;
  approval := app.approve_discount(manager_rule, '3333');
  return next is(approval->>'status', 'denied', 'on an older till, a cashier PIN does not approve a discount');
  approval := app.approve_discount(manager_rule, '2222');
  return next is(approval->>'status', 'ok', 'on an older till, a manager PIN still does');
  preview := app.preview_bill(line, 'dine_in', array[manager_rule]);
  execute 'reset role';
  return next is((preview->>'discount_paise')::bigint, 600::bigint, 'the approved discount is the catalog amount');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  return next is(
    app.payment_remainder(12000, array[6000, 6000]::bigint[]),
    0::bigint,
    'split payments that match leave nothing remaining'
  );
  return next is(
    (app.tender_result(6000, 10000)->>'change_paise')::bigint,
    4000::bigint,
    'change is the tender minus the cash due'
  );
  customer := app.find_or_create_customer('9000000001', 'Someone else');
  again := app.find_or_create_customer('98 0000 0003', 'Walk in');
  return next is((customer->>'created')::boolean, false, 'an existing phone is not created again');
  return next is(again->>'phone', '9800000003', 'a new phone is stored as digits');
  held := app.hold_order(
    'dine_in', table_h3, null, null, line, '{}'::uuid[], 'Window'
  );
  recalled := app.recall_held_order((held->>'id')::uuid);
  execute 'reset role';
  return next is(recalled->>'note', 'Window', 'recall returns the held note');

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  placed := app.place_register(
    table_h3, 'dine_in', line, null, null, '{}'::uuid[], array['less oil'], 'Birthday'
  );
  execute 'reset role';
  return next is(
    (
      select note from public.bill_lines
      where bill_id = (placed->>'id')::uuid and kind = 'item'
    ),
    'less oil',
    'the item note is stored on the bill'
  );
  return next is(
    (select note from public.bills where id = (placed->>'id')::uuid),
    'Birthday',
    'the order note is stored on the bill'
  );
  return next is(
    (select total_paise from public.bills where id = (placed->>'id')::uuid),
    (placed->>'total_paise')::bigint,
    'the stored total is the value the register returned'
  );

  -- Read-only search matches without inserting, and merges/deletes obey role rules.
  declare
    before_count integer;
    after_count integer;
    search_miss jsonb;
    search_hit jsonb;
    dup_customer jsonb;
    mistaken_customer jsonb;
    target_id uuid;
    dup_id uuid;
    mistaken_id uuid;
    dup_bill jsonb;
    merged jsonb;
    del_res jsonb;
    mgr uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
  begin
    select id into target_id from public.customers where phone = '9000000001' limit 1;
    select count(*) into before_count from public.customers;

    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', cashier, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', cashier::text, true);
    execute 'set local role authenticated';
    search_miss := app.search_customers('NoSuchGuest999');
    search_hit := app.search_customers('0001');
    dup_customer := app.find_or_create_customer('9876543219', 'Dup Guest');
    dup_id := (dup_customer->>'id')::uuid;
    dup_bill := app.place_register(
      null, 'takeaway', line, dup_id, null, '{}'::uuid[], array[''], 'Dup note'
    );
    mistaken_customer := app.find_or_create_customer('9876543220', 'Mistake Guest');
    mistaken_id := (mistaken_customer->>'id')::uuid;

    begin
      perform app.merge_customers(dup_id, target_id);
      return next ok(false, 'cashier must not merge customers');
    exception
      when others then
        return next ok(true, 'cashier cannot merge customers');
    end;

    begin
      perform app.delete_customer(mistaken_id);
      return next ok(false, 'cashier must not delete customers');
    exception
      when others then
        return next ok(true, 'cashier cannot delete customers');
    end;
    execute 'reset role';

    select count(*) into after_count from public.customers;
    return next is(jsonb_array_length(search_miss), 0, 'search miss returns empty array');
    return next is(jsonb_array_length(search_hit) >= 1, true, 'search matches by phone digits');
    -- before_count + 2 explicitly created (dup + mistaken), meaning search never created a row.
    return next is(after_count, before_count + 2, 'search never inserts customers');

    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', mgr, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', mgr::text, true);
    execute 'set local role authenticated';

    merged := app.merge_customers(dup_id, target_id);
    return next is((merged->>'id')::uuid, target_id, 'merge returns kept customer');
    return next is(
      (select customer_id from public.bills where id = (dup_bill->>'id')::uuid),
      target_id,
      'merge moves bills from duplicate to kept customer'
    );
    return next is(
      (select deleted_at is not null from public.customers where id = dup_id),
      true,
      'merge marks duplicate customer deleted'
    );

    del_res := app.delete_customer(mistaken_id);
    return next is((del_res->>'deleted')::boolean, true, 'manager deletes mistaken customer');
    return next is(
      (select count(*)::integer from public.customers where id = mistaken_id),
      0,
      'mistaken customer with no bills is removed'
    );

    begin
      perform app.delete_customer(target_id);
      return next ok(false, 'cannot hard-delete customer with bills');
    exception
      when others then
        return next ok(true, 'customer with bills prompts merge instead of delete');
    end;
    execute 'reset role';
  end;
end;
$$;

select * from pg_temp.pos_checks();

select * from finish();

rollback;
