-- ============================================================
-- 2026-12-16 - CLIENTES: cedula obligatoria en altas nuevas (credito C2-A)
-- ============================================================
-- Agrega CLIENTES.CEDULA (11 digitos, unica) a una base que ya existe y
-- recarga SP_INSERTAR_CLIENTES / SP_ACTUALIZAR_CLIENTES con el parametro
-- P_CEDULA. Los clientes existentes quedan con CEDULA NULL; el alta nueva la
-- exige y la edicion permite cargarla despues (nunca borrarla).
--
-- Este archivo NO lo ejecuta db/import.sh (solo globbea modulos/*.sql).
-- Se aplica a mano sobre una base que ya existe, CON RESPALDO PREVIO:
--
--   mariadb -h 127.0.0.1 -u balbu_admin -p --database=BALBU_TECH \
--     --default-character-set=utf8mb4 \
--     < db/migraciones/2026-12-16-clientes-cedula.sql
--
-- DESPUES de aplicarlo (recrea dos rutinas con DROP + CREATE):
--   1. python3 db/injectar-guardas.py BALBU_TECH --aplicar
--      (las rutinas recreadas vuelven sin la guarda de permisos)
--   2. bash db/aplicar-grants.sh BALBU_TECH   (con root)
--      (DROP PROCEDURE borra el EXECUTE de la app sobre esas rutinas)
--   3. bash db/verificar-esquema.sh  (la base migrada = import desde cero)
--
-- Es idempotente: la columna, el indice y el CHECK se agregan solo si faltan,
-- y las rutinas se recrean igual en cada corrida. db/prepare-test-baseline.sh
-- la aplica en cada preparacion de BALBU_TECH_TEST.
--
-- AFTER NOMBRE es obligatorio: el CREATE TABLE del modulo 7 pone la columna
-- ahi y db/verificar-esquema.sh compara el orden de las columnas.
-- Las rutinas de abajo son copia exacta del modulo 7 (el verificador compara
-- los cuerpos). Vuelta atras: 2026-12-16-clientes-cedula-rollback.sql.
-- ============================================================

ALTER TABLE CLIENTES
    ADD COLUMN IF NOT EXISTS CEDULA CHAR(11) NULL AFTER NOMBRE;

SET @falta_uq := (
    SELECT COUNT(*) = 0 FROM information_schema.STATISTICS
     WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'CLIENTES'
       AND INDEX_NAME = 'UQ_CLIENTE_CEDULA'
);
SET @sql_uq := IF(@falta_uq,
    'ALTER TABLE CLIENTES ADD UNIQUE KEY UQ_CLIENTE_CEDULA (CEDULA)',
    'DO 0');
PREPARE s_uq FROM @sql_uq;
EXECUTE s_uq;
DEALLOCATE PREPARE s_uq;

SET @falta_ck := (
    SELECT COUNT(*) = 0 FROM information_schema.TABLE_CONSTRAINTS
     WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'CLIENTES'
       AND CONSTRAINT_NAME = 'CK_CLIENTE_CEDULA'
);
SET @sql_ck := IF(@falta_ck,
    'ALTER TABLE CLIENTES ADD CONSTRAINT CK_CLIENTE_CEDULA CHECK (CEDULA IS NULL OR CEDULA REGEXP ''^[0-9]{11}$'')',
    'DO 0');
PREPARE s_ck FROM @sql_ck;
EXECUTE s_ck;
DEALLOCATE PREPARE s_ck;

-- ---- Rutinas (copia exacta de modulos/7- CLIENTES.sql) ----
--1. INSERTAR
DELIMITER //
/*
SP_INSERTAR_CLIENTES
Da de alta un cliente nuevo limpiando nombre, telefono, email,
direccion y cedula. Obliga a que nombre, telefono, email y cedula vengan
completos, revisa que telefono, email y cedula no existan en otro cliente y
si todo esta bien responde con un mensaje y el ID creado.
(16/12/2026) P_CEDULA: se le sacan espacios y guiones ('001-1234567-8' ->
'00112345678') y tiene que quedar en 11 digitos.
*/
 DROP PROCEDURE IF EXISTS SP_INSERTAR_CLIENTES ; 
CREATE PROCEDURE SP_INSERTAR_CLIENTES(
    IN P_NOMBRE    VARCHAR(100),
    IN P_TELEFONO  VARCHAR(20),
    IN P_EMAIL     VARCHAR(100),
    IN P_DIRECCION VARCHAR(150),
    IN P_CEDULA    VARCHAR(20)
)
proc_label: BEGIN
    DECLARE v_nombre_limpio    VARCHAR(100);
    DECLARE v_telefono_limpio  VARCHAR(20);
    DECLARE v_email_limpio     VARCHAR(100);
    DECLARE v_direccion_limpia VARCHAR(150);
    DECLARE v_cedula_limpia    VARCHAR(20);

    -- 0. LIMPIEZA PROFUNDA
    SET v_nombre_limpio    = REGEXP_REPLACE(TRIM(P_NOMBRE), '[[:space:]]+', ' ');
    SET v_telefono_limpio  = TRIM(P_TELEFONO);
    SET v_email_limpio     = LOWER(TRIM(P_EMAIL));
    SET v_direccion_limpia = REGEXP_REPLACE(TRIM(P_DIRECCION), '[[:space:]]+', ' ');
    SET v_cedula_limpia    = REGEXP_REPLACE(COALESCE(P_CEDULA, ''), '[[:space:]-]', '');

    -- 1. VALIDACIONES DE OBLIGATORIEDAD
    IF v_nombre_limpio = '' OR v_telefono_limpio = '' OR v_email_limpio = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NOMBRE, TELÉFONO Y EMAIL SON OBLIGATORIOS.';
        LEAVE proc_label;
    END IF;

    IF v_cedula_limpia = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CÉDULA ES OBLIGATORIA.';
        LEAVE proc_label;
    END IF;

    IF v_cedula_limpia NOT REGEXP '^[0-9]{11}$' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CÉDULA DEBE TENER 11 DÍGITOS.';
        LEAVE proc_label;
    END IF;

    -- 2. VALIDACIÓN: DUPLICADOS (Teléfono y Email)
    IF EXISTS (SELECT 1 FROM CLIENTES WHERE TELEFONO = v_telefono_limpio) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESTE TELÉFONO YA ESTÁ REGISTRADO.';
        LEAVE proc_label;
    END IF;

    IF EXISTS (SELECT 1 FROM CLIENTES WHERE EMAIL = v_email_limpio) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESTE EMAIL YA ESTÁ REGISTRADO.';
        LEAVE proc_label;
    END IF;

    IF EXISTS (SELECT 1 FROM CLIENTES WHERE CEDULA = v_cedula_limpia) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESTA CÉDULA YA ESTÁ REGISTRADA.';
        LEAVE proc_label;
    END IF;

    -- 3. INSERCIÓN FINAL
    INSERT INTO CLIENTES (NOMBRE, CEDULA, TELEFONO, EMAIL, DIRECCION) 
    VALUES (v_nombre_limpio, v_cedula_limpia, v_telefono_limpio, v_email_limpio, v_direccion_limpia);

    -- 4. MENSAJE ESTANDARIZADO PARA C++
    SELECT CONCAT('EXITO: CLIENTE "', v_nombre_limpio, '" INSERTADO. ID: ', LAST_INSERT_ID()) AS MENSAJE;
END//
DELIMITER ;
 
--2.ACTUALIZAR

DELIMITER //

/*
SP_ACTUALIZAR_CLIENTES
Actualiza los datos que se le envien de un cliente existente.
Comprueba que el cliente exista, limpia los valores nuevos y revisa que
telefono, email y cedula no le pertenezcan a otro; lo que llegue en NULL se
queda como estaba.
(16/12/2026) P_CEDULA: NULL no la toca (asi se le carga despues a un
cliente viejo); una vez cargada no se puede borrar.
*/
DROP PROCEDURE IF EXISTS SP_ACTUALIZAR_CLIENTES ;
CREATE PROCEDURE SP_ACTUALIZAR_CLIENTES( 
    IN P_ID_CLIENTE INT,
    IN P_NOMBRE     VARCHAR(100),
    IN P_TELEFONO   VARCHAR(20),
    IN P_EMAIL      VARCHAR(100),
    IN P_DIRECCION  VARCHAR(150),
    IN P_CEDULA     VARCHAR(20)
)
proc_label: BEGIN
    -- Declaración de variables para el proceso de limpieza
    DECLARE v_nombre_limpio    VARCHAR(100);
    DECLARE v_telefono_limpio  VARCHAR(20);
    DECLARE v_email_limpio     VARCHAR(100);
    DECLARE v_dir_limpia       VARCHAR(150);
    DECLARE v_cedula_limpia    VARCHAR(20);

    -- 1. VALIDAR EXISTENCIA DEL CLIENTE
    IF NOT EXISTS (SELECT 1 FROM CLIENTES WHERE ID_CLIENTE = P_ID_CLIENTE) THEN 
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CLIENTE NO EXISTE.';
        LEAVE proc_label;
    END IF;

    -- 2. LIMPIEZA DE DATOS Y VALIDACIONES (Solo si se envían valores)
    IF P_NOMBRE IS NOT NULL THEN
        SET v_nombre_limpio = REGEXP_REPLACE(TRIM(P_NOMBRE), '[[:space:]]+', ' ');
        IF v_nombre_limpio = '' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL NOMBRE NO PUEDE ESTAR VACÍO.';
            LEAVE proc_label;
        END IF;
    END IF;

    IF P_TELEFONO IS NOT NULL THEN
        SET v_telefono_limpio = REGEXP_REPLACE(P_TELEFONO, '[[:space:]()\-]', '');
        IF v_telefono_limpio = '' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL TELÉFONO NO PUEDE ESTAR VACÍO.';
            LEAVE proc_label;
        ELSEIF EXISTS (SELECT 1 FROM CLIENTES WHERE TELEFONO = v_telefono_limpio AND ID_CLIENTE <> P_ID_CLIENTE) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL TELÉFONO YA PERTENECE A OTRO CLIENTE.';
            LEAVE proc_label;
        END IF;
    END IF;

    IF P_EMAIL IS NOT NULL THEN
        SET v_email_limpio = LOWER(REPLACE(P_EMAIL, ' ', ''));
        IF v_email_limpio = '' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMAIL NO PUEDE ESTAR VACÍO.';
            LEAVE proc_label;
        ELSEIF EXISTS (SELECT 1 FROM CLIENTES WHERE EMAIL = v_email_limpio AND ID_CLIENTE <> P_ID_CLIENTE) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMAIL YA PERTENECE A OTRO CLIENTE.';
            LEAVE proc_label;
        END IF;
    END IF;

    IF P_DIRECCION IS NOT NULL THEN
        SET v_dir_limpia = REGEXP_REPLACE(TRIM(P_DIRECCION), '[[:space:]]+', ' ');
    END IF;

    IF P_CEDULA IS NOT NULL THEN
        SET v_cedula_limpia = REGEXP_REPLACE(P_CEDULA, '[[:space:]-]', '');
        IF v_cedula_limpia = '' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CÉDULA NO SE PUEDE BORRAR.';
            LEAVE proc_label;
        ELSEIF v_cedula_limpia NOT REGEXP '^[0-9]{11}$' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CÉDULA DEBE TENER 11 DÍGITOS.';
            LEAVE proc_label;
        ELSEIF EXISTS (SELECT 1 FROM CLIENTES WHERE CEDULA = v_cedula_limpia AND ID_CLIENTE <> P_ID_CLIENTE) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA CÉDULA YA PERTENECE A OTRO CLIENTE.';
            LEAVE proc_label;
        END IF;
    END IF;

  -- 3. ACTUALIZACIÓN DINÁMICA
    UPDATE CLIENTES 
    SET 
        NOMBRE    = COALESCE(v_nombre_limpio, NOMBRE),
        TELEFONO  = COALESCE(v_telefono_limpio, TELEFONO),
        EMAIL     = COALESCE(v_email_limpio, EMAIL),
        DIRECCION = COALESCE(v_dir_limpia, DIRECCION),
        CEDULA    = COALESCE(v_cedula_limpia, CEDULA)
    WHERE ID_CLIENTE = P_ID_CLIENTE;

    -- 4. FORMA SEGURA DE RETORNAR EL MENSAJE
    -- Primero guardamos en una variable para evitar conflictos de contexto
    SET @mensaje_final = (SELECT CONCAT('EXITO: EL CLIENTE "', 
                                        COALESCE(v_nombre_limpio, NOMBRE), 
                                        '" FUE ACTUALIZADO. (EMAIL: ', 
                                        COALESCE(v_email_limpio, EMAIL), 
                                        ')') 
                          FROM CLIENTES WHERE ID_CLIENTE = P_ID_CLIENTE);

    SELECT @mensaje_final AS MENSAJE;

END //

DELIMITER ;

SELECT 'CLIENTES.CEDULA disponible; SP_INSERTAR/ACTUALIZAR_CLIENTES con P_CEDULA.' AS RESULTADO;
