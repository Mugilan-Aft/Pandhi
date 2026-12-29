-- Dashboard board. Money totals use app.report_settled, the same settled bills as Sales summary.
-- The restaurant timezone decides the business day, the hour buckets, and the rating window.

create or replace function app.change_percent(p_current bigint, p_previous bigint)
returns integer
language sql
immutable
set search_path = ''
as $$
  select case
    when p_previous = 0 and p_current = 0 then 0
    when p_previous = 0 then null
    else round(((p_current - p_previous)::numeric * 100) / p_previous)::integer
  end;
$$;

alter table public.bill_feedback
  add column resolved_by uuid references auth.users (id),
  add column resolved_at timestamptz,
  add constraint bill_feedback_resolved_chk check (
    (resolved_by is null and resolved_at is null)
    or (resolved_by is not null and resolved_at is not null)
  );

create index bill_feedback_restaurant_open_idx
  on public.bill_feedback (restaurant_id, created_at desc)
  where resolved_at is null;

comment on column public.bill_feedback.resolved_by is
  'Set only by app.solve_complaint. Staff select stays on the tenant policy; direct writes are revoked.';

revoke insert, update, delete on table public.bill_feedback from anon, authenticated, public;

create or replace function app.dashboard_board(
  p_range text,
  p_from date default null,
  p_to date default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  v_zone text;
  v_today date;
  v_from date;
  v_to date;
  v_prev_from date;
  v_prev_to date;
  v_scan_from date;
  v_scan_to date;
  v_compare boolean := true;
  v_bucket text;
  v_max_ord integer;
  v_revenue bigint := 0;
  v_prev_revenue bigint := 0;
  v_bills integer := 0;
  v_today_bills integer := 0;
  v_yesterday_bills integer := 0;
  v_open_orders integer := 0;
  v_kitchen_total integer := 0;
  v_kitchen_within integer := 0;
  v_kitchen_label text;
  v_score integer;
  v_complaints integer := 0;
  v_categories jsonb := '[]'::jsonb;
  v_points jsonb := '[]'::jsonb;
  v_items jsonb := '[]'::jsonb;
  v_open jsonb := '[]'::jsonb;
  v_transactions jsonb := '[]'::jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  select restaurant.timezone into v_zone
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id;
  v_today := app.business_day(actor.restaurant_id, pg_catalog.now());

  if p_range = 'day' then
    v_from := v_today;
    v_to := v_today;
    v_prev_from := v_today - 1;
    v_prev_to := v_today - 1;
  elsif p_range = 'month' then
    v_from := date_trunc('month', v_today)::date;
    v_to := v_today;
    v_prev_from := (date_trunc('month', v_from::timestamp) - interval '1 month')::date;
    v_prev_to := least(
      v_prev_from + (v_to - v_from),
      (date_trunc('month', v_prev_from::timestamp) + interval '1 month' - interval '1 day')::date
    );
  elsif p_range = 'year' then
    v_from := date_trunc('year', v_today)::date;
    v_to := v_today;
    v_prev_from := (v_from - interval '1 year')::date;
    v_prev_to := (v_to - interval '1 year')::date;
  elsif p_range = 'all' then
    select coalesce(min(bill.business_date), v_today)
    into v_from
    from public.bills as bill
    where bill.restaurant_id = actor.restaurant_id
      and bill.status = 'settled';
    v_to := v_today;
    v_compare := false;
  elsif p_range = 'custom' then
    if p_from is null or p_to is null or p_from > p_to or p_to - p_from > 366 then
      raise exception 'Choose a date range of at most a year' using errcode = '23514';
    end if;
    v_from := p_from;
    v_to := p_to;
    v_prev_to := v_from - 1;
    v_prev_from := v_prev_to - (v_to - v_from);
  else
    raise exception 'That range is not recognised' using errcode = '22023';
  end if;

  v_bucket := case
    when p_range = 'day' then 'hour'
    when p_range = 'month' then 'day'
    when p_range in ('year', 'all') then 'month'
    when v_to - v_from <= 1 then 'hour'
    when v_to - v_from <= 31 then 'day'
    else 'month'
  end;
  v_max_ord := case v_bucket
    when 'hour' then 23
    when 'day' then v_to - v_from
    else (
      extract(year from v_to)::integer * 12 + extract(month from v_to)::integer
    ) - (
      extract(year from v_from)::integer * 12 + extract(month from v_from)::integer
    )
  end;

  v_scan_from := v_from;
  v_scan_to := v_to;
  if v_compare and v_prev_from < v_scan_from then
    v_scan_from := v_prev_from;
  end if;
  if v_today - 1 < v_scan_from then
    v_scan_from := v_today - 1;
  end if;
  if v_today > v_scan_to then
    v_scan_to := v_today;
  end if;

  select
    coalesce(sum(settled.total_paise) filter (
      where settled.business_date between v_from and v_to
    ), 0),
    count(*) filter (
      where settled.business_date between v_from and v_to
    )::integer,
    coalesce(sum(settled.total_paise) filter (
      where v_compare and settled.business_date between v_prev_from and v_prev_to
    ), 0),
    count(*) filter (where settled.business_date = v_today)::integer,
    count(*) filter (where settled.business_date = v_today - 1)::integer
  into v_revenue, v_bills, v_prev_revenue, v_today_bills, v_yesterday_bills
  from app.report_settled(actor.restaurant_id, v_scan_from, v_scan_to, null, null) as settled;

  select count(*)::integer
  into v_open_orders
  from (
    select bill.id
    from public.bills as bill
    where bill.restaurant_id = actor.restaurant_id
      and bill.status = 'open'
    union
    select line.bill_id
    from public.kot_items as item
    join public.bill_lines as line
      on line.id = item.bill_line_id
     and line.restaurant_id = item.restaurant_id
    where item.restaurant_id = actor.restaurant_id
      and item.status <> 'served'
  ) as open_order;

  select
    count(*)::integer,
    count(*) filter (
      where ticket.item_count > 0
        and ticket.item_count = ticket.served_count
        and extract(epoch from (ticket.last_served_at - ticket.created_at))
          <= ticket.sla_red_seconds
    )::integer
  into v_kitchen_total, v_kitchen_within
  from (
    select
      kot.created_at,
      station.sla_red_seconds,
      count(item.id) as item_count,
      count(item.id) filter (where item.status = 'served') as served_count,
      max(item.status_at) filter (where item.status = 'served') as last_served_at
    from public.kots as kot
    join public.stations as station on station.id = kot.station_id
    left join public.kot_items as item on item.kot_id = kot.id
    where kot.restaurant_id = actor.restaurant_id
      and (kot.created_at at time zone v_zone)::date = v_today
    group by kot.id, kot.created_at, station.sla_red_seconds
  ) as ticket;
  v_kitchen_label := case
    when v_kitchen_total = 0 then null
    when v_kitchen_within * 100 / v_kitchen_total >= 80 then 'Good'
    when v_kitchen_within * 100 / v_kitchen_total >= 50 then 'Fair'
    else 'Slow'
  end;

  select round(avg(feedback.rating) * 20)::integer
  into v_score
  from public.bill_feedback as feedback
  where feedback.restaurant_id = actor.restaurant_id
    and (feedback.created_at at time zone v_zone)::date between v_from and v_to;

  select
    (
      select count(*)::integer
      from public.bill_feedback as feedback
      where feedback.restaurant_id = actor.restaurant_id
        and feedback.rating <= 2
        and (feedback.created_at at time zone v_zone)::date between v_from and v_to
    ) + (
      select count(*)::integer
      from (
        select distinct bill.id
        from public.bills as bill
        join public.bill_events as event
          on event.bill_id = bill.id
         and event.action in ('voided', 'returned')
        join public.staff as member
          on member.user_id = event.actor_id
         and member.restaurant_id = bill.restaurant_id
         and member.role = 'manager'
        where bill.restaurant_id = actor.restaurant_id
          and bill.status in ('void', 'returned')
          and bill.business_date between v_from and v_to
      ) as flagged
    )
  into v_complaints;

  select coalesce(jsonb_agg(open_row.item order by open_row.at desc), '[]'::jsonb)
  into v_open
  from (
    select item.at, item.item
    from (
      select
        feedback.created_at as at,
        jsonb_build_object(
          'id', feedback.id,
          'source', 'feedback',
          'title', 'Low rating',
          'detail', feedback.rating::text || ' stars. '
            || coalesce(nullif(btrim(feedback.comment), ''), 'No comment.')
        ) as item
      from public.bill_feedback as feedback
      where feedback.restaurant_id = actor.restaurant_id
        and feedback.rating <= 2
        and feedback.resolved_at is null
      union all
      select flagged.at, flagged.item
      from (
        select distinct on (bill.id)
          event.at,
          jsonb_build_object(
            'id', bill.id,
            'source', 'bill',
            'title', case when bill.status = 'returned' then 'Return' else 'Void' end,
            'detail', bill.bill_no || '. ' || coalesce(nullif(btrim(event.reason), ''), 'No reason.')
          ) as item
        from public.bills as bill
        join public.bill_events as event
          on event.bill_id = bill.id
         and event.action in ('voided', 'returned')
        join public.staff as member
          on member.user_id = event.actor_id
         and member.restaurant_id = bill.restaurant_id
         and member.role = 'manager'
        where bill.restaurant_id = actor.restaurant_id
          and bill.status in ('void', 'returned')
          and not exists (
            select 1
            from public.bill_events as solved
            where solved.bill_id = bill.id
              and solved.action = 'complaint_solved'
          )
        order by bill.id, event.at desc
      ) as flagged
    ) as item
    order by item.at desc
    limit 8
  ) as open_row;

  with lines as materialized (
    select
      coalesce(category.name, 'Uncategorised') as category_name,
      line.item_name,
      line.qty,
      line.line_total_paise,
      settled.business_date,
      settled.created_at,
      settled.business_date between v_from and v_to as in_current
    from app.report_settled(
      actor.restaurant_id,
      case when v_compare then v_prev_from else v_from end,
      v_to,
      null,
      null
    ) as settled
    join public.bill_lines as line
      on line.bill_id = settled.bill_id
     and line.restaurant_id = actor.restaurant_id
     and line.kind = 'item'
    left join public.menu_categories as category on category.id = line.category_id
  ),
  ranked as (
    select
      category_name,
      row_number() over (
        order by sum(line_total_paise) desc, category_name
      ) as position
    from lines
    where in_current
    group by category_name
  ),
  categories as (
    select category_name, position
    from ranked
    where position <= 3
  ),
  assigned as (
    select
      lines.category_name,
      lines.line_total_paise,
      lines.in_current,
      case v_bucket
        when 'hour' then extract(hour from (lines.created_at at time zone v_zone))::integer
        when 'day' then (
          lines.business_date - case
            when lines.in_current then v_from
            else v_prev_from
          end
        )::integer
        else (
          extract(year from lines.business_date)::integer * 12
          + extract(month from lines.business_date)::integer
        ) - (
          extract(year from case when lines.in_current then v_from else v_prev_from end)::integer * 12
          + extract(month from case when lines.in_current then v_from else v_prev_from end)::integer
        )
      end as bucket_ord
    from lines
    join categories on categories.category_name = lines.category_name
  ),
  sums as (
    select
      category_name,
      in_current,
      bucket_ord,
      sum(line_total_paise)::bigint as amount
    from assigned
    group by category_name, in_current, bucket_ord
  ),
  buckets as (
    select
      series.ord,
      case v_bucket
        when 'hour' then lpad(series.ord::text, 2, '0') || ':00'
        when 'day' then (v_from + series.ord)::text
        else to_char(
          date_trunc('month', v_from::timestamp) + make_interval(months => series.ord),
          'Mon YYYY'
        )
      end as label
    from generate_series(0, v_max_ord) as series(ord)
  )
  select
    coalesce(
      (select jsonb_agg(categories.category_name order by categories.position) from categories),
      '[]'::jsonb
    ),
    case
      when not exists (select 1 from categories) then '[]'::jsonb
      else coalesce((
        select jsonb_agg(
          jsonb_build_object(
            'label', buckets.label,
            'amounts', (
              select coalesce(
                jsonb_agg(coalesce(current_sum.amount, 0) order by categories.position),
                '[]'::jsonb
              )
              from categories
              left join sums as current_sum
                on current_sum.category_name = categories.category_name
               and current_sum.in_current
               and current_sum.bucket_ord = buckets.ord
            ),
            'changes', (
              select coalesce(jsonb_agg(
                case
                  when not v_compare then 'null'::jsonb
                  else coalesce(
                    to_jsonb(app.change_percent(
                      coalesce(current_sum.amount, 0),
                      coalesce(previous_sum.amount, 0)
                    )),
                    'null'::jsonb
                  )
                end
                order by categories.position
              ), '[]'::jsonb)
              from categories
              left join sums as current_sum
                on current_sum.category_name = categories.category_name
               and current_sum.in_current
               and current_sum.bucket_ord = buckets.ord
              left join sums as previous_sum
                on previous_sum.category_name = categories.category_name
               and not previous_sum.in_current
               and previous_sum.bucket_ord = buckets.ord
            )
          )
          order by buckets.ord
        )
        from buckets
      ), '[]'::jsonb)
    end,
    coalesce((
      select jsonb_agg(
        jsonb_build_object('name', top_item.item_name, 'units', top_item.units)
        order by top_item.units desc, top_item.item_name
      )
      from (
        select item_name, sum(qty)::integer as units
        from lines
        where in_current
        group by item_name
        order by sum(qty) desc, item_name
        limit 6
      ) as top_item
    ), '[]'::jsonb)
  into v_categories, v_points, v_items;

  select coalesce(jsonb_agg(page.item order by page.created_at desc), '[]'::jsonb)
  into v_transactions
  from (
    select
      bill.created_at,
      jsonb_build_object(
        'id', bill.id,
        'billNo', bill.bill_no,
        'customerName', coalesce(customer.name, 'Walk-in'),
        'phone', case
          when customer.phone is null then null
          when actor.role = 'owner'::public.staff_role then customer.phone
          when length(regexp_replace(customer.phone, '\D', '', 'g')) < 4 then null
          else repeat('•', 6) || right(regexp_replace(customer.phone, '\D', '', 'g'), 4)
        end,
        'items', coalesce((
          select left(string_agg(line.item_name, ', ' order by line.sort_order), 160)
          from public.bill_lines as line
          where line.bill_id = bill.id
            and line.kind = 'item'
        ), ''),
        'totalPaise', bill.total_paise,
        'status', bill.status,
        'categories', coalesce((
          select jsonb_agg(distinct coalesce(category.name, 'Uncategorised'))
          from public.bill_lines as line
          left join public.menu_categories as category on category.id = line.category_id
          where line.bill_id = bill.id
            and line.kind = 'item'
        ), '[]'::jsonb)
      ) as item
    from public.bills as bill
    left join public.customers as customer on customer.id = bill.customer_id
    where bill.restaurant_id = actor.restaurant_id
      and bill.business_date between v_from and v_to
      and bill.status in ('open', 'settled', 'void', 'returned')
    order by bill.created_at desc
    limit 24
  ) as page;

  return jsonb_build_object(
    'range', p_range,
    'businessDate', v_today,
    'from', v_from,
    'to', v_to,
    'revenuePaise', v_revenue,
    'revenueChangePercent', case
      when v_compare then app.change_percent(v_revenue, v_prev_revenue)
      else null
    end,
    'openOrders', v_open_orders,
    'kitchenLabel', v_kitchen_label,
    'kitchenWithin', v_kitchen_within,
    'kitchenTotal', v_kitchen_total,
    'todayBillCount', v_today_bills,
    'todayBillChangePercent', app.change_percent(v_today_bills::bigint, v_yesterday_bills::bigint),
    'categories', coalesce(v_categories, '[]'::jsonb),
    'points', coalesce(v_points, '[]'::jsonb),
    'score', v_score,
    'complaintCount', v_complaints,
    'orderCount', v_bills,
    'complaints', coalesce(v_open, '[]'::jsonb),
    'items', coalesce(v_items, '[]'::jsonb),
    'transactions', coalesce(v_transactions, '[]'::jsonb)
  );
end;
$$;

create or replace function app.solve_complaint(p_source text, p_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  feedback public.bill_feedback%rowtype;
  bill public.bills%rowtype;
  previous text;
  solved_at timestamptz;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_source = 'feedback' then
    select * into feedback
    from public.bill_feedback
    where id = p_id
      and restaurant_id = actor.restaurant_id
    for update;
    if feedback.id is null or feedback.rating > 2 or feedback.resolved_at is not null then
      raise exception 'That complaint is not open' using errcode = '23514';
    end if;
    solved_at := pg_catalog.now();
    update public.bill_feedback
    set resolved_by = actor.user_id,
        resolved_at = solved_at
    where id = feedback.id;
    previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
    begin
      insert into public.bill_events (
        restaurant_id, bill_id, actor_id, action, before, after, reason
      )
      values (
        actor.restaurant_id,
        feedback.bill_id,
        actor.user_id,
        'complaint_solved',
        jsonb_build_object('rating', feedback.rating, 'resolved_at', null),
        jsonb_build_object(
          'feedback_id', feedback.id,
          'rating', feedback.rating,
          'resolved_at', solved_at
        ),
        'Feedback solved'
      );
      perform app.restore_bill_write(previous);
    exception
      when others then
        perform app.restore_bill_write(previous);
        raise;
    end;
  elsif p_source = 'bill' then
    select * into bill
    from public.bills
    where id = p_id
      and restaurant_id = actor.restaurant_id
      and status in ('void', 'returned');
    if bill.id is null then
      raise exception 'That complaint is not open' using errcode = '23514';
    end if;
    if not exists (
      select 1
      from public.bill_events as event
      join public.staff as member
        on member.user_id = event.actor_id
       and member.restaurant_id = bill.restaurant_id
       and member.role = 'manager'
      where event.bill_id = bill.id
        and event.action in ('voided', 'returned')
    ) or exists (
      select 1
      from public.bill_events as solved
      where solved.bill_id = bill.id
        and solved.action = 'complaint_solved'
    ) then
      raise exception 'That complaint is not open' using errcode = '23514';
    end if;
    previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
    begin
      insert into public.bill_events (
        restaurant_id, bill_id, actor_id, action, before, after, reason
      )
      values (
        actor.restaurant_id,
        bill.id,
        actor.user_id,
        'complaint_solved',
        jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
        jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
        'Complaint solved'
      );
      perform app.restore_bill_write(previous);
    exception
      when others then
        perform app.restore_bill_write(previous);
        raise;
    end;
  else
    raise exception 'That complaint is not recognised' using errcode = '22023';
  end if;
  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function app.change_percent(bigint, bigint)
  from public, anon, authenticated, service_role;
revoke all on function app.dashboard_board(text, date, date) from public;
revoke all on function app.solve_complaint(text, uuid) from public;
grant execute on function app.dashboard_board(text, date, date) to authenticated, service_role;
grant execute on function app.solve_complaint(text, uuid) to authenticated, service_role;

notify pgrst, 'reload schema';
