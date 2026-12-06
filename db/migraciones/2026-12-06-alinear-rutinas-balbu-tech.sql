-- ============================================================
-- 2026-12-06 - Alinear rutinas de BALBU_TECH con el repo y BALBU_TECH_TEST
-- ============================================================
-- BALBU_TECH se quedo atras respecto al repo (y a BALBU_TECH_TEST, que ya
-- coincide con el repo). Este archivo recarga 8 procedimientos:
--
--   * Faltaban en BALBU_TECH (2):
--       19: SP_PAGOS_POR_COMPRA
--        8: SP_CONTRATOS_PENDIENTES
--   * Version vieja en BALBU_TECH (6):
--        8: SP_CONSULTAR_EMPLEADOS  (la vieja todavia devolvia SALARIO; la del
--           repo ya no lo expone en el listado de empleados)
--       12: SP_HISTORIAL_VACACIONES_EMPLEADO, SP_ACTUALIZAR_VACACIONES
--           (la del repo trae sus propias llamadas a SP_EXIGIR_PERMISO)
--       21: SP_AGREGAR_DETALLE_VENTA
--       39: SP_COMPRA_ENCABEZADO, SP_COMPRA_LINEAS
--
-- Cada bloque es copia fiel del bloque del modulo (DROP ... IF EXISTS +
-- CREATE), asi que es idempotente: se puede correr varias veces. NO toca datos
-- ni tablas (no hay ALTER TABLE; los INSERT/UPDATE que aparecen viven dentro
-- de los cuerpos de los procedimientos y no se ejecutan al cargar). Sin DEFINER.
--
-- Este archivo NO lo ejecuta db/import.sh (solo globbea modulos/*.sql).
-- Se aplica a mano sobre una base que ya existe, y DESPUES hay que volver a
-- inyectar las guardas de permiso (el CREATE deja las rutinas sin la guarda
-- inyectada SP_EXIGIR_PERMISO('<nombre>')):
--
--   mariadb -h 127.0.0.1 -u balbu_admin -p --database=BALBU_TECH \
--     --default-character-set=utf8mb4 \
--     < db/migraciones/2026-12-06-alinear-rutinas-balbu-tech.sql
--   python3 db/injectar-guardas.py BALBU_TECH --aplicar
-- ============================================================

-- ---- SP_PAGOS_POR_COMPRA (19- COMPRAS.sql, lineas 1382-1390) ----
DELIMITER //
DROP PROCEDURE IF EXISTS SP_PAGOS_POR_COMPRA //
CREATE PROCEDURE SP_PAGOS_POR_COMPRA(IN P_ID_COMPRA INT)
BEGIN
    SELECT ID_PAGO_COMPRA, TIPO, NOMBRE_METODO, MONTO, OBSERVACION, FECHA
      FROM VISTA_RESUMEN_PAGOS_COMPRA WHERE ID_COMPRA = P_ID_COMPRA
      ORDER BY ID_PAGO_COMPRA;
END //
DELIMITER ;

-- ---- SP_CONTRATOS_PENDIENTES (8- EMPLEADOS.sql, lineas 1026-1037) ----
DELIMITER //
DROP PROCEDURE IF EXISTS SP_CONTRATOS_PENDIENTES;
CREATE PROCEDURE SP_CONTRATOS_PENDIENTES()
proc_label: BEGIN
    SELECT ID_CONTRATO, NOMBRE, CEDULA, CARGO, TELEFONO, EMAIL,
           FECHA_INGRESO, SALARIO
      FROM CONTRATOS
     WHERE ID_EMPLEADO IS NULL
       AND ESTADO = 'ACTIVO'
     ORDER BY ID_CONTRATO;
END //
DELIMITER ;

-- ---- SP_CONSULTAR_EMPLEADOS (8- EMPLEADOS.sql, lineas 352-394) ----
DELIMITER //
/*
SP_CONSULTAR_EMPLEADOS
Busqueda de empleados por ID o por nombre.
Si llega el ID prioriza ese; si no, busca por nombre con coincidencia
parcial; si ambos vienen vacios trae la lista completa.
(22/11/2026) NO devuelve SALARIO: es dato sensible y este SP es una busqueda
general, abierta a EMPLEADOS_VER (que tambien tiene SUBGERENTE). El SP es
DEFINER, asi que saltea el grant de columna de la app: la unica forma de no
filtrar el sueldo por aca es no seleccionarlo. El sueldo sale por los SP de
nomina (GESTIONAR_NOMINA) y por los de sueldo (GESTIONAR_SUELDOS).
*/
DROP PROCEDURE IF EXISTS  SP_CONSULTAR_EMPLEADOS ;
CREATE PROCEDURE SP_CONSULTAR_EMPLEADOS(
    IN P_ID_EMPLEADO   INT,
    IN P_FILTRO_NOMBRE VARCHAR(100)
)
BEGIN
    -- La lógica funciona así:
    -- 1. Si mandas el ID, prioriza la búsqueda por ese ID.
    -- 2. Si el ID es NULL, busca por nombre (coincidencia parcial).
    -- 3. Si ambos son NULL, trae la lista completa.

    SELECT 
        ID_EMPLEADO,
        CEDULA,
        NOMBRE,
        CARGO,
        TELEFONO,
        EMAIL,
        FECHA_INGRESO,
        FECHA_DESPIDO,
        ESTADO
    FROM EMPLEADOS
    WHERE 
        (P_ID_EMPLEADO IS NULL OR ID_EMPLEADO = P_ID_EMPLEADO)
        AND 
        (P_FILTRO_NOMBRE IS NULL OR TRIM(P_FILTRO_NOMBRE) = '' OR NOMBRE LIKE CONCAT('%', P_FILTRO_NOMBRE, '%'))
    ORDER BY ID_EMPLEADO DESC;

END //

DELIMITER ;

-- ---- SP_HISTORIAL_VACACIONES_EMPLEADO (12- VACACIONES_EMPLEADOS.sql, lineas 197-211) ----
DELIMITER //
DROP PROCEDURE IF EXISTS SP_HISTORIAL_VACACIONES_EMPLEADO //
CREATE PROCEDURE SP_HISTORIAL_VACACIONES_EMPLEADO(IN P_ID_EMPLEADO INT)
BEGIN
    SELECT
        ID_VACACION,
        FECHA_INICIO,
        FECHA_FIN,
        ESTADO,
        FECHA_REGISTRO
    FROM VACACIONES_EMPLEADOS
    WHERE ID_EMPLEADO = P_ID_EMPLEADO
    ORDER BY FECHA_INICIO DESC, ID_VACACION DESC;
END //
DELIMITER ;

-- ---- SP_ACTUALIZAR_VACACIONES (12- VACACIONES_EMPLEADOS.sql, lineas 222-337) ----
    DELIMITER //
    DROP PROCEDURE IF EXISTS SP_ACTUALIZAR_VACACIONES ;
    CREATE PROCEDURE SP_ACTUALIZAR_VACACIONES(
        IN P_ID_VACACION INT,
        IN P_NUEVA_INICIO DATE,
        IN P_NUEVA_FIN    DATE
    )
    proc_label: BEGIN
        DECLARE v_id_empleado INT;
        DECLARE v_estado VARCHAR(20);
        DECLARE v_inicio DATE;
        DECLARE v_fin DATE;
        DECLARE v_usuario VARCHAR(50);
        DECLARE v_empleado_sesion INT;
        DECLARE v_gestiona BOOLEAN DEFAULT FALSE;

        -- Keep the management permission; self-service uses the existing
        -- request permission and must also prove ownership server-side.
        SET v_usuario = (SELECT USUARIO FROM USUARIOS WHERE ID_USUARIO = FN_USUARIO_SESION());
        SET v_empleado_sesion = (SELECT ID_EMPLEADO FROM USUARIOS WHERE ID_USUARIO = FN_USUARIO_SESION());
        SET v_gestiona = SUBSTRING_INDEX(USER(), '@', 1) IN ('root', 'balbu_admin')
            OR IFNULL(FN_TIENE_PERMISO(v_usuario, 'GESTIONAR_VACACIONES_EMPLEADO'), 0) = 1;
        IF v_gestiona THEN
            CALL SP_EXIGIR_PERMISO('SP_ACTUALIZAR_VACACIONES');
        ELSE
            CALL SP_EXIGIR_PERMISO('SP_SOLICITAR_VACACIONES');
            IF v_usuario IS NULL THEN
                SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: SESION INVALIDA O VENCIDA.';
            END IF;
            IF IFNULL(FN_TIENE_PERMISO(v_usuario, 'SOLICITAR_PERMISO'), 0) = 0 THEN
                SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: SIN PERMISO PARA ESTA OPERACION.';
            END IF;
        END IF;

        -- 1. VALIDAR EXISTENCIA (y traer la fila: el resto del SP trabaja
        --    sobre las fechas efectivas, no vuelve a consultarla).
        SELECT ID_EMPLEADO, ESTADO, FECHA_INICIO, FECHA_FIN
        INTO v_id_empleado, v_estado, v_inicio, v_fin
        FROM VACACIONES_EMPLEADOS
        WHERE ID_VACACION = P_ID_VACACION;

        IF v_id_empleado IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: REGISTRO DE VACACIONES NO ENCONTRADO.';
            LEAVE proc_label;
        END IF;

        IF NOT v_gestiona AND IFNULL(v_empleado_sesion, -1) <> v_id_empleado THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESA SOLICITUD NO ES TUYA.';
        END IF;

        -- 2. SOLO SE EDITAN SOLICITUDES PENDIENTES
        IF v_estado <> 'PENDIENTE' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: SOLO SE PUEDEN MODIFICAR VACACIONES PENDIENTES.';
            LEAVE proc_label;
        END IF;

        -- 3. VALIDAR QUE NO SE PUEDA MODIFICAR ALGO QUE YA PASÓ
        IF v_fin < CURDATE() THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO SE PUEDEN MODIFICAR VACACIONES QUE YA TERMINARON.';
            LEAVE proc_label;
        END IF;

        -- 4. FECHAS EFECTIVAS: lo que llega en NULL se queda como estaba.
        IF P_NUEVA_INICIO IS NOT NULL THEN
            SET v_inicio = P_NUEVA_INICIO;
        END IF;
        IF P_NUEVA_FIN IS NOT NULL THEN
            SET v_fin = P_NUEVA_FIN;
        END IF;

        -- 5. (21/11/2026) LA SOLICITUD NO PUEDE QUEDAR ARRANCANDO EN EL PASADO.
        --    Mismo criterio que el alta (SP_SOLICITAR_VACACIONES).
        IF v_inicio < CURDATE() THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA FECHA DE INICIO NO PUEDE SER ANTERIOR A HOY.';
            LEAVE proc_label;
        END IF;

        -- 6. VALIDACIÓN DE LÓGICA con las fechas EFECTIVAS (10/10/2026):
        -- cubre los 3 casos (solo inicio, solo fin, ambas); antes solo
        -- validaba si venían ambas y el resto caía al CHECK técnico.
        IF v_fin < v_inicio THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA FECHA DE FIN NO PUEDE SER MENOR A LA DE INICIO.';
            LEAVE proc_label;
        END IF;

        -- 7. (21/11/2026) SOLAPAMIENTO: mismo criterio que el alta (las
        --    rechazadas no bloquean), pero sin contar la propia fila; si no,
        --    cualquier edición se rechazaría contra sí misma.
        IF EXISTS (
            SELECT 1 FROM VACACIONES_EMPLEADOS
            WHERE ID_EMPLEADO = v_id_empleado
            AND ID_VACACION <> P_ID_VACACION
            AND ESTADO <> 'RECHAZADO'
            AND (
                (v_inicio BETWEEN FECHA_INICIO AND FECHA_FIN) OR
                (v_fin BETWEEN FECHA_INICIO AND FECHA_FIN) OR
                (FECHA_INICIO BETWEEN v_inicio AND v_fin)
            )
        ) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO YA TIENE VACACIONES PENDIENTES O APROBADAS EN ESE RANGO.';
            LEAVE proc_label;
        END IF;

        -- 8. ACTUALIZACIÓN DINÁMICA (repite PENDIENTE como guarda atómica)
        UPDATE VACACIONES_EMPLEADOS
        SET
            FECHA_INICIO = v_inicio,
            FECHA_FIN    = v_fin
        WHERE ID_VACACION = P_ID_VACACION
          AND ESTADO = 'PENDIENTE';

        -- 9. MENSAJE DE RETORNO ESTANDARIZADO
        SELECT CONCAT('EXITO: VACACIONES (ID: ', P_ID_VACACION, ') ACTUALIZADAS CORRECTAMENTE PARA EL EMPLEADO ID: ', v_id_empleado) AS MENSAJE;

    END //
    DELIMITER ;

-- ---- SP_AGREGAR_DETALLE_VENTA (21- VENTAS.sql, lineas 630-780) ----
DELIMITER //

DROP PROCEDURE IF EXISTS SP_AGREGAR_DETALLE_VENTA ;
/*
SP_AGREGAR_DETALLE_VENTA
Agrega un producto a una venta validando todo antes de guardar.
Revisa que la venta exista, que el empleado sea el dueño de la venta y que
haya stock suficiente; luego toma el precio actual y agrega la linea.

NOTA (fase A2): este chequeo de stock es la PRIMERA RED, no la garantia.
Lee sin candado, asi que en una carrera entre dos cajeros puede ver un
numero viejo. La garantia de verdad vive en el archivo 21: el descuento
condicional de TR_AUDITORIA_MOVIMIENTO_VENTA comprueba y resta en la
misma sentencia y corta con 'ERROR: STOCK INSUFICIENTE.' si no alcanza.
NOTA P10 (06/10/2026): el ERROR 1020 si es alcanzable en produccion.
Un INSERT cuyo trigger lee el stock y luego lo descuenta comparte
transaccion; si otro cajero commitea un cambio en INVENTARIO en medio,
InnoDB aborta con 'Record has changed since last read' en vez del
mensaje amigable. Por eso este SP trae un EXIT HANDLER FOR 1020 que
lo traduce a 'ERROR: STOCK INSUFICIENTE, INTENTE DE NUEVO.' (la
sentencia siempre revirtio, cero residuos; solo cambiaba el mensaje).
*/
CREATE PROCEDURE SP_AGREGAR_DETALLE_VENTA(
    IN P_ID_VENTA INT,
    IN P_ID_PRODUCTO INT,
    IN P_CANTIDAD INT,
    IN P_ID_EMPLEADO INT,
    IN P_DESCUENTO_PCT DECIMAL(5, 2) -- (16/10/2026) % de descuento de la línea; (19/10/2026) sin DEFAULT 0.00: el server 10.11 no soporta DEFAULT en parametros
)
proc_label: BEGIN
    DECLARE V_PRECIO DECIMAL(10, 2);
    DECLARE V_STOCK_DISPONIBLE INT;
    DECLARE V_ID_VENTA_EMPLEADO INT;
    -- (11/10/2026) ITBIS por línea con tasa vigente.
    DECLARE V_TASA_TXT VARCHAR(100);
    DECLARE V_TASA DECIMAL(5, 2);
    DECLARE V_ITBIS DECIMAL(10, 2);
    -- (21/11/2026) Exencion por producto: si EXENTO_ITBIS = 1 la linea no lleva
    -- ITBIS aunque la empresa tenga tasa vigente.
    DECLARE V_EXENTO TINYINT(1) DEFAULT 0;
    -- (12/10/2026) Ganancia snapshot con el costo vigente al vender.
    DECLARE V_COSTO DECIMAL(10, 2);
    DECLARE V_GANANCIA DECIMAL(10, 2);

    -- P10 (06/10/2026): traduce el ERROR 1020 de una carrera en el
    -- descuento de stock (trigger del archivo 21) a mensaje amigable.
    DECLARE EXIT HANDLER FOR 1020
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: STOCK INSUFICIENTE, INTENTE DE NUEVO.';

    -- 1. Validar que la venta exista y verificar empleado
    SELECT ID_EMPLEADO INTO V_ID_VENTA_EMPLEADO FROM VENTAS WHERE ID_VENTA = P_ID_VENTA;
    
    IF V_ID_VENTA_EMPLEADO IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA VENTA NO EXISTE.';
        LEAVE proc_label;
    END IF;

    -- Opcional: Validar que el empleado sea el mismo que inició la venta
    -- (09/10/2026) V4. NULL burlaba el <> (da NULL y pasa): se rechaza antes.
    IF P_ID_EMPLEADO IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO EXISTE.';
        LEAVE proc_label;
    END IF;
    IF V_ID_VENTA_EMPLEADO <> P_ID_EMPLEADO THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO COINCIDE CON EL DE LA VENTA.';
        LEAVE proc_label;
    END IF;

    -- (09/10/2026) V4. Cantidad invalida (NULL/0/negativa pasaba el stock y reventaba 1048).
    IF IFNULL(P_CANTIDAD, 0) <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CANTIDAD DEBE SER MAYOR A CERO.';
        LEAVE proc_label;
    END IF;

    -- (16/10/2026) Descuento: NULL cuenta como 0; fuera de 0-100 se corta amable.
    IF IFNULL(P_DESCUENTO_PCT, 0) < 0 OR P_DESCUENTO_PCT > 100 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL DESCUENTO DEBE ESTAR ENTRE 0 Y 100.';
        LEAVE proc_label;
    END IF;

    -- 2. Obtener precio (antes que el stock: un producto inexistente no
    -- tiene fila y el mensaje debe decirlo, no "STOCK INSUFICIENTE")
    -- (21/11/2026) Se lee tambien la exencion de ITBIS en la misma consulta.
    SELECT PRECIO, IFNULL(EXENTO_ITBIS, 0) INTO V_PRECIO, V_EXENTO
      FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO;

    -- (09/10/2026) V4. Producto inexistente (NULL reventaba 1048).
    IF V_PRECIO IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PRODUCTO NO EXISTE.';
        LEAVE proc_label;
    END IF;

    -- (15/11/2026) Un repuesto de garantia NO se vende: es un producto con su
    -- propio CODIGO, guardado para reparar. Esta es la guarda fuerte (la pantalla
    -- solo lo esconde); sin ella un vendedor lo vende y la reparacion se queda sin
    -- pieza. Va antes del stock para que el mensaje diga la verdad.
    IF EXISTS (SELECT 1 FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO AND ES_REPUESTO = 1) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESE PRODUCTO ES UN REPUESTO DE GARANTIA Y NO SE VENDE.';
        LEAVE proc_label;
    END IF;

    -- 3. Validar stock (si el producto no esta en INVENTARIO, cuenta como 0)
    SELECT STOCK_ACTUAL INTO V_STOCK_DISPONIBLE FROM INVENTARIO WHERE ID_PRODUCTO = P_ID_PRODUCTO;
    IF IFNULL(V_STOCK_DISPONIBLE, 0) < P_CANTIDAD THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: STOCK INSUFICIENTE.';
        LEAVE proc_label;
    END IF;

    -- (09/10/2026) V4. Duplicado en la misma venta (1062 del UQ_VENTA_PRODUCTO).
    IF EXISTS (SELECT 1 FROM DETALLES_VENTA WHERE ID_VENTA = P_ID_VENTA AND ID_PRODUCTO = P_ID_PRODUCTO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PRODUCTO YA ESTA EN ESTA VENTA.';
        LEAVE proc_label;
    END IF;

    -- 4. Insertar
    -- (11/10/2026) ITBIS con la tasa vigente (foto histórica por línea).
    -- (22/11/2026) Dos casos distintos: sin la fila la tasa falta de verdad; con
    -- la fila en 0 (o con un valor que no es numero) esta puesta y no sirve. El
    -- 0 % de empresa se rechaza a proposito: el mensaje tiene que decir eso.
    SELECT VALOR INTO V_TASA_TXT FROM CONFIGURACION WHERE CLAVE = 'ITBIS';
    IF V_TASA_TXT IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: FALTA LA TASA ITBIS EN CONFIGURACION.';
        LEAVE proc_label;
    END IF;
    IF V_TASA_TXT + 0 <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA TASA ITBIS DEBE SER UN NUMERO MAYOR A CERO.';
        LEAVE proc_label;
    END IF;
    SET V_TASA = V_TASA_TXT + 0;
    -- (16/10/2026) El descuento baja el bruto: el ITBIS sale sobre lo cobrado.
    SET V_ITBIS = ROUND(ROUND(P_CANTIDAD * V_PRECIO * (1 - IFNULL(P_DESCUENTO_PCT, 0) / 100), 2) * V_TASA / 100, 2);
    -- (21/11/2026) Producto exento de ITBIS: la linea se guarda sin impuesto. Va
    -- despues del calculo para que la tasa se siga validando igual que antes.
    IF V_EXENTO = 1 THEN
        SET V_ITBIS = 0.00;
    END IF;
    -- (12/10/2026) Si nunca se compro (P_COMPRA 0 = pendiente), la ganancia queda NULL.
    SELECT P_COMPRA INTO V_COSTO FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO;
    IF V_COSTO IS NULL OR V_COSTO = 0 THEN
        SET V_GANANCIA = NULL;
    ELSE
        -- (16/10/2026) La ganancia tambien descuenta: bruto con descuento menos costo.
        SET V_GANANCIA = ROUND(ROUND(P_CANTIDAD * V_PRECIO * (1 - IFNULL(P_DESCUENTO_PCT, 0) / 100), 2) - P_CANTIDAD * V_COSTO, 2);
    END IF;
    INSERT INTO DETALLES_VENTA (ID_VENTA, ID_PRODUCTO, CANTIDAD, PRECIO_UNITARIO, PORCENTAJE_DESCUENTO, MONTO_ITBIS, MONTO_GANANCIA)
    VALUES (P_ID_VENTA, P_ID_PRODUCTO, P_CANTIDAD, V_PRECIO, IFNULL(P_DESCUENTO_PCT, 0), V_ITBIS, V_GANANCIA);

    SELECT 'EXITO: PRODUCTO AGREGADO CORRECTAMENTE.' AS MENSAJE;
END //
DELIMITER ;

-- ---- SP_COMPRA_ENCABEZADO (39- LECTURAS_VENTAS.sql, lineas 248-256) ----
DELIMITER //
DROP PROCEDURE IF EXISTS SP_COMPRA_ENCABEZADO ;
CREATE PROCEDURE SP_COMPRA_ENCABEZADO(IN P_ID_COMPRA INT)
BEGIN
    SELECT ID_COMPRA, PROVEEDOR, FECHA, ESTADO, SUBTOTAL, ITBIS, TOTAL_CON_IVA,
           (SELECT C.FACTURA FROM COMPRAS C WHERE C.ID_COMPRA = P_ID_COMPRA) AS FACTURA
      FROM VISTA_COMPRA_CON_IVA WHERE ID_COMPRA = P_ID_COMPRA;
END //
DELIMITER ;

-- ---- SP_COMPRA_LINEAS (39- LECTURAS_VENTAS.sql, lineas 258-269) ----
DELIMITER //
DROP PROCEDURE IF EXISTS SP_COMPRA_LINEAS ;
CREATE PROCEDURE SP_COMPRA_LINEAS(IN P_ID_COMPRA INT)
BEGIN
    SELECT DC.ID_DETALLE_COMPRA, DC.ID_PRODUCTO, P.NOMBRE, DC.CANTIDAD, DC.PRECIO_UNITARIO,
           DC.SUBTOTAL, DC.MONTO_ITBIS, (DC.SUBTOTAL + DC.MONTO_ITBIS) AS TOTAL_LINEA
      FROM DETALLE_COMPRA DC
      JOIN PRODUCTOS P ON P.ID_PRODUCTO = DC.ID_PRODUCTO
     WHERE DC.ID_COMPRA = P_ID_COMPRA
     ORDER BY DC.ID_DETALLE_COMPRA;
END //
DELIMITER ;
