-- Active: 1775068811273@@127.0.0.1@3306@BALBU_TECH
/*
TABLA CONFIGURACION
Guarda los ajustes del sistema como pares de clave y valor: porcentaje de
impuesto, dias de garantia, nombre de la tienda, etc.
Asi se cambian los ajustes sin tocar el codigo.
*/
CREATE TABLE CONFIGURACION (
    ID_CONFIG INT NOT NULL AUTO_INCREMENT,
    CLAVE VARCHAR(50) NOT NULL UNIQUE, -- Ej: 'PORCENTAJE_IMPUESTO', 'DIAS_GARANTIA_DEFECTO'
    VALOR VARCHAR(100) NOT NULL,
    DESCRIPCION VARCHAR(200),
    PRIMARY KEY (ID_CONFIG)
) ENGINE = InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Ejemplo de datos iniciales
INSERT IGNORE INTO CONFIGURACION (CLAVE, VALOR, DESCRIPCION) VALUES 
('ITBIS', '18', 'Impuesto sobre transferencia de bienes y servicios'),
('DIAS_GARANTIA', '30', 'Días de garantía por defecto en productos'),
('NOMBRE_TIENDA', 'BALBU_TECH', 'Nombre que aparecerá en los tickets'),
-- Datos de la empresa que se imprimen en los contratos. Nacen vacios: se
-- completan con un UPDATE cuando el dueño los tenga (no hay que tocar codigo).
('RNC', '', 'RNC de la empresa (contratos)'),
('CIUDAD', '', 'Ciudad de la empresa (contratos)'),
('DIRECCION_EMPRESA', '', 'Direccion fiscal de la empresa (contratos)'),
('REPRESENTANTE', '', 'Representante legal que firma los contratos'),
('CEDULA_REPRESENTANTE', '', 'Cedula del representante legal');
-----------------------------------------------------------------------------------------------------------------------
-----------------------------------------[FUNCION TASA ITBIS}------------------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------
DELIMITER //
DROP FUNCTION IF EXISTS FN_TASA_ITBIS ;
/*
FN_TASA_ITBIS (13/10/2026)
Tasa vigente para mostrar precios con impuesto en la app. Si falta o es
invalida, devuelve 18. Solo lectura.
*/
CREATE FUNCTION FN_TASA_ITBIS()
RETURNS DECIMAL(5, 2)
READS SQL DATA
BEGIN
    DECLARE V_TASA DECIMAL(5, 2) DEFAULT 18.00;
    DECLARE V_TXT VARCHAR(100);
    SELECT VALOR INTO V_TXT FROM CONFIGURACION WHERE CLAVE = 'ITBIS' LIMIT 1;
    IF V_TXT IS NOT NULL AND V_TXT + 0 > 0 THEN
        SET V_TASA = V_TXT + 0;
    END IF;
    RETURN V_TASA;
END //
DELIMITER ;

-----------------------------------------------------------------------------------------------------------------------
-----------------------------------------[Store procedure]-------------------------------------------------------------
-----------------------------------------------------------------------------------------------------------------------
DELIMITER //
DROP PROCEDURE IF EXISTS SP_ACTUALIZAR_CONFIGURACION_EMPRESA //
/*
SP_ACTUALIZAR_CONFIGURACION_EMPRESA
Guarda los datos de la empresa que salen en los contratos (tienda, RNC, ciudad,
direccion, representante y su cedula) en CONFIGURACION. Cada dato admite hasta 100
caracteres; un valor mas largo corta con error. Vacio se guarda como cadena vacia.
Permiso: GESTIONAR_CONFIGURACION (EXIGIR = 1 en produccion; la guarda la inyecta
db/injectar-guardas.py, por eso el cuerpo de aqui no la lleva).
*/
CREATE PROCEDURE SP_ACTUALIZAR_CONFIGURACION_EMPRESA(
    IN P_NOMBRE_TIENDA VARCHAR(100),
    IN P_RNC VARCHAR(100),
    IN P_CIUDAD VARCHAR(100),
    IN P_DIRECCION_EMPRESA VARCHAR(100),
    IN P_REPRESENTANTE VARCHAR(100),
    IN P_CEDULA_REPRESENTANTE VARCHAR(100)
)
BEGIN
    IF CHAR_LENGTH(IFNULL(P_NOMBRE_TIENDA, '')) > 100
       OR CHAR_LENGTH(IFNULL(P_RNC, '')) > 100
       OR CHAR_LENGTH(IFNULL(P_CIUDAD, '')) > 100
       OR CHAR_LENGTH(IFNULL(P_DIRECCION_EMPRESA, '')) > 100
       OR CHAR_LENGTH(IFNULL(P_REPRESENTANTE, '')) > 100
       OR CHAR_LENGTH(IFNULL(P_CEDULA_REPRESENTANTE, '')) > 100 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'ERROR: CADA DATO DE EMPRESA ADMITE HASTA 100 CARACTERES.';
    END IF;

    INSERT INTO CONFIGURACION (CLAVE, VALOR, DESCRIPCION) VALUES
        ('NOMBRE_TIENDA', IFNULL(P_NOMBRE_TIENDA, ''), 'Nombre que aparecerá en los tickets y contratos'),
        ('RNC', IFNULL(P_RNC, ''), 'RNC de la empresa (contratos)'),
        ('CIUDAD', IFNULL(P_CIUDAD, ''), 'Ciudad de la empresa (contratos)'),
        ('DIRECCION_EMPRESA', IFNULL(P_DIRECCION_EMPRESA, ''), 'Direccion fiscal de la empresa (contratos)'),
        ('REPRESENTANTE', IFNULL(P_REPRESENTANTE, ''), 'Representante legal que firma los contratos'),
        ('CEDULA_REPRESENTANTE', IFNULL(P_CEDULA_REPRESENTANTE, ''), 'Cedula del representante legal')
    ON DUPLICATE KEY UPDATE
        VALOR = VALUES(VALOR),
        DESCRIPCION = VALUES(DESCRIPCION);

    SELECT 'EXITO: CONFIGURACION DE EMPRESA ACTUALIZADA.' AS MENSAJE;
END
//
DELIMITER ;
