-- 2026-12-30 (topes de credito, odd topes-credito T1 / S2-S4, S6): tope por categoria,
-- tope manual por cliente y un solo calculo compartido de tope y deuda.
-- Aplicacion manual y re-ejecutable sobre una base que ya esta en 2026-12-29.
-- Cambia (todo con guardas: correrlo de nuevo no hace nada):
--   (a) POLITICAS_CREDITO: TOPE_FAVORABLE 100000 / TOPE_ESTANDAR 60000 / TOPE_ELEVADO 30000
--       (los DEFAULT son la semilla de la politica actual) y CHECK CK_POLITICA_TOPE_* que
--       impide un tope de categoria por encima de LIMITE_CLIENTE.
--   (b) PERFIL_CREDITO_CLIENTE: TOPE_MANUAL, TOPE_MANUAL_MOTIVO, TOPE_MANUAL_EMPLEADO,
--       TOPE_MANUAL_FECHA (NULL = el cliente usa el tope de su categoria).
--   (c) SP nuevos: 45_SP_TOPE_CREDITO_CLIENTE (calculo interno, unico) y
--       45_SP_FIJAR_TOPE_CREDITO_CLIENTE (fijar o quitar el tope manual).
--   (d) SP reemplazados: 45_SP_CONDICIONES_CREDITO (cotizar y crear) y
--       45_SP_MONTO_MAXIMO_FIAR usan el calculo compartido.
--   (e) PERMISO_POR_RUTINA: fijar exige CREDITO_POLITICAS (EXIGIR=1); el calculo interno
--       queda como CREDITO_VENDER sin exigir, igual que 45_SP_CONDICIONES_CREDITO.
-- NO da EXECUTE a balbu_app: eso va en db/grant-minimos.sql junto con la llamada C++ (T2).
-- Los contratos ya creados no cambian (S6): no se toca FINANCIAMIENTOS, CUOTAS ni PAGOS.
-- Vuelta atras: 2026-12-30-topes-credito-rollback.sql. Ensayo: BALBU_TECH_TEST_LAB.
SET NAMES utf8mb4;

-- (a) y (b): columnas nuevas. Una base nueva ya las trae por modulos/45-CREDITO.sql.
ALTER TABLE POLITICAS_CREDITO
    ADD COLUMN IF NOT EXISTS TOPE_FAVORABLE DECIMAL(12, 2) NOT NULL DEFAULT 100000.00,
    ADD COLUMN IF NOT EXISTS TOPE_ESTANDAR DECIMAL(12, 2) NOT NULL DEFAULT 60000.00,
    ADD COLUMN IF NOT EXISTS TOPE_ELEVADO DECIMAL(12, 2) NOT NULL DEFAULT 30000.00;
ALTER TABLE PERFIL_CREDITO_CLIENTE
    ADD COLUMN IF NOT EXISTS TOPE_MANUAL DECIMAL(12, 2) NULL DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS TOPE_MANUAL_MOTIVO VARCHAR(255) NULL DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS TOPE_MANUAL_EMPLEADO INT NULL DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS TOPE_MANUAL_FECHA TIMESTAMP NULL DEFAULT NULL;

-- CHECK y FK: se agregan solo si faltan (information_schema). Re-ejecutable.
DELIMITER //
DROP PROCEDURE IF EXISTS TMP_TOPES_ADD_CHECK //
CREATE PROCEDURE TMP_TOPES_ADD_CHECK(IN P_TABLA VARCHAR(64), IN P_NOMBRE VARCHAR(64), IN P_EXPR VARCHAR(255))
BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.CHECK_CONSTRAINTS
                    WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = P_TABLA
                      AND CONSTRAINT_NAME = P_NOMBRE) THEN
        SET @sql_topes = CONCAT('ALTER TABLE `', P_TABLA, '` ADD CONSTRAINT `', P_NOMBRE, '` CHECK (', P_EXPR, ')');
        PREPARE st_topes FROM @sql_topes;
        EXECUTE st_topes;
        DEALLOCATE PREPARE st_topes;
    END IF;
END //
DELIMITER ;

CALL TMP_TOPES_ADD_CHECK('POLITICAS_CREDITO', 'CK_POLITICA_TOPE_FAVORABLE',
     'TOPE_FAVORABLE > 0 AND TOPE_FAVORABLE <= LIMITE_CLIENTE');
CALL TMP_TOPES_ADD_CHECK('POLITICAS_CREDITO', 'CK_POLITICA_TOPE_ESTANDAR',
     'TOPE_ESTANDAR > 0 AND TOPE_ESTANDAR <= LIMITE_CLIENTE');
CALL TMP_TOPES_ADD_CHECK('POLITICAS_CREDITO', 'CK_POLITICA_TOPE_ELEVADO',
     'TOPE_ELEVADO > 0 AND TOPE_ELEVADO <= LIMITE_CLIENTE');
CALL TMP_TOPES_ADD_CHECK('PERFIL_CREDITO_CLIENTE', 'CK_PERFIL_TOPE_MANUAL',
     'TOPE_MANUAL IS NULL OR TOPE_MANUAL > 0');
CALL TMP_TOPES_ADD_CHECK('PERFIL_CREDITO_CLIENTE', 'CK_PERFIL_TOPE_MOTIVO',
     'TOPE_MANUAL_MOTIVO IS NULL OR CHAR_LENGTH(TRIM(TOPE_MANUAL_MOTIVO)) > 0');
DROP PROCEDURE IF EXISTS TMP_TOPES_ADD_CHECK;

SET @fk_topes = IF((SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS
                     WHERE CONSTRAINT_SCHEMA = DATABASE() AND CONSTRAINT_NAME = 'FK_PERFIL_TOPE_EMPLEADO') = 0,
    'ALTER TABLE PERFIL_CREDITO_CLIENTE ADD CONSTRAINT FK_PERFIL_TOPE_EMPLEADO FOREIGN KEY (TOPE_MANUAL_EMPLEADO) REFERENCES EMPLEADOS (ID_EMPLEADO)',
    'DO 0');
PREPARE st_fk_topes FROM @fk_topes;
EXECUTE st_fk_topes;
DEALLOCATE PREPARE st_fk_topes;

-- (c) y (d): cuerpos de los SP, copiados tal cual de modulos/45-CREDITO.sql (la
-- migracion y el modulo no pueden divergir). CREATE OR REPLACE por DROP + CREATE.
DELIMITER //
/*
45_SP_TOPE_CREDITO_CLIENTE (interno, T1 topes-credito S2-S4)
CALCULO UNICO del tope de deuda de un cliente. Lo usan 45_SP_CONDICIONES_CREDITO
(cotizar y crear) y 45_SP_MONTO_MAXIMO_FIAR; no tiene permiso propio: quien llama
ya exigio el suyo. Requiere una politica vigente (el llamador lo valida).
  - techo general = LIMITE_CLIENTE, topado en 100000 (como siempre);
  - categoria por historial: ELEVADO / FAVORABLE / ESTANDAR (regla de 12 meses);
  - tope de categoria = TOPE_<categoria> de la politica, topado al techo;
  - tope manual (PERFIL_CREDITO_CLIENTE.TOPE_MANUAL), si existe, reemplaza al de
    categoria; sea mayor o menor; tambien topado al techo;
  - deuda viva = capital de contratos ACTIVO menos capital aplicado de pagos activos.
P_ORIGEN dice de donde sale el tope: 'MANUAL' o 'CATEGORIA'.
*/
DROP PROCEDURE IF EXISTS 45_SP_TOPE_CREDITO_CLIENTE //
CREATE PROCEDURE 45_SP_TOPE_CREDITO_CLIENTE(
    IN P_ID_CLIENTE INT,
    IN P_FECHA DATE,
    OUT P_CATEGORIA VARCHAR(16),
    OUT P_TOPE_CATEGORIA DECIMAL(12, 2),
    OUT P_TOPE_MANUAL DECIMAL(12, 2),
    OUT P_ORIGEN VARCHAR(16),
    OUT P_LIMITE DECIMAL(12, 2),
    OUT P_DEUDA DECIMAL(14, 2)
)
BEGIN
    DECLARE v_techo DECIMAL(12, 2);
    DECLARE v_gracia INT;
    DECLARE v_tope_favorable DECIMAL(12, 2);
    DECLARE v_tope_estandar DECIMAL(12, 2);
    DECLARE v_tope_elevado DECIMAL(12, 2);
    DECLARE v_tarde TINYINT DEFAULT 0;
    DECLARE v_historia_buena TINYINT DEFAULT 0;

    SELECT LEAST(IFNULL(LIMITE_CLIENTE, 100000.00), 100000.00), DIAS_GRACIA,
           TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO
      INTO v_techo, v_gracia, v_tope_favorable, v_tope_estandar, v_tope_elevado
      FROM POLITICAS_CREDITO WHERE VIGENTE = 1;

    -- Categoria (movil de 12 meses). S35: FAVORABLE solo con un contrato LIQUIDADO
    -- cuyas cuotas se cubrieron dentro de la gracia; una mora pagada fuera de gracia
    -- en los ultimos 12 meses manda ELEVADO.
    SELECT EXISTS (
        SELECT 1
          FROM APLICACIONES_PAGO A
          JOIN PAGOS PG ON PG.ID_PAGO = A.ID_PAGO AND PG.ESTADO = 'ACTIVO'
          JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA
          JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
         WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO IN ('ACTIVO', 'LIQUIDADO')
           AND PG.FECHA >= DATE_SUB(P_FECHA, INTERVAL 12 MONTH)
           AND PG.FECHA < DATE_ADD(P_FECHA, INTERVAL 1 DAY)
           AND DATE(PG.FECHA) > DATE_ADD(C.VENCIMIENTO, INTERVAL v_gracia DAY)
    ) INTO v_tarde;
    SELECT EXISTS (
        SELECT 1 FROM FINANCIAMIENTOS F
         WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO = 'LIQUIDADO'
           AND EXISTS (
               SELECT 1
                 FROM APLICACIONES_PAGO A
                 JOIN PAGOS PG ON PG.ID_PAGO = A.ID_PAGO AND PG.ESTADO = 'ACTIVO'
                 JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA
                WHERE C.ID_FINANCIAMIENTO = F.ID_FINANCIAMIENTO
                  AND PG.FECHA >= DATE_SUB(P_FECHA, INTERVAL 12 MONTH)
                  AND PG.FECHA < DATE_ADD(P_FECHA, INTERVAL 1 DAY))
           AND NOT EXISTS (
               SELECT 1 FROM CUOTAS C
                WHERE C.ID_FINANCIAMIENTO = F.ID_FINANCIAMIENTO
                  AND C.CAPITAL > IFNULL((
                      SELECT SUM(A.CAPITAL_APLICADO)
                        FROM APLICACIONES_PAGO A
                        JOIN PAGOS PG ON PG.ID_PAGO = A.ID_PAGO AND PG.ESTADO = 'ACTIVO'
                       WHERE A.ID_CUOTA = C.ID_CUOTA
                         AND DATE(PG.FECHA) <= DATE_ADD(C.VENCIMIENTO, INTERVAL v_gracia DAY)), 0))
    ) INTO v_historia_buena;
    SET P_CATEGORIA = CASE WHEN v_tarde = 1 THEN 'ELEVADO'
                           WHEN v_historia_buena = 1 THEN 'FAVORABLE'
                           ELSE 'ESTANDAR' END;
    SET P_TOPE_CATEGORIA = LEAST(CASE P_CATEGORIA
                                     WHEN 'FAVORABLE' THEN v_tope_favorable
                                     WHEN 'ELEVADO' THEN v_tope_elevado
                                     ELSE v_tope_estandar END, v_techo);

    -- Tope manual: MAX sobre una sola fila; sin perfil da NULL (no hay tope manual).
    SELECT MAX(TOPE_MANUAL) INTO P_TOPE_MANUAL
      FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = P_ID_CLIENTE;
    SET P_ORIGEN = IF(P_TOPE_MANUAL IS NULL, 'CATEGORIA', 'MANUAL');
    SET P_LIMITE = LEAST(IFNULL(P_TOPE_MANUAL, P_TOPE_CATEGORIA), v_techo);

    SELECT IFNULL(SUM(C.CAPITAL), 0)
           - IFNULL((SELECT SUM(A.CAPITAL_APLICADO)
                       FROM APLICACIONES_PAGO A
                       JOIN PAGOS PG ON PG.ID_PAGO = A.ID_PAGO AND PG.ESTADO = 'ACTIVO'
                       JOIN CUOTAS C2 ON C2.ID_CUOTA = A.ID_CUOTA
                       JOIN FINANCIAMIENTOS F2 ON F2.ID_FINANCIAMIENTO = C2.ID_FINANCIAMIENTO
                      WHERE F2.ID_CLIENTE = P_ID_CLIENTE AND F2.ESTADO = 'ACTIVO'), 0)
      INTO P_DEUDA
      FROM CUOTAS C
      JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
     WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO = 'ACTIVO';
END //

/*
45_SP_FIJAR_TOPE_CREDITO_CLIENTE (T1 topes-credito S3)
Fija o quita el tope manual de un cliente. P_TOPE_MANUAL NULL = quitar (vuelve al
tope de su categoria). Exige CREDITO_POLITICAS (guarda de la base). El motivo es
obligatorio en ambos casos y queda con quien (empleado de la sesion) y cuando se
cambio. El tope vive en PERFIL_CREDITO_CLIENTE: el cliente debe tener perfil.
Nunca supera el techo general (LIMITE_CLIENTE, topado en 100000). Si algo falla
no cambia nada.
*/
DROP PROCEDURE IF EXISTS 45_SP_FIJAR_TOPE_CREDITO_CLIENTE //
CREATE PROCEDURE 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(
    IN P_ID_CLIENTE INT,
    IN P_TOPE_MANUAL DECIMAL(12, 2),
    IN P_MOTIVO VARCHAR(255)
)
BEGIN
    DECLARE v_id_empleado INT DEFAULT NULL;
    DECLARE v_techo DECIMAL(12, 2) DEFAULT NULL;
    DECLARE v_msg VARCHAR(255);

    CALL SP_EXIGIR_PERMISO('45_SP_FIJAR_TOPE_CREDITO_CLIENTE');

    IF P_ID_CLIENTE IS NULL OR P_ID_CLIENTE <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CLIENTE ES OBLIGATORIO.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM CLIENTES WHERE ID_CLIENTE = P_ID_CLIENTE AND ESTADO = 'ACTIVO') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CLIENTE NO EXISTE O ESTA INACTIVO.';
    END IF;
    IF P_TOPE_MANUAL IS NOT NULL AND P_TOPE_MANUAL <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL TOPE MANUAL DEBE SER MAYOR QUE CERO.';
    END IF;
    IF P_MOTIVO IS NULL OR CHAR_LENGTH(TRIM(P_MOTIVO)) = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL MOTIVO DEL TOPE ES OBLIGATORIO.';
    END IF;
    SELECT LEAST(IFNULL(LIMITE_CLIENTE, 100000.00), 100000.00) INTO v_techo
      FROM POLITICAS_CREDITO WHERE VIGENTE = 1;
    IF v_techo IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO HAY UNA POLITICA DE CREDITO VIGENTE.';
    END IF;
    IF P_TOPE_MANUAL IS NOT NULL AND P_TOPE_MANUAL > v_techo THEN
        SET v_msg = CONCAT('ERROR: EL TOPE MANUAL NO PUEDE SUPERAR EL LIMITE GENERAL DE CREDITO (RD$',
                           v_techo, ').');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = P_ID_CLIENTE) THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: EL CLIENTE NO TIENE PERFIL DE CREDITO: GUARDE EL PERFIL ANTES DE FIJAR EL TOPE.';
    END IF;

    SELECT U.ID_EMPLEADO INTO v_id_empleado
      FROM SESIONES S
      JOIN USUARIOS U ON U.ID_USUARIO = S.ID_USUARIO
     WHERE S.TOKEN = @TOKEN_SESION AND S.EXPIRA > NOW() AND U.ESTADO = 'ACTIVO'
     LIMIT 1;
    IF v_id_empleado IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA SESION NO ES VALIDA.';
    END IF;

    -- FECHA_ACTUALIZACION se fija a si misma: el cambio de tope no mueve la fecha
    -- de la ultima actualizacion del perfil (el ON UPDATE no se dispara).
    UPDATE PERFIL_CREDITO_CLIENTE
       SET TOPE_MANUAL = P_TOPE_MANUAL,
           TOPE_MANUAL_MOTIVO = TRIM(P_MOTIVO),
           TOPE_MANUAL_EMPLEADO = v_id_empleado,
           TOPE_MANUAL_FECHA = NOW(),
           FECHA_ACTUALIZACION = FECHA_ACTUALIZACION
     WHERE ID_CLIENTE = P_ID_CLIENTE;

    SELECT 'OK' AS RESULTADO, P_ID_CLIENTE AS ID_CLIENTE, P_TOPE_MANUAL AS TOPE_MANUAL;
END //

/*
45_SP_MONTO_MAXIMO_FIAR (T7b, S27)
Cuanto se le puede fiar al cliente, para mostrarlo al guardar su perfil
(antes de que exista carrito). Es lo menor entre:
  - el limite por cliente de la politica menos el capital que ya debe, y
  - el capital cuya cuota mensual entra en su capacidad (30 % del ingreso
    menos cuotas vigentes) al plazo maximo de la politica, con la tasa base
    de la politica para la inicial minima y ese plazo, mas el aumento por
    plazo (S29). Sin promociones.
El resultado se redondea hacia abajo a multiplo de 500 y nunca es negativo.
Sin perfil o sin tasa base devuelve MONTO_MAXIMO NULL con el MOTIVO; la
capacidad y el disponible por limite se devuelven igual cuando se conocen.
*/
DROP PROCEDURE IF EXISTS 45_SP_MONTO_MAXIMO_FIAR //
CREATE PROCEDURE 45_SP_MONTO_MAXIMO_FIAR(IN P_ID_CLIENTE INT)
proc_label: BEGIN
    DECLARE v_pol INT DEFAULT NULL;
    DECLARE v_pol_inicial DECIMAL(5, 2);
    DECLARE v_plazo INT;
    DECLARE v_limite DECIMAL(12, 2);
    DECLARE v_puntos DECIMAL(9, 6);
    DECLARE v_meses INT;
    DECLARE v_ingreso DECIMAL(12, 2) DEFAULT NULL;
    DECLARE v_inicio_empleo DATE DEFAULT NULL;
    DECLARE v_deuda DECIMAL(14, 2) DEFAULT 0;
    DECLARE v_obligacion DECIMAL(14, 2) DEFAULT 0;
    DECLARE v_capacidad DECIMAL(14, 2) DEFAULT NULL;
    DECLARE v_disponible DECIMAL(14, 2) DEFAULT NULL;
    DECLARE v_tasa DECIMAL(9, 6) DEFAULT NULL;
    DECLARE v_r DOUBLE;
    DECLARE v_capital DECIMAL(14, 2) DEFAULT NULL;
    DECLARE v_monto DECIMAL(14, 2) DEFAULT NULL;
    DECLARE v_motivo VARCHAR(255) DEFAULT NULL;
    DECLARE v_categoria VARCHAR(16) DEFAULT NULL;
    DECLARE v_tope_cat DECIMAL(12, 2) DEFAULT NULL;
    DECLARE v_tope_manual DECIMAL(12, 2) DEFAULT NULL;
    DECLARE v_origen VARCHAR(16) DEFAULT NULL;

    CALL SP_EXIGIR_PERMISO('45_SP_MONTO_MAXIMO_FIAR');

    IF P_ID_CLIENTE IS NULL OR NOT EXISTS (
        SELECT 1 FROM CLIENTES WHERE ID_CLIENTE = P_ID_CLIENTE AND ESTADO = 'ACTIVO') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CLIENTE NO EXISTE O ESTA INACTIVO.';
    END IF;

    SELECT ID_POLITICA, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE,
           INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES
      INTO v_pol, v_pol_inicial, v_plazo, v_limite, v_puntos, v_meses
      FROM POLITICAS_CREDITO WHERE VIGENTE = 1;
    SELECT MAX(INGRESO_NETO_MENSUAL), MAX(FECHA_INICIO_EMPLEO) INTO v_ingreso, v_inicio_empleo
      FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = P_ID_CLIENTE;

    IF v_pol IS NULL THEN
        SET v_motivo = 'NO HAY UNA POLITICA DE CREDITO VIGENTE.';
    ELSEIF v_ingreso IS NULL OR v_inicio_empleo IS NULL THEN
        SET v_motivo = 'EL CLIENTE NO TIENE PERFIL DE CREDITO COMPLETO.';
    -- 2026-12-25 S40: la antiguedad insuficiente no admite excepcion.
    ELSEIF DATE_ADD(v_inicio_empleo, INTERVAL 6 MONTH) > CURDATE() THEN
        SET v_motivo = 'EL CLIENTE TIENE MENOS DE 6 MESES EN SU EMPLEO ACTUAL: NO CALIFICA PARA VENTA FIADA.';
    ELSE
        -- S4: el mismo tope y la misma deuda que cotizar y crear (45_SP_TOPE_CREDITO_CLIENTE).
        CALL 45_SP_TOPE_CREDITO_CLIENTE(P_ID_CLIENTE, CURDATE(), v_categoria, v_tope_cat,
             v_tope_manual, v_origen, v_limite, v_deuda);
        -- Nunca mas que el limite (deuda negativa por redondeos o pagos de mas) ni menos que 0.
        SET v_disponible = LEAST(GREATEST(v_limite - v_deuda, 0), v_limite);

        -- Misma capacidad que el paso 8, sobre el plazo maximo.
        SELECT IFNULL(MAX(M.TOTAL_MENSUAL), 0) INTO v_obligacion
          FROM (
              -- S34: lo vencido y su mora pendiente cuentan en el mes actual.
              SELECT SUM(GREATEST(C.CAPITAL + C.INTERES - IFNULL(PG.PAGADO, 0), 0)
                         + IFNULL(VS.PENDIENTE_MORA, 0)) AS TOTAL_MENSUAL
                FROM CUOTAS C
                JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
                LEFT JOIN (
                    SELECT A.ID_CUOTA, SUM(A.CAPITAL_APLICADO + A.INTERES_APLICADO) AS PAGADO
                      FROM APLICACIONES_PAGO A
                      JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
                     GROUP BY A.ID_CUOTA
                ) PG ON PG.ID_CUOTA = C.ID_CUOTA
                LEFT JOIN VW_CUOTA_SALDO VS ON VS.ID_CUOTA = C.ID_CUOTA
               WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO = 'ACTIVO'
                 AND C.ESTADO <> 'PAGADA'
                 AND C.VENCIMIENTO <= DATE_ADD(CURDATE(), INTERVAL v_plazo MONTH)
               GROUP BY YEAR(GREATEST(C.VENCIMIENTO, CURDATE())), MONTH(GREATEST(C.VENCIMIENTO, CURDATE()))
          ) M;
        SET v_capacidad = GREATEST(ROUND(v_ingreso * 0.30, 2) - v_obligacion, 0);

        SELECT T.TASA_ANUAL INTO v_tasa
          FROM TASAS_CREDITO T
         WHERE T.ID_POLITICA = v_pol
           AND v_plazo >= T.PLAZO_MIN_MESES
           AND (T.PLAZO_MAX_MESES IS NULL OR v_plazo < T.PLAZO_MAX_MESES)
           AND v_pol_inicial >= T.INICIAL_MIN_PCT
           AND (T.INICIAL_MAX_PCT IS NULL OR v_pol_inicial < T.INICIAL_MAX_PCT)
         ORDER BY T.ID_TASA LIMIT 1;
        IF v_tasa IS NULL THEN
            SET v_motivo = 'NO HAY TASA BASE EN LA POLITICA PARA CALCULAR EL MONTO.';
        ELSE
            SET v_tasa = LEAST(v_tasa + ((v_plazo - 1) DIV v_meses) * v_puntos, 999.999999);
            SET v_r = v_tasa / 1200;
            IF v_r = 0 THEN
                SET v_capital = TRUNCATE(v_capacidad * v_plazo, 2);
            ELSE
                SET v_capital = TRUNCATE(v_capacidad * (1 - POW(1 + v_r, -v_plazo)) / v_r, 2);
            END IF;
            SET v_monto = FLOOR(GREATEST(LEAST(v_disponible, v_capital), 0) / 500) * 500;
        END IF;
    END IF;

    SELECT C.ID_CLIENTE, C.CEDULA, C.NOMBRE,
           v_capacidad AS CAPACIDAD_MENSUAL, v_disponible AS DISPONIBLE_LIMITE,
           v_tasa AS TASA_REFERENCIA, v_plazo AS PLAZO_REFERENCIA,
           v_capital AS CAPITAL_POR_CAPACIDAD, v_monto AS MONTO_MAXIMO,
           v_motivo AS MOTIVO,
           -- (T2 topes-credito S5) categoria y origen del tope, al final: el perfil los muestra.
           v_categoria AS CATEGORIA, v_tope_cat AS TOPE_CATEGORIA,
           v_tope_manual AS TOPE_MANUAL, v_origen AS ORIGEN_TOPE,
           CASE WHEN v_origen = 'MANUAL' THEN
               (SELECT P.TOPE_MANUAL_MOTIVO FROM PERFIL_CREDITO_CLIENTE P WHERE P.ID_CLIENTE = P_ID_CLIENTE)
           END AS TOPE_MANUAL_MOTIVO
      FROM CLIENTES C WHERE C.ID_CLIENTE = P_ID_CLIENTE;
END //

/*
45_SP_CONDICIONES_CREDITO (interno)
Calcula las condiciones de credito de las lineas cargadas en la tabla
temporal TMP_CREDITO_LINEAS (la crean 45_SP_COTIZAR_FINANCIAMIENTO y
45_SP_CREAR_FINANCIAMIENTO). Es la UNICA copia de las reglas de politica:
  - cada linea toma su promocion vigente mas especifica (producto >
    categoria > general; dos al mismo nivel = configuracion ambigua) o la
    politica; su tasa sale de la matriz de su promocion si la promocion
    tiene matriz propia, si no de la de la politica (S15, S19);
  - inicial minima = suma de monto x % de cada linea; plazo maximo = el
    menor; tasa = promedio ponderado por monto, half-up a 6 decimales;
  - el tope del cliente (manual o de categoria), la antiguedad y la capacidad son
    limites sin excepcion;
    la mora admite excepcion; el historial de 12 meses define la banda de tasa.
No lanza errores de negocio: P_MOTIVO contiene rechazos absolutos y
P_MOTIVO_EXCEPCION identifica un caso que requiere autorizacion.
*/
DROP PROCEDURE IF EXISTS 45_SP_CONDICIONES_CREDITO //
CREATE PROCEDURE 45_SP_CONDICIONES_CREDITO(
    IN P_ID_CLIENTE INT,
    IN P_INICIAL DECIMAL(12, 2),
    IN P_PLAZO INT,
    IN P_FRECUENCIA VARCHAR(10),
    IN P_FECHA DATE,
    OUT P_ID_POLITICA INT,
    OUT P_PRECIO DECIMAL(12, 2),
    OUT P_INICIAL_MINIMA DECIMAL(12, 2),
    OUT P_TASA DECIMAL(9, 6),
    OUT P_PLAZO_MAXIMO INT,
    OUT P_REQUIERE_APROBACION TINYINT,
    OUT P_PERFIL_RIESGO VARCHAR(16),
    OUT P_TASA_MINIMA DECIMAL(9, 6),
    OUT P_TASA_MAXIMA DECIMAL(9, 6),
    OUT P_CAPACIDAD_MENSUAL DECIMAL(12, 2),
    OUT P_MOTIVO_EXCEPCION VARCHAR(255),
    OUT P_MOTIVO VARCHAR(255)
)
proc_label: BEGIN
    DECLARE v_pol_inicial DECIMAL(5, 2);
    DECLARE v_pol_plazo INT;
    DECLARE v_limite DECIMAL(12, 2);
    DECLARE v_gracia INT;
    DECLARE v_incremento_puntos DECIMAL(9, 6);
    DECLARE v_categoria VARCHAR(16) DEFAULT NULL;
    DECLARE v_tope_cat DECIMAL(12, 2) DEFAULT NULL;
    DECLARE v_tope_manual DECIMAL(12, 2) DEFAULT NULL;
    DECLARE v_origen VARCHAR(16) DEFAULT NULL;
    DECLARE v_incremento_meses INT;
    DECLARE v_incremento DECIMAL(18, 6);
    DECLARE v_lineas INT DEFAULT 0;
    DECLARE v_producto VARCHAR(150);
    DECLARE v_deuda DECIMAL(14, 2) DEFAULT 0;
    DECLARE v_ingreso DECIMAL(12, 2) DEFAULT NULL;
    DECLARE v_inicio_empleo DATE DEFAULT NULL;
    DECLARE v_obligacion DECIMAL(14, 2) DEFAULT 0;
    DECLARE v_cuota_estimada DECIMAL(14, 2) DEFAULT 0;
    DECLARE v_tasa_mensual DECIMAL(20, 12) DEFAULT 0;
    DECLARE v_factor DECIMAL(30, 16) DEFAULT 1;
    DECLARE v_excepcion VARCHAR(255) DEFAULT NULL;

    SET P_ID_POLITICA = NULL, P_PRECIO = NULL, P_INICIAL_MINIMA = NULL, P_TASA = NULL,
        P_PLAZO_MAXIMO = NULL, P_REQUIERE_APROBACION = 0, P_PERFIL_RIESGO = NULL,
        P_TASA_MINIMA = NULL, P_TASA_MAXIMA = NULL, P_CAPACIDAD_MENSUAL = NULL,
        P_MOTIVO_EXCEPCION = NULL, P_MOTIVO = NULL;

    IF P_FRECUENCIA IS NOT NULL AND P_FRECUENCIA NOT IN ('MENSUAL', 'QUINCENAL') THEN
        SET P_MOTIVO = 'LA FRECUENCIA DEBE SER MENSUAL O QUINCENAL.';
        LEAVE proc_label;
    END IF;

    SELECT ID_POLITICA, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, DIAS_GRACIA,
           INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES
      INTO P_ID_POLITICA, v_pol_inicial, v_pol_plazo, v_limite, v_gracia,
           v_incremento_puntos, v_incremento_meses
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

    -- 2. Cliente y perfil privado.
    IF NOT EXISTS (SELECT 1 FROM CLIENTES WHERE ID_CLIENTE = P_ID_CLIENTE AND ESTADO = 'ACTIVO') THEN
        SET P_MOTIVO = 'EL CLIENTE NO EXISTE O ESTA INACTIVO.';
        LEAVE proc_label;
    END IF;
    IF (SELECT CEDULA FROM CLIENTES WHERE ID_CLIENTE = P_ID_CLIENTE) IS NULL THEN
        SET P_MOTIVO = 'EL CLIENTE NECESITA CEDULA PARA COMPRAR FIADO.';
        LEAVE proc_label;
    END IF;
    SELECT MAX(INGRESO_NETO_MENSUAL), MAX(FECHA_INICIO_EMPLEO)
      INTO v_ingreso, v_inicio_empleo
      FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = P_ID_CLIENTE;
    IF v_ingreso IS NULL OR v_inicio_empleo IS NULL THEN
        SET P_MOTIVO = 'EL CLIENTE NO TIENE PERFIL DE CREDITO COMPLETO.';
        LEAVE proc_label;
    END IF;

    -- 2026-12-25 S40: menos de seis meses no califica, sin excepcion.
    IF DATE_ADD(v_inicio_empleo, INTERVAL 6 MONTH) > P_FECHA THEN
        SET P_MOTIVO = 'EL CLIENTE TIENE MENOS DE 6 MESES EN SU EMPLEO ACTUAL: NO CALIFICA PARA VENTA FIADA.';
        LEAVE proc_label;
    END IF;

    -- 3. Tope del cliente (manual o de su categoria, topado al techo general): sin
    -- excepcion gerencial. Mismo calculo que 45_SP_MONTO_MAXIMO_FIAR (S4).
    CALL 45_SP_TOPE_CREDITO_CLIENTE(P_ID_CLIENTE, P_FECHA, v_categoria, v_tope_cat,
         v_tope_manual, v_origen, v_limite, v_deuda);
    IF v_deuda + (P_PRECIO - P_INICIAL) > v_limite THEN
        SET P_MOTIVO = CONCAT('SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: ',
                              GREATEST(v_limite - v_deuda, 0), ').');
        LEAVE proc_label;
    END IF;

    -- 4. Regla de cada linea: la promocion vigente mas especifica o la politica.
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

    -- 5. Inicial minima y plazo maximo del contrato.
    SELECT SUM(ROUND(MONTO * INICIAL_PCT / 100, 2)), MIN(PLAZO_MAX)
      INTO P_INICIAL_MINIMA, P_PLAZO_MAXIMO
      FROM TMP_CREDITO_LINEAS;
    IF P_INICIAL < P_INICIAL_MINIMA THEN
        SET P_MOTIVO = CONCAT('LA INICIAL MINIMA ES ', P_INICIAL_MINIMA, '.');
        LEAVE proc_label;
    END IF;
    IF P_PLAZO > P_PLAZO_MAXIMO THEN
        SET P_MOTIVO = CONCAT('EL PLAZO MAXIMO ES ', P_PLAZO_MAXIMO, ' MESES.');
        LEAVE proc_label;
    END IF;

    -- 6. Tasa base por linea; las bandas se aplican a su promedio ponderado.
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

    -- 7. Categoria: la calcula 45_SP_TOPE_CREDITO_CLIENTE en el paso 3 (historial de 12
    -- meses, S35). De ella salen la banda de tasa y el tope.
    SET P_PERFIL_RIESGO = v_categoria;
    SET P_TASA_MINIMA = CASE P_PERFIL_RIESGO
        WHEN 'FAVORABLE' THEN GREATEST(P_TASA - 4.000000, 0.000000)
        WHEN 'ELEVADO' THEN P_TASA
        ELSE GREATEST(P_TASA - 3.000000, 0.000000) END;
    SET P_TASA_MAXIMA = P_TASA + CASE P_PERFIL_RIESGO
        WHEN 'FAVORABLE' THEN 2.000000
        ELSE 5.000000 END;
    -- S29: sumar al final conserva el minimo base truncado a cero. Las tasas
    -- son DECIMAL(9,6): el resultado se topa en 999.999999 para no desbordar.
    SET v_incremento = ((P_PLAZO - 1) DIV v_incremento_meses) * v_incremento_puntos;
    SET P_TASA = LEAST(P_TASA + v_incremento, 999.999999),
        P_TASA_MINIMA = LEAST(P_TASA_MINIMA + v_incremento, 999.999999),
        P_TASA_MAXIMA = LEAST(P_TASA_MAXIMA + v_incremento, 999.999999);

    -- 8. Capacidad mensual conservadora: 30% neto menos la mayor obligacion
    -- mensual activa dentro del plazo solicitado.
    SELECT IFNULL(MAX(M.TOTAL_MENSUAL), 0) INTO v_obligacion
      FROM (
          -- S34: lo vencido (capital, interes y mora pendientes) cuenta en el mes actual.
          SELECT YEAR(GREATEST(C.VENCIMIENTO, P_FECHA)) AS ANO, MONTH(GREATEST(C.VENCIMIENTO, P_FECHA)) AS MES,
                 SUM(GREATEST(C.CAPITAL + C.INTERES - IFNULL(PG.PAGADO, 0), 0)
                     + IFNULL(VS.PENDIENTE_MORA, 0)) AS TOTAL_MENSUAL
            FROM CUOTAS C
            JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
            LEFT JOIN (
                SELECT A.ID_CUOTA,
                       SUM(A.CAPITAL_APLICADO + A.INTERES_APLICADO) AS PAGADO
                  FROM APLICACIONES_PAGO A
                  JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
                 GROUP BY A.ID_CUOTA
            ) PG ON PG.ID_CUOTA = C.ID_CUOTA
            LEFT JOIN VW_CUOTA_SALDO VS ON VS.ID_CUOTA = C.ID_CUOTA
           WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO = 'ACTIVO'
             AND C.ESTADO <> 'PAGADA'
             AND C.VENCIMIENTO <= DATE_ADD(P_FECHA, INTERVAL P_PLAZO MONTH)
           GROUP BY YEAR(GREATEST(C.VENCIMIENTO, P_FECHA)), MONTH(GREATEST(C.VENCIMIENTO, P_FECHA))
      ) M;
    SET P_CAPACIDAD_MENSUAL = GREATEST(ROUND(v_ingreso * 0.30, 2) - v_obligacion, 0);
    IF P_FRECUENCIA = 'QUINCENAL' THEN
        SET v_tasa_mensual = P_TASA / 2400;
        IF v_tasa_mensual = 0 THEN
            SET v_cuota_estimada = ROUND(2 * ROUND((P_PRECIO - P_INICIAL) / (2 * P_PLAZO), 2), 2);
        ELSE
            SET v_factor = POW(1 + v_tasa_mensual, 2 * P_PLAZO);
            SET v_cuota_estimada = ROUND(2 * ROUND((P_PRECIO - P_INICIAL) * v_tasa_mensual * v_factor / (v_factor - 1), 2), 2);
        END IF;
    ELSE
        SET v_tasa_mensual = P_TASA / 1200;
        IF v_tasa_mensual = 0 THEN
            SET v_cuota_estimada = ROUND((P_PRECIO - P_INICIAL) / P_PLAZO, 2);
        ELSE
            SET v_factor = POW(1 + v_tasa_mensual, P_PLAZO);
            SET v_cuota_estimada = ROUND((P_PRECIO - P_INICIAL) * v_tasa_mensual * v_factor / (v_factor - 1), 2);
        END IF;
    END IF;

    -- 9. Los riesgos personales piden excepcion (nunca amplian el tope global).
    IF EXISTS (
        SELECT 1 FROM CUOTAS C
          JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
         WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO = 'ACTIVO'
           AND C.ESTADO <> 'PAGADA'
           AND C.VENCIMIENTO + INTERVAL v_gracia DAY < P_FECHA
    ) THEN
        SET v_excepcion = CONCAT_WS('; ', v_excepcion, 'EL CLIENTE TIENE CUOTAS VENCIDAS.');
    END IF;
    -- S24: pasar la capacidad no es una excepcion gerencial: se rechaza y el
    -- vendedor ajusta inicial o plazo.
    IF v_cuota_estimada > P_CAPACIDAD_MENSUAL AND P_MOTIVO IS NULL THEN
        SET P_MOTIVO = CONCAT('LA CUOTA ESTIMADA (RD$', v_cuota_estimada,
            ') SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD$', P_CAPACIDAD_MENSUAL,
            '). AUMENTE LA INICIAL O EL PLAZO.');
    END IF;
    IF v_excepcion IS NOT NULL THEN
        SET P_REQUIERE_APROBACION = 1;
        SET P_MOTIVO_EXCEPCION = CONCAT('REQUIERE EXCEPCION: ', v_excepcion);
    END IF;
END //

DELIMITER ;

-- (e) Permisos de las rutinas nuevas (las mismas filas que db/mapear-permisos.sql).
INSERT INTO PERMISO_POR_RUTINA (RUTINA, PERMISO, EXIGIR)
SELECT R.ROUTINE_NAME, 'CREDITO_POLITICAS', 1
  FROM information_schema.ROUTINES R
 WHERE R.ROUTINE_SCHEMA = DATABASE() AND R.ROUTINE_TYPE = 'PROCEDURE'
   AND R.ROUTINE_NAME = '45_SP_FIJAR_TOPE_CREDITO_CLIENTE'
ON DUPLICATE KEY UPDATE PERMISO = VALUES(PERMISO), EXIGIR = VALUES(EXIGIR);
INSERT INTO PERMISO_POR_RUTINA (RUTINA, PERMISO, EXIGIR)
SELECT R.ROUTINE_NAME, 'CREDITO_VENDER', 0
  FROM information_schema.ROUTINES R
 WHERE R.ROUTINE_SCHEMA = DATABASE() AND R.ROUTINE_TYPE = 'PROCEDURE'
   AND R.ROUTINE_NAME = '45_SP_TOPE_CREDITO_CLIENTE'
ON DUPLICATE KEY UPDATE PERMISO = VALUES(PERMISO);
