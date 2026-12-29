-- >>> 20261202160000_restaurant_phone_mobile.sql
-- Restaurant phone: an Indian 10-digit mobile, optional +91 prefix,
-- stored as the 10 digits. Same rule as the Settings form.

CREATE OR REPLACE FUNCTION app.save_restaurant_profile(p_name text, p_legal_name text, p_address text, p_phone text, p_gstin text, p_fssai text, p_bill_footer text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  clean_name text := nullif(btrim(coalesce(p_name, '')), '');
  clean_legal text := nullif(btrim(coalesce(p_legal_name, '')), '');
  clean_address text := nullif(btrim(coalesce(p_address, '')), '');
  -- Spaces and hyphens are ignored: '+91 98765-43210' is fine.
  clean_phone text := nullif(regexp_replace(coalesce(p_phone, ''), '[[:space:]-]', '', 'g'), '');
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
  -- An Indian 10-digit mobile number, optionally prefixed +91. Stored as
  -- the 10 digits.
  if clean_phone is not null and clean_phone !~ '^(\+91)?[6-9][0-9]{9}$' then
    raise exception 'Enter a 10-digit Indian mobile number' using errcode = '23514';
  end if;
  clean_phone := right(clean_phone, 10);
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
$function$;

-- >>> 20261202161000_bulk_bills_phone.sql
-- Bulk reprints (Admin -> Reports -> Bills) carry the restaurant phone too,
-- so a reprinted bill has the same header as the one printed at the till.

CREATE OR REPLACE FUNCTION app.bulk_settled_bills(p_from date, p_to date, p_terminal_id uuid, p_staff_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  restaurant public.restaurants%rowtype;
  result_count bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a date range' using errcode = '23514';
  end if;
  select * into restaurant from public.restaurants where id = actor.restaurant_id;
  select count(*) into result_count
  from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
  return jsonb_build_object(
    'restaurantName', restaurant.name,
    'legalName', restaurant.legal_name,
    'gstin', restaurant.gstin,
    'fssai', restaurant.fssai_no,
    'address', restaurant.address,
    'phone', restaurant.phone,
    'totalCount', result_count,
    'shown', least(result_count, 100),
    'bills', coalesce((
      select jsonb_agg(page.item order by page.item->>'businessDate' desc, page.item->>'billNo' desc)
      from (
        select jsonb_build_object(
          'billId', settled.bill_id,
          'billNo', settled.bill_no,
          'businessDate', settled.business_date,
          'orderType', settled.order_type,
          'tableName', tbl.name,
          'note', bill.note,
          'subtotalPaise', bill.subtotal_paise,
          'roundOffPaise', bill.round_off_paise,
          'totalPaise', settled.total_paise,
          'discountPaise', settled.discount_paise,
          'taxBreakup', settled.tax_breakup,
          'lines', coalesce((
            select jsonb_agg(jsonb_build_object(
              'kind', line.kind,
              'name', line.item_name,
              'variant', line.variant_name,
              'note', line.note,
              'qty', line.qty,
              'amountPaise', line.line_total_paise
            ) order by line.sort_order)
            from public.bill_lines as line
            where line.bill_id = settled.bill_id
          ), '[]'::jsonb),
          'payments', coalesce((
            select jsonb_agg(jsonb_build_object(
              'id', pay.id,
              'method', pay.method,
              'amountPaise', pay.amount_paise,
              'providerPaymentId', pay.provider_payment_id
            ) order by pay.created_at)
            from public.payments as pay
            where pay.bill_id = settled.bill_id
              and pay.status = 'captured'
          ), '[]'::jsonb)
        ) as item
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        join public.bills as bill on bill.id = settled.bill_id
        left join public.dining_tables as tbl on tbl.id = bill.table_id
        order by settled.business_date desc, settled.bill_no desc
        limit 100
      ) as page
    ), '[]'::jsonb)
  );
end;
$function$;