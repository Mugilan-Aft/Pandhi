-- Rate counters are written only by app.consume_customer_rate.
-- No client policy: anon and authenticated cannot read or change them.

alter table app.customer_rate_buckets enable row level security;
alter table app.customer_rate_buckets force row level security;

revoke all on table app.customer_rate_buckets from public, anon, authenticated;
