#!/usr/bin/env bash
# S41: pantalla de resumen con fixture comprometido para la conexion de la app.
set -u
APP="${APP:-./output/app}"
LIMITE="${LIMITE:-180}"
DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
BALBU_USER="${BALBU_USER:?Falta BALBU_USER}"
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS}"
export DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD BALBU_USER BALBU_PASS BALBU_ALLOW_DEV_LOGIN=1
case "$DB_NAME" in BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;; *) echo "NO correr: base no es de prueba ($DB_NAME)." >&2; exit 2;; esac
cd "$(dirname "$0")/.." || exit 1
. db/lib-triggers-prueba.sh || exit 1
TRIGGERS_LIMPIEZA_FALLO=0
[ -x "$APP" ] || { echo "FALTA el binario $APP" >&2; exit 1; }
APP_ABS="$(pwd)/${APP#./}"
M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@"; }
N() { M -N -B -e "$1"; }
# Ambas fechas deben estar vacias, y la marca no puede pertenecer a otra corrida.
libre="$(N "SELECT (SELECT COUNT(*) FROM VENTAS WHERE FECHA >= '2001-01-15' AND FECHA < '2001-01-17') + (SELECT COUNT(*) FROM PAGOS WHERE FECHA >= '2001-01-15' AND FECHA < '2001-01-17') + (SELECT COUNT(*) FROM VENTAS WHERE FACTURA='ZZ RESDIA');")" || exit 1
[ "$libre" = 0 ] || { echo 'NO correr: fechas o marca ocupadas.' >&2; exit 2; }
emp="$(printf %s "$BALBU_USER" | od -An -tx1 | tr -d ' \n')"
emp="$(N "SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO=CONVERT(UNHEX('$emp') USING utf8mb4);")" || exit 1
cli="$(N 'SELECT ID_CLIENTE FROM CLIENTES ORDER BY ID_CLIENTE LIMIT 1;')" || exit 1
met="$(N 'SELECT ID_METODO_PAGO FROM METODOS_PAGO WHERE NOMBRE="EFECTIVO" ORDER BY ID_METODO_PAGO LIMIT 1;')" || exit 1
for id in "$emp" "$cli" "$met"; do [[ "$id" =~ ^[1-9][0-9]*$ ]] || { echo 'FALLO: faltan empleado, cliente o metodo EFECTIVO.' >&2; exit 1; }; done
TMP="$(mktemp -d "${TMPDIR:-/tmp}/resumen-dia-app.XXXXXX")" || exit 1
APP_PID=""
fail=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fail=$((fail+1)); }
limpiar_db() {
    local limpieza_rc=0
    [ "$TRIGGERS_LIMPIEZA_FALLO" = 0 ] || return 1
    if [ "$TRIGGERS_PRUEBA_LISTO" != 1 ]; then
        if [ -n "$TRIGGERS_PRUEBA_TMP" ] || ! triggers_guardar TR_BLOQUEAR_BORRADO_VENTA; then
            echo 'FALLO: no se guardaron los triggers; no se borro nada' >&2
            TRIGGERS_LIMPIEZA_FALLO=1
            return 1
        fi
    fi
    # Las ventas no se borran (TR_BLOQUEAR_BORRADO_VENTA): como test-credito-cobro-app,
    # se quita el trigger, se borra solo la venta ZZ RESDIA y se recrea igual.
    M --force <<'SQL' || limpieza_rc=1
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_VENTA;
SET @v = (SELECT ID_VENTA FROM VENTAS WHERE FACTURA = 'ZZ RESDIA');
DELETE FROM PAGOS WHERE ID_VENTA = @v;
DELETE FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @v);
DELETE FROM HISTORIAL_ESTADOS_VENTA WHERE ID_VENTA = @v;
DELETE FROM VENTAS WHERE ID_VENTA = @v;
SQL
    triggers_restaurar || { echo 'FALLO: restauracion de triggers' >&2; TRIGGERS_LIMPIEZA_FALLO=1; limpieza_rc=1; }
    [ "$limpieza_rc" = 0 ] || { TRIGGERS_LIMPIEZA_FALLO=1; return 1; }
    [ "$(N "SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = DATABASE() AND TRIGGER_NAME = 'TR_BLOQUEAR_BORRADO_VENTA';")" = 1 ]
}
limpiar() {
    local rc=$?
    exec 9>&2
    exec 3>&- 2>/dev/null || true
    exec 2>&9 9>&-
    if [ -n "$APP_PID" ]; then kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; fi
    if ! limpiar_db >/dev/null; then echo 'FALLO: limpieza del fixture.' >&2; rc=1; fi
    if [ "$TRIGGERS_PRUEBA_LISTO" = 1 ]; then triggers_restaurar || { echo 'FALLO: restauracion de triggers al salir' >&2; TRIGGERS_LIMPIEZA_FALLO=1; }; fi
    triggers_limpiar_tmp || rc=1
    [ "$TRIGGERS_LIMPIEZA_FALLO" = 0 ] || rc=1
    rm -rf "$TMP"
    exit "$rc"
}
trap limpiar EXIT
trap '' PIPE
# La venta se identifica por marca unica incluso si falla el insert del pago.
M -e "INSERT INTO VENTAS (FECHA,ESTADO,ID_EMPLEADO,ID_CLIENTE,TOTAL,FACTURA) VALUES ('2001-01-15 12:00:00','EN_PROCESO',$emp,$cli,40000,'ZZ RESDIA'); SET @v=LAST_INSERT_ID(); INSERT INTO PAGOS (ID_VENTA,ID_METODO_PAGO,ID_EMPLEADO,MONTO,MONTO_RECIBIDO,CLAVE_IDEMPOTENCIA,FECHA,ESTADO) VALUES (@v,$met,$emp,40000,40000,UUID(),'2001-01-15 12:00:00','ACTIVO'); UPDATE VENTAS SET ESTADO='REALIZADA' WHERE ID_VENTA=@v;" || { fallo 'crear fixture'; exit 1; }
escribir() { printf '%b' "$1" >&3 2>/dev/null; }
pos() { stat -c %s "$TMP/out"; }
esperar() {
    local i tramo
    for ((i=0;i<300;i++)); do
        tramo="$(tail -c +$(($1+1)) "$TMP/out" 2>/dev/null)"
        grep -Fq -- "$2" <<<"$tramo" && return 0
        sleep 0.2
    done
    return 1
}
opcion() { sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk -v etiqueta="$1" 'match($0,/^[0-9]+[.] /) { s=substr($0,RLENGTH+1); sub(/ *$/, "", s); if(s==etiqueta) n=substr($0,1,RLENGTH-2) } END {print n}'; }
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || return 1; escribir "$n\n"; }
contiene() { grep -Fxq -- "$2" <<<"$1" && ok "$2" || fallo "falta linea: $2"; }
mkfifo "$TMP/in" || exit 1
( timeout "$LIMITE" "$APP_ABS" <"$TMP/in" >"$TMP/out" 2>&1 ) &
APP_PID=$!
exec 3>"$TMP/in"
esperar 0 'Presione Enter para continuar' || { fallo 'login'; exit 1; }
escribir '\n'
esperar 0 'Caja (turnos)' && ir 'Ventas' || { fallo 'menu principal'; exit 1; }
esperar 0 'Resumen de ventas del dia' || { fallo 'menu Ventas'; exit 1; }
ver_fecha() {
    local fecha="$1" inicio tramo
    inicio="$(pos)"
    ir 'Resumen de ventas del dia' || return 1
    esperar "$inicio" 'Fecha (AAAA-MM-DD): ' || return 1
    escribir "$fecha\n"
    esperar "$inicio" 'Presione Enter para volver' || return 1
    tramo="$(tail -c +$((inicio+1)) "$TMP/out" | sed 's/\x1b\[[0-9;]*m//g')"
    contiene "$tramo" "Fecha: $fecha"
    if [ "$fecha" = 2001-01-15 ]; then
        contiene "$tramo" 'DINERO QUE ENTRO HOY: RD$40000.00'
        contiene "$tramo" '  Ventas al contado ............ RD$40000.00'
        contiene "$tramo" '  EFECTIVO (1 operaciones): RD$40000.00'
        contiene "$tramo" '  Al contado: 1 por RD$40000.00'
    else
        contiene "$tramo" 'DINERO QUE ENTRO HOY: RD$0.00'
        contiene "$tramo" '  Ventas al contado ............ RD$0.00'
        contiene "$tramo" '  Sin cobros.'
        contiene "$tramo" '  Al contado: 0 por RD$0.00'
    fi
    contiene "$tramo" '  Iniciales de ventas fiadas ... RD$0.00'
    contiene "$tramo" '  Cuotas cobradas .............. RD$0.00'
    contiene "$tramo" '  Fiadas: 0 por RD$0.00 (falta cobrar RD$0.00)'
    if grep -Eq 'Realizado:|ESTADO[[:space:]]*\|' <<<"$tramo"; then fallo 'etiquetas antiguas'; else ok 'sin etiquetas antiguas'; fi
    escribir '\n'
    esperar "$inicio" 'Volver al Menu Principal'
}
ver_fecha 2001-01-15 || fallo 'pantalla con venta'
ver_fecha 2001-01-16 || fallo 'pantalla sin datos'
id_venta="$(N "SELECT ID_VENTA FROM VENTAS WHERE FACTURA='ZZ RESDIA';")" || id_venta=''
[[ "$id_venta" =~ ^[1-9][0-9]*$ ]] || { fallo 'no se encontro la venta del fixture'; exit 1; }
limpiar_db >/dev/null || fallo 'limpieza del fixture'
quedan="$(N "SELECT (SELECT COUNT(*) FROM VENTAS WHERE ID_VENTA=$id_venta) + (SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA=$id_venta) + (SELECT COUNT(*) FROM DETALLES_VENTA WHERE ID_VENTA=$id_venta) + (SELECT COUNT(*) FROM HISTORIAL_ESTADOS_VENTA WHERE ID_VENTA=$id_venta);")" || quedan=ERROR
[ "$quedan" = 0 ] && ok 'fixture eliminado' || fallo "fixture restante: $quedan"
if [ "$fail" = 0 ]; then echo 'Resultado: todo OK'; exit 0; fi
echo "Resultado: $fail fallo(s)"; exit 1
