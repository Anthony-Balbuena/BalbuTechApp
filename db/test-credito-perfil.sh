#!/usr/bin/env bash
# T6a: perfil de credito y frontera de permisos.
# Toda la fixture vive en una transaccion y se revierte; nunca toca el fixture
# persistente T4c ni el turno abierto.
set -u

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:?Falta DB_ADMIN_USER}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO correr este test contra $DB_NAME. Usa BALBU_TECH_TEST o BALBU_TECH_TEST_LAB." >&2; exit 2 ;;
esac

M() {
    MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" \
        --default-character-set=utf8mb4 -N -B --database="$DB_NAME" "$@" 2>&1
}

SQL=$(cat <<'SQL'
DELIMITER //
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci//
START TRANSACTION//

CALL SP_INSERTAR_EMPLEADO('ZZ T6 VENDEDOR', '00177700601', 'VENDEDOR', 15000.00,
                           '8097770601', 'zz-t6-vendedor@test.local', NULL)//
SET @emp_v = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00177700601')//
CALL SP_INSERTAR_EMPLEADO('ZZ T6 CONTABILIDAD', '00177700602', 'CONTABILIDAD', 18000.00,
                           '8097770602', 'zz-t6-contabilidad@test.local', NULL)//
SET @emp_c = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00177700602')//
SET @pepper = (SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN')//
INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL)
VALUES ('zz_t6_vendedor', 'x', @emp_v, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'VENDEDOR')),
       ('zz_t6_contabilidad', 'x', @emp_c, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'CONTABILIDAD'))//
UPDATE USUARIOS SET CLAVE_SERVIDOR = SHA2(CONCAT(IFNULL(@pepper, ''), 't6-vendedor'), 256)
 WHERE USUARIO = 'zz_t6_vendedor'//
UPDATE USUARIOS SET CLAVE_SERVIDOR = SHA2(CONCAT(IFNULL(@pepper, ''), 't6-contabilidad'), 256)
 WHERE USUARIO = 'zz_t6_contabilidad'//
CALL SP_INSERTAR_CLIENTES('ZZ T6 PERFIL', '8097770621', 'zz-t6-cliente@test.local', NULL, '00277700601')//
SET @cli = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700601')//
SET @fecha_inicio = DATE_SUB(CURDATE(), INTERVAL 24 MONTH)//

-- Login publico: la tabla SESIONES solo entrega el token al contexto de prueba.
CALL SP_LOGIN_AUTENTICAR('zz_t6_vendedor', 't6-vendedor')//
SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zz_t6_vendedor')//
SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)//
SET @ID_USUARIO_ACTUAL = @id_u//
SET @ID_EMPLEADO_ACTUAL = @emp_v//

SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_GUARDAR_PERFIL_CREDITO(@cli, 25000.00, @fecha_inicio);
END//
SELECT CONCAT('##SAVE|', IF(@err IS NULL, 'OK', CONCAT('ERR:', @err)))//
SELECT CONCAT('##EXPECTED|', @cli, '|25000.00|', DATE_FORMAT(@fecha_inicio, '%Y-%m-%d'), '|', @emp_v)//
SELECT '##PROFILE'//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_OBTENER_PERFIL_CREDITO(@cli);
END//
SELECT CONCAT('##READ|', IF(@err IS NULL, 'OK', CONCAT('ERR:', @err)))//
SELECT '##PROFILE_END'//

-- Actualizar el mismo perfil debe reemplazar los valores y conservar la auditoria.
SET @fecha_actualizada = DATE_SUB(CURDATE(), INTERVAL 36 MONTH)//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_GUARDAR_PERFIL_CREDITO(@cli, 30000.00, @fecha_actualizada);
END//
SELECT CONCAT('##UPDATE|', IF(@err IS NULL, 'OK', CONCAT('ERR:', @err)))//
SELECT CONCAT('##EXPECTED_UPDATE|', @cli, '|30000.00|', DATE_FORMAT(@fecha_actualizada, '%Y-%m-%d'), '|', @emp_v)//
SELECT '##UPDATED_PROFILE'//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_OBTENER_PERFIL_CREDITO(@cli);
END//
SELECT CONCAT('##UPDATED_READ|', IF(@err IS NULL, 'OK', CONCAT('ERR:', @err)))//
SELECT '##UPDATED_PROFILE_END'//

-- Entrada invalida: error exacto y el perfil previo debe seguir intacto.
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_GUARDAR_PERFIL_CREDITO(@cli, 0.00, DATE_SUB(CURDATE(), INTERVAL 24 MONTH));
END//
SELECT CONCAT('##INVALID|', IFNULL(@err, 'NULL'))//
SELECT '##AFTER_INVALID'//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_OBTENER_PERFIL_CREDITO(@cli);
END//
SELECT CONCAT('##AFTER_READ|', IF(@err IS NULL, 'OK', CONCAT('ERR:', @err)))//
SELECT '##AFTER_INVALID_END'//

-- La fecha laboral futura tampoco puede alterar el registro.
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_GUARDAR_PERFIL_CREDITO(@cli, 25000.00, DATE_ADD(CURDATE(), INTERVAL 1 DAY));
END//
SELECT CONCAT('##FUTURE|', IFNULL(@err, 'NULL'))//
SELECT '##AFTER_FUTURE'//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_OBTENER_PERFIL_CREDITO(@cli);
END//
SELECT CONCAT('##AFTER_FUTURE_READ|', IF(@err IS NULL, 'OK', CONCAT('ERR:', @err)))//
SELECT '##AFTER_FUTURE_END'//

-- CREDITO_VER permite ver cartera, pero no leer ni modificar sueldo/antiguedad.
CALL SP_LOGIN_AUTENTICAR('zz_t6_contabilidad', 't6-contabilidad')//
SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zz_t6_contabilidad')//
SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)//
SET @ID_USUARIO_ACTUAL = @id_u//
SET @ID_EMPLEADO_ACTUAL = @emp_c//
SELECT '##DENY_READ_BEGIN'//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_OBTENER_PERFIL_CREDITO(@cli);
END//
SELECT CONCAT('##DENY_READ|', IFNULL(@err, 'NULL'))//
SELECT '##DENY_READ_END'//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_GUARDAR_PERFIL_CREDITO(@cli, 40000.00, DATE_SUB(CURDATE(), INTERVAL 36 MONTH));
END//
SELECT CONCAT('##DENY_WRITE|', IFNULL(@err, 'NULL'))//

-- Volver al vendedor: la denegacion tampoco debe cambiar datos ni auditoria.
CALL SP_LOGIN_AUTENTICAR('zz_t6_vendedor', 't6-vendedor')//
SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zz_t6_vendedor')//
SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)//
SET @ID_USUARIO_ACTUAL = @id_u//
SET @ID_EMPLEADO_ACTUAL = @emp_v//
SELECT '##AFTER_DENIED_WRITE'//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_OBTENER_PERFIL_CREDITO(@cli);
END//
SELECT CONCAT('##AFTER_DENIED_READ|', IF(@err IS NULL, 'OK', CONCAT('ERR:', @err)))//
SELECT '##AFTER_DENIED_WRITE_END'//

SELECT '##FIN'//
ROLLBACK//
DELIMITER ;
SQL
)

OUT=$(printf '%s\n' "$SQL" | M)
rc=$?
fallos=0
espera() {
    local esperado="$1" descripcion="$2" obtenido
    obtenido=$(printf '%s\n' "$OUT" | grep -F "$descripcion" | tail -n 1 || true)
    if [ "$obtenido" = "$esperado" ]; then
        echo "OK: $descripcion"
    else
        echo "FALLO: $descripcion (obtenido: ${obtenido:-<vacio>}; esperado: $esperado)" >&2
        fallos=$((fallos + 1))
    fi
}

espera '##SAVE|OK' '##SAVE|'
espera '##READ|OK' '##READ|'
expected=$(printf '%s\n' "$OUT" | grep '^##EXPECTED|' | tail -n 1 | cut -d'|' -f2-5)
profile=$(printf '%s\n' "$OUT" | awk '/^##PROFILE$/ {p=1; next} /^##PROFILE_END$/ {p=0} p' | awk -F '\t' '$1 ~ /^[0-9]+$/ {print; exit}')
expected_prefix=$(printf '%s\n' "$profile" | awk -F '\t' '{print $1 "|" $2 "|" $3 "|" $4}')
if [ -n "$profile" ] && [ "$expected_prefix" = "$expected" ] \
    && printf '%s\n' "$profile" | awk -F '\t' '$5 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/ {ok=1} END {exit !ok}'; then
    echo 'OK: perfil guarda ingreso/antiguedad y audita empleado/fecha'
else
    echo "FALLO: el perfil no devolvio los valores/auditoria esperados (obtenido: ${profile:-<vacio>}; esperado: $expected)" >&2
    fallos=$((fallos + 1))
fi
espera '##UPDATE|OK' '##UPDATE|'
espera '##UPDATED_READ|OK' '##UPDATED_READ|'
expected_update=$(printf '%s\n' "$OUT" | grep '^##EXPECTED_UPDATE|' | tail -n 1 | cut -d'|' -f2-5)
updated_profile=$(printf '%s\n' "$OUT" | awk '/^##UPDATED_PROFILE$/ {p=1; next} /^##UPDATED_PROFILE_END$/ {p=0} p' | awk -F '\t' '$1 ~ /^[0-9]+$/ {print; exit}')
updated_prefix=$(printf '%s\n' "$updated_profile" | awk -F '\t' '{print $1 "|" $2 "|" $3 "|" $4}')
if [ -n "$updated_profile" ] && [ "$updated_prefix" = "$expected_update" ] \
    && printf '%s\n' "$updated_profile" | awk -F '\t' '$5 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/ {ok=1} END {exit !ok}'; then
    echo 'OK: el upsert reemplaza los valores y audita el empleado/fecha'
    profile=$updated_profile
else
    echo "FALLO: el upsert no devolvio los valores/auditoria esperados (obtenido: ${updated_profile:-<vacio>}; esperado: $expected_update)" >&2
    fallos=$((fallos + 1))
fi
espera '##INVALID|ERROR: EL INGRESO NETO MENSUAL DEBE SER MAYOR QUE CERO.' '##INVALID|'
espera '##AFTER_READ|OK' '##AFTER_READ|'
after_invalid=$(printf '%s\n' "$OUT" | awk '/^##AFTER_INVALID$/ {p=1; next} /^##AFTER_INVALID_END$/ {p=0} p' | awk -F '\t' '$1 ~ /^[0-9]+$/ {print; exit}')
if [ -n "$profile" ] && [ "$after_invalid" = "$profile" ]; then
    echo 'OK: el rechazo no cambia datos ni auditoria'
else
    echo "FALLO: el rechazo cambio el perfil (obtenido: ${after_invalid:-<vacio>})" >&2
    fallos=$((fallos + 1))
fi
espera '##FUTURE|ERROR: LA FECHA DE INICIO LABORAL NO PUEDE SER FUTURA.' '##FUTURE|'
espera '##AFTER_FUTURE_READ|OK' '##AFTER_FUTURE_READ|'
after_future=$(printf '%s\n' "$OUT" | awk '/^##AFTER_FUTURE$/ {p=1; next} /^##AFTER_FUTURE_END$/ {p=0} p' | awk -F '\t' '$1 ~ /^[0-9]+$/ {print; exit}')
if [ -n "$profile" ] && [ "$after_future" = "$profile" ]; then
    echo 'OK: la fecha futura rechazada no cambia datos ni auditoria'
else
    echo "FALLO: fecha futura altero el perfil (obtenido: ${after_future:-<vacio>})" >&2
    fallos=$((fallos + 1))
fi

espera '##DENY_READ|ERROR: SIN PERMISO PARA ESTA OPERACION.' '##DENY_READ|'
expected_denied_data=$(printf '%s\n' "$OUT" | awk '/^##DENY_READ_BEGIN$/ {p=1; next} /^##DENY_READ_END$/ {p=0} p' | awk -F '\t' '$1 ~ /^[0-9]+$/ {print; exit}')
if [ -z "$expected_denied_data" ]; then
    echo 'OK: CREDITO_VER no recibe datos sensibles'
else
    echo 'FALLO: CREDITO_VER recibio datos sensibles' >&2
    fallos=$((fallos + 1))
fi
espera '##DENY_WRITE|ERROR: SIN PERMISO PARA ESTA OPERACION.' '##DENY_WRITE|'
espera '##AFTER_DENIED_READ|OK' '##AFTER_DENIED_READ|'
after_denied=$(printf '%s\n' "$OUT" | awk '/^##AFTER_DENIED_WRITE$/ {p=1; next} /^##AFTER_DENIED_WRITE_END$/ {p=0} p' | awk -F '\t' '$1 ~ /^[0-9]+$/ {print; exit}')
if [ -n "$profile" ] && [ "$after_denied" = "$profile" ]; then
    echo 'OK: CREDITO_VER no puede leer ni cambiar los campos sensibles'
else
    echo "FALLO: la denegacion cambio o expuso un perfil distinto (obtenido: ${after_denied:-<vacio>})" >&2
    fallos=$((fallos + 1))
fi
printf '%s\n' "$OUT" | grep -qx '##FIN' \
    || { echo "FALLO: la prueba SQL no llego al rollback (rc=$rc)" >&2; fallos=$((fallos + 1)); }

printf '%s\n' "$OUT" | grep -E '^(OK|FALLO): ' | grep '^OK: ' || true
if [ "$fallos" -ne 0 ]; then
    printf '%s\n' "$OUT" | grep '^FALLO: ' >&2 || true
    echo "Resultado: $fallos fallo(s)"
    exit 1
fi
echo 'Resultado: todo OK'
