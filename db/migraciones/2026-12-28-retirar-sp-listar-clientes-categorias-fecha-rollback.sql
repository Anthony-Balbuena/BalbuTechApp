-- S2/T3: vuelta atras manual. Reinyectar guardas y grants si corresponde.
SET NAMES utf8mb4;
DELIMITER //
DROP PROCEDURE IF EXISTS SP_LISTAR_CLIENTES //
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

DROP PROCEDURE IF EXISTS 1_SP_CATEGORIAS_POR_FECHA //
CREATE PROCEDURE 1_SP_CATEGORIAS_POR_FECHA(
    IN P_FECHA_INICIO DATETIME,
    IN P_FECHA_FIN DATETIME
)
BEGIN
    SELECT * FROM CATEGORIAS 
    WHERE FECHA_REGISTRO BETWEEN P_FECHA_INICIO AND P_FECHA_FIN;
END //
DELIMITER ;

INSERT INTO PERMISO_POR_RUTINA (RUTINA, PERMISO, EXIGIR) VALUES
    ('SP_LISTAR_CLIENTES', 'CLIENTES_VER', 1),
    ('1_SP_CATEGORIAS_POR_FECHA', 'CATEGORIAS_VER', 1)
ON DUPLICATE KEY UPDATE PERMISO = VALUES(PERMISO), EXIGIR = VALUES(EXIGIR);
