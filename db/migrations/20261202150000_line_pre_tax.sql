-- Each item line in a composed bill (and so in preview_bill quotes) now
-- carries pre_tax_paise: the line's amount before discount and GST. The
-- item lines' pre_tax_paise add up to subtotal_paise, so the POS can show
-- line amounts that sum to the Subtotal without doing tax maths itself.
-- Only an extra key is added; totals, tax and stored bill lines are
-- unchanged (callers read named keys).

CREATE OR REPLACE FUNCTION app.compose_bill(p_restaurant_id uuid, p_role staff_role, p_item_lines jsonb, p_discount_ids uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  lines jsonb := '[]'::jsonb;
  line jsonb;
  index integer;
  gross bigint;
  pre_tax bigint;
  rate integer;
  subtotal bigint := 0;
  rule public.discount_rules%rowtype;
  rule_id uuid;
  base bigint;
  disc bigint;
  share bigint;
  remaining bigint;
  match_count integer;
  seen integer;
  discount bigint := 0;
  taxable bigint;
  tax bigint;
  tax_sum bigint := 0;
  items_total bigint := 0;
  service bigint;
  packaging bigint;
  exact bigint;
  remainder bigint;
  round_off bigint;
  cgst bigint;
  sgst bigint;
  igst bigint;
  mode public.gst_mode;
  service_bp integer;
  output_lines jsonb := '[]'::jsonb;
  sort_order integer := 0;
begin
  if p_item_lines is null or jsonb_typeof(p_item_lines) <> 'array' or jsonb_array_length(p_item_lines) = 0 then
    raise exception 'Add at least one item' using errcode = '22023';
  end if;

  for line in select value from jsonb_array_elements(p_item_lines)
  loop
    gross := (
      (line->>'unit_price_paise')::bigint + coalesce((line->>'addon_unit_paise')::bigint, 0)
    ) * (line->>'qty')::integer;
    rate := (line->>'tax_rate_bp')::integer;
    if coalesce((line->>'tax_inclusive')::boolean, false) then
      pre_tax := gross - app.round_div(gross * rate, 10000 + rate);
    else
      pre_tax := gross;
    end if;
    line := line || jsonb_build_object('pre_tax_paise', pre_tax, 'line_discount_paise', 0);
    lines := lines || jsonb_build_array(line);
    subtotal := subtotal + pre_tax;
  end loop;

  foreach rule_id in array coalesce(p_discount_ids, '{}'::uuid[])
  loop
    select * into rule
    from public.discount_rules
    where id = rule_id
      and restaurant_id = p_restaurant_id
      and active;
    if rule.id is null then
      raise exception 'Discount was not found' using errcode = 'P0002';
    end if;

    base := 0;
    match_count := 0;
    for index in 0 .. jsonb_array_length(lines) - 1
    loop
      line := lines -> index;
      if rule.scope = 'bill'
        or (rule.scope = 'item' and (line->>'menu_item_id')::uuid = rule.menu_item_id)
        or (rule.scope = 'category' and (line->>'category_id')::uuid is not distinct from rule.category_id)
      then
        base := base + (line->>'pre_tax_paise')::bigint;
        match_count := match_count + 1;
      end if;
    end loop;
    if rule.scope <> 'bill' and match_count = 0 then
      raise exception 'Discount does not apply to these items' using errcode = 'P0002';
    end if;
    disc := app.discount_paise(rule.id, base, p_role);
    if disc <= 0 then
      continue;
    end if;

    remaining := disc;
    seen := 0;
    for index in 0 .. jsonb_array_length(lines) - 1
    loop
      line := lines -> index;
      if not (
        rule.scope = 'bill'
        or (rule.scope = 'item' and (line->>'menu_item_id')::uuid = rule.menu_item_id)
        or (rule.scope = 'category' and (line->>'category_id')::uuid is not distinct from rule.category_id)
      ) then
        continue;
      end if;
      seen := seen + 1;
      if seen = match_count then
        share := remaining;
      else
        share := (disc * (line->>'pre_tax_paise')::bigint) / base;
        remaining := remaining - share;
      end if;
      line := jsonb_set(
        line,
        '{line_discount_paise}',
        to_jsonb((line->>'line_discount_paise')::bigint + share)
      );
      lines := jsonb_set(lines, array[index::text], line);
    end loop;
  end loop;

  discount := 0;
  for index in 0 .. jsonb_array_length(lines) - 1
  loop
    discount := discount + (lines -> index ->> 'line_discount_paise')::bigint;
  end loop;
  if discount > subtotal then
    remaining := discount - subtotal;
    for index in reverse jsonb_array_length(lines) - 1 .. 0
    loop
      exit when remaining <= 0;
      line := lines -> index;
      share := least(remaining, (line->>'line_discount_paise')::bigint);
      line := jsonb_set(
        line,
        '{line_discount_paise}',
        to_jsonb((line->>'line_discount_paise')::bigint - share)
      );
      lines := jsonb_set(lines, array[index::text], line);
      remaining := remaining - share;
    end loop;
    discount := subtotal;
  end if;

  for index in 0 .. jsonb_array_length(lines) - 1
  loop
    line := lines -> index;
    taxable := (line->>'pre_tax_paise')::bigint - (line->>'line_discount_paise')::bigint;
    rate := (line->>'tax_rate_bp')::integer;
    tax := app.round_div(taxable * rate, 10000);
    line := line || jsonb_build_object('tax_paise', tax, 'line_total_paise', taxable + tax);
    lines := jsonb_set(lines, array[index::text], line);
    tax_sum := tax_sum + tax;
    items_total := items_total + taxable + tax;
    sort_order := sort_order + 1;
    output_lines := output_lines || jsonb_build_array(
      jsonb_build_object(
        'id', line->'id',
        'kind', 'item',
        'menu_item_id', line->'menu_item_id',
        'variant_id', line->'variant_id',
        'category_id', line->'category_id',
        'item_name', line->>'item_name',
        'variant_name', line->>'variant_name',
        'addon_snapshot', line->'addon_snapshot',
        'qty', (line->>'qty')::integer,
        'unit_price_paise', (line->>'unit_price_paise')::bigint,
        'tax_rate_bp', rate,
        'tax_inclusive', coalesce((line->>'tax_inclusive')::boolean, false),
        'pre_tax_paise', (line->>'pre_tax_paise')::bigint,
        'line_discount_paise', (line->>'line_discount_paise')::bigint,
        'tax_paise', tax,
        'line_total_paise', taxable + tax,
        'sort_order', sort_order
      )
    );
  end loop;

  select restaurant.service_charge_bp, restaurant.packaging_charge_paise, restaurant.gst_mode
  into service_bp, packaging, mode
  from public.restaurants as restaurant
  where restaurant.id = p_restaurant_id;
  service := app.round_div((subtotal - discount) * service_bp, 10000);

  if service > 0 then
    sort_order := sort_order + 1;
    output_lines := output_lines || jsonb_build_array(
      jsonb_build_object(
        'kind', 'service',
        'item_name', 'Service charge',
        'variant_name', '',
        'addon_snapshot', '[]'::jsonb,
        'qty', 1,
        'unit_price_paise', service,
        'tax_rate_bp', 0,
        'tax_inclusive', false,
        'line_discount_paise', 0,
        'tax_paise', 0,
        'line_total_paise', service,
        'sort_order', sort_order
      )
    );
  end if;
  if packaging > 0 then
    sort_order := sort_order + 1;
    output_lines := output_lines || jsonb_build_array(
      jsonb_build_object(
        'kind', 'packaging',
        'item_name', 'Packaging',
        'variant_name', '',
        'addon_snapshot', '[]'::jsonb,
        'qty', 1,
        'unit_price_paise', packaging,
        'tax_rate_bp', 0,
        'tax_inclusive', false,
        'line_discount_paise', 0,
        'tax_paise', 0,
        'line_total_paise', packaging,
        'sort_order', sort_order
      )
    );
  end if;

  exact := items_total + service + packaging;
  remainder := exact % 100;
  if remainder >= 50 then
    round_off := 100 - remainder;
  else
    round_off := -remainder;
  end if;
  sort_order := sort_order + 1;
  output_lines := output_lines || jsonb_build_array(
    jsonb_build_object(
      'kind', 'round_off',
      'item_name', 'Round off',
      'variant_name', '',
      'addon_snapshot', '[]'::jsonb,
      'qty', 1,
      'unit_price_paise', round_off,
      'tax_rate_bp', 0,
      'tax_inclusive', false,
      'line_discount_paise', 0,
      'tax_paise', 0,
      'line_total_paise', round_off,
      'sort_order', sort_order
    )
  );

  if mode = 'igst' then
    igst := tax_sum;
    cgst := 0;
    sgst := 0;
  else
    cgst := tax_sum / 2;
    sgst := tax_sum - cgst;
    igst := 0;
  end if;

  return jsonb_build_object(
    'subtotal_paise', subtotal,
    'discount_paise', discount,
    'tax_breakup', jsonb_build_object(
      'taxable_paise', subtotal - discount,
      'cgst_paise', cgst,
      'sgst_paise', sgst,
      'igst_paise', igst,
      'service_paise', service,
      'packaging_paise', packaging
    ),
    'round_off_paise', round_off,
    'total_paise', exact + round_off,
    'lines', output_lines
  );
end;
$function$;
