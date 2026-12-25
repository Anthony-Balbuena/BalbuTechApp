#!/usr/bin/env bash
# Topes de credito en la app (odd topes-credito, T2 / S5).
# Maneja la app real por FIFO, como db/test-credito-cobro-app.sh.
#
# Cubre:
#   a) Perfil de credito (Cotizar financiamiento, al guardar el perfil): muestra la
#      categoria, el tope y de donde sale ("de la categoria" o "manual: <motivo>").
#      Pendiente de T1: la lectura publica no devuelve categoria ni origen.
#   b) ADMIN y GERENTE ven "Fijar tope de credito del cliente": piden cliente, monto
#      y motivo obligatorio; la base guarda tope, motivo y empleado.
#   c) VENDEDOR no ve la opcion.
#   d) Monto sobre el techo general: error exacto de la base y nada cambia.
#   e) Con tope manual, "Se le puede fiar en total hasta" refleja ese tope, y guardar
#      el perfil no borra el tope manual.
#   f) Monto vacio = quitar: vuelve al tope de la categoria.
#
# Solo laboratorio: 127.0.0.1:3310 / BALBU_TECH_TEST_LAB. Uso:
#   set -a; . /home/balbuena/.local/share/balbutech-lab/credentials.env; set +a
#   BALBU_USER=<admin> BALBU_PASS=<clave del admin> bash db/test-topes-credito-app.sh
# Los usuarios GERENTE y VENDEDOR son fixtures ZZ TOPE con el mismo hash de clave que
# el admin (no se leen claves de otros archivos); el cliente y el perfil tambien son
# fixtures. Todo se borra al salir.
set -u
export BALBU_ALLOW_DEV_LOGIN=1

APP="${APP:-./output/app}"
LIMITE="${LIMITE:-180}"   # tope por sesion de la app (segundos)
DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3310}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST_LAB}"
if [ "$DB_HOST" != 127.0.0.1 ] || [ "$DB_PORT" != 3310 ] || [ "$DB_NAME" != BALBU_TECH_TEST_LAB ]; then
    echo 'NO correr: solo 127.0.0.1:3310/BALBU_TECH_TEST_LAB.' >&2; exit 2
fi
DB_ADMIN_USER="${DB_ADMIN_USER:?Falta DB_ADMIN_USER}"
DB_ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
ADMIN_USER="${BALBU_USER:?Falta BALBU_USER (admin)}"
ADMIN_PASS="${BALBU_PASS:?Falta BALBU_PASS (clave del admin)}"
# La app lee DB_* de su entorno (database.cpp); como las otras pruebas de app, usa la
# cuenta administrativa del laboratorio.
DB_USER="$DB_ADMIN_USER"; DB_PASSWORD="$DB_ADMIN_PASSWORD"
export DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD DB_ADMIN_USER DB_ADMIN_PASSWORD

cd "$(dirname "$0")/.." || exit 1
. db/lib-turno-prueba.sh || exit 1
if [ ! -x "$APP" ]; then
    echo "FALTA el binario $APP: corre 'bash build.sh' primero." >&2
    exit 1
fi
APP_ABS="$(pwd)/${APP#./}"

M() { MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@" 2>&1; }
N() { M -N -B -e "$1"; }

GER_USER=zz_tope_ger
VEN_USER=zz_tope_ven
CED_GER=00388800001
CED_VEN=00388800002
CED_CLI=00388800010
NOM_CLI='ZZ TOPE CLIENTE'
MOTIVO_GER='ZZ TOPE PRUEBA GERENTE'
MOTIVO_ADM='ZZ TOPE PRUEBA ADMIN'
FECHA_INICIO="$(date -d '-24 months' +%F)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/topes-app.XXXXXX")" || exit 1
APP_PID=""
fail=0
fallos=0

ok()    { echo "OK    $1"; }
fallo() { echo "FALLO $1: $2"; fail=1; fallos=$((fallos+1)); }
fatal() { echo "FALLO $1: $2" >&2; exit 1; }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3" "obtenido '$1', esperado '$2'"; fi; }

limpiar_db() {
    M --force >"$TMP/limpieza.txt" 2>&1 <<SQL
DELETE FROM SESIONES WHERE ID_USUARIO IN (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO IN ('$GER_USER', '$VEN_USER'));
DELETE FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE IN (SELECT ID_CLIENTE FROM CLIENTES WHERE NOMBRE = '$NOM_CLI');
DELETE FROM CLIENTES WHERE NOMBRE = '$NOM_CLI';
DELETE FROM TASAS_CREDITO WHERE ID_TASA = ${TASA_FIX:-0};
DELETE FROM USUARIOS WHERE USUARIO IN ('$GER_USER', '$VEN_USER');
DELETE FROM EMPLEADOS WHERE CEDULA IN ('$CED_GER', '$CED_VEN');
SQL
}

limpiar() {
    local rc=$? quedan
    trap - EXIT
    trap '' PIPE
    if [ -n "$APP_PID" ]; then exec 3>&- 2>/dev/null; kill "$APP_PID" 2>/dev/null; wait "$APP_PID" 2>/dev/null; fi
    limpiar_db || { echo 'FALLO limpieza de fixtures' >&2; fail=1; }
    turno_prueba_limpiar || { echo 'FALLO: no se pudo borrar el turno de prueba' >&2; fail=1; }
    quedan="$(N "SELECT (SELECT COUNT(*) FROM CLIENTES WHERE NOMBRE = '$NOM_CLI') + (SELECT COUNT(*) FROM USUARIOS WHERE USUARIO IN ('$GER_USER', '$VEN_USER')) + (SELECT COUNT(*) FROM EMPLEADOS WHERE CEDULA IN ('$CED_GER', '$CED_VEN'));")" || quedan=ERROR
    [ "$quedan" = 0 ] || { echo "FALLO: quedan fixtures: $quedan" >&2; fail=1; }
    # KEEP_TMP=1 deja la salida de las sesiones para diagnostico.
    if [ "${KEEP_TMP:-0}" = 1 ]; then echo "Salida de la app conservada en $TMP"; else rm -rf -- "$TMP"; fi
    echo "Resultado: $fallos fallo(s)"
    if [ "$fail" -ne 0 ] || [ "$rc" -ne 0 ]; then exit 1; fi
    exit 0
}
trap limpiar EXIT

# ---------------------------------------------------------------------------
# Escenario: empleados GERENTE y VENDEDOR (fixtures) con usuario, y un cliente sin perfil.
# ---------------------------------------------------------------------------
echo "--- 0. escenario ---"
limpiar_db || fatal "escenario" "no se pudo limpiar fixtures previas"
M -e "
INSERT INTO EMPLEADOS (NOMBRE, CEDULA, CARGO, SALARIO, TELEFONO, EMAIL, FECHA_INGRESO) VALUES
 ('ZZ TOPE GERENTE', '$CED_GER', 'QA', 1000, '8093880001', 'zz.tope.ger@correo.test', DATE_SUB(CURDATE(), INTERVAL 1 MONTH)),
 ('ZZ TOPE VENDEDOR', '$CED_VEN', 'QA', 1000, '8093880002', 'zz.tope.ven@correo.test', DATE_SUB(CURDATE(), INTERVAL 1 MONTH));
INSERT INTO USUARIOS (ID_EMPLEADO, ID_ROL, USUARIO, CONTRASENA, ESTADO, SALT_LOGIN, ITER_LOGIN, CLAVE_SERVIDOR)
SELECT E.ID_EMPLEADO, R.ID_ROL, '$GER_USER', A.CONTRASENA, 'ACTIVO', A.SALT_LOGIN, A.ITER_LOGIN, A.CLAVE_SERVIDOR
  FROM EMPLEADOS E JOIN ROLES R ON R.NOMBRE_ROL = 'GERENTE' JOIN USUARIOS A ON A.USUARIO = '$ADMIN_USER'
 WHERE E.CEDULA = '$CED_GER';
INSERT INTO USUARIOS (ID_EMPLEADO, ID_ROL, USUARIO, CONTRASENA, ESTADO, SALT_LOGIN, ITER_LOGIN, CLAVE_SERVIDOR)
SELECT E.ID_EMPLEADO, R.ID_ROL, '$VEN_USER', A.CONTRASENA, 'ACTIVO', A.SALT_LOGIN, A.ITER_LOGIN, A.CLAVE_SERVIDOR
  FROM EMPLEADOS E JOIN ROLES R ON R.NOMBRE_ROL = 'VENDEDOR' JOIN USUARIOS A ON A.USUARIO = '$ADMIN_USER'
 WHERE E.CEDULA = '$CED_VEN';
INSERT INTO CLIENTES (NOMBRE, CEDULA, TELEFONO, EMAIL) VALUES ('$NOM_CLI', '$CED_CLI', '8093880010', 'zz.tope.cli@correo.test');
-- Tasa base de la politica (la lab no la tiene): sin ella la app no muestra el monto.
-- Un trigger de TASAS_CREDITO lee POLITICAS_CREDITO: el id va en variable, no en INSERT..SELECT.
SET @pol = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1);
INSERT INTO TASAS_CREDITO (ID_POLITICA, ID_PROMOCION, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
VALUES (@pol, NULL, 1, NULL, 0, NULL, 12);
" >"$TMP/setup.txt" || fatal "escenario" "no se pudo armar el escenario (ver $TMP/setup.txt)"
GER_ID="$(N "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '$CED_GER';")"
VEN_ID="$(N "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '$CED_VEN';")"
ADM_ID="$(N "SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO = '$ADMIN_USER';")"
CLI_ID="$(N "SELECT ID_CLIENTE FROM CLIENTES WHERE NOMBRE = '$NOM_CLI';")"
TASA_FIX="$(N "SELECT MAX(ID_TASA) FROM TASAS_CREDITO WHERE ID_POLITICA IS NOT NULL AND ID_PROMOCION IS NULL;")"
[[ "$GER_ID$VEN_ID$ADM_ID$CLI_ID$TASA_FIX" =~ ^[0-9]+$ ]] || fatal "escenario" "identificadores no numericos (GER=$GER_ID VEN=$VEN_ID ADM=$ADM_ID CLI=$CLI_ID)"
turno_prueba_asegurar || fatal "escenario" "no se pudo asegurar un turno de caja de prueba"
ok "escenario armado (cliente #$CLI_ID, gerente #$GER_ID, vendedor #$VEN_ID)"

# ---------------------------------------------------------------------------
# Manejo de la app por FIFO (mismos helpers que test-credito-cobro-app.sh)
# ---------------------------------------------------------------------------
abrir_app() {  # abrir_app <salida> <usuario> <clave>
    local fifo="$1.fifo"
    rm -f "$fifo"; mkfifo "$fifo"
    ( exec timeout "$LIMITE" env BALBU_USER="$2" BALBU_PASS="$3" "$APP_ABS" <"$fifo" >"$1" 2>&1 ) &
    APP_PID=$!
    exec 3>"$fifo"
}
trap '' PIPE
escribir() { printf '%b' "$1" >&3 2>/dev/null || true; }
esperar() {
    for _ in $(seq 1 300); do
        grep -qF -- "$2" "$1" 2>/dev/null && return 0
        sleep 0.2
    done
    return 1
}
desplazamiento() { stat -c %s "$1"; }
# esperar_desde <salida> <desplazamiento> <a> [b]: imprime el texto (a o b) nuevo.
esperar_desde() {
    local tramo
    for _ in $(seq 1 300); do
        tramo="$(tail -c +$(( $2 + 1 )) "$1" 2>/dev/null)"
        if grep -qF -- "$3" <<<"$tramo"; then echo "$3"; return 0; fi
        if [ -n "${4:-}" ] && grep -qF -- "$4" <<<"$tramo"; then echo "$4"; return 0; fi
        sleep 0.2
    done
    return 1
}
esperar_opcion() {
    for _ in $(seq 1 300); do
        sed 's/\x1b\[[0-9;]*m//g' "$1" 2>/dev/null | grep -Eq -- "$2" && return 0
        sleep 0.2
    done
    return 1
}
numero_opcion() {
    sed 's/\x1b\[[0-9;]*m//g' "$1" | grep -E -- "^[0-9]+\. $2 *\$" | tail -1 | cut -d. -f1
}
cerrar_app() { exec 3>&- 2>/dev/null; kill "$APP_PID" 2>/dev/null; wait "$APP_PID" 2>/dev/null || true; APP_PID=""; }
# Entra al submenu de Ventas desde el menu principal.
ir_a_ventas() {
    local out="$1" n
    esperar_opcion "$out" '^[0-9]+\. Ventas *$' || return 1
    n="$(numero_opcion "$out" 'Ventas')"
    escribir "$n\n"
    esperar_opcion "$out" '^[0-9]+\. Volver al Menu Principal' || return 1
}
# Sesion nueva: login DEV y submenu de Ventas. OUT queda con la salida de la app.
entrar() {  # entrar <nombre> <usuario> <clave>
    OUT="$TMP/$1.txt"
    abrir_app "$OUT" "$2" "$3"
    esperar "$OUT" 'Presione Enter para continuar' || return 1
    escribir '\n'
    ir_a_ventas "$OUT"
}
# elegir_en_ventas <etiqueta>: elige una opcion del submenu de Ventas.
elegir_en_ventas() {
    esperar_opcion "$OUT" "^[0-9]+\\. $1 *\$" || return 1
    escribir "$(numero_opcion "$OUT" "$1")\n"
}
# marca: desplazamiento desde el que se buscan los avisos de la sesion actual.
# paso <aviso> <respuesta>: espera el aviso nuevo, deja la marca y responde.
paso() {
    esperar_desde "$OUT" "$marca" "$1" >/dev/null || { fallo "$1" "la app no mostro el aviso"; return 1; }
    marca="$(desplazamiento "$OUT")"
    escribir "$2\n"
}
# visto <desplazamiento> <texto>: el texto aparece despues de ese punto (sin colores).
visto() { tail -c +$(( $1 + 1 )) "$OUT" | sed 's/\x1b\[[0-9;]*m//g' | grep -qF -- "$2"; }
# Perfil de credito completo (para llegar a la cifra "Se le puede fiar") y cierre de la sesion.
# Con perfil existente pregunta si lo actualiza; sin perfil, lo pide completo.
guardar_perfil() {  # guardar_perfil <actualiza: s|n>
    paso 'ID cliente: ' "$CLI_ID"
    if [ "$1" = s ]; then
        paso 'Actualizar perfil? (s/n): ' s
    fi
    paso 'Ingreso neto mensual (RD$): ' 100000
    paso 'Fecha inicio laboral (AAAA-MM-DD): ' "$FECHA_INICIO"
    paso 'Guardar perfil? (s/n): ' s
    esperar_desde "$OUT" "$marca" 'Perfil de credito guardado.' >/dev/null || { fallo "perfil" "no se guardo el perfil"; return 1; }
    esperar_desde "$OUT" "$marca" 'Se le puede fiar en total hasta: RD$' 'No se puede calcular cuanto se le puede fiar' >/dev/null
}

# ---------------------------------------------------------------------------
# 1. VENDEDOR: no ve la opcion (c); guarda el perfil y ve categoria y monto (a, e base).
# ---------------------------------------------------------------------------
echo "--- 1. VENDEDOR ---"
entrar ven "$VEN_USER" "$ADMIN_PASS" || fatal "VENDEDOR" "no entro al submenu de Ventas (login o menu)"
visto 0 'Fijar tope de credito del cliente' \
    && fallo "c) VENDEDOR no ve la opcion" "aparece 'Fijar tope de credito del cliente'" \
    || ok "c) VENDEDOR no ve 'Fijar tope de credito del cliente'"
visto 0 'Cotizar financiamiento' || fatal "VENDEDOR" "no ve Cotizar financiamiento"
marca="$(desplazamiento "$OUT")"
elegir_en_ventas 'Cotizar financiamiento' || fatal "VENDEDOR" "no encuentra Cotizar financiamiento"
guardar_perfil n
if visto 0 'Se le puede fiar en total hasta: RD$60000.00'; then
    ok "e) sin tope manual, el monto respeta el tope de la categoria (RD\$60000.00)"
else
    fallo "e) sin tope manual" "no muestra 'Se le puede fiar en total hasta: RD\$60000.00'"
fi
if visto 0 'Categoria de credito: ESTANDAR' && visto 0 'Tope de credito: RD$60000.00 (de la categoria)'; then
    ok "a) perfil muestra categoria, tope y origen (categoria)"
else
    fallo "a) perfil de credito" "falta 'Categoria de credito: ESTANDAR' o 'Tope de credito: RD\$60000.00 (de la categoria)' (pendiente: T1 no expone categoria ni origen)"
fi
cerrar_app

# ---------------------------------------------------------------------------
# 2. GERENTE: ve la opcion (b); fija el tope; el perfil guardado conserva el tope (e).
# ---------------------------------------------------------------------------
echo "--- 2. GERENTE ---"
if entrar ger "$GER_USER" "$ADMIN_PASS"; then
    if visto 0 'Fijar tope de credito del cliente'; then
        ok "b) GERENTE ve 'Fijar tope de credito del cliente'"
        marca="$(desplazamiento "$OUT")"
        elegir_en_ventas 'Fijar tope de credito del cliente' || fatal "GERENTE" "no encuentra la opcion"
        paso 'ID cliente: ' "$CLI_ID"
        paso 'Tope manual en RD$ (Enter o 0 = quitar el tope manual): ' 25000
        paso 'Motivo del tope (obligatorio): ' "$MOTIVO_GER"
        if esperar_desde "$OUT" "$marca" 'Tope de credito fijado' >/dev/null; then ok "b) la app confirma el tope fijado"
        else fallo "b) confirmacion" "no aparece 'Tope de credito fijado'"; fi
        paso 'Presione Enter para volver' ''
        igual "$(N "SELECT CONCAT(IFNULL(TOPE_MANUAL, 'NULL'), '|', IFNULL(TOPE_MANUAL_MOTIVO, 'NULL'), '|', IFNULL(TOPE_MANUAL_EMPLEADO, 'NULL')) FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = $CLI_ID;")" \
              "25000.00|$MOTIVO_GER|$GER_ID" "b) la base guarda tope 25000.00, motivo y el gerente"
    else
        fallo "b) GERENTE" "no ve 'Fijar tope de credito del cliente'"
    fi
    marca="$(desplazamiento "$OUT")"
    marca="$(desplazamiento "$OUT")"
    elegir_en_ventas 'Cotizar financiamiento' || fallo "GERENTE" "no encuentra Cotizar financiamiento"
    guardar_perfil s
    if visto 0 'Se le puede fiar en total hasta: RD$25000.00'; then
        ok "e) con tope manual, 'Se le puede fiar' usa RD\$25000.00"
    else
        fallo "e) tope manual" "no muestra 'Se le puede fiar en total hasta: RD\$25000.00'"
    fi
    if visto 0 "Tope de credito: RD\$25000.00 (manual: $MOTIVO_GER)"; then
        ok "a) perfil muestra el tope manual y su motivo"
    else
        fallo "a) perfil de credito" "falta 'Tope de credito: RD\$25000.00 (manual: $MOTIVO_GER)' (pendiente: T1 no expone origen)"
    fi
    igual "$(N "SELECT CONCAT(IFNULL(TOPE_MANUAL, 'NULL'), '|', IFNULL(TOPE_MANUAL_MOTIVO, 'NULL'), '|', IFNULL(TOPE_MANUAL_EMPLEADO, 'NULL')) FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = $CLI_ID;")" \
          "25000.00|$MOTIVO_GER|$GER_ID" "e) guardar el perfil no cambia el tope manual"
    cerrar_app
else
    fallo "GERENTE" "no entro al submenu de Ventas (login o menu)"
fi

# ---------------------------------------------------------------------------
# 3. ADMIN: ve la opcion (b); monto sobre el techo (d); monto vacio quita el tope (f).
# ---------------------------------------------------------------------------
echo "--- 3. ADMIN ---"
if entrar adm "$ADMIN_USER" "$ADMIN_PASS"; then
    if visto 0 'Fijar tope de credito del cliente'; then
        ok "b) ADMIN ve 'Fijar tope de credito del cliente'"
        marca="$(desplazamiento "$OUT")"
        elegir_en_ventas 'Fijar tope de credito del cliente' || fatal "ADMIN" "no encuentra la opcion"
        paso 'ID cliente: ' "$CLI_ID"
        paso 'Tope manual en RD$ (Enter o 0 = quitar el tope manual): ' 150000
        paso 'Motivo del tope (obligatorio): ' "$MOTIVO_ADM"
        if esperar_desde "$OUT" "$marca" 'ERROR: EL TOPE MANUAL NO PUEDE SUPERAR EL LIMITE GENERAL DE CREDITO (RD$100000.00).' >/dev/null; then
            ok "d) la app muestra el error exacto de la base"
        else
            fallo "d) error del techo" "no aparece el error exacto de la base"
        fi
        if visto "$marca" 'Tope de credito fijado'; then
            fallo "d) sin cambios" "la app confirmo un tope por encima del techo"
        else
            ok "d) el tope por encima del techo no se confirma"
        fi
        paso 'Presione Enter para volver' ''
        igual "$(N "SELECT CONCAT(IFNULL(TOPE_MANUAL, 'NULL'), '|', IFNULL(TOPE_MANUAL_MOTIVO, 'NULL'), '|', IFNULL(TOPE_MANUAL_EMPLEADO, 'NULL')) FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = $CLI_ID;")" \
              "25000.00|$MOTIVO_GER|$GER_ID" "d) el tope rechazado no cambia lo guardado"
        marca="$(desplazamiento "$OUT")"
        elegir_en_ventas 'Fijar tope de credito del cliente' || fatal "ADMIN" "no encuentra la opcion (2)"
        paso 'ID cliente: ' "$CLI_ID"
        paso 'Tope manual en RD$ (Enter o 0 = quitar el tope manual): ' ''
        paso 'Motivo del tope (obligatorio): ' "$MOTIVO_ADM"
        if esperar_desde "$OUT" "$marca" 'Tope manual quitado' >/dev/null; then ok "f) la app confirma que quito el tope manual"
        else fallo "f) quitar" "no aparece 'Tope manual quitado'"; fi
        paso 'Presione Enter para volver' ''
        igual "$(N "SELECT CONCAT(IFNULL(TOPE_MANUAL, 'NULL'), '|', IFNULL(TOPE_MANUAL_MOTIVO, 'NULL'), '|', IFNULL(TOPE_MANUAL_EMPLEADO, 'NULL')) FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = $CLI_ID;")" \
              "NULL|$MOTIVO_ADM|$ADM_ID" "f) quitar deja el tope manual NULL con motivo y admin"
    else
        fallo "b) ADMIN" "no ve 'Fijar tope de credito del cliente'"
    fi
    cerrar_app
else
    fallo "ADMIN" "no entro al submenu de Ventas (login o menu)"
fi

echo "Nota QA: se conservan auditoria/login; los fixtures ZZ TOPE se borran al salir."
exit 0
