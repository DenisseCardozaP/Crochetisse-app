# ACTUALIZACIÓN 23 · El precio sugerido de Pedidos ya es el de Productos

- Por cada producto del pedido se usa el mismo cálculo de Productos: su IVA, su ganancia propia (si la tiene), su método y su redondeo. Cada pieza se redondea como en Productos y se multiplica por la cantidad.
- Si cambiaste colores o materiales en el renglón, el sugerido usa ese costo real.
- Los conceptos extra se suman a costo con tu ganancia general. El estambre no entra (se cobra por su tabla de precios).
- La casilla "Incluir comisión de tarjeta" sigue igual: solo agrega la comisión cuando cobrarás con tarjeta. Sin la casilla, el sugerido va sin comisión.
- Nota: Productos muestra su sugerido CON comisión de tarjeta si en Ajustes esa comisión "se pasa al precio". Con la casilla marcada, Pedidos da ese mismo precio.

Pasos:
1. Supabase > SQL Editor > New query > pega TODO `supabase/0021_pedido_sugerido_unificado.sql` > Run. UNA sola vez. (Antes deben estar corridas de la 0014 a la 0020.)
2. Sube la carpeta a GitHub y espera a que Vercel termine.

---

# ACTUALIZACIÓN 22 · Pedidos de estambre y ganancia del estambre para el negocio

- **Pedidos > Nueva cotización > "+ Estambre":** eliges el color y la cantidad. El precio sale de tu tabla por cantidad (los colores del mismo estambre se suman para el escalón: 6 negro + 2 blanco = 8 madejas = $65 c/u). Pides el anticipo y el resto al entregar, igual que los demás pedidos; también sirve para envíos (cobra completo antes de entregar).
- Al **entregar** el pedido baja el inventario del estambre y se guarda su costo real. Antes de entregar no se descuenta nada.
- Puedes mezclar estambre con productos y conceptos: el precio que escribes aplica solo a los productos y conceptos, y se suma al del estambre.
- **La ganancia del estambre de venta se queda en el negocio:** ya no entra al reparto contigo (50/50). Aplica a ventas de bazar y a pedidos. Tu parte se calcula solo con la utilidad de lo demás. Finanzas del negocio muestra cuánto fue.
- Los retiros pendientes de periodos anteriores se recalculan con esta regla.

Pasos:
1. Supabase > SQL Editor > New query > pega TODO `supabase/0020_pedidos_estambre.sql` > Run. UNA sola vez. (Antes deben estar corridas de la 0014 a la 0019.)
2. Sube la carpeta a GitHub y espera a que Vercel termine.

---

# ACTUALIZACIÓN 21 · Balance general, deudas que debo y equipo

- **Balance general** (menú Dinero, solo dueña): una foto de hoy. LO QUE TENGO (dinero, lo que te deben, materiales, productos terminados a costo, equipo) menos LO QUE DEBO = lo que vale el negocio. Puede salir negativo al inicio; va subiendo conforme vendes y pagas.
- **Yo debo** (en Dinero del negocio): registra a quién le debes, cuánto y la fecha prometida. Cada pago baja la deuda y sale del dinero del negocio. Si la deuda es un préstamo nuevo cuyo dinero entró después de tu saldo inicial, marca "El dinero me entró hoy"; si el dinero ya lo tenías (o ya lo gastaste) antes, déjalo sin marcar.
- **Equipo y herramientas** (en Balance general): agrega con un valor aproximado de hoy (no importa cuánto costó). Es opcional.
- Dinero del negocio ahora también muestra "Pagos de deudas" y "Yo debo".
- El reset de datos de prueba ahora también limpia dinero, deudas y equipo.

Pasos:
1. Supabase > SQL Editor > New query > pega TODO `supabase/0019_balance_general.sql` > Run. UNA sola vez. (Antes deben estar corridas de la 0014 a la 0018.)
2. Sube la carpeta a GitHub.

---

# ACTUALIZACIÓN 20 · Cobrar sin internet, borrar bazar y resultados por bazar

- **Cobrar sin internet:** la app ahora guarda los métodos de pago, comisiones y precios de estambre apenas la abres con internet (antes solo los guardaba si abrías "Vender" con internet). Si la señal es mala y no responde en 6 segundos, usa lo guardado. IMPORTANTE: abre la app con internet antes de cada bazar, aunque sea un momento.
- **Borrar bazar:** en Bazares > abre el bazar > "Borrar bazar" (solo si no tiene ventas). Quita también su mesa del cálculo de ganancias. Si ya tiene ventas, usa "Datos del bazar" para poner la mesa en 0 y ciérralo.
- **Resultados del bazar:** al abrir un bazar con ventas, aparece "Resultados del bazar": lo más vendido, lo que más dinero dejó, % de lo que llevaste que se vendió, ticket promedio, hora con más ventas, qué se agotó, qué no se vendió, tabla por producto (incluye estambre) y cobros por método.

Pasos:
1. Supabase > SQL Editor > New query > pega TODO `supabase/0018_borrar_bazar.sql` > Run. UNA sola vez.
2. Sube la carpeta a GitHub. Abre la app con internet y recarga una vez para que tome la versión nueva.

---

# ACTUALIZACIÓN 19 · Variantes guardadas (siamés, negro, manchas...)

- **Producción > Registrar producción:** después de configurar los colores/materiales de una pieza, escribe el nombre en **Variante** (ej. "Siamés") y toca "Guardar esta configuración como variante". La próxima vez que registres ese producto, escribe o elige "Siamés" y se cargan solos los colores y materiales extra.
- Si cambias algo y quieres conservarlo, toca "Actualizar esta variante guardada". "Quitar variante guardada" la borra (las tandas ya registradas no cambian).
- Las variantes son por producto y las cantidades son por pieza. Si la receta cambia y un material ya no está en ella, ese cambio se ignora al cargar.
- El reset de datos de prueba conserva las variantes de los productos que conserves.

Pasos:
1. Supabase > SQL Editor > New query > pega TODO `supabase/0017_variantes_guardadas.sql` > Run. UNA sola vez. (Antes deben estar corridas la 0015 y la 0016.)
2. Sube la carpeta a GitHub.

---

# ACTUALIZACIÓN 18 · Totales de lo que llevas al bazar

- **Bazares > abrir un bazar:** arriba de la lista de precios ahora ves cuántas piezas llevas (sin bolsas), cuánto dinero llevas en producto a precio de venta y cuánto te queda sin vender. Se actualizan cuando cambias "Llevo" o el precio.
- No necesita correr nada en Supabase. Solo sube la carpeta a GitHub.

---

# ACTUALIZACIÓN 17 · Producto terminado que ya tenías

- **Producción > "Ya tengo piezas hechas":** eliges el producto y escribes cuántas piezas tienes hechas. Entran a la existencia sin descontar materiales ni mano de obra. Se valúan al costo de la receta actual.
- No necesita correr nada en Supabase. Solo sube la carpeta a GitHub.

---

# ACTUALIZACIÓN 16 · Quitar o agregar materiales al producir

- **Producción > Registrar producción > Colores usados:** cada material de la receta ahora tiene también "No lo usé" (esa pieza no lleva ese material y no se descuenta).
- **Materiales extra:** agrega materiales que no están en la receta (cantidad por pieza). Se descuentan del inventario y se suman al costo real. El costo estimado sigue siendo el de la receta.
- Útil para productos con variaciones (ej. mini princesas con el mismo precio): la receta es la versión más cara y en las demás quitas o cambias lo que no llevan.

Pasos:
1. Supabase > SQL Editor > New query > pega TODO `supabase/0016_quitar_agregar_materiales.sql` > Run. UNA sola vez. (Si aún no corriste la 0015, corre primero la 0015 y luego la 0016.)
2. Sube la carpeta a GitHub.

---

# ACTUALIZACIÓN 15 · Colores usados al producir + variante

- **Producción > Registrar producción:** nueva sección "Colores usados". Cada material de la receta muestra su cantidad por pieza; con "Cambiar colores" eliges otro color del mismo estambre o repartes entre varios (ej. 30 g beige + 12 g café + 3 g negro). Si no cambias nada, se usa la receta tal cual.
- El inventario baja del color que realmente usaste y el costo real sale de esos colores. El costo estimado sigue siendo el de la receta.
- **Variante** (opcional): etiqueta como "siamés", "negro" o "manchas". Aparece en el historial de tandas. El producto terminado sigue contándose junto (un solo "Loaf cat").
- Una tanda con varias piezas usa la misma mezcla para todas; para gatos distintos, registra cada uno por separado.

Pasos:
1. Supabase > SQL Editor > New query > pega TODO `supabase/0015_colores_produccion.sql` > Run. UNA sola vez.
2. Sube la carpeta a GitHub.

---

# ACTUALIZACIÓN 14 · Dinero del negocio, bazares pasados y código de color

- **Dinero del negocio** (menú Dinero, solo dueña): captura el **Saldo inicial** (lo que tiene el negocio hoy entre efectivo y banco; puede ser negativo si estás en rojos). Desde esa fecha el sistema suma ventas, cobros de pedidos y aportaciones, y resta compras, gastos, mesas y retiros. Ves cuánto hay, cuánto te deben y de dónde sale cada número.
- **Me deben:** registra deudas fuera de pedidos (quién, cuánto, fecha prometida) y ve registrando cobros/abonos hasta saldar.
- **Movimientos:** aportación tuya, otro ingreso, otro egreso. Todo se anula (no se borra).
- **Bazar pasado:** en Vender, si la fecha del bazar es anterior a hoy, las ventas se guardan con la fecha del bazar (aparece un aviso).
- **Código de color** visible en Inventario, Compras, Producción, Productos y Panel.

Pasos:
1. Supabase > SQL Editor > New query > pega TODO `supabase/0014_bazar_pasado_dinero.sql` > Run. UNA sola vez.
2. Sube la carpeta a GitHub.

---

# ACTUALIZACIÓN 13 · Tú decides si cambia el precio al comprar + borrar insumos de prueba

- **Compras:** si una compra sale a un precio distinto al que tienes guardado, por cada material te pregunta: "Mantener mi precio actual" (error, oferta o caso aislado) o "Usar el precio de esta compra" (cambio fijo). La compra y la existencia siempre quedan con lo que realmente pagaste; lo que eliges es si tus costos y precios de venta se mueven. La opción que aparece por defecto es mantener tu precio. Si un material aún no tiene precio, la compra lo establece.
- **Borrar insumos de prueba:** `supabase/borrar_insumos.sql` (ver pasos adentro). Solo borra si el insumo no se ha usado en compras, recetas, ventas o traspasos; si se usó, no borra nada y te dice dónde.

Pasos:
1. Supabase > SQL Editor > New query > pega TODO `supabase/0013_compras_decidir_precio.sql` > Run. UNA sola vez.
2. Sube la carpeta a GitHub.
3. Para tus 2 estambres: abre `supabase/borrar_insumos.sql`, ejecuta primero la consulta del PASO 1 (viene comentada en el archivo), copia los nombres exactos y pégalos en la lista del PASO 2; ejecuta el archivo completo.

---

