-- T7b S27: aplicar; aplicar manualmente a una base existente; repetible.
-- 45_SP_MONTO_MAXIMO_FIAR dice cuanto se le puede fiar al cliente al guardar su
-- perfil (redondeado hacia abajo a 500). Exige CREDITO_VENDER (perfil sensible).
-- Despues de aplicar o revertir:
--   python3 db/injectar-guardas.py <DB> --aplicar
--   bash db/aplicar-grants.sh <DB>
--   bash db/verificar-esquema.sh
SET NAMES utf8mb4;
DELIMITER //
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
    DECLARE v_deuda DECIMAL(14, 2) DEFAULT 0;
    DECLARE v_obligacion DECIMAL(14, 2) DEFAULT 0;
    DECLARE v_capacidad DECIMAL(14, 2) DEFAULT NULL;
    DECLARE v_disponible DECIMAL(14, 2) DEFAULT NULL;
    DECLARE v_tasa DECIMAL(9, 6) DEFAULT NULL;
    DECLARE v_r DOUBLE;
    DECLARE v_capital DECIMAL(14, 2) DEFAULT NULL;
    DECLARE v_monto DECIMAL(14, 2) DEFAULT NULL;
    DECLARE v_motivo VARCHAR(255) DEFAULT NULL;

    CALL SP_EXIGIR_PERMISO('45_SP_MONTO_MAXIMO_FIAR');

    IF P_ID_CLIENTE IS NULL OR NOT EXISTS (
        SELECT 1 FROM CLIENTES WHERE ID_CLIENTE = P_ID_CLIENTE AND ESTADO = 'ACTIVO') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CLIENTE NO EXISTE O ESTA INACTIVO.';
    END IF;

    SELECT ID_POLITICA, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE,
           INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES
      INTO v_pol, v_pol_inicial, v_plazo, v_limite, v_puntos, v_meses
      FROM POLITICAS_CREDITO WHERE VIGENTE = 1;
    SELECT MAX(INGRESO_NETO_MENSUAL) INTO v_ingreso
      FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = P_ID_CLIENTE;

    IF v_pol IS NULL THEN
        SET v_motivo = 'NO HAY UNA POLITICA DE CREDITO VIGENTE.';
    ELSEIF v_ingreso IS NULL THEN
        SET v_motivo = 'EL CLIENTE NO TIENE PERFIL DE CREDITO COMPLETO.';
    ELSE
        -- Mismo limite y misma deuda que 45_SP_CONDICIONES_CREDITO (paso 3).
        SET v_limite = LEAST(IFNULL(v_limite, 100000.00), 100000.00);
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
        -- Nunca mas que el limite (deuda negativa por redondeos o pagos de mas) ni menos que 0.
        SET v_disponible = LEAST(GREATEST(v_limite - v_deuda, 0), v_limite);

        -- Misma capacidad que el paso 8, sobre el plazo maximo.
        SELECT IFNULL(MAX(M.TOTAL_MENSUAL), 0) INTO v_obligacion
          FROM (
              SELECT SUM(GREATEST(C.CAPITAL + C.INTERES - IFNULL(PG.PAGADO, 0), 0)) AS TOTAL_MENSUAL
                FROM CUOTAS C
                JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
                LEFT JOIN (
                    SELECT A.ID_CUOTA, SUM(A.CAPITAL_APLICADO + A.INTERES_APLICADO) AS PAGADO
                      FROM APLICACIONES_PAGO A
                      JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
                     GROUP BY A.ID_CUOTA
                ) PG ON PG.ID_CUOTA = C.ID_CUOTA
               WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO = 'ACTIVO'
                 AND C.ESTADO <> 'PAGADA'
                 AND C.VENCIMIENTO BETWEEN CURDATE() AND DATE_ADD(CURDATE(), INTERVAL v_plazo MONTH)
               GROUP BY YEAR(C.VENCIMIENTO), MONTH(C.VENCIMIENTO)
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
           v_motivo AS MOTIVO
      FROM CLIENTES C WHERE C.ID_CLIENTE = P_ID_CLIENTE;
END //
DELIMITER ;
INSERT INTO PERMISO_POR_RUTINA (RUTINA, PERMISO, EXIGIR)
SELECT R.ROUTINE_NAME, 'CREDITO_VENDER', 1
  FROM information_schema.ROUTINES R
 WHERE R.ROUTINE_SCHEMA = DATABASE() AND R.ROUTINE_TYPE = 'PROCEDURE'
   AND R.ROUTINE_NAME = '45_SP_MONTO_MAXIMO_FIAR'
ON DUPLICATE KEY UPDATE PERMISO = VALUES(PERMISO), EXIGIR = VALUES(EXIGIR);
