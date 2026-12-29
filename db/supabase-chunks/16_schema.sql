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