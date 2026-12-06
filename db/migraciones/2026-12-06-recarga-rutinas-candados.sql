-- ============================================================
-- 2026-12-06 - Recarga de rutinas y triggers: candados y orden
-- ============================================================
-- Vuelve a cargar, en una base que ya existe, las rutinas y triggers que
-- cambiaron en los modulos 19, 21, 26, 39 y 32:
--
--   * Orden de candados PRODUCTOS -> INVENTARIO (SELECT ... FOR UPDATE) en
--     compras, ventas y devoluciones, para que dos operaciones concurrentes
--     no se crucen (deadlock) al tocar el mismo producto.
--       19: SP_CANCELAR_COMPRA, 22_SP_AGREGAR_DETALLE_COMPRA,
--           SP_QUITAR_DETALLE_COMPRA, SP_MODIFICAR_LINEA_COMPRA,
--           TR_PROCESAR_DEVOLUCION_COMPRA
--       21: SP_CANCELAR_VENTA
--   * Soporte del cierre atomico de compras (lo prueba
--     db/test-compras-cierre-atomico.sh).
--   * Cambios de devoluciones (26: SP_REGISTRAR_DEVOLUCION,
--     TR_BLOQUEAR_CAMBIO_DEVOLUCION, TR_VALIDAR_CUOTA_DEVOLUCION) y de lecturas
--     (39: SP_DETALLES_VENDIDOS_PAGINADO, SP_CONTAR_DETALLES_VENDIDOS).
--   * Orden del historial de devoluciones (32: TR_HISTORIAL_DEVOLUCION), que va
--     AL FINAL a proposito: declara FOLLOWS TR_MARCAR_VENTA_DEVUELTA y la cadena
--     AFTER UPDATE de DEVOLUCIONES queda
--     TR_REINTEGRAR_STOCK_DEVOLUCION -> TR_MARCAR_VENTA_DEVUELTA -> TR_HISTORIAL_DEVOLUCION.
--
-- Cada bloque es copia fiel del bloque del modulo (DROP ... IF EXISTS +
-- CREATE), asi que es idempotente: se puede correr varias veces. NO toca datos
-- ni tablas (no hay ALTER TABLE; por eso no se corren los modulos enteros, que
-- repiten ALTER TABLE y rompen las cadenas FOLLOWS). Sin DEFINER.
--
-- Este archivo NO lo ejecuta db/import.sh (solo globbea modulos/*.sql).
-- Se aplica a mano sobre una base que ya existe, y DESPUES hay que volver a
-- inyectar las guardas de permiso (el CREATE deja las rutinas sin
-- SP_EXIGIR_PERMISO):
--
--   mariadb -h 127.0.0.1 -u balbu_admin -p --database=BALBU_TECH \
--     --default-character-set=utf8mb4 \
--     < db/migraciones/2026-12-06-recarga-rutinas-candados.sql
--   python3 db/injectar-guardas.py BALBU_TECH --aplicar
-- ============================================================

-- ---- SP_CANCELAR_COMPRA (19- COMPRAS.sql, lineas 121-294) ----
DELIMITER //
DROP PROCEDURE IF EXISTS SP_CANCELAR_COMPRA ;
/*
SP_CANCELAR_COMPRA
Cancela una compra y le regresa la mercancia: baja el stock de cada
producto, anota la SALIDA en la bitacora y su fila en el historial del
producto, y deja la compra en estado CANCELADA (el detalle y el total se
conservan como evidencia).
Valida que el empleado sea el dueno de la compra y que la mercancia siga
en el almacen: si ya hubo ventas que consumieron ese stock no se puede
cancelar. Si algo falla no se cambia nada.
(05/12/2026) Lo primero que hace es bloquear con FOR UPDATE las filas de
PRODUCTOS de todos los productos de la compra (de menor a mayor ID) y despues
las de INVENTARIO, el mismo orden que 22_SP_AGREGAR_DETALLE_COMPRA. Antes
bajaba el stock (INVENTARIO) y despues el trigger de cancelacion tocaba
PRODUCTOS: al reves que una factura nueva del mismo producto, y si coincidian
se trababan (Deadlock 1213) y la cancelacion fallaba sin reintento. Ahora la
cancelacion espera su turno. Los candados van antes de cualquier lectura
normal: asi, si espera detras de una factura que guarda, no queda con una foto
vieja (ERROR 1020 con innodb_snapshot_isolation).
*/
CREATE PROCEDURE SP_CANCELAR_COMPRA(
    IN P_ID_COMPRA INT,
    IN P_ID_EMPLEADO INT
)
proc_label: BEGIN
    DECLARE V_PROPIA_TRANSACCION INT DEFAULT 0;
    DECLARE V_ID_EMPLEADO_COMPRA INT;
    DECLARE V_ESTADO VARCHAR(20);
    -- (05/12/2026) Recorrido de los productos de la compra para bloquearlos en
    -- orden (V_BLOQUEO solo recibe el INTO: no se devuelve un result set extra).
    DECLARE V_BLOQUEO INT;
    DECLARE V_PRODUCTO_BLOQUEO INT DEFAULT 0;
    DECLARE V_SIGUIENTE INT;
    -- Transaccion propia: si nadie la abrio antes, la abre y la cierra este
    -- SP; si venimos de adentro de otra (llamada anidada o cierre de caja),
    -- no la toca y cualquier error se propaga para que el que llama decida.
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF V_PROPIA_TRANSACCION = 1 THEN
            ROLLBACK;
        END IF;
        SET @COMPRAS_INTERNO = 0;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET V_PROPIA_TRANSACCION = 1;
    END IF;

    -- 0. (05/12/2026) Orden fijo de candados: PRODUCTOS -> INVENTARIO, igual
    --    que 22_SP_AGREGAR_DETALLE_COMPRA. Primero todos los productos de la
    --    compra (de menor a mayor ID) y despues su stock. Todo con FOR UPDATE
    --    (tambien la busqueda en DETALLE_COMPRA) para no abrir una foto de
    --    lectura antes de tener los candados.
    bloqueo_productos: LOOP
        SET V_SIGUIENTE = NULL;
        SELECT MIN(DC.ID_PRODUCTO) INTO V_SIGUIENTE
          FROM DETALLE_COMPRA DC
         WHERE DC.ID_COMPRA = P_ID_COMPRA
           AND DC.ID_PRODUCTO > V_PRODUCTO_BLOQUEO
           FOR UPDATE;
        IF V_SIGUIENTE IS NULL THEN
            LEAVE bloqueo_productos;
        END IF;
        SELECT COUNT(*) INTO V_BLOQUEO
          FROM PRODUCTOS WHERE ID_PRODUCTO = V_SIGUIENTE FOR UPDATE;
        SET V_PRODUCTO_BLOQUEO = V_SIGUIENTE;
    END LOOP bloqueo_productos;

    SET V_PRODUCTO_BLOQUEO = 0;
    bloqueo_inventario: LOOP
        SET V_SIGUIENTE = NULL;
        SELECT MIN(DC.ID_PRODUCTO) INTO V_SIGUIENTE
          FROM DETALLE_COMPRA DC
         WHERE DC.ID_COMPRA = P_ID_COMPRA
           AND DC.ID_PRODUCTO > V_PRODUCTO_BLOQUEO
           FOR UPDATE;
        IF V_SIGUIENTE IS NULL THEN
            LEAVE bloqueo_inventario;
        END IF;
        SELECT COUNT(*) INTO V_BLOQUEO
          FROM INVENTARIO WHERE ID_PRODUCTO = V_SIGUIENTE FOR UPDATE;
        SET V_PRODUCTO_BLOQUEO = V_SIGUIENTE;
    END LOOP bloqueo_inventario;

    -- 1. El empleado que cancela debe existir
    IF NOT EXISTS (SELECT 1 FROM EMPLEADOS WHERE ID_EMPLEADO = P_ID_EMPLEADO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO EXISTE.';
        LEAVE proc_label;
    END IF;

    -- 2. La compra debe existir
    SELECT ID_EMPLEADO, ESTADO INTO V_ID_EMPLEADO_COMPRA, V_ESTADO
    FROM COMPRAS WHERE ID_COMPRA = P_ID_COMPRA;

    IF V_ID_EMPLEADO_COMPRA IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA COMPRA NO EXISTE.';
        LEAVE proc_label;
    END IF;

    -- 3. Solo quien hizo la compra puede cancelarla
    IF V_ID_EMPLEADO_COMPRA <> P_ID_EMPLEADO THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO COINCIDE CON EL DE LA COMPRA.';
        LEAVE proc_label;
    END IF;

    -- 4. Solo se cancela una compra que siga ABIERTA
    IF V_ESTADO <> 'ABIERTA' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA COMPRA NO ESTA ABIERTA (YA FUE RECIBIDA, CANCELADA O DEVUELTA).';
        LEAVE proc_label;
    END IF;

    -- 5. No se cancela una compra con pagos registrados (antes anulelos
    --    con SP_ANULAR_PAGO_COMPRA, mas abajo en este mismo archivo; asi nunca
    --    se queda dinero colgado)
    IF EXISTS (SELECT 1 FROM PAGOS_COMPRA WHERE ID_COMPRA = P_ID_COMPRA) THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: LA COMPRA TIENE PAGOS REGISTRADOS; ANULELOS ANTES DE CANCELAR.';
        LEAVE proc_label;
    END IF;

    -- 6. La mercancia debe seguir en el almacen: si algun producto ya se
    --    consumo en ventas no hay stock para devolver (se revisa todo ANTES
    --    de tocar nada, asi un rechazo no deja cambios a medias)
    IF EXISTS (
        SELECT 1 FROM DETALLE_COMPRA DC
        LEFT JOIN INVENTARIO I ON I.ID_PRODUCTO = DC.ID_PRODUCTO
        WHERE DC.ID_COMPRA = P_ID_COMPRA
          AND IFNULL(I.STOCK_ACTUAL, 0) < DC.CANTIDAD
    ) THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: NO SE PUEDE CANCELAR: EL STOCK ACTUAL NO ALCANZA PARA REVERTIR (YA HUBO VENTAS DE ESA MERCANCIA).';
        LEAVE proc_label;
    END IF;

    -- 7. Bitacora: la SALIDA de cada producto
    INSERT INTO MOVIMIENTOS_INVENTARIO (ID_PRODUCTO, ID_EMPLEADO, TIPO_MOVIMIENTO, CANTIDAD, OBSERVACION)
    SELECT DC.ID_PRODUCTO, P_ID_EMPLEADO, 'SALIDA', DC.CANTIDAD, CONCAT('Compra cancelada ID: ', P_ID_COMPRA)
    FROM DETALLE_COMPRA DC
    WHERE DC.ID_COMPRA = P_ID_COMPRA;

    -- 8. Bajar el stock (el detalle no se borra: queda como evidencia)
    UPDATE INVENTARIO I
    JOIN DETALLE_COMPRA DC ON DC.ID_PRODUCTO = I.ID_PRODUCTO
    SET I.STOCK_ACTUAL = I.STOCK_ACTUAL - DC.CANTIDAD
    WHERE DC.ID_COMPRA = P_ID_COMPRA;

    -- 9. Historial del producto con el stock antes y despues (UNA fila)
    INSERT INTO HISTORIAL_MOVIMIENTOS_PRODUCTO (
        ID_PRODUCTO, TIPO_MOVIMIENTO, CANTIDAD, STOCK_ANTERIOR, STOCK_NUEVO, OBSERVACION
    )
    SELECT DC.ID_PRODUCTO, 'SALIDA', DC.CANTIDAD,
           I.STOCK_ACTUAL + DC.CANTIDAD, I.STOCK_ACTUAL,
           CONCAT('Compra cancelada ID: ', P_ID_COMPRA)
    FROM DETALLE_COMPRA DC
    JOIN INVENTARIO I ON I.ID_PRODUCTO = DC.ID_PRODUCTO
    WHERE DC.ID_COMPRA = P_ID_COMPRA;

    -- 10. Cerrar la compra (el candado interno avisa al trigger de validacion
    --     de que esta cancelacion viene de un SP y no de un UPDATE a pelo)
    SET @COMPRAS_INTERNO = 1;
    UPDATE COMPRAS SET ESTADO = 'CANCELADA' WHERE ID_COMPRA = P_ID_COMPRA;
    SET @COMPRAS_INTERNO = 0;


    IF V_PROPIA_TRANSACCION = 1 THEN
        COMMIT;
    END IF;

    SELECT CONCAT('EXITO: COMPRA #', P_ID_COMPRA, ' CANCELADA Y MERCANCIA REVERTIDA.') AS MENSAJE;
END //
DELIMITER ;

-- ---- 22_SP_AGREGAR_DETALLE_COMPRA (19- COMPRAS.sql, lineas 1693-1843) ----
DELIMITER //
DROP PROCEDURE IF EXISTS 22_SP_AGREGAR_DETALLE_COMPRA ;
/*
22_SP_AGREGAR_DETALLE_COMPRA
Agrega un producto a una compra que ya esta abierta.
Revisa que la compra exista y este ABIERTA, que el producto exista,
que la cantidad y el precio sean
positivos y que el producto no este repetido; si algo falla no guarda nada.
(05/12/2026) Antes del INSERT bloquea la fila del producto (PRODUCTOS) y
despues la de su stock (INVENTARIO) con FOR UPDATE, siempre en ese orden.
Sin esto, el INSERT tomaba un candado compartido sobre PRODUCTOS (por la FK),
TR_ACTUALIZAR_STOCK_COMPRA esperaba INVENTARIO y TR_ACTUALIZAR_COSTO_COMPRA
necesitaba subir ese candado a exclusivo para escribir P_COMPRA: dos compras
del mismo producto se trababan entre si (Deadlock 1213) y una se perdia.
Ahora las compras del mismo producto hacen fila en vez de trabarse. Con
innodb_snapshot_isolation, la que espero detras de otra que si guardo recibe
el ERROR 1020 (su foto quedo vieja) y compras.cpp reintenta la factura entera.
*/
CREATE PROCEDURE 22_SP_AGREGAR_DETALLE_COMPRA(
    IN P_ID_COMPRA INT,
    IN P_ID_PRODUCTO INT,
    IN P_CANTIDAD INT,
    IN P_PRECIO DECIMAL(10, 2)
)
proc_label: BEGIN
    DECLARE V_PROPIA_TRANSACCION INT DEFAULT 0;
    -- (11/10/2026) ITBIS por línea con tasa vigente.
    -- (13/10/2026) P_PRECIO es el DE FACTURA (con ITBIS): se descuenta.
    DECLARE V_TASA_TXT VARCHAR(100);
    DECLARE V_TASA DECIMAL(5, 2);
    DECLARE V_ITBIS DECIMAL(10, 2);
    DECLARE V_BRUTO_LINEA DECIMAL(12, 2);
    DECLARE V_PRECIO_NETO DECIMAL(10, 2);
    -- (21/11/2026) Exento de ITBIS: si el producto lo esta, el precio escrito
    -- ES el neto (el suplidor no cobra impuesto) y no se desglosa nada.
    DECLARE V_EXENTO TINYINT(1) DEFAULT 0;
    -- (05/12/2026) Destino de los SELECT ... FOR UPDATE (solo bloquean; el
    -- INTO evita devolverle un result set extra a la app).
    DECLARE V_BLOQUEO INT;
    -- Transaccion propia: si nadie la abrio antes, la abre y la cierra este
    -- SP; si venimos de adentro de otra (llamada anidada o cierre de caja),
    -- no la toca y cualquier error se propaga para que el que llama decida.
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF V_PROPIA_TRANSACCION = 1 THEN
            ROLLBACK;
        END IF;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET V_PROPIA_TRANSACCION = 1;
    END IF;
    -- 1. VALIDACIONES DE INTEGRIDAD
    IF NOT EXISTS (SELECT 1 FROM COMPRAS WHERE ID_COMPRA = P_ID_COMPRA) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA COMPRA NO EXISTE.';
        LEAVE proc_label;
    END IF;

    IF (SELECT ESTADO FROM COMPRAS WHERE ID_COMPRA = P_ID_COMPRA) <> 'ABIERTA' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA COMPRA NO ESTA ABIERTA (YA FUE RECIBIDA, CANCELADA O DEVUELTA).';
        LEAVE proc_label;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PRODUCTO NO EXISTE.';
        LEAVE proc_label;
    END IF;

    -- (21/11/2026) Exencion del producto: decide si el precio escrito es neto.
    SELECT IFNULL(EXENTO_ITBIS, 0) INTO V_EXENTO
      FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO;

    IF IFNULL((SELECT ESTADO FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO), 'INACTIVO') <> 'ACTIVO' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PRODUCTO NO ESTA ACTIVO.';
        LEAVE proc_label;
    END IF;

    IF P_CANTIDAD <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: CANTIDAD INVALIDA.';
        LEAVE proc_label;
    END IF;

    IF P_PRECIO <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: PRECIO INVALIDA.';
        LEAVE proc_label;
    END IF;

    IF EXISTS (SELECT 1 FROM DETALLE_COMPRA WHERE ID_COMPRA = P_ID_COMPRA AND ID_PRODUCTO = P_ID_PRODUCTO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: PRODUCTO YA AGREGADO.';
        LEAVE proc_label;
    END IF;

    -- 2. INSERCIÓN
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
    -- (21/11/2026) Producto exento: el precio escrito ES el neto y no hay ITBIS
    -- que desglosar. La factura del suplidor de un exento no trae impuesto, asi
    -- que desglosar como si lo trajera inventaria un credito fiscal inexistente.
    IF V_EXENTO = 1 THEN
        SET V_PRECIO_NETO = P_PRECIO;
        SET V_ITBIS = 0.00;
    ELSE
        -- (13/10/2026) La factura del suplidor trae ITBIS incluido: se descuenta.
        SET V_BRUTO_LINEA = P_CANTIDAD * P_PRECIO;
        -- (15/10/2026) El ITBIS absorbe el redondeo: el TOTAL siempre cuadra
        -- al centavo con la factura del suplidor.
        SET V_PRECIO_NETO = ROUND((V_BRUTO_LINEA - ROUND(V_BRUTO_LINEA * V_TASA / (100 + V_TASA), 2)) / P_CANTIDAD, 2);
        SET V_ITBIS = ROUND(V_BRUTO_LINEA - P_CANTIDAD * V_PRECIO_NETO, 2);
    END IF;
    -- (05/12/2026) Orden fijo de candados: PRODUCTOS -> INVENTARIO. Los
    -- triggers de alta escriben esas dos filas; tomarlas aca en exclusivo y
    -- siempre en el mismo orden hace que otra compra del mismo producto espere
    -- su turno en vez de trabarse (antes: candado compartido por la FK que
    -- despues TR_ACTUALIZAR_COSTO_COMPRA tenia que subir a exclusivo).
    -- COUNT(*) en INVENTARIO: el producto puede no tener fila todavia (el
    -- trigger la crea) y asi el SELECT nunca queda sin datos.
    SELECT ID_PRODUCTO INTO V_BLOQUEO
      FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO FOR UPDATE;
    SELECT COUNT(*) INTO V_BLOQUEO
      FROM INVENTARIO WHERE ID_PRODUCTO = P_ID_PRODUCTO FOR UPDATE;
    INSERT INTO DETALLE_COMPRA (ID_COMPRA, ID_PRODUCTO, CANTIDAD, PRECIO_UNITARIO, MONTO_ITBIS)
    VALUES (P_ID_COMPRA, P_ID_PRODUCTO, P_CANTIDAD, V_PRECIO_NETO, V_ITBIS);


    IF V_PROPIA_TRANSACCION = 1 THEN
        COMMIT;
    END IF;

    -- 3. Aviso de margen: si este precio de compra ya alcanza (o pasa)
    --    el precio de venta, se esta comprando a perdida o sin margen
    IF V_PRECIO_NETO >= (SELECT PRECIO FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO) THEN
        SELECT 'EXITO: PRODUCTO AGREGADO (ADVERTENCIA: PRECIO DE COMPRA IGUAL O MAYOR AL DE VENTA).' AS MENSAJE;
    ELSE
        SELECT 'EXITO: PRODUCTO AGREGADO.' AS MENSAJE;
    END IF;
END //
DELIMITER ;

-- ---- SP_QUITAR_DETALLE_COMPRA (19- COMPRAS.sql, lineas 1844-1932) ----
DELIMITER //
DROP PROCEDURE IF EXISTS SP_QUITAR_DETALLE_COMPRA ;
/*
SP_QUITAR_DETALLE_COMPRA
Quita un producto de una compra que sigue ABIERTA: regresa su stock,
anota la SALIDA y recalcula el TOTAL. Revisa que el producto este en la
compra y que el stock alcance; los efectos los hacen los triggers de
DELETE, asi que tambien valen con un DELETE directo.
(05/12/2026) Lo primero que hace es bloquear con FOR UPDATE la fila del
producto (PRODUCTOS) y despues la de su stock (INVENTARIO), el mismo orden que
22_SP_AGREGAR_DETALLE_COMPRA. Los triggers de DELETE escriben INVENTARIO y
despues PRODUCTOS: al reves que una factura nueva del mismo producto, y si
coincidian se trababan (Deadlock 1213) y quitar la linea fallaba sin
reintento. Ahora espera su turno.
*/
CREATE PROCEDURE SP_QUITAR_DETALLE_COMPRA(
    IN P_ID_COMPRA INT,
    IN P_ID_PRODUCTO INT
)
proc_label: BEGIN
    DECLARE V_PROPIA_TRANSACCION INT DEFAULT 0;
    DECLARE V_ID_DETALLE INT;
    DECLARE V_CANTIDAD INT;
    DECLARE V_ESTADO VARCHAR(20);
    -- (05/12/2026) Destino de los SELECT ... FOR UPDATE (solo bloquean).
    DECLARE V_BLOQUEO INT;
    -- Transaccion propia: si nadie la abrio antes, la abre y la cierra este
    -- SP; si venimos de adentro de otra (llamada anidada o cierre de caja),
    -- no la toca y cualquier error se propaga para que el que llama decida.
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF V_PROPIA_TRANSACCION = 1 THEN
            ROLLBACK;
        END IF;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET V_PROPIA_TRANSACCION = 1;
    END IF;

    -- 0. (05/12/2026) Orden fijo de candados: PRODUCTOS -> INVENTARIO, antes
    --    de cualquier lectura normal (COUNT(*): siempre devuelve una fila).
    SELECT COUNT(*) INTO V_BLOQUEO
      FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO FOR UPDATE;
    SELECT COUNT(*) INTO V_BLOQUEO
      FROM INVENTARIO WHERE ID_PRODUCTO = P_ID_PRODUCTO FOR UPDATE;

    -- 1. El producto debe estar en la compra
    SELECT DC.ID_DETALLE_COMPRA, DC.CANTIDAD, C.ESTADO
      INTO V_ID_DETALLE, V_CANTIDAD, V_ESTADO
      FROM DETALLE_COMPRA DC
      JOIN COMPRAS C ON C.ID_COMPRA = DC.ID_COMPRA
     WHERE DC.ID_COMPRA = P_ID_COMPRA
       AND DC.ID_PRODUCTO = P_ID_PRODUCTO;

    IF V_ID_DETALLE IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PRODUCTO NO ESTA EN ESTA COMPRA.';
        LEAVE proc_label;
    END IF;

    -- 2. Solo de una compra ABIERTA (los triggers lo re-aplican)
    IF V_ESTADO <> 'ABIERTA' THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: LA COMPRA NO ESTA ABIERTA (YA FUE RECIBIDA, CANCELADA O DEVUELTA).';
        LEAVE proc_label;
    END IF;

    -- 3. Stock alcanzante: la linea se va del inventario
    IF IFNULL((SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = P_ID_PRODUCTO), 0) < V_CANTIDAD THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: EL STOCK ACTUAL NO ALCANZA PARA QUITAR ESTE PRODUCTO (YA HUBO VENTAS DE ESA MERCANCIA).';
        LEAVE proc_label;
    END IF;

    -- 4. Borrar el detalle dispara los triggers de DELETE
    DELETE FROM DETALLE_COMPRA
     WHERE ID_DETALLE_COMPRA = V_ID_DETALLE;


    IF V_PROPIA_TRANSACCION = 1 THEN
        COMMIT;
    END IF;

    SELECT CONCAT('EXITO: PRODUCTO #', P_ID_PRODUCTO,
                  ' QUITADO DE LA COMPRA #', P_ID_COMPRA, '.') AS MENSAJE;
END //
DELIMITER ;

-- ---- SP_MODIFICAR_LINEA_COMPRA (19- COMPRAS.sql, lineas 1934-2083) ----
DELIMITER //
DROP PROCEDURE IF EXISTS SP_MODIFICAR_LINEA_COMPRA ;
/*
SP_MODIFICAR_LINEA_COMPRA
Cambia la cantidad o el precio de un producto que ya esta dentro de una
compra ABIERTA. Como las lineas no se pueden editar a pelo (esta el trigger
TR_BLOQUEAR_UPDATE_DETALLE_COMPRA), aqui se borra la linea vieja y se escribe
la nueva: el stock y el TOTAL los reajustan solos los mismos triggers del
alta y de la baja, y ademas queda el movimiento en el historial.
El stock tiene que alcanzar para devolver la linea vieja, igual que para
quitarla con SP_QUITAR_DETALLE_COMPRA.
(05/12/2026) Lo primero que hace es bloquear con FOR UPDATE la fila del
producto (PRODUCTOS) y despues la de su stock (INVENTARIO), el mismo orden que
22_SP_AGREGAR_DETALLE_COMPRA. Borrar la linea vieja escribia INVENTARIO y
despues PRODUCTOS: al reves que una factura nueva del mismo producto, y si
coincidian se trababan (Deadlock 1213) y la edicion fallaba sin reintento.
Ahora espera su turno.
*/
CREATE PROCEDURE SP_MODIFICAR_LINEA_COMPRA(
    IN P_ID_COMPRA INT,
    IN P_ID_PRODUCTO INT,
    IN P_CANTIDAD INT,
    IN P_PRECIO DECIMAL(10, 2)
)
proc_label: BEGIN
    DECLARE V_PROPIA_TRANSACCION INT DEFAULT 0;
    DECLARE V_ID_DETALLE INT;
    DECLARE V_ESTADO VARCHAR(20);
    -- (11/10/2026) ITBIS por línea con tasa vigente.
    -- (13/10/2026) P_PRECIO es el DE FACTURA (con ITBIS): se descuenta.
    DECLARE V_TASA_TXT VARCHAR(100);
    DECLARE V_TASA DECIMAL(5, 2);
    DECLARE V_ITBIS DECIMAL(10, 2);
    DECLARE V_BRUTO_LINEA DECIMAL(12, 2);
    DECLARE V_PRECIO_NETO DECIMAL(10, 2);
    -- (21/11/2026) Exento de ITBIS: si el producto lo esta, el precio escrito
    -- ES el neto (el suplidor no cobra impuesto) y no se desglosa nada.
    DECLARE V_EXENTO TINYINT(1) DEFAULT 0;
    -- (05/12/2026) Destino de los SELECT ... FOR UPDATE (solo bloquean).
    DECLARE V_BLOQUEO INT;
    -- Transaccion propia: si nadie la abrio antes, la abre y la cierra este
    -- SP; si venimos de adentro de otra (llamada anidada o cierre de caja),
    -- no la toca y cualquier error se propaga para que el que llama decida.
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF V_PROPIA_TRANSACCION = 1 THEN
            ROLLBACK;
        END IF;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET V_PROPIA_TRANSACCION = 1;
    END IF;

    -- 0. (05/12/2026) Orden fijo de candados: PRODUCTOS -> INVENTARIO, antes
    --    de cualquier lectura normal (COUNT(*): siempre devuelve una fila).
    SELECT COUNT(*) INTO V_BLOQUEO
      FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO FOR UPDATE;
    SELECT COUNT(*) INTO V_BLOQUEO
      FROM INVENTARIO WHERE ID_PRODUCTO = P_ID_PRODUCTO FOR UPDATE;

    -- 1. El producto debe estar en una compra que siga ABIERTA
    SELECT DC.ID_DETALLE_COMPRA, C.ESTADO
      INTO V_ID_DETALLE, V_ESTADO
      FROM DETALLE_COMPRA DC
      JOIN COMPRAS C ON C.ID_COMPRA = DC.ID_COMPRA
     WHERE DC.ID_COMPRA = P_ID_COMPRA
       AND DC.ID_PRODUCTO = P_ID_PRODUCTO;

    IF V_ID_DETALLE IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PRODUCTO NO ESTA EN ESTA COMPRA.';
        LEAVE proc_label;
    END IF;

    IF V_ESTADO <> 'ABIERTA' THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: LA COMPRA NO ESTA ABIERTA (YA FUE RECIBIDA, CANCELADA O DEVUELTA).';
        LEAVE proc_label;
    END IF;

    -- 2. Los valores nuevos tienen que ser validos
    IF P_CANTIDAD <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: CANTIDAD INVALIDA.';
        LEAVE proc_label;
    END IF;

    IF P_PRECIO <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: PRECIO INVALIDA.';
        LEAVE proc_label;
    END IF;

    -- 3. El producto debe seguir ACTIVO
    IF IFNULL((SELECT ESTADO FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO), 'INACTIVO') <> 'ACTIVO' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PRODUCTO NO ESTA ACTIVO.';
        LEAVE proc_label;
    END IF;

    -- (21/11/2026) Exencion del producto: decide si el precio escrito es neto.
    SELECT IFNULL(EXENTO_ITBIS, 0) INTO V_EXENTO
      FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO;

    -- 4. Se va la linea vieja: regresa el stock y recalcula el TOTAL
    DELETE FROM DETALLE_COMPRA WHERE ID_DETALLE_COMPRA = V_ID_DETALLE;

    -- 5. Entra la linea nueva: vuelve a sumar stock y TOTAL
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
    -- (21/11/2026) Producto exento: el precio escrito ES el neto, sin ITBIS que
    -- desglosar (misma regla que el alta de linea).
    IF V_EXENTO = 1 THEN
        SET V_PRECIO_NETO = P_PRECIO;
        SET V_ITBIS = 0.00;
    ELSE
        -- (13/10/2026) La factura del suplidor trae ITBIS incluido: se descuenta.
        SET V_BRUTO_LINEA = P_CANTIDAD * P_PRECIO;
        -- (15/10/2026) El ITBIS absorbe el redondeo: el TOTAL siempre cuadra
        -- al centavo con la factura del suplidor.
        SET V_PRECIO_NETO = ROUND((V_BRUTO_LINEA - ROUND(V_BRUTO_LINEA * V_TASA / (100 + V_TASA), 2)) / P_CANTIDAD, 2);
        SET V_ITBIS = ROUND(V_BRUTO_LINEA - P_CANTIDAD * V_PRECIO_NETO, 2);
    END IF;
    INSERT INTO DETALLE_COMPRA (ID_COMPRA, ID_PRODUCTO, CANTIDAD, PRECIO_UNITARIO, MONTO_ITBIS)
    VALUES (P_ID_COMPRA, P_ID_PRODUCTO, P_CANTIDAD, V_PRECIO_NETO, V_ITBIS);


    IF V_PROPIA_TRANSACCION = 1 THEN
        COMMIT;
    END IF;

    -- 6. Aviso de margen, igual que al agregar
    IF V_PRECIO_NETO >= (SELECT PRECIO FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO) THEN
        SELECT 'EXITO: LINEA MODIFICADA (ADVERTENCIA: PRECIO DE COMPRA IGUAL O MAYOR AL DE VENTA).' AS MENSAJE;
    ELSE
        SELECT 'EXITO: LINEA MODIFICADA.' AS MENSAJE;
    END IF;
END //
DELIMITER ;

-- ---- TR_PROCESAR_DEVOLUCION_COMPRA (19- COMPRAS.sql, lineas 2505-2625) ----
DELIMITER //
DROP TRIGGER IF EXISTS TR_PROCESAR_DEVOLUCION_COMPRA ;
/*
TR_PROCESAR_DEVOLUCION_COMPRA
Cuando una devolucion pasa de PENDIENTE a PROCESADA: valida que la compra
sigue RECIBIDA y que el stock alcanza (si no, todo falla sin cambios),
baja el stock, anota la SALIDA en movimientos, escribe UNA fila de
historial con el stock antes y despues, y baja el TOTAL de la compra; si
el TOTAL llega a 0 la compra queda DEVUELTA. RECHAZADA no toca nada.
Tambien se aplica si alguien cambia el estado con un UPDATE directo.
(06/12/2026) Lo primero que hace al procesar es bloquear con FOR UPDATE la
fila del producto en PRODUCTOS y despues la de INVENTARIO, el mismo orden que
22_SP_AGREGAR_DETALLE_COMPRA. Antes bajaba INVENTARIO y despues la bitacora
tocaba PRODUCTOS (por la FK): con una factura nueva del mismo producto se
trababan (Deadlock 1213) y la devolucion fallaba sin reintento. Ahora espera
su turno. Caso 7 de db/test-compras-cierre-atomico.sh.
*/
CREATE TRIGGER TR_PROCESAR_DEVOLUCION_COMPRA
AFTER UPDATE ON DEVOLUCION_COMPRA
FOR EACH ROW
BEGIN
    DECLARE V_ID_COMPRA INT;
    DECLARE V_ID_PRODUCTO INT;
    DECLARE V_ESTADO_COMPRA VARCHAR(20);
    DECLARE V_STOCK_ANTES INT;
    DECLARE V_TOTAL_ACTUAL DECIMAL(10, 2);
    -- (06/12/2026) Destino de los SELECT ... FOR UPDATE (solo bloquean).
    DECLARE V_BLOQUEO INT;

    -- P11C (07/10/2026): el paso 4 prende @COMPRAS_INTERNO; si el UPDATE
    -- de TOTAL falla, apagar la bandera antes de propagar (las variables
    -- de usuario no se revierten con ROLLBACK).
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        SET @COMPRAS_INTERNO = 0;
        RESIGNAL;
    END;

    IF NEW.ESTADO = 'PROCESADA' AND OLD.ESTADO = 'PENDIENTE' THEN

        -- 0. (06/12/2026) Orden fijo de candados: PRODUCTOS -> INVENTARIO,
        --    igual que 22_SP_AGREGAR_DETALLE_COMPRA, antes de cualquier
        --    lectura normal (la busqueda del producto tambien es FOR UPDATE).
        SELECT DC.ID_PRODUCTO INTO V_ID_PRODUCTO
          FROM DETALLE_COMPRA DC
         WHERE DC.ID_DETALLE_COMPRA = NEW.ID_DETALLE_COMPRA
           FOR UPDATE;
        SELECT COUNT(*) INTO V_BLOQUEO
          FROM PRODUCTOS WHERE ID_PRODUCTO = V_ID_PRODUCTO FOR UPDATE;
        SELECT COUNT(*) INTO V_BLOQUEO
          FROM INVENTARIO WHERE ID_PRODUCTO = V_ID_PRODUCTO FOR UPDATE;

        -- Datos del detalle que se devuelve
        SELECT DC.ID_COMPRA, DC.ID_PRODUCTO
          INTO V_ID_COMPRA, V_ID_PRODUCTO
          FROM DETALLE_COMPRA DC
         WHERE DC.ID_DETALLE_COMPRA = NEW.ID_DETALLE_COMPRA;

        -- La compra debe seguir RECIBIDA
        SELECT ESTADO INTO V_ESTADO_COMPRA
          FROM COMPRAS WHERE ID_COMPRA = V_ID_COMPRA;

        IF V_ESTADO_COMPRA <> 'RECIBIDA' THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA COMPRA NO ESTA RECIBIDA; NO SE PUEDE PROCESAR LA DEVOLUCION.';
        END IF;

        -- El stock tiene que alcanzar (si alguien ya se lo vendio, no hay)
        SET V_STOCK_ANTES = IFNULL((
            SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = V_ID_PRODUCTO
        ), 0);

        IF V_STOCK_ANTES < NEW.CANTIDAD THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: EL STOCK ACTUAL NO ALCANZA PARA DEVOLVER (YA HUBO VENTAS DE ESA MERCANCIA).';
        END IF;

        -- El subtotal nunca puede pasarse del total (candado ante UPDATE directo)
        SELECT TOTAL INTO V_TOTAL_ACTUAL
          FROM COMPRAS WHERE ID_COMPRA = V_ID_COMPRA;

        IF NEW.SUBTOTAL_DEVUELTO > V_TOTAL_ACTUAL THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: EL SUBTOTAL DE LA DEVOLUCION EXCEDE EL TOTAL DE LA COMPRA.';
        END IF;

        -- 1. Baja el stock
        UPDATE INVENTARIO
           SET STOCK_ACTUAL = STOCK_ACTUAL - NEW.CANTIDAD
         WHERE ID_PRODUCTO = V_ID_PRODUCTO;

        -- 2. Bitacora: la SALIDA hacia el proveedor
        INSERT INTO MOVIMIENTOS_INVENTARIO
            (ID_PRODUCTO, ID_EMPLEADO, TIPO_MOVIMIENTO, CANTIDAD, OBSERVACION)
        VALUES
            (V_ID_PRODUCTO, NEW.ID_EMPLEADO, 'SALIDA', NEW.CANTIDAD,
             CONCAT('Devolucion a proveedor ID: ', NEW.ID_DEVOLUCION_COMPRA));

        -- 3. Historial UNA fila con el stock antes y despues
        INSERT INTO HISTORIAL_MOVIMIENTOS_PRODUCTO
            (ID_PRODUCTO, TIPO_MOVIMIENTO, CANTIDAD, STOCK_ANTERIOR, STOCK_NUEVO, OBSERVACION)
        VALUES
            (V_ID_PRODUCTO, 'DEVOLUCION', NEW.CANTIDAD, V_STOCK_ANTES, V_STOCK_ANTES - NEW.CANTIDAD,
             CONCAT('Devolucion a proveedor ID: ', NEW.ID_DEVOLUCION_COMPRA));

        -- 4. Baja el TOTAL de la compra (el detalle queda como evidencia).
        --    El candado interno avisa a TR_VALIDAR_ACTUALIZACION_COMPRA de
        --    que este cambio de TOTAL viene de la devolucion y no a pelo.
        SET @COMPRAS_INTERNO = 1;
        UPDATE COMPRAS
           SET TOTAL = TOTAL - NEW.SUBTOTAL_DEVUELTO
         WHERE ID_COMPRA = V_ID_COMPRA;
        SET @COMPRAS_INTERNO = 0;

        -- 5. Si se devolvio todo, la compra queda DEVUELTA
        UPDATE COMPRAS
           SET ESTADO = 'DEVUELTA'
         WHERE ID_COMPRA = V_ID_COMPRA AND TOTAL <= 0;
    END IF;
END //
DELIMITER ;

-- ---- SP_CANCELAR_VENTA (21- VENTAS.sql, lineas 117-285) ----
DELIMITER //
DROP PROCEDURE IF EXISTS SP_CANCELAR_VENTA ;
/*
SP_CANCELAR_VENTA
Cancela una venta que sigue en proceso y le regresa todo el stock.
Valida que el empleado sea el dueño de la venta y que no tenga pagos;
si todo esta bien devuelve las unidades al inventario, deja el movimiento
de ENTRADA en la bitacora, anota la reposicion en el historial del producto
y deja la venta en estado CANCELADA.
NOTA (Parte 4, 07/10/2026): la cancelacion es una cadena de 5 pasos
que se ejecutan juntos - (3) valida que NO tenga pagos (si tiene, antes
va SP_ANULAR_PAGO), (4) repone el stock, (5) deja ENTRADA en la bitacora,
(6) anota la reposicion en HISTORIAL_MOVIMIENTOS_PRODUCTO y (7) cierra
con la bandera @VENTAS_INTERNO. El paso 3 duplica la regla del candado
TR_VALIDAR_ACTUALIZACION_VENTA pero con mensaje amigable (el candado
tambien exige bandera + EN_PROCESO + cero pagos). Ojo: reponer stock
puede disparar la alerta de stock minimo del trigger del archivo 17.
Es la unica puerta a estado CANCELADA; una venta CANCELADA no tiene
vuelta (candado) y sus pagos quedan blindados por
TR_VALIDAR_BORRADO_PAGO / TR_VALIDAR_UPDATE_PAGO.
P11 (07/10/2026): EXIT HANDLER FOR SQLEXCEPTION apaga la bandera
si algo falla despues de levantarla (ver hallazgo Parte 3).
(06/12/2026) Lo primero que hace es bloquear con FOR UPDATE las filas de
PRODUCTOS de todos los productos de la venta (de menor a mayor ID) y despues
las de INVENTARIO, el mismo orden que 22_SP_AGREGAR_DETALLE_COMPRA. Antes
reponia INVENTARIO y despues la bitacora tocaba PRODUCTOS (por la FK): al
reves que una factura de compra nueva del mismo producto, y si coincidian se
trababan (Deadlock 1213) y la cancelacion fallaba sin reintento. Ahora espera
su turno. Los candados van antes de cualquier lectura normal (sin foto vieja:
ERROR 1020 con innodb_snapshot_isolation). Caso 7 de
db/test-compras-cierre-atomico.sh.
*/
CREATE PROCEDURE SP_CANCELAR_VENTA(
    IN P_ID_VENTA INT,
    IN P_ID_EMPLEADO INT
)
proc_label: BEGIN
    DECLARE V_ID_VENTA_EMPLEADO INT;
    DECLARE V_ESTADO VARCHAR(20);
    -- P11 (07/10/2026): si algo falla despues de levantar la bandera,
    -- se apaga aqui antes de propagar el error.
    -- V1 (09/10/2026, patron fase I como SP_CANCELAR_COMPRA): 3 escrituras
    -- atadas + FOR UPDATE contra doble cancel concurrente.
    -- DECLARE EXIT HANDLER FOR SQLEXCEPTION
    -- BEGIN
    --     SET @VENTAS_INTERNO = 0;
    --     RESIGNAL;
    -- END;
    DECLARE V_PROPIA_TRANSACCION INT DEFAULT 0;
    -- (06/12/2026) Recorrido de los productos de la venta para bloquearlos en
    -- orden (V_BLOQUEO solo recibe el INTO: no se devuelve un result set extra).
    DECLARE V_BLOQUEO INT;
    DECLARE V_PRODUCTO_BLOQUEO INT DEFAULT 0;
    DECLARE V_SIGUIENTE INT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF V_PROPIA_TRANSACCION = 1 THEN
            ROLLBACK;
        END IF;
        SET @VENTAS_INTERNO = 0;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET V_PROPIA_TRANSACCION = 1;
    END IF;

    -- 0. (06/12/2026) Orden fijo de candados: PRODUCTOS -> INVENTARIO, igual
    --    que 22_SP_AGREGAR_DETALLE_COMPRA. Primero todos los productos de la
    --    venta (de menor a mayor ID) y despues su stock. Todo con FOR UPDATE
    --    (tambien la busqueda en DETALLES_VENTA) para no abrir una foto de
    --    lectura antes de tener los candados.
    bloqueo_productos: LOOP
        SET V_SIGUIENTE = NULL;
        SELECT MIN(DV.ID_PRODUCTO) INTO V_SIGUIENTE
          FROM DETALLES_VENTA DV
         WHERE DV.ID_VENTA = P_ID_VENTA
           AND DV.ID_PRODUCTO > V_PRODUCTO_BLOQUEO
           FOR UPDATE;
        IF V_SIGUIENTE IS NULL THEN
            LEAVE bloqueo_productos;
        END IF;
        SELECT COUNT(*) INTO V_BLOQUEO
          FROM PRODUCTOS WHERE ID_PRODUCTO = V_SIGUIENTE FOR UPDATE;
        SET V_PRODUCTO_BLOQUEO = V_SIGUIENTE;
    END LOOP bloqueo_productos;

    SET V_PRODUCTO_BLOQUEO = 0;
    bloqueo_inventario: LOOP
        SET V_SIGUIENTE = NULL;
        SELECT MIN(DV.ID_PRODUCTO) INTO V_SIGUIENTE
          FROM DETALLES_VENTA DV
         WHERE DV.ID_VENTA = P_ID_VENTA
           AND DV.ID_PRODUCTO > V_PRODUCTO_BLOQUEO
           FOR UPDATE;
        IF V_SIGUIENTE IS NULL THEN
            LEAVE bloqueo_inventario;
        END IF;
        SELECT COUNT(*) INTO V_BLOQUEO
          FROM INVENTARIO WHERE ID_PRODUCTO = V_SIGUIENTE FOR UPDATE;
        SET V_PRODUCTO_BLOQUEO = V_SIGUIENTE;
    END LOOP bloqueo_inventario;

    -- 1. Validar que la venta exista y sea del empleado
    SELECT ID_EMPLEADO, ESTADO INTO V_ID_VENTA_EMPLEADO, V_ESTADO
    FROM VENTAS
    WHERE ID_VENTA = P_ID_VENTA
    FOR UPDATE;

    IF V_ID_VENTA_EMPLEADO IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA VENTA NO EXISTE.';
        LEAVE proc_label;
    END IF;

    IF V_ID_VENTA_EMPLEADO <> P_ID_EMPLEADO THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO COINCIDE CON EL DE LA VENTA.';
        LEAVE proc_label;
    END IF;

    -- 2. Solo se cancelan ventas abiertas
    IF V_ESTADO <> 'EN_PROCESO' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: SOLO SE PUEDEN CANCELAR VENTAS EN PROCESO.';
        LEAVE proc_label;
    END IF;

    -- 3. Si ya tiene pagos, primero hay que resolverlos afuera
    IF EXISTS (SELECT 1 FROM PAGOS WHERE ID_VENTA = P_ID_VENTA) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA VENTA TIENE PAGOS REGISTRADOS, NO SE PUEDE CANCELAR.';
        LEAVE proc_label;
    END IF;

    -- 4. Regresar el stock de cada producto
    UPDATE INVENTARIO I
    JOIN DETALLES_VENTA DV ON DV.ID_PRODUCTO = I.ID_PRODUCTO
    SET I.STOCK_ACTUAL = I.STOCK_ACTUAL + DV.CANTIDAD
    WHERE DV.ID_VENTA = P_ID_VENTA;

    -- 5. Anotar las entradas en la bitacora
    INSERT INTO MOVIMIENTOS_INVENTARIO (ID_PRODUCTO, ID_EMPLEADO, TIPO_MOVIMIENTO, CANTIDAD, OBSERVACION)
    SELECT DV.ID_PRODUCTO, P_ID_EMPLEADO, 'ENTRADA', DV.CANTIDAD, CONCAT('Venta cancelada ID: ', P_ID_VENTA)
    FROM DETALLES_VENTA DV
    WHERE DV.ID_VENTA = P_ID_VENTA;

    -- 6. Anotar la reposicion en el historial del producto (stock ya repuesto:
    --    STOCK_ANTERIOR es el actual menos lo que se acaba de devolver)
    INSERT INTO HISTORIAL_MOVIMIENTOS_PRODUCTO (
        ID_PRODUCTO, TIPO_MOVIMIENTO, CANTIDAD, STOCK_ANTERIOR, STOCK_NUEVO, OBSERVACION
    )
    SELECT DV.ID_PRODUCTO, 'ENTRADA', DV.CANTIDAD,
           I.STOCK_ACTUAL - DV.CANTIDAD, I.STOCK_ACTUAL,
           CONCAT('Venta cancelada ID: ', P_ID_VENTA)
    FROM DETALLES_VENTA DV
    JOIN INVENTARIO I ON I.ID_PRODUCTO = DV.ID_PRODUCTO
    WHERE DV.ID_VENTA = P_ID_VENTA;

    -- 7. Cerrar la venta (el candado interno avisa al trigger de validacion
    --    de que esta cancelacion viene de un SP y no de un UPDATE a pelo)
    SET @VENTAS_INTERNO = 1;
    UPDATE VENTAS SET ESTADO = 'CANCELADA' WHERE ID_VENTA = P_ID_VENTA;
    SET @VENTAS_INTERNO = 0;

    IF V_PROPIA_TRANSACCION = 1 THEN
        COMMIT;
    END IF;

    SELECT CONCAT('EXITO: VENTA #', P_ID_VENTA, ' CANCELADA Y STOCK RESTITUIDO.') AS MENSAJE;
END //
DELIMITER ;

-- ---- SP_REGISTRAR_DEVOLUCION (26- DEVOLUCIONES.sql, lineas 41-203) ----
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

DELIMITER ;

-- ---- TR_BLOQUEAR_CAMBIO_DEVOLUCION (26- DEVOLUCIONES.sql, lineas 339-414) ----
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

-- ---- TR_VALIDAR_CUOTA_DEVOLUCION (26- DEVOLUCIONES.sql, lineas 479-519) ----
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

-- ---- SP_DETALLES_VENDIDOS_PAGINADO (39- LECTURAS_VENTAS.sql, lineas 469-498) ----
DELIMITER //
/*
SP_DETALLES_VENDIDOS_PAGINADO
Una pagina de las lineas de ventas REALIZADAS, para elegir cual devolver.
*/
DROP PROCEDURE IF EXISTS SP_DETALLES_VENDIDOS_PAGINADO ;
CREATE PROCEDURE SP_DETALLES_VENDIDOS_PAGINADO(
    IN P_PAGINA     INT,
    IN P_POR_PAGINA INT
)
BEGIN
    DECLARE v_offset INT DEFAULT 0;

    IF P_PAGINA IS NULL OR P_PAGINA < 1 THEN
        SET P_PAGINA = 1;
    END IF;
    IF P_POR_PAGINA IS NULL OR P_POR_PAGINA < 1 THEN
        SET P_POR_PAGINA = 10;
    END IF;
    SET v_offset = (P_PAGINA - 1) * P_POR_PAGINA;

    SELECT DV.ID_DETALLE_VENTA, DV.ID_VENTA, P.NOMBRE, DV.CANTIDAD
      FROM DETALLES_VENTA DV
      JOIN PRODUCTOS P ON P.ID_PRODUCTO = DV.ID_PRODUCTO
      JOIN VENTAS V ON V.ID_VENTA = DV.ID_VENTA
     WHERE V.ESTADO = 'REALIZADA'
     ORDER BY DV.ID_DETALLE_VENTA DESC
     LIMIT P_POR_PAGINA OFFSET v_offset;
END //
DELIMITER ;

-- ---- SP_CONTAR_DETALLES_VENDIDOS (39- LECTURAS_VENTAS.sql, lineas 500-514) ----
DELIMITER //
/*
SP_CONTAR_DETALLES_VENDIDOS
Total de lineas con el mismo filtro que la pagina de devoluciones.
*/
DROP PROCEDURE IF EXISTS SP_CONTAR_DETALLES_VENDIDOS ;
CREATE PROCEDURE SP_CONTAR_DETALLES_VENDIDOS()
BEGIN
    SELECT COUNT(*) AS TOTAL
      FROM DETALLES_VENTA DV
      JOIN PRODUCTOS P ON P.ID_PRODUCTO = DV.ID_PRODUCTO
      JOIN VENTAS V ON V.ID_VENTA = DV.ID_VENTA
     WHERE V.ESTADO = 'REALIZADA';
END //
DELIMITER ;

-- ---- TR_HISTORIAL_DEVOLUCION (ultimo) (32- HISTORIAL_MOVIMIENTOS_PRODUCTO.sql, lineas 170-223) ----
DELIMITER //

DROP TRIGGER IF EXISTS TR_HISTORIAL_DEVOLUCION;

/*
TR_HISTORIAL_DEVOLUCION (sobre DEVOLUCIONES)
Cuando una devolucion pasa de PENDIENTE a APROBADA o REEMBOLSADA, anota
en el historial el stock antes y despues con tipo DEVOLUCION. Solo registra:
el que devuelve el stock es TR_REINTEGRAR_STOCK_DEVOLUCION (26).
(06/12/2026) El orden NO depende del orden de creacion: esta declarado con
FOLLOWS TR_MARCAR_VENTA_DEVUELTA, asi que la cadena AFTER UPDATE queda
reintegro (26) -> marcar venta (26) -> este historial, y STOCK_NUEVO es el
stock ya reintegrado. Ojo: volver a correr solo el 26 hace DROP + CREATE de
los dos triggers del 26, que quedan DESPUES de este; hay que volver a correr
este bloque despues del 26. Asi estaba BALBU_TECH_TEST (historial primero):
anotaba el stock de ANTES (p. ej. 8 -> 9 con el inventario en 9 -> 10).
Lo comprueba el caso 9 de db/test-compras-cierre-atomico.sh.
*/
CREATE TRIGGER TR_HISTORIAL_DEVOLUCION
AFTER UPDATE ON DEVOLUCIONES
FOR EACH ROW
-- (09/10/2026) Orden fijo: despues de marcar la venta (usa el stock ya reintegrado).
FOLLOWS TR_MARCAR_VENTA_DEVUELTA
BEGIN
    DECLARE v_stock_anterior INT;
    DECLARE v_stock_nuevo INT;
    DECLARE v_id_producto INT;

    -- Solo cuando la devolucion es aprobada o reembolsada desde PENDIENTE
    IF NEW.ESTADO IN ('APROBADA', 'REEMBOLSADA') AND OLD.ESTADO = 'PENDIENTE' THEN

        -- 1. Producto de la venta relacionada
        SELECT ID_PRODUCTO INTO v_id_producto
        FROM DETALLES_VENTA
        WHERE ID_DETALLE_VENTA = NEW.ID_DETALLE_VENTA;

        -- 2. Stock actual: el reintegro (25) ya corrio y sumo la cantidad
        SELECT STOCK_ACTUAL INTO v_stock_nuevo
        FROM INVENTARIO
        WHERE ID_PRODUCTO = v_id_producto;

        SET v_stock_anterior = v_stock_nuevo - NEW.CANTIDAD;

        -- 3. Registramos en el historial
        INSERT INTO HISTORIAL_MOVIMIENTOS_PRODUCTO (
            ID_PRODUCTO, TIPO_MOVIMIENTO, CANTIDAD, STOCK_ANTERIOR, STOCK_NUEVO, OBSERVACION
        ) VALUES (
            v_id_producto, 'DEVOLUCION', NEW.CANTIDAD, v_stock_anterior, v_stock_nuevo,
            CONCAT('Devolución aprobada: ', IFNULL(NEW.MOTIVO, ''))
        );
    END IF;
END//

DELIMITER ;

