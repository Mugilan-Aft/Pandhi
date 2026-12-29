-- Dashboard and reports. Money stays in these functions. Settled bills are the only revenue.

create index if not exists bills_settled_day_idx
  on public.bills (restaurant_id, business_date)
  where status = 'settled';

create index if not exists bills_day_status_idx
  on public.bills (restaurant_id, business_date, status);

create index if not exists bills_day_terminal_idx
  on public.bills (restaurant_id, business_date, terminal_id);

create index if not exists bills_day_settled_by_idx
  on public.bills (restaurant_id, business_date, settled_by);

create index if not exists payments_bill_status_idx
  on public.payments (bill_id, status);

create index if not exists expenses_day_idx
  on public.expenses (restaurant_id, business_date, status);

create index if not exists goods_receipts_received_idx
  on public.goods_receipts (restaurant_id, received_at);

create index if not exists stock_wastage_created_idx
  on public.stock_wastage (restaurant_id, created_at);

create or replace function app.business_day(p_restaurant_id uuid, p_at timestamptz)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select (p_at at time zone restaurant.timezone)::date
  from public.restaurants as restaurant
  where restaurant.id = p_restaurant_id;
$$;

create or replace function app.report_settled(
  p_restaurant_id uuid,
  p_from date,
  p_to date,
  p_terminal_id uuid,
  p_staff_id uuid
)
returns table (
  bill_id uuid,
  bill_no text,
  business_date date,
  total_paise bigint,
  discount_paise bigint,
  subtotal_paise bigint,
  order_type public.order_type,
  terminal_id uuid,
  settled_by uuid,
  shift_id uuid,
  created_at timestamptz,
  tax_breakup jsonb
)
language sql
volatile
security definer
set search_path = ''
as $$
  select
    bill.id,
    bill.bill_no,
    bill.business_date,
    bill.total_paise,
    bill.discount_paise,
    bill.subtotal_paise,
    bill.order_type,
    bill.terminal_id,
    bill.settled_by,
    bill.shift_id,
    bill.created_at,
    bill.tax_breakup
  from public.bills as bill
  where bill.restaurant_id = p_restaurant_id
    and bill.status = 'settled'
    and bill.business_date between p_from and p_to
    and (p_terminal_id is null or bill.terminal_id = p_terminal_id)
    and (p_staff_id is null or bill.settled_by = p_staff_id);
$$;

create or replace function app.report_cogs_paise(
  p_restaurant_id uuid,
  p_from date,
  p_to date,
  p_terminal_id uuid,
  p_staff_id uuid
)
returns bigint
language sql
volatile
security definer
set search_path = ''
as $$
  select coalesce(sum(portion.cost_paise), 0)::bigint
  from (
    select round(
      line.qty::numeric
      * recipe_line.qty_base
      * (10000 + recipe_line.wastage_bp)::numeric / 10000
      * item.avg_cost_paise
      / item.conversion_factor
    )::bigint as cost_paise
    from app.report_settled(
      p_restaurant_id, p_from, p_to, p_terminal_id, p_staff_id
    ) as settled
    join public.bill_lines as line on line.bill_id = settled.bill_id
    join public.recipes as recipe
      on recipe.restaurant_id = p_restaurant_id
     and recipe.variant_id = line.variant_id
    join public.recipe_lines as recipe_line on recipe_line.recipe_id = recipe.id
    join public.inventory_items as item on item.id = recipe_line.item_id
    where line.kind = 'item'
    union all
    select round(
      line.qty::numeric
      * recipe_line.qty_base
      * (10000 + recipe_line.wastage_bp)::numeric / 10000
      * item.avg_cost_paise
      / item.conversion_factor
    )::bigint
    from app.report_settled(
      p_restaurant_id, p_from, p_to, p_terminal_id, p_staff_id
    ) as settled
    join public.bill_lines as line on line.bill_id = settled.bill_id
    join public.recipes as recipe
      on recipe.restaurant_id = p_restaurant_id
     and recipe.menu_item_id = line.menu_item_id
    join public.recipe_lines as recipe_line on recipe_line.recipe_id = recipe.id
    join public.inventory_items as item on item.id = recipe_line.item_id
    where line.kind = 'item'
      and not exists (
        select 1
        from public.recipes as variant_recipe
        where variant_recipe.restaurant_id = p_restaurant_id
          and variant_recipe.variant_id = line.variant_id
      )
    union all
    select round(
      line.qty::numeric
      * recipe_line.qty_base
      * (10000 + recipe_line.wastage_bp)::numeric / 10000
      * item.avg_cost_paise
      / item.conversion_factor
    )::bigint
    from app.report_settled(
      p_restaurant_id, p_from, p_to, p_terminal_id, p_staff_id
    ) as settled
    join public.bill_lines as line on line.bill_id = settled.bill_id
    cross join lateral jsonb_array_elements(line.addon_snapshot) as addon
    join public.recipes as recipe
      on recipe.restaurant_id = p_restaurant_id
     and recipe.addon_id = (addon->>'addon_id')::uuid
    join public.recipe_lines as recipe_line on recipe_line.recipe_id = recipe.id
    join public.inventory_items as item on item.id = recipe_line.item_id
    where line.kind = 'item'
      and coalesce(addon->>'addon_id', '') ~ '^[0-9a-fA-F-]{36}$'
  ) as portion;
$$;

create or replace function app.report_expense_paise(
  p_restaurant_id uuid,
  p_from date,
  p_to date,
  p_terminal_id uuid,
  p_staff_id uuid
)
returns bigint
language sql
volatile
security definer
set search_path = ''
as $$
  select coalesce(sum(expense.amount_paise), 0)::bigint
  from public.expenses as expense
  where expense.restaurant_id = p_restaurant_id
    and expense.business_date between p_from and p_to
    and expense.status = 'approved'
    and not expense.is_template
    and (p_staff_id is null or expense.created_by = p_staff_id)
    and (
      p_terminal_id is null
      or exists (
        select 1
        from public.shifts as shift
        where shift.id = expense.shift_id
          and shift.terminal_id = p_terminal_id
      )
    );
$$;

create or replace function app.dashboard_today()
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  today date;
  sales bigint;
  bill_count integer;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  today := app.business_day(actor.restaurant_id, pg_catalog.now());
  select coalesce(sum(bill.total_paise), 0), count(*)::integer
  into sales, bill_count
  from public.bills as bill
  where bill.restaurant_id = actor.restaurant_id
    and bill.status = 'settled'
    and bill.business_date = today;
  return jsonb_build_object(
    'businessDate', today,
    'salesPaise', sales,
    'billCount', bill_count,
    'averageBillPaise', case when bill_count = 0 then 0 else sales / bill_count end,
    'topItems', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', ranked.item_name,
        'name', ranked.item_name,
        'qty', ranked.qty,
        'amountPaise', ranked.amount_paise
      ) order by ranked.amount_paise desc)
      from (
        select line.item_name, sum(line.qty)::integer as qty, sum(line.line_total_paise) as amount_paise
        from public.bill_lines as line
        join public.bills as bill on bill.id = line.bill_id
        where bill.restaurant_id = actor.restaurant_id
          and bill.status = 'settled'
          and bill.business_date = today
          and line.kind = 'item'
        group by line.item_name
        order by sum(line.line_total_paise) desc
        limit 8
      ) as ranked
    ), '[]'::jsonb),
    'paymentMix', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', grouped.label,
        'label', grouped.label,
        'amountPaise', grouped.amount_paise
      ) order by grouped.label)
      from (
        select
          coalesce(channel.label, payment.method::text) as label,
          sum(payment.amount_paise) as amount_paise
        from public.payments as payment
        join public.bills as bill on bill.id = payment.bill_id
        left join public.payment_channels as channel on channel.id = payment.channel_id
        where bill.restaurant_id = actor.restaurant_id
          and bill.status = 'settled'
          and bill.business_date = today
          and payment.status = 'captured'
        group by coalesce(channel.label, payment.method::text)
      ) as grouped
    ), '[]'::jsonb),
    'orderMix', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', grouped.order_type,
        'label', grouped.order_type,
        'billCount', grouped.bill_count,
        'amountPaise', grouped.amount_paise
      ) order by grouped.order_type)
      from (
        select bill.order_type::text as order_type, count(*)::integer as bill_count, sum(bill.total_paise) as amount_paise
        from public.bills as bill
        where bill.restaurant_id = actor.restaurant_id
          and bill.status = 'settled'
          and bill.business_date = today
        group by bill.order_type
      ) as grouped
    ), '[]'::jsonb),
    'openTables', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', dining.id,
        'name', dining.name,
        'status', dining.status
      ) order by dining.name)
      from public.dining_tables as dining
      where dining.restaurant_id = actor.restaurant_id
        and dining.status in ('occupied', 'bill_requested')
    ), '[]'::jsonb),
    'lowStock', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', ranked.id,
        'name', ranked.name,
        'onHand', ranked.on_hand,
        'minLevel', ranked.min_level,
        'unit', ranked.base_unit
      ) order by ranked.name)
      from (
        select
          item.id,
          item.name,
          trim(to_char(hand.on_hand, 'FM999999990.999999')) as on_hand,
          trim(to_char(item.min_level, 'FM999999990.999999')) as min_level,
          item.base_unit
        from public.inventory_on_hand as hand
        join public.inventory_items as item on item.id = hand.item_id
        where hand.restaurant_id = actor.restaurant_id
          and hand.on_hand <= item.min_level
        order by item.name
        limit 20
      ) as ranked
    ), '[]'::jsonb),
    'voids', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', ranked.id,
        'billNo', ranked.bill_no,
        'status', ranked.status,
        'amountPaise', ranked.total_paise
      ) order by ranked.bill_no)
      from (
        select bill.id, bill.bill_no, bill.status, bill.total_paise
        from public.bills as bill
        where bill.restaurant_id = actor.restaurant_id
          and bill.business_date = today
          and bill.status in ('void', 'returned')
        order by bill.bill_no
        limit 20
      ) as ranked
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function app.report_directory()
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  return jsonb_build_object(
    'terminals', coalesce((
      select jsonb_agg(jsonb_build_object('id', terminal.id, 'name', terminal.name) order by terminal.name)
      from public.terminals as terminal
      where terminal.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb),
    'staff', coalesce((
      select jsonb_agg(jsonb_build_object(
        'userId', member.user_id,
        'role', member.role,
        'email', account.email
      ) order by account.email)
      from public.staff as member
      join auth.users as account on account.id = member.user_id
      where member.restaurant_id = actor.restaurant_id
        and member.active
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function app.run_report(
  p_kind text,
  p_from date,
  p_to date,
  p_terminal_id uuid,
  p_staff_id uuid,
  p_limit integer,
  p_offset integer
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  zone text;
  gst_mode text;
  page_limit integer := coalesce(p_limit, 50);
  page_offset integer := coalesce(p_offset, 0);
  result_count bigint := 0;
  result_rows jsonb := '[]'::jsonb;
  result_totals jsonb := '{}'::jsonb;
  result_notes jsonb := '[]'::jsonb;
  sales bigint;
  bill_count integer;
  cogs bigint;
  spent bigint;
  tax_igst bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_from is null or p_to is null or p_from > p_to or p_to - p_from > 366 then
    raise exception 'Choose a date range of at most a year' using errcode = '23514';
  end if;
  if page_limit < 1 or page_limit > 5000 or page_offset < 0 then
    raise exception 'Page size is out of range' using errcode = '23514';
  end if;
  if p_terminal_id is not null and not exists (
    select 1 from public.terminals
    where id = p_terminal_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Terminal was not found' using errcode = 'P0002';
  end if;
  if p_staff_id is not null and not exists (
    select 1 from public.staff
    where user_id = p_staff_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Staff member was not found' using errcode = 'P0002';
  end if;
  select restaurant.timezone, restaurant.gst_mode::text
  into zone, gst_mode
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id;

  if p_kind = 'sales' then
    select count(*), coalesce(sum(total_paise), 0), coalesce(sum(discount_paise), 0)
    into bill_count, sales, spent
    from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
    select count(*) into result_count
    from (
      select business_date
      from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id)
      group by business_date
    ) as days;
    select coalesce(jsonb_agg(page.item order by page.item->>'businessDate'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', day_row.business_date,
        'businessDate', day_row.business_date,
        'billCount', day_row.bill_count,
        'salesPaise', day_row.sales_paise,
        'discountPaise', day_row.discount_paise
      ) as item
      from (
        select
          settled.business_date,
          count(*)::integer as bill_count,
          sum(settled.total_paise) as sales_paise,
          sum(settled.discount_paise) as discount_paise
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        group by settled.business_date
        order by settled.business_date
        limit page_limit offset page_offset
      ) as day_row
    ) as page;
    result_totals := jsonb_build_object(
      'salesPaise', sales,
      'billCount', bill_count,
      'discountPaise', spent,
      'averageBillPaise', case when bill_count = 0 then 0 else sales / bill_count end
    );
    result_notes := jsonb_build_array(
      'Sales are the sum of total_paise on settled bills. Open, void, and returned bills are not revenue.'
    );

  elsif p_kind = 'item' then
    select count(*) into result_count
    from (
      select line.item_name, line.variant_name
      from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
      join public.bill_lines as line on line.bill_id = settled.bill_id
      where line.kind = 'item'
      group by line.item_name, line.variant_name
    ) as grouped;
    select coalesce(sum(line.line_total_paise), 0), coalesce(sum(line.qty), 0)
    into sales, bill_count
    from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
    join public.bill_lines as line on line.bill_id = settled.bill_id
    where line.kind = 'item';
    select coalesce(jsonb_agg(page.item order by page.item->>'name'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', grouped.item_name || ' ' || grouped.variant_name,
        'name', grouped.item_name,
        'variant', grouped.variant_name,
        'qty', grouped.qty,
        'amountPaise', grouped.amount_paise
      ) as item
      from (
        select line.item_name, line.variant_name, sum(line.qty)::integer as qty, sum(line.line_total_paise) as amount_paise
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        join public.bill_lines as line on line.bill_id = settled.bill_id
        where line.kind = 'item'
        group by line.item_name, line.variant_name
        order by line.item_name, line.variant_name
        limit page_limit offset page_offset
      ) as grouped
    ) as page;
    result_totals := jsonb_build_object('salesPaise', sales, 'billCount', bill_count);

  elsif p_kind = 'category' then
    select count(*) into result_count
    from (
      select coalesce(category.name, 'Uncategorised') as category_name
      from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
      join public.bill_lines as line on line.bill_id = settled.bill_id
      left join public.menu_categories as category on category.id = line.category_id
      where line.kind = 'item'
      group by coalesce(category.name, 'Uncategorised')
    ) as grouped;
    select coalesce(sum(line.line_total_paise), 0) into sales
    from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
    join public.bill_lines as line on line.bill_id = settled.bill_id
    where line.kind = 'item';
    select coalesce(jsonb_agg(page.item order by page.item->>'name'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', grouped.category_name,
        'name', grouped.category_name,
        'qty', grouped.qty,
        'amountPaise', grouped.amount_paise
      ) as item
      from (
        select
          coalesce(category.name, 'Uncategorised') as category_name,
          sum(line.qty)::integer as qty,
          sum(line.line_total_paise) as amount_paise
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        join public.bill_lines as line on line.bill_id = settled.bill_id
        left join public.menu_categories as category on category.id = line.category_id
        where line.kind = 'item'
        group by coalesce(category.name, 'Uncategorised')
        order by coalesce(category.name, 'Uncategorised')
        limit page_limit offset page_offset
      ) as grouped
    ) as page;
    result_totals := jsonb_build_object('salesPaise', sales);

  elsif p_kind = 'hourly' then
    select count(*) into result_count
    from (
      select extract(hour from settled.created_at at time zone zone)
      from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
      group by 1
    ) as hours;
    select coalesce(sum(total_paise), 0), count(*)::integer
    into sales, bill_count
    from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
    select coalesce(jsonb_agg(page.item order by page.item->>'hour'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', lpad(grouped.hour_number::text, 2, '0'),
        'hour', lpad(grouped.hour_number::text, 2, '0') || ':00',
        'billCount', grouped.bill_count,
        'salesPaise', grouped.sales_paise
      ) as item
      from (
        select
          extract(hour from settled.created_at at time zone zone)::integer as hour_number,
          count(*)::integer as bill_count,
          sum(settled.total_paise) as sales_paise
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        group by 1
        order by 1
        limit page_limit offset page_offset
      ) as grouped
    ) as page;
    result_totals := jsonb_build_object('salesPaise', sales, 'billCount', bill_count);
    result_notes := jsonb_build_array(
      'Hours use the restaurant timezone. A sale at 01:00 is hour 01 on that business date.'
    );

  elsif p_kind in ('gst', 'gst_detail') then
    if p_kind = 'gst' then
      select count(*) into result_count
      from (
        select line.tax_rate_bp
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        join public.bill_lines as line on line.bill_id = settled.bill_id
        where line.kind = 'item'
        group by line.tax_rate_bp
      ) as rates;
      select
        coalesce(sum(line.line_total_paise - line.tax_paise), 0),
        coalesce(sum(case when gst_mode = 'igst' then 0 else line.tax_paise / 2 end), 0),
        coalesce(sum(case when gst_mode = 'igst' then 0 else line.tax_paise - line.tax_paise / 2 end), 0),
        coalesce(sum(case when gst_mode = 'igst' then line.tax_paise else 0 end), 0)
      into sales, cogs, spent, tax_igst
      from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
      join public.bill_lines as line on line.bill_id = settled.bill_id
      where line.kind = 'item';
      select coalesce(jsonb_agg(page.item order by page.item->>'rateBp'), '[]'::jsonb)
      into result_rows
      from (
        select jsonb_build_object(
          'id', grouped.tax_rate_bp::text,
          'rateBp', grouped.tax_rate_bp,
          'taxablePaise', grouped.taxable_paise,
          'cgstPaise', grouped.cgst_paise,
          'sgstPaise', grouped.sgst_paise,
          'igstPaise', grouped.igst_paise
        ) as item
        from (
          select
            line.tax_rate_bp,
            sum(line.line_total_paise - line.tax_paise) as taxable_paise,
            sum(case when gst_mode = 'igst' then 0 else line.tax_paise / 2 end) as cgst_paise,
            sum(case when gst_mode = 'igst' then 0 else line.tax_paise - line.tax_paise / 2 end) as sgst_paise,
            sum(case when gst_mode = 'igst' then line.tax_paise else 0 end) as igst_paise
          from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
          join public.bill_lines as line on line.bill_id = settled.bill_id
          where line.kind = 'item'
          group by line.tax_rate_bp
          order by line.tax_rate_bp
          limit page_limit offset page_offset
        ) as grouped
      ) as page;
      result_totals := jsonb_build_object(
        'taxablePaise', sales,
        'cgstPaise', cogs,
        'sgstPaise', spent,
        'igstPaise', tax_igst
      );
    else
      select count(*) into result_count
      from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
      join public.bill_lines as line on line.bill_id = settled.bill_id
      where line.kind = 'item';
      select coalesce(jsonb_agg(page.item order by page.item->>'billNo'), '[]'::jsonb)
      into result_rows
      from (
        select jsonb_build_object(
          'id', line.id,
          'billNo', settled.bill_no,
          'businessDate', settled.business_date,
          'rateBp', line.tax_rate_bp,
          'taxablePaise', line.line_total_paise - line.tax_paise,
          'cgstPaise', case when gst_mode = 'igst' then 0 else line.tax_paise / 2 end,
          'sgstPaise', case when gst_mode = 'igst' then 0 else line.tax_paise - line.tax_paise / 2 end,
          'igstPaise', case when gst_mode = 'igst' then line.tax_paise else 0 end,
          'invoicePaise', settled.total_paise
        ) as item
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        join public.bill_lines as line on line.bill_id = settled.bill_id
        where line.kind = 'item'
        order by settled.bill_no, line.sort_order
        limit page_limit offset page_offset
      ) as page;
      result_totals := '{}'::jsonb;
    end if;

  elsif p_kind = 'discount' then
    select count(*), coalesce(sum(discount_paise), 0)
    into result_count, sales
    from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
    where settled.discount_paise > 0;
    select coalesce(jsonb_agg(page.item order by page.item->>'billNo'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', settled.bill_id,
        'billNo', settled.bill_no,
        'businessDate', settled.business_date,
        'discountPaise', settled.discount_paise,
        'salesPaise', settled.total_paise
      ) as item
      from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
      where settled.discount_paise > 0
      order by settled.business_date, settled.bill_no
      limit page_limit offset page_offset
    ) as page;
    result_totals := jsonb_build_object('discountPaise', sales, 'billCount', result_count);

  elsif p_kind = 'payment' then
    select count(*) into result_count
    from (
      select payment.method, coalesce(channel.label, payment.method::text)
      from public.payments as payment
      join app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        on settled.bill_id = payment.bill_id
      left join public.payment_channels as channel on channel.id = payment.channel_id
      where payment.status = 'captured'
      group by payment.method, coalesce(channel.label, payment.method::text)
    ) as grouped;
    select coalesce(sum(payment.amount_paise), 0) into sales
    from public.payments as payment
    join app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
      on settled.bill_id = payment.bill_id
    where payment.status = 'captured';
    select coalesce(jsonb_agg(page.item order by page.item->>'label'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', grouped.method_name || ' ' || grouped.label,
        'method', grouped.method_name,
        'label', grouped.label,
        'billCount', grouped.payment_count,
        'amountPaise', grouped.amount_paise
      ) as item
      from (
        select
          payment.method::text as method_name,
          coalesce(channel.label, payment.method::text) as label,
          count(*)::integer as payment_count,
          sum(payment.amount_paise) as amount_paise
        from public.payments as payment
        join app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
          on settled.bill_id = payment.bill_id
        left join public.payment_channels as channel on channel.id = payment.channel_id
        where payment.status = 'captured'
        group by payment.method, coalesce(channel.label, payment.method::text)
        order by coalesce(channel.label, payment.method::text)
        limit page_limit offset page_offset
      ) as grouped
    ) as page;
    result_totals := jsonb_build_object('salesPaise', sales);

  elsif p_kind = 'void' then
    select count(*), coalesce(sum(bill.total_paise), 0)
    into result_count, sales
    from public.bills as bill
    where bill.restaurant_id = actor.restaurant_id
      and bill.status in ('void', 'returned')
      and bill.business_date between p_from and p_to
      and (p_terminal_id is null or bill.terminal_id = p_terminal_id)
      and (
        p_staff_id is null
        or exists (
          select 1 from public.bill_events as event
          where event.bill_id = bill.id
            and event.actor_id = p_staff_id
            and event.action in ('voided', 'returned')
        )
      );
    select coalesce(jsonb_agg(page.item order by page.item->>'billNo'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', bill.id,
        'billNo', bill.bill_no,
        'businessDate', bill.business_date,
        'status', bill.status,
        'amountPaise', bill.total_paise
      ) as item
      from public.bills as bill
      where bill.restaurant_id = actor.restaurant_id
        and bill.status in ('void', 'returned')
        and bill.business_date between p_from and p_to
        and (p_terminal_id is null or bill.terminal_id = p_terminal_id)
        and (
          p_staff_id is null
          or exists (
            select 1 from public.bill_events as event
            where event.bill_id = bill.id
              and event.actor_id = p_staff_id
              and event.action in ('voided', 'returned')
          )
        )
      order by bill.business_date, bill.bill_no
      limit page_limit offset page_offset
    ) as page;
    result_totals := jsonb_build_object('salesPaise', sales, 'billCount', result_count);
    result_notes := jsonb_build_array(
      'Void and return documents are listed here. They are not included in sales or profit.'
    );

  elsif p_kind = 'shift' then
    select count(*) into result_count
    from public.shifts as shift
    where shift.restaurant_id = actor.restaurant_id
      and shift.business_date between p_from and p_to
      and (p_terminal_id is null or shift.terminal_id = p_terminal_id)
      and (p_staff_id is null or shift.opened_by = p_staff_id);
    select coalesce(jsonb_agg(page.item order by page.item->>'businessDate'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', shift.id,
        'terminal', terminal.name,
        'businessDate', shift.business_date,
        'status', shift.status,
        'openingPaise', shift.opening_cash_paise,
        'expectedPaise', shift.expected_cash_paise,
        'variancePaise', shift.variance_paise,
        'salesPaise', coalesce(sold.sales_paise, 0)
      ) as item
      from public.shifts as shift
      join public.terminals as terminal on terminal.id = shift.terminal_id
      left join lateral (
        select sum(settled.total_paise) as sales_paise
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        where settled.shift_id = shift.id
      ) as sold on true
      where shift.restaurant_id = actor.restaurant_id
        and shift.business_date between p_from and p_to
        and (p_terminal_id is null or shift.terminal_id = p_terminal_id)
        and (p_staff_id is null or shift.opened_by = p_staff_id)
      order by shift.business_date, terminal.name
      limit page_limit offset page_offset
    ) as page;
    result_totals := '{}'::jsonb;
    result_notes := jsonb_build_array(
      'Expected cash is the amount stored when the shift was closed. It counts cash payments only.'
    );

  elsif p_kind = 'staff' then
    select count(*) into result_count
    from (
      select settled.settled_by
      from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
      group by settled.settled_by
    ) as people;
    select coalesce(sum(total_paise), 0), count(*)::integer
    into sales, bill_count
    from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
    select coalesce(jsonb_agg(page.item order by page.item->>'name'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', coalesce(grouped.settled_by::text, 'none'),
        'name', coalesce(grouped.email, 'Unassigned'),
        'billCount', grouped.bill_count,
        'salesPaise', grouped.sales_paise,
        'averagePaise', case when grouped.bill_count = 0 then 0 else grouped.sales_paise / grouped.bill_count end
      ) as item
      from (
        select
          settled.settled_by,
          account.email,
          count(*)::integer as bill_count,
          sum(settled.total_paise) as sales_paise
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        left join auth.users as account on account.id = settled.settled_by
        group by settled.settled_by, account.email
        order by account.email
        limit page_limit offset page_offset
      ) as grouped
    ) as page;
    result_totals := jsonb_build_object(
      'salesPaise', sales,
      'billCount', bill_count,
      'averageBillPaise', case when bill_count = 0 then 0 else sales / bill_count end
    );

  elsif p_kind = 'valuation' then
    select count(*), coalesce(sum(app.item_cost_paise(item.id, hand.on_hand)), 0)
    into result_count, sales
    from public.inventory_on_hand as hand
    join public.inventory_items as item on item.id = hand.item_id
    where hand.restaurant_id = actor.restaurant_id;
    select coalesce(jsonb_agg(page.item order by page.item->>'name'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', item.id,
        'name', item.name,
        'onHand', trim(to_char(hand.on_hand, 'FM999999990.999999')),
        'unit', item.base_unit,
        'amountPaise', app.item_cost_paise(item.id, hand.on_hand)
      ) as item
      from public.inventory_on_hand as hand
      join public.inventory_items as item on item.id = hand.item_id
      where hand.restaurant_id = actor.restaurant_id
      order by item.name
      limit page_limit offset page_offset
    ) as page;
    result_totals := jsonb_build_object('valuationPaise', sales);
    result_notes := jsonb_build_array(
      'Valuation is current on-hand quantity times the current weighted-average cost. The date range does not rebuild a past value.'
    );

  elsif p_kind = 'consumption' then
    select count(*) into result_count from (
      select line.item_name
      from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
      join public.bill_lines as line on line.bill_id = settled.bill_id
      where line.kind = 'item'
      group by line.item_name
    ) as names;
    select coalesce(jsonb_agg(page.item order by page.item->>'name'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', grouped.item_name,
        'name', grouped.item_name,
        'soldQty', grouped.sold_qty,
        'consumedQty', trim(to_char(grouped.consumed_qty, 'FM999999990.999999'))
      ) as item
      from (
        select
          line.item_name,
          sum(line.qty)::integer as sold_qty,
          coalesce(sum(movement.consumed_qty), 0) as consumed_qty
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        join public.bill_lines as line on line.bill_id = settled.bill_id
        left join lateral (
          select sum(-1 * stock.qty) as consumed_qty
          from public.stock_movements as stock
          where stock.bill_line_id = line.id
            and stock.movement_type = 'sale'
        ) as movement on true
        where line.kind = 'item'
        group by line.item_name
        order by line.item_name
        limit page_limit offset page_offset
      ) as grouped
    ) as page;
    result_totals := '{}'::jsonb;
    result_notes := jsonb_build_array(
      'Sold quantity is menu portions on settled bills. Consumed quantity is base units posted as sale movements. The two units are different.'
    );

  elsif p_kind = 'purchase' then
    select
      coalesce((
        select sum(receipt.total_paise)
        from public.goods_receipts as receipt
        where receipt.restaurant_id = actor.restaurant_id
          and (receipt.received_at at time zone zone)::date between p_from and p_to
      ), 0)
      - coalesce((
        select sum(purchase_return.cost_paise)
        from public.purchase_returns as purchase_return
        where purchase_return.restaurant_id = actor.restaurant_id
          and (purchase_return.created_at at time zone zone)::date between p_from and p_to
      ), 0)
    into sales;
    select count(*) into result_count
    from public.goods_receipts as receipt
    where receipt.restaurant_id = actor.restaurant_id
      and (receipt.received_at at time zone zone)::date between p_from and p_to;
    select coalesce(jsonb_agg(page.item order by page.item->>'receivedOn'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', receipt.id,
        'grnNo', receipt.grn_no,
        'receivedOn', (receipt.received_at at time zone zone)::date,
        'amountPaise', receipt.total_paise
      ) as item
      from public.goods_receipts as receipt
      where receipt.restaurant_id = actor.restaurant_id
        and (receipt.received_at at time zone zone)::date between p_from and p_to
      order by receipt.received_at
      limit page_limit offset page_offset
    ) as page;
    result_totals := jsonb_build_object('purchasePaise', sales);
    result_notes := jsonb_build_array(
      'The purchase total is goods received in the range minus purchase returns in the range.'
    );

  elsif p_kind = 'wastage' then
    select count(*), coalesce(sum(wastage.cost_paise), 0)
    into result_count, sales
    from public.stock_wastage as wastage
    where wastage.restaurant_id = actor.restaurant_id
      and (wastage.created_at at time zone zone)::date between p_from and p_to;
    select coalesce(jsonb_agg(page.item order by page.item->>'name'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', wastage.id,
        'name', item.name,
        'reason', wastage.reason,
        'qty', trim(to_char(wastage.qty_base, 'FM999999990.999999')),
        'amountPaise', wastage.cost_paise
      ) as item
      from public.stock_wastage as wastage
      join public.inventory_items as item on item.id = wastage.item_id
      where wastage.restaurant_id = actor.restaurant_id
        and (wastage.created_at at time zone zone)::date between p_from and p_to
      order by item.name
      limit page_limit offset page_offset
    ) as page;
    result_totals := jsonb_build_object('wastagePaise', sales);

  elsif p_kind = 'expense' then
    select count(*), coalesce(sum(expense.amount_paise), 0)
    into result_count, sales
    from public.expenses as expense
    where expense.restaurant_id = actor.restaurant_id
      and expense.business_date between p_from and p_to
      and expense.status = 'approved'
      and not expense.is_template
      and (p_staff_id is null or expense.created_by = p_staff_id)
      and (
        p_terminal_id is null
        or exists (
          select 1 from public.shifts as shift
          where shift.id = expense.shift_id and shift.terminal_id = p_terminal_id
        )
      );
    select coalesce(jsonb_agg(page.item order by page.item->>'businessDate'), '[]'::jsonb)
    into result_rows
    from (
      select jsonb_build_object(
        'id', expense.id,
        'businessDate', expense.business_date,
        'category', category.name,
        'mode', expense.payment_mode,
        'amountPaise', expense.amount_paise
      ) as item
      from public.expenses as expense
      join public.expense_categories as category on category.id = expense.category_id
      where expense.restaurant_id = actor.restaurant_id
        and expense.business_date between p_from and p_to
        and expense.status = 'approved'
        and not expense.is_template
        and (p_staff_id is null or expense.created_by = p_staff_id)
        and (
          p_terminal_id is null
          or exists (
            select 1 from public.shifts as shift
            where shift.id = expense.shift_id and shift.terminal_id = p_terminal_id
          )
        )
      order by expense.business_date
      limit page_limit offset page_offset
    ) as page;
    result_totals := jsonb_build_object('expensePaise', sales);

  elsif p_kind = 'pnl' then
    select coalesce(sum(total_paise), 0), count(*)::integer
    into sales, bill_count
    from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
    cogs := app.report_cogs_paise(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
    spent := app.report_expense_paise(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
    result_count := 5;
    result_rows := jsonb_build_array(
      jsonb_build_object('id', 'revenue', 'label', 'Revenue', 'amountPaise', sales),
      jsonb_build_object('id', 'cogs', 'label', 'Recipe COGS', 'amountPaise', cogs),
      jsonb_build_object('id', 'gross', 'label', 'Gross profit', 'amountPaise', sales - cogs),
      jsonb_build_object('id', 'expenses', 'label', 'Expenses', 'amountPaise', spent),
      jsonb_build_object('id', 'profit', 'label', 'Profit', 'amountPaise', sales - cogs - spent)
    );
    result_totals := jsonb_build_object(
      'revenuePaise', sales,
      'billCount', bill_count,
      'cogsPaise', cogs,
      'expensePaise', spent,
      'profitPaise', sales - cogs - spent
    );
    result_notes := jsonb_build_array(
      'Revenue is the sum of total_paise on settled bills only. Open, void, and returned bills are excluded.',
      'A return document is not subtracted. The original bill stays in revenue until it is voided.',
      'COGS uses the current weighted-average cost of each recipe ingredient, times portions sold, including the recipe wastage basis points.',
      'A sold item with no recipe contributes zero COGS.',
      'Expenses are approved, non-template rows in the range. Pending expenses are excluded.'
    );
  else
    raise exception 'That report is not recognised' using errcode = '22023';
  end if;

  return jsonb_build_object(
    'kind', p_kind,
    'from', p_from,
    'to', p_to,
    'totalCount', result_count,
    'totals', result_totals,
    'rows', coalesce(result_rows, '[]'::jsonb),
    'assumptions', result_notes
  );
end;
$$;

create or replace function app.bulk_settled_bills(
  p_from date,
  p_to date,
  p_terminal_id uuid,
  p_staff_id uuid
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  restaurant public.restaurants%rowtype;
  result_count bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a date range' using errcode = '23514';
  end if;
  select * into restaurant from public.restaurants where id = actor.restaurant_id;
  select count(*) into result_count
  from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
  return jsonb_build_object(
    'restaurantName', restaurant.name,
    'gstin', restaurant.gstin,
    'fssai', restaurant.fssai_no,
    'address', restaurant.address,
    'totalCount', result_count,
    'shown', least(result_count, 100),
    'bills', coalesce((
      select jsonb_agg(page.item order by page.item->>'billNo')
      from (
        select jsonb_build_object(
          'billNo', settled.bill_no,
          'businessDate', settled.business_date,
          'orderType', settled.order_type,
          'totalPaise', settled.total_paise,
          'discountPaise', settled.discount_paise,
          'taxBreakup', settled.tax_breakup,
          'lines', coalesce((
            select jsonb_agg(jsonb_build_object(
              'name', line.item_name,
              'variant', line.variant_name,
              'qty', line.qty,
              'amountPaise', line.line_total_paise
            ) order by line.sort_order)
            from public.bill_lines as line
            where line.bill_id = settled.bill_id
          ), '[]'::jsonb)
        ) as item
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        order by settled.business_date, settled.bill_no
        limit 100
      ) as page
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function app.send_daily_sales_summaries()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  restaurant public.restaurants%rowtype;
  owner_id uuid;
  summary_day date;
  sales bigint;
  bill_count integer;
  average bigint;
  summary_body text;
  summary_title text;
  notices jsonb := '[]'::jsonb;
begin
  for restaurant in select * from public.restaurants
  loop
    summary_day := app.business_day(restaurant.id, pg_catalog.now()) - 1;
    select coalesce(sum(bill.total_paise), 0), count(*)::integer
    into sales, bill_count
    from public.bills as bill
    where bill.restaurant_id = restaurant.id
      and bill.status = 'settled'
      and bill.business_date = summary_day;
    average := case when bill_count = 0 then 0 else sales / bill_count end;
    summary_title := 'Daily sales ' || summary_day::text;
    summary_body := restaurant.name || ' ' || summary_day::text
      || '. Sales ' || trim(to_char(sales / 100.0, 'FM999999990.00'))
      || '. Bills ' || bill_count::text
      || '. Average ' || trim(to_char(average / 100.0, 'FM999999990.00'))
      || '.';
    for owner_id in
      select member.user_id
      from public.staff as member
      where member.restaurant_id = restaurant.id
        and member.role = 'owner'
        and member.active
    loop
      if exists (
        select 1
        from public.notifications as notice
        where notice.user_id = owner_id
          and notice.action = 'daily_sales'
          and notice.title = summary_title
      ) then
        continue;
      end if;
      insert into public.notifications (
        restaurant_id, user_id, action, title, body, amount_paise
      )
      values (
        restaurant.id, owner_id, 'daily_sales', summary_title, summary_body, sales
      );
      notices := notices || jsonb_build_array(jsonb_build_object(
        'user_id', owner_id,
        'title', summary_title,
        'body', summary_body,
        'action', 'daily_sales'
      ));
    end loop;
  end loop;
  return jsonb_build_object('notifications', notices);
end;
$$;

revoke all on function app.business_day(uuid, timestamptz) from public;
revoke all on function app.report_settled(uuid, date, date, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function app.report_cogs_paise(uuid, date, date, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function app.report_expense_paise(uuid, date, date, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function app.dashboard_today() from public;
revoke all on function app.report_directory() from public;
revoke all on function app.run_report(text, date, date, uuid, uuid, integer, integer) from public;
revoke all on function app.bulk_settled_bills(date, date, uuid, uuid) from public;
revoke all on function app.send_daily_sales_summaries() from public, anon, authenticated;

grant execute on function app.business_day(uuid, timestamptz) to authenticated, service_role;
grant execute on function app.dashboard_today() to authenticated, service_role;
grant execute on function app.report_directory() to authenticated, service_role;
grant execute on function app.run_report(text, date, date, uuid, uuid, integer, integer) to authenticated, service_role;
grant execute on function app.bulk_settled_bills(date, date, uuid, uuid) to authenticated, service_role;
grant execute on function app.send_daily_sales_summaries() to service_role;

notify pgrst, 'reload schema';
