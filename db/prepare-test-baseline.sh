#!/usr/bin/env bash
# Prepare the minimum shared fixtures and current permission map for the
# isolated TEST suite. This is intentionally separate from db/import.sh.
set -euo pipefail

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO preparar fixtures en $DB_NAME. Usa BALBU_TECH_TEST o BALBU_TECH_TEST_LAB." >&2; exit 2 ;;
esac
[[ "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]] || { echo 'DB_NAME inválido.' >&2; exit 2; }

cd "$(dirname "$0")/.."
client=(mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" \
        -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME")

{
    # Keep connection literals aligned with the test schema's unicode collation.
    printf 'SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;\n'
    # Refresh only the reviewed lock-order routines/triggers used by the
    # concurrency regressions; do not reimport modules or replace test data.
    cat db/migraciones/2026-12-06-recarga-rutinas-candados.sql
    cat db/migraciones/2026-12-06-alinear-permisos-balbu-tech.sql
    # Credito C2-A: CLIENTES.CEDULA y los SP de clientes con P_CEDULA.
    # Idempotente; las guardas se reinyectan abajo.
    cat db/migraciones/2026-12-16-clientes-cedula.sql
    # Credito C2-B: tablas, triggers, politica base y permisos CREDITO_*.
    cat db/migraciones/2026-12-16-credito-esquema.sql
    # Credito C4-A (T4a): abonos, mora, reversos y PAGOS ANULADO/turno. Idempotente.
    cat db/migraciones/2026-12-20-credito-abonos.sql
    cat <<'SQL'
INSERT INTO CLIENTES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
SELECT 'SANDBOX BASE CLIENT', '8090000001', 'sandbox-base-client@test.local', 'TEST'
FROM DUAL
WHERE NOT EXISTS (SELECT 1 FROM CLIENTES WHERE EMAIL='sandbox-base-client@test.local');

INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
SELECT 'SANDBOX BASE SUPPLIER', '8090000002', 'sandbox-base-supplier@test.local', 'TEST'
FROM DUAL
WHERE NOT EXISTS (SELECT 1 FROM PROVEEDORES WHERE EMAIL='sandbox-base-supplier@test.local');
SQL
} | MYSQL_PWD="$DB_PASSWORD" "${client[@]}" >/dev/null

# Reinject guards after the routine refresh above. The import path treats a
# missing SP guard as a permission defect; the procedure scanner is TEST-only
# here because DB_NAME was validated before reaching this point.
if ! python3 db/injectar-guardas.py "$DB_NAME" --aplicar; then
    echo "FALLO: no se pudieron aplicar las guardas en $DB_NAME." >&2
    exit 1
fi

echo "OK: base de pruebas preparada en $DB_NAME ($DB_HOST:$DB_PORT)."
