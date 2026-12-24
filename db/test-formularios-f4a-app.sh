#!/usr/bin/env bash
# F4a: ejecutar solamente en el laboratorio de prueba autorizado.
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
base="$(N "SELECT (SELECT COALESCE(MAX(ID_VENTA),0) FROM VENTAS),(SELECT COUNT(*) FROM VENTAS),(SELECT COALESCE(MAX(ID_COMPRA),0) FROM COMPRAS),(SELECT COUNT(*) FROM COMPRAS),(SELECT COUNT(*) FROM PAGOS),(SELECT COUNT(*) FROM PAGOS_COMPRA),(SELECT COALESCE(MAX(ID_PRODUCTO),0) FROM PRODUCTOS),(SELECT COUNT(*) FROM PRODUCTOS);")" || exit 1
IFS=$'\t' read -r bv cv bc cc cp cpc bp cprod <<<"$base"
for n in "$bv" "$cv" "$bc" "$cc" "$cp" "$cpc" "$bp" "$cprod"; do [[ "$n" =~ ^[0-9]+$ ]] || exit 1; done
libre="$(N "SELECT (SELECT COUNT(*) FROM VENTAS WHERE FACTURA LIKE 'ZZ FORMF4A%')+(SELECT COUNT(*) FROM COMPRAS WHERE FACTURA LIKE 'ZZ FORMF4A%')+(SELECT COUNT(*) FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ FORMF4A%');")" || exit 1
[ "$libre" = 0 ] || { echo 'Marcador ocupado' >&2; exit 2; }
emphex="$(printf %s "$BALBU_USER" | od -An -tx1 | tr -d ' \n')"
ids="$(N "SELECT (SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO=CONVERT(UNHEX('$emphex') USING utf8mb4) LIMIT 1),(SELECT MIN(ID_CLIENTE) FROM CLIENTES),(SELECT MIN(ID_PROVEEDOR) FROM PROVEEDORES),(SELECT MIN(ID_MARCA) FROM MARCAS),(SELECT MIN(ID_CATEGORIA) FROM CATEGORIAS),(SELECT MIN(ID_METODO_PAGO) FROM METODOS_PAGO),(SELECT COALESCE(MAX(ID_EMPLEADO),0)+1 FROM EMPLEADOS);")" || exit 1
IFS=$'\t' read -r emp cli prov marca cat met inexistente <<<"$ids"
for n in "$emp" "$cli" "$prov" "$marca" "$cat" "$met" "$inexistente"; do [[ "$n" =~ ^[1-9][0-9]*$ ]] || { echo 'Faltan fixtures base' >&2; exit 1; }; done
TMP="$(mktemp -d "${TMPDIR:-/tmp}/formularios-f4a.XXXXXX")" || exit 1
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
        if [ -n "$TRIGGERS_PRUEBA_TMP" ] || ! triggers_guardar TR_BLOQUEAR_BORRADO_VENTA TR_BLOQUEAR_BORRADO_COMPRA; then
            echo 'FALLO: no se guardaron los triggers; no se borro nada' >&2
            TRIGGERS_LIMPIEZA_FALLO=1
            return 1
        fi
    fi
    M --force <<SQL || limpieza_rc=1
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_VENTA;
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_COMPRA;
SET @vs=(SELECT GROUP_CONCAT(ID_VENTA) FROM VENTAS WHERE ID_VENTA>$bv AND FACTURA LIKE 'ZZ FORMF4A%');
SET @cs=(SELECT GROUP_CONCAT(ID_COMPRA) FROM COMPRAS WHERE ID_COMPRA>$bc AND FACTURA LIKE 'ZZ FORMF4A%');
SET @ps=(SELECT GROUP_CONCAT(ID_PRODUCTO) FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND NOMBRE='ZZ FORMF4A PRODUCTO');
DELETE FROM PAGOS WHERE FIND_IN_SET(ID_VENTA, @vs);
DELETE FROM BONOS_EMPLEADOS WHERE DESCRIPCION LIKE 'Comisión por venta #%' AND FIND_IN_SET(SUBSTRING_INDEX(DESCRIPCION,'#',-1), @vs);
DELETE FROM HISTORIAL_ESTADOS_VENTA WHERE FIND_IN_SET(ID_VENTA, @vs);
DELETE FROM VENTAS WHERE FIND_IN_SET(ID_VENTA, @vs);
DELETE FROM PAGOS_COMPRA WHERE FIND_IN_SET(ID_COMPRA, @cs);
DELETE FROM HISTORIAL_ESTADOS_COMPRA WHERE FIND_IN_SET(ID_COMPRA, @cs);
DELETE FROM COMPRAS WHERE FIND_IN_SET(ID_COMPRA, @cs);
DELETE FROM HISTORIAL_MOVIMIENTOS_PRODUCTO WHERE FIND_IN_SET(ID_PRODUCTO, @ps);
DELETE FROM MOVIMIENTOS_INVENTARIO WHERE FIND_IN_SET(ID_PRODUCTO, @ps);
DELETE FROM HISTORIAL_ESTADOS_PRODUCTO WHERE FIND_IN_SET(ID_PRODUCTO, @ps);
DELETE FROM INVENTARIO WHERE FIND_IN_SET(ID_PRODUCTO, @ps);
DELETE FROM PRODUCTO_PROVEEDOR WHERE FIND_IN_SET(ID_PRODUCTO, @ps);
DELETE FROM PRODUCTOS WHERE FIND_IN_SET(ID_PRODUCTO, @ps);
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
    actual="$(N "SELECT (SELECT COUNT(*) FROM VENTAS),(SELECT COUNT(*) FROM COMPRAS),(SELECT COUNT(*) FROM PAGOS),(SELECT COUNT(*) FROM PAGOS_COMPRA),(SELECT COUNT(*) FROM PRODUCTOS),(SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA=DATABASE() AND TRIGGER_NAME IN ('TR_BLOQUEAR_BORRADO_VENTA','TR_BLOQUEAR_BORRADO_COMPRA'));")" || actual=ERROR
    igual "$actual" "$(printf '%s\t%s\t%s\t%s\t%s\t2' "$cv" "$cc" "$cp" "$cpc" "$cprod")" 'conteos y trigger restaurados'
    rm -rf "$TMP"
    [ "$rc" -eq 0 ] || fallo 'ejecucion interrumpida'
    [ "$fail" -eq 0 ] && { echo 'Resultado: todo OK'; exit 0; }
    echo "Resultado: $fail fallo(s)"; exit 1
}
trap limpiar EXIT
trap '' PIPE
turno_prueba_asegurar || exit 1
M -e "INSERT INTO PRODUCTOS (NOMBRE,DESCRIPCION,PRECIO,CODIGO,ID_MARCA,ID_CATEGORIA,ID_PROVEEDOR,EXENTO_ITBIS) VALUES ('ZZ FORMF4A PRODUCTO','fixture formularios',100,'ZZ-FORMF4A',$marca,$cat,$prov,1); SET @p=LAST_INSERT_ID(); INSERT INTO INVENTARIO (ID_PRODUCTO,STOCK_ACTUAL,STOCK_MINIMO,UBICACION) VALUES (@p,50,1,'ZZ');" || exit 1
prod="$(N "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND NOMBRE='ZZ FORMF4A PRODUCTO';")" || exit 1
fixture_venta() {
    M -e "INSERT INTO VENTAS (ESTADO,ID_EMPLEADO,ID_CLIENTE,TOTAL,FACTURA) VALUES ('EN_PROCESO',$emp,$cli,0,'ZZ FORMF4A V'); SET @v=LAST_INSERT_ID(); INSERT INTO DETALLES_VENTA (ID_VENTA,ID_PRODUCTO,CANTIDAD,PRECIO_UNITARIO,MONTO_ITBIS,MONTO_GANANCIA) VALUES (@v,$prod,1,100,0,0);" || return 1
    venta="$(N "SELECT ID_VENTA FROM VENTAS WHERE ID_VENTA>$bv AND FACTURA='ZZ FORMF4A V';")"
}
fixture_compra() {
    M -e "INSERT INTO COMPRAS (ID_PROVEEDOR,ID_EMPLEADO,FACTURA) VALUES ($prov,$emp,'ZZ FORMF4A C'); SET @c=LAST_INSERT_ID(); INSERT INTO DETALLE_COMPRA (ID_COMPRA,ID_PRODUCTO,CANTIDAD,PRECIO_UNITARIO,MONTO_ITBIS) VALUES (@c,$prod,1,100,0);" || return 1
    compra="$(N "SELECT ID_COMPRA FROM COMPRAS WHERE ID_COMPRA>$bc AND FACTURA='ZZ FORMF4A C';")"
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
    cursor="$(pos)"; escribir ''; esperar_desde "$cursor" "$1" && ir "$1"
}
lista() {
    local inicio="$cursor" i tramo
    for ((i=0;i<150;i++)); do
        tramo="$(tail -c +$((inicio+1)) "$TMP/out")"
        if grep -Fq '[Enter] continuar' <<<"$tramo"; then cursor="$(pos)"; escribir ''; return 0; fi
        if grep -Fq "$1" <<<"$tramo"; then return 0; fi
        sleep 0.2
    done
    return 1
}
venta_inicio() { fixture_venta && iniciar 'Ventas' && esperar_desde "$cursor" 'Cobrar venta' && ir 'Cobrar venta' && lista 'ID venta: ' && pedir 'ID venta: ' "$venta" && pedir 'ID metodo: ' "$met"; }
compra_pantalla() { iniciar 'Compras' && esperar_desde "$cursor" 'Pagar compra' && ir 'Pagar compra' && lista 'ID compra: ' && pedir 'ID compra: ' "$compra" && pedir 'ID metodo: ' "$met"; }
compra_inicio() { fixture_compra && compra_pantalla; }
venta_fila() { N "SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA=$venta;"; }
compra_fila() { N "SELECT COUNT(*) FROM PAGOS_COMPRA WHERE ID_COMPRA=$compra;"; }
# a: recibido inferior al pago se repite sin registrar.
caso_a() {
    venta_inicio && pedir 'Monto recibido' 50 || return 1
    inicio="$cursor"; ver "$inicio" 'Fuera de rango:' 'a: recibido rechazado' && pedir 'Monto recibido' 100 || return 1
    ver "$inicio" 'EXITO: TOTAL A PAGAR' 'a: cobro' || return 1
    igual "$(venta_fila)" 1 'a: un pago'
}
# b: cero se repite sin registrar.
caso_b() {
    compra_inicio && pedir 'Monto pagado' 0 || return 1
    inicio="$cursor"; ver "$inicio" 'Fuera de rango:' 'b: cero rechazado' && pedir 'Monto pagado' 100 && pedir 'ID empleado que paga' '' || return 1
    ver "$inicio" 'EXITO: PAGO DE' 'b: pago' || return 1
    igual "$(compra_fila)" 1 'b: un pago'
}
# d: mensajes anteriores de los dos pagos validos.
caso_d() {
    venta_inicio && pedir 'Monto recibido' '' || return 1
    inicio="$cursor"; ver "$inicio" 'EXITO: TOTAL A PAGAR' 'd: venta' || return 1
    igual "$(venta_fila)" 1 'd: pago venta'
    detener
    compra_inicio && pedir 'Monto pagado' '' && pedir 'ID empleado que paga' '' || return 1
    inicio="$cursor"; ver "$inicio" 'EXITO: PAGO DE' 'd: compra' || return 1
    igual "$(compra_fila)" 1 'd: pago compra'
}
# e: un pago previo de 40 deja 60; el exceso no crea otra fila.
caso_e() {
    fixture_compra || return 1
    M -e "INSERT INTO PAGOS_COMPRA (ID_COMPRA,ID_METODO_PAGO,ID_EMPLEADO,TIPO,MONTO,CLAVE_IDEMPOTENCIA) VALUES ($compra,$met,$emp,'PAGO',40,UUID());" || return 1
    compra_pantalla && pedir 'Monto pagado' 80 || return 1
    inicio="$cursor"; ver "$inicio" 'El monto no puede ser mayor que el saldo pendiente (RD$60.00).' 'e: exceso rechazado' || return 1
    igual "$(compra_fila)" 1 'e: solo pago previo'
    pedir 'Monto pagado' 60 && pedir 'ID empleado que paga' '' || return 1
    ver "$inicio" 'EXITO: PAGO DE' 'e: pago correcto' || return 1
    igual "$(compra_fila)" 2 'e: un pago nuevo'
    igual "$(N "SELECT COUNT(*) FROM PAGOS_COMPRA WHERE ID_COMPRA=$compra AND MONTO=60;")" 1 'e: monto nuevo correcto'
}
# g: empleado inexistente provoca rechazo de la base y salida sin correccion.
caso_g() {
    compra_inicio && pedir 'Monto pagado' 100 && pedir 'ID empleado que paga' "$inexistente" || return 1
    inicio="$cursor"; ver "$inicio" 'ERROR: EL EMPLEADO NO EXISTE.' 'g: rechazo DB' && ver "$inicio" 'Presione Enter para volver' 'g: regreso' || return 1
    if tail -c +$((inicio+1)) "$TMP/out" | grep -Fq 'Que campo corrige?'; then fallo 'g: correccion inesperada'; else ok 'g: sin correccion'; fi
    igual "$(compra_fila)" 0 'g: sin pago'
}
for caso in a b d e g; do
    [ -z "${F4A_CASE:-}" ] || [ "$F4A_CASE" = "$caso" ] || continue
    "caso_$caso" || fallo "$caso: flujo incompleto"
    detener
    # Mantener el producto entre casos, limpiando solo sus compras y ventas.
    limpiar_db >/dev/null || fallo "$caso: limpieza DB"
    if [ "$caso" != g ]; then
        M -e "INSERT INTO PRODUCTOS (NOMBRE,DESCRIPCION,PRECIO,CODIGO,ID_MARCA,ID_CATEGORIA,ID_PROVEEDOR,EXENTO_ITBIS) VALUES ('ZZ FORMF4A PRODUCTO','fixture formularios',100,'ZZ-FORMF4A',$marca,$cat,$prov,1); SET @p=LAST_INSERT_ID(); INSERT INTO INVENTARIO (ID_PRODUCTO,STOCK_ACTUAL,STOCK_MINIMO,UBICACION) VALUES (@p,50,1,'ZZ');" || fallo 'recrear producto'
        prod="$(N "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND NOMBRE='ZZ FORMF4A PRODUCTO';")"
    fi
done
exit 0
