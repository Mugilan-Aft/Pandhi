-- The shared financial trigger must not read status on tables that do not have it.

create or replace function app.guard_financial_write()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    if tg_table_name = 'bills' then
      if old.status::text in ('settled', 'void', 'returned') then
        raise exception 'A settled bill cannot be deleted' using errcode = '42501';
      end if;
    elsif tg_table_name in ('bill_lines', 'payments') then
      if exists (
        select 1
        from public.bills as bill
        where bill.id = old.bill_id
          and bill.status::text in ('settled', 'void', 'returned')
      ) then
        raise exception 'A settled bill cannot be deleted' using errcode = '42501';
      end if;
    end if;
  end if;

  if coalesce(pg_catalog.current_setting('app.bill_write', true), '') <> 'on' then
    raise exception 'Bills are changed only through billing functions'
      using errcode = '42501';
  end if;

  if tg_op = 'UPDATE' and tg_table_name = 'bills' then
    if old.status::text in ('settled', 'void', 'returned')
      and (
        new.subtotal_paise is distinct from old.subtotal_paise
        or new.discount_paise is distinct from old.discount_paise
        or new.tax_breakup is distinct from old.tax_breakup
        or new.round_off_paise is distinct from old.round_off_paise
        or new.total_paise is distinct from old.total_paise
        or new.bill_no is distinct from old.bill_no
        or new.fy is distinct from old.fy
      )
    then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_table_name = 'bill_lines' and tg_op in ('UPDATE', 'DELETE') then
    if exists (
      select 1
      from public.bills as bill
      where bill.id = old.bill_id
        and bill.status::text <> 'open'
    ) then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_table_name = 'payments' and tg_op = 'UPDATE' then
    if old.bill_id is not null
      and exists (
        select 1
        from public.bills as bill
        where bill.id = old.bill_id
          and bill.status::text in ('settled', 'void', 'returned')
      )
      and (
        new.amount_paise is distinct from old.amount_paise
        or new.method::text is distinct from old.method::text
        or new.status::text is distinct from old.status::text
      )
    then
      raise exception 'A closed bill cannot be edited' using errcode = '42501';
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;
