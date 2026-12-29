-- Fix ambiguous local variable vs table column `event_id` in app.record_aggregator_event.
create or replace function app.record_aggregator_event(
  p_restaurant_id uuid,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  stored_id uuid;
  v_event_id text;
begin
  if (select auth.uid()) is not null then
    raise exception 'This action is not allowed for your role' using errcode = '42501';
  end if;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'Event payload must be an object' using errcode = '22023';
  end if;
  v_event_id := nullif(btrim(coalesce(p_payload->>'event_id', p_payload->>'id')), '');
  if v_event_id is null or char_length(v_event_id) > 160 then
    raise exception 'Event payload requires an event id' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.restaurants where id = p_restaurant_id
  ) then
    raise exception 'Restaurant was not found' using errcode = 'P0002';
  end if;
  if not app.flag_enabled(p_restaurant_id, 'aggregators') then
    return jsonb_build_object('stored', false);
  end if;

  insert into public.aggregator_events (restaurant_id, event_id, payload)
  values (p_restaurant_id, v_event_id, p_payload)
  on conflict (restaurant_id, event_id) where event_id is not null
  do nothing
  returning id into stored_id;

  if stored_id is null then
    return jsonb_build_object('stored', false, 'duplicate', true);
  end if;
  return jsonb_build_object('stored', true, 'id', stored_id);
end;
$$;

revoke all on function app.record_aggregator_event(uuid, jsonb) from public;
grant execute on function app.record_aggregator_event(uuid, jsonb) to service_role;

notify pgrst, 'reload schema';
