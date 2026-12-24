-- ============================================================
-- 2026-12-19 - VUELTA ATRAS de 2026-12-19-credito-perfil.sql
-- ============================================================
-- Se niega si ya hay perfiles guardados: borrar ingreso/antiguedad requiere
-- una decision explicita y respaldo externo.
-- ============================================================

SET @has_perfil := (
    SELECT COUNT(*) FROM information_schema.TABLES
     WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PERFIL_CREDITO_CLIENTE'
);
SET @sql_perfil := IF(@has_perfil = 1,
    'SELECT COUNT(*) INTO @n_perfiles FROM PERFIL_CREDITO_CLIENTE',
    'SET @n_perfiles = 0');
PREPARE rollback_perfil FROM @sql_perfil;
EXECUTE rollback_perfil;
DEALLOCATE PREPARE rollback_perfil;

DELIMITER //
BEGIN NOT ATOMIC
    IF IFNULL(@n_perfiles, 0) > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ROLLBACK CANCELADO: HAY PERFILES DE CREDITO CON DATOS SENSIBLES.';
    END IF;
END//
DELIMITER ;

DROP PROCEDURE IF EXISTS 45_SP_GUARDAR_PERFIL_CREDITO;
DROP PROCEDURE IF EXISTS 45_SP_OBTENER_PERFIL_CREDITO;
DELETE FROM PERMISO_POR_RUTINA
 WHERE RUTINA IN ('45_SP_GUARDAR_PERFIL_CREDITO', '45_SP_OBTENER_PERFIL_CREDITO');
DROP TABLE IF EXISTS PERFIL_CREDITO_CLIENTE;
