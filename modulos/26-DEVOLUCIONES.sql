/*
TABLA DEVOLUCIONES
Guarda cada producto que un cliente devuelve: porque lo devuelve, en que
condicion llega cuanto se le reembolsa y en que estado esta la solicitud.
Puede ligarse a una garantia si el reclamo viene por ella.
*/
CREATE TABLE DEVOLUCIONES (
    ID_DEVOLUCION INT NOT NULL AUTO_INCREMENT,
    ID_DETALLE_VENTA INT NOT NULL,
    ID_GARANTIA INT NULL,
    ID_EMPLEADO INT NOT NULL,
    FECHA DATE NOT NULL DEFAULT (CURRENT_DATE),
    CANTIDAD INT NOT NULL CHECK (CANTIDAD > 0),
    MOTIVO VARCHAR(200),
    -- Definimos el ENUM y le asignamos un valor por defecto explícito
    CONDICION_PRODUCTO ENUM('BUENO', 'DANADO', 'USADO') NOT NULL DEFAULT 'BUENO',
    -- Valor por defecto en 0 para evitar errores de inserción inicial
    SUBTOTAL_REEMBOLSADO DECIMAL(10, 2) NOT NULL DEFAULT 0.00,
    -- (11/10/2026) ITBIS reembolsado con la tasa vigente al registrar.
    MONTO_ITBIS_REEMBOLSADO DECIMAL(10, 2) NOT NULL DEFAULT 0.00,
    -- (12/10/2026) Ganancia devuelta proporcional al margen de la venta.
    MONTO_GANANCIA_REEMBOLSADA DECIMAL(10, 2) NULL,
    ESTADO ENUM('PENDIENTE', 'APROBADA', 'RECHAZADA', 'REEMBOLSADA') NOT NULL DEFAULT 'PENDIENTE',
    
    PRIMARY KEY (ID_DEVOLUCION),
    CONSTRAINT FK_DEVOLUCION_VENTA FOREIGN KEY (ID_DETALLE_VENTA) REFERENCES DETALLES_VENTA (ID_DETALLE_VENTA) ON DELETE CASCADE,
    CONSTRAINT FK_DEVOLUCION_GARANTIA FOREIGN KEY (ID_GARANTIA) REFERENCES GARANTIAS (ID_GARANTIA),
    CONSTRAINT FK_DEVOLUCION_EMPLEADO FOREIGN KEY (ID_EMPLEADO) REFERENCES EMPLEADOS (ID_EMPLEADO),
    -- Busca todas las devoluciones que vienen de una venta en concreto.
    INDEX IX_DEVOLUCION_VENTA (ID_DETALLE_VENTA),
    -- Trae las devoluciones que estan ligadas a un reclamo de garantia.
    INDEX IX_DEVOLUCION_GARANTIA (ID_GARANTIA),
    -- Busca devoluciones por estado y fecha, ideal para el reporte de pendientes del dia.
    INDEX IX_DEVOLUCION_ESTADO_FECHA (ESTADO, FECHA)
) ENGINE = InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-----------------------------------------------------------------------------------------------------------------------------
-----------------------------------------[Store procedure}-------------------------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------------   

DELIMITER //

DROP PROCEDURE IF EXISTS SP_REGISTRAR_DEVOLUCION ;

/*
SP_REGISTRAR_DEVOLUCION
Registra una devolucion nueva en estado PENDIENTE solo para una venta REALIZADA.
Una venta EN_PROCESO se cancela por SP_CANCELAR_VENTA, que repone todo su stock.
Valida que la cantidad sea posible (sin pasarse de lo ya devuelto), que la
garantia corresponda a esa venta y calcula el monto a reembolsar.
NOTA (Parte 5, 07/10/2026): el flujo es de DOS tiempos - aqui solo se
registra la devolucion en PENDIENTE (sin tocar stock ni dinero); el
stock lo devuelve el trigger al aprobarla con
25_SP_PROCESAR_DEVOLUCION. La cuota anti-sobre-devolucion (paso 4)
suma PENDIENTE + APROBADA + REEMBOLSADA y deja fuera las RECHAZADAS;
es la MISMA cuenta que repite TR_BLOQUEAR_CAMBIO si se edita la
cantidad a pelo mientras sigue PENDIENTE.
*/
CREATE PROCEDURE SP_REGISTRAR_DEVOLUCION(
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
    -- (promociones-venta T1b) Descuento fijo por unidad de la promocion de la linea.
    DECLARE V_DESC_UNIT DECIMAL(10,2) DEFAULT 0.00;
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
           IFNULL(DV.MONTO_ITBIS, 0), V.ESTADO, DV.DESCUENTO_UNITARIO
    INTO V_CANTIDAD_VENDIDA, V_PRECIO_UNITARIO, V_DESC_PCT, V_ITBIS_LINEA, V_ESTADO_VENTA, V_DESC_UNIT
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
    SET V_SUBTOTAL_REEMBOLSADO = ROUND(P_CANTIDAD * (V_PRECIO_UNITARIO - V_DESC_UNIT) * (1 - V_DESC_PCT / 100), 2);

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

DELIMITER ;


DELIMITER //
DROP PROCEDURE IF EXISTS 25_SP_PROCESAR_DEVOLUCION ;
/*
25_SP_PROCESAR_DEVOLUCION
Aprueba, rechaza o marca como reembolsada una devolucion.
Solo deja cambiar devoluciones que esten en PENDIENTE; si ya fue procesada
corta con error. El BEFORE UPDATE exige que la venta siga REALIZADA al
aprobar o reembolsar; solo entonces el AFTER UPDATE devuelve el stock.
NOTA (Parte 5, 07/10/2026): al cambiar el estado corren 3 triggers
AFTER UPDATE en orden de creacion (verificado con ACTION_ORDER):
TR_REINTEGRAR_STOCK_DEVOLUCION (1) suma el stock y deja la bitacora
con TIPO 'DEVOLUCION' -> TR_MARCAR_VENTA_DEVUELTA (2) solo marca
DEVUELTA si NO queda ni una unidad por devolver y la venta estaba
REALIZADA (una devolucion parcial NO la toca) ->
TR_HISTORIAL_DEVOLUCION (32) anota STOCK_ANTERIOR/STOCK_NUEVO leyendo
el stock YA sumado por el (1): por eso el orden importa. Ojo:
aprobar devuelve MERCANCIA, no dinero - los PAGOS de la venta quedan
intactos (el reembolso esta fuera del alcance de la BD).
*/
CREATE PROCEDURE 25_SP_PROCESAR_DEVOLUCION(
    IN P_ID_DEVOLUCION INT,
    IN P_NUEVO_ESTADO ENUM('APROBADA', 'RECHAZADA', 'REEMBOLSADA')
)
proc_label: BEGIN
    DECLARE V_ESTADO_ACTUAL VARCHAR(20);

    -- 1. Validar que la devolución exista
    SELECT ESTADO INTO V_ESTADO_ACTUAL FROM DEVOLUCIONES WHERE ID_DEVOLUCION = P_ID_DEVOLUCION;
    
    IF V_ESTADO_ACTUAL IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA DEVOLUCIÓN NO EXISTE.';
        LEAVE proc_label;
    END IF;

    -- 2. Validar que no sea una devolución ya procesada
    IF V_ESTADO_ACTUAL <> 'PENDIENTE' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESTA DEVOLUCIÓN YA FUE PROCESADA.';
        LEAVE proc_label;
    END IF;

    -- 3. Actualizar estado (Esto disparará automáticamente tu TRIGGER de inventario)
    UPDATE DEVOLUCIONES 
    SET ESTADO = P_NUEVO_ESTADO 
    WHERE ID_DEVOLUCION = P_ID_DEVOLUCION;

    SELECT CONCAT('EXITO: DEVOLUCIÓN MARCADA COMO ', P_NUEVO_ESTADO) AS MENSAJE;
END //
DELIMITER ;

-----------------------------------------------------------------------------------------------------------------------
-----------------------------------------[TRIGERR}---------------------------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------
DELIMITER //
DROP TRIGGER IF EXISTS TR_REINTEGRAR_STOCK_DEVOLUCION;
/*
TR_REINTEGRAR_STOCK_DEVOLUCION
Cuando una devolucion pasa de PENDIENTE a APROBADA o REEMBOLSADA,
regresa la cantidad al stock del producto y anota la ENTRADA en la
auditoria de movimientos. Si se rechaza, no toca el inventario.
*/
CREATE TRIGGER TR_REINTEGRAR_STOCK_DEVOLUCION
AFTER UPDATE ON DEVOLUCIONES
FOR EACH ROW
BEGIN
    -- Solo reintegramos si el estado cambia a APROBADA o REEMBOLSADA
    IF (NEW.ESTADO IN ('APROBADA', 'REEMBOLSADA') AND OLD.ESTADO = 'PENDIENTE') THEN
        
        -- 1. Regresar el stock
        UPDATE INVENTARIO 
        SET STOCK_ACTUAL = STOCK_ACTUAL + NEW.CANTIDAD
        WHERE ID_PRODUCTO = (SELECT ID_PRODUCTO FROM DETALLES_VENTA WHERE ID_DETALLE_VENTA = NEW.ID_DETALLE_VENTA);
        
        -- 2. Registrar en auditoría (con el empleado de la devolución)
        INSERT INTO MOVIMIENTOS_INVENTARIO (ID_PRODUCTO, ID_EMPLEADO, TIPO_MOVIMIENTO, CANTIDAD, OBSERVACION)
        VALUES (
            (SELECT ID_PRODUCTO FROM DETALLES_VENTA WHERE ID_DETALLE_VENTA = NEW.ID_DETALLE_VENTA), 
            NEW.ID_EMPLEADO,
            'DEVOLUCION', 
            NEW.CANTIDAD, 
            CONCAT('Devolución aprobada ID: ', NEW.ID_DEVOLUCION)
        );
    END IF;
END //
DELIMITER ;


------------------------------------------------
DELIMITER //
DROP TRIGGER IF EXISTS TR_MARCAR_VENTA_DEVUELTA;
/*
TR_MARCAR_VENTA_DEVUELTA
Cuando una devolucion pasa de PENDIENTE a APROBADA o REEMBOLSADA revisa si
con esa ya se devolvio TODO lo de la venta: solo si no queda ni una unidad
por devolver marca la venta como DEVUELTA (si estaba REALIZADA). Una
devolucion parcial deja la venta como esta, porque el resto de la mercancia
sigue siendo buena. Cuentan solo las devoluciones ya procesadas (APROBADA o
REEMBOLSADA); las RECHAZADA no suman.
*/
CREATE TRIGGER TR_MARCAR_VENTA_DEVUELTA
AFTER UPDATE ON DEVOLUCIONES
FOR EACH ROW
-- (09/10/2026) Orden fijo: despues de reintegrar el stock.
FOLLOWS TR_REINTEGRAR_STOCK_DEVOLUCION
BEGIN
    DECLARE V_ID_VENTA INT;
    DECLARE V_ESTADO VARCHAR(20);

    IF (NEW.ESTADO IN ('APROBADA', 'REEMBOLSADA') AND OLD.ESTADO = 'PENDIENTE') THEN

        SELECT DV.ID_VENTA, V.ESTADO INTO V_ID_VENTA, V_ESTADO
        FROM DETALLES_VENTA DV
        JOIN VENTAS V ON V.ID_VENTA = DV.ID_VENTA
        WHERE DV.ID_DETALLE_VENTA = NEW.ID_DETALLE_VENTA;

        IF V_ESTADO = 'REALIZADA' THEN
            -- queda alguna linea con unidades sin devolver?
            IF NOT EXISTS (
                SELECT 1
                FROM DETALLES_VENTA DV
                WHERE DV.ID_VENTA = V_ID_VENTA
                  AND DV.CANTIDAD > IFNULL(
                        (SELECT SUM(D.CANTIDAD)
                           FROM DEVOLUCIONES D
                          WHERE D.ID_DETALLE_VENTA = DV.ID_DETALLE_VENTA
                            AND D.ESTADO IN ('APROBADA', 'REEMBOLSADA')), 0)
            ) THEN
                UPDATE VENTAS SET ESTADO = 'DEVUELTA' WHERE ID_VENTA = V_ID_VENTA;
            END IF;
        END IF;
    END IF;
END //
DELIMITER ;

DELIMITER //
DROP TRIGGER IF EXISTS TR_BLOQUEAR_CAMBIO_DEVOLUCION ;
/*
TR_BLOQUEAR_CAMBIO_DEVOLUCION
Una devolucion que ya salio de PENDIENTE no se edita mas: si alguien la
pasara de APROBADA a RECHAZADA a pelo, el stock ya habria vuelto y encima
se liberaria la cuota para devolver otra vez. Mientras sigue PENDIENTE si
se puede tocar la cantidad, pero volviendo a validar que no se pase de lo
vendido (misma cuenta que hace 25_SP_REGISTRAR_DEVOLUCION).
*/
CREATE TRIGGER TR_BLOQUEAR_CAMBIO_DEVOLUCION
BEFORE UPDATE ON DEVOLUCIONES
FOR EACH ROW
BEGIN
    DECLARE V_CANTIDAD_VENDIDA INT;
    DECLARE V_YA_DEVUELTA INT;
    DECLARE V_ESTADO_VENTA VARCHAR(20);
    -- (06/12/2026) Producto de la linea y destino de los FOR UPDATE (solo bloquean).
    DECLARE V_PRODUCTO INT;
    DECLARE V_BLOQUEO INT;

    -- Una anulacion de pago puede haber reabierto la venta desde el registro.
    -- Bloquear su fila hasta terminar el cambio que repone el stock.
    IF OLD.ESTADO = 'PENDIENTE' AND NEW.ESTADO IN ('APROBADA', 'REEMBOLSADA') THEN
        SELECT V.ESTADO INTO V_ESTADO_VENTA
          FROM DETALLES_VENTA DV
          JOIN VENTAS V ON V.ID_VENTA = DV.ID_VENTA
         WHERE DV.ID_DETALLE_VENTA = NEW.ID_DETALLE_VENTA
         FOR UPDATE;

        IF NOT (V_ESTADO_VENTA <=> 'REALIZADA') THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: SOLO SE PUEDEN DEVOLVER VENTAS REALIZADAS. SI ESTA EN PROCESO, CANCELE LA VENTA.';
        END IF;

        -- (06/12/2026) Orden fijo de candados: PRODUCTOS -> INVENTARIO, igual que
        -- 22_SP_AGREGAR_DETALLE_COMPRA. Va en este BEFORE UPDATE para que corra
        -- antes de todos los AFTER UPDATE (reponer stock, historial), sea cual
        -- sea su orden, y antes de cualquier lectura normal (sin ERROR 1020).
        SELECT DV.ID_PRODUCTO INTO V_PRODUCTO
          FROM DETALLES_VENTA DV
         WHERE DV.ID_DETALLE_VENTA = NEW.ID_DETALLE_VENTA
           FOR UPDATE;
        SELECT COUNT(*) INTO V_BLOQUEO
          FROM PRODUCTOS WHERE ID_PRODUCTO = V_PRODUCTO FOR UPDATE;
        SELECT COUNT(*) INTO V_BLOQUEO
          FROM INVENTARIO WHERE ID_PRODUCTO = V_PRODUCTO FOR UPDATE;
    END IF;

    IF OLD.ESTADO <> 'PENDIENTE' THEN
        IF NEW.ESTADO <> OLD.ESTADO
           OR NEW.CANTIDAD <> OLD.CANTIDAD
           OR NEW.SUBTOTAL_REEMBOLSADO <> OLD.SUBTOTAL_REEMBOLSADO
           OR NEW.ID_DETALLE_VENTA <> OLD.ID_DETALLE_VENTA THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA DEVOLUCION YA FUE PROCESADA O RECHAZADA; SU FILA NO CAMBIA.';
        END IF;
    ELSEIF NEW.CANTIDAD <> OLD.CANTIDAD THEN
        -- La cuota: lo vendido menos lo demas devuelto o pendiente de este detalle
        SELECT DV.CANTIDAD INTO V_CANTIDAD_VENDIDA
          FROM DETALLES_VENTA DV
         WHERE DV.ID_DETALLE_VENTA = NEW.ID_DETALLE_VENTA;

        SELECT IFNULL(SUM(CANTIDAD), 0) INTO V_YA_DEVUELTA
          FROM DEVOLUCIONES
         WHERE ID_DETALLE_VENTA = NEW.ID_DETALLE_VENTA
           AND ID_DEVOLUCION <> NEW.ID_DEVOLUCION
           AND ESTADO IN ('PENDIENTE', 'APROBADA', 'REEMBOLSADA');

        IF NEW.CANTIDAD < 1 OR NEW.CANTIDAD > (V_CANTIDAD_VENDIDA - V_YA_DEVUELTA) THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA CANTIDAD SUPERA LO VENDIDO (YA HAY DEVOLUCIONES DE ESTE PRODUCTO).';
        END IF;
    END IF;
END //
DELIMITER ;

DELIMITER //
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_DEVOLUCION ;
/*
TR_BLOQUEAR_BORRADO_DEVOLUCION
La devolucion APROBADA o REEMBOLSADA no se borra: en ese punto ya devolvio
stock y dejo su rastro en la bitacora; borrarla dejaria todo eso sin
respaldos. Las PENDIENTE y RECHAZADA si se pueden descartar.
*/
CREATE TRIGGER TR_BLOQUEAR_BORRADO_DEVOLUCION
BEFORE DELETE ON DEVOLUCIONES
FOR EACH ROW
BEGIN
    IF OLD.ESTADO IN ('APROBADA', 'REEMBOLSADA') THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: LA DEVOLUCION APROBADA NO SE BORRA; EL STOCK YA FUE REINTEGRADO.';
    END IF;
END //
DELIMITER ;


-----------------------------------------------------------------------------
----------------------------------------------------[VIEW}-------------------------------------------------------------------
----------------------------------------------------------------------------------------------------------------------------- 

/*
VISTA_REPORTES_DEVOLUCIONES
Agrupa las devoluciones por producto, motivo y condicion.
Muestra cuantas veces se devolvio cada producto y porque, para reportes.
*/
CREATE OR REPLACE VIEW VISTA_REPORTES_DEVOLUCIONES AS
SELECT 
    P.NOMBRE AS PRODUCTO,
    COUNT(D.ID_DEVOLUCION) AS TOTAL_DEVOLUCIONES,
    D.MOTIVO,
    D.CONDICION_PRODUCTO
FROM DEVOLUCIONES D
JOIN DETALLES_VENTA DV ON D.ID_DETALLE_VENTA = DV.ID_DETALLE_VENTA
JOIN PRODUCTOS P ON DV.ID_PRODUCTO = P.ID_PRODUCTO
GROUP BY P.ID_PRODUCTO, D.MOTIVO, D.CONDICION_PRODUCTO;


-----------------------------------------------------------------------------------------------------------------------
-----------------------------------------[FUNTION}---------------------------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------

-- Vista VISTA_DEVOLUCIONES_PENDIENTES movida (25-GARANTIAS.sql).
CREATE OR REPLACE VIEW VISTA_DEVOLUCIONES_PENDIENTES AS
SELECT 
    D.ID_DEVOLUCION,
    D.FECHA,
    V.ID_VENTA,
    P.NOMBRE AS PRODUCTO,
    D.CANTIDAD,
    D.MOTIVO
FROM DEVOLUCIONES D
JOIN DETALLES_VENTA DV ON D.ID_DETALLE_VENTA = DV.ID_DETALLE_VENTA
JOIN VENTAS V ON DV.ID_VENTA = V.ID_VENTA
JOIN PRODUCTOS P ON DV.ID_PRODUCTO = P.ID_PRODUCTO
WHERE D.ESTADO = 'PENDIENTE';

-----------------------------------------------------------------------------------------------------------------------
----------------------------------------------------[TRIGGER]------------------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------
DELIMITER //
DROP TRIGGER IF EXISTS TR_VALIDAR_CUOTA_DEVOLUCION ;
/*
TR_VALIDAR_CUOTA_DEVOLUCION (09/10/2026)
Valida tambien en INSERT directo: el detalle pertenece a una venta REALIZADA
y lo pendiente/aprobado/reembolsado no pasa lo vendido.
*/
CREATE TRIGGER TR_VALIDAR_CUOTA_DEVOLUCION
BEFORE INSERT ON DEVOLUCIONES
FOR EACH ROW
BEGIN
    DECLARE V_VENDIDA INT;
    DECLARE V_YA_DEVUELTA INT;
    DECLARE V_ESTADO_VENTA VARCHAR(20);

    SELECT DV.CANTIDAD, V.ESTADO INTO V_VENDIDA, V_ESTADO_VENTA
      FROM DETALLES_VENTA DV
      JOIN VENTAS V ON V.ID_VENTA = DV.ID_VENTA
     WHERE DV.ID_DETALLE_VENTA = NEW.ID_DETALLE_VENTA
     FOR UPDATE;

    IF V_VENDIDA IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL DETALLE DE VENTA NO EXISTE.';
    END IF;

    IF V_ESTADO_VENTA <> 'REALIZADA' THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: SOLO SE PUEDEN DEVOLVER VENTAS REALIZADAS. SI ESTA EN PROCESO, CANCELE LA VENTA.';
    END IF;

    SELECT IFNULL(SUM(CANTIDAD), 0) INTO V_YA_DEVUELTA
      FROM DEVOLUCIONES
     WHERE ID_DETALLE_VENTA = NEW.ID_DETALLE_VENTA
       AND ESTADO IN ('PENDIENTE', 'APROBADA', 'REEMBOLSADA');

    IF NEW.CANTIDAD > (V_VENDIDA - V_YA_DEVUELTA) THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: LA CANTIDAD SUPERA LO VENDIDO (YA HAY DEVOLUCIONES DE ESTE DETALLE).';
    END IF;
END //
DELIMITER ;
