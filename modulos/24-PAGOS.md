# Módulo 24 — PAGOS

Cada cobro recibido por una venta: cuánto, cuándo, con qué método y **quién
cobró**. Puede haber varios pagos por venta (parciales o completos) y, cuando la
suma cubre el bruto, **la venta pasa sola a `REALIZADA`** y nace el bono del 1 %.

**Depende de:** `VENTAS` (21), `DETALLES_VENTA` (21), `METODOS_PAGO` (4),
`EMPLEADOS` (8), `DEVOLUCIONES` (26) y `BONOS_EMPLEADOS` (14).
**Es usado por:** `ventas.cpp` (cobro, anulación, listado, cierre de caja y
reporte del período) y `caja.cpp` (apertura, estado y cierre de turno).

> **Este archivo también aloja los reportes de ventas** (`SP_REPORTE_VENTAS`,
> `SP_CIERRE_CAJA`, `SP_REPORTE_PERIODO`), movidos desde el viejo
> `37-REPORTES_VENTAS.sql` el 12/10/2026: leen `PAGOS`, así que viven en este
> flujo. Los nombres de SP y vista **no cambiaron**.

> **Absorbe el `41` (14/11/2026):** la caja por turno (`TURNO_CAJA` y sus tres
> SP) vive ahora **en este mismo archivo**, al final, en la sección «TURNO_CAJA
> (ex módulo 41)». Su cuadre se calcula sobre `PAGOS`, la tabla de este módulo.

Fuente: `modulos/24-PAGOS.sql` · Base: `BALBU_TECH` · Revisado: 14/11/2026.

## El concepto que manda: se cobra el BRUTO

```
BRUTO = VENTAS.TOTAL
      + SUM(DETALLES_VENTA.MONTO_ITBIS)
      - SUM(DEVOLUCIONES.MONTO_ITBIS_REEMBOLSADO
            de las devoluciones APROBADA o REEMBOLSADA)
```

`VENTAS.TOTAL` guarda la **base** (suma de subtotales, ya con descuento de
línea); el ITBIS se suma al cobrar y el ITBIS devuelto se resta. Es el mismo
bruto de `VISTA_VENTA_CON_IVA` (43) y de `SP_REPORTE_PERIODO`.

> **Solo se resta el ITBIS devuelto, no el subtotal devuelto.** Devolver
> mercancía **no baja** `VENTAS.TOTAL` (ningún trigger lo recalcula): al cerrar
> el cobro se sigue exigiendo la base completa. En la práctica no estalla porque
> las devoluciones se registran sobre ventas ya `REALIZADA` (cobradas), pero es
> una asimetría real frente a compras, donde la devolución **sí** baja el `TOTAL`.
>
> La fórmula del bruto está **duplicada en 6 lugares**: `SP_ANULAR_PAGO` y los
> 5 triggers de `PAGOS`. `24_SP_REGISTRAR_PAGO` no la calcula: delega el tope en
> `TR_VALIDAR_MONTO_PAGO`.

## Tablas

### PAGOS

| Columna | Tipo | Restricciones | Descripción |
|---|---|---|---|
| `ID_PAGO` | `INT` | PK, AUTO_INCREMENT | Identificador. |
| `ID_VENTA` | `INT` | NOT NULL, FK → `VENTAS` **ON DELETE CASCADE** | Venta cobrada. |
| `ID_METODO_PAGO` | `INT` | NOT NULL, FK → `METODOS_PAGO` | Método. |
| `ID_EMPLEADO` | `INT` | NOT NULL, FK → `EMPLEADOS` | **Quién cobró** (P8, 06/10/2026). |
| `MONTO` | `DECIMAL(10,2)` | NOT NULL, CHECK `> 0` | Lo que **se aplica** a la venta. |
| `MONTO_RECIBIDO` | `DECIMAL(10,2)` | NULL, CHECK `>= MONTO` | Lo que el cliente **entregó**, para el vuelto (P9, 07/10/2026). |
| `CLAVE_IDEMPOTENCIA` | `CHAR(36)` | NOT NULL, UNIQUE | Identifica el intento de pago; permite devolver el resultado previo ante un reintento idéntico. |
| `FECHA` | `TIMESTAMP` | NOT NULL, DEFAULT `CURRENT_TIMESTAMP` | Cuándo. |
| `ESTADO` | `ENUM('ACTIVO','ANULADO')` | NOT NULL, DEFAULT `ACTIVO` | (T4a, 20/12/2026) Un pago se **anula, no se borra**. Todo total (`SUM`) cuenta solo `ACTIVO`. |
| `ID_TURNO` | `INT` | NULL, FK → `TURNO_CAJA` | (T4a) Turno de caja en que se cobró. Lo usan los abonos (S12) y su reverso (S13). |
| `FECHA_ANULACION` | `DATETIME` | NULL | (T4a) Cuándo se anuló. |
| `ID_EMPLEADO_ANULA` | `INT` | NULL, FK → `EMPLEADOS` | (T4a) Quién anuló. |
| `MOTIVO_ANULACION` | `VARCHAR(255)` | NULL | (T4a) Motivo (obligatorio en el reverso de un abono). |
| `SALDO_RESTANTE` | `DECIMAL(12,2)` | NULL | (T4a, recibo) Saldo del contrato **al momento del cobro** (solo abonos). Un replay devuelve esta foto. |
| `CONTRATO_ESTADO_COBRO` | `VARCHAR(20)` | NULL | (T4a, recibo) Estado del contrato al cobrar (solo abonos). |

`CK_PAGO_ANULACION`: un pago `ACTIVO` no tiene fecha ni quién anuló; uno `ANULADO`
las tiene siempre. Cambios en `PAGOS`: migración `2026-12-20-credito-abonos.sql`, con rollback.

**Índices:** `IX_PAGOS_FECHA` (reportes de caja y cierre del día) y
`UQ_PAGOS_IDEMPOTENCIA` (rechaza que una clave se inserte dos veces). El acceso
por venta ya lo cubre el índice del FK.

La carga del módulo rellena las filas históricas con claves únicas basadas en el
ID del pago antes de exigir `NOT NULL`, de modo que la restricción también cubre
escrituras posteriores por fuera de la aplicación.

La app conserva la clave del intento sin confirmar en el directorio de estado
del usuario (`XDG_STATE_HOME` o `~/.local/state` en Linux; `%APPDATA%` en Windows)
y la elimina al recibir confirmación. Así un reintento después de reiniciar la
app puede reutilizar la misma clave.

> **`MONTO` ≠ `MONTO_RECIBIDO`.** `MONTO` salda la venta; si el cliente entrega
> 500 por un total de 320, `MONTO = 320` y `MONTO_RECIBIDO = 500`. El `CHECK`
> impide recibir menos de lo cobrado; `NULL` significa "no aplica".
>
> La FK `ON DELETE CASCADE` es letra muerta: las ventas no se borran.

## Procedimientos almacenados

### `24_SP_REGISTRAR_PAGO(P_ID_VENTA, P_ID_METODO_PAGO, P_MONTO, P_ID_EMPLEADO, P_MONTO_RECIBIDO, P_CLAVE_IDEMPOTENCIA)`

**Usada por la app** (`ventas.cpp`). Sin parámetro de salida: devuelve una fila
de mensaje.

Sin turno de caja abierto se rechaza antes de cobrar: `ERROR: NO HAY UN TURNO DE CAJA ABIERTO. ABRA LA CAJA ANTES DE COBRAR.` (S42). La validación participa en el manejo de transacción del procedimiento.

1. venta inexistente → `ERROR: LA VENTA NO EXISTE.`
2. empleado inexistente → `ERROR: EL EMPLEADO NO EXISTE.`
3. método inexistente → `ERROR: EL METODO DE PAGO NO EXISTE.`
4. monto nulo o `<= 0` → `ERROR: EL MONTO DEBE SER MAYOR A CERO.`
5. `MONTO_RECIBIDO` menor al monto → `ERROR: EL MONTO RECIBIDO ES MENOR QUE EL PAGO.`
6. clave nula o con longitud distinta a 36 → `ERROR: LA CLAVE DE IDEMPOTENCIA DEBE TENER 36 CARACTERES.`
7. clave ya usada con datos distintos → `ERROR: LA CLAVE DE IDEMPOTENCIA YA SE USO CON OTROS DATOS DE PAGO.`

La clave ya usada con los mismos datos devuelve el resultado sin insertar otro
pago. Una clave nueva inserta con `MONTO_RECIBIDO = IFNULL(param, MONTO)` y devuelve
`EXITO: TOTAL A PAGAR <monto>, RECIBIDO <recibido>, DEVUELTO <vuelto>. REGISTRADO POR EL EMPLEADO: <nombre>`.

> **El estado y el tope no los mira el SP**, los mira el trigger
> `TR_VALIDAR_MONTO_PAGO` dentro del mismo `INSERT`. Separación deliberada:
> validaciones de datos en el SP, reglas de negocio en el candado.
>
> **No lleva `DEFAULT`:** la app manda siempre los 6 argumentos, incluida la
> clave generada para ese intento. Para reintentar la misma solicitud debe
> reutilizarse exactamente esa clave y esos datos.
>
> El SP bloquea la fila de venta y hace el `INSERT` dentro de una transacción;
> esto serializa la comprobación de clave con la inserción. El cierre automático
> ocurre en un trigger de esa misma sentencia.

### `SP_ANULAR_PAGO(P_ID_PAGO, P_ID_EMPLEADO)`

**Usada por la app** (`ventas.cpp`). Es el **único camino** para deshacer un
cobro.

1. empleado inexistente → `ERROR: EL EMPLEADO NO EXISTE.`
   (T4f) Con sesión iniciada (`FN_USUARIO_SESION`), el empleado debe ser el de la sesión → `ERROR: EL EMPLEADO NO COINCIDE CON LA SESION.`
2. pago inexistente → `ERROR: EL PAGO NO EXISTE.`
   (T4a) pago ya `ANULADO` → `ERROR: EL PAGO YA ESTA ANULADO.`; venta fiada (contrato `ACTIVO`/`LIQUIDADO`) → `ERROR: LA VENTA ES FIADA; EL PAGO SE REVIERTE CON EL REVERSO DE ABONO.`
3. venta `CANCELADA`/`DEVUELTA` (o inexistente) →
   `ERROR: LA VENTA NO ADMITE CAMBIOS DE PAGO (ESTA CANCELADA O DEVUELTA).`
4. **Marca `ANULADO`** el pago (quién y cuándo; nunca se borra) y recalcula lo cobrado
   (solo `ACTIVO`).
5. Si estaba `REALIZADA` y dejó de estarlo: la vuelve a `EN_PROCESO` y quita el
   bono `PENDIENTE` de esa venta (`DESCRIPCION = 'Comisión por venta #<id>'`). Lo hace
   `TR_RECALCULAR_ESTADO_PAGO_UPDATE` (T4f), igual que un `UPDATE` directo a `ANULADO`.
6. Devuelve `EXITO: PAGO #<id> ANULADO (<monto>). COBRADO DE LA VENTA #<id>: <pagado>`
   (+ ` - SE RETIRO EL BONO DEL 1%` si lo quitó; + ` AVISO: EL BONO DE LA VENTA YA FUE PAGADO.`
   si la venta se reabrió y su bono ya estaba `PAGADO`: ese bono no se toca).

> **Transacción propia:** abre una solo si `@@in_transaction = 0`; anidada no la
> cierra y deja decidir al de arriba. El `EXIT HANDLER` hace `ROLLBACK` solo en
> el caso propio, con `RESIGNAL`.
>
> **Bono ya pagado no se toca:** solo quita el `PENDIENTE`; si nómina ya lo
> pagó, se deja, se avisa en el mensaje y lo resuelve nómina.
>
> **Anulación lógica, no borrado:** el pago queda `ANULADO` con quién y cuándo;
> el rastro del cambio de estado de la venta queda en `HISTORIAL_ESTADOS_VENTA`.
>
> Con la venta reabierta y sin pagos, ya califica para `SP_CANCELAR_VENTA`
> (ese era el bloqueo del paso 3 de allá).

## Triggers

### `TR_VALIDAR_MONTO_PAGO` (`BEFORE INSERT`)

El **freno de la cadena de cobro**:
- venta distinta de `EN_PROCESO` →
  `ERROR: LA VENTA NO ESTA ABIERTA PARA RECIBIR PAGOS.`
- `cobrado + nuevo > BRUTO` →
  `ERROR: EL MONTO DEL PAGO EXCEDE EL TOTAL DE LA VENTA.`

> **Nunca mira `MONTO_RECIBIDO`**: el vuelto no afecta el tope, solo `MONTO`.
>
> **Exige `EN_PROCESO`, no "distinto de cancelada"**: una venta ya `REALIZADA`
> tampoco acepta un segundo pago, ni siquiera uno de 0.

### `TR_AUTO_FINALIZAR_VENTA` (`AFTER INSERT`)

El **cierre de la cadena**: si la venta está `EN_PROCESO` y `cobrado >= BRUTO`,
la pasa a `REALIZADA` y en el mismo instante inserta en `BONOS_EMPLEADOS`:
`TIPO_BONO = 'BONIFICACION'`, `MONTO = ROUND(SUBTOTAL × 0,01, 2)`,
`DESCRIPCION = 'Comisión por venta #<id>'`, `ESTADO = 'PENDIENTE'`.

> **El bono es sobre el `SUBTOTAL`, no sobre el bruto** (sin ITBIS), y a nombre
> del **empleado de la venta**, no del que cobra.
>
> **Antídoto contra el doble bono:** la condición `V_ESTADO = 'EN_PROCESO'`; un
> pago extra ya no vuelve a crearlo.
>
> **Nace al cobrar, no al vender**: agregar productos no genera bono.

### `TR_VALIDAR_BORRADO_PAGO` (`BEFORE DELETE`)

Solo deja borrar con la venta en `EN_PROCESO` o `REALIZADA`; si está
`CANCELADA`, `DEVUELTA` o no existe:
`ERROR: LA VENTA NO ADMITE CAMBIOS DE PAGO (ESTA CANCELADA O DEVUELTA).`

### `TR_RECALCULAR_ESTADO_PAGO_BORRADO` (`AFTER DELETE`)

Recalcula el bruto y mueve el estado **en los dos sentidos**: reabre si estaba
`REALIZADA` y dejó de estarlo (borrando el bono pendiente), y cierra con bono si
quedó cubierta. Mismo trabajo que `SP_ANULAR_PAGO`, a propósito: vale también
para un `DELETE` directo.

### `TR_VALIDAR_UPDATE_PAGO` (`BEFORE UPDATE`)

Un pago **no cambia de venta** (`ERROR: EL PAGO NO CAMBIA DE VENTA.`), no admite
venta `CANCELADA`/`DEVUELTA` y no permite que la suma con el cambio aplicado
(`cobrado − OLD.MONTO + NEW.MONTO`) supere el bruto
(`ERROR: EL MONTO DEL PAGO EXCEDE EL TOTAL DE LA VENTA.`).

> No revalida el signo: de eso se encarga el `CHECK MONTO > 0` de la tabla.

### `TR_RECALCULAR_ESTADO_PAGO_UPDATE` (`AFTER UPDATE`)

Si cambió `MONTO` **o `ESTADO`** (T4f). Cierra con bono cuando la venta queda cubierta y
reabre (quitando el bono pendiente) cuando deja de estarlo, para que un `UPDATE` directo
(incluido un `UPDATE` a `ANULADO`) no deje la venta mintiendo. Un bono ya existente de la
venta (pendiente o pagado) impide crear otro al volver a cubrirla.

## Vistas

### `VISTA_RESUMEN_PAGOS`

Pago con nombre del método, empleado que cobró, monto, recibido, **vuelto**
(`MONTO_RECIBIDO − MONTO`), fecha y, al final, `ESTADO` (T4a): un pago `ANULADO` se muestra como tal.

> Usa `JOIN` (no `LEFT JOIN`): un pago con método o empleado inexistente
> desaparecería del resumen. Los FK lo impiden, así que en la práctica es
> completo. **La app no la usa.**

## Reportes (movidos del 37)

### `SP_REPORTE_VENTAS(P_FECHA_INICIO, P_FECHA_FIN)`

**Usada por la app.** Listado de ventas del rango (día final **completo**,
`< fin + 1 día`), leído de `VW_REPORTE_VENTAS` (43), del más reciente al más
viejo. Rango invertido → `ERROR: LA FECHA INICIAL NO PUEDE SER MAYOR A LA FINAL.`

> No valida nulos: con `NULL` el `WHERE` no devuelve nada y el `SIGNAL` no
> dispara (la comparación da `NULL`).

### `SP_CIERRE_CAJA(P_FECHA)`

Cierre anterior de **un día**, con **3 result sets** (la pantalla ahora usa `SP_RESUMEN_VENTAS_DIA`):
1. **Resumen:** `VENTAS_DEL_DIA`, `MONTO_REALIZADO` (solo `REALIZADA`, a bruto)
   y `COBRADO` (suma de `PAGOS` del día, sin importar la venta).
2. **Por estado:** `ESTADO`, `CANTIDAD`, `MONTO` (a bruto).
3. **Por método de pago:** `METODO`, `OPERACIONES`, `COBRADO`, de mayor a menor.

- `P_FECHA` nula → `ERROR: INGRESE LA FECHA DEL CIERRE.`

> **No cuadra una caja física:** `COBRADO` suma los pagos `ACTIVO` de la
> ventana de tiempo (un abono `ACTIVO` entra; un pago `ANULADO`, no), sin filtrar por turno ni por caja. El turno real vive en
> `TURNO_CAJA` (41), que tiene su propio cuadre.
>
> `MONTO_REALIZADO` y `COBRADO` pueden no coincidir aunque todo cuadre: una
> venta de ayer cobrada hoy cae en días distintos.

### `SP_RESUMEN_VENTAS_DIA(P_FECHA)`

**Usada por la app** en Ventas → Resumen de ventas del dia (S41). Pide la fecha
y muestra el dinero que entró, desglosado en contado, iniciales de fiadas y
cuotas; luego los cobros por método y las ventas no canceladas separadas en
contado y fiadas, con el saldo por cobrar de estas últimas. Sin cobros muestra
`Sin cobros.`. El saldo es el vigente de `VW_CUOTA_SALDO`, no un saldo histórico
a la fecha consultada. Una fecha nula devuelve el mismo error que
`SP_CIERRE_CAJA`. No filtra por turno ni caja física.

### `SP_REPORTE_PERIODO(P_DESDE, P_HASTA)`

**Usada por la app.** Ventas `REALIZADA` en un rango **inclusive** por
`DATE(FECHA)`. Una fila: `TRANSACCIONES`, `SUBTOTAL`, `ITBIS` (líneas **menos**
ITBIS devuelto) y `BRUTO`.

- fechas nulas → `ERROR: DEBE INDICAR DESDE Y HASTA.`
- `DESDE > HASTA` → `ERROR: DESDE NO PUEDE SER MAYOR QUE HASTA.`

> Es el espejo exacto de `SP_REPORTE_PERIODO_COMPRA` (19). No devuelve
> ganancia: eso es la sección `GANANCIAS` del `39`.

## Reglas de negocio

- **Se cobra el BRUTO** (base + ITBIS − ITBIS devuelto).
- **`REALIZADA` es automática** al cubrir el bruto, y se revierte sola si deja de
  estarlo.
- **El bono del 1 % nace con la venta cerrada**, sobre el subtotal, y se quita si
  la venta se reabre y el bono sigue `PENDIENTE`. Si ya está `PAGADO` no se toca, y
  volver a cubrir la venta no crea un segundo bono (T4f).
- **`MONTO` es lo aplicado; `MONTO_RECIBIDO` lo entregado**; el vuelto sale de la
  diferencia.
- **Solo una venta `EN_PROCESO` recibe pagos.**
- **Un pago se anula, no se borra**: `ESTADO = ANULADO` por `SP_ANULAR_PAGO` (o un
  `UPDATE` directo, que el trigger reconcilia). El `DELETE` solo con la venta viva.
- **Sin `USE` hardcodeado:** la base la define el `--database` del import.

## TURNO_CAJA (ex módulo 41)

Apertura y cierre de caja por turno: absorbida dentro del `24` el 14/11/2026 (ver
«Estado de la documentación» y el `## Log` de
`odd/tasks/consolidacion-modulos.md`). El cuerpo del ex `41` viaja **verbatim**:
acá solo se degradaron los encabezados un nivel.

Un turno va desde que un empleado abre la caja hasta que la cierra; guarda quién
abrió, quién cerró, el monto inicial y el **cuadre**: el saldo esperado (apertura
+ lo cobrado en `PAGOS` dentro de la ventana del turno), el saldo real que cuenta
el empleado y la diferencia.

**Depende de:** `EMPLEADOS` (8) y `PAGOS` (esta misma tabla, arriba) — a `PAGOS`
solo la lee, no la toca.
**Es usado por:** `caja.cpp` (apertura, estado y cierre de turno).

Fuente: `modulos/24-PAGOS.sql`, sección del ex módulo `41` · Base: `BALBU_TECH`
· Revisado: 20/10/2026 · Fusionado: 14/11/2026.

> **Corrección al fusionar (14/11/2026):** el texto original decía «`PAGOS` (26)».
> Es el `24`, este mismo archivo; el `26` es `DEVOLUCIONES`.

### Tablas

#### TURNO_CAJA

| Columna | Tipo | Restricciones | Descripción |
|---|---|---|---|
| `ID_TURNO` | `INT` | PK, AUTO_INCREMENT | Identificador del turno. |
| `CAJA` | `VARCHAR(20)` | NOT NULL | Nombre/identificador de la caja física. |
| `ID_EMPLEADO_APERTURA` | `INT` | NOT NULL, FK → `EMPLEADOS` | Quién abrió. |
| `MONTO_INICIAL` | `DECIMAL(10,2)` | NOT NULL, DEFAULT `0.00`, CHECK `>= 0` | Fondo con el que arranca la caja. |
| `FECHA_APERTURA` | `DATETIME` | NOT NULL, DEFAULT `CURRENT_TIMESTAMP` | Inicio del turno (marca el comienzo de la ventana de cobros). |
| `ID_EMPLEADO_CIERRE` | `INT` | NULL, FK → `EMPLEADOS` | Quién cerró. |
| `FECHA_CIERRE` | `DATETIME` | NULL | Fin del turno. |
| `SALDO_ESPERADO` | `DECIMAL(10,2)` | NULL | `MONTO_INICIAL` + cobrado en la ventana; se congela al cerrar. |
| `SALDO_REAL` | `DECIMAL(10,2)` | NULL | Lo contado por el empleado al cerrar. |
| `DIFERENCIA` | `DECIMAL(10,2)` | NULL | `SALDO_REAL - SALDO_ESPERADO` (0 = cuadra). |
| `ESTADO` | `VARCHAR(10)` | NOT NULL, DEFAULT `'ABIERTO'`, CHECK `IN ('ABIERTO','CERRADO')` | Estado del turno. |

> **Nota de diseño:** `ESTADO` es `VARCHAR(10)` con `CHECK`, no `ENUM` como el
> resto del esquema. Funciona igual, pero es el único caso así.
>
> El `CREATE` usa `IF NOT EXISTS` (el único del esquema), así que reimportar no
> falla.

### Procedimientos almacenados

#### `SP_ABRIR_TURNO(P_CAJA, P_ID_EMPLEADO, P_MONTO_INICIAL)`

**Usada por la app** (`caja.cpp`).

- Caja nula o vacía → `ERROR: INGRESE EL NOMBRE DE LA CAJA.`
- Monto inicial nulo o negativo → `ERROR: EL MONTO INICIAL NO PUEDE SER NEGATIVO.`
- Ya hay un turno `ABIERTO` en esa caja →
  `ERROR: YA HAY UN TURNO ABIERTO EN ESTA CAJA. CIERRELO ANTES DE ABRIR OTRO.`
- Inserta el turno y devuelve
  `EXITO: TURNO #<id> ABIERTO EN <caja>.`

> **Regla clave: una caja = un turno abierto a la vez.** El control es lógico
> (no hay índice único parcial que lo garantice); dos aperturas simultáneas
> podrían colarse. No valida que el empleado exista (FK, error técnico `1452`).

#### `SP_ESTADO_TURNO(P_CAJA)`

**Usada por la app.** Solo lectura.

- Sin turno abierto → una fila
  `ESTADO_TURNO = 'SIN TURNO'`, `CAJA = <caja>`.
- Con turno abierto → `ID_TURNO`, `CAJA`, `ESTADO_TURNO = 'ABIERTO'`,
  `FECHA_APERTURA`, `MONTO_INICIAL`, `EMPLEADO_APERTURA`, y dos cálculos vivos
  sobre `PAGOS` entre `FECHA_APERTURA` y `NOW()`:
  `COBRADO_HASTA_AHORA` y `SALDO_ESPERADO_VIVO` (`monto inicial + cobrado`,
  con `IFNULL(..., 0)`).

> El cobrado se calcula **sobre todos los pagos del período**, no sobre los de
> esa caja ni los de ese empleado: `PAGOS` no tiene columna de caja ni de turno.
> Con una sola caja operando es correcto; **con dos cajas abiertas a la vez,
> cada turno suma los cobros de la otra**. Es la limitación estructural del
> diseño (el comentario del archivo lo asume: "los pagos se anotan al turno por
> su fecha/hora").

#### `SP_CERRAR_TURNO(P_ID_TURNO, P_SALDO_REAL, P_ID_EMPLEADO_CIERRE)`

**Usada por la app.** Cierra y cuadra.

- Turno inexistente → `ERROR: NO EXISTE ESE TURNO.`
- Ya cerrado → `ERROR: ESE TURNO YA ESTA CERRADO.`
- Saldo real nulo o negativo → `ERROR: EL CIERRE REAL NO PUEDE SER NEGATIVO.`
- Calcula `SALDO_ESPERADO = MONTO_INICIAL + IFNULL(SUM(PAGOS en ventana), 0)`,
  actualiza `ID_EMPLEADO_CIERRE`, `FECHA_CIERRE`, `SALDO_ESPERADO`,
  `SALDO_REAL`, `DIFERENCIA = real - esperado` y `ESTADO = 'CERRADO'`.

Devuelve **2 result sets**:
1. `MENSAJE` con el cuadre: `EXITO: TURNO #<id> CERRADO. CUADRA.` /
   `... FALTA $<n>.` / `... SOBRA $<n>.` (la app lee este primero).
2. Resumen: `ID_TURNO`, `CAJA`, `FECHA_APERTURA`, `FECHA_CIERRE`,
   `EMPLEADO_APERTURA`, `EMPLEADO_CIERRE`, `MONTO_INICIAL`, `SALDO_ESPERADO`,
   `SALDO_REAL`, `DIFERENCIA`.

> No valida que el empleado de cierre exista (FK) ni que sea distinto del de
> apertura. Tampoco abre transacción explícita: el `UPDATE` es una sola
> sentencia, así que el cierre es atómico por sí mismo.

### Reglas de negocio

- **Una caja, un turno abierto** (control lógico en el SP de apertura).
- **Monto inicial y saldo real nunca negativos.**
- **El esperado lo calcula la base:** apertura + cobros de `PAGOS` en la
  ventana `FECHA_APERTURA → NOW()`.
- **`DIFERENCIA = SALDO_REAL - SALDO_ESPERADO`**: 0 cuadra, negativa falta
  plata, positiva sobra.
- **El turno cerrado no se reabre ni se modifica**: los estados solo van
  `ABIERTO → CERRADO`.
- **Sin `USE` hardcodeado:** la base la define el `--database` del import.
