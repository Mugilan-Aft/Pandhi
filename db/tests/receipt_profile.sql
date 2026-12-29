begin;

select no_plan();

create function pg_temp.receipt_profile_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  restaurant uuid := '11111111-1111-4111-8111-111111111111';
  owner_id uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  cashier uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  item uuid := '11111111-1111-4111-8111-11111111aa03';
  variant uuid := '11111111-1111-4111-8111-11111111aa04';
  addon uuid := '11111111-1111-4111-8111-11111111aa06';
  lines jsonb;
  placed jsonb;
  detail jsonb;
  bill_row public.bills%rowtype;
  amount_sum bigint;
  saved jsonb;
begin
  -- A taxed item, tax-exclusive first.
  update public.menu_items
  set tax_rate_bp = 500, tax_inclusive = false
  where id = item;

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';

  lines := jsonb_build_array(
    jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 3),
    jsonb_build_object(
      'variant_id', variant, 'addon_ids', jsonb_build_array(addon), 'qty', 1
    )
  );
  placed := app.place_order(null, 'takeaway', lines, null, null, '{}'::uuid[]);
  detail := app.bill_receipt_detail((placed->>'id')::uuid);
  execute 'reset role';

  select * into bill_row from public.bills where id = (placed->>'id')::uuid;
  select sum((line->>'amount_paise')::bigint) into amount_sum
  from jsonb_array_elements(detail->'lines') as line;
  return next is(
    amount_sum,
    bill_row.subtotal_paise,
    'pre-tax item amounts add up to the subtotal'
  );
  return next is(
    jsonb_array_length(detail->'lines'),
    2,
    'only item lines are listed, never round-off'
  );
  return next is(
    (detail->'lines'->0->>'rate_paise')::bigint,
    (
      select line.unit_price_paise
      from public.bill_lines as line
      where line.bill_id = bill_row.id
        and line.kind = 'item'
      order by line.sort_order
      limit 1
    ),
    'the rate of a tax-exclusive line is its unit price'
  );
  return next is(
    detail->'lines'->1->'addons',
    jsonb_build_array('Extra chutney'),
    'add-on names are listed for their line'
  );
  return next is(
    (detail->'lines'->0->>'tax_rate_bp')::integer,
    500,
    'the tax rate travels with the line'
  );

  -- Tax-inclusive prices print their pre-tax amount.
  update public.menu_items set tax_inclusive = true where id = item;
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  placed := app.place_order(
    null,
    'takeaway',
    jsonb_build_array(
      jsonb_build_object('variant_id', variant, 'addon_ids', '[]'::jsonb, 'qty', 2)
    ),
    null,
    null,
    '{}'::uuid[]
  );
  detail := app.bill_receipt_detail((placed->>'id')::uuid);
  execute 'reset role';
  select * into bill_row from public.bills where id = (placed->>'id')::uuid;
  return next is(
    (detail->'lines'->0->>'amount_paise')::bigint,
    bill_row.subtotal_paise,
    'a tax-inclusive line prints its pre-tax amount'
  );
  return next ok(
    (detail->'lines'->0->>'amount_paise')::bigint < bill_row.total_paise,
    'the pre-tax amount is below the inclusive total'
  );

  -- Profile: owner only, with GSTIN and FSSAI checks.
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', cashier, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', cashier::text, true);
  execute 'set local role authenticated';
  begin
    perform app.save_restaurant_profile(
      'Annamithra', null, null, null, null, null, null
    );
    return next ok(false, 'a cashier cannot edit the restaurant profile');
  exception
    when others then
      return next ok(true, 'a cashier cannot edit the restaurant profile');
  end;
  execute 'reset role';

  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', owner_id, 'role', 'authenticated')::text,
    true
  );
  perform set_config('request.jwt.claim.sub', owner_id::text, true);
  execute 'set local role authenticated';
  begin
    perform app.save_restaurant_profile(
      'Annamithra', null, null, null, 'NOT-A-GSTIN', null, null
    );
    return next ok(false, 'an invalid GSTIN is rejected');
  exception
    when others then
      return next is(sqlstate, '23514', 'an invalid GSTIN is rejected');
  end;
  begin
    perform app.save_restaurant_profile(
      'Annamithra', null, null, null, null, '1234', null
    );
    return next ok(false, 'an invalid FSSAI number is rejected');
  exception
    when others then
      return next is(sqlstate, '23514', 'an invalid FSSAI number is rejected');
  end;
  begin
    perform app.save_restaurant_profile(
      'Annamithra', null, null, '044 2345 6789', null, null, null
    );
    return next ok(false, 'a landline number is rejected');
  exception
    when others then
      return next is(sqlstate, '23514', 'a landline number is rejected');
  end;
  begin
    perform app.save_restaurant_profile(
      'Annamithra', null, null, '98765 4321', null, null, null
    );
    return next ok(false, 'a 9-digit mobile number is rejected');
  exception
    when others then
      return next is(sqlstate, '23514', 'a 9-digit mobile number is rejected');
  end;
  saved := app.save_restaurant_profile(
    ' Annamithra ',
    'Annamithra Foods Pvt Ltd',
    '12 Temple Street',
    '+91 98765 43210',
    '33aabcu9603r1zx',
    '1234 5678 9012 34',
    ''
  );
  execute 'reset role';
  return next is(saved->>'name', 'Annamithra', 'the name is saved trimmed');
  return next is(saved->>'gstin', '33AABCU9603R1ZX', 'the GSTIN is saved upper case');
  return next is(saved->>'fssai', '12345678901234', 'the FSSAI number is saved without spaces');
  return next is(saved->>'phone', '9876543210', 'a +91 mobile is saved as its 10 digits');
  return next ok(saved->'bill_footer' = 'null'::jsonb, 'an empty footer is saved as nothing');
  return next is(
    (select name from public.restaurants where id = restaurant),
    'Annamithra',
    'the restaurant row holds the new name'
  );
end;
$$;

select * from pg_temp.receipt_profile_checks();

select * from finish();

rollback;
