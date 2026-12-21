-- T8d S36: aplicar; aplicar manualmente a una base existente; repetible.
-- SP_LOGIN_AUTENTICAR toma la fila del usuario antes de contar fallos, asi
-- los intentos en paralelo no se saltean el bloqueo de 5 en 15 minutos.
-- Despues de aplicar o revertir:
--   python3 db/injectar-guardas.py <DB> --aplicar
--   bash db/aplicar-grants.sh <DB>
--   bash db/verificar-esquema.sh
SET NAMES utf8mb4;
DELIMITER //
DROP PROCEDURE IF EXISTS SP_LOGIN_AUTENTICAR;
CREATE PROCEDURE SP_LOGIN_AUTENTICAR(
    IN P_USUARIO VARCHAR(50),
    IN P_CREDENCIAL VARCHAR(255)
)
BEGIN
    DECLARE v_ventana INT DEFAULT 15;
    DECLARE v_max_fallos INT DEFAULT 5;
    DECLARE v_fallos INT DEFAULT 0;
    DECLARE v_minutos INT DEFAULT 0;
    DECLARE v_desde TIMESTAMP DEFAULT TIMESTAMP '1970-01-01 00:00:01';

    DECLARE v_id INT DEFAULT NULL;
    DECLARE v_id_emp INT DEFAULT NULL;
    DECLARE v_estado VARCHAR(20) DEFAULT NULL;
    DECLARE v_rol INT DEFAULT NULL;
    DECLARE v_rol_nombre VARCHAR(50) DEFAULT NULL;
    DECLARE v_serv VARCHAR(128) DEFAULT NULL;
    DECLARE v_clave VARCHAR(512) DEFAULT NULL;
    DECLARE v_salt VARCHAR(64) DEFAULT NULL;
    DECLARE v_iter INT DEFAULT NULL;
    DECLARE v_esperado VARCHAR(128) DEFAULT NULL;
    DECLARE v_ok TINYINT DEFAULT 0;
    DECLARE v_pepper VARCHAR(255) DEFAULT NULL;
    DECLARE v_token CHAR(64) DEFAULT NULL;
    DECLARE v_lock INT DEFAULT NULL;
    DECLARE v_propia TINYINT DEFAULT 0;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia = 1 THEN ROLLBACK; END IF;
        RESIGNAL;
    END;

    -- (T8d, S36) Intentos del mismo usuario de a uno: se toma su fila hasta
    -- registrar el intento, asi dos logins en paralelo no leen el mismo
    -- conteo de fallos y no se saltean el bloqueo de 5 (mismo patron que
    -- 45_SP_AUTORIZAR_CREDITO). Si el llamador ya abrio una transaccion,
    -- se usa la suya y no se confirma aca.
    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia = 1;
    END IF;
    SELECT ID_USUARIO INTO v_lock
      FROM USUARIOS WHERE USUARIO = P_USUARIO COLLATE utf8mb4_unicode_ci
       FOR UPDATE;

    -- 1) Bloqueo: cuenta los fallos posteriores al ultimo EXITOSO.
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
        IF v_minutos < 1 THEN SET v_minutos = 1; END IF;
        SELECT 'BLOQUEADO' AS RESULTADO, v_minutos AS MINUTOS,
               NULL AS ID_USUARIO, NULL AS ID_EMPLEADO, NULL AS USUARIO_BD,
               NULL AS ESTADO_BD, NULL AS ID_ROL, NULL AS NOMBRE_ROL,
               NULL AS TOKEN;
    ELSE
        SELECT ID_USUARIO, ID_EMPLEADO, ESTADO, ID_ROL, CLAVE_SERVIDOR,
               CONTRASENA, SALT_LOGIN, ITER_LOGIN
          INTO v_id, v_id_emp, v_estado, v_rol, v_serv, v_clave, v_salt, v_iter
          FROM USUARIOS
         WHERE USUARIO = P_USUARIO COLLATE utf8mb4_unicode_ci
         LIMIT 1;

        IF v_id IS NULL THEN
            CALL SP_REGISTRAR_ACCESO(NULL, P_USUARIO, 'FALLIDO');
            SELECT 'CLAVE' AS RESULTADO, 0 AS MINUTOS,
                   NULL AS ID_USUARIO, NULL AS ID_EMPLEADO, NULL AS USUARIO_BD,
                   NULL AS ESTADO_BD, NULL AS ID_ROL, NULL AS NOMBRE_ROL,
                   NULL AS TOKEN;
        ELSE
            -- 2) Comparacion segun el formato guardado.
            IF v_serv IS NOT NULL THEN
                SELECT VALOR INTO v_pepper
                  FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN' COLLATE utf8mb4_unicode_ci;
                SET v_esperado = SHA2(CONCAT(IFNULL(v_pepper, ''), P_CREDENCIAL), 256);
                SET v_ok = (v_esperado = v_serv);
            ELSEIF v_clave IS NOT NULL AND v_clave LIKE 'pbkdf2$%' THEN
                SET v_esperado = SUBSTRING_INDEX(v_clave, '$', -1);
                SET v_ok = (v_esperado = P_CREDENCIAL);
            ELSE
                SET v_ok = (v_clave IS NOT NULL AND v_clave = P_CREDENCIAL);
            END IF;

            IF v_ok = 1 THEN
                IF IFNULL(v_estado, '') <> 'ACTIVO' THEN
                    CALL SP_REGISTRAR_ACCESO(v_id, P_USUARIO, 'INACTIVO');
                    SELECT 'INACTIVO' AS RESULTADO, 0 AS MINUTOS,
                           NULL AS ID_USUARIO, NULL AS ID_EMPLEADO, NULL AS USUARIO_BD,
                           NULL AS ESTADO_BD, NULL AS ID_ROL, NULL AS NOMBRE_ROL,
                           NULL AS TOKEN;
                ELSE
                    -- 3) Migracion al formato del servidor en el primer login.
                    IF v_serv IS NULL THEN
                        IF v_salt IS NULL AND v_clave LIKE 'pbkdf2$%' THEN
                            SET v_salt = SUBSTRING_INDEX(SUBSTRING_INDEX(v_clave, '$', 3), '$', -1);
                            SET v_iter = CAST(SUBSTRING_INDEX(SUBSTRING_INDEX(v_clave, '$', 2), '$', -1) AS UNSIGNED);
                        END IF;
                        IF v_salt IS NOT NULL THEN
                            SELECT VALOR INTO v_pepper
                              FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN' COLLATE utf8mb4_unicode_ci;
                            UPDATE USUARIOS
                               SET SALT_LOGIN = v_salt,
                                   ITER_LOGIN = IFNULL(v_iter, 100000),
                                   CLAVE_SERVIDOR = SHA2(CONCAT(IFNULL(v_pepper, ''), P_CREDENCIAL), 256),
                                   CONTRASENA = NULL
                             WHERE ID_USUARIO = v_id;
                        END IF;
                    END IF;

                    CALL SP_REGISTRAR_ACCESO(v_id, P_USUARIO, 'EXITOSO');

                    -- 4) Token de sesion. Se limpian los vencidos de paso.
                    DELETE FROM SESIONES WHERE EXPIRA < NOW();
                    SET v_token = LOWER(SHA2(CONCAT(UUID(), UUID(), RAND(), NOW(6), v_id), 256));
                    INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA)
                    VALUES (v_token, v_id, NOW() + INTERVAL 12 HOUR);

                    SELECT R.NOMBRE_ROL INTO v_rol_nombre
                      FROM ROLES R WHERE R.ID_ROL = v_rol;

                    SELECT 'OK' AS RESULTADO, 0 AS MINUTOS,
                           v_id AS ID_USUARIO, v_id_emp AS ID_EMPLEADO,
                           P_USUARIO AS USUARIO_BD, v_estado AS ESTADO_BD,
                           v_rol AS ID_ROL, v_rol_nombre AS NOMBRE_ROL,
                           v_token AS TOKEN;
                END IF;
            ELSE
                CALL SP_REGISTRAR_ACCESO(v_id, P_USUARIO, 'FALLIDO');
                SELECT 'CLAVE' AS RESULTADO, 0 AS MINUTOS,
                       NULL AS ID_USUARIO, NULL AS ID_EMPLEADO, NULL AS USUARIO_BD,
                       NULL AS ESTADO_BD, NULL AS ID_ROL, NULL AS NOMBRE_ROL,
                       NULL AS TOKEN;
            END IF;
        END IF;
    END IF;
    IF v_propia = 1 THEN COMMIT; END IF;
END//
DELIMITER ;
