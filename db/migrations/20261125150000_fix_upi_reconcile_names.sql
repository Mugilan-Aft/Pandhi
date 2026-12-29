-- The first version named a variable import_id, which clashes with statement_rows.import_id.

create or replace function app.reconcile_statement(
  p_business_date date,
  p_rows jsonb,
  p_channel_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  row_value jsonb;
  opened_import uuid;
  row_amount bigint;
  row_paid_at timestamptz;
  row_utr text;
  row_reference text;
  matched_payment uuid;
  previous text;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  );
  if p_business_date is null then
    raise exception 'A business date is required' using errcode = '23514';
  end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'Statement rows are required' using errcode = '23514';
  end if;
  if p_channel_id is not null and not exists (
    select 1
    from public.payment_channels
    where id = p_channel_id
      and restaurant_id = actor.restaurant_id
  ) then
    raise exception 'Channel was not found' using errcode = 'P0002';
  end if;
  previous := app.with_bill_write(pg_catalog.current_setting('app.bill_write', true));
  insert into public.statement_imports (
    restaurant_id, business_date, created_by, channel_id
  )
  values (actor.restaurant_id, p_business_date, actor.user_id, p_channel_id)
  returning id into opened_import;

  for row_value in select value from jsonb_array_elements(p_rows)
  loop
    if coalesce(row_value->>'amount_paise', '') !~ '^[0-9]+$' then
      perform app.restore_bill_write(previous);
      raise exception 'Statement amount must be a number of paise' using errcode = '23514';
    end if;
    row_amount := (row_value->>'amount_paise')::bigint;
    row_paid_at := nullif(row_value->>'paid_at', '')::timestamptz;
    row_utr := nullif(row_value->>'utr', '');
    row_reference := nullif(row_value->>'reference', '');
    matched_payment := null;
    if row_paid_at is not null and row_utr is not null and length(row_utr) >= 4 then
      select payment.id into matched_payment
      from public.payments as payment
      join public.bills as bill on bill.id = payment.bill_id
      where payment.restaurant_id = actor.restaurant_id
        and payment.status = 'captured'
        and payment.method = 'upi'
        and bill.business_date = p_business_date
        and (p_channel_id is null or payment.channel_id = p_channel_id)
        and payment.amount_paise = row_amount
        and payment.utr_last4 = right(row_utr, 4)
        and payment.created_at between row_paid_at - interval '2 hours'
          and row_paid_at + interval '2 hours'
        and not exists (
          select 1
          from public.statement_rows as taken
          where taken.import_id = opened_import
            and taken.matched_payment_id = payment.id
        )
      order by abs(extract(epoch from (payment.created_at - row_paid_at)))
      limit 1;
    end if;
    if matched_payment is not null then
      update public.payments
      set source = 'statement_match'
      where id = matched_payment
        and source = 'cashier';
    end if;
    insert into public.statement_rows (
      restaurant_id, import_id, amount_paise, paid_at, utr, reference, matched_payment_id
    )
    values (
      actor.restaurant_id,
      opened_import,
      row_amount,
      row_paid_at,
      row_utr,
      row_reference,
      matched_payment
    );
  end loop;
  perform app.restore_bill_write(previous);

  return jsonb_build_object(
    'import_id', opened_import,
    'matched', coalesce(
      (
        select jsonb_agg(jsonb_build_object(
          'payment_id', payment.id,
          'amount_paise', payment.amount_paise,
          'utr_last4', payment.utr_last4,
          'channel_id', payment.channel_id,
          'paid_at', statement.paid_at,
          'utr', statement.utr
        ))
        from public.statement_rows as statement
        join public.payments as payment on payment.id = statement.matched_payment_id
        where statement.import_id = opened_import
      ),
      '[]'::jsonb
    ),
    'unmatched_payments', coalesce(
      (
        select jsonb_agg(jsonb_build_object(
          'payment_id', payment.id,
          'amount_paise', payment.amount_paise,
          'utr_last4', payment.utr_last4,
          'method', payment.method,
          'channel_id', payment.channel_id,
          'created_at', payment.created_at
        ) order by payment.created_at)
        from public.payments as payment
        join public.bills as bill on bill.id = payment.bill_id
        where payment.restaurant_id = actor.restaurant_id
          and payment.status = 'captured'
          and payment.method = 'upi'
          and bill.business_date = p_business_date
          and (p_channel_id is null or payment.channel_id = p_channel_id)
          and not exists (
            select 1
            from public.statement_rows as taken
            where taken.import_id = opened_import
              and taken.matched_payment_id = payment.id
          )
      ),
      '[]'::jsonb
    ),
    'unmatched_rows', coalesce(
      (
        select jsonb_agg(jsonb_build_object(
          'amount_paise', statement.amount_paise,
          'paid_at', statement.paid_at,
          'utr', statement.utr,
          'reference', statement.reference
        ))
        from public.statement_rows as statement
        where statement.import_id = opened_import
          and statement.matched_payment_id is null
      ),
      '[]'::jsonb
    )
  );
exception
  when others then
    perform app.restore_bill_write('off');
    raise;
end;
$$;

notify pgrst, 'reload schema';
