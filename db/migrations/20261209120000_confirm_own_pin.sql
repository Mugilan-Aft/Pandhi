-- The owner's screens ask for the owner's PIN again after some idle time.
-- This checks the caller's own PIN, with the same limit of 5 wrong PINs in
-- 10 minutes as the other PIN checks. It returns its answer instead of
-- raising, so wrong PINs are really counted.

create function app.confirm_own_pin(p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  failures integer;
  matched boolean;
begin
  select * into actor
  from public.staff
  where user_id = (select auth.uid())
    and active;
  if actor.id is null then
    return jsonb_build_object('status', 'denied');
  end if;
  if actor.pin_hash is null then
    return jsonb_build_object('status', 'no_pin');
  end if;
  select count(*) into failures
  from app.pin_attempts as attempt
  where attempt.restaurant_id = actor.restaurant_id
    and attempt.caller_user_id = actor.user_id
    and attempt.succeeded = false
    and attempt.created_at > pg_catalog.now() - interval '10 minutes';
  if failures >= 5 then
    return jsonb_build_object('status', 'limited');
  end if;
  matched := coalesce(
    p_pin ~ '^[0-9]{4,6}$'
      and actor.pin_hash = extensions.crypt(p_pin, actor.pin_hash),
    false
  );
  insert into app.pin_attempts (restaurant_id, caller_user_id, succeeded)
  values (actor.restaurant_id, actor.user_id, matched);
  return jsonb_build_object('status', case when matched then 'ok' else 'denied' end);
end;
$$;

revoke all on function app.confirm_own_pin(text) from public, anonymous;
grant execute on function app.confirm_own_pin(text) to authenticated;
