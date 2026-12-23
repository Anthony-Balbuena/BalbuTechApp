#!/usr/bin/env bash
# Emitir solo dentro de una transaccion que termine en ROLLBACK: nada persiste.
# Cada conexion mariadb necesita su propia sesion y su propia transaccion.
sesion_prueba_sql() {
    local marca=${1:?Falta marca} rol=${2:-ADMIN}
    [[ $marca =~ ^[a-zA-Z0-9_-]+$ && $rol =~ ^[a-zA-Z0-9_-]+$ ]] || return 1
    printf '%s\n' \
      "SET @cedula_prueba=LPAD(CONV(SUBSTRING(SHA2(CONCAT('$marca', UUID()),256),1,9),16,10),11,'0');" \
      "CALL SP_INSERTAR_EMPLEADO('ZZ SESION PRUEBA', @cedula_prueba, 'VENDEDOR', 18000.00, '8097779042', 'zzsesion@test.local', NULL);" \
      "SET @emp=(SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA=@cedula_prueba);" \
      "SET @rol=(SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL='$rol');" \
      "SET @usr=CONCAT('zzt', SUBSTRING(REPLACE(UUID(),'-',''),1,20));" \
      "SET @pepper=(SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE='PEPPER_LOGIN');" \
      "INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL, CLAVE_SERVIDOR) VALUES (@usr, 'x', @emp, @rol, SHA2(CONCAT(IFNULL(@pepper,''),'dk-$marca'),256));" \
      "SET @id_u=LAST_INSERT_ID();" \
      "CALL SP_LOGIN_AUTENTICAR(@usr, 'dk-$marca');" \
      "SET @TOKEN_SESION=(SELECT TOKEN FROM SESIONES WHERE ID_USUARIO=@id_u AND EXPIRA>NOW() ORDER BY EXPIRA DESC LIMIT 1);" \
      'DELIMITER //' \
      "BEGIN NOT ATOMIC IF @TOKEN_SESION IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO SE PUDO CREAR LA SESION DE PRUEBA.'; END IF; END //" \
      'DELIMITER ;' \
      "SET @ID_USUARIO_ACTUAL=@id_u, @ID_EMPLEADO_ACTUAL=@emp;"
}
