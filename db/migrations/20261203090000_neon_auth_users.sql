-- Neon Auth keeps users in neon_auth."user" (same uuid ids, linked by the
-- restore). These four functions read staff emails and the last sign-in
-- from there instead of the old auth.users table.

CREATE OR REPLACE FUNCTION app.run_report(p_kind text, p_from date, p_to date, p_terminal_id uuid, p_staff_id uuid, p_limit integer, p_offset integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
        left join neon_auth."user" as account on account.id = settled.settled_by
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
$function$;

CREATE OR REPLACE FUNCTION app.team_directory()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  restaurant uuid;
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can read the team directory'
      using errcode = '42501';
  end if;

  restaurant := (select app.current_restaurant_id());
  if restaurant is null then
    return '[]'::jsonb;
  end if;

  return coalesce((
    select jsonb_agg(
      jsonb_build_object(
        'id', member.id,
        'userId', member.user_id,
        'displayName', coalesce(
          nullif(btrim(member.display_name), ''),
          initcap(member.role::text)
        ),
        'email', coalesce(account.email, ''),
        'role', member.role,
        'active', member.active,
        'lastSignInAt', (select max(sess."createdAt") from neon_auth.session as sess where sess."userId" = account.id),
        'hasPin', member.pin_hash is not null
      )
      order by member.active desc, member.role, member.display_name, account.email
    )
    from public.staff as member
    join neon_auth."user" as account on account.id = member.user_id
    where member.restaurant_id = restaurant
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION app.report_directory()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
        'displayName', coalesce(
          nullif(btrim(member.display_name), ''),
          initcap(member.role::text)
        ),
        'role', member.role,
        'email', account.email
      ) order by coalesce(nullif(btrim(member.display_name), ''), initcap(member.role::text)), account.email)
      from public.staff as member
      join neon_auth."user" as account on account.id = member.user_id
      where member.restaurant_id = actor.restaurant_id
        and member.active
    ), '[]'::jsonb)
  );
end;
$function$;

CREATE OR REPLACE FUNCTION app.attendance_desk()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  settings public.attendance_settings%rowtype;
  restaurant public.restaurants%rowtype;
  today date;
  start_min integer;
  late_cutoff timestamptz;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role,
    'inventory'::public.staff_role
  );
  today := app.restaurant_today(actor.restaurant_id);
  select * into restaurant
  from public.restaurants
  where id = actor.restaurant_id;
  select * into settings
  from public.attendance_settings
  where restaurant_id = actor.restaurant_id;
  start_min := coalesce(settings.shift_start_minute, 570);
  late_cutoff := (
    (today::timestamp + pg_catalog.make_interval(mins => start_min))
    at time zone coalesce(restaurant.timezone, 'Asia/Kolkata')
  );

  return jsonb_build_object(
    'today', today::text,
    'ipRequired', coalesce(cardinality(settings.allowed_cidrs) > 0, false),
    'locationRequired', settings.radius_metres is not null,
    'canCorrect', actor.role in ('owner', 'manager'),
    'settings', jsonb_build_object(
      'networks', coalesce(pg_catalog.array_to_string(settings.allowed_cidrs, ', '), ''),
      'latitude', settings.latitude,
      'longitude', settings.longitude,
      'radiusMetres', settings.radius_metres,
      'shiftStartMinute', start_min
    ),
    'staff', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'userId', person.user_id,
          'displayName', coalesce(
            nullif(btrim(person.display_name), ''),
            nullif(split_part(coalesce(usr.email, ''), '@', 1), ''),
            initcap(person.role::text)
          ),
          'role', person.role,
          'status', case
            when open_punch.id is not null then 'clocked_in'
            when today_punch.last_out_at is not null then 'clocked_out'
            else 'not_in'
          end,
          'todayInAt', coalesce(today_punch.first_in_at, open_punch.clock_in_at),
          'todayOutAt', today_punch.last_out_at,
          'isLate', coalesce(today_punch.first_in_at, open_punch.clock_in_at) > late_cutoff
        )
        order by coalesce(
          nullif(btrim(person.display_name), ''),
          nullif(split_part(coalesce(usr.email, ''), '@', 1), ''),
          initcap(person.role::text)
        )
      )
      from public.staff as person
      left join neon_auth."user" as usr on usr.id = person.user_id
      left join lateral (
        select entry.id, entry.clock_in_at
        from public.attendance_entries as entry
        where entry.restaurant_id = actor.restaurant_id
          and entry.user_id = person.user_id
          and entry.clock_out_at is null
        limit 1
      ) as open_punch on true
      left join lateral (
        select
          min(entry.clock_in_at) as first_in_at,
          max(entry.clock_out_at) as last_out_at
        from public.attendance_entries as entry
        where entry.restaurant_id = actor.restaurant_id
          and entry.user_id = person.user_id
          and entry.business_date = today
      ) as today_punch on true
      where person.restaurant_id = actor.restaurant_id
        and person.active
    ), '[]'::jsonb),
    'entries', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', entry.id,
        'userId', entry.user_id,
        'displayName', coalesce(
          nullif(btrim(staff_row.display_name), ''),
          nullif(split_part(coalesce(usr.email, ''), '@', 1), ''),
          initcap(staff_row.role::text)
        ),
        'role', staff_row.role,
        'method', entry.method,
        'clockInAt', entry.clock_in_at,
        'clockOutAt', entry.clock_out_at,
        'businessDate', entry.business_date
      ) order by entry.clock_in_at desc)
      from public.attendance_entries as entry
      join public.staff as staff_row on staff_row.user_id = entry.user_id
      left join neon_auth."user" as usr on usr.id = entry.user_id
      where entry.restaurant_id = actor.restaurant_id
        and entry.business_date >= today - 31
    ), '[]'::jsonb)
  );
end;
$function$;
