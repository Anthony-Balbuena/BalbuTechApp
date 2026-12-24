#!/usr/bin/env bash
# F4c: solo en el laboratorio autorizado; requiere binario ya compilado.
set -u
APP="${APP:-./output/app}" LIMITE="${LIMITE:-180}"
DB_HOST="${DB_HOST:-db}" DB_PORT="${DB_PORT:-3306}" DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}" DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
BALBU_USER="${BALBU_USER:?Falta BALBU_USER}" BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS}"
export DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD BALBU_USER BALBU_PASS BALBU_ALLOW_DEV_LOGIN=1
case "$DB_NAME" in BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;; *) echo 'Base no autorizada' >&2; exit 2;; esac
cd "$(dirname "$0")/.." || exit 1
. db/lib-triggers-prueba.sh || exit 1
TRIGGERS_LIMPIEZA_FALLO=0
[ -x "$APP" ] || { echo "FALTA el binario $APP" >&2; exit 1; }
case "$APP" in /*) APP_ABS="$APP";; *) APP_ABS="$(pwd)/${APP#./}";; esac
M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@"; }
N() { M -N -B -e "$1"; }
. db/lib-turno-prueba.sh
base="$(N "SELECT (SELECT COALESCE(MAX(ID_VENTA),0) FROM VENTAS),(SELECT COUNT(*) FROM VENTAS),(SELECT COALESCE(MAX(ID_PRODUCTO),0) FROM PRODUCTOS),(SELECT COUNT(*) FROM PRODUCTOS),(SELECT COUNT(*) FROM DETALLES_VENTA),(SELECT COUNT(*) FROM PAGOS),(SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO),(SELECT COUNT(*) FROM HISTORIAL_MOVIMIENTOS_PRODUCTO);")" || exit 1
IFS=$'\t' read -r bv cv bp cp cd cpa cm ch <<<"$base"
for n in "$bv" "$cv" "$bp" "$cp" "$cd" "$cpa" "$cm" "$ch"; do [[ "$n" =~ ^[0-9]+$ ]] || exit 1; done
[ "$(N "SELECT COUNT(*) FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ FORMF4C%';")" = 0 ] || { echo 'Marcador ocupado' >&2; exit 2; }
ids="$(N "SELECT (SELECT MIN(ID_CLIENTE) FROM CLIENTES),(SELECT MIN(ID_PROVEEDOR) FROM PROVEEDORES),(SELECT MIN(ID_MARCA) FROM MARCAS),(SELECT MIN(ID_CATEGORIA) FROM CATEGORIAS);")" || exit 1
IFS=$'\t' read -r cli prov marca cat <<<"$ids"
for n in "$cli" "$prov" "$marca" "$cat"; do [[ "$n" =~ ^[1-9][0-9]*$ ]] || exit 1; done
TMP="$(mktemp -d "${TMPDIR:-/tmp}/formularios-f4c.XXXXXX")" || exit 1
export XDG_STATE_HOME="$TMP/state"
APP_PID='' fail=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fail=$((fail+1)); }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3 (obtenido '$1', esperado '$2')"; fi; }
detener() { exec 3>&- || true; if [ -n "$APP_PID" ]; then kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; APP_PID=''; fi; }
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
    M --force <<SQL || limpieza_rc=1
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_VENTA;
SET @ps=(SELECT GROUP_CONCAT(ID_PRODUCTO) FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND NOMBRE LIKE 'ZZ FORMF4C%');
SET @vs=(SELECT GROUP_CONCAT(DISTINCT ID_VENTA) FROM DETALLES_VENTA WHERE ID_VENTA>$bv AND FIND_IN_SET(ID_PRODUCTO,@ps));
DELETE FROM PAGOS WHERE FIND_IN_SET(ID_VENTA,@vs);
DELETE FROM BONOS_EMPLEADOS WHERE DESCRIPCION LIKE 'Comisión por venta #%' AND FIND_IN_SET(SUBSTRING_INDEX(DESCRIPCION,'#',-1),@vs);
DELETE FROM HISTORIAL_ESTADOS_VENTA WHERE FIND_IN_SET(ID_VENTA,@vs);
DELETE FROM VENTAS WHERE FIND_IN_SET(ID_VENTA,@vs);
DELETE FROM HISTORIAL_MOVIMIENTOS_PRODUCTO WHERE FIND_IN_SET(ID_PRODUCTO,@ps);
DELETE FROM MOVIMIENTOS_INVENTARIO WHERE FIND_IN_SET(ID_PRODUCTO,@ps);
DELETE FROM HISTORIAL_ESTADOS_PRODUCTO WHERE FIND_IN_SET(ID_PRODUCTO,@ps);
DELETE FROM INVENTARIO WHERE FIND_IN_SET(ID_PRODUCTO,@ps);
DELETE FROM PRODUCTO_PROVEEDOR WHERE FIND_IN_SET(ID_PRODUCTO,@ps);
DELETE FROM PRODUCTOS WHERE FIND_IN_SET(ID_PRODUCTO,@ps);
SQL
    triggers_restaurar || { echo 'FALLO: restauracion de triggers' >&2; TRIGGERS_LIMPIEZA_FALLO=1; limpieza_rc=1; }
    [ "$limpieza_rc" = 0 ] || { TRIGGERS_LIMPIEZA_FALLO=1; return 1; }
}
limpiar() {
    local rc=$? actual
    trap - EXIT; detener
    limpiar_db >/dev/null || fallo 'limpieza DB'
    if [ "$TRIGGERS_PRUEBA_LISTO" = 1 ]; then triggers_restaurar || { fallo 'restauracion de triggers al salir'; TRIGGERS_LIMPIEZA_FALLO=1; }; fi
    triggers_limpiar_tmp || fallo 'limpieza temporal de triggers'
    [ "$TRIGGERS_LIMPIEZA_FALLO" = 0 ] || fallo 'limpieza de triggers incompleta'
    turno_prueba_limpiar || fallo 'limpieza turno'
    actual="$(N "SELECT (SELECT COUNT(*) FROM VENTAS),(SELECT COUNT(*) FROM PRODUCTOS),(SELECT COUNT(*) FROM DETALLES_VENTA),(SELECT COUNT(*) FROM PAGOS),(SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO),(SELECT COUNT(*) FROM HISTORIAL_MOVIMIENTOS_PRODUCTO),(SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA=DATABASE() AND TRIGGER_NAME='TR_BLOQUEAR_BORRADO_VENTA');")" || actual=ERROR
    igual "$actual" "$(printf '%s\t%s\t%s\t%s\t%s\t%s\t1' "$cv" "$cp" "$cd" "$cpa" "$cm" "$ch")" 'conteos y trigger restaurados'
    rm -rf "$TMP"
    [ "$rc" -eq 0 ] || fallo 'ejecucion interrumpida'
    [ "$fail" -eq 0 ] && { echo 'Resultado: todo OK'; exit 0; }
    echo "Resultado: $fail fallo(s)"; exit 1
}
trap limpiar EXIT
trap '' PIPE
turno_prueba_asegurar || exit 1
escribir() { printf '%s\n' "$1" >&3 2>/dev/null; }
pos() { stat -c %s "$TMP/out"; }
esperar_desde() { local i; for ((i=0;i<150;i++)); do tail -c +$(($1+1)) "$TMP/out" | grep -Fq -- "$2" && return 0; sleep 0.2; done; return 1; }
pedir() { esperar_desde "$cursor" "$1" || { fallo "no aparecio $1"; return 1; }; cursor="$(pos)"; escribir "$2"; }
ver() { esperar_desde "$1" "$2" && ok "$3" || { fallo "$3"; return 1; }; }
opcion() { sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk -v etiqueta="$1" 'match($0,/^[0-9]+[.] /) {s=substr($0,RLENGTH+1); sub(/ *$/, "", s); if(s==etiqueta) n=substr($0,1,RLENGTH-2)} END {print n}'; }
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || return 1; cursor="$(pos)"; escribir "$n"; }
fixture() {
    base_caso="$(N 'SELECT COUNT(*) FROM VENTAS;')" || return 1
    M -e "INSERT INTO PRODUCTOS (NOMBRE,DESCRIPCION,PRECIO,CODIGO,ID_MARCA,ID_CATEGORIA,ID_PROVEEDOR,EXENTO_ITBIS) VALUES ('ZZ FORMF4C P $caso','fixture formularios',100,'ZZ-F4C-$caso',$marca,$cat,$prov,1),('ZZ FORMF4C S $caso','fixture formularios',100,'ZZ-F4CS-$caso',$marca,$cat,$prov,1); INSERT INTO INVENTARIO (ID_PRODUCTO,STOCK_ACTUAL,STOCK_MINIMO,UBICACION) SELECT ID_PRODUCTO,1,1,'ZZ' FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND NOMBRE IN ('ZZ FORMF4C P $caso','ZZ FORMF4C S $caso');" || return 1
    prod="$(N "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND NOMBRE='ZZ FORMF4C P $caso';")" || return 1
    segundo="$(N "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND NOMBRE='ZZ FORMF4C S $caso';")" || return 1
}
iniciar() {
    detener; : >"$TMP/out"; [ -p "$TMP/in" ] || mkfifo "$TMP/in" || return 1
    ( timeout "$LIMITE" "$APP_ABS" <"$TMP/in" >"$TMP/out" 2>&1 ) & APP_PID=$!
    exec 3>"$TMP/in"; esperar_desde 0 'Presione Enter para continuar' || return 1
    cursor="$(pos)"; escribir ''; esperar_desde "$cursor" 'Ventas' && ir 'Ventas' && esperar_desde "$cursor" 'Venta rapida (carrito)' && ir 'Venta rapida (carrito)'
}
agregar() { pedir 'Producto: ' "$1" && pedir 'Cantidad (1): ' "$2" && pedir 'Descuento % (Enter = 0): ' ''; }
armar() { fixture && iniciar && agregar "$prod" 1; }
preparar_cierre() { pedir 'Producto: ' '' && pedir 'Quitar algo?' ''; }
cerrar() { pedir 'Cerrar venta?' s && pedir 'ID cliente: ' "$cli"; }
ventas() { N "SELECT COUNT(DISTINCT ID_VENTA) FROM DETALLES_VENTA WHERE ID_VENTA>$bv AND ID_PRODUCTO IN ($prod,$segundo);"; }
detalles() { N "SELECT COUNT(*) FROM DETALLES_VENTA WHERE ID_VENTA>$bv AND ID_PRODUCTO IN ($prod,$segundo);"; }
rechazo() {
    M -e "UPDATE INVENTARIO SET STOCK_ACTUAL=0 WHERE ID_PRODUCTO=$prod;" || return 1
    cerrar || return 1
    ver "$cursor" "Linea con problema: ZZ FORMF4C P $caso x1 (descuento 0%): ERROR: STOCK INSUFICIENTE." "$caso: linea" || return 1
    igual "$(ventas)" 0 "$caso: rollback sin venta"
    igual "$(N 'SELECT COUNT(*) FROM VENTAS;')" "$base_caso" "$caso: sin cabecera"
    igual "$(detalles)" 0 "$caso: rollback sin detalles"
}
# a: quitar la linea rechazada y cerrar la otra.
caso_a() {
    armar && agregar "$segundo" 1 && preparar_cierre && rechazo && pedir 'Corregir cantidad (c)' q && pedir 'Quitar algo?' '' && cerrar && pedir 'Pagar ahora?' n || return 1
    ver "$cursor" 'Queda EN_PROCESO para cobrar despues.' 'a: cierre' || return 1
    igual "$(ventas)" 1 'a: una venta'; igual "$(detalles)" 1 'a: un detalle'
    igual "$(N "SELECT COUNT(*) FROM DETALLES_VENTA WHERE ID_VENTA>$bv AND ID_PRODUCTO=$segundo AND CANTIDAD=1;")" 1 'a: producto restante'
}
# b: restaurar stock y corregir cantidad antes del reintento.
caso_b() {
    armar && preparar_cierre && rechazo || return 1
    M -e "UPDATE INVENTARIO SET STOCK_ACTUAL=1 WHERE ID_PRODUCTO=$prod;" || return 1
    pedir 'Corregir cantidad (c)' c && pedir 'Cantidad (1): ' 1 && pedir 'Quitar algo?' '' && cerrar && pedir 'Pagar ahora?' n || return 1
    ver "$cursor" 'Queda EN_PROCESO para cobrar despues.' 'b: cierre' || return 1
    igual "$(ventas)" 1 'b: una venta'; igual "$(detalles)" 1 'b: un detalle'
    igual "$(N "SELECT COUNT(*) FROM DETALLES_VENTA WHERE ID_VENTA>$bv AND ID_PRODUCTO=$prod AND CANTIDAD=1;")" 1 'b: cantidad corregida'
}
# c: Enter vuelve al cierre anterior y n cancela.
caso_c() {
    armar && preparar_cierre && rechazo && pedir 'Corregir cantidad (c)' '' && pedir 'Quitar algo?' '' && pedir 'Cerrar venta?' n || return 1
    ver "$cursor" 'Venta no guardada.' 'c: cancelada' || return 1
    igual "$(ventas)" 0 'c: sin venta'; igual "$(N 'SELECT COUNT(*) FROM VENTAS;')" "$base_caso" 'c: sin cabecera'; igual "$(detalles)" 0 'c: sin detalle'
}
# d: cierre normal conserva mensajes y resultado.
caso_d() {
    armar && preparar_cierre && cerrar && pedir 'Pagar ahora?' n || return 1
    ver 0 'iniciada.' 'd: venta iniciada' && ver "$cursor" 'Queda EN_PROCESO para cobrar despues.' 'd: cierre' || return 1
    igual "$(ventas)" 1 'd: una venta'; igual "$(detalles)" 1 'd: un detalle'
}
for caso in a b c d; do
    [ -z "${F4C_CASE:-}" ] || [ "$F4C_CASE" = "$caso" ] || continue
    "caso_$caso" || fallo "$caso: flujo incompleto"
    detener
done
exit 0
