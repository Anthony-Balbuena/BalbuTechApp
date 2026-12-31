-- Revierte 2027-01-09-venta-promocion.sql (antes de revertir 2027-01-08). Se niega si alguna
-- linea de venta tiene promocion o descuento por unidad: borrar las columnas perderia el dato y
-- cambiaria su SUBTOTAL. Despues: python3 db/injectar-guardas.py BALBU_TECH --aplicar
DELIMITER //
BEGIN NOT ATOMIC
  IF EXISTS (SELECT 1 FROM DETALLES_VENTA WHERE ID_PROMOCION IS NOT NULL OR DESCUENTO_UNITARIO <> 0) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: HAY VENTAS CON PROMOCION; NO SE PUEDE REVERTIR.';
  END IF;
END //
DROP PROCEDURE IF EXISTS SP_AGREGAR_DETALLE_VENTA_PROMO //
CREATE OR REPLACE PROCEDURE SP_AGREGAR_DETALLE_VENTA(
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

CREATE OR REPLACE PROCEDURE SP_REGISTRAR_DEVOLUCION(
    IN P_ID_DETALLE_VENTA INT,
    IN P_ID_GARANTIA INT, -- Puede ser NULL
    IN P_ID_EMPLEADO INT,
    IN P_CANTIDAD INT,
    IN P_MOTIVO VARCHAR(200),
    IN P_CONDICION_PRODUCTO ENUM('BUENO', 'DANADO', 'USADO') -- Añadido según estructura de tu tabla
)
proc_label: BEGIN
    DECLARE V_CANTIDAD_VENDIDA INT;
    DECLARE V_PRECIO_UNITARIO DECIMAL(10,2);
    DECLARE V_DESC_PCT DECIMAL(5,2) DEFAULT 0.00;
    DECLARE V_CANTIDAD_YA_DEVUELTA INT;
    DECLARE V_CANTIDAD_MAX_PERMITIDA INT;
    DECLARE V_SUBTOTAL_REEMBOLSADO DECIMAL(10,2);
    -- (21/11/2026) ITBIS reembolsado: se prorratea desde la linea guardada,
    -- igual que la ganancia. Nada de tasa vigente: la linea ya guarda lo que
    -- se cobro, y con un producto exento (MONTO_ITBIS = 0) recalcularlo
    -- devolveria un impuesto que el cliente nunca pago.
    DECLARE V_ITBIS_LINEA DECIMAL(10, 2);
    DECLARE V_ITBIS_DEVUELTO DECIMAL(10, 2);
    -- (12/10/2026) Ganancia devuelta proporcional al margen de la venta.
    DECLARE V_CANT_LINEA INT;
    DECLARE V_GAN_LINEA DECIMAL(10, 2);
    DECLARE V_GAN_DEVUELTA DECIMAL(10, 2);
    DECLARE V_GARANTIA_DETALLE INT;
    DECLARE V_ESTADO_VENTA VARCHAR(20);

    -- 1. Validar que la cantidad sea positiva
    -- (09/10/2026) V4. IFNULL (el NULL pasaba) + empleado inexistente (1452).
    IF IFNULL(P_CANTIDAD, 0) <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CANTIDAD DEBE SER MAYOR A 0.';
        LEAVE proc_label; 
    END IF;

    IF NOT EXISTS (SELECT 1 FROM EMPLEADOS WHERE ID_EMPLEADO = P_ID_EMPLEADO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO EXISTE.';
        LEAVE proc_label;
    END IF;

    -- 2. Validar existencia del detalle y bloquear la venta durante el alta.
    -- El trigger vuelve a validar el estado como defensa para inserts directos.
    -- (16/10/2026) Se lee tambien el descuento de la línea: el reembolso es sobre lo cobrado.
    -- (21/11/2026) Y el MONTO_ITBIS guardado en la linea: el ITBIS reembolsado
    -- sale de ahi, no de la tasa vigente.
    SELECT DV.CANTIDAD, DV.PRECIO_UNITARIO, IFNULL(DV.PORCENTAJE_DESCUENTO, 0),
           IFNULL(DV.MONTO_ITBIS, 0), V.ESTADO
    INTO V_CANTIDAD_VENDIDA, V_PRECIO_UNITARIO, V_DESC_PCT, V_ITBIS_LINEA, V_ESTADO_VENTA
    FROM DETALLES_VENTA DV
    JOIN VENTAS V ON V.ID_VENTA = DV.ID_VENTA
    WHERE DV.ID_DETALLE_VENTA = P_ID_DETALLE_VENTA
    FOR UPDATE;

    IF V_CANTIDAD_VENDIDA IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL DETALLE DE VENTA NO EXISTE.';
        LEAVE proc_label;
    END IF;

    IF V_ESTADO_VENTA <> 'REALIZADA' THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: SOLO SE PUEDEN DEVOLVER VENTAS REALIZADAS. SI ESTA EN PROCESO, CANCELE LA VENTA.';
    END IF;

    -- 3. Validar consistencia de la garantía si no es NULL
    IF P_ID_GARANTIA IS NOT NULL THEN
        SELECT ID_DETALLE_VENTA INTO V_GARANTIA_DETALLE 
        FROM GARANTIAS 
        WHERE ID_GARANTIA = P_ID_GARANTIA;

        IF V_GARANTIA_DETALLE IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA GARANTÍA ESPECIFICADA NO EXISTE.';
            LEAVE proc_label;
        -- Verificar que la garantía pertenezca al detalle de venta que se quiere devolver
        ELSEIF V_GARANTIA_DETALLE <> P_ID_DETALLE_VENTA THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA GARANTÍA NO CORRESPONDE A ESTE DETALLE DE VENTA.';
            LEAVE proc_label;
        END IF;
    END IF;

    -- 4. Validar tope de cantidad acumulada (Evitar sobre-devoluciones)
    SELECT IFNULL(SUM(CANTIDAD), 0) INTO V_CANTIDAD_YA_DEVUELTA
    FROM DEVOLUCIONES
    WHERE ID_DETALLE_VENTA = P_ID_DETALLE_VENTA
      AND ESTADO IN ('PENDIENTE', 'APROBADA', 'REEMBOLSADA'); -- No contamos las RECHAZADAS

    SET V_CANTIDAD_MAX_PERMITIDA = V_CANTIDAD_VENDIDA - V_CANTIDAD_YA_DEVUELTA;

    IF P_CANTIDAD > V_CANTIDAD_MAX_PERMITIDA THEN
        SIGNAL SQLSTATE '45000' 
        SET MESSAGE_TEXT = 'ERROR: LA CANTIDAD SUPERA EL LÍMITE PERMITIDO (YA SE HAN DEVUELTO O ESTÁN PENDIENTES ALGUNAS UNIDADES).';
        LEAVE proc_label;
    END IF;

    -- 5. Calcular el subtotal que se va a reembolsar
    -- (16/10/2026) Se devuelve lo cobrado (con descuento), no el precio de lista.
    SET V_SUBTOTAL_REEMBOLSADO = ROUND(P_CANTIDAD * V_PRECIO_UNITARIO * (1 - V_DESC_PCT / 100), 2);

    -- (21/11/2026) ITBIS reembolsado: proporcional a lo devuelto, tomado de la
    -- linea guardada (misma foto historica que la ganancia, abajo). Antes se
    -- recalculaba con la tasa vigente, lo que devolvia un ITBIS distinto al
    -- cobrado si la tasa cambiaba despues de vender, y con un producto exento
    -- (MONTO_ITBIS = 0) devolvia un impuesto que nunca se cobro.
    SET V_ITBIS_DEVUELTO = ROUND(V_ITBIS_LINEA * P_CANTIDAD / V_CANTIDAD_VENDIDA, 2);

    -- (12/10/2026) Margen proporcional de la linea vendida (foto historica).
    SELECT CANTIDAD, MONTO_GANANCIA INTO V_CANT_LINEA, V_GAN_LINEA
      FROM DETALLES_VENTA WHERE ID_DETALLE_VENTA = P_ID_DETALLE_VENTA;
    IF V_GAN_LINEA IS NULL OR IFNULL(V_CANT_LINEA, 0) <= 0 THEN
        SET V_GAN_DEVUELTA = NULL;
    ELSE
        SET V_GAN_DEVUELTA = ROUND(V_GAN_LINEA * P_CANTIDAD / V_CANT_LINEA, 2);
    END IF;

    -- 6. Insertar el registro con todos los campos calculados y requeridos
    INSERT INTO DEVOLUCIONES (
        ID_DETALLE_VENTA, 
        ID_GARANTIA, 
        ID_EMPLEADO, 
        FECHA,
        CANTIDAD, 
        MOTIVO, 
        CONDICION_PRODUCTO, 
        SUBTOTAL_REEMBOLSADO, 
        MONTO_ITBIS_REEMBOLSADO,
        MONTO_GANANCIA_REEMBOLSADA,
        ESTADO
    )
    VALUES (
        P_ID_DETALLE_VENTA, 
        P_ID_GARANTIA, 
        P_ID_EMPLEADO, 
        CURRENT_DATE,
        P_CANTIDAD, 
        P_MOTIVO, 
        IFNULL(P_CONDICION_PRODUCTO, 'BUENO'), 
        V_SUBTOTAL_REEMBOLSADO, 
        V_ITBIS_DEVUELTO,
        V_GAN_DEVUELTA,
        'PENDIENTE'
    );

    SELECT 'EXITO: DEVOLUCIÓN REGISTRADA COMO PENDIENTE.' AS MENSAJE, LAST_INSERT_ID() AS ID_DEVOLUCION;
END //

CREATE OR REPLACE PROCEDURE 45_SP_PUEDE_CAMBIAR_PROMOCION(IN P_ID_PROMOCION INT, IN P_PARA_BORRAR TINYINT)
BEGIN
    DECLARE v_estado VARCHAR(10) DEFAULT NULL;
    DECLARE v_usada INT DEFAULT 0;

    SELECT ESTADO INTO v_estado FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION FOR UPDATE;
    IF v_estado IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION NO EXISTE.';
    END IF;
    SELECT COUNT(*) INTO v_usada FROM FINANCIAMIENTO_LINEAS WHERE ID_PROMOCION = P_ID_PROMOCION;
    IF v_usada > 0 AND P_PARA_BORRAR = 1 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA PROMOCION YA FUE USADA EN UN CREDITO; NO SE PUEDE BORRAR.';
    END IF;
    IF v_usada > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA PROMOCION YA FUE USADA EN UN CREDITO; SOLO SE PUEDE DESACTIVAR O ACORTAR.';
    END IF;
    IF v_estado = 'ACTIVA' AND P_PARA_BORRAR = 1 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: DESACTIVE LA PROMOCION ANTES DE BORRARLA.';
    END IF;
    IF v_estado = 'ACTIVA' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: DESACTIVE LA PROMOCION ANTES DE CAMBIARLA.';
    END IF;
END //

DROP PROCEDURE IF EXISTS SP_AGREGAR_DETALLE_VENTA_INTERNA //
DELIMITER ;
DELETE FROM PERMISO_POR_RUTINA WHERE RUTINA IN ('SP_AGREGAR_DETALLE_VENTA_INTERNA', 'SP_AGREGAR_DETALLE_VENTA_PROMO');
ALTER TABLE DETALLES_VENTA DROP FOREIGN KEY IF EXISTS FK_DETALLE_VENTA_PROMOCION;
ALTER TABLE DETALLES_VENTA DROP CONSTRAINT IF EXISTS CK_DETALLE_DESCUENTO_UNITARIO;
ALTER TABLE DETALLES_VENTA
    MODIFY SUBTOTAL DECIMAL(10, 2) GENERATED ALWAYS AS (ROUND(CANTIDAD * PRECIO_UNITARIO * (1 - PORCENTAJE_DESCUENTO / 100), 2)) STORED;
ALTER TABLE DETALLES_VENTA DROP COLUMN IF EXISTS ID_PROMOCION, DROP COLUMN IF EXISTS DESCUENTO_UNITARIO;
