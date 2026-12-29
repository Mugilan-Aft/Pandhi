-- Round 3, prompt 4: manager-PIN gates become an approval policy.
--
-- restaurants.approval_policy holds one switch per action: discount,
-- bill_edit, bill_delete, refund, upi_without_utr, wastage. A missing key is
-- off, and every switch starts off: no approval is needed. When a switch is
-- on, the RPC for that action asks for a manager PIN again, as before.
-- Cashier sign-in PINs and clock-in PINs are untouched.
--
-- Accountability stays: each action records who, when, the amount and a
-- reason. UPI without a UTR is flagged "confirmed without UTR" and needs a
-- reason; a discount writes a 'discounted' bill event when the bill settles.
-- app.exception_summary reports the count and value per staff member.

-- 1. The policy -------------------------------------------------------------

create or replace function app.approval_policy_valid(p_policy jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select pg_catalog.jsonb_typeof(p_policy) = 'object'
    and not exists (
      select 1
      from pg_catalog.jsonb_each(p_policy) as entry
      where entry.key not in (
          'discount', 'bill_edit', 'bill_delete', 'refund', 'upi_without_utr', 'wastage'
        )
        or pg_catalog.jsonb_typeof(entry.value) <> 'boolean'
    );
$$;

alter table public.restaurants
  add column approval_policy jsonb not null default '{}'::jsonb;
alter table public.restaurants
  add constraint restaurants_approval_policy_chk
  check (app.approval_policy_valid(approval_policy));

comment on column public.restaurants.approval_policy is
  'Which actions need a manager PIN: discount, bill_edit, bill_delete, refund, upi_without_utr, wastage. Missing or false: no approval.';
comment on column public.restaurants.require_upi_confirmation is
  'Superseded by approval_policy.upi_without_utr; no longer read.';

create or replace function app.approval_required(p_restaurant_id uuid, p_action text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (
      select (restaurant.approval_policy ->> p_action)::boolean
      from public.restaurants as restaurant
      where restaurant.id = p_restaurant_id
    ),
    false
  );
$$;

-- Returns who approved: the caller when no approval is needed, otherwise the
-- manager whose PIN was given. Raises when a needed PIN is missing or wrong.
create or replace function app.require_approval(p_restaurant_id uuid, p_action text, p_pin text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  approver uuid;
begin
  if not app.approval_required(p_restaurant_id, p_action) then
    return (select auth.uid());
  end if;
  approver := app.manager_approver(p_pin);
  if approver is null then
    raise exception 'A manager PIN is required' using errcode = '42501';
  end if;
  return approver;
end;
$$;

create or replace function app.bill_action_policy(p_action text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_action
    when 'edit' then 'bill_edit'
    when 'void' then 'bill_delete'
    when 'return' then 'refund'
  end;
$$;

-- approval_policy_valid stays executable: the table's check constraint calls it.
revoke all on function app.approval_required(uuid, text) from public, authenticated;
revoke all on function app.require_approval(uuid, text, text) from public, authenticated;
revoke all on function app.bill_action_policy(text) from public, authenticated;

alter table public.settings_events drop constraint settings_events_action_check;
alter table public.settings_events add constraint settings_events_action_check
  check (action = any (array[
    'logo_changed'::text, 'logo_removed'::text, 'print_logo_changed'::text,
    'approval_policy_changed'::text
  ]));

create or replace function app.save_approval_policy(p_policy jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  before_policy jsonb;
  saved jsonb;
begin
  actor := app.billing_actor('owner'::public.staff_role);
  if p_policy is null or not app.approval_policy_valid(p_policy) then
    raise exception 'Choose on or off for each approval' using errcode = '23514';
  end if;
  select restaurant.approval_policy into before_policy
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id
  for update;
  update public.restaurants
  set approval_policy = p_policy
  where id = actor.restaurant_id
  returning approval_policy into saved;
  if before_policy is distinct from saved then
    insert into public.settings_events (restaurant_id, actor_id, action, before, after)
    values (actor.restaurant_id, actor.user_id, 'approval_policy_changed', before_policy, saved);
  end if;
  return saved;
end;
$$;

revoke all on function app.save_approval_policy(jsonb) from public;
grant execute on function app.save_approval_policy(jsonb) to authenticated;

-- The old UPI confirmation switch now reads and writes the policy.
create or replace function app.get_upi_confirmation_setting()
returns boolean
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
    'cashier'::public.staff_role
  );
  return app.approval_required(actor.restaurant_id, 'upi_without_utr');
end;
$$;

create or replace function app.save_upi_confirmation_setting(p_required boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  current_policy jsonb;
begin
  actor := app.billing_actor('owner'::public.staff_role);
  if p_required is null then
    raise exception 'Choose whether UPI confirmation is required'
      using errcode = '23514';
  end if;
  select restaurant.approval_policy into current_policy
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id;
  perform app.save_approval_policy(
    current_policy || jsonb_build_object('upi_without_utr', p_required)
  );
  return p_required;
end;
$$;


-- 2. Bill edit, delete and return ---------------------------------------------

-- Role check for bill controls. A cashier asks; an owner or manager acts.
-- A manager needs a PIN only when the action's policy is on. p_action null:
-- role check only (approve_bill_action checks the PIN in perform_bill_action).
create or replace function app.require_bill_authority(p_pin text, p_action text)
returns public.staff
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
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
  if actor.role = 'manager' and p_action is not null then
    perform app.require_approval(actor.restaurant_id, app.bill_action_policy(p_action), p_pin);
  end if;
  return actor;
end;
$$;
revoke all on function app.require_bill_authority(text, text) from public, authenticated;

CREATE OR REPLACE FUNCTION app.perform_bill_action(p_bill_id uuid, p_action text, p_reason_code text, p_reason text, p_pin text)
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
  actor := app.require_bill_authority(p_pin, p_action);
  if p_action = 'void' and actor.role = 'cashier' then
    raise exception 'Cashiers cannot delete bills' using errcode = '42501';
  end if;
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
$function$;

drop function app.require_bill_authority(text);


-- 3. Refunds -------------------------------------------------------------------
CREATE OR REPLACE FUNCTION app.record_refund(p_payment_id uuid, p_amount_paise bigint, p_reason text, p_reference text, p_manager_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  payment public.payments%rowtype;
  channel public.payment_channels%rowtype;
  reason text := btrim(coalesce(p_reason, ''));
  approver uuid;
  already bigint;
  previous text;
  refund_id uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if reason = '' then
    raise exception 'A reason is required' using errcode = '23514';
  end if;
  if p_amount_paise is null or p_amount_paise <= 0 then
    raise exception 'Refund amount must be a positive number of paise' using errcode = '23514';
  end if;
  select * into payment
  from public.payments
  where id = p_payment_id
    and restaurant_id = actor.restaurant_id
  for update;
  if payment.id is null or payment.status <> 'captured' then
    raise exception 'Payment was not found' using errcode = 'P0002';
  end if;
  if payment.channel_id is not null then
    select * into channel from public.payment_channels where id = payment.channel_id;
    if channel.type = 'razorpay' then
      raise exception 'Refund a Razorpay payment through Razorpay' using errcode = '42501';
    end if;
  end if;
  if payment.method in ('cash', 'upi') then
    approver := app.require_approval(actor.restaurant_id, 'refund', p_manager_pin);
  else
    approver := actor.user_id;
  end if;
  select coalesce(sum(amount_paise), 0) into already
  from public.payment_refunds
  where payment_id = payment.id;
  if already + p_amount_paise > payment.amount_paise then
    raise exception 'The refund is larger than the payment' using errcode = '23514';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.payment_refunds (
    restaurant_id, payment_id, amount_paise, reason, reference, approved_by, created_by
  )
  values (
    actor.restaurant_id,
    payment.id,
    p_amount_paise,
    reason,
    nullif(btrim(coalesce(p_reference, '')), ''),
    approver,
    actor.user_id
  )
  returning id into refund_id;
  insert into public.bill_events (
    restaurant_id, bill_id, actor_id, action, reason, after
  )
  values (
    actor.restaurant_id,
    payment.bill_id,
    actor.user_id,
    'refund_recorded',
    reason,
    jsonb_build_object(
      'payment_id', payment.id,
      'amount_paise', p_amount_paise,
      'reference', nullif(btrim(coalesce(p_reference, '')), '')
    )
  );
  perform app.restore_bill_write(previous);
  return jsonb_build_object('id', refund_id, 'amount_paise', p_amount_paise);
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;


-- 4. UPI without a UTR ----------------------------------------------------------

-- The guard flags a staff payment captured without a UTR and writes the bill
-- event with its reason (set by settle_bill / confirm_upi_payment in
-- app.no_utr_reason for this transaction).
create or replace function app.guard_upi_payment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  no_utr_reason text;
begin
  if new.method <> 'upi' then
    return new;
  end if;

  if new.channel_id is null
    and new.provider_order_id is null
    and new.provider_payment_id is null
    and new.source is distinct from 'webhook'
  then
    raise exception 'Choose a UPI channel' using errcode = '23514';
  end if;
  if new.provider_payment_id is not null then
    new.source := 'webhook';
  end if;

  if new.status = 'captured'
    and new.utr_last4 is null
    and new.confirmed_by is null
    and new.source is distinct from 'webhook'
  then
    raise exception 'Enter the last 4 digits of the UTR, or a manager PIN'
      using errcode = '23514';
  end if;

  if new.confirmed_without_utr
    and (tg_op = 'INSERT' or old.confirmed_without_utr is distinct from true)
  then
    if new.status <> 'captured'
      or new.utr_last4 is not null
      or new.confirmed_by is null
    then
      raise exception 'UPI confirmation without a UTR is not allowed'
        using errcode = '42501';
    end if;
    no_utr_reason := nullif(btrim(pg_catalog.current_setting('app.no_utr_reason', true)), '');
    if no_utr_reason is null then
      raise exception 'Choose why there is no UTR' using errcode = '23514';
    end if;
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, after, reason
    )
    values (
      new.restaurant_id,
      new.bill_id,
      coalesce((select auth.uid()), new.confirmed_by),
      'upi_confirmed_without_utr',
      jsonb_build_object(
        'payment_id', new.id,
        'amount_paise', new.amount_paise,
        'confirmed_without_utr', true,
        'confirmed_by', new.confirmed_by
      ),
      no_utr_reason
    );
  end if;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION app.settle_bill(p_bill_id uuid, p_payments jsonb)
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
  pin text;
  no_utr boolean;
  no_utr_reason text;
  reference text;
  approver uuid;
  next_status public.payment_status;
  confirmed uuid;
  chosen_channel uuid;
  previous text;
  settled boolean;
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

  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  for payment in select value from jsonb_array_elements(p_payments)
  loop
    method := payment->>'method';
    amount := (payment->>'amount_paise')::bigint;
    utr := nullif(payment->>'utr_last4', '');
    reference := nullif(payment->>'reference', '');
    pin := nullif(payment->>'manager_pin', '');
    approver := null;
    confirmed := null;
    no_utr := false;
    next_status := 'captured';
    chosen_channel := nullif(payment->>'channel_id', '')::uuid;
    if method = 'upi' then
      if utr is not null then
        confirmed := actor.user_id;
      elsif app.approval_required(actor.restaurant_id, 'upi_without_utr') and pin is null then
        -- The policy asks for a PIN and none was given: wait for confirmation.
        next_status := 'pending';
      else
        if app.approval_required(actor.restaurant_id, 'upi_without_utr') then
          approver := app.manager_approver(pin);
          if approver is null then
            perform app.restore_bill_write(previous);
            raise exception 'Manager PIN was not accepted' using errcode = '42501';
          end if;
          confirmed := approver;
        else
          confirmed := actor.user_id;
        end if;
        no_utr := true;
        no_utr_reason := btrim(coalesce(payment->>'no_utr_reason', ''));
        if no_utr_reason = '' or char_length(no_utr_reason) > 200 then
          perform app.restore_bill_write(previous);
          raise exception 'Choose why there is no UTR' using errcode = '23514';
        end if;
        perform pg_catalog.set_config('app.no_utr_reason', no_utr_reason, true);
      end if;
    else
      confirmed := actor.user_id;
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
      next_status,
      chosen_channel,
      case when next_status = 'captured' then utr else null end,
      case when next_status = 'captured' then confirmed else null end,
      case when next_status = 'captured' then pg_catalog.now() else null end,
      next_status = 'captured' and no_utr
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

drop function app.confirm_upi_payment(uuid, bigint, text, text);
CREATE OR REPLACE FUNCTION app.confirm_upi_payment(p_payment_id uuid, p_amount_paise bigint, p_utr_last4 text, p_manager_pin text, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  payment public.payments%rowtype;
  bill public.bills%rowtype;
  channel public.payment_channels%rowtype;
  utr text := nullif(btrim(coalesce(p_utr_last4, '')), '');
  approver uuid;
  no_utr_reason text := btrim(coalesce(p_reason, ''));
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  select * into payment
  from public.payments
  where id = p_payment_id
    and restaurant_id = actor.restaurant_id
  for update;
  if payment.id is null then
    raise exception 'Payment was not found' using errcode = 'P0002';
  end if;
  if payment.method <> 'upi' or payment.status <> 'pending' then
    raise exception 'This UPI payment is not waiting for confirmation' using errcode = '42501';
  end if;
  select * into bill
  from public.bills
  where id = payment.bill_id
    and restaurant_id = actor.restaurant_id
  for update;
  if bill.status <> 'open' then
    raise exception 'Only an open bill can be settled' using errcode = '42501';
  end if;
  if p_amount_paise is distinct from payment.amount_paise then
    raise exception 'The amount does not match this payment' using errcode = '23514';
  end if;
  if payment.channel_id is not null then
    select * into channel
    from public.payment_channels
    where id = payment.channel_id;
    if channel.type = 'phonepe_static' then
      raise exception 'NOT_CONFIGURED' using errcode = '0A000';
    end if;
  end if;
  if utr is not null and utr !~ '^[0-9]{4}$' then
    raise exception 'Enter the last 4 digits of the UTR' using errcode = '23514';
  end if;
  if utr is null then
    if app.approval_required(actor.restaurant_id, 'upi_without_utr') then
      approver := app.manager_approver(p_manager_pin);
      if approver is null then
        raise exception 'Enter the last 4 digits of the UTR, or a manager PIN' using errcode = '42501';
      end if;
    else
      approver := actor.user_id;
    end if;
    if no_utr_reason = '' or char_length(no_utr_reason) > 200 then
      raise exception 'Choose why there is no UTR' using errcode = '23514';
    end if;
    perform pg_catalog.set_config('app.no_utr_reason', no_utr_reason, true);
  else
    approver := actor.user_id;
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.payments
  set
    status = 'captured',
    utr_last4 = utr,
    confirmed_by = approver,
    confirmed_at = pg_catalog.now(),
    confirmed_without_utr = (utr is null)
  where id = payment.id;
  perform app.restore_bill_write(previous);
  perform app.settle_if_covered(bill.id);
  select status into bill.status from public.bills where id = bill.id;
  return jsonb_build_object(
    'id', bill.id,
    'bill_no', bill.bill_no,
    'status', bill.status,
    'total_paise', bill.total_paise,
    'payments', app.payment_rows(bill.id)
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;

revoke all on function app.confirm_upi_payment(uuid, bigint, text, text, text) from public;
grant execute on function app.confirm_upi_payment(uuid, bigint, text, text, text) to authenticated;


-- 5. Discounts -----------------------------------------------------------------
CREATE OR REPLACE FUNCTION app.discount_paise(p_rule_id uuid, p_subtotal_paise bigint, p_role staff_role)
 RETURNS bigint
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
  rule public.discount_rules%rowtype;
  raw_paise bigint;
  cap_paise bigint;
  minute_now integer;
  zone text;
begin
  if p_subtotal_paise is null or p_subtotal_paise < 0 then
    raise exception 'Subtotal must be zero or more' using errcode = '23514';
  end if;
  select * into rule
  from public.discount_rules
  where id = p_rule_id
    and active;
  if rule.id is null then
    return 0;
  end if;
  if rule.valid_from is not null and pg_catalog.now() < rule.valid_from then
    return 0;
  end if;
  if rule.valid_until is not null and pg_catalog.now() > rule.valid_until then
    return 0;
  end if;
  if rule.start_minute is not null and rule.end_minute is not null then
    select timezone into zone
    from public.restaurants
    where id = rule.restaurant_id;
    minute_now := (
      extract(hour from pg_catalog.now() at time zone zone)::integer * 60
      + extract(minute from pg_catalog.now() at time zone zone)::integer
    );
    if rule.start_minute <= rule.end_minute then
      if minute_now < rule.start_minute or minute_now > rule.end_minute then
        return 0;
      end if;
    elsif minute_now < rule.start_minute and minute_now > rule.end_minute then
      return 0;
    end if;
  end if;
  if rule.requires_manager_approval
    and app.approval_required(rule.restaurant_id, 'discount')
    and p_role not in ('owner'::public.staff_role, 'manager'::public.staff_role)
    and not exists (
      select 1
      from app.discount_approvals as approval
      where approval.restaurant_id = rule.restaurant_id
        and approval.rule_id = rule.id
        and approval.caller_user_id = (select auth.uid())
        and approval.used_at is null
        and approval.expires_at > pg_catalog.now()
    )
  then
    raise exception 'Manager approval is required' using errcode = '42501';
  end if;
  if rule.kind = 'percent' then
    raw_paise := (p_subtotal_paise * rule.percent_bp) / 10000;
  else
    raw_paise := least(rule.flat_paise, p_subtotal_paise);
  end if;
  select max_paise into cap_paise
  from public.discount_role_caps
  where rule_id = rule.id
    and role = p_role;
  if cap_paise is not null then
    raw_paise := least(raw_paise, cap_paise);
  end if;
  return raw_paise;
end;
$function$;

CREATE OR REPLACE FUNCTION app.settle_if_covered(p_bill_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  bill public.bills%rowtype;
  captured bigint;
  waiting integer;
  previous text;
  opened_shift uuid;
  channel_note text;
begin
  select * into bill from public.bills where id = p_bill_id for update;
  if bill.id is null or bill.status = 'settled' then
    return bill.status = 'settled';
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
  opened_shift := app.open_shift_id(bill.id);
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  update public.bills
  set
    status = 'settled',
    settled_by = coalesce((select auth.uid()), bill.created_by),
    shift_id = opened_shift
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
    jsonb_build_object(
      'status', 'settled',
      'total_paise', bill.total_paise,
      'paid_paise', captured,
      'shift_id', opened_shift,
      'channels', coalesce(
        (
          select jsonb_agg(
            jsonb_build_object(
              'method', payment.method,
              'channel_id', payment.channel_id,
              'source', payment.source,
              'amount_paise', payment.amount_paise
            )
            order by payment.created_at
          )
          from public.payments as payment
          where payment.bill_id = bill.id
        ),
        '[]'::jsonb
      )
    )
  );
  -- A discount is never silent: who settled it, the amount and the rules.
  if bill.discount_paise > 0 then
    insert into public.bill_events (
      restaurant_id, bill_id, actor_id, action, after, reason
    )
    values (
      bill.restaurant_id,
      bill.id,
      coalesce((select auth.uid()), bill.created_by),
      'discounted',
      jsonb_build_object(
        'discount_paise', bill.discount_paise,
        'total_paise', bill.total_paise,
        'rule_ids', to_jsonb(coalesce(bill.discount_rule_ids, '{}'::uuid[]))
      ),
      coalesce(
        (
          select string_agg(rule.name, ', ' order by rule.name)
          from public.discount_rules as rule
          where rule.id = any (bill.discount_rule_ids)
        ),
        'Discount'
      )
    );
  end if;
  perform app.post_bill_stock(bill.id);
  perform app.apply_customer_settlement(bill.id);
  select string_agg(labelled.channel_label, ', ' order by labelled.channel_label)
  into channel_note
  from (
    select distinct coalesce(channel.label, payment.method::text) as channel_label
    from public.payments as payment
    left join public.payment_channels as channel on channel.id = payment.channel_id
    where payment.bill_id = bill.id
  ) as labelled;
  update public.loyalty_ledger
  set reason = left(reason || ' via ' || coalesce(channel_note, 'none'), 200)
  where bill_id = bill.id
    and kind in ('earn', 'redeem')
    and reason not like '% via %';
  perform app.restore_bill_write(previous);
  return true;
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$function$;


-- 6. Wastage ---------------------------------------------------------------------
alter table public.stock_wastage drop constraint stock_wastage_reason_chk;
alter table public.stock_wastage add constraint stock_wastage_reason_chk
  check (reason = any (array['spoilage'::text, 'spillage'::text, 'expired'::text, 'staff_meal'::text, 'other'::text]));
alter table public.wastage_requests drop constraint wastage_requests_reason_chk;
alter table public.wastage_requests add constraint wastage_requests_reason_chk
  check (reason = any (array['spoilage'::text, 'spillage'::text, 'expired'::text, 'staff_meal'::text, 'other'::text]));

CREATE OR REPLACE FUNCTION app.record_wastage(p_item_id uuid, p_qty text, p_reason text, p_note text, p_photo_path text, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  item public.inventory_items%rowtype;
  movement_qty numeric;
  clean_note text := btrim(coalesce(p_note, ''));
  photo text;
  cost bigint;
  threshold bigint;
  approver uuid;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'inventory'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_reason is null or p_reason not in ('spoilage', 'spillage', 'expired', 'staff_meal', 'other') then
    raise exception 'That wastage reason is not recognised' using errcode = '22023';
  end if;
  if p_reason = 'other' and clean_note = '' then
    raise exception 'Say what happened in the note' using errcode = '23514';
  end if;
  if char_length(clean_note) > 500 then
    raise exception 'Note is too long' using errcode = '22023';
  end if;
  movement_qty := app.parse_qty(p_qty, 'positive');
  item := app.lock_item(p_item_id, actor.restaurant_id);
  photo := app.wastage_photo(p_photo_path, actor.restaurant_id);
  cost := app.item_cost_paise(item.id, movement_qty);
  select restaurant.wastage_approval_paise into threshold
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id;
  if app.approval_required(actor.restaurant_id, 'wastage')
    and cost > threshold
    and actor.role <> 'owner'::public.staff_role
  then
    approver := case
      when actor.role in ('manager'::public.staff_role, 'inventory'::public.staff_role)
        then app.manager_approver(p_pin)
      else null
    end;
    if approver is null then
      insert into public.wastage_requests (
        restaurant_id, item_id, qty_base, reason, note, photo_path, cost_paise, requested_by
      )
      values (
        item.restaurant_id, item.id, movement_qty, p_reason, nullif(clean_note, ''), photo, cost, actor.user_id
      );
      return jsonb_build_object(
        'ok', true,
        'pending', true,
        'message', 'Waiting for a manager.'
      );
    end if;
  end if;
  perform app.post_wastage(item, movement_qty, p_reason, clean_note, photo, actor.user_id);
  return jsonb_build_object('ok', true, 'pending', false, 'message', 'Wastage recorded.');
end;
$function$;

CREATE OR REPLACE FUNCTION app.approve_wastage(p_request_id uuid, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  request public.wastage_requests%rowtype;
  item public.inventory_items%rowtype;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if actor.role = 'manager'::public.staff_role
    and app.approval_required(actor.restaurant_id, 'wastage')
    and app.manager_approver(p_pin) is null
  then
    raise exception 'A manager PIN is required' using errcode = '42501';
  end if;
  select * into request
  from public.wastage_requests
  where id = p_request_id
    and restaurant_id = actor.restaurant_id
  for update;
  if request.id is null then
    raise exception 'This wastage request was not found' using errcode = 'P0002';
  end if;
  if request.status <> 'pending' then
    raise exception 'This wastage request is already decided' using errcode = '42501';
  end if;
  item := app.lock_item(request.item_id, actor.restaurant_id);
  perform app.post_wastage(
    item,
    request.qty_base,
    request.reason,
    coalesce(request.note, ''),
    request.photo_path,
    actor.user_id
  );
  update public.wastage_requests
  set status = 'approved', approved_by = actor.user_id
  where id = request.id;
  return jsonb_build_object('ok', true, 'message', 'Wastage recorded.');
end;
$function$;


-- 7. Exceptions: per staff member, the count and value of each action -----------
create or replace function app.exception_summary(p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  zone text;
  result jsonb;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_from is null or p_to is null or p_from > p_to or p_to - p_from > 366 then
    raise exception 'Choose a date range of at most a year' using errcode = '23514';
  end if;
  select restaurant.timezone into zone
  from public.restaurants as restaurant
  where restaurant.id = actor.restaurant_id;

  with events as (
    select
      event.actor_id as staff_id,
      event.action,
      event.bill_id,
      coalesce((event.before ->> 'total_paise')::bigint, 0) as amount
    from public.bill_events as event
    where event.restaurant_id = actor.restaurant_id
      and event.action in ('voided', 'returned', 'reissued')
      and (event.at at time zone zone)::date between p_from and p_to
  ),
  facts as (
    select coalesce(bill.settled_by, bill.created_by) as staff_id, 'discount' as kind, bill.discount_paise as amount
    from public.bills as bill
    where bill.restaurant_id = actor.restaurant_id
      and bill.status = 'settled'
      and bill.discount_paise > 0
      and bill.business_date between p_from and p_to
    union all
    select staff_id, 'edit', amount from events where action = 'reissued'
    union all
    select voided.staff_id, 'delete', voided.amount
    from events as voided
    where voided.action = 'voided'
      and not exists (
        select 1 from events as edited
        where edited.bill_id = voided.bill_id and edited.action = 'reissued'
      )
    union all
    select staff_id, 'return', amount from events where action = 'returned'
    union all
    select refund.created_by, 'refund', refund.amount_paise
    from public.payment_refunds as refund
    where refund.restaurant_id = actor.restaurant_id
      and (refund.created_at at time zone zone)::date between p_from and p_to
    union all
    select wastage.created_by, 'wastage', wastage.cost_paise
    from public.stock_wastage as wastage
    where wastage.restaurant_id = actor.restaurant_id
      and (wastage.created_at at time zone zone)::date between p_from and p_to
    union all
    -- Counted for whoever took the payment, even when a manager's PIN approved it.
    select event.actor_id, 'upi_no_utr', coalesce((event.after ->> 'amount_paise')::bigint, 0)
    from public.bill_events as event
    where event.restaurant_id = actor.restaurant_id
      and event.action = 'upi_confirmed_without_utr'
      and (event.at at time zone zone)::date between p_from and p_to
  ),
  per_staff as (
    select
      facts.staff_id,
      count(*) filter (where kind = 'discount') as discount_count,
      coalesce(sum(amount) filter (where kind = 'discount'), 0) as discount_paise,
      count(*) filter (where kind = 'edit') as edit_count,
      coalesce(sum(amount) filter (where kind = 'edit'), 0) as edit_paise,
      count(*) filter (where kind = 'delete') as delete_count,
      coalesce(sum(amount) filter (where kind = 'delete'), 0) as delete_paise,
      count(*) filter (where kind = 'return') as return_count,
      coalesce(sum(amount) filter (where kind = 'return'), 0) as return_paise,
      count(*) filter (where kind = 'refund') as refund_count,
      coalesce(sum(amount) filter (where kind = 'refund'), 0) as refund_paise,
      count(*) filter (where kind = 'wastage') as wastage_count,
      coalesce(sum(amount) filter (where kind = 'wastage'), 0) as wastage_paise,
      count(*) filter (where kind = 'upi_no_utr') as upi_no_utr_count,
      coalesce(sum(amount) filter (where kind = 'upi_no_utr'), 0) as upi_no_utr_paise
    from facts
    group by facts.staff_id
  )
  select jsonb_build_object(
    'from', p_from,
    'to', p_to,
    'rows', coalesce(
      jsonb_agg(
        jsonb_build_object(
          'staffId', per_staff.staff_id,
          'name', coalesce(member.display_name, 'Unknown staff'),
          'role', member.role,
          'discountCount', per_staff.discount_count,
          'discountPaise', per_staff.discount_paise,
          'editCount', per_staff.edit_count,
          'editPaise', per_staff.edit_paise,
          'deleteCount', per_staff.delete_count,
          'deletePaise', per_staff.delete_paise,
          'returnCount', per_staff.return_count,
          'returnPaise', per_staff.return_paise,
          'refundCount', per_staff.refund_count,
          'refundPaise', per_staff.refund_paise,
          'wastageCount', per_staff.wastage_count,
          'wastagePaise', per_staff.wastage_paise,
          'upiNoUtrCount', per_staff.upi_no_utr_count,
          'upiNoUtrPaise', per_staff.upi_no_utr_paise
        )
        order by coalesce(member.display_name, 'Unknown staff')
      ),
      '[]'::jsonb
    )
  )
  into result
  from per_staff
  left join public.staff as member
    on member.user_id = per_staff.staff_id
   and member.restaurant_id = actor.restaurant_id;
  return result;
end;
$$;

revoke all on function app.exception_summary(date, date) from public;
grant execute on function app.exception_summary(date, date) to authenticated;
