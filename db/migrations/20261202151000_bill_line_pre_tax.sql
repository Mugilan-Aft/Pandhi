-- A stored bill line's amount before discount and GST, derived in Postgres
-- with the same formula the printed receipt uses. The POS shows it for an
-- open bill's lines so they match the menu price and add up to the
-- Subtotal. Generated, so stored totals and tax are untouched.
alter table public.bill_lines
  add column pre_tax_paise bigint
  generated always as (line_total_paise - tax_paise + line_discount_paise) stored;

comment on column public.bill_lines.pre_tax_paise is
  'Line amount before discount and GST (line_total - tax + line_discount).';
