create or replace function app.catalog_margins()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  result jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  select coalesce(jsonb_agg(jsonb_build_object(
    'variant_id', priced.variant_id,
    'item_id', priced.item_id,
    'price_paise', priced.price_paise,
    'cost_paise', priced.cost_paise,
    'margin_paise', case
      when priced.cost_paise is null then null
      else priced.price_paise - priced.cost_paise
    end
  )), '[]'::jsonb)
  into result
  from (
    select
      variant.id as variant_id,
      variant.item_id,
      variant.price_paise,
      (
        select case
          when not exists (
            select 1
            from public.recipes as recipe
            where recipe.restaurant_id = actor.restaurant_id
              and (
                recipe.variant_id = variant.id
                or (
                  recipe.menu_item_id = variant.item_id
                  and recipe.variant_id is null
                  and not exists (
                    select 1
                    from public.recipes as preferred
                    where preferred.restaurant_id = actor.restaurant_id
                      and preferred.variant_id = variant.id
                  )
                )
              )
          ) then null
          else coalesce(round(sum(
            -1 * part.qty * ingredient.avg_cost_paise / ingredient.conversion_factor
          ))::bigint, 0)
        end
        from app.recipe_parts(
          actor.restaurant_id,
          variant.item_id,
          variant.id,
          '[]'::jsonb,
          1
        ) as part
        join public.inventory_items as ingredient on ingredient.id = part.item_id
      ) as cost_paise
    from public.menu_item_variants as variant
    where variant.restaurant_id = actor.restaurant_id
  ) as priced;
  return result;
end;
$$;

create or replace function app.settle_if_covered(p_bill_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  bill public.bills%rowtype;
  captured bigint;
  waiting bigint;
  previous text;
begin
  select * into bill
  from public.bills
  where id = p_bill_id
  for update;
  if bill.id is null then
    raise exception 'Bill was not found' using errcode = 'P0002';
  end if;
  if bill.status = 'settled' then
    return true;
  end if;
  if bill.status <> 'open' then
    return false;
  end if;
  select
    coalesce(sum(amount_paise) filter (where status = 'captured'), 0),
    count(*) filter (where status = 'pending')
  into captured, waiting
  from public.payments
  where bill_id = bill.id;
  if waiting > 0 or captured <> bill.total_paise then
    return false;
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills
  set status = 'settled', settled_by = coalesce((select auth.uid()), bill.created_by)
  where id = bill.id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    bill.restaurant_id,
    bill.id,
    coalesce((select auth.uid()), bill.created_by),
    'settled',
    jsonb_build_object('status', 'open', 'total_paise', bill.total_paise),
    jsonb_build_object('status', 'settled', 'total_paise', bill.total_paise, 'paid_paise', captured)
  );
  perform app.post_bill_stock(bill.id);
  perform app.restore_bill_write(previous);
  return true;
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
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
  perform app.reverse_bill_stock(
    bill.id,
    case when p_action = 'return' then 'return' else 'void' end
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
    and coalesce(pg_catalog.current_setting('app.kot_write', true), '') <> 'on' then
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
  perform app.post_line_stock(new.id, 'kot');
  return new;
end;
$$;

create or replace function app.release_held_lines(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  held public.bill_lines%rowtype;
  station uuid;
  ticket uuid;
  next_no integer;
  previous text;
begin
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  for held in
    select * from public.bill_lines
    where customer_order_id = p_order_id
      and kitchen_hold
      and kind = 'item'
  loop
    select item.station_id into station
    from public.menu_items as item
    where item.id = held.menu_item_id
      and item.restaurant_id = held.restaurant_id;
    if station is null then
      continue;
    end if;
    select kot.id into ticket
    from public.kots as kot
    where kot.bill_id = held.bill_id
      and kot.station_id = station
      and exists (
        select 1 from public.kot_items as kot_item
        where kot_item.kot_id = kot.id and kot_item.status <> 'served'
      )
    order by kot.created_at desc
    limit 1;
    if ticket is null then
      select coalesce(pg_catalog.max(kot.kot_no), 0) + 1 into next_no
      from public.kots as kot
      where kot.restaurant_id = held.restaurant_id;
      insert into public.kots (restaurant_id, bill_id, station_id, kot_no)
      values (held.restaurant_id, held.bill_id, station, next_no)
      returning id into ticket;
    end if;
    insert into public.kot_items (
      restaurant_id, kot_id, bill_line_id, station_id, status
    )
    values (held.restaurant_id, ticket, held.id, station, 'new');
    perform app.post_line_stock(held.id, 'kot');
    update public.bill_lines set kitchen_hold = false where id = held.id;
  end loop;
  perform app.restore_bill_write(previous);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

revoke all on function app.parse_qty(text, text) from public, anon, authenticated, service_role;
revoke all on function app.qty_text(numeric) from public, anon, authenticated, service_role;
revoke all on function app.stock_gross(numeric, integer, integer) from public, anon, authenticated, service_role;
revoke all on function app.stock_on_hand(uuid) from public, anon, authenticated, service_role;
revoke all on function app.merge_delta(jsonb, uuid, numeric) from public, anon, authenticated, service_role;
revoke all on function app.note_low_stock(uuid, numeric) from public, anon, authenticated, service_role;
revoke all on function app.note_deltas(jsonb) from public, anon, authenticated, service_role;
revoke all on function app.recipe_parts(uuid, uuid, uuid, jsonb, integer) from public, anon, authenticated, service_role;
revoke all on function app.post_line_stock(uuid, text) from public, anon, authenticated, service_role;
revoke all on function app.post_bill_stock(uuid) from public, anon, authenticated, service_role;
revoke all on function app.reverse_bill_stock(uuid, text) from public, anon, authenticated, service_role;
revoke all on function app.item_cost_paise(uuid, numeric) from public, anon, authenticated, service_role;
revoke all on function app.lock_item(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function app.wastage_photo(text, uuid) from public, anon, authenticated, service_role;
revoke all on function app.post_wastage(public.inventory_items, numeric, text, text, text, uuid) from public, anon, authenticated, service_role;

revoke all on function app.receive_stock(uuid, text, bigint) from public, anon;
revoke all on function app.adjust_stock(uuid, text, text) from public, anon;
revoke all on function app.record_stock_count(uuid, text, text) from public, anon;
revoke all on function app.produce_batch(uuid, text) from public, anon;
revoke all on function app.record_wastage(uuid, text, text, text, text, text) from public, anon;
revoke all on function app.approve_wastage(uuid, text) from public, anon;
revoke all on function app.inventory_snapshot() from public, anon;
revoke all on function app.catalog_margins() from public, anon;

grant execute on function app.receive_stock(uuid, text, bigint) to authenticated;
grant execute on function app.adjust_stock(uuid, text, text) to authenticated;
grant execute on function app.record_stock_count(uuid, text, text) to authenticated;
grant execute on function app.produce_batch(uuid, text) to authenticated;
grant execute on function app.record_wastage(uuid, text, text, text, text, text) to authenticated;
grant execute on function app.approve_wastage(uuid, text) to authenticated;
grant execute on function app.inventory_snapshot() to authenticated;
grant execute on function app.catalog_margins() to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'wastage',
  'wastage',
  false,
  2097152,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

create policy wastage_photos_read on storage.objects
for select to authenticated
using (
  bucket_id = 'wastage'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'inventory'::public.staff_role
  ))
);

create policy wastage_photos_insert on storage.objects
for insert to authenticated
with check (
  bucket_id = 'wastage'
  and (storage.foldername(name))[1] = (select app.current_restaurant_id())::text
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'inventory'::public.staff_role
  ))
);

insert into public.inventory_items (
  id, restaurant_id, name, item_type, base_unit, purchase_unit,
  conversion_factor, avg_cost_paise, min_level
)
select
  seed.id,
  seed.restaurant_id,
  seed.name,
  seed.item_type,
  seed.base_unit,
  seed.purchase_unit,
  seed.conversion_factor,
  seed.avg_cost_paise,
  seed.min_level
from (
  values
    (
      '11111111-1111-4111-8111-11111111f301'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'House milk', 'raw', 'ml', 'litre', 1000::numeric, 8000::bigint, 0::numeric
    ),
    (
      '11111111-1111-4111-8111-11111111f302'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'House coffee', 'semi_finished', 'g', 'g', 1::numeric, 200::bigint, 0::numeric
    ),
    (
      '11111111-1111-4111-8111-11111111f303'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'House grounds', 'finished', 'g', 'g', 1::numeric, 0::bigint, 0::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f301'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'House milk', 'raw', 'ml', 'litre', 1000::numeric, 8000::bigint, 0::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f302'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'House coffee', 'semi_finished', 'g', 'g', 1::numeric, 200::bigint, 0::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f303'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'House grounds', 'finished', 'g', 'g', 1::numeric, 0::bigint, 0::numeric
    )
) as seed (
  id, restaurant_id, name, item_type, base_unit, purchase_unit,
  conversion_factor, avg_cost_paise, min_level
)
where exists (
  select 1 from public.restaurants as restaurant
  where restaurant.id = seed.restaurant_id
)
on conflict (id) do nothing;

insert into public.recipes (id, restaurant_id, inventory_item_id)
select seed.id, seed.restaurant_id, seed.item_id
from (
  values
    (
      '11111111-1111-4111-8111-11111111f311'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f302'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f311'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f302'::uuid
    )
) as seed (id, restaurant_id, item_id)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.recipe_lines (id, restaurant_id, recipe_id, item_id, qty_base, wastage_bp)
select seed.id, seed.restaurant_id, seed.recipe_id, seed.item_id, seed.qty_base, 0
from (
  values
    (
      '11111111-1111-4111-8111-11111111f321'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f311'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      50::numeric
    ),
    (
      '22222222-2222-4222-8222-22222222f321'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f311'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      50::numeric
    )
) as seed (id, restaurant_id, recipe_id, item_id, qty_base)
where exists (
  select 1 from public.recipes as recipe where recipe.id = seed.recipe_id
)
on conflict (id) do nothing;

insert into public.recipe_outputs (id, restaurant_id, recipe_id, item_id, qty_base)
select seed.id, seed.restaurant_id, seed.recipe_id, seed.item_id, 1
from (
  values
    (
      '11111111-1111-4111-8111-11111111f331'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f311'::uuid,
      '11111111-1111-4111-8111-11111111f303'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f331'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f311'::uuid,
      '22222222-2222-4222-8222-22222222f303'::uuid
    )
) as seed (id, restaurant_id, recipe_id, item_id)
where exists (
  select 1 from public.recipes as recipe where recipe.id = seed.recipe_id
)
on conflict (id) do nothing;

insert into public.stock_movements (
  id, restaurant_id, item_id, movement_type, qty, reason, created_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, seed.movement_type, seed.qty, seed.reason, seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f341'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'purchase', 1000::numeric, 'Purchase',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '11111111-1111-4111-8111-11111111f342'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'wastage', -1::numeric, 'spoilage',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f341'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'purchase', 1000::numeric, 'Purchase',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f342'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'wastage', -1::numeric, 'spoilage',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, item_id, movement_type, qty, reason, created_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.stock_counts (
  id, restaurant_id, item_id, system_qty, counted_qty, variance_qty, note, created_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, 999, 999, 0, 'Opening count', seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f351'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f351'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, item_id, created_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.stock_wastage (
  id, restaurant_id, item_id, qty_base, reason, note, cost_paise, created_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, 1, 'spoilage', 'Opening wastage', 8, seed.created_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f361'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f361'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, item_id, created_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

insert into public.wastage_requests (
  id, restaurant_id, item_id, qty_base, reason, note, cost_paise, requested_by
)
select
  seed.id, seed.restaurant_id, seed.item_id, 2, 'expired', 'Opening request', 16, seed.requested_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111f371'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111f301'::uuid,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222f371'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222f301'::uuid,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2'::uuid
    )
) as seed (id, restaurant_id, item_id, requested_by)
where exists (
  select 1 from public.inventory_items as item where item.id = seed.item_id
)
on conflict (id) do nothing;

notify pgrst, 'reload schema';

-- >>> 20261124205928_purchasing.sql
-- Vendors, purchase orders, goods receipts, price history, and purchase returns.
-- Stock tables keep a nullable location_id for a later location feature.
-- Warehouse transfers are not implemented.

alter table public.stock_movements
  drop constraint stock_movements_type_chk;

alter table public.stock_movements
  add constraint stock_movements_type_chk check (
    movement_type in (
      'sale', 'void', 'return', 'purchase', 'purchase_return', 'adjustment', 'count',
      'wastage', 'production_consume', 'production_output', 'byproduct'
    )
  );

alter table public.stock_movements
  add column location_id uuid;

alter table public.stock_counts
  add column location_id uuid;

alter table public.stock_wastage
  add column location_id uuid;

alter table public.wastage_requests
  add column location_id uuid;

comment on column public.stock_movements.location_id is
  'Reserved for a future stock location. Warehouse transfers are not implemented.';

comment on column public.stock_counts.location_id is
  'Reserved for a future stock location. Warehouse transfers are not implemented.';

comment on column public.stock_wastage.location_id is
  'Reserved for a future stock location. Warehouse transfers are not implemented.';

comment on column public.wastage_requests.location_id is
  'Reserved for a future stock location. Warehouse transfers are not implemented.';

create table public.vendors (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null,
  gstin text,
  payment_terms_days integer not null default 0,
  notes text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint vendors_name_chk check (char_length(btrim(name)) between 1 and 120),
  constraint vendors_gstin_chk check (
    gstin is null or gstin ~ '^[0-9A-Z]{15}$'
  ),
  constraint vendors_terms_chk check (payment_terms_days between 0 and 365)
);

create index vendors_restaurant_id_idx on public.vendors (restaurant_id);

create trigger vendors_touch_updated_at
before update on public.vendors
for each row execute function app.touch_updated_at();

create table public.vendor_contacts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  vendor_id uuid not null references public.vendors (id),
  name text not null,
  phone text,
  email text,
  label text not null default 'orders',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint vendor_contacts_name_chk check (char_length(btrim(name)) between 1 and 120),
  constraint vendor_contacts_phone_chk check (
    phone is null or char_length(phone) between 1 and 20
  ),
  constraint vendor_contacts_label_chk check (label in ('orders', 'billing', 'accounts'))
);

create index vendor_contacts_restaurant_id_idx on public.vendor_contacts (restaurant_id);
create index vendor_contacts_vendor_id_idx on public.vendor_contacts (vendor_id);

create trigger vendor_contacts_touch_updated_at
before update on public.vendor_contacts
for each row execute function app.touch_updated_at();

create table public.purchase_orders (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  vendor_id uuid not null references public.vendors (id),
  po_no text not null,
  status text not null default 'draft',
  total_paise bigint not null default 0,
  notes text,
  ordered_at timestamptz,
  client_key text,
  created_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint purchase_orders_status_chk check (
    status in ('draft', 'sent', 'partially_received', 'closed')
  ),
  constraint purchase_orders_total_chk check (total_paise >= 0),
  constraint purchase_orders_restaurant_no_key unique (restaurant_id, po_no),
  constraint purchase_orders_client_key unique (restaurant_id, client_key)
);

create index purchase_orders_restaurant_id_idx on public.purchase_orders (restaurant_id);
create index purchase_orders_vendor_id_idx on public.purchase_orders (vendor_id);

create trigger purchase_orders_touch_updated_at
before update on public.purchase_orders
for each row execute function app.touch_updated_at();