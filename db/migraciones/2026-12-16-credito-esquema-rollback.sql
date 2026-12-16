-- ============================================================
-- 2026-12-16 - VUELTA ATRAS de 2026-12-16-credito-esquema.sql
-- ============================================================
-- Saca el esquema de credito de una base: triggers, las seis tablas y los
-- permisos CREDITO_* (con sus filas de ROL_PERMISO, por ON DELETE CASCADE).
-- SE NIEGA si ya hay contratos, cuotas, aplicaciones, promociones o tasas
-- cargadas (borrarlas seria perder datos). La politica base sembrada por la
-- migracion si se borra. Para revertir con datos: respaldar y decidir a mano.
--
--   mariadb -h 127.0.0.1 -u balbu_admin -p --database=BALBU_TECH \
--     --default-character-set=utf8mb4 \
--     < db/migraciones/2026-12-16-credito-esquema-rollback.sql
-- ============================================================

DELIMITER //
BEGIN NOT ATOMIC
    IF EXISTS (SELECT 1 FROM FINANCIAMIENTOS)
       OR EXISTS (SELECT 1 FROM CUOTAS)
       OR EXISTS (SELECT 1 FROM APLICACIONES_PAGO)
       OR EXISTS (SELECT 1 FROM PROMOCIONES_CREDITO)
       OR EXISTS (SELECT 1 FROM TASAS_CREDITO)
       OR EXISTS (SELECT 1 FROM POLITICAS_CREDITO WHERE NOMBRE <> 'POLITICA BASE') THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ROLLBACK CANCELADO: HAY DATOS DE CREDITO CARGADOS.';
    END IF;
END//
DELIMITER ;

DROP TRIGGER IF EXISTS TR_APLICACION_VALIDAR;
DROP TRIGGER IF EXISTS TR_TASA_SIN_SOLAPE_UPD;
DROP TRIGGER IF EXISTS TR_TASA_SIN_SOLAPE_INS;
DROP TABLE IF EXISTS APLICACIONES_PAGO;
DROP TABLE IF EXISTS CUOTAS;
DROP TABLE IF EXISTS FINANCIAMIENTOS;
DROP TABLE IF EXISTS TASAS_CREDITO;
DROP TABLE IF EXISTS PROMOCIONES_CREDITO;
DROP TABLE IF EXISTS POLITICAS_CREDITO;
DELETE FROM PERMISOS
 WHERE NOMBRE_PERMISO IN ('CREDITO_VENDER', 'CREDITO_COBRAR', 'CREDITO_APROBAR',
                          'CREDITO_REVERSAR', 'CREDITO_POLITICAS', 'CREDITO_VER');

SELECT 'Esquema de credito retirado.' AS RESULTADO;
