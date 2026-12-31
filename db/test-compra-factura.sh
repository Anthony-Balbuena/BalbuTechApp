#!/usr/bin/env bash
# Supplier invoice UI and permissions. Runs only in a disposable TEST clone.
# Usage: DB_NAME=BALBU_TECH_TEST bash db/test-compra-factura.sh
# Requires the usual admin app login and DB_ROOT_PASSWORD for the local server.
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE="${DB_NAME:-BALBU_TECH_TEST}"
case "$SOURCE" in BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;; *) echo 'Use a TEST database.' >&2; exit 2;; esac
[[ "$SOURCE" =~ ^[A-Za-z0-9_]+$ ]] || exit 2
: "${DB_ROOT_PASSWORD:?Missing DB_ROOT_PASSWORD}"
: "${BALBU_PASS:?Missing BALBU_PASS}"
HOST="${DB_HOST:-127.0.0.1}"; PORT="${DB_PORT:-3306}"
APP="$(realpath "${APP:-./output/app}")"
umask 077
TMP="$(mktemp -d /tmp/opencode/compra-factura.XXXXXX)"
DB="BALBU_TECH_TEST_FACT_${$}"
SQL_USER="fact_test_${$}"
SQL_PASS="$(openssl rand -hex 16)"
SQL_HOST=""
created_db=0; created_user=0
R() { MYSQL_PWD="$DB_ROOT_PASSWORD" mariadb --no-defaults -h "$HOST" -P "$PORT" -u root -N -B "$@"; }
Q() { R --database="$DB" -e "$1"; }
A() { MYSQL_PWD="$SQL_PASS" mariadb --no-defaults -h "$HOST" -P "$PORT" -u "$SQL_USER" --database="$DB" -N -B -e "$1" 2>&1; }
cleanup() {
    [ "$created_db" -eq 0 ] || R -e "DROP DATABASE \`$DB\`;" >/dev/null
    [ "$created_user" -eq 0 ] || R -e "DROP USER '$SQL_USER'@'$SQL_HOST';" >/dev/null
    rm -rf "$TMP"
}
trap cleanup EXIT
R -e "CREATE DATABASE \`$DB\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
created_db=1
SQL_HOST="$(R -N -B -e "SELECT SUBSTRING_INDEX(USER(), '@', -1);")"
[[ "$SQL_HOST" =~ ^[A-Za-z0-9_.:%-]+$ ]] || { echo 'Could not resolve the test client host.' >&2; exit 2; }
R -e "CREATE USER '$SQL_USER'@'$SQL_HOST' IDENTIFIED BY '$SQL_PASS';"
created_user=1
R -e "GRANT ALL ON \`$DB\`.* TO '$SQL_USER'@'$SQL_HOST';"
MYSQL_PWD="$DB_ROOT_PASSWORD" mariadb-dump --no-defaults -h "$HOST" -P "$PORT" -u root \
    --single-transaction --routines --triggers "$SOURCE" >"$TMP/source.sql"
# All DEFINER routines must operate on the clone, using its disposable account.
python3 - "$TMP/source.sql" "$SQL_USER" "$SOURCE" "$DB" "$SQL_HOST" <<'PY' >"$TMP/clone.sql"
import re,sys
text=open(sys.argv[1]).read()
text=text.replace('`'+sys.argv[3]+'`.', '`'+sys.argv[4]+'`.')
print(re.sub(r'DEFINER=`[^`]+`@`[^`]+`', 'DEFINER=`'+sys.argv[2]+'`@`'+sys.argv[5]+'`', text))
PY
R --database="$DB" <"$TMP/clone.sql"
# Exercise repository mapping and the additive header column, not stale DB DDL.
R --database="$DB" <db/mapear-permisos.sql >"$TMP/mapping.log"
python3 - <<'PY' >"$TMP/header.sql"
import re
s=open('modulos/39-LECTURAS_VENTAS.sql').read()
m=re.search(r'CREATE PROCEDURE SP_COMPRA_ENCABEZADO\([\s\S]*?END\s*//',s)
assert m
ddl=m.group().replace('BEGIN', "BEGIN\nCALL SP_EXIGIR_PERMISO('SP_COMPRA_ENCABEZADO');", 1)
print('DROP PROCEDURE SP_COMPRA_ENCABEZADO;\nDELIMITER //\n'+ddl+'\nDELIMITER ;')
PY
R --database="$DB" <"$TMP/header.sql"
. db/lib-clave-prueba.sh
HASH="$(clave_pbkdf2 "$BALBU_PASS")"
Q "INSERT INTO ROLES (NOMBRE_ROL) VALUES ('FACT_REG_TEST');
INSERT INTO ROL_PERMISO (ROL_NOMBRE,ID_PERMISO)
 SELECT 'FACT_REG_TEST',ID_PERMISO FROM PERMISOS WHERE NOMBRE_PERMISO='COMPRAS_REGISTRAR';
INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO)
 VALUES ('Invoice fixture','FACT-TEST-EMP','PRUEBA',1000,'FACT-TEST-PHONE','fact-test@example.test',CURDATE());
INSERT INTO USUARIOS (USUARIO,CONTRASENA,ID_EMPLEADO,ID_ROL)
 SELECT 'factura_fixture','$HASH',E.ID_EMPLEADO,R.ID_ROL FROM EMPLEADOS E,ROLES R
 WHERE E.CEDULA='FACT-TEST-EMP' AND R.NOMBRE_ROL='FACT_REG_TEST';
INSERT INTO PROVEEDORES (NOMBRE,TELEFONO,EMAIL,DIRECCION)
 VALUES ('Invoice supplier','FACT-PROV-PHONE','fact-prov@example.test','TEST');
INSERT INTO COMPRAS (ID_PROVEEDOR,ID_EMPLEADO)
 SELECT P.ID_PROVEEDOR,E.ID_EMPLEADO FROM PROVEEDORES P,EMPLEADOS E
 WHERE P.EMAIL='fact-prov@example.test' AND E.CEDULA='FACT-TEST-EMP';" >/dev/null
ID="$(Q "SELECT MAX(ID_COMPRA) FROM COMPRAS;")"
snapshot() { Q "SELECT CONCAT(IFNULL(FACTURA,'NULL'),'|',ESTADO,'|',TOTAL) FROM COMPRAS WHERE ID_COMPRA=$ID;"; }
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures+1)); }
run_ui() {
    local input="$1" log="$2" user="${3:-factura_fixture}" binary="${4:-$APP}"
    if ! printf '%b' "$input" | DB_NAME="$DB" DB_HOST="$HOST" DB_PORT="$PORT" \
        DB_USER="$SQL_USER" DB_PASSWORD="$SQL_PASS" BALBU_ALLOW_DEV_LOGIN=1 \
        BALBU_USER="$user" BALBU_PASS="$BALBU_PASS" timeout 20 "$binary" >"$log" 2>&1; then
        fail "UI failed or timed out: $(basename "$log")"
    fi
}
# Optional differential probe: caller supplies a separately built baseline.
# No committed test depends on git history or a fixed commit.
COUNT="$(Q 'SELECT COUNT(*) FROM COMPRAS;')"
PAGE_INPUT=''; [ "$COUNT" -le 10 ] || PAGE_INPUT='\n'
if [ -n "${BASE_APP:-}" ]; then
    run_ui "\n14\n2\n${PAGE_INPUT}$ID\n" "$TMP/current-null.log" "${BALBU_USER:-admin}"
    run_ui "\n14\n2\n${PAGE_INPUT}$ID\n" "$TMP/base-null.log" "${BALBU_USER:-admin}" "$BASE_APP"
    sed '/Asignar factura del proveedor/d; s/^13\. Volver al Menu Principal/12. Volver al Menu Principal/' "$TMP/current-null.log" >"$TMP/current-normalized.log"
    sed '/Asignar factura del proveedor/d; s/^13\. Volver al Menu Principal/12. Volver al Menu Principal/' "$TMP/base-null.log" >"$TMP/base-normalized.log"
    cmp -s "$TMP/current-normalized.log" "$TMP/base-normalized.log" || fail 'existing purchase query output changed beyond the added menu action'
fi
# Registrar-only: no COMPRAS_VER dependency. Invoice is 4; Volver is 5.
BEFORE="$(snapshot)"
run_ui "\n1\n4\n$ID\n FACT-001 \n" "$TMP/save.log"
grep -Fq "EXITO: FACTURA FACT-001 ASIGNADA A LA COMPRA #$ID." "$TMP/save.log" || fail 'missing save message'
[ "$(snapshot)" = "${BEFORE/NULL/FACT-001}" ] || fail 'invoice was not saved independently of state/total'

# Existing query action shows the persisted supplier invoice, not the purchase ID.
run_ui "\n14\n2\n${PAGE_INPUT}$ID\n" "$TMP/view.log" "${BALBU_USER:-admin}"
grep -Fq 'Factura del proveedor: FACT-001' "$TMP/view.log" || fail 'saved invoice is not visible'

BEFORE="$(snapshot)"
run_ui "\n1\n4\n$ID\n\n" "$TMP/blank.log"
grep -Fq 'LA FACTURA NO PUEDE ESTAR VACIA' "$TMP/blank.log" || fail 'blank invoice not rejected'
[ "$(snapshot)" = "$BEFORE" ] || fail 'blank invoice changed purchase'
run_ui "\n1\n4\n$ID\n1234567890123456789012345678901\n" "$TMP/long.log"
grep -Fq 'maximo 30 caracteres' "$TMP/long.log" || fail 'oversized invoice not rejected'
[ "$(snapshot)" = "$BEFORE" ] || fail 'oversized invoice changed purchase'

run_ui '\n1\n4\n999999999\nMISSING\n' "$TMP/missing.log"
grep -Fq 'LA COMPRA NO EXISTE' "$TMP/missing.log" || fail 'missing purchase not rejected'
[ "$(snapshot)" = "$BEFORE" ] || fail 'missing purchase changed the original'

# Existing SP rules: same supplier cannot reuse an invoice; other suppliers can.
Q "INSERT INTO COMPRAS (ID_PROVEEDOR,ID_EMPLEADO)
 SELECT ID_PROVEEDOR,ID_EMPLEADO FROM COMPRAS WHERE ID_COMPRA=$ID;" >/dev/null
OTHER="$(Q 'SELECT MAX(ID_COMPRA) FROM COMPRAS;')"
OTHER_BEFORE="$(Q "SELECT CONCAT(IFNULL(FACTURA,'NULL'),'|',ESTADO,'|',TOTAL) FROM COMPRAS WHERE ID_COMPRA=$OTHER;")"
run_ui "\n1\n4\n$OTHER\nFACT-001\n" "$TMP/duplicate.log"
grep -Fq 'ESA FACTURA YA EXISTE PARA ESTE PROVEEDOR' "$TMP/duplicate.log" || fail 'duplicate supplier invoice accepted'
[ "$(Q "SELECT CONCAT(IFNULL(FACTURA,'NULL'),'|',ESTADO,'|',TOTAL) FROM COMPRAS WHERE ID_COMPRA=$OTHER;")" = "$OTHER_BEFORE" ] || fail 'duplicate invoice changed purchase'
Q "INSERT INTO PROVEEDORES (NOMBRE,TELEFONO,EMAIL,DIRECCION)
 VALUES ('Other invoice supplier','FACT-OTHER-01','fact-other@example.test','TEST');
INSERT INTO COMPRAS (ID_PROVEEDOR,ID_EMPLEADO)
 SELECT P.ID_PROVEEDOR,C.ID_EMPLEADO FROM PROVEEDORES P,COMPRAS C
 WHERE P.EMAIL='fact-other@example.test' AND C.ID_COMPRA=$ID;" >/dev/null
DIFFERENT="$(Q 'SELECT MAX(ID_COMPRA) FROM COMPRAS;')"
run_ui "\n1\n4\n$DIFFERENT\nFACT-001\n" "$TMP/different.log"
grep -Fq "EXITO: FACTURA FACT-001 ASIGNADA A LA COMPRA #$DIFFERENT." "$TMP/different.log" || fail 'different suppliers cannot reuse invoice'
Q "INSERT INTO COMPRAS (ID_PROVEEDOR,ID_EMPLEADO,ESTADO)
 SELECT ID_PROVEEDOR,ID_EMPLEADO,'CANCELADA' FROM COMPRAS WHERE ID_COMPRA=$ID;" >/dev/null
CANCELLED="$(Q 'SELECT MAX(ID_COMPRA) FROM COMPRAS;')"
run_ui "\n1\n4\n$CANCELLED\nCANCELLED-INVOICE\n" "$TMP/cancelled.log"
grep -Fq 'LA COMPRA ESTA CANCELADA O DEVUELTA' "$TMP/cancelled.log" || fail 'cancelled purchase accepted invoice'
[ "$(Q "SELECT CONCAT(IFNULL(FACTURA,'NULL'),'|',ESTADO,'|',TOTAL) FROM COMPRAS WHERE ID_COMPRA=$CANCELLED;")" = 'NULL|CANCELADA|0.00' ] || fail 'cancelled purchase changed'

# Pin the independent verifier's UTF-8 boundary, cancellation and session probes.
LONG_UTF8="$(python3 -c "print('é'*31)")"
run_ui "\n1\n4\n$ID\n$LONG_UTF8\n" "$TMP/long-utf8.log"
grep -Fq 'maximo 30 caracteres' "$TMP/long-utf8.log" || fail 'oversized multibyte invoice not rejected'
[ "$(snapshot)" = "$BEFORE" ] || fail 'oversized multibyte invoice changed purchase'
VALID_UTF8="$(python3 -c "print('é'*30)")"
run_ui "\n1\n4\n$ID\n$VALID_UTF8\n" "$TMP/valid-utf8.log"
[ "$(snapshot)" = "${BEFORE/FACT-001/$VALID_UTF8}" ] || fail '30-character multibyte invoice not saved'
run_ui "\n1\n4\n$ID\nFACT-001\n" "$TMP/restore.log"
[ "$(snapshot)" = "$BEFORE" ] || fail 'invoice replacement did not preserve state/total'
run_ui "\n1\n4\n$ID\nxxx\n" "$TMP/cancel-input.log"
grep -Fq 'Operación cancelada.' "$TMP/cancel-input.log" || fail 'input cancellation not acknowledged'
[ "$(snapshot)" = "$BEFORE" ] || fail 'input cancellation changed purchase'
if r="$(A "CALL SP_ASIGNAR_FACTURA_COMPRA($ID,'NO-SESSION');")"; then
    fail 'sessionless connection wrote an invoice'
else
    grep -Fq 'SESION INVALIDA O VENCIDA' <<<"$r" || fail 'unexpected sessionless failure'
fi
[ "$(snapshot)" = "$BEFORE" ] || fail 'sessionless write changed purchase'

# A read-only logical role cannot call the write SP, even outside the menu.
Q "DELETE FROM ROL_PERMISO WHERE ROL_NOMBRE='FACT_REG_TEST';
INSERT INTO ROL_PERMISO (ROL_NOMBRE,ID_PERMISO)
 SELECT 'FACT_REG_TEST',ID_PERMISO FROM PERMISOS WHERE NOMBRE_PERMISO='COMPRAS_VER';
INSERT INTO SESIONES (TOKEN,ID_USUARIO,EXPIRA)
 SELECT REPEAT('f',64),ID_USUARIO,DATE_ADD(NOW(),INTERVAL 1 HOUR) FROM USUARIOS WHERE USUARIO='factura_fixture';" >/dev/null
if r="$(A "SET @TOKEN_SESION=REPEAT('f',64); CALL SP_ASIGNAR_FACTURA_COMPRA($ID,'FORBIDDEN');")"; then
    fail 'read-only role wrote an invoice'
else
    grep -Fq 'SIN PERMISO' <<<"$r" || fail 'unexpected read-only failure'
fi
[ "$(snapshot)" = "$BEFORE" ] || fail 'denied write changed purchase'
run_ui '\n1\n2\n' "$TMP/read-only.log"
! grep -Fq 'Asignar factura del proveedor' "$TMP/read-only.log" || fail 'write action visible to read-only role'

if [ "$failures" -eq 0 ]; then echo 'OK supplier invoice: UI, persistence, display, limits and permissions'; fi
exit "$failures"
