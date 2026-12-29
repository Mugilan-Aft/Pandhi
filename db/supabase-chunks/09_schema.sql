create or replace function app.perform_bill_action(
  p_bill_id uuid,
  p_action text,
  p_reason_code text,
  p_reason text,
  p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  code public.bill_reason_code;
  previous text;
  fresh_no text;
  fresh_id uuid;
  notices jsonb := '[]'::jsonb;
  event_action text;
begin
  if p_action not in ('void', 'return', 'edit') then
    raise exception 'That bill action is not recognised' using errcode = '22023';
  end if;
  if p_reason_code is null or p_reason_code not in (
    'wrong_item', 'wrong_table', 'customer_changed_mind', 'quality', 'duplicate', 'other'
  ) then
    raise exception 'A reason code is required' using errcode = '23514';
  end if;
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  code := p_reason_code::public.bill_reason_code;
  actor := app.require_bill_authority(p_pin);
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if p_action = 'return' and bill.status <> 'settled' then
    raise exception 'Only a settled bill can be returned' using errcode = '42501';
  end if;
  if p_action in ('void', 'edit') and bill.status not in ('open', 'settled') then
    raise exception 'This bill cannot be voided' using errcode = '42501';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  if p_action = 'return' then
    fresh_no := app.allocate_bill_no(actor.restaurant_id, bill.terminal_id, pg_catalog.now(), null);
    insert into public.bills (
      restaurant_id, bill_no, fy, order_type, table_id, customer_id, status,
      subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
      business_date, created_by, credits_bill_id
    )
    values (
      bill.restaurant_id, fresh_no, bill.fy, bill.order_type, bill.table_id, bill.customer_id,
      'returned', bill.subtotal_paise, bill.discount_paise, bill.tax_breakup,
      bill.round_off_paise, bill.total_paise, bill.business_date, actor.user_id, bill.id
    )
    returning id into fresh_id;
    event_action := 'returned';
  else
    update public.bills
    set status = 'void'
    where id = bill.id;
    event_action := 'voided';
    if p_action = 'edit' then
      fresh_no := app.allocate_bill_no(actor.restaurant_id, bill.terminal_id, pg_catalog.now(), null);
      insert into public.bills (
        restaurant_id, bill_no, fy, order_type, table_id, customer_id, status,
        subtotal_paise, discount_paise, tax_breakup, round_off_paise, total_paise,
        business_date, created_by, replaces_bill_id, discount_rule_ids, note
      )
      values (
        bill.restaurant_id, fresh_no, bill.fy, bill.order_type, bill.table_id, bill.customer_id,
        'open', bill.subtotal_paise, bill.discount_paise, bill.tax_breakup,
        bill.round_off_paise, bill.total_paise, bill.business_date, actor.user_id,
        bill.id, bill.discount_rule_ids, bill.note
      )
      returning id into fresh_id;
      insert into public.bill_lines (
        restaurant_id, bill_id, kind, menu_item_id, variant_id, category_id,
        item_name, variant_name, addon_snapshot, qty, unit_price_paise, tax_rate_bp,
        tax_inclusive, line_discount_paise, tax_paise, line_total_paise, sort_order, note
      )
      select
        line.restaurant_id, fresh_id, line.kind, line.menu_item_id, line.variant_id,
        line.category_id, line.item_name, line.variant_name, line.addon_snapshot, line.qty,
        line.unit_price_paise, line.tax_rate_bp, line.tax_inclusive, line.line_discount_paise,
        line.tax_paise, line.line_total_paise, line.sort_order, line.note
      from public.bill_lines as line
      where line.bill_id = bill.id;
      event_action := 'reissued';
    end if;
  end if;

  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    case when p_action = 'return' then 'returned' else 'voided' end,
    jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
    jsonb_build_object(
      'status', case when p_action = 'return' then bill.status else 'void' end,
      'total_paise', bill.total_paise,
      'reason_code', code,
      'linked_bill_id', fresh_id,
      'linked_bill_no', fresh_no
    ),
    reason
  );
  if p_action = 'edit' then
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, before, after, reason
    )
    values (
      actor.restaurant_id,
      bill.id,
      actor.user_id,
      'reissued',
      jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
      jsonb_build_object(
        'status', 'open',
        'total_paise', bill.total_paise,
        'reason_code', code,
        'linked_bill_id', fresh_id,
        'linked_bill_no', fresh_no
      ),
      reason
    );
  end if;
  notices := app.raise_bill_notice(
    actor.restaurant_id,
    bill.id,
    case when p_action = 'return' then 'returned' else 'voided' end,
    case p_action
      when 'return' then 'Bill returned'
      when 'edit' then 'Bill voided and reissued'
      else 'Bill voided'
    end,
    bill.bill_no || ' ' || code::text || '. ' || reason,
    bill.total_paise
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', bill.id,
    'status', case when p_action = 'return' then bill.status else 'void' end,
    'total_paise', bill.total_paise,
    'linked_bill_id', fresh_id,
    'linked_bill_no', fresh_no,
    'notifications', notices
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.void_bill(
  p_bill_id uuid,
  p_reason_code text,
  p_reason text,
  p_pin text
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select app.perform_bill_action(p_bill_id, 'void', p_reason_code, p_reason, p_pin);
$$;

create or replace function app.return_bill(
  p_bill_id uuid,
  p_reason_code text,
  p_reason text,
  p_pin text
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select app.perform_bill_action(p_bill_id, 'return', p_reason_code, p_reason, p_pin);
$$;

create or replace function app.reissue_bill(
  p_bill_id uuid,
  p_reason_code text,
  p_reason text,
  p_pin text
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select app.perform_bill_action(p_bill_id, 'edit', p_reason_code, p_reason, p_pin);
$$;

create or replace function app.request_bill_action(
  p_bill_id uuid,
  p_action text,
  p_reason_code text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  code public.bill_reason_code;
  request_id uuid;
  previous text;
  notices jsonb;
begin
  if p_action not in ('void', 'return', 'edit') then
    raise exception 'That bill action is not recognised' using errcode = '22023';
  end if;
  if p_reason_code is null or p_reason_code not in (
    'wrong_item', 'wrong_table', 'customer_changed_mind', 'quality', 'duplicate', 'other'
  ) then
    raise exception 'A reason code is required' using errcode = '23514';
  end if;
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  code := p_reason_code::public.bill_reason_code;
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select * into bill
  from public.bills
  where id = p_bill_id and restaurant_id = actor.restaurant_id;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_action_requests (
    restaurant_id, bill_id, action, reason_code, reason, requested_by
  )
  values (actor.restaurant_id, bill.id, p_action, code, reason, actor.user_id)
  returning id into request_id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id,
    bill.id,
    actor.user_id,
    p_action || '_requested',
    jsonb_build_object('status', bill.status, 'total_paise', bill.total_paise),
    jsonb_build_object(
      'status', bill.status,
      'total_paise', bill.total_paise,
      'reason_code', code,
      'request_id', request_id
    ),
    reason
  );
  notices := app.raise_bill_notice(
    actor.restaurant_id,
    bill.id,
    p_action || '_requested',
    'Bill action requested',
    bill.bill_no || ' ' || p_action || '. ' || reason,
    bill.total_paise
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object(
    'id', request_id,
    'status', 'pending',
    'notifications', notices
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.approve_bill_action(p_request_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  request public.bill_action_requests%rowtype;
  result jsonb;
begin
  actor := app.require_bill_authority(p_pin);
  select * into request
  from public.bill_action_requests
  where id = p_request_id
    and restaurant_id = actor.restaurant_id
  for update;
  if request.id is null or request.status <> 'pending' then
    raise exception 'That request is not waiting for approval' using errcode = 'P0002';
  end if;
  result := app.perform_bill_action(
    request.bill_id,
    request.action,
    request.reason_code::text,
    request.reason,
    p_pin
  );
  update public.bill_action_requests
  set status = 'approved', resolved_by = actor.user_id
  where id = request.id;
  return result || jsonb_build_object('request_id', request.id);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.mark_notification_read(p_notification_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.notifications
  set read_at = pg_catalog.now()
  where id = p_notification_id
    and user_id = (select auth.uid())
    and restaurant_id = (select app.current_restaurant_id());
end;
$$;

drop function if exists app.void_bill(uuid, text);
drop function if exists app.return_bill(uuid, text);

revoke all on function app.raise_bill_notice(uuid, uuid, text, text, text, bigint) from public, anon, authenticated, service_role;
revoke all on function app.require_bill_authority(text) from public, anon, authenticated, service_role;
revoke all on function app.perform_bill_action(uuid, text, text, text, text) from public, anon, authenticated, service_role;
revoke all on function app.void_bill(uuid, text, text, text) from public;
revoke all on function app.return_bill(uuid, text, text, text) from public;
revoke all on function app.reissue_bill(uuid, text, text, text) from public;
revoke all on function app.request_bill_action(uuid, text, text, text) from public;
revoke all on function app.approve_bill_action(uuid, text) from public;
revoke all on function app.mark_notification_read(uuid) from public;

grant execute on function app.void_bill(uuid, text, text, text) to authenticated, service_role;
grant execute on function app.return_bill(uuid, text, text, text) to authenticated, service_role;
grant execute on function app.reissue_bill(uuid, text, text, text) to authenticated, service_role;
grant execute on function app.request_bill_action(uuid, text, text, text) to authenticated, service_role;
grant execute on function app.approve_bill_action(uuid, text) to authenticated, service_role;
grant execute on function app.mark_notification_read(uuid) to authenticated, service_role;

insert into public.notifications (
  id, restaurant_id, user_id, action, title, body, amount_paise
)
select
  seed.id,
  seed.restaurant_id,
  seed.user_id,
  seed.action,
  seed.title,
  seed.body,
  seed.amount_paise
from (
  values
    (
      '11111111-1111-4111-8111-11111111e001'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3'::uuid,
      'voided',
      'Seed notice',
      'Harbour cashier',
      0::bigint
    ),
    (
      '11111111-1111-4111-8111-11111111e002'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid,
      'returned',
      'Seed notice',
      'Harbour owner',
      0::bigint
    ),
    (
      '22222222-2222-4222-8222-22222222e001'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2'::uuid,
      'voided',
      'Seed notice',
      'Test cashier',
      0::bigint
    ),
    (
      '22222222-2222-4222-8222-22222222e002'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid,
      'returned',
      'Seed notice',
      'Test owner',
      0::bigint
    )
) as seed (id, restaurant_id, user_id, action, title, body, amount_paise)
where exists (select 1 from auth.users where id = seed.user_id)
on conflict (id) do nothing;

insert into public.bill_action_requests (
  id, restaurant_id, bill_id, action, reason_code, reason, requested_by
)
select
  seed.id,
  seed.restaurant_id,
  seed.bill_id,
  seed.action,
  seed.reason_code,
  seed.reason,
  seed.requested_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111e011'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111d001'::uuid,
      'void',
      'other'::public.bill_reason_code,
      'Seed request',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222e011'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222d001'::uuid,
      'void',
      'other'::public.bill_reason_code,
      'Seed request',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2'::uuid
    )
) as seed (id, restaurant_id, bill_id, action, reason_code, reason, requested_by)
where exists (select 1 from public.bills where id = seed.bill_id)
on conflict (id) do nothing;

notify pgrst, 'reload schema';

-- >>> 20261124191244_fix_bill_delete_guard.sql
-- The shared financial trigger must not read status on tables that do not have it.

create or replace function app.guard_financial_write()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    if tg_table_name = 'bills' then
      if old.status::text in ('settled', 'void', 'returned') then
        raise exception 'A settled bill cannot be deleted' using errcode = '42501';
      end if;
    elsif tg_table_name in ('bill_lines', 'payments') then
      if exists (
        select 1
        from public.bills as bill
        where bill.id = old.bill_id
          and bill.status::text in ('settled', 'void', 'returned')
      ) then
        raise exception 'A settled bill cannot be deleted' using errcode = '42501';
      end if;
    end if;
  end if;

  if coalesce(pg_catalog.current_setting('app.bill_write', true), '') <> 'on' then
    raise exception 'Bills are changed only through billing functions'
      using errcode = '42501';
  end if;

  if tg_op = 'UPDATE' and tg_table_name = 'bills' then
    if old.status::text in ('settled', 'void', 'returned')
      and (
        new.subtotal_paise is distinct from old.subtotal_paise
        or new.discount_paise is distinct from old.discount_paise
        or new.tax_breakup is distinct from old.tax_breakup
        or new.round_off_paise is distinct from old.round_off_paise
        or new.total_paise is distinct from old.total_paise
        or new.bill_no is distinct from old.bill_no
        or new.fy is distinct from old.fy
      )
    then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_table_name = 'bill_lines' and tg_op in ('UPDATE', 'DELETE') then
    if exists (
      select 1
      from public.bills as bill
      where bill.id = old.bill_id
        and bill.status::text <> 'open'
    ) then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_table_name = 'payments' and tg_op = 'UPDATE' then
    if old.bill_id is not null
      and exists (
        select 1
        from public.bills as bill
        where bill.id = old.bill_id
          and bill.status::text in ('settled', 'void', 'returned')
      )
      and (
        new.amount_paise is distinct from old.amount_paise
        or new.method::text is distinct from old.method::text
        or new.status::text is distinct from old.status::text
      )
    then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

-- >>> 20261124192622_customer_table_orders.sql
-- Customer QR orders. The token picks the table. Prices stay in the billing functions.
-- A restaurant can hold those orders until staff release them to the kitchen.

alter table public.restaurants
add column approve_customer_orders boolean not null default false;

alter table public.bill_lines
add column kitchen_hold boolean not null default false,
add column customer_order_id uuid;

create table public.customer_orders (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  table_id uuid not null references public.dining_tables (id),
  bill_id uuid not null references public.bills (id),
  order_ref text not null,
  status text not null default 'accepted',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customer_orders_ref_unique unique (order_ref),
  constraint customer_orders_status_chk check (status in ('waiting', 'accepted'))
);

create index customer_orders_restaurant_id_idx on public.customer_orders (restaurant_id);
create index customer_orders_table_id_idx on public.customer_orders (table_id);

alter table public.bill_lines
add constraint bill_lines_customer_order_id_fkey
foreign key (customer_order_id) references public.customer_orders (id);

create table public.service_requests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  table_id uuid not null references public.dining_tables (id),
  kind text not null,
  status text not null default 'open',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint service_requests_kind_chk check (kind in ('call_staff', 'request_bill')),
  constraint service_requests_status_chk check (status in ('open', 'done'))
);

create index service_requests_restaurant_id_idx on public.service_requests (restaurant_id);

create table public.bill_feedback (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  bill_id uuid not null references public.bills (id),
  table_id uuid not null references public.dining_tables (id),
  rating integer not null,
  comment text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint bill_feedback_bill_unique unique (bill_id),
  constraint bill_feedback_rating_chk check (rating between 1 and 5),
  constraint bill_feedback_comment_chk check (char_length(comment) <= 500)
);

create index bill_feedback_restaurant_id_idx on public.bill_feedback (restaurant_id);

create trigger customer_orders_touch_updated_at
before update on public.customer_orders
for each row execute function app.touch_updated_at();

create trigger service_requests_touch_updated_at
before update on public.service_requests
for each row execute function app.touch_updated_at();

create trigger bill_feedback_touch_updated_at
before update on public.bill_feedback
for each row execute function app.touch_updated_at();

alter table public.service_requests replica identity full;
alter table public.customer_orders replica identity full;

alter table public.customer_orders enable row level security;
alter table public.service_requests enable row level security;
alter table public.bill_feedback enable row level security;
alter table public.customer_orders force row level security;
alter table public.service_requests force row level security;
alter table public.bill_feedback force row level security;

create policy tenant_read on public.customer_orders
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

create policy tenant_read on public.service_requests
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

create policy tenant_read on public.bill_feedback
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

grant select on table public.customer_orders, public.service_requests, public.bill_feedback
to authenticated, service_role;
revoke all on table public.customer_orders, public.service_requests, public.bill_feedback
from anon, public;

-- Live updates now come from public.live_ticks (20261203100000_live_ticks.sql).

create table app.customer_rate_buckets (
  bucket text primary key,
  hits integer not null,
  window_start timestamptz not null
);

revoke all on table app.customer_rate_buckets from public, anon, authenticated;

create or replace function app.consume_customer_rate(p_bucket text, p_limit integer)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_hits integer;
begin
  if p_bucket is null or char_length(p_bucket) > 160 or p_limit < 1 then
    raise exception 'Too many requests. Wait a moment and try again.'
      using errcode = '53400';
  end if;
  insert into app.customer_rate_buckets as rate (bucket, hits, window_start)
  values (p_bucket, 1, pg_catalog.now())
  on conflict (bucket) do update
  set
    hits = case
      when rate.window_start < pg_catalog.now() - interval '10 minutes' then 1
      else rate.hits + 1
    end,
    window_start = case
      when rate.window_start < pg_catalog.now() - interval '10 minutes'
        then pg_catalog.now()
      else rate.window_start
    end
  returning hits into current_hits;
  if current_hits > p_limit then
    raise exception 'Too many requests. Wait a moment and try again.'
      using errcode = '53400';
  end if;
end;
$$;

create or replace function app.customer_table(p_qr_token text)
returns public.dining_tables
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
begin
  if p_qr_token is null or btrim(p_qr_token) = '' then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  select * into seated
  from public.dining_tables
  where qr_token = p_qr_token;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  return seated;
end;
$$;

create or replace function app.insert_composed_line(
  p_restaurant_id uuid,
  p_bill_id uuid,
  p_line jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.bill_lines (
    restaurant_id, bill_id, kind, menu_item_id, variant_id, category_id,
    item_name, variant_name, addon_snapshot, qty, unit_price_paise, tax_rate_bp,
    tax_inclusive, line_discount_paise, tax_paise, line_total_paise, sort_order,
    kitchen_hold
  )
  values (
    p_restaurant_id,
    p_bill_id,
    (p_line->>'kind')::public.bill_line_kind,
    nullif(p_line->>'menu_item_id', '')::uuid,
    nullif(p_line->>'variant_id', '')::uuid,
    nullif(p_line->>'category_id', '')::uuid,
    coalesce(p_line->>'item_name', ''),
    coalesce(p_line->>'variant_name', ''),
    coalesce(p_line->'addon_snapshot', '[]'::jsonb),
    (p_line->>'qty')::integer,
    (p_line->>'unit_price_paise')::bigint,
    (p_line->>'tax_rate_bp')::integer,
    coalesce((p_line->>'tax_inclusive')::boolean, false),
    (p_line->>'line_discount_paise')::bigint,
    (p_line->>'tax_paise')::bigint,
    (p_line->>'line_total_paise')::bigint,
    (p_line->>'sort_order')::integer,
    coalesce(pg_catalog.current_setting('app.kitchen_hold', true), '') = 'on'
  );
end;
$$;

create or replace function app.capture_kot_line()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  station uuid;
  ticket uuid;
  next_no integer;
begin
  if new.kind::text <> 'item' or new.menu_item_id is null or new.kitchen_hold then
    return new;
  end if;
  if coalesce(pg_catalog.current_setting('app.bill_write', true), '') <> 'on'
    and coalesce(pg_catalog.current_setting('app.kot_write', true), '') <> 'on'
  then
    raise exception 'Tickets are created only with a bill' using errcode = '42501';
  end if;
  select item.station_id into station
  from public.menu_items as item
  where item.id = new.menu_item_id
    and item.restaurant_id = new.restaurant_id;
  if station is null then
    raise exception 'Item has no station' using errcode = '23502';
  end if;

  select kot.id into ticket
  from public.kots as kot
  where kot.bill_id = new.bill_id
    and kot.station_id = station
    and exists (
      select 1
      from public.kot_items as item
      where item.kot_id = kot.id
        and item.status <> 'served'
    )
  order by kot.created_at desc
  limit 1;

  if ticket is null then
    select coalesce(pg_catalog.max(kot.kot_no), 0) + 1 into next_no
    from public.kots as kot
    where kot.restaurant_id = new.restaurant_id;
    insert into public.kots (restaurant_id, bill_id, station_id, kot_no)
    values (new.restaurant_id, new.bill_id, station, next_no)
    returning id into ticket;
  end if;

  insert into public.kot_items (
    restaurant_id, kot_id, bill_line_id, station_id, status
  )
  values (new.restaurant_id, ticket, new.id, station, 'new');
  return new;
end;
$$;

create or replace function app.customer_menu(p_qr_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
  restaurant public.restaurants%rowtype;
  items jsonb;
begin
  seated := app.customer_table(p_qr_token);
  select * into restaurant from public.restaurants where id = seated.restaurant_id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', item.id,
    'name', item.name,
    'diet', item.diet,
    'categoryName', category.name,
    'variants', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', variant.id,
        'name', variant.name,
        'pricePaise', app.menu_price_paise(
          item.restaurant_id, 'dine_in', variant.id, null, variant.price_paise
        )
      ) order by variant.sort_order, variant.name), '[]'::jsonb)
      from public.menu_item_variants as variant
      where variant.item_id = item.id
        and variant.restaurant_id = item.restaurant_id
        and variant.active
    ),
    'addons', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', addon.id,
        'name', addon.name,
        'groupName', addon_group.name,
        'minSelect', addon_group.min_select,
        'maxSelect', addon_group.max_select,
        'pricePaise', app.menu_price_paise(
          item.restaurant_id, 'dine_in', null, addon.id, addon.price_paise
        )
      ) order by addon_group.name, addon.name), '[]'::jsonb)
      from public.addon_groups as addon_group
      join public.addons as addon on addon.group_id = addon_group.id
      where addon_group.item_id = item.id
        and addon_group.restaurant_id = item.restaurant_id
        and addon_group.active
        and addon.active
    )
  ) order by category.name, item.name), '[]'::jsonb)
  into items
  from public.menu_items as item
  left join public.menu_categories as category on category.id = item.category_id
  where item.restaurant_id = seated.restaurant_id
    and item.active
    and item.available;

  return jsonb_build_object(
    'tableName', seated.name,
    'restaurantName', restaurant.name,
    'primary', case
      when restaurant.brand->>'primary' ~ '^#[0-9A-Fa-f]{6}$'
        then restaurant.brand->>'primary'
      else null
    end,
    'logo', case
      when restaurant.logo_path ~ '^[A-Za-z0-9_./-]+$' then restaurant.logo_path
      else null
    end,
    'razorpay', app.razorpay_enabled(restaurant.id),
    'needsApproval', restaurant.approve_customer_orders,
    'items', items
  );
end;
$$;