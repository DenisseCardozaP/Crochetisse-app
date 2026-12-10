-- =====================================================================
-- 0020 · Pedidos de estambre (con anticipo) y ganancia del estambre solo para el negocio
-- 1) Los pedidos aceptan renglones de estambre de venta: el precio sale de la tabla
--    por cantidad (los escalones cuentan entre colores), el inventario baja y se guarda
--    el costo al ENTREGAR, igual que los productos.
-- 2) La ganancia del estambre de venta (ventas y pedidos) se queda en el negocio:
--    no entra al reparto de la utilidad (la parte tuya sale solo de lo demás).
-- =====================================================================
alter table public.order_lines add column item_id uuid references public.items(id);
do $$
declare c text;
begin
  for c in select conname from pg_constraint
           where conrelid = 'public.order_lines'::regclass and contype = 'c'
             and pg_get_constraintdef(oid) like '%line_type%' loop
    execute format('alter table public.order_lines drop constraint %I', c);
  end loop;
end $$;
alter table public.order_lines
  add constraint order_lines_type_chk check (line_type in ('product', 'packaging', 'custom', 'item')),
  add constraint order_lines_product_chk check ((line_type in ('custom', 'item')) = (product_id is null)),
  add constraint order_lines_item_chk check ((line_type = 'item') = (item_id is not null));

create or replace function public.estimate_lines(p_lines jsonb)
returns jsonb
language plpgsql stable set search_path = public
as $$
declare l jsonb; res jsonb := '[]'::jsonb; v numeric;
begin
  for l in select value from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    if l ->> 'type' = 'custom' then
      v := coalesce((l ->> 'unit_cost')::numeric, 0) * coalesce((l ->> 'qty')::numeric, 0);
    elsif l ->> 'type' = 'item' then
      v := coalesce((l ->> 'qty')::numeric, 0)
           * coalesce((select c.unit_cost_base from public.v_item_cost_current c where c.item_id = (l ->> 'item_id')::uuid), 0);
    elsif l ->> 'product_id' is null then
      v := 0;
    else
      v := public.estimate_line_cost((l ->> 'product_id')::uuid, coalesce((l ->> 'qty')::numeric, 0), l -> 'components');
    end if;
    res := res || to_jsonb(coalesce(v, 0));
  end loop;
  return res;
end;
$$;

-- Vista previa: precio por cantidad de los renglones de estambre (lista alineada con p_lines)
create or replace function public.quote_item_lines(p_lines jsonb)
returns jsonb
language plpgsql stable set search_path = public
as $$
declare
  l jsonb; it public.items%rowtype; res jsonb := '[]'::jsonb;
  v_group_q jsonb := '{}'::jsonb; v_price numeric; v_gq numeric;
begin
  for l in select value from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) where value ->> 'type' = 'item' loop
    select * into it from public.items where id = (l ->> 'item_id')::uuid;
    if found and it.price_group_id is not null then
      v_group_q := jsonb_set(v_group_q, array[it.price_group_id::text],
        to_jsonb(coalesce((v_group_q ->> it.price_group_id::text)::numeric, 0) + coalesce((l ->> 'qty')::numeric, 0)));
    end if;
  end loop;
  for l in select value from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    v_price := null;
    if l ->> 'type' = 'item' then
      select * into it from public.items where id = (l ->> 'item_id')::uuid;
      if found then
        if it.price_group_id is not null then
          v_gq := (v_group_q ->> it.price_group_id::text)::numeric;
          v_price := public.price_for_qty(it.price_group_id, floor(v_gq)::int, public.today_mx(), 'customer');
        else
          v_price := (l ->> 'unit_price')::numeric;
        end if;
      end if;
    end if;
    res := res || case when v_price is null then 'null'::jsonb
                       else jsonb_build_object('unit_price', v_price, 'line_total', round(v_price * coalesce((l ->> 'qty')::numeric, 0), 2)) end;
  end loop;
  return res;
end;
$$;

drop function public.save_order(uuid, text, text, date, text, jsonb, numeric);
create or replace function public.save_order(
  p_order_id uuid, p_customer text, p_phone text, p_due date, p_notes text, p_lines jsonb, p_total numeric default null
) returns uuid
language plpgsql security definer set search_path = public
as $$
declare
  v_id     uuid;
  v_status text;
  l        jsonb;
  comp     jsonb;
  pr       public.products%rowtype;
  v_type   text;
  v_qty    numeric;
  v_price  numeric;
  v_total  numeric := 0;
  v_line   uuid;
  v_n      int := 0;
  v_desc   text;
  ln       public.order_lines%rowtype;
  v_ids    uuid[] := '{}';
  v_w      numeric[] := '{}';
  v_wsum   numeric := 0;
  v_wi     numeric;
  v_alloc  numeric;
  v_done   numeric := 0;
  i        int;
  it       public.items%rowtype;
  v_gq     numeric;
  v_group_q jsonb := '{}'::jsonb;
  v_items_total numeric := 0;
begin
  if not public.is_member() then raise exception 'No tienes permiso para hacer esto.'; end if;
  if p_customer is null or length(btrim(p_customer)) = 0 then raise exception 'Escribe el nombre del cliente.'; end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'El pedido necesita al menos un renglón.';
  end if;
  if p_total is not null and p_total < 0 then raise exception 'El precio del pedido no es válido.'; end if;

  if p_order_id is null then
    insert into public.orders (quote_folio, customer_name, customer_phone, due_date, notes)
    values (public.next_folio('OP'), btrim(p_customer), nullif(btrim(coalesce(p_phone, '')), ''), p_due, p_notes)
    returning id into v_id;
  else
    select status into v_status from public.orders where id = p_order_id for update;
    if not found then raise exception 'Pedido no encontrado.'; end if;
    if v_status not in ('quote', 'confirmed') then
      raise exception 'Un pedido entregado o cancelado ya no se puede modificar.';
    end if;
    v_id := p_order_id;
    delete from public.order_line_components where line_id in (select id from public.order_lines where order_id = v_id);
    delete from public.order_lines where order_id = v_id;
    update public.orders set customer_name = btrim(p_customer), customer_phone = nullif(btrim(coalesce(p_phone, '')), ''),
      due_date = p_due, notes = p_notes where id = v_id;
  end if;

  -- cantidades de estambre de venta por grupo (los escalones cuentan entre colores)
  for l in select value from jsonb_array_elements(p_lines) where value ->> 'type' = 'item' loop
    select * into it from public.items where id = (l ->> 'item_id')::uuid;
    if found and it.price_group_id is not null then
      v_group_q := jsonb_set(v_group_q, array[it.price_group_id::text],
        to_jsonb(coalesce((v_group_q ->> it.price_group_id::text)::numeric, 0) + coalesce((l ->> 'qty')::numeric, 0)));
    end if;
  end loop;

  for l in select value from jsonb_array_elements(p_lines) loop
    v_n := v_n + 1;
    v_type := l ->> 'type';
    v_qty := (l ->> 'qty')::numeric;
    v_price := coalesce((l ->> 'unit_price')::numeric, 0);
    if v_qty is null or v_qty <= 0 then raise exception 'Hay un renglón con cantidad no válida.'; end if;
    if v_price < 0 then raise exception 'Hay un renglón con precio no válido.'; end if;
    if p_total is null and l ->> 'unit_price' is null and v_type <> 'item' then raise exception 'Hay un renglón con precio no válido.'; end if;

    if v_type = 'custom' then
      v_desc := btrim(coalesce(l ->> 'description', ''));
      if v_desc = '' then raise exception 'Un renglón libre necesita descripción.'; end if;
      insert into public.order_lines (order_id, sort_no, line_type, description, qty, unit_price, line_total, custom_unit_cost)
      values (v_id, v_n, 'custom', v_desc, v_qty, v_price, round(v_qty * v_price, 2), coalesce((l ->> 'unit_cost')::numeric, 0))
      returning id into v_line;
    elsif v_type in ('product', 'packaging') then
      select * into pr from public.products where id = (l ->> 'product_id')::uuid;
      if not found then raise exception 'Producto no encontrado.'; end if;
      if v_type = 'packaging' and pr.kind <> 'packaging' then raise exception '"%" no es un empaque.', pr.name; end if;
      if v_type = 'product' and pr.kind = 'packaging' then raise exception '"%" es un empaque: agrégalo como bolsa.', pr.name; end if;
      insert into public.order_lines (order_id, sort_no, line_type, product_id, description, qty, unit_price, line_total)
      values (v_id, v_n, v_type, pr.id, pr.name, v_qty, v_price, round(v_qty * v_price, 2))
      returning id into v_line;
      if v_type = 'product' and l -> 'components' is not null and jsonb_typeof(l -> 'components') = 'array' then
        for comp in select value from jsonb_array_elements(l -> 'components') loop
          if not exists (select 1 from public.products where id = (comp ->> 'component_product_id')::uuid and kind <> 'packaging') then
            raise exception 'Una pieza del ramo no es válida.';
          end if;
          if (comp ->> 'component_product_id')::uuid = pr.id then raise exception 'Un producto no puede llevarse a sí mismo.'; end if;
          insert into public.order_line_components (line_id, component_product_id, qty)
          values (v_line, (comp ->> 'component_product_id')::uuid, (comp ->> 'qty')::numeric);
        end loop;
      end if;
    elsif v_type = 'item' then
      select * into it from public.items where id = (l ->> 'item_id')::uuid;
      if not found then raise exception 'Material no encontrado.'; end if;
      if not it.is_sellable then raise exception '"%" no es un artículo de venta.', it.name; end if;
      if it.price_group_id is not null then
        v_gq := (v_group_q ->> it.price_group_id::text)::numeric;
        v_price := public.price_for_qty(it.price_group_id, floor(v_gq)::int, public.today_mx(), 'customer');
        if v_price is null then raise exception 'El grupo de "%" no tiene precio vigente.', it.name; end if;
      else
        v_price := (l ->> 'unit_price')::numeric;
        if v_price is null or v_price < 0 then raise exception 'Hay un renglón con precio no válido.'; end if;
      end if;
      insert into public.order_lines (order_id, sort_no, line_type, item_id, description, qty, unit_price, line_total)
      values (v_id, v_n, 'item', it.id, concat_ws(' · ', it.name, it.brand, it.color), v_qty, v_price, round(v_qty * v_price, 2))
      returning id into v_line;
      v_items_total := v_items_total + round(v_qty * v_price, 2);
    else
      raise exception 'Tipo de renglón no válido.';
    end if;
    v_total := v_total + round(v_qty * v_price, 2);
  end loop;

  if p_total is not null and exists (select 1 from public.order_lines where order_id = v_id and line_type <> 'item') then
    -- el total del pedido (solo productos y conceptos; el estambre va a su precio por cantidad) se reparte entre los renglones en proporción a su costo estimado
    for ln in select * from public.order_lines where order_id = v_id and line_type <> 'item' order by sort_no loop
      if ln.line_type = 'custom' then
        v_wi := ln.qty * ln.custom_unit_cost;
      else
        v_wi := public.estimate_line_cost(ln.product_id, ln.qty,
                  (select jsonb_agg(jsonb_build_object('component_product_id', c.component_product_id, 'qty', c.qty))
                   from public.order_line_components c where c.line_id = ln.id));
      end if;
      v_ids := v_ids || ln.id;
      v_w := v_w || coalesce(v_wi, 0);
      v_wsum := v_wsum + coalesce(v_wi, 0);
    end loop;
    if v_wsum = 0 then
      v_wsum := 0;
      i := 0;
      for ln in select * from public.order_lines where order_id = v_id and line_type <> 'item' order by sort_no loop
        i := i + 1; v_w[i] := ln.qty; v_wsum := v_wsum + ln.qty;
      end loop;
    end if;
    for i in 1 .. array_length(v_ids, 1) loop
      if i = array_length(v_ids, 1) then v_alloc := p_total - v_done;
      else v_alloc := round(p_total * v_w[i] / v_wsum, 2); end if;
      v_done := v_done + v_alloc;
      update public.order_lines set line_total = v_alloc, unit_price = round(v_alloc / qty, 2) where id = v_ids[i];
    end loop;
    v_total := p_total + v_items_total;
  end if;

  update public.orders set total = v_total where id = v_id;
  return v_id;
end;
$$;

create or replace function public.deliver_order(p_order_id uuid, p_date date default public.today_mx())
returns void
language plpgsql security definer set search_path = public
as $$
declare
  o         public.orders%rowtype;
  l         public.order_lines%rowtype;
  pr        public.products%rowtype;
  v_over    jsonb;
  v_run     uuid;
  v_before_cost  numeric;
  v_before_labor numeric;
  v_avail   numeric;
  v_short   numeric;
  v_take    numeric;
  v_run_cost  numeric;
  v_run_labor numeric;
  v_cost    numeric;
  v_labor   numeric;
  v_rate    numeric;
  v_def_tax numeric;
  v_ver     uuid;
  r         record;
  v_note    text;
  it        public.items%rowtype;
begin
  if not public.is_member() then raise exception 'No tienes permiso para hacer esto.'; end if;
  select * into o from public.orders where id = p_order_id for update;
  if not found then raise exception 'Pedido no encontrado.'; end if;
  if o.status <> 'confirmed' then raise exception 'Solo se entrega un pedido confirmado.'; end if;
  v_note := 'Pedido ' || o.order_folio;
  select coalesce(rate, 0) into v_def_tax from public.tax_rates where is_default limit 1;
  v_def_tax := coalesce(v_def_tax, 0);

  for l in select * from public.order_lines where order_id = p_order_id order by sort_no loop
    if l.line_type = 'custom' then
      v_cost := l.custom_unit_cost; v_labor := 0; v_rate := v_def_tax;
    elsif l.line_type = 'item' then
      select * into it from public.items where id = l.item_id;
      select coalesce(rate, 0) into v_rate from public.tax_rates
        where id = coalesce(it.tax_rate_id, (select id from public.tax_rates where is_default limit 1));
      v_rate := coalesce(v_rate, v_def_tax);
      select unit_cost_base into v_cost from public.v_item_cost_current where item_id = it.id;
      v_cost := coalesce(v_cost, 0); v_labor := 0;
      insert into public.stock_movements (item_id, qty_base, unit_cost, kind, moved_on, ref_id, note)
      values (it.id, -l.qty, v_cost, 'sale', p_date, o.id, v_note);
    else
      select * into pr from public.products where id = l.product_id;
      select coalesce(rate, 0) into v_rate from public.tax_rates
        where id = coalesce(pr.tax_rate_id, (select id from public.tax_rates where is_default limit 1));
      v_rate := coalesce(v_rate, v_def_tax);

      if l.line_type = 'packaging' then
        v_cost := coalesce((public.product_cost(pr.id, p_date) ->> 'total')::numeric, 0);
        v_labor := 0;
        select id into v_ver from public.product_versions
          where product_id = pr.id and valid_from <= p_date order by valid_from desc, version_no desc limit 1;
        for r in select cm.item_id, cm.qty, cm.waste_pct from public.product_components cm
                 where cm.version_id = v_ver and cm.item_id is not null loop
          insert into public.stock_movements (item_id, qty_base, unit_cost, kind, moved_on, ref_id, note)
          values (r.item_id, -round(l.qty * r.qty * (1 + r.waste_pct), 4),
                  (select unit_cost_base from public.v_item_cost_current where item_id = r.item_id),
                  'sale', p_date, o.id, 'Empaque de ' || v_note);
        end loop;
      else
        select coalesce(jsonb_agg(jsonb_build_object('component_product_id', c.component_product_id, 'qty', c.qty)), null)
          into v_over from public.order_line_components c where c.line_id = l.id;
        if v_over is not null then
          -- ramo personalizado: siempre se arma con sus piezas (de existencia o tejidas)
          v_run := public.produce_product(pr.id, l.qty, p_date, v_note || ' (personalizado)', null, v_over);
          select unit_cost, round(labor_cost / qty, 4) into v_run_cost, v_run_labor from public.production_runs where id = v_run;
          v_cost := v_run_cost; v_labor := v_run_labor;
        else
          v_before_cost := public.product_unit_cost_now(pr.id, p_date);
          v_before_labor := public.product_labor_unit_now(pr.id, p_date);
          v_avail := greatest(public.product_stock(pr.id), 0);
          v_take := least(v_avail, l.qty);
          v_short := l.qty - v_take;
          v_cost := v_before_cost; v_labor := v_before_labor;
          if v_short > 0 then
            v_run := public.produce_product(pr.id, v_short, p_date, v_note);
            select unit_cost, round(labor_cost / qty, 4) into v_run_cost, v_run_labor from public.production_runs where id = v_run;
            v_cost  := round((v_take * v_before_cost + v_short * v_run_cost) / l.qty, 4);
            v_labor := round((v_take * v_before_labor + v_short * v_run_labor) / l.qty, 4);
          end if;
        end if;
        insert into public.product_stock_movements (product_id, qty, unit_cost, kind, moved_on, ref_id, note)
        values (pr.id, -l.qty, v_cost, 'sale', p_date, o.id, v_note);
      end if;
    end if;
    update public.order_lines set unit_cost = coalesce(v_cost, 0), unit_labor = coalesce(v_labor, 0),
      tax_rate = v_rate, tax_amount = round(l.line_total - l.line_total / (1 + v_rate), 2)
    where id = l.id;
  end loop;

  update public.orders set status = 'delivered', delivered_on = p_date where id = p_order_id;
end;
$$;

create or replace view public.v_order_summary with (security_invoker = true) as
select o.id, o.quote_folio, o.order_folio, o.status, o.customer_name, o.customer_phone, o.notes, o.due_date,
  o.total, o.confirmed_on, o.delivered_on, o.cancelled_on, o.created_at,
  coalesce(p.paid, 0) as paid,
  o.total - coalesce(p.paid, 0) as balance,
  coalesce(p.fees, 0) as fees,
  (o.status = 'delivered' and o.total - coalesce(p.paid, 0) <= 0) as concretized,
  case when o.status = 'delivered' and o.total - coalesce(p.paid, 0) <= 0
       then greatest(o.delivered_on, coalesce(p.last_paid, o.delivered_on)) end as concretized_on,
  case when o.status = 'delivered' then c.cogs end as cost_real,
  case when o.status = 'delivered' then c.labor end as labor_real,
  e.est as cost_estimated
from public.orders o
left join lateral (
  select sum(case kind when 'payment' then amount else -amount end) as paid,
         sum(fee) as fees, max(paid_on) as last_paid
  from public.order_payments where order_id = o.id
) p on true
left join lateral (
  select sum(qty * unit_cost) as cogs, sum(qty * unit_labor) as labor from public.order_lines where order_id = o.id
) c on true
left join lateral (
  select sum(case when ol.line_type = 'custom' then ol.qty * ol.custom_unit_cost
                  when ol.line_type = 'item' then ol.qty * coalesce((select c.unit_cost_base from public.v_item_cost_current c where c.item_id = ol.item_id), 0)
                  else public.estimate_line_cost(ol.product_id, ol.qty,
                         (select jsonb_agg(jsonb_build_object('component_product_id', oc.component_product_id, 'qty', oc.qty))
                          from public.order_line_components oc where oc.line_id = ol.id)) end) as est
  from public.order_lines ol where ol.order_id = o.id
) e on true;

-- Ganancia del estambre de venta por hecho (se queda en el negocio)
create or replace view public.v_earning_facts as
-- ventas de bazar / directas (no anuladas)
select s.sale_date as fact_date, 'sale'::text as kind,
       coalesce(e.name, 'Venta directa') as label, s.id as ref_id,
       s.total as gross, s.card_fee as fees,
       coalesce(l.cogs, 0) as cogs, coalesce(l.labor, 0) as labor,
       0::numeric as expense_event, 0::numeric as expense_other, 0::numeric as shrink, 0::numeric as internal_margin,
       (coalesce(y.g, 0) - coalesce(y.c, 0)) - case when s.total > 0 then s.card_fee * coalesce(y.g, 0) / s.total else 0 end as yarn_profit
from public.sales s
left join public.events e on e.id = s.event_id
left join lateral (
  select sum(qty * unit_cost) as cogs, sum(qty * unit_labor) as labor from public.sale_lines where sale_id = s.id
) l on true
left join lateral (
  select sum(line_total) as g, sum(qty * unit_cost) as c from public.sale_lines where sale_id = s.id and line_type = 'item'
) y on true
where not exists (select 1 from public.sale_voids v where v.sale_id = s.id)
union all
-- pedidos concretados (entregados y pagados completos)
select o.concretized_on, 'order', coalesce(o.order_folio, o.quote_folio) || ' · ' || o.customer_name, o.id,
       o.total, o.fees, coalesce(o.cost_real, 0), coalesce(o.labor_real, 0), 0, 0, 0, 0,
       (coalesce(y.g, 0) - coalesce(y.c, 0)) - case when o.total > 0 then o.fees * coalesce(y.g, 0) / o.total else 0 end
from public.v_order_summary o
left join lateral (
  select sum(line_total) as g, sum(qty * unit_cost) as c from public.order_lines where order_id = o.id and line_type = 'item'
) y on true
where o.concretized
union all
-- costo de mesa de cada bazar
select e.event_date, 'table_cost', 'Mesa: ' || e.name, e.id, 0, 0, 0, 0, e.table_cost, 0, 0, 0, 0
from public.events e where e.table_cost > 0
union all
-- gastos (no anulados)
select x.expense_date, 'expense', x.category || coalesce(': ' || x.description, ''), x.id,
       0, 0, 0, 0,
       case when x.event_id is not null then x.amount else 0 end,
       case when x.event_id is null then x.amount else 0 end, 0, 0, 0
from public.expenses x
where not exists (select 1 from public.expense_voids v where v.expense_id = x.id)
union all
-- mermas: ajustes de inventario de insumos
select m.moved_on, 'shrink', 'Ajuste de insumo: ' || coalesce(m.note, ''), m.id,
       0, 0, 0, 0, 0, 0, greatest(-(m.qty_base * coalesce(m.unit_cost, 0)), 0), 0, 0
from public.stock_movements m where m.kind = 'adjustment'
union all
-- mermas: ajustes de producto terminado
select m.moved_on, 'shrink', 'Ajuste de producto: ' || coalesce(m.note, ''), m.id,
       0, 0, 0, 0, 0, 0, greatest(-(m.qty * coalesce(m.unit_cost, 0)), 0), 0, 0
from public.product_stock_movements m where m.kind = 'adjustment'
union all
-- estambre pasado a producción: ganancia interna (informativa)
select t.transfer_date, 'yarn_transfer', 'Estambre a producción', t.id,
       0, 0, 0, 0, 0, 0, 0,
       t.qty_madejas * (t.price_per_madeja - coalesce(t.from_cost_per_madeja, t.price_per_madeja)), 0
from public.yarn_transfers t;



drop function public.earnings_periods(text, date, date);
create or replace function public.earnings_periods(
  p_grain text, p_from date, p_to date
) returns table (
  period_start date, period_end date,
  gross numeric, fees numeric, net_sales numeric, cogs numeric, labor numeric, materials numeric,
  expense_event numeric, expense_other numeric, shrink numeric,
  utility numeric, her_share numeric, business_share numeric, withdrawal_due numeric,
  withdrawn numeric, internal_margin numeric, yarn_profit numeric
)
language plpgsql stable security definer set search_path = public
as $$
#variable_conflict use_column
declare v_pct numeric;
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede ver las ganancias.'; end if;
  if p_grain not in ('quincena', 'month', 'year') then raise exception 'Periodo inválido: %', p_grain; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Rango de fechas inválido.'; end if;

  select business_share_pct into v_pct from public.business_settings
  where effective_from <= p_to order by effective_from desc limit 1;
  if v_pct is null then
    select business_share_pct into v_pct from public.business_settings order by effective_from limit 1;
  end if;

  return query
  with f as (
    select case when extract(day from fact_date) <= 15 then date_trunc('month', fact_date)::date
                else (date_trunc('month', fact_date) + interval '15 days')::date end as q,
           gross, fees, cogs, labor, expense_event, expense_other, shrink, internal_margin, yarn_profit, 0::numeric as wd
    from public.v_earning_facts where fact_date between p_from and p_to
    union all
    select case when extract(day from w.taken_on) <= 15 then date_trunc('month', w.taken_on)::date
                else (date_trunc('month', w.taken_on) + interval '15 days')::date end,
           0, 0, 0, 0, 0, 0, 0, 0, 0, w.amount
    from public.withdrawals w
    where w.taken_on between p_from and p_to
      and not exists (select 1 from public.withdrawal_voids v where v.withdrawal_id = w.id)
  ),
  qn as (
    select q, sum(gross) g, sum(fees) fe, sum(cogs) c, sum(labor) l, sum(expense_event) ee, sum(expense_other) eo,
           sum(shrink) sh, sum(internal_margin) im, sum(yarn_profit) yp, sum(wd) wd
    from f group by q
  ),
  qc as (
    select q, g, fe, c, l, ee, eo, sh, im, yp, wd,
           (g - fe - c - ee - eo - sh) as u,
           round(greatest(g - fe - c - ee - eo - sh - greatest(yp, 0), 0) * (1 - v_pct), 2) as hs
    from qn
  ),
  grp as (
    select case p_grain when 'quincena' then q
                        when 'month' then date_trunc('month', q)::date
                        else date_trunc('year', q)::date end as ps,
           g, fe, c, l, ee, eo, sh, im, yp, wd, u, hs,
           greatest(g - fe - c - ee - eo - sh, 0) as pool
    from qc
  )
  select ps,
    case p_grain when 'quincena' then (case when extract(day from ps) = 1 then ps + 14
                                            else (date_trunc('month', ps) + interval '1 month - 1 day')::date end)
                 when 'month' then (ps + interval '1 month - 1 day')::date
                 else (ps + interval '1 year - 1 day')::date end,
    round(sum(g), 2), round(sum(fe), 2), round(sum(g) - sum(fe), 2),
    round(sum(c), 2), round(sum(l), 2), round(sum(c) - sum(l), 2),
    round(sum(ee), 2), round(sum(eo), 2), round(sum(sh), 2),
    round(sum(u), 2), round(sum(hs), 2), round(sum(pool) - sum(hs), 2),
    round(sum(l) + sum(hs), 2), round(sum(wd), 2), round(sum(im), 2), round(sum(yp), 2)
  from grp group by ps order by ps;
end;
$$;

revoke all on function public.quote_item_lines(jsonb) from public, anon;
grant execute on function public.quote_item_lines(jsonb) to authenticated;
revoke all on function public.save_order(uuid, text, text, date, text, jsonb, numeric) from public, anon;
grant execute on function public.save_order(uuid, text, text, date, text, jsonb, numeric) to authenticated;
revoke all on function public.earnings_periods(text, date, date) from public, anon;
grant execute on function public.earnings_periods(text, date, date) to authenticated;
