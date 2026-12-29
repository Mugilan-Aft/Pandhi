-- Fresh databases get the same off-by-default rows the migration backfills.
insert into public.feature_flags (restaurant_id, key, enabled)
select restaurant.id, flag.key, false
from public.restaurants as restaurant
cross join (
  values ('whatsapp'), ('phonepe'), ('paytm'), ('aggregators')
) as flag (key)
on conflict (restaurant_id, key) do nothing;

insert into public.sales_channels (id, restaurant_id, code, name, commission_bp)
select seed.id, seed.restaurant_id, seed.code, seed.label, 0
from (
  values
    (
      '11111111-1111-4111-8111-11111111c101'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'swiggy',
      'Swiggy'
    ),
    (
      '11111111-1111-4111-8111-11111111c102'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'zomato',
      'Zomato'
    ),
    (
      '11111111-1111-4111-8111-11111111c103'::uuid,
      '11111111-1111-4111-8111-111111111111'::uuid,
      'other',
      'Other'
    ),
    (
      '22222222-2222-4222-8222-22222222c101'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'swiggy',
      'Swiggy'
    ),
    (
      '22222222-2222-4222-8222-22222222c102'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'zomato',
      'Zomato'
    ),
    (
      '22222222-2222-4222-8222-22222222c103'::uuid,
      '22222222-2222-4222-8222-222222222222'::uuid,
      'other',
      'Other'
    )
) as seed (id, restaurant_id, code, label)
on conflict (restaurant_id, code) do nothing;

insert into public.message_log (
  restaurant_id, kind, template_id, to_phone, status, last_error
)
select restaurant.id, 'otp', 'none', '0000000000', 'skipped', 'Integration is off'
from public.restaurants as restaurant
where not exists (
  select 1 from public.message_log as existing
  where existing.restaurant_id = restaurant.id
);

insert into public.bill_links (restaurant_id, bill_id, token, expires_at)
select distinct on (bill.restaurant_id)
  bill.restaurant_id,
  bill.id,
  'seed' || replace(bill.restaurant_id::text, '-', ''),
  timestamptz '2000-01-01 00:00:00+00'
from public.bills as bill
where not exists (
  select 1 from public.bill_links as existing
  where existing.restaurant_id = bill.restaurant_id
)
order by bill.restaurant_id, bill.created_at;

insert into public.channel_prices (restaurant_id, channel_id, variant_id, price_paise)
select distinct on (channel.restaurant_id)
  channel.restaurant_id,
  channel.id,
  variant.id,
  variant.price_paise
from public.sales_channels as channel
join public.menu_item_variants as variant
  on variant.restaurant_id = channel.restaurant_id
where channel.code = 'swiggy'
  and not exists (
    select 1 from public.channel_prices as existing
    where existing.restaurant_id = channel.restaurant_id
  )
order by channel.restaurant_id, variant.created_at;

insert into public.aggregator_events (restaurant_id, payload)
select restaurant.id, '{"source":"unused"}'::jsonb
from public.restaurants as restaurant
where not exists (
  select 1 from public.aggregator_events as existing
  where existing.restaurant_id = restaurant.id
);
