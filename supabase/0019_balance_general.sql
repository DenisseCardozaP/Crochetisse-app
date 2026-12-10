-- =====================================================================
-- 0019 · Balance general: deudas que debo, equipo y herramientas
-- "Debo": lo que el negocio le debe a otras personas, con pagos.
-- "Equipo": herramientas con un valor estimado (puede ser aproximado).
-- Balance general = lo que tengo (dinero, por cobrar, inventario, equipo)
--                   - lo que debo = lo que vale el negocio (capital).
-- Todo solo para la dueña.
-- =====================================================================
create table public.payables (
  id          uuid primary key default gen_random_uuid(),
  creditor    text not null check (length(btrim(creditor)) > 0),
  concept     text,
  amount      numeric(14,2) not null check (amount > 0),
  owed_on     date not null default public.today_mx(),
  due_date    date,
  note        text,
  client_uuid uuid unique,
  created_at  timestamptz not null default now(),
  created_by  uuid default auth.uid()
);
create table public.payable_voids (
  payable_id uuid primary key references public.payables(id),
  reason     text,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create table public.equipment (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (length(btrim(name)) > 0),
  est_value  numeric(14,2) not null check (est_value >= 0),
  note       text,
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  updated_at timestamptz not null default now()
);

do $$
declare t text;
begin
  foreach t in array array['payables', 'payable_voids'] loop
    execute format('create trigger %I before update or delete on public.%I for each row execute function public.prevent_modification()', t || '_immutable', t);
  end loop;
  foreach t in array array['payables', 'payable_voids', 'equipment'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row_change()', 'audit_' || t, t);
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $$;

-- Los pagos de deudas viven en money_movements (monto negativo, kind payable_payment)
alter table public.money_movements add column payable_id uuid references public.payables(id);
do $$
declare c text;
begin
  for c in select conname from pg_constraint where conrelid = 'public.money_movements'::regclass and contype = 'c' loop
    execute format('alter table public.money_movements drop constraint %I', c);
  end loop;
end $$;
alter table public.money_movements
  add constraint money_movements_kind_chk check (kind in ('opening', 'contribution', 'other_in', 'other_out', 'receivable_payment', 'payable_payment')),
  add constraint money_movements_amount_chk check (amount <> 0),
  add constraint money_movements_rec_chk check ((kind = 'receivable_payment') = (receivable_id is not null)),
  add constraint money_movements_pay_chk check ((kind = 'payable_payment') = (payable_id is not null)),
  add constraint money_movements_sign_chk check (
    kind = 'opening'
    or (kind in ('contribution', 'other_in', 'receivable_payment') and amount > 0)
    or (kind in ('other_out', 'payable_payment') and amount < 0));

create or replace function public.add_payable(
  p_creditor text, p_amount numeric, p_concept text default null, p_owed_on date default public.today_mx(),
  p_due_date date default null, p_note text default null, p_received_cash boolean default false, p_client_uuid uuid default null
) returns uuid
language plpgsql security definer set search_path = public
as $$
declare v_id uuid; v_d0 date;
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede manejar el dinero del negocio.'; end if;
  if p_client_uuid is not null then
    select id into v_id from public.payables where client_uuid = p_client_uuid;
    if found then return v_id; end if;
  end if;
  if p_creditor is null or length(btrim(p_creditor)) = 0 then raise exception 'Escribe a quién le debes.'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'El monto debe ser mayor a 0.'; end if;
  insert into public.payables (creditor, concept, amount, owed_on, due_date, note, client_uuid)
  values (btrim(p_creditor), nullif(btrim(coalesce(p_concept, '')), ''), round(p_amount, 2), p_owed_on, p_due_date, p_note, p_client_uuid)
  returning id into v_id;
  if p_received_cash then
    v_d0 := public.opening_date();
    if v_d0 is null then raise exception 'Primero captura el saldo inicial del negocio.'; end if;
    if p_owed_on < v_d0 then raise exception 'La fecha es anterior al saldo inicial (%): ese dinero ya va dentro del saldo.', v_d0; end if;
    insert into public.money_movements (moved_on, kind, amount, note)
    values (p_owed_on, 'other_in', round(p_amount, 2), 'Préstamo de ' || btrim(p_creditor));
  end if;
  return v_id;
end;
$$;

create or replace function public.pay_payable(
  p_payable_id uuid, p_amount numeric, p_date date default public.today_mx(), p_note text default null, p_client_uuid uuid default null
) returns uuid
language plpgsql security definer set search_path = public
as $$
declare v_id uuid; v_owed numeric; v_paid numeric; v_d0 date;
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede manejar el dinero del negocio.'; end if;
  if p_client_uuid is not null then
    select id into v_id from public.money_movements where client_uuid = p_client_uuid;
    if found then return v_id; end if;
  end if;
  select amount into v_owed from public.payables r
  where r.id = p_payable_id and not exists (select 1 from public.payable_voids v where v.payable_id = r.id);
  if v_owed is null then raise exception 'Esa deuda no existe o está anulada.'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'El monto debe ser mayor a 0.'; end if;
  select coalesce(-sum(m.amount), 0) into v_paid from public.money_movements m
  where m.payable_id = p_payable_id and not exists (select 1 from public.money_movement_voids v where v.movement_id = m.id);
  if p_amount > v_owed - v_paid then
    raise exception 'El pago (%) es mayor a lo que falta por pagar (%).', p_amount, v_owed - v_paid;
  end if;
  v_d0 := public.opening_date();
  if v_d0 is null then raise exception 'Primero captura el saldo inicial del negocio.'; end if;
  if p_date < v_d0 then
    raise exception 'La fecha es anterior al saldo inicial (%): no contaría.', v_d0;
  end if;
  insert into public.money_movements (moved_on, kind, amount, payable_id, note, client_uuid)
  values (p_date, 'payable_payment', -round(p_amount, 2), p_payable_id, p_note, p_client_uuid)
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.void_payable(p_id uuid, p_reason text default null)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede manejar el dinero del negocio.'; end if;
  if not exists (select 1 from public.payables where id = p_id) then raise exception 'Deuda no encontrada.'; end if;
  if exists (select 1 from public.payable_voids where payable_id = p_id) then raise exception 'Esa deuda ya estaba anulada.'; end if;
  if exists (select 1 from public.money_movements m where m.payable_id = p_id
             and not exists (select 1 from public.money_movement_voids v where v.movement_id = m.id)) then
    raise exception 'Esa deuda ya tiene pagos: anula primero esos pagos.';
  end if;
  insert into public.payable_voids (payable_id, reason) values (p_id, p_reason);
end;
$$;

create or replace function public.list_payables()
returns table (id uuid, creditor text, concept text, amount numeric, owed_on date, due_date date, note text, paid numeric, balance numeric, voided boolean)
language plpgsql stable security definer set search_path = public
as $$
#variable_conflict use_column
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede manejar el dinero del negocio.'; end if;
  return query
  select r.id, r.creditor, r.concept, r.amount, r.owed_on, r.due_date, r.note,
         c.paid, r.amount - c.paid,
         exists (select 1 from public.payable_voids v where v.payable_id = r.id)
  from public.payables r
  cross join lateral (
    select coalesce(-sum(m.amount), 0) as paid from public.money_movements m
    where m.payable_id = r.id and not exists (select 1 from public.money_movement_voids v where v.movement_id = m.id)
  ) c
  order by r.owed_on desc, r.created_at desc;
end;
$$;

-- list_money_movements ahora también muestra a quién se le pagó
drop function public.list_money_movements();
create or replace function public.list_money_movements()
returns table (id uuid, moved_on date, kind text, amount numeric, receivable_id uuid, debtor text, note text, voided boolean, creditor text)
language plpgsql stable security definer set search_path = public
as $$
#variable_conflict use_column
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede manejar el dinero del negocio.'; end if;
  return query
  select m.id, m.moved_on, m.kind, m.amount, m.receivable_id, r.debtor, m.note,
         exists (select 1 from public.money_movement_voids v where v.movement_id = m.id), p.creditor
  from public.money_movements m
  left join public.receivables r on r.id = m.receivable_id
  left join public.payables p on p.id = m.payable_id
  order by m.moved_on desc, m.created_at desc;
end;
$$;

-- money_position: ahora resta los pagos de deudas y muestra lo que aún se debe
drop function public.money_position(date);
create or replace function public.money_position(p_to date default public.today_mx())
returns table (
  opening_date date, opening numeric,
  sales_in numeric, orders_in numeric, contributions_in numeric, other_in numeric, collections_in numeric,
  purchases_out numeric, expenses_out numeric, tables_out numeric, withdrawals_out numeric, other_out numeric,
  balance numeric,
  orders_receivable numeric, receivables_open numeric, projected numeric, inventory_value numeric,
  payable_payments_out numeric, payables_open numeric
)
language plpgsql stable security definer set search_path = public
as $$
#variable_conflict use_column
declare
  d0 date; v_open numeric := 0;
  v_s numeric; v_o numeric; v_c numeric; v_oi numeric; v_col numeric;
  v_p numeric; v_e numeric; v_t numeric; v_w numeric; v_oo numeric;
  v_or numeric; v_ro numeric; v_inv numeric; v_pp numeric; v_pay numeric;
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede manejar el dinero del negocio.'; end if;
  d0 := public.opening_date();
  if d0 is not null then
    select m.amount into v_open from public.money_movements m
    where m.kind = 'opening' and not exists (select 1 from public.money_movement_voids v where v.movement_id = m.id);
  end if;
  d0 := coalesce(d0, date '1900-01-01');

  select coalesce(sum(s.total - s.card_fee), 0) into v_s from public.sales s
   where s.sale_date between d0 and p_to and not exists (select 1 from public.sale_voids v where v.sale_id = s.id);
  select coalesce(sum(case when p.kind = 'payment' then p.amount - p.fee else -p.amount end), 0) into v_o
   from public.order_payments p where p.paid_on between d0 and p_to;
  select
    coalesce(sum(m.amount) filter (where m.kind = 'contribution'), 0),
    coalesce(sum(m.amount) filter (where m.kind = 'other_in'), 0),
    coalesce(sum(m.amount) filter (where m.kind = 'receivable_payment'), 0),
    coalesce(-sum(m.amount) filter (where m.kind = 'other_out'), 0),
    coalesce(-sum(m.amount) filter (where m.kind = 'payable_payment'), 0)
   into v_c, v_oi, v_col, v_oo, v_pp
   from public.money_movements m
   where m.kind <> 'opening' and m.moved_on between d0 and p_to
     and not exists (select 1 from public.money_movement_voids v where v.movement_id = m.id);
  select coalesce(sum(p.total_paid), 0) into v_p from public.purchases p
   where p.purchase_date between d0 and p_to and not exists (select 1 from public.purchase_voids v where v.purchase_id = p.id);
  select coalesce(sum(x.amount), 0) into v_e from public.expenses x
   where x.expense_date between d0 and p_to and not exists (select 1 from public.expense_voids v where v.expense_id = x.id);
  select coalesce(sum(e.table_cost), 0) into v_t from public.events e where e.event_date between d0 and p_to;
  select coalesce(sum(w.amount), 0) into v_w from public.withdrawals w
   where w.taken_on between d0 and p_to and not exists (select 1 from public.withdrawal_voids v where v.withdrawal_id = w.id);

  select coalesce(sum(o.balance), 0) into v_or from public.v_order_summary o where o.status in ('confirmed', 'delivered') and o.balance > 0;
  select coalesce(sum(r.amount - c.collected), 0) into v_ro
   from public.receivables r
   cross join lateral (select coalesce(sum(m.amount), 0) as collected from public.money_movements m
     where m.receivable_id = r.id and not exists (select 1 from public.money_movement_voids v where v.movement_id = m.id)) c
   where not exists (select 1 from public.receivable_voids v where v.receivable_id = r.id);
  select coalesce(sum(r.amount - c.paid), 0) into v_pay
   from public.payables r
   cross join lateral (select coalesce(-sum(m.amount), 0) as paid from public.money_movements m
     where m.payable_id = r.id and not exists (select 1 from public.money_movement_voids v where v.movement_id = m.id)) c
   where not exists (select 1 from public.payable_voids v where v.payable_id = r.id);
  select coalesce(sum(s.stock_qty * c.unit_cost_base), 0) + coalesce((
           select sum(ps.stock_qty * coalesce(public.product_unit_cost_now(ps.product_id), 0))
           from public.v_product_stock ps where ps.stock_qty > 0), 0)
   into v_inv
   from public.v_item_stock s join public.v_item_cost_current c on c.item_id = s.item_id where s.stock_qty > 0;

  return query select
    case when d0 = date '1900-01-01' then null else d0 end, v_open,
    round(v_s, 2), round(v_o, 2), v_c, v_oi, v_col,
    round(v_p, 2), round(v_e, 2), round(v_t, 2), round(v_w, 2), v_oo,
    round(v_open + v_s + v_o + v_c + v_oi + v_col - v_p - v_e - v_t - v_w - v_oo - v_pp, 2),
    round(v_or, 2), round(v_ro, 2),
    round(v_open + v_s + v_o + v_c + v_oi + v_col - v_p - v_e - v_t - v_w - v_oo - v_pp + v_or + v_ro, 2),
    round(v_inv, 2), round(v_pp, 2), round(v_pay, 2);
end;
$$;

-- ---------------------------------------------------------------------
-- Equipo y herramientas (valor estimado, puede ser aproximado)
-- ---------------------------------------------------------------------
create or replace function public.save_equipment(p_id uuid, p_name text, p_value numeric, p_note text default null)
returns uuid
language plpgsql security definer set search_path = public
as $$
declare v_id uuid;
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede manejar el dinero del negocio.'; end if;
  if p_name is null or length(btrim(p_name)) = 0 then raise exception 'Escribe el nombre.'; end if;
  if p_value is null or p_value < 0 then raise exception 'El valor no puede ser negativo.'; end if;
  if p_id is null then
    insert into public.equipment (name, est_value, note) values (btrim(p_name), round(p_value, 2), p_note) returning id into v_id;
  else
    update public.equipment set name = btrim(p_name), est_value = round(p_value, 2), note = p_note, updated_at = now()
    where id = p_id and is_active returning id into v_id;
    if v_id is null then raise exception 'Ese equipo no existe.'; end if;
  end if;
  return v_id;
end;
$$;

create or replace function public.remove_equipment(p_id uuid)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede manejar el dinero del negocio.'; end if;
  update public.equipment set is_active = false, updated_at = now() where id = p_id and is_active;
  if not found then raise exception 'Ese equipo no existe.'; end if;
end;
$$;

create or replace function public.list_equipment()
returns table (id uuid, name text, est_value numeric, note text)
language plpgsql stable security definer set search_path = public
as $$
#variable_conflict use_column
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede manejar el dinero del negocio.'; end if;
  return query select e.id, e.name, e.est_value, e.note from public.equipment e where e.is_active order by e.name;
end;
$$;

-- ---------------------------------------------------------------------
-- Balance general de hoy
-- ---------------------------------------------------------------------
create or replace function public.balance_sheet()
returns table (
  opening_date date, cash numeric, receivables numeric,
  inventory_materials numeric, inventory_products numeric, equipment numeric, total_assets numeric,
  payables numeric, total_liabilities numeric, equity numeric
)
language plpgsql stable security definer set search_path = public
as $$
#variable_conflict use_column
declare
  mp record; v_mat numeric; v_prod numeric; v_eq numeric;
begin
  if not public.is_owner() then raise exception 'Solo la dueña puede manejar el dinero del negocio.'; end if;
  select * into mp from public.money_position(public.today_mx());
  select coalesce(sum(s.stock_qty * c.unit_cost_base), 0) into v_mat
    from public.v_item_stock s join public.v_item_cost_current c on c.item_id = s.item_id where s.stock_qty > 0;
  select coalesce(sum(ps.stock_qty * coalesce(public.product_unit_cost_now(ps.product_id), 0)), 0) into v_prod
    from public.v_product_stock ps where ps.stock_qty > 0;
  select coalesce(sum(e.est_value), 0) into v_eq from public.equipment e where e.is_active;
  return query select
    mp.opening_date, mp.balance, round(mp.orders_receivable + mp.receivables_open, 2),
    round(v_mat, 2), round(v_prod, 2), round(v_eq, 2),
    round(mp.balance + mp.orders_receivable + mp.receivables_open + v_mat + v_prod + v_eq, 2),
    mp.payables_open, mp.payables_open,
    round(mp.balance + mp.orders_receivable + mp.receivables_open + v_mat + v_prod + v_eq - mp.payables_open, 2);
end;
$$;

do $$
declare f text;
begin
  foreach f in array array[
    'add_payable(text, numeric, text, date, date, text, boolean, uuid)', 'pay_payable(uuid, numeric, date, text, uuid)',
    'void_payable(uuid, text)', 'list_payables()', 'list_money_movements()', 'money_position(date)',
    'save_equipment(uuid, text, numeric, text)', 'remove_equipment(uuid)', 'list_equipment()', 'balance_sheet()'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
