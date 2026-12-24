-- T6a2b: one-use manager exception bound to the exact proposal (client, cart,
-- down payment, term, frequency and rate) with a mandatory reason.
-- Apply to a database already at T6a2a. Re-runnable; existing rows are kept
-- (legacy tokens without HUELLA never authorize anything). No new routine, so the
-- db/grant-minimos.sql list and PERMISO_POR_RUTINA rows stay the same, but the
-- recreated routines still need their guards and grants refreshed (see below).
-- 45_SP_AUTORIZAR_CREDITO changes signature: update the app (credito_pos.cpp) together.
--
-- AFTER applying it (both routines are recreated with DROP + CREATE):
--   1. python3 db/injectar-guardas.py <DB> --aplicar
--      (recreated routines come back without injected permission guards)
--   2. bash db/aplicar-grants.sh <DB>   (as root)
--      (DROP PROCEDURE removes the app's EXECUTE grant on those routines)
--   3. bash db/verificar-esquema.sh
SET NAMES utf8mb4;
ALTER TABLE AUTORIZACIONES_CREDITO
    ADD COLUMN IF NOT EXISTS HUELLA CHAR(64) CHARACTER SET ascii COLLATE ascii_bin NULL AFTER ID_FINANCIAMIENTO,
    ADD COLUMN IF NOT EXISTS MOTIVO VARCHAR(255) NULL AFTER HUELLA;
DELIMITER //
/*
45_SP_AUTORIZAR_CREDITO
Aprobacion del supervisor en la caja (S18). P_CREDENCIAL es el derivado
PBKDF2 que la app calcula con SP_LOGIN_PARAMETROS, igual que en el login; se
compara con USUARIOS.CLAVE_SERVIDOR con el pepper del servidor. Comparte el
bloqueo de SP_LOGIN_AUTENTICAR: 5 fallos en 15 minutos bloquean la cuenta,
y cada intento queda en LOG_ACCESOS.
Devuelve RESULTADO ('OK', 'CLAVE', 'BLOQUEADO', 'INACTIVO', 'SIN_PERMISO',
'MOTIVO', 'PROPUESTA'), MINUTOS (del bloqueo) y TOKEN (solo con 'OK': un solo
uso, 10 minutos).
(T6a2b) La autorizacion queda ligada a la propuesta: P_ID_CLIENTE, P_LINEAS
(el mismo JSON de 45_SP_COTIZAR_FINANCIAMIENTO), P_INICIAL, P_PLAZO,
P_FRECUENCIA y P_TASA forman la HUELLA; P_MOTIVO es obligatorio. Sin motivo
('MOTIVO') o con la propuesta incompleta ('PROPUESTA') no se intenta la clave
ni se registra un intento.
Un usuario que todavia tiene la clave en el formato viejo tiene que iniciar
sesion una vez antes de poder autorizar.
*/
DROP PROCEDURE IF EXISTS 45_SP_AUTORIZAR_CREDITO //
CREATE PROCEDURE 45_SP_AUTORIZAR_CREDITO(
    IN P_USUARIO VARCHAR(50),
    IN P_CREDENCIAL VARCHAR(255),
    IN P_ID_CLIENTE INT,
    IN P_LINEAS LONGTEXT,
    IN P_INICIAL DECIMAL(12, 2),
    IN P_PLAZO INT,
    IN P_FRECUENCIA VARCHAR(10),
    IN P_TASA DECIMAL(9, 6),
    IN P_MOTIVO VARCHAR(255)
)
proc: BEGIN
    DECLARE v_ventana INT DEFAULT 15;
    DECLARE v_max_fallos INT DEFAULT 5;
    DECLARE v_fallos INT DEFAULT 0;
    DECLARE v_minutos INT DEFAULT 0;
    DECLARE v_desde TIMESTAMP DEFAULT TIMESTAMP '1970-01-01 00:00:01';
    DECLARE v_id INT DEFAULT NULL;
    DECLARE v_id_emp INT DEFAULT NULL;
    DECLARE v_estado VARCHAR(20) DEFAULT NULL;
    DECLARE v_rol INT DEFAULT NULL;
    DECLARE v_serv VARCHAR(128) DEFAULT NULL;
    DECLARE v_pepper VARCHAR(255) DEFAULT NULL;
    DECLARE v_token CHAR(64) DEFAULT NULL;
    DECLARE v_lock INT DEFAULT NULL;
    DECLARE v_propia TINYINT DEFAULT 0;
    DECLARE v_huella CHAR(64) DEFAULT NULL;
    DECLARE v_lineas LONGTEXT DEFAULT NULL;
    DECLARE v_lineas_cortadas TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;
    -- 1260 = GROUP_CONCAT cortado (error en modo estricto, aviso si no).
    DECLARE CONTINUE HANDLER FOR 1260 SET v_lineas_cortadas = 1;

    IF TRIM(IFNULL(P_MOTIVO, '')) = '' THEN
        SELECT 'MOTIVO' AS RESULTADO, 0 AS MINUTOS, NULL AS TOKEN;
        LEAVE proc;
    END IF;
    IF P_ID_CLIENTE IS NULL OR P_LINEAS IS NULL OR NOT JSON_VALID(P_LINEAS)
       OR P_INICIAL IS NULL OR P_PLAZO IS NULL OR P_TASA IS NULL
       OR P_FRECUENCIA IS NULL OR P_FRECUENCIA NOT IN ('MENSUAL', 'QUINCENAL') THEN
        SELECT 'PROPUESTA' AS RESULTADO, 0 AS MINUTOS, NULL AS TOKEN;
        LEAVE proc;
    END IF;

    -- Intentos del mismo usuario de a uno: se bloquea su fila hasta registrar
    -- el intento, asi dos pedidos en paralelo no leen el mismo conteo de
    -- fallos y no se saltean el bloqueo de 5.
    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;
    SELECT ID_USUARIO INTO v_lock
      FROM USUARIOS WHERE USUARIO = P_USUARIO COLLATE utf8mb4_unicode_ci
       FOR UPDATE;

    SELECT IFNULL(MAX(FECHA_ACCESO), v_desde) INTO v_desde
      FROM LOG_ACCESOS
     WHERE USUARIO_INTENTADO = P_USUARIO COLLATE utf8mb4_unicode_ci AND ESTADO_INTENTO = 'EXITOSO';
    SELECT COUNT(*) INTO v_fallos
      FROM LOG_ACCESOS
     WHERE USUARIO_INTENTADO = P_USUARIO COLLATE utf8mb4_unicode_ci
       AND ESTADO_INTENTO = 'FALLIDO'
       AND FECHA_ACCESO >= NOW() - INTERVAL v_ventana MINUTE
       AND FECHA_ACCESO > v_desde;

    IF v_fallos >= v_max_fallos THEN
        SELECT IFNULL(CEIL(TIMESTAMPDIFF(SECOND, NOW(),
                      MIN(FECHA_ACCESO) + INTERVAL v_ventana MINUTE) / 60), 1) INTO v_minutos
          FROM LOG_ACCESOS
         WHERE USUARIO_INTENTADO = P_USUARIO COLLATE utf8mb4_unicode_ci
           AND ESTADO_INTENTO = 'FALLIDO'
           AND FECHA_ACCESO >= NOW() - INTERVAL v_ventana MINUTE
           AND FECHA_ACCESO > v_desde;
        SELECT 'BLOQUEADO' AS RESULTADO, GREATEST(v_minutos, 1) AS MINUTOS, NULL AS TOKEN;
    ELSE
        SELECT ID_USUARIO, ID_EMPLEADO, ESTADO, ID_ROL, CLAVE_SERVIDOR
          INTO v_id, v_id_emp, v_estado, v_rol, v_serv
          FROM USUARIOS
         WHERE USUARIO = P_USUARIO COLLATE utf8mb4_unicode_ci
         LIMIT 1;
        SELECT VALOR INTO v_pepper
          FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN' COLLATE utf8mb4_unicode_ci;

        IF v_id IS NULL OR v_serv IS NULL
           OR SHA2(CONCAT(IFNULL(v_pepper, ''), IFNULL(P_CREDENCIAL, '')), 256) <> v_serv THEN
            CALL SP_REGISTRAR_ACCESO(v_id, P_USUARIO, 'FALLIDO');
            SELECT 'CLAVE' AS RESULTADO, 0 AS MINUTOS, NULL AS TOKEN;
        ELSEIF IFNULL(v_estado, '') <> 'ACTIVO' THEN
            CALL SP_REGISTRAR_ACCESO(v_id, P_USUARIO, 'INACTIVO');
            SELECT 'INACTIVO' AS RESULTADO, 0 AS MINUTOS, NULL AS TOKEN;
        ELSEIF NOT EXISTS (
            SELECT 1 FROM ROLES R
              JOIN ROL_PERMISO RP ON RP.ROL_NOMBRE = R.NOMBRE_ROL
              JOIN PERMISOS P ON P.ID_PERMISO = RP.ID_PERMISO
             WHERE R.ID_ROL = v_rol AND P.NOMBRE_PERMISO = 'CREDITO_APROBAR'
        ) THEN
            CALL SP_REGISTRAR_ACCESO(v_id, P_USUARIO, 'EXITOSO');
            SELECT 'SIN_PERMISO' AS RESULTADO, 0 AS MINUTOS, NULL AS TOKEN;
        ELSE
            CALL SP_REGISTRAR_ACCESO(v_id, P_USUARIO, 'EXITOSO');
            DELETE FROM AUTORIZACIONES_CREDITO
             WHERE ID_FINANCIAMIENTO IS NULL AND EXPIRA < NOW() - INTERVAL 1 DAY;
            -- Misma huella que recalcula 45_SP_CREAR_FINANCIAMIENTO.
            DROP TEMPORARY TABLE IF EXISTS TMP_AUTORIZACION_LINEAS;
            CREATE TEMPORARY TABLE TMP_AUTORIZACION_LINEAS (
                ID_PRODUCTO INT NULL, MONTO DECIMAL(12, 2) NULL
            );
            INSERT INTO TMP_AUTORIZACION_LINEAS (ID_PRODUCTO, MONTO)
            SELECT J.PRODUCTO, J.MONTO
              FROM JSON_TABLE(P_LINEAS, '$[*]' COLUMNS (
                       PRODUCTO INT PATH '$.producto',
                       MONTO DECIMAL(12, 2) PATH '$.monto')) J;
            -- Un carrito que no entra en group_concat_max_len no se puede ligar:
            -- falla cerrado en vez de firmar un prefijo truncado.
            SELECT IFNULL(GROUP_CONCAT(CONCAT(ID_PRODUCTO, ':', MONTO)
                                       ORDER BY ID_PRODUCTO, MONTO SEPARATOR ','), '')
              INTO v_lineas FROM TMP_AUTORIZACION_LINEAS;
            DROP TEMPORARY TABLE IF EXISTS TMP_AUTORIZACION_LINEAS;
            IF v_lineas_cortadas = 1 OR CHAR_LENGTH(v_lineas) >= @@SESSION.group_concat_max_len THEN
                SELECT 'PROPUESTA' AS RESULTADO, 0 AS MINUTOS, NULL AS TOKEN;
                IF v_propia = 1 THEN COMMIT; END IF;
                LEAVE proc;
            END IF;
            SET v_huella = LOWER(SHA2(CONCAT_WS('|', 'T6A2B-V1', P_ID_CLIENTE, P_INICIAL, P_PLAZO,
                                                P_FRECUENCIA, P_TASA, v_lineas), 256));
            SET v_token = LOWER(SHA2(CONCAT(UUID(), UUID(), RAND(), NOW(6), v_id), 256));
            INSERT INTO AUTORIZACIONES_CREDITO (TOKEN, ID_USUARIO, ID_EMPLEADO, EXPIRA, HUELLA, MOTIVO)
            VALUES (v_token, v_id, v_id_emp, NOW() + INTERVAL 10 MINUTE, v_huella, TRIM(P_MOTIVO));
            SELECT 'OK' AS RESULTADO, 0 AS MINUTOS, v_token AS TOKEN;
        END IF;
    END IF;
    IF v_propia = 1 THEN
        COMMIT;
    END IF;
END //

/*
45_SP_CREAR_FINANCIAMIENTO
Crea el contrato de una venta fiada DENTRO de la transaccion del cierre
(S11): la app ya agrego las lineas y registro la inicial con
24_SP_REGISTRAR_PAGO. Este SP no confia en la pantalla:
  - bloquea la fila del cliente y revalida perfil, limite, banda y capacidad;
  - acepta solo P_TASA_ESPERADA dentro de la banda; exige la inicial exacta;
  - valida las cuotas (P_CUOTAS: JSON [{"numero","vencimiento","capital",
    "interes"}]): cantidad segun frecuencia, numeracion 1..n, montos,
    vencimientos futuros y crecientes, suma del capital = capital;
  - el cierre valida la capacidad por mes contra las cuotas reales; si hace
    falta una excepcion exige P_AUTORIZACION (T6a2b): vigente, sin usar, de
    un aprobador ACTIVO con CREDITO_APROBAR y con la HUELLA de esta propuesta
    (cliente, lineas reales, inicial, plazo, frecuencia y tasa). La consume y
    registra aprobador, fecha y motivo. El tope global y la banda de tasa se
    validan antes: ninguna autorizacion los saltea. Sin excepcion, un token
    recibido se ignora y no se consume.
Patron de transaccion propia: si nadie abrio una la abre y la cierra; si
viene de adentro de otra, no la toca y RESIGNAL deja decidir al que llama.
*/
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
    DECLARE v_cliente_bloqueado INT;
    DECLARE v_pol INT;
    DECLARE v_precio DECIMAL(12, 2);
    DECLARE v_inicial_min DECIMAL(12, 2);
    DECLARE v_tasa DECIMAL(9, 6);
    DECLARE v_tasa_base DECIMAL(9, 6);
    DECLARE v_plazo_max INT;
    DECLARE v_requiere TINYINT;
    DECLARE v_riesgo VARCHAR(16);
    DECLARE v_tasa_min DECIMAL(9, 6);
    DECLARE v_tasa_max DECIMAL(9, 6);
    DECLARE v_capacidad DECIMAL(12, 2);
    DECLARE v_motivo_excepcion VARCHAR(255);
    DECLARE v_motivo VARCHAR(255);
    DECLARE v_msg VARCHAR(255);
    DECLARE v_ingreso DECIMAL(12, 2);
    DECLARE v_sobre_capacidad INT DEFAULT 0;
    DECLARE v_pagado DECIMAL(12, 2);
    DECLARE v_n INT;
    DECLARE v_cuotas INT;
    DECLARE v_aprueba INT DEFAULT NULL;
    DECLARE v_motivo_aut VARCHAR(255) DEFAULT NULL;
    DECLARE v_usuario_aut INT DEFAULT NULL;
    DECLARE v_empleado_aut INT DEFAULT NULL;
    DECLARE v_huella CHAR(64) DEFAULT NULL;
    DECLARE v_lineas LONGTEXT DEFAULT NULL;
    DECLARE v_lineas_cortadas TINYINT DEFAULT 0;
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
    -- 1260 = GROUP_CONCAT cortado (error en modo estricto, aviso si no).
    DECLARE CONTINUE HANDLER FOR 1260 SET v_lineas_cortadas = 1;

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

    -- Serializa cierres del mismo cliente y deja la validacion final dentro del lock.
    SELECT ID_CLIENTE INTO v_cliente_bloqueado
      FROM CLIENTES WHERE ID_CLIENTE = v_cliente FOR UPDATE;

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
         v_pol, v_precio, v_inicial_min, v_tasa, v_plazo_max, v_requiere,
         v_riesgo, v_tasa_min, v_tasa_max, v_capacidad, v_motivo_excepcion, v_motivo);
    IF v_motivo_excepcion = 'REQUIERE EXCEPCION: LA CUOTA SUPERA LA CAPACIDAD MENSUAL.' THEN
        SET v_requiere = 0, v_motivo_excepcion = NULL;
    END IF;
    IF v_motivo IS NOT NULL THEN
        SET v_msg = CONCAT('ERROR: ', v_motivo);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
    IF P_TASA_ESPERADA IS NULL OR P_TASA_ESPERADA < v_tasa_min OR P_TASA_ESPERADA > v_tasa_max THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA TASA PROPUESTA ESTA FUERA DE LA BANDA PERMITIDA.';
    END IF;
    SET v_tasa_base = v_tasa;
    SET v_tasa = P_TASA_ESPERADA;
    SELECT IFNULL(MAX(INGRESO_NETO_MENSUAL), 0) INTO v_ingreso
      FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = v_cliente;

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

    -- 5. Revalidacion exacta de capacidad por mes, con CLIENTES bloqueado.
    SELECT COUNT(*) INTO v_sobre_capacidad
      FROM (
          SELECT YEAR(Q.VENCIMIENTO) AS ANO, MONTH(Q.VENCIMIENTO) AS MES,
                 SUM(Q.CAPITAL + Q.INTERES) AS NUEVO
            FROM TMP_CREDITO_CUOTAS Q
           GROUP BY YEAR(Q.VENCIMIENTO), MONTH(Q.VENCIMIENTO)
      ) N
      LEFT JOIN (
          SELECT YEAR(C.VENCIMIENTO) AS ANO, MONTH(C.VENCIMIENTO) AS MES,
                 SUM(GREATEST(C.CAPITAL + C.INTERES - IFNULL(PG.PAGADO, 0), 0)) AS ACTUAL
            FROM CUOTAS C
            JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
            LEFT JOIN (
                SELECT A.ID_CUOTA,
                       SUM(A.CAPITAL_APLICADO + A.INTERES_APLICADO) AS PAGADO
                  FROM APLICACIONES_PAGO A
                  JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
                 GROUP BY A.ID_CUOTA
            ) PG ON PG.ID_CUOTA = C.ID_CUOTA
           WHERE F.ID_CLIENTE = v_cliente AND F.ESTADO = 'ACTIVO'
             AND C.ESTADO <> 'PAGADA'
           GROUP BY YEAR(C.VENCIMIENTO), MONTH(C.VENCIMIENTO)
      ) A ON A.ANO = N.ANO AND A.MES = N.MES
     WHERE N.NUEVO + IFNULL(A.ACTUAL, 0) > ROUND(v_ingreso * 0.30, 2);
    IF v_sobre_capacidad > 0 THEN
        SET v_requiere = 1;
        IF v_motivo_excepcion IS NULL THEN
            SET v_motivo_excepcion = 'REQUIERE EXCEPCION: LA CUOTA SUPERA LA CAPACIDAD MENSUAL.';
        END IF;
    END IF;
    -- T6a2b: la excepcion solo pasa con la autorizacion ligada a esta propuesta.
    IF v_requiere = 1 THEN
        IF P_AUTORIZACION IS NULL THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: ESTE CREDITO REQUIERE UNA AUTORIZACION GERENCIAL LIGADA A LA COTIZACION.';
        END IF;
        SELECT IFNULL(GROUP_CONCAT(CONCAT(ID_PRODUCTO, ':', MONTO)
                                   ORDER BY ID_PRODUCTO, MONTO SEPARATOR ','), '')
          INTO v_lineas FROM TMP_CREDITO_LINEAS;
        -- Lineas truncadas por group_concat_max_len: sin huella, ningun token coincide.
        IF v_lineas_cortadas = 0 AND CHAR_LENGTH(v_lineas) < @@SESSION.group_concat_max_len THEN
            SET v_huella = LOWER(SHA2(CONCAT_WS('|', 'T6A2B-V1', v_cliente, P_INICIAL, P_PLAZO,
                                                P_FRECUENCIA, P_TASA_ESPERADA, v_lineas), 256));
        END IF;
        -- Solo la fila del token se bloquea; el aprobador se revalida aparte.
        SELECT ID_USUARIO, ID_EMPLEADO, MOTIVO INTO v_usuario_aut, v_empleado_aut, v_motivo_aut
          FROM AUTORIZACIONES_CREDITO
         WHERE TOKEN = P_AUTORIZACION
           AND ID_FINANCIAMIENTO IS NULL
           AND EXPIRA >= NOW()
           AND HUELLA = v_huella
           AND MOTIVO IS NOT NULL
           FOR UPDATE;
        IF v_usuario_aut IS NOT NULL AND EXISTS (
            SELECT 1 FROM USUARIOS U
              JOIN ROLES R ON R.ID_ROL = U.ID_ROL
              JOIN ROL_PERMISO RP ON RP.ROL_NOMBRE = R.NOMBRE_ROL
              JOIN PERMISOS P ON P.ID_PERMISO = RP.ID_PERMISO
             WHERE U.ID_USUARIO = v_usuario_aut AND U.ESTADO = 'ACTIVO'
               AND P.NOMBRE_PERMISO = 'CREDITO_APROBAR'
        ) THEN
            SET v_aprueba = v_empleado_aut;
        END IF;
        IF v_aprueba IS NULL THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'ERROR: LA AUTORIZACION GERENCIAL NO ES VALIDA PARA ESTA COTIZACION (VENCIDA, USADA O DISTINTA).';
        END IF;
    END IF;

    -- 6. Contrato, lineas y cuotas (los excepcionales fallan antes del alta).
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
               'tasa_anual', v_tasa, 'tasa_recomendada', v_tasa_base,
               'tasa_minima', v_tasa_min, 'tasa_maxima', v_tasa_max,
               'perfil_riesgo', v_riesgo, 'capacidad_mensual', v_capacidad,
               'motivo_excepcion', v_motivo_excepcion,
               'plazo_meses', P_PLAZO, 'plazo_maximo', v_plazo_max,
               'frecuencia', P_FRECUENCIA, 'requiere_aprobacion', v_requiere,
               'motivo_autorizacion', v_motivo_aut,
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
    IF v_aprueba IS NOT NULL THEN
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
DELIMITER ;
