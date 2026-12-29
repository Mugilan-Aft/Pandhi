create or replace function app.post_goods_receipt(
  p_order_id uuid,
  p_lines jsonb,
  p_client_key text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  po public.purchase_orders%rowtype;
  existing_id uuid;
  grn_id uuid;
  grn_no text;
  receipt_line record;
  line_cost bigint;
  seen integer := 0;
  order_total bigint;
begin
  actor := app.purchasing_actor();
  if p_client_key is null or char_length(pg_catalog.btrim(p_client_key)) < 8 then
    raise exception 'A receipt key is required' using errcode = '22023';
  end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one line' using errcode = '22023';
  end if;
  if (
    select count(*) from jsonb_array_elements(p_lines)
  ) <> (
    select count(distinct value->>'lineId') from jsonb_array_elements(p_lines)
  ) then
    raise exception 'Each order line can be received once' using errcode = '22023';
  end if;
  select id
  into existing_id
  from public.goods_receipts
  where restaurant_id = actor.restaurant_id
    and client_key = pg_catalog.btrim(p_client_key);
  if existing_id is not null then
    return jsonb_build_object('ok', true, 'goodsReceiptId', existing_id);
  end if;
  select *
  into po
  from public.purchase_orders
  where id = p_order_id
    and restaurant_id = actor.restaurant_id
  for update;
  if po.id is null then
    raise exception 'This order was not found' using errcode = 'P0002';
  end if;
  if po.status = 'draft' then
    raise exception 'Send the order before receiving it' using errcode = '22023';
  end if;
  if po.status = 'closed' then
    raise exception 'This order is closed' using errcode = '22023';
  end if;
  grn_no := app.next_doc_no(actor.restaurant_id, 'GRN');
  insert into public.goods_receipts (
    restaurant_id,
    purchase_order_id,
    vendor_id,
    grn_no,
    client_key,
    created_by
  )
  values (
    actor.restaurant_id,
    po.id,
    po.vendor_id,
    grn_no,
    pg_catalog.btrim(p_client_key),
    actor.user_id
  )
  returning id into grn_id;
  for receipt_line in
    select
      line.id as line_id,
      line.item_id,
      line.qty_purchase as ordered_qty,
      line.received_qty,
      parsed.purchase_qty,
      parsed.unit_cost
    from public.purchase_order_lines as line
    join (
      select
        (value->>'lineId')::uuid as line_id,
        app.parse_qty(value->>'qty', 'positive') as purchase_qty,
        (value->>'unitCostPaise')::bigint as unit_cost
      from jsonb_array_elements(p_lines)
    ) as parsed on parsed.line_id = line.id
    where line.purchase_order_id = po.id
      and line.restaurant_id = actor.restaurant_id
    order by line.item_id
    for update of line
  loop
    if receipt_line.unit_cost is null or receipt_line.unit_cost < 0 then
      raise exception 'Enter a cost' using errcode = '22023';
    end if;
    if receipt_line.purchase_qty > receipt_line.ordered_qty - receipt_line.received_qty then
      raise exception 'That quantity is more than the order has left'
        using errcode = '22023';
    end if;
    line_cost := app.line_total_paise(receipt_line.purchase_qty, receipt_line.unit_cost);
    perform app.apply_purchase_in(
      receipt_line.item_id,
      actor.restaurant_id,
      receipt_line.purchase_qty,
      line_cost,
      actor.user_id,
      'Goods receipt ' || grn_no,
      null
    );
    insert into public.goods_receipt_lines (
      restaurant_id,
      goods_receipt_id,
      purchase_order_line_id,
      item_id,
      qty_purchase,
      unit_cost_paise,
      line_total_paise
    )
    values (
      actor.restaurant_id,
      grn_id,
      receipt_line.line_id,
      receipt_line.item_id,
      receipt_line.purchase_qty,
      receipt_line.unit_cost,
      line_cost
    );
    update public.purchase_order_lines
    set received_qty = received_qty + receipt_line.purchase_qty
    where id = receipt_line.line_id;
    insert into public.vendor_price_history (
      restaurant_id,
      vendor_id,
      item_id,
      unit_cost_paise,
      qty_purchase,
      kind,
      purchase_order_id,
      goods_receipt_id
    )
    values (
      actor.restaurant_id,
      po.vendor_id,
      receipt_line.item_id,
      receipt_line.unit_cost,
      receipt_line.purchase_qty,
      'receipt',
      po.id,
      grn_id
    );
    seen := seen + 1;
  end loop;
  if seen <> jsonb_array_length(p_lines) then
    raise exception 'This order line was not found' using errcode = 'P0002';
  end if;
  select coalesce(sum(line.line_total_paise), 0)
  into order_total
  from public.goods_receipt_lines as line
  where line.goods_receipt_id = grn_id;
  update public.goods_receipts
  set total_paise = order_total
  where id = grn_id;
  if not exists (
    select 1
    from public.purchase_order_lines as line
    where line.purchase_order_id = po.id
      and line.received_qty < line.qty_purchase
  ) then
    update public.purchase_orders
    set status = 'closed'
    where id = po.id;
  else
    update public.purchase_orders
    set status = 'partially_received'
    where id = po.id;
  end if;
  return jsonb_build_object('ok', true, 'goodsReceiptId', grn_id);
end;
$$;

create or replace function app.return_purchase(
  p_line_id uuid,
  p_qty text,
  p_reason text,
  p_client_key text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  receipt_line public.goods_receipt_lines%rowtype;
  vendor_id uuid;
  existing_id uuid;
  purchase_qty numeric;
  clean_reason text;
  line_cost bigint;
begin
  actor := app.purchasing_actor();
  clean_reason := pg_catalog.btrim(coalesce(p_reason, ''));
  if char_length(clean_reason) < 1 or char_length(clean_reason) > 200 then
    raise exception 'A reason is required' using errcode = '22023';
  end if;
  if p_client_key is null or char_length(pg_catalog.btrim(p_client_key)) < 8 then
    raise exception 'A receipt key is required' using errcode = '22023';
  end if;
  select id
  into existing_id
  from public.purchase_returns
  where restaurant_id = actor.restaurant_id
    and client_key = pg_catalog.btrim(p_client_key);
  if existing_id is not null then
    return jsonb_build_object('ok', true, 'purchaseReturnId', existing_id);
  end if;
  select *
  into receipt_line
  from public.goods_receipt_lines
  where id = p_line_id
    and restaurant_id = actor.restaurant_id
  for update;
  if receipt_line.id is null then
    raise exception 'This receipt line was not found' using errcode = 'P0002';
  end if;
  purchase_qty := app.parse_qty(p_qty, 'positive');
  if purchase_qty > receipt_line.qty_purchase - receipt_line.qty_returned then
    raise exception 'That quantity is more than this receipt has left'
      using errcode = '22023';
  end if;
  select receipt.vendor_id
  into vendor_id
  from public.goods_receipts as receipt
  where receipt.id = receipt_line.goods_receipt_id;
  line_cost := app.line_total_paise(purchase_qty, receipt_line.unit_cost_paise);
  perform app.apply_purchase_out(
    receipt_line.item_id,
    actor.restaurant_id,
    purchase_qty,
    line_cost,
    actor.user_id,
    clean_reason,
    receipt_line.location_id
  );
  update public.goods_receipt_lines
  set qty_returned = qty_returned + purchase_qty
  where id = receipt_line.id;
  insert into public.purchase_returns (
    restaurant_id,
    vendor_id,
    goods_receipt_line_id,
    item_id,
    qty_purchase,
    unit_cost_paise,
    cost_paise,
    reason,
    client_key,
    location_id,
    created_by
  )
  values (
    actor.restaurant_id,
    vendor_id,
    receipt_line.id,
    receipt_line.item_id,
    purchase_qty,
    receipt_line.unit_cost_paise,
    line_cost,
    clean_reason,
    pg_catalog.btrim(p_client_key),
    receipt_line.location_id,
    actor.user_id
  );
  insert into public.vendor_price_history (
    restaurant_id,
    vendor_id,
    item_id,
    unit_cost_paise,
    qty_purchase,
    kind,
    goods_receipt_id
  )
  values (
    actor.restaurant_id,
    vendor_id,
    receipt_line.item_id,
    receipt_line.unit_cost_paise,
    purchase_qty,
    'return',
    receipt_line.goods_receipt_id
  );
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function app.purchasing_snapshot()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  zone text;
begin
  actor := app.purchasing_actor();
  select restaurant.timezone
  into zone
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id;
  return jsonb_build_object(
    'vendors', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'id', vendor.id,
          'name', vendor.name,
          'gstin', coalesce(vendor.gstin, ''),
          'paymentTermsDays', vendor.payment_terms_days,
          'active', vendor.active,
          'contactName', coalesce(contact.name, ''),
          'phone', coalesce(contact.phone, ''),
          'email', coalesce(contact.email, '')
        )
        order by vendor.name
      )
      from public.vendors as vendor
      left join lateral (
        select contact.name, contact.phone, contact.email
        from public.vendor_contacts as contact
        where contact.vendor_id = vendor.id
        order by contact.created_at
        limit 1
      ) as contact on true
      where vendor.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb),
    'items', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'id', item.id,
          'name', item.name,
          'purchaseUnit', item.purchase_unit
        )
        order by item.name
      )
      from public.inventory_items as item
      where item.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb),
    'orders', coalesce((
      select jsonb_agg(row_payload order by sort_at desc)
      from (
        select
          po.created_at as sort_at,
          jsonb_build_object(
            'id', po.id,
            'poNo', po.po_no,
            'vendorId', po.vendor_id,
            'vendorName', vendor.name,
            'status', po.status,
            'totalPaise', po.total_paise,
            'orderedOn', to_char(
              coalesce(po.ordered_at, po.created_at) at time zone zone,
              'YYYY-MM-DD'
            )
          ) as row_payload
        from public.purchase_orders as po
        join public.vendors as vendor on vendor.id = po.vendor_id
        where po.restaurant_id = actor.restaurant_id
        order by po.created_at desc
        limit 100
      ) as recent
    ), '[]'::jsonb),
    'openLines', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'orderId', po.id,
          'poNo', po.po_no,
          'lineId', line.id,
          'itemId', line.item_id,
          'itemName', item.name,
          'purchaseUnit', item.purchase_unit,
          'orderedQty', app.qty_text(line.qty_purchase),
          'receivedQty', app.qty_text(line.received_qty),
          'remainingQty', app.qty_text(line.qty_purchase - line.received_qty),
          'unitCostPaise', line.unit_cost_paise
        )
        order by po.po_no, item.name
      )
      from public.purchase_order_lines as line
      join public.purchase_orders as po on po.id = line.purchase_order_id
      join public.inventory_items as item on item.id = line.item_id
      where line.restaurant_id = actor.restaurant_id
        and po.status in ('sent', 'partially_received')
        and line.received_qty < line.qty_purchase
    ), '[]'::jsonb),
    'receipts', coalesce((
      select jsonb_agg(row_payload order by sort_at desc)
      from (
        select
          receipt.received_at as sort_at,
          jsonb_build_object(
            'id', receipt.id,
            'grnNo', receipt.grn_no,
            'poNo', po.po_no,
            'vendorName', vendor.name,
            'totalPaise', receipt.total_paise
          ) as row_payload
        from public.goods_receipts as receipt
        join public.purchase_orders as po on po.id = receipt.purchase_order_id
        join public.vendors as vendor on vendor.id = receipt.vendor_id
        where receipt.restaurant_id = actor.restaurant_id
        order by receipt.received_at desc
        limit 100
      ) as recent
    ), '[]'::jsonb),
    'returnLines', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'lineId', line.id,
          'grnNo', receipt.grn_no,
          'itemName', item.name,
          'purchaseUnit', item.purchase_unit,
          'receivedQty', app.qty_text(line.qty_purchase),
          'returnedQty', app.qty_text(line.qty_returned),
          'remainingQty', app.qty_text(line.qty_purchase - line.qty_returned),
          'unitCostPaise', line.unit_cost_paise
        )
        order by receipt.grn_no, item.name
      )
      from public.goods_receipt_lines as line
      join public.goods_receipts as receipt on receipt.id = line.goods_receipt_id
      join public.inventory_items as item on item.id = line.item_id
      where line.restaurant_id = actor.restaurant_id
        and line.qty_returned < line.qty_purchase
    ), '[]'::jsonb),
    'history', coalesce((
      select jsonb_agg(row_payload order by sort_at desc)
      from (
        select
          history.created_at as sort_at,
          jsonb_build_object(
            'id', history.id,
            'vendorId', history.vendor_id,
            'vendorName', vendor.name,
            'itemName', item.name,
            'unitCostPaise', history.unit_cost_paise,
            'qty', app.qty_text(history.qty_purchase),
            'kind', history.kind,
            'recordedOn', to_char(history.created_at at time zone zone, 'YYYY-MM-DD')
          ) as row_payload
        from public.vendor_price_history as history
        join public.vendors as vendor on vendor.id = history.vendor_id
        join public.inventory_items as item on item.id = history.item_id
        where history.restaurant_id = actor.restaurant_id
        order by history.created_at desc
        limit 100
      ) as recent
    ), '[]'::jsonb),
    'returns', coalesce((
      select jsonb_agg(row_payload order by sort_at desc)
      from (
        select
          purchase_return.created_at as sort_at,
          jsonb_build_object(
            'id', purchase_return.id,
            'grnNo', receipt.grn_no,
            'itemName', item.name,
            'qty', app.qty_text(purchase_return.qty_purchase),
            'costPaise', purchase_return.cost_paise,
            'reason', purchase_return.reason
          ) as row_payload
        from public.purchase_returns as purchase_return
        join public.goods_receipt_lines as line
          on line.id = purchase_return.goods_receipt_line_id
        join public.goods_receipts as receipt on receipt.id = line.goods_receipt_id
        join public.inventory_items as item on item.id = purchase_return.item_id
        where purchase_return.restaurant_id = actor.restaurant_id
        order by purchase_return.created_at desc
        limit 100
      ) as recent
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function app.purchasing_actor() from public, anon, authenticated, service_role;
revoke all on function app.line_total_paise(numeric, bigint) from public, anon, authenticated, service_role;
revoke all on function app.next_doc_no(uuid, text) from public, anon, authenticated, service_role;
revoke all on function app.apply_purchase_in(uuid, uuid, numeric, bigint, uuid, text, uuid) from public, anon, authenticated, service_role;
revoke all on function app.apply_purchase_out(uuid, uuid, numeric, bigint, uuid, text, uuid) from public, anon, authenticated, service_role;

revoke all on function app.receive_stock(uuid, text, bigint) from public, anon;
revoke all on function app.save_vendor(text, text, integer, text, text, text, uuid) from public, anon;
revoke all on function app.save_purchase_order(uuid, jsonb, text, uuid) from public, anon;
revoke all on function app.send_purchase_order(uuid) from public, anon;
revoke all on function app.close_purchase_order(uuid) from public, anon;
revoke all on function app.post_goods_receipt(uuid, jsonb, text) from public, anon;
revoke all on function app.return_purchase(uuid, text, text, text) from public, anon;
revoke all on function app.purchase_order_document(uuid) from public, anon;
revoke all on function app.purchasing_snapshot() from public, anon;

grant execute on function app.save_vendor(text, text, integer, text, text, text, uuid) to authenticated;
grant execute on function app.save_purchase_order(uuid, jsonb, text, uuid) to authenticated;
grant execute on function app.send_purchase_order(uuid) to authenticated;
grant execute on function app.close_purchase_order(uuid) to authenticated;
grant execute on function app.post_goods_receipt(uuid, jsonb, text) to authenticated;
grant execute on function app.return_purchase(uuid, text, text, text) to authenticated;
grant execute on function app.purchase_order_document(uuid) to authenticated;
grant execute on function app.purchasing_snapshot() to authenticated;

notify pgrst, 'reload schema';

insert into public.vendors (
  id, restaurant_id, name, gstin, payment_terms_days
)
select seed.id, seed.restaurant_id, seed.name, seed.gstin, 7
from (
  values
    (
      '11111111-1111-4111-8111-11111111f401'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'Harbour Dairy',
      '29AABCH1234A1Z5'
    ),
    (
      '22222222-2222-4222-8222-22222222f401'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'Test Dairy',
      '27AABCT1234A1Z5'
    )
) as seed (id, restaurant_id, name, gstin)
where exists (
  select 1 from public.restaurants as restaurant
  where restaurant.id = seed.restaurant_id
)
on conflict (id) do nothing;

insert into public.vendor_contacts (
  id, restaurant_id, vendor_id, name, phone, email, label
)
select
  seed.id, seed.restaurant_id, seed.vendor_id, seed.contact_name, seed.phone, seed.email, 'orders'
from (
  values
    (
      '11111111-1111-4111-8111-11111111f411'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f401'::uuid,
      'Asha Rao',
      '9000000101',
      'orders@harbour-dairy.example.test'
    ),
    (
      '22222222-2222-4222-8222-22222222f411'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f401'::uuid,
      'Ravi Shah',
      '9000000102',
      'orders@test-dairy.example.test'
    )
) as seed (id, restaurant_id, vendor_id, contact_name, phone, email)
where exists (
  select 1 from public.vendors as vendor where vendor.id = seed.vendor_id
)
on conflict (id) do nothing;

insert into public.purchase_orders (
  id, restaurant_id, vendor_id, po_no, status, total_paise, notes, ordered_at, client_key, created_by
)
select
  seed.id,
  seed.restaurant_id,
  seed.vendor_id,
  seed.po_no,
  'closed',
  20000,
  'Opening purchase',
  '2026-11-24T12:00:00Z'::timestamptz,
  seed.client_key,
  seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f421'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f401'::uuid,
      'HC-PO-0001',
      'seed-harbour-po-1',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f421'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f401'::uuid,
      'TC-PO-0001',
      'seed-test-po-1',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, vendor_id, po_no, client_key, created_by)
where exists (
  select 1 from public.vendors as vendor where vendor.id = seed.vendor_id
)
on conflict (id) do nothing;

insert into public.purchase_order_lines (
  id, restaurant_id, purchase_order_id, item_id, qty_purchase, received_qty,
  unit_cost_paise, line_total_paise
)
select
  seed.id, seed.restaurant_id, seed.purchase_order_id, seed.item_id,
  100, 100, 200, 20000
from (
  values
    (
      '11111111-1111-4111-8111-11111111f431'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f421'::uuid,
      '11111111-1111-4111-8111-11111111f302'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f431'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f421'::uuid,
      '22222222-2222-4222-8222-22222222f302'::uuid
    )
) as seed (id, restaurant_id, purchase_order_id, item_id)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.goods_receipts (
  id, restaurant_id, purchase_order_id, vendor_id, grn_no, total_paise,
  client_key, received_at, created_by
)
select
  seed.id,
  seed.restaurant_id,
  seed.purchase_order_id,
  seed.vendor_id,
  seed.grn_no,
  20000,
  seed.client_key,
  '2026-11-24T12:05:00Z'::timestamptz,
  seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f441'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f421'::uuid,
      '11111111-1111-4111-8111-11111111f401'::uuid,
      'HC-GRN-0001',
      'seed-harbour-grn-1',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f441'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f421'::uuid,
      '22222222-2222-4222-8222-22222222f401'::uuid,
      'TC-GRN-0001',
      'seed-test-grn-1',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, purchase_order_id, vendor_id, grn_no, client_key, created_by)
where exists (
  select 1 from public.purchase_orders as po where po.id = seed.purchase_order_id
)
on conflict (id) do nothing;

insert into public.goods_receipt_lines (
  id, restaurant_id, goods_receipt_id, purchase_order_line_id, item_id,
  qty_purchase, qty_returned, unit_cost_paise, line_total_paise
)
select
  seed.id, seed.restaurant_id, seed.goods_receipt_id, seed.purchase_order_line_id,
  seed.item_id, 100, 1, 200, 20000
from (
  values
    (
      '11111111-1111-4111-8111-11111111f451'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f441'::uuid,
      '11111111-1111-4111-8111-11111111f431'::uuid,
      '11111111-1111-4111-8111-11111111f302'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f451'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f441'::uuid,
      '22222222-2222-4222-8222-22222222f431'::uuid,
      '22222222-2222-4222-8222-22222222f302'::uuid
    )
) as seed (id, restaurant_id, goods_receipt_id, purchase_order_line_id, item_id)
where exists (
  select 1 from public.goods_receipts as receipt where receipt.id = seed.goods_receipt_id
)
on conflict (id) do nothing;

insert into public.vendor_price_history (
  id, restaurant_id, vendor_id, item_id, unit_cost_paise, qty_purchase,
  kind, purchase_order_id, goods_receipt_id
)
select
  seed.id, seed.restaurant_id, seed.vendor_id, seed.item_id, 200, 100,
  'receipt', seed.purchase_order_id, seed.goods_receipt_id
from (
  values
    (
      '11111111-1111-4111-8111-11111111f461'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f401'::uuid,
      '11111111-1111-4111-8111-11111111f302'::uuid,
      '11111111-1111-4111-8111-11111111f421'::uuid,
      '11111111-1111-4111-8111-11111111f441'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f461'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f401'::uuid,
      '22222222-2222-4222-8222-22222222f302'::uuid,
      '22222222-2222-4222-8222-22222222f421'::uuid,
      '22222222-2222-4222-8222-22222222f441'::uuid
    )
) as seed (id, restaurant_id, vendor_id, item_id, purchase_order_id, goods_receipt_id)
where exists (
  select 1 from public.goods_receipts as receipt where receipt.id = seed.goods_receipt_id
)
on conflict (id) do nothing;

insert into public.purchase_returns (
  id, restaurant_id, vendor_id, goods_receipt_line_id, item_id,
  qty_purchase, unit_cost_paise, cost_paise, reason, client_key, created_by
)
select
  seed.id, seed.restaurant_id, seed.vendor_id, seed.goods_receipt_line_id, seed.item_id,
  1, 200, 200, 'Seed return', seed.client_key, seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f471'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f401'::uuid,
      '11111111-1111-4111-8111-11111111f451'::uuid,
      '11111111-1111-4111-8111-11111111f302'::uuid,
      'seed-harbour-return-1',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f471'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f401'::uuid,
      '22222222-2222-4222-8222-22222222f451'::uuid,
      '22222222-2222-4222-8222-22222222f302'::uuid,
      'seed-test-return-1',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (
  id, restaurant_id, vendor_id, goods_receipt_line_id, item_id, client_key, created_by
)
where exists (
  select 1 from public.goods_receipt_lines as line where line.id = seed.goods_receipt_line_id
)
on conflict (id) do nothing;

insert into public.stock_movements (
  id, restaurant_id, item_id, movement_type, qty, reason, created_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, seed.movement_type, seed.movement_qty,
  seed.reason, seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f481'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f302'::uuid,
      'purchase',
      100::numeric,
      'Goods receipt HC-GRN-0001',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '11111111-1111-4111-8111-11111111f482'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f302'::uuid,
      'purchase_return',
      -1::numeric,
      'Seed return',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f481'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f302'::uuid,
      'purchase',
      100::numeric,
      'Goods receipt TC-GRN-0001',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f482'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f302'::uuid,
      'purchase_return',
      -1::numeric,
      'Seed return',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, item_id, movement_type, movement_qty, reason, created_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;