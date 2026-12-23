#!/usr/bin/env bash
# F3/S1-S2: recursos humanos por la interfaz publica.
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
case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO correr: base no es de prueba autorizada ($DB_NAME)." >&2; exit 2 ;;
esac
cd "$(dirname "$0")/.." || exit 1
[ -x "$APP" ] || { echo "FALTA el binario $APP" >&2; exit 1; }
case "$APP" in /*) APP_ABS="$APP" ;; *) APP_ABS="$(pwd)/${APP#./}" ;; esac
M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@"; }
N() { M -N -B -e "$1"; }
# Las solicitudes propias usan el empleado del usuario de laboratorio.
emp_sesion="$(N "SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO='$BALBU_USER';")" || exit 1
[[ "$emp_sesion" =~ ^[1-9][0-9]*$ ]] || { echo 'NO correr: usuario sin empleado.' >&2; exit 2; }
anio="$(N 'SELECT YEAR(CURDATE())+1;')" || exit 1
[[ "$anio" =~ ^[0-9]{4}$ ]] || exit 1
sufijo="$(printf '%08d' "$$")"
# Limites y conteos anteriores a cualquier fixture, incluida la bitacora.
baselines="$(N "SELECT (SELECT COALESCE(MAX(ID_VACACION),0) FROM VACACIONES_EMPLEADOS), (SELECT COUNT(*) FROM VACACIONES_EMPLEADOS), (SELECT COALESCE(MAX(ID_PERMISO),0) FROM PERMISOS_EMPLEADOS), (SELECT COUNT(*) FROM PERMISOS_EMPLEADOS), (SELECT COALESCE(MAX(ID_BONO),0) FROM BONOS_EMPLEADOS), (SELECT COUNT(*) FROM BONOS_EMPLEADOS), (SELECT COALESCE(MAX(ID_LOG),0) FROM LOG_AUDITORIA_PERMISOS), (SELECT COUNT(*) FROM LOG_AUDITORIA_PERMISOS), (SELECT COALESCE(MAX(ID_EMPLEADO),0) FROM EMPLEADOS), (SELECT COUNT(*) FROM EMPLEADOS);")" || exit 1
IFS=$'\t' read -r base_vac count_vac base_perm count_perm base_bono count_bono base_log count_log base_emp count_emp <<<"$baselines"
for numero in "$base_vac" "$count_vac" "$base_perm" "$count_perm" "$base_bono" "$count_bono" "$base_log" "$count_log" "$base_emp" "$count_emp"; do
    [[ "$numero" =~ ^[0-9]+$ ]] || { echo 'NO correr: baselines invalidos.' >&2; exit 1; }
done
colisiones="$(N "SELECT (SELECT COUNT(*) FROM EMPLEADOS WHERE CEDULA='F3${sufijo}' OR EMAIL='f3${sufijo}@form.test') + (SELECT COUNT(*) FROM CONTRATOS WHERE CEDULA='F3${sufijo}');")" || exit 1
[ "$colisiones" = 0 ] || { echo 'NO correr: identificadores ocupados.' >&2; exit 2; }
# Se reservan fechas concretas; no se tocan filas anteriores.
ocupado="$(N "SELECT (SELECT COUNT(*) FROM EMPLEADOS WHERE NOMBRE LIKE 'ZZ FORMF3%') + (SELECT COUNT(*) FROM VACACIONES_EMPLEADOS WHERE ID_EMPLEADO=$emp_sesion AND FECHA_INICIO IN ('$anio-01-02','$anio-01-05','$anio-01-10','$anio-01-11','$anio-01-20','$anio-01-24','$anio-01-25','$anio-01-26','$anio-01-27')) + (SELECT COUNT(*) FROM PERMISOS_EMPLEADOS WHERE DESCRIPCION LIKE 'ZZ FORMF3%');")" || exit 1
[ "$ocupado" = 0 ] || { echo 'NO correr: marcas o fechas reservadas ocupadas.' >&2; exit 2; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/formularios-f3-app.XXXXXX")" || exit 1
APP_PID=""
fail=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fail=$((fail+1)); }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3 (obtenido '$1', esperado '$2')"; fi; }
detener() {
    exec 3>&- || true
    if [ -n "$APP_PID" ]; then kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; APP_PID=""; fi
}
limpiar_db() {
    # El conjunto de permisos se materializa antes de borrarlos, para localizar
    # sus logs ALTA y sus logs BAJA (estos ultimos pierden ID_PERMISO).
    M -e "START TRANSACTION;
          CREATE TEMPORARY TABLE f3_permisos AS
            SELECT ID_PERMISO, ID_EMPLEADO, TIPO_PERMISO FROM PERMISOS_EMPLEADOS
            WHERE ID_PERMISO > $base_perm AND ID_EMPLEADO=$emp_sesion AND DESCRIPCION LIKE 'ZZ FORMF3%';
          DELETE L FROM LOG_AUDITORIA_PERMISOS L JOIN f3_permisos P ON P.ID_PERMISO=L.ID_PERMISO
            WHERE L.ID_LOG > $base_log;
          SET @f3_log_antes_baja = (SELECT COALESCE(MAX(ID_LOG),0) FROM LOG_AUDITORIA_PERMISOS);
          DELETE P FROM PERMISOS_EMPLEADOS P JOIN f3_permisos F ON F.ID_PERMISO=P.ID_PERMISO
            WHERE P.ID_PERMISO > $base_perm;
          DELETE L FROM LOG_AUDITORIA_PERMISOS L JOIN f3_permisos F
            ON F.ID_EMPLEADO=L.ID_EMPLEADO AND F.TIPO_PERMISO=L.TIPO_PERMISO
            WHERE L.ID_LOG > $base_log AND L.ID_LOG > @f3_log_antes_baja
              AND L.ID_PERMISO IS NULL AND L.ACCION='BAJA' AND L.ID_USUARIO_ADMIN IS NULL;
          DELETE FROM VACACIONES_EMPLEADOS WHERE ID_VACACION > $base_vac AND ID_EMPLEADO=$emp_sesion
            AND FECHA_INICIO IN ('$anio-01-02','$anio-01-05','$anio-01-10','$anio-01-11','$anio-01-20','$anio-01-24','$anio-01-25','$anio-01-26','$anio-01-27');
          DELETE B FROM BONOS_EMPLEADOS B JOIN EMPLEADOS E ON E.ID_EMPLEADO=B.ID_EMPLEADO
            WHERE B.ID_BONO > $base_bono AND E.ID_EMPLEADO > $base_emp
              AND E.NOMBRE='ZZ FORMF3 EMP' AND B.DESCRIPCION LIKE 'ZZ FORMF3%';
          DELETE FROM EMPLEADOS WHERE ID_EMPLEADO > $base_emp AND NOMBRE='ZZ FORMF3 EMP' AND CEDULA='F3${sufijo}';
          COMMIT;"
}
limpiar() {
    local rc=$? actuales av ap ab al ae
    trap - EXIT
    detener
    limpiar_db >/dev/null || fallo 'limpieza de registros ZZ FORMF3'
    actuales="$(N "SELECT (SELECT COUNT(*) FROM VACACIONES_EMPLEADOS), (SELECT COUNT(*) FROM PERMISOS_EMPLEADOS), (SELECT COUNT(*) FROM BONOS_EMPLEADOS), (SELECT COUNT(*) FROM LOG_AUDITORIA_PERMISOS), (SELECT COUNT(*) FROM EMPLEADOS);")" || actuales=ERROR
    IFS=$'\t' read -r av ap ab al ae <<<"$actuales"
    igual "${av:-ERROR}" "$count_vac" 'conteo vacaciones restaurado'
    igual "${ap:-ERROR}" "$count_perm" 'conteo permisos restaurado'
    igual "${ab:-ERROR}" "$count_bono" 'conteo bonos restaurado'
    igual "${al:-ERROR}" "$count_log" 'conteo auditoria permisos restaurado'
    igual "${ae:-ERROR}" "$count_emp" 'conteo empleados restaurado'
    rm -rf "$TMP"
    if [ "$rc" -ne 0 ] && [ "$fail" -eq 0 ]; then fallo 'ejecucion interrumpida'; fi
    if [ "$fail" -eq 0 ]; then echo 'Resultado: todo OK'; exit 0; fi
    echo "Resultado: $fail fallo(s)"; exit 1
}
trap limpiar EXIT
trap '' PIPE
escribir() { printf '%s\n' "$1" >&3 2>/dev/null; }
pos() { stat -c %s "$TMP/out"; }
esperar_desde() {
    local i tramo
    for ((i=0;i<150;i++)); do
        tramo="$(tail -c +$(($1+1)) "$TMP/out" 2>/dev/null)"
        grep -Fq -- "$2" <<<"$tramo" && return 0
        sleep 0.2
    done
    return 1
}
opcion() { sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk -v etiqueta="$1" 'match($0,/^[0-9]+[.] /) { s=substr($0,RLENGTH+1); sub(/ *$/, "", s); if(s==etiqueta) n=substr($0,1,RLENGTH-2) } END {print n}'; }
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || { fallo "opcion $1"; return 1; }; cursor="$(pos)"; escribir "$n"; }
pedir() {
    local prompt="$1" valor="$2"
    esperar_desde "$cursor" "$prompt" || { fallo "no aparecio $prompt"; return 1; }
    cursor="$(pos)"; escribir "$valor"
}
ver() { esperar_desde "$1" "$2" && ok "$3" || { fallo "$3"; return 1; }; }
seleccionar_id() {
    local id="$1" prompt="$2" i tramo
    for ((i=0;i<150;i++)); do
        tramo="$(tail -c +$((cursor+1)) "$TMP/out" 2>/dev/null)"
        if grep -Fq "$prompt" <<<"$tramo"; then cursor="$(pos)"; escribir "$id"; return 0; fi
        if grep -Fq '[Enter] continuar' <<<"$tramo" && grep -Fq 'Opcion: ' <<<"$tramo"; then
            cursor="$(pos)"; escribir ''; pedir "$prompt" "$id"; return $?
        fi
        sleep 0.2
    done
    fallo "no aparecio seleccion $prompt"; return 1
}
volver() {
    esperar_desde "$cursor" 'Presione Enter para volver' || { fallo 'pausa de pantalla'; return 1; }
    cursor="$(pos)"; escribir ''
    esperar_desde "$cursor" "$1" || { fallo "menu $1"; return 1; }
}
# Cada caso arranca una app y entra desde su propio menu principal.
iniciar() {
    local modulo="$1" entrada="$2"
    detener
    : >"$TMP/out"
    [ -p "$TMP/in" ] || mkfifo "$TMP/in" || { fallo 'crear fifo'; return 1; }
    ( timeout "$LIMITE" "$APP_ABS" <"$TMP/in" >"$TMP/out" 2>&1 ) &
    APP_PID=$!
    exec 3>"$TMP/in"
    esperar_desde 0 'Presione Enter para continuar' || { fallo 'login'; return 1; }
    cursor="$(pos)"; escribir ''
    esperar_desde "$cursor" "$modulo" && ir "$modulo" && esperar_desde "$cursor" "$entrada" || { fallo "menu $modulo"; return 1; }
}

fixture_emp() {
    if [ -n "${emp:-}" ]; then return 0; fi
    M -e "INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO) VALUES ('ZZ FORMF3 EMP','F3${sufijo}','CAJERO',1000,'F3${sufijo}','f3${sufijo}@form.test',CURRENT_DATE);" || { fallo 'fixture empleado'; return 1; }
    emp="$(N "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE ID_EMPLEADO>$base_emp AND NOMBRE='ZZ FORMF3 EMP' AND CEDULA='F3${sufijo}';")" || return 1
    [[ "$emp" =~ ^[1-9][0-9]*$ ]] || { fallo 'id empleado fixture'; return 1; }
}
vac_inicio() { iniciar 'Mis vacaciones' 'Nueva solicitud' && ir 'Nueva solicitud'; }
perm_inicio() { iniciar 'Mis permisos' 'Nueva solicitud' && ir 'Nueva solicitud'; }
bono_inicio() { iniciar Empleados 'Gestionar bonos' && ir 'Gestionar bonos' && esperar_desde "$cursor" 'Registrar bono' && ir 'Registrar bono'; }
fechas() { pedir 'Fecha de inicio (YYYY-MM-DD): ' "$1" && pedir 'Fecha de fin (YYYY-MM-DD): ' "$2"; }
vac_fila() { N "SELECT COUNT(*) FROM VACACIONES_EMPLEADOS WHERE ID_VACACION>$base_vac AND ID_EMPLEADO=$emp_sesion AND FECHA_INICIO='$1' AND FECHA_FIN='$2';"; }
perm_fila() { N "SELECT COUNT(*) FROM PERMISOS_EMPLEADOS WHERE ID_PERMISO>$base_perm AND ID_EMPLEADO=$emp_sesion AND DESCRIPCION='$1' AND FECHA_INICIO='$2' AND FECHA_FIN='$3';"; }
bono_fila() { N "SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE ID_BONO>$base_bono AND ID_EMPLEADO=$emp AND DESCRIPCION='$1' AND FECHA='$2' AND MONTO=123.00;"; }
bono_datos() {
    pedir 'ID del empleado (0 = volver): ' "$emp" && pedir 'Tipo de bono (1-3): ' 3 &&
    pedir 'Monto (mayor a 0, maximo 100000): ' 123 &&
    pedir 'Fecha (YYYY-MM-DD, hasta 60 dias atras): ' "$1" && pedir 'Descripcion (opcional): ' "$2"
}
# a: fecha invalida.
caso_a() {
    vac_inicio || return 1
    inicio="$cursor"; pedir 'Fecha de inicio (YYYY-MM-DD): ' '2026-13-40' || return 1
    ver "$inicio" '[!] Fecha invalida. Use YYYY-MM-DD.' 'a: fecha invalida' || return 1
    fechas "$anio-01-02" "$anio-01-02" || return 1
    ver "$inicio" 'EXITO:' 'a: exito' || return 1
    igual "$(vac_fila "$anio-01-02" "$anio-01-02")" 1 'a: fila'
}
# b: orden de fechas.
caso_b() {
    vac_inicio || return 1
    inicio="$cursor"; fechas "$anio-01-05" "$anio-01-04" || return 1
    ver "$inicio" '[!] La fecha de fin no puede ser menor a la de inicio.' 'b: orden' || return 1
    pedir 'Fecha de fin (YYYY-MM-DD): ' "$anio-01-05" || return 1
    ver "$inicio" 'EXITO:' 'b: exito' || return 1
    igual "$(vac_fila "$anio-01-05" "$anio-01-05")" 1 'b: fila'
}
# c: solapamiento, correccion y cancelacion.
caso_c() {
    M -e "INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO,FECHA_INICIO,FECHA_FIN) VALUES ($emp_sesion,'$anio-01-10','$anio-01-10');" || { fallo 'c: fixture'; return 1; }
    vac_inicio && fechas "$anio-01-10" "$anio-01-11" || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' 1 && pedir 'Fecha de inicio (YYYY-MM-DD): ' "$anio-01-11" || return 1
    ver "$inicio" 'EXITO:' 'c: corregida' || return 1
    igual "$(vac_fila "$anio-01-11" "$anio-01-11")" 1 'c: fin conservado'
    volver 'Nueva solicitud' && ir 'Nueva solicitud' && fechas "$anio-01-10" "$anio-01-10" || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' '' || return 1
    ver "$inicio" 'Solicitud no guardada.' 'c: cancelacion' || return 1
    igual "$(vac_fila "$anio-01-10" "$anio-01-10")" 1 'c: solo fixture'
}
# d: fecha invalida en permiso.
caso_d() {
    perm_inicio && pedir 'Tipo de permiso: ' 1 || return 1
    inicio="$cursor"; pedir 'Fecha de inicio (YYYY-MM-DD): ' '2026-13-40' || return 1
    ver "$inicio" '[!] Fecha invalida. Use YYYY-MM-DD.' 'd: fecha invalida' || return 1
    fechas "$anio-02-03" "$anio-02-03" && pedir 'Descripcion (opcional): ' 'ZZ FORMF3 D' || return 1
    ver "$inicio" 'EXITO: SOLICITUD DE PERMISO CREADA PARA' 'd: exito' || return 1
    igual "$(perm_fila 'ZZ FORMF3 D' "$anio-02-03" "$anio-02-03")" 1 'd: fila'
}
# e: regla del servidor, correccion y cancelacion.
caso_e() {
    fixture_emp && bono_inicio && bono_datos '2000-01-01' 'ZZ FORMF3 E' || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' 4 && pedir 'Fecha (YYYY-MM-DD, hasta 60 dias atras): ' "$anio-03-02" || return 1
    ver "$inicio" 'EXITO: BONO DE $' 'e: corregido' || return 1
    igual "$(bono_fila 'ZZ FORMF3 E' "$anio-03-02")" 1 'e: fila'
    volver 'Registrar bono' && ir 'Registrar bono' && bono_datos '2000-01-01' 'ZZ FORMF3 E CANCEL' || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' '' || return 1
    ver "$inicio" 'Bono no guardado.' 'e: cancelacion' || return 1
    igual "$(N "SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE ID_BONO>$base_bono AND DESCRIPCION='ZZ FORMF3 E CANCEL';")" 0 'e: sin fila'
}
# f: tres altas validas anteriores.
caso_f() {
    fixture_emp && vac_inicio && fechas "$anio-01-20" "$anio-01-20" || return 1
    inicio="$cursor"; ver "$inicio" 'EXITO:' 'f: vacaciones' || return 1
    igual "$(vac_fila "$anio-01-20" "$anio-01-20")" 1 'f: fila vacaciones'
    perm_inicio && pedir 'Tipo de permiso: ' 2 && fechas "$anio-02-20" "$anio-02-20" && pedir 'Descripcion (opcional): ' 'ZZ FORMF3 F' || return 1
    inicio="$cursor"; ver "$inicio" 'EXITO: SOLICITUD DE PERMISO CREADA PARA' 'f: permiso' || return 1
    igual "$(perm_fila 'ZZ FORMF3 F' "$anio-02-20" "$anio-02-20")" 1 'f: fila permiso'
    bono_inicio && bono_datos "$anio-03-20" 'ZZ FORMF3 F' || return 1
    inicio="$cursor"; ver "$inicio" 'EXITO: BONO DE $' 'f: bono' || return 1
    igual "$(bono_fila 'ZZ FORMF3 F' "$anio-03-20")" 1 'f: fila bono'
}
# g: corregir inicio, con y sin necesidad de volver a pedir fin.
caso_g() {
    M -e "INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO,FECHA_INICIO,FECHA_FIN) VALUES ($emp_sesion,'$anio-01-24','$anio-01-24');" || { fallo 'g: fixture'; return 1; }
    vac_inicio && fechas "$anio-01-24" "$anio-01-24" || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' 1 && pedir 'Fecha de inicio (YYYY-MM-DD): ' "$anio-01-25" || return 1
    ver "$inicio" '[!] La fecha de fin no puede ser menor a la de inicio.' 'g: orden tras corregir inicio' || return 1
    pedir 'Fecha de fin (YYYY-MM-DD): ' "$anio-01-26" || return 1
    ver "$inicio" 'EXITO:' 'g: fin nuevo' || return 1
    igual "$(vac_fila "$anio-01-25" "$anio-01-26")" 1 'g: fila con fin nuevo'
    volver 'Nueva solicitud' && ir 'Nueva solicitud' && fechas "$anio-01-24" "$anio-01-27" || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' 1 && pedir 'Fecha de inicio (YYYY-MM-DD): ' "$anio-01-27" || return 1
    ver "$inicio" 'EXITO:' 'g: fin conservado' || return 1
    igual "$(vac_fila "$anio-01-27" "$anio-01-27")" 1 'g: fila con fin conservado'
}
for caso in a b c d e f g; do
    [ -z "${F3_CASE:-}" ] || [ "$F3_CASE" = "$caso" ] || continue
    "caso_$caso" || fallo "$caso: flujo incompleto"
    detener
done
exit 0
