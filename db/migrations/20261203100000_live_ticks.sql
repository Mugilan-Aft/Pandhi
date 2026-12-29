-- Live update signals for Neon Realtime.
--
-- The staff screens only need to know "something changed, reload": the floor
-- (tables, bills, reservations), the kitchen (KOTs), the service desk
-- (requests, customer orders) and each user's notifications. Neon Realtime
-- cannot read tables with row-level security, so these screens subscribe to a
-- small counter table instead of the business tables.
--
-- Protection: live_ticks holds no business data (a restaurant id, a topic, a
-- user id for notices, and a counter). RLS stays off because Realtime rejects
-- RLS tables, and every privilege is revoked from the API roles, so the Data
-- API cannot read or write it. Only sealed queries made on the server, after
-- the staff session is checked, read it.

create table public.live_ticks (
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  topic text not null check (topic in ('floor', 'kitchen', 'service', 'notices')),
  -- The user id for 'notices'; the nil uuid for restaurant-wide topics.
  scope uuid not null default '00000000-0000-0000-0000-000000000000',
  version bigint not null default 0,
  primary key (restaurant_id, topic, scope)
);

alter table public.live_ticks enable row level security;
revoke all on table public.live_ticks from public;
revoke all on table public.live_ticks from anon;
grant select on table public.live_ticks to authenticated;

create policy "live_ticks_select_staff" on public.live_ticks
  for select to authenticated
  using (
    exists (
      select 1 from public.staff as s
      where s.user_id = (select auth.uid())
        and s.restaurant_id = live_ticks.restaurant_id
        and s.active
    )
  );

alter publication supabase_realtime add table public.live_ticks;

comment on table public.live_ticks is
  'Change counters streamed via Supabase Realtime.';

-- Bumps the topic's counter at commit. Deferred, so the counter row is locked
-- only while the transaction commits and never ahead of business rows.
create or replace function app.bump_live_tick()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  changed record;
  tick_topic text := tg_argv[0];
  target_scope uuid := '00000000-0000-0000-0000-000000000000';
begin
  if tg_op = 'DELETE' then
    changed := old;
  else
    changed := new;
  end if;

  -- A cascade from a deleted restaurant leaves nothing to signal.
  if tg_op = 'DELETE' and not exists (
    select 1 from public.restaurants where id = changed.restaurant_id
  ) then
    return null;
  end if;

  if tick_topic = 'notices' then
    target_scope := changed.user_id;
    if target_scope is null then
      return null;
    end if;
  end if;

  insert into public.live_ticks as tick (restaurant_id, topic, scope, version)
  values (changed.restaurant_id, tick_topic, target_scope, 1)
  on conflict (restaurant_id, topic, scope)
  do update set version = tick.version + 1;

  return null;
end;
$$;

revoke all on function app.bump_live_tick() from public;

create constraint trigger live_tick_floor
  after insert or update or delete on public.dining_tables
  deferrable initially deferred
  for each row execute function app.bump_live_tick('floor');

create constraint trigger live_tick_floor
  after insert or update or delete on public.bills
  deferrable initially deferred
  for each row execute function app.bump_live_tick('floor');

create constraint trigger live_tick_floor
  after insert or update or delete on public.reservations
  deferrable initially deferred
  for each row execute function app.bump_live_tick('floor');

create constraint trigger live_tick_kitchen
  after insert or update or delete on public.kots
  deferrable initially deferred
  for each row execute function app.bump_live_tick('kitchen');

create constraint trigger live_tick_kitchen
  after insert or update or delete on public.kot_items
  deferrable initially deferred
  for each row execute function app.bump_live_tick('kitchen');

create constraint trigger live_tick_service
  after insert or update or delete on public.service_requests
  deferrable initially deferred
  for each row execute function app.bump_live_tick('service');

create constraint trigger live_tick_service
  after insert or update or delete on public.customer_orders
  deferrable initially deferred
  for each row execute function app.bump_live_tick('service');

create constraint trigger live_tick_notices
  after insert or update or delete on public.notifications
  deferrable initially deferred
  for each row execute function app.bump_live_tick('notices');
