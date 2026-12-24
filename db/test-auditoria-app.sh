#!/usr/bin/env bash
# B1: consultas de auditoria por la interfaz; solo bases de prueba.
set -u
APP="${APP:-./output/app}"
LIMITE="${LIMITE:-180}"
DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_ADMIN_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
BALBU_USER="${BALBU_USER:?Falta BALBU_USER}"
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS}"
export DB_HOST DB_PORT DB_NAME DB_ADMIN_USER DB_ADMIN_PASSWORD BALBU_USER BALBU_PASS BALBU_ALLOW_DEV_LOGIN=1
case "$DB_NAME" in BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;; *) echo "NO correr: base no autorizada ($DB_NAME)" >&2; exit 2;; esac
cd "$(dirname "$0")/.." || exit 1
[ -x "$APP" ] || { echo "FALTA el binario $APP" >&2; exit 1; }
case "$APP" in /*) ;; *) APP="$(pwd)/${APP#./}";; esac
M() { MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --database="$DB_NAME" "$@"; }
N() { M -N -B -e "$1"; }
# No tocar triggers ni filas preexistentes si hay guardas de borrado: el helper
# debe capturarlas completamente antes de cualquier DROP.
source db/lib-triggers-prueba.sh
TMP="$(mktemp -d "${TMPDIR:-/tmp}/auditoria-app.XXXXXX")" || exit 1
fail=0
pid=''
marca="B1_$$_${RANDOM}"
aid=''; lid=''; con_fixture=''; antes=''
fallo() { echo "FALLO: $1" >&2; fail=$((fail+1)); }
limpiar() {
    local rc=$? nombres nombre
    trap - EXIT
    exec 3>&- || true
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
    if [ -n "$aid" ] || [ -n "$lid" ]; then
        nombres="$(N "SELECT TRIGGER_NAME FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA=DATABASE() AND EVENT_OBJECT_TABLE IN ('AUDITORIA_SISTEMA','LOG_USUARIOS') AND EVENT_MANIPULATION='DELETE' ORDER BY ACTION_ORDER;")" || { fallo 'consultar guardas'; nombres='ERROR'; }
        if [ "$nombres" != ERROR ]; then
            if [ -n "$nombres" ]; then
                mapfile -t lista <<<"$nombres"
                if triggers_guardar "${lista[@]}"; then
                    for nombre in "${lista[@]}"; do M -e "DROP TRIGGER \`$nombre\`;" || fallo "desactivar $nombre"; done
                else fallo 'guardar guardas'; nombres=ERROR; fi
            fi
            if [ "$nombres" != ERROR ]; then
                [ -z "$aid" ] || M -e "DELETE FROM AUDITORIA_SISTEMA WHERE ID_AUDITORIA=$aid AND TABLA_AFECTADA='$marca';" || fallo 'limpiar auditoria propia'
                [ -z "$lid" ] || M -e "DELETE FROM LOG_USUARIOS WHERE ID_LOG=$lid AND ACCION='$marca';" || fallo 'limpiar log propio'
                if [ -n "$nombres" ]; then triggers_restaurar && triggers_limpiar_tmp || fallo 'restaurar guardas'; fi
                if [ -n "$con_fixture" ]; then
                    despues="$(N 'SELECT (SELECT COUNT(*) FROM AUDITORIA_SISTEMA),(SELECT COUNT(*) FROM LOG_USUARIOS);')" || { fallo 'conteos tras limpieza'; despues=ERROR; }
                    [ "$despues" = "$antes" ] || fallo "conteos tras limpieza ($antes -> $despues)"
                fi
            fi
        fi
    fi
    rm -rf "$TMP"
    if [ "$rc" -ne 0 ] && [ "$fail" -eq 0 ]; then fallo 'ejecucion interrumpida'; fi
    echo "Resultado: $fail fallo(s)"
    [ "$fail" -eq 0 ]
}
trap limpiar EXIT
trap '' PIPE
antes="$(N 'SELECT (SELECT COUNT(*) FROM AUDITORIA_SISTEMA),(SELECT COUNT(*) FROM LOG_USUARIOS);')" || { fallo 'conteos iniciales'; exit 1; }
M -e "INSERT INTO AUDITORIA_SISTEMA (TABLA_AFECTADA,ID_REGISTRO_AFECTADO,ACCION,USUARIO_SISTEMA) VALUES ('$marca',987654321,'INSERT','$marca');" || { fallo 'insertar auditoria'; exit 1; }
aid="$(N "SELECT ID_AUDITORIA FROM AUDITORIA_SISTEMA WHERE TABLA_AFECTADA='$marca' AND ID_REGISTRO_AFECTADO=987654321;")" || { fallo 'identificar auditoria'; exit 1; }
M -e "INSERT INTO LOG_USUARIOS (ACCION,VALOR_NUEVO) VALUES ('$marca','$marca');" || { fallo 'insertar log'; exit 1; }
lid="$(N "SELECT ID_LOG FROM LOG_USUARIOS WHERE ACCION='$marca';")" || { fallo 'identificar log'; exit 1; }
[[ "$aid" =~ ^[0-9]+$ && "$lid" =~ ^[0-9]+$ ]] || { fallo 'identificadores invalidos'; exit 1; }
con_fixture="$(N 'SELECT (SELECT COUNT(*) FROM AUDITORIA_SISTEMA),(SELECT COUNT(*) FROM LOG_USUARIOS);')" || { fallo 'conteos fixture'; exit 1; }
pos() { stat -c %s "$TMP/out"; }
esperar() { local i; for ((i=0;i<150;i++)); do tail -c +$(($1+1)) "$TMP/out" | grep -Fq "$2" && return 0; sleep .2; done; fallo "no aparecio $2"; return 1; }
escribir() { printf '%s\n' "$1" >&3; }
opcion() { sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk -v e="$1" 'match($0,/^[0-9]+[.] /) { s=substr($0,RLENGTH+1); sub(/ *$/, "", s); if(s==e) n=substr($0,1,RLENGTH-2) } END {print n}'; }
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || { fallo "falta opcion $1"; return 1; }; cursor="$(pos)"; escribir "$n"; }
continuar_lista() {
    local inicio="$1" siguiente="$2" i tramo
    for ((i=0;i<150;i++)); do
        tramo="$(tail -c +$((inicio+1)) "$TMP/out")"
        if grep -Fq "$siguiente" <<<"$tramo"; then return 0; fi
        if grep -Fq '[Enter] continuar' <<<"$tramo" && grep -Fq 'Opcion:' <<<"$tramo"; then escribir ''; return 0; fi
        sleep .2
    done
    fallo "no aparecio paginacion o $siguiente"; return 1
}
mkfifo "$TMP/in" || { fallo fifo; exit 1; }
( timeout "$LIMITE" "$APP" <"$TMP/in" >"$TMP/out" 2>&1 ) & pid=$!
exec 3>"$TMP/in"
esperar 0 'Presione Enter para continuar' || exit 1
cursor="$(pos)"; escribir ''
esperar "$cursor" 'Accesos' && ir 'Accesos' && esperar "$cursor" 'Auditoria del sistema' || exit 1
ir 'Auditoria del sistema' || exit 1
inicio="$cursor"
for texto in 'ultimos 500 registros' FECHA_HORA TABLA_AFECTADA ACCION ID_REGISTRO_AFECTADO USUARIO_SISTEMA "$marca"; do esperar "$inicio" "$texto" || exit 1; done
# Si hay varias paginas, continuar antes de solicitar historial.
continuar_lista "$inicio" 'Tabla para consultar historial' || exit 1
esperar "$inicio" 'Tabla para consultar historial' || exit 1
cursor="$(pos)"; escribir "$marca"; esperar "$cursor" 'ID del registro:' || exit 1
cursor="$(pos)"; escribir 987654321
for texto in 'HISTORIAL DEL REGISTRO' VALOR_ANTERIOR VALOR_NUEVO "$marca"; do esperar "$cursor" "$texto" || exit 1; done
esperar "$cursor" 'Presione Enter para volver' || exit 1
cursor="$(pos)"; escribir ''; esperar "$cursor" 'Log de usuarios' || exit 1
ir 'Log de usuarios' || exit 1
inicio="$cursor"
for texto in 'ultimos 100 registros' ID_LOG USUARIO_AFECTADO ACCION VALOR_NUEVO FECHA_CAMBIO "$marca"; do esperar "$inicio" "$texto" || exit 1; done
continuar_lista "$inicio" 'Presione Enter para volver' || exit 1
esperar "$inicio" 'Presione Enter para volver' || exit 1
final="$(N 'SELECT (SELECT COUNT(*) FROM AUDITORIA_SISTEMA),(SELECT COUNT(*) FROM LOG_USUARIOS);')" || { fallo 'conteos finales'; exit 1; }
[ "$final" = "$con_fixture" ] || fallo "las pantallas modificaron conteos ($antes -> $con_fixture -> $final)"
exit 0
