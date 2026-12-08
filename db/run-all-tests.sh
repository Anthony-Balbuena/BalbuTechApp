#!/usr/bin/env bash
# Reproducible acceptance battery for BALBU_TECH_TEST.
#
# Usage:
#   bash db/run-all-tests.sh
#   bash db/run-all-tests.sh --dry-run
#   bash db/run-all-tests.sh --no-build --only contratos
#   bash db/run-all-tests.sh --log-dir /tmp/balbu-tests
#
# The runner loads .env when present, but explicit DB_* variables win. It never
# permits BALBU_TECH as the target schema.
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
            sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            echo "Opcion desconocida: $1" >&2
            exit 2
            ;;
    esac
    shift
done

CALLER_DB_NAME="${DB_NAME:-}"
CALLER_DB_HOST="${DB_HOST:-}"
CALLER_DB_PORT="${DB_PORT:-}"
CALLER_DB_ADMIN_USER="${DB_ADMIN_USER:-}"
CALLER_DB_ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:-}"
CALLER_DB_ROOT_PASSWORD="${DB_ROOT_PASSWORD:-}"
CALLER_DB_USER="${DB_USER:-}"
CALLER_DB_PASSWORD="${DB_PASSWORD:-}"
CALLER_BALBU_USER="${BALBU_USER:-}"
CALLER_BALBU_PASS="${BALBU_PASS:-}"

if [ -f .env ]; then
    set -a
    . ./.env
    set +a
fi

[ -n "$CALLER_DB_HOST" ] && DB_HOST="$CALLER_DB_HOST"
[ -n "$CALLER_DB_PORT" ] && DB_PORT="$CALLER_DB_PORT"
[ -n "$CALLER_DB_ADMIN_USER" ] && DB_ADMIN_USER="$CALLER_DB_ADMIN_USER"
[ -n "$CALLER_DB_ADMIN_PASSWORD" ] && DB_ADMIN_PASSWORD="$CALLER_DB_ADMIN_PASSWORD"
[ -n "$CALLER_DB_ROOT_PASSWORD" ] && DB_ROOT_PASSWORD="$CALLER_DB_ROOT_PASSWORD"
[ -n "$CALLER_DB_USER" ] && DB_USER="$CALLER_DB_USER"
[ -n "$CALLER_DB_PASSWORD" ] && DB_PASSWORD="$CALLER_DB_PASSWORD"
[ -n "$CALLER_BALBU_USER" ] && BALBU_USER="$CALLER_BALBU_USER"
[ -n "$CALLER_BALBU_PASS" ] && BALBU_PASS="$CALLER_BALBU_PASS"

DB_NAME="${CALLER_DB_NAME:-BALBU_TECH_TEST}"
if [[ "$DB_NAME" != "BALBU_TECH_TEST" ]]; then
    echo "NO correr la bateria contra $DB_NAME. Usa BALBU_TECH_TEST." >&2
    exit 2
fi

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
export DB_NAME DB_HOST DB_PORT
export BALBU_ALLOW_DEV_LOGIN=1

TESTS=(
    db/test-crear-usuarios.sh
    db/test-menus-por-rol.sh
    db/test-nomina.sh
    db/test-nomina-pantalla.sh
    db/test-garantias.sh
    db/test-ventas-ver-iva.sh
    db/test-cobrar-plazo.sh
    db/test-compras.sh
    db/test-compras-acciones.sh
    db/test-historial-garantias-venta.sh
    db/test-borradores-barrido.sh
    db/test-cierre-atomico.sh
    db/test-contrato-borrador.sh
    db/test-contratos-subir.sh
    db/test-contratos-salario.sh
    db/test-vacaciones-edicion.sh
    db/test-configuracion-empresa.sh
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
)

SELECTED=()
for test in "${TESTS[@]}"; do
    if [ ! -f "$test" ]; then
        echo "FALLO: falta el test requerido $test." >&2
        exit 2
    fi
done
for test in "${TESTS[@]}"; do
    if [ -z "$ONLY" ] || [[ "$test" == *"$ONLY"* ]]; then
        SELECTED+=("$test")
    fi
done
[ "${#SELECTED[@]}" -gt 0 ] || { echo "Ningun test matchea '$ONLY'." >&2; exit 2; }

if [ "$DRY" = 1 ]; then
    echo "Bateria: ${#SELECTED[@]} tests"
    echo "Base: $DB_NAME en $DB_HOST:$DB_PORT"
    [ "$BUILD" = 1 ] && [ -z "$ONLY" ] && echo "  build + check-app-sps"
    printf '  %s\n' "${SELECTED[@]}"
    exit 0
fi

: "${DB_ADMIN_USER:?Falta DB_ADMIN_USER (revisar .env)}"
: "${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
: "${BALBU_PASS:?Falta BALBU_PASS (clave del usuario de prueba)}"
if ! mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" -p"$DB_ADMIN_PASSWORD" \
    -N -e "SELECT 1" >/dev/null 2>&1; then
    echo "FALLO: no conecta a $DB_HOST:$DB_PORT con $DB_ADMIN_USER." >&2
    exit 2
fi

if [ -z "$LOG_DIR" ]; then
    LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/balbu-bateria.XXXXXX")"
else
    mkdir -p "$LOG_DIR"
fi

if [ "$BUILD" = 1 ] && [ -z "$ONLY" ]; then
    if ! bash build.sh >"$LOG_DIR/build.log" 2>&1; then
        echo "FALLO: build. Ver $LOG_DIR/build.log" >&2
        exit 1
    fi
    if ! DB_NAME="$DB_NAME" DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" \
        bash db/check-app-sps.sh >"$LOG_DIR/check-app-sps.log" 2>&1; then
        echo "FALLO: check-app-sps. Ver $LOG_DIR/check-app-sps.log" >&2
        exit 1
    fi
fi

# A fresh schema has no demo catalog or role users. These seeds are idempotent
# and are deliberately limited to the TEST schema selected above.
if [ -z "$ONLY" ]; then
    if ! DB_NAME="$DB_NAME" DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" \
        bash db/seed-admin.sh "${BALBU_USER:-admin}" "$BALBU_PASS" ADMIN \
        >"$LOG_DIR/seed-admin.log" 2>&1; then
        echo "FALLO: seed-admin. Ver $LOG_DIR/seed-admin.log" >&2
        exit 1
    fi
    if ! DB_NAME="$DB_NAME" DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" \
        bash db/seed-catalogo.sh >"$LOG_DIR/seed-catalogo.log" 2>&1; then
        echo "FALLO: seed-catalogo. Ver $LOG_DIR/seed-catalogo.log" >&2
        exit 1
    fi
    if ! DB_NAME="$DB_NAME" DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" \
        bash db/seed-usuarios-prueba.sh "$BALBU_PASS" "$DB_NAME" \
        >"$LOG_DIR/seed-usuarios-prueba.log" 2>&1; then
        echo "FALLO: seed-usuarios-prueba. Ver $LOG_DIR/seed-usuarios-prueba.log" >&2
        exit 1
    fi
    if ! DB_NAME="$DB_NAME" DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" \
        bash db/seed-test-fixtures.sh "$DB_NAME" \
        >"$LOG_DIR/seed-test-fixtures.log" 2>&1; then
        echo "FALLO: seed-test-fixtures. Ver $LOG_DIR/seed-test-fixtures.log" >&2
        exit 1
    fi
fi

echo "Bateria: ${#SELECTED[@]} tests contra $DB_NAME en $DB_HOST:$DB_PORT"
echo "Logs: $LOG_DIR"
passed=0
failed=0
failed_tests=()
index=0
for test in "${SELECTED[@]}"; do
    index=$((index + 1))
    name="$(basename "$test" .sh)"
    log="$LOG_DIR/$name.log"
    started=$(date +%s)
    if timeout "$TEST_TIMEOUT" bash "$test" </dev/null >"$log" 2>&1; then
        state=OK
        passed=$((passed + 1))
    else
        rc=$?
        state=FAIL
        [ "$rc" -eq 124 ] && state=TIMEOUT
        failed=$((failed + 1))
        failed_tests+=("$test")
    fi
    elapsed=$(( $(date +%s) - started ))
    printf '[%2d/%2d] %-34s %-7s %3ss\n' "$index" "${#SELECTED[@]}" "$name" "$state" "$elapsed"
done

echo "Pasan: $passed / ${#SELECTED[@]}"
if [ "$failed" -gt 0 ]; then
    echo "Fallan: $failed"
    printf '  - %s\n' "${failed_tests[@]}"
    echo "Logs: $LOG_DIR"
    exit 1
fi
echo "Todo en verde. Logs: $LOG_DIR"
