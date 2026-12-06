/*
TABLA VACACIONES_EMPLEADOS
Guarda las solicitudes de vacaciones de cada empleado: rango de fechas y
estado (PENDIENTE, APROBADO o RECHAZADO). No deja que la fecha de fin sea
menor al inicio y si se borra el empleado se borran tambien sus vacaciones.
*/
CREATE TABLE VACACIONES_EMPLEADOS (
    ID_VACACION INT NOT NULL AUTO_INCREMENT,
    ID_EMPLEADO INT NOT NULL,
    FECHA_INICIO DATE NOT NULL,
    FECHA_FIN DATE NOT NULL,
    ESTADO ENUM(
        'PENDIENTE',
        'APROBADO',
        'RECHAZADO'
    ) NOT NULL DEFAULT 'PENDIENTE',
    FECHA_REGISTRO TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (ID_VACACION),
    CONSTRAINT CK_FECHAS_VACACIONES CHECK (FECHA_FIN >= FECHA_INICIO),
    CONSTRAINT FK_VACACIONES_EMPLEADO FOREIGN KEY (ID_EMPLEADO) REFERENCES EMPLEADOS (ID_EMPLEADO) ON DELETE CASCADE
) ENGINE = InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;


/*
SP_SOLICITAR_VACACIONES
Da de alta una solicitud de vacaciones en estado PENDIENTE. Valida que el
empleado exista, que las fechas no vengan en pasado ni invertidas, que no
se crucen con otra solicitud no rechazada y que no se pase de los 15 dias
al ano contando tambien las pendientes (reservan cupo).
*/

-- SOLICITUD
DELIMITER //
DROP PROCEDURE IF EXISTS SP_SOLICITAR_VACACIONES ;
    CREATE PROCEDURE SP_SOLICITAR_VACACIONES(
        IN P_ID_EMPLEADO INT,
        IN P_FECHA_INICIO DATE,
        IN P_FECHA_FIN    DATE
    )
    proc_label: BEGIN
        DECLARE v_dias_solicitados INT;
        DECLARE v_dias_acumulados INT;
        DECLARE v_nombre_empleado VARCHAR(100);
        DECLARE v_id_vacacion INT;

        -- 1. LIMPIEZA Y VALIDACIONES PREVIAS
        SELECT NOMBRE INTO v_nombre_empleado FROM EMPLEADOS WHERE ID_EMPLEADO = P_ID_EMPLEADO;

        IF v_nombre_empleado IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO NO EXISTE.';
            LEAVE proc_label;
        END IF;

        IF P_FECHA_INICIO < CURDATE() THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO PUEDES SOLICITAR VACACIONES EN EL PASADO.';
            LEAVE proc_label;
        END IF;

        IF P_FECHA_FIN < P_FECHA_INICIO THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA FECHA DE FIN NO PUEDE SER MENOR A LA DE INICIO.';
            LEAVE proc_label;
        END IF;

        -- 2. VALIDACIÓN DE SOLAPAMIENTO (las rechazadas no bloquean)
        IF EXISTS (
            SELECT 1 FROM VACACIONES_EMPLEADOS
            WHERE ID_EMPLEADO = P_ID_EMPLEADO
            AND ESTADO <> 'RECHAZADO'
            AND (
                (P_FECHA_INICIO BETWEEN FECHA_INICIO AND FECHA_FIN) OR
                (P_FECHA_FIN BETWEEN FECHA_INICIO AND FECHA_FIN) OR
                (FECHA_INICIO BETWEEN P_FECHA_INICIO AND P_FECHA_FIN)
            )
        ) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO YA TIENE VACACIONES PENDIENTES O APROBADAS EN ESE RANGO.';
            LEAVE proc_label;
        END IF;

        -- 3. VALIDACIÓN DE LÍMITE ANUAL (15 DÍAS): pendientes y aprobadas reservan.
        SET v_dias_solicitados = DATEDIFF(P_FECHA_FIN, P_FECHA_INICIO) + 1;

        SELECT IFNULL(SUM(DATEDIFF(FECHA_FIN, FECHA_INICIO) + 1), 0)
        INTO v_dias_acumulados
        FROM VACACIONES_EMPLEADOS
        WHERE ID_EMPLEADO = P_ID_EMPLEADO
        AND YEAR(FECHA_INICIO) = YEAR(P_FECHA_INICIO)
        AND ESTADO <> 'RECHAZADO';

        IF (v_dias_acumulados + v_dias_solicitados) > 15 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO SUPERA EL LÍMITE DE 15 DÍAS POR AÑO.';
            LEAVE proc_label;
        END IF;

        -- 4. INSERCIÓN: toda solicitud nace PENDIENTE
        INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO, FECHA_INICIO, FECHA_FIN, ESTADO)
        VALUES (P_ID_EMPLEADO, P_FECHA_INICIO, P_FECHA_FIN, 'PENDIENTE');

        -- (21/10/2026) El mensaje informaba P_ID_EMPLEADO (el empleado) como si
        -- fuera el ID de la vacacion: con admin siempre decia "(ID: 1)" aunque
        -- la fila creada fuera la 6. Los triggers del modulo son BEFORE y no
        -- insertan en otras tablas, asi que LAST_INSERT_ID() es el de esta fila.
        SET v_id_vacacion = LAST_INSERT_ID();

        -- 5. MENSAJE FINAL
        SELECT CONCAT(
            'EXITO: SOLICITUD DE VACACIONES CREADA PARA "', v_nombre_empleado,
            '" (ID: ', v_id_vacacion, ') DEL ', P_FECHA_INICIO, ' AL ', P_FECHA_FIN,
            '. QUEDA PENDIENTE DE APROBACION.'
        ) AS MENSAJE;

    END //
    DELIMITER ;

/*
SP_GESTIONAR_VACACION
Aprueba o rechaza una solicitud de vacaciones. Solo se puede resolver una
vez: si el ID no existe o la solicitud ya fue aprobada o rechazada, manda
un error y no toca nada. El UPDATE vuelve a exigir PENDIENTE para que dos
gestiones simultaneas no pisen el estado.
*/
DELIMITER //
DROP PROCEDURE IF EXISTS SP_GESTIONAR_VACACION ;
CREATE PROCEDURE SP_GESTIONAR_VACACION(
    IN P_ID_VACACION INT,
    IN P_NUEVO_ESTADO ENUM('APROBADO', 'RECHAZADO') CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci
)
proc_label: BEGIN
    DECLARE v_estado_actual VARCHAR(20) CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci DEFAULT NULL;
    DECLARE v_id_empleado INT DEFAULT NULL;
    DECLARE v_fecha_inicio DATE DEFAULT NULL;
    DECLARE v_fecha_fin DATE DEFAULT NULL;
    DECLARE v_cargo VARCHAR(50) CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci DEFAULT NULL;
    DECLARE v_cargo_actual VARCHAR(50) CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci DEFAULT NULL;
    DECLARE v_estado_empleado VARCHAR(20) CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci DEFAULT NULL;
    DECLARE v_propia_transaccion INT DEFAULT 0;
    DECLARE v_bloqueo INT DEFAULT 0;
    DECLARE v_ultimo_empleado INT DEFAULT 0;
    DECLARE v_id_empleado_bloqueo INT DEFAULT NULL;
    DECLARE v_total_cargo INT DEFAULT 0;
    DECLARE v_objetivo_activo INT DEFAULT 0;
    DECLARE v_cupo INT DEFAULT 0;
    DECLARE v_dia DATE DEFAULT NULL;
    DECLARE v_ausentes INT DEFAULT 0;
    DECLARE v_id_ausencia INT DEFAULT NULL;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_propia_transaccion = 1 THEN
            ROLLBACK;
        END IF;
        RESIGNAL;
    END;

    -- Own a transaction only when the caller has not already opened one.
    -- The employee-row locks serialize approvals for the same cargo until the
    -- update commits, so two simultaneous approvals cannot exceed the cap.
    IF @@in_transaction = 0 THEN
        START TRANSACTION;
        SET v_propia_transaccion = 1;
    END IF;

    -- Lock and read the request first; concurrent decisions on one request are
    -- still resolved by the existing PENDIENTE-only UPDATE below.
    SELECT ESTADO, ID_EMPLEADO, FECHA_INICIO, FECHA_FIN
      INTO v_estado_actual, v_id_empleado, v_fecha_inicio, v_fecha_fin
      FROM VACACIONES_EMPLEADOS
     WHERE ID_VACACION = P_ID_VACACION
     FOR UPDATE;

    IF v_estado_actual IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: VACACION NO ENCONTRADA.';
    END IF;

    IF v_estado_actual <> 'PENDIENTE' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: SOLO SE PUEDEN GESTIONAR VACACIONES PENDIENTES.';
    END IF;

    IF P_NUEVO_ESTADO IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESTADO NO VALIDO. SOLO SE PUEDE APROBAR O RECHAZAR.';
    END IF;

    IF P_NUEVO_ESTADO = 'APROBADO' THEN
        -- Read cargo, then lock every active employee in deterministic ID order.
        -- These locks are the per-cargo mutex shared by all approval calls.
        SELECT CARGO INTO v_cargo
          FROM EMPLEADOS
         WHERE ID_EMPLEADO = v_id_empleado;

        IF v_cargo IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO SE PUEDE APROBAR: EL CARGO DEL EMPLEADO NO ESTA DEFINIDO.';
        END IF;

        SET v_ultimo_empleado = 0;
        lock_cargo: LOOP
            SET v_id_empleado_bloqueo = NULL;
            SELECT MIN(ID_EMPLEADO) INTO v_id_empleado_bloqueo
              FROM EMPLEADOS
             WHERE CARGO = v_cargo
               AND ESTADO = 'ACTIVO'
               AND ID_EMPLEADO > v_ultimo_empleado
             FOR UPDATE;

            IF v_id_empleado_bloqueo IS NULL THEN
                LEAVE lock_cargo;
            END IF;

            SET v_ultimo_empleado = v_id_empleado_bloqueo;
            SET v_total_cargo = v_total_cargo + 1;
            IF v_id_empleado_bloqueo = v_id_empleado THEN
                SET v_objetivo_activo = 1;
            END IF;
        END LOOP lock_cargo;

        IF v_total_cargo = 0 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO SE PUEDE APROBAR: EL CARGO NO TIENE EMPLEADOS ACTIVOS.';
        END IF;

        -- If the target moved cargo while the roster lock was being acquired,
        -- fail closed; retrying after the change will use the right roster.
        SELECT CARGO, ESTADO INTO v_cargo_actual, v_estado_empleado
          FROM EMPLEADOS
         WHERE ID_EMPLEADO = v_id_empleado
         FOR UPDATE;
        IF NOT (v_cargo_actual <=> v_cargo) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL CARGO DEL EMPLEADO CAMBIO; VUELVA A INTENTAR LA APROBACION.';
        END IF;
        SET v_objetivo_activo = (v_estado_empleado = 'ACTIVO');
        SET v_cupo = FLOOR(v_total_cargo / 2);

        -- Check every calendar day in the requested range. Pending requests do
        -- not reserve capacity; only other active employees with APROBADO leave
        -- count. Each employee is counted once per day.
        SET v_dia = v_fecha_inicio;
        WHILE v_dia <= v_fecha_fin DO
            SET v_ausentes = 0;
            SET v_ultimo_empleado = 0;

            count_cargo_day: LOOP
                SET v_id_empleado_bloqueo = NULL;
                SELECT MIN(ID_EMPLEADO) INTO v_id_empleado_bloqueo
                  FROM EMPLEADOS
                 WHERE CARGO = v_cargo
                   AND ESTADO = 'ACTIVO'
                   AND ID_EMPLEADO > v_ultimo_empleado
                 FOR UPDATE;

                IF v_id_empleado_bloqueo IS NULL THEN
                    LEAVE count_cargo_day;
                END IF;

                SET v_ultimo_empleado = v_id_empleado_bloqueo;
                IF v_id_empleado_bloqueo <> v_id_empleado THEN
                    SET v_id_ausencia = NULL;
                    SELECT MIN(ID_VACACION) INTO v_id_ausencia
                      FROM VACACIONES_EMPLEADOS
                     WHERE ID_EMPLEADO = v_id_empleado_bloqueo
                       AND ESTADO = 'APROBADO'
                       AND FECHA_INICIO <= v_dia
                       AND FECHA_FIN >= v_dia
                     FOR UPDATE;
                    IF v_id_ausencia IS NOT NULL THEN
                        SET v_ausentes = v_ausentes + 1;
                    END IF;
                END IF;
            END LOOP count_cargo_day;

            IF v_objetivo_activo = 1 AND (v_ausentes + 1) > v_cupo THEN
                SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO SE PUEDE APROBAR: SE EXCEDE EL CUPO DE VACACIONES DEL CARGO EN EL RANGO SOLICITADO.';
            END IF;
            SET v_dia = DATE_ADD(v_dia, INTERVAL 1 DAY);
        END WHILE;
    END IF;

    -- Keep the atomic one-time transition: the row must still be PENDIENTE.
    UPDATE VACACIONES_EMPLEADOS
       SET ESTADO = P_NUEVO_ESTADO
     WHERE ID_VACACION = P_ID_VACACION
       AND ESTADO = 'PENDIENTE';

    IF ROW_COUNT() = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: SOLO SE PUEDEN GESTIONAR VACACIONES PENDIENTES.';
    END IF;

    IF v_propia_transaccion = 1 THEN
        COMMIT;
    END IF;

    SELECT CONCAT('EXITO: VACACION ID ', P_ID_VACACION, ' ACTUALIZADA A ESTADO: ', P_NUEVO_ESTADO) AS MENSAJE;
END //
DELIMITER ;

/*
SP_LISTAR_VACACIONES_PENDIENTES
Lista las solicitudes que todavia no se resolvieron, con el nombre del
empleado, para la pantalla de gestion de RRHH. Va de la mas vieja a la
mas nueva: la primera que llego se atiende primero.
*/
DELIMITER //
DROP PROCEDURE IF EXISTS SP_LISTAR_VACACIONES_PENDIENTES //
CREATE PROCEDURE SP_LISTAR_VACACIONES_PENDIENTES()
BEGIN
    SELECT
        V.ID_VACACION,
        V.ID_EMPLEADO,
        E.NOMBRE,
        V.FECHA_INICIO,
        V.FECHA_FIN,
        V.FECHA_REGISTRO
    FROM VACACIONES_EMPLEADOS V
    INNER JOIN EMPLEADOS E ON E.ID_EMPLEADO = V.ID_EMPLEADO
    WHERE V.ESTADO = 'PENDIENTE'
    ORDER BY V.FECHA_REGISTRO ASC, V.ID_VACACION ASC;
END //
DELIMITER ;

/*
SP_HISTORIAL_VACACIONES_EMPLEADO
Lista todas las vacaciones de un empleado (fechas, estado y fecha de
registro) de la mas reciente a la mas antigua, para ver su historial
completo.
*/
DELIMITER //
DROP PROCEDURE IF EXISTS SP_HISTORIAL_VACACIONES_EMPLEADO //
CREATE PROCEDURE SP_HISTORIAL_VACACIONES_EMPLEADO(IN P_ID_EMPLEADO INT)
BEGIN
    SELECT
        ID_VACACION,
        FECHA_INICIO,
        FECHA_FIN,
        ESTADO,
        FECHA_REGISTRO
    FROM VACACIONES_EMPLEADOS
    WHERE ID_EMPLEADO = P_ID_EMPLEADO
    ORDER BY FECHA_INICIO DESC, ID_VACACION DESC;
END //
DELIMITER ;

/*
SP_ACTUALIZAR_VACACIONES
Cambia las fechas de una solicitud PENDIENTE. Revisa que el registro
exista y que no haya terminado; con las fechas efectivas valida que no
esten invertidas, que no caigan en el pasado y que no se crucen con otra
solicitud no rechazada del mismo empleado. Lo que llegue en NULL se queda
como estaba. Una solicitud ya aprobada o rechazada no se puede editar.
    */

    DELIMITER //
    DROP PROCEDURE IF EXISTS SP_ACTUALIZAR_VACACIONES ;
    CREATE PROCEDURE SP_ACTUALIZAR_VACACIONES(
        IN P_ID_VACACION INT,
        IN P_NUEVA_INICIO DATE,
        IN P_NUEVA_FIN    DATE
    )
    proc_label: BEGIN
        DECLARE v_id_empleado INT;
        DECLARE v_estado VARCHAR(20);
        DECLARE v_inicio DATE;
        DECLARE v_fin DATE;
        DECLARE v_usuario VARCHAR(50);
        DECLARE v_empleado_sesion INT;
        DECLARE v_gestiona BOOLEAN DEFAULT FALSE;

        -- Keep the management permission; self-service uses the existing
        -- request permission and must also prove ownership server-side.
        SET v_usuario = (SELECT USUARIO FROM USUARIOS WHERE ID_USUARIO = FN_USUARIO_SESION());
        SET v_empleado_sesion = (SELECT ID_EMPLEADO FROM USUARIOS WHERE ID_USUARIO = FN_USUARIO_SESION());
        SET v_gestiona = SUBSTRING_INDEX(USER(), '@', 1) IN ('root', 'balbu_admin')
            OR IFNULL(FN_TIENE_PERMISO(v_usuario, 'GESTIONAR_VACACIONES_EMPLEADO'), 0) = 1;
        IF v_gestiona THEN
            CALL SP_EXIGIR_PERMISO('SP_ACTUALIZAR_VACACIONES');
        ELSE
            CALL SP_EXIGIR_PERMISO('SP_SOLICITAR_VACACIONES');
            IF v_usuario IS NULL THEN
                SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: SESION INVALIDA O VENCIDA.';
            END IF;
            IF IFNULL(FN_TIENE_PERMISO(v_usuario, 'SOLICITAR_PERMISO'), 0) = 0 THEN
                SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: SIN PERMISO PARA ESTA OPERACION.';
            END IF;
        END IF;

        -- 1. VALIDAR EXISTENCIA (y traer la fila: el resto del SP trabaja
        --    sobre las fechas efectivas, no vuelve a consultarla).
        SELECT ID_EMPLEADO, ESTADO, FECHA_INICIO, FECHA_FIN
        INTO v_id_empleado, v_estado, v_inicio, v_fin
        FROM VACACIONES_EMPLEADOS
        WHERE ID_VACACION = P_ID_VACACION;

        IF v_id_empleado IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: REGISTRO DE VACACIONES NO ENCONTRADO.';
            LEAVE proc_label;
        END IF;

        IF NOT v_gestiona AND IFNULL(v_empleado_sesion, -1) <> v_id_empleado THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: ESA SOLICITUD NO ES TUYA.';
        END IF;

        -- 2. SOLO SE EDITAN SOLICITUDES PENDIENTES
        IF v_estado <> 'PENDIENTE' THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: SOLO SE PUEDEN MODIFICAR VACACIONES PENDIENTES.';
            LEAVE proc_label;
        END IF;

        -- 3. VALIDAR QUE NO SE PUEDA MODIFICAR ALGO QUE YA PASÓ
        IF v_fin < CURDATE() THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO SE PUEDEN MODIFICAR VACACIONES QUE YA TERMINARON.';
            LEAVE proc_label;
        END IF;

        -- 4. FECHAS EFECTIVAS: lo que llega en NULL se queda como estaba.
        IF P_NUEVA_INICIO IS NOT NULL THEN
            SET v_inicio = P_NUEVA_INICIO;
        END IF;
        IF P_NUEVA_FIN IS NOT NULL THEN
            SET v_fin = P_NUEVA_FIN;
        END IF;

        -- 5. (21/11/2026) LA SOLICITUD NO PUEDE QUEDAR ARRANCANDO EN EL PASADO.
        --    Mismo criterio que el alta (SP_SOLICITAR_VACACIONES).
        IF v_inicio < CURDATE() THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA FECHA DE INICIO NO PUEDE SER ANTERIOR A HOY.';
            LEAVE proc_label;
        END IF;

        -- 6. VALIDACIÓN DE LÓGICA con las fechas EFECTIVAS (10/10/2026):
        -- cubre los 3 casos (solo inicio, solo fin, ambas); antes solo
        -- validaba si venían ambas y el resto caía al CHECK técnico.
        IF v_fin < v_inicio THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: LA FECHA DE FIN NO PUEDE SER MENOR A LA DE INICIO.';
            LEAVE proc_label;
        END IF;

        -- 7. (21/11/2026) SOLAPAMIENTO: mismo criterio que el alta (las
        --    rechazadas no bloquean), pero sin contar la propia fila; si no,
        --    cualquier edición se rechazaría contra sí misma.
        IF EXISTS (
            SELECT 1 FROM VACACIONES_EMPLEADOS
            WHERE ID_EMPLEADO = v_id_empleado
            AND ID_VACACION <> P_ID_VACACION
            AND ESTADO <> 'RECHAZADO'
            AND (
                (v_inicio BETWEEN FECHA_INICIO AND FECHA_FIN) OR
                (v_fin BETWEEN FECHA_INICIO AND FECHA_FIN) OR
                (FECHA_INICIO BETWEEN v_inicio AND v_fin)
            )
        ) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL EMPLEADO YA TIENE VACACIONES PENDIENTES O APROBADAS EN ESE RANGO.';
            LEAVE proc_label;
        END IF;

        -- 8. ACTUALIZACIÓN DINÁMICA (repite PENDIENTE como guarda atómica)
        UPDATE VACACIONES_EMPLEADOS
        SET
            FECHA_INICIO = v_inicio,
            FECHA_FIN    = v_fin
        WHERE ID_VACACION = P_ID_VACACION
          AND ESTADO = 'PENDIENTE';

        -- 9. MENSAJE DE RETORNO ESTANDARIZADO
        SELECT CONCAT('EXITO: VACACIONES (ID: ', P_ID_VACACION, ') ACTUALIZADAS CORRECTAMENTE PARA EL EMPLEADO ID: ', v_id_empleado) AS MENSAJE;

    END //
    DELIMITER ;


    /*
    12_SP_REPORTE_DIAS_CONSUMIDOS
    Devuelve el saldo de vacaciones del empleado en el ano: nombre, dias ya
    tomados (solo las APROBADAS), dias que le quedan de los 15 y si esta
    DISPONIBLE o EXCEDE LIMITE. Si el empleado no existe manda error.
    */
    DELIMITER //
    DROP PROCEDURE IF EXISTS SP_REPORTE_DIAS_CONSUMIDOS ;
    CREATE PROCEDURE SP_REPORTE_DIAS_CONSUMIDOS(
        IN P_ID_EMPLEADO INT
    )
    proc_label: BEGIN
        DECLARE v_nombre_empleado VARCHAR(100);
        DECLARE v_dias_tomados INT;

        -- 1. VALIDAR EXISTENCIA DEL EMPLEADO
        SELECT NOMBRE INTO v_nombre_empleado
        FROM EMPLEADOS
        WHERE ID_EMPLEADO = P_ID_EMPLEADO;

        IF v_nombre_empleado IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EMPLEADO NO ENCONTRADO.';
            LEAVE proc_label;
        END IF;

        -- 2. CALCULAR DÍAS TOMADOS: solo las vacaciones APROBADAS del ano.
        SELECT IFNULL(SUM(DATEDIFF(FECHA_FIN, FECHA_INICIO) + 1), 0)
        INTO v_dias_tomados
        FROM VACACIONES_EMPLEADOS
        WHERE ID_EMPLEADO = P_ID_EMPLEADO
          AND YEAR(FECHA_INICIO) = YEAR(CURDATE())
          AND ESTADO = 'APROBADO';

        -- 3. RESULTADO FINAL ESTANDARIZADO
        SELECT
            v_nombre_empleado AS NOMBRE,
            v_dias_tomados AS TOTAL_DIAS_TOMADOS,
            (15 - v_dias_tomados) AS DIAS_RESTANTES,
            IF((15 - v_dias_tomados) < 0, 'EXCEDE LÍMITE', 'DISPONIBLE') AS ESTATUS_VACACIONES
        FROM DUAL; -- DUAL es una tabla virtual para mostrar cálculos sin necesidad de FROM tablas físicas

    END //
    DELIMITER ;


    --Este SP valida que siempre se quede alguien.
    /*
    SP_VALIDAR_CUPO_VACACIONES
    Revisa si aun se pueden dar vacaciones en un cargo sin dejar menos de
    la mitad del personal disponible: devuelve TRUE o FALSE segun convenga.
    Solo cuentan las vacaciones APROBADAS. Si el cargo no existe o no tiene
    gente, manda error.
    */
    DELIMITER //
    DROP PROCEDURE IF EXISTS SP_VALIDAR_CUPO_VACACIONES ;
    CREATE PROCEDURE SP_VALIDAR_CUPO_VACACIONES(
        IN P_CARGO VARCHAR(50) CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci,
        OUT P_DISPONIBLE BOOLEAN
    )
    proc_label: BEGIN
        DECLARE v_total_cargo INT;
        DECLARE v_ausentes_hoy INT;

        -- 1. VALIDAR QUE EL CARGO EXISTA Y TENGA PERSONAL ACTIVO
        SELECT COUNT(*) INTO v_total_cargo
        FROM EMPLEADOS
        WHERE CARGO = P_CARGO
          AND ESTADO = 'ACTIVO';

        IF v_total_cargo = 0 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: CARGO NO ENCONTRADO O SIN EMPLEADOS ASIGNADOS.';
            LEAVE proc_label;
        END IF;

        -- 2. CONTAR AUSENTES ACTIVOS (solo vacaciones aprobadas hoy)
        SELECT COUNT(*) INTO v_ausentes_hoy
        FROM VACACIONES_EMPLEADOS V
        INNER JOIN EMPLEADOS E ON V.ID_EMPLEADO = E.ID_EMPLEADO
        WHERE E.CARGO = P_CARGO
          AND E.ESTADO = 'ACTIVO'
          AND V.ESTADO = 'APROBADO'
          AND CURDATE() BETWEEN V.FECHA_INICIO AND V.FECHA_FIN;

        -- 3. Para una dotación impar, solo la mitad entera puede ausentarse.
        IF (v_ausentes_hoy + 1) <= FLOOR(v_total_cargo / 2) THEN
            SET P_DISPONIBLE = TRUE;
        ELSE
            SET P_DISPONIBLE = FALSE;
        END IF;
    END //
    DELIMITER ;


    --CONSULTAR QUIENES ESTAS DE VACACIONES
    /*
    12_SP_CONSULTAR_EMPLEADOS_DE_VACACIONES
    Lista los empleados con vacaciones APROBADAS hoy, con su cargo y los dias
    que les quedan hasta volver. Si nadie esta fuera no devuelve filas y eso
    no es error.
    */
    DELIMITER //
    DROP PROCEDURE IF EXISTS SP_CONSULTAR_EMPLEADOS_DE_VACACIONES ;
    CREATE PROCEDURE SP_CONSULTAR_EMPLEADOS_DE_VACACIONES()
    BEGIN
        -- 1. CONSULTA CON LOGICA DE NEGOCIO CLARA
        SELECT
            E.ID_EMPLEADO,
            E.NOMBRE,
            E.CARGO,
            V.FECHA_INICIO,
            V.FECHA_FIN,
            -- Calculamos cuántos días le quedan de vacaciones a partir de hoy
            DATEDIFF(V.FECHA_FIN, CURDATE()) AS DIAS_PARA_RETORNAR
        FROM VACACIONES_EMPLEADOS V
        INNER JOIN EMPLEADOS E ON V.ID_EMPLEADO = E.ID_EMPLEADO
        WHERE V.ESTADO = 'APROBADO'
          AND CURDATE() BETWEEN V.FECHA_INICIO AND V.FECHA_FIN
        ORDER BY V.FECHA_FIN ASC;

        -- 2. NOTA: Si la consulta no devuelve filas, tu aplicación en C#
        -- simplemente recibirá un "Data Table" vacío, lo cual es correcto.
        -- No requiere SIGNAL porque no es un error que no haya nadie de vacaciones.
    END //
    DELIMITER ;


    --VALIDAR LIMITE DE VACACIONES
    /*
    TR_VALIDAR_LIMITE_VACACIONES
    Antes de guardar unas vacaciones suma los dias no rechazados que el
    empleado ya tiene este ano con los nuevos; si pasan de 15 bloquea el
    registro con un error. Trabaja en automatico, sin tener que llamarlo.
    */
    DELIMITER //

    DROP TRIGGER IF EXISTS TR_VALIDAR_LIMITE_VACACIONES //
    CREATE TRIGGER TR_VALIDAR_LIMITE_VACACIONES
    BEFORE INSERT ON VACACIONES_EMPLEADOS
    FOR EACH ROW
    BEGIN
        DECLARE v_dias_acumulados INT;
        DECLARE v_nuevos_dias INT;
        DECLARE v_anio_solicitado INT;

        SET v_anio_solicitado = YEAR(NEW.FECHA_INICIO);

        -- 1. Calcular días ya reservados en el MISMO AÑO de la solicitud
        -- (pendientes y aprobadas; las rechazadas no cuentan)
        SELECT IFNULL(SUM(DATEDIFF(FECHA_FIN, FECHA_INICIO) + 1), 0)
        INTO v_dias_acumulados
        FROM VACACIONES_EMPLEADOS
        WHERE ID_EMPLEADO = NEW.ID_EMPLEADO
        AND YEAR(FECHA_INICIO) = v_anio_solicitado
        AND ESTADO <> 'RECHAZADO';

        -- 2. Calcular días de la nueva solicitud
        SET v_nuevos_dias = DATEDIFF(NEW.FECHA_FIN, NEW.FECHA_INICIO) + 1;

        -- 3. Validación estricta
        IF (v_dias_acumulados + v_nuevos_dias) > 15 THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: VACACIONES DENEGADAS. EL EMPLEADO EXCEDERÍA EL LÍMITE DE 15 DÍAS ANUALES.';
        END IF;
    END //
    DELIMITER ;




    -----------------------------------------------------------------------------------------------------------------------
    ----------------------------------------------------[TRIGGER]------------------------------------------------------------
    -----------------------------------------------------------------------------------------------------------------------
    DELIMITER //
    DROP TRIGGER IF EXISTS TR_VALIDAR_LIMITE_VACACIONES_UPDATE //
    /*
    TR_VALIDAR_LIMITE_VACACIONES_UPDATE (09/10/2026)
    Gemelo del BEFORE INSERT para el UPDATE directo y SP_ACTUALIZAR_VACACIONES:
    la misma cuenta de 15 dias sin contar la propia fila que se edita y sin
    contar las rechazadas.
    */
    CREATE TRIGGER TR_VALIDAR_LIMITE_VACACIONES_UPDATE
    BEFORE UPDATE ON VACACIONES_EMPLEADOS
    FOR EACH ROW
    BEGIN
        DECLARE v_dias_acumulados INT;
        DECLARE v_nuevos_dias INT;
        DECLARE v_anio_solicitado INT;

        SET v_anio_solicitado = YEAR(NEW.FECHA_INICIO);

        SELECT IFNULL(SUM(DATEDIFF(FECHA_FIN, FECHA_INICIO) + 1), 0)
        INTO v_dias_acumulados
        FROM VACACIONES_EMPLEADOS
        WHERE ID_EMPLEADO = NEW.ID_EMPLEADO
          AND YEAR(FECHA_INICIO) = v_anio_solicitado
          AND ESTADO <> 'RECHAZADO'
          AND ID_VACACION <> NEW.ID_VACACION;

        SET v_nuevos_dias = DATEDIFF(NEW.FECHA_FIN, NEW.FECHA_INICIO) + 1;

        IF (v_dias_acumulados + v_nuevos_dias) > 15 THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: VACACIONES DENEGADAS. EL EMPLEADO EXCEDERÍA EL LÍMITE DE 15 DÍAS ANUALES.';
        END IF;
    END //
    DELIMITER ;
