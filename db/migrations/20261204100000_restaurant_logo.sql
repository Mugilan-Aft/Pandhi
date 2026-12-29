-- Shop logo: owners upload a logo (stored in Object Storage, the path kept
-- in restaurants.logo_path) and choose whether it prints on bills. Logo and
-- print changes are recorded in settings_events, shown in the Audit log.

alter table public.restaurants
  add column if not exists print_logo boolean not null default false;

comment on column public.restaurants.print_logo is
  'Print the shop logo at the top of the 80 mm bill. Off by default: thermal printers print images slowly.';

-- Only the owner changes the restaurant row. Until now one policy let
-- every staff role insert, update or delete it directly through the Data
-- API; reads stay open to all staff of the restaurant. Owner changes go
-- through the SECURITY DEFINER settings functions.
drop policy tenant_isolation on public.restaurants;

create policy tenant_read on public.restaurants
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role,
    'cashier'::public.staff_role,
    'captain'::public.staff_role,
    'kitchen'::public.staff_role,
    'inventory'::public.staff_role
  ))
);

create policy owner_update on public.restaurants
for update to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
)
with check (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role('owner'::public.staff_role))
);

revoke insert, delete, truncate on public.restaurants from authenticated;

-- Changes to restaurant settings that are not about a bill or a table.
create table public.settings_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants (id) on delete cascade,
  actor_id uuid references neon_auth."user" (id) on delete set null,
  action text not null
    check (action in ('logo_changed', 'logo_removed', 'print_logo_changed')),
  before jsonb,
  after jsonb,
  at timestamptz not null default now()
);

create index settings_events_restaurant_at_idx
  on public.settings_events (restaurant_id, at desc);

alter table public.settings_events enable row level security;

-- Owners and managers read their own restaurant's events. Nobody writes
-- them directly: only the SECURITY DEFINER functions below insert.
create policy tenant_read on public.settings_events
for select to authenticated
using (
  restaurant_id = (select app.current_restaurant_id())
  and (select app.has_role(
    'owner'::public.staff_role,
    'manager'::public.staff_role
  ))
);

revoke all on public.settings_events from public, anonymous, authenticated;
grant select on public.settings_events to authenticated;

-- Sets or clears the logo. Owner only. The path must be an upload for this
-- restaurant ({restaurant_id}/logo-{timestamp}.{png|jpg|webp}). Returns the
-- previous path so the caller can delete the old file.
create or replace function app.save_restaurant_logo(p_logo_path text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.staff%rowtype;
  previous text;
begin
  actor := app.billing_actor('owner'::public.staff_role);

  if p_logo_path is not null
    and p_logo_path !~ ('^' || actor.restaurant_id::text || '/logo-[0-9]{10,16}\.(png|jpg|webp)$')
  then
    raise exception 'That is not a logo upload for this restaurant'
      using errcode = '23514';
  end if;

  select logo_path into previous
  from public.restaurants
  where id = actor.restaurant_id
  for update;

  update public.restaurants
  set logo_path = p_logo_path
  where id = actor.restaurant_id;

  if previous is distinct from p_logo_path then
    insert into public.settings_events (restaurant_id, actor_id, action, before, after)
    values (
      actor.restaurant_id,
      actor.user_id,
      case when p_logo_path is null then 'logo_removed' else 'logo_changed' end,
      jsonb_build_object('logo_path', previous),
      jsonb_build_object('logo_path', p_logo_path)
    );
  end if;

  return jsonb_build_object('logo_path', p_logo_path, 'previous', previous);
end;
$$;

revoke all on function app.save_restaurant_logo(text) from public, anonymous;
grant execute on function app.save_restaurant_logo(text) to authenticated;

-- The profile save also sets "Print logo on bill" (null leaves it as is).
drop function app.save_restaurant_profile(text, text, text, text, text, text, text);

CREATE FUNCTION app.save_restaurant_profile(p_name text, p_legal_name text, p_address text, p_phone text, p_gstin text, p_fssai text, p_bill_footer text, p_print_logo boolean DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor public.staff%rowtype;
  clean_name text := nullif(btrim(coalesce(p_name, '')), '');
  clean_legal text := nullif(btrim(coalesce(p_legal_name, '')), '');
  clean_address text := nullif(btrim(coalesce(p_address, '')), '');
  -- Spaces and hyphens are ignored: '+91 98765-43210' is fine.
  clean_phone text := nullif(regexp_replace(coalesce(p_phone, ''), '[[:space:]-]', '', 'g'), '');
  clean_gstin text := nullif(upper(regexp_replace(coalesce(p_gstin, ''), '\s', '', 'g')), '');
  clean_fssai text := nullif(regexp_replace(coalesce(p_fssai, ''), '\s', '', 'g'), '');
  clean_footer text := nullif(btrim(coalesce(p_bill_footer, '')), '');
  saved public.restaurants%rowtype;
  was_printing boolean;
begin
  actor := app.billing_actor('owner'::public.staff_role);

  if clean_name is null or char_length(clean_name) > 80 then
    raise exception 'Enter the restaurant name (up to 80 characters)'
      using errcode = '23514';
  end if;
  if char_length(coalesce(clean_legal, '')) > 120 then
    raise exception 'The legal name is too long' using errcode = '23514';
  end if;
  if char_length(coalesce(clean_address, '')) > 240 then
    raise exception 'The address is too long' using errcode = '23514';
  end if;
  -- An Indian 10-digit mobile number, optionally prefixed +91. Stored as
  -- the 10 digits.
  if clean_phone is not null and clean_phone !~ '^(\+91)?[6-9][0-9]{9}$' then
    raise exception 'Enter a 10-digit Indian mobile number' using errcode = '23514';
  end if;
  clean_phone := right(clean_phone, 10);
  -- 2-digit state code, 10-character PAN, entity number, Z, check character.
  if clean_gstin is not null
    and clean_gstin !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$'
  then
    raise exception 'Enter a valid 15-character GSTIN' using errcode = '23514';
  end if;
  if clean_fssai is not null and clean_fssai !~ '^[0-9]{14}$' then
    raise exception 'Enter a valid 14-digit FSSAI licence number'
      using errcode = '23514';
  end if;
  if char_length(coalesce(clean_footer, '')) > 160 then
    raise exception 'The bill footer is too long' using errcode = '23514';
  end if;

  select print_logo into was_printing
  from public.restaurants
  where id = actor.restaurant_id;

  update public.restaurants
  set
    print_logo = coalesce(p_print_logo, print_logo),
    name = clean_name,
    legal_name = clean_legal,
    address = clean_address,
    phone = clean_phone,
    gstin = clean_gstin,
    fssai_no = clean_fssai,
    bill_footer = clean_footer
  where id = actor.restaurant_id
  returning * into saved;

  if saved.print_logo is distinct from was_printing then
    insert into public.settings_events (restaurant_id, actor_id, action, before, after)
    values (
      actor.restaurant_id,
      actor.user_id,
      'print_logo_changed',
      jsonb_build_object('print_logo', was_printing),
      jsonb_build_object('print_logo', saved.print_logo)
    );
  end if;

  return jsonb_build_object(
    'print_logo', saved.print_logo,
    'name', saved.name,
    'legal_name', saved.legal_name,
    'address', saved.address,
    'phone', saved.phone,
    'gstin', saved.gstin,
    'fssai', saved.fssai_no,
    'bill_footer', saved.bill_footer
  );
end;
$function$;

revoke all on function app.save_restaurant_profile(text, text, text, text, text, text, text, boolean) from public, anonymous;
grant execute on function app.save_restaurant_profile(text, text, text, text, text, text, text, boolean) to authenticated;
