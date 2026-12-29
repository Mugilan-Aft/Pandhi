-- Edit voids and reissues. Return writes a credit note. Delete voids.
-- A settled bill cannot be hard-deleted. Cashier requests, manager PIN approves, owner acts directly.

create type public.bill_reason_code as enum (
  'wrong_item',
  'wrong_table',
  'customer_changed_mind',
  'quality',
  'duplicate',
  'other'
);

alter table public.bills
add column replaces_bill_id uuid references public.bills (id),
add column credits_bill_id uuid references public.bills (id);

create index bills_replaces_bill_id_idx on public.bills (replaces_bill_id);
create index bills_credits_bill_id_idx on public.bills (credits_bill_id);

create table public.bill_action_requests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  bill_id uuid not null references public.bills (id),
  action text not null,
  reason_code public.bill_reason_code not null,
  reason text not null,
  status text not null default 'pending',
  requested_by uuid not null references auth.users (id),
  resolved_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint bill_action_requests_action_chk check (action in ('void', 'return', 'edit')),
  constraint bill_action_requests_status_chk check (status in ('pending', 'approved', 'rejected')),
  constraint bill_action_requests_reason_chk check (btrim(reason) <> '')
);

create index bill_action_requests_restaurant_id_idx
on public.bill_action_requests (restaurant_id);

create trigger bill_action_requests_touch_updated_at
before update on public.bill_action_requests
for each row execute function app.touch_updated_at();

create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  user_id uuid not null references auth.users (id),
  bill_id uuid references public.bills (id),
  action text not null,
  title text not null,
  body text not null,
  amount_paise bigint,
  read_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index notifications_restaurant_id_idx on public.notifications (restaurant_id);
create index notifications_user_id_idx on public.notifications (user_id, read_at);

create trigger notifications_touch_updated_at
before update on public.notifications
for each row execute function app.touch_updated_at();

alter table public.notifications replica identity full;

alter table public.bill_action_requests enable row level security;
alter table public.notifications enable row level security;
alter table public.bill_action_requests force row level security;
alter table public.notifications force row level security;

create policy tenant_read on public.bill_action_requests
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

create policy tenant_read on public.notifications
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and user_id = (select auth.uid())
);

grant select on table public.bill_action_requests, public.notifications to authenticated;
revoke all on table public.bill_action_requests, public.notifications from anon, public;
grant select on table public.bill_action_requests, public.notifications to service_role;

-- Live updates now come from public.live_ticks (20261203100000_live_ticks.sql).

create or replace function app.guard_financial_write()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' and tg_table_name = 'bills'
    and old.status::text in ('settled', 'void', 'returned')
  then
    raise exception 'A settled bill cannot be deleted' using errcode = '42501';
  end if;
  if tg_op = 'DELETE' and tg_table_name in ('bill_lines', 'payments')
    and exists (
      select 1
      from public.bills as bill
      where bill.id = old.bill_id
        and bill.status::text in ('settled', 'void', 'returned')
    )
  then
    raise exception 'A settled bill cannot be deleted' using errcode = '42501';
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

create or replace function app.raise_bill_notice(
  p_restaurant_id uuid,
  p_bill_id uuid,
  p_action text,
  p_title text,
  p_body text,
  p_amount_paise bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  notices jsonb;
begin
  with inserted as (
    insert into public.notifications (
      restaurant_id, user_id, bill_id, action, title, body, amount_paise
    )
    select
      p_restaurant_id,
      staff.user_id,
      p_bill_id,
      p_action,
      p_title,
      p_body,
      p_amount_paise
    from public.staff as staff
    where staff.restaurant_id = p_restaurant_id
      and staff.active
      and staff.role in ('owner'::public.staff_role, 'manager'::public.staff_role)
    returning user_id, action, title, body
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'user_id', inserted.user_id,
    'action', inserted.action,
    'title', inserted.title,
    'body', inserted.body
  )), '[]'::jsonb)
  into notices
  from inserted;
  return notices;
end;
$$;

create or replace function app.require_bill_authority(p_pin text)
returns public.staff
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  approver uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if actor.role = 'cashier' then
    raise exception 'A cashier submits a request. A manager approves it.'
      using errcode = '42501';
  end if;
  if actor.role = 'manager' then
    approver := app.manager_approver(p_pin);
    if approver is null then
      raise exception 'A manager PIN is required' using errcode = '42501';
    end if;
  end if;
  return actor;
end;
$$;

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
