#!/usr/bin/env bash
# F3 contratos: interfaz publica; ejecutar solo en el laboratorio autorizado.
set -u
APP="${APP:-./output/app}"
LIMITE="${LIMITE:-180}"
DB_HOST="${DB_HOST:-db}" DB_PORT="${DB_PORT:-3306}" DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}" DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
BALBU_USER="${BALBU_USER:?Falta BALBU_USER}" BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS}"
export DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD BALBU_USER BALBU_PASS BALBU_ALLOW_DEV_LOGIN=1
case "$DB_NAME" in BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;; *) echo 'Base no autorizada' >&2; exit 2;; esac
cd "$(dirname "$0")/.." || exit 1
[ -x "$APP" ] || { echo "FALTA el binario $APP" >&2; exit 1; }
case "$APP" in /*) APP_ABS="$APP";; *) APP_ABS="$(pwd)/${APP#./}";; esac
M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@"; }
N() { M -N -B -e "$1"; }
base="$(N 'SELECT COALESCE(MAX(ID_CONTRATO),0),COUNT(*) FROM CONTRATOS;')" || exit 1
IFS=$'\t' read -r base_id base_count <<<"$base"
[[ "$base_id" =~ ^[0-9]+$ && "$base_count" =~ ^[0-9]+$ ]] || exit 1
sufijo="$(printf '%08d' "$$")"
cedula="91${sufijo}0"; corregida="91${sufijo}1"
colision="$(N "SELECT (SELECT COUNT(*) FROM CONTRATOS WHERE CEDULA IN ('$cedula','$corregida') OR NOMBRE LIKE 'ZZ FORMF3C%') + (SELECT COUNT(*) FROM EMPLEADOS WHERE CEDULA IN ('$cedula','$corregida')); ")" || exit 1
[ "$colision" = 0 ] || { echo 'Identificadores o marcador ocupados' >&2; exit 2; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/formularios-f3c.XXXXXX")" || exit 1
# Inventario previo con nombres terminados en NUL, para no tocar archivos ajenos.
if [ -d contratos ]; then find contratos -type f -print0 >"$TMP/antes"; else : >"$TMP/antes"; fi
while IFS= read -r -d '' previo; do
    case "$previo" in *ZZ_FORMF3C*|*"$cedula"*|*"$corregida"*)
        echo "Archivo reservado ya existe: $previo" >&2; rm -rf "$TMP"; exit 2;; esac
done <"$TMP/antes"
APP_PID='' fail=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fail=$((fail+1)); }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3 (obtenido '$1', esperado '$2')"; fi; }
detener() { exec 3>&- || true; if [ -n "$APP_PID" ]; then kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; APP_PID=''; fi; }
limpiar() {
    local rc=$? actual archivo anterior
    trap - EXIT
    detener
    M -e "DELETE FROM CONTRATOS WHERE ID_CONTRATO > $base_id AND NOMBRE LIKE 'ZZ FORMF3C%' AND CEDULA IN ('$cedula','$corregida');" >/dev/null || fallo 'limpieza DB'
    actual="$(N 'SELECT COUNT(*) FROM CONTRATOS;')" || actual=ERROR
    igual "$actual" "$base_count" 'conteo contratos restaurado'
    if [ -d contratos ]; then
        while IFS= read -r -d '' archivo; do
            anterior=0
            while IFS= read -r -d '' previo; do [ "$previo" = "$archivo" ] && anterior=1 && break; done <"$TMP/antes"
            [ "$anterior" = 0 ] || continue
            case "$archivo" in *ZZ_FORMF3C*|*"$cedula"*|*"$corregida"*) rm -- "$archivo" || fallo "limpieza $archivo";; esac
        done < <(find contratos -type f -print0)
    fi
    rm -rf "$TMP"
    [ "$rc" -eq 0 ] || fallo 'ejecucion interrumpida'
    [ "$fail" -eq 0 ] && { echo 'Resultado: todo OK'; exit 0; }
    echo "Resultado: $fail fallo(s)"; exit 1
}
trap limpiar EXIT
trap '' PIPE
escribir() { printf '%s\n' "$1" >&3 2>/dev/null; }
pos() { stat -c %s "$TMP/out"; }
esperar_desde() { local i; for ((i=0;i<150;i++)); do tail -c +$(($1+1)) "$TMP/out" | grep -Fq -- "$2" && return 0; sleep 0.2; done; return 1; }
pedir() { esperar_desde "$cursor" "$1" || { fallo "no aparecio $1"; return 1; }; cursor="$(pos)"; escribir "$2"; }
ver() { esperar_desde "$1" "$2" && ok "$3" || { fallo "$3"; return 1; }; }
opcion() { sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk -v etiqueta="$1" 'match($0,/^[0-9]+[.] /) { s=substr($0,RLENGTH+1); sub(/ *$/, "", s); if(s==etiqueta) n=substr($0,1,RLENGTH-2) } END {print n}'; }
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || { fallo "opcion $1"; return 1; }; cursor="$(pos)"; escribir "$n"; }
iniciar() {
    detener; : >"$TMP/out"; [ -p "$TMP/in" ] || mkfifo "$TMP/in" || return 1
    ( timeout "$LIMITE" "$APP_ABS" <"$TMP/in" >"$TMP/out" 2>&1 ) & APP_PID=$!
    exec 3>"$TMP/in"
    esperar_desde 0 'Presione Enter para continuar' || return 1
    cursor="$(pos)"; escribir ''
    esperar_desde "$cursor" 'Empleados' && ir 'Empleados' && esperar_desde "$cursor" 'Generar contrato'
}
volver() { pedir 'Presione Enter para volver' '' && esperar_desde "$cursor" 'Subir contrato (al firmar)'; }
generar() {
    iniciar && ir 'Generar contrato' &&
    pedir 'Cedula del empleado (11 digitos): ' "$cedula" && pedir 'Nombre completo: ' 'ZZ FORMF3C CASO' &&
    pedir 'Cargo que se le ofrece: ' 'CAJERO' && pedir 'Salario ofrecido: ' 1000 &&
    pedir 'Telefono (Enter = -): ' '' && pedir 'Email (Enter = -): ' '' &&
    pedir 'Fecha de ingreso (AAAA-MM-DD, Enter = hoy): ' '2030-01-01' && pedir 'Opcion: ' 2 &&
    pedir 'Direccion del empleado: ' 'Direccion' && pedir 'Horario (ej. 8:00 AM - 5:00 PM): ' '' &&
    pedir 'Horas semanales (ej. 44): ' '' && pedir 'Forma de pago (ej. transferencia bancaria): ' '' || return 1
    inicio="$cursor"; ver "$inicio" 'Borrador guardado:' 'borrador generado' && volver
}
subir() {
    ir 'Subir contrato (al firmar)' || return 1
    esperar_desde "$cursor" 'Elegir: ' || return 1
    # El numero se busca por la cedula propia, sin asumir que el lab no tenga borradores.
    local n
    n="$(sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk -v ced="$cedula" 'index($0,ced) && match($0,/^[[:space:]]*[0-9]+[.]/) {s=substr($0,RSTART,RLENGTH); gsub(/[^0-9]/,"",s); n=s} END {print n}')"
    [[ "$n" =~ ^[1-9][0-9]*$ ]] || return 1
    cursor="$(pos)"; escribir "$n"
    pedir 'Nombre [' '' && pedir 'Cedula [' '' && pedir 'Cargo [' ''
}
resto() {
    pedir 'Tipo (FIJO/TEMPORAL) [' '' && pedir 'Fecha de ingreso (AAAA-MM-DD) [' '' &&
    pedir 'Telefono [' '' && pedir 'Email [' '' && pedir '¿Registrar el contrato con estos valores? (S/N): ' S
}
fila() { N "SELECT COUNT(*) FROM CONTRATOS WHERE ID_CONTRATO>$base_id AND NOMBRE='ZZ FORMF3C CASO' AND CEDULA='$1';"; }
fixture() { M -e "INSERT INTO CONTRATOS (TIPO,FECHA_INICIO,SALARIO,NOMBRE,CEDULA) VALUES ('FIJO','2030-01-01',1000,'ZZ FORMF3C FIXTURE','$cedula');"; }
# a: limite de salario comprobable al introducirlo.
caso_a() {
    generar && subir && pedir 'Salario pactado [' 100000000 || return 1
    inicio="$cursor"; ver "$inicio" 'El salario debe ser mayor a 0' 'a: salario rechazado' &&
    pedir 'Salario pactado [' 1000 && resto && pedir 'Ruta del PDF firmado (Enter = sin escaneo): ' '' || return 1
    inicio="$cursor"; ver "$inicio" 'EXITO: CONTRATO #' 'a: registrado' || return 1
    igual "$(fila "$cedula")" 1 'a: una fila'
}
# b: contrato activo, corregir cedula y reintentar.
caso_b() {
    fixture && generar && subir && pedir 'Salario pactado [' '' && resto && pedir 'Ruta del PDF firmado (Enter = sin escaneo): ' '' || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' 2 && pedir 'Cedula [' "$corregida" || return 1
    ver "$inicio" 'EXITO: CONTRATO #' 'b: corregido' || return 1
    igual "$(fila "$corregida")" 1 'b: una fila corregida'
}
# b2: rechazo con escaneo, cancelacion elimina solamente la copia.
caso_b2() {
    printf 'PDF de prueba\n' >"$TMP/firmado.pdf"
    fixture && generar && subir && pedir 'Salario pactado [' '' && resto || return 1
    find contratos -type f -print0 | sort -z >"$TMP/b2-antes"
    pedir 'Ruta del PDF firmado (Enter = sin escaneo): ' "$TMP/firmado.pdf" || return 1
    inicio="$cursor"; esperar_desde "$inicio" 'Que campo corrige? (numero, Enter = cancelar): ' || return 1
    local copia
    copia="$(sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk '/Escaneo guardado en: / {sub(/^.*Escaneo guardado en: /, ""); print}' | tail -1)"
    [ -f "$copia" ] || { fallo 'b2: copia creada'; return 1; }
    pedir 'Que campo corrige? (numero, Enter = cancelar): ' '' || return 1
    ver "$inicio" 'Contrato no guardado.' 'b2: cancelado' && volver || return 1
    [ ! -e "$copia" ] && ok 'b2: copia eliminada' || fallo 'b2: copia permanece'
    [ -f "$TMP/firmado.pdf" ] && ok 'b2: original intacto' || fallo 'b2: original perdido'
    find contratos -type f -print0 | sort -z >"$TMP/b2-despues"
    cmp -s "$TMP/b2-antes" "$TMP/b2-despues" && ok 'b2: inventario intacto' || fallo 'b2: inventario cambio'
    igual "$(fila "$cedula")" 0 'b2: sin fila'
}
# c: alta valida conserva HTML y renombra borrador.
caso_c() {
    generar && subir && pedir 'Salario pactado [' '' && resto && pedir 'Ruta del PDF firmado (Enter = sin escaneo): ' '' || return 1
    inicio="$cursor"; ver "$inicio" 'EXITO: CONTRATO #' 'c: mensaje anterior' && ver "$inicio" 'Borrador marcado:' 'c: marcado' || return 1
    igual "$(fila "$cedula")" 1 'c: una fila'
    local html subido
    html="$(sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk '/Contrato generado: / {sub(/^.*Contrato generado: /, ""); print}' | tail -1)"
    subido="$(sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk '/Borrador marcado: / {sub(/^.*Borrador marcado: /, ""); print}' | tail -1)"
    [ -f "$html" ] && [ -f "$subido" ] && [ ! -e "${subido%.subido}.borrador" ] && ok 'c: archivos' || fallo 'c: archivos'
}
# d: un reintento con cedula corregida conserva el escaneo con el nombre correcto.
caso_d() {
    printf 'PDF de prueba\n' >"$TMP/firmado.pdf"
    fixture && generar && subir && pedir 'Salario pactado [' '' && resto && pedir 'Ruta del PDF firmado (Enter = sin escaneo): ' "$TMP/firmado.pdf" || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' 2 && pedir 'Cedula [' "$corregida" || return 1
    ver "$inicio" 'EXITO: CONTRATO #' 'd: corregido' || return 1
    igual "$(fila "$corregida")" 1 'd: una fila corregida'
    local documento anterior
    documento="$(N "SELECT RUTA_DOCUMENTO FROM CONTRATOS WHERE ID_CONTRATO>$base_id AND NOMBRE='ZZ FORMF3C CASO' AND CEDULA='$corregida';")" || return 1
    case "$documento" in contratos/firmados/FIRMADO_"$corregida"_2030-01-01*.pdf) ok 'd: nombre corregido';; *) fallo 'd: nombre incorrecto';; esac
    [ -f "$documento" ] && ok 'd: archivo existe' || fallo 'd: archivo no existe'
    anterior="$(find contratos/firmados -type f -name "FIRMADO_${cedula}_2030-01-01*.pdf" -print -quit)"
    [ -z "$anterior" ] && ok 'd: sin copia anterior' || fallo 'd: copia anterior permanece'
    [ -f "$TMP/firmado.pdf" ] && ok 'd: original intacto' || fallo 'd: original perdido'
}
for caso in a b b2 c d; do
    [ -z "${F3C_CASE:-}" ] || [ "$F3C_CASE" = "$caso" ] || continue
    "caso_$caso" || fallo "$caso: flujo incompleto"
    detener
    # Cada caso es independiente aun cuando se ejecutan todos juntos.
    M -e "DELETE FROM CONTRATOS WHERE ID_CONTRATO > $base_id AND NOMBRE LIKE 'ZZ FORMF3C%' AND CEDULA IN ('$cedula','$corregida');" >/dev/null || fallo "$caso: limpieza DB"
done
exit 0
