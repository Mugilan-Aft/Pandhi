begin;

select no_plan();

create function pg_temp.act(p_user uuid, p_role text, p_sql text)
returns text
language plpgsql
set search_path = ''
as $$
declare
  outcome text;
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', p_user, 'role', p_role)::text,
    true
  );
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  execute format('set local role %I', p_role);
  begin
    execute p_sql;
    outcome := 'OK';
  exception
    when others then
      outcome := sqlstate;
  end;
  execute 'reset role';
  return outcome;
end;
$$;

create function pg_temp.affected(p_user uuid, p_role text, p_sql text)
returns bigint
language plpgsql
set search_path = ''
as $$
declare
  n bigint;
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', p_user, 'role', p_role)::text,
    true
  );
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  execute format('set local role %I', p_role);
  begin
    execute p_sql;
    get diagnostics n = row_count;
  exception
    when insufficient_privilege then
      -- Some tables, such as bill_feedback, revoke direct writes. That is
      -- still a cross-tenant denial: the cashier changes no rows.
      n := 0;
  end;
  execute 'reset role';
  return n;
end;
$$;

create function pg_temp.visible_count(p_user uuid, p_role text, p_table text, p_restaurant uuid)
returns bigint
language plpgsql
set search_path = ''
as $$
declare
  n bigint;
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', p_user, 'role', p_role)::text,
    true
  );
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  execute format('set local role %I', p_role);
  execute format(
    'select count(*) from public.%I where restaurant_id = $1',
    p_table
  )
  into n
  using p_restaurant;
  execute 'reset role';
  return n;
end;
$$;

create function pg_temp.run_checks()
returns setof text
language plpgsql
set search_path = extensions, public, pg_temp
as $$
declare
  cashier_a uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';
  -- Settings events are for owners and managers only.
  owner_a uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  kitchen_a uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4';
  restaurant_a uuid := '11111111-1111-4111-8111-111111111111';
  restaurant_b uuid := '22222222-2222-4222-8222-222222222222';
  spare_user uuid := 'cccccccc-cccc-4ccc-8ccc-ccccccccccc1';
  tbl text;
  update_col text;
  seen bigint;
  outcome text;
  statement text;
  tables text[];
begin
  select coalesce(array_agg(c.relname order by c.relname), '{}')
  into tables
  from pg_class as c
  join pg_namespace as n on n.oid = c.relnamespace
  where n.nspname = 'public'
    and c.relkind = 'r'
    and c.relrowsecurity;

  return next ok(
    tables = array[
      'addon_groups',
      'addons',
      'aggregator_events',
      'attendance_corrections',
      'attendance_entries',
      'attendance_settings',
      'bill_action_requests',
      'bill_counters',
      'bill_events',
      'bill_feedback',
      'bill_lines',
      'bill_links',
      'bill_revisions',
      'bills',
      'cash_drops',
      'channel_prices',
      'customer_memberships',
      'customer_orders',
      'customer_visits',
      'customers',
      'dining_tables',
      'discount_requests',
      'discount_role_caps',
      'discount_rules',
      'expense_categories',
      'expense_policies',
      'expenses',
      'feature_flags',
      'floors',
      'goods_receipt_lines',
      'goods_receipts',
      'inventory_items',
      'kot_items',
      'kots',
      'loyalty_ledger',
      'loyalty_programs',
      'membership_tiers',
      'menu_categories',
      'menu_item_variants',
      'menu_items',
      'message_log',
      'notifications',
      'payment_channels',
      'payment_refunds',
      'payments',
      'price_list_items',
      'price_lists',
      'purchase_order_lines',
      'purchase_orders',
      'purchase_returns',
      'recipe_lines',
      'recipe_outputs',
      'recipes',
      'reservations',
      'restaurants',
      'sales_channels',
      'service_requests',
      'settings_events',
      'shift_checklist_templates',
      'shifts',
      'staff',
      'statement_imports',
      'statement_rows',
      'stations',
      'stock_counts',
      'stock_movements',
      'stock_wastage',
      'terminals',
      'vendor_contacts',
      'vendor_price_history',
      'vendors',
      'wastage_requests'
    ]::text[],
    'isolation covers every public table'
  );

  -- The seed has no settings events; give each restaurant one.
  insert into public.settings_events (restaurant_id, action)
  values (restaurant_a, 'logo_removed'), (restaurant_b, 'logo_removed');

  foreach tbl in array tables loop
    if tbl = 'settings_events' then
      seen := pg_temp.visible_count(owner_a, 'authenticated', tbl, restaurant_a);
      return next ok(seen >= 1, 'owner A can see own settings_events rows');
      seen := pg_temp.visible_count(cashier_a, 'authenticated', tbl, restaurant_a);
      return next ok(seen = 0, 'cashier A cannot see settings_events rows');
    else
      seen := pg_temp.visible_count(cashier_a, 'authenticated', tbl, restaurant_a);
      return next ok(seen >= 1, format('cashier A can see own %s rows', tbl));
    end if;

    seen := pg_temp.visible_count(cashier_a, 'authenticated', tbl, restaurant_b);
    return next ok(seen = 0, format('cashier A cannot select %s rows of B', tbl));

    statement := case tbl
      when 'staff' then format(
        'insert into public.staff (restaurant_id, user_id, role) values (%L, %L, %L)',
        restaurant_b,
        spare_user,
        'cashier'
      )
      when 'menu_items' then format(
        'insert into public.menu_items (restaurant_id, station_id, name) values (%L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222bb01',
        'Probe'
      )
      when 'menu_item_variants' then format(
        'insert into public.menu_item_variants (restaurant_id, item_id, name, price_paise) values (%L, %L, %L, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222bb03',
        'Probe'
      )
      when 'addon_groups' then format(
        'insert into public.addon_groups (restaurant_id, item_id, name) values (%L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222bb03',
        'Probe'
      )
      when 'addons' then format(
        'insert into public.addons (restaurant_id, group_id, name, price_paise) values (%L, %L, %L, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222bb05',
        'Probe'
      )
      when 'price_lists' then format(
        'insert into public.price_lists (restaurant_id, order_type, name) values (%L, %L, %L)',
        restaurant_b,
        'dine_in',
        'Probe'
      )
      when 'price_list_items' then format(
        'insert into public.price_list_items (restaurant_id, price_list_id, variant_id, price_paise) values (%L, %L, %L, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222bb07',
        '22222222-2222-4222-8222-22222222bb04'
      )
      when 'discount_role_caps' then format(
        'insert into public.discount_role_caps (restaurant_id, rule_id, role, max_paise) values (%L, %L, %L, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222bb0e',
        'cashier'
      )
      when 'bill_action_requests' then format(
        'insert into public.bill_action_requests (restaurant_id, bill_id, action, reason_code, reason, requested_by) values (%L, %L, %L, %L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222d001',
        'void',
        'other',
        'Probe',
        cashier_a
      )
      when 'bill_revisions' then format(
        'insert into public.bill_revisions (restaurant_id, bill_id, revision_no, snapshot, total_paise) values (%L, %L, 9, %L, 0)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222d001',
        '{}'
      )
      when 'discount_requests' then format(
        'insert into public.discount_requests (restaurant_id, rule_id, order_ref, subtotal_paise, reason, requested_by) values (%L, %L, %L, 1, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222bb0e',
        'tab-1',
        'Probe',
        cashier_a
      )
      when 'notifications' then format(
        'insert into public.notifications (restaurant_id, user_id, action, title, body) values (%L, %L, %L, %L, %L)',
        restaurant_b,
        cashier_a,
        'probe',
        'Probe',
        'Probe'
      )
      when 'bills' then format(
        'insert into public.bills (restaurant_id, bill_no, fy, order_type, business_date, created_by) values (%L, %L, %L, %L, %L, %L)',
        restaurant_b,
        'PROBE',
        '2026-27',
        'dine_in',
        '2026-11-24',
        cashier_a
      )
      when 'bill_lines' then format(
        'insert into public.bill_lines (restaurant_id, bill_id, kind, item_name, qty, unit_price_paise, tax_rate_bp, tax_inclusive, line_total_paise) values (%L, %L, %L, %L, 1, 0, 0, false, 0)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222d001',
        'item',
        'Probe'
      )
      when 'bill_feedback' then format(
        'insert into public.bill_feedback (restaurant_id, bill_id, table_id, rating) values (%L, %L, %L, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222d001',
        '22222222-2222-4222-8222-22222222f101'
      )
      when 'customer_memberships' then format(
        'insert into public.customer_memberships (restaurant_id, customer_id, tier_id, source, valid_from) values (%L, %L, %L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222c001',
        '22222222-2222-4222-8222-22222222c101',
        'manual',
        '2026-11-25'
      )
      when 'customer_visits' then format(
        'insert into public.customer_visits (restaurant_id, customer_id, bill_id, spend_paise, business_date) values (%L, %L, %L, 0, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222c001',
        '22222222-2222-4222-8222-22222222d001',
        '2026-11-25'
      )
      when 'loyalty_ledger' then format(
        'insert into public.loyalty_ledger (restaurant_id, customer_id, kind, points, business_date) values (%L, %L, %L, 1, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222c001',
        'adjust',
        '2026-11-25'
      )
      when 'loyalty_programs' then format(
        'insert into public.loyalty_programs (restaurant_id, earn_spend_paise, redeem_value_paise) values (%L, 100, 100)',
        restaurant_b
      )
      when 'membership_tiers' then format(
        'insert into public.membership_tiers (restaurant_id, name, rank) values (%L, %L, 9)',
        restaurant_b,
        'Probe'
      )
      when 'customer_orders' then format(
        'insert into public.customer_orders (restaurant_id, table_id, bill_id, order_ref) values (%L, %L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f101',
        '22222222-2222-4222-8222-22222222d001',
        'probeorder0000000000000000000001'
      )
      when 'service_requests' then format(
        'insert into public.service_requests (restaurant_id, table_id, kind) values (%L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f101',
        'call_staff'
      )
      when 'bill_events' then format(
        'insert into public.bill_events (restaurant_id, bill_id, actor_id, action) values (%L, %L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222d001',
        cashier_a,
        'probe'
      )
      when 'kots' then format(
        'insert into public.kots (restaurant_id, bill_id, station_id, kot_no) values (%L, %L, %L, 99)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222d001',
        '22222222-2222-4222-8222-22222222bb01'
      )
      when 'kot_items' then format(
        'insert into public.kot_items (restaurant_id, kot_id, bill_line_id, station_id) values (%L, %L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222d031',
        '22222222-2222-4222-8222-22222222d011',
        '22222222-2222-4222-8222-22222222bb01'
      )
      when 'payment_channels' then format(
        'insert into public.payment_channels (restaurant_id, type, label, vpa) values (%L, %L, %L, %L)',
        restaurant_b,
        'upi_manual',
        'Probe',
        'probe@upi'
      )
      when 'payment_refunds' then format(
        'insert into public.payment_refunds (restaurant_id, payment_id, amount_paise, reason, created_by) values (%L, %L, 1, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222c0e1',
        'Probe',
        cashier_a
      )
      when 'statement_imports' then format(
        'insert into public.statement_imports (restaurant_id, business_date, created_by) values (%L, %L, %L)',
        restaurant_b,
        '2026-11-24',
        cashier_a
      )
      when 'statement_rows' then format(
        'insert into public.statement_rows (restaurant_id, import_id, amount_paise) values (%L, %L, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222c0b1'
      )
      when 'aggregator_events' then format(
        'insert into public.aggregator_events (restaurant_id, payload) values (%L, %L::jsonb)',
        restaurant_b,
        '{}'
      )
      when 'bill_links' then format(
        'insert into public.bill_links (restaurant_id, bill_id, token, expires_at) values (%L, %L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222d001',
        'probebilllink0000000000000000000000000000000000000000000000000001',
        '2099-01-01 00:00:00+00'
      )
      when 'channel_prices' then format(
        'insert into public.channel_prices (restaurant_id, channel_id, variant_id, price_paise) values (%L, %L, %L, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222c101',
        '22222222-2222-4222-8222-22222222bb04'
      )
      when 'message_log' then format(
        'insert into public.message_log (restaurant_id, kind, template_id, to_phone) values (%L, %L, %L, %L)',
        restaurant_b,
        'otp',
        'probe',
        '0000000000'
      )
      when 'sales_channels' then format(
        'insert into public.sales_channels (restaurant_id, code, name) values (%L, %L, %L)',
        restaurant_b,
        'other',
        'Probe'
      )
      when 'feature_flags' then format(
        'insert into public.feature_flags (restaurant_id, key) values (%L, %L)',
        restaurant_b,
        'isolation-probe'
      )
      when 'restaurants' then format(
        'insert into public.restaurants (id, restaurant_id, name) values (%L, %L, %L)',
        '33333333-3333-4333-8333-333333333333',
        restaurant_b,
        'Probe'
      )
      when 'reservations' then format(
        'insert into public.reservations (restaurant_id, table_id, guest_name, phone, party_size, reserved_for, created_by) values (%L, %L, %L, %L, 2, now(), %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f101',
        'Probe',
        '9999999999',
        cashier_a
      )
      when 'inventory_items' then format(
        'insert into public.inventory_items (restaurant_id, name, base_unit) values (%L, %L, %L)',
        restaurant_b,
        'Probe',
        'g'
      )
      when 'recipes' then format(
        'insert into public.recipes (restaurant_id, menu_item_id) values (%L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222bb03'
      )
      when 'recipe_lines' then format(
        'insert into public.recipe_lines (restaurant_id, recipe_id, item_id, qty_base) values (%L, %L, %L, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f311',
        '22222222-2222-4222-8222-22222222f301'
      )
      when 'recipe_outputs' then format(
        'insert into public.recipe_outputs (restaurant_id, recipe_id, item_id, qty_base) values (%L, %L, %L, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f311',
        '22222222-2222-4222-8222-22222222f303'
      )
      when 'stock_movements' then format(
        'insert into public.stock_movements (restaurant_id, item_id, movement_type, qty) values (%L, %L, %L, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f301',
        'adjustment'
      )
      when 'stock_counts' then format(
        'insert into public.stock_counts (restaurant_id, item_id, system_qty, counted_qty, variance_qty, created_by) values (%L, %L, 1, 1, 0, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f301',
        cashier_a
      )
      when 'stock_wastage' then format(
        'insert into public.stock_wastage (restaurant_id, item_id, qty_base, reason, cost_paise, created_by) values (%L, %L, 1, %L, 1, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f301',
        'spoilage',
        cashier_a
      )
      when 'goods_receipt_lines' then format(
        'insert into public.goods_receipt_lines (restaurant_id, goods_receipt_id, purchase_order_line_id, item_id, qty_purchase, unit_cost_paise, line_total_paise) values (%L, %L, %L, %L, 1, 1, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f441',
        '22222222-2222-4222-8222-22222222f431',
        '22222222-2222-4222-8222-22222222f302'
      )
      when 'goods_receipts' then format(
        'insert into public.goods_receipts (restaurant_id, purchase_order_id, vendor_id, grn_no) values (%L, %L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f421',
        '22222222-2222-4222-8222-22222222f401',
        'probe-grn'
      )
      when 'purchase_order_lines' then format(
        'insert into public.purchase_order_lines (restaurant_id, purchase_order_id, item_id, qty_purchase, unit_cost_paise, line_total_paise) values (%L, %L, %L, 1, 1, 1)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f421',
        '22222222-2222-4222-8222-22222222f302'
      )
      when 'purchase_orders' then format(
        'insert into public.purchase_orders (restaurant_id, vendor_id, po_no) values (%L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f401',
        'probe-po'
      )
      when 'purchase_returns' then format(
        'insert into public.purchase_returns (restaurant_id, vendor_id, goods_receipt_line_id, item_id, qty_purchase, unit_cost_paise, cost_paise, reason, created_by) values (%L, %L, %L, %L, 1, 1, 1, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f401',
        '22222222-2222-4222-8222-22222222f451',
        '22222222-2222-4222-8222-22222222f302',
        'Probe',
        cashier_a
      )
      when 'vendor_contacts' then format(
        'insert into public.vendor_contacts (restaurant_id, vendor_id, name) values (%L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f401',
        'Probe'
      )
      when 'vendor_price_history' then format(
        'insert into public.vendor_price_history (restaurant_id, vendor_id, item_id, unit_cost_paise, qty_purchase, kind) values (%L, %L, %L, 1, 1, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f401',
        '22222222-2222-4222-8222-22222222f302',
        'receipt'
      )
      when 'vendors' then format(
        'insert into public.vendors (restaurant_id, name) values (%L, %L)',
        restaurant_b,
        'Probe'
      )
      when 'attendance_corrections' then format(
        'insert into public.attendance_corrections (restaurant_id, entry_id, before, after, reason, actor_id) values (%L, %L, %L::jsonb, %L::jsonb, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222e701',
        '{}',
        '{}',
        'Probe',
        cashier_a
      )
      when 'attendance_entries' then format(
        'insert into public.attendance_entries (restaurant_id, user_id, method, business_date) values (%L, %L, %L, %L)',
        restaurant_b,
        cashier_a,
        'tap',
        '2026-11-24'
      )
      when 'cash_drops' then format(
        'insert into public.cash_drops (restaurant_id, shift_id, amount_paise, actor_id, business_date) values (%L, %L, 1, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222e401',
        cashier_a,
        '2026-11-24'
      )
      when 'expense_categories' then format(
        'insert into public.expense_categories (restaurant_id, name) values (%L, %L)',
        restaurant_b,
        'Probe'
      )
      when 'expenses' then format(
        'insert into public.expenses (restaurant_id, category_id, amount_paise, payment_mode, business_date, created_by) values (%L, %L, 1, %L, %L, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222e301',
        'cash',
        '2026-11-24',
        cashier_a
      )
      when 'shifts' then format(
        'insert into public.shifts (restaurant_id, terminal_id, opened_by, opening_cash_paise, business_date) values (%L, %L, %L, 0, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222d001',
        cashier_a,
        '2026-11-24'
      )
      when 'shift_checklist_templates' then format(
        'insert into public.shift_checklist_templates (restaurant_id, kind, label) values (%L, %L, %L)',
        restaurant_b,
        'opening',
        'Probe'
      )
      when 'wastage_requests' then format(
        'insert into public.wastage_requests (restaurant_id, item_id, qty_base, reason, cost_paise, requested_by) values (%L, %L, 1, %L, 1, %L)',
        restaurant_b,
        '22222222-2222-4222-8222-22222222f301',
        'spoilage',
        cashier_a
      )
      else format(
        'insert into public.%I (restaurant_id) values (%L)',
        tbl,
        restaurant_b
      )
    end;

    outcome := pg_temp.act(cashier_a, 'authenticated', statement);
    return next ok(
      outcome = '42501',
      format('cashier A cannot insert a %s row of B (got %s)', tbl, outcome)
    );

    select coalesce(
      (
        select a.attname
        from pg_attribute as a
        join pg_class as c on c.oid = a.attrelid
        join pg_namespace as n on n.oid = c.relnamespace
        where n.nspname = 'public'
          and c.relname = tbl
          and a.attname = 'updated_at'
          and not a.attisdropped
        limit 1
      ),
      'restaurant_id'
    ) into update_col;

    seen := pg_temp.affected(
      cashier_a,
      'authenticated',
      format(
        'update public.%I set %I = %I where restaurant_id = %L',
        tbl,
        update_col,
        update_col,
        restaurant_b
      )
    );
    return next ok(seen = 0, format('cashier A cannot update %s rows of B', tbl));

    seen := pg_temp.affected(
      cashier_a,
      'authenticated',
      format('delete from public.%I where restaurant_id = %L', tbl, restaurant_b)
    );
    return next ok(seen = 0, format('cashier A cannot delete %s rows of B', tbl));

    return next ok(
      pg_temp.act(
        null,
        'anonymous',
        format('select 1 from public.%I', tbl)
      ) = '42501',
      format('anonymous cannot read %s', tbl)
    );
  end loop;

  return next ok(
    pg_temp.visible_count(kitchen_a, 'authenticated', 'payments', restaurant_a) = 0,
    'kitchen cannot read payments'
  );
  return next ok(
    pg_temp.visible_count(cashier_a, 'authenticated', 'payments', restaurant_a) = 1,
    'cashier can read own payments, so the kitchen denial is not an empty table'
  );
end;
$$;

select * from pg_temp.run_checks();

select * from finish();

rollback;
