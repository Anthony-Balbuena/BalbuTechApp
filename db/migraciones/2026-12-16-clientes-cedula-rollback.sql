-- ============================================================
-- 2026-12-16 - VUELTA ATRAS de 2026-12-16-clientes-cedula.sql
-- ============================================================
-- Deja CLIENTES y sus dos rutinas como estaban antes de la cedula. Solo para
-- revertir una migracion recien aplicada: SE NIEGA si algun cliente ya tiene
-- CEDULA cargada (borrarla seria perder datos). Para revertir con datos,
-- respaldar primero y decidirlo a mano.
--
--   mariadb -h 127.0.0.1 -u balbu_admin -p --database=BALBU_TECH \
--     --default-character-set=utf8mb4 \
--     < db/migraciones/2026-12-16-clientes-cedula-rollback.sql
--
-- Despues: reinyectar guardas y reponer grants igual que tras la migracion, y
-- volver a compilar la app de la version anterior (la nueva llama a los SP con
-- un parametro mas).
-- ============================================================

DELIMITER //
BEGIN NOT ATOMIC
    IF EXISTS (SELECT 1 FROM CLIENTES WHERE CEDULA IS NOT NULL) THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ROLLBACK CANCELADO: HAY CLIENTES CON CEDULA CARGADA.';
    END IF;
END//
DELIMITER ;

ALTER TABLE CLIENTES DROP CONSTRAINT IF EXISTS CK_CLIENTE_CEDULA;
ALTER TABLE CLIENTES DROP INDEX IF EXISTS UQ_CLIENTE_CEDULA;
ALTER TABLE CLIENTES DROP COLUMN IF EXISTS CEDULA;

-- ---- Rutinas anteriores (modulos/7- CLIENTES.sql antes de la cedula) ----
--1. INSERTAR
DELIMITER //
/*
SP_INSERTAR_CLIENTES
Da de alta un cliente nuevo limpiando nombre, telefono, email y
direccion. Obliga a que nombre, telefono y email vengan completos, revisa
que el telefono y el email no existan en otro cliente y si todo esta bien
responde con un mensaje y el ID creado.
*/
 DROP PROCEDURE IF EXISTS SP_INSERTAR_CLIENTES ; 
CREATE PROCEDURE SP_INSERTAR_CLIENTES(
    IN P_NOMBRE    VARCHAR(100),
    IN P_TELEFONO  VARCHAR(20),
    IN P_EMAIL     VARCHAR(100),
    IN P_DIRECCION VARCHAR(150)
)
proc_label: BEGIN
    DECLARE v_nombre_limpio    VARCHAR(100);
    DECLARE v_telefono_limpio  VARCHAR(20);
    DECLARE v_email_limpio     VARCHAR(100);
    DECLARE v_direccion_limpia VARCHAR(150);

    -- 0. LIMPIEZA PROFUNDA
    SET v_nombre_limpio    = REGEXP_REPLACE(TRIM(P_NOMBRE), '[[:space:]]+', ' ');
    SET v_telefono_limpio  = TRIM(P_TELEFONO);
    SET v_email_limpio     = LOWER(TRIM(P_EMAIL));
    SET v_direccion_limpia = REGEXP_REPLACE(TRIM(P_DIRECCION), '[[:space:]]+', ' ');

    -- 1. VALIDACIONES DE OBLIGATORIEDAD
    IF v_nombre_limpio = '' OR v_telefono_limpio = '' OR v_email_limpio = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NOMBRE, TELÉFONO Y EMAIL SON OBLIGATORIOS.';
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

    -- 3. INSERCIÓN FINAL
    INSERT INTO CLIENTES (NOMBRE, TELEFONO, EMAIL, DIRECCION) 
    VALUES (v_nombre_limpio, v_telefono_limpio, v_email_limpio, v_direccion_limpia);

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
telefono y email no le pertenezcan a otro; lo que llegue en NULL se queda
como estaba.
*/
DROP PROCEDURE IF EXISTS SP_ACTUALIZAR_CLIENTES ;
CREATE PROCEDURE SP_ACTUALIZAR_CLIENTES( 
    IN P_ID_CLIENTE INT,
    IN P_NOMBRE     VARCHAR(100),
    IN P_TELEFONO   VARCHAR(20),
    IN P_EMAIL      VARCHAR(100),
    IN P_DIRECCION  VARCHAR(150)
)
proc_label: BEGIN
    -- Declaración de variables para el proceso de limpieza
    DECLARE v_nombre_limpio    VARCHAR(100);
    DECLARE v_telefono_limpio  VARCHAR(20);
    DECLARE v_email_limpio     VARCHAR(100);
    DECLARE v_dir_limpia       VARCHAR(150);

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

  -- 3. ACTUALIZACIÓN DINÁMICA
    UPDATE CLIENTES 
    SET 
        NOMBRE    = COALESCE(v_nombre_limpio, NOMBRE),
        TELEFONO  = COALESCE(v_telefono_limpio, TELEFONO),
        EMAIL     = COALESCE(v_email_limpio, EMAIL),
        DIRECCION = COALESCE(v_dir_limpia, DIRECCION)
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

SELECT 'CLIENTES sin CEDULA; rutinas restauradas.' AS RESULTADO;
