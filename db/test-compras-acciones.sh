#!/usr/bin/env bash
# (21/11/2026) Test de la pantalla de Compras: las 4 acciones que antes solo
# existian como SP sin llamador. Verifica que el submenu las muestre para un
# rol con los permisos finos.
#
# Cubre:
#   1. El submenu de Compras muestra "Anular pago", "Nota de credito",
#      "Modificar linea" y "Quitar linea" para ADMIN (tiene COMPRAS_PAGAR y
#      COMPRAS_REGISTRAR).
#   2. Incluye asignacion de factura: 13 opciones; Volver es la ultima.
#
# Uso: DB_NAME=BALBU_TECH_TEST bash db/test-compras-acciones.sh
set -u

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
APP="${APP:-./output/app}"
LIMITE="${LIMITE:-20}"
BALBU_USER="${BALBU_USER:-admin}"
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS (revisar .env)}"

if [ "$DB_NAME" = "BALBU_TECH" ]; then
    echo "NO correr este test contra la base viva ($DB_NAME). Usa BALBU_TECH_TEST." >&2
    exit 2
fi

if [ ! -x "$APP" ]; then
    echo "FALTA el binario $APP: corre 'bash build.sh' primero." >&2
    exit 1
fi

cd "$(dirname "$0")/.." || exit 1

TMP="$(mktemp -d "${TMPDIR:-/tmp}/compras-acciones.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

salida="$TMP/out.txt"
# El primer Enter consume el login DEV; 14 = Compras; 13 = Volver;
# 0 = Cerrar sesion.
printf '\n14\n13\n0\n' | BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER="$BALBU_USER" \
    BALBU_PASS="$BALBU_PASS" DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_NAME="$DB_NAME" \
    timeout "$LIMITE" "$APP" >"$salida" 2>&1

fail=0
if ! grep -q "MODULO DE COMPRAS" "$salida"; then
    echo "FALLO: no se entro al submenu de Compras"
    fail=1
fi

for label in "Anular pago" "Nota de credito" "Modificar linea" "Quitar linea" "Asignar factura del proveedor"; do
    if ! grep -Fq "$label" "$salida"; then
        echo "FALLO: falta la opcion '$label'"
        fail=1
    fi
done

n=$(awk '/=== MODULO DE COMPRAS ===/{f=1} f{print} /^=+$/ && f{exit}' "$salida" | grep -c '^[0-9]\+\. ' || true)
if [ "$n" -ne 13 ]; then
    echo "FALLO: $n opciones visibles, se esperaban 13"
    fail=1
fi
if ! grep -q '^12\. Asignar factura del proveedor' "$salida" || ! grep -q '^13\. Volver al Menu Principal' "$salida"; then
    echo "FALLO: factura y Volver no ocupan las opciones 12 y 13"
    fail=1
fi

if [ "$fail" -eq 0 ]; then
    echo "OK compras-acciones: asignar factura y acciones previas, 13 en total"
fi
exit "$fail"
