-- Customer search (read-only), merge, and mistaken-customer deletion.

create or replace function app.search_customers(p_query text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  clean_query text;
  digits text;
  cards jsonb := '[]'::jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  clean_query := left(btrim(coalesce(p_query, '')), 80);
  digits := regexp_replace(clean_query, '\D', '', 'g');
  if clean_query = '' and digits = '' then
    return '[]'::jsonb;
  end if;

  select coalesce(jsonb_agg(card_row), '[]'::jsonb)
  into cards
  from (
    select app.customer_card(c.id) as card_row
    from public.customers as c
    where c.restaurant_id = actor.restaurant_id
      and c.deleted_at is null
      and (
        (
          length(digits) > 0
          and position(digits in coalesce(c.phone, '')) > 0
        )
        or (
          length(clean_query) > 0
          and position(lower(clean_query) in lower(c.name)) > 0
        )
      )
    order by
      case when length(digits) > 0 and c.phone = digits then 0 else 1 end,
      case
        when length(clean_query) > 0
          and position(lower(clean_query) in lower(c.name)) = 1
        then 0
        else 1
      end,
      c.visit_count desc,
      c.name asc,
      c.created_at desc
    limit 12
  ) as matches;

  return cards;
end;
$$;

create or replace function app.merge_customers(p_source_id uuid, p_target_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  source_row public.customers%rowtype;
  target_row public.customers%rowtype;
  first_id uuid;
  second_id uuid;
  total_visits integer;
  total_spend bigint;
  latest_visit date;
  preserved_phone text;
  preserved_notes text;
  today date;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_source_id is null or p_target_id is null or p_source_id = p_target_id then
    raise exception 'Choose two different customers to merge' using errcode = '22023';
  end if;

  -- Lock in deterministic order so concurrent merges cannot deadlock.
  first_id := least(p_source_id, p_target_id);
  second_id := greatest(p_source_id, p_target_id);
  perform 1 from public.customers where id = first_id and restaurant_id = actor.restaurant_id for update;
  perform 1 from public.customers where id = second_id and restaurant_id = actor.restaurant_id for update;

  select * into source_row
  from public.customers
  where id = p_source_id
    and restaurant_id = actor.restaurant_id
    and deleted_at is null;
  select * into target_row
  from public.customers
  where id = p_target_id
    and restaurant_id = actor.restaurant_id
    and deleted_at is null;

  if source_row.id is null or target_row.id is null then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;

  perform pg_catalog.set_config('app.bill_write', 'on', true);
  update public.bills
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;
  perform pg_catalog.set_config('app.bill_write', '', true);

  update public.loyalty_ledger
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  update public.customer_visits
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  update public.customer_memberships
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  update public.message_log
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  update app.held_orders
  set customer_id = target_row.id
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  delete from app.phone_challenges
  where restaurant_id = actor.restaurant_id
    and customer_id = source_row.id;

  preserved_phone := coalesce(target_row.phone, source_row.phone);
  preserved_notes := case
    when target_row.notes is not null and source_row.notes is not null
      then target_row.notes || E'\n' || source_row.notes
    else coalesce(target_row.notes, source_row.notes)
  end;

  -- Release source phone before updating target so unique(restaurant_id, phone) holds.
  update public.customers
  set
    name = 'Merged customer',
    phone = null,
    birthday = null,
    anniversary = null,
    service_messages = false,
    service_consent_at = null,
    service_consent_method = null,
    marketing = false,
    marketing_consent_at = null,
    marketing_consent_method = null,
    notes = null,
    visit_count = 0,
    lifetime_spend_paise = 0,
    last_visit_on = null,
    phone_verified_until = null,
    deleted_at = pg_catalog.now()
  where id = source_row.id;

  select
    count(*)::integer,
    coalesce(sum(spend_paise), 0),
    max(business_date)
  into total_visits, total_spend, latest_visit
  from public.customer_visits
  where restaurant_id = actor.restaurant_id
    and customer_id = target_row.id
    and reversed_at is null;

  update public.customers
  set
    phone = preserved_phone,
    birthday = coalesce(target_row.birthday, source_row.birthday),
    anniversary = coalesce(target_row.anniversary, source_row.anniversary),
    notes = preserved_notes,
    visit_count = coalesce(total_visits, 0),
    lifetime_spend_paise = coalesce(total_spend, 0),
    last_visit_on = latest_visit
  where id = target_row.id;

  today := app.restaurant_today(actor.restaurant_id);
  perform app.enrol_by_spend(target_row.id);
  perform app.expire_loyalty(target_row.id, today);
  return app.customer_card(target_row.id);
end;
$$;

create or replace function app.delete_customer(p_customer_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.customers%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  select * into saved
  from public.customers
  where id = p_customer_id
    and restaurant_id = actor.restaurant_id
    and deleted_at is null
  for update;
  if saved.id is null then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;

  if exists (
    select 1 from public.bills
    where restaurant_id = actor.restaurant_id and customer_id = saved.id
  )
    or exists (
      select 1 from public.loyalty_ledger
      where restaurant_id = actor.restaurant_id and customer_id = saved.id
    )
    or exists (
      select 1 from public.customer_visits
      where restaurant_id = actor.restaurant_id and customer_id = saved.id
    )
    or exists (
      select 1 from public.message_log
      where restaurant_id = actor.restaurant_id and customer_id = saved.id
    )
  then
    raise exception 'This customer has bills or loyalty history. Merge them into another customer instead.'
      using errcode = '42501';
  end if;

  delete from app.phone_challenges
  where restaurant_id = actor.restaurant_id
    and customer_id = saved.id;

  delete from public.customer_memberships
  where restaurant_id = actor.restaurant_id
    and customer_id = saved.id;

  update app.held_orders
  set customer_id = null
  where restaurant_id = actor.restaurant_id
    and customer_id = saved.id;

  delete from public.customers
  where id = saved.id
    and restaurant_id = actor.restaurant_id;

  return jsonb_build_object('id', saved.id, 'deleted', true);
end;
$$;

revoke all on function app.search_customers(text) from public, anon;
revoke all on function app.merge_customers(uuid, uuid) from public, anon;
revoke all on function app.delete_customer(uuid) from public, anon;

grant execute on function app.search_customers(text) to authenticated, service_role;
grant execute on function app.merge_customers(uuid, uuid) to authenticated, service_role;
grant execute on function app.delete_customer(uuid) to authenticated, service_role;

notify pgrst, 'reload schema';
