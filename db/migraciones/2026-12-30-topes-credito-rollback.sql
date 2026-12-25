-- 2026-12-30 (topes de credito): VUELTA ATRAS de 2026-12-30-topes-credito.sql.
-- Re-ejecutable: sobre una base ya revertida no cambia nada (todo con guardas).
-- Se NIEGA si hay topes manuales guardados: quitarlos es una decision del propietario,
-- con respaldo externo (mismo criterio que 2026-12-19-credito-perfil-rollback.sql).
-- Restaura los cuerpos anteriores de 45_SP_CONDICIONES_CREDITO y 45_SP_MONTO_MAXIMO_FIAR
-- (tomados de git, commit 2ba1bf0: la version que tenia produccion antes de T1), quita las
-- rutinas nuevas y sus permisos de rutina, los CHECK/FK y las columnas.
-- Despues de revertir (igual que los demas rollbacks de credito):
--   python3 db/injectar-guardas.py <DB> --aplicar   (los cuerpos restaurados vienen de git,
--                                                    sin la CALL SP_EXIGIR_PERMISO que inyecta)
--   bash db/aplicar-grants.sh <DB>                   (con el db/grant-minimos.sql de la version
--                                                    anterior: la app vieja no llama
--                                                    45_SP_FIJAR_TOPE_CREDITO_CLIENTE)
-- Para volver atras en produccion, el camino ensayado es el plan B del pase (restaurar el
-- respaldo y los grants guardados), no este archivo.
SET NAMES utf8mb4;

-- 0. Negarse si hay topes manuales guardados.
SET @tiene_col_topes = (SELECT COUNT(*) FROM information_schema.COLUMNS
                         WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PERFIL_CREDITO_CLIENTE'
                           AND COLUMN_NAME = 'TOPE_MANUAL');
SET @sql_topes_n = IF(@tiene_col_topes = 1,
    'SELECT COUNT(*) INTO @n_topes FROM PERFIL_CREDITO_CLIENTE WHERE TOPE_MANUAL IS NOT NULL',
    'SET @n_topes = 0');
PREPARE st_topes_n FROM @sql_topes_n;
EXECUTE st_topes_n;
DEALLOCATE PREPARE st_topes_n;

DELIMITER //
BEGIN NOT ATOMIC
    IF IFNULL(@n_topes, 0) > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: HAY TOPES MANUALES GUARDADOS; NO SE REVIERTE SIN DECISION DEL PROPIETARIO.';
    END IF;
END //
DELIMITER ;

-- 1. Cuerpos anteriores (antes de T1), tomados de git: se restauran tal cual.
DELIMITER //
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
           v_motivo AS MOTIVO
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
  - el tope global, la antiguedad y la capacidad son limites sin excepcion;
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
    DECLARE v_incremento_meses INT;
    DECLARE v_incremento DECIMAL(18, 6);
    DECLARE v_lineas INT DEFAULT 0;
    DECLARE v_producto VARCHAR(150);
    DECLARE v_deuda DECIMAL(14, 2) DEFAULT 0;
    DECLARE v_ingreso DECIMAL(12, 2) DEFAULT NULL;
    DECLARE v_inicio_empleo DATE DEFAULT NULL;
    DECLARE v_tarde TINYINT DEFAULT 0;
    DECLARE v_historia_buena TINYINT DEFAULT 0;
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
    SET v_limite = LEAST(IFNULL(v_limite, 100000.00), 100000.00);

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

    -- 3. Limite absoluto global, sin excepcion gerencial.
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

    -- 7. Historial movil de 12 meses: una mora pagada fuera de gracia prevalece;
    -- sin historial positivo se conserva la banda estandar.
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
    -- S35: FAVORABLE solo con un contrato LIQUIDADO, con pagos dentro de los
    -- ultimos 12 meses, cuyas cuotas se cubrieron todas dentro de la gracia.
    -- Una cuota suelta a tiempo en un contrato activo no alcanza.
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
    SET P_PERFIL_RIESGO = CASE WHEN v_tarde = 1 THEN 'ELEVADO'
                               WHEN v_historia_buena = 1 THEN 'FAVORABLE'
                               ELSE 'ESTANDAR' END;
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


-- 2. Quitar las rutinas nuevas y sus permisos de rutina.
DROP PROCEDURE IF EXISTS 45_SP_FIJAR_TOPE_CREDITO_CLIENTE //
DROP PROCEDURE IF EXISTS 45_SP_TOPE_CREDITO_CLIENTE //
DELIMITER ;

DELETE FROM PERMISO_POR_RUTINA
 WHERE RUTINA IN ('45_SP_FIJAR_TOPE_CREDITO_CLIENTE', '45_SP_TOPE_CREDITO_CLIENTE');

-- 3. CHECK, FK y columnas nuevas: solo si existen (re-ejecutable). Se suelta antes la
-- restriccion que la columna usa.
DELIMITER //
DROP PROCEDURE IF EXISTS TMP_TOPES_DROP_CHECK //
CREATE PROCEDURE TMP_TOPES_DROP_CHECK(IN P_TABLA VARCHAR(64), IN P_NOMBRE VARCHAR(64))
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.CHECK_CONSTRAINTS
                WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = P_TABLA
                  AND CONSTRAINT_NAME = P_NOMBRE) THEN
        SET @sql_topes_d = CONCAT('ALTER TABLE `', P_TABLA, '` DROP CONSTRAINT `', P_NOMBRE, '`');
        PREPARE st_topes_d FROM @sql_topes_d;
        EXECUTE st_topes_d;
        DEALLOCATE PREPARE st_topes_d;
    END IF;
END //
DELIMITER ;

CALL TMP_TOPES_DROP_CHECK('PERFIL_CREDITO_CLIENTE', 'CK_PERFIL_TOPE_MOTIVO');
CALL TMP_TOPES_DROP_CHECK('PERFIL_CREDITO_CLIENTE', 'CK_PERFIL_TOPE_MANUAL');
CALL TMP_TOPES_DROP_CHECK('POLITICAS_CREDITO', 'CK_POLITICA_TOPE_ELEVADO');
CALL TMP_TOPES_DROP_CHECK('POLITICAS_CREDITO', 'CK_POLITICA_TOPE_ESTANDAR');
CALL TMP_TOPES_DROP_CHECK('POLITICAS_CREDITO', 'CK_POLITICA_TOPE_FAVORABLE');
DROP PROCEDURE IF EXISTS TMP_TOPES_DROP_CHECK;

SET @fk_topes_d = IF((SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS
                       WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PERFIL_CREDITO_CLIENTE'
                         AND CONSTRAINT_NAME = 'FK_PERFIL_TOPE_EMPLEADO') = 1,
    'ALTER TABLE PERFIL_CREDITO_CLIENTE DROP FOREIGN KEY FK_PERFIL_TOPE_EMPLEADO',
    'DO 0');
PREPARE st_fk_topes_d FROM @fk_topes_d;
EXECUTE st_fk_topes_d;
DEALLOCATE PREPARE st_fk_topes_d;

ALTER TABLE PERFIL_CREDITO_CLIENTE
    DROP COLUMN IF EXISTS TOPE_MANUAL_FECHA,
    DROP COLUMN IF EXISTS TOPE_MANUAL_EMPLEADO,
    DROP COLUMN IF EXISTS TOPE_MANUAL_MOTIVO,
    DROP COLUMN IF EXISTS TOPE_MANUAL;
ALTER TABLE POLITICAS_CREDITO
    DROP COLUMN IF EXISTS TOPE_ELEVADO,
    DROP COLUMN IF EXISTS TOPE_ESTANDAR,
    DROP COLUMN IF EXISTS TOPE_FAVORABLE;
