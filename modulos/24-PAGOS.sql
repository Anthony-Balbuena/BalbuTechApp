/*
TABLA PAGOS
Guarda cada pago que se recibe por una venta: cuanto, cuando y con que
metodo de pago. Puede haber varios pagos por venta (parciales o completos).
CAMBIO P8 (06/10/2026): se agrego ID_EMPLEADO (+ su FK) para dejar
constancia de QUIEN COBRO el pago, igual que ya hace PAGOS_COMPRA.
Antes el empleado solo servia para el mensaje del SP.
CAMBIO P9 (07/10/2026): se agrego MONTO_RECIBIDO (lo que el cliente
entrego, nullable) para poder registrar el VUELTO. MONTO no cambia de
significado: sigue siendo lo que se aplica a la venta, por eso saldos,
cierre automatico, cancelaciones y devoluciones no se tocaron. El CHECK
evita recibir menos de lo cobrado (el NULL pasa: significa 'no aplica').
*/
CREATE TABLE PAGOS (
    ID_PAGO INT NOT NULL AUTO_INCREMENT,
    ID_VENTA INT NOT NULL,
    ID_METODO_PAGO INT NOT NULL,
    ID_EMPLEADO INT NOT NULL,
    MONTO DECIMAL(10, 2) NOT NULL CHECK (MONTO > 0),
    MONTO_RECIBIDO DECIMAL(10, 2) NULL CHECK (MONTO_RECIBIDO >= MONTO),
    CLAVE_IDEMPOTENCIA CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
    FECHA TIMESTAMP DEFAULT CURRENT_TIMESTAMP NOT NULL,
    -- (20/12/2026, T4a) Un pago se anula, no se borra: ESTADO ANULADO con quien,
    -- cuando y por que. ID_TURNO = turno de caja en que se cobro (abonos, S12).
    ESTADO ENUM('ACTIVO', 'ANULADO') NOT NULL DEFAULT 'ACTIVO',
    ID_TURNO INT NULL,
    FECHA_ANULACION DATETIME NULL,
    ID_EMPLEADO_ANULA INT NULL,
    MOTIVO_ANULACION VARCHAR(255) NULL,
    -- (T4a, receipt) Foto del abono al cobrarlo: saldo que quedaba y estado del
    -- contrato. Un replay devuelve esta foto, no el saldo de hoy. NULL = no es abono.
    SALDO_RESTANTE DECIMAL(12, 2) NULL,
    CONTRATO_ESTADO_COBRO VARCHAR(20) NULL,
    PRIMARY KEY (ID_PAGO),
    CONSTRAINT FK_PAGO_VENTA FOREIGN KEY (ID_VENTA) REFERENCES VENTAS (ID_VENTA) ON DELETE CASCADE,
    CONSTRAINT FK_PAGO_METODO FOREIGN KEY (ID_METODO_PAGO) REFERENCES METODOS_PAGO (ID_METODO_PAGO),
    CONSTRAINT FK_PAGO_EMPLEADO FOREIGN KEY (ID_EMPLEADO) REFERENCES EMPLEADOS (ID_EMPLEADO),
    CONSTRAINT FK_PAGO_ANULA_EMPLEADO FOREIGN KEY (ID_EMPLEADO_ANULA) REFERENCES EMPLEADOS (ID_EMPLEADO),
    CONSTRAINT CK_PAGO_ANULACION CHECK ((ESTADO = 'ACTIVO' AND FECHA_ANULACION IS NULL AND ID_EMPLEADO_ANULA IS NULL)
        OR (ESTADO = 'ANULADO' AND FECHA_ANULACION IS NOT NULL AND ID_EMPLEADO_ANULA IS NOT NULL)),
    CONSTRAINT UQ_PAGOS_IDEMPOTENCIA UNIQUE (CLAVE_IDEMPOTENCIA),
    -- Busca y ordena los pagos por fecha, util para los reportes de caja y el cierre del
    -- dia.
    INDEX IX_PAGOS_FECHA (FECHA)
) ENGINE = InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Backfill de una clave única para cada pago histórico antes de exigirla.
-- En una tabla recién creada no hay NULLs y la restricción ya existe arriba.
ALTER TABLE PAGOS ADD COLUMN IF NOT EXISTS CLAVE_IDEMPOTENCIA CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NULL;
UPDATE PAGOS
   SET CLAVE_IDEMPOTENCIA = CONCAT('LEGACY-', LPAD(ID_PAGO, 29, '0'))
 WHERE CLAVE_IDEMPOTENCIA IS NULL;
ALTER TABLE PAGOS MODIFY COLUMN CLAVE_IDEMPOTENCIA CHAR(36) CHARACTER SET ascii COLLATE ascii_bin NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS UQ_PAGOS_IDEMPOTENCIA ON PAGOS (CLAVE_IDEMPOTENCIA);


-----------------------------------------------------------------------------------------------------------------------------
-----------------------------------------[Store procedure}-------------------------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------------   

DELIMITER //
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
    DECLARE V_TURNOS_ABIERTOS INT DEFAULT 0;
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

    -- (26/12/2026, S2/R4-002) Lectura actual antes de bloquear el turno:
    -- no abrir una foto anterior al cierre mientras se comprueba el replay.
    SELECT COUNT(*) INTO V_CLAVE_EXISTE
      FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = P_CLAVE_IDEMPOTENCIA FOR UPDATE;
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

    -- (25/12/2026, S42) Un cobro nuevo requiere un turno abierto. Va despues
    -- de la clave: un reintento de un pago ya registrado devuelve el original
    -- aunque el turno se haya cerrado entre medio.
    -- (26/12/2026, S2/R4-002) El cierre espera hasta insertar el pago.
    SELECT COUNT(*) INTO V_TURNOS_ABIERTOS
      FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO' FOR UPDATE;
    IF V_TURNOS_ABIERTOS = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO HAY UN TURNO DE CAJA ABIERTO. ABRA LA CAJA ANTES DE COBRAR.';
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
DELIMITER ;

DELIMITER //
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
DELIMITER ;


-----------------------------------------------------------------------------------------------------------------------
-----------------------------------------[TRIGERR}---------------------------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------

DELIMITER //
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
DELIMITER ;

DELIMITER //
DROP TRIGGER IF EXISTS TR_VALIDAR_BORRADO_PAGO ;
/*
TR_VALIDAR_BORRADO_PAGO
Un pago de una venta CANCELADA o DEVUELTA no se borra, ni con DELETE directo:
ahi la plata ya quedo resuelta y el cobro dejaria de cuadrar. Es la misma
regla que aplica SP_ANULAR_PAGO (que ademas quita el bono del 1%) ahora
hecha valer tambien cuando el borrado no pasa por el SP.
*/
CREATE TRIGGER TR_VALIDAR_BORRADO_PAGO
BEFORE DELETE ON PAGOS
FOR EACH ROW
BEGIN
    DECLARE V_ESTADO VARCHAR(20);

    SELECT ESTADO INTO V_ESTADO FROM VENTAS WHERE ID_VENTA = OLD.ID_VENTA;

    IF V_ESTADO IS NULL OR V_ESTADO NOT IN ('EN_PROCESO', 'REALIZADA') THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: LA VENTA NO ADMITE CAMBIOS DE PAGO (ESTA CANCELADA O DEVUELTA).';
    END IF;
END //
DELIMITER ;


DELIMITER //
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
DELIMITER ;

DELIMITER //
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
DELIMITER ;

DELIMITER //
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
DELIMITER ;

DELIMITER //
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
DELIMITER ;


-----------------------------------------------------------------------------------------------------------------------------
----------------------------------------------------[VIEW}-------------------------------------------------------------------
----------------------------------------------------------------------------------------------------------------------------- 
/*
VISTA_RESUMEN_PAGOS
Muestra los pagos con el nombre de su metodo de pago, monto y fecha.
Sirve como resumen de cobros para revisar en pantalla o en reportes.
Ahora trae tambien al empleado que cobro (P8).
Ahora trae tambien el monto recibido y el VUELTO (P9).
(T4a, 20/12/2026) ESTADO (ACTIVO o ANULADO) va al final: un pago anulado se ve como tal.
*/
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


-----------------------------------------------------------------------------------------------------------------------
-----------------------------------------[FUNTION}---------------------------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------------
-----------------------------------------[REPORTES_VENTAS: movido del 37}----------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------------
/*
MOVIDO del archivo 37-REPORTES_VENTAS.sql el 12/10/2026: los reportes leen
PAGOS (cobros por metodo, saldos), asi que viven en este flujo y no en un
archivo suelto. Nombres de SP/vista intactos: la app no se toca.
CAMBIO 12/10/2026: SALDO y MONTO_REALIZADO van a BRUTO
(SUBTOTAL + ITBIS - ITBIS devuelto), porque desde el 11/10 se cobra el bruto
y con TOTAL el saldo quedaba negativo en ventas pagadas.
*/


DELIMITER //
DROP PROCEDURE IF EXISTS SP_REPORTE_VENTAS ;
/*
SP_REPORTE_VENTAS
Listado de ventas por rango de fechas (ambos dias incluidos, a nivel de
dia completo). Devuelve las mismas columnas que VW_REPORTE_VENTAS pero
filtrado por el rango y ordenado del mas reciente al mas viejo. Corta con
error si el rango viene invertido.
*/
CREATE PROCEDURE SP_REPORTE_VENTAS(
    IN P_FECHA_INICIO DATE,
    IN P_FECHA_FIN    DATE
)
proc_label: BEGIN
    -- 1. El rango tiene sentido
    IF P_FECHA_INICIO > P_FECHA_FIN THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: LA FECHA INICIAL NO PUEDE SER MAYOR A LA FINAL.';
    END IF;

    -- 2. Listado (la fecha final entra completa: se suma 1 dia al tope)
    SELECT *
      FROM VW_REPORTE_VENTAS
     WHERE FECHA >= P_FECHA_INICIO
       AND FECHA <  P_FECHA_FIN + INTERVAL 1 DAY
     ORDER BY FECHA DESC, ID_VENTA DESC;
END //
DELIMITER ;

DELIMITER //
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
DELIMITER ;

DELIMITER //
DROP PROCEDURE IF EXISTS SP_RESUMEN_VENTAS_DIA //
-- 2026-12-25 S41: la inicial se registra antes de crear FINANCIAMIENTOS;
-- 45_SP_REGISTRAR_ABONO crea APLICACIONES_PAGO para cada abono. ID_TURNO
-- no distingue origen: tambien puede estar presente en pagos de contado.
CREATE PROCEDURE SP_RESUMEN_VENTAS_DIA(IN P_FECHA DATE)
BEGIN
    IF P_FECHA IS NULL THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ERROR: INGRESE LA FECHA DEL CIERRE.';
    END IF;

    SELECT COALESCE(SUM(P.MONTO), 0) AS DINERO_TOTAL,
           COALESCE(SUM(CASE WHEN F.ID_FINANCIAMIENTO IS NULL THEN P.MONTO ELSE 0 END), 0) AS CONTADO,
           COALESCE(SUM(CASE WHEN F.ID_FINANCIAMIENTO IS NOT NULL AND NOT EXISTS
               (SELECT 1 FROM APLICACIONES_PAGO A WHERE A.ID_PAGO = P.ID_PAGO)
               THEN P.MONTO ELSE 0 END), 0) AS INICIALES_FIADAS,
           COALESCE(SUM(CASE WHEN F.ID_FINANCIAMIENTO IS NOT NULL AND EXISTS
               (SELECT 1 FROM APLICACIONES_PAGO A WHERE A.ID_PAGO = P.ID_PAGO)
               THEN P.MONTO ELSE 0 END), 0) AS CUOTAS
      FROM PAGOS P
      LEFT JOIN FINANCIAMIENTOS F ON F.ID_VENTA = P.ID_VENTA
     WHERE P.FECHA >= P_FECHA AND P.FECHA < P_FECHA + INTERVAL 1 DAY
       AND P.ESTADO = 'ACTIVO';

    SELECT MP.NOMBRE AS METODO, COUNT(*) AS OPERACIONES,
           IFNULL(SUM(P.MONTO), 0) AS COBRADO
      FROM PAGOS P JOIN METODOS_PAGO MP ON MP.ID_METODO_PAGO = P.ID_METODO_PAGO
     WHERE P.FECHA >= P_FECHA AND P.FECHA < P_FECHA + INTERVAL 1 DAY
       AND P.ESTADO = 'ACTIVO'
     GROUP BY MP.ID_METODO_PAGO, MP.NOMBRE
     ORDER BY COBRADO DESC;

    SELECT 'CONTADO' AS TIPO, COUNT(*) AS CANTIDAD,
           COALESCE(SUM(V.BRUTO_NETO), 0) AS MONTO, NULL AS POR_COBRAR
      FROM VW_VENTA_NETA V
     WHERE V.FECHA >= P_FECHA AND V.FECHA < P_FECHA + INTERVAL 1 DAY
       AND V.ESTADO <> 'CANCELADA'
       AND NOT EXISTS (SELECT 1 FROM FINANCIAMIENTOS F WHERE F.ID_VENTA = V.ID_VENTA)
    UNION ALL
    SELECT 'FIADA', COUNT(*), COALESCE(SUM(V.BRUTO_NETO), 0),
           COALESCE(SUM((SELECT COALESCE(SUM(S.PENDIENTE_TOTAL), 0)
                           FROM VW_CUOTA_SALDO S
                          WHERE S.ID_FINANCIAMIENTO = F.ID_FINANCIAMIENTO)), 0)
      FROM VW_VENTA_NETA V JOIN FINANCIAMIENTOS F ON F.ID_VENTA = V.ID_VENTA
     WHERE V.FECHA >= P_FECHA AND V.FECHA < P_FECHA + INTERVAL 1 DAY
       AND V.ESTADO <> 'CANCELADA';
END //
DELIMITER ;

/*
SP_REPORTE_PERIODO (14/10/2026)
Reporte de ventas REALIZADAS en un rango de fechas (inclusive).
Devuelve una fila: transacciones, subtotal (base), ITBIS real y BRUTO.
BRUTO neto de devoluciones (VW_VENTA_NETA). Sin ganancia (ver la seccion
GANANCIAS del 39).
*/
DELIMITER //
DROP PROCEDURE IF EXISTS SP_REPORTE_PERIODO //
CREATE PROCEDURE SP_REPORTE_PERIODO(
    IN P_DESDE DATE,
    IN P_HASTA DATE
)
proc_label: BEGIN
    IF P_DESDE IS NULL OR P_HASTA IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: DEBE INDICAR DESDE Y HASTA.';
        LEAVE proc_label;
    END IF;

    IF P_DESDE > P_HASTA THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: DESDE NO PUEDE SER MAYOR QUE HASTA.';
        LEAVE proc_label;
    END IF;

    SELECT
        COUNT(*) AS TRANSACCIONES,
        ROUND(IFNULL(SUM(SUBTOTAL_NETO), 0), 2) AS SUBTOTAL,
        ROUND(IFNULL(SUM(ITBIS_NETO), 0), 2) AS ITBIS,
        ROUND(IFNULL(SUM(BRUTO_NETO), 0), 2) AS BRUTO
      FROM VW_VENTA_NETA
     WHERE ESTADO = 'REALIZADA'
       AND DATE(FECHA) BETWEEN P_DESDE AND P_HASTA;
END //
DELIMITER ;


-- ================================================================
-- TURNO_CAJA (ex modulo 41)
-- ================================================================

/*
SECCION TURNO_CAJA (ex modulo 41)
Apertura y cierre de caja por empleado: la tabla TURNO_CAJA y sus tres SP (abrir, estado y cerrar con cuadre). Un turno va desde que un empleado abre la caja hasta que la cierra; el saldo ESPERADO lo calcula solo sobre PAGOS, la tabla de este archivo, y el REAL lo cuenta el empleado. La DIFERENCIA (real - esperado) es el cuadre: 0 = cuadra. No aporta triggers ni FOLLOWS: solo lee EMPLEADOS (8), anterior a este archivo.
*/
/*
ARCHIVO 41 - TURNO_CAJA (apertura y cierre por caja y empleado)
Un turno = desde que un empleado abre la caja hasta que la cierra.
Guarda quién abrió y quién cerró, el monto de apertura y el cuadre:
el saldo ESPERADO lo calcula solo (apertura + lo cobrado en PAGOS
dentro de la ventana del turno) y el saldo REAL lo cuenta el empleado.
La DIFERENCIA (real - esperado) es el cuadre: 0 = cuadra.
La tabla TURNO_CAJA es la única que se crea; no se tocan ventas ni pagos
(los pagos se anotan al turno por su fecha/hora).
*/
CREATE TABLE IF NOT EXISTS TURNO_CAJA (
    ID_TURNO INT NOT NULL AUTO_INCREMENT,
    CAJA VARCHAR(20) NOT NULL,
    ID_EMPLEADO_APERTURA INT NOT NULL,
    MONTO_INICIAL DECIMAL(10, 2) NOT NULL DEFAULT 0.00 CHECK (MONTO_INICIAL >= 0),
    FECHA_APERTURA DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    ID_EMPLEADO_CIERRE INT NULL,
    FECHA_CIERRE DATETIME NULL,
    SALDO_ESPERADO DECIMAL(10, 2) NULL,
    SALDO_REAL DECIMAL(10, 2) NULL,
    DIFERENCIA DECIMAL(10, 2) NULL,
    ESTADO VARCHAR(10) NOT NULL DEFAULT 'ABIERTO' CHECK (ESTADO IN ('ABIERTO', 'CERRADO')),
    PRIMARY KEY (ID_TURNO),
    CONSTRAINT FK_TURNO_APERTURA FOREIGN KEY (ID_EMPLEADO_APERTURA) REFERENCES EMPLEADOS (ID_EMPLEADO),
    CONSTRAINT FK_TURNO_CIERRE FOREIGN KEY (ID_EMPLEADO_CIERRE) REFERENCES EMPLEADOS (ID_EMPLEADO)
) ENGINE = InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- (20/12/2026, T4a) El pago cobrado en un turno de caja: el abono y su reverso
-- miran el estado de ese turno. Va aca porque TURNO_CAJA se crea despues de PAGOS.
ALTER TABLE PAGOS ADD CONSTRAINT FK_PAGO_TURNO FOREIGN KEY (ID_TURNO) REFERENCES TURNO_CAJA (ID_TURNO);

DELIMITER //
DROP PROCEDURE IF EXISTS SP_ABRIR_TURNO ;
/*
SP_ABRIR_TURNO
Abre un turno en una caja con su empleado y monto inicial.
Frena si ya hay un turno ABIERTO en esa caja (una caja = un turno a la vez).
Devuelve EXITO con el ID del turno.
*/
CREATE PROCEDURE SP_ABRIR_TURNO(
    IN P_CAJA VARCHAR(20),
    IN P_ID_EMPLEADO INT,
    IN P_MONTO_INICIAL DECIMAL(10, 2)
)
proc_label: BEGIN
    -- 1. Datos minimos
    IF P_CAJA IS NULL OR TRIM(P_CAJA) = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: INGRESE EL NOMBRE DE LA CAJA.';
    END IF;
    IF P_MONTO_INICIAL IS NULL OR P_MONTO_INICIAL < 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL MONTO INICIAL NO PUEDE SER NEGATIVO.';
    END IF;

    -- 2. Una caja a la vez: no puede haber dos turnos ABIERTOS en la misma caja
    IF EXISTS (
        SELECT 1 FROM TURNO_CAJA
        WHERE CAJA = P_CAJA AND ESTADO = 'ABIERTO'
    ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: YA HAY UN TURNO ABIERTO EN ESTA CAJA. CIERRELO ANTES DE ABRIR OTRO.';
    END IF;

    -- 3. Abrimos el turno
    INSERT INTO TURNO_CAJA (CAJA, ID_EMPLEADO_APERTURA, MONTO_INICIAL)
    VALUES (P_CAJA, P_ID_EMPLEADO, P_MONTO_INICIAL);

    SELECT CONCAT('EXITO: TURNO #', LAST_INSERT_ID(), ' ABIERTO EN ', P_CAJA, '.') AS MENSAJE;
END //
DELIMITER ;

DELIMITER //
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
DELIMITER ;

DELIMITER //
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
    DECLARE V_ESTADO_TURNO VARCHAR(20) DEFAULT NULL;
    DECLARE V_CIERRE DATETIME;
    DECLARE V_APERTURA DATETIME;
    DECLARE V_INICIAL DECIMAL(10, 2);
    DECLARE V_PROPIA_TRANSACCION INT DEFAULT 0;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF V_PROPIA_TRANSACCION = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET V_PROPIA_TRANSACCION = 1;
    END IF;

    -- (26/12/2026, S2/R4-002) Primer acceso: esperar a ventas y pagos.
    -- Una transaccion llamante con lecturas previas puede fallar con ERROR 1020;
    -- llamar sin una foto previa, como el cierre en autocommit de la app.
    SELECT ESTADO, FECHA_APERTURA, MONTO_INICIAL
      INTO V_ESTADO_TURNO, V_APERTURA, V_INICIAL FROM TURNO_CAJA
     WHERE ID_TURNO = P_ID_TURNO FOR UPDATE;
    SET V_CIERRE = SYSDATE();

    -- 1. Que exista y esté abierto
    IF V_ESTADO_TURNO IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO EXISTE ESE TURNO.';
    END IF;
    IF V_ESTADO_TURNO = 'CERRADO' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESE TURNO YA ESTA CERRADO.';
    END IF;
    IF P_SALDO_REAL IS NULL OR P_SALDO_REAL < 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CIERRE REAL NO PUEDE SER NEGATIVO.';
    END IF;

    -- 2. Cuadre: esperado = apertura + cobrado dentro de la ventana del turno
    -- Lectura actual despues de bloquear el turno, sin foto anterior.
    SELECT V_INICIAL + IFNULL(SUM(P.MONTO), 0) INTO V_ESPERADO
      FROM PAGOS P
     WHERE P.FECHA >= V_APERTURA AND P.FECHA <= V_CIERRE
       AND P.ESTADO = 'ACTIVO' FOR UPDATE;

    -- 3. Cerramos y guardamos el cuadre
    UPDATE TURNO_CAJA
       SET ID_EMPLEADO_CIERRE = P_ID_EMPLEADO_CIERRE,
           FECHA_CIERRE = V_CIERRE,
           SALDO_ESPERADO = V_ESPERADO,
           SALDO_REAL = P_SALDO_REAL,
           DIFERENCIA = P_SALDO_REAL - V_ESPERADO,
           ESTADO = 'CERRADO'
     WHERE ID_TURNO = P_ID_TURNO;

    IF V_PROPIA_TRANSACCION = 1 THEN COMMIT; END IF;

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
DELIMITER ;
