#!/usr/bin/env bash
# Reglas de credito en la app (odd reglas-credito, T2 / S6).
# Maneja la app real por FIFO, como db/test-topes-credito-app.sh.
#
# Cubre:
#   a) VENDEDOR no ve "Reglas de credito"; GERENTE si.
#   b) "Ver politica vigente": politica y tasas (vacia en la lab) con sus valores.
#   c) "Editar borrador" crea el borrador; arranca con aumento 0 (S4).
#   d) "Cambiar valores de la politica" cambia la mora del borrador; la vigente no cambia.
#   e) "Agregar tasa": rangos en forma humana (inclusivos); solape y CHECK con el mensaje
#      exacto de la base.
#   f) "Borrar tasa" y "Cambiar tasa".
#   g) "Validar" con la lista exacta de huecos; "Publicar" rechazado con el conteo y la lista.
#      (R3-001: "sin huecos" solo con VALIDO; la base siempre devuelve fila, no hay caso observable.)
#   h) Con la tabla completa, "Publicar" (con confirmacion) vuelve vigente la politica nueva.
#   i) "Descartar" (con confirmacion) borra el borrador.
#   j) R1-001 (T3): publicar con un error ajeno a la tabla invalida (el borrador desaparecio): el
#      mensaje de la base tal cual, sin lista de huecos ni segundo error de validar; vuelve al menu.
#   k) La lab queda como estaba: sin borrador, sin politica publicada por la prueba.
#   l) (T2 techo-credito, S2) Cambiar el limite general (LIMITE_CLIENTE): muestra antes -> despues y
#      pide confirmar; "n" deja el borrador igual; "s" lo guarda; sin cambio no hay confirmacion.
#   m) (T2 capacidad-credito, S3/S4) Capacidad de pago (CAPACIDAD_PCT): la vista la muestra; "Cambiar
#      valores" la pide con antes -> despues y confirmacion propia ("n" no llama a la base; "s" guarda);
#      sin cambio no pregunta; 0 y 101 muestran el mensaje de la base tal cual y no guardan; limite y
#      capacidad juntos piden una confirmacion cada uno; h) publicar lleva la capacidad del borrador.
#
# Solo laboratorio: 127.0.0.1:3310 / BALBU_TECH_TEST_LAB. Uso:
#   set -a; . /home/balbuena/.local/share/balbutech-lab/credentials.env; set +a
#   BALBU_USER=<admin> BALBU_PASS=<clave del admin> bash db/test-reglas-credito-app.sh
# Los usuarios GERENTE y VENDEDOR son fixtures ZZ REGLAS con el mismo hash de clave que el
# admin (no se leen claves de otros archivos) y se borran al salir.
set -u
export BALBU_ALLOW_DEV_LOGIN=1

APP="${APP:-./output/app}"
LIMITE="${LIMITE:-300}"   # tope por sesion de la app (segundos)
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
if [ ! -x "$APP" ]; then
    echo "FALTA el binario $APP: corre 'bash build.sh' primero." >&2
    exit 1
fi
APP_ABS="$(pwd)/${APP#./}"

M() { MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@" 2>&1; }
N() { M -N -B -e "$1"; }

GER_USER=zz_regl_ger
VEN_USER=zz_regl_ven
CED_GER=00388800021
CED_VEN=00388800022
TMP="$(mktemp -d "${TMPDIR:-/tmp}/reglas-app.XXXXXX")" || exit 1
APP_PID=""
OUT=""
marca=0
fail=0
fallos=0
RESTAURAR=0      # 1 cuando la prueba ya puede haber cambiado politicas (hay que restaurar)
ORIG_POL=""      # vigente original de la lab
MAX_POL=""       # ultimo ID de politica antes de la prueba: lo que sea mayor lo creo la prueba

ok()    { echo "OK    $1"; }
fallo() { echo "FALLO $1: $2"; fail=1; fallos=$((fallos+1)); }
fatal() { echo "FALLO $1: $2" >&2; fail=1; fallos=$((fallos+1)); exit 1; }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3" "obtenido '$1', esperado '$2'"; fi; }

# Foto de politicas y tasas: sirve para probar que la lab queda exactamente como estaba.
SNAP_SQL="SET SESSION group_concat_max_len = 1000000;
SELECT CONCAT_WS('|',
  (SELECT COUNT(*) FROM POLITICAS_CREDITO),
  (SELECT MD5(IFNULL(GROUP_CONCAT(CONCAT_WS('#', ID_POLITICA, IFNULL(VIGENTE, 'N'), ESTADO, NOMBRE,
      INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO,
      DIAS_GRACIA, MORA_PCT, INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES, IFNULL(ID_EMPLEADO_PUBLICA, 'N'),
      IFNULL(FECHA_PUBLICACION, 'N')) ORDER BY ID_POLITICA SEPARATOR ';'), '')) FROM POLITICAS_CREDITO),
  (SELECT COUNT(*) FROM TASAS_CREDITO),
  (SELECT MD5(IFNULL(GROUP_CONCAT(CONCAT_WS('#', ID_TASA, IFNULL(ID_POLITICA, 'N'), IFNULL(ID_PROMOCION, 'N'),
      PLAZO_MIN_MESES, IFNULL(PLAZO_MAX_MESES, 'N'), INICIAL_MIN_PCT, IFNULL(INICIAL_MAX_PCT, 'N'), TASA_ANUAL)
      ORDER BY ID_TASA SEPARATOR ';'), '')) FROM TASAS_CREDITO));"

# ---------------------------------------------------------------------------
# Fixtures y restauracion
# ---------------------------------------------------------------------------
limpiar_db() {
    M --force >"$TMP/limpieza.txt" 2>&1 <<SQL
DELETE FROM SESIONES WHERE ID_USUARIO IN (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO IN ('$GER_USER', '$VEN_USER'));
DELETE FROM USUARIOS WHERE USUARIO IN ('$GER_USER', '$VEN_USER');
DELETE FROM EMPLEADOS WHERE CEDULA IN ('$CED_GER', '$CED_VEN');
SQL
}

# Borra lo que creo la prueba (politicas con ID nuevo y sus tasas) y deja la vigente original
# como estaba. Publicar solo cambia VIGENTE/ESTADO de la anterior, asi que basta con volverlos.
restaurar_politicas() {
    M --force >"$TMP/restaurar.txt" 2>&1 <<SQL
DELETE FROM TASAS_CREDITO WHERE ID_POLITICA > $MAX_POL;
DELETE FROM POLITICAS_CREDITO WHERE ID_POLITICA > $MAX_POL;
UPDATE POLITICAS_CREDITO SET VIGENTE = 1, ESTADO = 'VIGENTE' WHERE ID_POLITICA = $ORIG_POL;
SQL
}

SNAP_ANTES=""
limpiar() {
    local rc=$? quedan
    trap - EXIT
    trap '' PIPE
    if [ -n "$APP_PID" ]; then exec 3>&-; kill "$APP_PID" 2>/dev/null; wait "$APP_PID" 2>/dev/null; fi
    # Primero las politicas: la que creo GERENTE apunta a su empleado (FK), y no se puede borrar el empleado antes.
    if [ "$RESTAURAR" = 1 ]; then
        restaurar_politicas || { echo 'FALLO restaurando politicas (ver el archivo de restauracion)' >&2; fail=1; }
        if [ "$(N "$SNAP_SQL" | tail -1)" != "$SNAP_ANTES" ]; then
            echo 'FALLO: politicas y tasas de la lab no quedaron como estaban' >&2; fail=1
        else
            echo 'OK    lab: politicas y tasas como estaban (sin borrador, vigente original)'
        fi
    fi
    limpiar_db || { echo 'FALLO limpieza de fixtures' >&2; fail=1; }
    quedan="$(N "SELECT (SELECT COUNT(*) FROM USUARIOS WHERE USUARIO IN ('$GER_USER', '$VEN_USER')) + (SELECT COUNT(*) FROM EMPLEADOS WHERE CEDULA IN ('$CED_GER', '$CED_VEN'));")" || quedan=ERROR
    [ "$quedan" = 0 ] || { echo "FALLO: quedan fixtures: $quedan" >&2; fail=1; }
    # KEEP_TMP=1 deja la salida de las sesiones para diagnostico.
    if [ "${KEEP_TMP:-0}" = 1 ]; then echo "Salida de la app conservada en $TMP"; else rm -rf -- "$TMP"; fi
    echo "Resultado: $fallos fallo(s)"
    if [ "$fail" -ne 0 ] || [ "$rc" -ne 0 ]; then exit 1; fi
    exit 0
}
trap limpiar EXIT

# ---------------------------------------------------------------------------
# Escenario: la lab tiene que estar en su base conocida; si no, no se toca nada.
# ---------------------------------------------------------------------------
echo "--- 0. escenario ---"
[ "$(N "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")" = 0 ] \
    || fatal "escenario" "ya hay un borrador de politica en la lab: no se corre"
ORIG_POL="$(N "SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1;")"
[[ "$ORIG_POL" =~ ^[0-9]+$ ]] || fatal "escenario" "no hay una politica vigente unica"
BASE="$(N "SELECT CONCAT_WS('|', PLAZO_MAXIMO_MESES, INICIAL_MINIMA_PCT, LIMITE_CLIENTE, TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO, DIAS_GRACIA, MORA_PCT, INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES) FROM POLITICAS_CREDITO WHERE ID_POLITICA = $ORIG_POL;")"
[ "$BASE" = '12|20.00|100000.00|100000.00|60000.00|30000.00|5|5.00|1.000000|3' ] \
    || fatal "escenario" "la vigente de la lab no es la base esperada ($BASE)"
[ "$(N "SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE ID_POLITICA = $ORIG_POL;")" = 30.00 ] \
    || fatal "escenario" "la vigente de la lab no tiene capacidad de pago 30.00"
[ "$(N "SELECT COUNT(*) FROM TASAS_CREDITO WHERE ID_POLITICA = $ORIG_POL;")" = 0 ] \
    || fatal "escenario" "la vigente de la lab ya tiene tasas: la base esperada no aplica"
MAX_POL="$(N "SELECT MAX(ID_POLITICA) FROM POLITICAS_CREDITO;")"
SNAP_ANTES="$(N "$SNAP_SQL" | tail -1)"
RESTAURAR=1

limpiar_db || fatal "escenario" "no se pudo limpiar fixtures previas"
M -e "
INSERT INTO EMPLEADOS (NOMBRE, CEDULA, CARGO, SALARIO, TELEFONO, EMAIL, FECHA_INGRESO) VALUES
 ('ZZ REGLAS GERENTE', '$CED_GER', 'QA', 1000, '8093880021', 'zz.regl.ger@correo.test', DATE_SUB(CURDATE(), INTERVAL 1 MONTH)),
 ('ZZ REGLAS VENDEDOR', '$CED_VEN', 'QA', 1000, '8093880022', 'zz.regl.ven@correo.test', DATE_SUB(CURDATE(), INTERVAL 1 MONTH));
INSERT INTO USUARIOS (ID_EMPLEADO, ID_ROL, USUARIO, CONTRASENA, ESTADO, SALT_LOGIN, ITER_LOGIN, CLAVE_SERVIDOR)
SELECT E.ID_EMPLEADO, R.ID_ROL, '$GER_USER', A.CONTRASENA, 'ACTIVO', A.SALT_LOGIN, A.ITER_LOGIN, A.CLAVE_SERVIDOR
  FROM EMPLEADOS E JOIN ROLES R ON R.NOMBRE_ROL = 'GERENTE' JOIN USUARIOS A ON A.USUARIO = '$ADMIN_USER'
 WHERE E.CEDULA = '$CED_GER';
INSERT INTO USUARIOS (ID_EMPLEADO, ID_ROL, USUARIO, CONTRASENA, ESTADO, SALT_LOGIN, ITER_LOGIN, CLAVE_SERVIDOR)
SELECT E.ID_EMPLEADO, R.ID_ROL, '$VEN_USER', A.CONTRASENA, 'ACTIVO', A.SALT_LOGIN, A.ITER_LOGIN, A.CLAVE_SERVIDOR
  FROM EMPLEADOS E JOIN ROLES R ON R.NOMBRE_ROL = 'VENDEDOR' JOIN USUARIOS A ON A.USUARIO = '$ADMIN_USER'
 WHERE E.CEDULA = '$CED_VEN';
" >"$TMP/setup.txt" || fatal "escenario" "no se pudo armar el escenario (ver $TMP/setup.txt)"
ok "escenario armado (vigente #$ORIG_POL, sin tasas; fixtures GERENTE y VENDEDOR)"

# ---------------------------------------------------------------------------
# Manejo de la app por FIFO
# ---------------------------------------------------------------------------
abrir_app() {  # abrir_app <salida> <usuario> <clave>
    local fifo="$1.fifo"
    rm -f "$fifo"; mkfifo "$fifo"
    ( exec timeout "$LIMITE" env BALBU_USER="$2" BALBU_PASS="$3" "$APP_ABS" <"$fifo" >"$1" 2>&1 ) &
    APP_PID=$!
    exec 3>"$fifo"
    marca=0
}
trap '' PIPE
escribir() { printf '%b' "$1" >&3 2>/dev/null || true; }
desplazamiento() { stat -c %s "$1"; }
# espera <F|E> <patron>: busca texto NUEVO (desde la marca, sin colores). F = literal, E = regex.
# NO mueve la marca: una comprobacion no puede consumir el texto que viene despues.
espera() {
    local modo="$1" patron="$2" tramo
    for _ in $(seq 1 150); do
        tramo="$(tail -c +$(( marca + 1 )) "$OUT" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')"
        if { [ "$modo" = F ] && grep -qF -- "$patron" <<<"$tramo"; } ||
           { [ "$modo" = E ] && grep -Eq -- "$patron" <<<"$tramo"; }; then
            return 0
        fi
        sleep 0.2
    done
    return 1
}
# avanzar: la app esta esperando una respuesta, asi que todo lo impreso hasta ahora ya se leyo.
avanzar() { marca=$(desplazamiento "$OUT"); }
# elegir <etiqueta>: espera la opcion en el menu nuevo y responde su numero.
elegir() {
    espera E "^[0-9]+\\. $1 *\$" || return 1
    local n
    n="$(sed 's/\x1b\[[0-9;]*m//g' "$OUT" | grep -E "^[0-9]+\\. $1 *\$" | tail -1 | cut -d. -f1)"
    avanzar
    escribir "$n\n"
}
# paso <aviso> <respuesta>: espera el aviso nuevo y responde (vacio = Enter).
paso() {
    espera F "$1" || { fallo "$1" "la app no pidio el dato"; return 1; }
    avanzar
    escribir "$2\n"
}
# visto <texto>: aparece en cualquier parte de la sesion (sin colores).
visto() { sed 's/\x1b\[[0-9;]*m//g' "$OUT" | grep -qF -- "$1"; }
# Ojo: solo se cierra el descriptor 3; un 'exec 2>/dev/null' dejaria mudo todo el stderr del script.
cerrar_app() { exec 3>&-; kill "$APP_PID" 2>/dev/null; wait "$APP_PID" 2>/dev/null || true; APP_PID=""; }
# entrar <nombre> <usuario> <clave>: login y menu de Ventas.
entrar() {
    OUT="$TMP/$1.txt"
    abrir_app "$OUT" "$2" "$3"
    espera F 'Presione Enter para continuar' || return 1
    avanzar
    escribir '\n'
    elegir 'Ventas' || return 1
    espera E '^[0-9]+\. Volver al Menu Principal' || return 1
}
# agregar_tasa <plazo desde> <plazo hasta> <inicial desde> <inicial hasta> <tasa>
agregar_tasa() {
    elegir 'Agregar tasa' || { fallo "Agregar tasa" "no aparece la opcion"; return 1; }
    paso 'Plazo desde (meses): ' "$1" || return 1
    paso 'Plazo hasta (meses, vacio = sin limite): ' "$2" || return 1
    paso 'Inicial desde (%): ' "$3" || return 1
    paso 'Inicial hasta (%, vacio = sin limite): ' "$4" || return 1
    paso 'Tasa anual (%): ' "$5"
}

# ---------------------------------------------------------------------------
# 1. VENDEDOR: no ve la opcion (a).
# ---------------------------------------------------------------------------
echo "--- 1. VENDEDOR ---"
if entrar ven "$VEN_USER" "$ADMIN_PASS"; then
    if visto 'Reglas de credito'; then
        fallo "a) VENDEDOR no ve Reglas de credito" "aparece en Ventas"
    else
        ok "a) VENDEDOR no ve Reglas de credito"
    fi
    cerrar_app
else
    fatal "VENDEDOR" "no entro al submenu de Ventas (login o menu)"
fi

# ---------------------------------------------------------------------------
# 2. GERENTE: ve la opcion, consulta, edita el borrador, valida y publica.
# ---------------------------------------------------------------------------
echo "--- 2. GERENTE ---"
entrar ger "$GER_USER" "$ADMIN_PASS" || fatal "GERENTE" "no entro al submenu de Ventas (login o menu)"
visto 'Reglas de credito' || fatal "a) GERENTE ve Reglas de credito" "la opcion no aparece en Ventas"
ok "a) GERENTE ve Reglas de credito"
elegir 'Reglas de credito' || fatal "GERENTE" "no encuentra Reglas de credito"

# (b) Ver la politica vigente: valores y tabla de tasas (la lab no tiene tasas).
elegir 'Ver politica vigente' || fatal "b)" "no aparece Ver politica vigente"
espera F 'POLITICA VIGENTE' && ok "b) ver: titulo de la politica vigente" || fallo "b) ver titulo" "falta POLITICA VIGENTE"
espera F 'Inicial minima: 20%' && ok "b) ver: inicial minima" || fallo "b) ver inicial minima" "falta 'Inicial minima: 20%'"
espera F 'Mora: 5%' && ok "b) ver: mora" || fallo "b) ver mora" "falta 'Mora: 5%'"
espera F 'Limite general de credito (techo de deuda por cliente): RD$100000.00' && ok "b) ver: limite general como techo de deuda por cliente" \
    || fallo "b) ver limite" "falta 'Limite general de credito (techo de deuda por cliente): RD\$100000.00'"
espera F 'Aumento por plazo: 1.00 puntos cada 3 meses' && ok "b) ver: aumento por plazo" \
    || fallo "b) ver aumento" "falta 'Aumento por plazo: 1.00 puntos cada 3 meses'"
espera F 'Capacidad de pago (% del ingreso para cuotas): 30%' && ok "b) ver: capacidad de pago" \
    || fallo "b) ver capacidad" "falta 'Capacidad de pago (% del ingreso para cuotas): 30%'"
espera F 'Sin tasas cargadas.' && ok "b) ver: tabla de tasas vacia" || fallo "b) ver tabla" "falta 'Sin tasas cargadas.'"
paso 'Presione Enter para volver' ''

# (c) Editar borrador: lo crea y arranca con aumento 0 (S4).
elegir 'Editar borrador' || fatal "c)" "no aparece Editar borrador"
espera F 'Borrador creado' && ok "c) Editar borrador crea el borrador" || fallo "c) crear borrador" "falta 'Borrador creado'"
espera F 'Aumento por plazo: 0.00 puntos cada 3 meses' && ok "c) S4: el borrador arranca con aumento 0" \
    || fallo "c) S4" "falta 'Aumento por plazo: 0.00 puntos cada 3 meses' en el borrador"
DRAFT="$(N "SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")"
igual "$(N "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")" 1 "c) hay un solo borrador en la base"

# (d) Cambiar valores: la mora cambia en el borrador; la vigente no.
elegir 'Cambiar valores de la politica' || fatal "d)" "no aparece Cambiar valores de la politica"
paso 'Inicial minima (%) [20]: ' ''
paso 'Plazo maximo (meses) [12]: ' ''
paso 'Limite general de credito (techo de deuda por cliente, RD$) [100000.00]: ' ''
paso 'Tope favorable (RD$) [100000.00]: ' ''
paso 'Tope estandar (RD$) [60000.00]: ' ''
paso 'Tope elevado (RD$) [30000.00]: ' ''
paso 'Dias de gracia [5]: ' ''
paso 'Mora (%) [5]: ' '7.5'
paso 'Aumento por plazo (puntos) [0.00]: ' ''
paso 'Aumento por plazo cada (meses) [3]: ' ''
paso 'Capacidad de pago (% del ingreso para cuotas) [30]: ' ''
espera F 'Politica del borrador actualizada.' && ok "d) la app confirma el cambio del borrador" \
    || fallo "d) confirmacion" "falta 'Politica del borrador actualizada.'"
espera F 'Mora: 7.50%' && ok "d) el borrador muestra la mora nueva" || fallo "d) mora en el borrador" "falta 'Mora: 7.50%'"
igual "$(N "SELECT MORA_PCT FROM POLITICAS_CREDITO WHERE VIGENTE = 1;")" "5.00" "d) la vigente sigue con mora 5.00"

# (l) Limite general: antes -> despues y confirmacion. "n" no cambia el borrador.
LIM_PREG='Limite general de credito (techo de deuda por cliente, RD$)'
LIM_VISTA='Limite general de credito (techo de deuda por cliente): RD$100000.00 -> RD$150000.00'
LIM_CONF='Confirmar el cambio del limite general? (s/n): '
CAP_PREG='Capacidad de pago (% del ingreso para cuotas)'
CAP_VISTA='Capacidad de pago (% del ingreso para cuotas): 30% -> 40%'
CAP_CONF='Confirmar el cambio de la capacidad de pago? (s/n): '
CANCELA='Cambio cancelado: el borrador sigue igual.'

# Cambiar valores: Enter en todo salvo el limite y la capacidad. Args: limite actual, limite nuevo,
# capacidad actual (%), capacidad nueva. Los campos llegan en el orden de la pantalla.
cambiar_valores() {
    elegir 'Cambiar valores de la politica' || return 1
    paso 'Inicial minima (%) [20]: ' ''
    paso 'Plazo maximo (meses) [12]: ' ''
    paso "$LIM_PREG [$1]: " "$2"
    paso 'Tope favorable (RD$) [100000.00]: ' ''
    paso 'Tope estandar (RD$) [60000.00]: ' ''
    paso 'Tope elevado (RD$) [30000.00]: ' ''
    paso 'Dias de gracia [5]: ' ''
    paso 'Mora (%) [7.50]: ' ''
    paso 'Aumento por plazo (puntos) [0.00]: ' ''
    paso 'Aumento por plazo cada (meses) [3]: ' ''
    paso "$CAP_PREG [$3]: " "$4"
}

cambiar_valores 100000.00 150000 30 ''
espera F "$LIM_VISTA" && ok "l) muestra antes -> despues del limite general" \
    || fallo "l) antes -> despues" "falta '$LIM_VISTA'"
paso "$LIM_CONF" n
espera F "$CANCELA" && ok "l) 'n' cancela el cambio" \
    || fallo "l) cancelar" "falta '$CANCELA'"
igual "$(N "SELECT LIMITE_CLIENTE FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")" "100000.00" "l) 'n' deja el borrador igual"

# "s" guarda el limite nuevo.
cambiar_valores 100000.00 150000 30 ''
paso "$LIM_CONF" s
espera F 'Politica del borrador actualizada.' && ok "l) 's' guarda el limite nuevo" \
    || fallo "l) guardar" "falta 'Politica del borrador actualizada.'"
igual "$(N "SELECT LIMITE_CLIENTE FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")" "150000.00" "l) 's' cambia el borrador a 150000.00"
igual "$(N "SELECT LIMITE_CLIENTE FROM POLITICAS_CREDITO WHERE VIGENTE = 1;")" "100000.00" "l) la vigente sigue con 100000.00"

# Sin cambio en el limite ni en la capacidad: no hay confirmacion.
desde_sin=$(desplazamiento "$OUT")
cambiar_valores 150000.00 '' 30 ''
espera F 'Politica del borrador actualizada.' || fallo "l) sin cambio" "falta 'Politica del borrador actualizada.'"
if tail -c +$(( desde_sin + 1 )) "$OUT" | sed 's/\x1b\[[0-9;]*m//g' | grep -qF 'Confirmar el cambio'; then
    fallo "l) sin cambio no pide confirmar" "salio una confirmacion sin cambiar valores"
else
    ok "l) sin cambio no pide confirmar"
fi

# (m) Capacidad de pago: antes -> despues y confirmacion propia. "n" no cambia el borrador.
cambiar_valores 150000.00 '' 30 40
espera F "$CAP_VISTA" && ok "m) muestra antes -> despues de la capacidad" \
    || fallo "m) antes -> despues capacidad" "falta '$CAP_VISTA'"
paso "$CAP_CONF" n
espera F "$CANCELA" && ok "m) 'n' cancela el cambio de capacidad" \
    || fallo "m) cancelar capacidad" "falta '$CANCELA'"
igual "$(N "SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")" "30.00" "m) 'n' deja la capacidad del borrador igual"

# "s" guarda la capacidad nueva; la vigente sigue en 30.
cambiar_valores 150000.00 '' 30 40
paso "$CAP_CONF" s
espera F 'Politica del borrador actualizada.' && ok "m) 's' guarda la capacidad nueva" \
    || fallo "m) guardar capacidad" "falta 'Politica del borrador actualizada.'"
igual "$(N "SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")" "40.00" "m) 's' cambia la capacidad del borrador a 40.00"
igual "$(N "SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE VIGENTE = 1;")" "30.00" "m) la vigente sigue con 30.00"

# Sin cambio en la capacidad: no hay confirmacion.
desde_cap=$(desplazamiento "$OUT")
cambiar_valores 150000.00 '' 40 ''
espera F 'Politica del borrador actualizada.' || fallo "m) capacidad sin cambio" "falta 'Politica del borrador actualizada.'"
if tail -c +$(( desde_cap + 1 )) "$OUT" | sed 's/\x1b\[[0-9;]*m//g' | grep -qF 'Confirmar el cambio de la capacidad'; then
    fallo "m) capacidad sin cambio no pide confirmar" "salio la confirmacion sin cambiar la capacidad"
else
    ok "m) capacidad sin cambio no pide confirmar"
fi

# Fuera de rango: la base responde con su mensaje y no guarda (la confirmacion va antes, como el limite).
for valor in 0 101; do
    cambiar_valores 150000.00 '' 40 "$valor"
    paso "$CAP_CONF" s
    espera F 'ERROR: LA CAPACIDAD DE PAGO DEBE ESTAR ENTRE 1 Y 100 POR CIENTO.' \
        && ok "m) capacidad $valor: mensaje exacto de la base" \
        || fallo "m) capacidad $valor" "falta el mensaje exacto de la base"
    igual "$(N "SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")" "40.00" "m) capacidad $valor no se guarda"
done

# Limite y capacidad juntos: una confirmacion por cada cambio; ambos se guardan.
cambiar_valores 150000.00 160000 40 35
paso "$LIM_CONF" s
paso "$CAP_CONF" s
espera F 'Politica del borrador actualizada.' && ok "m) limite y capacidad juntos: los dos se guardan" \
    || fallo "m) juntos" "falta 'Politica del borrador actualizada.'"
igual "$(N "SELECT CONCAT(LIMITE_CLIENTE, '|', CAPACIDAD_PCT) FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")" \
      "160000.00|35.00" "m) borrador con limite 160000.00 y capacidad 35.00"

# (e) Agregar tasas: plazo 1-6 inicial 20-49.99 (rango humano inclusivo; la base guarda [1,7) y [20,50)).
agregar_tasa 1 6 20 49.99 18 && espera F 'Tasa agregada' && ok "e) agregar tasa: rango 1 a 6 meses, 20% a 49.99%" \
    || fallo "e) agregar tasa" "no confirma 'Tasa agregada'"
agregar_tasa 1 6 20 49.99 5 && espera F 'ERROR: EL RANGO DE PLAZO E INICIAL SE SOLAPA CON OTRA FILA DE LA MISMA TABLA DE TASAS.' \
    && ok "e) solape: mensaje exacto de la base" || fallo "e) solape" "falta el mensaje exacto de solape"
agregar_tasa 1 6 60 '' -1 && espera F 'ERROR: LA TASA ANUAL DEBE ESTAR ENTRE 0 Y 1000.' \
    && ok "e) CHECK de tasa: mensaje exacto de la base" || fallo "e) CHECK de tasa" "falta el mensaje exacto de la tasa"

# (f) Borrar tasa (la fila de prueba de 0 a 19.99) y cambiar tasa (la de 1 a 6 pasa de 18 a 18.5).
agregar_tasa 1 12 0 19.99 1 && espera F 'Tasa agregada' || fallo "f) fila de prueba" "no se pudo agregar"
ID_PRUEBA="$(N "SELECT MAX(ID_TASA) FROM TASAS_CREDITO WHERE ID_POLITICA = $DRAFT;")"
ID_R1="$(N "SELECT MIN(ID_TASA) FROM TASAS_CREDITO WHERE ID_POLITICA = $DRAFT;")"
elegir 'Borrar tasa' || fatal "f)" "no aparece Borrar tasa"
paso 'ID de la tasa a borrar: ' "$ID_PRUEBA"
espera F "Tasa borrada: #$ID_PRUEBA" && ok "f) Borrar tasa quita la fila" || fallo "f) borrar" "falta 'Tasa borrada: #$ID_PRUEBA'"
elegir 'Cambiar tasa' || fatal "f)" "no aparece Cambiar tasa"
paso 'ID de la tasa: ' "$ID_R1"
paso 'Plazo desde (meses) [1]: ' ''
paso 'Plazo hasta (meses, - = sin limite) [6]: ' ''
paso 'Inicial desde (%) [20]: ' ''
paso 'Inicial hasta (%, - = sin limite) [49.99]: ' ''
paso 'Tasa anual (%) [18.00]: ' '18.5'
espera F 'Tasa cambiada' && ok "f) Cambiar tasa confirma" || fallo "f) cambiar" "falta 'Tasa cambiada'"
espera F '18.50' && ok "f) la tabla del borrador muestra la tasa nueva" || fallo "f) tasa nueva" "falta 18.50 en la tabla"

# (g) Validar: lista exacta de huecos (la tabla solo cubre plazo 1-6 e inicial 20-49.99).
elegir 'Validar' || fatal "g)" "no aparece Validar"
espera F 'Borrador INVALIDO: 3 hueco(s) y 0 solape(s).' && ok "g) validar: conteo de huecos" \
    || fallo "g) validar conteo" "falta 'Borrador INVALIDO: 3 hueco(s) y 0 solape(s).'"
espera F 'HUECO: plazo 1 a 6 meses, inicial 50% a 100%' && ok "g) validar: hueco 1" || fallo "g) hueco 1" "lista incorrecta"
espera F 'HUECO: plazo 7 a 12 meses, inicial 20% a 49.99%' && ok "g) validar: hueco 2" || fallo "g) hueco 2" "lista incorrecta"
espera F 'HUECO: plazo 7 a 12 meses, inicial 50% a 100%' && ok "g) validar: hueco 3" || fallo "g) hueco 3" "lista incorrecta"

# Publicar con huecos: se rechaza con el conteo de la base y despues la lista; nada cambia.
elegir 'Publicar' || fatal "g)" "no aparece Publicar"
paso 'Publicar la politica del borrador? (s/n): ' s
espera F 'ERROR: NO SE PUBLICA: LA TABLA DE TASAS TIENE 3 HUECO(S) Y 0 SOLAPE(S). VEA LA VALIDACION.' \
    && ok "g) publicar rechazado: conteo exacto de la base" || fallo "g) publicar rechazado" "falta el conteo de la base"
espera F 'HUECO: plazo 1 a 6 meses, inicial 50% a 100%' && ok "g) publicar rechazado: lista de huecos" \
    || fallo "g) publicar lista" "falta la lista de huecos"
igual "$(N "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")" 1 "g) el borrador sigue tras el rechazo"

# Completar la tabla: plazo 7-12 con inicial 20-49.99; inicial 50 o mas (sin limite) para 1-12.
agregar_tasa 7 12 20 49.99 20 && espera F 'Tasa agregada' || fallo "h) fila 7-12" "no se pudo agregar"
agregar_tasa 1 12 50 '' 22 && espera F 'Tasa agregada' || fallo "h) fila 50 o mas" "no se pudo agregar"
elegir 'Validar' || fatal "h)" "no aparece Validar"
espera F 'Borrador VALIDO: sin huecos ni solapes.' && ok "h) validar: tabla completa" \
    || fallo "h) validar completo" "falta 'Borrador VALIDO: sin huecos ni solapes.'"

# (h) Publicar con confirmacion: la politica nueva es la vigente.
elegir 'Publicar' || fatal "h)" "no aparece Publicar"
paso 'Publicar la politica del borrador? (s/n): ' s
espera F 'Politica publicada: la version nueva es la vigente.' && ok "h) publicar: confirmacion" \
    || fallo "h) publicar" "falta la confirmacion de publicacion"
igual "$(N "SELECT CONCAT(IFNULL(VIGENTE, 'N'), '|', ESTADO) FROM POLITICAS_CREDITO WHERE ID_POLITICA = $ORIG_POL;")" \
      "N|HISTORICA" "h) la politica anterior queda como historial"
igual "$(N "SELECT CONCAT(VIGENTE, '|', ESTADO, '|', MORA_PCT, '|', INCREMENTO_TASA_PUNTOS) FROM POLITICAS_CREDITO WHERE VIGENTE = 1;")" \
      "1|VIGENTE|7.50|0.000000" "h) la vigente nueva: mora 7.50 y aumento 0 (S4)"
igual "$(N "SELECT COUNT(*) FROM TASAS_CREDITO WHERE ID_POLITICA = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1);")" 3 \
      "h) la vigente nueva tiene las 3 tasas"
igual "$(N "SELECT CONCAT(LIMITE_CLIENTE, '|', CAPACIDAD_PCT) FROM POLITICAS_CREDITO WHERE VIGENTE = 1;")" "160000.00|35.00" \
      "h) la vigente nueva lleva el limite (l, m) y la capacidad del borrador (m)"

elegir 'Ver politica vigente' || fatal "h)" "no aparece Ver politica vigente tras publicar"
espera F 'Mora: 7.50%' && ok "h) ver vigente: la mora publicada" || fallo "h) ver vigente mora" "falta 'Mora: 7.50%'"
espera F 'Aumento por plazo: 0.00 puntos cada 3 meses' && ok "h) ver vigente: aumento 0 tras la primera publicacion" \
    || fallo "h) ver vigente aumento" "falta 'Aumento por plazo: 0.00 puntos cada 3 meses'"
espera F 'Capacidad de pago (% del ingreso para cuotas): 35%' && ok "h) ver vigente: capacidad publicada" \
    || fallo "h) ver vigente capacidad" "falta 'Capacidad de pago (% del ingreso para cuotas): 35%'"
espera F '1 a 6 meses' && espera F '7 a 12 meses' && espera F '50% a sin limite' \
    && ok "h) ver vigente: rangos en forma humana" || fallo "h) ver rangos" "faltan rangos (1 a 6 meses / 7 a 12 meses / 50% a sin limite)"
paso 'Presione Enter para volver' ''

# (i) Editar, descartar con confirmacion: el borrador desaparece.
elegir 'Editar borrador' || fatal "i)" "no aparece Editar borrador"
espera F 'Borrador creado' && ok "i) nuevo borrador desde la publicada" || fallo "i) nuevo borrador" "falta 'Borrador creado'"
elegir 'Descartar' || fatal "i)" "no aparece Descartar"
paso 'Descartar el borrador? (s/n): ' s
espera F 'Borrador descartado.' && ok "i) descartar confirma" || fallo "i) descartar" "falta 'Borrador descartado.'"
igual "$(N "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';")" 0 "i) descartar borra el borrador"

# (j) R1-001: publicar con un error que NO es la tabla invalida. El borrador desaparece mientras
# la pantalla lo muestra: la base responde 'NO HAY BORRADOR ... PARA PUBLICAR'. Ese mensaje va tal
# cual; no se muestra lista de huecos ni un segundo error de validar, y la pantalla vuelve al menu.
elegir 'Editar borrador' || fatal "j)" "no aparece Editar borrador"
espera F 'Borrador creado' && ok "j) borrador nuevo para el error de publicar" || fallo "j) borrador nuevo" "falta 'Borrador creado'"
espera F 'Seleccione una opcion: ' || fatal "j)" "no aparece el menu del borrador"
avanzar
M -e "DELETE FROM TASAS_CREDITO WHERE ID_POLITICA IN (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR'); DELETE FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR';" >"$TMP/borra-borrador.txt" \
    || fatal "j)" "no se pudo quitar el borrador desde la base (ver $TMP/borra-borrador.txt)"
desde_pub=$(desplazamiento "$OUT")
escribir "6\n"
paso 'Publicar la politica del borrador? (s/n): ' s
espera F 'ERROR: NO HAY BORRADOR DE POLITICA DE CREDITO PARA PUBLICAR.' \
    && ok "j) publicar: el mensaje de la base se muestra tal cual" \
    || fallo "j) mensaje de la base" "falta 'ERROR: NO HAY BORRADOR DE POLITICA DE CREDITO PARA PUBLICAR.'"
espera F 'No hay borrador de politica de credito.' && ok "j) la pantalla vuelve al menu sin borrador" \
    || fallo "j) vuelta al menu" "no vuelve al menu tras el error"
tramo_pub="$(tail -c +$(( desde_pub + 1 )) "$OUT" | sed 's/\x1b\[[0-9;]*m//g')"
if grep -qF 'PARA VALIDAR' <<<"$tramo_pub" || grep -qF 'Lista de huecos y solapes' <<<"$tramo_pub"; then
    fallo "j) sin segundo error" "tras el error de publicar salio validar o la lista de huecos"
else
    ok "j) sin segundo error: no sale validar ni la lista de huecos"
fi

elegir 'Volver' || fatal "i)" "no aparece Volver en Reglas de credito"
paso 'Presione Enter para volver' ''
cerrar_app

echo "Nota QA: los fixtures ZZ REGLAS y la politica de prueba se borran al salir; la vigente original se restaura."
exit 0
