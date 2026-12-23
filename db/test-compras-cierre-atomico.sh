#!/usr/bin/env bash
# End-to-end atomicity check for a purchase invoice group.
# Each run clones the disposable TEST schema, drives the app through its public
# menu, and drops the clone (and any SQL account it created) on exit.
# Usage (root mode: clones into BALBU_TECH_TEST_COMPRAS_<pid> and creates a
# temporary SQL account):
#   DB_ROOT_PASSWORD=... BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-compras-cierre-atomico.sh
# Usage (admin mode, when DB_ROOT_PASSWORD is unset: clones into
# test_balbu_compras_<pid>, creates no SQL account, and runs the app as the admin):
#   DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... BALBU_PASS=... DB_NAME=BALBU_TECH_TEST bash db/test-compras-cierre-atomico.sh
set -euo pipefail

cd "$(dirname "$0")/.."
SOURCE="${DB_NAME:-BALBU_TECH_TEST}"
case "$SOURCE" in BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;; *) echo 'Use a TEST database.' >&2; exit 2;; esac
[[ "$SOURCE" =~ ^[A-Za-z0-9_]+$ ]] || exit 2
if [ -n "${DB_ROOT_PASSWORD:-}" ]; then
    MODE=root
    DB_CONN_USER=root
    DB_CONN_PASS="$DB_ROOT_PASSWORD"
elif [ -n "${DB_ADMIN_USER:-}" ] && [ -n "${DB_ADMIN_PASSWORD:-}" ]; then
    MODE=admin
    [[ "$DB_ADMIN_USER" =~ ^[A-Za-z0-9_]+$ ]] || { echo 'DB_ADMIN_USER inválido.' >&2; exit 2; }
    DB_CONN_USER="$DB_ADMIN_USER"
    DB_CONN_PASS="$DB_ADMIN_PASSWORD"
else
    echo 'Falta DB_ROOT_PASSWORD, o bien DB_ADMIN_USER y DB_ADMIN_PASSWORD.' >&2
    exit 2
fi
: "${BALBU_PASS:?Falta BALBU_PASS}"

HOST="${DB_HOST:-127.0.0.1}"
PORT="${DB_PORT:-3306}"
APP="$(realpath "${APP:-./output/app}")"
[[ -x "$APP" ]] || { echo "Falta el binario ejecutable: $APP" >&2; exit 1; }
LIMITE="${LIMITE-40}"
if ! [[ "$LIMITE" =~ ^[1-9][0-9]{0,2}$ ]] || (( LIMITE > 120 )); then
    echo 'LIMITE debe ser un número entero entre 1 y 120 segundos.' >&2
    exit 2
fi

umask 077
TMP="$(mktemp -d "${TMPDIR:-/tmp}/compras-atomico.XXXXXX")"
RUN_ID="$$"
if [ "$MODE" = root ]; then
    DB="BALBU_TECH_TEST_COMPRAS_${RUN_ID}"
    SQL_USER="compras_test_${RUN_ID}"
    # Resolve the exact source host seen by MariaDB for this TCP client. The app
    # connects from the same host, which also works when it reaches a container
    # through a private bridge address rather than localhost.
    SQL_HOST=''
    DEFINER_USER="$SQL_USER"
    DEFINER_HOST="$SQL_HOST"
else
    DB="test_balbu_compras_${RUN_ID}"
    SQL_USER="$DB_CONN_USER"
    # DEFINER_USER/DEFINER_HOST come from CURRENT_USER() once R is defined.
    DEFINER_USER=""
    DEFINER_HOST=""
fi
LOGIN="atomic_purchase_reg_${RUN_ID}"
ROLE="ZZ_ATOMIC_PURCHASE_REG_${RUN_ID}"
EMPLOYEE="ZAP${RUN_ID}"
SUPPLIER_EMAIL_A="zz.atomic.purchase.${RUN_ID}@test.local"
SUPPLIER_EMAIL_B="zz.atomic.purchase-b.${RUN_ID}@test.local"
PRODUCT_CODE_A="ZZ-AP-A-${RUN_ID}"
PRODUCT_CODE_B="ZZ-AP-B-${RUN_ID}"
PRODUCT_NAME_A="ZZ ATOMIC PURCHASE PRODUCT ${RUN_ID}"
PRODUCT_NAME_B="ZZ ATOMIC PURCHASE PRODUCT B ${RUN_ID}"
SUPPLIER_EMAIL_C="zz.atomic.purchase-c.${RUN_ID}@test.local"
PRODUCT_CODE_C="ZZ-AP-C-${RUN_ID}"
PRODUCT_NAME_C="ZZ ATOMIC PURCHASE PRODUCT C ${RUN_ID}"
created_db=0
created_user=0
APP_PID=""
# Parallel apps (concurrency case): one PID and one log per process.
APP_PIDS=()
APP_OUTS=()
APP_RCS=()
BLOCKER_PID=""
APP_EXIT_STATUS=0
CLEANUP_FAILED=0
CURRENT_OUT=""
fail=0
best_effort_stderr() {
    (trap '' PIPE; printf '%s\n' "$*") >&2 || true
}
best_effort_stdout() {
    (trap '' PIPE; printf '%s\n' "$*") || true
}
R() { MYSQL_PWD="$DB_CONN_PASS" mariadb --no-defaults -h "$HOST" -P "$PORT" -u "$DB_CONN_USER" "$@"; }
Q() { R --database="$DB" -N -B -e "$1"; }
if [ "$MODE" = root ]; then
    SQL_HOST="$(R -N -B -e "SELECT SUBSTRING_INDEX(USER(), '@', -1);")"
    [[ "$SQL_HOST" =~ ^[A-Za-z0-9_.:%-]+$ ]] || { echo 'Could not resolve the test client host.' >&2; exit 2; }
    DEFINER_HOST="$SQL_HOST"
fi
# Waits for one app process; the first nonzero status wins APP_EXIT_STATUS.
reap_app() {
    local pid="$1" out="$2" rc=0
    wait "$pid" || rc=$?
    if [ "$rc" -ne 0 ]; then
        [ "$APP_EXIT_STATUS" -ne 0 ] || APP_EXIT_STATUS="$rc"
        best_effort_stderr "FALLO: la app terminó con código $rc"
        [ -z "$out" ] || [ ! -f "$out" ] || tail -n 100 "$out" >&2 || true
    fi
    return "$rc"
}
# Waits for every parallel app (in launch order) and records each status.
stop_parallel_apps() {
    local i rc any=0
    APP_RCS=()
    for i in "${!APP_PIDS[@]}"; do
        rc=0
        reap_app "${APP_PIDS[$i]}" "${APP_OUTS[$i]}" || rc=$?
        APP_RCS+=("$rc")
        [ "$rc" -eq 0 ] || any=1
    done
    APP_PIDS=()
    APP_OUTS=()
    return "$any"
}
cleanup() {
    local exit_rc=$?
    if [ -n "${APP_PID:-}" ]; then
        local app_pid="$APP_PID"
        APP_PID=""
        reap_app "$app_pid" "${CURRENT_OUT:-}" || true
    fi
    if [ "${#APP_PIDS[@]}" -gt 0 ]; then
        stop_parallel_apps || true
    fi
    if [ -n "${BLOCKER_PID:-}" ]; then
        local blocker_status=0
        wait "$BLOCKER_PID" || blocker_status=$?
        BLOCKER_PID=""
        [ "$blocker_status" -eq 0 ] || best_effort_stderr "FALLO: la sesión bloqueadora terminó con código $blocker_status"
    fi
    if [ "${fail:-0}" -ne 0 ] && [ -d "$TMP" ]; then
        for app_log in "$TMP"/*.log; do
            [ -f "$app_log" ] || continue
            best_effort_stderr "--- $app_log ---"
            tail -n 100 "$app_log" >&2 || true
        done
    fi
    if [ "$created_db" -eq 1 ] && [ "$MODE" = admin ]; then
        # Dropping each routine revokes the EXECUTE/ALTER ROUTINE grants that
        # automatic_sp_privileges gave the admin; DROP DATABASE would leave them.
        # A failure here leaves stale grants behind, so it fails the run.
        local routine_drops="" routines_ok=1
        if routine_drops="$(R -N -B -e "SELECT CONCAT('DROP ', ROUTINE_TYPE, ' \`', REPLACE(ROUTINE_NAME, '\`', '\`\`'), '\`;')
            FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB';")"; then
            if [ -n "$routine_drops" ] && ! printf '%s\n' "$routine_drops" | R --database="$DB" >/dev/null; then
                routines_ok=0
            fi
        else
            routines_ok=0
        fi
        if [ "$routines_ok" -ne 1 ]; then
            CLEANUP_FAILED=1
            best_effort_stderr "FALLO: no se pudieron listar o eliminar las rutinas del clon $DB; pueden quedar permisos automáticos de rutinas (EXECUTE/ALTER ROUTINE) sobre $DB para $DB_CONN_USER."
        fi
    fi
    if [ "$created_db" -eq 1 ]; then
        R -e "DROP DATABASE \`$DB\`;" >/dev/null 2>&1 || best_effort_stderr "WARN: no se pudo eliminar el clon $DB"
    fi
    if [ "$created_user" -eq 1 ]; then
        R -e "DROP USER '$SQL_USER'@'$SQL_HOST';" >/dev/null 2>&1 || best_effort_stderr "WARN: no se pudo eliminar la cuenta de prueba"
    fi
    rm -rf "$TMP" || best_effort_stderr "WARN: no se pudo eliminar el directorio temporal $TMP"
    if [ "${APP_EXIT_STATUS:-0}" -ne 0 ]; then
        trap - EXIT
        exit "$APP_EXIT_STATUS"
    fi
    if [ "${CLEANUP_FAILED:-0}" -ne 0 ] && [ "$exit_rc" -eq 0 ]; then
        trap - EXIT
        exit 1
    fi
}
trap cleanup EXIT

if [ "$MODE" = admin ]; then
    CURRENT_ACCOUNT="$(R -N -B -e 'SELECT CURRENT_USER();')"
    DEFINER_USER="${CURRENT_ACCOUNT%@*}"
    DEFINER_HOST="${CURRENT_ACCOUNT##*@}"
    if ! [[ "$CURRENT_ACCOUNT" == *@* && "$DEFINER_USER" =~ ^[A-Za-z0-9_]+$ && "$DEFINER_HOST" =~ ^[A-Za-z0-9_.%:/-]+$ ]]; then
        echo 'CURRENT_USER() no tiene el formato usuario@host esperado.' >&2
        exit 2
    fi
fi

R -e "CREATE DATABASE \`$DB\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
created_db=1
if [ "$MODE" = root ]; then
    SQL_PASS="$(openssl rand -hex 16)"
    # printf is a builtin and $TMP is private (umask 077): the password never
    # appears on a process command line.
    printf "CREATE USER '%s'@'%s' IDENTIFIED BY '%s';\n" "$SQL_USER" "$SQL_HOST" "$SQL_PASS" >"$TMP/create-user.sql"
    R <"$TMP/create-user.sql"
    created_user=1
    R -e "GRANT ALL ON \`$DB\`.* TO '$SQL_USER'@'$SQL_HOST';"
else
    SQL_PASS="$DB_CONN_PASS"
fi
MYSQL_PWD="$DB_CONN_PASS" mariadb-dump --no-defaults -h "$HOST" -P "$PORT" -u "$DB_CONN_USER" \
    --single-transaction --routines --triggers "$SOURCE" >"$TMP/source.sql"
python3 - "$TMP/source.sql" "$DEFINER_USER" "$SOURCE" "$DB" "$DEFINER_HOST" "$MODE" <<'PY' >"$TMP/clone.sql"
import re, sys
text = open(sys.argv[1]).read()
text = text.replace('`' + sys.argv[3] + '`.', '`' + sys.argv[4] + '`.')
if sys.argv[6] == 'admin':
    # The clone starts empty, so routine DROP IF EXISTS is a no-op; the admin
    # account lacks ALTER ROUTINE on test_% schemas until it creates each routine.
    text = re.sub(r'/\*!50003 DROP (?:FUNCTION|PROCEDURE) IF EXISTS `[^`]+` \*/;*\n', '', text)
print(re.sub(r'DEFINER=`[^`]+`@`[^`]+`', 'DEFINER=`' + sys.argv[2] + '`@`' + sys.argv[5] + '`', text))
PY
R --database="$DB" <"$TMP/clone.sql"
R --database="$DB" <db/mapear-permisos.sql >"$TMP/mapping.log"
python3 - <<'PY' >"$TMP/header.sql"
import re
source = open('modulos/39-LECTURAS_VENTAS.sql').read()
match = re.search(r'CREATE PROCEDURE SP_COMPRA_ENCABEZADO\([\s\S]*?END\s*//', source)
assert match, 'SP_COMPRA_ENCABEZADO definition not found'
ddl = match.group().replace('BEGIN', "BEGIN\nCALL SP_EXIGIR_PERMISO('SP_COMPRA_ENCABEZADO');", 1)
print('DROP PROCEDURE SP_COMPRA_ENCABEZADO;\nDELIMITER //\n' + ddl + '\nDELIMITER ;')
PY
R --database="$DB" <"$TMP/header.sql"
# The TEST source still carries the old purchase-line and purchase-edit
# routines: install the repo's current definitions (all with their
# PRODUCTOS -> INVENTARIO row locks) so the cases exercise repo code. Same
# permission hook as each deployed routine.
python3 - <<'PY' >"$TMP/detail.sql"
import re
source = open('modulos/19-COMPRAS.sql').read()
for name in ('22_SP_AGREGAR_DETALLE_COMPRA', 'SP_CANCELAR_COMPRA',
             'SP_QUITAR_DETALLE_COMPRA', 'SP_MODIFICAR_LINEA_COMPRA'):
    match = re.search(r'CREATE PROCEDURE ' + name + r'\([\s\S]*?END\s*//', source)
    assert match, name + ' definition not found'
    ddl = match.group()
    assert 'FOR UPDATE' in ddl, name + ' has no row lock'
    hook = "        RESIGNAL;\n    END;\n"
    assert hook in ddl, 'exit handler of ' + name + ' not found'
    ddl = ddl.replace(hook, hook + "    CALL SP_EXIGIR_PERMISO('" + name + "');\n", 1)
    print('DROP PROCEDURE ' + name + ';\nDELIMITER //\n' + ddl + '\nDELIMITER ;')
PY
R --database="$DB" <"$TMP/detail.sql"
R --database="$DB" -e "UPDATE PERMISO_POR_RUTINA SET EXIGIR=0;
UPDATE PERMISO_POR_RUTINA SET PERMISO='COMPRAS_VER', EXIGIR=1 WHERE RUTINA='SP_COMPRA_ENCABEZADO';
UPDATE SECRETO_SISTEMA SET VALOR='0' WHERE CLAVE='EXIGIR_PERMISO_SP';"

# Isolated supplier and product: failed and successful cases cannot affect
# shared test data, and dropping this schema removes every artifact.
Q "SET @mar=(SELECT MIN(ID_MARCA) FROM MARCAS);
SET @cat=(SELECT MIN(ID_CATEGORIA) FROM CATEGORIAS);
SET @prov=(SELECT MIN(ID_PROVEEDOR) FROM PROVEEDORES);
INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
 VALUES ('ZZ ATOMIC PURCHASE SUPPLIER','80900${RUN_ID}','${SUPPLIER_EMAIL_A}','TEST');
SET @testprov=LAST_INSERT_ID();
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
 VALUES ('${PRODUCT_NAME_A}','atomic purchase fixture',100.00,'${PRODUCT_CODE_A}',@mar,@cat,@testprov);
SET @prod=LAST_INSERT_ID();
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION)
 VALUES (@prod,10,1,'ZZ');
INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
 VALUES ('ZZ ATOMIC PURCHASE SUPPLIER B','80901${RUN_ID}','${SUPPLIER_EMAIL_B}','TEST');
SET @testprov2=LAST_INSERT_ID();
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
 VALUES ('${PRODUCT_NAME_B}','atomic purchase fixture B',100.00,'${PRODUCT_CODE_B}',@mar,@cat,@testprov2);
SET @prod2=LAST_INSERT_ID();
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION)
 VALUES (@prod2,10,1,'ZZ');"
. db/lib-clave-prueba.sh
HASH="$(clave_pbkdf2 "$BALBU_PASS")"
Q "INSERT INTO ROLES (NOMBRE_ROL) VALUES ('$ROLE');
INSERT INTO ROL_PERMISO (ROL_NOMBRE,ID_PERMISO)
 SELECT '$ROLE',ID_PERMISO FROM PERMISOS
 WHERE NOMBRE_PERMISO='COMPRAS_REGISTRAR';
INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO)
 VALUES ('Atomic purchase registrar','$EMPLOYEE','PRUEBA',1000,'80902${RUN_ID}','zz.atomic.purchase-emp.${RUN_ID}@test.local',CURDATE());
INSERT INTO USUARIOS (USUARIO,CONTRASENA,ID_EMPLEADO,ID_ROL)
 SELECT '$LOGIN','$HASH',E.ID_EMPLEADO,R.ID_ROL FROM EMPLEADOS E,ROLES R
 WHERE E.CEDULA='$EMPLOYEE' AND R.NOMBRE_ROL='$ROLE';"
PROV="$(Q "SELECT ID_PROVEEDOR FROM PROVEEDORES WHERE EMAIL='$SUPPLIER_EMAIL_A';")"
PROD="$(Q "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE CODIGO='$PRODUCT_CODE_A';")"
PROV2="$(Q "SELECT ID_PROVEEDOR FROM PROVEEDORES WHERE EMAIL='$SUPPLIER_EMAIL_B';")"
PROD2="$(Q "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE CODIGO='$PRODUCT_CODE_B';")"
[[ "$PROV" =~ ^[0-9]+$ && "$PROD" =~ ^[0-9]+$ && "$PROV2" =~ ^[0-9]+$ && "$PROD2" =~ ^[0-9]+$ ]] || { echo 'No se pudo crear el fixture.' >&2; exit 1; }

ok() { best_effort_stdout "OK    $*"; }
failed() { best_effort_stderr "FALLO $*"; fail=1; }
APP_PID=""
# Starts one app with its own input file (<out without .log>.in); sets LAUNCHED_PID.
launch_app() {
    local out="$1" input="$2" login="${3:-${BALBU_USER:-admin}}"
    local in="${out%.log}.in"
    printf '%b' "$input" >"$in"
    ( DB_NAME="$DB" DB_HOST="$HOST" DB_PORT="$PORT" DB_USER="$SQL_USER" DB_PASSWORD="$SQL_PASS" \
      BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER="$login" BALBU_PASS="$BALBU_PASS" \
      timeout --kill-after=5 "$LIMITE" "$APP" <"$in" >"$out" 2>&1 ) &
    LAUNCHED_PID=$!
}
spawn_app() {
    CURRENT_OUT="$1"
    launch_app "$@"
    APP_PID="$LAUNCHED_PID"
}
spawn_parallel_app() {
    launch_app "$@"
    APP_PIDS+=("$LAUNCHED_PID")
    APP_OUTS+=("$1")
}
wait_for() {
    local file="$1" text="$2"
    for _ in $(seq 1 150); do grep -qF -- "$text" "$file" 2>/dev/null && return 0; sleep 0.2; done
    return 1
}
wait_for_count() {
    local file="$1" text="$2" count="$3"
    for _ in $(seq 1 150); do
        [ "$(grep -oF -- "$text" "$file" 2>/dev/null | wc -l)" -ge "$count" ] && return 0
        sleep 0.2
    done
    return 1
}
stop_app() {
    local rc=0 pid="$APP_PID"
    APP_PID=""
    reap_app "$pid" "${CURRENT_OUT:-}" || rc=$?
    return "$rc"
}

# Case 1: same product, two invoice prices. The second detail is rejected by
# the public SQL routine; the whole invoice attempt must leave no DB footprint.
OUT="$TMP/failed-close.log"
spawn_app "$OUT" "\n14\n1\n$PROD\n1\n10.00\n$PROV\n$PROD\n1\n11.00\n$PROV\n\ns\nn\n\n"
if wait_for "$OUT" "Linea $PRODUCT_NAME_A fallo:"; then
    ok 'la segunda línea inválida fue rechazada'
else
    failed 'no se vio el rechazo de la segunda línea'
fi
if wait_for "$OUT" 'Compra no guardada.'; then ok 'el carrito fallido no se reintentó'; else failed 'no salió del cierre fallido'; fi
if grep -qF 'factura y sus movimientos se revirtieron completos' "$OUT"; then
    ok 'la app informó la reversión total del intento'
else
    failed 'no informó que la factura y sus movimientos se revirtieron completos'
fi
wait_for "$OUT" 'Presione Enter para volver...' || true
stop_app || { app_status=$?; failed "la app terminó con código $app_status"; }

PURCHASES="$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV;")"
DETAILS="$(Q "SELECT COUNT(*) FROM DETALLE_COMPRA d JOIN COMPRAS c ON c.ID_COMPRA=d.ID_COMPRA WHERE c.ID_PROVEEDOR=$PROV;")"
STOCK="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD;")"
MOVES="$(Q "SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO=$PROD;")"
if [ "$PURCHASES" = 0 ] && [ "$DETAILS" = 0 ] && [ "$STOCK" = 10 ] && [ "$MOVES" = 0 ]; then
    ok 'el fallo revirtió cabecera, líneas, stock y movimientos'
else
    failed "quedó un efecto parcial: compras=$PURCHASES lineas=$DETAILS stock=$STOCK movimientos=$MOVES"
fi

# Case 2: a normal one-line invoice still commits and remains open when the
# operator declines immediate payment.
OUT="$TMP/success-close.log"
spawn_app "$OUT" "\n14\n1\n$PROD\n1\n10.00\n$PROV\n\ns\nn\n\n"
if wait_for "$OUT" 'Pagar compra #'; then ok 'el cierre positivo llegó a la decisión de pago'; else failed 'el cierre positivo no llegó a la decisión de pago'; fi
if wait_for "$OUT" 'Queda ABIERTA para pagar despues.'; then ok 'el cierre positivo quedó abierto'; else failed 'no informó el estado ABIERTA'; fi
wait_for "$OUT" 'Presione Enter para volver...' || true
stop_app || { app_status=$?; failed "la app terminó con código $app_status"; }

PURCHASES="$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV AND ESTADO='ABIERTA';")"
DETAILS="$(Q "SELECT COUNT(*) FROM DETALLE_COMPRA d JOIN COMPRAS c ON c.ID_COMPRA=d.ID_COMPRA WHERE c.ID_PROVEEDOR=$PROV AND c.ESTADO='ABIERTA';")"
STOCK="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD;")"
MOVES="$(Q "SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO=$PROD;")"
if [ "$PURCHASES" = 1 ] && [ "$DETAILS" = 1 ] && [ "$STOCK" = 11 ] && [ "$MOVES" = 1 ]; then
    ok 'el cierre correcto confirmó cabecera, línea, stock y movimiento'
else
    failed "el control positivo no quedó completo: compras=$PURCHASES lineas=$DETAILS stock=$STOCK movimientos=$MOVES"
fi

# Case 3: the UI groups a mixed cart into one invoice per supplier. If a later
# supplier fails and the operator retries, the already committed first invoice
# must not be replayed or duplicated.
BEFORE_A="$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV;")"
OUT="$TMP/retry-next-supplier.log"
spawn_app "$OUT" "\n14\n1\n$PROD\n1\n10.00\n$PROV\n$PROD2\n1\n10.00\n$PROV2\n$PROD2\n1\n11.00\n$PROV2\n\ns\nn\ns\nn\n\n"
if wait_for_count "$OUT" 'ERROR: PRODUCTO YA AGREGADO.' 2; then
    ok 'ambos intentos rechazaron el detalle duplicado del segundo suplidor'
else
    failed 'no se observaron dos rechazos del detalle duplicado del segundo suplidor'
fi
if wait_for "$OUT" 'La factura anterior ya quedó guardada'; then
    ok 'la app informó que la factura previa quedó registrada'
else
    failed 'no informó que la factura anterior quedó guardada'
fi
wait_for "$OUT" 'Presione Enter para volver...' || true
stop_app || { app_status=$?; failed "la app terminó con código $app_status"; }

PURCHASES_A="$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV;")"
PURCHASES_B="$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV2;")"
STOCK_A="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD;")"
STOCK_B="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD2;")"
MOVES_A="$(Q "SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO=$PROD;")"
MOVES_B="$(Q "SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO=$PROD2;")"
if [ "$PURCHASES_A" = "$((BEFORE_A + 1))" ] && [ "$PURCHASES_B" = 0 ] && [ "$STOCK_A" = 12 ] && [ "$STOCK_B" = 10 ] && [ "$MOVES_A" = 2 ] && [ "$MOVES_B" = 0 ]; then
    ok 'reintentar el suplidor pendiente no duplicó la factura anterior'
else
    failed "reintento con efectos parciales: compras A=$PURCHASES_A B=$PURCHASES_B stock A=$STOCK_A B=$STOCK_B movimientos A=$MOVES_A B=$MOVES_B"
fi

# Case 4: a registrar without COMPRAS_VER can still commit. The cloned header
# procedure enforces its permission, so a pre-commit invoice read would fail.
HEADER_REQUIRED="$(Q "SELECT EXIGIR FROM PERMISO_POR_RUTINA WHERE RUTINA='SP_COMPRA_ENCABEZADO';")"
VIEW_PERMISSION="$(Q "SELECT COUNT(*) FROM ROL_PERMISO rp JOIN PERMISOS p USING (ID_PERMISO) WHERE rp.ROL_NOMBRE='$ROLE' AND p.NOMBRE_PERMISO='COMPRAS_VER';")"
if [ "$HEADER_REQUIRED" = 1 ] && [ "$VIEW_PERMISSION" = 0 ]; then
    ok 'el header exige COMPRAS_VER y el registrar no la tiene'
else
    failed "fixture de permiso no válido: EXIGIR=$HEADER_REQUIRED COMPRAS_VER=$VIEW_PERMISSION"
fi
OUT="$TMP/registrar-without-view.log"
spawn_app "$OUT" "\n1\n1\n$PROD2\n1\n10.00\n$PROV2\n\ns\n\n" "$LOGIN"
if wait_for "$OUT" 'Compra #' && wait_for "$OUT" 'registrada.'; then
    ok 'el registrar cerró la compra sin permiso de consulta'
else
    failed 'el permiso COMPRAS_VER bloqueó el cierre de compra'
fi
if wait_for "$OUT" 'Queda ABIERTA para pagar despues.'; then
    ok 'la compra sin permiso de pago quedó ABIERTA'
else
    failed 'no informó que la compra quedó ABIERTA'
fi
if grep -qF 'Pagar compra #' "$OUT"; then
    failed 'ofreció pago inmediato sin COMPRAS_PAGAR'
else
    ok 'no ofreció pago inmediato sin COMPRAS_PAGAR'
fi
wait_for "$OUT" 'Presione Enter para volver...' || true
stop_app || { app_status=$?; failed "la app terminó con código $app_status"; }

PURCHASES_B="$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV2 AND ESTADO='ABIERTA';")"
STOCK_B="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD2;")"
MOVES_B="$(Q "SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO=$PROD2;")"
if [ "$PURCHASES_B" = 1 ] && [ "$STOCK_B" = 11 ] && [ "$MOVES_B" = 1 ]; then
    ok 'el registrar sin consulta dejó cabecera, stock y movimiento confirmados'
else
    failed "cierre sin permiso de consulta incompleto: compras=$PURCHASES_B stock=$STOCK_B movimientos=$MOVES_B"
fi

# Case 5: real concurrency. A separate session holds the product's INVENTARIO
# row lock while four app sessions (two valid closes, two that fail on their
# second line) queue behind it; once released they must all finish without
# deadlocks or lock timeouts, and only the two valid invoices may persist.
Q "SET @mar=(SELECT MIN(ID_MARCA) FROM MARCAS);
SET @cat=(SELECT MIN(ID_CATEGORIA) FROM CATEGORIAS);
INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
 VALUES ('ZZ ATOMIC PURCHASE SUPPLIER C','80903${RUN_ID}','${SUPPLIER_EMAIL_C}','TEST');
SET @testprov3=LAST_INSERT_ID();
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
 VALUES ('${PRODUCT_NAME_C}','atomic purchase fixture C',100.00,'${PRODUCT_CODE_C}',@mar,@cat,@testprov3);
SET @prod3=LAST_INSERT_ID();
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION)
 VALUES (@prod3,10,1,'ZZ');"
PROV3="$(Q "SELECT ID_PROVEEDOR FROM PROVEEDORES WHERE EMAIL='$SUPPLIER_EMAIL_C';")"
PROD3="$(Q "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE CODIGO='$PRODUCT_CODE_C';")"
[[ "$PROV3" =~ ^[0-9]+$ && "$PROD3" =~ ^[0-9]+$ ]] || { echo 'No se pudo crear el fixture de concurrencia.' >&2; exit 1; }
STOCK_0="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD3;")"
PURCHASES_0="$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV3;")"
DETAILS_0="$(Q "SELECT COUNT(*) FROM DETALLE_COMPRA WHERE ID_PRODUCTO=$PROD3;")"
MOVES_0="$(Q "SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO=$PROD3;")"

BLOCKER_OUT="$TMP/blocker.out"
R --database="$DB" -N -B -e "START TRANSACTION;
SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD3 FOR UPDATE;
DO SLEEP(4);
COMMIT;" >"$BLOCKER_OUT" 2>&1 &
BLOCKER_PID=$!
# The blocker reaches DO SLEEP only after its FOR UPDATE returned the lock.
SLEEP_FILTER="DB='$DB' AND COMMAND='Query' AND INFO LIKE 'DO SLEEP(%'"
lock_held=0
for _ in $(seq 1 50); do
    if [ "$(Q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE $SLEEP_FILTER;")" = 1 ]; then
        lock_held=1
        break
    fi
    sleep 0.1
done
if [ "$lock_held" -eq 1 ]; then ok 'la sesión bloqueadora tomó el bloqueo de fila del inventario'; else failed 'la sesión bloqueadora no llegó a tomar el bloqueo'; fi

CONC_INPUT_OK="\n14\n1\n$PROD3\n1\n10.00\n$PROV3\n\ns\nn\n\n"
CONC_INPUT_FAIL="\n14\n1\n$PROD3\n1\n10.00\n$PROV3\n$PROD3\n1\n11.00\n$PROV3\n\ns\nn\n\n"
spawn_parallel_app "$TMP/concurrent-ok-1.log" "$CONC_INPUT_OK"
spawn_parallel_app "$TMP/concurrent-fail-1.log" "$CONC_INPUT_FAIL"
spawn_parallel_app "$TMP/concurrent-ok-2.log" "$CONC_INPUT_OK"
spawn_parallel_app "$TMP/concurrent-fail-2.log" "$CONC_INPUT_FAIL"
CONC_OUTS=("${APP_OUTS[@]}")

# While the blocker still sleeps, record app sessions of this clone busy in a
# purchase-detail call: with the row lock held they can only be waiting on it.
max_waiting=0
WAITING_SNAPSHOT="$TMP/waiting.txt"
: >"$WAITING_SNAPSHOT"
while [ "$(Q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE $SLEEP_FILTER;")" = 1 ]; do
    snapshot="$(Q "SELECT ID, TIME, STATE, LEFT(INFO, 80) FROM information_schema.PROCESSLIST
        WHERE DB='$DB' AND COMMAND IN ('Query','Execute') AND ID<>CONNECTION_ID()
        AND INFO NOT LIKE 'DO SLEEP(%' AND INFO NOT LIKE '%PROCESSLIST%';")"
    waiting=0
    [ -z "$snapshot" ] || waiting="$(printf '%s\n' "$snapshot" | wc -l)"
    if (( waiting > max_waiting )); then
        max_waiting="$waiting"
        printf '%s\n' "$snapshot" >"$WAITING_SNAPSHOT"
    fi
    sleep 0.2
done
if [ "$max_waiting" -ge 4 ]; then
    ok "las 4 sesiones quedaron en espera del mismo bloqueo ($max_waiting en espera)"
else
    failed "no hubo contención real: solo $max_waiting sesiones esperaron el bloqueo: $(cat "$WAITING_SNAPSHOT")"
fi

stop_parallel_apps || true
for i in "${!APP_RCS[@]}"; do
    if [ "${APP_RCS[$i]}" -eq 0 ]; then
        ok "$(basename "${CONC_OUTS[$i]}" .log) terminó con código 0"
    else
        failed "$(basename "${CONC_OUTS[$i]}" .log) terminó con código ${APP_RCS[$i]}"
    fi
done
blocker_status=0
wait "$BLOCKER_PID" || blocker_status=$?
BLOCKER_PID=""
if [ "$blocker_status" -eq 0 ]; then
    ok 'la sesión bloqueadora terminó y confirmó'
else
    failed "la sesión bloqueadora terminó con código $blocker_status: $(tail -n 5 "$BLOCKER_OUT" 2>/dev/null)"
fi

for out in "$TMP"/concurrent-ok-*.log; do
    if grep -qF 'Queda ABIERTA para pagar despues.' "$out"; then
        ok "$(basename "$out" .log) cerró la compra y quedó ABIERTA"
    else
        failed "$(basename "$out" .log) no confirmó el cierre de la compra"
    fi
done
for out in "$TMP"/concurrent-fail-*.log; do
    if grep -qF 'factura y sus movimientos se revirtieron completos' "$out"; then
        ok "$(basename "$out" .log) informó la reversión total"
    else
        failed "$(basename "$out" .log) no informó que la factura y sus movimientos se revirtieron completos"
    fi
done
# A lock conflict the app retried shows only its retry notice with the error
# code (no server text), so any Deadlock / Lock wait timeout / Record has
# changed text left in a log is a conflict that was NOT resolved (the retries
# ran out and the purchase was lost). Each invoice runs at READ COMMITTED, so
# the expected retry count is 0; the retry stays as a safety net and a nonzero
# count is only reported.
RETRY_NOTICE='Conflicto de bloqueo con otra compra (error '
unresolved_lock_errors() { grep -iE 'deadlock|lock wait timeout|record has changed since last read' "$@" || true; }
retried="$(cat "${CONC_OUTS[@]}" | grep -cF "$RETRY_NOTICE" || true)"
retry_codes="$(cat "${CONC_OUTS[@]}" | grep -oE 'Conflicto de bloqueo con otra compra \(error [0-9]+\)' \
    | grep -oE '[0-9]+' | sort | uniq -c | awk '{printf "%s%s×%s", (NR>1?", ":""), $2, $1}' || true)"
best_effort_stdout "INFO  reintentos de factura por conflicto de bloqueo: $retried${retry_codes:+ (códigos: $retry_codes)} (esperado 0 con READ COMMITTED)"
# The leftover-error check must still catch an unresolved conflict and must not
# flag a resolved one (retry notice only).
printf 'Linea X fallo: Error DB: Record has changed since last read in table INVENTARIO\n' >"$TMP/probe-unresolved.txt"
printf 'Conflicto de bloqueo con otra compra (error 1020); reintentando la factura (intento 2 de 3).\n' >"$TMP/probe-resolved.txt"
if [ -n "$(unresolved_lock_errors "$TMP/probe-unresolved.txt")" ] && [ -z "$(unresolved_lock_errors "$TMP/probe-resolved.txt")" ]; then
    ok 'el control de errores sin resolver detecta un 1020 sin reintento y no marca el aviso de reintento'
else
    failed 'el control de errores sin resolver no distingue un conflicto sin resolver de un reintento'
fi
lock_errors="$(unresolved_lock_errors "${CONC_OUTS[@]}")"
if [ -z "$lock_errors" ]; then
    ok 'ninguna sesión quedó con un Deadlock, Lock wait timeout ni Record has changed sin resolver'
else
    failed "errores de bloqueo sin resolver en sesiones concurrentes: $lock_errors"
fi

STOCK_1="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD3;")"
PURCHASES_1="$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV3;")"
DETAILS_1="$(Q "SELECT COUNT(*) FROM DETALLE_COMPRA WHERE ID_PRODUCTO=$PROD3;")"
MOVES_1="$(Q "SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO=$PROD3;")"
if [ "$STOCK_1" = "$((STOCK_0 + 2))" ] && [ "$PURCHASES_1" = "$((PURCHASES_0 + 2))" ] \
    && [ "$DETAILS_1" = "$((DETAILS_0 + 2))" ] && [ "$MOVES_1" = "$((MOVES_0 + 2))" ]; then
    ok "la concurrencia dejó stock $STOCK_0→$STOCK_1, 2 compras, 2 líneas y 2 movimientos"
else
    failed "concurrencia con efectos incorrectos: stock $STOCK_0→$STOCK_1 compras $PURCHASES_0→$PURCHASES_1 lineas $DETAILS_0→$DETAILS_1 movimientos $MOVES_0→$MOVES_1"
fi

# Case 6: lock order between editing an open purchase (cancel it, remove a
# line, modify a line) and a new invoice of the same product D.
# 22_SP_AGREGAR_DETALLE_COMPRA locks PRODUCTOS(D) and then INVENTARIO(D); the
# editing paths must take them in the same order. A blocker session holds
# PRODUCTOS(D): the new invoice queues on it first, then the editor queues
# too. With the opposite order (the routines before 05/12/2026) the editor
# already holds INVENTARIO(D) when it waits for PRODUCTOS(D), so releasing the
# blocker hands PRODUCTOS(D) to the invoice, which then waits for
# INVENTARIO(D): a deadlock. The invoice already wrote three lines (products
# A, B, C), so it is the heavier transaction and InnoDB picks the editor as the
# victim; the editor has no retry, so it fails. With the fixed order the editor
# simply waits for the invoice to commit.
SUPPLIER_EMAIL_D="zz.atomic.purchase-d.${RUN_ID}@test.local"
SUPPLIER_EMAIL_E="zz.atomic.purchase-e.${RUN_ID}@test.local"
PRODUCT_CODE_D="ZZ-AP-D-${RUN_ID}"
PRODUCT_NAME_D="ZZ ATOMIC PURCHASE PRODUCT D ${RUN_ID}"
Q "SET @mar=(SELECT MIN(ID_MARCA) FROM MARCAS);
SET @cat=(SELECT MIN(ID_CATEGORIA) FROM CATEGORIAS);
INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
 VALUES ('ZZ ATOMIC PURCHASE SUPPLIER D','80904${RUN_ID}','${SUPPLIER_EMAIL_D}','TEST');
SET @testprov4=LAST_INSERT_ID();
INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
 VALUES ('ZZ ATOMIC PURCHASE SUPPLIER E','80905${RUN_ID}','${SUPPLIER_EMAIL_E}','TEST');
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
 VALUES ('${PRODUCT_NAME_D}','atomic purchase fixture D',100.00,'${PRODUCT_CODE_D}',@mar,@cat,@testprov4);
SET @prod4=LAST_INSERT_ID();
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION)
 VALUES (@prod4,10,1,'ZZ');"
PROV4="$(Q "SELECT ID_PROVEEDOR FROM PROVEEDORES WHERE EMAIL='$SUPPLIER_EMAIL_D';")"
PROV5="$(Q "SELECT ID_PROVEEDOR FROM PROVEEDORES WHERE EMAIL='$SUPPLIER_EMAIL_E';")"
PROD4="$(Q "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE CODIGO='$PRODUCT_CODE_D';")"
[[ "$PROV4" =~ ^[0-9]+$ && "$PROV5" =~ ^[0-9]+$ && "$PROD4" =~ ^[0-9]+$ ]] || { echo 'No se pudo crear el fixture del orden de bloqueos.' >&2; exit 1; }
# The concurrent invoice (supplier E): lines A, B, C and finally D.
CASE6_INVOICE="\n14\n1\n$PROD\n1\n10.00\n$PROV5\n$PROD2\n1\n10.00\n$PROV5\n$PROD3\n1\n10.00\n$PROV5\n$PROD4\n1\n10.00\n$PROV5\n\ns\nn\n\n"
CASE6_FILTER="DB='$DB' AND COMMAND IN ('Query','Execute') AND ID<>CONNECTION_ID()
    AND INFO NOT LIKE 'DO SLEEP(%' AND INFO NOT LIKE '%PROCESSLIST%'"
# Waits until at least $1 app sessions of this clone stay busy for 5 polls in a
# row: with PRODUCTOS(D) held by the blocker they can only be waiting on it.
wait_busy_sessions() {
    local want="$1" stable=0 busy
    for _ in $(seq 1 75); do
        busy="$(Q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE $CASE6_FILTER;")"
        if [ "$busy" -ge "$want" ]; then stable=$((stable + 1)); else stable=0; fi
        [ "$stable" -lt 5 ] || return 0
        sleep 0.2
    done
    return 1
}
# The purchase list pages by 10: past one page the app asks for a page key.
case6_page_key() {
    if [ "$(Q 'SELECT COUNT(*) FROM COMPRAS;')" -gt 10 ]; then printf '\\n'; fi
}
# Commits one open purchase of supplier D through the app; sets CASE6_PURCHASE.
case6_setup_purchase() {
    local label="$1" input="$2" out="$TMP/case6-$1-setup.log"
    spawn_app "$out" "$input"
    wait_for "$out" 'Queda ABIERTA para pagar despues.' || failed "caso 6 $label: la compra previa no quedó ABIERTA"
    wait_for "$out" 'Presione Enter para volver...' || true
    stop_app || { app_status=$?; failed "caso 6 $label: la app de la compra previa terminó con código $app_status"; }
    CASE6_PURCHASE="$(Q "SELECT MAX(ID_COMPRA) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV4 AND ESTADO='ABIERTA';")"
    CASE6_OWNER="$(Q "SELECT ID_EMPLEADO FROM COMPRAS WHERE ID_COMPRA=${CASE6_PURCHASE:-0};")"
    [[ "$CASE6_PURCHASE" =~ ^[0-9]+$ && "$CASE6_OWNER" =~ ^[0-9]+$ ]] || { echo "Caso 6 $label: no se pudo crear la compra previa." >&2; exit 1; }
}
# Runs the editor and the new invoice of D against the PRODUCTOS(D) blocker.
run_case6() {
    local label="$1" editor_input="$2" editor_ok="$3"
    local blocker_out="$TMP/case6-$label-blocker.out"
    local invoice_out="$TMP/case6-$label-invoice.log" editor_out="$TMP/case6-$label-editor.log"
    local held=0 queued=0 snapshot="" blocker_status=0 i lock_errors retried
    local before_invoices
    before_invoices="$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV5 AND ESTADO='ABIERTA';")"
    R --database="$DB" -N -B -e "START TRANSACTION;
SELECT ID_PRODUCTO FROM PRODUCTOS WHERE ID_PRODUCTO=$PROD4 FOR UPDATE;
DO SLEEP(10);
COMMIT;" >"$blocker_out" 2>&1 &
    BLOCKER_PID=$!
    for _ in $(seq 1 50); do
        if [ "$(Q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE $SLEEP_FILTER;")" = 1 ]; then held=1; break; fi
        sleep 0.1
    done
    spawn_parallel_app "$invoice_out" "$CASE6_INVOICE"
    if [ "$held" -eq 1 ] && wait_busy_sessions 1; then
        spawn_parallel_app "$editor_out" "$editor_input"
        if wait_busy_sessions 2; then
            snapshot="$(Q "SELECT ID, STATE, LEFT(INFO, 90) FROM information_schema.PROCESSLIST WHERE $CASE6_FILTER;")"
            [ "$(Q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE $SLEEP_FILTER;")" = 1 ] && queued=1
        fi
    else
        spawn_parallel_app "$editor_out" "$editor_input"
    fi
    if [ "$queued" -eq 1 ]; then
        ok "caso 6 $label: la factura nueva y la edición esperaron detrás del bloqueo de PRODUCTOS"
    else
        failed "caso 6 $label: no hubo contención real (bloqueo=$held): $snapshot"
    fi
    stop_parallel_apps || true
    wait "$BLOCKER_PID" || blocker_status=$?
    BLOCKER_PID=""
    [ "$blocker_status" -eq 0 ] || failed "caso 6 $label: la sesión bloqueadora terminó con código $blocker_status: $(tail -n 5 "$blocker_out" 2>/dev/null)"
    for i in 0 1; do
        if [ "${APP_RCS[$i]:-1}" -eq 0 ]; then
            ok "caso 6 $label: $( [ "$i" -eq 0 ] && echo factura || echo edición ) terminó con código 0"
        else
            failed "caso 6 $label: $( [ "$i" -eq 0 ] && echo factura || echo edición ) terminó con código ${APP_RCS[$i]:-?}"
        fi
    done
    if grep -qF 'Queda ABIERTA para pagar despues.' "$invoice_out" \
        && [ "$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV5 AND ESTADO='ABIERTA';")" = "$((before_invoices + 1))" ]; then
        ok "caso 6 $label: la factura nueva quedó guardada"
    else
        failed "caso 6 $label: la factura nueva no quedó guardada"
    fi
    if grep -qF -- "$editor_ok" "$editor_out"; then
        ok "caso 6 $label: la edición confirmó: $editor_ok"
    else
        failed "caso 6 $label: la edición no confirmó ($editor_ok): $(grep -F '>>>' "$editor_out" | tail -n 1)"
    fi
    retried="$(grep -cF "$RETRY_NOTICE" "$invoice_out" || true)"
    best_effort_stdout "INFO  caso 6 $label: reintentos de la factura por conflicto de bloqueo: $retried"
    lock_errors="$(unresolved_lock_errors "$invoice_out" "$editor_out")"
    if [ -z "$lock_errors" ]; then
        ok "caso 6 $label: ningún Deadlock, Lock wait timeout ni Record has changed sin resolver"
    else
        failed "caso 6 $label: errores de bloqueo sin resolver: $lock_errors"
    fi
}

# 6a: cancel an open purchase of D while a new invoice of D closes.
case6_setup_purchase cancel "\n14\n1\n$PROD4\n1\n10.00\n$PROV4\n\ns\nn\n\n"
STOCK_D0="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD4;")"
run_case6 cancel "\n14\n7\n$(case6_page_key)$CASE6_PURCHASE\n$CASE6_OWNER\n\n" \
    "EXITO: COMPRA #$CASE6_PURCHASE CANCELADA Y MERCANCIA REVERTIDA."
STATE_D="$(Q "SELECT ESTADO FROM COMPRAS WHERE ID_COMPRA=$CASE6_PURCHASE;")"
STOCK_D1="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD4;")"
if [ "$STATE_D" = CANCELADA ] && [ "$STOCK_D1" = "$STOCK_D0" ]; then
    ok "caso 6 cancel: compra CANCELADA y stock de D $STOCK_D0→$STOCK_D1 (-1 cancelada, +1 factura nueva)"
else
    failed "caso 6 cancel: estado=$STATE_D stock de D $STOCK_D0→$STOCK_D1 (esperado CANCELADA y $STOCK_D0)"
fi

# 6b: remove line D from an open purchase (A + D) while a new invoice of D closes.
case6_setup_purchase quitar "\n14\n1\n$PROD\n1\n10.00\n$PROV4\n$PROD4\n1\n10.00\n$PROV4\n\ns\nn\n\n"
STOCK_D0="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD4;")"
run_case6 quitar "\n14\n11\n$(case6_page_key)$CASE6_PURCHASE\n$PROD4\n\n" \
    "EXITO: PRODUCTO #$PROD4 QUITADO DE LA COMPRA #$CASE6_PURCHASE."
LINES_D="$(Q "SELECT COUNT(*) FROM DETALLE_COMPRA WHERE ID_COMPRA=$CASE6_PURCHASE AND ID_PRODUCTO=$PROD4;")"
LINES_A="$(Q "SELECT COUNT(*) FROM DETALLE_COMPRA WHERE ID_COMPRA=$CASE6_PURCHASE AND ID_PRODUCTO=$PROD;")"
STOCK_D1="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD4;")"
if [ "$LINES_D" = 0 ] && [ "$LINES_A" = 1 ] && [ "$STOCK_D1" = "$STOCK_D0" ]; then
    ok "caso 6 quitar: la línea D salió, la A quedó y stock de D $STOCK_D0→$STOCK_D1"
else
    failed "caso 6 quitar: líneas D=$LINES_D A=$LINES_A stock de D $STOCK_D0→$STOCK_D1 (esperado 0, 1 y $STOCK_D0)"
fi

# 6c: modify line D (quantity 1 -> 2) while a new invoice of D closes.
case6_setup_purchase modificar "\n14\n1\n$PROD4\n1\n10.00\n$PROV4\n\ns\nn\n\n"
STOCK_D0="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD4;")"
run_case6 modificar "\n14\n10\n$(case6_page_key)$CASE6_PURCHASE\n$PROD4\n2\n10.00\n\n" \
    'EXITO: LINEA MODIFICADA'
QTY_D="$(Q "SELECT CANTIDAD FROM DETALLE_COMPRA WHERE ID_COMPRA=$CASE6_PURCHASE AND ID_PRODUCTO=$PROD4;")"
STOCK_D1="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$PROD4;")"
if [ "$QTY_D" = 2 ] && [ "$STOCK_D1" = "$((STOCK_D0 + 2))" ]; then
    ok "caso 6 modificar: la línea D quedó en 2 y stock de D $STOCK_D0→$STOCK_D1 (+1 edición, +1 factura nueva)"
else
    failed "caso 6 modificar: cantidad D=$QTY_D stock de D $STOCK_D0→$STOCK_D1 (esperado 2 y $((STOCK_D0 + 2)))"
fi

# Case 7: same lock-order race as case 6, but for the three stock paths outside
# purchase editing: cancel a sale (SP_CANCELAR_VENTA), approve a sales return
# (TR_REINTEGRAR_STOCK_DEVOLUCION) and process a purchase return
# (TR_PROCESAR_DEVOLUCION_COMPRA). Each one writes INVENTARIO(X) and then
# needs PRODUCTOS(X) through the MOVIMIENTOS_INVENTARIO foreign key; a new
# invoice of X takes PRODUCTOS(X) and then INVENTARIO(X). Same PRODUCTOS(X)
# blocker as case 6: the invoice queues first, the action second. None of the
# three is retried by the app, so a deadlock (or a 1020 from a stale read
# snapshot) would lose it. Each sub-case has its own product X; the sales
# actions run through the app menus (7c over SQL, see below), the sales they act
# on are prepared with the clone's sales/payment procedures (the cart UI asks
# for a client, payment and receipt flow that this test does not exercise).
# Install the repo definitions of the three routines, plus the sales-return
# BEFORE UPDATE trigger (TR_BLOQUEAR_CAMBIO_DEVOLUCION) that takes the
# PRODUCTOS -> INVENTARIO locks before every AFTER UPDATE trigger of
# DEVOLUCIONES; each trigger keeps its position among the UPDATE triggers of its
# table.
case7_trigger_order() {
    Q "SELECT GROUP_CONCAT(CONCAT(ACTION_TIMING, ':', TRIGGER_NAME) ORDER BY ACTION_TIMING, ACTION_ORDER) FROM information_schema.TRIGGERS
        WHERE TRIGGER_SCHEMA='$DB' AND EVENT_OBJECT_TABLE='$1' AND EVENT_MANIPULATION='UPDATE';"
}
case7_next_trigger() {
    Q "SELECT IFNULL((SELECT n.TRIGGER_NAME FROM information_schema.TRIGGERS t JOIN information_schema.TRIGGERS n
        ON n.TRIGGER_SCHEMA=t.TRIGGER_SCHEMA AND n.EVENT_OBJECT_TABLE=t.EVENT_OBJECT_TABLE
        AND n.ACTION_TIMING=t.ACTION_TIMING AND n.EVENT_MANIPULATION=t.EVENT_MANIPULATION
        AND n.ACTION_ORDER=t.ACTION_ORDER+1
        WHERE t.TRIGGER_SCHEMA='$DB' AND t.TRIGGER_NAME='$1'), '');"
}
CASE7_ORDER_DEV0="$(case7_trigger_order DEVOLUCIONES)"
CASE7_ORDER_DEVC0="$(case7_trigger_order DEVOLUCION_COMPRA)"
python3 - "$(case7_next_trigger TR_REINTEGRAR_STOCK_DEVOLUCION)" "$(case7_next_trigger TR_PROCESAR_DEVOLUCION_COMPRA)" \
    "$(case7_next_trigger TR_BLOQUEAR_CAMBIO_DEVOLUCION)" <<'PY' >"$TMP/case7.sql"
import re, sys
def block(path, kind, name):
    match = re.search(r'CREATE ' + kind + ' ' + name + r'\b[\s\S]*?END\s*//', open(path).read())
    assert match, name + ' definition not found'
    return match.group()
def locks_product(name, ddl):
    assert re.search(r'FROM PRODUCTOS WHERE ID_PRODUCTO = \w+ FOR UPDATE', ddl), name + ' has no PRODUCTOS row lock'
ddl = block('modulos/21-VENTAS.sql', 'PROCEDURE', 'SP_CANCELAR_VENTA')
locks_product('SP_CANCELAR_VENTA', ddl)
hook = "        RESIGNAL;\n    END;\n"
assert hook in ddl, 'exit handler of SP_CANCELAR_VENTA not found'
ddl = ddl.replace(hook, hook + "    CALL SP_EXIGIR_PERMISO('SP_CANCELAR_VENTA');\n", 1)
print('DROP PROCEDURE SP_CANCELAR_VENTA;\nDELIMITER //\n' + ddl + '\nDELIMITER ;')
for path, name, after in (('modulos/26-DEVOLUCIONES.sql', 'TR_BLOQUEAR_CAMBIO_DEVOLUCION', sys.argv[3]),
                          ('modulos/26-DEVOLUCIONES.sql', 'TR_REINTEGRAR_STOCK_DEVOLUCION', sys.argv[1]),
                          ('modulos/19-COMPRAS.sql', 'TR_PROCESAR_DEVOLUCION_COMPRA', sys.argv[2])):
    ddl = block(path, 'TRIGGER', name)
    if name != 'TR_REINTEGRAR_STOCK_DEVOLUCION':
        locks_product(name, ddl)
    if after:
        assert re.fullmatch(r'[A-Za-z0-9_]+', after), after
        ddl = ddl.replace('FOR EACH ROW\n', 'FOR EACH ROW\nPRECEDES ' + after + '\n', 1)
    print('DROP TRIGGER ' + name + ';\nDELIMITER //\n' + ddl + '\nDELIMITER ;')
PY
R --database="$DB" <"$TMP/case7.sql"
if [ "$(case7_trigger_order DEVOLUCIONES)" = "$CASE7_ORDER_DEV0" ] && [ "$(case7_trigger_order DEVOLUCION_COMPRA)" = "$CASE7_ORDER_DEVC0" ]; then
    ok "caso 7: triggers del repo instalados sin cambiar el orden ($CASE7_ORDER_DEV0 | $CASE7_ORDER_DEVC0)"
else
    failed "caso 7: cambió el orden de triggers: $CASE7_ORDER_DEV0 → $(case7_trigger_order DEVOLUCIONES) | $CASE7_ORDER_DEVC0 → $(case7_trigger_order DEVOLUCION_COMPRA)"
fi
CASE7_EMP="$(Q "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='$EMPLOYEE';")"
CASE7_CLIENT="$(Q 'SELECT MIN(ID_CLIENTE) FROM CLIENTES;')"
CASE7_METHOD="$(Q 'SELECT MIN(ID_METODO_PAGO) FROM METODOS_PAGO;')"
[[ "$CASE7_EMP" =~ ^[0-9]+$ && "$CASE7_CLIENT" =~ ^[0-9]+$ && "$CASE7_METHOD" =~ ^[0-9]+$ ]] || { echo 'Caso 7: falta empleado, cliente o método de pago.' >&2; exit 1; }
# Creates product X of sub-case $1, code tag $2 (stock 10, supplier D); sets
# CASE7_PROD.
case7_product() {
    local code="ZZ-AP-7$2-${RUN_ID}"
    Q "SET @mar=(SELECT MIN(ID_MARCA) FROM MARCAS);
SET @cat=(SELECT MIN(ID_CATEGORIA) FROM CATEGORIAS);
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
 VALUES ('ZZ ATOMIC PURCHASE PRODUCT 7$1 ${RUN_ID}','atomic purchase fixture 7$1',100.00,'$code',@mar,@cat,$PROV4);
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION)
 VALUES (LAST_INSERT_ID(),10,1,'ZZ');"
    CASE7_PROD="$(Q "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE CODIGO='$code';")"
    [[ "$CASE7_PROD" =~ ^[0-9]+$ ]] || { echo "Caso 7 $1: no se pudo crear el producto." >&2; exit 1; }
}
# Opens a sale of one unit of CASE7_PROD (paid in full when $1 = pagada);
# sets CASE7_SALE and CASE7_SALE_LINE.
case7_sale() {
    local pay=""
    [ "$1" != pagada ] || pay="SELECT BRUTO_NETO INTO @bruto FROM VW_VENTA_NETA WHERE ID_VENTA=@venta;
CALL 24_SP_REGISTRAR_PAGO(@venta, $CASE7_METHOD, @bruto, $CASE7_EMP, NULL, UUID());"
    Q "CALL 21_SP_INICIAR_VENTA($CASE7_EMP, $CASE7_CLIENT, @venta);
CALL SP_AGREGAR_DETALLE_VENTA(@venta, $CASE7_PROD, 1, $CASE7_EMP, 0);
$pay" >/dev/null
    CASE7_SALE="$(Q "SELECT MAX(ID_VENTA) FROM VENTAS WHERE ID_EMPLEADO=$CASE7_EMP;")"
    CASE7_SALE_LINE="$(Q "SELECT ID_DETALLE_VENTA FROM DETALLES_VENTA WHERE ID_VENTA=${CASE7_SALE:-0} AND ID_PRODUCTO=$CASE7_PROD;")"
    [[ "$CASE7_SALE" =~ ^[0-9]+$ && "$CASE7_SALE_LINE" =~ ^[0-9]+$ ]] || { echo 'Caso 7: no se pudo crear la venta.' >&2; exit 1; }
}
# Starts the action: app input, or "sql:<statement>" for a plain SQL session
# (reaped with the parallel apps).
case7_spawn_action() {
    if [[ "$2" == sql:* ]]; then
        R --database="$DB" -N -B -e "${2#sql:}" >"$1" 2>&1 &
        APP_PIDS+=("$!")
        APP_OUTS+=("$1")
    else
        spawn_parallel_app "$1" "$2"
    fi
}
# Runs the action and a new invoice of CASE7_PROD against the PRODUCTOS blocker.
run_case7() {
    local label="$1" action_input="$2" action_ok="$3"
    local blocker_out="$TMP/case7-$label-blocker.out"
    local invoice_out="$TMP/case7-$label-invoice.log" action_out="$TMP/case7-$label-action.log"
    local invoice="\n14\n1\n$PROD\n1\n10.00\n$PROV5\n$PROD2\n1\n10.00\n$PROV5\n$PROD3\n1\n10.00\n$PROV5\n$CASE7_PROD\n1\n10.00\n$PROV5\n\ns\nn\n\n"
    local held=0 queued=0 snapshot="" blocker_status=0 i lock_errors retried before_invoices
    before_invoices="$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV5 AND ESTADO='ABIERTA';")"
    R --database="$DB" -N -B -e "START TRANSACTION;
SELECT ID_PRODUCTO FROM PRODUCTOS WHERE ID_PRODUCTO=$CASE7_PROD FOR UPDATE;
DO SLEEP(10);
COMMIT;" >"$blocker_out" 2>&1 &
    BLOCKER_PID=$!
    for _ in $(seq 1 50); do
        if [ "$(Q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE $SLEEP_FILTER;")" = 1 ]; then held=1; break; fi
        sleep 0.1
    done
    spawn_parallel_app "$invoice_out" "$invoice"
    if [ "$held" -eq 1 ] && wait_busy_sessions 1; then
        case7_spawn_action "$action_out" "$action_input"
        if wait_busy_sessions 2; then
            snapshot="$(Q "SELECT ID, STATE, LEFT(INFO, 90) FROM information_schema.PROCESSLIST WHERE $CASE6_FILTER;")"
            [ "$(Q "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE $SLEEP_FILTER;")" = 1 ] && queued=1
        fi
    else
        case7_spawn_action "$action_out" "$action_input"
    fi
    if [ "$queued" -eq 1 ]; then
        ok "caso 7 $label: la factura nueva y la acción esperaron detrás del bloqueo de PRODUCTOS"
    else
        failed "caso 7 $label: no hubo contención real (bloqueo=$held): $snapshot"
    fi
    stop_parallel_apps || true
    wait "$BLOCKER_PID" || blocker_status=$?
    BLOCKER_PID=""
    [ "$blocker_status" -eq 0 ] || failed "caso 7 $label: la sesión bloqueadora terminó con código $blocker_status: $(tail -n 5 "$blocker_out" 2>/dev/null)"
    for i in 0 1; do
        if [ "${APP_RCS[$i]:-1}" -eq 0 ]; then
            ok "caso 7 $label: $( [ "$i" -eq 0 ] && echo factura || echo acción ) terminó con código 0"
        else
            failed "caso 7 $label: $( [ "$i" -eq 0 ] && echo factura || echo acción ) terminó con código ${APP_RCS[$i]:-?}"
        fi
    done
    if grep -qF 'Queda ABIERTA para pagar despues.' "$invoice_out" \
        && [ "$(Q "SELECT COUNT(*) FROM COMPRAS WHERE ID_PROVEEDOR=$PROV5 AND ESTADO='ABIERTA';")" = "$((before_invoices + 1))" ]; then
        ok "caso 7 $label: la factura nueva quedó guardada"
    else
        failed "caso 7 $label: la factura nueva no quedó guardada"
    fi
    if grep -qF -- "$action_ok" "$action_out"; then
        ok "caso 7 $label: la acción confirmó: $action_ok"
    else
        failed "caso 7 $label: la acción no confirmó ($action_ok): $(grep -E '>>>|No se pudo|ERROR' "$action_out" | tail -n 2)"
    fi
    retried="$(grep -cF "$RETRY_NOTICE" "$invoice_out" || true)"
    best_effort_stdout "INFO  caso 7 $label: reintentos de la factura por conflicto de bloqueo: $retried"
    lock_errors="$(unresolved_lock_errors "$invoice_out" "$action_out")"
    if [ -z "$lock_errors" ]; then
        ok "caso 7 $label: ningún Deadlock, Lock wait timeout ni Record has changed sin resolver"
    else
        failed "caso 7 $label: errores de bloqueo sin resolver: $lock_errors"
    fi
}

# 7a: cancel an open sale of X while a new invoice of X closes.
case7_product cancelar V
case7_sale abierta
STOCK_X0="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$CASE7_PROD;")"
run_case7 cancelar "\n13\n3\n$CASE7_SALE\n$CASE7_EMP\n\n" \
    "EXITO: VENTA #$CASE7_SALE CANCELADA Y STOCK RESTITUIDO."
STATE_X="$(Q "SELECT ESTADO FROM VENTAS WHERE ID_VENTA=$CASE7_SALE;")"
STOCK_X1="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$CASE7_PROD;")"
if [ "$STATE_X" = CANCELADA ] && [ "$STOCK_X1" = "$((STOCK_X0 + 2))" ]; then
    ok "caso 7 cancelar: venta CANCELADA y stock de X $STOCK_X0→$STOCK_X1 (+1 cancelación, +1 factura nueva)"
else
    failed "caso 7 cancelar: estado=$STATE_X stock de X $STOCK_X0→$STOCK_X1 (esperado CANCELADA y $((STOCK_X0 + 2)))"
fi

# 7b: approve a sales return of X while a new invoice of X closes.
case7_product devventa R
case7_sale pagada
STOCK_X0="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$CASE7_PROD;")"
CASE7_DETAIL_PAGE=""
[ "$(Q 'CALL SP_CONTAR_DETALLES_VENDIDOS();')" -le 10 ] || CASE7_DETAIL_PAGE='\n'
run_case7 devventa "\n13\n5\n$CASE7_DETAIL_PAGE$CASE7_SALE_LINE\n$CASE7_EMP\n1\nZZ devolucion caso 7\n\n\na\n\n" \
    'MARCADA COMO APROBADA'
STATE_X="$(Q "SELECT ESTADO FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA=$CASE7_SALE_LINE;")"
STOCK_X1="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$CASE7_PROD;")"
if [ "$STATE_X" = APROBADA ] && [ "$STOCK_X1" = "$((STOCK_X0 + 2))" ]; then
    ok "caso 7 devventa: devolución APROBADA y stock de X $STOCK_X0→$STOCK_X1 (+1 devolución, +1 factura nueva)"
else
    failed "caso 7 devventa: estado=$STATE_X stock de X $STOCK_X0→$STOCK_X1 (esperado APROBADA y $((STOCK_X0 + 2)))"
fi

# 7c: process a purchase return of X while a new invoice of X closes. The
# returned purchase (supplier D) is committed through the app and paid in full
# with the clone's payment procedure, so it is RECIBIDA. The return is
# registered and processed with the same calls as the app's "Devolucion de
# compra" (compras.cpp), over SQL, so the action session is waiting on the
# lock as soon as it starts. The menu path itself (it used to save the
# PENDIENTE return and then print "No se pudo registrar la devolucion.") is
# covered end to end by case 8.
case7_product devcompra P
case6_setup_purchase devcompra "\n14\n1\n$CASE7_PROD\n1\n10.00\n$PROV4\n\ns\nn\n\n"
Q "SET @total=(SELECT BRUTO_NETO FROM VW_COMPRA_NETA WHERE ID_COMPRA=$CASE6_PURCHASE);
CALL SP_REGISTRAR_PAGO_COMPRA($CASE6_PURCHASE, $CASE7_METHOD, @total, NULL, UUID());" >/dev/null
CASE7_PURCHASE_LINE="$(Q "SELECT ID_DETALLE_COMPRA FROM DETALLE_COMPRA WHERE ID_COMPRA=$CASE6_PURCHASE AND ID_PRODUCTO=$CASE7_PROD;")"
CASE7_PURCHASE_STATE="$(Q "SELECT ESTADO FROM COMPRAS WHERE ID_COMPRA=$CASE6_PURCHASE;")"
[[ "$CASE7_PURCHASE_LINE" =~ ^[0-9]+$ && "$CASE7_PURCHASE_STATE" = RECIBIDA ]] || { echo "Caso 7 devcompra: la compra previa no quedó RECIBIDA ($CASE7_PURCHASE_STATE)." >&2; exit 1; }
Q "CALL SP_REGISTRAR_DEVOLUCION_COMPRA($CASE7_PURCHASE_LINE, $CASE7_EMP, 1, 'ZZ devolucion caso 7', 'BUENO', @dv);" >/dev/null
CASE7_RETURN="$(Q "SELECT ID_DEVOLUCION_COMPRA FROM DEVOLUCION_COMPRA WHERE ID_DETALLE_COMPRA=$CASE7_PURCHASE_LINE AND ESTADO='PENDIENTE';")"
[[ "$CASE7_RETURN" =~ ^[0-9]+$ ]] || { echo 'Caso 7 devcompra: no se pudo registrar la devolución pendiente.' >&2; exit 1; }
STOCK_X0="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$CASE7_PROD;")"
run_case7 devcompra "sql:CALL SP_PROCESAR_DEVOLUCION_COMPRA($CASE7_RETURN, 'PROCESADA', NULL);" \
    "EXITO: DEVOLUCION #$CASE7_RETURN PROCESADA."
STATE_X="$(Q "SELECT ESTADO FROM DEVOLUCION_COMPRA WHERE ID_DETALLE_COMPRA=$CASE7_PURCHASE_LINE;")"
STOCK_X1="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$CASE7_PROD;")"
if [ "$STATE_X" = PROCESADA ] && [ "$STOCK_X1" = "$STOCK_X0" ]; then
    ok "caso 7 devcompra: devolución PROCESADA y stock de X $STOCK_X0→$STOCK_X1 (-1 devolución, +1 factura nueva)"
else
    failed "caso 7 devcompra: estado=$STATE_X stock de X $STOCK_X0→$STOCK_X1 (esperado PROCESADA y $STOCK_X0)"
fi

# Case 8: purchase return through the app menu, end to end (Compras ->
# Devolucion de compra -> "p" to process). A RECIBIDA purchase of a fresh
# product Y (committed through the app, paid in full with the clone's payment
# procedure) is returned one unit: the return must end PROCESADA, the stock of
# Y must drop by the returned quantity, and the app must show the success
# message and exit 0.
case7_product devmenu M
CASE8_PROD="$CASE7_PROD"
case6_setup_purchase devmenu "\n14\n1\n$CASE8_PROD\n2\n10.00\n$PROV4\n\ns\nn\n\n"
CASE8_PURCHASE="$CASE6_PURCHASE"
Q "SET @total=(SELECT BRUTO_NETO FROM VW_COMPRA_NETA WHERE ID_COMPRA=$CASE8_PURCHASE);
CALL SP_REGISTRAR_PAGO_COMPRA($CASE8_PURCHASE, $CASE7_METHOD, @total, NULL, UUID());" >/dev/null
CASE8_LINE="$(Q "SELECT ID_DETALLE_COMPRA FROM DETALLE_COMPRA WHERE ID_COMPRA=$CASE8_PURCHASE AND ID_PRODUCTO=$CASE8_PROD;")"
CASE8_STATE="$(Q "SELECT ESTADO FROM COMPRAS WHERE ID_COMPRA=$CASE8_PURCHASE;")"
[[ "$CASE8_LINE" =~ ^[0-9]+$ && "$CASE8_STATE" = RECIBIDA ]] || { echo "Caso 8: la compra previa no quedó RECIBIDA ($CASE8_STATE)." >&2; exit 1; }
STOCK_Y0="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$CASE8_PROD;")"
OUT="$TMP/case8-devcompra-menu.log"
spawn_app "$OUT" "\n14\n3\n$(case6_page_key)$CASE8_PURCHASE\n$CASE8_LINE\n$CASE7_EMP\n1\nZZ devolucion caso 8\n\np\n\n"
wait_for "$OUT" 'Presione Enter para volver...' || true
if stop_app; then
    ok 'caso 8: la app de la devolución de compra terminó con código 0'
else
    app_status=$?
    failed "caso 8: la app terminó con código $app_status"
fi
CASE8_RETURN="$(Q "SELECT IFNULL(MAX(ID_DEVOLUCION_COMPRA), 0) FROM DEVOLUCION_COMPRA WHERE ID_DETALLE_COMPRA=$CASE8_LINE;")"
CASE8_RETURN_STATE="$(Q "SELECT IFNULL((SELECT ESTADO FROM DEVOLUCION_COMPRA WHERE ID_DEVOLUCION_COMPRA=$CASE8_RETURN), 'NINGUNA');")"
STOCK_Y1="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$CASE8_PROD;")"
if grep -qF "EXITO: DEVOLUCION #$CASE8_RETURN PROCESADA." "$OUT"; then
    ok "caso 8: el menú mostró EXITO: DEVOLUCION #$CASE8_RETURN PROCESADA."
else
    failed "caso 8: el menú no confirmó el proceso: $(grep -E '>>>|No se pudo|ERROR|Devolucion #' "$OUT" | tail -n 3)"
fi
if grep -qF 'No se pudo registrar la devolucion.' "$OUT"; then
    failed 'caso 8: el menú mostró "No se pudo registrar la devolucion."'
else
    ok 'caso 8: el menú no mostró "No se pudo registrar la devolucion."'
fi
if [ "$CASE8_RETURN_STATE" = PROCESADA ] && [ "$STOCK_Y1" = "$((STOCK_Y0 - 1))" ]; then
    ok "caso 8: devolución #$CASE8_RETURN PROCESADA y stock de Y $STOCK_Y0→$STOCK_Y1 (-1)"
else
    failed "caso 8: devolución #$CASE8_RETURN estado=$CASE8_RETURN_STATE stock de Y $STOCK_Y0→$STOCK_Y1 (esperado PROCESADA y $((STOCK_Y0 - 1)))"
fi

# Case 9: order of the AFTER UPDATE triggers of DEVOLUCIONES. Approving a sales
# return must run TR_REINTEGRAR_STOCK_DEVOLUCION -> TR_MARCAR_VENTA_DEVUELTA ->
# TR_HISTORIAL_DEVOLUCION, so the history row written by the last one records
# the stock AFTER the return (STOCK_NUEVO = real INVENTARIO stock).
# BALBU_TECH_TEST runs the history trigger first (26- was re-run after 32-), so
# it recorded the stock BEFORE the return: install the repo definition from
# 32-, which declares FOLLOWS TR_MARCAR_VENTA_DEVUELTA.
python3 - <<'PY' >"$TMP/case9.sql"
import re
source = open('modulos/32-HISTORIAL_MOVIMIENTOS_PRODUCTO.sql').read()
match = re.search(r'^CREATE TRIGGER TR_HISTORIAL_DEVOLUCION\b[\s\S]*?END\s*//', source, re.M)
assert match, 'TR_HISTORIAL_DEVOLUCION definition not found'
ddl = match.group()
assert 'AFTER UPDATE ON DEVOLUCIONES' in ddl, 'TR_HISTORIAL_DEVOLUCION is not AFTER UPDATE ON DEVOLUCIONES'
assert 'FOLLOWS TR_MARCAR_VENTA_DEVUELTA' in ddl, 'TR_HISTORIAL_DEVOLUCION does not follow TR_MARCAR_VENTA_DEVUELTA'
print('DROP TRIGGER TR_HISTORIAL_DEVOLUCION;\nDELIMITER //\n' + ddl + '\nDELIMITER ;')
PY
R --database="$DB" <"$TMP/case9.sql"
case9_after_order() {
    Q "SELECT GROUP_CONCAT(TRIGGER_NAME ORDER BY ACTION_ORDER) FROM information_schema.TRIGGERS
        WHERE TRIGGER_SCHEMA='$DB' AND EVENT_OBJECT_TABLE='DEVOLUCIONES' AND EVENT_MANIPULATION='UPDATE'
        AND ACTION_TIMING='AFTER' AND TRIGGER_NAME IN
        ('TR_REINTEGRAR_STOCK_DEVOLUCION','TR_MARCAR_VENTA_DEVUELTA','TR_HISTORIAL_DEVOLUCION');"
}
CASE9_ORDER="$(case9_after_order)"
if [ "$CASE9_ORDER" = 'TR_REINTEGRAR_STOCK_DEVOLUCION,TR_MARCAR_VENTA_DEVUELTA,TR_HISTORIAL_DEVOLUCION' ]; then
    ok "caso 9: orden AFTER UPDATE de DEVOLUCIONES: $CASE9_ORDER"
else
    failed "caso 9: orden AFTER UPDATE de DEVOLUCIONES: $CASE9_ORDER (esperado reintegro -> marcar venta -> historial)"
fi
case7_product historial H
case7_sale pagada
STOCK_H0="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$CASE7_PROD;")"
CASE9_DETAIL_PAGE=""
[ "$(Q 'CALL SP_CONTAR_DETALLES_VENDIDOS();')" -le 10 ] || CASE9_DETAIL_PAGE='\n'
OUT="$TMP/case9-devventa-historial.log"
spawn_app "$OUT" "\n13\n5\n$CASE9_DETAIL_PAGE$CASE7_SALE_LINE\n$CASE7_EMP\n1\nZZ devolucion caso 9\n\n\na\n\n"
wait_for "$OUT" 'Presione Enter para volver...' || true
if stop_app; then
    ok 'caso 9: la app de la devolución de venta terminó con código 0'
else
    app_status=$?
    failed "caso 9: la app terminó con código $app_status"
fi
if grep -qF 'MARCADA COMO APROBADA' "$OUT"; then
    ok 'caso 9: la devolución de venta quedó APROBADA desde el menú'
else
    failed "caso 9: el menú no aprobó la devolución: $(grep -E '>>>|No se pudo|ERROR' "$OUT" | tail -n 2)"
fi
STOCK_H1="$(Q "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$CASE7_PROD;")"
CASE9_HIST="$(Q "SELECT CONCAT(COUNT(*), ' ', IFNULL(MAX(STOCK_ANTERIOR), '-'), ' ', IFNULL(MAX(STOCK_NUEVO), '-'))
    FROM HISTORIAL_MOVIMIENTOS_PRODUCTO WHERE ID_PRODUCTO=$CASE7_PROD AND TIPO_MOVIMIENTO='DEVOLUCION';")"
if [ "$STOCK_H1" = "$((STOCK_H0 + 1))" ] && [ "$CASE9_HIST" = "1 $STOCK_H0 $STOCK_H1" ]; then
    ok "caso 9: el historial anotó stock $STOCK_H0→$STOCK_H1, igual al inventario real"
else
    failed "caso 9: historial (filas anterior nuevo)=$CASE9_HIST, inventario $STOCK_H0→$STOCK_H1 (esperado '1 $STOCK_H0 $((STOCK_H0 + 1))')"
fi

if [ "$fail" -ne 0 ]; then
    [ "$APP_EXIT_STATUS" -eq 0 ] || exit "$APP_EXIT_STATUS"
    exit 1
fi
best_effort_stdout 'OK: cierre de compra atómico, reintentos por suplidor, permisos, concurrencia, orden de bloqueos al editar compras, cancelar ventas y devolver, devolución de compra por menú, orden del historial de devoluciones, y camino feliz.'
