#!/usr/bin/env bash
# Promociones de credito en la app (odd promociones-credito, T2 / S1-S4, S6).
# Maneja la app real por FIFO, como db/test-reglas-credito-app.sh.
#
# Cubre:
#   a) VENDEDOR no ve "Reglas de credito"; GERENTE ve "Promociones" dentro de ella.
#   b) Crear (inactiva): nombre obligatorio, fecha con formato, fin anterior al inicio con el mensaje
#      exacto de la base; alcance general, categoria (selector) y producto (selector); inicial y plazo
#      en Enter = los de la politica.
#   c) Listar: nombre, fechas, alcance, inicial/plazo y estado (FUTURA / INACTIVA / ...).
#   d) Ver: datos y tabla de tasas en forma humana; "Sin tabla propia" si no tiene.
#   e) Editar datos (inactiva); con la promocion activa, la base rechaza el cambio.
#   f) Agregar, cambiar y borrar tasas; solape y borrado de una tasa ajena con el mensaje de la base.
#   g) Validar: huecos listados, promociones que se pisan; VALIDO sin huecos.
#   h) Activar: confirmacion (n no cambia nada); rechazo por tabla con conteo y lista; rechazo por
#      solape con otra promocion activa del mismo nivel (nombra la otra); niveles distintos se pueden
#      solapar (S3); activar dos veces: mensaje de la base.
#   i) Desactivar (confirmacion; dos veces: mensaje de la base); acortar (adelantar; extender: mensaje);
#      borrar con confirmacion.
#   j) La lab queda como estaba: sin fixtures ZZ PROM APP, promociones y tasas ajenas intactas.
#   k) Selector de producto (Nombre o codigo, Categoria, Marca) con lista numerada, numero invalido,
#      sin resultados, lista larga (21 coincidencias: 20 y aviso), cancelar; selector de categoria
#      (lista numerada); editar reusa los selectores y Enter mantiene el alcance actual.
#   l) Marca activa en lista numerada, alcance mostrado al crear/listar/ver/editar y conservado al editar.
#
# Solo laboratorio: 127.0.0.1:3310 / BALBU_TECH_TEST_LAB. Uso:
#   set -a; . /home/balbuena/.local/share/balbutech-lab/credentials.env; set +a
#   export DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH_TEST_LAB TMPDIR=/tmp
#   BALBU_USER="$APP_LOGIN_USER" BALBU_PASS="$APP_LOGIN_PASSWORD" bash db/test-promociones-credito-app.sh
# Los usuarios GERENTE y VENDEDOR son fixtures ZZ PROM APP (mismo hash de clave que el admin) y se
# borran al salir. Las promociones de prueba se llaman "ZZ PROM APP ..." y tambien se borran.
set -u
export BALBU_ALLOW_DEV_LOGIN=1

APP="${APP:-./output/app}"
LIMITE="${LIMITE:-900}"   # tope por sesion de la app (segundos)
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
# La app lee DB_* de su entorno (database.cpp); como las otras pruebas de app, usa la cuenta admin del lab.
DB_USER="$DB_ADMIN_USER"; DB_PASSWORD="$DB_ADMIN_PASSWORD"
export DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD DB_ADMIN_USER DB_ADMIN_PASSWORD

cd "$(dirname "$0")/.." || exit 1
if [ ! -x "$APP" ]; then
    echo "FALTA el binario $APP: corre 'bash build.sh' primero." >&2
    exit 1
fi
APP_ABS="$(pwd)/${APP#./}"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/promapp.XXXXXX")" || exit 1
RUN_TAG="${TMP##*.}-${BASHPID}"
DISPLAY_TAG="${TMP##*.}"
RUN_TAG_USER="${RUN_TAG//-/_}"
PREFIJO="ZZ PROM APP% ${DISPLAY_TAG}"
MARCA_ACTIVA="ZZ MARCA APP ACTIVA ${DISPLAY_TAG}"
MARCA_INACTIVA="ZZ MARCA APP INACTIVA ${DISPLAY_TAG}"
EMP_GER_NOMBRE="ZZ PROM APP GERENTE ${RUN_TAG}"
EMP_VEN_NOMBRE="ZZ PROM APP VENDEDOR ${RUN_TAG}"
GER_USER="zz_prom_${RUN_TAG_USER}_ger"
VEN_USER="zz_prom_${RUN_TAG_USER}_ven"
printf -v CED_GER '003%08d' "$((BASHPID % 100000000))"
printf -v CED_VEN '004%08d' "$((BASHPID % 100000000))"
printf -v PHONE_GER '809%07d' "$((BASHPID % 10000000))"
printf -v PHONE_VEN '809%07d' "$(((BASHPID + 1) % 10000000))"
EMAIL_GER="zz.prom.${RUN_TAG_USER}.ger@correo.test"
EMAIL_VEN="zz.prom.${RUN_TAG_USER}.ven@correo.test"
trap 'rm -rf -- "$TMP"' EXIT

M() { MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@" 2>&1; }
N() { M -N -B -e "$1"; }
ID_MARCAS=""
ID_EMPLEADOS=""
ID_EMP_GER=""
ID_USUARIOS=""
ID_PRODUCTOS=""
APP_PID=""
OUT=""
marca=0
fail=0
fallos=0
RESTAURAR=0
SNAP_ANTES=""

ok()    { echo "OK    $1"; }
fallo() { echo "FALLO $1: $2"; fail=1; fallos=$((fallos+1)); }
fatal() { echo "FALLO $1: $2" >&2; fail=1; fallos=$((fallos+1)); exit 1; }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3" "obtenido '$1', esperado '$2'"; fi; }

# Foto de todas las promociones y tasas: una huella por fila, sin truncar GROUP_CONCAT.
SNAP_SQL="SELECT tipo, id, huella FROM (
  SELECT 'P' AS tipo, ID_PROMOCION AS id,
    SHA2(JSON_ARRAY(ID_PROMOCION, NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT,
      PLAZO_MAXIMO_MESES, ID_CATEGORIA, ID_PRODUCTO, ID_MARCA, ESTADO, ID_EMPLEADO_CREA,
      FECHA_CREACION, ID_EMPLEADO_ESTADO, FECHA_ESTADO, FECHA_ULTIMO_CAMBIO), 256) AS huella
    FROM PROMOCIONES_CREDITO
  UNION ALL
  SELECT 'T', ID_TASA,
    SHA2(JSON_ARRAY(ID_TASA, ID_POLITICA, ID_PROMOCION, PLAZO_MIN_MESES, PLAZO_MAX_MESES,
      INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL), 256)
    FROM TASAS_CREDITO
) AS foto ORDER BY tipo, id;"

# ---------------------------------------------------------------------------
# Fixtures y restauracion
# ---------------------------------------------------------------------------
limpiar_db() {
    local promo_ids="" id product_ids="${ID_PRODUCTOS:-}" brand_ids="${ID_MARCAS:-}"
    local employee_ids="${ID_EMPLEADOS:-}" user_ids="${ID_USUARIOS:-}"
    for id in "${G:-}" "${B:-}" "${R:-}" "${P:-}" "${EDI:-}" "${X:-}" "${DS:-}"; do
        [[ "$id" =~ ^[0-9]+$ ]] || continue
        case ",$promo_ids," in *",$id,"*) ;; *) promo_ids="${promo_ids:+$promo_ids,}$id" ;; esac
    done
    [[ "$promo_ids" =~ ^([0-9]+,)*[0-9]+$ ]] || promo_ids=0
    [[ "$product_ids" =~ ^([0-9]+,)*[0-9]+$ ]] || product_ids=0
    [[ "$brand_ids" =~ ^([0-9]+,)*[0-9]+$ ]] || brand_ids=0
    [[ "$employee_ids" =~ ^([0-9]+,)*[0-9]+$ ]] || employee_ids=0
    [[ "$user_ids" =~ ^([0-9]+,)*[0-9]+$ ]] || user_ids=0
    M --force >"$TMP/limpieza.txt" 2>&1 <<SQL
DELETE FROM TASAS_CREDITO WHERE ID_PROMOCION IN ($promo_ids);
DELETE FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION IN ($promo_ids);
DELETE FROM PRODUCTOS WHERE ID_PRODUCTO IN ($product_ids);
DELETE FROM SESIONES WHERE ID_USUARIO IN ($user_ids);
DELETE FROM USUARIOS WHERE ID_USUARIO IN ($user_ids);
DELETE FROM EMPLEADOS WHERE ID_EMPLEADO IN ($employee_ids);
DELETE FROM MARCAS WHERE ID_MARCA IN ($brand_ids);
SQL
}

limpiar() {
    local rc=$? quedan snap_despues
    trap - EXIT
    trap '' PIPE
    if [ -n "$APP_PID" ]; then exec 3>&-; kill "$APP_PID" 2>/dev/null; wait "$APP_PID" 2>/dev/null; fi
    # Borrar solo IDs capturados; las filas incompletas se reportan, nunca se eliminan por nombre.
    limpiar_db || { echo 'FALLO limpieza de fixtures y promociones de prueba' >&2; fail=1; }
    if ! snap_despues="$(N "$SNAP_SQL")"; then
        echo 'FALLO: no se pudo tomar la foto final de promociones y tasas' >&2; fail=1
    elif [ "$snap_despues" != "$SNAP_ANTES" ]; then
        echo 'FALLO: promociones y tasas ajenas a la prueba no quedaron como estaban' >&2; fail=1
    else
        echo 'OK    lab: promociones y tasas ajenas como estaban'
    fi
    quedan="$(N "SELECT (SELECT COUNT(*) FROM PRODUCTOS WHERE NOMBRE LIKE '$PREFIJO') + (SELECT COUNT(*) FROM PROMOCIONES_CREDITO WHERE NOMBRE LIKE '$PREFIJO') + (SELECT COUNT(*) FROM USUARIOS WHERE USUARIO IN ('$GER_USER', '$VEN_USER')) + (SELECT COUNT(*) FROM EMPLEADOS WHERE NOMBRE IN ('$EMP_GER_NOMBRE', '$EMP_VEN_NOMBRE')) + (SELECT COUNT(*) FROM MARCAS WHERE NOMBRE IN ('$MARCA_ACTIVA', '$MARCA_INACTIVA'));")" || quedan=ERROR
    [ "$quedan" = 0 ] || { echo "FALLO: quedan $quedan fixtures (RUN_TAG=$RUN_TAG, DISPLAY_TAG=$DISPLAY_TAG); filas sin ID capturado no se borraron" >&2; fail=1; }
    # KEEP_TMP=1 deja la salida de las sesiones para diagnostico.
    if [ "${KEEP_TMP:-0}" = 1 ]; then echo "Salida de la app conservada en $TMP"; else rm -rf -- "$TMP"; fi
    echo "Resultado: $fallos fallo(s)"
    if [ "$fail" -ne 0 ] || [ "$rc" -ne 0 ]; then exit 1; fi
    exit 0
}

# ---------------------------------------------------------------------------
# Escenario: la lab tiene la politica conocida y no hay fixtures de esta prueba.
# ---------------------------------------------------------------------------
echo "--- 0. escenario ---"
[ "$(N "SELECT COUNT(*) FROM PROMOCIONES_CREDITO WHERE NOMBRE LIKE '$PREFIJO';")" = 0 ] \
    || fatal "escenario" "ya hay promociones 'ZZ PROM APP': no se corre"
[ "$(N "SELECT COUNT(*) FROM USUARIOS WHERE USUARIO IN ('$GER_USER', '$VEN_USER');")" = 0 ] \
    || fatal "escenario" "ya existen los usuarios de prueba: no se corre"
[ "$(N "SELECT COUNT(*) FROM EMPLEADOS WHERE CEDULA IN ('$CED_GER', '$CED_VEN');")" = 0 ] \
    || fatal "escenario" "ya existen las cedulas de prueba: no se corre"
[ "$(N "SELECT COUNT(*) FROM EMPLEADOS WHERE NOMBRE IN ('$EMP_GER_NOMBRE', '$EMP_VEN_NOMBRE');")" = 0 ] \
    || fatal "escenario" "ya existen los empleados de esta ejecución: no se corre"
[ "$(N "SELECT COUNT(*) FROM PRODUCTOS WHERE NOMBRE LIKE '$PREFIJO';")" = 0 ] \
    || fatal "escenario" "ya hay productos 'ZZ PROM APP': no se corre"
[ "$(N "SELECT COUNT(*) FROM PRODUCTOS WHERE CODIGO LIKE 'ZZPAL${RUN_TAG}%';")" = 0 ] \
    || fatal "escenario" "ya hay códigos de productos de esta ejecución: no se corre"
[ "$(N "SELECT COUNT(*) FROM PROMOCIONES_CREDITO WHERE NOMBRE LIKE '$PREFIJO';")" = 0 ] \
    || fatal "escenario" "ya hay promociones con el tag de esta ejecución: no se corre"
[ "$(N "SELECT COUNT(*) FROM MARCAS WHERE NOMBRE IN ('$MARCA_ACTIVA', '$MARCA_INACTIVA');")" = 0 ] \
    || fatal "escenario" "ya existen las marcas de prueba: no se corre"
[ "$(N "SELECT CONCAT(PLAZO_MAXIMO_MESES, '|', INICIAL_MINIMA_PCT) FROM POLITICAS_CREDITO WHERE VIGENTE = 1;")" = '12|20.00' ] \
    || fatal "escenario" "la politica vigente de la lab no es plazo 12 e inicial 20.00"
SNAP_ANTES="$(N "$SNAP_SQL")" || fatal "escenario" "no se pudo tomar la foto de promociones y tasas"
RESTAURAR=1
D30="$(N "SELECT DATE_FORMAT(CURDATE() + INTERVAL 30 DAY, '%Y-%m-%d');")"
D40="$(N "SELECT DATE_FORMAT(CURDATE() + INTERVAL 40 DAY, '%Y-%m-%d');")"
D60="$(N "SELECT DATE_FORMAT(CURDATE() + INTERVAL 60 DAY, '%Y-%m-%d');")"
D90="$(N "SELECT DATE_FORMAT(CURDATE() + INTERVAL 90 DAY, '%Y-%m-%d');")"
[[ "$D30$D40$D60$D90" =~ ^[0-9-]{40}$ ]] || fatal "escenario" "no se pudieron calcular las fechas"
trap limpiar EXIT

MID="$(N "INSERT INTO MARCAS (NOMBRE, ESTADO) VALUES ('$MARCA_ACTIVA', 'ACTIVA'); SELECT LAST_INSERT_ID();")" \
    || fatal "escenario" "no se pudo crear la marca activa"
[[ "$MID" =~ ^[0-9]+$ && "$MID" != 0 ]] || fatal "escenario" "no se obtuvo el ID de la marca activa"
ID_MARCAS="$MID"
MID_INACTIVA="$(N "INSERT INTO MARCAS (NOMBRE, ESTADO) VALUES ('$MARCA_INACTIVA', 'INACTIVA'); SELECT LAST_INSERT_ID();")" \
    || fatal "escenario" "no se pudo crear la marca inactiva"
[[ "$MID_INACTIVA" =~ ^[0-9]+$ && "$MID_INACTIVA" != 0 ]] || fatal "escenario" "no se obtuvo el ID de la marca inactiva"
ID_MARCAS+=",$MID_INACTIVA"

ID_EMP_GER="$(N "INSERT INTO EMPLEADOS (NOMBRE, CEDULA, CARGO, SALARIO, TELEFONO, EMAIL, FECHA_INGRESO) VALUES ('$EMP_GER_NOMBRE', '$CED_GER', 'QA', 1000, '$PHONE_GER', '$EMAIL_GER', DATE_SUB(CURDATE(), INTERVAL 1 MONTH)); SELECT LAST_INSERT_ID();")" \
    || fatal "escenario" "no se pudo crear el empleado GERENTE"
[[ "$ID_EMP_GER" =~ ^[0-9]+$ && "$ID_EMP_GER" != 0 ]] || fatal "escenario" "no se obtuvo el ID del empleado GERENTE"
ID_EMPLEADOS="$ID_EMP_GER"
ID_EMP_VEN="$(N "INSERT INTO EMPLEADOS (NOMBRE, CEDULA, CARGO, SALARIO, TELEFONO, EMAIL, FECHA_INGRESO) VALUES ('$EMP_VEN_NOMBRE', '$CED_VEN', 'QA', 1000, '$PHONE_VEN', '$EMAIL_VEN', DATE_SUB(CURDATE(), INTERVAL 1 MONTH)); SELECT LAST_INSERT_ID();")" \
    || fatal "escenario" "no se pudo crear el empleado VENDEDOR"
[[ "$ID_EMP_VEN" =~ ^[0-9]+$ && "$ID_EMP_VEN" != 0 ]] || fatal "escenario" "no se obtuvo el ID del empleado VENDEDOR"
ID_EMPLEADOS+=",$ID_EMP_VEN"
ID_USER_GER="$(N "INSERT INTO USUARIOS (ID_EMPLEADO, ID_ROL, USUARIO, CONTRASENA, ESTADO, SALT_LOGIN, ITER_LOGIN, CLAVE_SERVIDOR) SELECT $ID_EMP_GER, R.ID_ROL, '$GER_USER', A.CONTRASENA, 'ACTIVO', A.SALT_LOGIN, A.ITER_LOGIN, A.CLAVE_SERVIDOR FROM ROLES R JOIN USUARIOS A ON A.USUARIO = '$ADMIN_USER' WHERE R.NOMBRE_ROL = 'GERENTE'; SELECT LAST_INSERT_ID();")" \
    || fatal "escenario" "no se pudo crear el usuario GERENTE"
[[ "$ID_USER_GER" =~ ^[0-9]+$ && "$ID_USER_GER" != 0 ]] || fatal "escenario" "no se obtuvo el ID del usuario GERENTE"
ID_USUARIOS="$ID_USER_GER"
ID_USER_VEN="$(N "INSERT INTO USUARIOS (ID_EMPLEADO, ID_ROL, USUARIO, CONTRASENA, ESTADO, SALT_LOGIN, ITER_LOGIN, CLAVE_SERVIDOR) SELECT $ID_EMP_VEN, R.ID_ROL, '$VEN_USER', A.CONTRASENA, 'ACTIVO', A.SALT_LOGIN, A.ITER_LOGIN, A.CLAVE_SERVIDOR FROM ROLES R JOIN USUARIOS A ON A.USUARIO = '$ADMIN_USER' WHERE R.NOMBRE_ROL = 'VENDEDOR'; SELECT LAST_INSERT_ID();")" \
    || fatal "escenario" "no se pudo crear el usuario VENDEDOR"
[[ "$ID_USER_VEN" =~ ^[0-9]+$ && "$ID_USER_VEN" != 0 ]] || fatal "escenario" "no se obtuvo el ID del usuario VENDEDOR"
ID_USUARIOS+=",$ID_USER_VEN"
ok "escenario armado (politica 12 / 20.00; fixtures GERENTE y VENDEDOR; sin promociones ZZ PROM APP)"

# 21 productos ZZ PROM APP LISTA (mas de 20: el selector muestra 20 y avisa). Se borran al salir.
ID_PRODUCTOS=""
for i in $(seq -w 1 21); do
    id_producto="$(N "INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, P_COMPRA, CODIGO, ESTADO, ES_REPUESTO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR, EXENTO_ITBIS) VALUES ('ZZ PROM APP LISTA $i $DISPLAY_TAG', 'ZZ PROM APP lista larga', 10.00, 5.00, 'ZZPAL${RUN_TAG}$i', 'ACTIVO', 0, 1, 1, (SELECT MIN(ID_PROVEEDOR) FROM PROVEEDORES), 0); SELECT LAST_INSERT_ID();")" \
        || fatal "escenario" "no se pudo crear el producto $i de la lista"
    [[ "$id_producto" =~ ^[0-9]+$ && "$id_producto" != 0 ]] || fatal "escenario" "no se obtuvo el ID del producto $i"
    ID_PRODUCTOS="${ID_PRODUCTOS:+$ID_PRODUCTOS,}$id_producto"
done
[[ "$ID_PRODUCTOS" =~ ^([0-9]+,){20}[0-9]+$ ]] || fatal "escenario" "no se obtuvieron los 21 IDs de productos de prueba"
ok "escenario: 21 productos ZZ PROM APP LISTA para la lista larga"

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
# elegir <etiqueta>: espera la opcion en el menu nuevo y responde su numero (etiqueta sin parentesis ni punto).
elegir() {
    espera E "^[0-9]+\\. $1 *\$" || return 1
    local n
    n="$(sed 's/\x1b\[[0-9;]*m//g' "$OUT" | grep -E "^[0-9]+\\. $1 *\$" | tail -1 | cut -d. -f1)"
    avanzar
    escribir "$n\n"
}
# paso <aviso> <respuesta>: espera el aviso nuevo y responde (vacio = Enter).
paso() {
    local aviso="$1" respuesta="$2"
    case "$aviso" in
        'Nombre de la promocion: ')
            [[ "$respuesta" == 'ZZ PROM APP '* ]] && respuesta="$respuesta $DISPLAY_TAG"
            ;;
        'Nombre ['*)
            aviso="${aviso%]: } $DISPLAY_TAG]: "
            [[ "$respuesta" == 'ZZ PROM APP '* ]] && respuesta="$respuesta $DISPLAY_TAG"
            ;;
        'Cambiar la marca ZZ MARCA APP ACTIVA ('*)
            aviso="${aviso/ZZ MARCA APP ACTIVA (/ZZ MARCA APP ACTIVA $DISPLAY_TAG (}"
            ;;
    esac
    espera F "$aviso" || { fallo "$aviso" "la app no pidio el dato"; return 1; }
    avanzar
    escribir "$respuesta\n"
}
# El texto del alcance puede ampliarse al agregar marca; espera el aviso completo.
paso_alcance() {
    local defecto="${2:-}" patron='Alcance \(1 = general, 2 = categoria, 3 = producto[^:]*'
    [ -z "$defecto" ] || patron+=" \\[$defecto\\]"
    espera E "$patron: " \
        || { fallo "alcance" "la app no pidio el alcance"; return 1; }
    avanzar; escribir "$1\n"
}
# visto <texto>: aparece en cualquier parte de la sesion (sin colores).
visto() { sed 's/\x1b\[[0-9;]*m//g' "$OUT" | grep -F -- "$1" >/dev/null; }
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
# id_de <aviso>: ultimo numero de '<aviso> #<id>' en la sesion.
id_de() { sed 's/\x1b\[[0-9;]*m//g' "$OUT" | grep -oE "$1 #[0-9]+" | tail -1 | grep -oE '[0-9]+$'; }
# Entrar a administrar una promocion por ID: queda en su submenu.
administrar() {  # administrar <id>
    elegir 'Ver o administrar una promocion' || return 1
    paso 'ID de la promocion: ' "$1" || return 1
    espera F "=== PROMOCION #$1 ===" || { fallo "administrar #$1" "no abre el submenu de la promocion"; return 1; }
}
# numero_de <regex>: numero de la ultima linea numerada de la lista que coincide (sin colores).
# (La app no repite lo tecleado: la primera fila queda en la misma linea que el aviso; por eso ' +'.)
numero_de() { sed 's/\x1b\[[0-9;]*m//g' "$OUT" | grep -oE " +[0-9]+\. $1" | tail -1 | grep -oE '[0-9]+' | head -1; }
# Estado en la base (ESTADO) de una promocion por ID.
estado_de() { N "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $1;"; }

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
# 2. GERENTE: Reglas de credito -> Promociones.
# ---------------------------------------------------------------------------
echo "--- 2. GERENTE: menu de promociones ---"
entrar ger "$GER_USER" "$ADMIN_PASS" || fatal "GERENTE" "no entro al submenu de Ventas (login o menu)"
elegir 'Reglas de credito' || fatal "a)" "GERENTE no encuentra Reglas de credito"
espera E '^3\. Promociones *$' && ok "a) GERENTE ve Promociones dentro de Reglas de credito" \
    || fatal "a) Promociones" "falta la opcion 'Promociones' en Reglas de credito"
espera E '^4\. Volver *$' && ok "a) Reglas de credito tiene Volver en la opcion 4" \
    || fallo "a) Volver en 4" "no aparece '4. Volver'"
elegir 'Promociones' || fatal "a)" "no entra a Promociones"
espera F '=== PROMOCIONES DE CREDITO ===' && ok "a) titulo del menu de promociones" \
    || fallo "a) titulo" "falta '=== PROMOCIONES DE CREDITO ==='"
espera E '^1\. Listar promociones *$' && espera E '^2\. Crear promocion *$' \
    && espera E '^3\. Ver o administrar una promocion *$' && ok "a) opciones: listar, crear, ver o administrar" \
    || fallo "a) opciones del menu" "faltan opciones de promociones"

# (c) Listar: la lista muestra las promociones de la lab (sin fixtures propias todavia).
elegir 'Listar promociones' || fatal "c)" "no aparece Listar promociones"
espera F 'ALCANCE' && espera F 'INICIAL / PLAZO' && ok "c) listar: columnas" \
    || fallo "c) listar columnas" "faltan ALCANCE o INICIAL / PLAZO"
espera F 'Presione Enter para volver' || fallo "c) listar" "no vuelve con Enter"
avanzar; escribir '\n'

# (b) Crear: errores de la base y del formato; luego alta general, de categoria y de producto.
elegir 'Crear promocion' || fatal "b)" "no aparece Crear promocion"
paso 'Nombre de la promocion: ' '' && espera F 'Dato obligatorio.' && ok "b) nombre obligatorio" \
    || fallo "b) nombre obligatorio" "falta 'Dato obligatorio.'"
paso 'Nombre de la promocion: ' 'ZZ PROM APP GENERAL'
paso 'Desde (YYYY-MM-DD): ' 'hoy' && espera F 'Formato invalido: use YYYY-MM-DD' && ok "b) fecha con formato invalido se repite" \
    || fallo "b) formato de fecha" "falta 'Formato invalido: use YYYY-MM-DD'"
paso 'Desde (YYYY-MM-DD): ' "$D30"
paso 'Hasta (YYYY-MM-DD): ' "$D60"
paso_alcance '1'
paso 'Inicial minima (%, Enter = de la politica): ' ''
paso 'Plazo maximo (meses, Enter = de la politica): ' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera E 'Promocion creada: #[0-9]+ \(inactiva\)\.' && ok "b) crear general: confirma inactiva" \
    || fallo "b) crear general" "falta 'Promocion creada: #<id> (inactiva).'"
G="$(id_de 'Promocion creada:')"
[[ "$G" =~ ^[0-9]+$ ]] || fatal "b)" "no se obtuvo el ID de la promocion general"
igual "$(N "SELECT CONCAT(ESTADO, '|', IFNULL(INICIAL_MINIMA_PCT, 'N'), '|', IFNULL(PLAZO_MAXIMO_MESES, 'N'), '|', IF(ID_EMPLEADO_CREA IS NULL, 'N', 'S')) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $G;")" \
      'INACTIVA|N|N|S' "b) general: inactiva, sin inicial ni plazo propios, con empleado que la creo"

# l) La busqueda devuelve la marca activa numerada, pero no la inactiva.
elegir 'Crear promocion' || fatal "l)" "no aparece Crear promocion (marca)"
paso 'Nombre de la promocion: ' 'ZZ PROM APP MARCA'
paso 'Desde (YYYY-MM-DD): ' "$D30"
paso 'Hasta (YYYY-MM-DD): ' "$D60"
paso_alcance '4' || fatal "l)" "no pide alcance"
paso 'Marca a buscar (Enter = todas): ' 'ZZ MARCA APP' || fatal "l) marca" "no abre el selector de marca"
espera E " +[0-9]+\\. ZZ MARCA APP ACTIVA.*\\(#$MID\\)" || fatal "l) marca" "no lista la marca activa con nombre e ID"
espera F 'Numero de la marca (Enter = cancelar): ' || fatal "l) marca" "no pide numero de marca"
if visto 'ZZ MARCA APP INACTIVA'; then fallo "l) marcas activas" "la lista incluye la marca inactiva"; else ok "l) marcas activas"; fi
n_marca="$(numero_de "ZZ MARCA APP ACTIVA")"
paso 'Numero de la marca (Enter = cancelar): ' "$n_marca" || fatal "l) marca" "no pide numero de marca"
espera E "Marca: ZZ MARCA APP ACTIVA.*\\(#$MID\\)" || fatal "l) marca" "no confirma nombre e ID"
paso 'Inicial minima (%, Enter = de la politica): ' ''
paso 'Plazo maximo (meses, Enter = de la politica): ' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera E 'Promocion creada: #[0-9]+ \(inactiva\)\.' || fatal "l) crear" "no confirma la promocion"
B="$(id_de 'Promocion creada:')"
[[ "$B" =~ ^[0-9]+$ ]] || fatal "l) crear" "no se obtuvo ID"
espera E "Alcance: Marca: ZZ MARCA APP ACTIVA.*\\(#$MID\\)" && ok "l) crear: marca y ID" \
    || fallo "l) crear" "no muestra marca e ID"
igual "$(N "SELECT CONCAT(IFNULL(ID_PRODUCTO, 'N'), '|', IFNULL(ID_CATEGORIA, 'N'), '|', IFNULL(ID_MARCA, 'N')) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $B;")" \
    "N|N|$MID" "l) crear: alcance exclusivo de marca"

elegir 'Listar promociones' || fatal "l) listar" "no aparece Listar promociones"
espera E "ZZ PROM APP MARCA.*Marca: ZZ MARCA APP ACTIVA.*\\(#$MID\\)" && ok "l) listar: marca y ID" \
    || fallo "l) listar" "no muestra marca e ID en la fila"
paso 'Presione Enter para volver' ''
elegir 'Ver o administrar una promocion' || fatal "l) selector" "no aparece administrar"
paso 'ID de la promocion: ' '' || fatal "l) selector" "no pide ID"
espera E "${B} +\\| ZZ PROM APP MARCA.*Marca: ZZ MARCA APP ACTIVA.*\\(#$MID\\)" \
    && ok "l) Enter lista ID, nombre y alcance" || fatal "l) selector" "no lista promocion de marca"
paso 'ID de la promocion: ' "$B" || fatal "l) selector" "no vuelve a pedir ID"
espera F "=== PROMOCION #$B ===" || fatal "l) ver" "no abre la promocion de marca"
elegir 'Ver datos y tabla de tasas' || fatal "l) ver" "no aparece Ver datos"
espera E "Alcance: Marca: ZZ MARCA APP ACTIVA.*\\(#$MID\\)" && ok "l) ver: marca y ID" \
    || fallo "l) ver" "no muestra marca e ID"
elegir 'Editar datos' || fatal "l) editar" "no aparece Editar datos"
paso 'Nombre [ZZ PROM APP MARCA]: ' ''
paso 'Desde (YYYY-MM-DD) [' ''
paso 'Hasta (YYYY-MM-DD) [' ''
paso_alcance '' || fatal "l) editar" "no pide alcance"
paso "Cambiar la marca ZZ MARCA APP ACTIVA (#$MID)? (s/n) [n]: " 'n' || fatal "l) editar" "no muestra marca e ID"
paso 'Inicial minima (%, - = de la politica) [' ''
paso 'Plazo maximo (meses, - = de la politica) [' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera F "Promocion editada: #$B." || fatal "l) editar" "no confirma la edicion"
espera E "Alcance: Marca: ZZ MARCA APP ACTIVA.*\\(#$MID\\)" && ok "l) editar: marca y ID" \
    || fallo "l) editar" "no muestra marca e ID"
igual "$(N "SELECT CONCAT(IFNULL(ID_PRODUCTO, 'N'), '|', IFNULL(ID_CATEGORIA, 'N'), '|', IFNULL(ID_MARCA, 'N')) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $B;")" \
    "N|N|$MID" "l) editar: conserva alcance de marca"
elegir 'Volver' || fatal "l) editar" "no vuelve al menu"

# m) Descuento de venta (promociones-venta T2): crear con monto por unidad, verlo en la lista y la
#    ficha, editar a porcentaje, Enter conserva y un porcentaje fuera de rango no cambia nada.
elegir 'Crear promocion' || fatal "m) crear" "no aparece Crear promocion"
paso 'Nombre de la promocion: ' 'ZZ PROM APP DESCUENTO'
paso 'Desde (YYYY-MM-DD): ' "$D30"
paso 'Hasta (YYYY-MM-DD): ' "$D40"
paso_alcance '1'
paso 'Inicial minima (%, Enter = de la politica): ' ''
paso 'Plazo maximo (meses, Enter = de la politica): ' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [1]: ' '3' \
    && ok "m) crear: pide el tipo de descuento (Enter = sin descuento)" || fatal "m) crear" "no pide el descuento"
paso 'Monto de descuento por unidad (RD$): ' '500'
espera E 'Promocion creada: #[0-9]+ \(inactiva\)\.' || fatal "m) crear" "no confirma la promocion"
DS="$(id_de 'Promocion creada:')"
igual "$(N "SELECT CONCAT(TIPO_DESCUENTO, '|', VALOR_DESCUENTO) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $DS;")" \
    'MONTO|500.00' "m) crear: guarda monto por unidad"
elegir 'Listar promociones' || fatal "m) listar" "no aparece Listar promociones"
espera E "ZZ PROM APP DESCUENTO.*\| RD\\\$500\.00 por unidad" && ok "m) listar: columna de descuento" \
    || fallo "m) listar" "no muestra 'RD$500.00 por unidad'"
paso 'Presione Enter para volver' ''
elegir 'Ver o administrar una promocion' || fatal "m) ver" "no aparece administrar"
paso 'ID de la promocion: ' "$DS"
espera F "=== PROMOCION #$DS ===" || fatal "m) ver" "no abre la promocion"
elegir 'Ver datos y tabla de tasas' || fatal "m) ver" "no aparece Ver datos"
espera F 'Descuento: RD$500.00 por unidad' && ok "m) ver: muestra el descuento" || fallo "m) ver" "falta 'Descuento: RD$500.00 por unidad'"
elegir 'Editar datos' || fatal "m) editar" "no aparece Editar datos"
paso 'Nombre [ZZ PROM APP DESCUENTO]: ' ''
paso 'Desde (YYYY-MM-DD) [' ''
paso 'Hasta (YYYY-MM-DD) [' ''
paso_alcance '' || fatal "m) editar" "no pide alcance"
paso 'Inicial minima (%, - = de la politica) [' ''
paso 'Plazo maximo (meses, - = de la politica) [' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [3]: ' '2' \
    && ok "m) editar: el tipo actual es el default" || fatal "m) editar" "no muestra el tipo actual"
paso 'Porcentaje de descuento (%): ' '12.5'
espera F "Promocion editada: #$DS." || fatal "m) editar" "no confirma la edicion"
igual "$(N "SELECT CONCAT(TIPO_DESCUENTO, '|', VALOR_DESCUENTO) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $DS;")" \
    'PORCENTAJE|12.50' "m) editar: cambia a porcentaje"
elegir 'Editar datos' || fatal "m) editar" "no aparece Editar datos (2)"
paso 'Nombre [ZZ PROM APP DESCUENTO]: ' ''
paso 'Desde (YYYY-MM-DD) [' ''
paso 'Hasta (YYYY-MM-DD) [' ''
paso_alcance '' || fatal "m) editar" "no pide alcance (2)"
paso 'Inicial minima (%, - = de la politica) [' ''
paso 'Plazo maximo (meses, - = de la politica) [' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [2]: ' ''
paso 'Porcentaje de descuento (%) [12.50]: ' '' && ok "m) editar: muestra el valor actual" || fatal "m) editar" "no muestra el valor actual"
espera F "Promocion editada: #$DS." || fatal "m) editar" "no confirma la edicion (2)"
igual "$(N "SELECT CONCAT(TIPO_DESCUENTO, '|', VALOR_DESCUENTO) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $DS;")" \
    'PORCENTAJE|12.50' "m) editar: Enter conserva el descuento"
elegir 'Editar datos' || fatal "m) editar" "no aparece Editar datos (3)"
paso 'Nombre [ZZ PROM APP DESCUENTO]: ' ''
paso 'Desde (YYYY-MM-DD) [' ''
paso 'Hasta (YYYY-MM-DD) [' ''
paso_alcance '' || fatal "m) editar" "no pide alcance (3)"
paso 'Inicial minima (%, - = de la politica) [' ''
paso 'Plazo maximo (meses, - = de la politica) [' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [2]: ' ''
paso 'Porcentaje de descuento (%) [12.50]: ' '150'
espera F 'ERROR: EL PORCENTAJE DE DESCUENTO DEBE ESTAR ENTRE 0.01 Y 100.' && ok "m) editar: mensaje de la base" \
    || fallo "m) editar" "no muestra el mensaje de porcentaje fuera de rango"
igual "$(N "SELECT CONCAT(TIPO_DESCUENTO, '|', VALOR_DESCUENTO) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $DS;")" \
    'PORCENTAJE|12.50' "m) editar: el rechazo no cambia el descuento"
elegir 'Volver' || fatal "m) editar" "no vuelve al menu"

elegir 'Crear promocion' || fatal "b)" "no aparece Crear promocion (2)"
paso 'Nombre de la promocion: ' 'ZZ PROM APP RAM'
paso 'Desde (YYYY-MM-DD): ' "$D30"
paso 'Hasta (YYYY-MM-DD): ' "$D60"
paso_alcance '2'
espera F 'Categoria a buscar (Enter = todas): ' || fallo "k) categoria" "no pide buscar categoria"
avanzar; escribir '\n'
espera E ' +[0-9]+\. RAM \(#3\)$' && ok "k) categoria: lista numerada de categorias activas" \
    || fallo "k) categoria: lista" "falta la fila numerada 'RAM (#3)'"
n_cat="$(numero_de 'RAM \(#3\)')"
paso 'Numero de la categoria (Enter = cancelar): ' "$n_cat"
espera F 'Categoria: RAM (#3)' && ok "k) categoria: confirma la eleccion" || fallo "k) categoria: confirma" "falta 'Categoria: RAM (#3)'"
paso 'Inicial minima (%, Enter = de la politica): ' '30'
paso 'Plazo maximo (meses, Enter = de la politica): ' '6'
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera E 'Promocion creada: #[0-9]+ \(inactiva\)\.' || fallo "b) crear categoria" "no confirma la alta"
R="$(id_de 'Promocion creada:')"
CNOM="$(N "SELECT NOMBRE FROM CATEGORIAS WHERE ID_CATEGORIA = 3;")"
espera F "Alcance: Categoria: $CNOM (#3)" && ok "b) crear categoria: confirma el nombre del alcance" \
    || fallo "b) confirmacion categoria" "falta 'Alcance: Categoria: $CNOM (#3)'"
igual "$(N "SELECT CONCAT(ID_CATEGORIA, '|', IFNULL(ID_PRODUCTO, 'N'), '|', INICIAL_MINIMA_PCT, '|', PLAZO_MAXIMO_MESES) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $R;")" \
      '3|N|30.00|6' "b) categoria 3: inicial 30 y plazo 6 propios"

elegir 'Crear promocion' || fatal "b)" "no aparece Crear promocion (3)"
paso 'Nombre de la promocion: ' 'ZZ PROM APP MAL'
paso 'Desde (YYYY-MM-DD): ' "$D60"
paso 'Hasta (YYYY-MM-DD): ' "$D30"
paso_alcance '1'
paso 'Inicial minima (%, Enter = de la politica): ' ''
paso 'Plazo maximo (meses, Enter = de la politica): ' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera F 'ERROR: LA FECHA DE FIN ES ANTERIOR A LA DE INICIO.' && ok "b) fin anterior al inicio: mensaje exacto de la base" \
    || fallo "b) fin anterior" "falta el mensaje exacto de la base"

PNOM="$(N "SELECT NOMBRE FROM PRODUCTOS WHERE ID_PRODUCTO = 2;")"
elegir 'Crear promocion' || fatal "b)" "no aparece Crear promocion (4)"
paso 'Nombre de la promocion: ' 'ZZ PROM APP PRODUCTO'
paso 'Desde (YYYY-MM-DD): ' "$D30"
paso 'Hasta (YYYY-MM-DD): ' "$D60"
paso_alcance '3'
espera F 'Buscar producto por: 1. Nombre o codigo 2. Categoria 3. Marca' \
    && ok "k) producto: menu de busqueda por nombre o codigo, categoria o marca" \
    || fallo "k) menu de busqueda" "falta 'Buscar producto por: 1. Nombre o codigo 2. Categoria 3. Marca'"
paso 'Modo (1-3, Enter = cancelar): ' '9'
espera F 'Valor invalido: elija 1, 2 o 3.' && ok "k) modo invalido: se repite" \
    || fallo "k) modo invalido" "falta 'Valor invalido: elija 1, 2 o 3.'"
paso 'Modo (1-3, Enter = cancelar): ' '2'
paso 'Categoria a buscar (Enter = cancelar): ' 'NADA'
espera F "Sin resultados para 'NADA'. Pruebe otra busqueda." && ok "k) sin resultados: mensaje y vuelve a buscar" \
    || fallo "k) sin resultados" "falta el mensaje de sin resultados"
paso 'Modo (1-3, Enter = cancelar): ' '2'
paso 'Categoria a buscar (Enter = cancelar): ' 'tarjeta'
espera E ' +[0-9]+\. LAB QA Graphics Card 85K \| TARJETA DE VIDEO \| MSI \| \$[0-9.]+$' \
    && ok "k) lista: nombre, categoria, marca y precio" \
    || fallo "k) lista" "falta la fila numerada con nombre, categoria, marca y precio"
paso 'Numero de la lista (Enter = buscar de nuevo): ' '99'
espera F 'Numero invalido: elija un numero de la lista' && ok "k) numero invalido: mensaje claro" \
    || fallo "k) numero invalido" "falta 'Numero invalido: elija un numero de la lista'"
paso 'Modo (1-3, Enter = cancelar): ' '3'
paso 'Marca a buscar (Enter = cancelar): ' 'msi'
espera E ' +[0-9]+\. LAB QA Graphics Card 85K \|' || fallo "k) marca" "la marca MSI no lista el producto"
n_prod="$(numero_de 'LAB QA Graphics Card 85K \|')"
paso 'Numero de la lista (Enter = buscar de nuevo): ' "$n_prod"
espera F "Producto: $PNOM (#2)" && ok "k) producto: confirma 'Producto: <nombre> (#id)'" \
    || fallo "k) producto: confirma" "falta 'Producto: $PNOM (#2)'"
paso 'Inicial minima (%, Enter = de la politica): ' ''
paso 'Plazo maximo (meses, Enter = de la politica): ' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera E 'Promocion creada: #[0-9]+ \(inactiva\)\.' || fallo "b) crear producto" "no confirma la alta"
P="$(id_de 'Promocion creada:')"
espera F "Alcance: Producto: $PNOM (#2)" && ok "b) crear producto: confirma el nombre del alcance" \
    || fallo "b) confirmacion producto" "falta 'Alcance: Producto: $PNOM (#2)'"
igual "$(N "SELECT CONCAT(IFNULL(ID_CATEGORIA, 'N'), '|', ID_PRODUCTO) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $P;")" \
      'N|2' "b) producto 2: alcance de producto"

# k) Producto por codigo (una coincidencia) para una promocion de producto 1 (la editamos luego).
elegir 'Crear promocion' || fatal "k)" "no aparece Crear promocion (EDITA)"
paso 'Nombre de la promocion: ' 'ZZ PROM APP EDITA'
paso 'Desde (YYYY-MM-DD): ' "$D30"
paso 'Hasta (YYYY-MM-DD): ' "$D60"
paso_alcance '3'
paso 'Modo (1-3, Enter = cancelar): ' '1'
paso 'Nombre o codigo a buscar (Enter = cancelar): ' 'LAB-QA-001'
espera F 'Numero de la lista (Enter = buscar de nuevo): ' || fallo "k) codigo" "no lista el producto por codigo"
n_cod="$(numero_de 'LAB QA Laptop 30K \|')"
paso 'Numero de la lista (Enter = buscar de nuevo): ' "$n_cod"
espera F 'Producto: LAB QA Laptop 30K (#1)' && ok "k) codigo exacto: un resultado" \
    || fallo "k) codigo" "falta 'Producto: LAB QA Laptop 30K (#1)'"
paso 'Inicial minima (%, Enter = de la politica): ' ''
paso 'Plazo maximo (meses, Enter = de la politica): ' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera E 'Promocion creada: #[0-9]+ \(inactiva\)\.' || fallo "k) crear EDITA" "no confirma la alta"
EDI="$(id_de 'Promocion creada:')"

# k) Cancelar: sin resultados, lista larga (21 coincidencias: se muestran 20 y aviso), Enter para salir.
elegir 'Crear promocion' || fatal "k)" "no aparece Crear promocion (CANCELA)"
paso 'Nombre de la promocion: ' 'ZZ PROM APP CANCELA'
paso 'Desde (YYYY-MM-DD): ' "$D30"
paso 'Hasta (YYYY-MM-DD): ' "$D60"
paso_alcance '3'
paso 'Modo (1-3, Enter = cancelar): ' '1'
paso 'Nombre o codigo a buscar (Enter = cancelar): ' 'ZZ NO EXISTE'
espera F "Sin resultados para 'ZZ NO EXISTE'. Pruebe otra busqueda." || fallo "k) sin resultados (2)" "falta el mensaje"
paso 'Modo (1-3, Enter = cancelar): ' '1'
paso 'Nombre o codigo a buscar (Enter = cancelar): ' 'ZZ PROM APP LISTA'
espera F 'Coincidencias: 21' && espera F 'Se muestran las primeras 20 de 21. Refine la busqueda para ver las demas.' \
    && espera E ' +20\. ZZ PROM APP LISTA 20 .*\|' \
    && ok "k) lista larga: 20 filas y aviso de que hay 21" \
    || fallo "k) lista larga" "falta el aviso 'Se muestran las primeras 20 de 21' o la fila 20"
patron_21=' +21\. ZZ PROM APP LISTA'
if sed 's/\x1b\[[0-9;]*m//g' "$OUT" | grep -E "$patron_21" >/dev/null; then
    fallo "k) lista larga: sin fila 21" "la fila 21 se muestra"
else ok "k) lista larga: la fila 21 no se muestra"; fi
paso 'Numero de la lista (Enter = buscar de nuevo): ' ''
paso 'Modo (1-3, Enter = cancelar): ' ''
espera F 'Operacion cancelada: no se creo la promocion.' && igual "$(N "SELECT COUNT(*) FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZ PROM APP CANCELA $DISPLAY_TAG';")" 0 "k) cancelar: no se crea la promocion" \
    || fallo "k) cancelar" "no cancela o creo la promocion"

# (d) Ver la general: sin tabla propia y con la politica en inicial y plazo.
administrar "$G" || fatal "d)" "no abre la promocion general"
elegir 'Ver datos y tabla de tasas' || fatal "d)" "no aparece Ver datos"
espera F 'Estado: INACTIVA' && espera F 'Alcance: General' && espera F 'Inicial minima: de la politica' \
    && espera F 'Plazo maximo: de la politica' && espera F 'Sin tabla propia: usa la tabla de la politica vigente.' \
    && ok "d) ver: general, inactiva, de la politica, sin tabla propia" \
    || fallo "d) ver general" "faltan datos de la promocion general"

# (e) Editar datos (inactiva): renombrar, fijar inicial y plazo propios.
elegir 'Editar datos' || fatal "e)" "no aparece Editar datos"
paso 'Nombre [ZZ PROM APP GENERAL]: ' 'ZZ PROM APP GENERAL B'
paso 'Desde (YYYY-MM-DD) [' ''
paso 'Hasta (YYYY-MM-DD) [' ''
paso_alcance '' '1'
paso 'Inicial minima (%, - = de la politica) [' '30'
paso 'Plazo maximo (meses, - = de la politica) [' '6'
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera F "Promocion editada: #$G." && ok "e) editar: confirma" || fallo "e) editar" "falta 'Promocion editada: #$G.'"
espera F 'Alcance: General' && ok "e) editar: confirma el alcance General" || fallo "e) editar alcance" "falta 'Alcance: General'"
igual "$(N "SELECT CONCAT(NOMBRE, '|', INICIAL_MINIMA_PCT, '|', PLAZO_MAXIMO_MESES) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $G;")" \
      "ZZ PROM APP GENERAL B $DISPLAY_TAG|30.00|6" "e) editar: nombre, inicial 30 y plazo 6 guardados"

# k) Editar con los selectores: EDITA (producto 1) cambia a otro producto con el mismo alcance, y
# luego pasa a categoria; R (categoria 3) mantiene su alcance con Enter y 'n'. Sale del submenu de G
# y vuelve a el al final (la seccion (f) sigue en G).
elegir 'Volver' || fatal "k) editar" "no sale del submenu de la general"
administrar "$EDI" || fatal "k) editar" "no abre EDITA"
elegir 'Editar datos' || fatal "k) editar" "no aparece Editar datos (EDITA)"
paso 'Nombre [ZZ PROM APP EDITA]: ' ''
paso 'Desde (YYYY-MM-DD) [' ''
paso 'Hasta (YYYY-MM-DD) [' ''
paso_alcance '' '3'
paso 'Cambiar el producto LAB QA Laptop 30K (#1)? (s/n) [n]: ' 's'
paso 'Modo (1-3, Enter = cancelar): ' '1'
paso 'Nombre o codigo a buscar (Enter = cancelar): ' 'LAB-QA-002'
espera F 'Numero de la lista (Enter = buscar de nuevo): ' || fallo "k) editar producto" "no lista el producto nuevo"
n_ed="$(numero_de 'LAB QA Graphics Card 85K \|')"
paso 'Numero de la lista (Enter = buscar de nuevo): ' "$n_ed"
espera F 'Producto: LAB QA Graphics Card 85K (#2)' && ok "k) editar: elige producto con el selector" \
    || fallo "k) editar producto" "falta 'Producto: LAB QA Graphics Card 85K (#2)'"
paso 'Inicial minima (%, - = de la politica) [' ''
paso 'Plazo maximo (meses, - = de la politica) [' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera F "Promocion editada: #$EDI." && igual "$(N "SELECT CONCAT(IFNULL(ID_CATEGORIA, 'N'), '|', ID_PRODUCTO) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $EDI;")" 'N|2' "k) editar: producto 2 guardado" \
    || fallo "k) editar producto" "no guarda el producto elegido"
elegir 'Editar datos' || fatal "k) editar" "no aparece Editar datos (EDITA 2)"
paso 'Nombre [ZZ PROM APP EDITA]: ' ''
paso 'Desde (YYYY-MM-DD) [' ''
paso 'Hasta (YYYY-MM-DD) [' ''
paso_alcance '2' '3'
paso 'Categoria a buscar (Enter = todas): ' 'TARJETA'
espera F 'TARJETA DE VIDEO (#2)' || fallo "k) editar categoria" "no lista la categoria"
n_ed2="$(numero_de 'TARJETA DE VIDEO \(#2\)')"
paso 'Numero de la categoria (Enter = cancelar): ' "$n_ed2"
paso 'Inicial minima (%, - = de la politica) [' ''
paso 'Plazo maximo (meses, - = de la politica) [' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera F "Promocion editada: #$EDI." && igual "$(N "SELECT CONCAT(IFNULL(ID_CATEGORIA, 'N'), '|', IFNULL(ID_PRODUCTO, 'N')) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $EDI;")" '2|N' "k) editar: cambia de producto a categoria con el selector" \
    || fallo "k) editar a categoria" "no guarda la categoria elegida"
espera F 'Alcance: Categoria: TARJETA DE VIDEO (#2)' && ok "k) editar: confirma el alcance elegido" \
    || fallo "k) editar: alcance" "falta 'Alcance: Categoria: TARJETA DE VIDEO (#2)'"
elegir 'Volver' || fatal "k) editar" "no vuelve de EDITA"

administrar "$R" || fatal "k) editar" "no abre la categoria R"
elegir 'Editar datos' || fatal "k) editar" "no aparece Editar datos (R)"
paso 'Nombre [ZZ PROM APP RAM]: ' ''
paso 'Desde (YYYY-MM-DD) [' ''
paso 'Hasta (YYYY-MM-DD) [' ''
paso_alcance '' '2'
paso 'Cambiar la categoria RAM (#3)? (s/n) [n]: ' 'n'
paso 'Inicial minima (%, - = de la politica) [30]: ' ''
paso 'Plazo maximo (meses, - = de la politica) [6]: ' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera F "Promocion editada: #$R." && igual "$(N "SELECT ID_CATEGORIA FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $R;")" 3 "k) editar: Enter mantiene el alcance y 'n' no cambia la categoria" \
    || fallo "k) editar R" "cambio la categoria sin pedirlo"
elegir 'Volver' || fatal "k) editar" "no vuelve de R"
administrar "$G" || fatal "k) editar" "no vuelve a la general"
# (f) Tabla de tasas de la general: solape y tasa ajena con mensajes de la base; agregar, cambiar y borrar.
elegir 'Agregar tasa' || fatal "f)" "no aparece Agregar tasa"
paso 'Plazo desde (meses): ' '1'
paso 'Plazo hasta (meses, vacio = sin limite): ' '6'
paso 'Inicial desde (%): ' '30'
paso 'Inicial hasta (%, vacio = sin limite): ' '49.99'
paso 'Tasa anual (%): ' '18'
espera F 'Tasa agregada: #' && espera F 'plazo 1 a 6 meses, inicial 30% a 49.99%' && ok "f) agregar tasa: rango humano" \
    || fallo "f) agregar tasa" "no confirma la tasa con su rango"
T1="$(id_de 'Tasa agregada:')"
elegir 'Agregar tasa' || fatal "f)" "no aparece Agregar tasa (2)"
paso 'Plazo desde (meses): ' '1'
paso 'Plazo hasta (meses, vacio = sin limite): ' '6'
paso 'Inicial desde (%): ' '40'
paso 'Inicial hasta (%, vacio = sin limite): ' ''
paso 'Tasa anual (%): ' '5'
espera F 'ERROR: EL RANGO DE PLAZO E INICIAL SE SOLAPA CON OTRA FILA DE LA MISMA TABLA DE TASAS.' \
    && ok "f) solape dentro de la promocion: mensaje exacto de la base" \
    || fallo "f) solape" "falta el mensaje exacto de solape"
elegir 'Agregar tasa' || fatal "f)" "no aparece Agregar tasa (3)"
paso 'Plazo desde (meses): ' '1'
paso 'Plazo hasta (meses, vacio = sin limite): ' '6'
paso 'Inicial desde (%): ' '50'
paso 'Inicial hasta (%, vacio = sin limite): ' ''
paso 'Tasa anual (%): ' '22'
espera F 'Tasa agregada: #' && espera F 'inicial 50% a sin limite' && ok "f) agregar tasa: 50% a sin limite" \
    || fallo "f) agregar 50%" "no confirma la fila de 50 % o mas"
T3="$(id_de 'Tasa agregada:')"
elegir 'Cambiar tasa' || fatal "f)" "no aparece Cambiar tasa"
paso 'ID de la tasa: ' "$T1"
paso 'Plazo desde (meses) [1]: ' ''
paso 'Plazo hasta (meses, - = sin limite) [6]: ' ''
paso 'Inicial desde (%) [30]: ' ''
paso 'Inicial hasta (%, - = sin limite) [49.99]: ' ''
paso 'Tasa anual (%) [18.00]: ' '18.5'
espera F "Tasa cambiada: #$T1" && espera F '18.50' && ok "f) cambiar tasa: confirma y muestra 18.50" \
    || fallo "f) cambiar tasa" "no confirma la tasa nueva"
elegir 'Borrar tasa' || fatal "f)" "no aparece Borrar tasa"
paso 'ID de la tasa a borrar: ' '999999'
espera F 'ERROR: LA TASA NO ESTA EN UNA PROMOCION.' && ok "f) borrar tasa ajena: mensaje exacto de la base" \
    || fallo "f) borrar tasa ajena" "falta 'ERROR: LA TASA NO ESTA EN UNA PROMOCION.'"
elegir 'Borrar tasa' || fatal "f)" "no aparece Borrar tasa (2)"
paso 'ID de la tasa a borrar: ' "$T3"
espera F "Tasa borrada: #$T3." && ok "f) borrar tasa propia" || fallo "f) borrar tasa" "falta 'Tasa borrada: #$T3.'"
elegir 'Agregar tasa' || fatal "f)" "no aparece Agregar tasa (4)"
paso 'Plazo desde (meses): ' '1'
paso 'Plazo hasta (meses, vacio = sin limite): ' '6'
paso 'Inicial desde (%): ' '50'
paso 'Inicial hasta (%, vacio = sin limite): ' ''
paso 'Tasa anual (%): ' '22'
espera F 'Tasa agregada: #' || fallo "f) volver a agregar 50%" "no confirma"
T3="$(id_de 'Tasa agregada:')"

# (g) Validar: la general ya cubre plazo 1..6 e inicial 30..100 (VALIDO).
elegir 'Validar' || fatal "g)" "no aparece Validar"
espera F 'Promocion VALIDA: sin huecos, solapes ni promociones pisadas.' && ok "g) validar: tabla completa es VALIDA" \
    || fallo "g) validar completa" "falta 'Promocion VALIDA: sin huecos, solapes ni promociones pisadas.'"
elegir 'Volver' || fatal "d)" "no vuelve de la promocion"
espera E '^3\. Ver o administrar una promocion' && ok "g) volver al menu de promociones" || fallo "g) volver" "no vuelve"

# (h) Activar: "n" no cambia nada; "s" activa; activar de nuevo lo rechaza la base.
administrar "$G" || fatal "h)" "no abre la general"
elegir 'Activar' || fatal "h)" "no aparece Activar"
paso "Activar la promocion #$G? (s/n): " 'n'
espera F 'Operacion cancelada: no se cambio nada.' && igual "$(estado_de "$G")" INACTIVA "h) 'n' no activa" \
    || fallo "h) cancelar" "no cancela o cambio el estado"
elegir 'Activar' || fatal "h)" "no aparece Activar (2)"
paso "Activar la promocion #$G? (s/n): " 's'
espera F "Promocion activada: #$G." && igual "$(estado_de "$G")" ACTIVA "h) 's' activa la general" \
    || fallo "h) activar general" "no activa"
elegir 'Activar' || fatal "h)" "no aparece Activar (3)"
paso "Activar la promocion #$G? (s/n): " 's'
espera F 'ERROR: LA PROMOCION YA ESTA ACTIVA.' && ok "h) activar dos veces: mensaje exacto de la base" \
    || fallo "h) activar dos veces" "falta 'ERROR: LA PROMOCION YA ESTA ACTIVA.'"
elegir 'Editar datos' || fatal "h)" "no aparece Editar datos (activa)"
paso 'Nombre [ZZ PROM APP GENERAL B]: ' ''
paso 'Desde (YYYY-MM-DD) [' ''
paso 'Hasta (YYYY-MM-DD) [' ''
paso_alcance '' '1'
paso 'Inicial minima (%, - = de la politica) [' ''
paso 'Plazo maximo (meses, - = de la politica) [' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera F 'ERROR: DESACTIVE LA PROMOCION ANTES DE CAMBIARLA.' && ok "h) activa: editar rechazado con el mensaje de la base" \
    || fallo "h) editar activa" "falta 'ERROR: DESACTIVE LA PROMOCION ANTES DE CAMBIARLA.'"
elegir 'Volver' || fatal "h)" "no vuelve (general)"

# Promocion de categoria 3 con tabla incompleta: activar la rechaza con el conteo y la lista.
administrar "$R" || fatal "h)" "no abre la categoria"
elegir 'Agregar tasa' || fatal "h)" "no aparece Agregar tasa (R)"
paso 'Plazo desde (meses): ' '1'
paso 'Plazo hasta (meses, vacio = sin limite): ' '6'
paso 'Inicial desde (%): ' '30'
paso 'Inicial hasta (%, vacio = sin limite): ' '49.99'
paso 'Tasa anual (%): ' '18'
espera F 'Tasa agregada: #' || fallo "h) tasa R" "no confirma"
elegir 'Activar' || fatal "h)" "no aparece Activar (R)"
paso "Activar la promocion #$R? (s/n): " 's'
espera F 'ERROR: NO SE ACTIVA: LA TABLA DE TASAS TIENE 1 HUECO(S) Y 0 SOLAPE(S). VEA LA VALIDACION.' \
    && espera F 'Lista de huecos y solapes:' && espera F 'HUECO: plazo 1 a 6 meses, inicial 50% a 100%' \
    && ok "h) activar con tabla incompleta: conteo de la base y lista" \
    || fallo "h) tabla incompleta" "falta el conteo, la lista o el hueco"
igual "$(estado_de "$R")" INACTIVA "h) la tabla incompleta deja la promocion inactiva"
elegir 'Agregar tasa' || fatal "h)" "no aparece Agregar tasa (R2)"
paso 'Plazo desde (meses): ' '1'
paso 'Plazo hasta (meses, vacio = sin limite): ' '6'
paso 'Inicial desde (%): ' '50'
paso 'Inicial hasta (%, vacio = sin limite): ' ''
paso 'Tasa anual (%): ' '22'
espera F 'Tasa agregada: #' || fallo "h) tasa R2" "no confirma"
elegir 'Activar' || fatal "h)" "no aparece Activar (R2)"
paso "Activar la promocion #$R? (s/n): " 's'
espera F "Promocion activada: #$R." && ok "h) categoria con tabla completa se activa (niveles distintos pueden solaparse)" \
    || fallo "h) activar categoria" "no activa la categoria"
elegir 'Volver' || fatal "h)" "no vuelve (R)"

# Promocion general que se pisa con la activa G: el alta se crea, la validacion la nombra y activar la rechaza.
elegir 'Crear promocion' || fatal "h)" "no aparece Crear promocion (X)"
paso 'Nombre de la promocion: ' 'ZZ PROM APP SOLAPE'
paso 'Desde (YYYY-MM-DD): ' "$D40"
paso 'Hasta (YYYY-MM-DD): ' "$D90"
paso_alcance '1'
paso 'Inicial minima (%, Enter = de la politica): ' ''
paso 'Plazo maximo (meses, Enter = de la politica): ' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera E 'Promocion creada: #[0-9]+ \(inactiva\)\.' || fallo "h) crear X" "no confirma"
X="$(id_de 'Promocion creada:')"
administrar "$X" || fatal "h)" "no abre X"
elegir 'Validar' || fatal "h)" "no aparece Validar (X)"
espera E "PROMOCION: se pisa con #$G \\(ZZ PROM APP GENERAL B.*\\)" && ok "h) validar: nombra la promocion que se pisa" \
    || fallo "h) validar X" "falta 'PROMOCION: se pisa con #$G (ZZ PROM APP GENERAL B)'"
elegir 'Activar' || fatal "h)" "no aparece Activar (X)"
paso "Activar la promocion #$X? (s/n): " 's'
espera E "ERROR: SE PISA CON LA PROMOCION $G \\(ZZ PROM APP GENERAL B.*\\)\\." \
    && ok "h) activar con solape del mismo nivel: rechazo que nombra la otra" \
    || fallo "h) solape al activar" "falta 'ERROR: SE PISA CON LA PROMOCION $G (ZZ PROM APP GENERAL B).'"
igual "$(estado_de "$X")" INACTIVA "h) el rechazo deja la promocion inactiva"
elegir 'Volver' || fatal "h)" "no vuelve (X)"

# Listado: la general es FUTURA y activa; la categoria, FUTURA y activa; X, INACTIVA.
elegir 'Listar promociones' || fatal "i)" "no aparece Listar promociones (2)"
espera E "ZZ PROM APP GENERAL B.*FUTURA" && espera E 'ZZ PROM APP RAM.*FUTURA' && espera E 'ZZ PROM APP SOLAPE.*INACTIVA' \
    && espera E 'ZZ PROM APP RAM.*Categoria: .*\(#3\).*inicial 30%, plazo 6 meses' \
    && ok "i) listar: estado FUTURA/INACTIVA, alcance y inicial/plazo" \
    || fallo "i) listar" "faltan estados o alcance en la lista"
espera E 'ZZ PROM APP PRODUCTO.*Producto: .*\(#2\).*de la politica' && ok "i) listar: producto y de la politica" \
    || fallo "i) listar producto" "falta la fila del producto"
espera F 'Presione Enter para volver' || fallo "i) listar" "no vuelve con Enter"
PNOM="$(N "SELECT NOMBRE FROM PRODUCTOS WHERE ID_PRODUCTO = 2;")"
CNOM="$(N "SELECT NOMBRE FROM CATEGORIAS WHERE ID_CATEGORIA = 3;")"
visto "Producto: $PNOM (#2)" && visto "Categoria: $CNOM (#3)" && ok "i) listar: muestra el nombre del producto y de la categoria" \
    || fallo "i) listar nombres" "faltan 'Producto: $PNOM (#2)' o 'Categoria: $CNOM (#3)'"
avanzar; escribir '\n'

# i) ver la de producto: su alcance con el nombre.
administrar "$P" || fatal "i) ver producto" "no abre la promocion de producto"
elegir 'Ver datos y tabla de tasas' || fatal "i) ver producto" "no aparece Ver datos"
espera F "Alcance: Producto: $PNOM (#2)" && ok "i) ver: alcance de producto con su nombre" \
    || fallo "i) ver producto" "falta 'Alcance: Producto: $PNOM (#2)'"
elegir 'Volver' || fatal "i) ver producto" "no vuelve (producto)"

# (i) Desactivar, acortar (adelantar y extender), borrar. Desactivar dos veces: mensaje de la base.
administrar "$G" || fatal "i)" "no abre la general (2)"
elegir 'Acortar fecha de fin' || fatal "i)" "no aparece Acortar"
paso 'Nueva fecha de fin (YYYY-MM-DD): ' "$D90"
espera F 'ERROR: ACORTAR SOLO PUEDE ADELANTAR LA FECHA DE FIN.' && ok "i) acortar no extiende: mensaje exacto de la base" \
    || fallo "i) extender" "falta 'ERROR: ACORTAR SOLO PUEDE ADELANTAR LA FECHA DE FIN.'"
elegir 'Editar datos' || fatal "i)" "no aparece Editar datos (activa 2)"
paso 'Nombre [ZZ PROM APP GENERAL B]: ' ''
paso 'Desde (YYYY-MM-DD) [' ''
paso 'Hasta (YYYY-MM-DD) [' ''
paso_alcance '' '1'
paso 'Inicial minima (%, - = de la politica) [' ''
paso 'Plazo maximo (meses, - = de la politica) [' ''
paso 'Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) [' ''
espera F 'ERROR: DESACTIVE LA PROMOCION ANTES DE CAMBIARLA.' || fallo "i) editar activa 2" "no rechaza"
elegir 'Acortar fecha de fin' || fatal "i)" "no aparece Acortar (2)"
paso 'Nueva fecha de fin (YYYY-MM-DD): ' "$D40"
espera F "Fecha de fin acortada: #$G hasta $D40." && igual "$(N "SELECT FECHA_FIN FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $G;")" \
    "$D40" "i) acortar adelanta la fecha de fin" || fallo "i) acortar" "no adelanta la fecha"
elegir 'Desactivar' || fatal "i)" "no aparece Desactivar"
paso "Desactivar la promocion #$G? (s/n): " 's'
espera F "Promocion desactivada: #$G." && igual "$(estado_de "$G")" INACTIVA "i) desactivar" \
    || fallo "i) desactivar" "no desactiva"
elegir 'Desactivar' || fatal "i)" "no aparece Desactivar (2)"
paso "Desactivar la promocion #$G? (s/n): " 's'
espera F 'ERROR: LA PROMOCION YA ESTA INACTIVA.' && ok "i) desactivar dos veces: mensaje exacto de la base" \
    || fallo "i) desactivar dos veces" "falta 'ERROR: LA PROMOCION YA ESTA INACTIVA.'"
elegir 'Borrar' || fatal "i)" "no aparece Borrar (G)"
paso "Borrar la promocion #$G y sus tasas? (s/n): " 's'
espera F "Promocion borrada: #$G." && igual "$(N "SELECT COUNT(*) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $G;")" 0 "i) borrar: la promocion inactiva y sin uso desaparece" \
    || fallo "i) borrar" "no borra la promocion"
# Al borrar, el submenu de la promocion termina solo: la pantalla vuelve al menu de promociones.

# Limpieza desde la app: R (activa) se desactiva y borra; X y P (inactivas) se borran.
for id in "$R" "$X" "$P" "$EDI" "$B"; do
    administrar "$id" || fatal "i) limpieza" "no abre la promocion $id"
    if [ "$id" = "$R" ]; then
        elegir 'Desactivar' || fatal "i) limpieza" "no aparece Desactivar (R)"
        paso "Desactivar la promocion #$R? (s/n): " 's'
        espera F "Promocion desactivada: #$R." || fallo "i) desactivar R" "no desactiva"
    fi
    elegir 'Borrar' || fatal "i) limpieza" "no aparece Borrar ($id)"
    paso "Borrar la promocion #$id y sus tasas? (s/n): " 's'
    espera F "Promocion borrada: #$id." || fallo "i) borrar $id" "no borra"
done

# Id inexistente: la base lo dice tal cual y la pantalla vuelve al menu.
elegir 'Ver o administrar una promocion' || fatal "d)" "no aparece Ver o administrar (inexistente)"
paso 'ID de la promocion: ' '999999'
espera F 'ERROR: LA PROMOCION NO EXISTE.' && ok "d) promocion inexistente: mensaje exacto de la base" \
    || fallo "d) inexistente" "falta 'ERROR: LA PROMOCION NO EXISTE.'"
espera E '^3\. Ver o administrar una promocion' && ok "d) vuelve al menu de promociones tras el error" \
    || fallo "d) vuelta" "no vuelve al menu"

elegir 'Volver' || fatal "a)" "no vuelve de Promociones"
elegir 'Volver' || fatal "a)" "no vuelve de Reglas de credito"
cerrar_app

echo "Nota QA: fixtures ZZ PROM APP y promociones de prueba se borran al salir."
exit 0
