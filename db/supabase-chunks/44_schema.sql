CREATE OR REPLACE FUNCTION app.request_bill_action(p_bill_id uuid, p_action text, p_reason_code text, p_reason text, p_proposed jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  if p_action = 'void' and actor.role = 'cashier' then
    raise exception 'Cashiers cannot delete bills' using errcode = '42501';
  end if;
  select * into bill
  from public.bills
  where id = p_bill_id and restaurant_id = actor.restaurant_id;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  -- An edit before payment carries the corrected order.
  if p_proposed is not null then
    if p_action <> 'edit'
      or pg_catalog.jsonb_typeof(p_proposed->'lines') is distinct from 'array'
      or pg_catalog.jsonb_array_length(p_proposed->'lines') = 0
    then
      raise exception 'Add at least one item' using errcode = '23514';
    end if;
    if bill.status <> 'open' then
      raise exception 'Only an open bill can be edited before payment' using errcode = '42501';
    end if;
    if exists (select 1 from public.payments where bill_id = bill.id) then
      raise exception 'This bill already has a payment, so it cannot be edited' using errcode = '42501';
    end if;
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.bill_action_requests (
    restaurant_id, bill_id, action, reason_code, reason, requested_by, proposed
  )
  values (actor.restaurant_id, bill.id, p_action, code, reason, actor.user_id, p_proposed)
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
$function$;

revoke all on function app.request_bill_action(uuid, text, text, text, jsonb) from public, anon;
grant execute on function app.request_bill_action(uuid, text, text, text, jsonb) to authenticated;

CREATE OR REPLACE FUNCTION app.approve_bill_action(p_request_id uuid, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  request public.bill_action_requests%rowtype;
  result jsonb;
begin
  actor := app.require_bill_authority(p_pin, null);
  select * into request
  from public.bill_action_requests
  where id = p_request_id
    and restaurant_id = actor.restaurant_id
  for update;
  if request.id is null or request.status <> 'pending' then
    raise exception 'That request is not waiting for approval' using errcode = 'P0002';
  end if;
  if request.proposed is not null then
    -- A cashier's edit before payment: the corrected order they sent.
    result := app.edit_open_bill(
      request.bill_id,
      request.proposed->'lines',
      array(
        select value::uuid
        from pg_catalog.jsonb_array_elements_text(
          coalesce(request.proposed->'discount_ids', '[]'::jsonb)
        ) with ordinality as listed (value, position)
        order by position
      ),
      array(
        select value
        from pg_catalog.jsonb_array_elements_text(
          coalesce(request.proposed->'notes', '[]'::jsonb)
        ) with ordinality as listed (value, position)
        order by position
      ),
      request.proposed->>'order_note',
      request.reason_code::text,
      request.reason
    );
  else
    result := app.perform_bill_action(
      request.bill_id,
      request.action,
      request.reason_code::text,
      request.reason,
      p_pin
    );
  end if;
  update public.bill_action_requests
  set status = 'approved', resolved_by = actor.user_id
  where id = request.id;
  return result || jsonb_build_object('request_id', request.id);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

-- >>> 20261213100000_bill_revisions.sql
-- Bill revisions: edit a printed bill before payment, any number of times,
-- under the same bill number and token (docs/bill-revisions.md).
--
-- Additive: columns on bills, restaurants, kots, kot_items and
-- stock_movements; the append-only table bill_revisions; new functions.
-- kot_items.bill_line_id may now be empty: a ticket keeps what it said when
-- its line is removed by a later revision. settle_bill gains an optional
-- p_expected_revision; older tills keep working without it.

-- ---------------------------------------------------------------- columns
alter table public.bills
  add column revision_no integer not null default 1 check (revision_no >= 1),
  add column revised_at timestamptz;

comment on column public.bills.revision_no is
  'Rev n: how often this open bill was revised under the same number (docs/bill-revisions.md).';

alter table public.restaurants
  add column revise_needs_approval boolean not null default false,
  add column revision_flag_after integer not null default 3
    check (revision_flag_after between 1 and 99);

alter table public.kots
  add column revision_no integer check (revision_no is null or revision_no >= 2);

-- A ticket keeps what it said when it was sent, also when its bill line is
-- changed or removed by a later revision.
alter table public.kot_items
  add column item_name text,
  add column variant_name text,
  add column note text,
  add column variant_id uuid,
  add column addon_snapshot jsonb;

alter table public.kot_items alter column bill_line_id drop not null;
alter table public.kot_items drop constraint kot_items_line_same_restaurant_fkey;
alter table public.kot_items
  add constraint kot_items_line_same_restaurant_fkey
  foreign key (bill_line_id, restaurant_id)
  references public.bill_lines (id, restaurant_id)
  on delete set null (bill_line_id);

create function app.snapshot_kot_item()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  line public.bill_lines%rowtype;
begin
  if new.bill_line_id is not null then
    select * into line from public.bill_lines where id = new.bill_line_id;
    new.item_name := coalesce(new.item_name, line.item_name);
    new.variant_name := coalesce(new.variant_name, line.variant_name);
    new.note := coalesce(new.note, line.note);
    new.variant_id := coalesce(new.variant_id, line.variant_id);
    new.addon_snapshot := coalesce(new.addon_snapshot, line.addon_snapshot);
    new.qty := coalesce(new.qty, line.qty);
  end if;
  return new;
end;
$$;

revoke all on function app.snapshot_kot_item() from public, anon, authenticated;

create trigger kot_items_snapshot
before insert on public.kot_items
for each row execute function app.snapshot_kot_item();

-- Tickets sent so far: what they said.
update public.kot_items as item
set
  item_name = line.item_name,
  variant_name = line.variant_name,
  note = line.note,
  variant_id = line.variant_id,
  addon_snapshot = line.addon_snapshot,
  qty = coalesce(item.qty, line.qty)
from public.bill_lines as line
where line.id = item.bill_line_id;

-- A revision's stock difference, posted against the bill (stock at KOT).
alter table public.stock_movements
  add column bill_id uuid references public.bills (id);

create index stock_movements_bill_idx
  on public.stock_movements (bill_id)
  where bill_id is not null;

-- ----------------------------------------------------------- the history
create table public.bill_revisions (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  bill_id uuid not null references public.bills (id),
  revision_no integer not null check (revision_no >= 1),
  snapshot jsonb not null,
  total_paise bigint not null,
  previous_total_paise bigint,
  printed_total_paise bigint,
  reason_code public.bill_reason_code,
  reason text,
  edited_by uuid references auth.users (id),
  approved_by uuid references auth.users (id),
  request_id uuid references public.bill_action_requests (id),
  created_at timestamptz not null default now(),
  unique (bill_id, revision_no)
);

create index bill_revisions_restaurant_idx
  on public.bill_revisions (restaurant_id, created_at desc);

create function app.bill_revisions_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'Bill revisions cannot be changed or deleted' using errcode = '42501';
end;
$$;

revoke all on function app.bill_revisions_append_only() from public, anon, authenticated;

create trigger bill_revisions_append_only
before update or delete on public.bill_revisions
for each row execute function app.bill_revisions_append_only();

alter table public.bill_revisions enable row level security;
alter table public.bill_revisions force row level security;

create policy tenant_read on public.bill_revisions
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  ))
);

revoke all on table public.bill_revisions from public, anon, authenticated;
grant select on table public.bill_revisions to authenticated;

-- The bill's items and totals as they are now.
create function app.bill_snapshot(p_bill_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'item_name', line.item_name,
        'variant_name', line.variant_name,
        'variant_id', line.variant_id,
        'addon_snapshot', line.addon_snapshot,
        'qty', line.qty,
        'unit_price_paise', line.unit_price_paise,
        'line_total_paise', line.line_total_paise,
        'note', line.note
      ) order by line.sort_order)
      from public.bill_lines as line
      where line.bill_id = bill.id and line.kind = 'item'
    ), '[]'::jsonb),
    'subtotal_paise', bill.subtotal_paise,
    'discount_paise', bill.discount_paise,
    'tax_breakup', bill.tax_breakup,
    'round_off_paise', bill.round_off_paise,
    'total_paise', bill.total_paise,
    'discount_rule_ids', to_jsonb(bill.discount_rule_ids),
    'note', bill.note
  )
  from public.bills as bill
  where bill.id = p_bill_id;
$$;

revoke all on function app.bill_snapshot(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------- owner setting
create function app.save_revision_settings(
  p_every_needs_approval boolean,
  p_flag_after integer
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.restaurants%rowtype;
begin
  actor := app.billing_actor('owner'::public.staff_role);
  if p_every_needs_approval is null or p_flag_after is null
    or p_flag_after not between 1 and 99
  then
    raise exception 'Choose the revision settings' using errcode = '23514';
  end if;
  update public.restaurants
  set revise_needs_approval = p_every_needs_approval,
      revision_flag_after = p_flag_after
  where id = actor.restaurant_id
  returning * into saved;
  return jsonb_build_object(
    'everyNeedsApproval', saved.revise_needs_approval,
    'flagAfter', saved.revision_flag_after
  );
end;
$$;

revoke all on function app.save_revision_settings(boolean, integer) from public, anon;
grant execute on function app.save_revision_settings(boolean, integer) to authenticated;