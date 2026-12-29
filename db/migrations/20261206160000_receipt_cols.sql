-- Characters per line on the thermal bill (ruler calibration in Settings >
-- Printer). Default 48 for an 80 mm Font A roll; 32 for a narrow/58 mm roll.

alter table public.restaurants
  add column if not exists receipt_cols integer not null default 48
    constraint restaurants_receipt_cols_chk check (receipt_cols between 24 and 64);

comment on column public.restaurants.receipt_cols is
  'Monospace characters per line on the printed bill. Staff set this from the Printer test ruler.';

create or replace function app.save_receipt_cols(p_cols integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  actor public.staff%rowtype;
  saved public.restaurants%rowtype;
begin
  actor := app.billing_actor('owner'::public.staff_role);
  if p_cols is null or p_cols < 24 or p_cols > 64 then
    raise exception 'Enter characters per line between 24 and 64'
      using errcode = '23514';
  end if;
  update public.restaurants
  set receipt_cols = p_cols
  where id = actor.restaurant_id
  returning * into saved;
  return jsonb_build_object('receiptCols', saved.receipt_cols);
end;
$function$;

revoke all on function app.save_receipt_cols(integer) from public, anonymous;
grant execute on function app.save_receipt_cols(integer) to authenticated;
