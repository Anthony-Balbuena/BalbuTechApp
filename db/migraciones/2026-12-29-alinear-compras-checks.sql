-- 2026-12-29 (alinear compras y checks de credito): alinea produccion con modulos/.
-- (a) 22_SP_AGREGAR_DETALLE_COMPRA: cuerpo de modulos/19-COMPRAS.sql (bloquea
--     PRODUCTOS -> INVENTARIO al principio; correccion de deadlock de d2b7283).
-- (b) CHECK de POLITICAS_CREDITO sobre INCREMENTO_TASA_PUNTOS / _MESES: nombres
--     CK_POLITICA_INCREMENTO_* de modulos/45-CREDITO.sql.
-- Aplicacion manual y repetible. Lo corre db/pase-alinear-compras.sh, que despues
-- aplica injectar-guardas (la guarda de 22) y aplicar-grants (DROP quita el EXECUTE).
-- Vuelta atras: 2026-12-29-alinear-compras-checks-rollback.sql.
SET NAMES utf8mb4;

-----------------------------------------[Store procedure]-----------------------------------------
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

    -- (05/12/2026) Tomar los locks antes de cualquier lectura del producto.
    -- Si se consulta primero y se convierte después de S a X, dos facturas
    -- concurrentes pueden conservar ambas el lock compartido de la FK y
    -- deadlock al intentar promoverlo. Orden común: PRODUCTOS -> INVENTARIO.
    SELECT ID_PRODUCTO INTO V_BLOQUEO
      FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO FOR UPDATE;
    SELECT COUNT(*) INTO V_BLOQUEO
      FROM INVENTARIO WHERE ID_PRODUCTO = P_ID_PRODUCTO FOR UPDATE;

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

-----------------------------------------[CHECK de POLITICAS_CREDITO]------------------------------------
-- Deja un CHECK de POLITICAS_CREDITO con el nombre P_NOMBRE y la expresion P_EXPR.
-- El CHECK actual se busca en information_schema por la columna (no por nombre).
-- Un CHECK inline se llama como su columna y no se puede soltar con DROP CONSTRAINT
-- en este MariaDB: se quita redefiniendo la columna (MODIFY COLUMN P_DEF, sin CHECK).
-- Un CHECK con otro nombre (tabla) se suelta con DROP CONSTRAINT. Si ya tiene
-- P_NOMBRE no hace nada. Re-ejecutable.
DELIMITER //
DROP PROCEDURE IF EXISTS TMP_ALINEAR_RENOMBRAR_CK //
CREATE PROCEDURE TMP_ALINEAR_RENOMBRAR_CK(IN P_COLUMNA VARCHAR(64), IN P_DEF VARCHAR(200),
                                          IN P_NOMBRE VARCHAR(64), IN P_EXPR VARCHAR(200))
BEGIN
    DECLARE v_actual VARCHAR(64) DEFAULT NULL;
    DECLARE v_add TEXT;
    DECLARE v_sql TEXT;
    SELECT CONSTRAINT_NAME INTO v_actual
      FROM information_schema.CHECK_CONSTRAINTS
     WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'POLITICAS_CREDITO'
       AND LOCATE(CONCAT('`', P_COLUMNA, '`'), CHECK_CLAUSE) > 0
     LIMIT 1;
    IF P_NOMBRE = P_COLUMNA THEN
        SET v_add = CONCAT('MODIFY COLUMN ', P_DEF, ' CHECK (', P_EXPR, ')');
    ELSE
        SET v_add = CONCAT('ADD CONSTRAINT `', P_NOMBRE, '` CHECK (', P_EXPR, ')');
    END IF;
    IF v_actual = P_NOMBRE THEN
        SET v_sql = 'DO 0';
    ELSEIF v_actual IS NULL THEN
        SET v_sql = CONCAT('ALTER TABLE POLITICAS_CREDITO ', v_add);
    ELSEIF v_actual = P_COLUMNA THEN
        SET v_sql = CONCAT('ALTER TABLE POLITICAS_CREDITO MODIFY COLUMN ', P_DEF, ', ', v_add);
    ELSE
        SET v_sql = CONCAT('ALTER TABLE POLITICAS_CREDITO DROP CONSTRAINT `', v_actual, '`, ', v_add);
    END IF;
    PREPARE st FROM v_sql;
    EXECUTE st;
    DEALLOCATE PREPARE st;
END //
DELIMITER ;

CALL TMP_ALINEAR_RENOMBRAR_CK('INCREMENTO_TASA_PUNTOS', 'INCREMENTO_TASA_PUNTOS DECIMAL(9,6) NOT NULL DEFAULT 1.000000', 'CK_POLITICA_INCREMENTO_PUNTOS', '`INCREMENTO_TASA_PUNTOS` >= 0');
CALL TMP_ALINEAR_RENOMBRAR_CK('INCREMENTO_TASA_MESES', 'INCREMENTO_TASA_MESES INT NOT NULL DEFAULT 3', 'CK_POLITICA_INCREMENTO_MESES', '`INCREMENTO_TASA_MESES` >= 1');
DROP PROCEDURE IF EXISTS TMP_ALINEAR_RENOMBRAR_CK;
