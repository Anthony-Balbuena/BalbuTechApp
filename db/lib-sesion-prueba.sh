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

# El llamador define sesion_prueba_db (mariadb -N -B); una cuenta a la vez.
# Sin --force: la limpieza confia en que el primer error (IDs que no coinciden)
# detenga el cliente antes de los DELETE y la transaccion se deshaga sola.
sesion_prueba_usuario_crear() {
    local marca=${1:?Falta marca} rol=${2:-ADMIN} salida linea emp_linea rc=0
    [[ $marca =~ ^[a-zA-Z0-9_-]{1,40}$ && $rol =~ ^[a-zA-Z0-9_-]+$ ]] || return 1
    [[ -z ${SESION_PRUEBA_ID_USUARIO:-} && -z ${SESION_PRUEBA_ID_EMPLEADO:-} ]] || return 1
    SESION_PRUEBA_MARCA=$marca
    salida=$(sesion_prueba_db <<SQL
-- La foto previa permite identificar solo el log SIN_SESION de esta conexion,
-- incluso si otra conexion agrega logs durante el alta del empleado.
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT COALESCE(MAX(ID_LOG),0) INTO @log_antes FROM LOG_PERMISO_SP;
SET @ced=LPAD(CONV(SUBSTRING(SHA2('$marca',256),1,9),16,10),11,'0');
SET @telefono=LPAD(CONV(SUBSTRING(SHA2(CONCAT('tel-', '$marca'),256),1,8),16,10),10,'0');
SET @email=CONCAT('zzt-',SUBSTRING(SHA2('$marca',256),1,24),'@test.local');
SET @usr=CONCAT('zzt',SUBSTRING(SHA2('$marca',256),1,24));
SET @rol=(SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL='$rol');
CALL SP_INSERTAR_EMPLEADO('ZZ SESION PRUEBA', @ced, 'VENDEDOR', 18000.00, @telefono, @email, NULL);
SET @emp=(SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA=@ced);
SELECT CONCAT('##EMPLEADO|',@emp,'|',@usr);
SELECT COUNT(*), COALESCE(MAX(ID_LOG),0) INTO @logs_alta, @log_alta
  FROM LOG_PERMISO_SP
 WHERE ID_LOG>@log_antes AND RUTINA='SP_INSERTAR_EMPLEADO'
   AND USUARIO IS NULL AND RESULTADO='SIN_SESION';
DELIMITER //
BEGIN NOT ATOMIC
 IF @logs_alta > 1 THEN
   SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Log de alta de sesion ambiguo';
 END IF;
END //
DELIMITER ;
DELETE FROM LOG_PERMISO_SP WHERE ID_LOG=@log_alta AND RUTINA='SP_INSERTAR_EMPLEADO'
  AND USUARIO IS NULL AND RESULTADO='SIN_SESION';
SET @pepper=(SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE='PEPPER_LOGIN');
INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL, CLAVE_SERVIDOR)
VALUES (@usr, 'x', @emp, @rol, SHA2(CONCAT(IFNULL(@pepper,''),'dk-$marca'),256));
SET @id_u=LAST_INSERT_ID();
SELECT CONCAT('##SESION|',@id_u,'|',@emp,'|',@usr);
COMMIT;
SQL
) || rc=$?
    # Los IDs se emiten antes del COMMIT: aun si falla el cliente, el trap
    # puede eliminar los registros confirmados o verificar que se revirtieron.
    emp_linea=$(printf '%s\n' "$salida" | awk -F'|' '$1=="##EMPLEADO" {print; exit}')
    if [[ -n $emp_linea ]]; then
        IFS='|' read -r _ SESION_PRUEBA_ID_EMPLEADO SESION_PRUEBA_USUARIO <<< "$emp_linea"
    fi
    linea=$(printf '%s\n' "$salida" | awk -F'|' '$1=="##SESION" {print; exit}')
    if [[ -n $linea ]]; then
        local u e nombre
        IFS='|' read -r _ u e nombre <<< "$linea"
        [[ $e == "${SESION_PRUEBA_ID_EMPLEADO:-}" && $nombre == "${SESION_PRUEBA_USUARIO:-}" ]] || return 1
        SESION_PRUEBA_ID_USUARIO=$u
    fi
    (( rc == 0 )) || return "$rc"
    [[ ${SESION_PRUEBA_ID_USUARIO:-} =~ ^[1-9][0-9]*$ && ${SESION_PRUEBA_ID_EMPLEADO:-} =~ ^[1-9][0-9]*$ && ${SESION_PRUEBA_USUARIO:-} =~ ^zzt[0-9a-f]{24}$ ]]
}

sesion_prueba_login_sql() {
    local marca=${1:?Falta marca}
    [[ $marca == "${SESION_PRUEBA_MARCA:-}" && ${SESION_PRUEBA_ID_USUARIO:-} =~ ^[1-9][0-9]*$ && ${SESION_PRUEBA_ID_EMPLEADO:-} =~ ^[1-9][0-9]*$ && ${SESION_PRUEBA_USUARIO:-} =~ ^zzt[0-9a-f]{24}$ ]] || return 1
    printf '%s\n' \
      "SET @tokens_previos=(SELECT GROUP_CONCAT(TOKEN) FROM SESIONES WHERE ID_USUARIO=$SESION_PRUEBA_ID_USUARIO);" \
      "CALL SP_LOGIN_AUTENTICAR('$SESION_PRUEBA_USUARIO', 'dk-$marca');" \
      "SET @TOKEN_SESION=(SELECT TOKEN FROM SESIONES WHERE ID_USUARIO=$SESION_PRUEBA_ID_USUARIO AND EXPIRA>NOW() AND FIND_IN_SET(TOKEN,IFNULL(@tokens_previos,''))=0 LIMIT 1);" \
      'DELIMITER //' \
      "BEGIN NOT ATOMIC IF @TOKEN_SESION IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ERROR: NO SE PUDO CREAR LA SESION DE PRUEBA.'; END IF; END //" \
      'DELIMITER ;' \
      "SET @ID_USUARIO_ACTUAL=$SESION_PRUEBA_ID_USUARIO, @ID_EMPLEADO_ACTUAL=$SESION_PRUEBA_ID_EMPLEADO;"
}

sesion_prueba_usuario_borrar() {
    local u=${SESION_PRUEBA_ID_USUARIO:-} e=${SESION_PRUEBA_ID_EMPLEADO:-} nombre=${SESION_PRUEBA_USUARIO:-} marca=${SESION_PRUEBA_MARCA:-} queda
    [[ -z $u && -z $e ]] && return 0
    [[ $e =~ ^[1-9][0-9]*$ && ( -z $u || $u =~ ^[1-9][0-9]*$ ) && $nombre =~ ^zzt[0-9a-f]{24}$ && $marca =~ ^[a-zA-Z0-9_-]{1,40}$ ]] || return 1
    u=${u:-0}
    queda=$(sesion_prueba_db <<SQL
START TRANSACTION;
-- No borrar si un ID no corresponde al marcador de esta prueba.
DELIMITER //
BEGIN NOT ATOMIC
 IF EXISTS (SELECT 1 FROM EMPLEADOS WHERE ID_EMPLEADO=$e AND EMAIL<>CONCAT('zzt-',SUBSTRING(SHA2('$marca',256),1,24),'@test.local'))
    OR EXISTS (SELECT 1 FROM USUARIOS WHERE ID_USUARIO=$u AND (ID_EMPLEADO<>$e OR USUARIO<>'$nombre')) THEN
   SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='IDs de sesion de prueba no coinciden';
 END IF;
END //
DELIMITER ;
DELETE FROM SESIONES WHERE ID_USUARIO=$u;
DELETE FROM LOG_ACCESOS WHERE ID_USUARIO=$u;
DELETE FROM LOG_PERMISO_SP WHERE USUARIO='$nombre'
  AND EXISTS (SELECT 1 FROM USUARIOS WHERE ID_USUARIO=$u AND ID_EMPLEADO=$e AND USUARIO='$nombre');
SET @logs_pendientes=(SELECT COUNT(*) FROM LOG_PERMISO_SP WHERE USUARIO='$nombre'
  AND EXISTS (SELECT 1 FROM USUARIOS WHERE ID_USUARIO=$u AND ID_EMPLEADO=$e AND USUARIO='$nombre'));
DELETE FROM LOG_USUARIOS WHERE ID_USUARIO=$u OR ID_USUARIO_ADMIN=$u;
DELETE FROM USUARIOS WHERE ID_USUARIO=$u AND ID_EMPLEADO=$e AND USUARIO='$nombre';
DELETE FROM EMPLEADOS WHERE ID_EMPLEADO=$e AND EMAIL=CONCAT('zzt-',SUBSTRING(SHA2('$marca',256),1,24),'@test.local');
COMMIT;
SELECT (SELECT COUNT(*) FROM SESIONES WHERE ID_USUARIO=$u)
     + (SELECT COUNT(*) FROM LOG_ACCESOS WHERE ID_USUARIO=$u)
     + @logs_pendientes
     + (SELECT COUNT(*) FROM LOG_USUARIOS WHERE ID_USUARIO=$u OR ID_USUARIO_ADMIN=$u)
     + (SELECT COUNT(*) FROM USUARIOS WHERE ID_USUARIO=$u)
     + (SELECT COUNT(*) FROM EMPLEADOS WHERE ID_EMPLEADO=$e);
SQL
) || return 1
    [[ $queda == 0 ]]
}
