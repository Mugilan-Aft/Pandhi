-- One price per menu item.
--
-- Variants stay as the hidden storage row that bill lines, price lists,
-- channel prices and recipes already reference, so settled bills keep their
-- links. Each item keeps exactly one active variant. Extra variants become
-- items of their own; the old rows are deactivated, never deleted.

-- 1. Keep the first active variant of each item (sort order, then age).
--    Every other active variant becomes its own item, named after the
--    variant, with the same category, station, tax and photo, its price and
--    its per-order-type prices. The old variant is deactivated, so settled
--    bills keep pointing at it.
do $$
declare
  extra record;
  new_item uuid;
  new_variant uuid;
begin
  for extra in
    with ranked as (
      select
        variant.*,
        row_number() over (
          partition by variant.item_id
          order by variant.sort_order, variant.created_at, variant.id
        ) as position
      from public.menu_item_variants as variant
      where variant.active
    )
    select
      ranked.id as variant_id,
      ranked.name as variant_name,
      ranked.price_paise,
      item.*
    from ranked
    join public.menu_items as item on item.id = ranked.item_id
    where ranked.position > 1
  loop
    insert into public.menu_items (
      restaurant_id,
      category_id,
      station_id,
      name,
      diet,
      hsn_code,
      tax_rate_bp,
      tax_inclusive,
      image_path,
      active,
      available
    )
    values (
      extra.restaurant_id,
      extra.category_id,
      extra.station_id,
      extra.variant_name,
      extra.diet,
      extra.hsn_code,
      extra.tax_rate_bp,
      extra.tax_inclusive,
      extra.image_path,
      extra.active,
      extra.available
    )
    returning id into new_item;

    update public.menu_item_variants
    set active = false
    where id = extra.variant_id;

    insert into public.menu_item_variants (
      restaurant_id, item_id, name, price_paise
    )
    values (extra.restaurant_id, new_item, 'Regular', extra.price_paise)
    returning id into new_variant;

    insert into public.price_list_items (
      restaurant_id, price_list_id, variant_id, price_paise
    )
    select restaurant_id, price_list_id, new_variant, price_paise
    from public.price_list_items
    where variant_id = extra.variant_id;

    raise notice 'Variant "%" of "%" is now its own item at % paise.',
      extra.variant_name, extra.name, extra.price_paise;
  end loop;
end;
$$;

-- 2. An item can hold only one active variant from now on.
create unique index menu_item_variants_one_active_idx
  on public.menu_item_variants (item_id)
  where active;

-- 3. The variant that carries an item's price.
create or replace function app.item_default_variant(p_item_id uuid)
returns uuid
language sql
stable
security invoker
set search_path = ''
as $$
  select variant.id
  from public.menu_item_variants as variant
  where variant.item_id = p_item_id
    and variant.active
  order by variant.sort_order, variant.created_at, variant.id
  limit 1;
$$;

revoke all on function app.item_default_variant(uuid) from public;
grant execute on function app.item_default_variant(uuid)
  to authenticated, service_role;

-- 4. Saving a price without a variant id updates the item's single active
--    variant instead of adding a second one. A new item gets "Regular".
create or replace function app.save_variant(
  p_id uuid,
  p_item_id uuid,
  p_name text,
  p_price_paise bigint,
  p_sku text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  restaurant uuid := app.assert_menu_editor();
  target uuid := p_id;
  saved uuid;
begin
  if p_item_id is null then
    raise exception 'Variant needs an item' using errcode = '23502';
  end if;
  if p_price_paise is null or p_price_paise < 0 then
    raise exception 'Variant price must be zero or more' using errcode = '23514';
  end if;

  if target is null then
    select variant.id
    into target
    from public.menu_item_variants as variant
    where variant.item_id = p_item_id
      and variant.restaurant_id = restaurant
      and variant.active
    for update;
  end if;

  if target is null then
    insert into public.menu_item_variants (
      restaurant_id, item_id, name, price_paise, sku
    )
    values (
      restaurant,
      p_item_id,
      'Regular',
      p_price_paise,
      nullif(btrim(p_sku), '')
    )
    returning id into saved;
  else
    update public.menu_item_variants
    set
      price_paise = p_price_paise,
      sku = nullif(btrim(p_sku), '')
    where id = target
      and item_id = p_item_id
      and restaurant_id = restaurant
    returning id into saved;
  end if;

  if saved is null then
    raise exception 'Variant was not saved' using errcode = '42501';
  end if;
  return saved;
end;
$$;

notify pgrst, 'reload schema';
