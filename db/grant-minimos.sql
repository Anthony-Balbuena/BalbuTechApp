-- ================================================================
-- BALBU_TECH - PRIVILEGIOS MINIMOS PARA LA APP (balbu_app)
-- ================================================================
-- (03/11/2026) La app tenia SELECT/INSERT/UPDATE/DELETE sobre todas las
-- tablas. Eso dejaba sin efecto cualquier control de permisos: con la
-- credencial del .env, cualquier cliente SQL podia cambiar un rol, leer
-- sueldos o borrar movimientos sin pasar por el menu ni por FN_TIENE_PERMISO.
--
-- Este archivo se ejecuta con root sobre UN esquema; el nombre llega como
-- __DB__ y lo sustituye db/aplicar-grants.sh.
--
-- (05/11/2026) El usuario de conexion llega como __HOST__ y lo sustituye el
-- mismo script, que recorre TODAS las cuentas 'balbu_app' del servidor. Antes
-- estaba fijo en '%': en una maquina fuera del contenedor la app entra como
-- 'balbu_app'@'localhost' y esa cuenta conservaba SELECT/INSERT/UPDATE/DELETE
-- sobre todo el esquema, o sea que el recorte no tenia efecto.
--
-- Matriz derivada del codigo (grep de sentencias directas en *.cpp):
--   - 16 tablas se leen directo; el resto pasa por SPs DEFINER (no necesitan
--     privilegios de tabla).
--   - Solo se escriben directo: CONTRATOS.RUTA_DOCUMENTO (subir contrato) y
--     USUARIOS.CONTRASENA (rehash PBKDF2 al iniciar sesion).
--   - Funciones que la app llama directo: FN_TASA_ITBIS, FN_TIENE_PERMISO.
--
-- (06/12/2026) EXECUTE ya no es sobre todo el esquema: con `__DB__`.* la app
-- podia llamar directo rutinas internas (SP_EXIGIR_PERMISO, SP_MOVER_STOCK,
-- FN_USUARIO_SESION, SP_REPORTE_NOMINA_TOTAL, ...). Ahora se otorga EXECUTE
-- solo sobre las rutinas que el C++ llama directo; las internas las ejecutan
-- esas rutinas como DEFINER y no necesitan grant para la app.
--   - La lista sale de `bash db/check-app-sps.sh --inventario` (CALL y FN_ en
--     literales del C++). db/test-grants-minimos.sh falla si esta lista y el
--     inventario se separan: al agregar o quitar un CALL en el C++ hay que
--     regenerar el bloque de abajo.
--   - Los EXECUTE por rutina NO los borra `REVOKE ... ON __DB__.*` (viven en
--     mysql.procs_priv). Los revoca db/aplicar-grants.sh antes de correr este
--     archivo, rutina por rutina, leyendo procs_priv.
--   - DROP PROCEDURE/FUNCTION borra el EXECUTE de esa rutina. db/import.sh,
--     db/injectar-guardas.py y las migraciones que recargan rutinas hacen DROP
--     + CREATE, asi que despues de cualquiera de ellos hay que volver a correr
--     db/aplicar-grants.sh (y `--verificar` lo confirma).
--   - Si una rutina de la lista no existe en el esquema, el GRANT da 1305 y
--     aplicar-grants.sh falla: la app llamaria una rutina que no esta.
-- ================================================================

REVOKE ALL PRIVILEGES ON `__DB__`.* FROM 'balbu_app'@'__HOST__';

-- (03/11/2026) El REVOKE de arriba NO limpia los grants por columna: quedan
-- pegados entre corridas y la app conservaba SELECT(CONTRASENA). Hay que
-- revocarlos a nivel de tabla antes de volver a otorgar.
REVOKE ALL PRIVILEGES ON `__DB__`.USUARIOS  FROM 'balbu_app'@'__HOST__';
REVOKE ALL PRIVILEGES ON `__DB__`.EMPLEADOS FROM 'balbu_app'@'__HOST__';
REVOKE ALL PRIVILEGES ON `__DB__`.CONTRATOS FROM 'balbu_app'@'__HOST__';

-- Solo EXECUTE, y solo sobre lo que la app llama directo: las rutinas son
-- DEFINER, corren con los privilegios del dueno y no necesitan DML para la app.
-- Inventario C++: 161 procedimientos y 2 funciones.
GRANT EXECUTE ON FUNCTION `__DB__`.`FN_TASA_ITBIS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON FUNCTION `__DB__`.`FN_TIENE_PERMISO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`11_SP_ASISTENCIA_HOY` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`11_SP_BLOQUEAR_EDICION_ANTIGUA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`11_SP_JUSTIFICAR_ASISTENCIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`11_SP_REPORTE_ASISTENCIA_INDIVIDUAL` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`11_SP_RESUMEN_ASISTENCIA_MES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`19_SP_INICIAR_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`20_SP_REGISTRAR_AJUSTE_INVENTARIO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`21_SP_INICIAR_VENTA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`22_SP_AGREGAR_DETALLE_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`24_SP_REGISTRAR_PAGO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_AUTORIZAR_CREDITO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_COTIZAR_FINANCIAMIENTO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_DETALLE_COTIZACION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_CONDICIONES_PREVIAS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_EVALUAR_TASA_CANDIDATA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_COTIZAR_CANCELACION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_GUARDAR_PERFIL_CREDITO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_MONTO_MAXIMO_FIAR` TO 'balbu_app'@'__HOST__';
-- (T2 topes-credito, S5) Fijar o quitar el tope manual (opcion de Ventas, CREDITO_POLITICAS).
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_FIJAR_TOPE_CREDITO_CLIENTE` TO 'balbu_app'@'__HOST__';
-- (T2 reglas-credito, S6) Politica y tasas desde Ventas -> Reglas de credito (CREDITO_POLITICAS).
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_LEER_POLITICA_VIGENTE` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_LEER_BORRADOR_POLITICA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_CREAR_BORRADOR_POLITICA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_DESCARTAR_BORRADOR_POLITICA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_EDITAR_BORRADOR_POLITICA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_AGREGAR_TASA_BORRADOR` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_CAMBIAR_TASA_BORRADOR` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_BORRAR_TASA_BORRADOR` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_VALIDAR_BORRADOR_POLITICA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_PUBLICAR_BORRADOR_POLITICA` TO 'balbu_app'@'__HOST__';
-- (T2 promociones-credito, S1-S4, S6) Promociones desde Ventas -> Reglas de credito -> Promociones (CREDITO_POLITICAS).
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_LISTAR_PROMOCIONES` TO 'balbu_app'@'__HOST__';
-- (promociones-venta T3) El vendedor lista sus promos elegibles desde el carrito de contado.
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_LISTAR_PROMOS_VENTA_PRODUCTO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_LISTAR_PROMOS_FIADO_PRODUCTO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_LEER_PROMOCION` TO 'balbu_app'@'__HOST__';
-- (promociones-venta T2) La pantalla crea y edita solo con V3 (tipo y valor de descuento); las
-- versiones anteriores quedan en la base para otros llamadores, sin EXECUTE para la app.
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_CREAR_PROMOCION_V3` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_EDITAR_PROMOCION_V3` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_LISTAR_MARCAS_PROMOCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_AGREGAR_TASA_PROMOCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_CAMBIAR_TASA_PROMOCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_BORRAR_TASA_PROMOCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_VALIDAR_PROMOCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_ACTIVAR_PROMOCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_DESACTIVAR_PROMOCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_ACORTAR_PROMOCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_BORRAR_PROMOCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_OBTENER_PERFIL_CREDITO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_REGISTRAR_ABONO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_REVERSAR_ABONO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`6_SP_CONSULTAR_HISTORIAL_REGISTRO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`6_SP_LISTAR_AUDITORIA_GENERAL` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_CREAR_FINANCIAMIENTO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_COTIZAR_CANCELACION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_REGISTRAR_ABONO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_REVERSAR_ABONO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_GUARDAR_PERFIL_CREDITO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_OBTENER_PERFIL_CREDITO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`45_SP_MONTO_MAXIMO_FIAR` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`25_SP_PROCESAR_DEVOLUCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`26_SP_RECHAZAR_DEVOLUCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`27_SP_REGISTRAR_RECLAMO_GARANTIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`PARA_ACTIVARODESACTIVAR_PROC` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`PARA_ACTUALIZARDATOS_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`PARA_ACTUALIZAR_USUARIOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`PARA_ACT_DESAC_USUARIOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`PARA_INSERTAR_PRODUCTO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`PARA_INSERTAR_USUARIOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ABRIR_TURNO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ACTUALIZAR_CATEGORIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ACTUALIZAR_CLIENTES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ACTUALIZAR_EMPLEADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ACTUALIZAR_MARCA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ACTUALIZAR_METODO_PAGO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ACTUALIZAR_PRODUCTOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ACTUALIZAR_PROVEEDOR` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ACTUALIZAR_ROL` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ACTUALIZAR_USUARIO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ACTUALIZAR_VACACIONES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_AGREGAR_DETALLE_VENTA` TO 'balbu_app'@'__HOST__';
-- (promociones-venta T3) El cierre de contado invoca esta rutina solo cuando el vendedor eligio una promo.
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_AGREGAR_DETALLE_VENTA_PROMO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ANIVERSARIOS_MES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ANULAR_BONO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ANULAR_PAGO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ANULAR_PAGO_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ASIGNAR_FACTURA_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ASIGNAR_FACTURA_VENTA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ASIGNAR_PERMISO_A_ROL` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ASIGNAR_TECNICO_RECLAMO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_BUSCAR_CATEGORIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_BUSCAR_METODOS_PAGO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_BUSCAR_ROLES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_BUSCAR_USUARIOS_FILTRADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_BUSQUEDA_RAPIDA_EMPLEADOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CAMBIAR_CLAVE_USUARIO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CANCELAR_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CANCELAR_VENTA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CERRAR_SESION_SERVIDOR` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CERRAR_TURNO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_RESUMEN_VENTAS_DIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_COMPRAS_PENDIENTES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_COMPRAS_PENDIENTES_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_COMPRAS_ULTIMAS_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_COMPRA_ENCABEZADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_COMPRA_LINEAS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONSULTAR_ASIGNACIONES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONSULTAR_AUDITORIA_PERMISOS_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONSULTAR_GARANTIAS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONSULTAR_INVENTARIO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONSULTAR_INVENTARIO_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONSULTAR_PRODUCTOS_FILTRADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONSULTAR_PRODUCTOS_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONSULTAR_RECLAMOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_AUDITORIA_PERMISOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_BONOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_COMPRAS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_COMPRAS_PENDIENTES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_DETALLES_VENDIDOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_HISTORIAL_VENTA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_INVENTARIO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_MOVIMIENTOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_PAGOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_PRODUCTOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_PRODUCTOS_FILTRADOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_REPORTE_VENTAS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_STOCK_CRITICO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_VENTAS_PENDIENTES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTAR_VENTAS_ULTIMAS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTRATOS_PENDIENTES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_CONTRATOS_POR_CEDULA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_DESPEDIR_EMPLEADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_DETALLES_VENDIDOS_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_ESTADO_TURNO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_FINALIZAR_CONTRATO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_FINALIZAR_RECLAMO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_GANANCIAS_LINEAS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_GANANCIAS_MENSUAL` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_GENERAR_RECIBO_EMPLEADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_GESTIONAR_PERMISO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_GESTIONAR_VACACION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_HISTORIAL_PERMISOS_EMPLEADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_HISTORIAL_VACACIONES_EMPLEADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_HISTORIAL_VENTA_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_INSERTAR_CATEGORIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_INSERTAR_CLIENTES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_INSERTAR_EMPLEADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_INSERTAR_MARCA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_INSERTAR_METODO_PAGO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_INSERTAR_PRODUCTO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_INSERTAR_PROVEEDOR` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_INSERTAR_ROL` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_INSERTAR_USUARIO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_KARDEX_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LIMPIAR_LOGS_ANTIGUOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LINEAS_VENTA_CON_GARANTIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LISTAR_BONOS_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LISTAR_BONOS_PENDIENTES_EMPLEADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LISTAR_CATEGORIAS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LISTAR_METODOS_PAGO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LISTAR_PERMISOS_PENDIENTES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LISTAR_PERMISOS_POR_ROL` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LISTAR_PROVEEDORES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LISTAR_ROLES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LISTAR_VACACIONES_PENDIENTES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LOGIN_AUTENTICAR` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_LOGIN_PARAMETROS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_MARCAR_PRODUCTO_EXENTO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_MODIFICAR_LINEA_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_OBTENER_LOG_USUARIOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_PAGAR_BONO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_PAGAR_NOMINA_EMPLEADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_PAGOS_POR_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_PAGOS_POR_VENTA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_PAGOS_ULTIMOS_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_PROCESAR_DEVOLUCION_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_PRODUCTO_HISTORIAL_PRECIOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_PRODUCTO_SUPLIDORES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_PROVEEDOR_ACTIVO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_QUITAR_DETALLE_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_QUITAR_PERMISO_A_ROL` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REACTIVAR_EMPLEADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REGISTRAR_ASISTENCIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REGISTRAR_AVANCE_REPARACION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REGISTRAR_BONO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REGISTRAR_DEVOLUCION` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REGISTRAR_DEVOLUCION_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REGISTRAR_GARANTIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REGISTRAR_NOTA_CREDITO_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REGISTRAR_PAGO_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REPORTAR_ACCESOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REPORTE_PERIODO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REPORTE_PERIODO_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REPORTE_PERIODO_GANANCIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REPORTE_PRECIOS_COMPRA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REPORTE_STOCK_CRITICO_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_REPORTE_VENTAS_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_SOLICITAR_PERMISO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_SOLICITAR_VACACIONES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_SUBIR_CONTRATO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_TECNICOS_DISPONIBLES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_TOGGLE_ESTADO_CATEGORIA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_TOGGLE_ESTADO_CLIENTES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_TOGGLE_ESTADO_MARCA` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_TOGGLE_ESTADO_METODO_PAGO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_TOGGLE_ESTADO_PRODUCTOS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_TOGGLE_ESTADO_PROVEEDOR` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_TOGGLE_ESTADO_ROL` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_TOGGLE_ESTADO_USUARIO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_VENTAS_BORRADOR_VIEJO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_VENTAS_GARANTIZABLES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_VENTAS_PENDIENTES` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_VENTAS_PENDIENTES_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_VENTAS_ULTIMAS` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_VENTAS_ULTIMAS_PAGINADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_VENTA_ENCABEZADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_VENTA_ESTADO` TO 'balbu_app'@'__HOST__';
GRANT EXECUTE ON PROCEDURE `__DB__`.`SP_VENTA_LINEAS` TO 'balbu_app'@'__HOST__';

-- Lecturas directas, tabla completa.
GRANT SELECT ON `__DB__`.TURNO_CAJA      TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.CLIENTES        TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.COMPRAS         TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.CONFIGURACION   TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.CATEGORIAS      TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.MARCAS          TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.METODOS_PAGO    TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.PROVEEDORES     TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.ROLES           TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.PERMISOS        TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.ROL_PERMISO     TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.VENTAS          TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.DETALLES_VENTA  TO 'balbu_app'@'__HOST__';

-- Credito (cobro y cartera leen estas tablas y la vista directo). La vista es
-- SQL SECURITY DEFINER: basta SELECT sobre la vista, no sobre sus tablas base.
GRANT SELECT ON `__DB__`.FINANCIAMIENTOS TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.CUOTAS          TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.PAGOS           TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.APLICACIONES_PAGO TO 'balbu_app'@'__HOST__';
GRANT SELECT ON `__DB__`.VW_CUOTA_SALDO  TO 'balbu_app'@'__HOST__';

-- EMPLEADOS: solo las columnas que el codigo lee. Queda fuera SALARIO,
-- asi la lista de sueldos no se puede volcar con un SELECT directo.
GRANT SELECT (ID_EMPLEADO, NOMBRE, CEDULA, CARGO, ESTADO)
  ON `__DB__`.EMPLEADOS TO 'balbu_app'@'__HOST__';

-- USUARIOS: (03/11/2026) la app ya no verifica la clave: lo hace
-- SP_LOGIN_AUTENTICAR. Por eso no lleva CONTRASENA ni CLAVE_SERVIDOR: un
-- volcado con la clave del .env no expone material para atacar offline.
GRANT SELECT (ID_USUARIO, ID_EMPLEADO, ID_ROL, USUARIO, ESTADO)
  ON `__DB__`.USUARIOS TO 'balbu_app'@'__HOST__';

-- CONTRATOS: (21/11/2026) el flujo de contratos pendientes ya no lee SALARIO
-- directo; lo lee SP_CONTRATOS_PENDIENTES. La app solo necesita las columnas
-- de sus SELECT/UPDATE directos en contrato.cpp: ID_CONTRATO, CEDULA, ESTADO
-- y FECHA_INICIO.
GRANT SELECT (ID_CONTRATO, CEDULA, ESTADO, FECHA_INICIO)
  ON `__DB__`.CONTRATOS TO 'balbu_app'@'__HOST__';

-- Escrituras directas, acotadas a la columna que la app realmente toca.
GRANT UPDATE (RUTA_DOCUMENTO) ON `__DB__`.CONTRATOS TO 'balbu_app'@'__HOST__';
-- (03/11/2026) Ya no hay UPDATE sobre USUARIOS: el rehash y la migracion al
-- formato del servidor los hace SP_LOGIN_AUTENTICAR como DEFINER.

FLUSH PRIVILEGES;
