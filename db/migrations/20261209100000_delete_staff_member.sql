-- Delete a team member (owner only).
--
-- A person who appears anywhere in the records (bills, payments, shifts,
-- attendance, stock, audit, ...) is archived: inactive, dated, without a PIN,
-- and hidden from the Team screen. Their row stays, so old records keep a
-- name. A person who appears nowhere is deleted.
--
-- The caller (src/lib/auth/actions.ts) closes the Neon Auth login afterwards.

alter table public.staff add column archived_at timestamptz;

alter table public.staff
  add constraint staff_archived_inactive_chk
  check (archived_at is null or not active);

comment on column public.staff.archived_at is
  'When the owner deleted this person. The row is kept for the records.';

alter table public.settings_events
  drop constraint settings_events_action_check;
alter table public.settings_events
  add constraint settings_events_action_check check (action in (
    'logo_changed', 'logo_removed', 'print_logo_changed',
    'approval_policy_changed', 'staff_archived', 'staff_deleted'
  ));

-- As before, plus: an archived row never changes again. Their login is
-- closed, so "reactivating" one would only look as if it worked.
create or replace function app.guard_staff_last_owner()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.archived_at is not null then
    raise exception 'This person was deleted. Add them again instead.'
      using errcode = '42501';
  end if;
  if old.role = 'owner'::public.staff_role
    and old.active
    and (not new.active or new.role <> 'owner'::public.staff_role)
  then
    if not exists (
      select 1
      from public.staff as other
      where other.restaurant_id = old.restaurant_id
        and other.id <> old.id
        and other.role = 'owner'::public.staff_role
        and other.active
    ) then
      raise exception 'Cannot deactivate or demote the last active owner'
        using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

-- Whether any record names this user. Read from the foreign keys, so a table
-- added later counts without changing this function. Not counted: their staff
-- row, and their own inbox.
create or replace function app.user_has_history(p_user_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  ref record;
  is_named boolean;
begin
  for ref in
    select key.conrelid::pg_catalog.regclass as table_name, col.attname
    from pg_catalog.pg_constraint as key
    join pg_catalog.pg_class as tbl on tbl.oid = key.conrelid
    join pg_catalog.pg_namespace as nsp on nsp.oid = tbl.relnamespace
    join pg_catalog.pg_attribute as col
      on col.attrelid = key.conrelid and col.attnum = key.conkey[1]
    where key.contype = 'f'
      and key.confrelid = 'neon_auth."user"'::pg_catalog.regclass
      and nsp.nspname in ('public', 'app')
      and key.conrelid not in (
        'public.staff'::pg_catalog.regclass,
        'public.notifications'::pg_catalog.regclass
      )
  loop
    execute pg_catalog.format(
      'select exists (select 1 from %s where %I = $1)',
      ref.table_name, ref.attname
    ) into is_named using p_user_id;
    if is_named then
      return true;
    end if;
  end loop;
  return false;
end;
$$;

revoke all on function app.user_has_history(uuid)
  from public, anonymous, authenticated;

create or replace function app.delete_staff_member(p_staff_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller uuid := (select auth.uid());
  restaurant uuid;
  person public.staff;
  outcome text;
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can delete staff' using errcode = '42501';
  end if;
  restaurant := (select app.current_restaurant_id());

  -- One at a time: two owners deleting each other must not both succeed.
  perform 1
  from public.staff as member
  where member.restaurant_id = restaurant
    and (member.role = 'owner'::public.staff_role or member.id = p_staff_id)
  order by member.id
  for update;

  if not exists (
    select 1
    from public.staff as me
    where me.user_id = caller
      and me.restaurant_id = restaurant
      and me.role = 'owner'::public.staff_role
      and me.active
  ) then
    raise exception 'only the owner can delete staff' using errcode = '42501';
  end if;

  select * into person
  from public.staff as member
  where member.id = p_staff_id
    and member.restaurant_id = restaurant
    and member.archived_at is null;
  if not found then
    raise exception 'Team member not found' using errcode = 'P0002';
  end if;

  if person.role = 'owner'::public.staff_role
    and person.active
    and not exists (
      select 1
      from public.staff as other
      where other.restaurant_id = restaurant
        and other.id <> person.id
        and other.role = 'owner'::public.staff_role
        and other.active
    )
  then
    raise exception 'Cannot delete the last active owner'
      using errcode = '42501';
  end if;
  if person.user_id = caller then
    raise exception 'You cannot delete yourself' using errcode = '42501';
  end if;

  if app.user_has_history(person.user_id) then
    outcome := 'archived';
    update public.staff
    set active = false, archived_at = pg_catalog.now(), pin_hash = null
    where id = person.id;
  else
    outcome := 'deleted';
    delete from public.notifications where user_id = person.user_id;
    delete from public.staff where id = person.id;
  end if;

  insert into public.settings_events (
    restaurant_id, actor_id, action, before, after
  )
  values (
    restaurant,
    caller,
    'staff_' || outcome,
    pg_catalog.jsonb_build_object(
      'staff_id', person.id,
      'user_id', person.user_id,
      'display_name', person.display_name,
      'role', person.role,
      'active', person.active
    ),
    null
  );

  return pg_catalog.jsonb_build_object(
    'outcome', outcome,
    'user_id', person.user_id
  );
end;
$$;

revoke all on function app.delete_staff_member(uuid) from public, anonymous;
grant execute on function app.delete_staff_member(uuid) to authenticated;

-- As before, without the archived people.
create or replace function app.team_directory()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  restaurant uuid;
begin
  if (select app.has_role('owner'::public.staff_role)) is not true then
    raise exception 'only the owner can read the team directory'
      using errcode = '42501';
  end if;

  restaurant := (select app.current_restaurant_id());
  if restaurant is null then
    return '[]'::jsonb;
  end if;

  return coalesce((
    select jsonb_agg(
      jsonb_build_object(
        'id', member.id,
        'userId', member.user_id,
        'displayName', coalesce(
          nullif(btrim(member.display_name), ''),
          initcap(member.role::text)
        ),
        'email', coalesce(account.email, ''),
        'role', member.role,
        'active', member.active,
        'lastSignInAt', (
          select max(sess."createdAt")
          from neon_auth.session as sess
          where sess."userId" = account.id
        ),
        'hasPin', member.pin_hash is not null
      )
      order by member.active desc, member.role, member.display_name, account.email
    )
    from public.staff as member
    join neon_auth."user" as account on account.id = member.user_id
    where member.restaurant_id = restaurant
      and member.archived_at is null
  ), '[]'::jsonb);
end;
$$;
