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
  from public, anon, authenticated;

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
  from public, anon;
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

revoke all on function app.revised_bills_report(date, date) from public, anon;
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

revoke all on function app.kitchen_has(uuid) from public, anon, authenticated;

drop function app.settle_bill(uuid, jsonb, text, text);