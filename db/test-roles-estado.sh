#!/usr/bin/env bash
# Regression coverage for role deactivation/reactivation; isolated to BALBU_TECH_TEST.
set -euo pipefail

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:?Falta DB_ADMIN_USER}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
ROLE_FREE="T4_ROLE_FREE_TEST"
ROLE_ASSIGNED="T4_ROLE_ASSIGNED_TEST"
EMPLOYEE_NAME="T4 ROLE ASSIGNED EMPLOYEE"
EMPLOYEE_IDENTITY="T4-ROLE-STATE-001"
USERNAME="t4_role_state_test"
EMPLOYEE_FREE_IDENTITY="T4-ROLE-STATE-002"
USERNAME_FREE="t4_role_state_free_test"

if [[ "$DB_NAME" != "BALBU_TECH_TEST" ]]; then
    echo "NO correr este test fuera de BALBU_TECH_TEST (DB_NAME=$DB_NAME)." >&2
    exit 2
fi

Q() {
    mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASSWORD" \
        --database="$DB_NAME" -N -B -e "$1" 2>/dev/null
}

cleanup() {
    Q "DELETE FROM LOG_USUARIOS WHERE ID_USUARIO IN
         (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO='$USERNAME');
       DELETE FROM LOG_USUARIOS WHERE ID_USUARIO IN
         (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO='$USERNAME_FREE');
       DELETE FROM LOG_ACCESOS WHERE ID_USUARIO IN
         (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO='$USERNAME_FREE');
       DELETE FROM LOG_ACCESOS WHERE ID_USUARIO IN
         (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO='$USERNAME');
       DELETE FROM USUARIOS WHERE USUARIO='$USERNAME';
       DELETE FROM USUARIOS WHERE USUARIO='$USERNAME_FREE';
       DELETE FROM ROL_PERMISO WHERE ROL_NOMBRE IN ('$ROLE_FREE','$ROLE_ASSIGNED');
       DELETE FROM ROLES WHERE NOMBRE_ROL IN ('$ROLE_FREE','$ROLE_ASSIGNED');
       DELETE FROM EMPLEADOS WHERE CEDULA IN ('$EMPLOYEE_IDENTITY','$EMPLOYEE_FREE_IDENTITY');" || true
}
trap cleanup EXIT

fail() { echo "FALLO $1"; exit 1; }
check() {
    local label="$1" actual="$2" expected="$3"
    [[ "$actual" == "$expected" ]] || fail "$label: '$actual' (esperado '$expected')"
    echo "OK $label"
}

has_estado=$(Q "SELECT COUNT(*) FROM information_schema.COLUMNS
    WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='ROLES' AND COLUMN_NAME='ESTADO'")
[[ "$has_estado" == "1" ]] || fail "ROLES debe conservar estado ACTIVO/INACTIVO"
has_proc=$(Q "SELECT COUNT(*) FROM information_schema.ROUTINES
    WHERE ROUTINE_SCHEMA=DATABASE() AND ROUTINE_NAME='SP_TOGGLE_ESTADO_ROL'")
[[ "$has_proc" == "1" ]] || fail "falta SP_TOGGLE_ESTADO_ROL"

cleanup
Q "INSERT INTO ROLES (NOMBRE_ROL, ESTADO) VALUES ('$ROLE_FREE','ACTIVO'),('$ROLE_ASSIGNED','ACTIVO');
   INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO)
   VALUES ('$EMPLOYEE_NAME','$EMPLOYEE_IDENTITY','PRUEBA',1000,'T4-001','t4-role-state@test.local','2026-12-06'),
          ('T4 ROLE INACTIVE EMPLOYEE','$EMPLOYEE_FREE_IDENTITY','PRUEBA',1000,'T4-002','t4-role-free@test.local','2026-12-06');"

free_id=$(Q "SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL='$ROLE_FREE'")
assigned_id=$(Q "SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL='$ROLE_ASSIGNED'")
assigned_employee_id=$(Q "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='$EMPLOYEE_IDENTITY'")
Q "CALL SP_INSERTAR_USUARIO($assigned_employee_id,$assigned_id,'$USERNAME','test-only')" >/dev/null
check "permite asignar un rol activo" \
    "$(Q "SELECT COUNT(*) FROM USUARIOS WHERE USUARIO='$USERNAME'")" "1"
Q "CALL SP_TOGGLE_ESTADO_ROL($free_id)" >/dev/null
check "desactiva sin borrar el rol" \
    "$(Q "SELECT CONCAT(ESTADO,':',COUNT(*)) FROM ROLES WHERE ID_ROL=$free_id GROUP BY ESTADO")" "INACTIVO:1"
Q "CALL SP_TOGGLE_ESTADO_ROL($free_id)" >/dev/null
check "reactiva el mismo rol" "$(Q "SELECT ESTADO FROM ROLES WHERE ID_ROL=$free_id")" "ACTIVO"
Q "UPDATE ROLES SET ESTADO='INACTIVO' WHERE ID_ROL=$free_id"
free_employee_id=$(Q "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='$EMPLOYEE_FREE_IDENTITY'")
set +e
error=$(mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASSWORD" \
    --database="$DB_NAME" -N -B -e "CALL SP_INSERTAR_USUARIO($free_employee_id,$free_id,'$USERNAME_FREE','test-only')" 2>&1)
status=$?
set -e
[[ "$status" -ne 0 ]] || fail "permitió asignar un rol inactivo"
[[ "$error" == *"INACTIVO"* ]] || fail "el rechazo de rol inactivo no fue claro: $error"
check "no creó usuario con rol inactivo" \
    "$(Q "SELECT COUNT(*) FROM USUARIOS WHERE USUARIO='$USERNAME_FREE'")" "0"
assigned_user_id=$(Q "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO='$USERNAME'")
set +e
error=$(mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASSWORD" \
    --database="$DB_NAME" -N -B -e "CALL SP_ACTUALIZAR_USUARIO($assigned_user_id,NULL,$free_id,NULL)" 2>&1)
status=$?
set -e
[[ "$status" -ne 0 ]] || fail "permitió cambiar un usuario a un rol inactivo"
[[ "$error" == *"INACTIVO"* ]] || fail "el rechazo de actualización no fue claro: $error"
check "no cambió la asignación al rechazar el rol inactivo" \
    "$(Q "SELECT ID_ROL FROM USUARIOS WHERE ID_USUARIO=$assigned_user_id")" "$assigned_id"
Q "UPDATE ROLES SET ESTADO='ACTIVO' WHERE ID_ROL=$free_id"

set +e
error=$(mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASSWORD" \
    --database="$DB_NAME" -N -B -e "CALL SP_TOGGLE_ESTADO_ROL($assigned_id)" 2>&1)
status=$?
set -e
[[ "$status" -ne 0 ]] || fail "permitió desactivar un rol asignado"
[[ "$error" == *"$EMPLOYEE_NAME"* ]] || fail "el error no nombró al empleado asignado: $error"
check "rol asignado permanece activo" "$(Q "SELECT ESTADO FROM ROLES WHERE ID_ROL=$assigned_id")" "ACTIVO"
check "usuario conserva su asignación" \
    "$(Q "SELECT COUNT(*) FROM USUARIOS U JOIN ROLES R ON R.ID_ROL=U.ID_ROL WHERE U.USUARIO='$USERNAME' AND R.ID_ROL=$assigned_id")" "1"
echo "TODOS LOS TESTS DE ESTADO DE ROLES OK"
