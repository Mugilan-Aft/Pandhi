-- Rename locals that matched column names. Postgres treats that clash as an error.

create or replace function app.save_vendor(
  p_name text,
  p_gstin text,
  p_payment_terms_days integer,
  p_contact_name text,
  p_phone text,
  p_email text,
  p_vendor_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved_vendor uuid;
  clean_name text;
  clean_gstin text;
  clean_contact text;
  clean_phone text;
  clean_email text;
begin
  actor := app.purchasing_actor();
  clean_name := pg_catalog.btrim(p_name);
  clean_gstin := nullif(pg_catalog.upper(pg_catalog.btrim(coalesce(p_gstin, ''))), '');
  clean_contact := pg_catalog.btrim(coalesce(p_contact_name, ''));
  clean_phone := nullif(pg_catalog.btrim(coalesce(p_phone, '')), '');
  clean_email := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(p_email, ''))), '');
  if clean_name is null or char_length(clean_name) < 1 or char_length(clean_name) > 120 then
    raise exception 'Enter a vendor name' using errcode = '22023';
  end if;
  if clean_gstin is not null and clean_gstin !~ '^[0-9A-Z]{15}$' then
    raise exception 'Enter a 15-character GSTIN' using errcode = '22023';
  end if;
  if p_payment_terms_days is null
    or p_payment_terms_days < 0
    or p_payment_terms_days > 365 then
    raise exception 'Enter payment terms' using errcode = '22023';
  end if;
  if char_length(clean_contact) < 1 or char_length(clean_contact) > 120 then
    raise exception 'Enter a contact name' using errcode = '22023';
  end if;
  if clean_phone is not null and char_length(clean_phone) > 20 then
    raise exception 'Enter a shorter phone number' using errcode = '22023';
  end if;
  if clean_email is not null
    and clean_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'Enter a valid email' using errcode = '22023';
  end if;
  if p_vendor_id is null then
    insert into public.vendors (
      restaurant_id, name, gstin, payment_terms_days
    )
    values (
      actor.restaurant_id, clean_name, clean_gstin, p_payment_terms_days
    )
    returning id into saved_vendor;
  else
    update public.vendors
    set
      name = clean_name,
      gstin = clean_gstin,
      payment_terms_days = p_payment_terms_days
    where id = p_vendor_id
      and restaurant_id = actor.restaurant_id
    returning id into saved_vendor;
    if saved_vendor is null then
      raise exception 'Vendor was not found' using errcode = 'P0002';
    end if;
  end if;
  update public.vendor_contacts
  set name = clean_contact, phone = clean_phone, email = clean_email
  where id = (
    select contact.id
    from public.vendor_contacts as contact
    where contact.vendor_id = saved_vendor
    order by contact.created_at
    limit 1
  );
  if not found then
    insert into public.vendor_contacts (
      restaurant_id, vendor_id, name, phone, email, label
    )
    values (
      actor.restaurant_id, saved_vendor, clean_contact, clean_phone, clean_email, 'orders'
    );
  end if;
  return jsonb_build_object('ok', true, 'vendorId', saved_vendor);
end;
$$;

create or replace function app.save_purchase_order(
  p_vendor_id uuid,
  p_lines jsonb,
  p_client_key text,
  p_order_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved_order uuid;
  doc_status text;
  saved_vendor uuid;
  entry jsonb;
  chosen_item uuid;
  purchase_qty numeric;
  unit_cost bigint;
  line_cost bigint;
  order_total bigint;
  seen integer := 0;
begin
  actor := app.purchasing_actor();
  if p_client_key is null or char_length(pg_catalog.btrim(p_client_key)) < 8 then
    raise exception 'A receipt key is required' using errcode = '22023';
  end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Add at least one line' using errcode = '22023';
  end if;
  if jsonb_array_length(p_lines) > 40 then
    raise exception 'An order can have at most 40 lines' using errcode = '22023';
  end if;
  if (
    select count(*) from jsonb_array_elements(p_lines)
  ) <> (
    select count(distinct value->>'itemId') from jsonb_array_elements(p_lines)
  ) then
    raise exception 'Each item can appear once' using errcode = '22023';
  end if;
  select vendor.id
  into saved_vendor
  from public.vendors as vendor
  where vendor.id = p_vendor_id
    and vendor.restaurant_id = actor.restaurant_id
    and vendor.active;
  if saved_vendor is null then
    raise exception 'Vendor was not found' using errcode = 'P0002';
  end if;
  if p_order_id is null then
    select po.id
    into saved_order
    from public.purchase_orders as po
    where po.restaurant_id = actor.restaurant_id
      and po.client_key = pg_catalog.btrim(p_client_key);
  else
    saved_order := p_order_id;
  end if;
  if saved_order is not null then
    select po.status
    into doc_status
    from public.purchase_orders as po
    where po.id = saved_order
      and po.restaurant_id = actor.restaurant_id
    for update;
    if doc_status is null then
      raise exception 'This order was not found' using errcode = 'P0002';
    end if;
    if doc_status <> 'draft' then
      return app.purchase_order_document(saved_order);
    end if;
    update public.purchase_orders
    set vendor_id = saved_vendor
    where id = saved_order;
    delete from public.purchase_order_lines
    where purchase_order_id = saved_order;
  else
    insert into public.purchase_orders (
      restaurant_id, vendor_id, po_no, status, client_key, created_by
    )
    values (
      actor.restaurant_id,
      saved_vendor,
      app.next_doc_no(actor.restaurant_id, 'PO'),
      'draft',
      pg_catalog.btrim(p_client_key),
      actor.user_id
    )
    returning id into saved_order;
  end if;
  for entry in
    select value from jsonb_array_elements(p_lines)
  loop
    chosen_item := (entry->>'itemId')::uuid;
    purchase_qty := app.parse_qty(entry->>'qty', 'positive');
    unit_cost := (entry->>'unitCostPaise')::bigint;
    if unit_cost is null or unit_cost < 0 then
      raise exception 'Enter a cost' using errcode = '22023';
    end if;
    if not exists (
      select 1
      from public.inventory_items as item
      where item.id = chosen_item
        and item.restaurant_id = actor.restaurant_id
    ) then
      raise exception 'Item was not found' using errcode = 'P0002';
    end if;
    line_cost := app.line_total_paise(purchase_qty, unit_cost);
    insert into public.purchase_order_lines (
      restaurant_id,
      purchase_order_id,
      item_id,
      qty_purchase,
      unit_cost_paise,
      line_total_paise
    )
    values (
      actor.restaurant_id,
      saved_order,
      chosen_item,
      purchase_qty,
      unit_cost,
      line_cost
    );
    seen := seen + 1;
  end loop;
  if seen = 0 then
    raise exception 'Add at least one line' using errcode = '22023';
  end if;
  select coalesce(sum(line.line_total_paise), 0)
  into order_total
  from public.purchase_order_lines as line
  where line.purchase_order_id = saved_order;
  update public.purchase_orders
  set total_paise = order_total
  where id = saved_order;
  return app.purchase_order_document(saved_order);
end;
$$;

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
  receipt_id uuid;
  receipt_no text;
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
  receipt_no := app.next_doc_no(actor.restaurant_id, 'GRN');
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
    receipt_no,
    pg_catalog.btrim(p_client_key),
    actor.user_id
  )
  returning id into receipt_id;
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
      'Goods receipt ' || receipt_no,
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
      receipt_id,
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
      receipt_id
    );
    seen := seen + 1;
  end loop;
  if seen <> jsonb_array_length(p_lines) then
    raise exception 'This order line was not found' using errcode = 'P0002';
  end if;
  select coalesce(sum(line.line_total_paise), 0)
  into order_total
  from public.goods_receipt_lines as line
  where line.goods_receipt_id = receipt_id;
  update public.goods_receipts
  set total_paise = order_total
  where id = receipt_id;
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
  return jsonb_build_object('ok', true, 'goodsReceiptId', receipt_id);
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
  saved_vendor uuid;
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
  into saved_vendor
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
    saved_vendor,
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
    saved_vendor,
    receipt_line.item_id,
    receipt_line.unit_cost_paise,
    purchase_qty,
    'return',
    receipt_line.goods_receipt_id
  );
  return jsonb_build_object('ok', true);
end;
$$;

notify pgrst, 'reload schema';
