-- A second settlement of the same bill must leave the existing redemption in place.
-- The refusal itself stays a short message for the register.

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
    'raise exception ''Not enough points have % need % paise % value %'',' || E'\n' ||
    '        app.loyalty_balance(saved_customer.id), redeemed_points, loyalty_paise, program.redeem_value_paise' || E'\n' ||
    '        using errcode = ''23514'';',
    'raise exception ''Not enough points'' using errcode = ''23514'';'
  );
  if pg_catalog.strpos(definition, 'Not enough points have') > 0
    or pg_catalog.strpos(definition, 'Not enough points'' using errcode') = 0
  then
    raise exception 'redemption message was not updated';
  end if;
  execute definition;
end;
$loyalty$;
