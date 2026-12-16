-- =====================================================================
-- Precio sugerido de PEDIDOS = el mismo que el de PRODUCTOS
-- Requiere 0001 a 0020. Córrelo UNA sola vez.
--
-- Antes, Pedidos calculaba su sugerido con una fórmula aparte (solo ajustes generales).
-- Ahora, por cada producto del pedido se usa lo MISMO que Productos:
--   * el IVA del producto, su ganancia propia (si tiene), su método y su redondeo,
--   * la comisión de tarjeta si en tus ajustes "se pasa al precio",
--   * el costo REAL del renglón (si cambiaste colores o materiales, ese costo manda).
-- Cada pieza se redondea como en Productos y se multiplica por la cantidad.
-- Los conceptos extra (renglones libres) se suman a costo con tu ganancia general.
-- El estambre no entra aquí (se cobra por su tabla de precios).
-- La casilla "Incluir comisión de tarjeta" sigue existiendo: agrega la comisión
-- cuando todavía no está incluida por tus ajustes.
-- =====================================================================
begin;

-- Fórmula única: de un costo a un precio sugerido (con los ajustes de un producto si se da)
create or replace function public.suggest_price_core(
  p_cost numeric, p_on date, p_product_id uuid default null, p_include_card boolean default false
) returns numeric
language plpgsql stable set search_path = public
as $$
declare
  p          public.products%rowtype;
  s          public.business_settings%rowtype;
  v_method   text;
  v_pct      numeric;
  v_iva      numeric;
  v_iva_fee  numeric;
  v_card     record;
  v_c_eff    numeric := 0;
  v_isr_eff  numeric := 0;
  v_den      numeric;
  v_ex       numeric;
  v_gross    numeric;
  v_final    numeric;
begin
  select * into s from public.business_settings where effective_from <= p_on order by effective_from desc limit 1;
  if not found then raise exception 'No hay configuración del negocio vigente.'; end if;

  if p_product_id is not null then select * into p from public.products where id = p_product_id; end if;

  v_method := coalesce(p.pricing_method_override, s.pricing_method);
  v_pct    := coalesce(p.profit_pct_override, s.default_profit_pct);
  if v_method = 'margin' and v_pct >= 1 then
    raise exception 'Con margen, la ganancia debe ser menor a 100%%.';
  end if;

  select rate into v_iva from public.tax_rates
  where id = coalesce(p.tax_rate_id, (select id from public.tax_rates where is_default limit 1));
  v_iva := coalesce(v_iva, 0);
  select coalesce(rate, 0.16) into v_iva_fee from public.tax_rates where code = 'IVA16';

  select r.pct, r.vat_on_fee, r.passes_to_price into v_card
  from public.payment_method_rates r join public.payment_methods m on m.id = r.payment_method_id
  where m.kind = 'card' and r.valid_from <= p_on order by r.valid_from desc, r.created_at desc limit 1;
  if found and p_include_card then
    v_c_eff := v_card.pct * (1 + case when v_card.vat_on_fee then v_iva_fee else 0 end);
  end if;

  if s.isr_enabled then v_isr_eff := s.isr_pct / (1 + v_iva); end if;
  v_den := 1 - v_c_eff - v_isr_eff;
  if v_den <= 0 then raise exception 'La comisión y el ISR juntos no pueden llegar al 100%%.'; end if;

  if v_method = 'margin' then v_ex := p_cost / (1 - v_pct);
  else v_ex := p_cost * (1 + v_pct); end if;
  v_gross := v_ex * (1 + v_iva) / v_den;
  v_final := case s.rounding_mode
    when 'nearest' then round(v_gross / s.rounding_step) * s.rounding_step
    when 'up' then ceil(v_gross / s.rounding_step) * s.rounding_step
    else round(v_gross, 2) end;
  return round(v_final, 2);
end;
$$;

-- Sugerido de un costo con los ajustes generales (conceptos libres); misma forma de respuesta que antes
create or replace function public.suggest_price_for_cost(
  p_cost numeric, p_on date default public.today_mx(), p_include_card boolean default false
) returns jsonb
language plpgsql stable set search_path = public
as $$
declare s public.business_settings%rowtype; v_iva numeric;
begin
  select * into s from public.business_settings where effective_from <= p_on order by effective_from desc limit 1;
  select coalesce(rate, 0) into v_iva from public.tax_rates where is_default limit 1;
  return jsonb_build_object('cost', p_cost, 'suggested_price', public.suggest_price_core(p_cost, p_on, null, p_include_card),
                            'method', s.pricing_method, 'profit_pct', s.default_profit_pct, 'iva_rate', coalesce(v_iva, 0));
end;
$$;

-- Sugerido de un pedido: suma de lo que sugiere Productos por cada pieza + conceptos libres
create or replace function public.suggest_order_price(p_lines jsonb, p_include_card boolean default false)
returns jsonb
language plpgsql stable set search_path = public
as $$
declare
  v_costs   jsonb := public.estimate_lines(p_lines);
  l         jsonb;
  i         int := 0;
  v_qty     numeric;
  v_cost    numeric;
  v_all     numeric := 0;
  v_concept numeric := 0;
  v_total   numeric := 0;
begin
  for l in select value from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    v_cost := coalesce((v_costs ->> i)::numeric, 0);
    i := i + 1;
    if l ->> 'type' = 'item' then continue; end if;
    v_all := v_all + v_cost;
    if l ->> 'type' = 'custom' then
      v_concept := v_concept + v_cost;
    elsif l ->> 'product_id' is not null then
      v_qty := coalesce((l ->> 'qty')::numeric, 0);
      if v_qty > 0 then
        v_total := v_total + public.suggest_price_core(v_cost / v_qty, public.today_mx(), (l ->> 'product_id')::uuid, p_include_card) * v_qty;
      end if;
    end if;
  end loop;
  if v_concept > 0 then
    v_total := v_total + public.suggest_price_core(v_concept, public.today_mx(), null, p_include_card);
  end if;
  return jsonb_build_object('cost', v_all, 'suggested_price', round(v_total, 2));
end;
$$;

revoke all on function public.suggest_price_core(numeric, date, uuid, boolean) from public, anon;
grant execute on function public.suggest_price_core(numeric, date, uuid, boolean) to authenticated;
revoke all on function public.suggest_price_for_cost(numeric, date, boolean) from public, anon;
revoke all on function public.suggest_order_price(jsonb, boolean) from public, anon;
grant execute on function public.suggest_price_for_cost(numeric, date, boolean) to authenticated;
grant execute on function public.suggest_order_price(jsonb, boolean) to authenticated;

commit;
