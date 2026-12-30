# PENDIENTES

> Solo trabajo pendiente, bloqueado o que requiere una decisión. Lo completado y su evidencia se quitaron de este archivo.
> Revisado: 26/12/2026. Confirmá en la base viva o con el responsable los puntos que dependen de datos/decisiones externas.

## 🔴 P0 — Datos reales y validación

### 1. Cargar los datos legales reales de la empresa en `CONFIGURACION`

- [ ] Cargar en `BALBU_TECH` los valores reales de `RNC`, `CIUDAD`, `DIRECCION_EMPRESA`, `REPRESENTANTE` y `CEDULA_REPRESENTANTE`.
- El mecanismo ya se probó en `BALBU_TECH_TEST`; el código los lee. Faltan los valores reales y verificar el resultado en la base viva.
- No crear una tabla `EMPRESA`: se decidió guardar estos datos en `CONFIGURACION`.

### 2. Contratos: requisitos legales RD y revisión

- [ ] Revisar/agregar nacionalidad, edad, sexo, estado civil, RNL (Registro Nacional del Trabajador), lugar de prestación, provincia y municipio.
- [ ] Obtener y revisar los requisitos en `Flujos/Contrato de trabajo - requisitos legales RD.md` (documento fuera del repo).
- [ ] Obtener revisión legal del texto antes de usar la plantilla con personal real.

### 3. Liquidaciones (módulo 16) — bloqueado

- [ ] Esperar la investigación legal del dueño antes de modificar el módulo. `SALARIO * AÑOS` es solo un placeholder; no implementar esa fórmula como regla real.
- La decisión y el plan de seis fases están anotados en memoria (`rrhh/liquidaciones-decision`, `rrhh/liquidaciones-ley-16-92`).

## 🟠 P1 — Decisiones funcionales pendientes

### 4. Inventario de SP y triggers sin uso aparente

- [ ] Resolver por grupo qué conservar, cablear o retirar. No borrar SP ni triggers solo porque el análisis estático diga que nadie los llama: primero revisar chequeos, tests, documentación y pantallas previstas.
- [x] ~~8 SP exigidos por `db/check-app-sps.sh` sin uso en la app~~ 23/12/2026: retirados 7 (`SP_REPORTE_STOCK_CRITICO`, `SP_KARDEX_PRODUCTO`, `SP_KARDEX_TODOS`, `SP_COMPRAS_ULTIMAS`, `SP_REPORTE_VENTAS`, `SP_BUSCAR_MARCA`, `SP_LISTAR_MARCAS`; migración `2026-12-27-retirar-sp-viejos`). Se conserva `SP_ESTADO_BLOQUEO_LOGIN` (lo verifican las pruebas de seguridad).
- [ ] SP usados solo por tests: `6_SP_CONSULTAR_HISTORIAL_REGISTRO` y `6_SP_LISTAR_AUDITORIA_GENERAL` ya los usa la pantalla Accesos → Auditoria del sistema (23/12/2026). Quedan por decidir, sin apuro: `SP_LIMPIAR_AUDITORIA` (cuánto tiempo guardar la auditoría) y `SP_AUMENTO_POR_CARGO` (aumentos por cargo); por ahora se conservan.
- [x] ~~Conectar `SP_ANIVERSARIOS_MES`, `SP_BUSQUEDA_RAPIDA_EMPLEADOS`, `SP_LISTAR_ROLES` y `SP_BUSCAR_USUARIOS_FILTRADO`; retirar `SP_LISTAR_CLIENTES` y `1_SP_CATEGORIAS_POR_FECHA`~~ 28/12/2026: integraciones en `24c465c` y retiros con migración/rollback en `b1a4cab`; prueba FIFO QA y pruebas RED/GREEN/rollback/reaplicación pasaron. La revisión T3 quedó aprobada; la corrección de revisión T2 sigue pendiente abajo.
- [x] ~~Cerrar la revisión nativa del corte T2 (`24c465c`)~~ 24/12/2026: documentación corregida a `ID_EMPLEADO` (`3ed3087`), revisión aprobada; mergeado en el PR #7 y aplicado en producción con el pase de retiro de SP.
- [ ] Cumpleaños reales: decidir una fuente autorizada de fecha de nacimiento y sus requisitos de privacidad antes de crear un campo o pantalla. `EMPLEADOS` no tiene esa fuente; la pantalla implementada muestra aniversarios laborales, no cumpleaños.
- [ ] Resolver los cuatro SP todavía sin destino definido: `SP_CONSULTAR_EMPLEADOS`, `SP_REPORTE_NOMINA_TOTAL`, `SP_CONSULTAR_EMPLEADOS_DE_VACACIONES` y `SP_REPORTE_DIAS_CONSUMIDOS`. Evitar duplicar decisiones entre este inventario y P-6.
  - 23/12/2026: `SP_OBTENER_LOG_USUARIOS` ya lo usa Accesos → Log de usuarios; `SP_CONSULTAR_EMPLEADOS` se conserva para la prueba de permisos; `SP_REPORTE_NOMINA_TOTAL` se conserva hasta decidir la nómina; los de vacaciones quedan por evaluar.
- [ ] Decidir si las tablas de historial/auditoría que hoy no tienen lector deben conservar sus triggers: `AUDITORIA_SISTEMA`, `HISTORIAL_MOVIMIENTOS_PRODUCTO`, `HISTORIAL_ESTADOS_COMPRA`, `LOG_USUARIOS`, `HISTORIAL_ESTADOS_PRODUCTO` y `HISTORIAL_LABORAL_EMPLEADO`. Revisar los lectores existentes sin llamador antes de considerar los datos descartables.
  - 23/12/2026: decisión "Conservar todo por ahora": las tablas y sus triggers se mantienen; `AUDITORIA_SISTEMA` y `LOG_USUARIOS` ya se pueden ver desde Accesos.
- `SP_EXIGIR_PERMISO`, `SP_REGISTRAR_ACCESO`, `SP_MARCAR_GARANTIAS_VENCIDAS` y `PARA_ACTUALIZARDATOS` son infraestructura llamada por otros SP; no tratarlos como código muerto.
- `SP_ACTUALIZAR_BONO` está desconectado intencionalmente: corregir un bono sin historial se considera peor que anularlo y volver a registrarlo. `SP_REGISTRAR_LIQUIDACION` sigue sin pantalla mientras el módulo 16 está parqueado.
- Ya no forman parte de este pendiente los cinco SP de Compras ni `SP_ACTUALIZAR_VACACIONES`: sus pantallas quedaron implementadas.

### 4b. Facturas de venta — analizar (dueño)

- [ ] Sentarse a analizar cómo deben quedar las facturas de venta. Hoy cada venta tiene su número interno (`ID_VENTA`) pero **no tiene factura**: el sistema no genera ni imprime factura de venta, y `VENTAS.FACTURA` es opcional; se carga a mano con Ventas → «Asignar factura de venta» (número de una factura emitida por fuera, por ejemplo de talonario).
- Decisión del 24/12/2026: dejarlo así hasta tener el módulo de NCF (ver P3). Opciones a evaluar entonces: comprobante interno impreso por venta (no fiscal, basado en `ID_VENTA`) y/o factura fiscal con NCF.

### 4c. Crédito: reglas, tasas, topes y promociones

Hecho (en producción): topes por categoría y tope manual por cliente (PR #16, pase 25/12, `db/archivo/pases/pase-topes-credito.sh`); pantalla Ventas → «Reglas de crédito» con borrador → validar → publicar de la política y su tabla de tasas, solo ADMIN y GERENTE (PR #17 + #21, pase 25/12 20:19, `db/archivo/pases/pase-reglas-credito.sh`).

- [ ] **Dueño:** cargar la tabla de tasas (plazo × % de inicial) desde Reglas de crédito, validar y publicar. Hasta entonces cotizar responde `NO HAY TASA`. Revisar también el plazo máximo (hoy 12 meses) y el aumento por plazo (hoy 0).
- [x] ~~Techo de deuda editable~~ 25/12/2026: el techo por cliente es el límite general de la política, con confirmación antes → después (PR #22, pase `db/archivo/pases/pase-techo-credito.sh`, respaldo `~/pase-techo-credito-*`). Para que un cliente pase de 100000 hay que subir el límite general **y** el tope de su categoría o su tope manual.
- [x] ~~Capacidad de pago editable~~ 26/12/2026: un solo % del ingreso para cuotas (1 a 100, hoy 30) en la política, con confirmación antes → después (PR #23 + #24, pase `db/archivo/pases/pase-capacidad-credito.sh`, respaldo `~/pase-capacidad-credito-*`). Los 6 meses de antigüedad mínima se mantienen.
- [ ] Promociones (fase 2b): pantalla Reglas de crédito → Promociones (crear, editar mientras no se use ni esté activa, tabla de tasas propia opcional y completa, validar, activar con control de solapes, desactivar, acortar, borrar si nunca se usó), rama `feat/promociones-credito`, pase `db/pase-promociones-credito.sh`. Falta PR, merge y pase; después del pase, F5.
- [ ] Idea, sin decidir: «una venta fiada de más de X pide autorización gerencial». Hoy `MONTO_APROBACION` (70000) es un valor guardado que no decide nada; sería una regla nueva.
- [ ] Avisos de revisión de la pantalla de reglas (no bloquean): la prueba `db/test-reglas-credito-app.sh` usa login de desarrollo con el hash del admin (solo laboratorio); «Cambiar valores» confirma el guardado sin mirar la respuesta del procedimiento.
- [ ] Avisos del cliente MariaDB en los pases (`--ssl-verify-server-cert is disabled ... insecure passwordless login`) al pasar la clave por variable de entorno: inofensivos en local; resolverlos en el instalador.
- [ ] `db/archivo/pases/pase-reglas-credito.sh` (ya ejecutado): si una lectura de control falla después del respaldo y antes de cambiar nada, imprime el plan B destructivo. Corregido en `db/archivo/pases/pase-techo-credito.sh` (`CAMBIOS_OK`); aplicar lo mismo a los otros pases antes de reutilizarlos en el instalador.
- [ ] Ensayo independiente (con MariaDB real, en copia descartable) del pase de reglas: el ensayo lo hizo el agente que lo implementó; falta corroborarlo por separado.
- [x] ~~Limpieza de ramas de la cadena y del techo~~ 26/12/2026: borradas (locales y en GitHub) con sus carpetas de `.worktrees/`.
- [ ] Limpieza pendiente: bases de prueba sobrantes del laboratorio (`BALBU_TECH_SMOKE`, `BALBU_TECH_REGLAS_RB`, `BALBU_TECH_TOPES_PRE`, `BALBU_TECH_TOPES_RB`; el borrado está bloqueado por una protección) y 4 carpetas viejas en `~/Desktop/BalbuTechApp-worktrees/` sin revisar.

## 🟡 P2 — Operación y mantenimiento

### 5. Pendientes operativos

- [ ] Encontrar el comando de provisión de usuarios de la máquina del trabajo y compararlo con las cuentas `balbu_app` / `balbu_admin`; `db/crear-usuarios.sh` no existe en este repo.
- [ ] Revisar la exposición aceptada de PII: el sidecar `.borrador` guarda datos en texto plano junto al HTML. Decidir si se mantiene o si se requiere una mitigación.
- [ ] Definir si hace falta listado, renombre o limpieza de `contratos/firmados/`; actualmente RRHH lo administra a mano.
- [ ] P-6: decidir si se cablea o retira lo construido y no cableado. Resolverlo junto con el inventario del ítem 5 para mantener una sola lista de decisiones.
- [x] ~~Limpiar el servidor real~~ 25/12/2026: de las bases viejas solo existía `BALBU_TECH_TEST` (se conserva: es la base de pruebas local que usan F5 "Linux, TEST" y `db/test-*.sh`). Se revocaron 106 permisos sueltos de `balbu_app` y `balbu_admin` sobre `BALBU_TECH_CONSOLIDACION`, `BALBU_TECH_CONSOLIDACION_PRE` y `scratch_grants`, que ya no existían.
- [x] ~~Alinear `modulos/` con producción~~ 25/12/2026: PR #12 (orden de columnas de `PAGOS`/`PAGOS_COMPRA`), PR #13 (`SP_ACTUALIZAR_CONFIGURACION_EMPRESA` en `modulos/33`; migración `2026-12-29-alinear-compras-checks` que recrea `22_SP_AGREGAR_DETALLE_COMPRA` y renombra los CHECK a `CK_POLITICA_INCREMENTO_*`), aplicada con `db/archivo/pases/pase-alinear-compras.sh` (respaldo `~/pase-alinear-compras-*`). En los pases, `verificar-esquema` sale con 1044 porque `balbu_admin` no puede crear su base temporal: es informativo.
- [ ] Sembrar el permiso `GESTIONAR_CONFIGURACION` en `modulos/36` para instalaciones desde cero (producción ya lo tiene; sin él, `mapear-permisos` no mapea `SP_ACTUALIZAR_CONFIGURACION_EMPRESA`). Aviso R3-001: ese SP recibe `VARCHAR(100)`, así que un texto más largo se corta antes de su validación de largo; hoy nadie lo llama.
- [ ] Mejoras de los scripts de pase (avisos de revisión, no bloquean): detectar una base migrada a medias por algo más que las marcas, validar el archivo de grants antes del plan B y validar `DB_APP_USER` antes de usarlo en SQL.
- [ ] Venta de prueba del 24/12/2026 (prueba de humo tras el pase) quedó en la base real, con su turno 1 ya cerrado. Decidir si se anula o devuelve desde la app.
- [ ] Rama local `fix/secure-salary-vacation-validation`: su contenido ya está en `main` (o superado); queda abierta en `~/orca/workspaces/BalbuTechApp/mizuchi`. Borrarla al cerrar esa carpeta.

### 6. Pase a producción (crédito, caja y formularios)

- [x] ~~Merge a `main` y pase~~ 24/12/2026: PRs #2–#9 mergeados. Pase grande con `db/archivo/pases/pase-produccion.sh` (guía `db/archivo/pases/PASE-PRODUCCION.md`; migraciones en orden de autoría, no por nombre) y pase de retiro de SP con `db/archivo/pases/pase-retiro-sp.sh` (guía `db/archivo/pases/PASE-RETIRO-SP.md`), ambos sin errores. Respaldos en `~/pase-produccion-*` y `~/pase-retiro-sp-*`. Para vender hay que abrir la caja.
- [x] ~~Tras el PR #8 (Asignar factura de venta): re-aplicar grants~~ 24/12/2026: hecho por el dueño con `db/aplicar-grants.sh` por `sudo`.
- [x] ~~Pases de crédito~~ 25/12/2026: topes (`db/archivo/pases/pase-topes-credito.sh`, respaldo `~/pase-topes-credito-*`) y reglas de crédito (`db/archivo/pases/pase-reglas-credito.sh`, respaldo `~/pase-reglas-credito-*`), ambos sin errores; el paso informativo `verificar-esquema` sale con 1044 como siempre.

### 7. Pruebas

- [ ] `db/test-compra-factura.sh` y `db/test-compras-cierre-atomico.sh` clonan la base y exigen `DB_ROOT_PASSWORD` (crear bases): no corren en el laboratorio con la cuenta admin.
- [ ] `db/test-credito-abonos-concurrencia.sh` necesita un turno abierto por una persona (fixture persistente): no corre si la caja del laboratorio está cerrada.
- [ ] `db/test-credito-cobro-app.sh` necesita `LAB_VENDOR_USER`/`LAB_VENDOR_PASSWORD`; `db/run-all-tests.sh` la deja, junto con las tres anteriores, en la lista de condiciones especiales.
- [x] ~~`db/test-menus-por-rol.sh` con 2 fallas en Empleados~~ 25/12/2026 (PR #11): el menú cambió a propósito («Aniversarios laborales del mes», `EMPLEADOS_VER`); la prueba ahora espera 4 opciones y pasa completa.

## 🗺️ Hoja de ruta: software con instalador

Decisión del dueño (25/12/2026): "Primero acabo de armar y probar todo aquí y luego en Qt y de ahí preparamos el instalador". Clientes en **Windows**.

1. Terminar y probar la app de consola (este repo).
2. Versión con interfaz gráfica en Qt (ver `Proyecto manejo inventario/Cambio para Qt.md`).
3. Instalador para Windows, con dos caminos separados:
   - **Instalación nueva:** crear la base desde `modulos/`, las cuentas `balbu_app`/`balbu_admin` con grants mínimos (falta `db/crear-usuarios.sh`, ver P2-5), datos iniciales (admin, permisos, `GESTIONAR_CONFIGURACION`, datos de la empresa) y la conexión de la app sin un `.env` con contraseñas a la vista.
   - **Actualización:** lo que hacen hoy `db/archivo/pases/pase-produccion.sh`, `db/archivo/pases/pase-retiro-sp.sh` y `db/archivo/pases/pase-alinear-compras.sh` (respaldo, migraciones en orden de autoría, guardas, grants, verificación, plan B), ejecutado por el instalador y no a mano.
- [ ] **Topología de la base a planificar con cuidado:** el dueño quiere poder ofrecer base en la misma PC, un servidor en la tienda para varias PCs y quizás en la nube. Cada opción cambia instalación de MariaDB, red, cuentas (`balbu_app@'%'` vs `@'localhost'`), respaldos y seguridad.

## 🔵 P3 — Bloqueado, fuera de alcance o condicional

- [ ] **NCF / comprobante fiscal DGII:** bloqueado hasta completar en la oficina virtual la autorización y asignación de secuencia, y hasta agregar el módulo de NCF al proyecto. La app no debe inventar números. Ver 4b (facturas de venta).
- [ ] **API para la web:** implementar `GET /api/reporte` usando el mismo SP y conectar `fetch` en `index.html`; hoy la web es estática y usa datos simulados.
- [ ] **Lector biométrico:** bloqueado por falta de equipo y decisión entre opciones A/B. El punto de integración existente es `marcarAsistenciaAuto()`, que toma `sesionActual.idEmpleado`.
- [ ] **Permisos por cargo:** decidir si se necesita separar reclutamiento (12) de contrataciones (13/14/15); hoy es una convención del flujo y está fuera de alcance.
- [ ] **Cierre atómico de venta en un SP:** hacerlo solo si aparece un segundo cliente (además de la app Qt).
- [ ] **Rama `backup-casa-20-10`:** verificado el 23/12/2026 que está contenida en `main` (sin trabajo propio). Falta tu autorización para borrarla (local; no existe en GitHub).

---

## Referencias externas

El detalle histórico y los documentos que salieron del repo el 08/11/2026 están en `../BalbuTechApp-fuera-del-repo/` (ver `LEEME.md`):

- `Planes/Realizado.md` — evidencia del trabajo terminado.
- `Auditoria/` — hallazgos con detalle.
- `Flujos/` — requisitos legales del contrato y flujos de producto/base de datos.
- `Reglas/Reglas de trabajo.md` — reglas de trabajo.
