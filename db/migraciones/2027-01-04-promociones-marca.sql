-- 2027-01-04 promociones por marca. Aplicar solo con respaldo y en el destino autorizado.
SET NAMES utf8mb4;
SET @existe_marca = (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND COLUMN_NAME = 'ID_MARCA');
-- Verificar el esquema ya aplicado antes de tocar rutinas o permisos.
SET @col_marca_ok = (SELECT COUNT(*) FROM information_schema.COLUMNS
 WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND COLUMN_NAME = 'ID_MARCA'
   AND DATA_TYPE = 'int' AND IS_NULLABLE = 'YES' AND COLUMN_TYPE NOT LIKE '%unsigned%');
SET @check_type_ok = (SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS
 WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO'
   AND CONSTRAINT_NAME = 'CK_PROMOCION_ALCANCE' AND CONSTRAINT_TYPE = 'CHECK');
SET @check_marca_ok = (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS
 WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO'
   AND CONSTRAINT_NAME = 'CK_PROMOCION_ALCANCE'
   AND LOWER(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CHECK_CLAUSE,
       '`', ''), '(', ''), ')', ''), ' ', ''), CHAR(13), ''), CHAR(10), ''), CHAR(9), ''))
       = 'id_categoriaisnotnull+id_productoisnotnull+id_marcaisnotnull<=1');
SET @fk_marca_ok = (SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS
 WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO'
   AND CONSTRAINT_NAME = 'FK_PROMOCION_MARCA' AND CONSTRAINT_TYPE = 'FOREIGN KEY');
SET @fk_marca_columnas = (SELECT COUNT(*) FROM information_schema.KEY_COLUMN_USAGE
 WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO'
   AND CONSTRAINT_NAME = 'FK_PROMOCION_MARCA');
SET @fk_marca_destino = (SELECT COUNT(*) FROM information_schema.KEY_COLUMN_USAGE
 WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO'
   AND CONSTRAINT_NAME = 'FK_PROMOCION_MARCA' AND COLUMN_NAME = 'ID_MARCA'
   AND ORDINAL_POSITION = 1 AND POSITION_IN_UNIQUE_CONSTRAINT = 1
   AND REFERENCED_TABLE_SCHEMA = DATABASE() AND REFERENCED_TABLE_NAME = 'MARCAS'
   AND REFERENCED_COLUMN_NAME = 'ID_MARCA');
SET @fk_marca_acciones = (SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS
 WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO'
   AND CONSTRAINT_NAME = 'FK_PROMOCION_MARCA' AND UPDATE_RULE = 'RESTRICT' AND DELETE_RULE = 'RESTRICT');
DELIMITER //
BEGIN NOT ATOMIC
 IF @existe_marca > 0 AND (@col_marca_ok <> 1 OR @check_type_ok <> 1 OR @check_marca_ok <> 1
                            OR @fk_marca_ok <> 1 OR @fk_marca_columnas <> 1
                            OR @fk_marca_destino <> 1 OR @fk_marca_acciones <> 1) THEN
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESQUEMA DE PROMOCIONES POR MARCA INCOMPLETO O INCOMPATIBLE.';
 END IF;
END //
DELIMITER ;
SET @ddl_marca = IF(@existe_marca = 0,
 'ALTER TABLE PROMOCIONES_CREDITO ADD COLUMN ID_MARCA INT NULL, DROP CONSTRAINT CK_PROMOCION_ALCANCE, ADD CONSTRAINT CK_PROMOCION_ALCANCE CHECK ((ID_CATEGORIA IS NOT NULL) + (ID_PRODUCTO IS NOT NULL) + (ID_MARCA IS NOT NULL) <= 1), ADD CONSTRAINT FK_PROMOCION_MARCA FOREIGN KEY (ID_MARCA) REFERENCES MARCAS (ID_MARCA)', 'DO 0');
PREPARE st_marca FROM @ddl_marca;
EXECUTE st_marca;
DEALLOCATE PREPARE st_marca;

-- Rutinas compartidas: copias del modulo, incluida la creacion de sus tablas temporales.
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
    DECLARE v_capacidad_pct DECIMAL(5, 2) DEFAULT NULL;

    SET P_ID_POLITICA = NULL, P_PRECIO = NULL, P_INICIAL_MINIMA = NULL, P_TASA = NULL,
        P_PLAZO_MAXIMO = NULL, P_REQUIERE_APROBACION = 0, P_PERFIL_RIESGO = NULL,
        P_TASA_MINIMA = NULL, P_TASA_MAXIMA = NULL, P_CAPACIDAD_MENSUAL = NULL,
        P_MOTIVO_EXCEPCION = NULL, P_MOTIVO = NULL;

    IF P_FRECUENCIA IS NOT NULL AND P_FRECUENCIA NOT IN ('MENSUAL', 'QUINCENAL') THEN
        SET P_MOTIVO = 'LA FRECUENCIA DEBE SER MENSUAL O QUINCENAL.';
        LEAVE proc_label;
    END IF;

    SELECT ID_POLITICA, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, DIAS_GRACIA,
           INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES, CAPACIDAD_PCT
      INTO P_ID_POLITICA, v_pol_inicial, v_pol_plazo, v_limite, v_gracia,
           v_incremento_puntos, v_incremento_meses, v_capacidad_pct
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
       SET L.ID_CATEGORIA = P.ID_CATEGORIA, L.ID_MARCA = P.ID_MARCA;
    UPDATE TMP_CREDITO_LINEAS L
       SET L.NIVEL = (
           SELECT MAX(CASE WHEN PR.ID_PRODUCTO = L.ID_PRODUCTO THEN 4
                           WHEN PR.ID_MARCA = L.ID_MARCA THEN 3
                           WHEN PR.ID_CATEGORIA = L.ID_CATEGORIA THEN 2 ELSE 1 END)
             FROM PROMOCIONES_CREDITO PR
            WHERE PR.ESTADO = 'ACTIVA' AND P_FECHA BETWEEN PR.FECHA_INICIO AND PR.FECHA_FIN
              AND (PR.ID_PRODUCTO = L.ID_PRODUCTO OR PR.ID_MARCA = L.ID_MARCA OR PR.ID_CATEGORIA = L.ID_CATEGORIA
                   OR (PR.ID_PRODUCTO IS NULL AND PR.ID_CATEGORIA IS NULL AND PR.ID_MARCA IS NULL)));
    UPDATE TMP_CREDITO_LINEAS L
       SET L.CANT = (
           SELECT COUNT(*) FROM PROMOCIONES_CREDITO PR
            WHERE PR.ESTADO = 'ACTIVA' AND P_FECHA BETWEEN PR.FECHA_INICIO AND PR.FECHA_FIN
              AND CASE WHEN PR.ID_PRODUCTO = L.ID_PRODUCTO THEN 4
                       WHEN PR.ID_MARCA = L.ID_MARCA THEN 3
                       WHEN PR.ID_CATEGORIA = L.ID_CATEGORIA THEN 2
                       WHEN PR.ID_PRODUCTO IS NULL AND PR.ID_CATEGORIA IS NULL AND PR.ID_MARCA IS NULL THEN 1
                       ELSE 0 END = L.NIVEL),
           L.ID_PROMOCION = (
           SELECT MIN(PR.ID_PROMOCION) FROM PROMOCIONES_CREDITO PR
            WHERE PR.ESTADO = 'ACTIVA' AND P_FECHA BETWEEN PR.FECHA_INICIO AND PR.FECHA_FIN
              AND CASE WHEN PR.ID_PRODUCTO = L.ID_PRODUCTO THEN 4
                       WHEN PR.ID_MARCA = L.ID_MARCA THEN 3
                       WHEN PR.ID_CATEGORIA = L.ID_CATEGORIA THEN 2
                       WHEN PR.ID_PRODUCTO IS NULL AND PR.ID_CATEGORIA IS NULL AND PR.ID_MARCA IS NULL THEN 1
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

    -- 8. Capacidad mensual conservadora: CAPACIDAD_PCT de la politica del neto menos la mayor obligacion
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
    SET P_CAPACIDAD_MENSUAL = GREATEST(ROUND(v_ingreso * IFNULL(v_capacidad_pct, 0) / 100, 2) - v_obligacion, 0);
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
        ID_DETALLE_VENTA INT NULL, ID_PRODUCTO INT NULL, ID_CATEGORIA INT NULL, ID_MARCA INT NULL,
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
        ID_DETALLE_VENTA INT NULL, ID_PRODUCTO INT NULL, ID_CATEGORIA INT NULL, ID_MARCA INT NULL,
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
    IN P_ID_EMPLEADO INT,
    IN P_DIA_PAGO INT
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
    DECLARE v_capacidad_pct DECIMAL(5, 2) DEFAULT NULL;
    DECLARE v_primer_venc DATE DEFAULT NULL;
    DECLARE v_esperado DATE;
    DECLARE v_minimo DATE;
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

    IF P_DIA_PAGO < 0 OR P_DIA_PAGO > 31 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL DIA DE PAGO DEBE ESTAR ENTRE 1 Y 31.';
    END IF;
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
        ID_DETALLE_VENTA INT NULL, ID_PRODUCTO INT NULL, ID_CATEGORIA INT NULL, ID_MARCA INT NULL,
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
    -- (capacidad-credito, S1) el % de la misma politica que calculo las condiciones.
    SELECT CAPACIDAD_PCT INTO v_capacidad_pct FROM POLITICAS_CREDITO WHERE ID_POLITICA = v_pol;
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
    -- S37: reproducir la primera fecha de calcularVencimientos con la fecha
    -- del servidor; NULL y cero representan la opcion no elegida.
    IF P_FRECUENCIA = 'MENSUAL' THEN
        IF COALESCE(P_DIA_PAGO, 0) = 0 THEN
            SET v_esperado = DATE_ADD(CURDATE(), INTERVAL 1 MONTH);
        ELSE
            SET v_minimo = CURDATE() + INTERVAL 15 DAY;
            SET v_esperado = DATE_SUB(v_minimo, INTERVAL (DAY(v_minimo) - 1) DAY)
                             + INTERVAL (LEAST(P_DIA_PAGO, DAY(LAST_DAY(v_minimo))) - 1) DAY;
            IF v_esperado < v_minimo THEN
                SET v_minimo = LAST_DAY(v_minimo) + INTERVAL 1 DAY;
                SET v_esperado = v_minimo + INTERVAL (LEAST(P_DIA_PAGO, DAY(LAST_DAY(v_minimo))) - 1) DAY;
            END IF;
        END IF;
    ELSEIF COALESCE(P_DIA_PAGO, 0) <> 0 OR CURDATE() = LAST_DAY(CURDATE()) THEN
        SET v_esperado = LAST_DAY(CURDATE()) + INTERVAL 15 DAY;
    ELSEIF DAY(CURDATE()) < 15 THEN
        SET v_esperado = CURDATE() + INTERVAL (15 - DAY(CURDATE())) DAY;
    ELSE
        SET v_esperado = LAST_DAY(CURDATE());
    END IF;
    -- Se conserva el ancla observada y LAG para revisar periodos consecutivos.
    IF (SELECT VENCIMIENTO FROM TMP_CREDITO_CUOTAS WHERE NUMERO = 1) <> v_esperado
       OR (SELECT VENCIMIENTO FROM TMP_CREDITO_CUOTAS WHERE NUMERO = 1) > CURDATE() + INTERVAL 47 DAY
       OR (P_FRECUENCIA = 'MENSUAL' AND
           (SELECT VENCIMIENTO FROM TMP_CREDITO_CUOTAS WHERE NUMERO = 1) < CURDATE() + INTERVAL 15 DAY)
       OR EXISTS (
           SELECT 1 FROM (
               SELECT VENCIMIENTO,
                      LAG(VENCIMIENTO) OVER (ORDER BY NUMERO) AS ANTERIOR,
                      MAX(DAY(VENCIMIENTO)) OVER () AS ANCLA
                 FROM TMP_CREDITO_CUOTAS
           ) X
           WHERE (P_FRECUENCIA = 'MENSUAL' AND
                  (DAY(X.VENCIMIENTO) <> LEAST(X.ANCLA, DAY(LAST_DAY(X.VENCIMIENTO)))
                   OR (COALESCE(P_DIA_PAGO, 0) <> 0 AND
                       DAY(X.VENCIMIENTO) <> LEAST(P_DIA_PAGO, DAY(LAST_DAY(X.VENCIMIENTO))))
                   OR (X.ANTERIOR IS NOT NULL AND
                       YEAR(X.VENCIMIENTO) * 12 + MONTH(X.VENCIMIENTO)
                       - YEAR(X.ANTERIOR) * 12 - MONTH(X.ANTERIOR) <> 1)))
              OR (P_FRECUENCIA = 'QUINCENAL' AND
                  (DAY(X.VENCIMIENTO) <> 15 AND X.VENCIMIENTO <> LAST_DAY(X.VENCIMIENTO)
                   OR (X.ANTERIOR IS NOT NULL AND X.VENCIMIENTO <>
                       IF(DAY(X.ANTERIOR) = 15, LAST_DAY(X.ANTERIOR),
                          DATE_ADD(LAST_DAY(X.ANTERIOR), INTERVAL 15 DAY)))))
       ) THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: EL CALENDARIO DE CUOTAS NO RESPETA LA FRECUENCIA NI LOS PLAZOS PERMITIDOS.';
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
    SELECT MIN(VENCIMIENTO) INTO v_primer_venc FROM TMP_CREDITO_CUOTAS;
    SELECT COUNT(*) INTO v_sobre_capacidad
      FROM (
          SELECT YEAR(Q.VENCIMIENTO) AS ANO, MONTH(Q.VENCIMIENTO) AS MES,
                 SUM(Q.CAPITAL + Q.INTERES) AS NUEVO
            FROM TMP_CREDITO_CUOTAS Q
           GROUP BY YEAR(Q.VENCIMIENTO), MONTH(Q.VENCIMIENTO)
      ) N
      LEFT JOIN (
          -- S34: lo vencido (capital, interes y mora pendientes) se suma al primer mes
          -- del contrato nuevo; la mora pendiente de cada cuota cuenta en su mes.
          SELECT YEAR(GREATEST(C.VENCIMIENTO, v_primer_venc)) AS ANO,
                 MONTH(GREATEST(C.VENCIMIENTO, v_primer_venc)) AS MES,
                 SUM(GREATEST(C.CAPITAL + C.INTERES - IFNULL(PG.PAGADO, 0), 0)
                     + IFNULL(VS.PENDIENTE_MORA, 0)) AS ACTUAL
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
           WHERE F.ID_CLIENTE = v_cliente AND F.ESTADO = 'ACTIVO'
             AND C.ESTADO <> 'PAGADA'
           GROUP BY YEAR(GREATEST(C.VENCIMIENTO, v_primer_venc)), MONTH(GREATEST(C.VENCIMIENTO, v_primer_venc))
      ) A ON A.ANO = N.ANO AND A.MES = N.MES
     WHERE N.NUEVO + IFNULL(A.ACTUAL, 0) > ROUND(v_ingreso * IFNULL(v_capacidad_pct, 0) / 100, 2);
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

-- >>> BLOQUE PROMOCIONES-CREDITO (no editar aca sin editar el modulo: es el mismo texto)
DELIMITER //

/*
Promociones desde la app (odd promociones-credito, S1-S4, S6, S7). Puertas: CREDITO_POLITICAS
(EXIGIR = 1) en los procedimientos publicos; los internos no exigen (la puerta que los llama ya
exigio el permiso). Una promocion nace INACTIVA. Activar valida: fecha de fin no pasada; sin
pisarse con otra ACTIVA del mismo nivel (mismo producto, misma categoria o ambas generales); y, si
tiene tabla propia, sin huecos ni solapes en plazo 1..plazo maximo efectivo e inicial minima
efectiva..100 (efectivo = el valor de la promocion o, si es NULL, el de la politica vigente).
Mientras la promocion esta ACTIVA, o una linea financiada la usa, no cambian sus datos ni su tabla
de tasas: se desactiva antes. Una usada solo se desactiva o se acorta (FECHA_FIN mas temprana).
Auditoria: alta (ID_EMPLEADO_CREA, FECHA_CREACION); activar y desactivar (ID_EMPLEADO_ESTADO,
FECHA_ESTADO); FECHA_ULTIMO_CAMBIO la marca toda escritura de estos procedimientos.
*/

-- Interno: datos de una promocion (nombre, fechas, alcance, inicial y plazo) con mensaje en espanol.
DROP PROCEDURE IF EXISTS 45_SP_VALIDAR_DATOS_PROMOCION //
CREATE PROCEDURE 45_SP_VALIDAR_DATOS_PROMOCION(
    IN P_NOMBRE VARCHAR(255),
    IN P_FECHA_INICIO DATE,
    IN P_FECHA_FIN DATE,
    IN P_ID_CATEGORIA INT,
    IN P_ID_PRODUCTO INT,
    IN P_INICIAL_MINIMA_PCT DECIMAL(5, 2),
    IN P_PLAZO_MAXIMO_MESES INT
)
BEGIN
    IF P_NOMBRE IS NULL OR CHAR_LENGTH(TRIM(P_NOMBRE)) = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL NOMBRE DE LA PROMOCION ES OBLIGATORIO.';
    END IF;
    IF CHAR_LENGTH(TRIM(P_NOMBRE)) > 80 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL NOMBRE PASA DE 80 CARACTERES.';
    END IF;
    IF P_FECHA_INICIO IS NULL OR P_FECHA_FIN IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: FALTAN LAS FECHAS DE LA PROMOCION.';
    END IF;
    IF P_FECHA_FIN < P_FECHA_INICIO THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA FECHA DE FIN ES ANTERIOR A LA DE INICIO.';
    END IF;
    IF P_ID_CATEGORIA IS NOT NULL AND P_ID_PRODUCTO IS NOT NULL THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA PROMOCION ES DE UN PRODUCTO O DE UNA CATEGORIA, NO DE LAS DOS.';
    END IF;
    IF P_ID_PRODUCTO IS NOT NULL AND NOT EXISTS (SELECT 1 FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PRODUCTO NO EXISTE.';
    END IF;
    IF P_ID_CATEGORIA IS NOT NULL AND NOT EXISTS (SELECT 1 FROM CATEGORIAS WHERE ID_CATEGORIA = P_ID_CATEGORIA) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CATEGORIA NO EXISTE.';
    END IF;
    IF P_INICIAL_MINIMA_PCT IS NOT NULL AND (P_INICIAL_MINIMA_PCT < 0 OR P_INICIAL_MINIMA_PCT > 100) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA INICIAL MINIMA DEBE ESTAR ENTRE 0 Y 100.';
    END IF;
    IF P_PLAZO_MAXIMO_MESES IS NOT NULL AND (P_PLAZO_MAXIMO_MESES < 1 OR P_PLAZO_MAXIMO_MESES > 600) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PLAZO MAXIMO DEBE ESTAR ENTRE 1 Y 600 MESES.';
    END IF;
END //

/*
Interno: bloquea la promocion P_ID_PROMOCION y dice si puede cambiar sus datos o su tabla (P_PARA_BORRAR
= 0) o borrarse (1). Rechaza si una linea financiada la usa, y si esta ACTIVA (desactivar antes).
*/
DROP PROCEDURE IF EXISTS 45_SP_PUEDE_CAMBIAR_PROMOCION //
CREATE PROCEDURE 45_SP_PUEDE_CAMBIAR_PROMOCION(IN P_ID_PROMOCION INT, IN P_PARA_BORRAR TINYINT)
BEGIN
    DECLARE v_estado VARCHAR(10) DEFAULT NULL;
    DECLARE v_usada INT DEFAULT 0;

    SELECT ESTADO INTO v_estado FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION FOR UPDATE;
    IF v_estado IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION NO EXISTE.';
    END IF;
    SELECT COUNT(*) INTO v_usada FROM FINANCIAMIENTO_LINEAS WHERE ID_PROMOCION = P_ID_PROMOCION;
    IF v_usada > 0 AND P_PARA_BORRAR = 1 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA PROMOCION YA FUE USADA EN UN CREDITO; NO SE PUEDE BORRAR.';
    END IF;
    IF v_usada > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: LA PROMOCION YA FUE USADA EN UN CREDITO; SOLO SE PUEDE DESACTIVAR O ACORTAR.';
    END IF;
    IF v_estado = 'ACTIVA' AND P_PARA_BORRAR = 1 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: DESACTIVE LA PROMOCION ANTES DE BORRARLA.';
    END IF;
    IF v_estado = 'ACTIVA' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: DESACTIVE LA PROMOCION ANTES DE CAMBIARLA.';
    END IF;
END //

/*
Interno: deja en TMP_CHOQUES_PROMOCION lo que impide activar o validar P_ID_PROMOCION. TIPO 'HUECO' y
'SOLAPE' (su tabla propia, rangos inclusivos en plazo e inicial, en %) y 'PROMOCION' (una promocion
ACTIVA del mismo nivel cuyas fechas se pisan: mismo producto, misma categoria o ambas generales).
Sin tabla propia no hay filas de tasa: manda la politica vigente. Quien lo llama la borra.
*/
DROP PROCEDURE IF EXISTS 45_SP_CALCULAR_CHOQUES_PROMOCION //
CREATE PROCEDURE 45_SP_CALCULAR_CHOQUES_PROMOCION(IN P_ID_PROMOCION INT)
BEGIN
    DECLARE v_plazo_max INT DEFAULT NULL;
    DECLARE v_ini_c INT DEFAULT NULL;
    DECLARE v_tiene INT DEFAULT 0;

    -- Limpia la de una llamada anterior que fallo antes de su DROP final (R3-002).
    DROP TEMPORARY TABLE IF EXISTS TMP_CHOQUES_PROMOCION;

    SELECT COALESCE(PR.PLAZO_MAXIMO_MESES, POL.PLAZO_MAXIMO_MESES),
           CAST(ROUND(COALESCE(PR.INICIAL_MINIMA_PCT, POL.INICIAL_MINIMA_PCT) * 100) AS SIGNED)
      INTO v_plazo_max, v_ini_c
      FROM PROMOCIONES_CREDITO PR
      LEFT JOIN POLITICAS_CREDITO POL ON POL.VIGENTE = 1
     WHERE PR.ID_PROMOCION = P_ID_PROMOCION;
    IF v_plazo_max IS NULL OR v_ini_c IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO HAY UNA POLITICA DE CREDITO VIGENTE.';
    END IF;

    CREATE TEMPORARY TABLE TMP_CHOQUES_PROMOCION (
        TIPO VARCHAR(10) NOT NULL,
        PLAZO_DESDE_MESES INT NULL,
        PLAZO_HASTA_MESES INT NULL,
        INICIAL_DESDE_PCT DECIMAL(5, 2) NULL,
        INICIAL_HASTA_PCT DECIMAL(5, 2) NULL,
        ID_PROMOCION_OTRA INT NULL,
        NOMBRE_OTRA VARCHAR(80) NULL
    );

    SELECT COUNT(*) INTO v_tiene FROM TASAS_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION;
    IF v_tiene > 0 THEN
        INSERT INTO TMP_CHOQUES_PROMOCION (TIPO, PLAZO_DESDE_MESES, PLAZO_HASTA_MESES, INICIAL_DESDE_PCT, INICIAL_HASTA_PCT)
        SELECT CASE WHEN C.N > 1 THEN 'SOLAPE' ELSE 'HUECO' END,
               C.PLO, C.PHI - 1,
               CAST(C.ILO / 100 AS DECIMAL(5, 2)), CAST((C.IHI - 1) / 100 AS DECIMAL(5, 2))
          FROM (
            SELECT P.V AS PLO, P.VN AS PHI, I.V AS ILO, I.VN AS IHI,
                   (SELECT COUNT(*) FROM TASAS_CREDITO T
                     WHERE T.ID_PROMOCION = P_ID_PROMOCION
                       AND T.PLAZO_MIN_MESES <= P.V
                       AND (T.PLAZO_MAX_MESES IS NULL OR P.V < T.PLAZO_MAX_MESES)
                       AND CAST(ROUND(T.INICIAL_MIN_PCT * 100) AS SIGNED) <= I.V
                       AND I.V < COALESCE(CAST(ROUND(T.INICIAL_MAX_PCT * 100) AS SIGNED), 10001)) AS N
              FROM (SELECT V, LEAD(V) OVER (ORDER BY V) AS VN
                      FROM (SELECT 1 AS V
                            UNION SELECT v_plazo_max + 1
                            UNION SELECT LEAST(GREATEST(T.PLAZO_MIN_MESES, 1), v_plazo_max + 1)
                                    FROM TASAS_CREDITO T WHERE T.ID_PROMOCION = P_ID_PROMOCION
                            UNION SELECT LEAST(COALESCE(T.PLAZO_MAX_MESES, v_plazo_max + 1), v_plazo_max + 1)
                                    FROM TASAS_CREDITO T WHERE T.ID_PROMOCION = P_ID_PROMOCION) BP_P) P
              CROSS JOIN
                   (SELECT V, LEAD(V) OVER (ORDER BY V) AS VN
                      FROM (SELECT v_ini_c AS V
                            UNION SELECT 10001
                            UNION SELECT LEAST(GREATEST(CAST(ROUND(T.INICIAL_MIN_PCT * 100) AS SIGNED), v_ini_c), 10001)
                                    FROM TASAS_CREDITO T WHERE T.ID_PROMOCION = P_ID_PROMOCION
                            UNION SELECT LEAST(GREATEST(COALESCE(CAST(ROUND(T.INICIAL_MAX_PCT * 100) AS SIGNED), 10001), v_ini_c), 10001)
                                    FROM TASAS_CREDITO T WHERE T.ID_PROMOCION = P_ID_PROMOCION) BP_I) I
             WHERE P.VN IS NOT NULL AND I.VN IS NOT NULL
          ) C
         WHERE C.N <> 1
         ORDER BY C.PLO, C.ILO;
    END IF;

    INSERT INTO TMP_CHOQUES_PROMOCION (TIPO, ID_PROMOCION_OTRA, NOMBRE_OTRA)
    SELECT 'PROMOCION', O.ID_PROMOCION, O.NOMBRE
      FROM PROMOCIONES_CREDITO A
      JOIN PROMOCIONES_CREDITO O
        ON O.ESTADO = 'ACTIVA' AND O.ID_PROMOCION <> A.ID_PROMOCION
       AND O.ID_PRODUCTO <=> A.ID_PRODUCTO AND O.ID_CATEGORIA <=> A.ID_CATEGORIA
       AND O.ID_MARCA <=> A.ID_MARCA
       AND O.FECHA_INICIO <= A.FECHA_FIN AND A.FECHA_INICIO <= O.FECHA_FIN
     WHERE A.ID_PROMOCION = P_ID_PROMOCION
     ORDER BY O.ID_PROMOCION;
END //

/*
45_SP_CREAR_PROMOCION (S1, S6): alta de una promocion INACTIVA con su alcance (producto, categoria o
general), fechas inclusivas e inicial minima y plazo maximo opcionales (NULL = los de la politica).
Devuelve su ID. Exige CREDITO_POLITICAS.
*/
DROP PROCEDURE IF EXISTS 45_SP_CREAR_PROMOCION_INTERNA //
CREATE PROCEDURE 45_SP_CREAR_PROMOCION_INTERNA(
    IN P_NOMBRE VARCHAR(255),
    IN P_FECHA_INICIO DATE,
    IN P_FECHA_FIN DATE,
    IN P_ID_CATEGORIA INT,
    IN P_ID_PRODUCTO INT,
    IN P_INICIAL_MINIMA_PCT DECIMAL(5, 2),
    IN P_PLAZO_MAXIMO_MESES INT,
    IN P_ID_MARCA INT
)
proc: BEGIN
    DECLARE v_emp INT DEFAULT NULL;
    DECLARE v_propia TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    CALL 45_SP_EMPLEADO_SESION_POLITICA(v_emp);
    CALL 45_SP_VALIDAR_DATOS_PROMOCION(P_NOMBRE, P_FECHA_INICIO, P_FECHA_FIN, P_ID_CATEGORIA,
                                       P_ID_PRODUCTO, P_INICIAL_MINIMA_PCT, P_PLAZO_MAXIMO_MESES);
    IF P_ID_MARCA IS NOT NULL AND (P_ID_PRODUCTO IS NOT NULL OR P_ID_CATEGORIA IS NOT NULL) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION SOLO PUEDE TENER UN ALCANCE.';
    END IF;
    IF P_ID_MARCA IS NOT NULL AND NOT EXISTS (SELECT 1 FROM MARCAS WHERE ID_MARCA = P_ID_MARCA) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA MARCA NO EXISTE.';
    END IF;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;
    INSERT INTO PROMOCIONES_CREDITO
        (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, ID_CATEGORIA, ID_PRODUCTO, ID_MARCA,
         ESTADO, ID_EMPLEADO_CREA, FECHA_ULTIMO_CAMBIO)
    VALUES (TRIM(P_NOMBRE), P_FECHA_INICIO, P_FECHA_FIN, P_INICIAL_MINIMA_PCT, P_PLAZO_MAXIMO_MESES,
            P_ID_CATEGORIA, P_ID_PRODUCTO, P_ID_MARCA, 'INACTIVA', v_emp, NOW());
    IF v_propia = 1 THEN COMMIT; END IF;
    SELECT 'OK' AS RESULTADO, LAST_INSERT_ID() AS ID_PROMOCION;
END //

/*
45_SP_EDITAR_PROMOCION (S1, S2): cambia los datos de una promocion sin uso, inactiva. Mismas reglas
de alta. Exige CREDITO_POLITICAS.
*/
DROP PROCEDURE IF EXISTS 45_SP_EDITAR_PROMOCION_INTERNA //
CREATE PROCEDURE 45_SP_EDITAR_PROMOCION_INTERNA(
    IN P_ID_PROMOCION INT,
    IN P_NOMBRE VARCHAR(255),
    IN P_FECHA_INICIO DATE,
    IN P_FECHA_FIN DATE,
    IN P_ID_CATEGORIA INT,
    IN P_ID_PRODUCTO INT,
    IN P_INICIAL_MINIMA_PCT DECIMAL(5, 2),
    IN P_PLAZO_MAXIMO_MESES INT,
    IN P_ID_MARCA INT
)
proc: BEGIN
    DECLARE v_propia TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;
    CALL 45_SP_PUEDE_CAMBIAR_PROMOCION(P_ID_PROMOCION, 0);
    CALL 45_SP_VALIDAR_DATOS_PROMOCION(P_NOMBRE, P_FECHA_INICIO, P_FECHA_FIN, P_ID_CATEGORIA,
                                       P_ID_PRODUCTO, P_INICIAL_MINIMA_PCT, P_PLAZO_MAXIMO_MESES);
    IF P_ID_MARCA IS NOT NULL AND (P_ID_PRODUCTO IS NOT NULL OR P_ID_CATEGORIA IS NOT NULL) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION SOLO PUEDE TENER UN ALCANCE.';
    END IF;
    IF P_ID_MARCA IS NOT NULL AND NOT EXISTS (SELECT 1 FROM MARCAS WHERE ID_MARCA = P_ID_MARCA) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA MARCA NO EXISTE.';
    END IF;
    UPDATE PROMOCIONES_CREDITO
       SET NOMBRE = TRIM(P_NOMBRE), FECHA_INICIO = P_FECHA_INICIO, FECHA_FIN = P_FECHA_FIN,
           ID_CATEGORIA = P_ID_CATEGORIA, ID_PRODUCTO = P_ID_PRODUCTO, ID_MARCA = P_ID_MARCA,
           INICIAL_MINIMA_PCT = P_INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES = P_PLAZO_MAXIMO_MESES,
           FECHA_ULTIMO_CAMBIO = NOW()
     WHERE ID_PROMOCION = P_ID_PROMOCION;
    IF v_propia = 1 THEN COMMIT; END IF;
    SELECT 'OK' AS RESULTADO, P_ID_PROMOCION AS ID_PROMOCION;
END //

-- Puertas publicas V2: la logica compartida no concede permisos adicionales.
DROP PROCEDURE IF EXISTS 45_SP_CREAR_PROMOCION_V2 //
CREATE PROCEDURE 45_SP_CREAR_PROMOCION_V2(
    IN P_NOMBRE VARCHAR(255), IN P_FECHA_INICIO DATE, IN P_FECHA_FIN DATE,
    IN P_ID_CATEGORIA INT, IN P_ID_PRODUCTO INT, IN P_INICIAL_MINIMA_PCT DECIMAL(5,2),
    IN P_PLAZO_MAXIMO_MESES INT, IN P_ID_MARCA INT)
BEGIN
    CALL SP_EXIGIR_PERMISO('45_SP_CREAR_PROMOCION_V2');
    CALL 45_SP_CREAR_PROMOCION_INTERNA(P_NOMBRE, P_FECHA_INICIO, P_FECHA_FIN, P_ID_CATEGORIA,
        P_ID_PRODUCTO, P_INICIAL_MINIMA_PCT, P_PLAZO_MAXIMO_MESES, P_ID_MARCA);
END //

DROP PROCEDURE IF EXISTS 45_SP_EDITAR_PROMOCION_V2 //
CREATE PROCEDURE 45_SP_EDITAR_PROMOCION_V2(
    IN P_ID_PROMOCION INT, IN P_NOMBRE VARCHAR(255), IN P_FECHA_INICIO DATE, IN P_FECHA_FIN DATE,
    IN P_ID_CATEGORIA INT, IN P_ID_PRODUCTO INT, IN P_INICIAL_MINIMA_PCT DECIMAL(5,2),
    IN P_PLAZO_MAXIMO_MESES INT, IN P_ID_MARCA INT)
BEGIN
    CALL SP_EXIGIR_PERMISO('45_SP_EDITAR_PROMOCION_V2');
    CALL 45_SP_EDITAR_PROMOCION_INTERNA(P_ID_PROMOCION, P_NOMBRE, P_FECHA_INICIO, P_FECHA_FIN,
        P_ID_CATEGORIA, P_ID_PRODUCTO, P_INICIAL_MINIMA_PCT, P_PLAZO_MAXIMO_MESES, P_ID_MARCA);
END //

-- Firmas anteriores: la edicion antigua nunca elimina una marca existente.
DROP PROCEDURE IF EXISTS 45_SP_CREAR_PROMOCION //
CREATE PROCEDURE 45_SP_CREAR_PROMOCION(
    IN P_NOMBRE VARCHAR(255), IN P_FECHA_INICIO DATE, IN P_FECHA_FIN DATE,
    IN P_ID_CATEGORIA INT, IN P_ID_PRODUCTO INT, IN P_INICIAL_MINIMA_PCT DECIMAL(5,2),
    IN P_PLAZO_MAXIMO_MESES INT)
BEGIN
    CALL SP_EXIGIR_PERMISO('45_SP_CREAR_PROMOCION');
    CALL 45_SP_CREAR_PROMOCION_INTERNA(P_NOMBRE, P_FECHA_INICIO, P_FECHA_FIN, P_ID_CATEGORIA,
                                  P_ID_PRODUCTO, P_INICIAL_MINIMA_PCT, P_PLAZO_MAXIMO_MESES, NULL);
END //

DROP PROCEDURE IF EXISTS 45_SP_EDITAR_PROMOCION //
CREATE PROCEDURE 45_SP_EDITAR_PROMOCION(
    IN P_ID_PROMOCION INT, IN P_NOMBRE VARCHAR(255), IN P_FECHA_INICIO DATE, IN P_FECHA_FIN DATE,
    IN P_ID_CATEGORIA INT, IN P_ID_PRODUCTO INT, IN P_INICIAL_MINIMA_PCT DECIMAL(5,2),
    IN P_PLAZO_MAXIMO_MESES INT)
BEGIN
    DECLARE v_propia TINYINT DEFAULT 0;
    DECLARE v_marca INT DEFAULT NULL;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;
    CALL SP_EXIGIR_PERMISO('45_SP_EDITAR_PROMOCION');
    IF @@in_transaction = 0 THEN START TRANSACTION; SET v_propia = 1; END IF;
    SELECT ID_MARCA INTO v_marca FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION FOR UPDATE;
    IF v_marca IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: USE LA VERSION V2 PARA EDITAR UNA PROMOCION POR MARCA.';
    END IF;
    CALL 45_SP_EDITAR_PROMOCION_INTERNA(P_ID_PROMOCION, P_NOMBRE, P_FECHA_INICIO, P_FECHA_FIN,
        P_ID_CATEGORIA, P_ID_PRODUCTO, P_INICIAL_MINIMA_PCT, P_PLAZO_MAXIMO_MESES, NULL);
    IF v_propia = 1 THEN COMMIT; END IF;
END //

/*
45_SP_AGREGAR_TASA_PROMOCION (S1, S2): nueva fila de la tabla propia de la promocion (mismos limites
que la politica; el solape lo rechaza TR_TASA_SIN_SOLAPE_INS). Exige CREDITO_POLITICAS.
*/
DROP PROCEDURE IF EXISTS 45_SP_AGREGAR_TASA_PROMOCION //
CREATE PROCEDURE 45_SP_AGREGAR_TASA_PROMOCION(
    IN P_ID_PROMOCION INT,
    IN P_PLAZO_DESDE_MESES INT,
    IN P_PLAZO_HASTA_MESES INT,
    IN P_INICIAL_DESDE_PCT DECIMAL(5, 2),
    IN P_INICIAL_HASTA_PCT DECIMAL(5, 2),
    IN P_TASA_ANUAL DECIMAL(9, 6)
)
proc: BEGIN
    DECLARE v_propia TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    CALL SP_EXIGIR_PERMISO('45_SP_AGREGAR_TASA_PROMOCION');

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;
    CALL 45_SP_PUEDE_CAMBIAR_PROMOCION(P_ID_PROMOCION, 0);
    CALL 45_SP_VALIDAR_TASA_BORRADOR(P_PLAZO_DESDE_MESES, P_PLAZO_HASTA_MESES,
                                     P_INICIAL_DESDE_PCT, P_INICIAL_HASTA_PCT, P_TASA_ANUAL);
    INSERT INTO TASAS_CREDITO
        (ID_POLITICA, ID_PROMOCION, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
    VALUES (NULL, P_ID_PROMOCION, P_PLAZO_DESDE_MESES, P_PLAZO_HASTA_MESES,
            P_INICIAL_DESDE_PCT, P_INICIAL_HASTA_PCT, P_TASA_ANUAL);
    UPDATE PROMOCIONES_CREDITO SET FECHA_ULTIMO_CAMBIO = NOW() WHERE ID_PROMOCION = P_ID_PROMOCION;
    IF v_propia = 1 THEN COMMIT; END IF;
    SELECT 'OK' AS RESULTADO, LAST_INSERT_ID() AS ID_TASA, P_ID_PROMOCION AS ID_PROMOCION;
END //

/*
45_SP_CAMBIAR_TASA_PROMOCION (S1, S2): cambia una fila de la tabla propia de una promocion (no de la
politica). Exige CREDITO_POLITICAS.
*/
DROP PROCEDURE IF EXISTS 45_SP_CAMBIAR_TASA_PROMOCION //
CREATE PROCEDURE 45_SP_CAMBIAR_TASA_PROMOCION(
    IN P_ID_TASA INT,
    IN P_PLAZO_DESDE_MESES INT,
    IN P_PLAZO_HASTA_MESES INT,
    IN P_INICIAL_DESDE_PCT DECIMAL(5, 2),
    IN P_INICIAL_HASTA_PCT DECIMAL(5, 2),
    IN P_TASA_ANUAL DECIMAL(9, 6)
)
proc: BEGIN
    DECLARE v_promo INT DEFAULT NULL;
    DECLARE v_propia TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    CALL SP_EXIGIR_PERMISO('45_SP_CAMBIAR_TASA_PROMOCION');

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;
    SELECT ID_PROMOCION INTO v_promo FROM TASAS_CREDITO WHERE ID_TASA = P_ID_TASA FOR UPDATE;
    IF v_promo IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA TASA NO ESTA EN UNA PROMOCION.';
    END IF;
    CALL 45_SP_PUEDE_CAMBIAR_PROMOCION(v_promo, 0);
    CALL 45_SP_VALIDAR_TASA_BORRADOR(P_PLAZO_DESDE_MESES, P_PLAZO_HASTA_MESES,
                                     P_INICIAL_DESDE_PCT, P_INICIAL_HASTA_PCT, P_TASA_ANUAL);
    UPDATE TASAS_CREDITO
       SET PLAZO_MIN_MESES = P_PLAZO_DESDE_MESES, PLAZO_MAX_MESES = P_PLAZO_HASTA_MESES,
           INICIAL_MIN_PCT = P_INICIAL_DESDE_PCT, INICIAL_MAX_PCT = P_INICIAL_HASTA_PCT,
           TASA_ANUAL = P_TASA_ANUAL
     WHERE ID_TASA = P_ID_TASA;
    UPDATE PROMOCIONES_CREDITO SET FECHA_ULTIMO_CAMBIO = NOW() WHERE ID_PROMOCION = v_promo;
    IF v_propia = 1 THEN COMMIT; END IF;
    SELECT 'OK' AS RESULTADO, P_ID_TASA AS ID_TASA, v_promo AS ID_PROMOCION;
END //

/*
45_SP_BORRAR_TASA_PROMOCION (S1, S2): borra una fila de la tabla propia de una promocion. Exige
CREDITO_POLITICAS.
*/
DROP PROCEDURE IF EXISTS 45_SP_BORRAR_TASA_PROMOCION //
CREATE PROCEDURE 45_SP_BORRAR_TASA_PROMOCION(IN P_ID_TASA INT)
proc: BEGIN
    DECLARE v_promo INT DEFAULT NULL;
    DECLARE v_propia TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    CALL SP_EXIGIR_PERMISO('45_SP_BORRAR_TASA_PROMOCION');

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;
    SELECT ID_PROMOCION INTO v_promo FROM TASAS_CREDITO WHERE ID_TASA = P_ID_TASA FOR UPDATE;
    IF v_promo IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA TASA NO ESTA EN UNA PROMOCION.';
    END IF;
    CALL 45_SP_PUEDE_CAMBIAR_PROMOCION(v_promo, 0);
    DELETE FROM TASAS_CREDITO WHERE ID_TASA = P_ID_TASA;
    IF ROW_COUNT() <> 1 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA TASA NO ESTA EN UNA PROMOCION.';
    END IF;
    UPDATE PROMOCIONES_CREDITO SET FECHA_ULTIMO_CAMBIO = NOW() WHERE ID_PROMOCION = v_promo;
    IF v_propia = 1 THEN COMMIT; END IF;
    SELECT 'OK' AS RESULTADO, P_ID_TASA AS ID_TASA, v_promo AS ID_PROMOCION;
END //

/*
45_SP_VALIDAR_PROMOCION (S1, S4): no cambia nada. Primer resultado: RESULTADO VALIDO / INVALIDO con
HUECOS, SOLAPES (de su tabla propia) y PROMOCIONES_SOLAPADAS (activas del mismo nivel que se pisan).
Segundo resultado: cada hueco, solape o promocion que se pisa. Exige CREDITO_POLITICAS.
*/
DROP PROCEDURE IF EXISTS 45_SP_VALIDAR_PROMOCION //
CREATE PROCEDURE 45_SP_VALIDAR_PROMOCION(IN P_ID_PROMOCION INT)
BEGIN
    DECLARE v_huecos INT DEFAULT 0;
    DECLARE v_solapes INT DEFAULT 0;
    DECLARE v_promos INT DEFAULT 0;

    CALL SP_EXIGIR_PERMISO('45_SP_VALIDAR_PROMOCION');

    IF NOT EXISTS (SELECT 1 FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION NO EXISTE.';
    END IF;

    CALL 45_SP_CALCULAR_CHOQUES_PROMOCION(P_ID_PROMOCION);
    SELECT COUNT(IF(TIPO = 'HUECO', 1, NULL)), COUNT(IF(TIPO = 'SOLAPE', 1, NULL)),
           COUNT(IF(TIPO = 'PROMOCION', 1, NULL))
      INTO v_huecos, v_solapes, v_promos
      FROM TMP_CHOQUES_PROMOCION;
    SELECT P_ID_PROMOCION AS ID_PROMOCION,
           IF(v_huecos + v_solapes + v_promos = 0, 'VALIDO', 'INVALIDO') AS RESULTADO,
           v_huecos AS HUECOS, v_solapes AS SOLAPES, v_promos AS PROMOCIONES_SOLAPADAS;
    SELECT TIPO, PLAZO_DESDE_MESES, PLAZO_HASTA_MESES, INICIAL_DESDE_PCT, INICIAL_HASTA_PCT,
           ID_PROMOCION_OTRA, NOMBRE_OTRA
      FROM TMP_CHOQUES_PROMOCION
     ORDER BY TIPO, PLAZO_DESDE_MESES, INICIAL_DESDE_PCT, ID_PROMOCION_OTRA;
    DROP TEMPORARY TABLE IF EXISTS TMP_CHOQUES_PROMOCION;
END //

/*
45_SP_ACTIVAR_PROMOCION (S3, S4, S6): activa la promocion si no tiene fecha de fin pasada, no se pisa
con otra ACTIVA del mismo nivel (mismo producto, misma categoria o ambas generales; el mensaje nombra
la otra) y su tabla propia, si la tiene, cubre sin huecos ni solapes. Guarda quien y cuando.
Exige CREDITO_POLITICAS.
*/
DROP PROCEDURE IF EXISTS 45_SP_ACTIVAR_PROMOCION //
CREATE PROCEDURE 45_SP_ACTIVAR_PROMOCION(IN P_ID_PROMOCION INT)
proc: BEGIN
    DECLARE v_emp INT DEFAULT NULL;
    DECLARE v_estado VARCHAR(10) DEFAULT NULL;
    DECLARE v_fin DATE DEFAULT NULL;
    DECLARE v_prod INT DEFAULT NULL;
    DECLARE v_cat INT DEFAULT NULL;
    DECLARE v_marca INT DEFAULT NULL;
    DECLARE v_otra INT DEFAULT NULL;
    DECLARE v_nombre_otra VARCHAR(80) DEFAULT NULL;
    DECLARE v_huecos INT DEFAULT 0;
    DECLARE v_solapes INT DEFAULT 0;
    DECLARE v_bloqueo INT DEFAULT 0;
    DECLARE v_msg VARCHAR(255);
    DECLARE v_propia TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    CALL SP_EXIGIR_PERMISO('45_SP_ACTIVAR_PROMOCION');
    CALL 45_SP_EMPLEADO_SESION_POLITICA(v_emp);

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;

    -- Serializa activaciones (R3-003): la politica vigente siempre existe, asi que su fila es un
    -- bloqueo que cubre tambien las promociones generales (sin producto ni categoria, que el nivel
    -- no bloquea). Va antes de cualquier lectura de la transaccion: una segunda activacion espera
    -- a que termine la primera y su chequeo de solapes ve la promocion ya ACTIVA.
    SELECT COUNT(*) INTO v_bloqueo FROM POLITICAS_CREDITO WHERE VIGENTE = 1 FOR UPDATE;

    SELECT ESTADO, FECHA_FIN, ID_PRODUCTO, ID_CATEGORIA, ID_MARCA
      INTO v_estado, v_fin, v_prod, v_cat, v_marca
      FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION FOR UPDATE;
    IF v_estado IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION NO EXISTE.';
    END IF;
    IF v_estado = 'ACTIVA' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION YA ESTA ACTIVA.';
    END IF;
    IF v_fin < CURDATE() THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION YA VENCIO; NO SE PUEDE ACTIVAR.';
    END IF;
    -- Bloquea el nivel (mismo producto o categoria, o las generales) para que dos activaciones no se crucen.
    SELECT COUNT(*) INTO v_bloqueo FROM PROMOCIONES_CREDITO
     WHERE ID_PRODUCTO <=> v_prod AND ID_CATEGORIA <=> v_cat AND ID_MARCA <=> v_marca FOR UPDATE;

    CALL 45_SP_CALCULAR_CHOQUES_PROMOCION(P_ID_PROMOCION);
    SELECT COUNT(IF(TIPO = 'HUECO', 1, NULL)), COUNT(IF(TIPO = 'SOLAPE', 1, NULL))
      INTO v_huecos, v_solapes
      FROM TMP_CHOQUES_PROMOCION;
    SELECT ID_PROMOCION_OTRA, NOMBRE_OTRA INTO v_otra, v_nombre_otra
      FROM TMP_CHOQUES_PROMOCION WHERE TIPO = 'PROMOCION'
     ORDER BY ID_PROMOCION_OTRA LIMIT 1;
    DROP TEMPORARY TABLE IF EXISTS TMP_CHOQUES_PROMOCION;

    IF v_otra IS NOT NULL THEN
        SET v_msg = CONCAT('ERROR: SE PISA CON LA PROMOCION ', v_otra, ' (', v_nombre_otra, ').');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
    IF v_huecos + v_solapes > 0 THEN
        SET v_msg = CONCAT('ERROR: NO SE ACTIVA: LA TABLA DE TASAS TIENE ', v_huecos, ' HUECO(S) Y ',
                           v_solapes, ' SOLAPE(S). VEA LA VALIDACION.');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;

    UPDATE PROMOCIONES_CREDITO
       SET ESTADO = 'ACTIVA', ID_EMPLEADO_ESTADO = v_emp, FECHA_ESTADO = NOW(), FECHA_ULTIMO_CAMBIO = NOW()
     WHERE ID_PROMOCION = P_ID_PROMOCION;
    IF v_propia = 1 THEN COMMIT; END IF;
    SELECT 'OK' AS RESULTADO, P_ID_PROMOCION AS ID_PROMOCION, 'ACTIVA' AS ESTADO;
END //

/*
45_SP_DESACTIVAR_PROMOCION (S2, S6): pasa a INACTIVA (tambien si ya fue usada). Guarda quien y cuando.
Exige CREDITO_POLITICAS.
*/
DROP PROCEDURE IF EXISTS 45_SP_DESACTIVAR_PROMOCION //
CREATE PROCEDURE 45_SP_DESACTIVAR_PROMOCION(IN P_ID_PROMOCION INT)
proc: BEGIN
    DECLARE v_emp INT DEFAULT NULL;
    DECLARE v_estado VARCHAR(10) DEFAULT NULL;
    DECLARE v_propia TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    CALL SP_EXIGIR_PERMISO('45_SP_DESACTIVAR_PROMOCION');
    CALL 45_SP_EMPLEADO_SESION_POLITICA(v_emp);

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;
    SELECT ESTADO INTO v_estado FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION FOR UPDATE;
    IF v_estado IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION NO EXISTE.';
    END IF;
    IF v_estado = 'INACTIVA' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION YA ESTA INACTIVA.';
    END IF;
    UPDATE PROMOCIONES_CREDITO
       SET ESTADO = 'INACTIVA', ID_EMPLEADO_ESTADO = v_emp, FECHA_ESTADO = NOW(), FECHA_ULTIMO_CAMBIO = NOW()
     WHERE ID_PROMOCION = P_ID_PROMOCION;
    IF v_propia = 1 THEN COMMIT; END IF;
    SELECT 'OK' AS RESULTADO, P_ID_PROMOCION AS ID_PROMOCION, 'INACTIVA' AS ESTADO;
END //

/*
45_SP_ACORTAR_PROMOCION (S2): adelanta la fecha de fin (entre el inicio y la fecha de fin actual, sin
incluirla). Se permite aunque la promocion este usada o activa: no crea solapes. Exige CREDITO_POLITICAS.
*/
DROP PROCEDURE IF EXISTS 45_SP_ACORTAR_PROMOCION //
CREATE PROCEDURE 45_SP_ACORTAR_PROMOCION(IN P_ID_PROMOCION INT, IN P_NUEVA_FECHA_FIN DATE)
proc: BEGIN
    DECLARE v_inicio DATE DEFAULT NULL;
    DECLARE v_fin DATE DEFAULT NULL;
    DECLARE v_propia TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    CALL SP_EXIGIR_PERMISO('45_SP_ACORTAR_PROMOCION');

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;
    SELECT FECHA_INICIO, FECHA_FIN INTO v_inicio, v_fin
      FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION FOR UPDATE;
    IF v_fin IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION NO EXISTE.';
    END IF;
    IF P_NUEVA_FECHA_FIN IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: FALTA LA NUEVA FECHA DE FIN.';
    END IF;
    IF P_NUEVA_FECHA_FIN < v_inicio THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA NUEVA FECHA DE FIN ES ANTERIOR AL INICIO.';
    END IF;
    IF P_NUEVA_FECHA_FIN >= v_fin THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ACORTAR SOLO PUEDE ADELANTAR LA FECHA DE FIN.';
    END IF;
    UPDATE PROMOCIONES_CREDITO
       SET FECHA_FIN = P_NUEVA_FECHA_FIN, FECHA_ULTIMO_CAMBIO = NOW()
     WHERE ID_PROMOCION = P_ID_PROMOCION;
    IF v_propia = 1 THEN COMMIT; END IF;
    SELECT 'OK' AS RESULTADO, P_ID_PROMOCION AS ID_PROMOCION, P_NUEVA_FECHA_FIN AS FECHA_FIN;
END //

/*
45_SP_BORRAR_PROMOCION (S2): borra una promocion inactiva que nunca se uso, con sus filas de tasa.
Exige CREDITO_POLITICAS.
*/
DROP PROCEDURE IF EXISTS 45_SP_BORRAR_PROMOCION //
CREATE PROCEDURE 45_SP_BORRAR_PROMOCION(IN P_ID_PROMOCION INT)
proc: BEGIN
    DECLARE v_propia TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    CALL SP_EXIGIR_PERMISO('45_SP_BORRAR_PROMOCION');

    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;
    CALL 45_SP_PUEDE_CAMBIAR_PROMOCION(P_ID_PROMOCION, 1);
    DELETE FROM TASAS_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION;
    DELETE FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION;
    IF v_propia = 1 THEN COMMIT; END IF;
    SELECT 'OK' AS RESULTADO, P_ID_PROMOCION AS ID_PROMOCION;
END //

/*
45_SP_LISTAR_PROMOCIONES (S1): todas las promociones con su VIGENCIA (INACTIVA; si no, FUTURA, VIGENTE
o VENCIDA segun la fecha de hoy), su ALCANCE y si ya se usaron (USADA). Exige CREDITO_POLITICAS.
NOMBRE_ALCANCE (ultima columna): nombre del producto o de la categoria del alcance, o 'General'.
*/
DROP PROCEDURE IF EXISTS 45_SP_LISTAR_PROMOCIONES //
CREATE PROCEDURE 45_SP_LISTAR_PROMOCIONES()
BEGIN
    CALL SP_EXIGIR_PERMISO('45_SP_LISTAR_PROMOCIONES');

    SELECT PR.ID_PROMOCION, PR.NOMBRE, PR.FECHA_INICIO, PR.FECHA_FIN, PR.ESTADO,
           CASE WHEN PR.ESTADO = 'INACTIVA' THEN 'INACTIVA'
                WHEN CURDATE() < PR.FECHA_INICIO THEN 'FUTURA'
                WHEN CURDATE() > PR.FECHA_FIN THEN 'VENCIDA'
                ELSE 'VIGENTE' END AS VIGENCIA,
           CASE WHEN PR.ID_PRODUCTO IS NOT NULL THEN 'PRODUCTO'
                WHEN PR.ID_MARCA IS NOT NULL THEN 'MARCA'
                WHEN PR.ID_CATEGORIA IS NOT NULL THEN 'CATEGORIA'
                ELSE 'GENERAL' END AS ALCANCE,
           PR.ID_PRODUCTO, PR.ID_CATEGORIA, PR.INICIAL_MINIMA_PCT, PR.PLAZO_MAXIMO_MESES,
           EXISTS (SELECT 1 FROM TASAS_CREDITO T WHERE T.ID_PROMOCION = PR.ID_PROMOCION) AS TIENE_TASAS,
           EXISTS (SELECT 1 FROM FINANCIAMIENTO_LINEAS L WHERE L.ID_PROMOCION = PR.ID_PROMOCION) AS USADA,
           CASE WHEN PR.ID_PRODUCTO IS NOT NULL THEN (SELECT P.NOMBRE FROM PRODUCTOS P WHERE P.ID_PRODUCTO = PR.ID_PRODUCTO)
                WHEN PR.ID_MARCA IS NOT NULL THEN (SELECT M.NOMBRE FROM MARCAS M WHERE M.ID_MARCA = PR.ID_MARCA)
                WHEN PR.ID_CATEGORIA IS NOT NULL THEN (SELECT C.NOMBRE FROM CATEGORIAS C WHERE C.ID_CATEGORIA = PR.ID_CATEGORIA)
                ELSE 'General' END AS NOMBRE_ALCANCE, PR.ID_MARCA
      FROM PROMOCIONES_CREDITO PR
     ORDER BY PR.FECHA_INICIO, PR.ID_PROMOCION;
END //

/*
45_SP_LEER_PROMOCION (S1): cabecera de una promocion (con su auditoria y si fue usada) y su tabla
propia. Exige CREDITO_POLITICAS. NOMBRE_ALCANCE (ultima columna de la cabecera): nombre del
producto o de la categoria del alcance, o 'General'.
*/
DROP PROCEDURE IF EXISTS 45_SP_LEER_PROMOCION //
CREATE PROCEDURE 45_SP_LEER_PROMOCION(IN P_ID_PROMOCION INT)
BEGIN
    CALL SP_EXIGIR_PERMISO('45_SP_LEER_PROMOCION');

    IF NOT EXISTS (SELECT 1 FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = P_ID_PROMOCION) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA PROMOCION NO EXISTE.';
    END IF;
    SELECT PR.ID_PROMOCION, PR.NOMBRE, PR.FECHA_INICIO, PR.FECHA_FIN, PR.ESTADO,
           PR.ID_PRODUCTO, PR.ID_CATEGORIA, PR.INICIAL_MINIMA_PCT, PR.PLAZO_MAXIMO_MESES,
           PR.ID_EMPLEADO_CREA, PR.FECHA_CREACION, PR.ID_EMPLEADO_ESTADO, PR.FECHA_ESTADO,
           EXISTS (SELECT 1 FROM FINANCIAMIENTO_LINEAS L WHERE L.ID_PROMOCION = PR.ID_PROMOCION) AS USADA,
           CASE WHEN PR.ID_PRODUCTO IS NOT NULL THEN (SELECT P.NOMBRE FROM PRODUCTOS P WHERE P.ID_PRODUCTO = PR.ID_PRODUCTO)
                WHEN PR.ID_MARCA IS NOT NULL THEN (SELECT M.NOMBRE FROM MARCAS M WHERE M.ID_MARCA = PR.ID_MARCA)
                WHEN PR.ID_CATEGORIA IS NOT NULL THEN (SELECT C.NOMBRE FROM CATEGORIAS C WHERE C.ID_CATEGORIA = PR.ID_CATEGORIA)
                ELSE 'General' END AS NOMBRE_ALCANCE, PR.ID_MARCA
      FROM PROMOCIONES_CREDITO PR
     WHERE PR.ID_PROMOCION = P_ID_PROMOCION;
    SELECT T.ID_TASA, T.PLAZO_MIN_MESES AS PLAZO_DESDE_MESES, T.PLAZO_MAX_MESES AS PLAZO_HASTA_MESES,
           T.INICIAL_MIN_PCT AS INICIAL_DESDE_PCT, T.INICIAL_MAX_PCT AS INICIAL_HASTA_PCT, T.TASA_ANUAL
      FROM TASAS_CREDITO T
     WHERE T.ID_PROMOCION = P_ID_PROMOCION
     ORDER BY T.PLAZO_MIN_MESES, T.INICIAL_MIN_PCT;
END //

DROP PROCEDURE IF EXISTS 45_SP_LISTAR_MARCAS_PROMOCION //
CREATE PROCEDURE 45_SP_LISTAR_MARCAS_PROMOCION()
BEGIN
    CALL SP_EXIGIR_PERMISO('45_SP_LISTAR_MARCAS_PROMOCION');
    SELECT ID_MARCA, NOMBRE FROM MARCAS WHERE ESTADO = 'ACTIVA' ORDER BY NOMBRE;
END //

DELIMITER ;
-- <<< FIN BLOQUE PROMOCIONES-CREDITO

INSERT INTO PERMISO_POR_RUTINA (RUTINA, PERMISO, EXIGIR)
SELECT R.ROUTINE_NAME, 'CREDITO_POLITICAS', 1 FROM information_schema.ROUTINES R
 WHERE R.ROUTINE_SCHEMA = DATABASE() AND R.ROUTINE_TYPE = 'PROCEDURE'
   AND R.ROUTINE_NAME IN ('45_SP_CREAR_PROMOCION_V2', '45_SP_EDITAR_PROMOCION_V2', '45_SP_LISTAR_MARCAS_PROMOCION')
ON DUPLICATE KEY UPDATE PERMISO = VALUES(PERMISO), EXIGIR = VALUES(EXIGIR);

INSERT INTO PERMISO_POR_RUTINA (RUTINA, PERMISO, EXIGIR)
SELECT R.ROUTINE_NAME, 'CREDITO_POLITICAS', 0 FROM information_schema.ROUTINES R
 WHERE R.ROUTINE_SCHEMA = DATABASE() AND R.ROUTINE_TYPE = 'PROCEDURE'
   AND R.ROUTINE_NAME IN ('45_SP_CREAR_PROMOCION_INTERNA', '45_SP_EDITAR_PROMOCION_INTERNA')
ON DUPLICATE KEY UPDATE PERMISO = VALUES(PERMISO), EXIGIR = VALUES(EXIGIR);
