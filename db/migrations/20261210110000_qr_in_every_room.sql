-- The QR menu works at every active table, in AC and Non-AC rooms.
--
-- app.customer_table is the one gate for the guest's menu, order, order
-- status, call staff, bill request and feedback. It refused tables outside an
-- AC room. Now it refuses only unknown links and inactive tables, with the
-- same words, so a guess learns nothing. Prices come from the table's room.

create or replace function app.customer_table(p_qr_token text)
returns public.dining_tables
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  seated public.dining_tables%rowtype;
begin
  if p_qr_token is null or btrim(p_qr_token) = '' then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  select * into seated
  from public.dining_tables
  where qr_token = p_qr_token
    and active;
  if seated.id is null then
    raise exception 'This table link is not valid' using errcode = '42501';
  end if;
  return seated;
end;
$$;
