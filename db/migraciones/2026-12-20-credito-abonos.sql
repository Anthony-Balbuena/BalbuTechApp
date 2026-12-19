-- ============================================================
-- 2026-12-20 - CREDITO C4-A: abonos, mora, pago anticipado y reversos (T4a)
-- ============================================================
-- Agrega a una base que ya existe lo que modulos/24-PAGOS.sql y
-- modulos/45-CREDITO.sql tienen para T4a (odd credito-cuotas, S12, S13, S20,
-- S21; S10 y regresion de contado):
--   - PAGOS: ESTADO ACTIVO/ANULADO con quien, cuando y motivo del reverso, y
--     ID_TURNO (turno de caja en que se cobro). Nada se borra.
--   - POLITICAS_CREDITO.MORA_PCT (5 por defecto): mora por cuota (S20).
--   - FINANCIAMIENTOS.MORA_PCT y DIAS_GRACIA: copia de la politica al crear el
--     contrato (S6). NULL = contrato anterior: usa la politica vigente.
--   - PAGOS.SALDO_RESTANTE y CONTRATO_ESTADO_COBRO: foto del abono al cobrarlo
--     (recibo: un replay devuelve esa foto).
--   - CUOTAS.MORA_CARGADA e INTERES_CONDONADO; APLICACIONES_PAGO.MORA_APLICADA
--     y MORA_GENERADA (S20, S21).
--   - Vista VW_CUOTA_SALDO (saldo de hoy con pagos ACTIVO) y los SP
--     45_SP_REGISTRAR_ABONO, 45_SP_REVERSAR_ABONO y 45_SP_COTIZAR_CANCELACION.
--   - Rutinas que suman PAGOS o tocan el estado de la venta: solo cuentan los
--     pagos ACTIVO; con contrato vivo, la venta no se finaliza antes de liquidar;
--     SP_ANULAR_PAGO marca ANULADO en vez de borrar; 24_SP_REGISTRAR_PAGO
--     rechaza el contado sobre una venta fiada.
--   - (T4f) Recreadas tambien: SP_ANULAR_PAGO (sesion; la reapertura la hace el
--     trigger), TR_RECALCULAR_ESTADO_PAGO_UPDATE (reacciona a ESTADO), TR_AUTO_FINALIZAR_VENTA
--     y TR_RECALCULAR_ESTADO_PAGO_BORRADO (un solo bono por venta), 45_SP_REGISTRAR_ABONO
--     (sesion; duplicado 1062 = replay), 45_SP_REVERSAR_ABONO (sesion; reabre solo si queda
--     deuda; AVISO si el bono ya fue PAGADO).
--
-- Es idempotente: columnas, claves y CHECK se agregan solo si faltan; las
-- rutinas y vistas se recrean igual en cada corrida. Vuelta atras:
-- 2026-12-20-credito-abonos-rollback.sql (se niega si hay abonos o anulaciones).
--
-- Se aplica a mano sobre una base que ya existe, CON RESPALDO PREVIO:
--   mariadb -h 127.0.0.1 -u balbu_admin -p --database=BALBU_TECH \
--     --default-character-set=utf8mb4 \
--     < db/migraciones/2026-12-20-credito-abonos.sql
--
-- DESPUES de aplicarlo (recrea rutinas con DROP + CREATE):
--   1. python3 db/injectar-guardas.py BALBU_TECH --aplicar
--   2. bash db/aplicar-grants.sh BALBU_TECH   (con root)
--   3. bash db/verificar-esquema.sh  (la base migrada = import desde cero)
--
-- db/prepare-test-baseline.sh la aplica en cada preparacion de BALBU_TECH_TEST.
-- ============================================================

-- ---- Columnas nuevas (orden igual al del modulo) ----
ALTER TABLE PAGOS
    ADD COLUMN IF NOT EXISTS ESTADO ENUM('ACTIVO', 'ANULADO') NOT NULL DEFAULT 'ACTIVO' AFTER FECHA,
    ADD COLUMN IF NOT EXISTS ID_TURNO INT NULL AFTER ESTADO,
    ADD COLUMN IF NOT EXISTS FECHA_ANULACION DATETIME NULL AFTER ID_TURNO,
    ADD COLUMN IF NOT EXISTS ID_EMPLEADO_ANULA INT NULL AFTER FECHA_ANULACION,
    ADD COLUMN IF NOT EXISTS MOTIVO_ANULACION VARCHAR(255) NULL AFTER ID_EMPLEADO_ANULA;

ALTER TABLE POLITICAS_CREDITO
    ADD COLUMN IF NOT EXISTS MORA_PCT DECIMAL(5, 2) NOT NULL DEFAULT 5.00 AFTER BLOQUEAR_SI_VENCIDO;

ALTER TABLE CUOTAS
    ADD COLUMN IF NOT EXISTS MORA_CARGADA DECIMAL(12, 2) NOT NULL DEFAULT 0.00 AFTER ESTADO,
    ADD COLUMN IF NOT EXISTS INTERES_CONDONADO DECIMAL(12, 2) NOT NULL DEFAULT 0.00 AFTER MORA_CARGADA;

ALTER TABLE FINANCIAMIENTOS
    ADD COLUMN IF NOT EXISTS MORA_PCT DECIMAL(5, 2) NULL AFTER FECHA_APROBACION,
    ADD COLUMN IF NOT EXISTS DIAS_GRACIA INT NULL AFTER MORA_PCT;

ALTER TABLE PAGOS
    ADD COLUMN IF NOT EXISTS SALDO_RESTANTE DECIMAL(12, 2) NULL AFTER MOTIVO_ANULACION,
    ADD COLUMN IF NOT EXISTS CONTRATO_ESTADO_COBRO VARCHAR(20) NULL AFTER SALDO_RESTANTE;

ALTER TABLE APLICACIONES_PAGO
    ADD COLUMN IF NOT EXISTS MORA_APLICADA DECIMAL(12, 2) NOT NULL DEFAULT 0.00 AFTER INTERES_APLICADO,
    ADD COLUMN IF NOT EXISTS MORA_GENERADA DECIMAL(12, 2) NOT NULL DEFAULT 0.00 AFTER MORA_APLICADA;

-- ---- Claves y CHECK (solo si faltan; los CHECK de aplicaciones se recrean) ----
SET @falta := (SELECT COUNT(*) = 0 FROM information_schema.TABLE_CONSTRAINTS
                WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PAGOS' AND CONSTRAINT_NAME = 'FK_PAGO_TURNO');
SET @sql := IF(@falta, 'ALTER TABLE PAGOS ADD CONSTRAINT FK_PAGO_TURNO FOREIGN KEY (ID_TURNO) REFERENCES TURNO_CAJA (ID_TURNO)', 'DO 0');
PREPARE s_fk1 FROM @sql; EXECUTE s_fk1; DEALLOCATE PREPARE s_fk1;

SET @falta := (SELECT COUNT(*) = 0 FROM information_schema.TABLE_CONSTRAINTS
                WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PAGOS' AND CONSTRAINT_NAME = 'FK_PAGO_ANULA_EMPLEADO');
SET @sql := IF(@falta, 'ALTER TABLE PAGOS ADD CONSTRAINT FK_PAGO_ANULA_EMPLEADO FOREIGN KEY (ID_EMPLEADO_ANULA) REFERENCES EMPLEADOS (ID_EMPLEADO)', 'DO 0');
PREPARE s_fk2 FROM @sql; EXECUTE s_fk2; DEALLOCATE PREPARE s_fk2;

SET @falta := (SELECT COUNT(*) = 0 FROM information_schema.TABLE_CONSTRAINTS
                WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PAGOS' AND CONSTRAINT_NAME = 'CK_PAGO_ANULACION');
SET @sql := IF(@falta, 'ALTER TABLE PAGOS ADD CONSTRAINT CK_PAGO_ANULACION CHECK ((ESTADO = ''ACTIVO'' AND FECHA_ANULACION IS NULL AND ID_EMPLEADO_ANULA IS NULL) OR (ESTADO = ''ANULADO'' AND FECHA_ANULACION IS NOT NULL AND ID_EMPLEADO_ANULA IS NOT NULL))', 'DO 0');
PREPARE s_ck1 FROM @sql; EXECUTE s_ck1; DEALLOCATE PREPARE s_ck1;

SET @falta := (SELECT COUNT(*) = 0 FROM information_schema.TABLE_CONSTRAINTS
                WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'POLITICAS_CREDITO' AND CONSTRAINT_NAME = 'CK_POLITICA_MORA');
SET @sql := IF(@falta, 'ALTER TABLE POLITICAS_CREDITO ADD CONSTRAINT CK_POLITICA_MORA CHECK (MORA_PCT >= 0 AND MORA_PCT <= 100)', 'DO 0');
PREPARE s_ck2 FROM @sql; EXECUTE s_ck2; DEALLOCATE PREPARE s_ck2;

SET @falta := (SELECT COUNT(*) = 0 FROM information_schema.TABLE_CONSTRAINTS
                WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'FINANCIAMIENTOS' AND CONSTRAINT_NAME = 'CK_FINANCIAMIENTO_MORA');
SET @sql := IF(@falta, 'ALTER TABLE FINANCIAMIENTOS ADD CONSTRAINT CK_FINANCIAMIENTO_MORA CHECK ((MORA_PCT IS NULL OR (MORA_PCT >= 0 AND MORA_PCT <= 100)) AND (DIAS_GRACIA IS NULL OR DIAS_GRACIA >= 0))', 'DO 0');
PREPARE s_ck4 FROM @sql; EXECUTE s_ck4; DEALLOCATE PREPARE s_ck4;

SET @falta := (SELECT COUNT(*) = 0 FROM information_schema.TABLE_CONSTRAINTS
                WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'CUOTAS' AND CONSTRAINT_NAME = 'CK_CUOTA_MORA_CONDONADO');
SET @sql := IF(@falta, 'ALTER TABLE CUOTAS ADD CONSTRAINT CK_CUOTA_MORA_CONDONADO CHECK (MORA_CARGADA >= 0 AND INTERES_CONDONADO >= 0)', 'DO 0');
PREPARE s_ck3 FROM @sql; EXECUTE s_ck3; DEALLOCATE PREPARE s_ck3;

ALTER TABLE APLICACIONES_PAGO
    DROP CONSTRAINT IF EXISTS CK_APLICACION_NO_NEGATIVA,
    DROP CONSTRAINT IF EXISTS CK_APLICACION_MONTO;
ALTER TABLE APLICACIONES_PAGO
    ADD CONSTRAINT CK_APLICACION_NO_NEGATIVA CHECK (CAPITAL_APLICADO >= 0 AND INTERES_APLICADO >= 0
        AND MORA_APLICADA >= 0 AND MORA_GENERADA >= 0),
    ADD CONSTRAINT CK_APLICACION_MONTO CHECK (CAPITAL_APLICADO + INTERES_APLICADO + MORA_APLICADA > 0);

-- ---- Vistas (CREATE OR REPLACE: se pueden reaplicar) ----
DELIMITER ;

CREATE OR REPLACE VIEW VW_VENTA_NETA AS
SELECT
    V.ID_VENTA,
    V.ID_CLIENTE,
    V.FECHA,
    V.ESTADO,
    V.TOTAL AS SUBTOTAL_ORIGINAL,
    IFNULL(D.ITBIS, 0) AS ITBIS_ORIGINAL,
    IFNULL(DV.SUBTOTAL_DEV, 0) AS SUBTOTAL_REEMBOLSADO,
    IFNULL(DV.ITBIS_DEV, 0) AS ITBIS_REEMBOLSADO,
    ROUND(V.TOTAL - IFNULL(DV.SUBTOTAL_DEV, 0), 2) AS SUBTOTAL_NETO,
    ROUND(IFNULL(D.ITBIS, 0) - IFNULL(DV.ITBIS_DEV, 0), 2) AS ITBIS_NETO,
    ROUND(V.TOTAL - IFNULL(DV.SUBTOTAL_DEV, 0)
          + IFNULL(D.ITBIS, 0) - IFNULL(DV.ITBIS_DEV, 0), 2) AS BRUTO_NETO,
    IFNULL(PG.PAGADO, 0) AS PAGADO,
    ROUND(V.TOTAL - IFNULL(DV.SUBTOTAL_DEV, 0)
          + IFNULL(D.ITBIS, 0) - IFNULL(DV.ITBIS_DEV, 0)
          - IFNULL(PG.PAGADO, 0), 2) AS SALDO
FROM VENTAS V
LEFT JOIN (
    SELECT ID_VENTA, SUM(MONTO_ITBIS) AS ITBIS
      FROM DETALLES_VENTA GROUP BY ID_VENTA
) D ON D.ID_VENTA = V.ID_VENTA
LEFT JOIN (
    SELECT DD.ID_VENTA,
           SUM(DV2.SUBTOTAL_REEMBOLSADO) AS SUBTOTAL_DEV,
           SUM(DV2.MONTO_ITBIS_REEMBOLSADO) AS ITBIS_DEV
      FROM DEVOLUCIONES DV2
      JOIN DETALLES_VENTA DD ON DD.ID_DETALLE_VENTA = DV2.ID_DETALLE_VENTA
     WHERE DV2.ESTADO IN ('APROBADA', 'REEMBOLSADA')
     GROUP BY DD.ID_VENTA
) DV ON DV.ID_VENTA = V.ID_VENTA
LEFT JOIN (
    SELECT ID_VENTA, SUM(MONTO) AS PAGADO
      FROM PAGOS WHERE ESTADO = 'ACTIVO' GROUP BY ID_VENTA
) PG ON PG.ID_VENTA = V.ID_VENTA;
CREATE OR REPLACE VIEW VISTA_RESUMEN_PAGOS AS
SELECT 
    P.ID_PAGO,
    P.ID_VENTA,
    MP.NOMBRE AS NOMBRE_METODO, 
    E.NOMBRE AS NOMBRE_EMPLEADO,
    P.MONTO,
    P.MONTO_RECIBIDO,
    P.MONTO_RECIBIDO - P.MONTO AS VUELTO,
    P.FECHA,
    P.ESTADO
FROM PAGOS P
JOIN METODOS_PAGO MP ON P.ID_METODO_PAGO = MP.ID_METODO_PAGO
JOIN EMPLEADOS E ON P.ID_EMPLEADO = E.ID_EMPLEADO;
CREATE OR REPLACE VIEW VW_CUOTA_SALDO AS
SELECT
    K.ID_FINANCIAMIENTO,
    K.ID_CUOTA,
    K.NUMERO,
    K.VENCIMIENTO,
    K.CAPITAL,
    K.INTERES,
    K.CAPITAL_PAGADO,
    K.INTERES_PAGADO,
    K.MORA_PAGADA,
    K.MORA_GENERADA,
    K.MORA_TOTAL,
    K.INTERES_DEVENGADO,
    K.PENDIENTE_CAPITAL,
    IF(K.PENDIENTE_CAPITAL > 0, GREATEST(K.MORA_TOTAL - K.MORA_PAGADA, 0), 0) AS PENDIENTE_MORA,
    IF(K.PENDIENTE_CAPITAL > 0, GREATEST(K.INTERES_DEVENGADO - K.INTERES_PAGADO, 0), 0) AS PENDIENTE_INTERES,
    IF(K.PENDIENTE_CAPITAL > 0,
       GREATEST(K.MORA_TOTAL - K.MORA_PAGADA, 0)
       + GREATEST(K.INTERES_DEVENGADO - K.INTERES_PAGADO, 0)
       + K.PENDIENTE_CAPITAL, 0) AS PENDIENTE_TOTAL
FROM (
    SELECT
        B.ID_FINANCIAMIENTO,
        B.ID_CUOTA,
        B.NUMERO,
        B.VENCIMIENTO,
        B.CAPITAL,
        B.INTERES,
        B.CAPITAL_PAGADO,
        B.INTERES_PAGADO,
        B.MORA_PAGADA,
        B.MORA_GENERADA,
        CASE
            WHEN B.MORA_GENERADA > 0 THEN B.MORA_GENERADA
            WHEN B.CAPITAL - B.CAPITAL_PAGADO > 0
                 AND CURDATE() > B.VENCIMIENTO + INTERVAL B.DIAS_GRACIA_C DAY
                THEN IFNULL(ROUND((B.CAPITAL + B.INTERES) * B.MORA_PCT_C / 100, 2), 0)
            ELSE 0
        END AS MORA_TOTAL,
        CASE
            WHEN CURDATE() >= B.VENCIMIENTO THEN B.INTERES
            WHEN CURDATE() <= B.INICIO THEN 0
            ELSE ROUND(B.INTERES * DATEDIFF(CURDATE(), B.INICIO) / DATEDIFF(B.VENCIMIENTO, B.INICIO), 2)
        END AS INTERES_DEVENGADO,
        GREATEST(B.CAPITAL - B.CAPITAL_PAGADO, 0) AS PENDIENTE_CAPITAL
    FROM (
        SELECT
            C.ID_FINANCIAMIENTO,
            C.ID_CUOTA,
            C.NUMERO,
            C.VENCIMIENTO,
            C.CAPITAL,
            C.INTERES,
            -- (T4a, S6) Mora y gracia del contrato; la politica vigente solo si el contrato no tiene copia.
            IFNULL(F.MORA_PCT, (SELECT MORA_PCT FROM POLITICAS_CREDITO WHERE VIGENTE = 1)) AS MORA_PCT_C,
            IFNULL(F.DIAS_GRACIA, (SELECT DIAS_GRACIA FROM POLITICAS_CREDITO WHERE VIGENTE = 1)) AS DIAS_GRACIA_C,
            IFNULL(PG.CAPITAL_PAGADO, 0) AS CAPITAL_PAGADO,
            IFNULL(PG.INTERES_PAGADO, 0) AS INTERES_PAGADO,
            IFNULL(PG.MORA_PAGADA, 0) AS MORA_PAGADA,
            IFNULL(PG.MORA_GENERADA, 0) AS MORA_GENERADA,
            IFNULL(PREV.VENCIMIENTO, F.FECHA_INICIO) AS INICIO
        FROM CUOTAS C
        JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
        LEFT JOIN CUOTAS PREV
               ON PREV.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO AND PREV.NUMERO = C.NUMERO - 1
        LEFT JOIN (
            SELECT A.ID_CUOTA,
                   SUM(A.CAPITAL_APLICADO) AS CAPITAL_PAGADO,
                   SUM(A.INTERES_APLICADO) AS INTERES_PAGADO,
                   SUM(A.MORA_APLICADA) AS MORA_PAGADA,
                   SUM(A.MORA_GENERADA) AS MORA_GENERADA
              FROM APLICACIONES_PAGO A
              JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
             GROUP BY A.ID_CUOTA
        ) PG ON PG.ID_CUOTA = C.ID_CUOTA
    ) B
) K;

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
    -- (T4a) Solo cuentan los pagos ACTIVO: un pago anulado no bloquea la cancelacion.
    IF EXISTS (SELECT 1 FROM PAGOS WHERE ID_VENTA = P_ID_VENTA AND ESTADO = 'ACTIVO') THEN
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
DROP TRIGGER IF EXISTS TR_VALIDAR_ACTUALIZACION_VENTA ;
/*
TR_VALIDAR_ACTUALIZACION_VENTA
El candado de la cabecera de la venta: nadie cambia el ESTADO ni el TOTAL
con un UPDATE a pelo. El TOTAL solo lo mueve su trigger de detalle (que
levanta @VENTAS_INTERNO), REALIZADA exige cobro al 100%, CANCELADA solo
sale de SP_CANCELAR_VENTA (asi nadie se salta la reversión del stock) y
DEVUELTA solo cuando no queda ni una unidad por devolver. Una venta ya
CANCELADA o DEVUELTA no vuelve a cambiar jamas.
NOTA (Parte 3, 07/10/2026): resumen del candado - el TOTAL solo se
mueve con la bandera @VENTAS_INTERNO; -> REALIZADA exige cobro al 100%
(por eso el auto-cierre del 24 pasa SIN bandera); -> CANCELADA exige
bandera + EN_PROCESO + cero pagos; CANCELADA/DEVUELTA no salen jamas.
La bandera la levantan solo SP_CANCELAR_VENTA (21) y
TR_ACTUALIZAR_TOTAL_VENTA (este archivo). RIESGO VIGILADO: el par SET 1/0 no
tiene EXIT HANDLER - si el UPDATE interno falla, la credencial queda
prendida en la sesion y, como las variables de usuario no se revierten
con ROLLBACK, un UPDATE a pelo posterior se colaria (demostrado en
Pruebas/test_blindaje_p3.sql). OBSERVACION: la rama 'SOLO SE REABRE
UNA VENTA REALIZADA' es inalcanzable con los 4 estados (pasar de
EN_PROCESO al mismo valor no es cambio; CANCELADA/DEVUELTA las corta
el primer if) - queda como codigo defensivo.
*/
CREATE TRIGGER TR_VALIDAR_ACTUALIZACION_VENTA
BEFORE UPDATE ON VENTAS
FOR EACH ROW
BEGIN
    DECLARE V_COBRADO DECIMAL(12, 2);
    DECLARE V_BRUTO DECIMAL(12, 2);

    -- El TOTAL solo lo toca TR_ACTUALIZAR_TOTAL_VENTA
    IF NEW.TOTAL <> OLD.TOTAL AND IFNULL(@VENTAS_INTERNO, 0) <> 1 THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: EL TOTAL DE LA VENTA SOLO CAMBIA CON SU DETALLE.';
    END IF;

    IF NEW.ESTADO <> OLD.ESTADO THEN
        IF OLD.ESTADO IN ('CANCELADA', 'DEVUELTA') THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA VENTA YA ESTA CANCELADA O DEVUELTA; ESE ESTADO NO CAMBIA.';
        END IF;

        IF NEW.ESTADO = 'REALIZADA' THEN
            -- Solo se marca REALIZADA una venta cobrada al 100% de su
            -- BRUTO neto (29/10/2026: descuenta las devoluciones).
            SELECT IFNULL(SUM(MONTO), 0) INTO V_COBRADO
              FROM PAGOS WHERE ID_VENTA = NEW.ID_VENTA AND ESTADO = 'ACTIVO';
            SELECT BRUTO_NETO INTO V_BRUTO
              FROM VW_VENTA_NETA WHERE ID_VENTA = NEW.ID_VENTA;
            IF OLD.ESTADO <> 'EN_PROCESO' OR V_BRUTO <= 0 OR V_COBRADO < V_BRUTO THEN
                SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: SOLO SE MARCA REALIZADA UNA VENTA COBRADA AL 100%.';
            END IF;

        ELSEIF NEW.ESTADO = 'EN_PROCESO' THEN
            -- Reapertura: solo de una REALIZADA (se anulo un pago)
            IF OLD.ESTADO <> 'REALIZADA' THEN
                SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: SOLO SE REABRE UNA VENTA REALIZADA.';
            END IF;

        ELSEIF NEW.ESTADO = 'CANCELADA' THEN
            -- La cancelacion revierte stock y bitacora: solo por el SP
            IF IFNULL(@VENTAS_INTERNO, 0) <> 1 THEN
                SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: USE SP_CANCELAR_VENTA; LA CANCELACION REVERSIA EL STOCK.';
            END IF;
            IF OLD.ESTADO <> 'EN_PROCESO' THEN
                SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: SOLO SE CANCELA UNA VENTA EN PROCESO.';
            END IF;
            IF EXISTS (SELECT 1 FROM PAGOS WHERE ID_VENTA = NEW.ID_VENTA AND ESTADO = 'ACTIVO') THEN
                SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: LA VENTA TIENE PAGOS; ANULELOS ANTES DE CANCELAR.';
            END IF;

        ELSEIF NEW.ESTADO = 'DEVUELTA' THEN
            -- Solo llega devuelta enterita (mismo criterio que
            -- TR_MARCAR_VENTA_DEVUELTA en el archivo 25)
            IF OLD.ESTADO <> 'REALIZADA' THEN
                SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: SOLO SE MARCA DEVUELTA UNA VENTA REALIZADA.';
            END IF;
            IF EXISTS (
                SELECT 1
                FROM DETALLES_VENTA DV
                WHERE DV.ID_VENTA = NEW.ID_VENTA
                  AND DV.CANTIDAD > IFNULL(
                        (SELECT SUM(D.CANTIDAD)
                           FROM DEVOLUCIONES D
                          WHERE D.ID_DETALLE_VENTA = DV.ID_DETALLE_VENTA
                            AND D.ESTADO IN ('APROBADA', 'REEMBOLSADA')), 0)
            ) THEN
                SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: LA VENTA NO ESTA DEVUELTA ENTERA; QUEDAN UNIDADES.';
            END IF;

        ELSE
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: ESTADO DE VENTA DESCONOCIDO.';
        END IF;
    END IF;
END //
DROP PROCEDURE IF EXISTS 24_SP_REGISTRAR_PAGO;


-- ============================================================
-- VERSION NUEVA (la que se crea) - P9
-- (20/12/2026, T4a) Una venta con contrato ACTIVO o LIQUIDADO se cobra solo
-- como abono (45_SP_REGISTRAR_ABONO). Una clave que ya se anulo no vuelve a
-- dar EXITO: se rechaza.
-- ============================================================
CREATE PROCEDURE 24_SP_REGISTRAR_PAGO(
    IN P_ID_VENTA INT,
    IN P_ID_METODO_PAGO INT,
    IN P_MONTO DECIMAL(10, 2),
    IN P_ID_EMPLEADO INT, -- El empleado que procesa el pago (P8)
    -- Sin DEFAULT: la app manda los 6 argumentos, incluida la clave de idempotencia.
    IN P_MONTO_RECIBIDO DECIMAL(10, 2), -- Lo que entrego el cliente; NULL = no aplica (P9)
    IN P_CLAVE_IDEMPOTENCIA VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin
)
proc_label: BEGIN
    DECLARE V_TOTAL_VENTA DECIMAL(10, 2);
    DECLARE V_NOMBRE_EMPLEADO VARCHAR(100);
    DECLARE V_PROPIA_TRANSACCION INT DEFAULT 0;
    DECLARE V_CLAVE_EXISTE INT DEFAULT 0;
    DECLARE V_ID_VENTA_EXISTE INT DEFAULT 0;
    DECLARE V_ID_METODO_EXISTE INT DEFAULT 0;
    DECLARE V_MONTO_EXISTE DECIMAL(10, 2);
    DECLARE V_ID_EMPLEADO_EXISTE INT DEFAULT 0;
    DECLARE V_MONTO_RECIBIDO_EXISTE DECIMAL(10, 2);
    DECLARE V_ESTADO_EXISTE VARCHAR(10);

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF V_PROPIA_TRANSACCION = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET V_PROPIA_TRANSACCION = 1;
    END IF;

    IF P_CLAVE_IDEMPOTENCIA IS NULL OR CHAR_LENGTH(TRIM(P_CLAVE_IDEMPOTENCIA)) <> 36 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CLAVE DE IDEMPOTENCIA DEBE TENER 36 CARACTERES.';
    END IF;
    IF P_CLAVE_IDEMPOTENCIA NOT REGEXP '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[1-8][0-9A-Fa-f]{3}-[89ABab][0-9A-Fa-f]{3}-[0-9A-Fa-f]{12}$' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CLAVE DE IDEMPOTENCIA DEBE SER UN UUID VALIDO.';
    END IF;

    -- El candado mantiene serializada la consulta de clave y el INSERT.
    SELECT TOTAL INTO V_TOTAL_VENTA FROM VENTAS WHERE ID_VENTA = P_ID_VENTA FOR UPDATE;
    IF V_TOTAL_VENTA IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA VENTA NO EXISTE.';
        LEAVE proc_label;
    END IF;

    SELECT COUNT(*) INTO V_CLAVE_EXISTE
      FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = P_CLAVE_IDEMPOTENCIA;
    IF V_CLAVE_EXISTE > 0 THEN
        SELECT ID_VENTA, ID_METODO_PAGO, MONTO, ID_EMPLEADO, MONTO_RECIBIDO, ESTADO
          INTO V_ID_VENTA_EXISTE, V_ID_METODO_EXISTE, V_MONTO_EXISTE,
               V_ID_EMPLEADO_EXISTE, V_MONTO_RECIBIDO_EXISTE, V_ESTADO_EXISTE
          FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = P_CLAVE_IDEMPOTENCIA;
        IF V_ID_VENTA_EXISTE <> P_ID_VENTA
           OR NOT (V_ID_METODO_EXISTE <=> P_ID_METODO_PAGO)
           OR NOT (V_MONTO_EXISTE <=> P_MONTO)
           OR NOT (V_ID_EMPLEADO_EXISTE <=> P_ID_EMPLEADO)
           OR NOT (V_MONTO_RECIBIDO_EXISTE <=> IFNULL(P_MONTO_RECIBIDO, P_MONTO)) THEN
            SIGNAL SQLSTATE '45000'
              SET MESSAGE_TEXT = 'ERROR: LA CLAVE DE IDEMPOTENCIA YA SE USO CON OTROS DATOS DE PAGO.';
        END IF;
        IF V_ESTADO_EXISTE = 'ANULADO' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESE PAGO YA FUE ANULADO.';
        END IF;
        SELECT NOMBRE INTO V_NOMBRE_EMPLEADO FROM EMPLEADOS WHERE ID_EMPLEADO = P_ID_EMPLEADO;
        IF V_PROPIA_TRANSACCION = 1 THEN COMMIT; END IF;
        SELECT CONCAT('EXITO: TOTAL A PAGAR ', P_MONTO,
                      ', RECIBIDO ', IFNULL(P_MONTO_RECIBIDO, P_MONTO),
                      ', DEVUELTO ', IFNULL(P_MONTO_RECIBIDO, P_MONTO) - P_MONTO,
                      '. REGISTRADO POR EL EMPLEADO: ', V_NOMBRE_EMPLEADO) AS MENSAJE;
        LEAVE proc_label;
    END IF;

    -- 2. Validar el empleado que cobra (P8): si no existe, no se guarda
    SELECT NOMBRE INTO V_NOMBRE_EMPLEADO FROM EMPLEADOS WHERE ID_EMPLEADO = P_ID_EMPLEADO;
    IF V_NOMBRE_EMPLEADO IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO EXISTE.';
        LEAVE proc_label;
    END IF;

    -- (09/10/2026) V4. Metodo inexistente (1452) y monto nulo o no positivo (1048/3819).
    IF NOT EXISTS (SELECT 1 FROM METODOS_PAGO WHERE ID_METODO_PAGO = P_ID_METODO_PAGO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL METODO DE PAGO NO EXISTE.';
        LEAVE proc_label;
    END IF;

    IF IFNULL(P_MONTO, 0) <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL MONTO DEBE SER MAYOR A CERO.';
        LEAVE proc_label;
    END IF;

    -- 3. Validar el monto recibido (P9): si viene, no puede ser menor que lo cobrado
    IF P_MONTO_RECIBIDO IS NOT NULL AND P_MONTO_RECIBIDO < P_MONTO THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL MONTO RECIBIDO ES MENOR QUE EL PAGO.';
        LEAVE proc_label;
    END IF;

    -- 3b. (T4a, S12) Lo fiado se cobra como abono a sus cuotas, no como contado.
    IF EXISTS (SELECT 1 FROM FINANCIAMIENTOS
                WHERE ID_VENTA = P_ID_VENTA AND ESTADO IN ('ACTIVO', 'LIQUIDADO')) THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA VENTA ES FIADA; LOS COBROS SE REGISTRAN COMO ABONO A LA CUOTA.';
        LEAVE proc_label;
    END IF;

    -- 4. Insertar el pago: lo aplicado (MONTO) y lo entregado (MONTO_RECIBIDO);
    --    si el parametro no viene, se guarda igual a MONTO (vuelto 0)
    INSERT INTO PAGOS (ID_VENTA, ID_METODO_PAGO, MONTO, ID_EMPLEADO, MONTO_RECIBIDO, CLAVE_IDEMPOTENCIA)
    VALUES (P_ID_VENTA, P_ID_METODO_PAGO, P_MONTO, P_ID_EMPLEADO,
            IFNULL(P_MONTO_RECIBIDO, P_MONTO), P_CLAVE_IDEMPOTENCIA);

    IF V_PROPIA_TRANSACCION = 1 THEN COMMIT; END IF;

    -- 5. Mensaje personalizado (12/10/2026: a pagar/recibido/devuelto).
    SELECT CONCAT('EXITO: TOTAL A PAGAR ', P_MONTO,
                  ', RECIBIDO ', IFNULL(P_MONTO_RECIBIDO, P_MONTO),
                  ', DEVUELTO ', IFNULL(P_MONTO_RECIBIDO, P_MONTO) - P_MONTO,
                  '. REGISTRADO POR EL EMPLEADO: ', V_NOMBRE_EMPLEADO) AS MENSAJE;
END //
DROP PROCEDURE IF EXISTS SP_ANULAR_PAGO ;
/*
SP_ANULAR_PAGO
Anula un pago de contado que se registro por error. (T4a, 20/12/2026) Ya no
borra la fila: la marca ANULADO con quien y cuando (rastro), y todos los
totales (SUM sobre PAGOS) cuentan solo los ACTIVO. Si con eso la venta deja
de estar cobrada al 100%, la venta vuelve a EN_PROCESO y se quita el bono del
1% PENDIENTE (si ya fue aprobado se deja para que lo resuelva nomina).
(T4f) La reapertura y el retiro del bono los hace TR_RECALCULAR_ESTADO_PAGO_UPDATE
(igual que un UPDATE directo a ANULADO). Si el bono ya fue PAGADO, el mensaje lo
avisa y no se toca. Con sesion iniciada, el empleado que anula es el de la sesion.
No se puede anular un pago de una venta CANCELADA ni DEVUELTA, ni un pago de
una venta fiada (ahi el camino es el reverso de abono, 45_SP_REVERSAR_ABONO).
Patron de TRANSACCION PROPIA: si nadie abrio una (@@in_transaction = 0)
la abre y la cierra con COMMIT; si venimos de adentro de otra, no la
toca y el EXIT HANDLER hace ROLLBACK solo cuando la transaccion es suya
(y RESIGNAL para que el que llama decida).
*/
CREATE PROCEDURE SP_ANULAR_PAGO(
    IN P_ID_PAGO INT,
    IN P_ID_EMPLEADO INT
)
proc_label: BEGIN
    DECLARE V_PROPIA_TRANSACCION INT DEFAULT 0;
    DECLARE V_ID_VENTA INT;
    DECLARE V_MONTO DECIMAL(10, 2);
    DECLARE V_ESTADO_PAGO VARCHAR(10);
    DECLARE V_ESTADO VARCHAR(20);
    DECLARE V_TOTAL_VENTA DECIMAL(12, 2);
    DECLARE V_TOTAL_PAGADO DECIMAL(12, 2);
    DECLARE V_ID_EMPLEADO_VENTA INT;
    DECLARE V_BONOS_BORRADOS INT DEFAULT 0;
    DECLARE V_BONOS_PAGADOS INT DEFAULT 0;
    DECLARE V_REABRE TINYINT DEFAULT 0;
    DECLARE V_SESION_USUARIO INT DEFAULT NULL;
    DECLARE V_SESION_EMPLEADO INT DEFAULT NULL;
    -- (11/10/2026) Cobro por BRUTO: SUBTOTAL + ITBIS - ITBIS devuelto.
    DECLARE V_BRUTO DECIMAL(12, 2);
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

    -- 1. El empleado que anula debe existir
    IF NOT EXISTS (SELECT 1 FROM EMPLEADOS WHERE ID_EMPLEADO = P_ID_EMPLEADO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO EXISTE.';
        LEAVE proc_label;
    END IF;

    -- 1b. (T4f) Con sesion iniciada, el empleado que anula es el de la sesion
    --     (FN_USUARIO_SESION, modulo 66). Sin sesion (llamada directa) no cambia.
    SET V_SESION_USUARIO = FN_USUARIO_SESION();
    IF V_SESION_USUARIO IS NOT NULL THEN
        SELECT ID_EMPLEADO INTO V_SESION_EMPLEADO FROM USUARIOS WHERE ID_USUARIO = V_SESION_USUARIO;
        IF NOT (V_SESION_EMPLEADO <=> P_ID_EMPLEADO) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO COINCIDE CON LA SESION.';
        END IF;
    END IF;

    -- 2. El pago debe existir y seguir ACTIVO
    SELECT ID_VENTA, MONTO, ESTADO INTO V_ID_VENTA, V_MONTO, V_ESTADO_PAGO
    FROM PAGOS WHERE ID_PAGO = P_ID_PAGO;

    IF V_ID_VENTA IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PAGO NO EXISTE.';
        LEAVE proc_label;
    END IF;
    IF V_ESTADO_PAGO = 'ANULADO' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PAGO YA ESTA ANULADO.';
        LEAVE proc_label;
    END IF;
    IF EXISTS (SELECT 1 FROM FINANCIAMIENTOS
                WHERE ID_VENTA = V_ID_VENTA AND ESTADO IN ('ACTIVO', 'LIQUIDADO')) THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA VENTA ES FIADA; EL PAGO SE REVIERTE CON EL REVERSO DE ABONO.';
        LEAVE proc_label;
    END IF;

    -- 3. La venta debe seguir viva (no cancelada ni devuelta)
    SELECT ESTADO, TOTAL, ID_EMPLEADO
    INTO V_ESTADO, V_TOTAL_VENTA, V_ID_EMPLEADO_VENTA
    FROM VENTAS WHERE ID_VENTA = V_ID_VENTA;

    -- (29/10/2026) BRUTO neto de devoluciones (VW_VENTA_NETA).
    SELECT BRUTO_NETO INTO V_BRUTO
      FROM VW_VENTA_NETA WHERE ID_VENTA = V_ID_VENTA;
    SELECT IFNULL(SUM(MONTO), 0) INTO V_TOTAL_PAGADO
    FROM PAGOS WHERE ID_VENTA = V_ID_VENTA AND ESTADO = 'ACTIVO';

    IF V_ESTADO NOT IN ('EN_PROCESO', 'REALIZADA') THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: LA VENTA NO ADMITE CAMBIOS DE PAGO (ESTA CANCELADA O DEVUELTA).';
        LEAVE proc_label;
    END IF;

    -- 4. Antes de escribir: cuantos bonos PENDIENTE tiene la venta (el trigger
    --    TR_RECALCULAR_ESTADO_PAGO_UPDATE los quita si la venta se reabre) y si ya
    --    hay un bono PAGADO (se avisa, no se toca).
    SELECT COUNT(*) INTO V_BONOS_BORRADOS FROM BONOS_EMPLEADOS
     WHERE ID_EMPLEADO = V_ID_EMPLEADO_VENTA
       AND DESCRIPCION = CONCAT('Comisión por venta #', V_ID_VENTA)
       AND ESTADO = 'PENDIENTE';
    SELECT COUNT(*) INTO V_BONOS_PAGADOS FROM BONOS_EMPLEADOS
     WHERE DESCRIPCION = CONCAT('Comisión por venta #', V_ID_VENTA)
       AND ESTADO = 'PAGADO';

    -- 4b. Marca el pago ANULADO con su rastro (no se borra nada). La reapertura de
    --     la venta y el retiro del bono PENDIENTE los hace el trigger.
    UPDATE PAGOS
       SET ESTADO = 'ANULADO',
           FECHA_ANULACION = NOW(),
           ID_EMPLEADO_ANULA = P_ID_EMPLEADO
     WHERE ID_PAGO = P_ID_PAGO;

    -- 5. Recalcula lo cobrado (solo pagos ACTIVO)
    SELECT IFNULL(SUM(MONTO), 0) INTO V_TOTAL_PAGADO
    FROM PAGOS WHERE ID_VENTA = V_ID_VENTA AND ESTADO = 'ACTIVO';

    -- 6. Se reabrio si dejo de estar cobrada al 100% del BRUTO. Solo para el mensaje.
    SET V_REABRE = (V_ESTADO = 'REALIZADA' AND V_TOTAL_PAGADO < V_BRUTO);
    IF V_REABRE = 0 THEN
        SET V_BONOS_BORRADOS = 0;
    END IF;

    -- 7. Mensaje

    IF V_PROPIA_TRANSACCION = 1 THEN
        COMMIT;
    END IF;

    SELECT CONCAT('EXITO: PAGO #', P_ID_PAGO, ' ANULADO (', V_MONTO,
                  '). COBRADO DE LA VENTA #', V_ID_VENTA, ': ', V_TOTAL_PAGADO,
                  IF(V_BONOS_BORRADOS > 0, ' - SE RETIRO EL BONO DEL 1%', ''),
                  IF(V_REABRE = 1 AND V_BONOS_PAGADOS > 0, ' AVISO: EL BONO DE LA VENTA YA FUE PAGADO.', '')
                 ) AS MENSAJE;
END //
DROP TRIGGER IF EXISTS TR_VALIDAR_MONTO_PAGO ;
/*
TR_VALIDAR_MONTO_PAGO
Solo acepta pagos mientras la venta siga abierta (EN_PROCESO) y no deja
que se pague mas de lo que vale la venta. Antes de guardar, revisa el
estado y suma lo ya pagado; si algo no cuadra corta con error.
NOTA (Parte 2, 07/10/2026): es el FRENO de la cadena de cobro. Corre
dentro del MISMO INSERT que hace 24_SP_REGISTRAR_PAGO, antes de guardar:
1) la venta esta abierta (EN_PROCESO) y 2) pagado + nuevo <= TOTAL; si no
cuadra, SIGNAL y no se guarda nada. Nunca mira MONTO_RECIBIDO (el vuelto):
solo MONTO, lo que se aplica a la venta.
NOTA (T4a, 20/12/2026): solo cuentan los pagos ACTIVO. Con contrato de
credito vivo (ACTIVO o LIQUIDADO) el tope no es el BRUTO: el abono trae
interes y mora, y 45_SP_REGISTRAR_ABONO ya lo limita contra las cuotas.
*/
CREATE TRIGGER TR_VALIDAR_MONTO_PAGO
BEFORE INSERT ON PAGOS
FOR EACH ROW
BEGIN
    DECLARE V_TOTAL_VENTA DECIMAL(10, 2);
    DECLARE V_TOTAL_PAGADO DECIMAL(10, 2);
    DECLARE V_ESTADO VARCHAR(20);
    DECLARE V_FINANCIADA INT DEFAULT 0;
    -- (11/10/2026) Cobro por BRUTO.

    SELECT TOTAL, ESTADO INTO V_TOTAL_VENTA, V_ESTADO FROM VENTAS WHERE ID_VENTA = NEW.ID_VENTA;
    SELECT IFNULL(SUM(MONTO), 0) INTO V_TOTAL_PAGADO FROM PAGOS
     WHERE ID_VENTA = NEW.ID_VENTA AND ESTADO = 'ACTIVO';

    -- (29/10/2026) BRUTO neto de devoluciones (VW_VENTA_NETA).
    SELECT BRUTO_NETO INTO V_TOTAL_VENTA
      FROM VW_VENTA_NETA WHERE ID_VENTA = NEW.ID_VENTA;

    SELECT COUNT(*) INTO V_FINANCIADA FROM FINANCIAMIENTOS
     WHERE ID_VENTA = NEW.ID_VENTA AND ESTADO IN ('ACTIVO', 'LIQUIDADO');

    IF V_ESTADO <> 'EN_PROCESO' THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: LA VENTA NO ESTA ABIERTA PARA RECIBIR PAGOS.';
    END IF;

    IF V_FINANCIADA = 0 AND (V_TOTAL_PAGADO + NEW.MONTO) > V_TOTAL_VENTA THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: EL MONTO DEL PAGO EXCEDE EL TOTAL DE LA VENTA.';
    END IF;
END //
DROP TRIGGER IF EXISTS TR_AUTO_FINALIZAR_VENTA;
/*
TR_AUTO_FINALIZAR_VENTA
Cuando entra un pago, revisa si ya se cubrio el total de la venta.
Si se pago todo, marca la venta REALIZADA y ahi si crea el bono del 1%
al empleado: el bono se gana al cobrar, no al agregar productos.
NOTA (Parte 2, 07/10/2026): es el CIERRE de la cadena. Corre despues de
guardar el pago, en el mismo INSERT. El bono del 1% se calcula sobre el
TOTAL de la venta (no sobre lo pagado) y solo dispara la PRIMERA vez que
se cubre: la condicion V_ESTADO = 'EN_PROCESO' es el guardia
anti-doble-bono (un pago extra o un UPDATE ya no vuelve a crear bono).
NOTA (T4a, 20/12/2026): una venta fiada queda EN_PROCESO hasta liquidar
(S10): con contrato vivo no se finaliza aca; lo cierra 45_SP_REGISTRAR_ABONO
cuando todas las cuotas estan PAGADA (interes y mora tambien suman pagos).
*/
CREATE TRIGGER TR_AUTO_FINALIZAR_VENTA
AFTER INSERT ON PAGOS
FOR EACH ROW
BEGIN
    DECLARE V_TOTAL_VENTA DECIMAL(12, 2);
    DECLARE V_TOTAL_PAGADO DECIMAL(12, 2);
    DECLARE V_ESTADO VARCHAR(20);
    DECLARE V_ID_EMPLEADO INT;
    DECLARE V_FINANCIADA INT DEFAULT 0;
    -- (11/10/2026) SUBTOTAL para el bono; el cierre es por BRUTO.
    DECLARE V_SUBTOTAL DECIMAL(12, 2);

    SELECT TOTAL, ESTADO, ID_EMPLEADO INTO V_TOTAL_VENTA, V_ESTADO, V_ID_EMPLEADO
    FROM VENTAS WHERE ID_VENTA = NEW.ID_VENTA;

    SET V_SUBTOTAL = V_TOTAL_VENTA;
    -- (29/10/2026) Cierre por BRUTO neto; el bono sigue sobre el SUBTOTAL.
    SELECT BRUTO_NETO INTO V_TOTAL_VENTA
      FROM VW_VENTA_NETA WHERE ID_VENTA = NEW.ID_VENTA;

    SELECT IFNULL(SUM(MONTO), 0) INTO V_TOTAL_PAGADO
    FROM PAGOS WHERE ID_VENTA = NEW.ID_VENTA AND ESTADO = 'ACTIVO';

    SELECT COUNT(*) INTO V_FINANCIADA FROM FINANCIAMIENTOS
     WHERE ID_VENTA = NEW.ID_VENTA AND ESTADO IN ('ACTIVO', 'LIQUIDADO');

    -- Solo la primera vez que se cubre el total (la venta sigue EN_PROCESO)
    IF V_ESTADO = 'EN_PROCESO' AND V_FINANCIADA = 0 AND V_TOTAL_PAGADO >= V_TOTAL_VENTA THEN
        UPDATE VENTAS SET ESTADO = 'REALIZADA' WHERE ID_VENTA = NEW.ID_VENTA;

        -- (T4f) Un solo bono por venta: si ya existe (pendiente o pagado), no se crea otro.
        IF NOT EXISTS (SELECT 1 FROM BONOS_EMPLEADOS
                        WHERE DESCRIPCION = CONCAT('Comisión por venta #', NEW.ID_VENTA)) THEN
            INSERT INTO BONOS_EMPLEADOS (ID_EMPLEADO, FECHA, TIPO_BONO, MONTO, DESCRIPCION, ESTADO)
            VALUES (V_ID_EMPLEADO, CURRENT_DATE(), 'BONIFICACION',
                    ROUND(V_SUBTOTAL * 0.01, 2),
                    CONCAT('Comisión por venta #', NEW.ID_VENTA),
                    'PENDIENTE');
        END IF;
    END IF;
END //
DROP TRIGGER IF EXISTS TR_VALIDAR_UPDATE_PAGO ;
/*
TR_VALIDAR_UPDATE_PAGO
El pago de una venta tampoco se edita a pelo: un UPDATE directo no puede
moverlo a otra venta, no puede pasarse del total y no toca pagos de una
venta que ya esta CANCELADA o DEVUELTA (ahi la plata ya quedo resuelta).
Misma regla que TR_VALIDAR_MONTO_PAGO al insertar y que
TR_VALIDAR_BORRADO_PAGO al borrar.
NOTA (T4a, 20/12/2026): un pago ANULADO es historia: no vuelve a ACTIVO ni
cambia de monto. Anular (ESTADO ACTIVO -> ANULADO) no pasa por el tope.
*/
CREATE TRIGGER TR_VALIDAR_UPDATE_PAGO
BEFORE UPDATE ON PAGOS
FOR EACH ROW
BEGIN
    DECLARE V_TOTAL_VENTA DECIMAL(12, 2);
    DECLARE V_TOTAL_PAGADO DECIMAL(12, 2);
    DECLARE V_ESTADO VARCHAR(20);
    DECLARE V_FINANCIADA INT DEFAULT 0;

    IF OLD.ESTADO = 'ANULADO'
       AND (NEW.ESTADO <> OLD.ESTADO OR NEW.MONTO <> OLD.MONTO OR NEW.ID_VENTA <> OLD.ID_VENTA) THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: UN PAGO ANULADO NO SE MODIFICA.';
    END IF;

    -- El pago se queda en su venta
    IF NEW.ID_VENTA <> OLD.ID_VENTA THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: EL PAGO NO CAMBIA DE VENTA.';
    END IF;

    SELECT TOTAL, ESTADO INTO V_TOTAL_VENTA, V_ESTADO
      FROM VENTAS WHERE ID_VENTA = NEW.ID_VENTA;

    -- (29/10/2026) Tope por BRUTO neto (VW_VENTA_NETA).
    SELECT BRUTO_NETO INTO V_TOTAL_VENTA
      FROM VW_VENTA_NETA WHERE ID_VENTA = NEW.ID_VENTA;

    IF V_ESTADO IS NULL OR V_ESTADO IN ('CANCELADA', 'DEVUELTA') THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: LA VENTA NO ADMITE CAMBIOS DE PAGO (ESTA CANCELADA O DEVUELTA).';
    END IF;

    SELECT COUNT(*) INTO V_FINANCIADA FROM FINANCIAMIENTOS
     WHERE ID_VENTA = NEW.ID_VENTA AND ESTADO IN ('ACTIVO', 'LIQUIDADO');

    -- La suma con el cambio aplicado no puede pasarse del total
    SELECT IFNULL(SUM(MONTO), 0) INTO V_TOTAL_PAGADO
      FROM PAGOS WHERE ID_VENTA = NEW.ID_VENTA AND ESTADO = 'ACTIVO';

    IF NEW.ESTADO = 'ACTIVO' AND V_FINANCIADA = 0
       AND (V_TOTAL_PAGADO - OLD.MONTO + NEW.MONTO) > V_TOTAL_VENTA THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: EL MONTO DEL PAGO EXCEDE EL TOTAL DE LA VENTA.';
    END IF;
END //
DROP TRIGGER IF EXISTS TR_RECALCULAR_ESTADO_PAGO_UPDATE ;
/*
TR_RECALCULAR_ESTADO_PAGO_UPDATE
Si alguien le cambia el monto a un pago, la venta puede quedar cobrada al
100% o dejar de estarlo: aqui se vuelve a sumar lo cobrado y se mueve el
estado (con su bono del 1% y su reapertura) igual que al insertar o al
anular, para que un UPDATE directo no deje la venta mintiendo.
NOTA (T4a, 20/12/2026): solo pagos ACTIVO suman; con contrato vivo el estado
lo mueve el credito (liquidacion y reverso), no este trigger.
NOTA (T4f, 21/12/2026): reacciona tambien a un cambio de ESTADO (un UPDATE directo
a ANULADO reabre la venta y retira su bono PENDIENTE, igual que el DELETE de abajo).
*/
CREATE TRIGGER TR_RECALCULAR_ESTADO_PAGO_UPDATE
AFTER UPDATE ON PAGOS
FOR EACH ROW
BEGIN
    DECLARE V_TOTAL_VENTA DECIMAL(12, 2);
    DECLARE V_TOTAL_PAGADO DECIMAL(12, 2);
    DECLARE V_ESTADO VARCHAR(20);
    DECLARE V_ID_EMPLEADO INT;
    DECLARE V_FINANCIADA INT DEFAULT 0;
    -- (11/10/2026) SUBTOTAL para el bono; comparaciones por BRUTO.
    DECLARE V_SUBTOTAL DECIMAL(12, 2);

    IF NEW.MONTO <> OLD.MONTO OR NEW.ESTADO <> OLD.ESTADO THEN
        SELECT TOTAL, ESTADO, ID_EMPLEADO INTO V_TOTAL_VENTA, V_ESTADO, V_ID_EMPLEADO
          FROM VENTAS WHERE ID_VENTA = NEW.ID_VENTA;

        SET V_SUBTOTAL = V_TOTAL_VENTA;
        SELECT BRUTO_NETO INTO V_TOTAL_VENTA
          FROM VW_VENTA_NETA WHERE ID_VENTA = NEW.ID_VENTA;

        SELECT IFNULL(SUM(MONTO), 0) INTO V_TOTAL_PAGADO
          FROM PAGOS WHERE ID_VENTA = NEW.ID_VENTA AND ESTADO = 'ACTIVO';

        SELECT COUNT(*) INTO V_FINANCIADA FROM FINANCIAMIENTOS
         WHERE ID_VENTA = NEW.ID_VENTA AND ESTADO IN ('ACTIVO', 'LIQUIDADO');

        -- Quedo cobrada al 100%: se cierra y nace el bono del 1%
        IF V_FINANCIADA = 0 AND V_ESTADO = 'EN_PROCESO' AND V_TOTAL_VENTA > 0
           AND V_TOTAL_PAGADO >= V_TOTAL_VENTA THEN
            UPDATE VENTAS SET ESTADO = 'REALIZADA' WHERE ID_VENTA = NEW.ID_VENTA;

            -- (T4f) Un solo bono por venta (pendiente o pagado).
            IF NOT EXISTS (SELECT 1 FROM BONOS_EMPLEADOS
                            WHERE DESCRIPCION = CONCAT('Comisión por venta #', NEW.ID_VENTA)) THEN
                INSERT INTO BONOS_EMPLEADOS (ID_EMPLEADO, FECHA, TIPO_BONO, MONTO, DESCRIPCION, ESTADO)
                VALUES (V_ID_EMPLEADO, CURRENT_DATE(), 'BONIFICACION',
                        ROUND(V_SUBTOTAL * 0.01, 2),
                        CONCAT('Comisión por venta #', NEW.ID_VENTA),
                        'PENDIENTE');
            END IF;
        END IF;

        -- Dejo de estar cobrada: se reabre y se va el bono pendiente
        IF V_FINANCIADA = 0 AND V_ESTADO = 'REALIZADA' AND V_TOTAL_PAGADO < V_TOTAL_VENTA THEN
            UPDATE VENTAS SET ESTADO = 'EN_PROCESO' WHERE ID_VENTA = NEW.ID_VENTA;

            DELETE FROM BONOS_EMPLEADOS
            WHERE ID_EMPLEADO = V_ID_EMPLEADO
              AND DESCRIPCION = CONCAT('Comisión por venta #', NEW.ID_VENTA)
              AND ESTADO = 'PENDIENTE';
        END IF;
    END IF;
END //
DROP TRIGGER IF EXISTS TR_RECALCULAR_ESTADO_PAGO_BORRADO ;
/*
TR_RECALCULAR_ESTADO_PAGO_BORRADO
Cuando un pago desaparece (DELETE directo, no por SP) la venta puede dejar
de estar cobrada: aqui se vuelve a sumar lo cobrado y se mueve el estado,
mismo trabajo que hace SP_ANULAR_PAGO pero para el borrado que no pasa por
el. Con su bono del 1% pendiente, que ya no corresponde si se fue el pago.
NOTA (T4a, 20/12/2026): solo pagos ACTIVO suman; con contrato vivo el estado
lo mueve el credito, no este trigger.
*/
CREATE TRIGGER TR_RECALCULAR_ESTADO_PAGO_BORRADO
AFTER DELETE ON PAGOS
FOR EACH ROW
BEGIN
    DECLARE V_TOTAL_VENTA DECIMAL(12, 2);
    DECLARE V_TOTAL_PAGADO DECIMAL(12, 2);
    DECLARE V_ESTADO VARCHAR(20);
    DECLARE V_ID_EMPLEADO INT;
    DECLARE V_FINANCIADA INT DEFAULT 0;
    -- (11/10/2026) SUBTOTAL para el bono; comparaciones por BRUTO.
    DECLARE V_SUBTOTAL DECIMAL(12, 2);

    SELECT TOTAL, ESTADO, ID_EMPLEADO INTO V_TOTAL_VENTA, V_ESTADO, V_ID_EMPLEADO
      FROM VENTAS WHERE ID_VENTA = OLD.ID_VENTA;

    SET V_SUBTOTAL = V_TOTAL_VENTA;
    SELECT BRUTO_NETO INTO V_TOTAL_VENTA
      FROM VW_VENTA_NETA WHERE ID_VENTA = OLD.ID_VENTA;

    SELECT IFNULL(SUM(MONTO), 0) INTO V_TOTAL_PAGADO
      FROM PAGOS WHERE ID_VENTA = OLD.ID_VENTA AND ESTADO = 'ACTIVO';

    SELECT COUNT(*) INTO V_FINANCIADA FROM FINANCIAMIENTOS
     WHERE ID_VENTA = OLD.ID_VENTA AND ESTADO IN ('ACTIVO', 'LIQUIDADO');

    IF V_FINANCIADA = 0 AND V_ESTADO = 'REALIZADA' AND V_TOTAL_PAGADO < V_TOTAL_VENTA THEN
        UPDATE VENTAS SET ESTADO = 'EN_PROCESO' WHERE ID_VENTA = OLD.ID_VENTA;

        DELETE FROM BONOS_EMPLEADOS
        WHERE ID_EMPLEADO = V_ID_EMPLEADO
          AND DESCRIPCION = CONCAT('Comisión por venta #', OLD.ID_VENTA)
          AND ESTADO = 'PENDIENTE';
    END IF;

    IF V_FINANCIADA = 0 AND V_ESTADO = 'EN_PROCESO' AND V_TOTAL_VENTA > 0 AND V_TOTAL_PAGADO >= V_TOTAL_VENTA THEN
        UPDATE VENTAS SET ESTADO = 'REALIZADA' WHERE ID_VENTA = OLD.ID_VENTA;

        -- (T4f) Un solo bono por venta (pendiente o pagado).
        IF NOT EXISTS (SELECT 1 FROM BONOS_EMPLEADOS
                        WHERE DESCRIPCION = CONCAT('Comisión por venta #', OLD.ID_VENTA)) THEN
            INSERT INTO BONOS_EMPLEADOS (ID_EMPLEADO, FECHA, TIPO_BONO, MONTO, DESCRIPCION, ESTADO)
            VALUES (V_ID_EMPLEADO, CURRENT_DATE(), 'BONIFICACION',
                    ROUND(V_SUBTOTAL * 0.01, 2),
                    CONCAT('Comisión por venta #', OLD.ID_VENTA),
                    'PENDIENTE');
        END IF;
    END IF;
END //
DROP PROCEDURE IF EXISTS SP_CIERRE_CAJA ;
/*
SP_CIERRE_CAJA
Cierre de caja de un dia: primero el resumen general (ventas, monto en
REALIZADAS a BRUTO y cobro real), despues las ventas agrupadas por estado
(montos a BRUTO) y por ultimo lo cobrado desglosado por metodo de pago.
Son 3 result sets seguidos. Solo lectura.
(T4a, 20/12/2026) Lo cobrado cuenta solo pagos ACTIVO: un abono ACTIVO SI entra
(es efectivo cobrado en el turno); un pago ANULADO no entra.
*/
CREATE PROCEDURE SP_CIERRE_CAJA(IN P_FECHA DATE)
proc_label: BEGIN
    -- 1. La fecha no puede faltar
    IF P_FECHA IS NULL THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: INGRESE LA FECHA DEL CIERRE.';
    END IF;

    -- 2. Resumen general del dia
    SELECT
        P_FECHA AS FECHA,
        (SELECT COUNT(*) FROM VENTAS
          WHERE FECHA >= P_FECHA AND FECHA < P_FECHA + INTERVAL 1 DAY)
            AS VENTAS_DEL_DIA,
        (SELECT IFNULL(SUM(BRUTO_NETO), 0) FROM VW_VENTA_NETA
          WHERE FECHA >= P_FECHA AND FECHA < P_FECHA + INTERVAL 1 DAY
            AND ESTADO = 'REALIZADA')
            AS MONTO_REALIZADO,
        (SELECT IFNULL(SUM(MONTO), 0) FROM PAGOS
          WHERE FECHA >= P_FECHA AND FECHA < P_FECHA + INTERVAL 1 DAY
            AND ESTADO = 'ACTIVO')
            AS COBRADO;

    -- 3. Las ventas del dia agrupadas por estado (montos a BRUTO neto)
    SELECT ESTADO,
           COUNT(*) AS CANTIDAD,
           IFNULL(SUM(BRUTO_NETO), 0) AS MONTO
      FROM VW_VENTA_NETA
     WHERE FECHA >= P_FECHA AND FECHA < P_FECHA + INTERVAL 1 DAY
     GROUP BY ESTADO;

    -- 4. Lo cobrado del dia por metodo de pago
    SELECT MP.NOMBRE AS METODO,
           COUNT(*) AS OPERACIONES,
           IFNULL(SUM(P.MONTO), 0) AS COBRADO
      FROM PAGOS P
      JOIN METODOS_PAGO MP ON MP.ID_METODO_PAGO = P.ID_METODO_PAGO
     WHERE P.FECHA >= P_FECHA AND P.FECHA < P_FECHA + INTERVAL 1 DAY
       AND P.ESTADO = 'ACTIVO'
     GROUP BY MP.ID_METODO_PAGO, MP.NOMBRE
     ORDER BY COBRADO DESC;
END //
DROP PROCEDURE IF EXISTS SP_ESTADO_TURNO ;
/*
SP_ESTADO_TURNO
Enseña el turno ABIERTO de una caja con lo cobrado hasta ahora
(ventana: FECHA_APERTURA -> ahora). Si no hay turno abierto,
devuelve una fila con ESTADO_TURNO = 'SIN TURNO' (fila única, sin join).
Solo lectura. (T4a) Lo cobrado cuenta solo pagos ACTIVO.
*/
CREATE PROCEDURE SP_ESTADO_TURNO(IN P_CAJA VARCHAR(20))
proc_label: BEGIN
    DECLARE V_ID INT DEFAULT NULL;

    SELECT ID_TURNO INTO V_ID
    FROM TURNO_CAJA
    WHERE CAJA = P_CAJA AND ESTADO = 'ABIERTO'
    LIMIT 1;

    IF V_ID IS NULL THEN
        SELECT 'SIN TURNO' AS ESTADO_TURNO, P_CAJA AS CAJA;
        LEAVE proc_label;
    END IF;

    SELECT
        T.ID_TURNO,
        T.CAJA,
        'ABIERTO' AS ESTADO_TURNO,
        T.FECHA_APERTURA,
        T.MONTO_INICIAL,
        E.NOMBRE AS EMPLEADO_APERTURA,
        (SELECT IFNULL(SUM(P.MONTO), 0)
           FROM PAGOS P
          WHERE P.FECHA >= T.FECHA_APERTURA
            AND P.FECHA <= NOW()
            AND P.ESTADO = 'ACTIVO') AS COBRADO_HASTA_AHORA,
        (T.MONTO_INICIAL +
         (SELECT IFNULL(SUM(P.MONTO), 0)
            FROM PAGOS P
           WHERE P.FECHA >= T.FECHA_APERTURA
             AND P.FECHA <= NOW()
             AND P.ESTADO = 'ACTIVO')) AS SALDO_ESPERADO_VIVO
    FROM TURNO_CAJA T
    JOIN EMPLEADOS E ON E.ID_EMPLEADO = T.ID_EMPLEADO_APERTURA
    WHERE T.ID_TURNO = V_ID;
END //
DROP PROCEDURE IF EXISTS SP_CERRAR_TURNO ;
/*
SP_CERRAR_TURNO
Cierra el turno con su cuadre: calcula el saldo ESPERADO (monto inicial
+ todo lo cobrado en PAGOS dentro de la ventana del turno), recibe el
SALDO_REAL que cuenta el empleado y guarda la DIFERENCIA (real - esperado).
0 = cuadra; negativo = falta plata; positivo = sobra.
Devuelve el resumen del cierre como result set.
(T4a) El esperado cuenta solo pagos ACTIVO: un abono ACTIVO SI mueve el cuadre
(es efectivo cobrado); un pago anulado no.
*/
CREATE PROCEDURE SP_CERRAR_TURNO(
    IN P_ID_TURNO INT,
    IN P_SALDO_REAL DECIMAL(10, 2),
    IN P_ID_EMPLEADO_CIERRE INT
)
proc_label: BEGIN
    DECLARE V_ESPERADO DECIMAL(10, 2) DEFAULT 0.00;

    -- 1. Que exista y esté abierto
    IF NOT EXISTS (SELECT 1 FROM TURNO_CAJA WHERE ID_TURNO = P_ID_TURNO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO EXISTE ESE TURNO.';
    END IF;
    IF EXISTS (SELECT 1 FROM TURNO_CAJA WHERE ID_TURNO = P_ID_TURNO AND ESTADO = 'CERRADO') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESE TURNO YA ESTA CERRADO.';
    END IF;
    IF P_SALDO_REAL IS NULL OR P_SALDO_REAL < 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CIERRE REAL NO PUEDE SER NEGATIVO.';
    END IF;

    -- 2. Cuadre: esperado = apertura + cobrado dentro de la ventana del turno
    SELECT MONTO_INICIAL + IFNULL(
        (SELECT SUM(P.MONTO) FROM PAGOS P
          WHERE P.FECHA >= (SELECT FECHA_APERTURA FROM TURNO_CAJA WHERE ID_TURNO = P_ID_TURNO)
            AND P.FECHA <= NOW()
            AND P.ESTADO = 'ACTIVO'), 0)
    INTO V_ESPERADO
    FROM TURNO_CAJA WHERE ID_TURNO = P_ID_TURNO;

    -- 3. Cerramos y guardamos el cuadre
    UPDATE TURNO_CAJA
       SET ID_EMPLEADO_CIERRE = P_ID_EMPLEADO_CIERRE,
           FECHA_CIERRE = NOW(),
           SALDO_ESPERADO = V_ESPERADO,
           SALDO_REAL = P_SALDO_REAL,
           DIFERENCIA = P_SALDO_REAL - V_ESPERADO,
           ESTADO = 'CERRADO'
     WHERE ID_TURNO = P_ID_TURNO;

    -- 4. Mensaje del cuadre (lo primero, para Recogermensaje de la app)
    SELECT CONCAT(
        'EXITO: TURNO #', P_ID_TURNO, ' CERRADO. ',
        CASE
            WHEN P_SALDO_REAL - V_ESPERADO = 0 THEN 'CUADRA.'
            WHEN P_SALDO_REAL - V_ESPERADO < 0 THEN CONCAT('FALTA $', ABS(P_SALDO_REAL - V_ESPERADO), '.')
            ELSE CONCAT('SOBRA $', P_SALDO_REAL - V_ESPERADO, '.')
        END
    ) AS MENSAJE;

    -- 5. Resumen del cierre (una sola fila)
    SELECT
        T.ID_TURNO,
        T.CAJA,
        T.FECHA_APERTURA,
        T.FECHA_CIERRE,
        EA.NOMBRE AS EMPLEADO_APERTURA,
        EC.NOMBRE AS EMPLEADO_CIERRE,
        T.MONTO_INICIAL,
        T.SALDO_ESPERADO,
        T.SALDO_REAL,
        T.DIFERENCIA
    FROM TURNO_CAJA T
    JOIN EMPLEADOS EA ON EA.ID_EMPLEADO = T.ID_EMPLEADO_APERTURA
    LEFT JOIN EMPLEADOS EC ON EC.ID_EMPLEADO = T.ID_EMPLEADO_CIERRE
    WHERE T.ID_TURNO = P_ID_TURNO;
END //
DROP TRIGGER IF EXISTS TR_APLICACION_VALIDAR //
CREATE TRIGGER TR_APLICACION_VALIDAR
BEFORE INSERT ON APLICACIONES_PAGO
FOR EACH ROW
BEGIN
    DECLARE v_venta_cuota INT;
    DECLARE v_capital DECIMAL(12, 2);
    DECLARE v_interes DECIMAL(12, 2);
    DECLARE v_capital_aplicado DECIMAL(12, 2);
    DECLARE v_interes_aplicado DECIMAL(12, 2);

    SELECT F.ID_VENTA, C.CAPITAL, C.INTERES
      INTO v_venta_cuota, v_capital, v_interes
      FROM CUOTAS C
      JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
     WHERE C.ID_CUOTA = NEW.ID_CUOTA
       FOR UPDATE;

    IF NOT EXISTS (SELECT 1 FROM PAGOS WHERE ID_PAGO = NEW.ID_PAGO AND ID_VENTA = v_venta_cuota) THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: EL PAGO NO CORRESPONDE A LA VENTA DE ESTA CUOTA.';
    END IF;

    -- (T4a) Un abono ANULADO ya no cuenta: su cuota vuelve a estar disponible.
    SELECT COALESCE(SUM(A.CAPITAL_APLICADO), 0), COALESCE(SUM(A.INTERES_APLICADO), 0)
      INTO v_capital_aplicado, v_interes_aplicado
      FROM APLICACIONES_PAGO A
      JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
     WHERE A.ID_CUOTA = NEW.ID_CUOTA;

    IF v_capital_aplicado + NEW.CAPITAL_APLICADO > v_capital
       OR v_interes_aplicado + NEW.INTERES_APLICADO > v_interes THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA APLICACION SUPERA LO QUE DEBE LA CUOTA.';
    END IF;
END //
DROP PROCEDURE IF EXISTS 45_SP_CREAR_FINANCIAMIENTO //
CREATE PROCEDURE 45_SP_CREAR_FINANCIAMIENTO(
    IN P_ID_VENTA INT,
    IN P_INICIAL DECIMAL(12, 2),
    IN P_PLAZO INT,
    IN P_FRECUENCIA VARCHAR(10),
    IN P_TASA_ESPERADA DECIMAL(9, 6),
    IN P_CUOTAS LONGTEXT,
    IN P_AUTORIZACION VARCHAR(64),
    IN P_ID_EMPLEADO INT
)
BEGIN
    DECLARE v_propia TINYINT DEFAULT 0;
    DECLARE v_estado VARCHAR(20);
    DECLARE v_cliente INT;
    DECLARE v_pol INT;
    DECLARE v_precio DECIMAL(12, 2);
    DECLARE v_inicial_min DECIMAL(12, 2);
    DECLARE v_tasa DECIMAL(9, 6);
    DECLARE v_plazo_max INT;
    DECLARE v_requiere TINYINT;
    DECLARE v_motivo VARCHAR(255);
    DECLARE v_msg VARCHAR(255);
    DECLARE v_pagado DECIMAL(12, 2);
    DECLARE v_n INT;
    DECLARE v_cuotas INT;
    DECLARE v_aprueba INT DEFAULT NULL;
    DECLARE v_id INT;
    DECLARE v_periodos INT;
    DECLARE v_k INT;
    DECLARE v_tasa_u DECIMAL(20, 0);
    DECLARE v_den DECIMAL(20, 0);
    DECLARE v_saldo_c DECIMAL(20, 0);
    DECLARE v_cap_c DECIMAL(20, 0);
    DECLARE v_int_c DECIMAL(20, 0);
    DECLARE v_total_c DECIMAL(20, 0);

    -- El handler NO borra las tablas temporales: el aviso de un DROP ... IF
    -- EXISTS reemplazaria al error original que RESIGNAL tiene que devolver.
    -- Se recrean al principio de cada llamada y mueren con la sesion.
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;

    -- 1. La venta: en proceso y sin contrato.
    SELECT ESTADO, ID_CLIENTE INTO v_estado, v_cliente
      FROM VENTAS WHERE ID_VENTA = P_ID_VENTA FOR UPDATE;
    IF v_estado IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA VENTA NO EXISTE.';
    END IF;
    IF v_estado <> 'EN_PROCESO' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: SOLO SE PUEDE FINANCIAR UNA VENTA EN PROCESO.';
    END IF;
    IF EXISTS (SELECT 1 FROM FINANCIAMIENTOS WHERE ID_VENTA = P_ID_VENTA) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA VENTA YA TIENE UN CONTRATO DE CREDITO.';
    END IF;
    IF P_FRECUENCIA IS NULL OR P_FRECUENCIA NOT IN ('MENSUAL', 'QUINCENAL') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA FRECUENCIA DEBE SER MENSUAL O QUINCENAL.';
    END IF;

    -- 2. Condiciones con las lineas reales de la venta.
    DROP TEMPORARY TABLE IF EXISTS TMP_CREDITO_LINEAS;
    CREATE TEMPORARY TABLE TMP_CREDITO_LINEAS (
        ID_DETALLE_VENTA INT NULL, ID_PRODUCTO INT NULL, ID_CATEGORIA INT NULL,
        MONTO DECIMAL(12, 2) NULL, NIVEL INT NULL, CANT INT NULL, ID_PROMOCION INT NULL,
        MATRIZ_PROMO TINYINT NOT NULL DEFAULT 0, INICIAL_PCT DECIMAL(5, 2) NULL,
        PLAZO_MAX INT NULL, ID_TASA INT NULL, TASA DECIMAL(9, 6) NULL
    );
    INSERT INTO TMP_CREDITO_LINEAS (ID_DETALLE_VENTA, ID_PRODUCTO, MONTO)
    SELECT ID_DETALLE_VENTA, ID_PRODUCTO, SUBTOTAL + MONTO_ITBIS
      FROM DETALLES_VENTA WHERE ID_VENTA = P_ID_VENTA;

    CALL 45_SP_CONDICIONES_CREDITO(v_cliente, P_INICIAL, P_PLAZO, CURDATE(),
         v_pol, v_precio, v_inicial_min, v_tasa, v_plazo_max, v_requiere, v_motivo);
    IF v_motivo IS NOT NULL THEN
        SET v_msg = CONCAT('ERROR: ', v_motivo);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
    IF P_TASA_ESPERADA IS NULL OR v_tasa <> P_TASA_ESPERADA THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LAS CONDICIONES CAMBIARON; VUELVA A COTIZAR.';
    END IF;

    -- 3. La inicial ya registrada como pago, exacta.
    SELECT IFNULL(SUM(MONTO), 0) INTO v_pagado FROM PAGOS WHERE ID_VENTA = P_ID_VENTA AND ESTADO = 'ACTIVO';
    IF v_pagado <> P_INICIAL THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: EL PAGO INICIAL REGISTRADO NO COINCIDE CON LA INICIAL.';
    END IF;

    -- 4. Cuotas.
    IF P_CUOTAS IS NULL OR NOT JSON_VALID(P_CUOTAS) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LAS CUOTAS DEBEN SER UN JSON VALIDO.';
    END IF;
    DROP TEMPORARY TABLE IF EXISTS TMP_CREDITO_CUOTAS;
    CREATE TEMPORARY TABLE TMP_CREDITO_CUOTAS (
        NUMERO INT NULL, VENCIMIENTO DATE NULL,
        CAPITAL DECIMAL(12, 2) NULL, INTERES DECIMAL(12, 2) NULL
    );
    INSERT INTO TMP_CREDITO_CUOTAS (NUMERO, VENCIMIENTO, CAPITAL, INTERES)
    SELECT J.NUMERO, J.VENCIMIENTO, J.CAPITAL, J.INTERES
      FROM JSON_TABLE(P_CUOTAS, '$[*]' COLUMNS (
               NUMERO INT PATH '$.numero',
               VENCIMIENTO DATE PATH '$.vencimiento',
               CAPITAL DECIMAL(12, 2) PATH '$.capital',
               INTERES DECIMAL(12, 2) PATH '$.interes')) J;
    SET v_n = IF(P_FRECUENCIA = 'MENSUAL', P_PLAZO, P_PLAZO * 2);
    SELECT COUNT(*) INTO v_cuotas FROM TMP_CREDITO_CUOTAS;
    IF v_cuotas <> v_n
       OR (SELECT COUNT(DISTINCT NUMERO) FROM TMP_CREDITO_CUOTAS) <> v_n
       OR (SELECT MIN(NUMERO) FROM TMP_CREDITO_CUOTAS) <> 1
       OR (SELECT MAX(NUMERO) FROM TMP_CREDITO_CUOTAS) <> v_n THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA CANTIDAD O NUMERACION DE CUOTAS NO CORRESPONDE AL PLAZO.';
    END IF;
    IF EXISTS (SELECT 1 FROM TMP_CREDITO_CUOTAS
                WHERE VENCIMIENTO IS NULL OR CAPITAL IS NULL OR CAPITAL <= 0
                   OR INTERES IS NULL OR INTERES < 0) THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: CADA CUOTA NECESITA VENCIMIENTO, CAPITAL MAYOR QUE CERO E INTERES NO NEGATIVO.';
    END IF;
    IF (SELECT SUM(CAPITAL) FROM TMP_CREDITO_CUOTAS) <> v_precio - P_INICIAL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LAS CUOTAS NO SUMAN EL CAPITAL FINANCIADO.';
    END IF;
    IF (SELECT MIN(VENCIMIENTO) FROM TMP_CREDITO_CUOTAS) <= CURDATE()
       OR (SELECT COUNT(*) FROM (
               SELECT VENCIMIENTO, LAG(VENCIMIENTO) OVER (ORDER BY NUMERO) AS ANTERIOR
                 FROM TMP_CREDITO_CUOTAS) X
            WHERE X.ANTERIOR IS NOT NULL AND X.VENCIMIENTO <= X.ANTERIOR) > 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LOS VENCIMIENTOS DEBEN SER FUTUROS Y CRECIENTES.';
    END IF;
    -- Calendario con la regla de calculadora_credito (C1), en centavos y
    -- aritmetica entera exacta: interes = saldo x tasa / (100 % x periodos)
    -- half-up; todas las cuotas iguales salvo la ultima, que liquida el saldo
    -- y no se aparta mas de 2 centavos por cuota del resto.
    SET v_periodos = IF(P_FRECUENCIA = 'MENSUAL', 12, 24);
    SET v_tasa_u = v_tasa * 1000000;
    SET v_den = 100 * 1000000 * v_periodos;
    SET v_saldo_c = (v_precio - P_INICIAL) * 100;
    SET v_k = 1;
    WHILE v_k <= v_n DO
        SELECT CAPITAL * 100, INTERES * 100 INTO v_cap_c, v_int_c
          FROM TMP_CREDITO_CUOTAS WHERE NUMERO = v_k;
        IF v_int_c <> (v_saldo_c * v_tasa_u * 2 + v_den) DIV (2 * v_den) THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: EL INTERES DE UNA CUOTA NO CORRESPONDE A LA TASA Y AL SALDO.';
        END IF;
        IF v_k = 1 THEN
            SET v_total_c = v_cap_c + v_int_c;
        ELSEIF v_k < v_n AND v_cap_c + v_int_c <> v_total_c THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LAS CUOTAS (SALVO LA ULTIMA) DEBEN SER IGUALES.';
        ELSEIF v_k = v_n AND ABS(v_cap_c + v_int_c - v_total_c) > 2 * v_n THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA ULTIMA CUOTA SE APARTA DEMASIADO DE LAS DEMAS.';
        END IF;
        SET v_saldo_c = v_saldo_c - v_cap_c;
        SET v_k = v_k + 1;
    END WHILE;

    -- 5. Aprobacion (S18).
    IF v_requiere = 1 THEN
        SELECT U.ID_EMPLEADO INTO v_aprueba
          FROM SESIONES S
          JOIN USUARIOS U ON U.ID_USUARIO = S.ID_USUARIO
          JOIN ROLES R ON R.ID_ROL = U.ID_ROL
         WHERE S.TOKEN = @TOKEN_SESION AND S.EXPIRA > NOW()
           AND EXISTS (SELECT 1 FROM ROL_PERMISO RP
                         JOIN PERMISOS P ON P.ID_PERMISO = RP.ID_PERMISO
                        WHERE RP.ROL_NOMBRE = R.NOMBRE_ROL AND P.NOMBRE_PERMISO = 'CREDITO_APROBAR')
         LIMIT 1;
        IF v_aprueba IS NULL THEN
            IF P_AUTORIZACION IS NULL OR P_AUTORIZACION = '' THEN
                SIGNAL SQLSTATE '45000'
                    SET MESSAGE_TEXT = 'ERROR: ESTE CREDITO SUPERA EL MONTO DE APROBACION Y REQUIERE LA CLAVE DE UN SUPERVISOR.';
            END IF;
            -- Se revalida al consumir: el supervisor tiene que seguir ACTIVO y
            -- con CREDITO_APROBAR (pudo perderlo despues de emitir la clave).
            SELECT A.ID_EMPLEADO INTO v_aprueba
              FROM AUTORIZACIONES_CREDITO A
              JOIN USUARIOS U ON U.ID_USUARIO = A.ID_USUARIO
              JOIN ROLES R ON R.ID_ROL = U.ID_ROL
             WHERE A.TOKEN = P_AUTORIZACION AND A.ID_FINANCIAMIENTO IS NULL AND A.EXPIRA > NOW()
               AND U.ESTADO = 'ACTIVO'
               AND EXISTS (SELECT 1 FROM ROL_PERMISO RP
                             JOIN PERMISOS P ON P.ID_PERMISO = RP.ID_PERMISO
                            WHERE RP.ROL_NOMBRE = R.NOMBRE_ROL AND P.NOMBRE_PERMISO = 'CREDITO_APROBAR')
               FOR UPDATE;
            IF v_aprueba IS NULL THEN
                SIGNAL SQLSTATE '45000'
                    SET MESSAGE_TEXT = 'ERROR: LA AUTORIZACION DEL SUPERVISOR NO ES VALIDA, VENCIO O YA SE USO.';
            END IF;
        END IF;
    END IF;

    -- 6. Contrato, lineas, cuotas y consumo de la autorizacion.
    INSERT INTO FINANCIAMIENTOS
        (ID_VENTA, ID_CLIENTE, ID_POLITICA, PRECIO_TOTAL, INICIAL, CAPITAL, TASA_ANUAL,
         FRECUENCIA, PLAZO_MESES, FECHA_INICIO, ESTADO, CONDICIONES,
         ID_EMPLEADO_CREA, ID_EMPLEADO_APRUEBA, FECHA_APROBACION, MORA_PCT, DIAS_GRACIA)
    SELECT P_ID_VENTA, v_cliente, v_pol, v_precio, P_INICIAL, v_precio - P_INICIAL, v_tasa,
           P_FRECUENCIA, P_PLAZO, CURDATE(), 'ACTIVO',
           JSON_OBJECT(
               'politica', JSON_OBJECT(
                   'id', PC.ID_POLITICA, 'nombre', PC.NOMBRE,
                   'inicial_minima_pct', PC.INICIAL_MINIMA_PCT,
                   'plazo_maximo_meses', PC.PLAZO_MAXIMO_MESES,
                   'limite_cliente', PC.LIMITE_CLIENTE, 'dias_gracia', PC.DIAS_GRACIA,
                   'monto_aprobacion', PC.MONTO_APROBACION,
                   'bloquear_si_vencido', PC.BLOQUEAR_SI_VENCIDO),
               'precio_total', v_precio, 'inicial', P_INICIAL,
               'inicial_minima', v_inicial_min, 'capital', v_precio - P_INICIAL,
               'tasa_anual', v_tasa, 'plazo_meses', P_PLAZO, 'plazo_maximo', v_plazo_max,
               'frecuencia', P_FRECUENCIA, 'requiere_aprobacion', v_requiere,
               'lineas', (SELECT JSON_ARRAYAGG(JSON_OBJECT(
                              'id_detalle_venta', L.ID_DETALLE_VENTA, 'id_producto', L.ID_PRODUCTO,
                              'monto', L.MONTO, 'id_promocion', L.ID_PROMOCION,
                              'id_tasa', L.ID_TASA, 'tasa_anual', L.TASA,
                              'inicial_minima_pct', L.INICIAL_PCT,
                              'plazo_maximo_meses', L.PLAZO_MAX))
                            FROM TMP_CREDITO_LINEAS L)),
           P_ID_EMPLEADO, v_aprueba, IF(v_aprueba IS NULL, NULL, NOW()), PC.MORA_PCT, PC.DIAS_GRACIA
      FROM POLITICAS_CREDITO PC WHERE PC.ID_POLITICA = v_pol;
    SET v_id = LAST_INSERT_ID();

    INSERT INTO FINANCIAMIENTO_LINEAS
        (ID_FINANCIAMIENTO, ID_DETALLE_VENTA, MONTO, ID_PROMOCION, ID_TASA,
         INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, TASA_ANUAL)
    SELECT v_id, ID_DETALLE_VENTA, MONTO, ID_PROMOCION, ID_TASA, INICIAL_PCT, PLAZO_MAX, TASA
      FROM TMP_CREDITO_LINEAS;

    INSERT INTO CUOTAS (ID_FINANCIAMIENTO, NUMERO, VENCIMIENTO, CAPITAL, INTERES)
    SELECT v_id, NUMERO, VENCIMIENTO, CAPITAL, INTERES
      FROM TMP_CREDITO_CUOTAS ORDER BY NUMERO;

    IF v_requiere = 1 AND P_AUTORIZACION IS NOT NULL AND P_AUTORIZACION <> '' THEN
        UPDATE AUTORIZACIONES_CREDITO SET ID_FINANCIAMIENTO = v_id
         WHERE TOKEN = P_AUTORIZACION AND ID_FINANCIAMIENTO IS NULL;
    END IF;

    DROP TEMPORARY TABLE IF EXISTS TMP_CREDITO_LINEAS;
    DROP TEMPORARY TABLE IF EXISTS TMP_CREDITO_CUOTAS;
    IF v_propia = 1 THEN
        COMMIT;
    END IF;

    SELECT CONCAT('EXITO: CONTRATO ', v_id, ' CREADO PARA LA VENTA ', P_ID_VENTA, '.') AS MENSAJE,
           v_id AS ID_FINANCIAMIENTO;
END //
DROP PROCEDURE IF EXISTS 45_SP_CONDICIONES_CREDITO //
CREATE PROCEDURE 45_SP_CONDICIONES_CREDITO(
    IN P_ID_CLIENTE INT,
    IN P_INICIAL DECIMAL(12, 2),
    IN P_PLAZO INT,
    IN P_FECHA DATE,
    OUT P_ID_POLITICA INT,
    OUT P_PRECIO DECIMAL(12, 2),
    OUT P_INICIAL_MINIMA DECIMAL(12, 2),
    OUT P_TASA DECIMAL(9, 6),
    OUT P_PLAZO_MAXIMO INT,
    OUT P_REQUIERE_APROBACION TINYINT,
    OUT P_MOTIVO VARCHAR(255)
)
proc_label: BEGIN
    DECLARE v_pol_inicial DECIMAL(5, 2);
    DECLARE v_pol_plazo INT;
    DECLARE v_limite DECIMAL(12, 2);
    DECLARE v_gracia INT;
    DECLARE v_requiere TINYINT;
    DECLARE v_monto_aprobacion DECIMAL(12, 2);
    DECLARE v_bloquear TINYINT;
    DECLARE v_lineas INT DEFAULT 0;
    DECLARE v_producto VARCHAR(150);
    DECLARE v_deuda DECIMAL(14, 2) DEFAULT 0;

    SET P_ID_POLITICA = NULL, P_PRECIO = NULL, P_INICIAL_MINIMA = NULL, P_TASA = NULL,
        P_PLAZO_MAXIMO = NULL, P_REQUIERE_APROBACION = 0, P_MOTIVO = NULL;

    SELECT ID_POLITICA, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, DIAS_GRACIA,
           REQUIERE_APROBACION, MONTO_APROBACION, BLOQUEAR_SI_VENCIDO
      INTO P_ID_POLITICA, v_pol_inicial, v_pol_plazo, v_limite, v_gracia,
           v_requiere, v_monto_aprobacion, v_bloquear
      FROM POLITICAS_CREDITO WHERE VIGENTE = 1;
    IF P_ID_POLITICA IS NULL THEN
        SET P_MOTIVO = 'NO HAY UNA POLITICA DE CREDITO VIGENTE.';
        LEAVE proc_label;
    END IF;

    -- 1. Entrada.
    SELECT COUNT(*), SUM(MONTO) INTO v_lineas, P_PRECIO FROM TMP_CREDITO_LINEAS;
    IF v_lineas = 0 OR IFNULL(P_PRECIO, 0) <= 0 THEN
        SET P_MOTIVO = 'LA VENTA NO TIENE PRODUCTOS.';
        LEAVE proc_label;
    END IF;
    IF P_PLAZO IS NULL OR P_PLAZO < 1 THEN
        SET P_MOTIVO = 'EL PLAZO DEBE SER DE AL MENOS 1 MES.';
        LEAVE proc_label;
    END IF;
    IF P_INICIAL IS NULL OR P_INICIAL < 0 THEN
        SET P_MOTIVO = 'LA INICIAL NO PUEDE SER NEGATIVA.';
        LEAVE proc_label;
    END IF;
    IF P_INICIAL >= P_PRECIO THEN
        SET P_MOTIVO = 'LA INICIAL CUBRE TODO EL PRECIO: ES UNA VENTA DE CONTADO.';
        LEAVE proc_label;
    END IF;

    -- 2. Cliente.
    IF NOT EXISTS (SELECT 1 FROM CLIENTES WHERE ID_CLIENTE = P_ID_CLIENTE AND ESTADO = 'ACTIVO') THEN
        SET P_MOTIVO = 'EL CLIENTE NO EXISTE O ESTA INACTIVO.';
        LEAVE proc_label;
    END IF;
    IF (SELECT CEDULA FROM CLIENTES WHERE ID_CLIENTE = P_ID_CLIENTE) IS NULL THEN
        SET P_MOTIVO = 'EL CLIENTE NECESITA CEDULA PARA COMPRAR FIADO.';
        LEAVE proc_label;
    END IF;
    IF v_bloquear = 1 AND EXISTS (
        SELECT 1 FROM CUOTAS C
          JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
         WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO = 'ACTIVO'
           AND C.ESTADO <> 'PAGADA'
           AND C.VENCIMIENTO + INTERVAL v_gracia DAY < P_FECHA
    ) THEN
        SET P_MOTIVO = 'EL CLIENTE TIENE CUOTAS VENCIDAS.';
        LEAVE proc_label;
    END IF;
    SELECT IFNULL(SUM(C.CAPITAL), 0)
           - IFNULL((SELECT SUM(A.CAPITAL_APLICADO)
                       FROM APLICACIONES_PAGO A
                       JOIN PAGOS PG ON PG.ID_PAGO = A.ID_PAGO AND PG.ESTADO = 'ACTIVO'
                       JOIN CUOTAS C2 ON C2.ID_CUOTA = A.ID_CUOTA
                       JOIN FINANCIAMIENTOS F2 ON F2.ID_FINANCIAMIENTO = C2.ID_FINANCIAMIENTO
                      WHERE F2.ID_CLIENTE = P_ID_CLIENTE AND F2.ESTADO = 'ACTIVO'), 0)
      INTO v_deuda
      FROM CUOTAS C
      JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
     WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO = 'ACTIVO';
    IF v_deuda + (P_PRECIO - P_INICIAL) > v_limite THEN
        SET P_MOTIVO = CONCAT('SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: ',
                              GREATEST(v_limite - v_deuda, 0), ').');
        LEAVE proc_label;
    END IF;

    -- 3. Regla de cada linea: la promocion vigente mas especifica o la politica.
    UPDATE TMP_CREDITO_LINEAS L
      JOIN PRODUCTOS P ON P.ID_PRODUCTO = L.ID_PRODUCTO
       SET L.ID_CATEGORIA = P.ID_CATEGORIA;
    UPDATE TMP_CREDITO_LINEAS L
       SET L.NIVEL = (
           SELECT MAX(CASE WHEN PR.ID_PRODUCTO = L.ID_PRODUCTO THEN 3
                           WHEN PR.ID_CATEGORIA = L.ID_CATEGORIA THEN 2 ELSE 1 END)
             FROM PROMOCIONES_CREDITO PR
            WHERE PR.ESTADO = 'ACTIVA' AND P_FECHA BETWEEN PR.FECHA_INICIO AND PR.FECHA_FIN
              AND (PR.ID_PRODUCTO = L.ID_PRODUCTO OR PR.ID_CATEGORIA = L.ID_CATEGORIA
                   OR (PR.ID_PRODUCTO IS NULL AND PR.ID_CATEGORIA IS NULL)));
    UPDATE TMP_CREDITO_LINEAS L
       SET L.CANT = (
           SELECT COUNT(*) FROM PROMOCIONES_CREDITO PR
            WHERE PR.ESTADO = 'ACTIVA' AND P_FECHA BETWEEN PR.FECHA_INICIO AND PR.FECHA_FIN
              AND CASE WHEN PR.ID_PRODUCTO = L.ID_PRODUCTO THEN 3
                       WHEN PR.ID_CATEGORIA = L.ID_CATEGORIA THEN 2
                       WHEN PR.ID_PRODUCTO IS NULL AND PR.ID_CATEGORIA IS NULL THEN 1
                       ELSE 0 END = L.NIVEL),
           L.ID_PROMOCION = (
           SELECT MIN(PR.ID_PROMOCION) FROM PROMOCIONES_CREDITO PR
            WHERE PR.ESTADO = 'ACTIVA' AND P_FECHA BETWEEN PR.FECHA_INICIO AND PR.FECHA_FIN
              AND CASE WHEN PR.ID_PRODUCTO = L.ID_PRODUCTO THEN 3
                       WHEN PR.ID_CATEGORIA = L.ID_CATEGORIA THEN 2
                       WHEN PR.ID_PRODUCTO IS NULL AND PR.ID_CATEGORIA IS NULL THEN 1
                       ELSE 0 END = L.NIVEL);
    SELECT MIN(P.NOMBRE) INTO v_producto
      FROM TMP_CREDITO_LINEAS L JOIN PRODUCTOS P ON P.ID_PRODUCTO = L.ID_PRODUCTO
     WHERE L.CANT > 1;
    IF v_producto IS NOT NULL THEN
        SET P_MOTIVO = CONCAT('HAY DOS PROMOCIONES VIGENTES DEL MISMO NIVEL PARA ', v_producto,
                              '; CORRIJA LAS PROMOCIONES.');
        LEAVE proc_label;
    END IF;
    UPDATE TMP_CREDITO_LINEAS L
      LEFT JOIN PROMOCIONES_CREDITO PR ON PR.ID_PROMOCION = L.ID_PROMOCION
       SET L.INICIAL_PCT = IFNULL(PR.INICIAL_MINIMA_PCT, v_pol_inicial),
           L.PLAZO_MAX = IFNULL(PR.PLAZO_MAXIMO_MESES, v_pol_plazo),
           L.MATRIZ_PROMO = (L.ID_PROMOCION IS NOT NULL AND EXISTS (
               SELECT 1 FROM TASAS_CREDITO T WHERE T.ID_PROMOCION = L.ID_PROMOCION));

    -- 4. Inicial minima y plazo maximo del contrato.
    SELECT SUM(ROUND(MONTO * INICIAL_PCT / 100, 2)), MIN(PLAZO_MAX)
      INTO P_INICIAL_MINIMA, P_PLAZO_MAXIMO
      FROM TMP_CREDITO_LINEAS;
    SET P_REQUIERE_APROBACION = (v_requiere = 1 AND P_PRECIO - P_INICIAL > v_monto_aprobacion);
    IF P_INICIAL < P_INICIAL_MINIMA THEN
        SET P_MOTIVO = CONCAT('LA INICIAL MINIMA ES ', P_INICIAL_MINIMA, '.');
        LEAVE proc_label;
    END IF;
    IF P_PLAZO > P_PLAZO_MAXIMO THEN
        SET P_MOTIVO = CONCAT('EL PLAZO MAXIMO ES ', P_PLAZO_MAXIMO, ' MESES.');
        LEAVE proc_label;
    END IF;

    -- 5. Tasa de cada linea: [min, max) en plazo y en % de inicial del contrato.
    UPDATE TMP_CREDITO_LINEAS L
       SET L.ID_TASA = (
           SELECT MIN(T.ID_TASA) FROM TASAS_CREDITO T
            WHERE ((L.MATRIZ_PROMO = 1 AND T.ID_PROMOCION = L.ID_PROMOCION)
                OR (L.MATRIZ_PROMO = 0 AND T.ID_POLITICA = P_ID_POLITICA))
              AND P_PLAZO >= T.PLAZO_MIN_MESES
              AND (T.PLAZO_MAX_MESES IS NULL OR P_PLAZO < T.PLAZO_MAX_MESES)
              AND P_INICIAL * 100 >= T.INICIAL_MIN_PCT * P_PRECIO
              AND (T.INICIAL_MAX_PCT IS NULL OR P_INICIAL * 100 < T.INICIAL_MAX_PCT * P_PRECIO));
    SELECT MIN(P.NOMBRE) INTO v_producto
      FROM TMP_CREDITO_LINEAS L JOIN PRODUCTOS P ON P.ID_PRODUCTO = L.ID_PRODUCTO
     WHERE L.ID_TASA IS NULL;
    IF v_producto IS NOT NULL THEN
        SET P_MOTIVO = CONCAT('NO FINANCIABLE: NO HAY TASA PARA ', P_PLAZO,
                              ' MESES CON ESA INICIAL (', v_producto, ').');
        LEAVE proc_label;
    END IF;
    UPDATE TMP_CREDITO_LINEAS L
      JOIN TASAS_CREDITO T ON T.ID_TASA = L.ID_TASA
       SET L.TASA = T.TASA_ANUAL;
    SELECT ROUND(SUM(MONTO * TASA) / P_PRECIO, 6) INTO P_TASA FROM TMP_CREDITO_LINEAS;
END //
DROP PROCEDURE IF EXISTS 45_SP_RECALCULAR_CUOTAS //
CREATE PROCEDURE 45_SP_RECALCULAR_CUOTAS(IN P_ID_FINANCIAMIENTO INT)
BEGIN
    UPDATE CUOTAS C
       SET C.MORA_CARGADA = IFNULL((
               SELECT SUM(A.MORA_GENERADA)
                 FROM APLICACIONES_PAGO A
                 JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
                WHERE A.ID_CUOTA = C.ID_CUOTA), 0)
     WHERE C.ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO;

    UPDATE CUOTAS C
       SET C.ESTADO = CASE
               WHEN IFNULL((
                       SELECT SUM(A.CAPITAL_APLICADO)
                         FROM APLICACIONES_PAGO A
                         JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
                        WHERE A.ID_CUOTA = C.ID_CUOTA), 0) >= C.CAPITAL THEN 'PAGADA'
               WHEN IFNULL((
                       SELECT SUM(A.CAPITAL_APLICADO + A.INTERES_APLICADO + A.MORA_APLICADA)
                         FROM APLICACIONES_PAGO A
                         JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
                        WHERE A.ID_CUOTA = C.ID_CUOTA), 0) > 0 THEN 'PARCIAL'
               ELSE 'PENDIENTE'
           END
     WHERE C.ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO;

    UPDATE CUOTAS C
       SET C.INTERES_CONDONADO = IF(C.ESTADO = 'PAGADA',
               GREATEST(C.INTERES - IFNULL((
                   SELECT SUM(A.INTERES_APLICADO)
                     FROM APLICACIONES_PAGO A
                     JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
                    WHERE A.ID_CUOTA = C.ID_CUOTA), 0), 0), 0)
     WHERE C.ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO;
END //
DROP PROCEDURE IF EXISTS 45_SP_COTIZAR_CANCELACION //
CREATE PROCEDURE 45_SP_COTIZAR_CANCELACION(IN P_ID_FINANCIAMIENTO INT)
proc_label: BEGIN
    DECLARE v_estado VARCHAR(20);

    SELECT ESTADO INTO v_estado FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO;
    IF v_estado IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CONTRATO NO EXISTE.';
        LEAVE proc_label;
    END IF;
    IF v_estado <> 'ACTIVO' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CONTRATO NO ESTA ACTIVO.';
        LEAVE proc_label;
    END IF;

    SELECT IFNULL(SUM(PENDIENTE_MORA), 0) AS MORA_PENDIENTE,
           IFNULL(SUM(PENDIENTE_INTERES), 0) AS INTERES_DEVENGADO_PENDIENTE,
           IFNULL(SUM(PENDIENTE_CAPITAL), 0) AS CAPITAL_PENDIENTE,
           IFNULL(SUM(PENDIENTE_TOTAL), 0) AS TOTAL_CANCELACION
      FROM VW_CUOTA_SALDO
     WHERE ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO;
END //
DROP PROCEDURE IF EXISTS 45_SP_REGISTRAR_ABONO //
CREATE PROCEDURE 45_SP_REGISTRAR_ABONO(
    IN P_ID_FINANCIAMIENTO INT,
    IN P_ID_METODO_PAGO INT,
    IN P_MONTO DECIMAL(10, 2),
    IN P_ID_EMPLEADO INT,
    IN P_ID_TURNO INT,
    IN P_CLAVE_IDEMPOTENCIA VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin
)
proc_label: BEGIN
    DECLARE v_propia TINYINT DEFAULT 0;
    DECLARE v_fin_estado VARCHAR(20);
    DECLARE v_venta INT;
    DECLARE v_venta_estado VARCHAR(20);
    DECLARE v_emp_venta INT;
    DECLARE v_subtotal DECIMAL(12, 2);
    DECLARE v_clave_existe INT DEFAULT 0;
    DECLARE v_replay TINYINT DEFAULT 0;
    DECLARE v_dup TINYINT DEFAULT 0;
    DECLARE v_sesion_usr INT DEFAULT NULL;
    DECLARE v_sesion_emp INT DEFAULT NULL;
    DECLARE v_pago INT DEFAULT NULL;
    DECLARE v_pago_venta INT;
    DECLARE v_pago_metodo INT;
    DECLARE v_pago_monto DECIMAL(10, 2);
    DECLARE v_pago_empleado INT;
    DECLARE v_pago_turno INT;
    DECLARE v_pago_estado VARCHAR(10);
    DECLARE v_pago_saldo DECIMAL(12, 2);
    DECLARE v_pago_contrato VARCHAR(20);
    DECLARE v_estado_contrato VARCHAR(20);
    DECLARE v_turno_estado VARCHAR(10);
    DECLARE v_existe INT DEFAULT 0;
    DECLARE v_lock_cuota INT;
    DECLARE v_fin_cursor INT DEFAULT 0;
    DECLARE v_due DECIMAL(12, 2) DEFAULT 0;
    DECLARE v_rem DECIMAL(12, 2);
    DECLARE v_saldo DECIMAL(12, 2) DEFAULT 0;
    DECLARE v_n INT DEFAULT 0;
    DECLARE v_i INT DEFAULT 1;
    DECLARE v_cuota INT;
    DECLARE v_pm DECIMAL(12, 2);
    DECLARE v_pi DECIMAL(12, 2);
    DECLARE v_pc DECIMAL(12, 2);
    DECLARE v_mt DECIMAL(12, 2);
    DECLARE v_mg DECIMAL(12, 2);
    DECLARE v_a_m DECIMAL(12, 2);
    DECLARE v_a_i DECIMAL(12, 2);
    DECLARE v_a_c DECIMAL(12, 2);
    DECLARE v_liquidado TINYINT DEFAULT 0;
    DECLARE cur_lock CURSOR FOR SELECT ID_CUOTA FROM CUOTAS WHERE ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO ORDER BY NUMERO FOR UPDATE;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_fin_cursor = 1;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;

    -- 1. Clave de idempotencia (mismas reglas que 24_SP_REGISTRAR_PAGO)
    IF P_CLAVE_IDEMPOTENCIA IS NULL OR CHAR_LENGTH(TRIM(P_CLAVE_IDEMPOTENCIA)) <> 36 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CLAVE DE IDEMPOTENCIA DEBE TENER 36 CARACTERES.';
    END IF;
    IF P_CLAVE_IDEMPOTENCIA NOT REGEXP '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[1-8][0-9A-Fa-f]{3}-[89ABab][0-9A-Fa-f]{3}-[0-9A-Fa-f]{12}$' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CLAVE DE IDEMPOTENCIA DEBE SER UN UUID VALIDO.';
    END IF;
    IF IFNULL(P_MONTO, 0) <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL MONTO DEBE SER MAYOR A CERO.';
    END IF;

    -- 1b. (T4f) Con sesion iniciada, el empleado del cobro es el de la sesion
    --     (FN_USUARIO_SESION, modulo 66). Sin sesion (llamada directa) no cambia.
    SET v_sesion_usr = FN_USUARIO_SESION();
    IF v_sesion_usr IS NOT NULL THEN
        SELECT ID_EMPLEADO INTO v_sesion_emp FROM USUARIOS WHERE ID_USUARIO = v_sesion_usr;
        IF NOT (v_sesion_emp <=> P_ID_EMPLEADO) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO COINCIDE CON LA SESION.';
        END IF;
    END IF;

    -- 2. Bloqueos: contrato, venta y cuotas (en ese orden, siempre igual)
    SELECT ESTADO, ID_VENTA INTO v_fin_estado, v_venta
      FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO FOR UPDATE;
    IF v_venta IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CONTRATO NO EXISTE.';
    END IF;
    SELECT ESTADO INTO v_venta_estado FROM VENTAS WHERE ID_VENTA = v_venta FOR UPDATE;

    SET v_fin_cursor = 0;
    OPEN cur_lock;
    lock_loop: REPEAT
        FETCH cur_lock INTO v_lock_cuota;
    UNTIL v_fin_cursor = 1 END REPEAT;
    CLOSE cur_lock;

    -- 3. Contrato activo y empleado con CREDITO_COBRAR
    IF NOT EXISTS (SELECT 1 FROM EMPLEADOS WHERE ID_EMPLEADO = P_ID_EMPLEADO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO EXISTE.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM USUARIOS U
          JOIN ROLES R ON R.ID_ROL = U.ID_ROL
          JOIN ROL_PERMISO RP ON RP.ROL_NOMBRE = R.NOMBRE_ROL
          JOIN PERMISOS PE ON PE.ID_PERMISO = RP.ID_PERMISO
         WHERE U.ID_EMPLEADO = P_ID_EMPLEADO AND U.ESTADO = 'ACTIVO'
           AND PE.NOMBRE_PERMISO = 'CREDITO_COBRAR'
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO TIENE PERMISO CREDITO_COBRAR PARA REGISTRAR ABONOS.';
    END IF;

    -- 4. Replay de la clave: si ya existe, el pago original (la comparacion va abajo,
    --    donde tambien cae el duplicado de una insercion concurrente)
    SELECT COUNT(*) INTO v_clave_existe FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = P_CLAVE_IDEMPOTENCIA;
    IF v_clave_existe > 0 THEN
        SET v_replay = 1;
    END IF;

    IF v_replay = 0 THEN
        IF v_fin_estado <> 'ACTIVO' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CONTRATO NO ESTA ACTIVO.';
        END IF;
        -- 5. Turno de caja abierto (validado en la base)
        SELECT ESTADO INTO v_turno_estado FROM TURNO_CAJA WHERE ID_TURNO = P_ID_TURNO;
        IF v_turno_estado IS NULL OR v_turno_estado <> 'ABIERTO' THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: NO HAY UN TURNO DE CAJA ABIERTO PARA COBRAR EL ABONO.';
        END IF;
        IF NOT EXISTS (SELECT 1 FROM METODOS_PAGO WHERE ID_METODO_PAGO = P_ID_METODO_PAGO) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL METODO DE PAGO NO EXISTE.';
        END IF;

        -- 6. Plan de cobro: foto del saldo de hoy (antes de escribir nada)
        DROP TEMPORARY TABLE IF EXISTS TMP_ABONO_PLAN;
        CREATE TEMPORARY TABLE TMP_ABONO_PLAN (
            SEQ INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
            ID_CUOTA INT NOT NULL,
            NUMERO INT NOT NULL,
            PENDIENTE_MORA DECIMAL(12, 2) NOT NULL,
            PENDIENTE_INTERES DECIMAL(12, 2) NOT NULL,
            PENDIENTE_CAPITAL DECIMAL(12, 2) NOT NULL,
            MORA_TOTAL DECIMAL(12, 2) NOT NULL,
            MORA_GENERADA DECIMAL(12, 2) NOT NULL,
            PENDIENTE_TOTAL DECIMAL(12, 2) NOT NULL
        );
        INSERT INTO TMP_ABONO_PLAN (ID_CUOTA, NUMERO, PENDIENTE_MORA, PENDIENTE_INTERES,
                                    PENDIENTE_CAPITAL, MORA_TOTAL, MORA_GENERADA, PENDIENTE_TOTAL)
        SELECT ID_CUOTA, NUMERO, PENDIENTE_MORA, PENDIENTE_INTERES,
               PENDIENTE_CAPITAL, MORA_TOTAL, MORA_GENERADA, PENDIENTE_TOTAL
          FROM VW_CUOTA_SALDO
         WHERE ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO AND PENDIENTE_TOTAL > 0
         ORDER BY NUMERO;
        SELECT IFNULL(SUM(PENDIENTE_TOTAL), 0) INTO v_due FROM TMP_ABONO_PLAN;
        IF P_MONTO > v_due THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL ABONO SUPERA LO QUE DEBE EL CONTRATO.';
        END IF;

        -- 7. Escritura: pago ACTIVO ligado al turno. (T4f) Si otra conexion inserto la
        --    misma clave justo antes, el INSERT da 1062: queda marcado como replay abajo.
        BEGIN
            DECLARE CONTINUE HANDLER FOR 1062 SET v_dup = 1;
            INSERT INTO PAGOS (ID_VENTA, ID_METODO_PAGO, MONTO, ID_EMPLEADO, MONTO_RECIBIDO,
                               CLAVE_IDEMPOTENCIA, ID_TURNO)
            VALUES (v_venta, P_ID_METODO_PAGO, P_MONTO, P_ID_EMPLEADO, P_MONTO,
                    P_CLAVE_IDEMPOTENCIA, P_ID_TURNO);
            SET v_pago = LAST_INSERT_ID();
        END;

        IF v_dup = 0 THEN
        SET v_rem = P_MONTO;
        SELECT COUNT(*) INTO v_n FROM TMP_ABONO_PLAN;
        WHILE v_i <= v_n AND v_rem > 0 DO
            SELECT ID_CUOTA, PENDIENTE_MORA, PENDIENTE_INTERES, PENDIENTE_CAPITAL, MORA_TOTAL, MORA_GENERADA
              INTO v_cuota, v_pm, v_pi, v_pc, v_mt, v_mg
              FROM TMP_ABONO_PLAN WHERE SEQ = v_i;
            SET v_a_m = LEAST(v_rem, v_pm);
            SET v_rem = v_rem - v_a_m;
            SET v_a_i = LEAST(v_rem, v_pi);
            SET v_rem = v_rem - v_a_i;
            SET v_a_c = LEAST(v_rem, v_pc);
            SET v_rem = v_rem - v_a_c;
            IF v_a_m + v_a_i + v_a_c > 0 THEN
                INSERT INTO APLICACIONES_PAGO
                    (ID_PAGO, ID_CUOTA, CAPITAL_APLICADO, INTERES_APLICADO, MORA_APLICADA, MORA_GENERADA)
                VALUES (v_pago, v_cuota, v_a_c, v_a_i, v_a_m, IF(v_mg = 0, v_mt, 0));
            END IF;
            SET v_i = v_i + 1;
        END WHILE;
        IF v_rem > 0 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL ABONO SUPERA LO QUE DEBE EL CONTRATO.';
        END IF;

        CALL 45_SP_RECALCULAR_CUOTAS(P_ID_FINANCIAMIENTO);

        -- 8. Liquidacion: todas las cuotas PAGADA -> contrato LIQUIDADO, venta REALIZADA y bono
        IF NOT EXISTS (SELECT 1 FROM CUOTAS
                        WHERE ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO AND ESTADO <> 'PAGADA') THEN
            UPDATE FINANCIAMIENTOS SET ESTADO = 'LIQUIDADO' WHERE ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO;
            IF v_venta_estado = 'EN_PROCESO' THEN
                SELECT TOTAL, ID_EMPLEADO INTO v_subtotal, v_emp_venta
                  FROM VENTAS WHERE ID_VENTA = v_venta;
                UPDATE VENTAS SET ESTADO = 'REALIZADA' WHERE ID_VENTA = v_venta;
                -- (T4f) Un solo bono por venta: si ya existe (pendiente o pagado), no se crea otro.
                IF NOT EXISTS (SELECT 1 FROM BONOS_EMPLEADOS
                                WHERE DESCRIPCION = CONCAT('Comisión por venta #', v_venta)) THEN
                    INSERT INTO BONOS_EMPLEADOS (ID_EMPLEADO, FECHA, TIPO_BONO, MONTO, DESCRIPCION, ESTADO)
                    VALUES (v_emp_venta, CURRENT_DATE(), 'BONIFICACION',
                            ROUND(v_subtotal * 0.01, 2),
                            CONCAT('Comisión por venta #', v_venta),
                            'PENDIENTE');
                END IF;
            END IF;
            SET v_liquidado = 1;
        END IF;
        END IF;
    END IF;

    -- (T4f) Replay: la clave ya existia, o la acaba de insertar otra conexion (1062).
    -- Mismos datos -> el pago original; otros -> error; ANULADO -> error.
    IF v_replay = 1 OR v_dup = 1 THEN
        SET v_replay = 1;
        SELECT ID_PAGO, ID_VENTA, ID_METODO_PAGO, MONTO, ID_EMPLEADO, ID_TURNO, ESTADO,
               SALDO_RESTANTE, CONTRATO_ESTADO_COBRO
          INTO v_pago, v_pago_venta, v_pago_metodo, v_pago_monto, v_pago_empleado, v_pago_turno, v_pago_estado,
               v_pago_saldo, v_pago_contrato
          FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = P_CLAVE_IDEMPOTENCIA LIMIT 1 FOR UPDATE;
        IF v_pago_venta <> v_venta
           OR NOT (v_pago_metodo <=> P_ID_METODO_PAGO)
           OR NOT (v_pago_monto <=> P_MONTO)
           OR NOT (v_pago_empleado <=> P_ID_EMPLEADO)
           OR NOT (v_pago_turno <=> P_ID_TURNO) THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: LA CLAVE DE IDEMPOTENCIA YA SE USO CON OTROS DATOS DE PAGO.';
        END IF;
        IF v_pago_estado = 'ANULADO' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESE PAGO YA FUE ANULADO.';
        END IF;
    END IF;

    -- (receipt) El saldo y el estado del contrato son los del momento del cobro:
    -- se guardan en el pago; un replay devuelve esa foto, no el saldo de hoy.
    IF v_replay = 1 THEN
        SET v_saldo = v_pago_saldo;
        SET v_estado_contrato = v_pago_contrato;
    ELSE
        SELECT IFNULL(SUM(PENDIENTE_TOTAL), 0) INTO v_saldo
          FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO;
        SELECT ESTADO INTO v_estado_contrato FROM FINANCIAMIENTOS
         WHERE ID_FINANCIAMIENTO = P_ID_FINANCIAMIENTO;
        UPDATE PAGOS SET SALDO_RESTANTE = v_saldo, CONTRATO_ESTADO_COBRO = v_estado_contrato
         WHERE ID_PAGO = v_pago;
    END IF;
    SET v_liquidado = (v_estado_contrato = 'LIQUIDADO');

    IF v_propia = 1 THEN
        COMMIT;
    END IF;

    SELECT CONCAT('EXITO: ABONO #', v_pago, ' REGISTRADO. SALDO RESTANTE: ', v_saldo,
                  IF(v_liquidado = 1, '. CONTRATO LIQUIDADO.', '.')) AS MENSAJE,
           v_pago AS ID_PAGO,
           P_ID_FINANCIAMIENTO AS ID_FINANCIAMIENTO,
           v_venta AS ID_VENTA,
           (SELECT MONTO FROM PAGOS WHERE ID_PAGO = v_pago) AS MONTO,
           v_saldo AS SALDO_RESTANTE,
           v_estado_contrato AS ESTADO_CONTRATO;

    SELECT C.NUMERO, A.MORA_APLICADA, A.INTERES_APLICADO, A.CAPITAL_APLICADO
      FROM APLICACIONES_PAGO A
      JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA
     WHERE A.ID_PAGO = v_pago
     ORDER BY C.NUMERO;
END //
DROP PROCEDURE IF EXISTS 45_SP_REVERSAR_ABONO //
CREATE PROCEDURE 45_SP_REVERSAR_ABONO(
    IN P_ID_PAGO INT,
    IN P_MOTIVO VARCHAR(255),
    IN P_ID_EMPLEADO INT
)
proc_label: BEGIN
    DECLARE v_propia TINYINT DEFAULT 0;
    DECLARE v_existe INT DEFAULT 0;
    DECLARE v_fin INT;
    DECLARE v_fin_estado VARCHAR(20);
    DECLARE v_venta INT;
    DECLARE v_venta_estado VARCHAR(20);
    DECLARE v_emp_venta INT;
    DECLARE v_pago_estado VARCHAR(10);
    DECLARE v_turno INT;
    DECLARE v_turno_estado VARCHAR(10);
    DECLARE v_monto DECIMAL(10, 2);
    DECLARE v_saldo DECIMAL(12, 2) DEFAULT 0;
    DECLARE v_sesion_usr INT DEFAULT NULL;
    DECLARE v_sesion_emp INT DEFAULT NULL;
    DECLARE v_reabre TINYINT DEFAULT 0;
    DECLARE v_bono_pagado INT DEFAULT 0;
    DECLARE v_lock_cuota INT;
    DECLARE v_fin_cursor INT DEFAULT 0;
    DECLARE cur_lock CURSOR FOR SELECT C.ID_CUOTA FROM CUOTAS C WHERE C.ID_FINANCIAMIENTO = v_fin ORDER BY C.NUMERO FOR UPDATE;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_fin_cursor = 1;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;

    -- 1. Motivo obligatorio (antes de bloquear nada)
    IF P_MOTIVO IS NULL OR TRIM(P_MOTIVO) = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL REVERSO NECESITA UN MOTIVO.';
    END IF;

    -- 1b. (T4f) Con sesion iniciada, el empleado que reversa es el de la sesion
    --     (FN_USUARIO_SESION, modulo 66). Sin sesion (llamada directa) no cambia.
    SET v_sesion_usr = FN_USUARIO_SESION();
    IF v_sesion_usr IS NOT NULL THEN
        SELECT ID_EMPLEADO INTO v_sesion_emp FROM USUARIOS WHERE ID_USUARIO = v_sesion_usr;
        IF NOT (v_sesion_emp <=> P_ID_EMPLEADO) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO COINCIDE CON LA SESION.';
        END IF;
    END IF;

    -- 2. Bloqueos en el mismo orden que el abono: contrato -> venta -> cuotas
    -- -> pago. El contrato se resuelve con una lectura sin bloqueo y recien
    -- despues se bloquea; bloquear el pago primero invertiria el orden del
    -- abono y abriria un deadlock entre una caja que cobra y otra que reversa.
    SELECT COUNT(*) INTO v_existe FROM PAGOS WHERE ID_PAGO = P_ID_PAGO;
    IF v_existe = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PAGO NO EXISTE.';
    END IF;
    SELECT F.ID_FINANCIAMIENTO
      INTO v_fin
      FROM PAGOS P
      JOIN FINANCIAMIENTOS F ON F.ID_VENTA = P.ID_VENTA
     WHERE P.ID_PAGO = P_ID_PAGO;
    IF v_fin IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PAGO NO ES UN ABONO DE CREDITO.';
    END IF;
    SELECT ESTADO, ID_VENTA INTO v_fin_estado, v_venta
      FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = v_fin FOR UPDATE;
    SELECT ESTADO INTO v_venta_estado FROM VENTAS WHERE ID_VENTA = v_venta FOR UPDATE;
    SET v_fin_cursor = 0;
    OPEN cur_lock;
    lock_loop: REPEAT
        FETCH cur_lock INTO v_lock_cuota;
    UNTIL v_fin_cursor = 1 END REPEAT;
    CLOSE cur_lock;

    SELECT ESTADO, ID_TURNO, MONTO INTO v_pago_estado, v_turno, v_monto
      FROM PAGOS WHERE ID_PAGO = P_ID_PAGO FOR UPDATE;

    -- 3. Es un abono (tiene aplicaciones), sigue ACTIVO y el empleado tiene el permiso
    IF NOT EXISTS (SELECT 1 FROM APLICACIONES_PAGO WHERE ID_PAGO = P_ID_PAGO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PAGO NO ES UN ABONO DE CREDITO.';
    END IF;
    IF v_pago_estado <> 'ACTIVO' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL ABONO YA ESTA ANULADO.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM USUARIOS U
          JOIN ROLES R ON R.ID_ROL = U.ID_ROL
          JOIN ROL_PERMISO RP ON RP.ROL_NOMBRE = R.NOMBRE_ROL
          JOIN PERMISOS PE ON PE.ID_PERMISO = RP.ID_PERMISO
         WHERE U.ID_EMPLEADO = P_ID_EMPLEADO AND U.ESTADO = 'ACTIVO'
           AND PE.NOMBRE_PERMISO = 'CREDITO_REVERSAR'
    ) THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: NO TIENE PERMISO CREDITO_REVERSAR PARA ANULAR ABONOS.';
    END IF;

    -- 4. Solo mientras siga ABIERTO el turno en que se cobro
    SELECT ESTADO INTO v_turno_estado FROM TURNO_CAJA WHERE ID_TURNO = v_turno;
    IF v_turno_estado IS NULL OR v_turno_estado <> 'ABIERTO' THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: EL TURNO DE CAJA DEL ABONO YA ESTA CERRADO; NO SE PUEDE REVERSAR.';
    END IF;

    -- 5. Escritura: marca ANULADO con su rastro y recalcula las cuotas
    UPDATE PAGOS
       SET ESTADO = 'ANULADO',
           FECHA_ANULACION = NOW(),
           ID_EMPLEADO_ANULA = P_ID_EMPLEADO,
           MOTIVO_ANULACION = TRIM(P_MOTIVO)
     WHERE ID_PAGO = P_ID_PAGO;

    CALL 45_SP_RECALCULAR_CUOTAS(v_fin);

    -- Saldo despues del reverso: lo que aun se debe (mora e interes incluidos).
    SELECT IFNULL(SUM(PENDIENTE_TOTAL), 0) INTO v_saldo
      FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = v_fin;

    -- (T4f, L22) Reabrir solo si queda deuda: saldo > 0 o alguna cuota sin PAGADA.
    -- Mora o interes de cuotas que siguen PAGADA no reabren nada (un reverso tardio no
    -- recrea esa deuda).
    IF v_saldo > 0 OR EXISTS (SELECT 1 FROM CUOTAS WHERE ID_FINANCIAMIENTO = v_fin AND ESTADO <> 'PAGADA') THEN
        SET v_reabre = 1;
        IF v_fin_estado = 'LIQUIDADO' THEN
            UPDATE FINANCIAMIENTOS SET ESTADO = 'ACTIVO' WHERE ID_FINANCIAMIENTO = v_fin;
        END IF;
        IF v_venta_estado = 'REALIZADA' THEN
            SELECT ID_EMPLEADO INTO v_emp_venta FROM VENTAS WHERE ID_VENTA = v_venta;
            -- (T4f) Un bono ya PAGADO no se toca: se avisa en el mensaje.
            SELECT COUNT(*) INTO v_bono_pagado FROM BONOS_EMPLEADOS
             WHERE DESCRIPCION = CONCAT('Comisión por venta #', v_venta) AND ESTADO = 'PAGADO';
            UPDATE VENTAS SET ESTADO = 'EN_PROCESO' WHERE ID_VENTA = v_venta;
            DELETE FROM BONOS_EMPLEADOS
             WHERE ID_EMPLEADO = v_emp_venta
               AND DESCRIPCION = CONCAT('Comisión por venta #', v_venta)
               AND ESTADO = 'PENDIENTE';
        END IF;
    END IF;

    IF v_propia = 1 THEN
        COMMIT;
    END IF;

    SELECT CONCAT('EXITO: ABONO #', P_ID_PAGO, ' ANULADO (', v_monto,
                  '). SALDO ACTUAL DEL CONTRATO: ', v_saldo,
                  IF(v_reabre = 1 AND v_bono_pagado > 0, ' AVISO: EL BONO DE LA VENTA YA FUE PAGADO.', '')) AS MENSAJE,
           P_ID_PAGO AS ID_PAGO,
           v_fin AS ID_FINANCIAMIENTO,
           v_monto AS MONTO_ANULADO,
           v_saldo AS SALDO_ACTUAL;
END //

DELIMITER ;

-- ---- Mapeo rutina -> permiso (db/check-app-sps.sh lo verifica) ----
-- EXIGIR queda en 0 (modo auditoria), igual que el resto de los SP de credito.
-- La puerta de permiso real es el chequeo en la base con P_ID_EMPLEADO.
INSERT INTO PERMISO_POR_RUTINA (RUTINA, PERMISO, EXIGIR)
VALUES ('45_SP_REGISTRAR_ABONO', 'CREDITO_COBRAR', 0),
       ('45_SP_COTIZAR_CANCELACION', 'CREDITO_COBRAR', 0),
       ('45_SP_RECALCULAR_CUOTAS', 'CREDITO_COBRAR', 0),
       ('45_SP_REVERSAR_ABONO', 'CREDITO_REVERSAR', 0)
ON DUPLICATE KEY UPDATE PERMISO = VALUES(PERMISO);
