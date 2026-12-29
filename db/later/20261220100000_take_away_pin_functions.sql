-- WAIT: apply only when every till runs version 0.5.0 or later.
--
-- A till on 0.4.0 still calls these functions: changing the cashier by PIN,
-- the owner's screens, a discount by PIN and Reset PIN on the Team screen.
-- Version 0.5.0 calls none of them. The functions and staff.pin_hash stay.

revoke execute on function app.match_cashier_pin(text) from public, authenticated;
revoke execute on function app.confirm_own_pin(text) from public, authenticated;
revoke execute on function app.approve_discount(uuid, text) from public, authenticated;
revoke execute on function app.set_staff_pin(uuid, text) from public, authenticated;

-- No till leaves the reason out any more, so nothing may.
create or replace function app.print_change_reason(p_reason text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  reason text := app.clean_reason(p_reason);
begin
  if reason is null then
    raise exception 'Say why the bill changed after it was printed'
      using errcode = '23514';
  end if;
  return reason;
end;
$$;
