-- Restaurant profile fields for the printed bill, an owner-only save, and the
-- receipt detail the bill template prints. Nothing here changes how bills are
-- priced or stored.

alter table public.restaurants
  add column phone text,
  add column bill_footer text;

-- Owner edits the details printed on every bill.
create or replace function app.save_restaurant_profile(
  p_name text,
  p_legal_name text,
  p_address text,
  p_phone text,
  p_gstin text,
  p_fssai text,
  p_bill_footer text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  clean_name text := nullif(btrim(coalesce(p_name, '')), '');
  clean_legal text := nullif(btrim(coalesce(p_legal_name, '')), '');
  clean_address text := nullif(btrim(coalesce(p_address, '')), '');
  clean_phone text := nullif(btrim(coalesce(p_phone, '')), '');
  clean_gstin text := nullif(upper(regexp_replace(coalesce(p_gstin, ''), '\s', '', 'g')), '');
  clean_fssai text := nullif(regexp_replace(coalesce(p_fssai, ''), '\s', '', 'g'), '');
  clean_footer text := nullif(btrim(coalesce(p_bill_footer, '')), '');
  saved public.restaurants%rowtype;
begin
  actor := app.billing_actor('owner'::public.staff_role);

  if clean_name is null or char_length(clean_name) > 80 then
    raise exception 'Enter the restaurant name (up to 80 characters)'
      using errcode = '23514';
  end if;
  if char_length(coalesce(clean_legal, '')) > 120 then
    raise exception 'The legal name is too long' using errcode = '23514';
  end if;
  if char_length(coalesce(clean_address, '')) > 240 then
    raise exception 'The address is too long' using errcode = '23514';
  end if;
  if clean_phone is not null and clean_phone !~ '^\+?[0-9][0-9 -]{5,18}[0-9]$' then
    raise exception 'Enter a valid phone number' using errcode = '23514';
  end if;
  -- 2-digit state code, 10-character PAN, entity number, Z, check character.
  if clean_gstin is not null
    and clean_gstin !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$'
  then
    raise exception 'Enter a valid 15-character GSTIN' using errcode = '23514';
  end if;
  if clean_fssai is not null and clean_fssai !~ '^[0-9]{14}$' then
    raise exception 'Enter a valid 14-digit FSSAI licence number'
      using errcode = '23514';
  end if;
  if char_length(coalesce(clean_footer, '')) > 160 then
    raise exception 'The bill footer is too long' using errcode = '23514';
  end if;

  update public.restaurants
  set
    name = clean_name,
    legal_name = clean_legal,
    address = clean_address,
    phone = clean_phone,
    gstin = clean_gstin,
    fssai_no = clean_fssai,
    bill_footer = clean_footer
  where id = actor.restaurant_id
  returning * into saved;

  return jsonb_build_object(
    'name', saved.name,
    'legal_name', saved.legal_name,
    'address', saved.address,
    'phone', saved.phone,
    'gstin', saved.gstin,
    'fssai', saved.fssai_no,
    'bill_footer', saved.bill_footer
  );
end;
$$;

-- What the printed bill needs beyond the stored totals: when it was settled,
-- who settled it, the customer, and each item line before tax. The pre-tax
-- amount is the stored line total less its tax plus its discount share, so the
-- item amounts add up to the bill subtotal.
create or replace function app.bill_receipt_detail(p_bill_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );

  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;

  return jsonb_build_object(
    'settled_at', (
      select max(event.at)
      from public.bill_events as event
      where event.bill_id = bill.id
        and event.restaurant_id = bill.restaurant_id
        and event.action = 'settled'
    ),
    'cashier_name', (
      select person.display_name
      from public.staff as person
      where person.restaurant_id = bill.restaurant_id
        and person.user_id = coalesce(bill.settled_by, bill.created_by)
      limit 1
    ),
    'customer_name', (
      select customer.name
      from public.customers as customer
      where customer.id = bill.customer_id
        and customer.restaurant_id = bill.restaurant_id
    ),
    'customer_phone', (
      select customer.phone
      from public.customers as customer
      where customer.id = bill.customer_id
        and customer.restaurant_id = bill.restaurant_id
    ),
    'lines', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'item_name', line.item_name,
          'variant_name', line.variant_name,
          'addons', coalesce((
            select jsonb_agg(addon->>'name')
            from jsonb_array_elements(line.addon_snapshot) as addon
            where addon ? 'name'
          ), '[]'::jsonb),
          'note', line.note,
          'qty', line.qty,
          'tax_rate_bp', line.tax_rate_bp,
          'amount_paise',
            line.line_total_paise - line.tax_paise + line.line_discount_paise,
          'rate_paise', app.round_div(
            line.line_total_paise - line.tax_paise + line.line_discount_paise,
            greatest(line.qty, 1)
          )
        )
        order by line.sort_order
      )
      from public.bill_lines as line
      where line.bill_id = bill.id
        and line.restaurant_id = bill.restaurant_id
        and line.kind = 'item'
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function app.save_restaurant_profile(text, text, text, text, text, text, text) from public;
revoke all on function app.bill_receipt_detail(uuid) from public;
revoke all on function app.save_restaurant_profile(text, text, text, text, text, text, text) from anon;
revoke all on function app.bill_receipt_detail(uuid) from anon;

grant execute on function app.save_restaurant_profile(text, text, text, text, text, text, text)
  to authenticated, service_role;
grant execute on function app.bill_receipt_detail(uuid)
  to authenticated, service_role;
