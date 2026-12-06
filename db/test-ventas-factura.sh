#!/usr/bin/env bash
# Sales invoice assignment UI and existing permission/validation contract.
# Uses a disposable schema cloned from TEST; never writes fixtures into TEST.
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE="${DB_NAME:-BALBU_TECH_TEST}"
case "$SOURCE" in BALBU_TECH_TEST*) ;; *) echo 'Use a TEST database.' >&2; exit 2 ;; esac
[[ "$SOURCE" =~ ^[A-Za-z0-9_]+$ ]] || exit 2
: "${DB_ADMIN_PASSWORD:?Missing DB_ADMIN_PASSWORD}"
: "${BALBU_PASS:?Missing BALBU_PASS}"
HOST="${DB_HOST:-127.0.0.1}"; PORT="${DB_PORT:-3306}"
ADMIN_USER="${DB_ADMIN_USER:-balbu_admin}"
ADMIN_PASSWORD="$DB_ADMIN_PASSWORD"
APP="$(realpath "${APP:-./output/app}")"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/ventas-factura.XXXXXX")"
DB="BALBU_TECH_TEST_VFACT_$$_${RANDOM}"
APP_TEST_USER="vfact_app_$$_${RANDOM}"
APP_TEST_PASSWORD="$(openssl rand -hex 24)"
created_db=0
created_app_user=0
R() { MYSQL_PWD="$ADMIN_PASSWORD" mariadb --no-defaults -h "$HOST" -P "$PORT" -u "$ADMIN_USER" -N -B "$@"; }
Q() { R --database="$DB" -e "$1"; }
A() { R --database="$DB" -e "$1" 2>&1; }
APP_R() { MYSQL_PWD="$APP_TEST_PASSWORD" mariadb --no-defaults -h "$HOST" -P "$PORT" -u "$APP_TEST_USER" -N -B "$@"; }
APP_A() { APP_R --database="$DB" -e "$1" 2>&1; }
cleanup() {
    if [ "$created_app_user" -eq 1 ]; then R -e "DROP USER IF EXISTS '$APP_TEST_USER'@'%';" >/dev/null 2>&1 || true; fi
    if [ "$created_db" -eq 1 ]; then R -e "DROP DATABASE IF EXISTS \`$DB\`;" >/dev/null 2>&1 || true; fi
    rm -rf "$TMP"
}
trap cleanup EXIT

R -e "CREATE DATABASE \`$DB\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
created_db=1
MYSQL_PWD="$ADMIN_PASSWORD" mariadb-dump --no-defaults -h "$HOST" -P "$PORT" -u "$ADMIN_USER" \
    --single-transaction --routines --triggers "$SOURCE" >"$TMP/source.sql"
# Retarget the schema and make cloned routines execute as the connected test admin.
python3 - "$TMP/source.sql" "$SOURCE" "$DB" <<'PY' >"$TMP/clone.sql"
import re,sys
text=open(sys.argv[1]).read()
text=text.replace('`'+sys.argv[2]+'`.', '`'+sys.argv[3]+'`.')
print(re.sub(r'DEFINER=`[^`]+`@`[^`]+`', 'DEFINER=CURRENT_USER', text))
PY
R --database="$DB" <"$TMP/clone.sql"
R --database="$DB" <db/mapear-permisos.sql >"$TMP/mapping.log"
DB_HOST="$HOST" DB_PORT="$PORT" DB_ADMIN_USER="$ADMIN_USER" DB_ADMIN_PASSWORD="$ADMIN_PASSWORD" \
    python3 db/injectar-guardas.py "$DB" --aplicar >"$TMP/guardas.log"
R -e "CREATE USER '$APP_TEST_USER'@'%' IDENTIFIED BY '$APP_TEST_PASSWORD';"
created_app_user=1
R -e "GRANT ALL PRIVILEGES ON \`$DB\`.* TO '$APP_TEST_USER'@'%';"

SUFFIX="$$"
Q "INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO)
VALUES ('Invoice UI fixture','VFA$SUFFIX','VENTA_TEST',1000,'VFA$SUFFIX','vfa$SUFFIX@test.local',CURDATE());
INSERT INTO CLIENTES (NOMBRE,TELEFONO,EMAIL,DIRECCION)
VALUES ('Invoice customer','VFC$SUFFIX','vfc$SUFFIX@test.local','TEST'),
       ('Other invoice customer','VFD$SUFFIX','vfd$SUFFIX@test.local','TEST');
INSERT INTO VENTAS (ID_EMPLEADO,ID_CLIENTE,ESTADO,TOTAL)
SELECT E.ID_EMPLEADO,C.ID_CLIENTE,'EN_PROCESO',0 FROM EMPLEADOS E,CLIENTES C
WHERE E.CEDULA='VFA$SUFFIX' AND C.TELEFONO='VFC$SUFFIX';
INSERT INTO VENTAS (ID_EMPLEADO,ID_CLIENTE,ESTADO,TOTAL)
SELECT E.ID_EMPLEADO,C.ID_CLIENTE,'EN_PROCESO',0 FROM EMPLEADOS E,CLIENTES C
WHERE E.CEDULA='VFA$SUFFIX' AND C.TELEFONO='VFC$SUFFIX';
INSERT INTO VENTAS (ID_EMPLEADO,ID_CLIENTE,ESTADO,TOTAL)
SELECT E.ID_EMPLEADO,C.ID_CLIENTE,'EN_PROCESO',0 FROM EMPLEADOS E,CLIENTES C
WHERE E.CEDULA='VFA$SUFFIX' AND C.TELEFONO='VFD$SUFFIX';
INSERT INTO VENTAS (ID_EMPLEADO,ID_CLIENTE,ESTADO,TOTAL)
SELECT E.ID_EMPLEADO,C.ID_CLIENTE,'CANCELADA',0 FROM EMPLEADOS E,CLIENTES C
WHERE E.CEDULA='VFA$SUFFIX' AND C.TELEFONO='VFC$SUFFIX';" >/dev/null
ID_ONE="$(Q "SELECT MIN(ID_VENTA) FROM VENTAS V JOIN CLIENTES C USING(ID_CLIENTE) WHERE C.TELEFONO='VFC$SUFFIX' AND V.ESTADO='EN_PROCESO';")"
ID_TWO="$(Q "SELECT MAX(ID_VENTA) FROM VENTAS V JOIN CLIENTES C USING(ID_CLIENTE) WHERE C.TELEFONO='VFC$SUFFIX' AND V.ESTADO='EN_PROCESO';")"
ID_OTHER="$(Q "SELECT ID_VENTA FROM VENTAS V JOIN CLIENTES C USING(ID_CLIENTE) WHERE C.TELEFONO='VFD$SUFFIX';")"
ID_CANCEL="$(Q "SELECT ID_VENTA FROM VENTAS V JOIN CLIENTES C USING(ID_CLIENTE) WHERE C.TELEFONO='VFC$SUFFIX' AND V.ESTADO='CANCELADA';")"

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures+1)); }
APP_IDENTITY="$(APP_R -e "SELECT SUBSTRING_INDEX(CURRENT_USER(),'@',1);")"
[ "$APP_IDENTITY" = "$APP_TEST_USER" ] || fail "app DB connection is not the disposable non-admin account: '$APP_IDENTITY'"
run_ui() {
    local input="$1" log="$2" user="${3:-admin}"
    if ! printf '%b' "$input" | DB_NAME="$DB" DB_HOST="$HOST" DB_PORT="$PORT" \
        DB_USER="$APP_TEST_USER" DB_PASSWORD="$APP_TEST_PASSWORD" BALBU_ALLOW_DEV_LOGIN=1 \
        BALBU_USER="$user" BALBU_PASS="$BALBU_PASS" timeout 20 "$APP" >"$log" 2>&1; then
        fail "UI failed or timed out: $(basename "$log")"
    fi
}
snapshot() { Q "SELECT CONCAT(IFNULL(FACTURA,'NULL'),'|',ESTADO,'|',TOTAL) FROM VENTAS WHERE ID_VENTA=$1;"; }

BEFORE="$(snapshot "$ID_ONE")"
run_ui "\n13\n15\n$ID_ONE\nSALE-001\n\n" "$TMP/assign.log"
grep -Fq "EXITO: FACTURA SALE-001 ASIGNADA A LA VENTA #$ID_ONE." "$TMP/assign.log" || fail 'the sales menu did not assign the supplied invoice number'
[ "$(snapshot "$ID_ONE")" = "SALE-001|EN_PROCESO|0.00" ] || fail 'assignment changed more than FACTURA or did not persist'
grep -Fq 'Asignar factura de venta' "$TMP/assign.log" || fail 'the GESTIONAR_VENTAS action is missing from the sales menu'

# Blank, overlong, duplicate-for-same-client, missing, and cancelled requests
# must fail without changing the corresponding sale.
BEFORE="$(snapshot "$ID_TWO")"
run_ui "\n13\n15\n$ID_TWO\n\n\n" "$TMP/blank.log"
grep -Fq 'LA FACTURA NO PUEDE ESTAR VACIA' "$TMP/blank.log" || fail 'blank invoice was not rejected'
[ "$(snapshot "$ID_TWO")" = "$BEFORE" ] || fail 'blank invoice changed the sale'
LONG="$(python3 -c "print('X'*31)")"
run_ui "\n13\n15\n$ID_TWO\n$LONG\n\n" "$TMP/long.log"
grep -Fq 'maximo 30 caracteres' "$TMP/long.log" || fail 'overlong invoice was not rejected by the UI'
[ "$(snapshot "$ID_TWO")" = "$BEFORE" ] || fail 'overlong invoice changed the sale'
run_ui "\n13\n15\n$ID_TWO\nSALE-001\n\n" "$TMP/duplicate.log"
grep -Fq 'ESA FACTURA YA EXISTE PARA ESTE CLIENTE' "$TMP/duplicate.log" || fail 'duplicate customer invoice was accepted'
[ "$(snapshot "$ID_TWO")" = "$BEFORE" ] || fail 'duplicate invoice changed the sale'
run_ui "\n13\n15\n999999999\nMISSING\n\n" "$TMP/missing.log"
grep -Fq 'LA VENTA NO EXISTE' "$TMP/missing.log" || fail 'missing sale was not rejected'
run_ui "\n13\n15\n$ID_CANCEL\nCANCELLED-001\n\n" "$TMP/cancelled.log"
grep -Fq 'LA VENTA ESTA CANCELADA O DEVUELTA' "$TMP/cancelled.log" || fail 'cancelled sale accepted an invoice'
[ "$(snapshot "$ID_CANCEL")" = 'NULL|CANCELADA|0.00' ] || fail 'cancelled sale changed'

# The unique key is scoped to a customer; a different customer may use the same number.
run_ui "\n13\n15\n$ID_OTHER\nSALE-001\n\n" "$TMP/other-customer.log"
grep -Fq "EXITO: FACTURA SALE-001 ASIGNADA A LA VENTA #$ID_OTHER." "$TMP/other-customer.log" || fail 'same invoice number was incorrectly blocked for another customer'
[ "$(snapshot "$ID_OTHER")" = 'SALE-001|EN_PROCESO|0.00' ] || fail 'other-customer invoice did not persist'

# Clean mapping must enable the explicit SP guard as well as the menu action.
MAPPING="$(Q "SELECT CONCAT(PERMISO,'|',EXIGIR) FROM PERMISO_POR_RUTINA WHERE RUTINA='SP_ASIGNAR_FACTURA_VENTA';")"
[ "$MAPPING" = 'GESTIONAR_VENTAS|1' ] || fail "invoice SP mapping is not enforced: '$MAPPING'"
GUARDA="$(Q "SELECT ROUTINE_DEFINITION LIKE '%SP_EXIGIR_PERMISO%' FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB' AND ROUTINE_NAME='SP_ASIGNAR_FACTURA_VENTA';")"
[ "$GUARDA" = 1 ] || fail 'invoice SP guard was not injected'

# No session and a report-only session must not write; history capture remains.
if r="$(APP_A "CALL SP_ASIGNAR_FACTURA_VENTA($ID_ONE,'NO-SESSION');")"; then
    fail 'sessionless call wrote a sales invoice'
else
    grep -Fq 'SESION INVALIDA O VENCIDA' <<<"$r" || fail 'unexpected sessionless failure'
fi
[ "$(snapshot "$ID_ONE")" = 'SALE-001|EN_PROCESO|0.00' ] || fail 'sessionless call changed the sale'
. db/lib-clave-prueba.sh
HASH="$(clave_pbkdf2 "$BALBU_PASS")"
TOKEN_READ="vfact-read-$SUFFIX"
Q "INSERT INTO ROLES (NOMBRE_ROL) VALUES ('VFACT_READ_ONLY');
INSERT INTO ROL_PERMISO (ROL_NOMBRE,ID_PERMISO)
 SELECT 'VFACT_READ_ONLY',ID_PERMISO FROM PERMISOS WHERE NOMBRE_PERMISO='CONSULTAR_REPORTES';
INSERT INTO USUARIOS (USUARIO,CONTRASENA,ID_EMPLEADO,ID_ROL)
 SELECT 'vfact_readonly','$HASH',E.ID_EMPLEADO,R.ID_ROL FROM EMPLEADOS E,ROLES R
 WHERE E.CEDULA='VFA$SUFFIX' AND R.NOMBRE_ROL='VFACT_READ_ONLY';
INSERT INTO SESIONES (TOKEN,ID_USUARIO,EXPIRA)
 SELECT '$TOKEN_READ',ID_USUARIO,DATE_ADD(NOW(),INTERVAL 1 HOUR) FROM USUARIOS WHERE USUARIO='vfact_readonly';" >/dev/null
if r="$(APP_A "SET @TOKEN_SESION='$TOKEN_READ'; CALL SP_ASIGNAR_FACTURA_VENTA($ID_ONE,'FORBIDDEN');")"; then
    fail 'report-only role wrote a sales invoice'
else
    grep -Fq 'SIN PERMISO' <<<"$r" || fail 'unexpected permission-denial failure'
fi
[ "$(snapshot "$ID_ONE")" = 'SALE-001|EN_PROCESO|0.00' ] || fail 'denied invoice assignment changed the sale'
TRIGGERS="$(Q "SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA='$DB' AND TRIGGER_NAME IN ('TR_HISTORIAL_ESTADO_VENTA','TR_CAMBIO_ESTADO_VENTA');")"
[ "$TRIGGERS" = 2 ] || fail 'sales audit/history capture triggers were not preserved'

if [ "$failures" -eq 0 ]; then echo 'OK sales invoice: UI, persistence, validation, permission and history triggers'; fi
exit "$failures"
