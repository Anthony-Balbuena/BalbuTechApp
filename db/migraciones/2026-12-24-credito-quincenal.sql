-- T8a S33: aplicar; aplicar manualmente a una base existente; repetible.
-- La estimacion de capacidad respeta la frecuencia de la cotizacion.
-- Despues de aplicar o revertir:
--   python3 db/injectar-guardas.py <DB> --aplicar
--   bash db/aplicar-grants.sh <DB>
--   bash db/verificar-esquema.sh
SET NAMES utf8mb4;
DELIMITER //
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
    SELECT EXISTS (
        SELECT 1 FROM (
            SELECT C.ID_CUOTA, C.CAPITAL, C.VENCIMIENTO,
                   SUM(A.CAPITAL_APLICADO) AS CAPITAL_PAGADO, MAX(PG.FECHA) AS ULTIMO_PAGO
              FROM APLICACIONES_PAGO A
              JOIN PAGOS PG ON PG.ID_PAGO = A.ID_PAGO AND PG.ESTADO = 'ACTIVO'
              JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA
              JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
             WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO IN ('ACTIVO', 'LIQUIDADO')
               AND PG.FECHA >= DATE_SUB(P_FECHA, INTERVAL 12 MONTH)
               AND PG.FECHA < DATE_ADD(P_FECHA, INTERVAL 1 DAY)
             GROUP BY C.ID_CUOTA, C.CAPITAL, C.VENCIMIENTO
            HAVING CAPITAL_PAGADO >= C.CAPITAL
               AND DATE(ULTIMO_PAGO) <= DATE_ADD(C.VENCIMIENTO, INTERVAL v_gracia DAY)
        ) H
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
          SELECT YEAR(C.VENCIMIENTO) AS ANO, MONTH(C.VENCIMIENTO) AS MES,
                 SUM(GREATEST(C.CAPITAL + C.INTERES - IFNULL(PG.PAGADO, 0), 0)) AS TOTAL_MENSUAL
            FROM CUOTAS C
            JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
            LEFT JOIN (
                SELECT A.ID_CUOTA,
                       SUM(A.CAPITAL_APLICADO + A.INTERES_APLICADO) AS PAGADO
                  FROM APLICACIONES_PAGO A
                  JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO AND P.ESTADO = 'ACTIVO'
                 GROUP BY A.ID_CUOTA
            ) PG ON PG.ID_CUOTA = C.ID_CUOTA
           WHERE F.ID_CLIENTE = P_ID_CLIENTE AND F.ESTADO = 'ACTIVO'
             AND C.ESTADO <> 'PAGADA'
             AND C.VENCIMIENTO BETWEEN P_FECHA AND DATE_ADD(P_FECHA, INTERVAL P_PLAZO MONTH)
           GROUP BY YEAR(C.VENCIMIENTO), MONTH(C.VENCIMIENTO)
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
    IF DATE_ADD(v_inicio_empleo, INTERVAL 6 MONTH) > P_FECHA THEN
        SET v_excepcion = CONCAT_WS('; ', v_excepcion, 'EL EMPLEO NO ALCANZA SEIS MESES.');
    END IF;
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

DROP PROCEDURE IF EXISTS 45_SP_COTIZAR_FINANCIAMIENTO //
CREATE PROCEDURE 45_SP_COTIZAR_FINANCIAMIENTO(
    IN P_LINEAS LONGTEXT,
    IN P_ID_CLIENTE INT,
    IN P_INICIAL DECIMAL(12, 2),
    IN P_PLAZO INT,
    IN P_FRECUENCIA VARCHAR(10)
)
BEGIN
    DECLARE v_pol INT;
    DECLARE v_precio DECIMAL(12, 2);
    DECLARE v_inicial_min DECIMAL(12, 2);
    DECLARE v_tasa DECIMAL(9, 6);
    DECLARE v_plazo_max INT;
    DECLARE v_requiere TINYINT;
    DECLARE v_riesgo VARCHAR(16);
    DECLARE v_tasa_min DECIMAL(9, 6);
    DECLARE v_tasa_max DECIMAL(9, 6);
    DECLARE v_capacidad DECIMAL(12, 2);
    DECLARE v_motivo_excepcion VARCHAR(255);
    DECLARE v_motivo VARCHAR(255);

    IF P_LINEAS IS NULL OR NOT JSON_VALID(P_LINEAS) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LAS LINEAS DEBEN SER UN JSON VALIDO.';
    END IF;

    DROP TEMPORARY TABLE IF EXISTS TMP_CREDITO_LINEAS;
    CREATE TEMPORARY TABLE TMP_CREDITO_LINEAS (
        ID_DETALLE_VENTA INT NULL, ID_PRODUCTO INT NULL, ID_CATEGORIA INT NULL,
        MONTO DECIMAL(12, 2) NULL, NIVEL INT NULL, CANT INT NULL, ID_PROMOCION INT NULL,
        MATRIZ_PROMO TINYINT NOT NULL DEFAULT 0, INICIAL_PCT DECIMAL(5, 2) NULL,
        PLAZO_MAX INT NULL, ID_TASA INT NULL, TASA DECIMAL(9, 6) NULL
    );
    INSERT INTO TMP_CREDITO_LINEAS (ID_PRODUCTO, MONTO)
    SELECT J.PRODUCTO, J.MONTO
      FROM JSON_TABLE(P_LINEAS, '$[*]' COLUMNS (
               PRODUCTO INT PATH '$.producto',
               MONTO DECIMAL(12, 2) PATH '$.monto')) J;
    IF EXISTS (SELECT 1 FROM TMP_CREDITO_LINEAS L
                LEFT JOIN PRODUCTOS P ON P.ID_PRODUCTO = L.ID_PRODUCTO
               WHERE P.ID_PRODUCTO IS NULL OR L.MONTO IS NULL OR L.MONTO <= 0) THEN
        DROP TEMPORARY TABLE IF EXISTS TMP_CREDITO_LINEAS;
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: CADA LINEA NECESITA UN PRODUCTO EXISTENTE Y UN MONTO MAYOR QUE CERO.';
    END IF;

    CALL 45_SP_CONDICIONES_CREDITO(P_ID_CLIENTE, P_INICIAL, P_PLAZO, P_FRECUENCIA, CURDATE(),
         v_pol, v_precio, v_inicial_min, v_tasa, v_plazo_max, v_requiere,
         v_riesgo, v_tasa_min, v_tasa_max, v_capacidad, v_motivo_excepcion, v_motivo);
    DROP TEMPORARY TABLE IF EXISTS TMP_CREDITO_LINEAS;

    SELECT IF(v_motivo IS NULL, 'OK', 'NO_FINANCIABLE') AS ESTADO,
           IF(v_motivo IS NULL, v_motivo_excepcion, v_motivo) AS MOTIVO,
           v_precio AS PRECIO_TOTAL,
           v_inicial_min AS INICIAL_MINIMA,
           v_precio - P_INICIAL AS CAPITAL,
           v_tasa AS TASA_ANUAL,
           v_plazo_max AS PLAZO_MAXIMO,
           v_requiere AS REQUIERE_APROBACION;
END //

DROP PROCEDURE IF EXISTS 45_SP_EVALUAR_TASA_CANDIDATA //
CREATE PROCEDURE 45_SP_EVALUAR_TASA_CANDIDATA(
    IN P_LINEAS LONGTEXT,
    IN P_ID_CLIENTE INT,
    IN P_INICIAL DECIMAL(12, 2),
    IN P_PLAZO INT,
    IN P_FRECUENCIA VARCHAR(10),
    IN P_TASA_CANDIDATA DECIMAL(9, 6)
)
BEGIN
    DECLARE v_pol INT;
    DECLARE v_precio DECIMAL(12, 2);
    DECLARE v_inicial_min DECIMAL(12, 2);
    DECLARE v_tasa DECIMAL(9, 6);
    DECLARE v_plazo_max INT;
    DECLARE v_requiere TINYINT;
    DECLARE v_riesgo VARCHAR(16);
    DECLARE v_tasa_min DECIMAL(9, 6);
    DECLARE v_tasa_max DECIMAL(9, 6);
    DECLARE v_capacidad DECIMAL(12, 2);
    DECLARE v_motivo_excepcion VARCHAR(255);
    DECLARE v_motivo VARCHAR(255);
    DECLARE v_resultado VARCHAR(16);
    DECLARE v_mensaje VARCHAR(255);
    DECLARE v_tasa_periodica DECIMAL(14, 10);
    DECLARE v_cuota_periodica DECIMAL(14, 2);
    DECLARE v_cuota_candidata DECIMAL(14, 2);
    DECLARE v_periodos INT;
    DECLARE v_multiplicador DECIMAL(2, 0);

    IF P_FRECUENCIA IS NULL OR P_FRECUENCIA NOT IN ('MENSUAL', 'QUINCENAL') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA FRECUENCIA DEBE SER MENSUAL O QUINCENAL.';
    END IF;
    IF P_LINEAS IS NULL OR NOT JSON_VALID(P_LINEAS) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LAS LINEAS DEBEN SER UN JSON VALIDO.';
    END IF;

    DROP TEMPORARY TABLE IF EXISTS TMP_CREDITO_LINEAS;
    CREATE TEMPORARY TABLE TMP_CREDITO_LINEAS (
        ID_DETALLE_VENTA INT NULL, ID_PRODUCTO INT NULL, ID_CATEGORIA INT NULL,
        MONTO DECIMAL(12, 2) NULL, NIVEL INT NULL, CANT INT NULL, ID_PROMOCION INT NULL,
        MATRIZ_PROMO TINYINT NOT NULL DEFAULT 0, INICIAL_PCT DECIMAL(5, 2) NULL,
        PLAZO_MAX INT NULL, ID_TASA INT NULL, TASA DECIMAL(9, 6) NULL
    );
    INSERT INTO TMP_CREDITO_LINEAS (ID_PRODUCTO, MONTO)
    SELECT J.PRODUCTO, J.MONTO
      FROM JSON_TABLE(P_LINEAS, '$[*]' COLUMNS (
               PRODUCTO INT PATH '$.producto',
               MONTO DECIMAL(12, 2) PATH '$.monto')) J;
    IF EXISTS (SELECT 1 FROM TMP_CREDITO_LINEAS L
                LEFT JOIN PRODUCTOS P ON P.ID_PRODUCTO = L.ID_PRODUCTO
               WHERE P.ID_PRODUCTO IS NULL OR L.MONTO IS NULL OR L.MONTO <= 0) THEN
        DROP TEMPORARY TABLE IF EXISTS TMP_CREDITO_LINEAS;
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: CADA LINEA NECESITA UN PRODUCTO EXISTENTE Y UN MONTO MAYOR QUE CERO.';
    END IF;

    CALL 45_SP_CONDICIONES_CREDITO(P_ID_CLIENTE, P_INICIAL, P_PLAZO, P_FRECUENCIA, CURDATE(),
         v_pol, v_precio, v_inicial_min, v_tasa, v_plazo_max, v_requiere,
         v_riesgo, v_tasa_min, v_tasa_max, v_capacidad, v_motivo_excepcion, v_motivo);
    -- La capacidad se juzga con la cuota de la tasa candidata, no la recomendada.
    IF v_motivo LIKE 'LA CUOTA ESTIMADA (RD$%' THEN
        SET v_motivo = NULL;
    END IF;
    DROP TEMPORARY TABLE IF EXISTS TMP_CREDITO_LINEAS;

    IF v_motivo IS NOT NULL THEN
        SET v_resultado = 'NO_APLICA';
        SET v_mensaje = v_motivo;
    ELSEIF P_TASA_CANDIDATA IS NULL OR P_TASA_CANDIDATA < v_tasa_min OR P_TASA_CANDIDATA > v_tasa_max THEN
        SET v_resultado = 'NO_APLICA';
        SET v_mensaje = 'EL CLIENTE NO APLICA PARA ESA TASA; USE LA RECOMENDADA O PRUEBE OTRA DENTRO DE LA BANDA.';
    ELSE
        IF P_FRECUENCIA = 'QUINCENAL' THEN
            SET v_periodos = P_PLAZO * 2;
            SET v_tasa_periodica = P_TASA_CANDIDATA / 2400;
            SET v_multiplicador = 2;
        ELSE
            SET v_periodos = P_PLAZO;
            SET v_tasa_periodica = P_TASA_CANDIDATA / 1200;
            SET v_multiplicador = 1;
        END IF;
        IF v_tasa_periodica = 0 THEN
            -- S33: como la cotizacion, se redondea cada cuota antes de multiplicar.
            SET v_cuota_candidata = ROUND(ROUND((v_precio - P_INICIAL) / v_periodos, 2) * v_multiplicador, 2);
        ELSE
            SET v_cuota_periodica = ROUND(
                (v_precio - P_INICIAL) * v_tasa_periodica /
                (1 - POW(1 + v_tasa_periodica, -v_periodos)), 2);
            SET v_cuota_candidata = ROUND(v_cuota_periodica * v_multiplicador, 2);
        END IF;
        IF v_cuota_candidata > v_capacidad THEN
            SET v_resultado = 'NO_APLICA';
            SET v_mensaje = CONCAT('LA CUOTA ESTIMADA (RD$', v_cuota_candidata,
                ') SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD$', v_capacidad,
                '). AUMENTE LA INICIAL O EL PLAZO.');
        ELSE
            SET v_resultado = 'APLICA';
            SET v_mensaje = NULL;
        END IF;
    END IF;

    SELECT v_resultado AS RESULTADO, v_mensaje AS MOTIVO,
           v_riesgo AS PERFIL_RIESGO, v_tasa AS TASA_RECOMENDADA,
           v_tasa_min AS TASA_MINIMA, v_tasa_max AS TASA_MAXIMA,
           v_capacidad AS CAPACIDAD_MENSUAL, v_requiere AS REQUIERE_APROBACION,
           v_motivo_excepcion AS MOTIVO_EXCEPCION;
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

    CALL 45_SP_CONDICIONES_CREDITO(v_cliente, P_INICIAL, P_PLAZO, P_FRECUENCIA, CURDATE(),
         v_pol, v_precio, v_inicial_min, v_tasa, v_plazo_max, v_requiere,
         v_riesgo, v_tasa_min, v_tasa_max, v_capacidad, v_motivo_excepcion, v_motivo);
    -- S24: la capacidad se revisa abajo con las cuotas reales del contrato.
    IF v_motivo LIKE 'LA CUOTA ESTIMADA (RD$%' THEN
        SET v_motivo = NULL;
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
    -- S24: ni con autorizacion gerencial se pasa la capacidad.
    IF v_sobre_capacidad > 0 THEN
        SET v_msg = CONCAT('ERROR: LA CUOTA ESTIMADA SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD$',
            v_capacidad, '). AUMENTE LA INICIAL O EL PLAZO.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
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
