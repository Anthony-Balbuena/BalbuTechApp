# PENDIENTES — todo en un solo lugar

> **Único archivo de pendientes del proyecto.** De arriba abajo = prioridad.
> Lo hecho y los detalles largos salieron del repo el 08/11/2026: viven en
> `../BalbuTechApp-fuera-del-repo/` (ver su `LEEME.md`).
> Actualizado: 21/11/2026.

---

## 🔴 P0 — Ahora (bloquea lo que estás haciendo)

### 1. Pruebas de aceptación: recorrido manual y batería automática

Todo se prueba **primero en `BALBU_TECH_TEST`**, con la matriz de permisos
aplicada (la crea `36`; el resto son los módulos de soporte; hoy son **63
permisos**). La viva está al día y la base local de casa (3306) también, con
backups en `backups/`. **La batería son 32 scripts: 31 tests + el estático de
cobertura** (ver P2).

**Automático (ya corre, solo hay que ejecutarlo):**

| Comando | Cubre | Esperado |
|---|---|---|
| `bash db/run-all-tests.sh` | **todo de una**: build, `check-app-sps` y los 32 scripts. Se niega a correr contra la viva. `--dry-run` muestra el plan; `--only <texto>` filtra; `--log-dir <dir>` guarda la salida de cada test | 32/32 en verde |
| `bash build.sh` | compila | OK |
| `DB_NAME=BALBU_TECH_TEST bash db/check-app-sps.sh` | SPs que usa la app | 139/0 |
| `BALBU_ALLOW_DEV_LOGIN=1 BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-menus-por-rol.sh` | menú principal + submenús de Usuarios, Empleados, Clientes, Proveedores, Categorías, Marcas, Métodos de pago, Asistencia, Productos, Ventas, Garantías, Compras, Caja e Inventario | todos OK |
| `DB_NAME=BALBU_TECH_TEST DB_ADMIN_USER=root DB_ADMIN_PASSWORD=<clave-root> bash db/test-nomina.sh` | nómina: columnas de auditoría, el recibo que no marca nada, el arrastre de bonos, el pago con fecha y actor, el despedido que igual cobra y los frenos | 26/26 |
| `BALBU_ALLOW_DEV_LOGIN=1 BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-nomina-pantalla.sh` | pantalla de nómina de punta a punta: el permiso abre el módulo, el recibo con los 2 bonos, el total y el pago marcado en la base con el usuario de la sesión; responder `n` no marca nada | 11/11 |
| `DB_NAME=BALBU_TECH_TEST bash db/test-garantias.sh` | módulo 63: registro automático, autor, fechas y cierre | 11/0 + 3 errores esperados |
| `BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER=... BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-ventas-ver-iva.sh` | «Ver venta con IVA» paginado: contrato de los SP, fallback de página y la pantalla sin volcar facturas | todos OK |
| `BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER=... BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-cobrar-plazo.sh` | plazo de cobro de 48 h: vigencia de los SP, borradores vacíos y el aviso en rojo de la pantalla | todos OK |
| `DB_NAME=BALBU_TECH_TEST DB_ADMIN_USER=root DB_ADMIN_PASSWORD=<clave-root> bash db/test-compras.sh` | flujo de compras: alta y lineas, la linea cuadra al centavo con la factura, BRUTO y vistas, pagos y estados, devolucion que baja el TOTAL, stock y los tres frenos; y las 4 acciones de la pantalla (anular pago, nota de credito, modificar y quitar linea) | 41/41 |
| `BALBU_ALLOW_DEV_LOGIN=1 BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-compras-acciones.sh` | pantalla de Compras: las 4 opciones nuevas aparecen y el submenu queda en 12 | OK |
| `DB_NAME=BALBU_TECH_TEST DB_ADMIN_USER=root DB_ADMIN_PASSWORD=<clave-root> bash db/test-historial-garantias-venta.sh` | historial de venta (incluido el paginado nuevo) y ventas garantizables | OK |
| `BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER=... BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-borradores-barrido.sh` | barrido de borradores vacíos al entrar: cancela el viejo y **no** toca el vacío reciente ni la venta con líneas | todos OK |
| `BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER=... BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-cierre-atomico.sh` | cierre atómico: si falla la segunda línea, la primera —ya insertada y con stock descontado— se revierte; y el camino feliz sigue igual | todos OK |
| `BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER=... BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-contrato-borrador.sh` | contrato borrador | 15/15 (hace SQL directo: necesita `DB_ROOT_PASSWORD` en el `.env`) |
| `DB_NAME=BALBU_TECH_TEST bash db/test-contratos-subir.sh` | contratos: subir firmado (SQL directo, transacción + rollback) | todos OK |
| `BALBU_ALLOW_DEV_LOGIN=1 BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-asistencia-propia.sh` | fichar sin pedir ID | OK |
| `DB_NAME=BALBU_TECH_TEST bash db/test-migracion-roles.sh` | módulo 44 (rol viejo → VENDEDOR) | 11/11 |
| `BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-lockout.sh` | módulo 64: bloqueo por 5 fallos / 15 min, sin fila nueva al reintentar bloqueado, `FN_TIENE_PERMISO` con `ESTADO` e índice del log | OK |
| `BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-login-servidor.sh` | módulo 65: verificación en el servidor, migración automática al primer login, segundo login, clave mala y hash inaccesible para `balbu_app` | OK |
| `BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-permisos-sp.sh` | módulo 66: sin token rechaza, token de VENDEDOR pasa lo suyo y se corta en lo ajeno, rechazo registrado | OK |
| `DB_NAME=BALBU_TECH_TEST bash db/test-login-eof.sh` | login con entrada agotada (no gira ni ensucia `LOG_ACCESOS`) | OK |
| `bash db/aplicar-grants.sh BALBU_TECH_TEST` (dentro del contenedor) o `set -a; . ./.env; set +a; DB_HOST=127.0.0.1 bash db/aplicar-grants.sh BALBU_TECH_TEST` (desde el host) | privilegios mínimos de `balbu_app` (solo `EXECUTE` + lecturas necesarias). **Idempotente**: se puede correr las veces que haga falta | OK |

**Corrida completa del 21/11/2026:** `bash db/run-all-tests.sh` → build OK,
`check-app-sps` OK y **32/32 tests en verde** (logs en `/tmp/balbu-bateria.*`).

**Manual, por área:**

> **El test `db/test-menus-por-rol.sh` ya verifica los CONTEOS de opciones** de
> cada menú y submenú entrando a la app con cada rol: eso atrapa rápido una
> opción que se cuela o que desaparece. **No reemplaza este recorrido** — abajo
> está lo que hay que mirar a mano. Los conteos de la lista están corregidos con
> lo que la app muestra hoy; los viejos estaban mal (decían 16 para GERENTE y
> son 15, etc.).

#### 1.1 Sesión y menú principal

- [x] ADMIN entra y ve **19** opciones.
- [x] GERENTE ve **15** y **no** aparecen Roles ni Usuarios.
- [x] SUBGERENTE ve **15**, con Empleados (solo 3: buscar, listar, volver) y Asistencia (7, con Justificar).
- [x] RRHH ve **5**; VENDEDOR **9**; ALMACEN **10**; CONTABILIDAD **5**.
- [x] Usuario con `ESTADO = INACTIVO` **no** puede entrar (el login lo rechaza y deja `LOG_ACCESOS` con `INACTIVO`). Desde el módulo 64 `FN_TIENE_PERMISO` también devuelve 0 para esa cuenta.
- [x] **Bloqueo por fuerza bruta (módulo 64):** cinco fallos del mismo usuario dentro de 15 minutos cierran el acceso con el aviso `Cuenta bloqueada por intentos fallidos`. Cerrar y reabrir la app **no** reinicia el contador. Un intento bloqueado **no** agrega filas en `LOG_ACCESOS` (si agregara, la ventana se correría sola y el bloqueo no vencería nunca). Pasados los 15 minutos, la clave correcta vuelve a entrar.
- [x] **Cambio en caliente:** con una sesión de VENDEDOR abierta, quitarle desde ADMIN los tres permisos que le quedan de Clientes (`CLIENTES_CREAR`, `CLIENTES_EDITAR`, `CLIENTES_ESTADO`) y volver al menú principal. Clientes desaparece **sin re-login** (el menú consulta `FN_TIENE_PERMISO` en cada vuelta).
- [x] Al reingresar después de quitar los permisos, la opción sigue ausente.

> Verificado el 21/11/2026. El bloqueo y los conteos de menú también los cubre
> `db/test-menus-por-rol.sh` / `db/test-lockout.sh`; el INACTIVO y el cambio en
> caliente se probaron a mano contra `BALBU_TECH_TEST`.

#### 1.2 Usuarios (solo ADMIN)

- [x] Crear usuario con rol VENDEDOR y clave; entrar con él.
- [x] Editar el nombre y el rol; verificar que el menú cambie en el siguiente ingreso.
- [x] Desactivar la cuenta; el login falla con el aviso correspondiente.
- [x] Reactivar; el login vuelve a funcionar.
- [x] Cambiar la clave; la vieja deja de servir y la nueva entra.
- [x] GERENTE **no** ve el módulo Usuarios.

> Verificado el 21/11/2026 contra `BALBU_TECH_TEST` manejando la app por
> stdin: usuario VENDEDOR creado y login OK; editado a CONTABILIDAD y el menú
> cambió en el siguiente ingreso; INACTIVO rechaza el login con «Credenciales
> inválidas»; reactivado vuelve a entrar; el cambio de clave invalida la vieja;
> GERENTE ve 15 opciones y no aparece Usuarios.

#### 1.3 Empleados

- [x] RRHH: crear empleado, editarlo, darlo de baja y reactivarlo.
- [x] RRHH: gestionar contrato, permiso y vacaciones desde el submenú.
- [x] RRHH: cobrar la nómina de un empleado con bonos pendientes — el recibo tiene que mostrar el arrastre (bonos de meses anteriores) y el pago tiene que dejar fecha y usuario.
- [x] SUBGERENTE: no ve «Gestionar bonos» ni «Nómina (recibo y pago)» (los dos permisos quedaron fuera de su rol).
- [x] SUBGERENTE: entra a Empleados pero solo ve consulta; **no** puede crear, editar ni dar de baja.
- [x] Un usuario sin ningún permiso `EMPLEADOS_*` no ve el módulo (salvo que tenga `REGISTRAR_ASISTENCIA` o `CONSULTAR_ASISTENCIA`, que abren **Asistencia**, no Empleados).

> Verificado el 21/11/2026 contra `BALBU_TECH_TEST` manejando la app por stdin:
> RRHH creó/editó/despidió/reactivó al empleado 3549; generó un contrato de
> prueba; aprobó un permiso y una vacación; registró un bono con fecha del mes
> anterior y lo pagó con la nómina (el recibo mostró «Bonos (1): $500.00» y el
> bono quedó PAGADO con fecha 21/11/2026 y usuario `walk_rrhh`). SUBGERENTE ve
> solo Buscar/Listar/Volver en Empleados; CONTABILIDAD no ve Empleados y sí
> Asistencia.

#### 1.4 Clientes

- [x] VENDEDOR: solo crear, editar y cambiar estado (4 opciones contando Volver); **no** aparecen Buscar ni Listar.
- [x] CONTABILIDAD: solo `CLIENTES_VER`; ve la consulta y nada más.
- [x] Quitar `CLIENTES_ESTADO` a VENDEDOR: la opción desaparece del submenú, **no** queda un hueco y pasa a 3 opciones.

> Verificado el 21/11/2026 contra `BALBU_TECH_TEST`: VENDEDOR mostró 4 opciones
> (Agregar, Actualizar, Cambiar Estado, Volver); CONTABILIDAD mostró solo
> Buscar/Listar/Volver; al quitar `CLIENTES_ESTADO` al rol VENDEDOR el submenú
> quedó en 3 opciones sin hueco. El permiso se restauró después.

#### 1.5 Proveedores

- [x] ALMACEN: ver, crear, editar y cambiar estado (6 opciones en el submenú).
- [x] Sin `PROVEEDORES_CREAR`, la opción de alta desaparece y el resto sigue funcionando.

> Verificado el 21/11/2026 contra `BALBU_TECH_TEST`: ALMACEN mostró 6 opciones
> (Agregar, Actualizar, Cambiar estado, Buscar, Listar, Volver); al quitar
> `PROVEEDORES_CREAR` al rol ALMACEN desapareció «Agregar proveedor» y quedaron
> 5 opciones. El permiso se restauró después.

#### 1.6 Asistencia

- [x] Los 7 roles pueden **fichar** (`REGISTRAR_ASISTENCIA`).
- [x] VENDEDOR ve 3 opciones, **sin** reportes.
- [x] SUBGERENTE ve 7, con Justificar.
- [x] ADMIN, GERENTE, SUBGERENTE y RRHH ven los reportes (`CONSULTAR_ASISTENCIA`).
- [x] "Mi asistencia" usa el `ID_EMPLEADO` de la sesión, **no** pide ID a mano.
- [x] `CONSULTAR_ASISTENCIA` **no** abre Empleados.
- [x] Justificar una ausencia y ver el cambio en el reporte.

> Verificado el 21/11/2026 contra `BALBU_TECH_TEST`: los 7 roles tienen
> `REGISTRAR_ASISTENCIA` (consulta a `ROL_PERMISO`); VENDEDOR mostró 3 opciones
> sin reportes; SUBGERENTE mostró 7 con Justificar; ADMIN/GERENTE/SUBGERENTE/RRHH
> tienen `CONSULTAR_ASISTENCIA`; «Mi asistencia» solo pide fechas (usa el
> empleado de la sesión); el test `db/test-menus-por-rol.sh` ya cubre que
> `CONSULTAR_ASISTENCIA` abre Asistencia sin Empleados. Se marcó entrada como
> RRHH y se justificó como PERMISO; el reporte mostró el cambio.

#### 1.7 Productos

- [x] ALMACEN ve 7 (gestión + consulta).
- [x] CONTABILIDAD ve 4 (solo consulta).
- [x] Un rol sin `CONSULTAR_PRODUCTOS` no ve el módulo.
- [x] `PRUEBA_PROD_GEST` (solo gestión) ve 4 y no ve las de consulta.

> Verificado el 21/11/2026 contra `BALBU_TECH_TEST`: ALMACEN mostró 7 opciones;
> CONTABILIDAD 4 (solo consulta); `PRUEBA_PROD_GEST` 4 (solo gestión, sin
> consulta). Matiz: el módulo se abre con `GESTIONAR_PRODUCTOS` **o**
> `CONSULTAR_PRODUCTOS`; un rol sin ninguno de los dos no lo ve. El texto del
> check se presta a confusión porque un rol solo-gestión no tiene
> `CONSULTAR_PRODUCTOS` y sí ve el módulo.

#### 1.8 Ventas

- [x] VENDEDOR ve 10: las 7 de gestión, historial, garantías y volver, **sin** reportes ni exportación.
- [x] `PRUEBA_VEN_GEST` (sin `CONSULTAR_REPORTES`) ve 8: solo las acciones sobre la venta, **sin** Garantías.
- [x] **Garantías** ya no cuelga de `GESTIONAR_VENTAS`: se abre con cualquiera de sus 4 permisos (módulo `62`) y el submenú filtra por permiso.
- [x] ADMIN/GERENTE/SUBGERENTE ven **7** opciones en Garantías (incluye "Registrar avance"); TECNICO 3; VENDEDOR 4 (sin "Finalizar reclamo"); CONTABILIDAD 2 (solo consultar).
- [x] Un usuario con `GARANTIAS_CONSULTAR` y sin `GESTIONAR_VENTAS` llega a Garantías por el ítem "Ventas" del menú principal.
- [x] Un VENDEDOR **no** puede finalizar un reclamo.

> Verificado el 21/11/2026: VENDEDOR mostró 10 opciones en Ventas y 4 en
> Garantías (sin «Finalizar reclamo»); ADMIN mostró 7 en Garantías. Los cortes
> de `PRUEBA_VEN_GEST`, TECNICO, CONTABILIDAD y los demás roles ya los cubre
> `db/test-menus-por-rol.sh` (batería 31/31 en verde hoy).

#### 1.9 Roles

- [x] Crear un rol nuevo, asignarle `CLIENTES_VER` y entrar con un usuario de ese rol.
- [x] Quitarle el permiso y verificar que el módulo desaparezca.
- [ ] Borrar el rol: los usuarios que lo tenían no pueden entrar (verificar el mensaje).
- [x] Renombrar un rol: los permisos lo siguen (`ON UPDATE CASCADE`).

> Verificado el 21/11/2026 contra `BALBU_TECH_TEST`: se creó el rol
> `PRUEBA_WALK_ROL` con `CLIENTES_VER`; el usuario `walk_rol_01` vio Clientes y
> al quitarle el permiso solo quedó «Cerrar sesión». Se renombró el rol a
> `PRUEBA_WALK_ROL2` y el permiso siguió (`ON UPDATE CASCADE`).
> **Pendiente 1.9.3:** la app no tiene opción de borrar rol; el FK
> `FK_USUARIO_ROL` impide borrar un rol con usuarios asignados. El check no es
> ejecutable tal como está escrito.

### 2. RRHH: pruebas visuales pendientes

- [x] **13 Permisos:** solicitar → aprobar uno y rechazar otro → reintentar aprobar el ya aprobado ("solo pendientes") → ver la fila en `LOG_AUDITORIA_PERMISOS`.
- [x] **12 Vacaciones:** solicitar → aprobar/rechazar → reintentar; una **aprobada** que cubra hoy bloquea la asistencia, una **pendiente o rechazada** no; cupo de 15 días + solapamiento (rechazar libera).
- [x] **28 Accesos:** entrar/salir y ver las filas.
- [x] Limpiar los datos de prueba (permisos, vacaciones, log) al terminar.

> Verificado el 21/11/2026 contra `BALBU_TECH_TEST` manejando la app por stdin:
> **Permisos:** se crearon dos solicitudes (MEDICO y PERSONAL); se aprobó la
> primera y se rechazó la segunda; reintentar aprobar la ya aprobada devuelve
> «SOLO SE PUEDEN GESTIONAR PERMISOS PENDIENTES»; las filas quedaron en
> `LOG_AUDITORIA_PERMISOS` (ALTA y CAMBIO_ESTADO). **Vacaciones:** se probó una
> aprobada que cubre hoy (bloquea la asistencia con «no requiere registro»),
> una pendiente y una rechazada (no bloquean); el cupo de 15 días rechaza el
> exceso y rechazar libera; el solapamiento se rechaza. **Accesos:** cada login
> deja fila en `LOG_ACCESOS` y el módulo lista las últimas 50. Los datos de
> prueba se borraron de `PERMISOS_EMPLEADOS`, `VACACIONES_EMPLEADOS` y
> `LOG_AUDITORIA_PERMISOS`.

Cierre: build OK, `check-app-sps` 139/0, visual OK, sin datos de prueba. La
batería completa se corrió después de los checks: **31/31 en verde**.

### 3. Contratos: cargar los datos de la empresa

- [ ] `UPDATE` sobre `CONFIGURACION` con los datos **reales** de la empresa (`RNC`, `CIUDAD`, `DIRECCION_EMPRESA`, `REPRESENTANTE` y `CEDULA_REPRESENTANTE`). Hoy el contrato los imprime como `____________`.
- No existe tabla `EMPRESA` (se creó, el dueño la rechazó y se borró el mismo día). Todo va en `CONFIGURACION`.

> **Mecanismo verificado el 21/11/2026** con valores de prueba en
> `BALBU_TECH_TEST`: al cargar las cinco claves, el contrato generado imprime
> RNC, ciudad, dirección, representante y cédula en lugar de `____________`.
> **Falta cargar los valores reales en la viva** (`BALBU_TECH`), que hoy siguen
> vacíos. El código ya los lee; no hace falta tocar nada más.

---

## 🟠 P1 — Alta prioridad (funcionalidad a medias)

### 4. Contratos: campos legales RD + revisión legal

- [ ] Agregar a la plantilla: nacionalidad, edad, sexo, estado civil, **RNL** (Registro Nacional del Trabajador), lugar de prestación, provincia y municipio. Checklist y fuentes: `Flujos/Contrato de trabajo - requisitos legales RD.md`, hoy fuera del repo.
- [ ] Revisión legal del texto antes de usarlo con personal real (la plantilla ya lo dice al pie).

### 5. RRHH: liquidaciones (módulo 16)

- [ ] **16 Liquidaciones** — **parkeado el 12/11/2026**: el dueño investiga la ley antes de tocar código. La fórmula `SALARIO * AÑOS` es placeholder. Reglas legales verificadas y plan de 6 fases quedaron en memoria (`rrhh/liquidaciones-decision`, `rrhh/liquidaciones-ley-16-92`).

### 6. Decisiones de producto (una vez cada una)

- [x] **¿RRHH va o no?** (12, 13, 16 y el historial de 15; el 14 y la nómina ya quedaron cableados el 18/11/2026). Con lo ya hecho, va. **Decidido el 21/11/2026: sí, se queda.**
- [x] **¿19 anular pago y quitar/modificar línea?** ¿Pantalla o SQL? *Medido el 12/11 y revalidado el 19/11: 4 SP sin uso (`SP_ANULAR_PAGO_COMPRA`, `SP_REGISTRAR_NOTA_CREDITO_COMPRA`, `SP_MODIFICAR_LINEA_COMPRA`, `SP_QUITAR_DETALLE_COMPRA`).* **Decidido el 21/11/2026: pantalla en la app.** Cableado en `odd/tasks/compras-acciones-pantalla.md` (rama `feat/compras-acciones-pantalla`).

### 7. Bugs y deuda con impacto

> **Ítem cerrado el 22/11/2026.** Los tres bullets quedaron hechos: `CONTRATOS.SALARIO` (commit `66a4ee2`), `SP_ACTUALIZAR_VACACIONES` con su pantalla de edición (commit `4358e0e`) y los grants de `balbu_app` sobre los esquemas de prueba, revocados el 22/11/2026 (quedan sin privilegios permanentes; la batería los repone sola con `db/aplicar-grants.sh`).

### 8. Hallazgos del mapa de módulos (21/10)

> **Ítem cerrado el 22/11/2026.** La tasa de empresa en 0 % sigue rechazada a propósito:
> el dueño eligió la exención **por producto** (`PRODUCTOS.EXENTO_ITBIS`, ver
> `odd/tasks/exencion-itbis.md`), que no toca `FN_TASA_ITBIS` ni la tasa global. Lo que
> se arregló fue el mensaje: con `ITBIS = 0` la línea de venta y las dos de compra
> cortaban diciendo que la tasa **faltaba**, cuando en realidad estaba puesta en cero
> (y las pantallas de ventas, compras y productos mostraban 18 %). Ahora esos tres SP
> dicen `ERROR: LA TASA ITBIS DEBE SER UN NUMERO MAYOR A CERO.` y el caso de fila
> ausente conserva su mensaje de siempre; `db/test-itbis-exento.sh` fija los dos. El 0 %
> global no se va a implementar: la exención por producto cubre el caso real.

### 9. Inventario: qué SP y qué trigger no llama nadie (re-medido el 22/11/2026)

Medido con `bash db/cobertura-modulos.sh` (estático, no abre la base) y cruzado
contra los SP que la app llama y los que esos llaman: **194 definiciones y 28 sin
uso, en 18 módulos** (el 12/11 eran 191 y 33). Los cinco que salieron son
exactamente los que se cablearon: `SP_ANULAR_PAGO_COMPRA`,
`SP_REGISTRAR_NOTA_CREDITO_COMPRA`, `SP_MODIFICAR_LINEA_COMPRA` y
`SP_QUITAR_DETALLE_COMPRA` (pantalla de Compras, 21/11) más `SP_ACTUALIZAR_VACACIONES`
(pantalla de edición, 22/11).

- **4 los llama otro SP**: `SP_EXIGIR_PERMISO`, `SP_REGISTRAR_ACCESO`,
  `SP_MARCAR_GARANTIAS_VENCIDAS` y `PARA_ACTUALIZARDATOS`. Son infraestructura
  interna: no se tocan.

> **"Sin llamador" no es "borrable".** El script mide *nadie lo llama*, no *nadie
> lo usa*. Antes de borrar cualquiera tienen que darse las cuatro: que no lo exija
> `db/check-app-sps.sh` (ni su bloque MAPEO), que ningún test lo use, que no esté
> documentado como intencional y que no sea la base de una pantalla prevista.

- [ ] **¿Qué se borra del inventario de SP y triggers?** Clasificado abajo por lo
  que **hoy** lo referencia. La decisión es **por grupo**, no por SP suelto.

#### 9.1 Los 28 sin llamador, por lo que los referencia

**a) En el contrato de `check-app-sps.sh` (8) — borrarlos obliga a tocar el chequeo:**

| SP | Módulo | Cómo lo exige hoy |
|---|---|---|
| `SP_BUSCAR_MARCA`, `SP_LISTAR_MARCAS` | 2 | lista de SPs requeridos |
| `SP_REPORTE_STOCK_CRITICO` | 9 | lista de SPs requeridos |
| `SP_KARDEX_PRODUCTO`, `SP_KARDEX_TODOS` | 17 | lista de SPs requeridos |
| `SP_COMPRAS_ULTIMAS` | 39 | lista de SPs requeridos |
| `SP_ESTADO_BLOQUEO_LOGIN` | 28 | lista de SPs requeridos + `test-lockout.sh` + mapeo |
| `SP_REPORTE_VENTAS` | 24 | bloque MAPEO (`CONSULTAR_REPORTES`), no la lista |

> Ninguno de estos aparece en el código de la app: el chequeo los pide porque se
> generó desde un `grep 'CALL'` viejo. La decisión es si el chequeo se achica o si
> estos vuelven a tener pantalla.

**b) Usados por tests (4) — borrarlos rompe la batería:**

| SP | Módulo | Quién lo usa |
|---|---|---|
| `6_SP_CONSULTAR_HISTORIAL_REGISTRO`, `6_SP_LISTAR_AUDITORIA_GENERAL` | 6 | `test-auditoria-sistema.sh` |
| `SP_AUMENTO_POR_CARGO` | 8 | `test-historial-laboral.sh` |
| `SP_LIMPIAR_AUDITORIA` | 6 | `test-auditoria-sistema.sh` |

> **`SP_LIMPIAR_AUDITORIA` es el único destructivo del inventario**: `DELETE FROM
> AUDITORIA_SISTEMA` de lo más viejo que `P_DIAS` (con guarda de días ≥ 1) y nadie
> lo llama. O se retira, o espera una pantalla de mantenimiento con permiso propio.
> En el resto del grupo, se retiran SP **y** test juntos o no se tocan.

**c) Sin ninguna referencia (14) — los únicos candidatos limpios:**

Agrupados por **por qué** están desconectados (medido el 22/11/2026, con el archivo y la
línea que ocupa su lugar):

| Por qué está sin conexión | SP |
|---|---|
| La app resuelve eso con un `SELECT` directo; el SP es la versión de biblioteca que la pantalla no adoptó | `SP_LISTAR_CLIENTES` (7, `clientes.cpp:211` y `:228`), `SP_CONSULTAR_EMPLEADOS` y `SP_BUSQUEDA_RAPIDA_EMPLEADOS` (8, `empleados.cpp:223`, `:374`, `:398`) |
| Existe un hermano que la app sí usa | `SP_LISTAR_ROLES` (3, usa `SP_BUSCAR_ROLES`), `SP_BUSCAR_USUARIOS_FILTRADO` (10, usa `SP_BUSCAR_USUARIOS`), `1_SP_CATEGORIAS_POR_FECHA` (1, usa `SP_LISTAR_CATEGORIAS`) |
| La pantalla nunca se construyó | `SP_ANIVERSARIOS_MES` y `SP_REPORTE_NOMINA_TOTAL` (8), `SP_CONSULTAR_EMPLEADOS_DE_VACACIONES` y `SP_REPORTE_DIAS_CONSUMIDOS` (12), `SP_OBTENER_LOG_USUARIOS` (29) |
| **Capacidad inalcanzable** | `SP_ASIGNAR_FACTURA_COMPRA` (19), `SP_ASIGNAR_FACTURA_VENTA` (21) |
| **Regla que no se aplica** | `SP_VALIDAR_CUPO_VACACIONES` (12) |

> Ninguno aparece en el código de la app, ni en un test, ni en el chequeo, ni siquiera
> en `PERMISO_POR_RUTINA`. Ojo: este grupo y el ítem **P-6** ("cablear o retirar lo
> construido y no cableado") son el mismo hilo — conviene decidirlos juntos para no
> tener dos listas que se contradicen.

> **Los dos que NO son código muerto:**
>
> **`SP_VALIDAR_CUPO_VACACIONES` — es una regla incumplida.** El "no dejar más de la
> mitad del personal de un cargo de vacaciones a la vez" existe **sólo** en este SP: no
> la consulta el alta de vacaciones (`SP_SOLICITAR_VACACIONES`), ni la aprobación
> (`SP_GESTIONAR_VACACION`), ni la app, ni ningún trigger (grep fuera del módulo 12:
> vacío). Está escrita en la doc del módulo como regla de negocio y **hoy no se cumple
> en ningún camino**. Decisión: cablearla, o retirarla del manual **y** borrar el SP.
>
> **`SP_ASIGNAR_FACTURA_COMPRA` / `SP_ASIGNAR_FACTURA_VENTA` — son la única puerta a un
> dato que hoy no se puede cargar.** Verificado quién escribe `COMPRAS.FACTURA` y
> `VENTAS.FACTURA`: **sólo** esos dos SP (`19:328`, `21:319`), ningún trigger ni otro
> SP. Y ninguna pantalla los llama: la app usa la palabra "FACTURA" como **rótulo del
> ID** de la compra/venta (`compras.cpp:905`, `ventas.cpp:514`), así que la columna real
> del número de factura del proveedor queda **siempre vacía**. Decisión: cablearla (una
> acción "poner factura" en Compras/Ventas) o retirarla junto con la columna.
>
> **Para decidir:** los primeros once son reportes y listados sin riesgo (conservarlos no
> cuesta nada en runtime: un SP que nadie ejecuta no se ejecuta); los otros tres son de
> negocio, no de limpieza.

> **Fuga de sueldos — resuelta el 22/11/2026 (no era limpieza, era seguridad).** Tres de
> estos SP devuelven o usan el sueldo y los alcanzaba un rol que no debería. Se arregló
> **sin borrar nada**:
>
> | SP | Qué pasaba | Arreglo |
> |---|---|---|
> | `SP_CONSULTAR_EMPLEADOS` (8) | Es `DEFINER`, así que **saltea** el grant de columna de la app, y devolvía `SALARIO`. Lo alcanza `EMPLEADOS_VER` (que también tiene SUBGERENTE). **Demostrado**: con sesión de `prueba.subgerente` devolvió la tabla con los sueldos. | Se le quitó la columna `SALARIO` (sigue siendo la búsqueda general). |
> | `SP_REPORTE_NOMINA_TOTAL` (8) | Lo alcanzaba `CONSULTAR_REPORTES` (GERENTE, SUBGERENTE y CONTABILIDAD incluidos). | Pasa a exigir `GESTIONAR_SUELDOS`. |
> | `SP_REGISTRAR_LIQUIDACION` (16) | Mapeo sin sentido: `GESTIONAR_VENTAS`, que tiene **VENDEDOR** → podía registrar una liquidación (usa el sueldo y lo devuelve en el mensaje). | Pasa a exigir `GESTIONAR_SUELDOS`. |
>
> Se creó el permiso **`GESTIONAR_SUELDOS`** (ADMIN, RRHH y CONTABILIDAD — los tres roles
> que definió el dueño para "quién ve sueldos"). La pantalla de nómina y el recibo **no** se
> tocaron (decisión del dueño: "solo los 3 SP"). Test: los casos 6/7/8 de
> `db/test-permisos-sp.sh` fijan los roles del permiso, cortan a SUBGERENTE y VENDEDOR en
> los dos SP, y comprueban que `SP_CONSULTAR_EMPLEADOS` ya no devuelve `SALARIO`.
>
> **Pendiente anotado aparte:** GERENTE sigue viendo el sueldo por el recibo
> (`SP_GENERAR_RECIBO_EMPLEADO`, permiso `GESTIONAR_NOMINA`) y por los SP de alta
> (`EMPLEADOS_CREAR` / `EMPLEADOS_EDITAR`). Si se quiere cerrar del todo, es la decisión
> "nómina completa" que quedó descartada por ahora.

**d) Intencionalmente sin cablear (2):**

| Módulo | SP | Nota |
|---|---|---|
| 14 Bonos empleados | `SP_ACTUALIZAR_BONO` | Corregir el monto de un bono sin rastro es peor que anularlo y volver a registrarlo, que deja historia. |
| 16 Liquidaciones | `SP_REGISTRAR_LIQUIDACION` | Parkeado con el módulo 16 (ítem 5). Sigue sin pantalla; el 22/11/2026 se le corrigió el permiso a `GESTIONAR_SUELDOS` (antes caía en `GESTIONAR_VENTAS`). |

#### 9.2 Triggers que escriben donde nadie lee (re-verificado el 22/11/2026)

Criterio: la tabla destino no la nombra la app, ni la lee un SP alcanzable desde
la app, ni la lee una vista que esos SP consulten. **15 triggers distintos, en 6
tablas:**

| Tabla destino | Triggers | Módulos |
|---|---|---|
| `AUDITORIA_SISTEMA` | `TR_AUDIT_PROVEEDORES_INSERT/UPDATE/DELETE`, `TR_AUDIT_CLIENTES_INSERT/UPDATE`, `TR_AUDITORIA_PRODUCTOS_UPDATE` | 6, 7, 9 |
| `HISTORIAL_MOVIMIENTOS_PRODUCTO` | `TR_HISTORIAL_COMPRA`, `TR_HISTORIAL_VENTA`, `TR_HISTORIAL_DEVOLUCION` | 32 |
| `HISTORIAL_ESTADOS_COMPRA` | `TR_HISTORIAL_ESTADO_COMPRA`, `TR_CAMBIO_ESTADO_COMPRA` | 19 |
| `LOG_USUARIOS` | `TRG_AUDITORIA_USUARIOS`, `17_TR_VALIDAR_STOCK_MINIMO` | 29, 17 |
| `HISTORIAL_ESTADOS_PRODUCTO` | `TR_LOG_CAMBIO_ESTADO_PRODUCTO` | 9 |
| `HISTORIAL_LABORAL_EMPLEADO` | `TR_AUDITORIA_PERFIL_EMPLEADO` | 15, 55 |

Matiz importante: `LOG_USUARIOS` y `AUDITORIA_SISTEMA` **sí** tienen SP de lectura
(`SP_OBTENER_LOG_USUARIOS`, los `6_*`), pero esos SP tampoco se llaman. Si Qt les
da pantalla, los triggers dejan de ser huérfanos. La decisión es de negocio: son
bitácoras, y cada venta o compra pagando su costo puede ser un precio razonable.

> **Re-verificado el 22/11/2026.** La vara es "nadie la **lee**", no "nadie la
> nombra". Medido sobre las 6 tablas del cuadro (rutinas y vistas que las nombran):
>
> - `HISTORIAL_MOVIMIENTOS_PRODUCTO` la escriben los 3 triggers **y** tres SP
>   alcanzables desde la app (`SP_CANCELAR_VENTA`, `SP_CANCELAR_COMPRA` y
>   `SP_MOVER_STOCK`, que anotan movimientos compensatorios), y **ninguna rutina ni
>   vista la consulta**: los 4 SP del módulo 32 no la tocan. Se sostiene.
> - `HISTORIAL_ESTADOS_COMPRA` y `HISTORIAL_LABORAL_EMPLEADO` están limpias de punta
>   a punta: **0 rutinas y 0 vistas** las nombran.
> - Las que sí tienen lector, lo tienen **sin llamador**: `AUDITORIA_SISTEMA` la leen
>   los dos `6_*` y `SP_LIMPIAR_AUDITORIA` (más el escrito de `SP_FINALIZAR_RECLAMO`,
>   que sí llama la app), y `LOG_USUARIOS` la leen `SP_OBTENER_LOG_USUARIOS` y la
>   vista `VIEW_HISTORIAL_CAMBIOS_USUARIOS`. `HISTORIAL_ESTADOS_PRODUCTO` la lee la
>   vista `VISTA_ULTIMOS_MOVIMIENTOS`.

---

## 🟡 P2 — Media (reproducibilidad y limpieza)

- [ ] **La batería son 32 scripts (31 tests + cobertura), no 12, y hay que
  correrlos todos.** Con el `.env` cargado están **los 32 en verde**
  (verificado el 21/11/2026 con `bash db/run-all-tests.sh`: 32/32; el 19/11
  habían dado 30/30 con un solo entorno). Casi todos usan
  `DB_ADMIN_USER`/`DB_ADMIN_PASSWORD`; los dos de SQL directo
  (`test-contrato-borrador`, `test-contratos-subir`) leen `DB_ROOT_PASSWORD`
  (19/11/2026), así que **un solo entorno alcanza para los 32**. Pasales
  `DB_NAME=BALBU_TECH_TEST` explícito: el `.env` trae `DB_NAME=BALBU_TECH` (la
  viva). Los que escriben traen guarda y se niegan a correr sobre `BALBU_TECH`
  (28 de 28 tests con base, verificado el 19/11/2026). **Que estén todos en verde
  es lo que hace que un rojo signifique algo.**
- [ ] **`db/crear-usuarios.sh` no existe**: buscar el comando de provisión de la máquina del trabajo y compararlo con `balbu_app` / `balbu_admin`.
- [ ] **Sidecar `.borrador`** guarda PII en texto plano junto al HTML (registrado y aceptado por el dueño).
- [ ] **`contratos/firmados/`**: sin listado, renombre ni limpieza; la administra RRHH a mano.
- [ ] **P-6**: decidir cablear o retirar lo construido y no cableado. **Al 19/11/2026
  quedan solo liquidaciones (16) y 5 SP del módulo 19** (`SP_ASIGNAR_FACTURA_COMPRA`,
  `SP_ANULAR_PAGO_COMPRA`, `SP_REGISTRAR_NOTA_CREDITO_COMPRA`,
  `SP_MODIFICAR_LINEA_COMPRA`, `SP_QUITAR_DETALLE_COMPRA`): garantías, reclamos,
  reparaciones, bonos y nómina ya están cableados y probados.
- [ ] **Reimportar el `19` o el `21` desarma cinco cadenas de `FOLLOWS` (14/11/2026).**
  Los módulos `19` y `21` son ahora agregados completos: reimportarlos recrea sus
  triggers propios **y** los del detalle, y todos se van al final de su grupo. Las
  cadenas declaradas con `FOLLOWS` que se rompen son:
  - `COMPRAS` `AFTER UPDATE` (3): `TR_CAMBIO_ESTADO_COMPRA` (19) →
    `TR_RECALCULAR_COSTO_COMPRA_CANCELADA` (19) → `TR_MAPA_COMPRA_RECIBIDA` (32).
  - `VENTAS` `AFTER UPDATE` (2): `TR_CAMBIO_ESTADO_VENTA` (21) →
    `TR_REGISTRAR_GARANTIA_VENTA` (63).
  - `DETALLE_COMPRA` `AFTER INSERT` (5): `TR_CALCULAR_TOTAL_COMPRA` →
    `TR_ACTUALIZAR_STOCK_COMPRA` → `TR_AUDITORIA_MOVIMIENTO_COMPRA` →
    `TR_ACTUALIZAR_COSTO_COMPRA` → `TR_HISTORIAL_COMPRA` (32).
  - `DETALLE_COMPRA` `AFTER DELETE` (4): `TR_RECALCULAR_TOTAL_COMPRA` →
    `TR_ACTUALIZAR_STOCK_BORRADO_COMPRA` → `TR_AUDITORIA_BORRADO_COMPRA` →
    `TR_RECALCULAR_COSTO_BORRADO_COMPRA`.
  - `DETALLES_VENTA` `AFTER INSERT` (3): `TR_AUDITORIA_MOVIMIENTO_VENTA` →
    `TR_ACTUALIZAR_TOTAL_VENTA` → `TR_HISTORIAL_VENTA` (32).
  **Se restaura reimportando en orden `32`, `40` y `63`**: cada uno declara el
  `FOLLOWS` sobre el trigger que se corrió y se recrea detrás, así el orden vuelve
  solo. El `54` se **borró** porque era idéntico a la definición que ya trae el `32`.
  Verificado en TEST y en una instalación limpia. `SHOW CREATE TRIGGER` no
  muestra el `FOLLOWS`; el orden real está en
  `information_schema.TRIGGERS.ACTION_ORDER`. Importante para el próximo `import.sh`
  sobre una base existente: el `19` y el `21` son válidos por sí solos, pero dejan el
  catálogo desordenado. No corregir los módulos sin autorización.

---

## 🔵 P3 — Baja / bloqueado

- [ ] **NCF / comprobante fiscal DGII** — **bloqueado** por el trámite en la oficina virtual (autorización + asignación de secuencia). La app no inventa números.
- [ ] **API para la web**: `GET /api/reporte` que llame al mismo SP + `fetch` en `index.html` (hoy la web es estática con simulados).
- [ ] **Lector biométrico** — sin equipo. El corte ya está: `marcarAsistenciaAuto()` toma `sesionActual.idEmpleado`; el modo huella reemplaza esa lectura sin tocar el resto. Falta decidir equipo (define opción A o B).
- [ ] **Permisos por cargo** (reclutamiento 12 vs contrataciones 13/14/15): hoy es convención del flujo, la app no separa roles. Fuera de alcance.
- [ ] **Cierre atómico de la venta a un SP** — solo si algún día aparece un segundo cliente (la Qt app); con el C++ la garantía es de este cliente.
- [ ] Borrar la rama `backup-casa-20-10` (después del merge).

---

## ✅ Planes cerrados (por si buscás el detalle)

El detalle de la columna "Dónde quedó" vive en `Realizado.md`, que salió del
repo: está en `../BalbuTechApp-fuera-del-repo/`.

| Plan | Cuándo | Dónde quedó |
|---|---|---|
| Generar contrato (borrador) | 19/10 | `Realizado.md` — 3ª parte |
| Registrar contrato firmado (fases 1–8) | 19/10 | `Realizado.md` — 4ª parte |
| C-3: permisos administrables | 20/10 | commit del 20/10 |
| Set final de 7 roles | 22/10 | commit `22b2f8e` |
| Asistencia v1 y v2 | 16–17/10 | `Realizado.md` |
| Flujo de compras / ventas | 08/10 | `Realizado.md` |
| Observaciones SQL | 09/10 | cerrado salvo "consolidar ALTER" (P2) |
| Permisos finos Tanda A y B | 22–23/10, cerrado 12/11 | 63 permisos / 232 pares / 8 roles en las dos bases, sin paraguas; `modulos/36` es el único dueño de la matriz |
| Garantías: flujo completo | 30/10, aplicado en la viva | módulos `62` y `63`; solo falta la prueba manual de §1.8 |
| Historial laboral (cargo ancho) | 12/11, fusionado 14/11 | dentro de `modulos/15` (ex módulo `68`); `db/test-historial-laboral.sh` 14/0 |
| Consolidación de módulos | 12–14/11 | **19 lotes, capa 1 cerrada**; `modulos/` pasó de 70 a **31 `.sql`**; el detalle vive en `odd/tasks/consolidacion-modulos.md` |
| Auditoría de permisos en la viva | 14/11 | sección `AUDITORIA` del `13` + `mapear-permisos.sql`; backup `backups/balbu_tech_antes_auditoria_permisos_20261114_134302.sql` |
| Reclamos y reparaciones cableados | 15/11 | `SP_ASIGNAR_TECNICO_RECLAMO`, `SP_FINALIZAR_RECLAMO` y `SP_REGISTRAR_AVANCE_REPARACION` llamados desde `ventas.cpp` |
| Limpieza de restos SQL (ítem 12c) | 15/11 | 4 SP retirados con su `DROP` y los 2 duplicados con dueño único (`65` y `66`). `cobertura-modulos.sh`: **0 repetidos** |
| P-3 validaciones (errores pintados en verde) | 15/11 | 4 lugares corregidos con el patrón de `caja.cpp`/`accesos.cpp` |
| P-4 venta multi-línea | 15/11 | **A** limpiar `EN_PROCESO`, **B** aviso de 48 h, **C** cierre atómico, **D** barrido de borradores; cada una con su test |
| Definiciones repetidas entre módulos | 15/11 | `SP_CAMBIAR_CLAVE_USUARIO` dueño único el `65`, `SP_LOGIN_AUTENTICAR` el `66` |
| Bonos (módulo 14) cableado | 18/11, aplicado en la viva | pantalla «Empleados → Gestionar bonos» + `GESTIONAR_BONOS_EMPLEADO`; `SP_LISTAR_BONOS` retirado; `db/test-bonos.sh` y `test-bonos-pantalla.sh` |
| Nómina: bonos dentro del sueldo | 18/11, aplicada en la viva | recibo con arrastre + `SP_PAGAR_NOMINA_EMPLEADO` auditado; `db/test-nomina.sh` 26/26 y `test-nomina-pantalla.sh` 11/11 |
| Orden de los triggers de `EMPLEADOS` y de `COMPRAS` | verificado 19/11 | las dos bases quedaron en el orden de una importación limpia (`ACTION_ORDER`) |
| Drift `TEST` ↔ viva en rutinas | verificado 19/11 | 191 rutinas + 6 funciones idénticas en nombre y definición; 0 drift |
| Un solo entorno para la batería + guarda de viva | 19/11 | los 2 tests de SQL directo leen `DB_ROOT_PASSWORD` del `.env`; `test-contratos-subir.sh` y `test-login-eof.sh` ganaron la guarda de "solo TEST" que les faltaba (28 de 28 tests con base ya la tienen) |
| Números del índice y del README corregidos | 19/11 | `modulos/00- INDICE.md` decía 167 SP / 79 triggers / 23 vistas / 383 `CREATE`: remedido da **47 tablas · 191 SP · 82 triggers · 26 vistas · 6 funciones · 59 índices** (medido contra los `.sql` y contra `BALBU_TECH_TEST`). Se corrigieron las 11 celdas por módulo que quedaron viejas. `README-DOCKER.md` decía 59 tablas / 124 SPs / 65 triggers y "47 SPs que la app invoca": ahora 47 / 191 / 82 y 139 |
| Duplicados muertos del módulo 25 retirados | 19/11 | `SP_REGISTRAR_GARANTIA` y `27_SP_REGISTRAR_RECLAMO_GARANTIA` estaban definidos dos veces (2 params y 3 params); el `DROP`+`CREATE` de la sección 4 ganaba, así que la copia vieja era código muerto. Verificado con import desde cero en una base scratch: 47 tablas / 26 vistas / 191 SP / 6 funciones / 82 triggers y las definiciones con **MD5 idéntico** |
| `ALTER` del módulo 25 consolidados en los `CREATE TABLE` | 19/11 | las 13 sentencias (5 `ALTER TABLE` + 5 `PREPARE` de FK/CHECK que los `ALTER` armaban) quedaron declaradas en su tabla: `PRODUCTOS.DIAS_GARANTIA` + su `CHECK` en el módulo `9`; `GARANTIAS` y `RECLAMOS_GARANTIAS` (autor, cierre, fechas y sus FK) en el `25`; `CHK_FECHAS_VALIDAS` y `CHK_CANTIDAD_REPUESTO` en sus `CREATE`. Queda **1** `ALTER` a propósito: el `DROP COLUMN IF EXISTS REPUESTO_UTILIZADO`, que no se puede expresar en un `CREATE TABLE`. Verificado con dos imports desde cero (base vs. consolidado) y **diff vacío** de columnas, tipos, `CHECK`, FK, índices, rutinas y triggers |
| `db/import.sh` falla de verdad | 19/11 | el ítem estaba viejo: **ya salía con 1** ante un error real (probado con un módulo roto: `EXIT CODE = 1`) y también ante un fallo fatal del cliente (`ERROR at line N:`), porque ese texto también empieza con `ERROR`. Reimportar los 31 módulos sobre una base poblada da **97 avisos `1050`/`1061` y 0 errores reales** (hoy son **38, todos `1050`**, tras declarar los índices dentro de su tabla): la reimportación es limpia. `--force` se queda a propósito (sin él, el primer `1050` aborta el archivo y el módulo queda a medio aplicar), documentado en el encabezado |
| `db/import.sh` ahora deja la base lista | 19/11 | **hallazgo real**: `PERMISO_POR_RUTINA` nacía vacía porque nadie corría `db/mapear-permisos.sql`; una base importada desde cero quedaba con **56 rutinas sin mapeo** (`SP_EXIGIR_PERMISO` no encontraba el permiso). Ahora `import.sh` lo corre solo (es idempotente) antes de inyectar guardas, y avisa si `balbu_app` perdió los privilegios por recrear la base. Verificado: import desde cero → `check-app-sps` **139/0, guardas completas, 56 mapeos**, sin ningún paso manual. Batería: **30/30 en verde** |
| P-5: índices dentro de su `CREATE TABLE` | 19/11 | los **59 `CREATE INDEX`** de los módulos quedaron declarados dentro del `CREATE TABLE` de su tabla (como las `FK` y los `CHECK`), en 19 archivos y 27 tablas. Reimportar ya no emite `1061` ni dropea/rebuilda índices sobre una base con datos. `IX_CLIENTE_NOMBRE` pasó del `21` al `7`, dueño de `CLIENTES`. El `DROP INDEX IF EXISTS` que se había probado en el `11` se **revirtió** para dejar una sola regla. Verificado: import desde cero **0 avisos / 0 errores**, esquema **idéntico** a `BALBU_TECH_TEST` (salvo el drift preexistente `EMPLEADOS.CEDULA`); reimport sobre base poblada **38 avisos, todos `1050`, 0 reales** (antes 97); batería **30/30** |
| P-5: rutinas huérfanas y semillas | 19/11 | medido: **0 objetos** en `BALBU_TECH` y `BALBU_TECH_TEST` que ningún módulo declare (tablas, vistas, triggers, SP, funciones) y **0 rutinas duplicadas**. De semilla: **0 `CALL`** sueltos (los 15 que hay están dentro de cuerpos de SP) y los módulos `8`/`16` no tienen ninguna. Quedan 3 `UPDATE` de **backfill** (`13` ×2 y `19` ×1) que son migración de datos, no semilla: no-op en base fresca y ayuda para bases viejas |
| Drift `EMPLEADOS.CEDULA` corregido | 19/11 | el `CREATE TABLE` del `8` pasó de `CEDULA ... UNIQUE` (índice implícito `CEDULA`) a `CONSTRAINT UQ_EMPLEADOS_CEDULA UNIQUE (CEDULA)`, el mismo nombre que ya agrega el parche para bases viejas. Una base fresca ahora nace con **un solo** índice único sobre `CEDULA`, igual que `BALBU_TECH_TEST` y la viva. El parche sigue y en base nueva no hace nada. Verificado: import desde cero **diff vacío** contra `BALBU_TECH_TEST` (174 índices en las dos), reimport **38 avisos, todos `1050`**, batería **30/30** |
| `PROVEEDORES`: índices únicos duplicados limpiados | 19/11 | el `CREATE TABLE` del `5` tenía `TELEFONO ... UNIQUE` / `EMAIL ... UNIQUE` **y** `UQ_PROVEEDOR_TELEFONO` / `UQ_PROVEEDOR_EMAIL`: dos índices únicos por columna. Se sacó el `UNIQUE` inline y quedan los constraints con nombre. Migración idempotente para bases existentes en `db/migraciones/2026-11-19-proveedores-indices-duplicados.sql` (asegura el constraint antes de dropear, así nunca se pierde la unicidad). Aplicada a `TEST` y a la viva. Verificado: un único índice por columna, un `INSERT` duplicado sigue dando `1062` por `UQ_PROVEEDOR_TELEFONO`, import desde cero **diff vacío** contra `TEST` (172 índices), batería **30/30** |
| Drift `TR_BLOQUEAR_BORRADO_VENTA` corregido | 20/11 | **Causa raíz, no era "TEST quedó atrás".** Tres tests — `test-borradores-barrido.sh`, `test-cierre-atomico.sh` y `test-cobrar-plazo.sh` — dropean el trigger para poder borrar sus ventas de prueba y lo vuelven a crear con el cuerpo escrito a mano **de una sola sentencia**, porque su heredoc usa `;` y no pueden meter un `BEGIN ... END` sin tocar el `DELIMITER`. Resultado: **cada corrida de la batería dejaba `BALBU_TECH_TEST` en drift**, y por eso un arreglo manual del trigger no aguanta. Los tres ahora lo recrean con el cuerpo **exacto** que declara `modulos/21` (`BEGIN ... END` + `DELIMITER //`), con un comentario que avisa que ese cuerpo tiene que seguir siendo el del módulo. El ítem además estaba mal medido: decía que la **viva y** `TEST` tenían la versión de una sola sentencia; la viva siempre fue la correcta. Verificado: los 3 tests en verde, `MD5(ACTION_STATEMENT)` de `TEST` igual a la viva y al import desde cero (`ffd13a05…`) **después de la batería completa**, `ACTION_ORDER` en 1 (único de su grupo en `VENTAS BEFORE DELETE`: no hay `FOLLOWS` que romper), `DELETE` real sigue cortando con `1644 / 45000`, batería **30/30** |
| `db/verificar-esquema.sh`: el instrumento que faltaba | 20/11 | el diff que se usaba para cerrar P-5, `CEDULA` y `PROVEEDORES` comparaba tablas, índices, `FK` y `CHECK`, pero **nunca cuerpos**: por eso el drift del trigger pudo vivir sin que nada lo delatara. El script compara en 9 secciones (tablas, columnas, índices, `FK` por columna, reglas de `FK`, `CHECK`, triggers con `ACTION_ORDER` + `MD5` del cuerpo, rutinas y vistas), normaliza el nombre de la base dentro de definiciones, y en modo fresco crea una temporal **con el mismo charset/collation que la base de referencia** (si no, MariaDB 11 hereda `utf8mb4_uca1400_ai_ci` y el reporte se llena de falsos positivos). Salida 0/1/2: idénticas, con diferencias, no pudo trabajar. Verificado: detectó por sí solo el trigger, `TEST` vs viva, y la viva contra un import desde cero |
| `CREATE TABLE` con `COLLATE` fijo | 20/11 | las 47 tablas de los módulos cerraban con `) ENGINE = InnoDB;` a secas, así que heredaban el collation **de la base**. Una base creada con el default de MariaDB 11 (`utf8mb4_uca1400_ai_ci`) producía 47 tablas con otro collation que la viva y `TEST` (`utf8mb4_unicode_ci`): el esquema no era reproducible. Ahora las 47 cierran con `DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci`. `LOG_USUARIOS` (módulo `29`) era la única que ni siquiera declaraba `ENGINE`: cerraba con `);` pelado. Verificado: base creada **sin** `COLLATE` (default `utf8mb4_uca1400_ai_ci`), import desde cero **0 avisos / 0 errores**, las **47 tablas** salen `utf8mb4_unicode_ci`, y el esquema queda **idéntico** a `BALBU_TECH_TEST` en las 9 secciones del verificador; reimport sobre base existente **38 avisos, 0 reales** |
| `db/aplicar-grants.sh` idempotente y a prueba de mentira | 20/11 | el script **mentía en dos formas**: (1) `SHOW GRANTS` sin chequear — si fallaba, `GRANTS` quedaba vacío, todos los controles pasaban sin mirar nada y el script imprimía `OK: … verificados`; (2) un `exit 1` dentro del loop dejaba las demás cuentas `balbu_app` sin endurecer. Además **solo andaba dentro del contenedor**: usaba socket fijo, así que desde el host no encontraba el servidor. Ahora: pre-chequeo de conexión, del esquema y de las cuentas (sale 2 si no puede trabajar), `DB_HOST`/`DB_PORT` opcionales para TCP, `DB_APP_USER` respetado (antes `import.sh` lo leía y el script lo ignoraba), `SHOW GRANTS` vacío o fallido es error, y una cuenta mala no saltea las otras. `db/import.sh` ahora imprime el **comando exacto** para reponer los grants (el del contenedor y el del host, listos para copy-paste). Verificado: dos corridas seguidas sobre `TEST` dejan `SHOW GRANTS` **idéntico**; degradando a mano `TEST` (0 grants, `balbu_app` denegado en `CLIENTES` y en `FN_TASA_ITBIS`) el script lo **restaura idéntico a la referencia** (34 líneas) y la app vuelve a andar con `CONTRASENA` todavía denegado; el comando impreso por `import.sh` se ejecutó **tal cual** sobre una base nueva y funcionó; sobre la viva fue **no-op** (34 líneas idénticas antes y después); batería **30/30** (`29 de los 30` tests usan la credencial de la app, así que validan los grants de verdad)  |
| `BALBU_TECH` alineada con el repo | 21/11, aplicada en la viva | `db/migraciones/2026-11-21-alinear-viva-al-repo.sql`: 8 reordenamientos de columnas y 5 diferencias con efecto (`PRODUCTOS.P_COMPRA` con `DEFAULT 0.00`, `LOG_ACCESOS.USUARIO_INTENTADO` sin default, `FK_PRODUCTO_PROVEEDOR` de `CASCADE` a `RESTRICT`, la `FK` de `DETALLES_VENTA` renombrada, las 2 `FK` que le faltaban a `LOG_USUARIOS`) más el `IX_PRODUCTOS_PROVEEDOR` de más. Probada primero en un **clon completo de la viva** (73 objetos, con datos) y recién después aplicada, con respaldo `backups/balbu_tech_antes_alinear_20261121_135208.sql`. Verificado: la viva y un import desde cero quedan **idénticas en las 9 secciones** del verificador (0), los datos **no cambian** (checksum por tabla igual antes y después), es **idempotente** (2 corridas = mismo esquema) y la batería sigue **30/30**. Dos trampas quedan documentadas en el archivo: `MODIFY COLUMN` **borra el `CHECK` de columna** si no se repite (se perdían 3 de 63) y `DROP FOREIGN KEY` **no borra el índice** que usaba la `FK`, así que el nombre de la constraint no cambia si no se suelta el índice antes |

---

## Comandos

```bash
# Con el .env cargado, todo el entorno sale de ahi (DB_ROOT_PASSWORD incluida).
# Los tests de SQL directo ya leen DB_ROOT_PASSWORD: no hace falta pasar claves.

# Bateria completa: build + check-app-sps + los 31 scripts, contra TEST.
# Se niega a correr contra la viva. --dry-run lista sin ejecutar; --only filtra.
bash db/run-all-tests.sh

# Build
./build.sh

# SPs que usa la app (debe dar 139/0, siempre contra TEST)
DB_HOST=127.0.0.1 DB_NAME=BALBU_TECH_TEST bash db/check-app-sps.sh

# Cobertura: que SPs existen y nadie llama (no necesita base de datos)
bash db/cobertura-modulos.sh

# Esquema: ¿la base que corre es la que produce el repo?
# Compara tablas, columnas, índices, FK, CHECK, triggers (cuerpo + ACTION_ORDER),
# rutinas y vistas. Sin BASE_B crea una temporal, importa modulos/ y compara.
set -a; . ./.env; set +a
DB_HOST=127.0.0.1 DB_ADMIN_USER=root DB_ADMIN_PASSWORD="$DB_ROOT_PASSWORD" \
  bash db/verificar-esquema.sh BALBU_TECH
# Dos bases que ya existen (no importa nada, no necesita root):
DB_HOST=127.0.0.1 bash db/verificar-esquema.sh BALBU_TECH BALBU_TECH_TEST

# Menús por rol (sobre TEST)
BALBU_ALLOW_DEV_LOGIN=1 BALBU_PASS='<clave-admin>' DB_NAME=BALBU_TECH_TEST bash db/test-menus-por-rol.sh

# Contrato: UI
DB_NAME=BALBU_TECH_TEST BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER=admin BALBU_PASS=<clave-admin> bash db/test-contrato-borrador.sh

# Contratos: SQL
DB_NAME=BALBU_TECH_TEST bash db/test-contratos-subir.sh
```

---

## Referencias

Todo lo que sigue salió del repo el 08/11/2026 y vive en
`../BalbuTechApp-fuera-del-repo/` (ver su `LEEME.md`):

- `Planes/Realizado.md` — lo hecho, con evidencia.
- `Auditoria/` — hallazgos con detalle (18/10 código + BD; 08/10 solo lo abierto).
- `Flujos/` — requisitos legales del contrato, flujo de producto y de BD.
- `Reglas/Reglas de trabajo.md` — cómo se trabaja.
