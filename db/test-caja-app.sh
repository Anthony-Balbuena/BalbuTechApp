#!/usr/bin/env bash
# S42: interfaz de ventas/cobro sin turno y apertura con valores por defecto.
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
[ -x "$APP" ] || { echo "FALTA el binario $APP" >&2; exit 1; }
APP_ABS="$(pwd)/${APP#./}"
M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@"; }
N() { M -N -B -e "$1"; }
turnos="$(N "SELECT COUNT(*) FROM TURNO_CAJA WHERE ESTADO='ABIERTO';")" || exit 1
if [ "$turnos" != 0 ]; then echo "NO correr: se requieren cero turnos abiertos en $DB_NAME." >&2; exit 2; fi
# No borrar una marca preexistente de otra corrida.
marcas="$(N "SELECT COUNT(*) FROM TURNO_CAJA WHERE CAJA LIKE 'ZZ CAJAAPP%';")" || exit 1
[ "$marcas" = 0 ] || { echo 'NO correr: existen marcas ZZ CAJAAPP previas.' >&2; exit 2; }
usuario_hex="$(printf %s "$BALBU_USER" | od -An -tx1 | tr -d ' \n')"
emp="$(N "SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO=CONVERT(UNHEX('$usuario_hex') USING utf8mb4);")" || exit 1
[[ "$emp" =~ ^[1-9][0-9]*$ ]] || { echo 'FALLO: el usuario no tiene empleado.' >&2; exit 1; }
nombre="$(N "SELECT NOMBRE FROM EMPLEADOS WHERE ID_EMPLEADO=$emp;")" || exit 1
antes="$(N 'SELECT CONCAT((SELECT COUNT(*) FROM VENTAS),"|",(SELECT COUNT(*) FROM PAGOS));')" || exit 1
TMP="$(mktemp -d "${TMPDIR:-/tmp}/caja-app.XXXXXX")" || exit 1
APP_PID=""
limpiar_db() { M -e "DELETE FROM TURNO_CAJA WHERE CAJA LIKE 'ZZ CAJAAPP%';"; }
limpiar() {
    exec 3>&- 2>/dev/null || true
    if [ -n "$APP_PID" ]; then kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; fi
    limpiar_db >/dev/null || echo 'FALLO: no se pudieron borrar los turnos de prueba.' >&2
    rm -rf "$TMP"
}
trap limpiar EXIT
trap '' PIPE
fail=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fail=$((fail+1)); }
igual() { [ "$1" = "$2" ] && ok "$3" || fallo "$3 (obtenido '$1', esperado '$2')"; }
escribir() { printf '%b' "$1" >&3 2>/dev/null; }
# Espera solo la salida posterior al desplazamiento, evitando prompts viejos.
esperar_desde() {
    local i tramo
    for ((i=0;i<300;i++)); do
        tramo="$(tail -c +$(( $1 + 1 )) "$TMP/out" 2>/dev/null)"
        grep -Fq -- "$2" <<<"$tramo" && return 0
        sleep 0.2
    done
    return 1
}
esperar_cualquiera() {
    local i tramo
    for ((i=0;i<300;i++)); do
        tramo="$(tail -c +$(( $1 + 1 )) "$TMP/out" 2>/dev/null)"
        { grep -Fq -- "$2" <<<"$tramo" || grep -Fq -- "$3" <<<"$tramo"; } && return 0
        sleep 0.2
    done
    return 1
}
pos() { stat -c %s "$TMP/out"; }
# Los numeros son dinamicos por permisos: buscar la etiqueta exacta del menu.
opcion() { sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk -v etiqueta="$1" 'match($0,/^[0-9]+[.] /) { s=substr($0,RLENGTH+1); sub(/ *$/, "", s); if(s==etiqueta) { n=substr($0,1,RLENGTH-2) } } END {print n}'; }
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || return 1; escribir "$n\n"; }
mkfifo "$TMP/in" || exit 1
( timeout "$LIMITE" "$APP_ABS" <"$TMP/in" >"$TMP/out" 2>&1 ) &
APP_PID=$!
exec 3>"$TMP/in"
if ! esperar_desde 0 'Presione Enter para continuar'; then fallo 'login no llego al menu'; exit 1; fi
escribir '\n'
if ! esperar_desde 0 'Caja (turnos)' || ! ir 'Ventas'; then fallo 'menu principal sin Ventas o Caja'; exit 1; fi
if ! esperar_desde 0 'Cotizar financiamiento'; then fallo 'menu Ventas no disponible'; exit 1; fi
venta_msg='No hay un turno de caja abierto: abra la caja antes de vender (Caja > Abrir caja).'
cobro_msg='No hay un turno de caja abierto: abra la caja antes de cobrar.'
probar_bloqueo() {
    local etiqueta="$1" mensaje="$2" prohibido="$3" inicio tramo
    inicio="$(pos)"
    if ! ir "$etiqueta"; then fallo "no aparece $etiqueta"; return 1; fi
    if esperar_desde "$inicio" 'Presione Enter para volver'; then
        tramo="$(tail -c +$((inicio+1)) "$TMP/out")"
        grep -Fq "$mensaje" <<<"$tramo" && ok "$etiqueta bloqueada" || fallo "$etiqueta sin mensaje de bloqueo"
        grep -Fq "$prohibido" <<<"$tramo" && fallo "$etiqueta llego al prompt $prohibido" || ok "$etiqueta no llego al prompt"
        escribir '\n'
        esperar_desde "$inicio" 'Volver al Menu Principal' || return 1
    else
        fallo "$etiqueta no regreso a la pausa"
        return 1
    fi
}
probar_bloqueo 'Venta rapida (carrito)' "$venta_msg" 'Producto: ' || true
probar_bloqueo 'Cotizar financiamiento' "$venta_msg" 'Cedula (11 digitos) o ID del cliente: ' || true
probar_bloqueo 'Cobrar venta' "$cobro_msg" 'ID venta' || true
inicio="$(pos)"
ir 'Volver al Menu Principal' || { fallo 'no se pudo salir de Ventas'; exit 1; }
esperar_desde "$inicio" 'Caja (turnos)' || { fallo 'no volvio al menu principal'; exit 1; }
inicio="$(pos)"
ir 'Caja (turnos)' || { fallo 'no se pudo entrar a Caja'; exit 1; }
esperar_desde "$inicio" 'Abrir caja' || { fallo 'menu Caja no disponible'; exit 1; }
abrir_turno() {
    local caja="$1" empleado="$2" monto="$3" inicio tramo
    inicio="$(pos)"
    ir 'Abrir caja' || return 1
    esperar_desde "$inicio" 'Caja (Enter = CAJA 1): ' || return 1
    escribir "$caja\n"
    esperar_cualquiera "$inicio" 'ID empleado: ' 'Empleado (Enter = ' || return 1
    escribir "$empleado\n"
    esperar_desde "$inicio" 'Monto inicial (Enter = 0): ' || return 1
    escribir "$monto\n"
    esperar_desde "$inicio" 'Presione Enter para volver' || return 1
    tramo="$(tail -c +$((inicio+1)) "$TMP/out")"
    if [ "$caja" = 'ZZ CAJAAPP 1' ]; then
        grep -Fq "Empleado (Enter = $nombre #$emp): " <<<"$tramo" && ok 'prompt empleado de sesion' || fallo 'prompt empleado de sesion incorrecto'
        grep -Fq 'Valor invalido' <<<"$tramo" && fallo 'Enter produjo Valor invalido' || ok 'Enter no produjo Valor invalido'
    fi
    escribir '\n'
    esperar_desde "$inicio" 'Abrir caja' || return 1
}
abrir_turno 'ZZ CAJAAPP 1' '' '' || fallo 'no se completo apertura por defecto'
valor="$(N "SELECT CONCAT(ID_EMPLEADO_APERTURA,'|',MONTO_INICIAL) FROM TURNO_CAJA WHERE CAJA='ZZ CAJAAPP 1';")" || valor='ERROR'
igual "$valor" "$emp|0.00" 'apertura con empleado de sesion y cero'
abrir_turno 'ZZ CAJAAPP 2' "$emp" '150' || fallo 'no se completo apertura explicita'
valor="$(N "SELECT CONCAT(ID_EMPLEADO_APERTURA,'|',MONTO_INICIAL) FROM TURNO_CAJA WHERE CAJA='ZZ CAJAAPP 2';")" || valor='ERROR'
igual "$valor" "$emp|150.00" 'apertura con empleado y monto explicitos'
limpiar_db >/dev/null || fallo 'limpieza de turnos'
quedan="$(N "SELECT COUNT(*) FROM TURNO_CAJA WHERE CAJA LIKE 'ZZ CAJAAPP%';")" || quedan='ERROR'
igual "$quedan" '0' 'sin turnos de prueba'
actual="$(N 'SELECT CONCAT((SELECT COUNT(*) FROM VENTAS),"|",(SELECT COUNT(*) FROM PAGOS));')" || actual='ERROR'
igual "$actual" "$antes" 'sin ventas ni pagos creados'
if [ "$fail" = 0 ]; then echo 'Resultado: todo OK'; exit 0; fi
echo "Resultado: $fail fallo(s)"; exit 1
