alter table public.sales_channels enable row level security;
alter table public.channel_prices enable row level security;
alter table public.message_log enable row level security;
alter table public.bill_links enable row level security;
alter table public.aggregator_events enable row level security;

alter table public.sales_channels force row level security;
alter table public.channel_prices force row level security;
alter table public.message_log force row level security;
alter table public.bill_links force row level security;
alter table public.aggregator_events force row level security;

grant select, insert, update, delete on table
  public.sales_channels,
  public.channel_prices,
  public.message_log,
  public.bill_links,
  public.aggregator_events
to authenticated, service_role;

revoke all on table
  public.sales_channels,
  public.channel_prices,
  public.message_log,
  public.bill_links,
  public.aggregator_events
from anon, public;

create policy tenant_read on public.sales_channels
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.channel_prices
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.message_log
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.bill_links
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.aggregator_events
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create or replace function app.channel_priced_lines(
  p_restaurant_id uuid,
  p_channel_id uuid,
  p_lines jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  snaps jsonb;
  priced jsonb := '[]'::jsonb;
  snap jsonb;
  channel_price bigint;
  variant uuid;
begin
  snaps := app.snapshot_lines(p_restaurant_id, 'aggregator', p_lines);
  for snap in select value from jsonb_array_elements(snaps)
  loop
    variant := (snap->>'variant_id')::uuid;
    select price.price_paise into channel_price
    from public.channel_prices as price
    where price.restaurant_id = p_restaurant_id
      and price.channel_id = p_channel_id
      and price.variant_id = variant;
    if channel_price is null then
      raise exception 'This item has no channel price' using errcode = '23514';
    end if;
    snap := jsonb_set(snap, '{unit_price_paise}', to_jsonb(channel_price));
    priced := priced || jsonb_build_array(snap);
  end loop;
  return priced;
end;
$$;

create or replace function app.preview_channel_order(
  p_channel_id uuid,
  p_lines jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  channel_row public.sales_channels%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if not app.flag_enabled(actor.restaurant_id, 'aggregators') then
    raise exception 'Aggregator channels are off' using errcode = '42501';
  end if;
  select * into channel_row
  from public.sales_channels
  where id = p_channel_id
    and restaurant_id = actor.restaurant_id
    and active;
  if channel_row.id is null then
    raise exception 'Channel was not found' using errcode = 'P0002';
  end if;
  return app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.channel_priced_lines(actor.restaurant_id, channel_row.id, p_lines),
    '{}'::uuid[]
  );
end;
$$;

create or replace function app.place_channel_order(
  p_channel_id uuid,
  p_lines jsonb,
  p_terminal_id uuid,
  p_order_note text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  channel_row public.sales_channels%rowtype;
  composed jsonb;
  line_row jsonb;
  opened_bill uuid;
  issued_no text;
  year_label text;
  zone text;
  previous text;
  opened_at timestamptz := pg_catalog.now();
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if not app.flag_enabled(actor.restaurant_id, 'aggregators') then
    raise exception 'Aggregator channels are off' using errcode = '42501';
  end if;
  select * into channel_row
  from public.sales_channels
  where id = p_channel_id
    and restaurant_id = actor.restaurant_id
    and active;
  if channel_row.id is null then
    raise exception 'Channel was not found' using errcode = 'P0002';
  end if;
  if p_terminal_id is not null and not exists (
    select 1 from public.terminals
    where id = p_terminal_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Terminal was not found' using errcode = 'P0002';
  end if;

  composed := app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.channel_priced_lines(actor.restaurant_id, channel_row.id, p_lines),
    '{}'::uuid[]
  );
  select timezone into zone
  from public.restaurants
  where id = actor.restaurant_id;
  year_label := app.financial_year(opened_at, zone);
  issued_no := app.allocate_bill_no(actor.restaurant_id, p_terminal_id, opened_at);

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bills (
    restaurant_id,
    bill_no,
    fy,
    order_type,
    table_id,
    customer_id,
    status,
    subtotal_paise,
    discount_paise,
    tax_breakup,
    round_off_paise,
    total_paise,
    terminal_id,
    business_date,
    discount_rule_ids,
    created_by,
    note,
    sales_channel_id,
    channel_commission_bp
  )
  values (
    actor.restaurant_id,
    issued_no,
    year_label,
    'aggregator',
    null,
    null,
    'open',
    (composed->>'subtotal_paise')::bigint,
    (composed->>'discount_paise')::bigint,
    composed->'tax_breakup',
    (composed->>'round_off_paise')::bigint,
    (composed->>'total_paise')::bigint,
    p_terminal_id,
    (opened_at at time zone zone)::date,
    '{}'::uuid[],
    actor.user_id,
    nullif(btrim(coalesce(p_order_note, '')), ''),
    channel_row.id,
    channel_row.commission_bp
  )
  returning id into opened_bill;

  for line_row in select value from jsonb_array_elements(composed->'lines')
  loop
    perform app.insert_composed_line(actor.restaurant_id, opened_bill, line_row);
  end loop;

  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    opened_bill,
    actor.user_id,
    'placed',
    null,
    jsonb_build_object(
      'status', 'open',
      'bill_no', issued_no,
      'order_type', 'aggregator',
      'sales_channel_id', channel_row.id,
      'total_paise', (composed->>'total_paise')::bigint
    )
  );
  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'id', opened_bill,
    'bill_no', issued_no,
    'status', 'open',
    'total_paise', (composed->>'total_paise')::bigint,
    'channel_commission_bp', channel_row.commission_bp
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.set_channel_commission(
  p_channel_id uuid,
  p_commission_bp integer
)
returns jsonb
language plpgsql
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
  if p_commission_bp is null or p_commission_bp < 0 or p_commission_bp > 10000 then
    raise exception 'Commission must be between 0 and 100 percent' using errcode = '23514';
  end if;
  update public.sales_channels
  set commission_bp = p_commission_bp
  where id = p_channel_id
    and restaurant_id = actor.restaurant_id;
  if not found then
    raise exception 'Channel was not found' using errcode = 'P0002';
  end if;
  return jsonb_build_object('id', p_channel_id, 'commission_bp', p_commission_bp);
end;
$$;

create or replace function app.set_channel_price(
  p_channel_id uuid,
  p_variant_id uuid,
  p_price_paise bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_price_paise is null or p_price_paise < 0 then
    raise exception 'Price must be zero or more' using errcode = '23514';
  end if;
  if not exists (
    select 1 from public.sales_channels
    where id = p_channel_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Channel was not found' using errcode = 'P0002';
  end if;
  if not exists (
    select 1 from public.menu_item_variants
    where id = p_variant_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Variant was not found' using errcode = 'P0002';
  end if;
  insert into public.channel_prices (
    restaurant_id, channel_id, variant_id, price_paise
  )
  values (actor.restaurant_id, p_channel_id, p_variant_id, p_price_paise)
  on conflict (channel_id, variant_id) do update
  set price_paise = excluded.price_paise
  returning id into saved;
  return jsonb_build_object('id', saved, 'price_paise', p_price_paise);
end;
$$;

create or replace function app.channel_reconciliation(p_from date, p_to date)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  rows jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then
    raise exception 'Choose a range of 366 days or fewer' using errcode = '22023';
  end if;
  select coalesce(jsonb_agg(row_to_json(channel_row) order by channel_row.name), '[]'::jsonb)
  into rows
  from (
    select
      channel.id,
      channel.name,
      channel.code,
      channel.commission_bp as "commissionBp",
      count(bill.id)::integer as "billCount",
      coalesce(sum(bill.total_paise), 0)::bigint as "salesPaise",
      coalesce(
        sum((bill.total_paise * bill.channel_commission_bp + 5000) / 10000),
        0
      )::bigint as "commissionPaise",
      (
        coalesce(sum(bill.total_paise), 0)
        - coalesce(
          sum((bill.total_paise * bill.channel_commission_bp + 5000) / 10000),
          0
        )
      )::bigint as "expectedPayoutPaise"
    from public.sales_channels as channel
    left join public.bills as bill
      on bill.sales_channel_id = channel.id
      and bill.restaurant_id = channel.restaurant_id
      and bill.status = 'settled'
      and bill.business_date between p_from and p_to
    where channel.restaurant_id = actor.restaurant_id
    group by channel.id, channel.name, channel.code, channel.commission_bp
  ) as channel_row;
  return jsonb_build_object(
    'from', p_from,
    'to', p_to,
    'rows', rows
  );
end;
$$;

create or replace function app.enqueue_message(
  p_kind text,
  p_template_id text,
  p_to text,
  p_params jsonb,
  p_bill_id uuid,
  p_customer_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  customer_row public.customers%rowtype;
  queued_id uuid;
  queued_status text := 'queued';
  queued_error text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_kind not in ('otp', 'ebill', 'marketing') then
    raise exception 'Unknown message kind' using errcode = '22023';
  end if;
  if nullif(btrim(coalesce(p_template_id, '')), '') is null
    or nullif(btrim(coalesce(p_to, '')), '') is null
  then
    raise exception 'A template and a phone are required' using errcode = '23502';
  end if;
  if not app.flag_enabled(actor.restaurant_id, 'whatsapp') then
    queued_status := 'skipped';
    queued_error := 'WhatsApp is off';
  elsif p_kind = 'ebill' then
    select * into customer_row
    from public.customers
    where id = p_customer_id
      and restaurant_id = actor.restaurant_id
      and deleted_at is null;
    if customer_row.id is null or customer_row.service_consent_at is null then
      queued_status := 'skipped';
      queued_error := 'No service consent';
    end if;
  elsif p_kind = 'marketing' then
    select * into customer_row
    from public.customers
    where id = p_customer_id
      and restaurant_id = actor.restaurant_id
      and deleted_at is null;
    if customer_row.id is null or customer_row.marketing_consent_at is null then
      queued_status := 'skipped';
      queued_error := 'No marketing consent';
    end if;
  elsif p_kind = 'otp' then
    if not exists (
      select 1 from public.customers
      where id = p_customer_id
        and restaurant_id = actor.restaurant_id
        and deleted_at is null
    ) then
      raise exception 'Customer was not found' using errcode = 'P0002';
    end if;
  end if;

  insert into public.message_log (
    restaurant_id,
    kind,
    template_id,
    to_phone,
    params,
    status,
    last_error,
    bill_id,
    customer_id,
    next_attempt_at
  )
  values (
    actor.restaurant_id,
    p_kind,
    btrim(p_template_id),
    btrim(p_to),
    coalesce(p_params, '{}'::jsonb),
    queued_status,
    queued_error,
    p_bill_id,
    p_customer_id,
    pg_catalog.now()
  )
  returning id into queued_id;

  return jsonb_build_object(
    'id', queued_id,
    'status', queued_status,
    'reason', queued_error
  );
end;
$$;

create or replace function app.claim_due_messages(p_limit integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  claimed jsonb;
begin
  if (select auth.uid()) is not null then
    raise exception 'This action is not allowed for your role' using errcode = '42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 20 then
    raise exception 'Claim between 1 and 20 messages' using errcode = '22023';
  end if;
  with due as (
    select log.id, log.params as original_params
    from public.message_log as log
    where log.status = 'queued'
      and log.next_attempt_at <= pg_catalog.now()
    order by log.next_attempt_at
    limit p_limit
    for update skip locked
  ),
  marked as (
    update public.message_log as log
    set
      status = 'sending',
      attempts = log.attempts + 1,
      params = case when log.kind = 'otp' then '{}'::jsonb else log.params end
    from due
    where log.id = due.id
    returning
      log.id,
      log.restaurant_id,
      log.kind,
      log.template_id,
      log.to_phone,
      due.original_params as params,
      log.attempts
  )
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', marked.id,
        'restaurantId', marked.restaurant_id,
        'kind', marked.kind,
        'templateId', marked.template_id,
        'to', marked.to_phone,
        'params', marked.params,
        'attempts', marked.attempts
      )
    ),
    '[]'::jsonb
  )
  into claimed
  from marked;
  return claimed;
end;
$$;

create or replace function app.finish_message(
  p_id uuid,
  p_status text,
  p_provider_id text,
  p_cost_paise bigint,
  p_error text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  attempt_count integer;
  message_kind text;
  next_status text;
  wait_seconds integer;
begin
  if (select auth.uid()) is not null then
    raise exception 'This action is not allowed for your role' using errcode = '42501';
  end if;
  if p_status not in ('sent', 'failed') then
    raise exception 'Finish as sent or failed' using errcode = '22023';
  end if;
  if p_cost_paise is not null and p_cost_paise < 0 then
    raise exception 'Cost cannot be negative' using errcode = '23514';
  end if;
  select log.attempts, log.kind into attempt_count, message_kind
  from public.message_log as log
  where log.id = p_id
    and log.status = 'sending';
  if attempt_count is null then
    raise exception 'Message was not found' using errcode = 'P0002';
  end if;
  next_status := p_status;
  wait_seconds := 0;
  if p_status = 'failed'
    and message_kind <> 'otp'
    and p_error is distinct from 'NOT_CONFIGURED'
    and attempt_count < 5
  then
    next_status := 'queued';
    wait_seconds := (30 * power(2, attempt_count - 1))::integer;
  end if;
  update public.message_log
  set
    status = next_status,
    provider_id = coalesce(p_provider_id, provider_id),
    cost_paise = p_cost_paise,
    last_error = case when next_status = 'sent' then null else p_error end,
    next_attempt_at = pg_catalog.now() + make_interval(secs => wait_seconds),
    params = case
      when kind = 'otp' and next_status = 'sent' then '{}'::jsonb
      else params
    end
  where id = p_id;
  return jsonb_build_object(
    'id', p_id,
    'status', next_status,
    'attempts', attempt_count,
    'waitSeconds', wait_seconds
  );
end;
$$;

create or replace function app.create_bill_link(p_bill_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  live_token text;
  live_expires timestamptz;
  minted text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if not exists (
    select 1 from public.bills
    where id = p_bill_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  select token, expires_at into live_token, live_expires
  from public.bill_links
  where bill_id = p_bill_id
    and restaurant_id = actor.restaurant_id
    and expires_at > pg_catalog.now()
  order by expires_at desc
  limit 1;
  if live_token is not null then
    return jsonb_build_object(
      'token', live_token,
      'expiresAt', live_expires
    );
  end if;
  minted := encode(extensions.gen_random_bytes(32), 'hex');
  live_expires := pg_catalog.now() + interval '7 days';
  insert into public.bill_links (restaurant_id, bill_id, token, expires_at)
  values (actor.restaurant_id, p_bill_id, minted, live_expires);
  return jsonb_build_object('token', minted, 'expiresAt', live_expires);
end;
$$;

create or replace function app.public_bill(p_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  link_row public.bill_links%rowtype;
  bill_row public.bills%rowtype;
  restaurant_name text;
  line_rows jsonb;
begin
  if (select auth.uid()) is not null then
    raise exception 'This action is not allowed for your role' using errcode = '42501';
  end if;
  select * into link_row
  from public.bill_links
  where token = p_token
    and expires_at > pg_catalog.now();
  if link_row.id is null then
    return null;
  end if;
  select * into bill_row
  from public.bills
  where id = link_row.bill_id
    and restaurant_id = link_row.restaurant_id;
  if bill_row.id is null then
    return null;
  end if;
  select name into restaurant_name
  from public.restaurants
  where id = bill_row.restaurant_id;
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'name', line.item_name,
        'qty', line.qty,
        'lineTotalPaise', line.line_total_paise
      )
      order by line.sort_order
    ),
    '[]'::jsonb
  )
  into line_rows
  from public.bill_lines as line
  where line.bill_id = bill_row.id
    and line.restaurant_id = bill_row.restaurant_id;
  return jsonb_build_object(
    'restaurant', restaurant_name,
    'billNo', bill_row.bill_no,
    'businessDate', bill_row.business_date,
    'status', bill_row.status,
    'totalPaise', bill_row.total_paise,
    'lines', line_rows
  );
end;
$$;

create or replace function app.record_aggregator_event(
  p_restaurant_id uuid,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stored_id uuid;
begin
  if (select auth.uid()) is not null then
    raise exception 'This action is not allowed for your role' using errcode = '42501';
  end if;
  if not app.flag_enabled(p_restaurant_id, 'aggregators') then
    return jsonb_build_object('stored', false);
  end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Event payload must be an object' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.restaurants where id = p_restaurant_id
  ) then
    raise exception 'Restaurant was not found' using errcode = 'P0002';
  end if;
  insert into public.aggregator_events (restaurant_id, payload)
  values (p_restaurant_id, p_payload)
  returning id into stored_id;
  return jsonb_build_object('stored', true, 'id', stored_id);
end;
$$;

revoke all on function app.flag_enabled(uuid, text) from public;
revoke all on function app.channel_priced_lines(uuid, uuid, jsonb) from public;
revoke all on function app.preview_channel_order(uuid, jsonb) from public;
revoke all on function app.place_channel_order(uuid, jsonb, uuid, text) from public;
revoke all on function app.set_channel_commission(uuid, integer) from public;
revoke all on function app.set_channel_price(uuid, uuid, bigint) from public;
revoke all on function app.channel_reconciliation(date, date) from public;
revoke all on function app.enqueue_message(text, text, text, jsonb, uuid, uuid) from public;
revoke all on function app.claim_due_messages(integer) from public;
revoke all on function app.finish_message(uuid, text, text, bigint, text) from public;
revoke all on function app.create_bill_link(uuid) from public;
revoke all on function app.public_bill(text) from public;
revoke all on function app.record_aggregator_event(uuid, jsonb) from public;

grant execute on function app.flag_enabled(uuid, text) to authenticated, service_role;
grant execute on function app.preview_channel_order(uuid, jsonb) to authenticated, service_role;
grant execute on function app.place_channel_order(uuid, jsonb, uuid, text) to authenticated, service_role;
grant execute on function app.set_channel_commission(uuid, integer) to authenticated, service_role;
grant execute on function app.set_channel_price(uuid, uuid, bigint) to authenticated, service_role;
grant execute on function app.channel_reconciliation(date, date) to authenticated, service_role;
grant execute on function app.enqueue_message(text, text, text, jsonb, uuid, uuid) to authenticated, service_role;
grant execute on function app.claim_due_messages(integer) to service_role;
grant execute on function app.finish_message(uuid, text, text, bigint, text) to service_role;
grant execute on function app.create_bill_link(uuid) to authenticated, service_role;
grant execute on function app.public_bill(text) to service_role;
grant execute on function app.record_aggregator_event(uuid, jsonb) to service_role;

notify pgrst, 'reload schema';

-- >>> 20261126170000_dashboard_board.sql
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