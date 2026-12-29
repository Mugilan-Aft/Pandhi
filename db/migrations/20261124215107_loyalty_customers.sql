-- Customers, a points ledger, and membership discounts.
-- Points, visit totals, and tier discounts are computed only in these functions.
-- A loyalty balance is the sum of the ledger. Settlement writes earn and redeem once per bill.

alter table public.customers
add column birthday date,
add column anniversary date,
add column service_messages boolean not null default false,
add column service_consent_at timestamptz,
add column service_consent_method text,
add column marketing boolean not null default false,
add column marketing_consent_at timestamptz,
add column marketing_consent_method text,
add column notes text,
add column visit_count integer not null default 0,
add column lifetime_spend_paise bigint not null default 0,
add column last_visit_on date,
add column phone_verified_until timestamptz,
add column deleted_at timestamptz,
add constraint customers_visits_chk check (
  visit_count >= 0 and lifetime_spend_paise >= 0
),
add constraint customers_service_consent_chk check (
  (
    service_messages = false
    and service_consent_at is null
    and service_consent_method is null
  )
  or (
    service_messages = true
    and service_consent_at is not null
    and service_consent_method in ('staff_register', 'customer_link', 'import', 'paper')
  )
),
add constraint customers_marketing_consent_chk check (
  (
    marketing = false
    and marketing_consent_at is null
    and marketing_consent_method is null
  )
  or (
    marketing = true
    and marketing_consent_at is not null
    and marketing_consent_method in ('staff_register', 'customer_link', 'import', 'paper')
  )
);

create type public.loyalty_entry_kind as enum ('earn', 'redeem', 'expire', 'adjust');

create type public.membership_source as enum ('manual', 'spend');

create table public.loyalty_programs (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  earn_spend_paise bigint not null default 100,
  redeem_value_paise bigint not null default 100,
  expiry_days integer,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint loyalty_programs_restaurant_unique unique (restaurant_id),
  constraint loyalty_programs_earn_chk check (earn_spend_paise > 0),
  constraint loyalty_programs_redeem_chk check (redeem_value_paise > 0),
  constraint loyalty_programs_expiry_chk check (
    expiry_days is null or expiry_days between 1 and 3650
  )
);

create index loyalty_programs_restaurant_id_idx
  on public.loyalty_programs (restaurant_id);

create trigger loyalty_programs_touch
before update on public.loyalty_programs
for each row execute function app.touch_updated_at();

create table public.loyalty_ledger (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  customer_id uuid not null references public.customers (id),
  bill_id uuid references public.bills (id),
  source_entry_id uuid references public.loyalty_ledger (id),
  kind public.loyalty_entry_kind not null,
  points integer not null,
  expires_on date,
  reason text,
  actor_id uuid references auth.users (id),
  business_date date not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint loyalty_ledger_points_chk check (
    (kind = 'earn' and points > 0)
    or (kind = 'redeem' and points < 0)
    or (kind = 'expire' and points <= 0)
    or (kind = 'adjust' and points <> 0)
  )
);

create index loyalty_ledger_restaurant_id_idx on public.loyalty_ledger (restaurant_id);
create index loyalty_ledger_customer_id_idx on public.loyalty_ledger (customer_id);

create unique index loyalty_ledger_bill_kind_unique
  on public.loyalty_ledger (bill_id, kind)
  where bill_id is not null and kind in ('earn', 'redeem');

create unique index loyalty_ledger_expire_unique
  on public.loyalty_ledger (source_entry_id)
  where kind = 'expire' and source_entry_id is not null;

create unique index loyalty_ledger_reversal_unique
  on public.loyalty_ledger (source_entry_id)
  where kind = 'adjust' and source_entry_id is not null;

create trigger loyalty_ledger_touch
before update on public.loyalty_ledger
for each row execute function app.touch_updated_at();

create table public.customer_visits (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  customer_id uuid not null references public.customers (id),
  bill_id uuid not null references public.bills (id),
  spend_paise bigint not null,
  business_date date not null,
  reversed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customer_visits_bill_unique unique (bill_id),
  constraint customer_visits_spend_chk check (spend_paise >= 0)
);

create index customer_visits_restaurant_id_idx on public.customer_visits (restaurant_id);
create index customer_visits_customer_id_idx on public.customer_visits (customer_id);

create trigger customer_visits_touch
before update on public.customer_visits
for each row execute function app.touch_updated_at();

create table public.membership_tiers (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  name text not null,
  rank integer not null,
  discount_rule_id uuid references public.discount_rules (id),
  min_lifetime_spend_paise bigint,
  perks text,
  validity_days integer,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint membership_tiers_name_unique unique (restaurant_id, name),
  constraint membership_tiers_rank_unique unique (restaurant_id, rank),
  constraint membership_tiers_rank_chk check (rank between 1 and 100),
  constraint membership_tiers_spend_chk check (
    min_lifetime_spend_paise is null or min_lifetime_spend_paise >= 0
  ),
  constraint membership_tiers_validity_chk check (
    validity_days is null or validity_days between 1 and 3650
  )
);

create index membership_tiers_restaurant_id_idx
  on public.membership_tiers (restaurant_id);

create trigger membership_tiers_touch
before update on public.membership_tiers
for each row execute function app.touch_updated_at();

create table public.customer_memberships (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  customer_id uuid not null references public.customers (id),
  tier_id uuid not null references public.membership_tiers (id),
  source public.membership_source not null,
  valid_from date not null,
  valid_until date,
  enrolled_by uuid references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customer_memberships_dates_chk check (
    valid_until is null or valid_until >= valid_from
  )
);

create index customer_memberships_restaurant_id_idx
  on public.customer_memberships (restaurant_id);
create index customer_memberships_customer_id_idx
  on public.customer_memberships (customer_id);

create trigger customer_memberships_touch
before update on public.customer_memberships
for each row execute function app.touch_updated_at();

create table app.phone_challenges (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id),
  customer_id uuid not null references public.customers (id),
  phone text not null,
  code_hash text,
  expires_at timestamptz not null,
  issued_at timestamptz,
  consumed_at timestamptz,
  attempts integer not null default 0,
  created_at timestamptz not null default now(),
  constraint phone_challenges_attempts_chk check (attempts between 0 and 5)
);

create index phone_challenges_customer_idx
  on app.phone_challenges (customer_id, created_at desc);

alter table app.phone_challenges enable row level security;
alter table app.phone_challenges force row level security;
revoke all on table app.phone_challenges from anon, authenticated, public, service_role;

alter table public.loyalty_programs enable row level security;
alter table public.loyalty_ledger enable row level security;
alter table public.customer_visits enable row level security;
alter table public.membership_tiers enable row level security;
alter table public.customer_memberships enable row level security;

alter table public.loyalty_programs force row level security;
alter table public.loyalty_ledger force row level security;
alter table public.customer_visits force row level security;
alter table public.membership_tiers force row level security;
alter table public.customer_memberships force row level security;

create policy tenant_read on public.loyalty_programs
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

create policy tenant_read on public.loyalty_ledger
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

create policy tenant_read on public.customer_visits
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

create policy tenant_read on public.membership_tiers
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

create policy tenant_read on public.customer_memberships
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

grant select on table
  public.loyalty_programs,
  public.loyalty_ledger,
  public.customer_visits,
  public.membership_tiers,
  public.customer_memberships
to authenticated;

revoke all on table
  public.loyalty_programs,
  public.loyalty_ledger,
  public.customer_visits,
  public.membership_tiers,
  public.customer_memberships
from anon, public;

create or replace function app.restaurant_today(p_restaurant_id uuid)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select (pg_catalog.now() at time zone restaurant.timezone)::date
  from public.restaurants as restaurant
  where restaurant.id = p_restaurant_id;
$$;

create or replace function app.loyalty_balance(p_customer_id uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(entry.points), 0)::integer
  from public.loyalty_ledger as entry
  where entry.customer_id = p_customer_id;
$$;

create or replace function app.membership_discount_ids(
  p_restaurant_id uuid,
  p_customer_id uuid,
  p_discount_ids uuid[]
)
returns uuid[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  merged uuid[] := coalesce(p_discount_ids, '{}'::uuid[]);
  today date;
  chosen_rule uuid;
begin
  if p_customer_id is null then
    return merged;
  end if;
  if exists (
    select 1
    from public.customers as person
    where person.id = p_customer_id
      and person.deleted_at is not null
  ) then
    return merged;
  end if;
  today := app.restaurant_today(p_restaurant_id);
  select tier.discount_rule_id into chosen_rule
  from public.customer_memberships as membership
  join public.membership_tiers as tier on tier.id = membership.tier_id
  where membership.restaurant_id = p_restaurant_id
    and membership.customer_id = p_customer_id
    and membership.valid_from <= today
    and (membership.valid_until is null or membership.valid_until >= today)
    and tier.active
    and tier.discount_rule_id is not null
  order by tier.rank desc, membership.valid_from desc
  limit 1;
  if chosen_rule is null or chosen_rule = any (merged) then
    return merged;
  end if;
  return merged || chosen_rule;
end;
$$;

create or replace function app.customer_card(p_customer_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  saved public.customers%rowtype;
  point_total integer;
  tier_label text;
  value_paise bigint;
begin
  select * into saved
  from public.customers
  where id = p_customer_id;
  if saved.id is null then
    return null;
  end if;
  point_total := app.loyalty_balance(saved.id);
  select tier.name into tier_label
  from public.customer_memberships as membership
  join public.membership_tiers as tier on tier.id = membership.tier_id
  where membership.customer_id = saved.id
    and membership.valid_from <= app.restaurant_today(saved.restaurant_id)
    and (
      membership.valid_until is null
      or membership.valid_until >= app.restaurant_today(saved.restaurant_id)
    )
    and tier.active
  order by tier.rank desc, membership.valid_from desc
  limit 1;
  select point_total * program.redeem_value_paise into value_paise
  from public.loyalty_programs as program
  where program.restaurant_id = saved.restaurant_id
    and program.active;
  return jsonb_build_object(
    'id', saved.id,
    'name', saved.name,
    'phone', saved.phone,
    'birthday', saved.birthday,
    'anniversary', saved.anniversary,
    'serviceMessages', saved.service_messages,
    'serviceConsentAt', saved.service_consent_at,
    'serviceConsentMethod', saved.service_consent_method,
    'marketing', saved.marketing,
    'marketingConsentAt', saved.marketing_consent_at,
    'marketingConsentMethod', saved.marketing_consent_method,
    'notes', saved.notes,
    'visitCount', saved.visit_count,
    'lifetimeSpendPaise', saved.lifetime_spend_paise,
    'lastVisitOn', saved.last_visit_on,
    'points', point_total,
    'pointsValuePaise', coalesce(value_paise, 0),
    'tierName', tier_label,
    'phoneVerified',
      saved.phone_verified_until is not null
      and saved.phone_verified_until > pg_catalog.now(),
    'deleted', saved.deleted_at is not null
  );
end;
$$;

create or replace function app.expire_loyalty(p_customer_id uuid, p_today date)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved public.customers%rowtype;
  due_earn record;
  live_points integer;
  burn_points integer;
begin
  select * into saved
  from public.customers
  where id = p_customer_id
  for update;
  if saved.id is null or saved.deleted_at is not null then
    return;
  end if;
  live_points := app.loyalty_balance(saved.id);
  for due_earn in
    select entry.id, entry.points
    from public.loyalty_ledger as entry
    where entry.customer_id = saved.id
      and entry.kind = 'earn'
      and entry.expires_on is not null
      and entry.expires_on < p_today
      and not exists (
        select 1
        from public.loyalty_ledger as closed
        where closed.source_entry_id = entry.id
          and closed.kind = 'expire'
      )
    order by entry.expires_on, entry.created_at
  loop
    burn_points := least(due_earn.points, greatest(live_points, 0));
    begin
      insert into public.loyalty_ledger (
        restaurant_id, customer_id, source_entry_id, kind, points,
        reason, business_date
      )
      values (
        saved.restaurant_id,
        saved.id,
        due_earn.id,
        'expire',
        -burn_points,
        'Points expired',
        p_today
      );
      live_points := live_points - burn_points;
    exception
      when unique_violation then
        null;
    end;
  end loop;
end;
$$;

create or replace function app.enrol_by_spend(p_customer_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved public.customers%rowtype;
  chosen public.membership_tiers%rowtype;
  today date;
  current_rank integer;
begin
  select * into saved
  from public.customers
  where id = p_customer_id
  for update;
  if saved.id is null or saved.deleted_at is not null then
    return;
  end if;
  today := app.restaurant_today(saved.restaurant_id);
  select * into chosen
  from public.membership_tiers as tier
  where tier.restaurant_id = saved.restaurant_id
    and tier.active
    and tier.min_lifetime_spend_paise is not null
    and tier.min_lifetime_spend_paise <= saved.lifetime_spend_paise
  order by tier.rank desc
  limit 1;
  if chosen.id is null then
    return;
  end if;
  select tier.rank into current_rank
  from public.customer_memberships as membership
  join public.membership_tiers as tier on tier.id = membership.tier_id
  where membership.customer_id = saved.id
    and membership.valid_from <= today
    and (membership.valid_until is null or membership.valid_until >= today)
    and tier.active
  order by tier.rank desc
  limit 1;
  if current_rank is not null and current_rank >= chosen.rank then
    return;
  end if;
  insert into public.customer_memberships (
    restaurant_id, customer_id, tier_id, source, valid_from, valid_until, enrolled_by
  )
  values (
    saved.restaurant_id,
    saved.id,
    chosen.id,
    'spend',
    today,
    case
      when chosen.validity_days is null then null
      else today + chosen.validity_days
    end,
    (select auth.uid())
  );
end;
$$;

create or replace function app.apply_customer_settlement(p_bill_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved_bill public.bills%rowtype;
  saved_customer public.customers%rowtype;
  program public.loyalty_programs%rowtype;
  loyalty_paise bigint := 0;
  loyalty_rows integer := 0;
  net_paise bigint;
  earned_points integer;
  redeemed_points integer;
  inserted_visits integer;
  entry_expires date;
begin
  select * into saved_bill
  from public.bills
  where id = p_bill_id;
  if saved_bill.id is null or saved_bill.customer_id is null then
    if exists (
      select 1
      from public.payments as payment
      where payment.bill_id = p_bill_id
        and payment.method = 'loyalty'
        and payment.status = 'captured'
        and payment.amount_paise > 0
    ) then
      raise exception 'Attach a customer before redeeming points' using errcode = '23502';
    end if;
    return;
  end if;

  select * into saved_customer
  from public.customers
  where id = saved_bill.customer_id
  for update;
  if saved_customer.deleted_at is not null then
    raise exception 'This customer was deleted' using errcode = '42501';
  end if;

  insert into public.customer_visits (
    restaurant_id, customer_id, bill_id, spend_paise, business_date
  )
  values (
    saved_bill.restaurant_id,
    saved_customer.id,
    saved_bill.id,
    saved_bill.total_paise,
    saved_bill.business_date
  )
  on conflict (bill_id) do nothing;
  get diagnostics inserted_visits = row_count;
  if inserted_visits = 1 then
    update public.customers
    set
      visit_count = visit_count + 1,
      lifetime_spend_paise = lifetime_spend_paise + saved_bill.total_paise,
      last_visit_on = case
        when last_visit_on is null or saved_bill.business_date > last_visit_on
          then saved_bill.business_date
        else last_visit_on
      end
    where id = saved_customer.id;
    perform app.enrol_by_spend(saved_customer.id);
  end if;

  perform app.expire_loyalty(saved_customer.id, saved_bill.business_date);

  select
    coalesce(sum(payment.amount_paise), 0),
    count(*)
  into loyalty_paise, loyalty_rows
  from public.payments as payment
  where payment.bill_id = saved_bill.id
    and payment.method = 'loyalty'
    and payment.status = 'captured';
  if loyalty_rows > 1 then
    raise exception 'Redeem points once per bill' using errcode = '23514';
  end if;

  select * into program
  from public.loyalty_programs
  where restaurant_id = saved_bill.restaurant_id
    and active;

  if loyalty_paise > 0 then
    if saved_customer.phone_verified_until is null
      or saved_customer.phone_verified_until <= pg_catalog.now()
    then
      raise exception 'Verify the phone before redeeming points' using errcode = '42501';
    end if;
    if program.id is null then
      raise exception 'Loyalty is not configured' using errcode = '23514';
    end if;
    if loyalty_paise % program.redeem_value_paise <> 0 then
      raise exception 'Points do not match that amount' using errcode = '23514';
    end if;
    if loyalty_paise / program.redeem_value_paise > 100000000 then
      raise exception 'That redemption is too large' using errcode = '23514';
    end if;
    redeemed_points := (loyalty_paise / program.redeem_value_paise)::integer;
    if app.loyalty_balance(saved_customer.id) < redeemed_points then
      raise exception 'Not enough points' using errcode = '23514';
    end if;
    if not exists (
      select 1
      from public.loyalty_ledger as entry
      where entry.bill_id = saved_bill.id
        and entry.kind = 'redeem'
    ) then
      begin
        insert into public.loyalty_ledger (
          restaurant_id, customer_id, bill_id, kind, points, reason, actor_id, business_date
        )
        values (
          saved_bill.restaurant_id,
          saved_customer.id,
          saved_bill.id,
          'redeem',
          -redeemed_points,
          'Redeemed on a bill',
          coalesce((select auth.uid()), saved_bill.settled_by, saved_bill.created_by),
          saved_bill.business_date
        );
      exception
        when unique_violation then
          null;
      end;
    end if;
  end if;

  if program.id is not null and saved_bill.total_paise >= loyalty_paise then
    net_paise := saved_bill.total_paise - loyalty_paise;
    if net_paise / program.earn_spend_paise > 100000000 then
      raise exception 'That bill earns too many points' using errcode = '23514';
    end if;
    earned_points := (net_paise / program.earn_spend_paise)::integer;
    if earned_points > 0 and not exists (
      select 1
      from public.loyalty_ledger as entry
      where entry.bill_id = saved_bill.id
        and entry.kind = 'earn'
    ) then
      entry_expires := case
        when program.expiry_days is null then null
        else saved_bill.business_date + program.expiry_days
      end;
      begin
        insert into public.loyalty_ledger (
          restaurant_id, customer_id, bill_id, kind, points, expires_on,
          reason, actor_id, business_date
        )
        values (
          saved_bill.restaurant_id,
          saved_customer.id,
          saved_bill.id,
          'earn',
          earned_points,
          entry_expires,
          'Earned on a bill',
          coalesce((select auth.uid()), saved_bill.settled_by, saved_bill.created_by),
          saved_bill.business_date
        );
      exception
        when unique_violation then
          null;
      end;
    end if;
  end if;
end;
$$;

create or replace function app.reverse_customer_settlement(p_bill_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved_bill public.bills%rowtype;
  visit public.customer_visits%rowtype;
  entry public.loyalty_ledger%rowtype;
  today date;
begin
  select * into saved_bill from public.bills where id = p_bill_id;
  if saved_bill.id is null or saved_bill.customer_id is null then
    return;
  end if;
  perform 1
  from public.customers
  where id = saved_bill.customer_id
  for update;

  update public.customer_visits
  set reversed_at = pg_catalog.now()
  where bill_id = saved_bill.id
    and reversed_at is null
  returning * into visit;
  if visit.id is not null then
    update public.customers
    set
      visit_count = greatest(visit_count - 1, 0),
      lifetime_spend_paise = greatest(lifetime_spend_paise - visit.spend_paise, 0),
      last_visit_on = (
        select max(kept.business_date)
        from public.customer_visits as kept
        where kept.customer_id = saved_bill.customer_id
          and kept.reversed_at is null
      )
    where id = saved_bill.customer_id;
  end if;

  today := saved_bill.business_date;
  for entry in
    select *
    from public.loyalty_ledger as original
    where original.bill_id = saved_bill.id
      and original.kind in ('earn', 'redeem')
      and not exists (
        select 1
        from public.loyalty_ledger as reversal
        where reversal.source_entry_id = original.id
          and reversal.kind = 'adjust'
      )
  loop
    begin
      insert into public.loyalty_ledger (
        restaurant_id, customer_id, bill_id, source_entry_id, kind, points,
        reason, actor_id, business_date
      )
      values (
        saved_bill.restaurant_id,
        saved_bill.customer_id,
        saved_bill.id,
        entry.id,
        'adjust',
        -entry.points,
        'Bill reversed',
        (select auth.uid()),
        today
      );
    exception
      when unique_violation then
        null;
    end;
  end loop;
end;
$$;

create or replace function app.reverse_loyalty_on_bill()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.status = 'void' and old.status is distinct from 'void' then
    perform app.reverse_customer_settlement(new.id);
  elsif tg_op = 'INSERT' and new.status = 'returned' and new.credits_bill_id is not null then
    perform app.reverse_customer_settlement(new.credits_bill_id);
  end if;
  return new;
end;
$$;

drop trigger if exists bills_reverse_loyalty on public.bills;
create trigger bills_reverse_loyalty
after insert or update of status on public.bills
for each row execute function app.reverse_loyalty_on_bill();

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
  perform app.apply_customer_settlement(bill.id);
  perform app.restore_bill_write(previous);
  return true;
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

create or replace function app.place_order(
  p_table_id uuid,
  p_order_type public.order_type,
  p_lines jsonb,
  p_customer_id uuid,
  p_terminal_id uuid,
  p_discount_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  composed jsonb;
  line jsonb;
  bill_id uuid;
  bill_no text;
  year_label text;
  zone text;
  previous text;
  opened_at timestamptz := pg_catalog.now();
  split_bills jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_order_type = 'dine_in' and p_table_id is null then
    raise exception 'A table is required for dine-in' using errcode = '23502';
  end if;
  if p_table_id is not null and not exists (
    select 1 from public.dining_tables
    where id = p_table_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Table was not found' using errcode = 'P0002';
  end if;
  if p_customer_id is not null and not exists (
    select 1 from public.customers
    where id = p_customer_id
      and restaurant_id = actor.restaurant_id
      and deleted_at is null
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  if p_terminal_id is not null and not exists (
    select 1 from public.terminals
    where id = p_terminal_id and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Terminal was not found' using errcode = 'P0002';
  end if;

  p_discount_ids := app.membership_discount_ids(
    actor.restaurant_id,
    p_customer_id,
    p_discount_ids
  );

  split_bills := app.place_counter_order(
    p_table_id, p_order_type, p_lines, p_customer_id, p_terminal_id, p_discount_ids
  );
  if split_bills is not null then
    return split_bills;
  end if;

  composed := app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines),
    p_discount_ids
  );
  select timezone into zone
  from public.restaurants
  where id = actor.restaurant_id;
  year_label := app.financial_year(opened_at, zone);
  bill_no := app.allocate_bill_no(actor.restaurant_id, p_terminal_id, opened_at);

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
    created_by
  )
  values (
    actor.restaurant_id,
    bill_no,
    year_label,
    p_order_type,
    p_table_id,
    p_customer_id,
    'open',
    (composed->>'subtotal_paise')::bigint,
    (composed->>'discount_paise')::bigint,
    composed->'tax_breakup',
    (composed->>'round_off_paise')::bigint,
    (composed->>'total_paise')::bigint,
    p_terminal_id,
    (opened_at at time zone zone)::date,
    coalesce(p_discount_ids, '{}'::uuid[]),
    actor.user_id
  )
  returning id into bill_id;

  for line in select value from jsonb_array_elements(composed->'lines')
  loop
    perform app.insert_composed_line(actor.restaurant_id, bill_id, line);
  end loop;

  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, before, after
  )
  values (
    actor.restaurant_id,
    bill_id,
    actor.user_id,
    'placed',
    null,
    jsonb_build_object(
      'status', 'open',
      'bill_no', bill_no,
      'total_paise', (composed->>'total_paise')::bigint
    )
  );
  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'id', bill_id,
    'bill_no', bill_no,
    'status', 'open',
    'subtotal_paise', (composed->>'subtotal_paise')::bigint,
    'discount_paise', (composed->>'discount_paise')::bigint,
    'tax_breakup', composed->'tax_breakup',
    'round_off_paise', (composed->>'round_off_paise')::bigint,
    'total_paise', (composed->>'total_paise')::bigint
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

drop function if exists app.preview_bill(jsonb, public.order_type, uuid[]);

create function app.preview_bill(
  p_lines jsonb,
  p_order_type public.order_type,
  p_discount_ids uuid[],
  p_customer_id uuid default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_customer_id is not null and not exists (
    select 1
    from public.customers
    where id = p_customer_id
      and restaurant_id = actor.restaurant_id
      and deleted_at is null
  ) then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  return app.compose_bill(
    actor.restaurant_id,
    actor.role,
    app.snapshot_lines(actor.restaurant_id, p_order_type, p_lines),
    app.membership_discount_ids(actor.restaurant_id, p_customer_id, p_discount_ids)
  ) || jsonb_build_object('order_type', p_order_type);
end;
$$;

create or replace function app.find_or_create_customer(p_phone text, p_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  digits text;
  existing public.customers%rowtype;
  created uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  digits := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  if digits !~ '^[0-9]{8,15}$' then
    raise exception 'Enter a phone number' using errcode = '22023';
  end if;
  select * into existing
  from public.customers
  where restaurant_id = actor.restaurant_id
    and phone = digits
    and deleted_at is null;
  if existing.id is not null then
    perform app.expire_loyalty(existing.id, app.restaurant_today(actor.restaurant_id));
    return app.customer_card(existing.id) || jsonb_build_object('created', false);
  end if;
  insert into public.customers (restaurant_id, name, phone)
  values (
    actor.restaurant_id,
    coalesce(nullif(left(btrim(coalesce(p_name, '')), 80), ''), 'Customer'),
    digits
  )
  returning id into created;
  return app.customer_card(created) || jsonb_build_object('created', true);
end;
$$;

create or replace function app.open_phone_challenge(p_customer_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  saved public.customers%rowtype;
  recent integer;
  challenge uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  select * into saved
  from public.customers
  where id = p_customer_id
    and restaurant_id = actor.restaurant_id
    and deleted_at is null;
  if saved.id is null or saved.phone is null then
    raise exception 'Customer was not found' using errcode = 'P0002';
  end if;
  select count(*) into recent
  from app.phone_challenges as challenge_row
  where challenge_row.customer_id = saved.id
    and challenge_row.created_at > pg_catalog.now() - interval '10 minutes';
  if recent >= 3 then
    raise exception 'Wait before sending another code' using errcode = '42501';
  end if;
  insert into app.phone_challenges (restaurant_id, customer_id, phone, expires_at)
  values (actor.restaurant_id, saved.id, saved.phone, pg_catalog.now() + interval '10 minutes')
  returning id into challenge;
  return jsonb_build_object(
    'challengeId', challenge,
    'phone', saved.phone
  );
end;
$$;

create or replace function app.issue_phone_code(p_challenge_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  challenge app.phone_challenges%rowtype;
  entry_code text;
begin
  select * into challenge
  from app.phone_challenges
  where id = p_challenge_id
  for update;
  if challenge.id is null then
    raise exception 'This code was not found' using errcode = 'P0002';
  end if;
  if challenge.issued_at is not null or challenge.consumed_at is not null then
    raise exception 'This code was already issued' using errcode = '42501';
  end if;
  if challenge.expires_at <= pg_catalog.now() then
    raise exception 'This code has expired' using errcode = '42501';
  end if;
  entry_code := pg_catalog.lpad(
    (pg_catalog.floor(pg_catalog.random() * 1000000))::integer::text,
    6,
    '0'
  );
  update app.phone_challenges
  set
    code_hash = extensions.crypt(entry_code, extensions.gen_salt('bf')),
    issued_at = pg_catalog.now()
  where id = challenge.id;
  return jsonb_build_object(
    'code', entry_code,
    'phone', challenge.phone,
    'restaurantId', challenge.restaurant_id
  );
end;
$$;

create or replace function app.confirm_phone_challenge(p_customer_id uuid, p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  challenge app.phone_challenges%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role
  );
  if p_code is null or p_code !~ '^[0-9]{6}$' then
    raise exception 'Enter the 6-digit code' using errcode = '22023';
  end if;
  select * into challenge
  from app.phone_challenges
  where customer_id = p_customer_id
    and restaurant_id = actor.restaurant_id
    and issued_at is not null
    and consumed_at is null
  order by created_at desc
  limit 1
  for update;
  if challenge.id is null or challenge.expires_at <= pg_catalog.now() then
    raise exception 'Send a new code' using errcode = '42501';
  end if;
  if challenge.attempts >= 5 then
    return jsonb_build_object('error', 'Too many attempts');
  end if;
  if challenge.code_hash is null
    or extensions.crypt(p_code, challenge.code_hash) is distinct from challenge.code_hash
  then
    update app.phone_challenges
    set attempts = attempts + 1
    where id = challenge.id;
    return jsonb_build_object('error', 'That code was not accepted');
  end if;
  update app.phone_challenges
  set consumed_at = pg_catalog.now()
  where id = challenge.id;
  update public.customers
  set phone_verified_until = pg_catalog.now() + interval '15 minutes'
  where id = p_customer_id
    and restaurant_id = actor.restaurant_id
    and deleted_at is null;
  perform app.expire_loyalty(p_customer_id, app.restaurant_today(actor.restaurant_id));
  return app.customer_card(p_customer_id);
end;
$$;

create or replace function app.customer_directory()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  person uuid;
  cards jsonb := '[]'::jsonb;
  program public.loyalty_programs%rowtype;
  today date;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  today := app.restaurant_today(actor.restaurant_id);
  for person in
    select customer.id
    from public.customers as customer
    where customer.restaurant_id = actor.restaurant_id
      and customer.deleted_at is null
    order by customer.name
    limit 200
  loop
    perform app.expire_loyalty(person, today);
    cards := cards || jsonb_build_array(app.customer_card(person));
  end loop;
  select * into program
  from public.loyalty_programs
  where restaurant_id = actor.restaurant_id;
  return jsonb_build_object(
    'program', case
      when program.id is null then null
      else jsonb_build_object(
        'earnSpendPaise', program.earn_spend_paise,
        'redeemValuePaise', program.redeem_value_paise,
        'expiryDays', program.expiry_days,
        'active', program.active
      )
    end,
    'tiers', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', tier.id,
        'name', tier.name,
        'rank', tier.rank,
        'percent', coalesce(rule.percent_bp, 0) / 100,
        'percentBp', coalesce(rule.percent_bp, 0),
        'capPaise', (
          select cap.max_paise
          from public.discount_role_caps as cap
          where cap.rule_id = tier.discount_rule_id
            and cap.role = 'cashier'
          limit 1
        ),
        'perks', tier.perks,
        'minLifetimeSpendPaise', tier.min_lifetime_spend_paise,
        'validityDays', tier.validity_days,
        'active', tier.active
      ) order by tier.rank)
      from public.membership_tiers as tier
      left join public.discount_rules as rule on rule.id = tier.discount_rule_id
      where tier.restaurant_id = actor.restaurant_id
    ), '[]'::jsonb),
    'customers', cards
  );
end;
$$;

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
