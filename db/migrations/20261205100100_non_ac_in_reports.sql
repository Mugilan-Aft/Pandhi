-- Reports: a Non-AC bill has no table; the bulk bill list names it
-- "Non-AC" where a table bill shows its table.

CREATE OR REPLACE FUNCTION app.bulk_settled_bills(p_from date, p_to date, p_terminal_id uuid, p_staff_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  restaurant public.restaurants%rowtype;
  result_count bigint;
begin
  actor := app.billing_actor(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role
  );
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a date range' using errcode = '23514';
  end if;
  select * into restaurant from public.restaurants where id = actor.restaurant_id;
  select count(*) into result_count
  from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id);
  return jsonb_build_object(
    'restaurantName', restaurant.name,
    'legalName', restaurant.legal_name,
    'gstin', restaurant.gstin,
    'fssai', restaurant.fssai_no,
    'address', restaurant.address,
    'phone', restaurant.phone,
    'totalCount', result_count,
    'shown', least(result_count, 100),
    'bills', coalesce((
      select jsonb_agg(page.item order by page.item->>'businessDate' desc, page.item->>'billNo' desc)
      from (
        select jsonb_build_object(
          'billId', settled.bill_id,
          'billNo', settled.bill_no,
          'businessDate', settled.business_date,
          'orderType', settled.order_type,
          'tableName', case
            when bill.service_area = 'non_ac' then 'Non-AC'
            else tbl.name
          end,
          'note', bill.note,
          'subtotalPaise', bill.subtotal_paise,
          'roundOffPaise', bill.round_off_paise,
          'totalPaise', settled.total_paise,
          'discountPaise', settled.discount_paise,
          'taxBreakup', settled.tax_breakup,
          'lines', coalesce((
            select jsonb_agg(jsonb_build_object(
              'kind', line.kind,
              'name', line.item_name,
              'variant', line.variant_name,
              'note', line.note,
              'qty', line.qty,
              'amountPaise', line.line_total_paise
            ) order by line.sort_order)
            from public.bill_lines as line
            where line.bill_id = settled.bill_id
          ), '[]'::jsonb),
          'payments', coalesce((
            select jsonb_agg(jsonb_build_object(
              'id', pay.id,
              'method', pay.method,
              'amountPaise', pay.amount_paise,
              'providerPaymentId', pay.provider_payment_id
            ) order by pay.created_at)
            from public.payments as pay
            where pay.bill_id = settled.bill_id
              and pay.status = 'captured'
          ), '[]'::jsonb)
        ) as item
        from app.report_settled(actor.restaurant_id, p_from, p_to, p_terminal_id, p_staff_id) as settled
        join public.bills as bill on bill.id = settled.bill_id
        left join public.dining_tables as tbl on tbl.id = bill.table_id
        order by settled.business_date desc, settled.bill_no desc
        limit 100
      ) as page
    ), '[]'::jsonb)
  );
end;
$function$;
