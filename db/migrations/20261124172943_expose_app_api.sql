-- The hosted Data API only serves schemas listed on the authenticator role.
-- config.toml covers the local stack; this keeps a hosted project in step.

alter role authenticator set pgrst.db_schemas = 'public, graphql_public, app';

notify pgrst, 'reload config';

grant usage on schema app to anon, authenticated, service_role;
