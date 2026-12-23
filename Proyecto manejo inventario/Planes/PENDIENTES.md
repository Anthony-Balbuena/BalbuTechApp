# PENDIENTES

> Solo trabajo pendiente, bloqueado o que requiere una decisión. Lo completado y su evidencia se quitaron de este archivo.
> Revisado: 28/12/2026. Confirmá en la base viva o con el responsable los puntos que dependen de datos/decisiones externas.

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
- [ ] Cerrar la revisión nativa del corte T2 (`24c465c`): el revisor encontró que la documentación del resultado de búsqueda dice `ID` mientras el SP/C++ usan `ID_EMPLEADO`; el plan de corrección requiere corregir la documentación, pero el binding de captura fue rechazado y la revisión no quedó aprobada.
- [ ] Cumpleaños reales: decidir una fuente autorizada de fecha de nacimiento y sus requisitos de privacidad antes de crear un campo o pantalla. `EMPLEADOS` no tiene esa fuente; la pantalla implementada muestra aniversarios laborales, no cumpleaños.
- [ ] Resolver los cuatro SP todavía sin destino definido: `SP_CONSULTAR_EMPLEADOS`, `SP_REPORTE_NOMINA_TOTAL`, `SP_CONSULTAR_EMPLEADOS_DE_VACACIONES` y `SP_REPORTE_DIAS_CONSUMIDOS`. Evitar duplicar decisiones entre este inventario y P-6.
  - 23/12/2026: `SP_OBTENER_LOG_USUARIOS` ya lo usa Accesos → Log de usuarios; `SP_CONSULTAR_EMPLEADOS` se conserva para la prueba de permisos; `SP_REPORTE_NOMINA_TOTAL` se conserva hasta decidir la nómina; los de vacaciones quedan por evaluar.
- [ ] Decidir si las tablas de historial/auditoría que hoy no tienen lector deben conservar sus triggers: `AUDITORIA_SISTEMA`, `HISTORIAL_MOVIMIENTOS_PRODUCTO`, `HISTORIAL_ESTADOS_COMPRA`, `LOG_USUARIOS`, `HISTORIAL_ESTADOS_PRODUCTO` y `HISTORIAL_LABORAL_EMPLEADO`. Revisar los lectores existentes sin llamador antes de considerar los datos descartables.
  - 23/12/2026: decisión "Conservar todo por ahora": las tablas y sus triggers se mantienen; `AUDITORIA_SISTEMA` y `LOG_USUARIOS` ya se pueden ver desde Accesos.
- `SP_EXIGIR_PERMISO`, `SP_REGISTRAR_ACCESO`, `SP_MARCAR_GARANTIAS_VENCIDAS` y `PARA_ACTUALIZARDATOS` son infraestructura llamada por otros SP; no tratarlos como código muerto.
- `SP_ACTUALIZAR_BONO` está desconectado intencionalmente: corregir un bono sin historial se considera peor que anularlo y volver a registrarlo. `SP_REGISTRAR_LIQUIDACION` sigue sin pantalla mientras el módulo 16 está parqueado.
- Ya no forman parte de este pendiente los cinco SP de Compras ni `SP_ACTUALIZAR_VACACIONES`: sus pantallas quedaron implementadas.

## 🟡 P2 — Operación y mantenimiento

### 5. Pendientes operativos

- [ ] Encontrar el comando de provisión de usuarios de la máquina del trabajo y compararlo con las cuentas `balbu_app` / `balbu_admin`; `db/crear-usuarios.sh` no existe en este repo.
- [ ] Revisar la exposición aceptada de PII: el sidecar `.borrador` guarda datos en texto plano junto al HTML. Decidir si se mantiene o si se requiere una mitigación.
- [ ] Definir si hace falta listado, renombre o limpieza de `contratos/firmados/`; actualmente RRHH lo administra a mano.
- [ ] P-6: decidir si se cablea o retira lo construido y no cableado. Resolverlo junto con el inventario del ítem 5 para mantener una sola lista de decisiones.

### 6. Pase a producción (crédito, caja y formularios)

- [ ] Merge a `main` en este orden: `feat/credito-cuotas` → `feat/formularios-sin-perder-datos` → `fix/pruebas-rotas` → `fix/avisos-revision` (cada una sale de la anterior).
- [ ] Guía de instalación en la tienda: respaldo, migraciones `db/migraciones/2026-12-16-*` a `2026-12-26-turno-venta-bloqueo` en orden de fecha, después `python3 db/injectar-guardas.py BALBU_TECH --aplicar`, `db/aplicar-grants.sh`, `db/verificar-esquema.sh` y `db/verificar-orden-triggers.sh`; la app nueva se instala al mismo tiempo (varias migraciones cambian firmas de SP). Desde `2026-12-25-caja-abierta-para-vender`, para vender hay que abrir la caja.

### 7. Pruebas

- [ ] `db/test-compra-factura.sh` y `db/test-compras-cierre-atomico.sh` clonan la base y exigen `DB_ROOT_PASSWORD` (crear bases): no corren en el laboratorio con la cuenta admin.
- [ ] `db/test-credito-abonos-concurrencia.sh` necesita un turno abierto por una persona (fixture persistente): no corre si la caja del laboratorio está cerrada.
- [ ] `db/test-credito-cobro-app.sh` necesita `LAB_VENDOR_USER`/`LAB_VENDOR_PASSWORD`; `db/run-all-tests.sh` la deja, junto con las tres anteriores, en la lista de condiciones especiales.

## 🔵 P3 — Bloqueado, fuera de alcance o condicional

- [ ] **NCF / comprobante fiscal DGII:** bloqueado hasta completar en la oficina virtual la autorización y asignación de secuencia. La app no debe inventar números.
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
