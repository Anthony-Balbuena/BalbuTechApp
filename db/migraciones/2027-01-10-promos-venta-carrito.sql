-- T3 promociones-venta: listar sin prioridad todas las promociones con descuento, activas y vigentes que aplican al producto.
-- Requiere las migraciones de descuentos/promociones de venta T1.
DELIMITER //
/*
45_SP_LISTAR_PROMOS_VENTA_PRODUCTO: promociones activas, vigentes hoy y aplicables al producto.
Usa GESTIONAR_VENTAS para que vendedor de contado pueda consultarlas sin permiso de administracion
CREDITO_POLITICAS. No elige prioridad: devuelve todas las aplicables y el vendedor selecciona una.
*/
DROP PROCEDURE IF EXISTS 45_SP_LISTAR_PROMOS_VENTA_PRODUCTO //
CREATE PROCEDURE 45_SP_LISTAR_PROMOS_VENTA_PRODUCTO(IN P_ID_PRODUCTO INT)
BEGIN
    CALL SP_EXIGIR_PERMISO('GESTIONAR_VENTAS');
    IF P_ID_PRODUCTO IS NULL OR NOT EXISTS (SELECT 1 FROM PRODUCTOS WHERE ID_PRODUCTO = P_ID_PRODUCTO AND ESTADO = 'ACTIVO') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: EL PRODUCTO NO EXISTE.';
    END IF;
    SELECT PR.ID_PROMOCION, PR.NOMBRE, PR.TIPO_DESCUENTO, PR.VALOR_DESCUENTO,
           CASE WHEN PR.ID_PRODUCTO IS NOT NULL THEN 'Producto'
                WHEN PR.ID_MARCA IS NOT NULL THEN 'Marca'
                WHEN PR.ID_CATEGORIA IS NOT NULL THEN 'Categoria'
                ELSE 'General' END AS ALCANCE
      FROM PROMOCIONES_CREDITO PR
      JOIN PRODUCTOS P ON P.ID_PRODUCTO = P_ID_PRODUCTO
     WHERE PR.ESTADO = 'ACTIVA'
       AND CURDATE() BETWEEN PR.FECHA_INICIO AND PR.FECHA_FIN
       AND PR.TIPO_DESCUENTO <> 'NINGUNO' -- promociones solo de credito no se ofrecen en contado
       AND (PR.TIPO_DESCUENTO <> 'MONTO' OR PR.VALOR_DESCUENTO <= P.PRECIO)
       AND (PR.ID_PRODUCTO = P.ID_PRODUCTO OR PR.ID_MARCA = P.ID_MARCA
            OR PR.ID_CATEGORIA = P.ID_CATEGORIA
            OR (PR.ID_PRODUCTO IS NULL AND PR.ID_MARCA IS NULL AND PR.ID_CATEGORIA IS NULL))
     ORDER BY PR.NOMBRE, PR.ID_PROMOCION;
END //

DELIMITER ;
