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
