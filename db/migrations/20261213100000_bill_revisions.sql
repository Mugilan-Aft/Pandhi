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

revoke all on function app.snapshot_kot_item() from public, anonymous, authenticated;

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
  edited_by uuid references neon_auth."user" (id),
  approved_by uuid references neon_auth."user" (id),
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

revoke all on function app.bill_revisions_append_only() from public, anonymous, authenticated;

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

revoke all on table public.bill_revisions from public, anonymous, authenticated;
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

revoke all on function app.bill_snapshot(uuid) from public, anonymous, authenticated;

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

revoke all on function app.save_revision_settings(boolean, integer) from public, anonymous;
grant execute on function app.save_revision_settings(boolean, integer) to authenticated;

-- -------------------------------------------------------------- revising
-- The work of a revision. p_request_id: a manager approving a cashier's
-- revision; the cashier is the editor, the manager the approver.
create function app.revise_bill(
  p_bill_id uuid,
  p_expected_revision integer,
  p_lines jsonb,
  p_discount_ids uuid[],
  p_notes text[],
  p_order_note text,
  p_reason_code text,
  p_reason text,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  shop public.restaurants%rowtype;
  request public.bill_action_requests%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  code public.bill_reason_code;
  editor uuid;
  approver uuid;
  discounts uuid[] := coalesce(p_discount_ids, '{}'::uuid[]);
  composed jsonb;
  line jsonb;
  index integer := 0;
  item_note text;
  dish text;
  reuse uuid;
  used uuid[] := '{}'::uuid[];
  existing_ids uuid[];
  before_qty jsonb;
  after_qty jsonb := '{}'::jsonb;
  names jsonb := '{}'::jsonb;
  is_lower boolean;
  needs boolean;
  fresh_revision integer;
  before_total bigint;
  after_total bigint;
  previous text;
  had jsonb;
  want record;
  gone record;
  remaining bigint;
  covered bigint;
  ticket uuid;
  changes jsonb;
  notices jsonb := '[]'::jsonb;
  stock record;
  deltas jsonb := '{}'::jsonb;
begin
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
  if p_request_id is not null then
    if actor.role = 'cashier' then
      raise exception 'A manager approves this change' using errcode = '42501';
    end if;
    select * into request
    from public.bill_action_requests
    where id = p_request_id and restaurant_id = actor.restaurant_id;
    editor := request.requested_by;
    approver := actor.user_id;
  else
    editor := actor.user_id;
    approver := case when actor.role <> 'cashier' then actor.user_id end;
  end if;
  if p_lines is null
    or pg_catalog.jsonb_typeof(p_lines) <> 'array'
    or pg_catalog.jsonb_array_length(p_lines) = 0
  then
    raise exception 'Add at least one item' using errcode = '23514';
  end if;

  -- The bill, locked: settling and other devices wait for this.
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if bill.status <> 'open' then
    raise exception 'Only an open bill can be revised' using errcode = '42501';
  end if;
  if exists (select 1 from public.payments where bill_id = bill.id) then
    raise exception 'This bill already has a payment, so it cannot be revised' using errcode = '42501';
  end if;
  if p_expected_revision is distinct from bill.revision_no then
    raise exception 'This bill was changed on another device, reload it' using errcode = '40001';
  end if;
  if bill.order_type not in ('takeaway', 'dine_in') then
    raise exception 'Only a counter or table bill can be revised' using errcode = '42501';
  end if;
  select * into shop from public.restaurants where id = bill.restaurant_id;
  if bill.customer_id is not null then
    discounts := app.membership_discount_ids(actor.restaurant_id, bill.customer_id, discounts);
  end if;

  -- Priced exactly like a new order in this room.
  composed := app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, bill.order_type, p_lines, bill.floor_id),
    discounts
  );
  before_total := bill.total_paise;
  after_total := (composed->>'total_paise')::bigint;

  -- What changes, per dish (item, size, add-ons, note).
  select coalesce(pg_catalog.jsonb_object_agg(per.dish, per.qty), '{}'::jsonb)
  into before_qty
  from (
    select app.dish_key(old.variant_id, old.addon_snapshot, old.note) as dish,
      sum(old.qty) as qty
    from public.bill_lines as old
    where old.bill_id = bill.id and old.kind = 'item'
    group by 1
  ) as per;
  for line in
    select value from pg_catalog.jsonb_array_elements(composed->'lines')
    where value->>'kind' = 'item'
  loop
    index := index + 1;
    item_note := nullif(left(btrim(coalesce(p_notes[index], '')), 120), '');
    dish := app.dish_key(
      nullif(line->>'variant_id', '')::uuid, line->'addon_snapshot', item_note
    );
    after_qty := after_qty || pg_catalog.jsonb_build_object(
      dish, coalesce((after_qty->>dish)::bigint, 0) + (line->>'qty')::bigint
    );
  end loop;
  is_lower := after_total < before_total or exists (
    select 1
    from pg_catalog.jsonb_each_text(before_qty) as old (dish, qty)
    where coalesce((after_qty->>old.dish)::bigint, 0) < old.qty::bigint
  );
  needs := p_request_id is null
    and actor.role = 'cashier'
    and bill.printed_at is not null
    and (is_lower or shop.revise_needs_approval);

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));

  -- A cashier's change that needs a manager: stored, nothing changed yet.
  if needs then
    insert into public.bill_action_requests (
      restaurant_id, bill_id, action, reason_code, reason, requested_by, proposed
    )
    values (
      actor.restaurant_id, bill.id, 'edit', code, reason, actor.user_id,
      pg_catalog.jsonb_build_object(
        'kind', 'revise',
        'expected_revision', bill.revision_no,
        'lines', p_lines,
        'discount_ids', to_jsonb(coalesce(p_discount_ids, '{}'::uuid[])),
        'notes', to_jsonb(coalesce(p_notes, '{}'::text[])),
        'order_note', coalesce(p_order_note, ''),
        'total_paise', after_total
      )
    )
    returning * into request;
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, before, after, reason
    )
    values (
      actor.restaurant_id, bill.id, actor.user_id, 'revise_requested',
      pg_catalog.jsonb_build_object('revision_no', bill.revision_no, 'total_paise', before_total),
      pg_catalog.jsonb_build_object(
        'revision_no', bill.revision_no + 1,
        'total_paise', after_total,
        'reason_code', code,
        'request_id', request.id
      ),
      reason
    );
    notices := app.raise_bill_notice(
      actor.restaurant_id,
      bill.id,
      'edit_requested',
      'Bill revision requested',
      bill.bill_no || ' Rev ' || (bill.revision_no + 1) || ': Rs '
        || pg_catalog.to_char(before_total / 100.0, 'FM9999999990.00') || ' to Rs '
        || pg_catalog.to_char(after_total / 100.0, 'FM9999999990.00')
        || '. ' || reason,
      after_total
    );
    perform app.restore_bill_write(previous);
    return pg_catalog.jsonb_build_object(
      'status', 'pending',
      'id', bill.id,
      'request_id', request.id,
      'revision_no', bill.revision_no,
      'notifications', notices
    );
  end if;

  -- The bill as first printed is revision 1, kept once.
  if not exists (select 1 from public.bill_revisions where bill_id = bill.id) then
    insert into public.bill_revisions (
      restaurant_id, bill_id, revision_no, snapshot, total_paise,
      printed_total_paise, reason, edited_by
    )
    values (
      bill.restaurant_id, bill.id, bill.revision_no, app.bill_snapshot(bill.id),
      bill.total_paise, bill.printed_total_paise, 'Original', bill.created_by
    );
  end if;

  -- Tickets the kitchen has not printed are replaced by the difference below.
  delete from public.kots where bill_id = bill.id and printed_at is null;

  -- Lines: a dish that stays keeps its line; the rest are added or removed.
  delete from public.bill_lines where bill_id = bill.id and kind <> 'item';
  existing_ids := array(
    select old.id from public.bill_lines as old
    where old.bill_id = bill.id and old.kind = 'item'
  );
  index := 0;
  perform pg_catalog.set_config('app.kot_capture', 'off', true);
  for line in
    select value from pg_catalog.jsonb_array_elements(composed->'lines')
    where value->>'kind' = 'item'
  loop
    index := index + 1;
    item_note := nullif(left(btrim(coalesce(p_notes[index], '')), 120), '');
    dish := app.dish_key(
      nullif(line->>'variant_id', '')::uuid, line->'addon_snapshot', item_note
    );
    select old.id into reuse
    from public.bill_lines as old
    where old.bill_id = bill.id
      and old.kind = 'item'
      and old.id <> all (used)
      and app.dish_key(old.variant_id, old.addon_snapshot, old.note) = dish
    order by old.sort_order
    limit 1;
    if reuse is not null then
      update public.bill_lines
      set
        qty = (line->>'qty')::integer,
        item_name = coalesce(line->>'item_name', item_name),
        variant_name = coalesce(line->>'variant_name', variant_name),
        unit_price_paise = (line->>'unit_price_paise')::bigint,
        tax_rate_bp = (line->>'tax_rate_bp')::integer,
        tax_inclusive = coalesce((line->>'tax_inclusive')::boolean, false),
        line_discount_paise = (line->>'line_discount_paise')::bigint,
        tax_paise = (line->>'tax_paise')::bigint,
        line_total_paise = (line->>'line_total_paise')::bigint,
        sort_order = (line->>'sort_order')::integer
      where id = reuse;
    else
      perform app.insert_composed_line(actor.restaurant_id, bill.id, line);
      select fresh.id into reuse
      from public.bill_lines as fresh
      where fresh.bill_id = bill.id
        and fresh.kind = 'item'
        and fresh.id <> all (existing_ids)
        and fresh.id <> all (used)
        and fresh.sort_order = (line->>'sort_order')::integer
      limit 1;
      update public.bill_lines set note = item_note where id = reuse;
    end if;
    used := used || reuse;
    names := names || pg_catalog.jsonb_build_object(
      dish, coalesce(line->>'item_name', '')
    );
  end loop;
  perform pg_catalog.set_config('app.kot_capture', '', true);
  -- Removed dishes. Their stock (stock at KOT) moves to the bill itself.
  update public.stock_movements
  set bill_id = bill.id, bill_line_id = null
  where bill_line_id in (
    select old.id from public.bill_lines as old
    where old.bill_id = bill.id and old.kind = 'item' and old.id <> all (used)
  );
  for gone in
    select old.item_name, app.dish_key(old.variant_id, old.addon_snapshot, old.note) as dish
    from public.bill_lines as old
    where old.bill_id = bill.id and old.kind = 'item' and old.id <> all (used)
  loop
    names := names || pg_catalog.jsonb_build_object(gone.dish, gone.item_name);
  end loop;
  delete from public.bill_lines
  where bill_id = bill.id and kind = 'item' and id <> all (used);
  for line in
    select value from pg_catalog.jsonb_array_elements(composed->'lines')
    where value->>'kind' <> 'item'
  loop
    perform app.insert_composed_line(actor.restaurant_id, bill.id, line);
  end loop;

  fresh_revision := bill.revision_no + 1;
  update public.bills
  set
    subtotal_paise = (composed->>'subtotal_paise')::bigint,
    discount_paise = (composed->>'discount_paise')::bigint,
    tax_breakup = composed->'tax_breakup',
    round_off_paise = (composed->>'round_off_paise')::bigint,
    total_paise = after_total,
    note = nullif(left(btrim(coalesce(p_order_note, '')), 200), ''),
    revision_no = fresh_revision,
    revised_at = pg_catalog.now()
  where id = bill.id;
  if discounts is distinct from bill.discount_rule_ids then
    update public.bills set discount_rule_ids = discounts where id = bill.id;
  end if;
  -- The revision is the record of this change: no second "why" at payment.
  update public.bills set changed_after_print = false where id = bill.id;

  -- Stock at KOT: post the difference per inventory item, once.
  if shop.stock_deduct_on = 'kot' then
    for stock in
      with target as (
        select part.item_id, sum(part.qty) as qty
        from public.bill_lines as now_line
        cross join lateral app.recipe_parts(
          now_line.restaurant_id, now_line.menu_item_id, now_line.variant_id,
          now_line.addon_snapshot, now_line.qty
        ) as part
        where now_line.bill_id = bill.id and now_line.kind = 'item'
        group by part.item_id
      ),
      posted as (
        select movement.item_id, sum(movement.qty) as qty
        from public.stock_movements as movement
        where movement.movement_type in ('sale', 'byproduct', 'adjustment')
          and (
            movement.bill_id = bill.id
            or movement.bill_line_id in (
              select now_line.id from public.bill_lines as now_line
              where now_line.bill_id = bill.id
            )
          )
        group by movement.item_id
      )
      select coalesce(target.item_id, posted.item_id) as item_id,
        coalesce(target.qty, 0) - coalesce(posted.qty, 0) as qty
      from target
      full join posted on posted.item_id = target.item_id
    loop
      if stock.qty <> 0 then
        insert into public.stock_movements (
          restaurant_id, item_id, movement_type, qty, bill_id, reason, created_by
        )
        values (
          bill.restaurant_id, stock.item_id, 'adjustment', stock.qty, bill.id,
          'Revision ' || fresh_revision || ' of ' || bill.bill_no, actor.user_id
        );
        deltas := app.merge_delta(deltas, stock.item_id, stock.qty);
      end if;
    end loop;
    perform app.note_deltas(deltas);
  end if;

  -- The kitchen: only what changed since what it has printed.
  select coalesce(pg_catalog.jsonb_object_agg(has.dish, has.qty), '{}'::jsonb)
  into had
  from app.kitchen_has(bill.id) as has;
  changes := '[]'::jsonb;
  for want in
    select now_line.id, now_line.qty::bigint as qty, item.station_id,
      app.dish_key(now_line.variant_id, now_line.addon_snapshot, now_line.note) as dish
    from public.bill_lines as now_line
    join public.menu_items as item on item.id = now_line.menu_item_id
    where now_line.bill_id = bill.id
      and now_line.kind = 'item'
      and not coalesce(now_line.kitchen_hold, false)
      and item.station_id is not null
    order by now_line.sort_order
  loop
    remaining := coalesce((had->>want.dish)::bigint, 0);
    covered := least(remaining, want.qty);
    had := had || pg_catalog.jsonb_build_object(want.dish, remaining - covered);
    if want.qty > covered then
      ticket := app.edit_ticket(actor.restaurant_id, bill.id, want.station_id, 'added');
      insert into public.kot_items (
        restaurant_id, kot_id, bill_line_id, station_id, status, qty
      )
      values (
        actor.restaurant_id, ticket, want.id, want.station_id, 'new',
        (want.qty - covered)::integer
      );
    end if;
  end loop;
  for gone in
    select has.dish, has.line_id, has.station_id, has.item_name, has.variant_name,
      has.note, has.variant_id, has.addon_snapshot
    from app.kitchen_has(bill.id) as has
  loop
    remaining := coalesce((had->>gone.dish)::bigint, 0);
    if remaining > 0 then
      ticket := app.edit_ticket(actor.restaurant_id, bill.id, gone.station_id, 'cancel');
      insert into public.kot_items (
        restaurant_id, kot_id, bill_line_id, station_id, status, qty,
        item_name, variant_name, note, variant_id, addon_snapshot
      )
      values (
        actor.restaurant_id, ticket,
        (select now_line.id from public.bill_lines as now_line where now_line.id = gone.line_id),
        gone.station_id, 'new', remaining::integer,
        gone.item_name, gone.variant_name, gone.note, gone.variant_id, gone.addon_snapshot
      );
    end if;
  end loop;
  update public.kots
  set revision_no = fresh_revision
  where bill_id = bill.id and printed_at is null and kind in ('added', 'cancel');

  -- What changed, for the log: each dish from and to.
  select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
      'item', coalesce(names->>keys.key_name, ''),
      'from', coalesce((before_qty->>keys.key_name)::bigint, 0),
      'to', coalesce((after_qty->>keys.key_name)::bigint, 0)
    )), '[]'::jsonb)
  into changes
  from (
    select key_name from pg_catalog.jsonb_object_keys(before_qty) as key_name
    union
    select key_name from pg_catalog.jsonb_object_keys(after_qty) as key_name
  ) as keys
  where coalesce((before_qty->>keys.key_name)::bigint, 0)
    <> coalesce((after_qty->>keys.key_name)::bigint, 0);

  insert into public.bill_revisions (
    restaurant_id, bill_id, revision_no, snapshot, total_paise, previous_total_paise,
    printed_total_paise, reason_code, reason, edited_by, approved_by, request_id
  )
  values (
    bill.restaurant_id, bill.id, fresh_revision, app.bill_snapshot(bill.id), after_total,
    before_total, bill.printed_total_paise, code, reason, editor, approver, p_request_id
  );
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after, reason
  )
  values (
    actor.restaurant_id, bill.id, editor, 'revised',
    pg_catalog.jsonb_build_object('revision_no', bill.revision_no, 'total_paise', before_total),
    pg_catalog.jsonb_build_object(
      'revision_no', fresh_revision,
      'total_paise', after_total,
      'reason_code', code,
      'approved_by', approver,
      'request_id', p_request_id,
      'changes', changes
    ),
    reason
  );
  perform app.restore_bill_write(previous);
  return pg_catalog.jsonb_build_object(
    'status', 'revised',
    'id', bill.id,
    'bill_no', bill.bill_no,
    'revision_no', fresh_revision,
    'total_paise', after_total,
    'previous_total_paise', before_total,
    'notifications', notices
  );
exception
  when others then
    perform pg_catalog.set_config('app.kot_capture', '', true);
    perform app.restore_bill_write('off');
    raise;
end;
$$;

revoke all on function app.revise_bill(uuid, integer, jsonb, uuid[], text[], text, text, text, uuid)
  from public, anonymous, authenticated;

create function app.revise_open_bill(
  p_bill_id uuid,
  p_expected_revision integer,
  p_lines jsonb,
  p_discount_ids uuid[],
  p_notes text[],
  p_order_note text,
  p_reason_code text,
  p_reason text
)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select app.revise_bill(
    p_bill_id, p_expected_revision, p_lines, p_discount_ids, p_notes,
    p_order_note, p_reason_code, p_reason, null
  );
$$;

revoke all on function app.revise_open_bill(uuid, integer, jsonb, uuid[], text[], text, text, text)
  from public, anonymous;
grant execute on function app.revise_open_bill(uuid, integer, jsonb, uuid[], text[], text, text, text)
  to authenticated;

-- ------------------------------------------------------ Revised bills report
create function app.revised_bills_report(p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  flag_after integer;
  listed_rows jsonb;
begin
  actor := app.billing_actor('owner'::public.staff_role, 'manager'::public.staff_role);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then
    raise exception 'Choose a date range of at most a year' using errcode = '23514';
  end if;
  select revision_flag_after into flag_after
  from public.restaurants where id = actor.restaurant_id;
  select coalesce(pg_catalog.jsonb_agg(row_data order by row_data->>'billNo'), '[]'::jsonb)
  into listed_rows
  from (
    select pg_catalog.jsonb_build_object(
      'billId', bill.id,
      'billNo', bill.bill_no,
      'businessDate', bill.business_date,
      'status', bill.status,
      'revisions', bill.revision_no - 1,
      'firstTotalPaise', first_rev.total_paise,
      'lastTotalPaise', bill.total_paise,
      'changePaise', bill.total_paise - first_rev.total_paise,
      'revisedBy', (
        select string_agg(distinct coalesce(person.display_name, 'Staff'), ', ')
        from public.bill_revisions as rev
        left join public.staff as person
          on person.user_id = rev.edited_by and person.restaurant_id = rev.restaurant_id
        where rev.bill_id = bill.id and rev.revision_no > 1
      ),
      'isFlagged', bill.revision_no - 1 > flag_after
    ) as row_data
    from public.bills as bill
    join public.bill_revisions as first_rev
      on first_rev.bill_id = bill.id and first_rev.revision_no = 1
    where bill.restaurant_id = actor.restaurant_id
      and bill.revision_no > 1
      and bill.business_date between p_from and p_to
  ) as listed;
  return pg_catalog.jsonb_build_object('flagAfter', flag_after, 'rows', listed_rows);
end;
$$;

revoke all on function app.revised_bills_report(date, date) from public, anonymous;
grant execute on function app.revised_bills_report(date, date) to authenticated;

drop function app.kitchen_has(uuid);

-- What the kitchen already has for a bill: every dish printed on a KOT of
-- this bill or of the bills it replaced, less what was printed as cancelled.
-- A ticket item keeps what it said; a line that still exists gives its note.
create function app.kitchen_has(p_bill_id uuid)
returns table (
  dish text,
  qty bigint,
  line_id uuid,
  station_id uuid,
  item_name text,
  variant_name text,
  note text,
  variant_id uuid,
  addon_snapshot jsonb
)
language sql
stable
security definer
set search_path = ''
as $$
  with recursive chain (id, depth) as (
    select p_bill_id, 0
    union all
    select bill.replaces_bill_id, chain.depth + 1
    from chain
    join public.bills as bill on bill.id = chain.id
    where bill.replaces_bill_id is not null
      and chain.depth < 50
  ),
  printed as (
    select
      app.dish_key(
        coalesce(item.variant_id, line.variant_id),
        coalesce(item.addon_snapshot, line.addon_snapshot),
        case when line.id is not null then line.note else item.note end
      ) as dish,
      case when kot.kind = 'cancel' then -1 else 1 end
        * coalesce(item.qty, line.qty) as qty,
      line.id as line_id,
      item.station_id,
      chain.depth,
      coalesce(line.sort_order, 0) as sort_order,
      coalesce(line.item_name, item.item_name) as item_name,
      coalesce(line.variant_name, item.variant_name) as variant_name,
      case when line.id is not null then line.note else item.note end as note,
      coalesce(item.variant_id, line.variant_id) as variant_id,
      coalesce(item.addon_snapshot, line.addon_snapshot) as addon_snapshot
    from chain
    join public.kots as kot on kot.bill_id = chain.id
    join public.kot_items as item on item.kot_id = kot.id
    left join public.bill_lines as line on line.id = item.bill_line_id
    where kot.printed_at is not null
  )
  select
    printed.dish,
    sum(printed.qty)::bigint,
    (array_agg(printed.line_id order by printed.depth, printed.sort_order)
      filter (where printed.line_id is not null))[1],
    (array_agg(printed.station_id order by printed.depth, printed.sort_order))[1],
    (array_agg(printed.item_name order by printed.depth, printed.sort_order))[1],
    (array_agg(printed.variant_name order by printed.depth, printed.sort_order))[1],
    (array_agg(printed.note order by printed.depth, printed.sort_order))[1],
    (array_agg(printed.variant_id order by printed.depth, printed.sort_order))[1],
    (array_agg(printed.addon_snapshot order by printed.depth, printed.sort_order))[1]
  from printed
  group by printed.dish
  having sum(printed.qty) > 0;
$$;

revoke all on function app.kitchen_has(uuid) from public, anonymous, authenticated;

drop function app.settle_bill(uuid, jsonb, text, text);

CREATE OR REPLACE FUNCTION app.settle_bill(p_bill_id uuid, p_payments jsonb, p_manager_pin text DEFAULT NULL::text, p_change_reason text DEFAULT NULL::text, p_expected_revision integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  bill public.bills%rowtype;
  payment jsonb;
  channel public.payment_channels%rowtype;
  method text;
  amount bigint;
  paid bigint := 0;
  utr text;
  no_utr boolean;
  no_utr_reason text;
  reference text;
  chosen_channel uuid;
  previous text;
  settled boolean;
  print_state jsonb;
  change_reason text;
  highest_print bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select * into bill
  from public.bills
  where id = p_bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if bill.status <> 'open' then
    raise exception 'Only an open bill can be settled' using errcode = '42501';
  end if;
  -- The payment screen showed this revision. Older tills send none.
  if p_expected_revision is not null and p_expected_revision <> bill.revision_no then
    raise exception 'The bill was edited, review the new total' using errcode = '40001';
  end if;
  if exists (
    select 1 from public.payments where bill_id = bill.id
  ) then
    raise exception 'This bill already has payments' using errcode = '42501';
  end if;
  if p_payments is null or jsonb_typeof(p_payments) <> 'array' or jsonb_array_length(p_payments) = 0 then
    raise exception 'At least one payment is required' using errcode = '23514';
  end if;

  for payment in select value from jsonb_array_elements(p_payments)
  loop
    method := payment->>'method';
    if method not in ('cash', 'card', 'upi', 'wallet', 'loyalty', 'other') then
      raise exception 'Payment method is not recognised' using errcode = '22023';
    end if;
    if coalesce(payment->>'amount_paise', '') !~ '^[1-9][0-9]*$' then
      raise exception 'Payment amount must be a positive number of paise' using errcode = '23514';
    end if;
    paid := paid + (payment->>'amount_paise')::bigint;
    if method = 'upi' then
      utr := nullif(payment->>'utr_last4', '');
      if utr is not null and utr !~ '^[0-9]{4}$' then
        raise exception 'Enter the last 4 digits of the UTR' using errcode = '23514';
      end if;
      if nullif(payment->>'channel_id', '') is not null then
        select * into channel
        from public.payment_channels
        where id = (payment->>'channel_id')::uuid
          and restaurant_id = actor.restaurant_id
          and enabled;
        if not found then
          raise exception 'Payment channel was not found' using errcode = 'P0002';
        end if;
        if channel.type = 'phonepe_static' then
          raise exception 'NOT_CONFIGURED' using errcode = '0A000';
        end if;
        if channel.type = 'razorpay' then
          raise exception 'Razorpay is confirmed by the payment provider' using errcode = '42501';
        end if;
      end if;
    end if;
  end loop;
  if paid <> bill.total_paise then
    raise exception 'Payments must equal the bill total' using errcode = '23514';
  end if;

  -- The guest holds paper with another total: print again, and say why it
  -- changed. A failed print counts as tried, so the printer never blocks.
  print_state := app.bill_print_checks(bill);
  if bill.printed_total_paise is not null and (print_state->>'needs_print')::boolean then
    raise exception 'The bill changed after it was printed. Print it again.'
      using errcode = '42501';
  end if;
  if (print_state->>'needs_approval')::boolean then
    change_reason := app.print_change_reason(p_change_reason);
    select max((event.after->>'total_paise')::bigint) into highest_print
    from public.bill_events as event
    where event.bill_id = bill.id and event.action = 'bill_printed';
  end if;

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  if change_reason is not null then
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, before, after, reason
    )
    values (
      actor.restaurant_id,
      bill.id,
      actor.user_id,
      'print_change_approved',
      jsonb_build_object(
        'printed_total_paise', bill.printed_total_paise,
        'highest_printed_paise', highest_print
      ),
      jsonb_build_object('total_paise', bill.total_paise, 'settled_by', actor.user_id),
      change_reason
    );
  end if;
  for payment in select value from jsonb_array_elements(p_payments)
  loop
    method := payment->>'method';
    amount := (payment->>'amount_paise')::bigint;
    utr := nullif(payment->>'utr_last4', '');
    reference := nullif(payment->>'reference', '');
    no_utr := false;
    chosen_channel := nullif(payment->>'channel_id', '')::uuid;
    if method = 'upi' and utr is null then
      no_utr := true;
      no_utr_reason := btrim(coalesce(payment->>'no_utr_reason', ''));
      if no_utr_reason = '' or char_length(no_utr_reason) > 200 then
        raise exception 'Choose why there is no UTR' using errcode = '23514';
      end if;
      perform pg_catalog.set_config('app.no_utr_reason', no_utr_reason, true);
    end if;
    insert into public.payments (
      restaurant_id,
      bill_id,
      amount_paise,
      method,
      reference,
      status,
      channel_id,
      utr_last4,
      confirmed_by,
      confirmed_at,
      confirmed_without_utr
    )
    values (
      actor.restaurant_id,
      bill.id,
      amount,
      method::public.payment_method,
      reference,
      'captured',
      chosen_channel,
      case when method = 'upi' then utr end,
      actor.user_id,
      pg_catalog.now(),
      no_utr
    );
  end loop;
  perform app.restore_bill_write(previous);
  settled := app.settle_if_covered(bill.id);
  select status into bill.status from public.bills where id = bill.id;
  return jsonb_build_object(
    'id', bill.id,
    'bill_no', bill.bill_no,
    'status', bill.status,
    'total_paise', bill.total_paise,
    'settled', settled,
    'payments', app.payment_rows(bill.id)
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

revoke all on function app.settle_bill(uuid, jsonb, text, text, integer) from public, anonymous;
grant execute on function app.settle_bill(uuid, jsonb, text, text, integer) to authenticated;

CREATE OR REPLACE FUNCTION app.reverse_bill_stock(p_bill_id uuid, p_type text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  posted record;
  deltas jsonb := '{}'::jsonb;
begin
  if p_type not in ('void', 'return') then
    raise exception 'That stock reversal is not recognised' using errcode = '22023';
  end if;
  for posted in
    insert into public.stock_movements (
      restaurant_id, item_id, movement_type, qty, bill_line_id, reason, created_by
    )
    select
      movement.restaurant_id,
      movement.item_id,
      p_type,
      -1 * sum(movement.qty),
      movement.bill_line_id,
      case when p_type = 'return' then 'Return' else 'Void' end,
      (select auth.uid())
    from public.stock_movements as movement
    join public.bill_lines as line on line.id = movement.bill_line_id
    where line.bill_id = p_bill_id
      and movement.movement_type in ('sale', 'byproduct')
    group by movement.restaurant_id, movement.item_id, movement.bill_line_id
    having sum(movement.qty) <> 0
    on conflict on constraint stock_movements_line_item_type_key do nothing
    returning item_id, qty
  loop
    deltas := app.merge_delta(deltas, posted.item_id, posted.qty);
  end loop;
  -- Stock posted against the bill itself: revisions (stock at KOT).
  for posted in
    insert into public.stock_movements (
      restaurant_id, item_id, movement_type, qty, bill_id, reason, created_by
    )
    select
      movement.restaurant_id,
      movement.item_id,
      p_type,
      -1 * sum(movement.qty),
      p_bill_id,
      case when p_type = 'return' then 'Return' else 'Void' end,
      (select auth.uid())
    from public.stock_movements as movement
    where movement.bill_id = p_bill_id
      and movement.bill_line_id is null
      and movement.movement_type in ('sale', 'byproduct', 'adjustment')
    group by movement.restaurant_id, movement.item_id
    having sum(movement.qty) <> 0
    returning item_id, qty
  loop
    deltas := app.merge_delta(deltas, posted.item_id, posted.qty);
  end loop;
  perform app.note_deltas(deltas);
end;
$function$;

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
  if request.proposed->>'kind' = 'revise' then
    -- A cashier's revision under the same number, if the bill is still at
    -- the revision they saw.
    result := app.revise_bill(
      request.bill_id,
      (request.proposed->>'expected_revision')::integer,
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
      request.reason,
      request.id
    );
  elsif request.proposed is not null then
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

