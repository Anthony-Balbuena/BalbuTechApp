#!/usr/bin/env bash
# Regression test for editing pending vacation dates from RRHH/ADMIN.
set -u

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_ADMIN_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
DB_APP_USER="${DB_USER:-balbu_app}"
DB_APP_PASSWORD="${DB_PASSWORD:?Falta DB_PASSWORD (revisar .env)}"
APP="${APP:-./output/app}"
BALBU_USER="${BALBU_USER:-admin}"
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS (clave del usuario admin)}"

if [ "$DB_NAME" = "BALBU_TECH" ]; then
    echo "NO correr este test contra la base viva ($DB_NAME). Usa BALBU_TECH_TEST." >&2
    exit 2
fi

QA() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" -p"$DB_ADMIN_PASSWORD" --database="$DB_NAME" "$@"; }
QAPP() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_APP_USER" -p"$DB_APP_PASSWORD" --database="$DB_NAME" "$@"; }

CEDULA="TESTVACEDIT"
TOKEN="test-vac-edit-$(date +%s)"
TMP=""
limpiar() {
    QA -e "DELETE V FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E ON E.ID_EMPLEADO = V.ID_EMPLEADO WHERE E.CEDULA = '$CEDULA';" >/dev/null 2>&1
    QA -e "DELETE FROM EMPLEADOS WHERE CEDULA = '$CEDULA'; DELETE FROM SESIONES WHERE TOKEN = '$TOKEN';" >/dev/null 2>&1
    rm -rf "$TMP"
}
trap limpiar EXIT
limpiar
TMP="$(mktemp -d "${TMPDIR:-/tmp}/vac-edit.XXXXXX")"

fallos=0
fallo() { echo "FALLO: $*" >&2; fallos=$((fallos + 1)); }

mapeo=$(QA -N -B -e "SELECT CONCAT(PERMISO, '|', EXIGIR) FROM PERMISO_POR_RUTINA WHERE RUTINA = 'SP_ACTUALIZAR_VACACIONES';" 2>&1)
[ "$mapeo" = "GESTIONAR_VACACIONES_EMPLEADO|1" ] || fallo "mapeo inesperado: '$mapeo'"
guarda=$(QA -N -B -e "SELECT ROUTINE_DEFINITION LIKE '%SP_EXIGIR_PERMISO%' FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = '$DB_NAME' AND ROUTINE_NAME = 'SP_ACTUALIZAR_VACACIONES';" 2>&1)
[ "$guarda" = 1 ] || fallo "SP_ACTUALIZAR_VACACIONES no tiene guarda ('$guarda')"

QA -e "INSERT INTO EMPLEADOS (NOMBRE, CEDULA, CARGO, SALARIO, TELEFONO, EMAIL, FECHA_INGRESO)
VALUES ('PRUEBA VACACIONES EDICION', '$CEDULA', 'PRUEBA', 1000, 'T-VE-001', 've@test.local', CURDATE());
SET @EMP = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '$CEDULA');
INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO, FECHA_INICIO, FECHA_FIN, ESTADO)
VALUES (@EMP, DATE_ADD(CURDATE(), INTERVAL 10 DAY), DATE_ADD(CURDATE(), INTERVAL 11 DAY), 'PENDIENTE'),
       (@EMP, DATE_ADD(CURDATE(), INTERVAL 20 DAY), DATE_ADD(CURDATE(), INTERVAL 21 DAY), 'PENDIENTE'),
       (@EMP, DATE_ADD(CURDATE(), INTERVAL 30 DAY), DATE_ADD(CURDATE(), INTERVAL 32 DAY), 'RECHAZADO');" >/dev/null 2>&1

ID_B=$(QA -N -B -e "SELECT V.ID_VACACION FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E ON E.ID_EMPLEADO = V.ID_EMPLEADO WHERE E.CEDULA = '$CEDULA' AND V.FECHA_INICIO = DATE_ADD(CURDATE(), INTERVAL 20 DAY);" 2>&1)
ID_A=$(QA -N -B -e "SELECT V.ID_VACACION FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E ON E.ID_EMPLEADO = V.ID_EMPLEADO WHERE E.CEDULA = '$CEDULA' AND V.FECHA_INICIO = DATE_ADD(CURDATE(), INTERVAL 10 DAY);" 2>&1)
ID_ADMIN=$(QA -N -B -e "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'admin' LIMIT 1;" 2>&1)
QA -e "INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA) VALUES ('$TOKEN', $ID_ADMIN, DATE_ADD(NOW(), INTERVAL 1 HOUR));" >/dev/null 2>&1
CALL_ADMIN() { QAPP -e "SET @TOKEN_SESION = '$TOKEN'; CALL SP_ACTUALIZAR_VACACIONES($1, $2, $3);" 2>&1; }

ANTES=$(QA -N -B -e "SELECT CONCAT(FECHA_INICIO, '|', FECHA_FIN) FROM VACACIONES_EMPLEADOS WHERE ID_VACACION = $ID_B;" 2>&1)
D11=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 11 DAY);" 2>&1)
D12=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 12 DAY);" 2>&1)
R=$(CALL_ADMIN "$ID_B" "'$D11'" "'$D12'")
printf '%s' "$R" | grep -q "YA TIENE VACACIONES PENDIENTES O APROBADAS EN ESE RANGO" || fallo "no rechazo solapamiento"
[ "$(QA -N -B -e "SELECT CONCAT(FECHA_INICIO, '|', FECHA_FIN) FROM VACACIONES_EMPLEADOS WHERE ID_VACACION = $ID_B;")" = "$ANTES" ] || fallo "solapamiento modifico la fila"

DP=$(QA -N -B -e "SELECT DATE_SUB(CURDATE(), INTERVAL 3 DAY);" 2>&1)
DP2=$(QA -N -B -e "SELECT DATE_SUB(CURDATE(), INTERVAL 2 DAY);" 2>&1)
R=$(CALL_ADMIN "$ID_B" "'$DP'" "'$DP2'")
printf '%s' "$R" | grep -q "LA FECHA DE INICIO NO PUEDE SER ANTERIOR A HOY" || fallo "no rechazo fecha pasada"

D24=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 24 DAY);" 2>&1)
D26=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 26 DAY);" 2>&1)
R=$(CALL_ADMIN "$ID_B" "'$D24'" "'$D26'")
printf '%s' "$R" | grep -q "VACACIONES (ID: $ID_B) ACTUALIZADAS CORRECTAMENTE" || fallo "no actualizo rango valido"

if [ ! -x "$APP" ]; then
    fallo "falta el binario $APP"
else
    D25=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 25 DAY);" 2>&1)
    printf '\n4\n13\n%s\n3\n\n%s\n' "$ID_B" "$D25" \
      | BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER="$BALBU_USER" BALBU_PASS="$BALBU_PASS" \
        DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_NAME="$DB_NAME" timeout 10 "$APP" >"$TMP/app.out" 2>&1
    grep -Fq "Accion (1 Aprobar / 2 Rechazar / 3 Editar fechas):" "$TMP/app.out" || fallo "la pantalla no ofrece editar fechas"
    grep -Fq "VACACIONES (ID: $ID_B) ACTUALIZADAS CORRECTAMENTE" "$TMP/app.out" || fallo "la pantalla no llamo al SP"
    fin=$(QA -N -B -e "SELECT FECHA_FIN FROM VACACIONES_EMPLEADOS WHERE ID_VACACION = $ID_B;" 2>&1)
    [ "$fin" = "$D25" ] || fallo "la pantalla no guardo la nueva fecha ('$fin' vs '$D25')"
    estado=$(QA -N -B -e "SELECT ESTADO FROM VACACIONES_EMPLEADOS WHERE ID_VACACION = $ID_B;" 2>&1)
    [ "$estado" = PENDIENTE ] || fallo "editar cambio el estado a '$estado'"
fi

if [ "$fallos" -eq 0 ]; then
    echo "OK vacaciones-edicion: permisos, solapamiento, fecha futura y pantalla"
fi
exit "$fallos"
