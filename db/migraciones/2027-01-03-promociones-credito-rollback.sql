-- 2027-01-03 (promociones de credito): VUELTA ATRAS de 2027-01-03-promociones-credito.sql.
-- Re-ejecutable: sobre una base ya revertida no cambia nada (todo con guardas).
-- Se NIEGA si alguna promocion tiene FECHA_ULTIMO_CAMBIO: esa marca dice que la promocion se creo,
-- edito, cambio o activo/desactivo desde los procedimientos nuevos. Quitar la auditoria (quien y
-- cuando) es una decision del propietario, con respaldo externo: respalde, decida y, si corresponde,
-- revierta a mano. Las promociones sin la marca (cargadas por SQL antes de la migracion) no bloquean.
-- Quita: los 15 procedimientos nuevos y sus filas de permisos, la FK FK_PROMOCION_ESTADO_EMPLEADO y
-- las columnas ID_EMPLEADO_ESTADO, FECHA_ESTADO y FECHA_ULTIMO_CAMBIO. No borra filas de
-- PROMOCIONES_CREDITO ni de TASAS_CREDITO, ni toca los SP existentes (ninguno cambio).
-- Despues de revertir (igual que los demas rollbacks de credito):
--   python3 db/injectar-guardas.py <DB> --aplicar
--   bash db/aplicar-grants.sh <DB>
SET NAMES utf8mb4;

-- 0. Negarse si alguna promocion fue creada o cambiada desde los procedimientos nuevos.
SET @tiene_col_promo = (SELECT COUNT(*) FROM information_schema.COLUMNS
                         WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO'
                           AND COLUMN_NAME = 'FECHA_ULTIMO_CAMBIO');
SET @sql_promo_n = IF(@tiene_col_promo = 1,
    'SELECT COUNT(*) INTO @n_promo FROM PROMOCIONES_CREDITO WHERE FECHA_ULTIMO_CAMBIO IS NOT NULL',
    'SET @n_promo = 0');
PREPARE st_promo_n FROM @sql_promo_n;
EXECUTE st_promo_n;
DEALLOCATE PREPARE st_promo_n;

DELIMITER //
BEGIN NOT ATOMIC
    IF @n_promo > 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: HAY PROMOCIONES CREADAS O CAMBIADAS DESDE LA APP: RESPALDE Y DECIDA ANTES DE REVERTIR.';
    END IF;
END //
DELIMITER ;

-- 1. Procedimientos nuevos y sus filas de permisos.
DELETE FROM PERMISO_POR_RUTINA
 WHERE RUTINA IN ('45_SP_CREAR_PROMOCION', '45_SP_EDITAR_PROMOCION', '45_SP_AGREGAR_TASA_PROMOCION',
                  '45_SP_CAMBIAR_TASA_PROMOCION', '45_SP_BORRAR_TASA_PROMOCION', '45_SP_VALIDAR_PROMOCION',
                  '45_SP_ACTIVAR_PROMOCION', '45_SP_DESACTIVAR_PROMOCION', '45_SP_ACORTAR_PROMOCION',
                  '45_SP_BORRAR_PROMOCION', '45_SP_LISTAR_PROMOCIONES', '45_SP_LEER_PROMOCION',
                  '45_SP_VALIDAR_DATOS_PROMOCION', '45_SP_PUEDE_CAMBIAR_PROMOCION',
                  '45_SP_CALCULAR_CHOQUES_PROMOCION');
DROP PROCEDURE IF EXISTS 45_SP_CREAR_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_EDITAR_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_AGREGAR_TASA_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_CAMBIAR_TASA_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_BORRAR_TASA_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_VALIDAR_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_ACTIVAR_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_DESACTIVAR_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_ACORTAR_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_BORRAR_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_LISTAR_PROMOCIONES;
DROP PROCEDURE IF EXISTS 45_SP_LEER_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_VALIDAR_DATOS_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_PUEDE_CAMBIAR_PROMOCION;
DROP PROCEDURE IF EXISTS 45_SP_CALCULAR_CHOQUES_PROMOCION;

-- 2. Clave externa de la auditoria (si existe).
SET @tiene_fk_promo = (SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS
                        WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO'
                          AND CONSTRAINT_NAME = 'FK_PROMOCION_ESTADO_EMPLEADO');
SET @sql_fk_promo = IF(@tiene_fk_promo = 1,
    'ALTER TABLE PROMOCIONES_CREDITO DROP FOREIGN KEY FK_PROMOCION_ESTADO_EMPLEADO',
    'DO 0');
PREPARE st_fk_promo FROM @sql_fk_promo;
EXECUTE st_fk_promo;
DEALLOCATE PREPARE st_fk_promo;

-- 3. Columnas de la auditoria (las que existan).
SET @sql_cols_promo = (SELECT IF(COUNT(*) = 0, 'DO 0',
           CONCAT('ALTER TABLE PROMOCIONES_CREDITO ',
                  GROUP_CONCAT(CONCAT('DROP COLUMN ', COLUMN_NAME) ORDER BY COLUMN_NAME SEPARATOR ', ')))
         FROM information_schema.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO'
          AND COLUMN_NAME IN ('ID_EMPLEADO_ESTADO', 'FECHA_ESTADO', 'FECHA_ULTIMO_CAMBIO'));
PREPARE st_cols_promo FROM @sql_cols_promo;
EXECUTE st_cols_promo;
DEALLOCATE PREPARE st_cols_promo;
