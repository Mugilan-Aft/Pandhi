begin;

select no_plan();

create function pg_temp.owner_preview(p_lines jsonb, p_discounts uuid[])
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  result jsonb;
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object(
      'sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
      'role', 'authenticated'
    )::text,
    true
  );
  perform set_config(
    'request.jwt.claim.sub',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    true
  );
  execute 'set local role authenticated';
  result := app.preview_bill(p_lines, 'takeaway', p_discounts, null, null);
  execute 'reset role';
  return result;
end;
$$;

create temporary table quote (body jsonb) on commit drop;

insert into quote
select pg_temp.owner_preview(
  '[
    {"variant_id": "11111111-1111-4111-8111-11111111aa04", "addon_ids": [], "qty": 2},
    {"variant_id": "11111111-1111-4111-8111-11111111aa13", "addon_ids": [], "qty": 1}
  ]'::jsonb,
  '{}'::uuid[]
);

select ok(
  (
    select bool_and(line ? 'pre_tax_paise')
    from quote, jsonb_array_elements(body->'lines') as line
    where line->>'kind' = 'item'
  ),
  'every item line carries its pre-tax amount'
);

select is(
  (
    select sum((line->>'pre_tax_paise')::bigint)::bigint
    from quote, jsonb_array_elements(body->'lines') as line
    where line->>'kind' = 'item'
  ),
  (select (body->>'subtotal_paise')::bigint from quote),
  'item pre-tax amounts add up to the subtotal'
);

select is(
  (
    select (line->>'pre_tax_paise')::bigint
    from quote, jsonb_array_elements(body->'lines') as line
    where line->>'variant_id' = '11111111-1111-4111-8111-11111111aa04'
  ),
  (
    select 2 * (line->>'unit_price_paise')::bigint
    from quote, jsonb_array_elements(body->'lines') as line
    where line->>'variant_id' = '11111111-1111-4111-8111-11111111aa04'
  ),
  'a plain line pre-tax amount is unit price times quantity'
);

select is(
  (
    select sum((line->>'line_total_paise')::bigint)::bigint
    from quote, jsonb_array_elements(body->'lines') as line
  ),
  (select (body->>'total_paise')::bigint from quote),
  'line totals with tax still add up to the bill total'
);

select is(
  (
    select is_generated::text
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'bill_lines'
      and column_name = 'pre_tax_paise'
  ),
  'ALWAYS',
  'bill_lines.pre_tax_paise is derived by Postgres'
);

select is(
  (
    select count(*)::bigint
    from public.bill_lines
    where pre_tax_paise <> line_total_paise - tax_paise + line_discount_paise
  ),
  0::bigint,
  'stored line pre-tax amounts match total minus tax plus discount'
);

select * from finish();

rollback;
