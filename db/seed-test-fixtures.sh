#!/usr/bin/env bash
# Loads the minimum non-authentication fixtures required by the acceptance
# battery. It is intentionally restricted to schemas whose name contains TEST.
set -euo pipefail

DB_NAME="${1:-${DB_NAME:-BALBU_TECH_TEST}}"
if [[ "$DB_NAME" != "BALBU_TECH_TEST" ]]; then
    echo "ERROR: este seed solo acepta BALBU_TECH_TEST." >&2
    exit 2
fi

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"

mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASSWORD" \
    --database="$DB_NAME" <<'SQL'
INSERT IGNORE INTO CLIENTES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
VALUES ('Cliente de pruebas T10', 'T10-CLIENTE-001', 't10-cliente@test.local', 'TEST');

INSERT IGNORE INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
VALUES ('Proveedor de pruebas T10', 'T10-PROV-001', 't10-proveedor@test.local', 'TEST');

INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA)
SELECT 'REALIZADA',
       (SELECT ID_EMPLEADO FROM EMPLEADOS ORDER BY ID_EMPLEADO LIMIT 1),
       (SELECT ID_CLIENTE FROM CLIENTES WHERE EMAIL = 't10-cliente@test.local' LIMIT 1),
       0.00,
       'T10-BASE-VENTA'
WHERE NOT EXISTS (SELECT 1 FROM VENTAS WHERE FACTURA = 'T10-BASE-VENTA');
SQL

echo "OK: fixtures base de clientes y proveedores presentes en $DB_NAME."
