-- Two restaurants so tenant isolation can be tested.
-- Annamithra is the real shop. Test Counter is the other tenant.
-- PINs below are local fixtures, stored only as bcrypt hashes.

-- Login accounts for test databases: user rows only, with no password, so
-- staff rows can reference them. Real logins are created through Neon Auth
-- (scripts/create-staff-logins.mjs), never with a shared seed password.
insert into neon_auth."user" (id, name, email, "emailVerified", "createdAt", "updatedAt")
values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1', 'owner.harbour', 'owner.harbour@example.test', true, now(), now()),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2', 'manager.harbour', 'manager.harbour@example.test', true, now(), now()),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3', 'cashier.harbour', 'cashier.harbour@example.test', true, now(), now()),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4', 'kitchen.harbour', 'kitchen.harbour@example.test', true, now(), now()),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa5', 'captain.harbour', 'captain.harbour@example.test', true, now(), now()),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa6', 'inventory.harbour', 'inventory.harbour@example.test', true, now(), now()),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', 'owner.test-counter', 'owner.test-counter@example.test', true, now(), now()),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2', 'cashier.test-counter', 'cashier.test-counter@example.test', true, now(), now()),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb3', 'kitchen.test-counter', 'kitchen.test-counter@example.test', true, now(), now()),
  ('cccccccc-cccc-4ccc-8ccc-ccccccccccc1', 'spare', 'spare@example.test', true, now(), now())
on conflict (id) do nothing;

insert into public.restaurants (
  id,
  restaurant_id,
  name,
  legal_name,
  address,
  gstin,
  state_code,
  fssai_no,
  timezone,
  currency,
  invoice_prefix,
  logo_path,
  brand,
  tax_defaults
)
values
  (
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-111111111111',
    'Annamithra',
    -- Legal name, address, GSTIN and FSSAI stay empty until the owner
    -- enters the real ones in Settings; the bill omits empty fields.
    null,
    null,
    null,
    '29',
    null,
    'Asia/Kolkata',
    'INR',
    'HC',
    'brand/harbour.svg',
    '{"primary":"#F47B20","accent":"#E5484D"}'::jsonb,
    '{"cgst_bps":250,"sgst_bps":250}'::jsonb
  ),
  (
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-222222222222',
    'Test Counter',
    'Test Counter',
    '1 Fixture Lane',
    'GSTIN-TEST-SAMPLE',
    '27',
    'FSSAI-TEST-SAMPLE',
    'Asia/Kolkata',
    'INR',
    'TC',
    'brand/test-counter.svg',
    '{"primary":"#1B4D3E","accent":"#F26A5B"}'::jsonb,
    '{"cgst_bps":250,"sgst_bps":250}'::jsonb
  );

insert into public.staff (restaurant_id, user_id, display_name, role, pin_hash, active)
values
  (
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    'Owner Annamithra',
    'owner',
    extensions.crypt('1111', extensions.gen_salt('bf')),
    true
  ),
  (
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2',
    'Manager Annamithra',
    'manager',
    extensions.crypt('2222', extensions.gen_salt('bf')),
    true
  ),
  (
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3',
    'Cashier Annamithra',
    'cashier',
    extensions.crypt('3333', extensions.gen_salt('bf')),
    true
  ),
  (
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4',
    'Kitchen Annamithra',
    'kitchen',
    extensions.crypt('4444', extensions.gen_salt('bf')),
    true
  ),
  (
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa5',
    'Captain Annamithra',
    'captain',
    extensions.crypt('8888', extensions.gen_salt('bf')),
    true
  ),
  (
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa6',
    'Inventory Annamithra',
    'inventory',
    extensions.crypt('9999', extensions.gen_salt('bf')),
    true
  ),
  (
    '22222222-2222-4222-8222-222222222222',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
    'Test Owner',
    'owner',
    extensions.crypt('5555', extensions.gen_salt('bf')),
    true
  ),
  (
    '22222222-2222-4222-8222-222222222222',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2',
    'Test Cashier',
    'cashier',
    extensions.crypt('6666', extensions.gen_salt('bf')),
    true
  ),
  (
    '22222222-2222-4222-8222-222222222222',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb3',
    'Test Kitchen',
    'kitchen',
    extensions.crypt('7777', extensions.gen_salt('bf')),
    true
  );

insert into public.feature_flags (restaurant_id, key, enabled)
values
  ('11111111-1111-4111-8111-111111111111', 'loyalty', true),
  ('22222222-2222-4222-8222-222222222222', 'loyalty', false);

insert into public.terminals (restaurant_id, name)
values
  ('11111111-1111-4111-8111-111111111111', 'Annamithra till'),
  ('22222222-2222-4222-8222-222222222222', 'Test till');

insert into public.floors (id, restaurant_id, name)
values
  (
    '11111111-1111-4111-8111-1111111111f1',
    '11111111-1111-4111-8111-111111111111',
    'Annamithra floor'
  ),
  (
    '22222222-2222-4222-8222-2222222222f1',
    '22222222-2222-4222-8222-222222222222',
    'Test floor'
  );

-- Annamithra's Non-AC room: counter service, no tables, no QR or bookings.
insert into public.floors (id, restaurant_id, name, sort_order, service_mode)
values (
  '11111111-1111-4111-8111-1111111111f2',
  '11111111-1111-4111-8111-111111111111',
  'Non-AC Hall',
  2,
  'counter'
);

insert into public.dining_tables (restaurant_id, floor_id, name, qr_token, sort_order)
values
  (
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-1111111111f1',
    'H1',
    'harbour-table-1',
    1
  ),
  (
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-1111111111f1',
    'H2',
    'harbour-table-2',
    2
  ),
  (
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-1111111111f1',
    'H3',
    'harbour-table-3',
    3
  ),
  (
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-2222222222f1',
    'T1',
    'test-table-1',
    1
  );

-- Seed writes to financial tables, which only billing functions may change in a normal session.
select set_config('app.bill_write', 'on', false);

insert into public.payments (restaurant_id, amount_paise)
values
  ('11111111-1111-4111-8111-111111111111', 25000),
  ('22222222-2222-4222-8222-222222222222', 18000);

insert into public.stations (
  id, restaurant_id, name, sla_amber_seconds, sla_red_seconds, invoice_prefix
)
values
  ('11111111-1111-4111-8111-11111111aa01', '11111111-1111-4111-8111-111111111111', 'Kitchen', 300, 600, 'HK'),
  ('11111111-1111-4111-8111-11111111aa10', '11111111-1111-4111-8111-111111111111', 'Bar', 120, 240, 'HB'),
  ('22222222-2222-4222-8222-22222222bb01', '22222222-2222-4222-8222-222222222222', 'Kitchen', 300, 600, 'TK'),
  ('22222222-2222-4222-8222-22222222bb10', '22222222-2222-4222-8222-222222222222', 'Bar', 120, 240, 'TB');

insert into public.menu_categories (id, restaurant_id, name)
values
  ('11111111-1111-4111-8111-11111111aa02', '11111111-1111-4111-8111-111111111111', 'Mains'),
  ('22222222-2222-4222-8222-22222222bb02', '22222222-2222-4222-8222-222222222222', 'Mains');

insert into public.menu_items (
  id, restaurant_id, category_id, station_id, name, diet, sku
)
values
  (
    '11111111-1111-4111-8111-11111111aa03',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111aa02',
    '11111111-1111-4111-8111-11111111aa01',
    'Masala dosa',
    'veg',
    'DOSA'
  ),
  (
    '22222222-2222-4222-8222-22222222bb03',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222bb02',
    '22222222-2222-4222-8222-22222222bb01',
    'Test dosa',
    'veg',
    'DOSA'
  ),
  (
    '11111111-1111-4111-8111-11111111aa12',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111aa02',
    '11111111-1111-4111-8111-11111111aa10',
    'Lime soda',
    'veg',
    'SODA'
  ),
  (
    '22222222-2222-4222-8222-22222222bb12',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222bb02',
    '22222222-2222-4222-8222-22222222bb10',
    'Test soda',
    'veg',
    'SODA'
  );

insert into public.menu_item_variants (id, restaurant_id, item_id, name, price_paise)
values
  ('11111111-1111-4111-8111-11111111aa04', '11111111-1111-4111-8111-111111111111', '11111111-1111-4111-8111-11111111aa03', 'Regular', 10000),
  ('22222222-2222-4222-8222-22222222bb04', '22222222-2222-4222-8222-222222222222', '22222222-2222-4222-8222-22222222bb03', 'Regular', 10000),
  ('11111111-1111-4111-8111-11111111aa13', '11111111-1111-4111-8111-111111111111', '11111111-1111-4111-8111-11111111aa12', 'Regular', 5000),
  ('22222222-2222-4222-8222-22222222bb13', '22222222-2222-4222-8222-222222222222', '22222222-2222-4222-8222-22222222bb12', 'Regular', 5000);

insert into public.addon_groups (id, restaurant_id, item_id, name, min_select, max_select)
values
  ('11111111-1111-4111-8111-11111111aa05', '11111111-1111-4111-8111-111111111111', '11111111-1111-4111-8111-11111111aa03', 'Sides', 0, 1),
  ('22222222-2222-4222-8222-22222222bb05', '22222222-2222-4222-8222-222222222222', '22222222-2222-4222-8222-22222222bb03', 'Sides', 0, 1);

insert into public.addons (id, restaurant_id, group_id, name, price_paise)
values
  ('11111111-1111-4111-8111-11111111aa06', '11111111-1111-4111-8111-111111111111', '11111111-1111-4111-8111-11111111aa05', 'Extra chutney', 2000),
  ('22222222-2222-4222-8222-22222222bb06', '22222222-2222-4222-8222-222222222222', '22222222-2222-4222-8222-22222222bb05', 'Extra chutney', 2000);

insert into public.price_lists (id, restaurant_id, order_type, name)
values
  ('11111111-1111-4111-8111-11111111aa07', '11111111-1111-4111-8111-111111111111', 'dine_in', 'dine_in'),
  ('11111111-1111-4111-8111-11111111aa08', '11111111-1111-4111-8111-111111111111', 'takeaway', 'takeaway'),
  ('11111111-1111-4111-8111-11111111aa09', '11111111-1111-4111-8111-111111111111', 'delivery', 'delivery'),
  ('11111111-1111-4111-8111-11111111aa0a', '11111111-1111-4111-8111-111111111111', 'aggregator', 'aggregator'),
  ('22222222-2222-4222-8222-22222222bb07', '22222222-2222-4222-8222-222222222222', 'dine_in', 'dine_in'),
  ('22222222-2222-4222-8222-22222222bb08', '22222222-2222-4222-8222-222222222222', 'takeaway', 'takeaway'),
  ('22222222-2222-4222-8222-22222222bb09', '22222222-2222-4222-8222-222222222222', 'delivery', 'delivery'),
  ('22222222-2222-4222-8222-22222222bb0a', '22222222-2222-4222-8222-222222222222', 'aggregator', 'aggregator');

insert into public.price_list_items (restaurant_id, price_list_id, variant_id, price_paise)
values
  ('11111111-1111-4111-8111-111111111111', '11111111-1111-4111-8111-11111111aa07', '11111111-1111-4111-8111-11111111aa04', 12000),
  ('11111111-1111-4111-8111-111111111111', '11111111-1111-4111-8111-11111111aa09', '11111111-1111-4111-8111-11111111aa04', 9000);

insert into public.discount_rules (
  id, restaurant_id, name, kind, percent_bp, scope, requires_manager_approval
)
values
  ('11111111-1111-4111-8111-11111111aa0e', '11111111-1111-4111-8111-111111111111', 'Staff meal', 'percent', 1000, 'bill', false),
  ('22222222-2222-4222-8222-22222222bb0e', '22222222-2222-4222-8222-222222222222', 'Staff meal', 'percent', 1000, 'bill', false),
  (
    '11111111-1111-4111-8111-11111111aa0f',
    '11111111-1111-4111-8111-111111111111',
    'Manager special',
    'percent',
    500,
    'bill',
    true
  );

insert into public.discount_role_caps (restaurant_id, rule_id, role, max_paise)
values
  ('11111111-1111-4111-8111-111111111111', '11111111-1111-4111-8111-11111111aa0e', 'cashier', 5000),
  ('22222222-2222-4222-8222-222222222222', '22222222-2222-4222-8222-22222222bb0e', 'cashier', 5000);

insert into public.customers (id, restaurant_id, name, phone)
values
  (
    '11111111-1111-4111-8111-11111111c001',
    '11111111-1111-4111-8111-111111111111',
    'Harbour guest',
    '9000000001'
  ),
  (
    '22222222-2222-4222-8222-22222222c001',
    '22222222-2222-4222-8222-222222222222',
    'Counter guest',
    '9000000002'
  );

insert into public.bill_counters (restaurant_id, fy, terminal_id, last_number)
values
  (
    '11111111-1111-4111-8111-111111111111',
    '2026-27',
    '00000000-0000-0000-0000-000000000000',
    1
  ),
  (
    '22222222-2222-4222-8222-222222222222',
    '2026-27',
    '00000000-0000-0000-0000-000000000000',
    1
  );

insert into public.bills (
  id,
  restaurant_id,
  bill_no,
  fy,
  order_type,
  customer_id,
  status,
  subtotal_paise,
  discount_paise,
  tax_breakup,
  round_off_paise,
  total_paise,
  business_date,
  created_by,
  settled_by
)
values
  (
    '11111111-1111-4111-8111-11111111d001',
    '11111111-1111-4111-8111-111111111111',
    'HC/2026-27/000001',
    '2026-27',
    'dine_in',
    '11111111-1111-4111-8111-11111111c001',
    'settled',
    0,
    0,
    '{"taxable_paise":0,"cgst_paise":0,"sgst_paise":0,"igst_paise":0,"service_paise":0,"packaging_paise":0}'::jsonb,
    0,
    0,
    '2026-11-24',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
  ),
  (
    '22222222-2222-4222-8222-22222222d001',
    '22222222-2222-4222-8222-222222222222',
    'TC/2026-27/000001',
    '2026-27',
    'dine_in',
    '22222222-2222-4222-8222-22222222c001',
    'settled',
    0,
    0,
    '{"taxable_paise":0,"cgst_paise":0,"sgst_paise":0,"igst_paise":0,"service_paise":0,"packaging_paise":0}'::jsonb,
    0,
    0,
    '2026-11-24',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
  );

insert into public.bill_lines (
  id,
  restaurant_id,
  bill_id,
  kind,
  menu_item_id,
  variant_id,
  category_id,
  item_name,
  variant_name,
  qty,
  unit_price_paise,
  tax_rate_bp,
  tax_inclusive,
  line_total_paise
)
values
  (
    '11111111-1111-4111-8111-11111111d011',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111d001',
    'item',
    '11111111-1111-4111-8111-11111111aa03',
    '11111111-1111-4111-8111-11111111aa04',
    '11111111-1111-4111-8111-11111111aa02',
    'Masala dosa',
    'Regular',
    1,
    0,
    0,
    false,
    0
  ),
  (
    '22222222-2222-4222-8222-22222222d011',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222d001',
    'item',
    '22222222-2222-4222-8222-22222222bb03',
    '22222222-2222-4222-8222-22222222bb04',
    '22222222-2222-4222-8222-22222222bb02',
    'Test dosa',
    'Regular',
    1,
    0,
    0,
    false,
    0
  );

insert into public.kots (id, restaurant_id, bill_id, station_id, kot_no)
values (
  '22222222-2222-4222-8222-22222222d031',
  '22222222-2222-4222-8222-222222222222',
  '22222222-2222-4222-8222-22222222d001',
  '22222222-2222-4222-8222-22222222bb01',
  50
);

select set_config('app.kot_write', 'on', false);
update public.kot_items set status = 'preparing' where status = 'new';
update public.kot_items set status = 'ready' where status = 'preparing';
update public.kot_items set status = 'served' where status = 'ready';

insert into public.bill_events (
  id, restaurant_id, bill_id, actor_id, action, before, after, reason
)
values
  (
    '11111111-1111-4111-8111-11111111d021',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111d001',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    'settled',
    '{"status":"open","total_paise":0}'::jsonb,
    '{"status":"settled","total_paise":0}'::jsonb,
    null
  ),
  (
    '22222222-2222-4222-8222-22222222d021',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222d001',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
    'settled',
    '{"status":"open","total_paise":0}'::jsonb,
    '{"status":"settled","total_paise":0}'::jsonb,
    null
  );

insert into public.payment_channels (id, restaurant_id, type, label, vpa, enabled, config)
values
  (
    '11111111-1111-4111-8111-11111111c0a1',
    '11111111-1111-4111-8111-111111111111',
    'upi_manual',
    'PhonePe QR',
    'harbour@ybl',
    true,
    '{"payee_name":"Annamithra"}'::jsonb
  ),
  (
    '11111111-1111-4111-8111-11111111c0a2',
    '11111111-1111-4111-8111-111111111111',
    'upi_manual',
    'GPay QR',
    'harbour@okaxis',
    true,
    '{"payee_name":"Annamithra"}'::jsonb
  ),
  (
    '22222222-2222-4222-8222-22222222c0a1',
    '22222222-2222-4222-8222-222222222222',
    'upi_manual',
    'PhonePe QR',
    'test@ybl',
    true,
    '{"payee_name":"Test Cafe"}'::jsonb
  ),
  (
    '22222222-2222-4222-8222-22222222c0a2',
    '22222222-2222-4222-8222-222222222222',
    'upi_manual',
    'GPay QR',
    'test@okaxis',
    true,
    '{"payee_name":"Test Cafe"}'::jsonb
  )
on conflict (id) do nothing;

insert into public.feature_flags (restaurant_id, key, enabled)
values
  ('11111111-1111-4111-8111-111111111111', 'razorpay', false),
  ('22222222-2222-4222-8222-222222222222', 'razorpay', false)
on conflict (restaurant_id, key) do nothing;

insert into public.payment_refunds (
  id, restaurant_id, payment_id, amount_paise, reason, created_by
)
select
  '11111111-1111-4111-8111-11111111c0d1',
  payment.restaurant_id,
  payment.id,
  100,
  'Opening balance',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
from public.payments as payment
where payment.restaurant_id = '11111111-1111-4111-8111-111111111111'
order by payment.created_at
limit 1
on conflict (id) do nothing;

insert into public.payment_refunds (
  id, restaurant_id, payment_id, amount_paise, reason, created_by
)
select
  '22222222-2222-4222-8222-22222222c0d1',
  payment.restaurant_id,
  payment.id,
  100,
  'Opening balance',
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
from public.payments as payment
where payment.restaurant_id = '22222222-2222-4222-8222-222222222222'
order by payment.created_at
limit 1
on conflict (id) do nothing;

insert into public.statement_imports (id, restaurant_id, business_date, created_by)
values
  (
    '11111111-1111-4111-8111-11111111c0b1',
    '11111111-1111-4111-8111-111111111111',
    '2026-11-24',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
  ),
  (
    '22222222-2222-4222-8222-22222222c0b1',
    '22222222-2222-4222-8222-222222222222',
    '2026-11-24',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
  )
on conflict (id) do nothing;

insert into public.statement_rows (
  id, restaurant_id, import_id, amount_paise, utr, reference
)
values
  (
    '11111111-1111-4111-8111-11111111c0c1',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111c0b1',
    100,
    '0000',
    'seed'
  ),
  (
    '22222222-2222-4222-8222-22222222c0c1',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222c0b1',
    100,
    '0000',
    'seed'
  )
on conflict (id) do nothing;

insert into public.notifications (
  id, restaurant_id, user_id, action, title, body, amount_paise
)
values
  (
    '11111111-1111-4111-8111-11111111e001',
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3',
    'voided',
    'Seed notice',
    'Annamithra cashier',
    0
  ),
  (
    '11111111-1111-4111-8111-11111111e002',
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    'returned',
    'Seed notice',
    'Annamithra owner',
    0
  ),
  (
    '22222222-2222-4222-8222-22222222e001',
    '22222222-2222-4222-8222-222222222222',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2',
    'voided',
    'Seed notice',
    'Test cashier',
    0
  ),
  (
    '22222222-2222-4222-8222-22222222e002',
    '22222222-2222-4222-8222-222222222222',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
    'returned',
    'Seed notice',
    'Test owner',
    0
  )
on conflict (id) do nothing;

insert into public.bill_action_requests (
  id, restaurant_id, bill_id, action, reason_code, reason, requested_by
)
values
  (
    '11111111-1111-4111-8111-11111111e011',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111d001',
    'void',
    'other',
    'Seed request',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3'
  ),
  (
    '22222222-2222-4222-8222-22222222e011',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222d001',
    'void',
    'other',
    'Seed request',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2'
  )
on conflict (id) do nothing;

-- One revision each, so isolation can be checked (docs/bill-revisions.md).
insert into public.bill_revisions (
  id, restaurant_id, bill_id, revision_no, snapshot, total_paise, reason
)
values
  (
    '11111111-1111-4111-8111-11111111e031',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111d001',
    1,
    '{"lines": []}',
    0,
    'Seed revision'
  ),
  (
    '22222222-2222-4222-8222-22222222e031',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222d001',
    1,
    '{"lines": []}',
    0,
    'Seed revision'
  )
on conflict (id) do nothing;

insert into public.discount_requests (
  id, restaurant_id, rule_id, order_ref, subtotal_paise, reason, status, requested_by
)
values
  (
    '11111111-1111-4111-8111-11111111e021',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111aa0f',
    'seed',
    12000,
    'Seed request',
    'declined',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3'
  ),
  (
    '22222222-2222-4222-8222-22222222e021',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222bb0e',
    'seed',
    12000,
    'Seed request',
    'declined',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2'
  )
on conflict (id) do nothing;

insert into public.service_requests (id, restaurant_id, table_id, kind)
select
  seed.id,
  dining.restaurant_id,
  dining.id,
  'call_staff'
from (
  values
    (
      '11111111-1111-4111-8111-11111111e201'::uuid,
      'harbour-table-1'
    ),
    (
      '22222222-2222-4222-8222-22222222e201'::uuid,
      'test-table-1'
    )
) as seed (id, token)
join public.dining_tables as dining on dining.qr_token = seed.token
on conflict (id) do nothing;

insert into public.customer_orders (
  id, restaurant_id, table_id, bill_id, order_ref, status
)
select
  seed.id,
  bill.restaurant_id,
  dining.id,
  bill.id,
  seed.order_ref,
  'accepted'
from (
  values
    (
      '11111111-1111-4111-8111-11111111e211'::uuid,
      '11111111-1111-4111-8111-11111111d001'::uuid,
      'harbour-table-1',
      'seedharbourorder0000000000000001'
    ),
    (
      '22222222-2222-4222-8222-22222222e211'::uuid,
      '22222222-2222-4222-8222-22222222d001'::uuid,
      'test-table-1',
      'seedtestorder00000000000000000001'
    )
) as seed (id, bill_id, token, order_ref)
join public.bills as bill on bill.id = seed.bill_id
join public.dining_tables as dining on dining.qr_token = seed.token
on conflict (id) do nothing;

insert into public.bill_feedback (
  id, restaurant_id, bill_id, table_id, rating, comment
)
select
  seed.id,
  bill.restaurant_id,
  bill.id,
  dining.id,
  5,
  'Seed visit'
from (
  values
    (
      '11111111-1111-4111-8111-11111111e221'::uuid,
      '11111111-1111-4111-8111-11111111d001'::uuid,
      'harbour-table-1'
    ),
    (
      '22222222-2222-4222-8222-22222222e221'::uuid,
      '22222222-2222-4222-8222-22222222d001'::uuid,
      'test-table-1'
    )
) as seed (id, bill_id, token)
join public.bills as bill on bill.id = seed.bill_id
join public.dining_tables as dining on dining.qr_token = seed.token
on conflict (id) do nothing;

-- Inventory fixtures. Same rows as the inventory migration, for a database seeded after migrations.

insert into public.inventory_items (
  id, restaurant_id, name, item_type, base_unit, purchase_unit,
  conversion_factor, avg_cost_paise, min_level
)
select
  seed.id,
  seed.restaurant_id,
  seed.name,
  seed.item_type,
  seed.base_unit,
  seed.purchase_unit,
  seed.conversion_factor,
  seed.avg_cost_paise,
  seed.min_level
from (
  values
    (
      '11111111-1111-4111-8111-11111111f301'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'House milk', 'raw', 'ml', 'litre', 1000::numeric, 8000::bigint, 0::numeric
    ),
    (
      '11111111-1111-4111-8111-11111111f302'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'House coffee', 'semi_finished', 'g', 'g', 1::numeric, 200::bigint, 0::numeric
    ),
    (
      '11111111-1111-4111-8111-11111111f303'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'House grounds', 'finished', 'g', 'g', 1::numeric, 0::bigint, 0::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f301'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'House milk', 'raw', 'ml', 'litre', 1000::numeric, 8000::bigint, 0::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f302'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'House coffee', 'semi_finished', 'g', 'g', 1::numeric, 200::bigint, 0::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f303'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'House grounds', 'finished', 'g', 'g', 1::numeric, 0::bigint, 0::numeric
    )
) as seed (
  id, restaurant_id, name, item_type, base_unit, purchase_unit,
  conversion_factor, avg_cost_paise, min_level
)
where exists (
  select 1 from public.restaurants as restaurant
  where restaurant.id = seed.restaurant_id
)
on conflict (id) do nothing;

insert into public.recipes (id, restaurant_id, inventory_item_id)
select seed.id, seed.restaurant_id, seed.item_id
from (
  values
    (
      '11111111-1111-4111-8111-11111111f311'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f302'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f311'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f302'::uuid
    )
) as seed (id, restaurant_id, item_id)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.recipe_lines (id, restaurant_id, recipe_id, item_id, qty_base, wastage_bp)
select seed.id, seed.restaurant_id, seed.recipe_id, seed.item_id, seed.qty_base, 0
from (
  values
    (
      '11111111-1111-4111-8111-11111111f321'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f311'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      50::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f321'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f311'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      50::numeric
    )
) as seed (id, restaurant_id, recipe_id, item_id, qty_base)
where exists (
  select 1 from public.recipes as recipe where recipe.id = seed.recipe_id
)
on conflict (id) do nothing;

insert into public.recipe_outputs (id, restaurant_id, recipe_id, item_id, qty_base)
select seed.id, seed.restaurant_id, seed.recipe_id, seed.item_id, 1
from (
  values
    (
      '11111111-1111-4111-8111-11111111f331'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f311'::uuid,
      '11111111-1111-4111-8111-11111111f303'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f331'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f311'::uuid,
      '22222222-2222-4222-8222-22222222f303'::uuid
    )
) as seed (id, restaurant_id, recipe_id, item_id)
where exists (
  select 1 from public.recipes as recipe where recipe.id = seed.recipe_id
)
on conflict (id) do nothing;

insert into public.stock_movements (
  id, restaurant_id, item_id, movement_type, qty, reason, created_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, seed.movement_type, seed.qty, seed.reason, seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f341'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'purchase', 1000::numeric, 'Purchase',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '11111111-1111-4111-8111-11111111f342'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'wastage', -1::numeric, 'spoilage',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f341'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'purchase', 1000::numeric, 'Purchase',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f342'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'wastage', -1::numeric, 'spoilage',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, item_id, movement_type, qty, reason, created_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.stock_counts (
  id, restaurant_id, item_id, system_qty, counted_qty, variance_qty, note, created_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, 999, 999, 0, 'Opening count', seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f351'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f351'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, item_id, created_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.stock_wastage (
  id, restaurant_id, item_id, qty_base, reason, note, cost_paise, created_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, 1, 'spoilage', 'Opening wastage', 8, seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f361'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f361'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, item_id, created_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.wastage_requests (
  id, restaurant_id, item_id, qty_base, reason, note, cost_paise, requested_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, 2, 'expired', 'Opening request', 16, seed.requested_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f371'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f371'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2'::uuid
    )
) as seed (id, restaurant_id, item_id, requested_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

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

