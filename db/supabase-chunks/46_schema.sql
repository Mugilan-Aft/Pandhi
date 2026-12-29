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

revoke all on function app.settle_bill(uuid, jsonb, text, text, integer) from public, anon;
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

-- >>> 20261214100000_schema_version.sql
-- Database schema version for desktop updates (docs/desktop-updates.md).
--
-- Each app build carries REQUIRED_SCHEMA (src/lib/schema-version.ts). The
-- local server refuses to run on an older database, and a till is offered an
-- update only when the release's requiredSchema is not newer than this.
--
-- Additive: one table and one function. Not tenant data, so no
-- restaurant_id: there is one schema for every restaurant. Row level security
-- is on with no policy, so the Data API roles cannot read or write it; the
-- server reads it as the database owner through app.schema_version().
--
-- A migration the app depends on ends with
--   insert into app.schema_version_log (version, migration)
--   values (N, '<file name>') on conflict do nothing;
-- and the same commit sets REQUIRED_SCHEMA = N.

create table app.schema_version_log (
  version integer primary key check (version > 0),
  migration text not null check (length(migration) between 1 and 200),
  applied_at timestamptz not null default now()
);

comment on table app.schema_version_log is
  'Schema versions applied to this database. app.schema_version() is the highest. Append only.';

alter table app.schema_version_log enable row level security;
revoke all on table app.schema_version_log from public, anon, authenticated;

create function app.schema_version()
  returns integer
  language sql
  stable
  security definer
  set search_path to ''
as $function$
  select coalesce(max(version), 0) from app.schema_version_log;
$function$;

comment on function app.schema_version() is
  'Highest schema version applied (0 when none). Compared with each build''s REQUIRED_SCHEMA.';

revoke all on function app.schema_version() from public, anon, authenticated;

insert into app.schema_version_log (version, migration)
values (1, '20261214100000_schema_version.sql')
on conflict do nothing;

-- >>> Supabase Storage Buckets
insert into storage.buckets (id, name, public) values
  ('menu', 'menu', true),
  ('wastage', 'wastage', false),
  ('expense-attachments', 'expense-attachments', false)
on conflict (id) do nothing;