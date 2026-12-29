-- >>> 20261124212357_fix_purchasing_names.sql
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

-- >>> 20261124215107_loyalty_customers.sql
-- Customers, a points ledger, and membership discounts.
-- Points, visit totals, and tier discounts are computed only in these functions.
-- A loyalty balance is the sum of the ledger. Settlement writes earn and redeem once per bill.

alter table public.customers
add column birthday date,
add column anniversary date,
add column service_messages boolean not null default false,
add column service_consent_at timestamptz,
add column service_consent_method text,
add column marketing boolean not null default false,
add column marketing_consent_at timestamptz,
add column marketing_consent_method text,
add column notes text,
add column visit_count integer not null default 0,
add column lifetime_spend_paise bigint not null default 0,
add column last_visit_on date,
add column phone_verified_until timestamptz,
add column deleted_at timestamptz,
add constraint customers_visits_chk check (
  visit_count >= 0 and lifetime_spend_paise >= 0
),
add constraint customers_service_consent_chk check (
  (
    service_messages = false
    and service_consent_at is null
    and service_consent_method is null
  )
  or (
    service_messages = true
    and service_consent_at is not null
    and service_consent_method in ('staff_register', 'customer_link', 'import', 'paper')
  )
),
add constraint customers_marketing_consent_chk check (
  (
    marketing = false
    and marketing_consent_at is null
    and marketing_consent_method is null
  )
  or (
    marketing = true
    and marketing_consent_at is not null
    and marketing_consent_method in ('staff_register', 'customer_link', 'import', 'paper')
  )
);

create type public.loyalty_entry_kind as enum ('earn', 'redeem', 'expire', 'adjust');

create type public.membership_source as enum ('manual', 'spend');

create table public.loyalty_programs (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  earn_spend_paise bigint not null default 100,
  redeem_value_paise bigint not null default 100,
  expiry_days integer,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint loyalty_programs_restaurant_unique unique (restaurant_id),
  constraint loyalty_programs_earn_chk check (earn_spend_paise > 0),
  constraint loyalty_programs_redeem_chk check (redeem_value_paise > 0),
  constraint loyalty_programs_expiry_chk check (
    expiry_days is null or expiry_days between 1 and 3650
  )
);

create index loyalty_programs_restaurant_id_idx
  on public.loyalty_programs (restaurant_id);

create trigger loyalty_programs_touch
before update on public.loyalty_programs
for each row execute function app.touch_updated_at();

create table public.loyalty_ledger (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  customer_id uuid not null references public.customers (id),
  bill_id uuid references public.bills (id),
  source_entry_id uuid references public.loyalty_ledger (id),
  kind public.loyalty_entry_kind not null,
  points integer not null,
  expires_on date,
  reason text,
  actor_id uuid references auth.users (id),
  business_date date not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint loyalty_ledger_points_chk check (
    (kind = 'earn' and points > 0)
    or (kind = 'redeem' and points < 0)
    or (kind = 'expire' and points <= 0)
    or (kind = 'adjust' and points <> 0)
  )
);

create index loyalty_ledger_restaurant_id_idx on public.loyalty_ledger (restaurant_id);
create index loyalty_ledger_customer_id_idx on public.loyalty_ledger (customer_id);

create unique index loyalty_ledger_bill_kind_unique
  on public.loyalty_ledger (bill_id, kind)
  where bill_id is not null and kind in ('earn', 'redeem');

create unique index loyalty_ledger_expire_unique
  on public.loyalty_ledger (source_entry_id)
  where kind = 'expire' and source_entry_id is not null;

create unique index loyalty_ledger_reversal_unique
  on public.loyalty_ledger (source_entry_id)
  where kind = 'adjust' and source_entry_id is not null;

create trigger loyalty_ledger_touch
before update on public.loyalty_ledger
for each row execute function app.touch_updated_at();

create table public.customer_visits (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  customer_id uuid not null references public.customers (id),
  bill_id uuid not null references public.bills (id),
  spend_paise bigint not null,
  business_date date not null,
  reversed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customer_visits_bill_unique unique (bill_id),
  constraint customer_visits_spend_chk check (spend_paise >= 0)
);

create index customer_visits_restaurant_id_idx on public.customer_visits (restaurant_id);
create index customer_visits_customer_id_idx on public.customer_visits (customer_id);

create trigger customer_visits_touch
before update on public.customer_visits
for each row execute function app.touch_updated_at();

create table public.membership_tiers (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null,
  rank integer not null,
  discount_rule_id uuid references public.discount_rules (id),
  min_lifetime_spend_paise bigint,
  perks text,
  validity_days integer,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint membership_tiers_name_unique unique (restaurant_id, name),
  constraint membership_tiers_rank_unique unique (restaurant_id, rank),
  constraint membership_tiers_rank_chk check (rank between 1 and 100),
  constraint membership_tiers_spend_chk check (
    min_lifetime_spend_paise is null or min_lifetime_spend_paise >= 0
  ),
  constraint membership_tiers_validity_chk check (
    validity_days is null or validity_days between 1 and 3650
  )
);

create index membership_tiers_restaurant_id_idx
  on public.membership_tiers (restaurant_id);

create trigger membership_tiers_touch
before update on public.membership_tiers
for each row execute function app.touch_updated_at();

create table public.customer_memberships (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  customer_id uuid not null references public.customers (id),
  tier_id uuid not null references public.membership_tiers (id),
  source public.membership_source not null,
  valid_from date not null,
  valid_until date,
  enrolled_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customer_memberships_dates_chk check (
    valid_until is null or valid_until >= valid_from
  )
);

create index customer_memberships_restaurant_id_idx
  on public.customer_memberships (restaurant_id);
create index customer_memberships_customer_id_idx
  on public.customer_memberships (customer_id);

create trigger customer_memberships_touch
before update on public.customer_memberships
for each row execute function app.touch_updated_at();

create table app.phone_challenges (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  customer_id uuid not null references public.customers (id),
  phone text not null,
  code_hash text,
  expires_at timestamptz not null,
  issued_at timestamptz,
  consumed_at timestamptz,
  attempts integer not null default 0,
  created_at timestamptz not null default now(),
  constraint phone_challenges_attempts_chk check (attempts between 0 and 5)
);

create index phone_challenges_customer_idx
  on app.phone_challenges (customer_id, created_at desc);

alter table app.phone_challenges enable row level security;
alter table app.phone_challenges force row level security;
revoke all on table app.phone_challenges from anon, authenticated, public, service_role;

alter table public.loyalty_programs enable row level security;
alter table public.loyalty_ledger enable row level security;
alter table public.customer_visits enable row level security;
alter table public.membership_tiers enable row level security;
alter table public.customer_memberships enable row level security;

alter table public.loyalty_programs force row level security;
alter table public.loyalty_ledger force row level security;
alter table public.customer_visits force row level security;
alter table public.membership_tiers force row level security;
alter table public.customer_memberships force row level security;

create policy tenant_read on public.loyalty_programs
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  ))
);

create policy tenant_read on public.loyalty_ledger
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  ))
);

create policy tenant_read on public.customer_visits
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  ))
);

create policy tenant_read on public.membership_tiers
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  ))
);

create policy tenant_read on public.customer_memberships
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  ))
);

grant select on table
  public.loyalty_programs,
  public.loyalty_ledger,
  public.customer_visits,
  public.membership_tiers,
  public.customer_memberships
to authenticated;

revoke all on table
  public.loyalty_programs,
  public.loyalty_ledger,
  public.customer_visits,
  public.membership_tiers,
  public.customer_memberships
from anon, public;

create or replace function app.restaurant_today(p_restaurant_id uuid)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select (pg_catalog.now() at time zone restaurant.timezone)::date
  from public.restaurants as restaurant
  where restaurant.id = p_restaurant_id;
$$;

create or replace function app.loyalty_balance(p_customer_id uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(entry.points), 0)::integer
  from public.loyalty_ledger as entry
  where entry.customer_id = p_customer_id;
$$;

create or replace function app.membership_discount_ids(
  p_restaurant_id uuid,
  p_customer_id uuid,
  p_discount_ids uuid[]
)
returns uuid[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  merged uuid[] := coalesce(p_discount_ids, '{}'::uuid[]);
  today date;
  chosen_rule uuid;
begin
  if p_customer_id is null then
    return merged;
  end if;
  if exists (
    select 1
    from public.customers as person
    where person.id = p_customer_id
      and person.deleted_at is not null
  ) then
    return merged;
  end if;
  today := app.restaurant_today(p_restaurant_id);
  select tier.discount_rule_id into chosen_rule
  from public.customer_memberships as membership
  join public.membership_tiers as tier on tier.id = membership.tier_id
  where membership.restaurant_id = p_restaurant_id
    and membership.customer_id = p_customer_id
    and membership.valid_from <= today
    and (membership.valid_until is null or membership.valid_until >= today)
    and tier.active
    and tier.discount_rule_id is not null
  order by tier.rank desc, membership.valid_from desc
  limit 1;
  if chosen_rule is null or chosen_rule = any (merged) then
    return merged;
  end if;
  return merged || chosen_rule;
end;
$$;