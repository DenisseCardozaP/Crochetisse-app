-- =====================================================================
-- 0017 · Variantes guardadas de un producto
-- Guarda la configuración de materiales de una variante (ej. "Siamés"):
-- qué materiales se cambian/reparten (swaps) y cuáles se agregan (extras),
-- cantidades por pieza. Al producir se elige la variante y se carga sola.
-- La historia no cambia: cada tanda ya guardó lo que realmente consumió.
-- =====================================================================
create table public.product_variants (
  id         uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id),
  name       text not null check (length(btrim(name)) > 0),
  swaps      jsonb not null default '[]'::jsonb check (jsonb_typeof(swaps) = 'array'),
  extras     jsonb not null default '[]'::jsonb check (jsonb_typeof(extras) = 'array'),
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  updated_at timestamptz not null default now()
);
create unique index product_variants_name_uq on public.product_variants (product_id, lower(btrim(name)));
create trigger product_variants_updated_at before update on public.product_variants
  for each row execute function public.set_updated_at();
create trigger audit_product_variants after insert or update or delete on public.product_variants
  for each row execute function public.audit_row_change();

alter table public.product_variants enable row level security;
create policy product_variants_select on public.product_variants for select to authenticated using (public.is_member());
create policy product_variants_insert on public.product_variants for insert to authenticated with check (public.is_member());
create policy product_variants_update on public.product_variants for update to authenticated using (public.is_member()) with check (public.is_member());
create policy product_variants_delete on public.product_variants for delete to authenticated using (public.is_member());
revoke all on public.product_variants from public, anon;
grant select, insert, update, delete on public.product_variants to authenticated;
