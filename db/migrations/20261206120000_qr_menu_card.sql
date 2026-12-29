-- Guest menu: the same Menu-tab rows, including a photo and items that are
-- marked unavailable (the page greys those out). Inactive items stay hidden.
-- The order view also returns the bill number the guest is shown.

CREATE OR REPLACE FUNCTION app.customer_menu(p_qr_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  seated public.dining_tables%rowtype;
  restaurant public.restaurants%rowtype;
  items jsonb;
begin
  seated := app.customer_table(p_qr_token);
  select * into restaurant from public.restaurants where id = seated.restaurant_id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', item.id,
    'name', item.name,
    'diet', item.diet,
    'categoryName', category.name,
    'available', item.available,
    'imagePath', case
      when item.image_path ~ '^[A-Za-z0-9_./-]+$' then item.image_path
      else null
    end,
    'variants', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', variant.id,
        'name', variant.name,
        'pricePaise', app.menu_price_paise(
          item.restaurant_id, 'dine_in', variant.id, null, variant.price_paise,
          seated.floor_id
        )
      ) order by variant.sort_order, variant.name), '[]'::jsonb)
      from public.menu_item_variants as variant
      where variant.item_id = item.id
        and variant.restaurant_id = item.restaurant_id
        and variant.active
    ),
    'addons', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', addon.id,
        'name', addon.name,
        'groupName', addon_group.name,
        'minSelect', addon_group.min_select,
        'maxSelect', addon_group.max_select,
        'pricePaise', app.menu_price_paise(
          item.restaurant_id, 'dine_in', null, addon.id, addon.price_paise,
          seated.floor_id
        )
      ) order by addon_group.name, addon.name), '[]'::jsonb)
      from public.addon_groups as addon_group
      join public.addons as addon on addon.group_id = addon_group.id
      where addon_group.item_id = item.id
        and addon_group.restaurant_id = item.restaurant_id
        and addon_group.active
        and addon.active
    )
  ) order by category.name, item.name), '[]'::jsonb)
  into items
  from public.menu_items as item
  left join public.menu_categories as category on category.id = item.category_id
  where item.restaurant_id = seated.restaurant_id
    and item.active;

  return jsonb_build_object(
    'tableName', seated.name,
    'floorName', (
      select room.name from public.floors as room where room.id = seated.floor_id
    ),
    'restaurantName', restaurant.name,
    'primary', case
      when restaurant.brand->>'primary' ~ '^#[0-9A-Fa-f]{6}$'
        then restaurant.brand->>'primary'
      else null
    end,
    'logo', case
      when restaurant.logo_path ~ '^[A-Za-z0-9_./-]+$' then restaurant.logo_path
      else null
    end,
    'razorpay', app.razorpay_enabled(restaurant.id),
    'needsApproval', restaurant.approve_customer_orders,
    'items', items
  );
end;
$function$;

CREATE OR REPLACE FUNCTION app.customer_order_view(p_order public.customer_orders)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  bill public.bills%rowtype;
  kitchen text;
  lines jsonb;
begin
  select * into bill from public.bills where id = p_order.bill_id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', line.item_name,
    'variant', line.variant_name,
    'qty', line.qty,
    'lineTotalPaise', line.line_total_paise
  ) order by line.sort_order), '[]'::jsonb)
  into lines
  from public.bill_lines as line
  where line.customer_order_id = p_order.id
    and line.kind = 'item';
  kitchen := app.derive_bill_kitchen_status(bill.id)::text;
  return jsonb_build_object(
    'orderRef', p_order.order_ref,
    'billNo', bill.bill_no,
    'state', case
      when bill.status = 'settled' then 'settled'
      when p_order.status = 'waiting' then 'waiting'
      when kitchen is null then 'received'
      else kitchen
    end,
    'totalPaise', bill.total_paise,
    'lines', lines,
    'canRate', bill.status = 'settled' and not exists (
      select 1 from public.bill_feedback as feedback where feedback.bill_id = bill.id
    ),
    'rated', exists (
      select 1 from public.bill_feedback as feedback where feedback.bill_id = bill.id
    )
  );
end;
$function$;
