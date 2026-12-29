create or replace function app.save_customer_profile(
  p_customer_id uuid,
  p_name text,
  p_phone text,
  p_birthday text,
  p_anniversary text,
  p_service_messages boolean,
  p_service_method text,
  p_marketing boolean,
  p_marketing_method text,
  p_notes text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.customers%rowtype;
  digits text;
  clean_name text;
  born date;
  marked date;
  service_at timestamptz;
  service_how text;
  marketing_at timestamptz;
  marketing_how text;
  clean_notes text;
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
  clean_name := nullif(left(btrim(coalesce(p_name, '')), 80), '');
  if clean_name is null then
    raise exception 'Enter a customer name' using errcode = '23514';
  end if;
  digits := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  if digits !~ '^[0-9]{8,15}$' then
    raise exception 'Enter a phone number' using errcode = '22023';
  end if;
  if nullif(btrim(coalesce(p_birthday, '')), '') is null then
    born := null;
  else
    begin
      born := btrim(p_birthday)::date;
    exception
      when others then
        raise exception 'Enter a birthday as YYYY-MM-DD' using errcode = '22007';
    end;
    if born > app.restaurant_today(actor.restaurant_id) then
      raise exception 'Birthday cannot be in the future' using errcode = '23514';
    end if;
  end if;
  if nullif(btrim(coalesce(p_anniversary, '')), '') is null then
    marked := null;
  else
    begin
      marked := btrim(p_anniversary)::date;
    exception
      when others then
        raise exception 'Enter an anniversary as YYYY-MM-DD' using errcode = '22007';
    end;
  end if;
  if coalesce(p_service_messages, false) then
    if saved.service_messages then
      service_at := saved.service_consent_at;
      service_how := saved.service_consent_method;
    else
      service_how := nullif(btrim(coalesce(p_service_method, '')), '');
      if service_how not in ('staff_register', 'customer_link', 'import', 'paper') then
        raise exception 'Say how service consent was given' using errcode = '23514';
      end if;
      service_at := pg_catalog.now();
    end if;
  else
    service_at := null;
    service_how := null;
  end if;
  if coalesce(p_marketing, false) then
    if saved.marketing then
      marketing_at := saved.marketing_consent_at;
      marketing_how := saved.marketing_consent_method;
    else
      marketing_how := nullif(btrim(coalesce(p_marketing_method, '')), '');
      if marketing_how not in ('staff_register', 'customer_link', 'import', 'paper') then
        raise exception 'Say how marketing consent was given' using errcode = '23514';
      end if;
      marketing_at := pg_catalog.now();
    end if;
  else
    marketing_at := null;
    marketing_how := null;
  end if;
  clean_notes := nullif(left(btrim(coalesce(p_notes, '')), 500), '');
  update public.customers
  set
    name = clean_name,
    phone = digits,
    birthday = born,
    anniversary = marked,
    service_messages = coalesce(p_service_messages, false),
    service_consent_at = service_at,
    service_consent_method = service_how,
    marketing = coalesce(p_marketing, false),
    marketing_consent_at = marketing_at,
    marketing_consent_method = marketing_how,
    notes = clean_notes,
    phone_verified_until = case
      when phone is distinct from digits then null
      else phone_verified_until
    end
  where id = saved.id;
  return app.customer_card(saved.id);
end;
$$;

create or replace function app.save_loyalty_program(
  p_earn_spend_paise bigint,
  p_redeem_value_paise bigint,
  p_expiry_days integer,
  p_active boolean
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
  if p_earn_spend_paise is null or p_earn_spend_paise <= 0
    or p_redeem_value_paise is null or p_redeem_value_paise <= 0
  then
    raise exception 'Enter an earn rate and a redeem value' using errcode = '23514';
  end if;
  if p_expiry_days is not null and p_expiry_days not between 1 and 3650 then
    raise exception 'Expiry must be between 1 and 3650 days' using errcode = '23514';
  end if;
  insert into public.loyalty_programs (
    restaurant_id, earn_spend_paise, redeem_value_paise, expiry_days, active
  )
  values (
    actor.restaurant_id,
    p_earn_spend_paise,
    p_redeem_value_paise,
    p_expiry_days,
    coalesce(p_active, true)
  )
  on conflict (restaurant_id) do update
  set
    earn_spend_paise = excluded.earn_spend_paise,
    redeem_value_paise = excluded.redeem_value_paise,
    expiry_days = excluded.expiry_days,
    active = excluded.active;
  return app.customer_directory();
end;
$$;

create or replace function app.save_membership_tier(
  p_tier_id uuid,
  p_name text,
  p_rank integer,
  p_percent integer,
  p_cap_paise bigint,
  p_perks text,
  p_min_lifetime_spend_paise bigint,
  p_validity_days integer,
  p_active boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  clean_name text;
  clean_perks text;
  saved_tier public.membership_tiers%rowtype;
  saved_rule uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  clean_name := nullif(left(btrim(coalesce(p_name, '')), 40), '');
  clean_perks := nullif(left(btrim(coalesce(p_perks, '')), 200), '');
  if clean_name is null then
    raise exception 'Enter a tier name' using errcode = '23514';
  end if;
  if p_rank is null or p_rank not between 1 and 100 then
    raise exception 'Enter a rank from 1 to 100' using errcode = '23514';
  end if;
  if p_percent is null or p_percent not between 0 and 100 then
    raise exception 'Enter a discount percent from 0 to 100' using errcode = '23514';
  end if;
  if p_percent > 0 and (p_cap_paise is null or p_cap_paise < 0) then
    raise exception 'Enter a discount cap' using errcode = '23514';
  end if;
  if clean_perks is null and p_percent = 0 then
    raise exception 'Add a discount or a perk' using errcode = '23514';
  end if;
  if p_min_lifetime_spend_paise is not null and p_min_lifetime_spend_paise < 0 then
    raise exception 'Enter a spend threshold' using errcode = '23514';
  end if;
  if p_validity_days is not null and p_validity_days not between 1 and 3650 then
    raise exception 'Validity must be between 1 and 3650 days' using errcode = '23514';
  end if;
  if p_tier_id is not null then
    select * into saved_tier
    from public.membership_tiers
    where id = p_tier_id
      and restaurant_id = actor.restaurant_id;
    if saved_tier.id is null then
      raise exception 'Tier was not found' using errcode = 'P0002';
    end if;
    saved_rule := saved_tier.discount_rule_id;
  end if;
  if p_percent = 0 then
    if saved_rule is not null then
      update public.discount_rules
      set active = false
      where id = saved_rule
        and restaurant_id = actor.restaurant_id;
    end if;
    saved_rule := null;
  else
    if saved_rule is null then
      insert into public.discount_rules (
        restaurant_id, name, kind, percent_bp, scope, requires_manager_approval, active
      )
      values (
        actor.restaurant_id,
        left('Membership ' || clean_name, 80),
        'percent',
        p_percent * 100,
        'bill',
        false,
        true
      )
      returning id into saved_rule;
    else
      update public.discount_rules
      set
        name = left('Membership ' || clean_name, 80),
        kind = 'percent',
        percent_bp = p_percent * 100,
        flat_paise = null,
        scope = 'bill',
        requires_manager_approval = false,
        active = true
      where id = saved_rule
        and restaurant_id = actor.restaurant_id;
    end if;
    delete from public.discount_role_caps
    where rule_id = saved_rule
      and restaurant_id = actor.restaurant_id;
    insert into public.discount_role_caps (restaurant_id, rule_id, role, max_paise)
    select actor.restaurant_id, saved_rule, billing_role.role, p_cap_paise
    from (
      values
        ('owner'::public.staff_role),
        ('manager'::public.staff_role),
        ('cashier'::public.staff_role),
        ('captain'::public.staff_role)
    ) as billing_role (role);
  end if;
  if saved_tier.id is null then
    insert into public.membership_tiers (
      restaurant_id, name, rank, discount_rule_id, min_lifetime_spend_paise,
      perks, validity_days, active
    )
    values (
      actor.restaurant_id,
      clean_name,
      p_rank,
      saved_rule,
      p_min_lifetime_spend_paise,
      clean_perks,
      p_validity_days,
      coalesce(p_active, true)
    );
  else
    update public.membership_tiers
    set
      name = clean_name,
      rank = p_rank,
      discount_rule_id = saved_rule,
      min_lifetime_spend_paise = p_min_lifetime_spend_paise,
      perks = clean_perks,
      validity_days = p_validity_days,
      active = coalesce(p_active, true)
    where id = saved_tier.id;
  end if;
  return app.customer_directory();
end;
$$;

create or replace function app.enrol_customer(
  p_customer_id uuid,
  p_tier_id uuid,
  p_valid_from date,
  p_valid_until date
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
  if p_valid_from is null then
    raise exception 'Enter the day membership starts' using errcode = '23514';
  end if;
  if p_valid_until is not null and p_valid_until < p_valid_from then
    raise exception 'Membership must end on or after it starts' using errcode = '23514';
  end if;
  if not exists (
    select 1 from public.customers
    where id = p_customer_id
      and restaurant_id = actor.restaurant_id
      and deleted_at is null
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if not exists (
    select 1 from public.membership_tiers
    where id = p_tier_id
      and restaurant_id = actor.restaurant_id
      and active
  ) then
    raise exception 'Tier was not found' using errcode = 'P0002';
  end if;
  insert into public.customer_memberships (
    restaurant_id, customer_id, tier_id, source, valid_from, valid_until, enrolled_by
  )
  values (
    actor.restaurant_id,
    p_customer_id,
    p_tier_id,
    'manual',
    p_valid_from,
    p_valid_until,
    actor.user_id
  );
  return app.customer_card(p_customer_id);
end;
$$;

create or replace function app.adjust_loyalty_points(
  p_customer_id uuid,
  p_points integer,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  clean_reason text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  clean_reason := nullif(left(btrim(coalesce(p_reason, '')), 200), '');
  if clean_reason is null then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  if p_points is null or p_points = 0 then
    raise exception 'Enter a points adjustment other than zero' using errcode = '23514';
  end if;
  if not exists (
    select 1 from public.customers
    where id = p_customer_id
      and restaurant_id = actor.restaurant_id
      and deleted_at is null
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  perform app.expire_loyalty(p_customer_id, app.restaurant_today(actor.restaurant_id));
  if p_points < 0 and app.loyalty_balance(p_customer_id) + p_points < 0 then
    raise exception 'Not enough points' using errcode = '23514';
  end if;
  insert into public.loyalty_ledger (
    restaurant_id, customer_id, kind, points, reason, actor_id, business_date
  )
  values (
    actor.restaurant_id,
    p_customer_id,
    'adjust',
    p_points,
    clean_reason,
    actor.user_id,
    app.restaurant_today(actor.restaurant_id)
  );
  return app.customer_card(p_customer_id);
end;
$$;

create or replace function app.export_customer(p_customer_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.customers%rowtype;
begin
  actor := app.billing_actor('owner'::public.staff_role);
  select * into saved
  from public.customers
  where id = p_customer_id
    and restaurant_id = actor.restaurant_id;
  if saved.id is null then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  perform app.expire_loyalty(saved.id, app.restaurant_today(actor.restaurant_id));
  return jsonb_build_object(
    'profile', app.customer_card(saved.id),
    'memberships', coalesce((
      select jsonb_agg(jsonb_build_object(
        'tier', tier.name,
        'source', membership.source,
        'validFrom', membership.valid_from,
        'validUntil', membership.valid_until
      ) order by membership.valid_from)
      from public.customer_memberships as membership
      join public.membership_tiers as tier on tier.id = membership.tier_id
      where membership.customer_id = saved.id
    ), '[]'::jsonb),
    'visits', coalesce((
      select jsonb_agg(jsonb_build_object(
        'billId', visit.bill_id,
        'spendPaise', visit.spend_paise,
        'businessDate', visit.business_date,
        'reversed', visit.reversed_at is not null
      ) order by visit.business_date)
      from public.customer_visits as visit
      where visit.customer_id = saved.id
    ), '[]'::jsonb),
    'ledger', coalesce((
      select jsonb_agg(jsonb_build_object(
        'kind', entry.kind,
        'points', entry.points,
        'expiresOn', entry.expires_on,
        'reason', entry.reason,
        'businessDate', entry.business_date,
        'billId', entry.bill_id
      ) order by entry.created_at)
      from public.loyalty_ledger as entry
      where entry.customer_id = saved.id
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function app.delete_customer_data(p_customer_id uuid, p_phone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.customers%rowtype;
  digits text;
begin
  actor := app.billing_actor('owner'::public.staff_role);
  digits := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  select * into saved
  from public.customers
  where id = p_customer_id
    and restaurant_id = actor.restaurant_id
  for update;
  if saved.id is null then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if saved.deleted_at is not null then
    raise exception 'This customer was already deleted' using errcode = '42501';
  end if;
  if saved.phone is distinct from digits then
    raise exception 'Type the customer phone to confirm' using errcode = '42501';
  end if;
  delete from app.phone_challenges where customer_id = saved.id;
  update public.customers
  set
    name = 'Deleted customer',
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
    phone_verified_until = null,
    deleted_at = pg_catalog.now()
  where id = saved.id;
  return jsonb_build_object('id', saved.id, 'deleted', true);
end;
$$;

revoke all on function app.restaurant_today(uuid) from public, anon, authenticated, service_role;
revoke all on function app.loyalty_balance(uuid) from public, anon, authenticated, service_role;
revoke all on function app.membership_discount_ids(uuid, uuid, uuid[]) from public, anon, authenticated, service_role;
revoke all on function app.customer_card(uuid) from public, anon, authenticated, service_role;
revoke all on function app.expire_loyalty(uuid, date) from public, anon, authenticated, service_role;
revoke all on function app.enrol_by_spend(uuid) from public, anon, authenticated, service_role;
revoke all on function app.apply_customer_settlement(uuid) from public, anon, authenticated, service_role;
revoke all on function app.reverse_customer_settlement(uuid) from public, anon, authenticated, service_role;
revoke all on function app.reverse_loyalty_on_bill() from public, anon, authenticated, service_role;
revoke all on function app.issue_phone_code(uuid) from public, anon, authenticated;
grant execute on function app.issue_phone_code(uuid) to service_role;

revoke all on function app.preview_bill(jsonb, public.order_type, uuid[], uuid) from public, anon;
revoke all on function app.open_phone_challenge(uuid) from public, anon;
revoke all on function app.confirm_phone_challenge(uuid, text) from public, anon;
revoke all on function app.customer_directory() from public, anon;
revoke all on function app.save_customer_profile(uuid, text, text, text, text, boolean, text, boolean, text, text) from public, anon;
revoke all on function app.save_loyalty_program(bigint, bigint, integer, boolean) from public, anon;
revoke all on function app.save_membership_tier(uuid, text, integer, integer, bigint, text, bigint, integer, boolean) from public, anon;
revoke all on function app.enrol_customer(uuid, uuid, date, date) from public, anon;
revoke all on function app.adjust_loyalty_points(uuid, integer, text) from public, anon;
revoke all on function app.export_customer(uuid) from public, anon;
revoke all on function app.delete_customer_data(uuid, text) from public, anon;

grant execute on function app.preview_bill(jsonb, public.order_type, uuid[], uuid) to authenticated, service_role;
grant execute on function app.open_phone_challenge(uuid) to authenticated, service_role;
grant execute on function app.confirm_phone_challenge(uuid, text) to authenticated, service_role;
grant execute on function app.customer_directory() to authenticated, service_role;
grant execute on function app.save_customer_profile(uuid, text, text, text, text, boolean, text, boolean, text, text) to authenticated, service_role;
grant execute on function app.save_loyalty_program(bigint, bigint, integer, boolean) to authenticated, service_role;
grant execute on function app.save_membership_tier(uuid, text, integer, integer, bigint, text, bigint, integer, boolean) to authenticated, service_role;
grant execute on function app.enrol_customer(uuid, uuid, date, date) to authenticated, service_role;
grant execute on function app.adjust_loyalty_points(uuid, integer, text) to authenticated, service_role;
grant execute on function app.export_customer(uuid) to authenticated, service_role;
grant execute on function app.delete_customer_data(uuid, text) to authenticated, service_role;

insert into public.discount_rules (
  id, restaurant_id, name, kind, percent_bp, scope, requires_manager_approval, active
)
select
  seed.id,
  seed.restaurant_id,
  seed.name,
  seed.kind,
  seed.percent_bp,
  seed.scope,
  seed.requires_manager_approval,
  seed.active
from (
  values
    ('11111111-1111-4111-8111-11111111aa10'::uuid, '11111111-1111-4111-8111-111111111111'::uuid, 'Membership Gold', 'percent'::public.discount_kind, 1000, 'bill'::public.discount_scope, false, true),
    ('22222222-2222-4222-8222-22222222bb10'::uuid, '22222222-2222-4222-8222-222222222222'::uuid, 'Membership Gold', 'percent'::public.discount_kind, 1000, 'bill'::public.discount_scope, false, true),
    ('11111111-1111-4111-8111-11111111aa11'::uuid, '11111111-1111-4111-8111-111111111111'::uuid, 'Membership Silver', 'percent'::public.discount_kind, 500, 'bill'::public.discount_scope, false, true),
    ('22222222-2222-4222-8222-22222222bb11'::uuid, '22222222-2222-4222-8222-222222222222'::uuid, 'Membership Silver', 'percent'::public.discount_kind, 500, 'bill'::public.discount_scope, false, true)
) as seed (id, restaurant_id, name, kind, percent_bp, scope, requires_manager_approval, active)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
on conflict (id) do nothing;

insert into public.discount_role_caps (restaurant_id, rule_id, role, max_paise)
select rule.restaurant_id, rule.id, billing_role.role, 5000
from public.discount_rules as rule
cross join (
  values
    ('owner'::public.staff_role),
    ('manager'::public.staff_role),
    ('cashier'::public.staff_role),
    ('captain'::public.staff_role)
) as billing_role (role)
where rule.id in (
  '11111111-1111-4111-8111-11111111aa10',
  '22222222-2222-4222-8222-22222222bb10'
)
on conflict (rule_id, role) do nothing;

insert into public.discount_role_caps (restaurant_id, rule_id, role, max_paise)
select rule.restaurant_id, rule.id, billing_role.role, 3000
from public.discount_rules as rule
cross join (
  values
    ('owner'::public.staff_role),
    ('manager'::public.staff_role),
    ('cashier'::public.staff_role),
    ('captain'::public.staff_role)
) as billing_role (role)
where rule.id in (
  '11111111-1111-4111-8111-11111111aa11',
  '22222222-2222-4222-8222-22222222bb11'
)
on conflict (rule_id, role) do nothing;

insert into public.loyalty_programs (
  id, restaurant_id, earn_spend_paise, redeem_value_paise, expiry_days, active
)
select
  seed.id,
  seed.restaurant_id,
  seed.earn_spend_paise,
  seed.redeem_value_paise,
  seed.expiry_days,
  seed.active
from (
  values
    ('11111111-1111-4111-8111-11111111c201'::uuid, '11111111-1111-4111-8111-111111111111'::uuid, 100, 100, 365, true),
    ('22222222-2222-4222-8222-22222222c201'::uuid, '22222222-2222-4222-8222-222222222222'::uuid, 100, 100, 365, true)
) as seed (id, restaurant_id, earn_spend_paise, redeem_value_paise, expiry_days, active)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
on conflict (id) do nothing;

insert into public.membership_tiers (
  id, restaurant_id, name, rank, discount_rule_id, min_lifetime_spend_paise, perks, validity_days, active
)
select
  seed.id,
  seed.restaurant_id,
  seed.name,
  seed.rank,
  seed.discount_rule_id,
  seed.min_lifetime_spend_paise,
  seed.perks,
  seed.validity_days,
  seed.active
from (
  values
    (
      '11111111-1111-4111-8111-11111111c101'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'Gold',
      10,
      '11111111-1111-4111-8111-11111111aa10'::uuid,
      null::bigint,
      'Birthday dessert',
      null::int,
      true
    ),
    (
      '22222222-2222-4222-8222-22222222c101'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'Gold',
      10,
      '22222222-2222-4222-8222-22222222bb10'::uuid,
      null::bigint,
      'Birthday dessert',
      null::int,
      true
    ),
    (
      '11111111-1111-4111-8111-11111111c102'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'Silver',
      5,
      '11111111-1111-4111-8111-11111111aa11'::uuid,
      100000::bigint,
      'Priority seating',
      365::int,
      true
    ),
    (
      '22222222-2222-4222-8222-22222222c102'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'Silver',
      5,
      '22222222-2222-4222-8222-22222222bb11'::uuid,
      100000::bigint,
      'Priority seating',
      365::int,
      true
    )
) as seed (id, restaurant_id, name, rank, discount_rule_id, min_lifetime_spend_paise, perks, validity_days, active)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
  and exists (
    select 1 from public.discount_rules as dr where dr.id = seed.discount_rule_id
  )
on conflict (id) do nothing;

insert into public.customer_memberships (
  id, restaurant_id, customer_id, tier_id, source, valid_from, valid_until, enrolled_by
)
select
  seed.id,
  seed.restaurant_id,
  seed.customer_id,
  seed.tier_id,
  seed.source,
  seed.valid_from,
  seed.valid_until,
  seed.enrolled_by
from (
  values
    (
      '11111111-1111-4111-8111-11111111c111'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111c001'::uuid,
      '11111111-1111-4111-8111-11111111c101'::uuid,
      'manual'::public.membership_source,
      date '2026-11-01',
      date '2027-11-01',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid
    ),
    (
      '22222222-2222-4222-8222-22222222c111'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222c001'::uuid,
      '22222222-2222-4222-8222-22222222c101'::uuid,
      'manual'::public.membership_source,
      date '2026-11-01',
      date '2027-11-01',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid
    )
) as seed (id, restaurant_id, customer_id, tier_id, source, valid_from, valid_until, enrolled_by)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
  and exists (
    select 1 from public.customers as c where c.id = seed.customer_id
  )
  and exists (
    select 1 from public.membership_tiers as t where t.id = seed.tier_id
  )
  and exists (
    select 1 from auth.users as u where u.id = seed.enrolled_by
  )
on conflict (id) do nothing;

insert into public.loyalty_ledger (
  id, restaurant_id, customer_id, kind, points, reason, business_date
)
select
  seed.id,
  seed.restaurant_id,
  seed.customer_id,
  seed.kind,
  seed.points,
  seed.reason,
  seed.business_date
from (
  values
    (
      '11111111-1111-4111-8111-11111111c301'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      '11111111-1111-4111-8111-11111111c001'::uuid,
      'adjust'::public.loyalty_entry_kind,
      1,
      'Opening points',
      date '2026-11-24'
    ),
    (
      '22222222-2222-4222-8222-22222222c301'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      '22222222-2222-4222-8222-22222222c001'::uuid,
      'adjust'::public.loyalty_entry_kind,
      1,
      'Opening points',
      date '2026-11-24'
    )
) as seed (id, restaurant_id, customer_id, kind, points, reason, business_date)
where exists (
  select 1 from public.restaurants as r where r.id = seed.restaurant_id
)
  and exists (
    select 1 from public.customers as c where c.id = seed.customer_id
  )
on conflict (id) do nothing;

with inserted as (
  insert into public.customer_visits (
    id, restaurant_id, customer_id, bill_id, spend_paise, business_date
  )
  select
    case bill.id
      when '11111111-1111-4111-8111-11111111d001' then '11111111-1111-4111-8111-11111111c401'::uuid
      else '22222222-2222-4222-8222-22222222c401'::uuid
    end,
    bill.restaurant_id,
    bill.customer_id,
    bill.id,
    bill.total_paise,
    bill.business_date
  from public.bills as bill
  where bill.id in (
    '11111111-1111-4111-8111-11111111d001',
    '22222222-2222-4222-8222-22222222d001'
  )
    and bill.customer_id is not null
  on conflict (bill_id) do nothing
  returning customer_id, spend_paise, business_date
)
update public.customers as person
set
  visit_count = person.visit_count + 1,
  lifetime_spend_paise = person.lifetime_spend_paise + inserted.spend_paise,
  last_visit_on = case
    when person.last_visit_on is null or inserted.business_date > person.last_visit_on
      then inserted.business_date
    else person.last_visit_on
  end
from inserted
where person.id = inserted.customer_id;

notify pgrst, 'reload schema';

-- >>> 20261124221053_loyalty_balance_read.sql
-- The balance is the sum of the ledger, including rows written earlier in the
-- same settlement. A stable function can keep the snapshot from before those rows.

create or replace function app.loyalty_balance(p_customer_id uuid)
returns integer
language sql
volatile
security definer
set search_path = ''
as $$
  select coalesce(sum(entry.points), 0)::integer
  from public.loyalty_ledger as entry
  where entry.customer_id = p_customer_id;
$$;

revoke all on function app.loyalty_balance(uuid) from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';

-- >>> 20261124221400_loyalty_redeem_detail.sql
-- Surface the figures behind a refused redemption, and do not ask for the
-- points again when this bill already redeemed them.

do $loyalty$
declare
  definition text;
begin
  definition := pg_catalog.replace(
    pg_catalog.pg_get_functiondef('app.apply_customer_settlement(uuid)'::regprocedure),
    E'\r',
    ''
  );
  definition := pg_catalog.replace(
    definition,
    'redeemed_points := (loyalty_paise / program.redeem_value_paise)::integer;' || E'\n' ||
    '    if app.loyalty_balance(saved_customer.id) < redeemed_points then' || E'\n' ||
    '      raise exception ''Not enough points'' using errcode = ''23514'';' || E'\n' ||
    '    end if;' || E'\n' ||
    '    if not exists (',
    'redeemed_points := (loyalty_paise / program.redeem_value_paise)::integer;' || E'\n' ||
    '    if not exists (' || E'\n' ||
    '      select 1' || E'\n' ||
    '      from public.loyalty_ledger as entry' || E'\n' ||
    '      where entry.bill_id = saved_bill.id' || E'\n' ||
    '        and entry.kind = ''redeem''' || E'\n' ||
    '    ) and app.loyalty_balance(saved_customer.id) < redeemed_points then' || E'\n' ||
    '      raise exception ''Not enough points have % need % paise % value %'',' || E'\n' ||
    '        app.loyalty_balance(saved_customer.id), redeemed_points, loyalty_paise, program.redeem_value_paise' || E'\n' ||
    '        using errcode = ''23514'';' || E'\n' ||
    '    end if;' || E'\n' ||
    '    if not exists ('
  );
  if pg_catalog.strpos(definition, 'Not enough points have %') = 0 then
    raise exception 'settlement function was not updated';
  end if;
  execute definition;
end;
$loyalty$;

notify pgrst, 'reload schema';