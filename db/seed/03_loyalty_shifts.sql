-- Mirror migration backfill seed rows for loyalty, shifts, attendance, and expenses
-- on fresh test databases where db/seed runs after the schema.

insert into public.discount_rules (
  id, restaurant_id, name, kind, percent_bp, scope, requires_manager_approval, active
)
values
  ('11111111-1111-4111-8111-11111111aa10', '11111111-1111-4111-8111-111111111111', 'Membership Gold', 'percent', 1000, 'bill', false, true),
  ('22222222-2222-4222-8222-22222222bb10', '22222222-2222-4222-8222-222222222222', 'Membership Gold', 'percent', 1000, 'bill', false, true),
  ('11111111-1111-4111-8111-11111111aa11', '11111111-1111-4111-8111-111111111111', 'Membership Silver', 'percent', 500, 'bill', false, true),
  ('22222222-2222-4222-8222-22222222bb11', '22222222-2222-4222-8222-222222222222', 'Membership Silver', 'percent', 500, 'bill', false, true)
on conflict (id) do nothing;

insert into public.discount_role_caps (restaurant_id, rule_id, role, max_paise)
select rule.restaurant_id, rule.id, billing_role.role, 5000
from public.discount_rules as rule
cross join (
  values
    ('owner'::public.staff_role),
    ('manager'::public.staff_role),
    ('cashier'::public.staff_role),
    ('captain'::public.staff_role)
) as billing_role (role)
where rule.id in (
  '11111111-1111-4111-8111-11111111aa10',
  '22222222-2222-4222-8222-22222222bb10'
)
on conflict (rule_id, role) do nothing;

insert into public.discount_role_caps (restaurant_id, rule_id, role, max_paise)
select rule.restaurant_id, rule.id, billing_role.role, 3000
from public.discount_rules as rule
cross join (
  values
    ('owner'::public.staff_role),
    ('manager'::public.staff_role),
    ('cashier'::public.staff_role),
    ('captain'::public.staff_role)
) as billing_role (role)
where rule.id in (
  '11111111-1111-4111-8111-11111111aa11',
  '22222222-2222-4222-8222-22222222bb11'
)
on conflict (rule_id, role) do nothing;

insert into public.loyalty_programs (
  id, restaurant_id, earn_spend_paise, redeem_value_paise, expiry_days, active
)
values
  ('11111111-1111-4111-8111-11111111c201', '11111111-1111-4111-8111-111111111111', 100, 100, 365, true),
  ('22222222-2222-4222-8222-22222222c201', '22222222-2222-4222-8222-222222222222', 100, 100, 365, true)
on conflict (id) do nothing;

insert into public.membership_tiers (
  id, restaurant_id, name, rank, discount_rule_id, min_lifetime_spend_paise, perks, validity_days, active
)
values
  (
    '11111111-1111-4111-8111-11111111c101',
    '11111111-1111-4111-8111-111111111111',
    'Gold',
    10,
    '11111111-1111-4111-8111-11111111aa10',
    null,
    'Birthday dessert',
    null,
    true
  ),
  (
    '22222222-2222-4222-8222-22222222c101',
    '22222222-2222-4222-8222-222222222222',
    'Gold',
    10,
    '22222222-2222-4222-8222-22222222bb10',
    null,
    'Birthday dessert',
    null,
    true
  ),
  (
    '11111111-1111-4111-8111-11111111c102',
    '11111111-1111-4111-8111-111111111111',
    'Silver',
    5,
    '11111111-1111-4111-8111-11111111aa11',
    100000,
    'Priority seating',
    365,
    true
  ),
  (
    '22222222-2222-4222-8222-22222222c102',
    '22222222-2222-4222-8222-222222222222',
    'Silver',
    5,
    '22222222-2222-4222-8222-22222222bb11',
    100000,
    'Priority seating',
    365,
    true
  )
on conflict (id) do nothing;

insert into public.customer_memberships (
  id, restaurant_id, customer_id, tier_id, source, valid_from, valid_until, enrolled_by
)
values
  (
    '11111111-1111-4111-8111-11111111c111',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111c001',
    '11111111-1111-4111-8111-11111111c101',
    'manual',
    '2026-11-01',
    '2027-11-01',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
  ),
  (
    '22222222-2222-4222-8222-22222222c111',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222c001',
    '22222222-2222-4222-8222-22222222c101',
    'manual',
    '2026-11-01',
    '2027-11-01',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
  )
on conflict (id) do nothing;

insert into public.loyalty_ledger (
  id, restaurant_id, customer_id, kind, points, reason, business_date
)
values
  (
    '11111111-1111-4111-8111-11111111c301',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111c001',
    'adjust',
    1,
    'Opening points',
    '2026-11-24'
  ),
  (
    '22222222-2222-4222-8222-22222222c301',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222c001',
    'adjust',
    1,
    'Opening points',
    '2026-11-24'
  )
on conflict (id) do nothing;

with inserted as (
  insert into public.customer_visits (
    id, restaurant_id, customer_id, bill_id, spend_paise, business_date
  )
  select
    case bill.id
      when '11111111-1111-4111-8111-11111111d001' then '11111111-1111-4111-8111-11111111c401'::uuid
      else '22222222-2222-4222-8222-22222222c401'::uuid
    end,
    bill.restaurant_id,
    bill.customer_id,
    bill.id,
    bill.total_paise,
    bill.business_date
  from public.bills as bill
  where bill.id in (
    '11111111-1111-4111-8111-11111111d001',
    '22222222-2222-4222-8222-22222222d001'
  )
    and bill.customer_id is not null
  on conflict (bill_id) do nothing
  returning customer_id, spend_paise, business_date
)
update public.customers as person
set
  visit_count = person.visit_count + 1,
  lifetime_spend_paise = person.lifetime_spend_paise + inserted.spend_paise,
  last_visit_on = case
    when person.last_visit_on is null or inserted.business_date > person.last_visit_on
      then inserted.business_date
    else person.last_visit_on
  end
from inserted
where person.id = inserted.customer_id;

insert into public.expense_policies (restaurant_id, approval_limit_paise)
values
  ('11111111-1111-4111-8111-111111111111', 500000),
  ('22222222-2222-4222-8222-222222222222', 500000)
on conflict (restaurant_id) do nothing;

insert into public.expense_categories (id, restaurant_id, name)
values
  ('11111111-1111-4111-8111-11111111e301', '11111111-1111-4111-8111-111111111111', 'Supplies'),
  ('22222222-2222-4222-8222-22222222e301', '22222222-2222-4222-8222-222222222222', 'Supplies')
on conflict (id) do nothing;

insert into public.attendance_settings (restaurant_id)
values
  ('11111111-1111-4111-8111-111111111111'),
  ('22222222-2222-4222-8222-222222222222')
on conflict (restaurant_id) do nothing;

insert into public.shifts (
  id, restaurant_id, terminal_id, opened_by, closed_by, status,
  opening_cash_paise, counted_cash_paise, expected_cash_paise, variance_paise,
  handover_note, business_date, opened_at, closed_at
)
select
  case till.restaurant_id
    when '11111111-1111-4111-8111-111111111111'
      then '11111111-1111-4111-8111-11111111e401'::uuid
    else '22222222-2222-4222-8222-22222222e401'::uuid
  end,
  till.restaurant_id,
  till.id,
  case till.restaurant_id
    when '11111111-1111-4111-8111-111111111111'
      then 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    else 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
  end,
  case till.restaurant_id
    when '11111111-1111-4111-8111-111111111111'
      then 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    else 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
  end,
  'closed',
  100,
  0,
  0,
  0,
  'Seed shift',
  '2026-11-24',
  '2026-11-24 04:00:00+00',
  '2026-11-24 16:00:00+00'
from public.terminals as till
where till.name in ('Annamithra till', 'Test till')
on conflict (id) do nothing;

insert into public.cash_drops (
  id, restaurant_id, shift_id, amount_paise, note, actor_id, business_date
)
select
  case shift.restaurant_id
    when '11111111-1111-4111-8111-111111111111'
      then '11111111-1111-4111-8111-11111111e501'::uuid
    else '22222222-2222-4222-8222-22222222e501'::uuid
  end,
  shift.restaurant_id,
  shift.id,
  100,
  'Seed drop',
  shift.opened_by,
  shift.business_date
from public.shifts as shift
where shift.id in (
  '11111111-1111-4111-8111-11111111e401',
  '22222222-2222-4222-8222-22222222e401'
)
on conflict (id) do nothing;

insert into public.expenses (
  id, restaurant_id, category_id, amount_paise, payment_mode, status,
  note, business_date, created_by, approved_by, approved_at
)
values
  (
    '11111111-1111-4111-8111-11111111e601',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111e301',
    100,
    'other',
    'approved',
    'Seed expense',
    '2026-11-24',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    '2026-11-24 05:00:00+00'
  ),
  (
    '22222222-2222-4222-8222-22222222e601',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222e301',
    100,
    'other',
    'approved',
    'Seed expense',
    '2026-11-24',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
    '2026-11-24 05:00:00+00'
  )
on conflict (id) do nothing;

insert into public.attendance_entries (
  id, restaurant_id, user_id, method, clock_in_at, clock_out_at, business_date
)
values
  (
    '11111111-1111-4111-8111-11111111e701',
    '11111111-1111-4111-8111-111111111111',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    'tap',
    '2026-11-24 04:00:00+00',
    '2026-11-24 12:00:00+00',
    '2026-11-24'
  ),
  (
    '22222222-2222-4222-8222-22222222e701',
    '22222222-2222-4222-8222-222222222222',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
    'tap',
    '2026-11-24 04:00:00+00',
    '2026-11-24 12:00:00+00',
    '2026-11-24'
  )
on conflict (id) do nothing;

insert into public.attendance_corrections (
  id, restaurant_id, entry_id, before, after, reason, actor_id
)
values
  (
    '11111111-1111-4111-8111-11111111e801',
    '11111111-1111-4111-8111-111111111111',
    '11111111-1111-4111-8111-11111111e701',
    '{"clockInAt":"2026-11-24T03:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
    '{"clockInAt":"2026-11-24T04:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
    'Seed correction',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
  ),
  (
    '22222222-2222-4222-8222-22222222e801',
    '22222222-2222-4222-8222-222222222222',
    '22222222-2222-4222-8222-22222222e701',
    '{"clockInAt":"2026-11-24T03:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
    '{"clockInAt":"2026-11-24T04:00:00Z","clockOutAt":"2026-11-24T12:00:00Z"}'::jsonb,
    'Seed correction',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
  )
on conflict (id) do nothing;

insert into public.reservations (
  id, restaurant_id, table_id, guest_name, phone, party_size,
  reserved_for, grace_minutes, status, released_at, created_by
)
select
  case
    when tbl.restaurant_id = '11111111-1111-4111-8111-111111111111'
      then '11111111-1111-4111-8111-11111111e901'::uuid
    else '22222222-2222-4222-8222-22222222e901'::uuid
  end,
  tbl.restaurant_id,
  tbl.id,
  'Seed Guest',
  '9876543210',
  2,
  '2026-11-24 12:00:00+00',
  15,
  'released',
  '2026-11-24 12:15:00+00',
  case
    when tbl.restaurant_id = '11111111-1111-4111-8111-111111111111'
      then 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    else 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
  end
from public.dining_tables as tbl
where tbl.qr_token in ('harbour-table-1', 'test-table-1')
on conflict (id) do nothing;

insert into public.shift_checklist_templates (
  restaurant_id, kind, label, sort_order, active
)
select
  r.id,
  seed.kind,
  seed.label,
  seed.sort_order,
  true
from public.restaurants as r
cross join (
  values
    ('opening', 'Count opening cash drawer float', 1),
    ('opening', 'Verify thermal printer paper and UPI terminal', 2),
    ('closing', 'Clear open table bills and pending UPI confirmations', 1),
    ('closing', 'Count cash drawer by denomination', 2),
    ('closing', 'Lock cash box and power down counter station', 3)
) as seed (kind, label, sort_order)
where r.id in (
  '11111111-1111-4111-8111-111111111111',
  '22222222-2222-4222-8222-222222222222'
)
and not exists (
  select 1
  from public.shift_checklist_templates as existing
  where existing.restaurant_id = r.id
);
