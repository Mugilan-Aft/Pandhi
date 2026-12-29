-- Database schema version for desktop updates (docs/desktop-updates.md).
--
-- Each app build carries REQUIRED_SCHEMA (src/lib/schema-version.ts). The
-- local server refuses to run on an older database, and a till is offered an
-- update only when the release's requiredSchema is not newer than this.
--
-- Additive: one table and one function. Not tenant data, so no
-- restaurant_id: there is one schema for every restaurant. Row level security
-- is on with no policy, so the Data API roles cannot read or write it; the
-- server reads it as the database owner through app.schema_version().
--
-- A migration the app depends on ends with
--   insert into app.schema_version_log (version, migration)
--   values (N, '<file name>') on conflict do nothing;
-- and the same commit sets REQUIRED_SCHEMA = N.

create table app.schema_version_log (
  version integer primary key check (version > 0),
  migration text not null check (length(migration) between 1 and 200),
  applied_at timestamptz not null default now()
);

comment on table app.schema_version_log is
  'Schema versions applied to this database. app.schema_version() is the highest. Append only.';

alter table app.schema_version_log enable row level security;
revoke all on table app.schema_version_log from public, anonymous, authenticated;

create function app.schema_version()
  returns integer
  language sql
  stable
  security definer
  set search_path to ''
as $function$
  select coalesce(max(version), 0) from app.schema_version_log;
$function$;

comment on function app.schema_version() is
  'Highest schema version applied (0 when none). Compared with each build''s REQUIRED_SCHEMA.';

revoke all on function app.schema_version() from public, anonymous, authenticated;

insert into app.schema_version_log (version, migration)
values (1, '20261214100000_schema_version.sql')
on conflict do nothing;
