begin;

select no_plan();

create function pg_temp.as_role(p_role text, p_sql text)
returns text
language plpgsql
as $$
declare
  outcome text;
begin
  perform set_config(
    'request.jwt.claims',
    json_build_object(
      'sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
      'role', p_role
    )::text,
    true
  );
  execute format('set local role %I', p_role);
  begin
    execute p_sql;
    outcome := 'OK';
  exception
    when others then
      outcome := sqlstate;
  end;
  execute 'reset role';
  return outcome;
end;
$$;

select ok(app.schema_version() >= 1, 'schema version 1 is recorded');

select is(
  app.schema_version(),
  (select max(version) from app.schema_version_log),
  'schema_version() is the highest logged version'
);

insert into app.schema_version_log (version, migration)
values (app.schema_version() + 5, 'test.sql');

select is(
  app.schema_version(),
  (select max(version) from app.schema_version_log),
  'a newer logged version raises schema_version()'
);

select throws_ok(
  $$insert into app.schema_version_log (version, migration) values (0, 'zero.sql')$$,
  '23514',
  null,
  'versions start at 1'
);

select is(
  pg_temp.as_role('authenticated', 'select app.schema_version()'),
  '42501',
  'signed-in users cannot call schema_version() through the Data API'
);

select is(
  pg_temp.as_role('anonymous', 'select app.schema_version()'),
  '42501',
  'anonymous cannot call schema_version()'
);

select is(
  pg_temp.as_role(
    'authenticated',
    $$insert into app.schema_version_log (version, migration) values (999, 'x')$$
  ),
  '42501',
  'signed-in users cannot write the log'
);

select is(
  pg_temp.as_role('authenticated', 'select count(*) from app.schema_version_log'),
  '42501',
  'signed-in users cannot read the log'
);

select * from finish();

rollback;
