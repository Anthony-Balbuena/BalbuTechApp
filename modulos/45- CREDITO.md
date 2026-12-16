# Módulo 45 — CREDITO

Ventas fiadas: la venta se cobra en una inicial más cuotas quincenales o
mensuales, con interés opcional. Este módulo es la **fase C2**: el esquema, las
reglas que viven en la base y los permisos. La app todavía no lo usa; el alta
de la venta fiada llega en C3 y los abonos en C4.

- **Archivo:** `modulos/45- CREDITO.sql`. Es idempotente: se puede reimportar.
- **Bases existentes:** `db/migraciones/2026-12-16-credito-esquema.sql` (copia
  exacta del módulo con encabezado; manual, con respaldo previo). Vuelta atrás:
  `2026-12-16-credito-esquema-rollback.sql`, que se niega si ya hay datos de
  crédito.
- **Cálculo:** las cuotas y la búsqueda de tasa están en
  `calculadora_credito.{h,cpp}` (C1). Esta base guarda lo que esa calculadora
  produce.

## Principios

1. **Una venta fiada es una sola venta.** Los abonos reducen una deuda: no son
   ventas nuevas ni descuentan inventario otra vez.
2. **El saldo no se guarda.** Saldo = cuotas − aplicaciones de pagos. No hay
   una columna `SALDO` que se pueda desincronizar.
3. **No se borran pagos de crédito.** `SP_ANULAR_PAGO` borra el pago;
   `APLICACIONES_PAGO → PAGOS` es `RESTRICT`, así que un abono aplicado a
   cuotas no puede desaparecer por ese camino. El reverso auditado llega en C4.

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
| `VIGENTE` | `TINYINT(1)` NULL | Solo `1` o `NULL`, con `UNIQUE`: **una sola política vigente**. |

**Semilla:** `POLITICA BASE`, con inicial del 20 %, 12 meses, RD$100,000,
5 días de gracia, aprobación de supervisor y bloqueo si hay cuotas vencidas.
Se carga solo si la tabla está vacía.

### PROMOCIONES_CREDITO

Ofertas con vigencia, por ejemplo "Navidad: 10 % de inicial".

- Sus campos en `NULL` heredan de la política.
- Alcance: todo, una categoría o un producto, nunca categoría y producto a la
  vez (`CK_PROMOCION_ALCANCE`).
- `FECHA_FIN ≥ FECHA_INICIO` (`CK_PROMOCION_FECHAS`).
- Tiene su propia matriz de tasas.

### TASAS_CREDITO

La matriz de tasas.

**Qué cubre cada fila:**
- plazo `[PLAZO_MIN_MESES, PLAZO_MAX_MESES)` × inicial `[INICIAL_MIN_PCT, INICIAL_MAX_PCT)`;
- el máximo en `NULL` significa sin tope;
- la tasa es nominal anual, `DECIMAL(9,6)`.

**A quién pertenece:** a la política o a una promoción, exactamente a una
(`CK_TASA_DUENO`).

**Cómo se usa:**
- La frecuencia no cambia la tasa y la tasa no se ajusta a mano.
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

### CUOTAS

El calendario del contrato: `UNIQUE(ID_FINANCIAMIENTO, NUMERO)`, capital > 0 e
interés ≥ 0. Los estados guardados son `PENDIENTE`, `PARCIAL` y `PAGADA`.
"Vencida" se calcula con la fecha del día; no se guarda.

### APLICACIONES_PAGO

Qué parte de cada `PAGOS` fue a cada cuota, con el capital y el interés por
separado.

| Regla | Dónde |
|---|---|
| Un pago se aplica una vez por cuota | `UQ_APLICACION_PAGO_CUOTA` |
| Montos ≥ 0 y su suma > 0 | `CK_APLICACION_NO_NEGATIVA`, `CK_APLICACION_MONTO` |
| El pago es de la misma venta que el contrato de la cuota | `TR_APLICACION_VALIDAR` → `ERROR: EL PAGO NO CORRESPONDE A LA VENTA DE ESTA CUOTA.` |
| Lo aplicado no supera el capital ni el interés de la cuota (bloquea la cuota) | `TR_APLICACION_VALIDAR` → `ERROR: LA APLICACION SUPERA LO QUE DEBE LA CUOTA.` |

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

## Pruebas

`db/test-credito-esquema.sh` (solo `BALBU_TECH_TEST`) cubre:
- la política base y la política vigente única;
- las reglas de las promociones;
- los solapes de tasas al insertar y al actualizar, con rangos contiguos permitidos;
- la estructura de contratos, cuotas y aplicaciones;
- la matriz de permisos exacta.

El comportamiento con ventas y pagos reales lo prueban C3 y C4.
