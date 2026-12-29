create table public.purchase_order_lines (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  purchase_order_id uuid not null references public.purchase_orders (id),
  item_id uuid not null references public.inventory_items (id),
  qty_purchase numeric(18, 6) not null,
  received_qty numeric(18, 6) not null default 0,
  unit_cost_paise bigint not null,
  line_total_paise bigint not null,
  location_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint purchase_order_lines_qty_chk check (qty_purchase > 0),
  constraint purchase_order_lines_received_chk check (
    received_qty >= 0 and received_qty <= qty_purchase
  ),
  constraint purchase_order_lines_cost_chk check (
    unit_cost_paise >= 0 and line_total_paise >= 0
  ),
  constraint purchase_order_lines_item_key unique (purchase_order_id, item_id)
);

create index purchase_order_lines_restaurant_id_idx
  on public.purchase_order_lines (restaurant_id);
create index purchase_order_lines_order_id_idx
  on public.purchase_order_lines (purchase_order_id);

create trigger purchase_order_lines_touch_updated_at
before update on public.purchase_order_lines
for each row execute function app.touch_updated_at();

comment on column public.purchase_order_lines.location_id is
  'Reserved for a future stock location. Warehouse transfers are not implemented.';

create table public.goods_receipts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  purchase_order_id uuid not null references public.purchase_orders (id),
  vendor_id uuid not null references public.vendors (id),
  grn_no text not null,
  total_paise bigint not null default 0,
  client_key text,
  location_id uuid,
  received_at timestamptz not null default now(),
  created_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint goods_receipts_total_chk check (total_paise >= 0),
  constraint goods_receipts_restaurant_no_key unique (restaurant_id, grn_no),
  constraint goods_receipts_client_key unique (restaurant_id, client_key)
);

create index goods_receipts_restaurant_id_idx on public.goods_receipts (restaurant_id);
create index goods_receipts_order_id_idx on public.goods_receipts (purchase_order_id);

create trigger goods_receipts_touch_updated_at
before update on public.goods_receipts
for each row execute function app.touch_updated_at();

comment on column public.goods_receipts.location_id is
  'Reserved for a future stock location. Warehouse transfers are not implemented.';

create table public.goods_receipt_lines (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  goods_receipt_id uuid not null references public.goods_receipts (id),
  purchase_order_line_id uuid not null references public.purchase_order_lines (id),
  item_id uuid not null references public.inventory_items (id),
  qty_purchase numeric(18, 6) not null,
  qty_returned numeric(18, 6) not null default 0,
  unit_cost_paise bigint not null,
  line_total_paise bigint not null,
  location_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint goods_receipt_lines_qty_chk check (qty_purchase > 0),
  constraint goods_receipt_lines_returned_chk check (
    qty_returned >= 0 and qty_returned <= qty_purchase
  ),
  constraint goods_receipt_lines_cost_chk check (
    unit_cost_paise >= 0 and line_total_paise >= 0
  )
);

create index goods_receipt_lines_restaurant_id_idx
  on public.goods_receipt_lines (restaurant_id);
create index goods_receipt_lines_receipt_id_idx
  on public.goods_receipt_lines (goods_receipt_id);

create trigger goods_receipt_lines_touch_updated_at
before update on public.goods_receipt_lines
for each row execute function app.touch_updated_at();

comment on column public.goods_receipt_lines.location_id is
  'Reserved for a future stock location. Warehouse transfers are not implemented.';

create table public.vendor_price_history (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  vendor_id uuid not null references public.vendors (id),
  item_id uuid not null references public.inventory_items (id),
  unit_cost_paise bigint not null,
  qty_purchase numeric(18, 6) not null,
  kind text not null default 'receipt',
  purchase_order_id uuid references public.purchase_orders (id),
  goods_receipt_id uuid references public.goods_receipts (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint vendor_price_history_kind_chk check (kind in ('quote', 'receipt', 'return')),
  constraint vendor_price_history_cost_chk check (unit_cost_paise >= 0),
  constraint vendor_price_history_qty_chk check (qty_purchase > 0)
);

create index vendor_price_history_restaurant_id_idx
  on public.vendor_price_history (restaurant_id);
create index vendor_price_history_vendor_id_idx
  on public.vendor_price_history (vendor_id);

create trigger vendor_price_history_touch_updated_at
before update on public.vendor_price_history
for each row execute function app.touch_updated_at();

create table public.purchase_returns (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  vendor_id uuid not null references public.vendors (id),
  goods_receipt_line_id uuid not null references public.goods_receipt_lines (id),
  item_id uuid not null references public.inventory_items (id),
  qty_purchase numeric(18, 6) not null,
  unit_cost_paise bigint not null,
  cost_paise bigint not null,
  reason text not null,
  client_key text,
  location_id uuid,
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint purchase_returns_qty_chk check (qty_purchase > 0),
  constraint purchase_returns_cost_chk check (unit_cost_paise >= 0 and cost_paise >= 0),
  constraint purchase_returns_reason_chk check (char_length(btrim(reason)) between 1 and 200),
  constraint purchase_returns_client_key unique (restaurant_id, client_key)
);

create index purchase_returns_restaurant_id_idx on public.purchase_returns (restaurant_id);

create trigger purchase_returns_touch_updated_at
before update on public.purchase_returns
for each row execute function app.touch_updated_at();

comment on column public.purchase_returns.location_id is
  'Reserved for a future stock location. Warehouse transfers are not implemented.';

alter table public.vendors enable row level security;
alter table public.vendor_contacts enable row level security;
alter table public.purchase_orders enable row level security;
alter table public.purchase_order_lines enable row level security;
alter table public.goods_receipts enable row level security;
alter table public.goods_receipt_lines enable row level security;
alter table public.vendor_price_history enable row level security;
alter table public.purchase_returns enable row level security;

alter table public.vendors force row level security;
alter table public.vendor_contacts force row level security;
alter table public.purchase_orders force row level security;
alter table public.purchase_order_lines force row level security;
alter table public.goods_receipts force row level security;
alter table public.goods_receipt_lines force row level security;
alter table public.vendor_price_history force row level security;
alter table public.purchase_returns force row level security;

create policy tenant_read on public.vendors
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.vendor_contacts
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.purchase_orders
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.purchase_order_lines
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.goods_receipts
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.goods_receipt_lines
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.vendor_price_history
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.purchase_returns
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

grant select on table
  public.vendors,
  public.vendor_contacts,
  public.purchase_orders,
  public.purchase_order_lines,
  public.goods_receipts,
  public.goods_receipt_lines,
  public.vendor_price_history,
  public.purchase_returns
to authenticated;

revoke all on table
  public.vendors,
  public.vendor_contacts,
  public.purchase_orders,
  public.purchase_order_lines,
  public.goods_receipts,
  public.goods_receipt_lines,
  public.vendor_price_history,
  public.purchase_returns
from anon, public;

create or replace function app.purchasing_actor()
returns public.staff
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role
  );
end;
$$;

create or replace function app.line_total_paise(
  p_qty numeric,
  p_unit_cost_paise bigint
)
returns bigint
language sql
immutable
set search_path = ''
as $$
  select round(p_qty * p_unit_cost_paise)::bigint;
$$;

create or replace function app.next_doc_no(
  p_restaurant_id uuid,
  p_kind text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  doc_prefix text;
  next_no integer;
begin
  if p_kind not in ('PO', 'GRN') then
    raise exception 'Enter a document kind' using errcode = '22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_restaurant_id::text || ':' || p_kind, 0)
  );
  select pg_catalog.btrim(restaurant.invoice_prefix)
  into doc_prefix
  from public.restaurants as restaurant
  where restaurant.id = p_restaurant_id;
  if p_kind = 'PO' then
    select coalesce(max((pg_catalog.regexp_match(po.po_no, '([0-9]+)$'))[1]::integer), 0) + 1
    into next_no
    from public.purchase_orders as po
    where po.restaurant_id = p_restaurant_id;
  else
    select coalesce(max((pg_catalog.regexp_match(receipt.grn_no, '([0-9]+)$'))[1]::integer), 0) + 1
    into next_no
    from public.goods_receipts as receipt
    where receipt.restaurant_id = p_restaurant_id;
  end if;
  return doc_prefix || '-' || p_kind || '-' || pg_catalog.lpad(next_no::text, 4, '0');
end;
$$;

create or replace function app.apply_purchase_in(
  p_item_id uuid,
  p_restaurant_id uuid,
  p_purchase_qty numeric,
  p_total_cost_paise bigint,
  p_actor uuid,
  p_reason text,
  p_location_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  item public.inventory_items%rowtype;
  prior_on numeric;
  next_on numeric;
  next_avg bigint;
  movement_qty numeric;
begin
  item := app.lock_item(p_item_id, p_restaurant_id);
  if p_purchase_qty is null or p_purchase_qty <= 0 then
    raise exception 'Enter a quantity above zero' using errcode = '22023';
  end if;
  if p_total_cost_paise is null or p_total_cost_paise < 0 then
    raise exception 'Enter a cost' using errcode = '22023';
  end if;
  prior_on := app.stock_on_hand(item.id);
  movement_qty := p_purchase_qty * item.conversion_factor;
  next_on := prior_on + movement_qty;
  if next_on = 0 then
    next_avg := round(p_total_cost_paise / p_purchase_qty)::bigint;
  else
    next_avg := round((
      (prior_on * item.avg_cost_paise / item.conversion_factor) + p_total_cost_paise
    ) * item.conversion_factor / next_on)::bigint;
  end if;
  if next_avg < 0 then
    next_avg := 0;
  end if;
  update public.inventory_items
  set avg_cost_paise = next_avg
  where id = item.id;
  insert into public.stock_movements (
    restaurant_id, item_id, movement_type, qty, reason, created_by, location_id
  )
  values (
    item.restaurant_id,
    item.id,
    'purchase',
    movement_qty,
    p_reason,
    p_actor,
    p_location_id
  );
  perform app.note_low_stock(item.id, movement_qty);
end;
$$;

create or replace function app.apply_purchase_out(
  p_item_id uuid,
  p_restaurant_id uuid,
  p_purchase_qty numeric,
  p_total_cost_paise bigint,
  p_actor uuid,
  p_reason text,
  p_location_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  item public.inventory_items%rowtype;
  prior_on numeric;
  next_on numeric;
  next_avg bigint;
  movement_qty numeric;
  prior_value numeric;
  next_value numeric;
begin
  item := app.lock_item(p_item_id, p_restaurant_id);
  if p_purchase_qty is null or p_purchase_qty <= 0 then
    raise exception 'Enter a quantity above zero' using errcode = '22023';
  end if;
  if p_total_cost_paise is null or p_total_cost_paise < 0 then
    raise exception 'Enter a cost' using errcode = '22023';
  end if;
  prior_on := app.stock_on_hand(item.id);
  movement_qty := p_purchase_qty * item.conversion_factor;
  next_on := prior_on - movement_qty;
  prior_value := prior_on * item.avg_cost_paise / item.conversion_factor;
  next_value := prior_value - p_total_cost_paise;
  if next_on = 0 then
    next_avg := item.avg_cost_paise;
  else
    next_avg := round(next_value * item.conversion_factor / next_on)::bigint;
  end if;
  if next_avg < 0 then
    next_avg := 0;
  end if;
  update public.inventory_items
  set avg_cost_paise = next_avg
  where id = item.id;
  insert into public.stock_movements (
    restaurant_id, item_id, movement_type, qty, reason, created_by, location_id
  )
  values (
    item.restaurant_id,
    item.id,
    'purchase_return',
    -movement_qty,
    p_reason,
    p_actor,
    p_location_id
  );
  perform app.note_low_stock(item.id, -movement_qty);
end;
$$;

create or replace function app.receive_stock(
  p_item_id uuid,
  p_purchase_qty text,
  p_total_cost_paise bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  purchase_qty numeric;
begin
  actor := app.purchasing_actor();
  if p_total_cost_paise is null or p_total_cost_paise < 0 then
    raise exception 'Enter a cost' using errcode = '22023';
  end if;
  purchase_qty := app.parse_qty(p_purchase_qty, 'positive');
  perform app.apply_purchase_in(
    p_item_id,
    actor.restaurant_id,
    purchase_qty,
    p_total_cost_paise,
    actor.user_id,
    'Purchase',
    null
  );
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function app.purchase_order_document(p_order_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  document jsonb;
begin
  actor := app.purchasing_actor();
  select jsonb_build_object(
    'id', po.id,
    'restaurantName', restaurant.name,
    'legalName', coalesce(restaurant.legal_name, ''),
    'address', coalesce(restaurant.address, ''),
    'gstin', coalesce(restaurant.gstin, ''),
    'poNo', po.po_no,
    'status', po.status,
    'orderedOn', to_char(
      coalesce(po.ordered_at, po.created_at) at time zone restaurant.timezone,
      'YYYY-MM-DD'
    ),
    'paymentTermsDays', vendor.payment_terms_days,
    'vendorName', vendor.name,
    'vendorGstin', coalesce(vendor.gstin, ''),
    'contactName', coalesce(contact.name, ''),
    'phone', coalesce(contact.phone, ''),
    'email', coalesce(contact.email, ''),
    'notes', coalesce(po.notes, ''),
    'totalPaise', po.total_paise,
    'lines', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'lineId', line.id,
          'itemId', line.item_id,
          'itemName', item.name,
          'qty', app.qty_text(line.qty_purchase),
          'receivedQty', app.qty_text(line.received_qty),
          'purchaseUnit', item.purchase_unit,
          'unitCostPaise', line.unit_cost_paise,
          'lineTotalPaise', line.line_total_paise
        )
        order by item.name
      )
      from public.purchase_order_lines as line
      join public.inventory_items as item on item.id = line.item_id
      where line.purchase_order_id = po.id
    ), '[]'::jsonb)
  )
  into document
  from public.purchase_orders as po
  join public.restaurants as restaurant on restaurant.id = po.restaurant_id
  join public.vendors as vendor on vendor.id = po.vendor_id
  left join lateral (
    select contact.name, contact.phone, contact.email
    from public.vendor_contacts as contact
    where contact.vendor_id = vendor.id
    order by contact.created_at
    limit 1
  ) as contact on true
  where po.id = p_order_id
    and po.restaurant_id = actor.restaurant_id;
  if document is null then
    raise exception 'This order was not found' using errcode = 'P0002';
  end if;
  return document;
end;
$$;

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
  vendor_id uuid;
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
    returning id into vendor_id;
  else
    update public.vendors
    set
      name = clean_name,
      gstin = clean_gstin,
      payment_terms_days = p_payment_terms_days
    where id = p_vendor_id
      and restaurant_id = actor.restaurant_id
    returning id into vendor_id;
    if vendor_id is null then
      raise exception 'Vendor was not found' using errcode = 'P0002';
    end if;
  end if;
  update public.vendor_contacts
  set name = clean_contact, phone = clean_phone, email = clean_email
  where id = (
    select contact.id
    from public.vendor_contacts as contact
    where contact.vendor_id = vendor_id
    order by contact.created_at
    limit 1
  );
  if not found then
    insert into public.vendor_contacts (
      restaurant_id, vendor_id, name, phone, email, label
    )
    values (
      actor.restaurant_id, vendor_id, clean_contact, clean_phone, clean_email, 'orders'
    );
  end if;
  return jsonb_build_object('ok', true, 'vendorId', vendor_id);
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
  order_id uuid;
  doc_status text;
  vendor_id uuid;
  entry jsonb;
  item_id uuid;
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
  into vendor_id
  from public.vendors as vendor
  where vendor.id = p_vendor_id
    and vendor.restaurant_id = actor.restaurant_id
    and vendor.active;
  if vendor_id is null then
    raise exception 'Vendor was not found' using errcode = 'P0002';
  end if;
  if p_order_id is null then
    select po.id
    into order_id
    from public.purchase_orders as po
    where po.restaurant_id = actor.restaurant_id
      and po.client_key = pg_catalog.btrim(p_client_key);
  else
    order_id := p_order_id;
  end if;
  if order_id is not null then
    select po.status
    into doc_status
    from public.purchase_orders as po
    where po.id = order_id
      and po.restaurant_id = actor.restaurant_id
    for update;
    if doc_status is null then
      raise exception 'This order was not found' using errcode = 'P0002';
    end if;
    if doc_status <> 'draft' then
      return app.purchase_order_document(order_id);
    end if;
    update public.purchase_orders
    set vendor_id = vendor_id
    where id = order_id;
    delete from public.purchase_order_lines
    where purchase_order_id = order_id;
  else
    insert into public.purchase_orders (
      restaurant_id, vendor_id, po_no, status, client_key, created_by
    )
    values (
      actor.restaurant_id,
      vendor_id,
      app.next_doc_no(actor.restaurant_id, 'PO'),
      'draft',
      pg_catalog.btrim(p_client_key),
      actor.user_id
    )
    returning id into order_id;
  end if;
  for entry in
    select value from jsonb_array_elements(p_lines)
  loop
    item_id := (entry->>'itemId')::uuid;
    purchase_qty := app.parse_qty(entry->>'qty', 'positive');
    unit_cost := (entry->>'unitCostPaise')::bigint;
    if unit_cost is null or unit_cost < 0 then
      raise exception 'Enter a cost' using errcode = '22023';
    end if;
    if not exists (
      select 1
      from public.inventory_items as item
      where item.id = item_id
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
      order_id,
      item_id,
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
  where line.purchase_order_id = order_id;
  update public.purchase_orders
  set total_paise = order_total
  where id = order_id;
  return app.purchase_order_document(order_id);
end;
$$;

create or replace function app.send_purchase_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  po public.purchase_orders%rowtype;
begin
  actor := app.purchasing_actor();
  select *
  into po
  from public.purchase_orders
  where id = p_order_id
    and restaurant_id = actor.restaurant_id
  for update;
  if po.id is null then
    raise exception 'This order was not found' using errcode = 'P0002';
  end if;
  if po.status <> 'draft' then
    return app.purchase_order_document(po.id);
  end if;
  if not exists (
    select 1
    from public.purchase_order_lines as line
    where line.purchase_order_id = po.id
  ) then
    raise exception 'Add at least one line' using errcode = '22023';
  end if;
  update public.purchase_orders
  set status = 'sent', ordered_at = pg_catalog.now()
  where id = po.id;
  insert into public.vendor_price_history (
    restaurant_id,
    vendor_id,
    item_id,
    unit_cost_paise,
    qty_purchase,
    kind,
    purchase_order_id
  )
  select
    line.restaurant_id,
    po.vendor_id,
    line.item_id,
    line.unit_cost_paise,
    line.qty_purchase,
    'quote',
    po.id
  from public.purchase_order_lines as line
  where line.purchase_order_id = po.id;
  return app.purchase_order_document(po.id);
end;
$$;

create or replace function app.close_purchase_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  po public.purchase_orders%rowtype;
begin
  actor := app.purchasing_actor();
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
    raise exception 'Send the order before closing it' using errcode = '22023';
  end if;
  if po.status <> 'closed' then
    update public.purchase_orders
    set status = 'closed'
    where id = po.id;
  end if;
  return app.purchase_order_document(po.id);
end;
$$;