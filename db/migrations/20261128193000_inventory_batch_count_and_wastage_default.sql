-- Batch physical stock count RPC (single atomic transaction) and most-used wastage reason default in inventory_snapshot.

create or replace function app.record_stock_counts_batch(
  p_entries jsonb,
  p_note text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  item public.inventory_items%rowtype;
  entry jsonb;
  counted numeric;
  on_hand_qty numeric;
  variance numeric;
  clean_note text := btrim(coalesce(p_note, ''));
  saved_count integer := 0;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role
  );
  if char_length(clean_note) > 500 then
    raise exception 'Note is too long' using errcode = '22023';
  end if;
  if p_entries is null or jsonb_typeof(p_entries) <> 'array' or jsonb_array_length(p_entries) = 0 then
    raise exception 'Enter the counted quantity' using errcode = '22023';
  end if;

  for entry in
    select value
    from jsonb_array_elements(p_entries)
    order by value->>'itemId'
  loop
    counted := app.parse_qty(entry->>'counted', 'nonnegative');
    item := app.lock_item((entry->>'itemId')::uuid, actor.restaurant_id);
    on_hand_qty := app.stock_on_hand(item.id);
    variance := counted - on_hand_qty;

    insert into public.stock_counts (
      restaurant_id, item_id, system_qty, counted_qty, variance_qty, note, created_by
    )
    values (
      item.restaurant_id,
      item.id,
      on_hand_qty,
      counted,
      variance,
      nullif(clean_note, ''),
      actor.user_id
    );

    if variance <> 0 then
      insert into public.stock_movements (
        restaurant_id, item_id, movement_type, qty, reason, created_by
      )
      values (
        item.restaurant_id,
        item.id,
        'count',
        variance,
        coalesce(nullif(clean_note, ''), 'Physical count'),
        actor.user_id
      );
      perform app.note_low_stock(item.id, variance);
    end if;

    saved_count := saved_count + 1;
  end loop;

  return jsonb_build_object('ok', true, 'count', saved_count);
end;
$$;

create or replace function app.inventory_snapshot()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  top_reason text;
  result jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  );

  select reason into top_reason
  from (
    select reason
    from public.stock_wastage
    where restaurant_id = actor.restaurant_id
    union all
    select reason
    from public.wastage_requests
    where restaurant_id = actor.restaurant_id
  ) as events
  group by reason
  order by count(*) desc, reason asc
  limit 1;

  select jsonb_build_object(
    'defaultWastageReason', coalesce(top_reason, 'spoilage'),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', item.id,
        'name', item.name,
        'itemType', item.item_type,
        'baseUnit', item.base_unit,
        'purchaseUnit', item.purchase_unit,
        'conversionFactor', app.qty_text(item.conversion_factor),
        'onHand', app.qty_text(coalesce(hand.on_hand, 0)),
        'minLevel', app.qty_text(item.min_level),
        'avgCostPaise', item.avg_cost_paise,
        'low', coalesce(hand.on_hand, 0) < item.min_level
      ) order by item.name)
      from public.inventory_items as item
      left join public.inventory_on_hand as hand on hand.item_id = item.id
      where item.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb),
    'counts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', counted.id,
        'itemName', item.name,
        'baseUnit', item.base_unit,
        'systemQty', app.qty_text(counted.system_qty),
        'countedQty', app.qty_text(counted.counted_qty),
        'varianceQty', app.qty_text(counted.variance_qty),
        'note', coalesce(counted.note, '')
      ) order by counted.created_at desc)
      from (
        select *
        from public.stock_counts
        where restaurant_id = actor.restaurant_id
        order by created_at desc
        limit 20
      ) as counted
      join public.inventory_items as item on item.id = counted.item_id
    ), '[]'::jsonb),
    'wastageByReason', coalesce((
      select jsonb_agg(jsonb_build_object(
        'reason', rolled.reason,
        'qty', app.qty_text(rolled.qty),
        'costPaise', rolled.cost_paise
      ) order by rolled.reason)
      from (
        select reason, sum(qty_base) as qty, sum(cost_paise) as cost_paise
        from public.stock_wastage
        where restaurant_id = actor.restaurant_id
        group by reason
      ) as rolled
    ), '[]'::jsonb),
    'pending', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', request.id,
        'itemName', item.name,
        'baseUnit', item.base_unit,
        'qty', app.qty_text(request.qty_base),
        'reason', request.reason,
        'costPaise', request.cost_paise,
        'note', coalesce(request.note, ''),
        'hasPhoto', request.photo_path is not null
      ) order by request.created_at)
      from public.wastage_requests as request
      join public.inventory_items as item on item.id = request.item_id
      where request.restaurant_id = actor.restaurant_id
        and request.status = 'pending'
    ), '[]'::jsonb)
  )
  into result;
  return result;
end;
$$;

revoke all on function app.record_stock_counts_batch(jsonb, text) from public, anon;
grant execute on function app.record_stock_counts_batch(jsonb, text) to authenticated, service_role;
