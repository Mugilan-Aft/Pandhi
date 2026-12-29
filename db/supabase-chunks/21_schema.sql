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