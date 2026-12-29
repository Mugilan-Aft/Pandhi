-- bill_lines.pre_tax_paise is generated from three NOT NULL columns
-- ((line_total_paise - tax_paise) + line_discount_paise), so it is never
-- null. Declare it, so the generated TypeScript types say so too (they were
-- hand-edited to `number` while type generation needed Docker).
alter table public.bill_lines alter column pre_tax_paise set not null;
