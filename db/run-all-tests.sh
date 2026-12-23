#!/usr/bin/env bash
# Bateria completa de pruebas de aceptacion (automatico).
#
# Prepara el baseline de prueba, corre el build, check-app-sps, los grants de la app y todos los tests de db/ contra BALBU_TECH_TEST.
# Nunca corre contra la base viva: solo acepta BALBU_TECH_TEST o
# BALBU_TECH_TEST_LAB; cualquier otra base se rechaza con exit 2.
#
# Uso:
#   bash db/run-all-tests.sh                 # todo, contra BALBU_TECH_TEST
#   bash db/run-all-tests.sh --dry-run       # lista los tests sin ejecutar
#   bash db/run-all-tests.sh --no-build      # sin compilar (usa el binario actual)
#   bash db/run-all-tests.sh --only nomina   # solo los tests que matcheen
#   bash db/run-all-tests.sh --log-dir /ruta # guarda la salida de cada test
#
# Variables: el .env del repo se carga solo. Lo que venga por entorno gana para
# DB_*; BALBU_USER/BALBU_PASS salen siempre del .env (credenciales de la app en
# TEST), para que un BALBU_* personal del shell no rompa los tests.
#   DB_NAME (default BALBU_TECH_TEST), DB_HOST (default 127.0.0.1 fuera del
#   contenedor), DB_PORT, DB_ADMIN_USER, DB_ADMIN_PASSWORD, DB_ROOT_PASSWORD.
#
# La preparación aplica el mapa vigente de permisos e inserta un cliente/proveedor
# mínimo si faltan. No importa módulos ni toca otras bases.
# Salida: 0 todo verde, 1 algun fallo, 2 error de configuracion o guarda.
set -u

cd "$(dirname "$0")/.." || exit 1

DRY=0
BUILD=1
ONLY=""
LOG_DIR=""
TEST_TIMEOUT="${TEST_TIMEOUT:-300}"

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY=1 ;;
        --no-build) BUILD=0 ;;
        --only)
            shift
            ONLY="${1:-}"
            [ -n "$ONLY" ] || { echo "Falta el patron de --only" >&2; exit 2; }
            ;;
        --log-dir)
            shift
            LOG_DIR="${1:-}"
            [ -n "$LOG_DIR" ] || { echo "Falta la ruta de --log-dir" >&2; exit 2; }
            ;;
        -h|--help)
            sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            echo "Opcion desconocida: $1" >&2
            exit 2
            ;;
    esac
    shift
done

# 1. Capturar lo que el llamador paso por entorno (gana sobre el .env).
CALLER_DB_NAME="${DB_NAME:-}"
CALLER_DB_HOST="${DB_HOST:-}"
CALLER_DB_PORT="${DB_PORT:-}"
CALLER_DB_ADMIN_USER="${DB_ADMIN_USER:-}"
CALLER_DB_ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:-}"
CALLER_DB_ROOT_PASSWORD="${DB_ROOT_PASSWORD:-}"
# BALBU_* no se captura: son las credenciales de la app para los tests y
# salen siempre del .env. Si el shell del usuario tiene BALBU_USER/BALBU_PASS
# exportados (p. ej. su usuario personal), no deben pisar al admin de TEST.

# 2. Cargar el .env del repo. Es la fuente de las credenciales de la bateria.
if [ ! -f .env ]; then
    echo "Falta .env en el repo. La bateria necesita DB_ADMIN_PASSWORD y BALBU_PASS." >&2
    exit 2
fi
set -a
. ./.env
set +a

# 3. Restaurar lo que el llamador paso.
[ -n "$CALLER_DB_HOST" ] && DB_HOST="$CALLER_DB_HOST"
[ -n "$CALLER_DB_PORT" ] && DB_PORT="$CALLER_DB_PORT"
[ -n "$CALLER_DB_ADMIN_USER" ] && DB_ADMIN_USER="$CALLER_DB_ADMIN_USER"
[ -n "$CALLER_DB_ADMIN_PASSWORD" ] && DB_ADMIN_PASSWORD="$CALLER_DB_ADMIN_PASSWORD"
[ -n "$CALLER_DB_ROOT_PASSWORD" ] && DB_ROOT_PASSWORD="$CALLER_DB_ROOT_PASSWORD"

# 4. Base de datos: por defecto TEST; nunca la viva.
if [ -n "$CALLER_DB_NAME" ]; then
    DB_NAME="$CALLER_DB_NAME"
else
    DB_NAME="BALBU_TECH_TEST"
fi
case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) : ;;
    *)
        echo "NO correr la bateria contra $DB_NAME. Usa BALBU_TECH_TEST o BALBU_TECH_TEST_LAB." >&2
        exit 2
        ;;
esac

# 5. Host: dentro del contenedor se usa 'db'; fuera, 127.0.0.1.
if [ -z "$CALLER_DB_HOST" ]; then
    if [ -f /.dockerenv ]; then
        DB_HOST="${DB_HOST:-db}"
    else
        DB_HOST="127.0.0.1"
    fi
fi
DB_PORT="${DB_PORT:-3306}"
export DB_NAME DB_HOST DB_PORT
export BALBU_ALLOW_DEV_LOGIN=1

# 6. Orden de la bateria: primero lo que documenta el P0, despues el resto.
ORDEN=(
    db/test-menus-por-rol.sh
    db/test-nomina.sh
    db/test-nomina-pantalla.sh
    db/test-garantias.sh
    db/test-ventas-ver-iva.sh
    db/test-cobrar-plazo.sh
    db/test-compras.sh
    db/test-historial-garantias-venta.sh
    db/test-borradores-barrido.sh
    db/test-cierre-atomico.sh
    db/test-contrato-borrador.sh
    db/test-contratos-subir.sh
    db/test-asistencia-propia.sh
    db/test-migracion-roles.sh
    db/test-lockout.sh
    db/test-login-servidor.sh
    db/test-permisos-sp.sh
    db/test-login-eof.sh
    db/test-auditoria-permisos.sh
    db/test-auditoria-producto.sh
    db/test-auditoria-sistema.sh
    db/test-auditoria-usuarios.sh
    db/test-bonos.sh
    db/test-bonos-pantalla.sh
    db/test-cambio-clave.sh
    db/test-garantias-reparaciones.sh
    db/test-historial-laboral.sh
    db/test-itbis-exento.sh
    db/test-menus-eof.sh
    db/test-usuarios-despedido.sh
    db/test-cobertura-modulos.sh
    # Estas tres pruebas requieren que el laboratorio no tenga turnos abiertos.
    db/test-caja-abierta.sh
    db/test-caja-app.sh
    db/test-turno-venta-concurrencia.sh
    db/test-formularios-app.sh
    db/test-formularios-f1-app.sh
    db/test-formularios-f2-app.sh
    db/test-formularios-f3-app.sh
    db/test-formularios-f3c-app.sh
    db/test-formularios-f4a-app.sh
    db/test-formularios-f4b-app.sh
    db/test-formularios-f4c-app.sh
    db/test-formularios-f4c2-app.sh
    db/test-resumen-ventas-dia.sh
    db/test-resumen-dia-app.sh
    db/test-verificar-orden-triggers.sh
    db/test-credito-abonos.sh
    db/test-credito-alta.sh
    db/test-credito-esquema.sh
    db/test-credito-perfil-guard.sh
    db/test-credito-perfil.sh
    db/test-credito-pos.sh
    db/test-calculadora-credito.sh
    db/test-login-concurrencia.sh
)

# Requieren condiciones especiales; no se incluyen automaticamente:
# db/test-credito-abonos-concurrencia.sh: turno abierto por una persona.
# db/test-compra-factura.sh: DB_ROOT_PASSWORD para clonar la base.
# db/test-compras-cierre-atomico.sh: permisos para clonar la base (o root).
# db/test-credito-cobro-app.sh: LAB_VENDOR_USER y LAB_VENDOR_PASSWORD.
ESPECIALES=(
    db/test-credito-abonos-concurrencia.sh
    db/test-compra-factura.sh
    db/test-compras-cierre-atomico.sh
    db/test-credito-cobro-app.sh
)

TESTS=()
for t in "${ORDEN[@]}"; do
    [ -f "$t" ] && TESTS+=("$t")
done
ordenados=" ${ORDEN[*]} "
especiales=" ${ESPECIALES[*]} "
for t in db/test-*.sh; do
    [ "$t" = "db/test-run-all-tests.sh" ] && continue
    case "$ordenados" in *" $t "*) continue ;; esac
    case "$especiales" in *" $t "*) continue ;; esac
    TESTS+=("$t")
done

# 7. Filtrar por --only.
SELECCION=()
for t in "${TESTS[@]}"; do
    if [ -n "$ONLY" ]; then
        case "$t" in *"$ONLY"*) SELECCION+=("$t") ;; esac
    else
        SELECCION+=("$t")
    fi
done
if [ "${#SELECCION[@]}" -eq 0 ]; then
    echo "Ningun test matchea '$ONLY'." >&2
    exit 2
fi

# 8. --dry-run: mostrar el plan sin tocar la base.
if [ "$DRY" = "1" ]; then
    echo "Bateria: ${#SELECCION[@]} tests"
    [ -n "$ONLY" ] && echo "Filtro: $ONLY"
    echo "Base: $DB_NAME en $DB_HOST:$DB_PORT"
    echo "Usuario: ${DB_ADMIN_USER:-<sin definir>}"
    if [ "$BUILD" = "1" ] && [ -z "$ONLY" ]; then
        echo "  1. build (bash build.sh)"
        echo "  2. check-app-sps (db/check-app-sps.sh)"
    fi
    printf '  %s\n' "${SELECCION[@]}"
    exit 0
fi

# 9. Credenciales y conexion.
: "${DB_ADMIN_USER:?Falta DB_ADMIN_USER (revisar .env)}"
: "${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
if ! mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" -p"$DB_ADMIN_PASSWORD" \
    -N -e "SELECT 1" >/dev/null 2>&1; then
    echo "FALLO: no conecta a $DB_HOST:$DB_PORT con $DB_ADMIN_USER." >&2
    exit 2
fi

# 9b. Baseline idempotente: la bateria espera el mapa de permisos vigente y al
# menos un cliente/proveedor para los escenarios que solo consultan un MIN/ID.
echo "Preparando baseline de $DB_NAME ..."
if ! bash db/prepare-test-baseline.sh; then
    echo "FALLO: no se pudo preparar el baseline de pruebas." >&2
    exit 2
fi

# 10. Logs.
if [ -z "$LOG_DIR" ]; then
    LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/balbu-bateria.XXXXXX")"
fi
mkdir -p "$LOG_DIR"

echo "Bateria: ${#SELECCION[@]} tests contra $DB_NAME en $DB_HOST:$DB_PORT"
echo "Logs: $LOG_DIR"
echo

fallos=0
fallidos=()

# 11. Build.
if [ "$BUILD" = "1" ] && [ -z "$ONLY" ]; then
    printf '=== build === '
    if bash build.sh >"$LOG_DIR/build.log" 2>&1; then
        echo "OK"
    else
        echo "FALLO"
        echo "El build fallo; no se corre ningun test. Ver $LOG_DIR/build.log" >&2
        exit 1
    fi
fi

# 12. check-app-sps.
if [ -z "$ONLY" ]; then
    printf '=== check-app-sps === '
    if bash db/check-app-sps.sh >"$LOG_DIR/check-app-sps.log" 2>&1; then
        echo "OK"
    else
        echo "FALLO"
        fallos=$((fallos + 1))
        fallidos+=("check-app-sps")
    fi
fi

# 12.b Grants de la app sobre la base de prueba.
# (22/11/2026) La cuenta de la app ya NO conserva privilegios permanentes sobre
# los esquemas de prueba en el servidor de la viva (item 7 del P1: solo le
# quedaba EXECUTE en la viva, que es la forma endurecida). La bateria los repone
# aca, con root, antes de correr los tests. Es idempotente y valida el
# resultado, asi que correrlo de mas no ensucia nada. Corre tambien con --only:
# sin esto, un --only despues del revoke falla con errores de permiso.
printf '=== grants de la app === '
if [ -z "${DB_ROOT_PASSWORD:-}" ]; then
    echo "AVISO (sin DB_ROOT_PASSWORD: se usan los grants que ya tenga la base)"
elif DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" bash db/aplicar-grants.sh "$DB_NAME" \
        >"$LOG_DIR/grants.log" 2>&1; then
    echo "OK"
else
    echo "FALLO"
    fallos=$((fallos + 1))
    fallidos+=("grants")
    tail -n 5 "$LOG_DIR/grants.log" >&2
fi

# 13. Tests.
total=${#SELECCION[@]}
i=0
for t in "${SELECCION[@]}"; do
    i=$((i + 1))
    base="$(basename "$t" .sh)"
    log="$LOG_DIR/$base.log"
    inicio=$(date +%s)
    if timeout "$TEST_TIMEOUT" bash "$t" </dev/null >"$log" 2>&1; then
        estado="OK"
    else
        rc=$?
        if [ "$rc" -eq 124 ]; then
            estado="TIMEOUT"
        else
            estado="FALLO"
        fi
        fallos=$((fallos + 1))
        fallidos+=("$t")
    fi
    fin=$(date +%s)
    printf '[%2d/%2d] %-34s %-7s %3ss\n' "$i" "$total" "$base" "$estado" "$((fin - inicio))"
done

# 14. Resumen.
echo
echo "=== RESUMEN ==="
echo "Base: $DB_NAME en $DB_HOST:$DB_PORT"
echo "Pasan: $((total - fallos)) / $total"
if [ "$fallos" -gt 0 ]; then
    echo "Fallan: $fallos"
    printf '  - %s\n' "${fallidos[@]}"
    echo "Logs: $LOG_DIR"
    exit 1
fi
echo "Todo en verde. Logs: $LOG_DIR"
exit 0
