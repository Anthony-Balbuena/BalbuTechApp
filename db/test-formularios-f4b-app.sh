#!/usr/bin/env bash
# F4b: ejecutar solamente en el laboratorio de prueba autorizado.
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
base="$(N "SELECT (SELECT COALESCE(MAX(ID_VENTA),0) FROM VENTAS),(SELECT COUNT(*) FROM VENTAS),(SELECT COALESCE(MAX(ID_PRODUCTO),0) FROM PRODUCTOS),(SELECT COUNT(*) FROM PRODUCTOS),(SELECT COALESCE(MAX(ID_DEVOLUCION),0) FROM DEVOLUCIONES),(SELECT COUNT(*) FROM DEVOLUCIONES),(SELECT COUNT(*) FROM PAGOS),(SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO),(SELECT COUNT(*) FROM HISTORIAL_MOVIMIENTOS_PRODUCTO);")" || exit 1
IFS=$'\t' read -r bv cv bp cp bd cdv cpa cm ch <<<"$base"
for n in "$bv" "$cv" "$bp" "$cp" "$bd" "$cdv" "$cpa" "$cm" "$ch"; do [[ "$n" =~ ^[0-9]+$ ]] || exit 1; done
libre="$(N "SELECT (SELECT COUNT(*) FROM VENTAS WHERE FACTURA LIKE 'ZZ FORMF4B%')+(SELECT COUNT(*) FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ FORMF4B%');")" || exit 1
[ "$libre" = 0 ] || { echo 'Marcador ocupado' >&2; exit 2; }
emphex="$(printf %s "$BALBU_USER" | od -An -tx1 | tr -d ' \n')"
ids="$(N "SELECT (SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO=CONVERT(UNHEX('$emphex') USING utf8mb4) LIMIT 1),(SELECT MIN(ID_CLIENTE) FROM CLIENTES),(SELECT MIN(ID_PROVEEDOR) FROM PROVEEDORES),(SELECT MIN(ID_MARCA) FROM MARCAS),(SELECT MIN(ID_CATEGORIA) FROM CATEGORIAS),(SELECT MIN(ID_METODO_PAGO) FROM METODOS_PAGO);")" || exit 1
IFS=$'\t' read -r emp cli prov marca cat met <<<"$ids"
for n in "$emp" "$cli" "$prov" "$marca" "$cat" "$met"; do [[ "$n" =~ ^[1-9][0-9]*$ ]] || exit 1; done
TMP="$(mktemp -d "${TMPDIR:-/tmp}/formularios-f4b.XXXXXX")" || exit 1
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
        if [ -n "$TRIGGERS_PRUEBA_TMP" ] || ! triggers_guardar TR_BLOQUEAR_BORRADO_VENTA TR_BLOQUEAR_BORRADO_DEVOLUCION; then
            echo 'FALLO: no se guardaron los triggers; no se borro nada' >&2
            TRIGGERS_LIMPIEZA_FALLO=1
            return 1
        fi
    fi
    M --force <<SQL || limpieza_rc=1
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_VENTA;
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_DEVOLUCION;
SET @vs=(SELECT GROUP_CONCAT(ID_VENTA) FROM VENTAS WHERE ID_VENTA>$bv AND FACTURA LIKE 'ZZ FORMF4B%');
SET @ps=(SELECT GROUP_CONCAT(ID_PRODUCTO) FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND NOMBRE='ZZ FORMF4B PRODUCTO');
DELETE D FROM DEVOLUCIONES D JOIN DETALLES_VENTA DV ON DV.ID_DETALLE_VENTA=D.ID_DETALLE_VENTA WHERE D.ID_DEVOLUCION>$bd AND FIND_IN_SET(DV.ID_VENTA,@vs);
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
    actual="$(N "SELECT (SELECT COUNT(*) FROM VENTAS),(SELECT COUNT(*) FROM PRODUCTOS),(SELECT COUNT(*) FROM DEVOLUCIONES),(SELECT COUNT(*) FROM PAGOS),(SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO),(SELECT COUNT(*) FROM HISTORIAL_MOVIMIENTOS_PRODUCTO),(SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA=DATABASE() AND TRIGGER_NAME IN ('TR_BLOQUEAR_BORRADO_VENTA','TR_BLOQUEAR_BORRADO_DEVOLUCION'));")" || actual=ERROR
    igual "$actual" "$(printf '%s\t%s\t%s\t%s\t%s\t%s\t2' "$cv" "$cp" "$cdv" "$cpa" "$cm" "$ch")" 'conteos y triggers restaurados'
    rm -rf "$TMP"
    [ "$rc" -eq 0 ] || fallo 'ejecucion interrumpida'
    [ "$fail" -eq 0 ] && { echo 'Resultado: todo OK'; exit 0; }
    echo "Resultado: $fail fallo(s)"; exit 1
}
trap limpiar EXIT
trap '' PIPE
turno_prueba_asegurar || exit 1
M -e "INSERT INTO PRODUCTOS (NOMBRE,DESCRIPCION,PRECIO,CODIGO,ID_MARCA,ID_CATEGORIA,ID_PROVEEDOR,EXENTO_ITBIS) VALUES ('ZZ FORMF4B PRODUCTO','fixture formularios',100,'ZZ-FORMF4B',$marca,$cat,$prov,1); SET @p=LAST_INSERT_ID(); INSERT INTO INVENTARIO (ID_PRODUCTO,STOCK_ACTUAL,STOCK_MINIMO,UBICACION) VALUES (@p,50,1,'ZZ');" || exit 1
prod="$(N "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND NOMBRE='ZZ FORMF4B PRODUCTO';")" || exit 1
fixture_venta() {
    M -e "INSERT INTO VENTAS (ESTADO,ID_EMPLEADO,ID_CLIENTE,TOTAL,FACTURA) VALUES ('EN_PROCESO',$emp,$cli,0,'ZZ FORMF4B V ${caso:-x}'); SET @v=LAST_INSERT_ID(); INSERT INTO DETALLES_VENTA (ID_VENTA,ID_PRODUCTO,CANTIDAD,PRECIO_UNITARIO,MONTO_ITBIS,MONTO_GANANCIA) VALUES (@v,$prod,2,100,0,0); INSERT INTO PAGOS (ID_VENTA,ID_METODO_PAGO,ID_EMPLEADO,MONTO,MONTO_RECIBIDO,CLAVE_IDEMPOTENCIA,ESTADO) VALUES (@v,$met,$emp,200,200,UUID(),'ACTIVO');" || return 1
    venta="$(N "SELECT MAX(ID_VENTA) FROM VENTAS WHERE ID_VENTA>$bv AND FACTURA='ZZ FORMF4B V ${caso:-x}';")" || return 1
    detalle="$(N "SELECT ID_DETALLE_VENTA FROM DETALLES_VENTA WHERE ID_VENTA=$venta;")" || return 1
    [ "$(N "SELECT ESTADO FROM VENTAS WHERE ID_VENTA=$venta;")" = REALIZADA ] || return 1
}
escribir() { printf '%s\n' "$1" >&3 2>/dev/null; }
pos() { stat -c %s "$TMP/out"; }
esperar_desde() { local i; for ((i=0;i<150;i++)); do tail -c +$(($1+1)) "$TMP/out" | grep -Fq -- "$2" && return 0; sleep 0.2; done; return 1; }
pedir() { esperar_desde "$cursor" "$1" || { fallo "no aparecio $1"; return 1; }; cursor="$(pos)"; escribir "$2"; }
ver() { esperar_desde "$1" "$2" && ok "$3" || { fallo "$3"; return 1; }; }
opcion() { sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk -v etiqueta="$1" 'match($0,/^[0-9]+[.] /) {s=substr($0,RLENGTH+1); sub(/ *$/, "", s); if(s==etiqueta) n=substr($0,1,RLENGTH-2)} END {print n}'; }
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || return 1; cursor="$(pos)"; escribir "$n"; }
iniciar() {
    detener; : >"$TMP/out"; [ -p "$TMP/in" ] || mkfifo "$TMP/in" || return 1
    ( timeout "$LIMITE" "$APP_ABS" <"$TMP/in" >"$TMP/out" 2>&1 ) & APP_PID=$!
    exec 3>"$TMP/in"; esperar_desde 0 'Presione Enter para continuar' || return 1
    cursor="$(pos)"; escribir ''; esperar_desde "$cursor" 'Ventas' && ir 'Ventas' && esperar_desde "$cursor" 'Devolucion de venta' && ir 'Devolucion de venta'
}
lista() { local inicio="$cursor" i tramo; for ((i=0;i<150;i++)); do tramo="$(tail -c +$((inicio+1)) "$TMP/out")"; if grep -Fq '[Enter] continuar' <<<"$tramo"; then cursor="$(pos)"; inicio="$cursor"; escribir ''; continue; fi; if grep -Fq 'ID detalle: ' <<<"$tramo"; then return 0; fi; sleep 0.2; done; return 1; }
inicio() { fixture_venta && iniciar && lista && pedir 'ID detalle: ' "$detalle" && pedir 'ID empleado: ' "$emp"; }
resto() { pedir 'Motivo: ' 'ZZ FORMF4B motivo' && pedir 'ID garantia' '' && pedir 'Condicion' ''; }
filas() { N "SELECT COUNT(*) FROM DEVOLUCIONES WHERE ID_DEVOLUCION>$bd AND ID_DETALLE_VENTA=$detalle;"; }
estado() { N "SELECT COUNT(*) FROM DEVOLUCIONES WHERE ID_DEVOLUCION>$bd AND ID_DETALLE_VENTA=$detalle AND ESTADO='$1' AND CANTIDAD=1;"; }
# a: cero se rechaza al escribir sin crear una fila.
caso_a() {
    inicio && pedir 'Cantidad: ' 0 || return 1
    local desde="$cursor"
    ver "$desde" 'Valor invalido' 'a: cero rechazado' || return 1
    igual "$(filas)" 0 'a: sin fila prematura'
    pedir 'Cantidad: ' 1 && resto && pedir 'Aprobar / Rechazar' '' || return 1
    ver "$desde" 'Queda PENDIENTE.' 'a: pendiente' || return 1
    igual "$(filas)" 1 'a: una fila'; igual "$(estado PENDIENTE)" 1 'a: cantidad y estado'
}
# b: la base rechaza el exceso; corregir solo cantidad.
caso_b() {
    inicio && pedir 'Cantidad: ' 3 && resto || return 1
    local desde="$cursor"
    ver "$desde" 'Que campo corrige?' 'b: correccion ofrecida' || return 1
    igual "$(filas)" 0 'b: rechazo sin fila'
    pedir 'Que campo corrige?' 3 && pedir 'Cantidad: ' 1 && pedir 'Aprobar / Rechazar' '' || return 1
    ver "$desde" 'Queda PENDIENTE.' 'b: pendiente' || return 1
    igual "$(filas)" 1 'b: una fila'; igual "$(estado PENDIENTE)" 1 'b: cantidad y estado'
}
# b2: cancelar tras el rechazo no crea fila.
caso_b2() {
    inicio && pedir 'Cantidad: ' 3 && resto && pedir 'Que campo corrige?' '' || return 1
    local desde="$cursor"
    ver "$desde" 'No se registro la devolucion: no se aprueba ni se rechaza nada.' 'b2: cancelada' || return 1
    igual "$(filas)" 0 'b2: sin fila'
}
# c: el SP no valida motivo vacio; la pantalla lo rechaza antes del CALL.
caso_c() {
    inicio && pedir 'Cantidad: ' 1 && resto && pedir 'Aprobar / Rechazar' r && pedir 'Motivo del rechazo: ' '' || return 1
    local desde="$cursor"
    ver "$desde" 'El motivo es obligatorio.' 'c: motivo requerido' || return 1
    igual "$(filas)" 1 'c: no se registra otra devolucion'
    igual "$(estado PENDIENTE)" 1 'c: sigue pendiente'
    pedir 'Aprobar / Rechazar' '' || return 1
    ver "$desde" 'Queda PENDIENTE.' 'c: salida pendiente'
    echo 'SKIP: fallo del SP de decision no reproducible desde la pantalla (motivo vacio se valida antes del CALL).'
}
# d y d2: mensajes y estados anteriores para Enter y aprobar.
caso_d() {
    inicio && pedir 'Cantidad: ' 1 && resto && pedir 'Aprobar / Rechazar' '' || return 1
    local desde="$cursor"
    ver 0 'EXITO: DEVOLUCIÓN REGISTRADA COMO PENDIENTE.' 'd: mensaje registro' && ver 0 'registrada como PENDIENTE.' 'd: mensaje ID' && ver "$desde" 'Queda PENDIENTE.' 'd: mensaje pendiente' || return 1
    igual "$(filas)" 1 'd: una fila'; igual "$(estado PENDIENTE)" 1 'd: estado pendiente'
}
caso_d2() {
    inicio && pedir 'Cantidad: ' 1 && resto && pedir 'Aprobar / Rechazar' a || return 1
    local desde="$cursor"
    ver "$desde" 'EXITO: DEVOLUCIÓN MARCADA COMO APROBADA' 'd2: mensaje aprobacion' || return 1
    igual "$(filas)" 1 'd2: una fila'; igual "$(estado APROBADA)" 1 'd2: estado aprobado'
}
for caso in a b b2 c d d2; do
    [ -z "${F4B_CASE:-}" ] || [ "$F4B_CASE" = "$caso" ] || continue
    "caso_$caso" || fallo "$caso: flujo incompleto"
    detener
done
exit 0
