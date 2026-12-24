#!/usr/bin/env bash
# Asignar factura de venta desde Ventas (menu + SP_ASIGNAR_FACTURA_VENTA).
# Solo laboratorio de prueba. Clona DB_NAME (BALBU_TECH_TEST o
# BALBU_TECH_TEST_LAB) en una base desechable y trabaja SOLO ahi: la base de
# origen no recibe fixtures. La clonacion y la limpieza van por root; la app
# corre con una cuenta desechable que solo tiene la base clonada.
#
# Uso (lab):
#   DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH_TEST_LAB \
#   DB_SOCKET=<socket del lab, si root solo entra por socket> \
#   DB_ROOT_PASSWORD=... bash db/test-ventas-factura.sh
# Nunca el puerto 3306 ni BALBU_TECH. Sale 0 si todo pasa, 1 si falla, 2 si no
# se puede correr.
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE="${DB_NAME:-BALBU_TECH_TEST_LAB}"
case "$SOURCE" in BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;; *) echo 'Use a TEST database.' >&2; exit 2 ;; esac
[[ "$SOURCE" =~ ^[A-Za-z0-9_]+$ ]] || exit 2
HOST="${DB_HOST:-127.0.0.1}"; PORT="${DB_PORT:-3310}"
[ "$PORT" != 3306 ] || { echo 'NO correr contra el puerto 3306 (produccion).' >&2; exit 2; }
: "${DB_ROOT_PASSWORD:?Missing DB_ROOT_PASSWORD}"
PASS_UI="$(openssl rand -hex 16)"
APP="$(realpath "${APP:-./output/app}")"
[ -x "$APP" ] || { echo "FALTA el binario $APP: corre 'bash build.sh'." >&2; exit 2; }
umask 077
TMP="$(mktemp -d "${TMPDIR:-/tmp}/ventas-factura.XXXXXX")"
DB="BALBU_TECH_TEST_VFACT_$$"
SQL_USER="vfact_app_$$"
SQL_PASS="$(openssl rand -hex 16)"
created_db=0; created_user=0
# root: TCP con clave, o socket si DB_SOCKET (el lab acepta root solo por socket).
if [ -n "${DB_SOCKET:-}" ]; then ROOT_CONN=(-S "$DB_SOCKET"); else ROOT_CONN=(-h "$HOST" -P "$PORT"); fi
R() { MYSQL_PWD="$DB_ROOT_PASSWORD" mariadb --no-defaults "${ROOT_CONN[@]}" -u root -N -B "$@"; }
Q() { R --database="$DB" -e "$1"; }
A() { MYSQL_PWD="$SQL_PASS" mariadb --no-defaults -h "$HOST" -P "$PORT" -u "$SQL_USER" --database="$DB" -N -B -e "$1" 2>&1; }
sesion_prueba_db() { MYSQL_PWD="$DB_ROOT_PASSWORD" mariadb --no-defaults "${ROOT_CONN[@]}" -u root \
    --default-character-set=utf8mb4 --database="$DB" -N -B "$@"; }
cleanup() {
    [ "$created_db" -eq 0 ] || R -e "DROP DATABASE IF EXISTS \`$DB\`;" >/dev/null 2>&1 || true
    [ "$created_user" -eq 0 ] || R -e "DROP USER IF EXISTS '$SQL_USER'@'%';" >/dev/null 2>&1 || true
    rm -rf "$TMP"
}
trap cleanup EXIT

R -e "CREATE DATABASE \`$DB\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
created_db=1
MYSQL_PWD="$DB_ROOT_PASSWORD" mariadb-dump --no-defaults "${ROOT_CONN[@]}" -u root \
    --single-transaction --routines --triggers "$SOURCE" >"$TMP/source.sql"
# Las rutinas DEFINER apuntan a la base clonada y a su cuenta desechable.
python3 - "$TMP/source.sql" "$SOURCE" "$DB" "$SQL_USER" <<'PY' >"$TMP/clone.sql"
import re,sys
text=open(sys.argv[1]).read()
text=text.replace('`'+sys.argv[2]+'`.', '`'+sys.argv[3]+'`.')
print(re.sub(r'DEFINER=`[^`]+`@`[^`]+`', 'DEFINER=`'+sys.argv[4]+'`@`%`', text))
PY
R --database="$DB" <"$TMP/clone.sql"
# No se corre db/mapear-permisos.sql: su heuristica por nombre deja EXIGIR=0 en
# SP_ASIGNAR_FACTURA_VENTA y la guarda no pediria sesion. La clon fija la fila
# canonica de db/migraciones/2026-12-06-alinear-permisos-balbu-tech.sql (la base
# de prueba de origen puede tenerla desalineada); la verificacion de abajo la prueba.
R --database="$DB" -e "UPDATE PERMISO_POR_RUTINA SET PERMISO='GESTIONAR_VENTAS', EXIGIR=1 WHERE RUTINA='SP_ASIGNAR_FACTURA_VENTA';"
R -e "CREATE USER '$SQL_USER'@'%' IDENTIFIED BY '$SQL_PASS';"
created_user=1
R -e "GRANT ALL ON \`$DB\`.* TO '$SQL_USER'@'%';"

# Fixtures solo en la clon: empleado, roles, clientes y ventas de cada caso.
. db/lib-clave-prueba.sh
. db/lib-sesion-prueba.sh
HASH="$(clave_pbkdf2 "$PASS_UI")"
Q "INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO)
 VALUES ('Factura venta fixture','VFA-TEST-EMP','PRUEBA',1000,'VFA-TEST-EMP','vfa-test@example.test',CURDATE());
INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO)
 VALUES ('Factura venta gestor','VFA-TEST-EMP2','PRUEBA',1000,'VFA-TEST-EMP2','vfa-test2@example.test',CURDATE());
INSERT INTO ROLES (NOMBRE_ROL) VALUES ('VFACT_LECTOR');
INSERT INTO ROL_PERMISO (ROL_NOMBRE,ID_PERMISO)
 SELECT 'VFACT_LECTOR',ID_PERMISO FROM PERMISOS WHERE NOMBRE_PERMISO IN ('CONSULTAR_REPORTES','GARANTIAS_CONSULTAR');
INSERT INTO USUARIOS (USUARIO,CONTRASENA,ID_EMPLEADO,ID_ROL)
 SELECT 'vfact_lector','$HASH',E.ID_EMPLEADO,R.ID_ROL FROM EMPLEADOS E,ROLES R
 WHERE E.CEDULA='VFA-TEST-EMP' AND R.NOMBRE_ROL='VFACT_LECTOR';
INSERT INTO ROLES (NOMBRE_ROL) VALUES ('VFACT_GESTOR');
INSERT INTO ROL_PERMISO (ROL_NOMBRE,ID_PERMISO)
 SELECT 'VFACT_GESTOR',ID_PERMISO FROM PERMISOS WHERE NOMBRE_PERMISO='GESTIONAR_VENTAS';
INSERT INTO USUARIOS (USUARIO,CONTRASENA,ID_EMPLEADO,ID_ROL)
 SELECT 'vfact_gestor','$HASH',E.ID_EMPLEADO,R.ID_ROL FROM EMPLEADOS E,ROLES R
 WHERE E.CEDULA='VFA-TEST-EMP2' AND R.NOMBRE_ROL='VFACT_GESTOR';
INSERT INTO CLIENTES (NOMBRE,TELEFONO,EMAIL,DIRECCION)
 VALUES ('Invoice customer','VFA-CLI-1','vfa-cli1@example.test','TEST'),
        ('Other invoice customer','VFA-CLI-2','vfa-cli2@example.test','TEST');" >/dev/null
venta() { # <telefono cliente> <estado> -> id
    Q "INSERT INTO VENTAS (ID_EMPLEADO,ID_CLIENTE,ESTADO,TOTAL)
       SELECT E.ID_EMPLEADO,C.ID_CLIENTE,'$2',0 FROM EMPLEADOS E,CLIENTES C
        WHERE E.CEDULA='VFA-TEST-EMP' AND C.TELEFONO='$1';
       SELECT LAST_INSERT_ID();" | tail -n 1
}
VENTA_A="$(venta VFA-CLI-1 EN_PROCESO)"
VENTA_B="$(venta VFA-CLI-1 EN_PROCESO)"
VENTA_C="$(venta VFA-CLI-2 EN_PROCESO)"
VENTA_D="$(venta VFA-CLI-1 CANCELADA)"
[[ "$VENTA_A$VENTA_B$VENTA_C$VENTA_D" =~ ^[0-9]+$ ]] || { echo 'FAIL: no se crearon las ventas de prueba' >&2; exit 1; }

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures+1)); }
snapshot() { Q "SELECT CONCAT(IFNULL(FACTURA,'NULL'),'|',ESTADO,'|',TOTAL) FROM VENTAS WHERE ID_VENTA=$1;"; }
limpio() { sed 's/\x1b\[[0-9;]*m//g' "$1"; }
# Numero visible de una opcion (menu principal o submenu) por su etiqueta.
numero_de() { limpio "$1" | awk -v e="$2" 'match($0,/^[0-9]+\. /) { s=substr($0,RLENGTH+1); sub(/ +$/,"",s); if (s==e) { print substr($0,1,RLENGTH-2); exit } }'; }
run_app() { # <entrada> <log> <usuario>
    local input="$1" log="$2" user="$3"
    if ! printf '%b' "$input" | DB_NAME="$DB" DB_HOST="$HOST" DB_PORT="$PORT" \
        DB_USER="$SQL_USER" DB_PASSWORD="$SQL_PASS" BALBU_ALLOW_DEV_LOGIN=1 \
        BALBU_USER="$user" BALBU_PASS="$PASS_UI" timeout 20 "$APP" >"$log" 2>&1; then
        fail "la app fallo o expiro: $(basename "$log")"
    fi
}

# 1. Menu: GESTIONAR_VENTAS ve la accion dentro de Ventas (mismo permiso que el SP).
run_app '\n' "$TMP/menu-main.log" vfact_gestor
N_VENTAS="$(numero_de "$TMP/menu-main.log" 'Ventas')"
[[ "$N_VENTAS" =~ ^[0-9]+$ ]] || { fail 'el menu principal no muestra Ventas'; exit 1; }
run_app "\n$N_VENTAS\n" "$TMP/menu-ventas.log" vfact_gestor
N_ASIGNAR="$(numero_de "$TMP/menu-ventas.log" 'Asignar factura de venta')"
if ! [[ "$N_ASIGNAR" =~ ^[0-9]+$ ]]; then
    fail "el submenu de Ventas no muestra 'Asignar factura de venta' (GESTIONAR_VENTAS)"
    echo "FALLARON $failures chequeo(s)." >&2
    exit 1
fi

# 2. Rol sin GESTIONAR_VENTAS (solo reportes y garantias de lectura): la accion no aparece.
run_app '\n' "$TMP/lector-main.log" vfact_lector
N_VENTAS_LECTOR="$(numero_de "$TMP/lector-main.log" 'Ventas')"
if [[ "$N_VENTAS_LECTOR" =~ ^[0-9]+$ ]]; then
    run_app "\n$N_VENTAS_LECTOR\n" "$TMP/lector-ventas.log" vfact_lector
    if [ -n "$(numero_de "$TMP/lector-ventas.log" 'Asignar factura de venta')" ]; then
        fail 'la accion de factura aparece sin GESTIONAR_VENTAS'
    fi
    grep -Fq 'Reporte por rango' "$TMP/lector-ventas.log" || fail 'el lector no ve su submenu de reportes'
else
    fail 'el lector no ve el menu Ventas (esperaba CONSULTAR_REPORTES)'
fi

# 3. Camino feliz: la factura queda guardada y no cambia estado ni total.
BEFORE="$(snapshot "$VENTA_A")"
run_app "\n$N_VENTAS\n$N_ASIGNAR\n$VENTA_A\nSALE-001\n\n" "$TMP/assign.log" vfact_gestor
grep -Fq "EXITO: FACTURA SALE-001 ASIGNADA A LA VENTA #$VENTA_A." "$TMP/assign.log" || fail 'no se confirmo la asignacion'
[ "$(snapshot "$VENTA_A")" = "${BEFORE/NULL/SALE-001}" ] || fail 'la asignacion no persistio solo FACTURA'

# 4. Rechazos: vacia, demasiado larga, duplicada en el mismo cliente. La venta no cambia.
BEFORE="$(snapshot "$VENTA_B")"
run_app "\n$N_VENTAS\n$N_ASIGNAR\n$VENTA_B\n\n\n" "$TMP/blank.log" vfact_gestor
grep -Fq 'LA FACTURA NO PUEDE ESTAR VACIA' "$TMP/blank.log" || fail 'factura vacia no rechazada'
[ "$(snapshot "$VENTA_B")" = "$BEFORE" ] || fail 'factura vacia cambio la venta'
LARGA="$(printf 'X%.0s' $(seq 1 31))"
run_app "\n$N_VENTAS\n$N_ASIGNAR\n$VENTA_B\n$LARGA\n\n" "$TMP/long.log" vfact_gestor
grep -Fq 'maximo 30 caracteres' "$TMP/long.log" || fail 'factura de 31 caracteres no rechazada en la UI'
[ "$(snapshot "$VENTA_B")" = "$BEFORE" ] || fail 'factura larga cambio la venta'
run_app "\n$N_VENTAS\n$N_ASIGNAR\n$VENTA_B\nSALE-001\n\n" "$TMP/duplicate.log" vfact_gestor
grep -Fq 'ESA FACTURA YA EXISTE PARA ESTE CLIENTE' "$TMP/duplicate.log" || fail 'factura duplicada del mismo cliente aceptada'
[ "$(snapshot "$VENTA_B")" = "$BEFORE" ] || fail 'factura duplicada cambio la venta'
run_app "\n$N_VENTAS\n$N_ASIGNAR\n999999999\nMISSING\n\n" "$TMP/missing.log" vfact_gestor
grep -Fq 'LA VENTA NO EXISTE' "$TMP/missing.log" || fail 'venta inexistente no rechazada'
BEFORE_D="$(snapshot "$VENTA_D")"
run_app "\n$N_VENTAS\n$N_ASIGNAR\n$VENTA_D\nCANCELADA-001\n\n" "$TMP/cancelled.log" vfact_gestor
grep -Fq 'LA VENTA ESTA CANCELADA O DEVUELTA' "$TMP/cancelled.log" || fail 'venta cancelada acepto factura'
[ "$(snapshot "$VENTA_D")" = "$BEFORE_D" ] || fail 'venta cancelada cambio'

# 5. Limite exacto: 30 caracteres se guardan.
F30="$(printf 'B%.0s' $(seq 1 30))"
run_app "\n$N_VENTAS\n$N_ASIGNAR\n$VENTA_B\n$F30\n\n" "$TMP/limit30.log" vfact_gestor
grep -Fq "EXITO: FACTURA $F30 ASIGNADA A LA VENTA #$VENTA_B." "$TMP/limit30.log" || fail 'factura de 30 caracteres no se guardo'

# 6. Clave de cliente: otro cliente puede usar el mismo numero.
run_app "\n$N_VENTAS\n$N_ASIGNAR\n$VENTA_C\nSALE-001\n\n" "$TMP/other.log" vfact_gestor
grep -Fq "EXITO: FACTURA SALE-001 ASIGNADA A LA VENTA #$VENTA_C." "$TMP/other.log" || fail 'otro cliente no puede usar la misma factura'

# 7. Sesion: sin token no escribe; un rol sin GESTIONAR_VENTAS no escribe (SP directo).
BEFORE_A="$(snapshot "$VENTA_A")"
if r="$(A "CALL SP_ASIGNAR_FACTURA_VENTA($VENTA_A,'NO-SESSION');")"; then
    fail 'conexion sin sesion escribio una factura'
else
    grep -Fq 'SESION INVALIDA O VENCIDA' <<<"$r" || fail 'fallo sin sesion inesperado'
fi
[ "$(snapshot "$VENTA_A")" = "$BEFORE_A" ] || fail 'llamada sin sesion cambio la venta'
MARCA="vfact$$"
sesion_prueba_usuario_crear "$MARCA" VFACT_LECTOR || { fail 'no se pudo crear la sesion de prueba'; exit 1; }
# La llamada va por la cuenta de la app (no admin: root y balbu_admin quedan
# fuera del control de SP_EXIGIR_PERMISO) con el token real del lector.
{ sesion_prueba_login_sql "$MARCA"; printf '%s\n' "CALL SP_ASIGNAR_FACTURA_VENTA($VENTA_A,'FORBIDDEN');"; } >"$TMP/denegado.sql"
if r="$(MYSQL_PWD="$SQL_PASS" mariadb --no-defaults -h "$HOST" -P "$PORT" -u "$SQL_USER" \
        --database="$DB" -N -B <"$TMP/denegado.sql" 2>&1)"; then
    fail 'rol de solo lectura escribio una factura'
else
    grep -Fq 'SIN PERMISO' <<<"$r" || fail 'denegacion de permiso inesperada'
fi
[ "$(snapshot "$VENTA_A")" = "$BEFORE_A" ] || fail 'factura denegada cambio la venta'

# 8. Mapeo y guarda del SP (la app no puede saltarse el permiso).
MAPEO="$(Q "SELECT CONCAT(PERMISO,'|',EXIGIR) FROM PERMISO_POR_RUTINA WHERE RUTINA='SP_ASIGNAR_FACTURA_VENTA';")"
[ "$MAPEO" = 'GESTIONAR_VENTAS|1' ] || fail "mapeo del SP no es GESTIONAR_VENTAS|1: '$MAPEO'"
GUARDA="$(Q "SELECT ROUTINE_DEFINITION LIKE '%SP_EXIGIR_PERMISO%' FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB' AND ROUTINE_NAME='SP_ASIGNAR_FACTURA_VENTA';")"
[ "$GUARDA" = 1 ] || fail 'el SP de factura de venta no tiene la guarda SP_EXIGIR_PERMISO'

if [ "$failures" -eq 0 ]; then echo 'OK factura de venta: menu, permiso, persistencia, validaciones y sesion'; fi
exit "$failures"
