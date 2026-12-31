# Módulo 45 — CREDITO

Ventas fiadas: la venta se cobra en una inicial más cuotas quincenales o
mensuales, con interés opcional.

- **Fase C2/C3:** esquema, políticas, cotización, autorización y alta de la venta fiada.
- **Fase C4/T5:** abonos, reversos auditados, cartera y estado de cuenta.
- **T6a1:** perfil laboral/ingreso persistente, con acceso limitado a `CREDITO_VENDER`.
- **T6a2a:** elegibilidad, capacidad mensual, historial móvil, bandas de tasa y revalidación al crear; las excepciones fallan cerradas hasta T6a2b.
- **T6a2b:** excepción gerencial con motivo obligatorio y autorización de un solo uso ligada a la propuesta exacta (migración `2026-12-22-credito-autorizacion-a2b`).
- **T6b/C6-B2:** cotizador independiente con perfil, alternativas y evaluación de tasa. Al confirmar usa la última tasa aplicable (o la recomendada), pide autorización gerencial cuando corresponde y cierra atómicamente venta, inicial, contrato, cuotas e inventario; la base revalida. En caja se informa lo entregado y el vuelto; solo la inicial cotizada se registra como pago. Al cancelar solo persisten cédula y perfil ingresados expresamente. Venta rápida no ofrece fiado.

- **Archivo:** `modulos/45-CREDITO.sql`. Es idempotente: se puede reimportar.
- **Bases existentes:** `db/migraciones/2026-12-16-credito-esquema.sql` instala C2/C3; `db/migraciones/2026-12-20-credito-abonos.sql` instala C4.
- **Incremental T6a1:** `db/migraciones/2026-12-19-credito-perfil.sql`; su rollback es `db/migraciones/2026-12-19-credito-perfil-rollback.sql` y se niega si hay perfiles guardados.
- **Incremental T6a2a:** `db/migraciones/2026-12-21-credito-politica-a2a.sql`; rollback: `db/migraciones/2026-12-21-credito-politica-a2a-rollback.sql`.
- Las migraciones se aplican a mano, con respaldo previo; después hay que reinyectar las guardas y reponer los grants.
- El módulo base es idempotente y contiene los objetos de la versión actual.
- **Cálculo:** las cuotas y la búsqueda de tasa están en
  `calculadora_credito.{h,cpp}` (C1). Esta base guarda lo que esa calculadora
  produce. La calculadora admite opcionalmente un día de pago (S37): sin
  elegirlo conserva el calendario anterior; mensual elige la primera fecha del
  día indicado al menos 15 días después de la venta y ajusta meses cortos al
  último día. Quincenal empieza el 15 del mes siguiente y alterna con fin de
  mes. El interés sigue por período normal. La app ofrece la opción y el alta
  valida la forma del calendario. Migración incremental: `db/migraciones/2026-12-24-credito-calendario.sql`; rollback: `db/migraciones/2026-12-24-credito-calendario-rollback.sql`.

## Principios

1. **Una venta fiada es una sola venta.** Los abonos reducen una deuda: no son
   ventas nuevas ni descuentan inventario otra vez.
2. **El saldo no se guarda.** Saldo = cuotas − aplicaciones de pagos. No hay
   una columna `SALDO` que se pueda desincronizar.
3. **No se borran pagos de crédito.** `APLICACIONES_PAGO → PAGOS` es `RESTRICT`: un pago
   con aplicaciones no se borra. El reverso auditado (C4) lo marca `ANULADO`; `SP_ANULAR_PAGO`
   también marca `ANULADO` (T4a).

## Tablas

### POLITICAS_CREDITO

Condiciones generales, versionadas: un cambio se carga como fila nueva y la
anterior queda con `VIGENTE = NULL`.

| Columna | Tipo | Regla |
|---|---|---|
| `INICIAL_MINIMA_PCT` | `DECIMAL(5,2)` | 0–100. |
| `PLAZO_MAXIMO_MESES` | `INT` | 1–600. |
| `LIMITE_CLIENTE` | `DECIMAL(12,2)` | > 0. Deuda máxima por cliente. |
| `DIAS_GRACIA` | `INT` | ≥ 0. |
| `REQUIERE_APROBACION`, `BLOQUEAR_SI_VENCIDO` | `TINYINT(1)` | Banderas. |
| `MONTO_APROBACION` | `DECIMAL(12,2)` | > 0. Campo legado conservado en la copia de condiciones; T6a2a no usa un umbral fijo para aprobar. |
| `CAPACIDAD_PCT` | `DECIMAL(5,2)` | 1–100, `NOT NULL`, por defecto 30.00. % del ingreso neto para cuotas: capacidad = % del ingreso − la mayor obligación mensual. Lo usan el monto máximo, cotizar y el alta (la misma política que calcula las condiciones). Se edita en el borrador y se publica con la política; el borrador nuevo copia el valor de la vigente. Migración `db/migraciones/2027-01-02-capacidad-credito.sql`; vuelta atrás `...-rollback.sql`. |
| `VIGENTE` | `TINYINT(1)` NULL | Solo `1` o `NULL`, con `UNIQUE`: **una sola política vigente**. |

**Semilla:** `POLITICA BASE`, con inicial del 20 %, 12 meses, límite global de RD$100,000 y 5 días de gracia. Desde S40 (2026-12-25), menos de seis meses de empleo impide financiar sin excepción; la mora actual requiere excepción y la falta de capacidad se rechaza (S24). El umbral fijo `MONTO_APROBACION` no decide y el tope global no admite excepción. Se carga solo si la tabla está vacía.

### PROMOCIONES_CREDITO

Ofertas con vigencia, por ejemplo "Navidad: 10 % de inicial".

- Sus campos en `NULL` heredan de la política.
- Alcance: general, una categoría, una marca o un producto; como máximo uno
  (`CK_PROMOCION_ALCANCE`). Prioridad: producto > marca > categoría > general.
- `45_SP_CREAR_PROMOCION_V2` y `45_SP_EDITAR_PROMOCION_V2` agregan `ID_MARCA` al final;
  las firmas anteriores se conservan y editar una promoción de marca exige V2.
  `45_SP_LISTAR_MARCAS_PROMOCION()` devuelve marcas activas (ID y nombre). LISTAR y LEER
  conservan sus columnas previas y agregan `ID_MARCA` al final de la cabecera.
- Migración: `db/migraciones/2027-01-04-promociones-marca.sql`; su rollback se niega
  si alguna promoción conserva una marca. El monto máximo sigue usando solo la política.
- Descuento de venta (promociones-venta T1): `TIPO_DESCUENTO` es `NINGUNO` (solo
  condiciones de crédito, el valor por defecto de las promociones existentes),
  `PORCENTAJE` (0.01 a 100) o `MONTO` (fijo por unidad, mayor a 0); `VALOR_DESCUENTO`
  va en `NULL` con `NINGUNO` (`CK_PROMOCION_DESCUENTO`). `45_SP_CREAR_PROMOCION_V3` y
  `45_SP_EDITAR_PROMOCION_V3` agregan tipo y valor al final de la firma V2; V2 y las
  firmas anteriores conservan el descuento que la promoción ya tenga. LISTAR y LEER
  agregan `TIPO_DESCUENTO` y `VALOR_DESCUENTO` al final de la cabecera. Mensajes:
  `ERROR: EL TIPO DE DESCUENTO NO ES VALIDO.`, `ERROR: UNA PROMOCION SIN DESCUENTO NO
  LLEVA VALOR.`, `ERROR: EL PORCENTAJE DE DESCUENTO DEBE ESTAR ENTRE 0.01 Y 100.`,
  `ERROR: EL MONTO DE DESCUENTO DEBE SER MAYOR A 0.` Todavía no se aplica en ventas.
  Migración `db/migraciones/2027-01-08-promocion-descuento.sql` (grants en `-grants.sql`);
  su rollback se niega si alguna promoción tiene descuento.
- `FECHA_FIN ≥ FECHA_INICIO` (`CK_PROMOCION_FECHAS`).
- Tiene su propia matriz de tasas. `45_SP_AGREGAR_TASA_PROMOCION` permite agregar un nuevo rango no solapado aunque la promoción esté activa o ya haya sido usada; el rango rige cotizaciones futuras. No modifica las tasas existentes ni los valores copiados a contratos emitidos. `45_SP_CAMBIAR_TASA_PROMOCION`, `45_SP_BORRAR_TASA_PROMOCION` y la edición/borrado de datos de una promoción usada siguen bloqueados.
- Migración incremental: `db/migraciones/2027-01-07-tasa-promo-usada.sql`; rollback restaura el bloqueo previo con `2027-01-07-tasa-promo-usada-rollback.sql`.
- Auditoría: alta (`ID_EMPLEADO_CREA`, `FECHA_CREACION`); última activación o desactivación
  (`ID_EMPLEADO_ESTADO`, `FECHA_ESTADO`); `FECHA_ULTIMO_CAMBIO` marca toda escritura de los
  procedimientos de promociones.

### TASAS_CREDITO

La matriz de tasas.

**Qué cubre cada fila:**
- plazo `[PLAZO_MIN_MESES, PLAZO_MAX_MESES)` × inicial `[INICIAL_MIN_PCT, INICIAL_MAX_PCT)`;
- el máximo en `NULL` significa sin tope;
- la tasa es nominal anual, `DECIMAL(9,6)`.

**A quién pertenece:** a la política o a una promoción, exactamente a una
(`CK_TASA_DUENO`).

**Cómo se usa:**
- La frecuencia no cambia la tasa. La matriz determina la recomendación; T6a2a permite evaluar una tasa candidata solo dentro de la banda individual del cliente.
- Si ninguna fila coincide, la venta **no es financiable**. La tabla arranca vacía.

| Trigger | Qué hace |
|---|---|
| `TR_TASA_SIN_SOLAPE_INS` / `_UPD` | Rechazan una fila que se cruza con otra de la misma tabla (`a < d y c < b`), con `ERROR: EL RANGO DE PLAZO E INICIAL SE SOLAPA CON OTRA FILA DE LA MISMA TABLA DE TASAS.`. Antes de comparar bloquean la política o la promoción dueña, para que dos altas simultáneas no pasen las dos. |

### FINANCIAMIENTOS

El contrato de una venta fiada.

| Regla | Constraint |
|---|---|
| Una venta, un contrato | `UQ_FINANCIAMIENTO_VENTA` |
| `CAPITAL = PRECIO_TOTAL − INICIAL` | `CK_FINANCIAMIENTO_CAPITAL` |
| Condiciones aceptadas (política, promoción, fila de tasa) como JSON válido | `CK_FINANCIAMIENTO_CONDICIONES` |

Estados: `PENDIENTE`, `APROBADO`, `RECHAZADO`, `ACTIVO`, `LIQUIDADO`,
`CANCELADO`. La frecuencia es `MENSUAL` o `QUINCENAL` (días 15 y fin de mes).

### FINANCIAMIENTO_LINEAS

Una fila por producto de la venta (S19). Guarda:
- su monto;
- la promoción que le tocó, o `NULL` si va con la política;
- la fila de tasa, la tasa, la inicial mínima y el plazo máximo de su regla.

Cada línea de venta entra en un solo contrato (`UQ_FINANCIAMIENTO_LINEA_DETALLE`).

### AUTORIZACIONES_CREDITO

Cada token dura 10 minutos y sirve una sola vez. Guarda `MOTIVO` (obligatorio) y `HUELLA`: el SHA-256 de la propuesta exacta (cliente, líneas producto/monto, inicial, plazo, frecuencia y tasa). Al crear, `45_SP_CREAR_FINANCIAMIENTO` recalcula la huella con las líneas reales de la venta y solo consume un token vigente, sin usar, con la misma huella y de un aprobador que sigue `ACTIVO` con `CREDITO_APROBAR`; si no, responde `ERROR: LA AUTORIZACION GERENCIAL NO ES VALIDA PARA ESTA COTIZACION (VENCIDA, USADA O DISTINTA).`. Sin token, una excepción sigue fallando con `ERROR: ESTE CREDITO REQUIERE UNA AUTORIZACION GERENCIAL LIGADA A LA COTIZACION.`. Los tokens anteriores a T6a2b (sin huella) y la sesión abierta de un gerente no habilitan nada. Si las líneas no entran en `group_concat_max_len`, no hay huella: la autorización devuelve `PROPUESTA` y el alta no acepta ningún token (falla cerrado). La migración recrea las dos rutinas: después hay que reinyectar guardas y aplicar grants (ver su encabezado). El contrato registra el aprobador (`ID_EMPLEADO_APRUEBA`), la fecha (`FECHA_APROBACION`) y `motivo_autorizacion` en `CONDICIONES`.

### PERFIL_CREDITO_CLIENTE (T6a1)

Una fila por cliente con `INGRESO_NETO_MENSUAL`, `FECHA_INICIO_EMPLEO`, el empleado que
actualizó y `FECHA_ACTUALIZACION`. El ingreso debe ser positivo y la fecha laboral no puede
ser futura. Las puertas de consulta/actualización llaman `SP_EXIGIR_PERMISO` con
`PERMISO_POR_RUTINA.EXIGIR = 1` para `CREDITO_VENDER`; `CREDITO_VER` no recibe sueldo ni
antigüedad. No se consulta un buró externo.

### Topes de crédito por categoría y por cliente (T1 topes-credito)

- `POLITICAS_CREDITO.TOPE_FAVORABLE / TOPE_ESTANDAR / TOPE_ELEVADO` (semilla 100000 / 60000 /
  30000): tope de deuda por categoría del historial. Un CHECK impide que supere `LIMITE_CLIENTE`.
- `PERFIL_CREDITO_CLIENTE.TOPE_MANUAL` (NULL = usa el de categoría) con `TOPE_MANUAL_MOTIVO`,
  `TOPE_MANUAL_EMPLEADO` (quién lo fijó o quitó) y `TOPE_MANUAL_FECHA`. Puede ser mayor o menor
  que el de categoría, pero nunca mayor que el techo general (`LIMITE_CLIENTE` de la política vigente).
- `45_SP_TOPE_CREDITO_CLIENTE` (interno): el único cálculo del tope y de la deuda viva. Lo usan
  cotizar, crear y el monto máximo, así que dan la misma cifra para el mismo cliente.
- `45_SP_FIJAR_TOPE_CREDITO_CLIENTE(P_ID_CLIENTE, P_TOPE_MANUAL, P_MOTIVO)`: fija el tope, o lo quita
  con `P_TOPE_MANUAL NULL`. Exige `CREDITO_POLITICAS`; el motivo es obligatorio en ambos casos; el
  cliente debe tener perfil. Un rechazo no cambia nada. Devuelve `RESULTADO`, `ID_CLIENTE`, `TOPE_MANUAL`.
  El tope manual nunca supera `LIMITE_CLIENTE` de la política vigente: el mensaje lleva ese límite (`... (RD$<límite>).`).

### App: tope manual del cliente (T2 topes-credito, S5)

- Ventas → "Fijar tope de credito del cliente" (solo ADMIN y GERENTE, permiso `CREDITO_POLITICAS`;
  el rol VENDEDOR no la ve). Pide el ID del cliente, el monto en RD$ (Enter o 0 = quitar el tope
  manual) y el motivo, obligatorio. Llama a `45_SP_FIJAR_TOPE_CREDITO_CLIENTE`; si la base rechaza
  (por ejemplo, un monto mayor que el techo general), muestra su mensaje exacto y no cambia nada.
  Confirmaciones: "Tope de credito fijado: RD$<monto> (manual)." y "Tope manual quitado: el cliente
  vuelve al tope de su categoria.".
- Al guardar el perfil en "Cotizar financiamiento" se muestra "Se le puede fiar en total hasta",
  que ya usa el tope del cliente (manual o de categoría). Guardar el perfil no cambia el tope manual.
- El perfil muestra, al guardarlo, la categoría, el tope y su origen: "de la categoría" o "manual"
  con el motivo. `45_SP_MONTO_MAXIMO_FIAR` devuelve al final las columnas `CATEGORIA`, `TOPE_CATEGORIA`,
  `TOPE_MANUAL`, `ORIGEN_TOPE` y `TOPE_MANUAL_MOTIVO` (solo si el origen es manual). Tras una vuelta atrás
  de la migración esas columnas no existen y la app no las muestra.

### Elegibilidad, capacidad y bandas de tasa (T6a2a)

`45_SP_CONDICIONES_CREDITO` determina la recomendación `B` y el perfil a partir del historial
móvil de 12 meses (con la gracia vigente de 5 días): un pago fuera de gracia da `ELEVADO` y
prevalece; si no, `FAVORABLE` exige un contrato `LIQUIDADO` con todas sus cuotas cubiertas dentro de la gracia y pagos en los últimos 12 meses (T8c, S35; una cuota suelta a tiempo no alcanza); sin esos
antecedentes se usa `ESTANDAR`. Las bandas son inclusivas: `FAVORABLE` `[B−4, B+2]`,
`ESTANDAR` `[B−3, B+5]` y `ELEVADO` `[B, B+5]` puntos porcentuales.

S29 suma a la recomendada y a ambos límites `((plazo − 1) DIV INCREMENTO_TASA_MESES) × INCREMENTO_TASA_PUNTOS`. La política configura los valores (por defecto 3 meses y 1.000000 punto); con cero puntos no hay incremento. Con los valores iniciales los plazos 1–3, 4–6, 7–9 y 10–12 suman 0, 1, 2 y 3 puntos respectivamente. El plazo máximo no cambia. Cotización, evaluación y alta usan la misma resolución de condiciones.

La capacidad mensual máxima es el `CAPACIDAD_PCT` de la política (30 % por defecto) del ingreso neto menos la mayor obligación mensual
activa durante el plazo. Lo vencido sin pagar (capital, interés y mora pendiente)
cuenta en el mes actual (T8b, S34); en el alta se suma al primer mes del contrato nuevo. La deuda activa más el capital nuevo no puede superar `LIMITE_CLIENTE` de la política vigente; ese
tope global no admite excepción. Desde S40 (2026-12-25), menos de seis meses de antigüedad
impide financiar sin excepción; la mora actual requiere excepción. Superar la capacidad **no** admite excepción (T7b, S24): la cotización responde
`NO_FINANCIABLE`, la tasa candidata `NO_APLICA` y el alta falla, aun con autorización gerencial,
con `LA CUOTA ESTIMADA (RD$<cuota>) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD$<capacidad>).
AUMENTE LA INICIAL O EL PLAZO.` (el alta, sin el monto de la cuota). La tasa candidata se comprueba con su propio calendario, no solo
con `B`. Para cotización quincenal se calcula la cuota periódica con tasa anual / 2400 y
2 × plazo períodos, redondeada al centavo; la carga mensual es dos veces esa cuota.
Con tasa cero se divide el capital entre 2 × plazo y se redondea antes de duplicar.
Mensual (o frecuencia NULL) conserva la estimación mensual. Una frecuencia distinta devuelve
`LA FRECUENCIA DEBE SER MENSUAL O QUINCENAL.`. Al confirmar, el alta suma
las cuotas reales por mes calendario.

`45_SP_EVALUAR_TASA_CANDIDATA(lineas, cliente, inicial, plazo, frecuencia, tasa)` es de solo
lectura y no reserva fondos. Devuelve `RESULTADO` (`APLICA`/`NO_APLICA`), `MOTIVO`, perfil,
recomendada/mínima/máxima, capacidad y los datos de excepción. Fuera de banda devuelve
`NO_APLICA`; si requiere excepción dentro de banda puede devolver `APLICA` con
`REQUIERE_APROBACION = 1`.

Al crear, `45_SP_CREAR_FINANCIAMIENTO` bloquea primero la fila `CLIENTES` (`FOR UPDATE`), vuelve
a calcular las condiciones y valida la tasa y capacidad contra las cuotas reales dentro de la
misma transacción. Los cierres del mismo cliente se serializan; las cotizaciones no bloquean ni
reservan. Una excepción solo pasa con la autorización gerencial ligada a esa propuesta (T6a2b).

### CUOTAS

El calendario del contrato: `UNIQUE(ID_FINANCIAMIENTO, NUMERO)`, capital > 0 e
interés ≥ 0. Los estados guardados son `PENDIENTE`, `PARCIAL` y `PAGADA`.
"Vencida" se calcula con la fecha del día; no se guarda.

(T4a) `MORA_CARGADA` (mora fijada por los abonos ACTIVO, una vez por cuota) e
`INTERES_CONDONADO` (interés no devengado que una cuota `PAGADA` deja sin cobrar).
`45_SP_RECALCULAR_CUOTAS` los deja al día tras cada abono y cada reverso.

### APLICACIONES_PAGO

Qué parte de cada `PAGOS` fue a cada cuota, con el capital y el interés por
separado.

| Regla | Dónde |
|---|---|
| Un pago se aplica una vez por cuota | `UQ_APLICACION_PAGO_CUOTA` |
| Montos ≥ 0 y su suma (capital + interés + mora) > 0 | `CK_APLICACION_NO_NEGATIVA`, `CK_APLICACION_MONTO` |
| El pago es de la misma venta que el contrato de la cuota | `TR_APLICACION_VALIDAR` → `ERROR: EL PAGO NO CORRESPONDE A LA VENTA DE ESTA CUOTA.` |
| Lo aplicado no supera el capital ni el interés de la cuota (bloquea la cuota) | `TR_APLICACION_VALIDAR` → `ERROR: LA APLICACION SUPERA LO QUE DEBE LA CUOTA.` |

(T4a) `MORA_APLICADA` es la mora cobrada en ese abono y `MORA_GENERADA` la mora que ese abono
fijó en la cuota. El cupo del trigger cuenta solo pagos `ACTIVO`: un reverso libera la cuota.

## Abonos, mora, pago anticipado y reversos (C4-A, T4a)

**Copia de mora del contrato (S6).** `FINANCIAMIENTOS.MORA_PCT` y `DIAS_GRACIA` se copian de la
política al crear el contrato. Cambiar la política después no mueve la mora de ese contrato. Un contrato
anterior a la migración (copia `NULL`) usa la política vigente.

**Recibo (S22).** `PAGOS.SALDO_RESTANTE` y `CONTRATO_ESTADO_COBRO` guardan la foto del momento del cobro;
un replay idempotente devuelve esa foto, no el saldo de hoy.

Un abono (S12) **reutiliza `PAGOS`**: el pago queda ligado al turno de caja (`PAGOS.ID_TURNO`) y
las aplicaciones van a las cuotas en orden FIFO. Dentro de cada cuota el orden es
**mora → interés devengado → capital** (S20, S21).

| Regla | Cómo |
|---|---|
| Saldo de hoy (fuente única) | `VW_CUOTA_SALDO`: pendientes de mora, interés y capital por cuota, con pagos `ACTIVO` y `CURDATE()`. |
| Interés devengado (S21) | Completo si la cuota ya venció; cero si su periodo no empezó (periodo = vencimiento anterior, o `FECHA_INICIO` en la cuota 1); proporcional a los días transcurridos si está en curso, half-up. |
| Mora (S20) | `MORA_PCT` y `DIAS_GRACIA` **del contrato** (su copia, S6) sobre capital + interés de la cuota; una sola vez por cuota, cuando hoy supera el vencimiento + `DIAS_GRACIA`. La política vigente (5 % por defecto) solo se usa si el contrato no tiene copia (anterior a la migración). |
| Cuota cerrada | Al quedar `PAGADA`, el interés no devengado se **condona** y se registra en `INTERES_CONDONADO`. |
| Excedente | Se rechaza **antes de escribir**: `ERROR: EL ABONO SUPERA LO QUE DEBE EL CONTRATO.` |
| Idempotencia | Misma `CLAVE_IDEMPOTENCIA` y mismos datos → el pago original (un pago, un recibo); otros datos → `ERROR: LA CLAVE DE IDEMPOTENCIA YA SE USO CON OTROS DATOS DE PAGO.` |
| Turno | Abierto y validado en la base: `ERROR: NO HAY UN TURNO DE CAJA ABIERTO PARA COBRAR EL ABONO.` |
| Liquidación | Todas las cuotas `PAGADA` → contrato `LIQUIDADO`, venta `REALIZADA` y bono del 1 % (una vez). |

### `45_SP_REGISTRAR_ABONO(P_ID_FINANCIAMIENTO, P_ID_METODO_PAGO, P_MONTO, P_ID_EMPLEADO, P_ID_TURNO, P_CLAVE_IDEMPOTENCIA)`

Permiso `CREDITO_COBRAR` (del empleado, en la base). Bloquea el contrato, la venta y las cuotas
(`ORDER BY NUMERO FOR UPDATE`) en ese orden. Devuelve una fila (`MENSAJE`, `ID_PAGO`, `SALDO_RESTANTE`,
`ESTADO_CONTRATO`) y una fila por cuota (`NUMERO`, `MORA_APLICADA`, `INTERES_APLICADO`, `CAPITAL_APLICADO`)
para el recibo. En un replay devuelve la foto del cobro original (`SALDO_RESTANTE` y `ESTADO_CONTRATO`
guardados en el pago), no el saldo de hoy. (T4f) Con sesión iniciada, `P_ID_EMPLEADO` debe ser el empleado
de la sesión (`ERROR: EL EMPLEADO NO COINCIDE CON LA SESION.`). Si dos conexiones insertan la misma clave a la
vez, el duplicado se resuelve como replay, sin pagos ni filas parciales.

### `45_SP_COTIZAR_CANCELACION(P_ID_FINANCIAMIENTO)`

Solo lectura. Cancelación de hoy = mora pendiente + interés devengado pendiente + capital pendiente.
Pagar exactamente ese total liquida el contrato. Devuelve `MORA_PENDIENTE`, `INTERES_DEVENGADO_PENDIENTE`,
`CAPITAL_PENDIENTE`, `TOTAL_CANCELACION`.

### `45_SP_REVERSAR_ABONO(P_ID_PAGO, P_MOTIVO, P_ID_EMPLEADO)`

Permiso `CREDITO_REVERSAR`. Motivo obligatorio. Solo si sigue `ABIERTO` el turno en que se cobró.
No borra nada: el pago queda `ANULADO` (quién, cuándo, motivo); sus aplicaciones quedan como historia
y dejan de contar; las cuotas que queden sin pagar vuelven a `PARCIAL`/`PENDIENTE` con su interés condonado
restaurado; un contrato `LIQUIDADO` vuelve a `ACTIVO`, la venta a `EN_PROCESO` y se retira el bono `PENDIENTE`,
**solo si queda deuda** (saldo > 0 o alguna cuota sin `PAGADA`; T4f, L22) (R3-001). (T4f) Con sesión iniciada,
`P_ID_EMPLEADO` debe ser el de la sesión. Si el bono ya fue `PAGADO` no se toca y el mensaje lo avisa
(`AVISO: EL BONO DE LA VENTA YA FUE PAGADO.`); una nueva liquidación no crea un segundo bono. Si todas las cuotas siguen `PAGADA`
(el abono reversado solo cubría mora o interés de cuotas que otros abonos cerraron), el contrato y la
venta quedan como están y el bono no se toca: no hay nada que cobrar, y reabrir dejaría un contrato
`ACTIVO` sin saldo que nunca volvería a liquidar.

Reglas de la venta fiada: `24_SP_REGISTRAR_PAGO` rechaza el contado (`ERROR: LA VENTA ES FIADA; LOS COBROS SE
REGISTRAN COMO ABONO A LA CUOTA.`). Con contrato vivo el tope de `TR_VALIDAR_MONTO_PAGO` no aplica (lo pone
el calendario), y `TR_AUTO_FINALIZAR_VENTA` y los `TR_RECALCULAR_*` no mueven el estado de la venta: la venta
queda `EN_PROCESO` hasta liquidar.

Permisos nuevos (`PERMISO_POR_RUTINA`, migración): `45_SP_REGISTRAR_ABONO` y `45_SP_COTIZAR_CANCELACION` →
`CREDITO_COBRAR`; `45_SP_REVERSAR_ABONO` → `CREDITO_REVERSAR`; `45_SP_RECALCULAR_CUOTAS` (interno) → `CREDITO_COBRAR`.

## Alta de la venta fiada (C3)

La venta fiada **queda `EN_PROCESO` hasta liquidarse** (S10):
- los abonos entran como `PAGOS`;
- `TR_AUTO_FINALIZAR_VENTA` la pasa a `REALIZADA`, con el bono del 1 %, al llegar al 100 %;
- `VISTA_VENTAS_PENDIENTES_PAGO`, redefinida en este módulo, deja afuera las
  ventas con contrato vivo, así que no aparecen como "sin cobrar" de 48 h.

### Reglas de cada línea (S19)

`45_SP_CONDICIONES_CREDITO(cliente, inicial, plazo, frecuencia, fecha, ... salidas)` es interno y es la única copia de las reglas:
- **Promoción:** cada producto toma su promoción vigente más específica
  (producto > categoría > general). Dos al mismo nivel son un error de
  configuración. Si no tiene promoción, va con la política.
- **Tasa:** sale de la matriz de la promoción si tiene una propia; si no, de
  la de la política. La fila se busca con el plazo y el **% de inicial del
  contrato**, así que conviene que las matrices empiecen en 0 % y dejar que
  la inicial mínima la controle la regla.
- **Condiciones del contrato:**
  - inicial mínima = Σ monto × % de cada línea;
  - plazo máximo = el menor de las líneas;
  - tasa = promedio ponderado por monto, con 6 decimales.
- **Rechazos de elegibilidad:** sin cédula/perfil completo, antigüedad menor a seis meses (S40, 2026-12-25), sin tasa aplicable o deuda activa más capital nuevo por encima del límite global.
- **Excepciones de autoaprobación:** mora actual (la capacidad excedida se rechaza, S24); el alta las acepta solo con la autorización gerencial ligada (T6a2b); nunca superan el tope global ni la banda de tasa.

### SP públicos (permiso `CREDITO_VENDER`)

| SP | Qué hace |
|---|---|
| `45_SP_COTIZAR_FINANCIAMIENTO(lineas JSON, cliente, inicial, plazo, frecuencia)` | Solo lee. `lineas` = `[ {"producto": id, "monto": "total con ITBIS"} ]`. Devuelve `ESTADO` (`OK`/`NO_FINANCIABLE`), `MOTIVO`, `PRECIO_TOTAL`, `INICIAL_MINIMA`, `CAPITAL`, `TASA_ANUAL`, `PLAZO_MAXIMO` y `REQUIERE_APROBACION`. |
| `45_SP_DETALLE_COTIZACION(lineas, cliente, inicial, plazo, frecuencia)` | Detalle informativo por línea: producto, promoción (o política general), alcance y tasa base de la matriz. Reutiliza las condiciones de crédito; no escribe datos de negocio. La guarda puede registrar auditoría. Migración `db/migraciones/2027-01-05-cotizacion-promocion-por-linea.sql`; grants y rollback separados con el mismo prefijo. |
| `45_SP_EVALUAR_TASA_CANDIDATA(lineas, cliente, inicial, plazo, frecuencia, tasa)` | Solo lee/no reserva; devuelve `APLICA`/`NO_APLICA`, perfil, recomendada/mínima/máxima, capacidad y motivo de excepción. La tasa candidata usa su propia cuota; quincenal estima dos periodos por mes. |
| `45_SP_MONTO_MAXIMO_FIAR(cliente)` | T7b, S27. Exige `CREDITO_VENDER` (lee el ingreso). Cuánto se le puede fiar al cliente, para mostrarlo al guardar su perfil: lo menor entre el límite por cliente menos lo que ya debe (`DISPONIBLE_LIMITE`) y el capital cuya cuota entra en la capacidad al plazo máximo de la política, con la tasa base de la política para la inicial mínima más el aumento por plazo, sin promociones (`CAPITAL_POR_CAPACIDAD`). `MONTO_MAXIMO` se redondea hacia abajo a múltiplo de 500 (8813.51 → 8500.00). Sin perfil o sin tasa base devuelve `MONTO_MAXIMO` NULL y el `MOTIVO`. Devuelve también `ID_CLIENTE`, `CEDULA`, `NOMBRE`, `CAPACIDAD_MENSUAL`, `TASA_REFERENCIA` y `PLAZO_REFERENCIA`. |
| `45_SP_GUARDAR_PERFIL_CREDITO(cliente, ingreso, fecha_inicio_empleo)` | Guarda/actualiza el perfil; exige sesión `CREDITO_VENDER`, ingreso > 0 y fecha laboral no futura; el actor se toma de la sesión y queda auditado. |
| `45_SP_OBTENER_PERFIL_CREDITO(cliente)` | Devuelve los datos sensibles solo con `CREDITO_VENDER`; sin perfil devuelve cero filas. `CREDITO_VER` se rechaza por la guarda de base. |
| `45_SP_AUTORIZAR_CREDITO(usuario, credencial, cliente, lineas, inicial, plazo, frecuencia, tasa, motivo)` | Excepción gerencial (T6a2b). Sin motivo devuelve `MOTIVO` y con la propuesta incompleta `PROPUESTA`, sin intentar la clave. Clave del gerente: el derivado PBKDF2 de la app, igual que en el login, con su bloqueo de 5 fallos en 15 minutos. Bloquea la fila del usuario mientras cuenta y registra el intento, así los intentos en paralelo no se saltean el bloqueo. Exige `CREDITO_APROBAR`. Devuelve `RESULTADO` (`OK`, `CLAVE`, `BLOQUEADO`, `INACTIVO`, `SIN_PERMISO`, `MOTIVO`, `PROPUESTA`), `MINUTOS` y `TOKEN` ligado a la propuesta. |
| `45_SP_CREAR_FINANCIAMIENTO(venta, inicial, plazo, frecuencia, tasa_cotizada, cuotas JSON, autorizacion, empleado, dia_pago)` | Corre dentro de la transacción del cierre (ver abajo). |

En la venta fiada se admite un plazo de 1 a 600 meses en pantalla; la base valida el máximo aplicable e informa el motivo si se supera. Tras una cotización exitosa, la pantalla muestra por producto la promoción y su alcance o la política general, con la tasa base de la línea y la tasa anual del contrato con dos decimales. La tasa recomendada del contrato puede incluir incrementos por plazo y la tasa final puede elegirse dentro de la banda. Si el detalle no está disponible, la venta continúa sin mostrarlo.

### Lo que valida `45_SP_CREAR_FINANCIAMIENTO`

Este SP no confía en la pantalla:
- **Condiciones:** las recalcula con las líneas reales; rechaza con `ERROR: LA TASA PROPUESTA ESTA FUERA DE LA BANDA PERMITIDA.` una tasa fuera de la banda del cliente.
- **Inicial:** lo pagado tiene que ser exactamente la inicial.
- **Cuotas:**
  - cantidad según la frecuencia y numeración 1..n;
  - capital > 0 e interés ≥ 0;
  - vencimientos futuros y crecientes;
  - S37: `dia_pago` NULL o 0 omite la opción; 1–31 la elige, y fuera de rango devuelve `ERROR: EL DIA DE PAGO DEBE ESTAR ENTRE 1 Y 31.`. La primera fecha debe ser exactamente la calculada desde la fecha actual del servidor: mensual sin opción el mismo día del mes siguiente ajustado; con opción la primera fecha ajustada al día elegido al menos 15 días después; quincenal sin opción el próximo 15 o fin de mes estrictamente posterior, con opción el 15 del mes siguiente. Además se conserva el límite de 47 días, el mínimo mensual de 15 días, los meses consecutivos y el ancla mensual (con opción, el día elegido ajustado); quincenal alterna 15 y fin de mes. Un calendario inválido devuelve `ERROR: EL CALENDARIO DE CUOTAS NO RESPETA LA FRECUENCIA NI LOS PLAZOS PERMITIDOS.`;
  - la suma del capital igual al capital financiado.
  - **el calendario tiene que ser el de la calculadora de C1:** el interés de
    cada cuota es `saldo × tasa / (100 % × periodos)`, redondeado half-up en
    aritmética entera exacta. Las cuotas son iguales salvo la última, que no
    se aparta más de 2 centavos por cuota.
- **Aprobación:** mora actual exige un token de `45_SP_AUTORIZAR_CREDITO` ligado a la propuesta; sin él el alta falla con `ERROR: ESTE CREDITO REQUIERE UNA AUTORIZACION GERENCIAL LIGADA A LA COTIZACION.` y con uno vencido, usado, distinto o de un aprobador sin permiso, con `ERROR: LA AUTORIZACION GERENCIAL NO ES VALIDA PARA ESTA COTIZACION (VENCIDA, USADA O DISTINTA).`. El tope global y la banda de tasa se validan antes y ninguna autorización los saltea.

El contrato nace `ACTIVO` con sus líneas, sus cuotas y la copia JSON de las
condiciones.

## App: abonos, cartera y estado de cuenta (T4b/T5)

Ventas (submenú) ofrece consultas de crédito y acciones de cobro con la misma regla de permisos
que el resto del menú (`credito_cobro.cpp`, `credito_cartera.cpp`; el menú está en `ventas.cpp`):

| Opción | Permiso | Qué hace |
|---|---|---|
| Cobrar cuota (credito) | `CREDITO_COBRAR` | Cliente por cédula o ID → contrato activo → cuotas y cancelación de hoy → monto (Enter = próxima cuota, `t` = cancelación total) → método → confirmar → `45_SP_REGISTRAR_ABONO`. Pide un turno ABIERTO (si hay varios, elige uno). Una clave `UUID` por confirmación. Ante resultado incierto por corte de conexión, no reintenta a ciegas: muestra la misma clave y pasos de conciliación. |
| Reimprimir recibo | `CREDITO_COBRAR` o `CREDITO_VER` | Rearma el recibo desde la base (foto del cobro: `PAGOS.SALDO_RESTANTE` y `APLICACIONES_PAGO`). Un abono anulado sale marcado `ANULADO` con fecha y motivo. |
| Reversar abono | `CREDITO_REVERSAR` | Lista los abonos de turnos ABIERTOS, pide el ID y el motivo (obligatorio) y llama a `45_SP_REVERSAR_ABONO`. Muestra su mensaje, incluido el `AVISO` si el bono ya fue pagado. |
| Cartera de credito | `CREDITO_VER` | Lista contratos activos con saldo positivo, separa pendientes y vencidos, y muestra mora/interés/capital/total desde `VW_CUOTA_SALDO`. |
| Estado de cuenta | `CREDITO_VER` | Por cliente y contrato, muestra condiciones, calendario, pagos y aplicaciones por cuota. Los reversos quedan visibles con fecha, actor y motivo como historia; no cuentan en el saldo vigente. |

**Recibo (S22).** Número `REC-<ID_PAGO>`, fecha, cliente y cédula, contrato y venta, monto cobrado,
método, desglose por cuota (mora, interés, capital), saldo restante, estado del contrato al cobro y
cajero. Se muestra en pantalla y se guarda en `recibos/REC-<ID_PAGO>.txt` (UTF-8, carpeta relativa al
directorio de trabajo; `recibos/` está en `.gitignore`). Siempre se arma desde la base, así que la
pantalla, el archivo y la reimpresión coinciden, y un replay no cambia el contenido.

**Anular pago (contado).** Para un pago de una venta fiada, la base rechaza `SP_ANULAR_PAGO` y la pantalla
apunta a `Reversar abono`. Los pagos de contado no cambian.

## Reglas de crédito desde la app: borrador y publicación (T1 reglas-credito)

La política se versiona: `POLITICAS_CREDITO.ESTADO` es `BORRADOR` (en edición), `VIGENTE` (la que usan las ventas, con `VIGENTE = 1`) o `HISTORICA` (con `VIGENTE` NULL). `CK_POLITICA_ESTADO` ata ESTADO a VIGENTE; `UQ_POLITICA_BORRADOR` (columna generada `BORRADOR_UNICO`) deja a lo sumo un borrador. Al publicar se guarda `ID_EMPLEADO_PUBLICA` y `FECHA_PUBLICACION`.

Ninguna venta, cotización ni monto máximo lee un borrador: siguen leyendo solo `VIGENTE = 1` y sus tasas. Los contratos conservan el ID de la política con la que se aprobaron.

| Procedimiento | Qué hace | Errores principales (exactos) |
|---|---|---|
| `45_SP_CREAR_BORRADOR_POLITICA()` | Copia la vigente y todas sus tasas. Si ya hay borrador, lo devuelve (`CREADO` 0). | `NO HAY UNA POLITICA DE CREDITO VIGENTE.` |
| `45_SP_DESCARTAR_BORRADOR_POLITICA()` | Borra el borrador y sus tasas. | `NO HAY BORRADOR DE POLITICA DE CREDITO PARA DESCARTAR.` |
| `45_SP_EDITAR_BORRADOR_POLITICA(inicial, plazo, limite, topes x3, gracia, mora, aumento puntos, aumento meses, capacidad %)` | Cambia los valores del borrador; los límites son los CHECK de la tabla, con mensaje en español. La capacidad % es el último parámetro (11). | `LA INICIAL MINIMA DEBE ESTAR ENTRE 0 Y 100.` (y los demás de cada campo); `LA CAPACIDAD DE PAGO DEBE ESTAR ENTRE 1 Y 100 POR CIENTO.`; NULL: `FALTA UN VALOR DE LA POLITICA.` |
| `45_SP_AGREGAR_TASA_BORRADOR(plazo desde, plazo hasta, inicial desde, inicial hasta, tasa)` | Nueva fila de tasa en el borrador. | Mensajes de rango; el solape lo da `TR_TASA_SIN_SOLAPE_INS`: `EL RANGO DE PLAZO E INICIAL SE SOLAPA CON OTRA FILA DE LA MISMA TABLA DE TASAS.` |
| `45_SP_CAMBIAR_TASA_BORRADOR(id tasa, ...)` / `45_SP_BORRAR_TASA_BORRADOR(id tasa)` | Cambia o borra una fila, solo si es del borrador. | `LA TASA NO ESTA EN EL BORRADOR DE POLITICA.` |
| `45_SP_VALIDAR_BORRADOR_POLITICA()` | No cambia nada. Resultado 1: `VALIDO`/`INVALIDO` con cantidad de huecos y solapes. Resultado 2: cada rango (plazo e inicial inclusivos, en %). | `NO HAY BORRADOR DE POLITICA DE CREDITO PARA VALIDAR.` |
| `45_SP_PUBLICAR_BORRADOR_POLITICA()` | Valida; si hay huecos o solapes no cambia nada. Si está completo: la vigente pasa a `HISTORICA`, el borrador a `VIGENTE`, con quién y cuándo. | `NO SE PUBLICA: LA TABLA DE TASAS TIENE n HUECO(S) Y m SOLAPE(S). VEA LA VALIDACION.` |
| `45_SP_LEER_POLITICA_VIGENTE()` / `45_SP_LEER_BORRADOR_POLITICA()` | Cabecera y tasas de la vigente / del borrador (sin borrador, sin filas). La cabecera termina en `CAPACIDAD_PCT`. | — |

Reglas de validación de huecos: el plazo cubre 1..`PLAZO_MAXIMO_MESES` y la inicial cubre `INICIAL_MINIMA_PCT`..100. Los rangos son `[min, max)`; el 100 % solo queda cubierto por una fila sin tope (`INICIAL_MAX` NULL). Un rango sin cubrir es `HUECO`; uno cubierto dos veces es `SOLAPE`.

Aumento por plazo (S4): mientras ninguna política se haya publicado desde la app (`FECHA_PUBLICACION` nula en todas), el borrador nuevo arranca con `INCREMENTO_TASA_PUNTOS = 0`. Después copia el aumento de la vigente.

Permisos: todas las puertas exigen `CREDITO_POLITICAS` (`EXIGIR = 1`); los internos (`45_SP_EMPLEADO_SESION_POLITICA`, `45_SP_CALCULAR_HUECOS_BORRADOR`, `45_SP_VALIDAR_TASA_BORRADOR`, `45_SP_LEER_POLITICA`) lo tienen sin exigir. Migración y rollback: `db/migraciones/2026-12-31-reglas-credito.sql` y `...-rollback.sql`; prueba: `db/test-reglas-credito.sh`.

### App: Reglas de credito (T2 reglas-credito, S6)

- Ventas → "Reglas de credito" (solo `CREDITO_POLITICAS`: ADMIN y GERENTE; VENDEDOR no la ve).
- **Ver politica vigente**: inicial mínima, plazo máximo, límite general, topes por categoría, días de gracia,
  mora, aumento por plazo (puntos cada N meses), capacidad de pago (% del ingreso para cuotas, `CAPACIDAD_PCT`,
  por ejemplo "Capacidad de pago (% del ingreso para cuotas): 30%") y la tabla de tasas. Sin tasas: "Sin tasas cargadas.".
  Muestra quién y cuándo publicó (o "sin registro desde la app").
- **Editar borrador**: crea el borrador (copia de la vigente y sus tasas) o lo retoma ("Borrador existente").
  Con borrador abierto, el menú es: Cambiar valores de la politica; Agregar tasa; Cambiar tasa; Borrar tasa;
  Validar; Publicar (pide confirmación); Descartar (pide confirmación); Volver (el borrador queda).
- Rangos en la app, siempre inclusivos (como se muestran): "4 a 6 meses", "30% a 49.99%", "24 meses a sin límite",
  "50% a sin límite". Al agregar/cambiar: plazo hasta y inicial hasta son inclusivos; vacío (o `-` al cambiar) =
  sin límite; una inicial hasta 100 o más = sin límite. La base guarda el límite exclusivo (`hasta + 1` mes o
  `+ 0.01` %), así que la app convierte y muestra lo mismo que guarda.
- Aumento por plazo: se edita en la misma pantalla. El borrador de la primera publicación desde la app
  arranca en 0 puntos (S4).
- Limite general (`LIMITE_CLIENTE`, techo de deuda total por cliente): "Ver politica vigente" y el formulario
  de "Cambiar valores de la politica" lo muestran como "Limite general de credito (techo de deuda por cliente)".
  Si el valor cambia, la pantalla muestra `Limite general de credito (techo de deuda por cliente): RD$<antes> ->
  RD$<despues>` y pide `Confirmar el cambio del limite general? (s/n):`. "n" imprime `Cambio cancelado: el
  borrador sigue igual.` y no llama a la base; "s" guarda con `45_SP_EDITAR_BORRADOR_POLITICA`. Sin cambio no hay
  confirmación. Montos sin separador de miles, como el resto de la pantalla (`RD$100000.00`). Solo `CREDITO_POLITICAS`.
- Capacidad de pago (`CAPACIDAD_PCT`, T2 capacidad-credito, S3/S4): último campo de "Cambiar valores de la politica"
  ("Capacidad de pago (% del ingreso para cuotas) [30%]"). Rango 1 a 100 (la base lo valida con CHECK y el mensaje
  `ERROR: LA CAPACIDAD DE PAGO DEBE ESTAR ENTRE 1 Y 100 POR CIENTO.`, que se muestra tal cual). Si cambia, la pantalla
  muestra `Capacidad de pago (% del ingreso para cuotas): 30% -> 40%` y pide `Confirmar el cambio de la capacidad de
  pago? (s/n):`; "n" cancela sin llamar a la base. Si cambian el limite y la capacidad a la vez, se piden las dos
  confirmaciones (primero la del limite). Lo fuera de rango pide la confirmación antes de llegar a la base. Sin cambio
  no hay confirmación. El borrador nuevo copia la vigente; publicar la lleva con la política.
- Validar lista cada hueco o solape con su rango (`HUECO: plazo 7 a 12 meses, inicial 20% a 49.99%`).
  Publicar rechazado muestra el conteo de la base (`NO SE PUBLICA: ... n HUECO(S) Y m SOLAPE(S)...`) y después
  la lista. Los errores de la base (solape, CHECK de rango) se muestran tal cual.
- Procedimientos que llama la app (todos exigen `CREDITO_POLITICAS`, `EXIGIR = 1`, y tienen `EXECUTE` para
  `balbu_app` en `db/grant-minimos.sql`): `45_SP_LEER_POLITICA_VIGENTE`, `45_SP_LEER_BORRADOR_POLITICA`,
  `45_SP_CREAR_BORRADOR_POLITICA`, `45_SP_DESCARTAR_BORRADOR_POLITICA`, `45_SP_EDITAR_BORRADOR_POLITICA`,
  `45_SP_AGREGAR_TASA_BORRADOR`, `45_SP_CAMBIAR_TASA_BORRADOR`, `45_SP_BORRAR_TASA_BORRADOR`,
  `45_SP_VALIDAR_BORRADOR_POLITICA`, `45_SP_PUBLICAR_BORRADOR_POLITICA`.
- Código: `credito_reglas.cpp/.h` (menú desde `ventas.cpp`).
- Pase a producción: `db/archivo/pases/pase-reglas-credito.sh` (guía `db/archivo/pases/PASE-REGLAS-CREDITO.md`); tras el pase la base no tiene tasas hasta que el dueño publique desde la app. Ensayo en la copia del laboratorio: respaldo, re-ejecución sin cambios, plan B (esquema y grants idénticos al previo), rollback dos veces sobre copia post-pase y smoke de app.
- Pase a producción del techo (techo-credito T3): `db/archivo/pases/pase-techo-credito.sh` (guía `db/archivo/pases/PASE-TECHO-CREDITO.md`). Migración `db/migraciones/2027-01-01-techo-credito.sql`: recrea `45_SP_TOPE_CREDITO_CLIENTE` y `45_SP_FIJAR_TOPE_CREDITO_CLIENTE` con `LIMITE_CLIENTE` de la política vigente; no agrega columnas ni permisos. Exige reglas y topes ya aplicados; el paso de grants debe dejar los EXECUTE de cada cuenta `balbu_app` y `PERMISO_POR_RUTINA` como estaban. Rollback `2027-01-01-techo-credito-rollback.sql` (se niega si el límite vigente no es 100000). Prueba offline: `db/archivo/pases/test-pase-techo-credito-offline.py`.
- Capacidad de pago editable (capacidad-credito T3): `db/archivo/pases/pase-capacidad-credito.sh` (guía `db/archivo/pases/PASE-CAPACIDAD-CREDITO.md`). Migración `db/migraciones/2027-01-02-capacidad-credito.sql`: `POLITICAS_CREDITO.CAPACIDAD_PCT` (1..100, 30 por defecto) y recrea seis rutinas (monto máximo, condiciones, alta, editar con 11 parámetros, leer y crear borrador); no agrega permisos ni procedimientos. Exige techo, reglas y topes ya aplicados; el paso de grants debe dejar los EXECUTE de cada cuenta `balbu_app` como estaban. Rollback `2027-01-02-capacidad-credito-rollback.sql` (se niega si cualquier política tiene un % distinto de 30). Prueba offline: `db/archivo/pases/test-pase-capacidad-credito-offline.py`.

## Condiciones previas del fiado

Antes de pedir la inicial, la app consulta `45_SP_CONDICIONES_PREVIAS(P_LINEAS, P_ID_CLIENTE)` y muestra la promoción y alcance de cada producto, o política general, junto con la inicial mínima ponderada y el menor plazo máximo. El plazo se limita al máximo mostrado. Si la consulta no está disponible, no se muestra la vista previa y se conserva el rango 1..600; la cotización posterior sigue validando todas las condiciones. La vista previa no valida cédula, capacidad ni límites. Es informativa: cambios posteriores de política o promoción pueden cambiar la cotización.

La migración es `db/migraciones/2027-01-06-condiciones-previas-credito.sql`, con rollback y grants separados. Devuelve un conjunto de filas por producto con `ID_PRODUCTO`, `NOMBRE_PRODUCTO`, `ID_PROMOCION`, `NOMBRE_PROMOCION`, `ALCANCE`, `NOMBRE_ALCANCE`, `PRECIO`, `INICIAL_MINIMA`, `INICIAL_MINIMA_PCT` y `PLAZO_MAXIMO`.

## Promociones desde la app (T1 promociones-credito)

Una promoción nace `INACTIVA`. Se administra con `CREDITO_POLITICAS` (GERENTE y ADMIN). Migración:
`db/migraciones/2027-01-03-promociones-credito.sql`; vuelta atrás: `...-rollback.sql`, que se niega si alguna
promoción tiene `FECHA_ULTIMO_CAMBIO` (la creó o cambió un procedimiento nuevo: quitar esa auditoría es decisión
del propietario). Prueba: `db/test-promociones-credito.sh`.
Pase a producción (T3): `db/pase-promociones-credito.sh` (guía `db/PASE-PROMOCIONES-CREDITO.md`); exige topes, reglas, techo y capacidad aplicados. Agrega solo la auditoría, 15 rutinas y sus permisos; el EXECUTE de `balbu_app` queda en los 12 públicos de cada cuenta y en ninguno de los internos. Prueba offline: `db/test-pase-promociones-credito-offline.py`.

| Procedimiento | Qué hace | Errores principales (exactos) |
|---|---|---|
| `45_SP_CREAR_PROMOCION(nombre, inicio, fin, categoría, producto, inicial mínima, plazo máximo)` | Alta inactiva; devuelve `ID_PROMOCION`. Inicial o plazo en NULL = los de la política. | `EL NOMBRE DE LA PROMOCION ES OBLIGATORIO.`; `LA PROMOCION ES DE UN PRODUCTO O DE UNA CATEGORIA, NO DE LAS DOS.`; `EL PRODUCTO NO EXISTE.`; `LA FECHA DE FIN ES ANTERIOR A LA DE INICIO.` |
| `45_SP_EDITAR_PROMOCION(id, mismos campos)` | Cambia los datos. Solo si está inactiva y sin uso. | `LA PROMOCION YA FUE USADA EN UN CREDITO; SOLO SE PUEDE DESACTIVAR O ACORTAR.`; `DESACTIVE LA PROMOCION ANTES DE CAMBIARLA.` |
| `45_SP_AGREGAR_TASA_PROMOCION(id, plazo desde, plazo hasta, inicial desde, inicial hasta, tasa)` / `45_SP_CAMBIAR_TASA_PROMOCION(id tasa, ...)` / `45_SP_BORRAR_TASA_PROMOCION(id tasa)` | Tabla propia de la promoción; mismos límites y solape que la de la política. | `LA TASA NO ESTA EN UNA PROMOCION.`; el solape: `EL RANGO DE PLAZO E INICIAL SE SOLAPA...` |
| `45_SP_VALIDAR_PROMOCION(id)` | No cambia nada. Resultado 1: `VALIDO`/`INVALIDO` con HUECOS, SOLAPES y PROMOCIONES_SOLAPADAS. Resultado 2: cada problema. | `LA PROMOCION NO EXISTE.` |
| `45_SP_ACTIVAR_PROMOCION(id)` | Activa si cumple lo de abajo; guarda quién y cuándo. | `LA PROMOCION YA VENCIO; NO SE PUEDE ACTIVAR.`; `SE PISA CON LA PROMOCION <id> (<nombre>).`; `NO SE ACTIVA: LA TABLA DE TASAS TIENE n HUECO(S) Y m SOLAPE(S). VEA LA VALIDACION.` |
| `45_SP_DESACTIVAR_PROMOCION(id)` | Pasa a inactiva, también si ya se usó. Guarda quién y cuándo. | `LA PROMOCION YA ESTA INACTIVA.` |
| `45_SP_ACORTAR_PROMOCION(id, nueva fecha de fin)` | Adelanta el fin (entre el inicio y el fin actual, sin incluirlo). Permitido aunque esté usada o activa. | `ACORTAR SOLO PUEDE ADELANTAR LA FECHA DE FIN.`; `LA NUEVA FECHA DE FIN ES ANTERIOR AL INICIO.` |
| `45_SP_BORRAR_PROMOCION(id)` | Borra una inactiva que nunca se usó, con sus tasas. | `LA PROMOCION YA FUE USADA EN UN CREDITO; NO SE PUEDE BORRAR.`; `DESACTIVE LA PROMOCION ANTES DE BORRARLA.` |
| `45_SP_LISTAR_PROMOS_VENTA_PRODUCTO(id_producto)` | Todas las promociones activas/vigentes que aplican al producto; permiso `GESTIONAR_VENTAS`, sin prioridad. | `EL PRODUCTO NO EXISTE.` |
| `45_SP_LISTAR_PROMOCIONES()` | Todas, con VIGENCIA `INACTIVA` / `FUTURA` / `VIGENTE` / `VENCIDA`, ALCANCE, USADA y al final `NOMBRE_ALCANCE` (nombre del producto o categoría, o `General`). | — |
| `45_SP_LEER_PROMOCION(id)` | Cabecera (con auditoría, USADA y al final `NOMBRE_ALCANCE`) y tabla propia. | `LA PROMOCION NO EXISTE.` |

Reglas:

- **Usada**: alguna línea financiada (`FINANCIAMIENTO_LINEAS.ID_PROMOCION`) la referencia.
- **Cambios**: datos, tabla y borrado exigen promoción inactiva y sin uso (una activa ya está en vigor).
  Desactivar y acortar siempre son válidos.
- **Activar** (`45_SP_ACTIVAR_PROMOCION`): no vencida; sin pisarse con otra `ACTIVA` del mismo nivel (mismo
  producto, misma categoría o ambas generales; fechas inclusivas). Niveles distintos pueden solaparse: manda la
  prioridad producto > categoría > general (`45_SP_CONDICIONES_CREDITO`, sin cambios). Con tabla propia, debe
  cubrir sin huecos ni solapes plazo 1..plazo máximo efectivo e inicial mínima efectiva..100 (mismas reglas
  semiabiertas que el borrador de política). Efectivo = el valor de la promoción o, si es NULL, el de la
  política vigente. Sin tabla propia, es válida.
- Auxiliares internos (sin permiso propio): `45_SP_CALCULAR_CHOQUES_PROMOCION`, `45_SP_VALIDAR_DATOS_PROMOCION`,
  `45_SP_PUEDE_CAMBIAR_PROMOCION`. Reutiliza `45_SP_EMPLEADO_SESION_POLITICA` y `45_SP_VALIDAR_TASA_BORRADOR`.

### App: Promociones (T2 promociones-credito, S1-S4, S6)

- Ventas → Reglas de credito → **Promociones** (solo `CREDITO_POLITICAS`: ADMIN y GERENTE; VENDEDOR no ve
  Reglas de credito). Menú: Listar promociones; Crear promocion; Ver o administrar una promocion (pide el ID;
  Enter vacío muestra la lista completa y vuelve a pedirlo).
- **Listar**: ID, nombre, desde y hasta (YYYY-MM-DD), alcance (general, categoría, producto o marca),
  inicial/plazo (`inicial 30%, plazo 6 meses` o `de la politica`), estado (`INACTIVA`, `FUTURA`, `VIGENTE`,
  `VENCIDA`, de `VIGENCIA`) y si fue usada (`Si`/`No`). Sin filas: `No hay promociones.`. El alcance muestra el nombre del producto, categoría o marca y su ID, devueltos por los procedimientos de lectura;
  `balbu_app` no necesita SELECT directo sobre PRODUCTOS.
- **Crear** (queda inactiva): nombre, desde y hasta (YYYY-MM-DD; formato mal = `Formato invalido: use
  YYYY-MM-DD`), alcance 1 general / 2 categoría / 3 producto / 4 marca (se elige con los selectores de abajo; ya no se
  escribe el ID), inicial mínima y plazo máximo (Enter = los de la política). Mensaje: `Promocion creada: #<id>
  (inactiva).` seguido de `Alcance: ...`.
- **Selector de producto** (alcance 3; `SP_CONSULTAR_PRODUCTOS_FILTRADO`, modo `EXCLUIR` como la venta; solo
  `ACTIVO`, con `CONSULTAR_PRODUCTOS`): `Buscar producto por: 1. Nombre o codigo 2. Categoria 3. Marca`. Modo 1
  busca en la base (nombre parcial o código exacto); 2 y 3 traen el catálogo y filtran por categoría o marca
  (sin distinguir mayúsculas). Lista numerada: `N. nombre | categoría | marca | $precio`, luego `Numero de la
  lista (Enter = buscar de nuevo)`. Elegido: `Producto: <nombre> (#<id>)`. Sin resultados: `Sin resultados para
  '<texto>'. Pruebe otra busqueda.`; número fuera de la lista: `Numero invalido: elija un numero de la lista (1 a N).`;
  ambos vuelven a buscar. Enter en el modo o en el texto cancela (`Operacion cancelada: no se creo la promocion.`).
- **Selector de categoría** (alcance 2; `SP_LISTAR_CATEGORIAS`, `CATEGORIAS_VER`; solo `ACTIVO`): `Categoria a
  buscar (Enter = todas)` filtra por nombre; lista `N. nombre (#<id>)`; `Numero de la categoria (Enter =
  cancelar)`; elegida: `Categoria: <nombre> (#<id>)`.
- **Selector de marca** (alcance 4; `45_SP_LISTAR_MARCAS_PROMOCION`, `CREDITO_POLITICAS`; solo `ACTIVA`):
  `Marca a buscar (Enter = todas)` filtra por nombre; lista `N. nombre (#<id>)`; `Numero de la marca (Enter =
  cancelar)`; elegida: `Marca: <nombre> (#<id>)`. La promoción aplica a los productos de esa marca.
- Listas largas: se muestran 20 filas (productos incluyen `Coincidencias: N`) y `Se muestran las primeras 20 de N. Refine la busqueda
  para ver las demas.`. Sin paginar: el usuario afina el texto.
- `balbu_app` usa `EXECUTE` sobre `SP_CONSULTAR_PRODUCTOS_FILTRADO`, `SP_LISTAR_CATEGORIAS` y el lector de marcas
  (`db/grant-minimos.sql`).
- **Ver o administrar** (por ID): submenú con Ver datos y tabla de tasas (con `Sin tabla propia: usa la tabla de la
  politica vigente.` si no tiene); Editar datos (Enter conserva nombre, fechas y alcance; el alcance usa los mismos
  selectores: si no cambia, `Cambiar el producto <nombre> (#<id>)? (s/n) [n]` o la categoría o marca; `-` devuelve inicial/plazo
  a la política); Agregar, Cambiar y Borrar tasa (mismos rangos inclusivos que la política); Validar; Activar;
  Desactivar; Acortar fecha de fin; Borrar; Volver.
- **Validar**: `Promocion VALIDA: sin huecos, solapes ni promociones pisadas.` o `Promocion INVALIDA: h hueco(s), s
  solape(s) y p promocion(es) pisada(s).` seguido de la lista (`HUECO: ...`, `SOLAPE: ...`,
  `PROMOCION: se pisa con #<id> (<nombre>)`).
- **Activar, desactivar y borrar** piden confirmación (`s/n`; `n` = `Operacion cancelada: no se cambio nada.`).
  Activar con tabla incompleta muestra el mensaje de la base y la lista; cualquier otro rechazo (solape con la
  promoción que nombra, vencida, ya activa) se muestra tal cual. Editar, cambiar tablas o borrar una activa
  pide desactivarla antes (mensaje de la base). Acortar solo adelanta. Los errores de la base se muestran tal cual.
- Procedimientos que llama la app (`CREDITO_POLITICAS`, `EXECUTE` para `balbu_app` en `db/grant-minimos.sql`):
  `LISTAR`, `LEER`, tres de tasas, `VALIDAR`, `ACTIVAR`, `DESACTIVAR`, `ACORTAR`, `BORRAR`, y para crear y
  editar (cualquier alcance) `CREAR_PROMOCION_V3` y `EDITAR_PROMOCION_V3` (promociones-venta T2). Las
  versiones anteriores (sin V, V2) siguen en la base pero la app ya no las llama ni tiene `EXECUTE`.
  Después del plazo la pantalla pide `Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por
  unidad) [<actual>]:` (Enter = el actual; al crear, sin descuento) y, con 2 o 3, `Porcentaje de descuento (%)`
  o `Monto de descuento por unidad (RD$)` (Enter conserva el valor si no cambia el tipo). La ficha muestra
  `Descuento: ...` y la lista agrega la columna `DESCUENTO`. El rango lo valida la base y su mensaje se
  muestra tal cual. Código: `credito_reglas.cpp` (`promocionesUI`).
- Prueba: `db/test-promociones-credito-app.sh` (FIFO; fixtures `ZZ PROM APP`, que borra al salir; compara una
  foto de las promociones ajenas). Solo `BALBU_TECH_TEST_LAB` (127.0.0.1:3310).

## Permisos

Los permisos se asignan a los roles solo cuando la corrida los crea. Así,
reimportar no devuelve un permiso que se quitó a mano.

| Permiso | Roles |
|---|---|
| `CREDITO_VENDER` | VENDEDOR, SUBGERENTE, GERENTE, ADMIN |
| `CREDITO_COBRAR` | VENDEDOR, SUBGERENTE, GERENTE, ADMIN |
| `CREDITO_APROBAR` | SUBGERENTE, GERENTE, ADMIN |
| `CREDITO_REVERSAR` | GERENTE, ADMIN |
| `CREDITO_POLITICAS` | GERENTE, ADMIN (política, promociones y tasas) |
| `CREDITO_VER` | CONTABILIDAD, VENDEDOR, SUBGERENTE, GERENTE, ADMIN |

El abono y la cotización se abren con `CREDITO_COBRAR`; el reverso, solo con `CREDITO_REVERSAR`.

## Pruebas

`db/test-credito-esquema.sh` (solo `BALBU_TECH_TEST`) cubre:
- la política base y la política vigente única;
- las reglas de las promociones;
- los solapes de tasas al insertar y al actualizar, con rangos contiguos permitidos;
- la estructura de contratos, cuotas y aplicaciones;
- la matriz de permisos exacta.

`db/test-topes-credito.sh` (T1) cubre los topes por categoría (ESTANDAR, ELEVADO, FAVORABLE), el tope
manual por encima y por debajo de la categoría, el techo general, el motivo obligatorio, la guarda
`CREDITO_POLITICAS` (VENDEDOR rechazado), que quitar el tope vuelve a la categoría, que cotizar,
monto máximo y crear dan la misma cifra y que los contratos existentes no cambian.

`db/test-topes-credito-app.sh` (T2) maneja la app por FIFO con fixtures `ZZ TOPE` (GERENTE y VENDEDOR
con el hash del admin, borrados al salir) y cubre: VENDEDOR no ve la opción; GERENTE y ADMIN la ven y
fijan el tope con motivo y empleado; el techo general rechaza con el mensaje exacto; quitar el tope; el
monto de "Se le puede fiar" sigue al tope manual, y el perfil muestra categoría, tope y origen.

`db/test-credito-alta.sh` (C3-A/T6a2a) cubre, en una transacción que se revierte:
- el ejemplo del celular y el cargador, promociones y rechazos previos;
- perfil, antigüedad, mora e historial móvil de 12 meses;
- límites inclusivos de bandas y rechazo de tasas fuera de banda;
- capacidad con la tasa candidata, cuotas mensuales/quincenales e invalidación de frecuencia;
- revalidación de cuotas reales al crear, fallo cerrado de excepciones y mensajes exactos;
- la vista de pendientes. El corte T6a2a pasó 68 casos en `BALBU_TECH_TEST_LAB`.

`db/test-credito-pos.sh` maneja la app por FIFO y cubre cotización, cancelación, tasa y cierre:
- venta fiada completa desde la caja (promo, inicial, efectivo entregado/vuelto, cuotas y contrato; rechaza un monto recibido menor que la inicial);
- fallo después del cierre de líneas, pero antes del commit (todo revierte, incluido el stock).

`db/test-reglas-credito-app.sh` (T2 reglas-credito) maneja la app por FIFO con fixtures `ZZ REGLAS` (GERENTE y
VENDEDOR con el hash del admin) y cubre: VENDEDOR no ve la opción; GERENTE la ve; ver la vigente; crear el
borrador con aumento 0; cambiar la mora solo en el borrador; agregar tasas, con el solape y el CHECK de la base
tal cual; borrar y cambiar una tasa; validar con la lista exacta de huecos; publicar rechazado (conteo y lista);
publicar completo (la vigente nueva, la anterior queda histórica); descartar; cambiar el límite general con
confirmación ("n" lo deja igual, "s" lo guarda, sin cambio no pregunta). Al salir restaura la vigente
original y borra la política de prueba (compara una foto de POLITICAS_CREDITO y TASAS_CREDITO). Solo
`BALBU_TECH_TEST_LAB` (127.0.0.1:3310).

`db/test-promociones-credito-app.sh` (T2 promociones-credito) maneja la app por FIFO con fixtures `ZZ PROM APP`
(GERENTE y VENDEDOR con el hash del admin) y cubre: VENDEDOR no ve Reglas de credito; GERENTE ve Promociones; crear
(errores de fecha, fin anterior con el mensaje de la base; alcance general; categoría y producto con sus selectores:
búsqueda por nombre, código, categoría y marca, número inválido, sin resultados, cancelar, lista de 21 con aviso); listar con estados; ver ("Sin tabla propia"); editar; tabla de tasas (solape, cambiar, borrar ajena y
propia); validar (VALIDO, huecos y promoción que se pisa); activar (cancelar, tabla incompleta con lista, solape
del mismo nivel, niveles distintos válidos, dos veces); desactivar dos veces; acortar (adelantar y extender);
borrar. Editar: cambio de producto a categoría con el selector y Enter/`n` que mantienen el alcance. Crea 21
productos `ZZ PROM APP LISTA` para la lista larga. Al salir borra sus fixtures y compara una foto de las promociones y
tasas ajenas. Solo `BALBU_TECH_TEST_LAB` (127.0.0.1:3310). No cubre: promoción usada (no hay línea financiada en la prueba) ni estado VENCIDA.
