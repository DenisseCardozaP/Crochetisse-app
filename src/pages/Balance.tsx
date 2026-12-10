import { useCallback, useEffect, useState } from 'react'
import type { FormEvent } from 'react'
import { supabase } from '../supabase'
import { friendlyError, money } from '../format'
import { ErrorBox, Field, Modal, OkBox } from '../ui'

interface Sheet {
  opening_date: string | null
  cash: number
  receivables: number
  inventory_materials: number
  inventory_products: number
  equipment: number
  total_assets: number
  payables: number
  total_liabilities: number
  equity: number
}
interface Equip {
  id: string
  name: string
  est_value: number
  note: string | null
}

function EquipForm(props: { item: Equip | null; onSaved: () => void; onClose: () => void }) {
  const [name, setName] = useState(props.item?.name ?? '')
  const [value, setValue] = useState(props.item ? String(props.item.est_value) : '')
  const [note, setNote] = useState(props.item?.note ?? '')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)

  async function submit(e: FormEvent) {
    e.preventDefault()
    const n = Number(value.replace(/[$,\s]/g, ''))
    if (!name.trim()) return setError('Escribe el nombre.')
    if (value.trim() === '' || Number.isNaN(n) || n < 0) return setError('Escribe un valor (puede ser aproximado, o 0 si no sabes).')
    setBusy(true)
    const { error } = await supabase.rpc('save_equipment', { p_id: props.item?.id ?? null, p_name: name.trim(), p_value: n, p_note: note.trim() || null })
    setBusy(false)
    if (error) return setError(friendlyError(error.message))
    props.onSaved()
  }

  return (
    <Modal title={props.item ? 'Editar equipo' : 'Agregar equipo o herramienta'} onClose={props.onClose}>
      <form onSubmit={submit}>
        <p className="muted small">No importa cuánto costó: pon cuánto crees que valdría hoy si lo vendieras o tuvieras que volver a comprarlo. Es un número aproximado.</p>
        <Field label="Nombre (ej. ganchillos, tijeras, mesa de bazar)">
          <input value={name} onChange={(e) => setName(e.target.value)} />
        </Field>
        <Field label="Valor aproximado hoy (MXN)">
          <input inputMode="decimal" value={value} onChange={(e) => setValue(e.target.value)} />
        </Field>
        <Field label="Nota (opcional)">
          <input value={note} onChange={(e) => setNote(e.target.value)} />
        </Field>
        <ErrorBox message={error} />
        <div className="actions">
          <button type="button" onClick={props.onClose}>
            Cancelar
          </button>
          <button className="primary" disabled={busy}>
            {busy ? 'Guardando...' : 'Guardar'}
          </button>
        </div>
      </form>
    </Modal>
  )
}

export default function Balance() {
  const [sheet, setSheet] = useState<Sheet | null>(null)
  const [equip, setEquip] = useState<Equip[]>([])
  const [error, setError] = useState('')
  const [ok, setOk] = useState('')
  const [form, setForm] = useState<Equip | 'new' | null>(null)
  const [loading, setLoading] = useState(true)

  const load = useCallback(async () => {
    const [b, e] = await Promise.all([supabase.rpc('balance_sheet'), supabase.rpc('list_equipment')])
    const err = b.error ?? e.error
    setLoading(false)
    if (err) return setError(friendlyError(err.message))
    const b0: any = (b.data ?? [])[0]
    setSheet(
      b0
        ? {
            ...b0,
            cash: Number(b0.cash),
            receivables: Number(b0.receivables),
            inventory_materials: Number(b0.inventory_materials),
            inventory_products: Number(b0.inventory_products),
            equipment: Number(b0.equipment),
            total_assets: Number(b0.total_assets),
            payables: Number(b0.payables),
            total_liabilities: Number(b0.total_liabilities),
            equity: Number(b0.equity),
          }
        : null,
    )
    setEquip((e.data ?? []).map((x: any) => ({ ...x, est_value: Number(x.est_value) })))
  }, [])

  useEffect(() => {
    load()
  }, [load])

  async function remove(x: Equip) {
    if (!confirm(`¿Quitar "${x.name}" del equipo?`)) return
    const { error } = await supabase.rpc('remove_equipment', { p_id: x.id })
    if (error) return setError(friendlyError(error.message))
    setOk('Equipo quitado.')
    load()
  }

  const row = (label: string, v: number, hint?: string) => (
    <tr key={label}>
      <td>
        {label}
        {hint && <div className="muted small">{hint}</div>}
      </td>
      <td style={{ textAlign: 'right' }}>{money(v)}</td>
    </tr>
  )

  return (
    <div>
      <div className="section-head">
        <h2>Balance general</h2>
      </div>
      <p className="muted small">Una foto de hoy: lo que tiene el negocio, lo que debe y cuánto vale realmente. No dice cuánto ganaste (eso está en Finanzas del negocio).</p>
      <ErrorBox message={error} />
      <OkBox message={ok} />
      {loading ? (
        <p className="muted">Cargando...</p>
      ) : (
        sheet && (
          <>
            {!sheet.opening_date && <div className="panel-card">Para que el dinero salga bien, captura primero el saldo inicial en <b>Dinero del negocio</b>.</div>}
            <div className="stat-grid">
              <div className="stat">
                <div className="k">Lo que tengo</div>
                <div className="n">{money(sheet.total_assets)}</div>
              </div>
              <div className="stat">
                <div className="k">Lo que debo</div>
                <div className="n">{money(sheet.total_liabilities)}</div>
              </div>
              <div className="stat">
                <div className="k">Lo que vale el negocio</div>
                <div className="n" style={sheet.equity < 0 ? { color: 'var(--danger, #b3261e)' } : undefined}>
                  {money(sheet.equity)}
                </div>
                <div className="s">Lo que tengo menos lo que debo</div>
              </div>
            </div>

            <div className="table-wrap">
              <table className="table">
                <tbody>
                  <tr>
                    <td colSpan={2}>
                      <b>LO QUE TENGO</b>
                    </td>
                  </tr>
                  {row('Dinero (efectivo y banco)', sheet.cash, 'Según tu saldo inicial y movimientos')}
                  {row('Me deben (pedidos y deudas)', sheet.receivables)}
                  {row('Materiales y estambre en inventario', sheet.inventory_materials, 'A costo de compra')}
                  {row('Productos terminados', sheet.inventory_products, 'A costo de receta (incluye tus horas de trabajo)')}
                  {row('Equipo y herramientas', sheet.equipment, 'Valores aproximados que tú pones')}
                  <tr>
                    <td>
                      <b>Total de lo que tengo</b>
                    </td>
                    <td style={{ textAlign: 'right' }}>
                      <b>{money(sheet.total_assets)}</b>
                    </td>
                  </tr>
                  <tr>
                    <td colSpan={2}>
                      <b>LO QUE DEBO</b>
                    </td>
                  </tr>
                  {row('Deudas pendientes de pago', sheet.payables, 'Las registras en Dinero del negocio > Yo debo')}
                  <tr>
                    <td>
                      <b>Total de lo que debo</b>
                    </td>
                    <td style={{ textAlign: 'right' }}>
                      <b>{money(sheet.total_liabilities)}</b>
                    </td>
                  </tr>
                  <tr>
                    <td>
                      <b>LO QUE VALE EL NEGOCIO (tengo − debo)</b>
                    </td>
                    <td style={{ textAlign: 'right' }}>
                      <b>{money(sheet.equity)}</b>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
            <p className="hint">Es un balance sencillo para administrarte, no para impuestos. Si el número sale negativo, el negocio debe más de lo que tiene; conforme vendes y pagas, va subiendo.</p>
          </>
        )
      )}

      {!loading && (
        <>
          <div className="section-head">
            <h2 style={{ fontSize: 22 }}>Equipo y herramientas</h2>
            <button onClick={() => setForm('new')}>+ Agregar</button>
          </div>
          <div className="table-wrap">
            <table className="table">
              <thead>
                <tr>
                  <th>Nombre</th>
                  <th>Valor aproximado</th>
                  <th />
                </tr>
              </thead>
              <tbody>
                {equip.map((x) => (
                  <tr key={x.id}>
                    <td>
                      {x.name}
                      {x.note && <span className="muted small"> · {x.note}</span>}
                    </td>
                    <td>{money(x.est_value)}</td>
                    <td>
                      <div className="row-actions">
                        <button onClick={() => setForm(x)}>Editar</button>
                        <button onClick={() => remove(x)}>Quitar</button>
                      </div>
                    </td>
                  </tr>
                ))}
                {equip.length === 0 && (
                  <tr>
                    <td colSpan={3} className="muted">
                      Sin equipo registrado. Es opcional: si no sabes cuánto costó, pon un valor aproximado o déjalo vacío.
                    </td>
                  </tr>
                )}
              </tbody>
            </table>
          </div>
        </>
      )}
      {form && (
        <EquipForm
          item={form === 'new' ? null : form}
          onSaved={() => {
            setForm(null)
            setOk('Guardado.')
            load()
          }}
          onClose={() => setForm(null)}
        />
      )}
    </div>
  )
}
