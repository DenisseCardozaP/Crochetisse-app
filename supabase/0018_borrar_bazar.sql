-- =====================================================================
-- 0018 · Borrar un bazar creado por error o de prueba (solo la dueña)
-- Solo se puede si el bazar NO tiene ventas (ni siquiera anuladas):
-- con ventas el historial se conserva y la salida es poner la mesa en 0
-- y cerrar el bazar. Borra también su lista de precios y piezas.
-- =====================================================================
create or replace function public.delete_event(p_event_id uuid)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede borrar bazares.'; end if;
  if not exists (select 1 from public.events where id = p_event_id) then
    raise exception 'Bazar no encontrado.';
  end if;
  if exists (select 1 from public.sales where event_id = p_event_id) then
    raise exception 'Este bazar ya tiene ventas registradas y no se puede borrar. Pon la mesa en 0 en "Datos del bazar" y ciérralo.';
  end if;
  delete from public.event_products where event_id = p_event_id;
  delete from public.events where id = p_event_id;
end;
$$;
revoke all on function public.delete_event(uuid) from public, anon;
grant execute on function public.delete_event(uuid) to authenticated;
