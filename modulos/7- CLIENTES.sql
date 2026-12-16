-- Active: 1788274174973@@127.0.0.1@3306@BALBU_TECH
/*
TABLA CLIENTES
Guarda los clientes de la tienda: nombre, cedula, telefono, email y direccion.
Nombre, telefono y email son obligatorios, unicos y con formato valido
(el email debe llevar @). Todo cliente arranca ACTIVO y cada uno tiene su
fecha de registro.
(16/12/2026) CEDULA: 11 digitos sin guiones, unica. La columna admite NULL
solo por los clientes que ya existian antes de la migracion
db/migraciones/2026-12-16-clientes-cedula.sql; SP_INSERTAR_CLIENTES la exige
en toda alta nueva (garantias y ventas fiadas).
*/
CREATE TABLE CLIENTES (
    ID_CLIENTE INT NOT NULL AUTO_INCREMENT,
    NOMBRE VARCHAR(100) NOT NULL,
    CEDULA CHAR(11) NULL,
    TELEFONO VARCHAR(20) NOT NULL UNIQUE,
    EMAIL VARCHAR(100) NOT NULL UNIQUE,
    DIRECCION VARCHAR(150),
    ESTADO ENUM('ACTIVO', 'INACTIVO') NOT NULL DEFAULT 'ACTIVO',
    FECHA_REGISTRO TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (ID_CLIENTE),
    CONSTRAINT CK_CLIENTE_EMAIL CHECK (EMAIL LIKE '%@%.%'),
    CONSTRAINT CK_CLIENTE_NOMBRE CHECK (CHAR_LENGTH(TRIM(NOMBRE)) > 0),
    CONSTRAINT CK_CLIENTE_CEDULA CHECK (CEDULA IS NULL OR CEDULA REGEXP '^[0-9]{11}$'),
    -- Una cedula no puede repetirse entre clientes (los NULL no chocan).
    UNIQUE KEY UQ_CLIENTE_CEDULA (CEDULA),
    -- Busca clientes por su nombre, util para localizarlos rapido en el sistema.
    INDEX IX_CLIENTE_NOMBRE (NOMBRE)
) ENGINE = InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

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

--BUSCAR

DELIMITER //

/*
SP_LISTAR_CLIENTES
Lista o busca clientes por texto libre: coincide con nombre, telefono o
email. Si el filtro viene vacio o NULL devuelve todos, siempre ordenados
por nombre.
*/
DROP PROCEDURE IF EXISTS SP_LISTAR_CLIENTES ;
CREATE PROCEDURE SP_LISTAR_CLIENTES(
    IN P_FILTRO VARCHAR(100)
)
proc_label: BEGIN
    -- 1. LIMPIEZA DEL FILTRO
    -- Si el filtro es NULL o está vacío, lo tratamos como vacío para la búsqueda
    DECLARE v_filtro_limpio VARCHAR(100);
    SET v_filtro_limpio = IFNULL(TRIM(P_FILTRO), '');

    -- 2. BÚSQUEDA DINÁMICA
    -- Usamos LIKE CONCAT para encontrar coincidencias en nombre, teléfono o email
    SELECT 
        ID_CLIENTE, 
        NOMBRE, 
        TELEFONO, 
        EMAIL, 
        DIRECCION, 
        ESTADO, 
        FECHA_REGISTRO
    FROM CLIENTES
    WHERE (v_filtro_limpio = '' 
           OR NOMBRE LIKE CONCAT('%', v_filtro_limpio, '%') 
           OR TELEFONO LIKE CONCAT('%', v_filtro_limpio, '%')
           OR EMAIL LIKE CONCAT('%', v_filtro_limpio, '%'))
    ORDER BY NOMBRE ASC;

END //

DELIMITER ;

--TOGLER CAMBIAR ESTADO 

/*
SP_TOGGLE_ESTADO_CLIENTES
Le da la vuelta al estado del cliente: de ACTIVO a INACTIVO y viceversa.
Si el ID no existe manda un error; si existe responde con un mensaje
diciendo si quedo activado o desactivado.
*/
DROP PROCEDURE IF EXISTS SP_TOGGLE_ESTADO_CLIENTES;
DELIMITER //
CREATE PROCEDURE SP_TOGGLE_ESTADO_CLIENTES(IN P_ID_CLIENTE INT)
BEGIN
    -- 1. Validamos si el cliente existe
    IF NOT EXISTS (SELECT 1 FROM CLIENTES WHERE ID_CLIENTE = P_ID_CLIENTE) THEN
        SIGNAL SQLSTATE '45000' 
        SET MESSAGE_TEXT = 'ERROR: EL ID DEL CLIENTE NO EXISTE.';
    ELSE
        -- 2. Hacemos el Toggler
        UPDATE CLIENTES 
        SET ESTADO = IF(ESTADO = 'ACTIVO', 'INACTIVO', 'ACTIVO')
        WHERE ID_CLIENTE = P_ID_CLIENTE;
        
        -- 3. Enviamos el mensaje de éxito
        SELECT CONCAT('SISTEMA: CLIENTE ', IF(ESTADO='ACTIVO', 'ACTIVADO', 'DESACTIVADO'), ' EXITOSAMENTE.') AS MENSAJE 
        FROM CLIENTES 
        WHERE ID_CLIENTE = P_ID_CLIENTE;
    END IF;
END //
DELIMITER ;


----------------------------------------------------------------------------------------------------
-----------------------------------------[TRIGERR}--------------------------------------------------
----------------------------------------------------------------------------------------------------

DELIMITER //

-- 1. Trigger para registrar nuevos clientes
/*
TR_AUDIT_CLIENTES_INSERT
Se dispara solo al insertar un cliente y anota en la bitacora la tabla,
el ID, la accion, el usuario y los datos nuevos. Trabaja en automatico.

(12/11/2026) El actor sale de @ID_USUARIO_ACTUAL, que la app deja en la
conexion al iniciar sesion. Antes guardaba CURRENT_USER(), que es el usuario
de MySQL (siempre balbu_app) y no decia quien hizo el cambio. Si la variable
no esta o el usuario ya no existe, cae a USER() para no perder la fila.
*/
DROP TRIGGER IF EXISTS TR_AUDIT_CLIENTES_INSERT ;
CREATE TRIGGER TR_AUDIT_CLIENTES_INSERT
AFTER INSERT ON CLIENTES
FOR EACH ROW
BEGIN
    INSERT INTO AUDITORIA_SISTEMA (TABLA_AFECTADA, ID_REGISTRO_AFECTADO, ACCION, USUARIO_SISTEMA, VALOR_NUEVO)
    VALUES ('CLIENTES', NEW.ID_CLIENTE, 'INSERT',
            IFNULL((SELECT USUARIO FROM USUARIOS WHERE ID_USUARIO = @ID_USUARIO_ACTUAL), USER()),
            CONCAT('Nombre: ', NEW.NOMBRE, ', Email: ', NEW.EMAIL));
END //

-- 2. Trigger para registrar cambios en clientes existentes
/*
TR_AUDIT_CLIENTES_UPDATE
Se dispara al actualizar un cliente y guarda en la bitacora los valores
antes y despues del cambio junto con el usuario. Trabaja en automatico,
sin tener que llamarlo. El actor se resuelve igual que en el INSERT.
*/
DROP TRIGGER IF EXISTS TR_AUDIT_CLIENTES_UPDATE ;
CREATE TRIGGER TR_AUDIT_CLIENTES_UPDATE
AFTER UPDATE ON CLIENTES
FOR EACH ROW
BEGIN
    INSERT INTO AUDITORIA_SISTEMA (TABLA_AFECTADA, ID_REGISTRO_AFECTADO, ACCION, USUARIO_SISTEMA, VALOR_ANTERIOR, VALOR_NUEVO)
    VALUES ('CLIENTES', OLD.ID_CLIENTE, 'UPDATE',
            IFNULL((SELECT USUARIO FROM USUARIOS WHERE ID_USUARIO = @ID_USUARIO_ACTUAL), USER()),
            CONCAT('Nombre: ', OLD.NOMBRE, ', Email: ', OLD.EMAIL),
            CONCAT('Nombre: ', NEW.NOMBRE, ', Email: ', NEW.EMAIL));
END //

DELIMITER ;


-- (08/11/2026) El cliente de ejemplo ya NO se carga aca: los modulos .sql
-- importan las tablas vacias a proposito. Si lo necesitas para probar, va en un
-- script de seed (INSERT IGNORE), no en el modulo. Con el CALL, cada reimport
-- fallaba con 1644 y db/import.sh salia en 1 ANTES de inyectar las guardas.