# Módulo 12 — VACACIONES_EMPLEADOS

Solicitudes de vacaciones por empleado: rango de fechas y estado
(`PENDIENTE`, `APROBADO`, `RECHAZADO`), con tope de **15 días por año**. No
se solapan con otra solicitud no rechazada del mismo empleado y, si se borra
el empleado, se borran sus vacaciones (`ON DELETE CASCADE`).

**Depende de:** `EMPLEADOS` (8).
**Es consultado por:** `ASISTENCIA_EMPLEADOS` (11) — solo una vacación
`APROBADO` bloquea el registro y la justificación de asistencia.
**La usa la app:** `vacaciones.cpp` — `misVacacionesUI()` para el historial y
la solicitud propia; `gestionarVacacionesUI()` para que RRHH/ADMIN apruebe,
rechace o corrija las fechas de las pendientes.

> **Pantallas:** "Mis vacaciones" en el menú principal (permiso
> `SOLICITAR_PERMISO`, el mismo de "Mis permisos") y "13. Gestionar
> vacaciones" dentro del submenú de Empleados (gate `GESTIONAR_VACACIONES_EMPLEADO`).
> El empleado también puede editar sus solicitudes pendientes desde
> "Mis vacaciones" → "3. Editar solicitud pendiente". La opción 2 sigue siendo Volver.

Fuente: `modulos/12- VACACIONES_EMPLEADOS.sql` · Base: `BALBU_TECH` · Revisado: 21/11/2026.

## Tablas

### VACACIONES_EMPLEADOS

| Columna | Tipo | Restricciones | Descripción |
|---|---|---|---|
| `ID_VACACION` | `INT` | PK, AUTO_INCREMENT | Identificador. |
| `ID_EMPLEADO` | `INT` | NOT NULL, FK → `EMPLEADOS` **ON DELETE CASCADE** | Empleado. |
| `FECHA_INICIO` | `DATE` | NOT NULL | Primer día. |
| `FECHA_FIN` | `DATE` | NOT NULL | Último día (inclusive). |
| `ESTADO` | `ENUM('PENDIENTE','APROBADO','RECHAZADO')` | NOT NULL, DEFAULT `'PENDIENTE'` | Estado de la solicitud. |
| `FECHA_REGISTRO` | `TIMESTAMP` | DEFAULT `CURRENT_TIMESTAMP` | Alta del registro. |

**Restricción:** `CK_FECHAS_VACACIONES` → `FECHA_FIN >= FECHA_INICIO`.

> **Ojo con el borrado:** la FK es `ON DELETE CASCADE`. Borrar un empleado
> borra su historial de vacaciones; la app no borra empleados (los
> desactiva), pero un `DELETE` manual se lleva todo.

## Procedimientos almacenados

### `SP_SOLICITAR_VACACIONES(P_ID_EMPLEADO, P_FECHA_INICIO, P_FECHA_FIN)`

Único camino de alta. Reemplaza al viejo `SP_INSERTAR_VACACIONES`, que ya no
existe. Toda solicitud nace **`PENDIENTE`**.

**Validaciones en orden (`SIGNAL 45000`):**
1. empleado inexistente → `ERROR: EL EMPLEADO NO EXISTE.`
2. inicio anterior a hoy → `ERROR: NO PUEDES SOLICITAR VACACIONES EN EL PASADO.`
3. fin menor que inicio →
   `ERROR: LA FECHA DE FIN NO PUEDE SER MENOR A LA DE INICIO.`
4. solapamiento con otra solicitud **no `RECHAZADO`** (tres cruces: inicio
   dentro, fin dentro, o la nueva envuelve a la vieja) →
   `ERROR: EL EMPLEADO YA TIENE VACACIONES PENDIENTES O APROBADAS EN ESE RANGO.`
5. límite anual: días **no rechazados** del año de `FECHA_INICIO` + días
   pedidos (`DATEDIFF + 1`, extremos inclusive) > 15 →
   `ERROR: EL EMPLEADO SUPERA EL LÍMITE DE 15 DÍAS POR AÑO.`

Inserta `PENDIENTE` y devuelve, con el **ID de la vacación creada**
(`v_id_vacacion = LAST_INSERT_ID()`, no el del empleado):

`EXITO: SOLICITUD DE VACACIONES CREADA PARA "<nombre>" (ID: <id de la vacación>) DEL <inicio> AL <fin>. QUEDA PENDIENTE DE APROBACION.`

> No valida que el empleado esté `ACTIVO` (se pueden cargar vacaciones a un
> inactivo).

### `SP_GESTIONAR_VACACION(P_ID_VACACION, P_NUEVO_ESTADO)`

Aprueba o rechaza una solicitud **pendiente**. `P_NUEVO_ESTADO` es
`ENUM('APROBADO','RECHAZADO')`.

Validaciones en orden (`SIGNAL 45000`):

1. ID inexistente → `ERROR: VACACION NO ENCONTRADA.`
2. estado actual distinto de `PENDIENTE` →
   `ERROR: SOLO SE PUEDEN GESTIONAR VACACIONES PENDIENTES.`
3. estado nuevo `NULL` →
   `ERROR: ESTADO NO VALIDO. SOLO SE PUEDE APROBAR O RECHAZAR.`

Al aprobar, además valida el cupo del cargo para **cada día** entre
`FECHA_INICIO` y `FECHA_FIN`. Cuenta solo empleados `ACTIVO` del mismo cargo y
sus otras vacaciones `APROBADO`; las solicitudes pendientes no reservan cupo.
El límite es `FLOOR(empleados_activos / 2)`, así una dotación impar no redondea
hacia arriba. Si cualquier día excede el cupo, devuelve
`ERROR: NO SE PUEDE APROBAR: SE EXCEDE EL CUPO DE VACACIONES DEL CARGO EN EL RANGO SOLICITADO.`
y la solicitud sigue `PENDIENTE`. Rechazar no ejecuta la validación de cupo.

Si pasa, actualiza con `AND ESTADO = 'PENDIENTE'` y verifica `ROW_COUNT()`: si
otra gestión la resolvió, también falla con "solo pendientes". Devuelve
`EXITO: VACACION ID <id> ACTUALIZADA A ESTADO: <estado>`.

> **Resolución concurrente:** el SP conserva una transacción propia solo cuando
> el llamador no tiene una y bloquea las filas activas del cargo en orden de ID.
> Las aprobaciones de ese cargo se serializan hasta el cambio de estado; el
> rechazo por cupo no modifica la fila. El `UPDATE ... AND ESTADO = 'PENDIENTE'`
> sigue protegiendo contra resolver dos veces la misma solicitud.
>
> **Quién gestiona:** el SP no sabe quién llama. El control lo hace la app con
> el gate `GESTIONAR_VACACIONES_EMPLEADO` del submenú de Empleados.

### `SP_LISTAR_VACACIONES_PENDIENTES()`

Sin parámetros. Devuelve `ID_VACACION`, `ID_EMPLEADO`, `NOMBRE` (del
empleado), `FECHA_INICIO`, `FECHA_FIN` y `FECHA_REGISTRO` de todo lo que está
`PENDIENTE`, ordenado por `FECHA_REGISTRO ASC, ID_VACACION ASC` (la primera
que llegó se atiende primero). Es la lista que consume la pantalla de gestión
de RRHH.

### `SP_HISTORIAL_VACACIONES_EMPLEADO(P_ID_EMPLEADO)`

Lista `ID_VACACION, FECHA_INICIO, FECHA_FIN, ESTADO, FECHA_REGISTRO` del empleado, de la
solicitud más reciente a la más antigua. La usa `misVacacionesUI()` para
refrescar el historial propio después de cada solicitud.

### `SP_ACTUALIZAR_VACACIONES(P_ID_VACACION, P_NUEVA_INICIO, P_NUEVA_FIN)`

Corrige las fechas de una solicitud **`PENDIENTE`**. Un parámetro en `NULL`
deja la fecha como estaba. Es lo que llama la opción "Editar fechas" de la
pantalla de gestión y "Editar solicitud pendiente" en "Mis vacaciones".

**Autorización en SQL:** conserva el acceso de gestión mediante
`GESTIONAR_VACACIONES_EMPLEADO`. Sin ese permiso, exige sesión vigente,
`SOLICITAR_PERMISO` y que el empleado asociado a la sesión sea el propietario
de la solicitud. Un ID ajeno falla con `ERROR: ESA SOLICITUD NO ES TUYA.`.
Reutiliza `SP_EXIGIR_PERMISO` y `FN_USUARIO_SESION`; no confía en un ID de
empleado enviado por la pantalla. Las conexiones administrativas conservan
la excepción de mantenimiento existente.

**Validaciones en orden (`SIGNAL 45000`):**
1. ID inexistente → `ERROR: REGISTRO DE VACACIONES NO ENCONTRADO.`
2. estado distinto de `PENDIENTE` →
   `ERROR: SOLO SE PUEDEN MODIFICAR VACACIONES PENDIENTES.`
3. ya terminada (`FECHA_FIN < CURDATE()`) →
   `ERROR: NO SE PUEDEN MODIFICAR VACACIONES QUE YA TERMINARON.`
4. fecha de inicio efectiva anterior a hoy →
   `ERROR: LA FECHA DE INICIO NO PUEDE SER ANTERIOR A HOY.`
5. fechas efectivas invertidas (combinando lo enviado y lo actual) →
   `ERROR: LA FECHA DE FIN NO PUEDE SER MENOR A LA DE INICIO.`
6. solapamiento con otra solicitud **no `RECHAZADO`** del mismo empleado
   (mismo criterio de tres cruces que el alta) →
   `ERROR: EL EMPLEADO YA TIENE VACACIONES PENDIENTES O APROBADAS EN ESE RANGO.`

Actualiza con las fechas efectivas y repite `AND ESTADO = 'PENDIENTE'`
como guarda atómica. Devuelve
`EXITO: VACACIONES (ID: <id>) ACTUALIZADAS CORRECTAMENTE PARA EL EMPLEADO ID: <id>.`

> **Huecos cerrados (21/11/2026):** hasta esta fecha el SP no re-validaba el
> solapamiento (se podía mover una pendiente encima de una aprobada y devolvía
> `EXITO`) ni miraba que la fecha quedara en el pasado. Se cerraron al cablear
> la pantalla de edición, que los hacía alcanzables.
>
> **Ojo con la regla 4:** se valida sobre las fechas **efectivas**, así que una
> solicitud que ya arrancó (inicio en el pasado, fin todavía futuro) no se puede
> editar: para ese caso queda aprobar o rechazar. Es la misma regla del alta,
> que tampoco acepta fechas pasadas.
>
> **Solapamiento:** el chequeo excluye la propia fila (`ID_VACACION <>
> P_ID_VACACION`); si no, cualquier edición se rechazaría contra sí misma.
>
> El tope de 15 días lo re-valida el trigger
> `TR_VALIDAR_LIMITE_VACACIONES_UPDATE`.

### `SP_REPORTE_DIAS_CONSUMIDOS(P_ID_EMPLEADO)`

Empleado inexistente → `ERROR: EMPLEADO NO ENCONTRADO.` Devuelve una fila:
`NOMBRE`, `TOTAL_DIAS_TOMADOS` (solo vacaciones **`APROBADO`** del año actual),
`DIAS_RESTANTES` (`15 - tomados`) y `ESTATUS_VACACIONES`: `DISPONIBLE` o
`EXCEDE LÍMITE` (si el saldo es negativo).

> El reporte mide días **tomados**; el tope del alta mide días **reservados**
> (pendientes + aprobadas). Por eso una pendiente descuenta cupo en el alta
> pero todavía no aparece en este reporte.

### `SP_VALIDAR_CUPO_VACACIONES(P_CARGO, OUT P_DISPONIBLE)`

Helper de consulta para la disponibilidad **de hoy**; no recibe un rango y no
es la puerta de aprobación. `SP_GESTIONAR_VACACION` aplica el límite real sobre
todos los días de la solicitud.

- Cargo sin empleados activos → `ERROR: CARGO NO ENCONTRADO O SIN EMPLEADOS ASIGNADOS.`
- Cuenta solo empleados `ACTIVO` y vacaciones `APROBADO` que incluyen hoy.
- Calcula `P_DISPONIBLE = ((ausentes_hoy + 1) <= FLOOR(total_activo / 2))`.
- Es un `OUT BOOLEAN`: el cliente lo lee como parámetro de salida, no como
  result set.

### `SP_CONSULTAR_EMPLEADOS_DE_VACACIONES()`

Lista los empleados con vacaciones **`APROBADO`** hoy, con cargo, fechas y
`DIAS_PARA_RETORNAR = DATEDIFF(FECHA_FIN, CURDATE())`, ordenados por fecha de
fin. Si no hay nadie, devuelve 0 filas (no es error).

## Triggers

### `TR_VALIDAR_LIMITE_VACACIONES`

`BEFORE INSERT`. Suma los días **no rechazados** ya cargados en el **año de
`NEW.FECHA_INICIO`** + los nuevos; si supera 15 →
`ERROR: VACACIONES DENEGADAS. EL EMPLEADO EXCEDERÍA EL LÍMITE DE 15 DÍAS ANUALES.`

### `TR_VALIDAR_LIMITE_VACACIONES_UPDATE`

`BEFORE UPDATE`. Misma cuenta (solo no rechazadas), **excluyendo la propia
fila** (`ID_VACACION <> NEW.ID_VACACION`), para que editar un registro no se
cuente dos veces. Mismo mensaje de error.

> Los dos triggers son la red de seguridad para altas/ediciones por SQL
> directo; el SP de alta valida lo mismo con mensajes más específicos.

## Flujo y UI

1. **Solicitud (empleado):** "Mis vacaciones" en el menú principal. La app
   obtiene el `ID_EMPLEADO` desde `USUARIOS.ID_EMPLEADO` usando el usuario de
   la sesión (si el usuario no está vinculado, avisa y no deja pedir). Muestra
   el historial con `SP_HISTORIAL_VACACIONES_EMPLEADO` y ofrece "Nueva
   solicitud": fecha inicio y fecha fin (`YYYY-MM-DD`). Llama a
   `SP_SOLICITAR_VACACIONES`, muestra `MENSAJE` o el error SQL y refresca el
   historial. "Editar solicitud pendiente" pide un ID del historial propio y
   solo permite elegir pendientes. Reutiliza la edición de fechas de gestión:
   Enter conserva la fecha y dejar ambas vacías no escribe. El SP vuelve a
   comprobar propietario, permiso y estado. No permite borrar.
2. **Gestión (RRHH/ADMIN):** "Empleados" → "13. Gestionar vacaciones". Lista
   los pendientes con `SP_LISTAR_VACACIONES_PENDIENTES`, pide el ID y la
   acción (1 aprobar / 2 rechazar / 3 editar fechas). Aprobar y rechazar
   llaman a `SP_GESTIONAR_VACACION`; editar pide las fechas nuevas (Enter deja
   la que estaba) y llama a `SP_ACTUALIZAR_VACACIONES`. En los tres casos
   muestra `MENSAJE` o el error SQL. Repite hasta que el usuario elige 0. Una
   solicitud ya resuelta vuelve a fallar con "solo se pueden gestionar
   vacaciones pendientes": no hay doble resolución. Editar no cambia el
   estado: la solicitud sigue `PENDIENTE`.
3. **Efecto en asistencia (módulo 11):** una vacación **`APROBADO`** que cubre
   la fecha bloquea el registro y la justificación de asistencia. Una
   `PENDIENTE` o `RECHAZADO` no bloquea.

## Reglas de negocio

- **Máximo 15 días por año** (contados con `DATEDIFF + 1`, extremos
  inclusive), por SP y por trigger. Reservan las pendientes y las aprobadas;
  las rechazadas liberan cupo.
- **Sin solapamiento** con vacaciones pendientes o aprobadas (las rechazadas
  no bloquean). Vale para el alta y para la edición de fechas.
- **La fecha de inicio no puede quedar en el pasado**: ni al solicitar ni al
  editar.
- **Solo se editan solicitudes `PENDIENTE` que no hayan terminado.** Las
  aprobadas, las rechazadas y las ya terminadas no se tocan, y editar no
  cambia el estado.
- **Quién edita las fechas:** quien tenga `GESTIONAR_VACACIONES_EMPLEADO`,
  o el propietario con `SOLICITAR_PERMISO`. El empleado no puede editar
  solicitudes de otra persona ni aprobar su propia solicitud por esta vía.
- **Estados:** `PENDIENTE` (default), `APROBADO`, `RECHAZADO`.
- **Una sola resolución**: solo una solicitud `PENDIENTE` pasa a `APROBADO` o
  `RECHAZADO`; el SP no permite volver a gestionarla.
- **Cobertura por cargo:** no más de la mitad del personal de vacaciones a la
  vez (solo aprobadas).
- **Solo las vacaciones aprobadas bloquean la asistencia** (módulo 11).
- **Sin `USE` hardcodeado:** la base la define el `--database` del import.
