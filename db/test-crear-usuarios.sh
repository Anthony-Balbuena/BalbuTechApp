#!/usr/bin/env bash
# Verifies idempotent provisioning of the two database accounts used by the app.
# The test creates disposable accounts and never targets the live schema.
set -euo pipefail

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
ROOT_USER="${DB_ROOT_USER:-root}"
ROOT_PASSWORD="${DB_ROOT_PASSWORD:-}"
APP_USER="balbu_app_t10_test"
ADMIN_USER="balbu_admin_t10_test"
ACCOUNT_HOST="localhost"
APP_PASSWORD='t10-app-password-2026'
ADMIN_PASSWORD='t10-admin-password-2026'

if [[ "$DB_NAME" != "BALBU_TECH_TEST" ]]; then
    echo "ERROR: este test solo corre contra BALBU_TECH_TEST." >&2
    exit 2
fi
if [[ -z "$ROOT_PASSWORD" ]]; then
    echo "ERROR: falta DB_ROOT_PASSWORD." >&2
    exit 2
fi

MARIADB=(mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$ROOT_USER" -p"$ROOT_PASSWORD")
Q() { "${MARIADB[@]}" --database="$DB_NAME" -N -B -e "$1"; }

cleanup() {
    "${MARIADB[@]}" -N -B -e \
        "DROP USER IF EXISTS '$APP_USER'@'$ACCOUNT_HOST', '$ADMIN_USER'@'$ACCOUNT_HOST';" \
        >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Provisioning disposable accounts in $DB_NAME ..."
DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_NAME="$DB_NAME" \
DB_ROOT_PASSWORD="$ROOT_PASSWORD" DB_APP_PASSWORD="$APP_PASSWORD" \
DB_ADMIN_PASSWORD="$ADMIN_PASSWORD" DB_APP_USER="$APP_USER" \
DB_ADMIN_USER="$ADMIN_USER" DB_ACCOUNT_HOST="$ACCOUNT_HOST" \
bash db/crear-usuarios.sh "$DB_NAME"

for user in "$APP_USER" "$ADMIN_USER"; do
    count=$(Q "SELECT COUNT(*) FROM mysql.user WHERE User='$user' AND Host='$ACCOUNT_HOST';")
    [[ "$count" == "1" ]] || { echo "ERROR: no se creo $user@$ACCOUNT_HOST" >&2; exit 1; }
done

admin_grants=$("${MARIADB[@]}" -N -B -e "SHOW GRANTS FOR '$ADMIN_USER'@'$ACCOUNT_HOST';")
printf '%s\n' "$admin_grants" | grep -F "GRANT ALL PRIVILEGES ON \`$DB_NAME\`.*" >/dev/null
if printf '%s\n' "$admin_grants" | grep -F "WITH GRANT OPTION" >/dev/null; then
    echo "ERROR: el usuario de mantenimiento no debe recibir GRANT OPTION." >&2
    exit 1
fi

app_grants=$("${MARIADB[@]}" -N -B -e "SHOW GRANTS FOR '$APP_USER'@'$ACCOUNT_HOST';")
allowed_tables='CONTRATOS|DETALLES_VENTA|COMPRAS|VENTAS|ROL_PERMISO|ROLES|CATEGORIAS|CLIENTES|METODOS_PAGO|PROVEEDORES|TURNO_CAJA|CONFIGURACION|PERMISOS|EMPLEADOS|MARCAS'
allowed_regex="^GRANT (EXECUTE ON \`$DB_NAME\`\.\* TO .+|SELECT( \([^)]*\))?, UPDATE \(\`RUTA_DOCUMENTO\`\) ON \`$DB_NAME\`\.\`CONTRATOS\` TO .+|SELECT \(\`ID_EMPLEADO\`, \`ID_ROL\`, \`ID_USUARIO\`, \`ESTADO\`, \`USUARIO\`\) ON \`$DB_NAME\`\.\`USUARIOS\` TO .+|SELECT( \([^)]*\))? ON \`$DB_NAME\`\.\`($allowed_tables)\` TO .+|UPDATE \(\`RUTA_DOCUMENTO\`\) ON \`$DB_NAME\`\.\`CONTRATOS\` TO .+)$"
unexpected=$(printf '%s\n' "$app_grants" | grep -E '^GRANT ' | grep -Ev '^GRANT USAGE ON \*\.\* TO ' | grep -Ev "$allowed_regex" || true)
if [[ -n "$unexpected" ]]; then
    echo "ERROR: la cuenta de aplicación tiene grants fuera de la matriz mínima:" >&2
    printf '%s\n' "$unexpected" >&2
    exit 1
fi
if ! printf '%s\n' "$app_grants" | grep -F "GRANT EXECUTE ON \`$DB_NAME\`.*" >/dev/null; then
    echo "ERROR: falta el grant EXECUTE de la aplicación." >&2
    exit 1
fi

echo "Re-running provisioning to verify idempotency ..."
DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_NAME="$DB_NAME" \
DB_ROOT_PASSWORD="$ROOT_PASSWORD" DB_APP_PASSWORD="$APP_PASSWORD" \
DB_ADMIN_PASSWORD="$ADMIN_PASSWORD" DB_APP_USER="$APP_USER" \
DB_ADMIN_USER="$ADMIN_USER" DB_ACCOUNT_HOST="$ACCOUNT_HOST" \
bash db/crear-usuarios.sh "$DB_NAME" >/tmp/t10-crear-usuarios-second-run.log

for user in "$APP_USER" "$ADMIN_USER"; do
    count=$(Q "SELECT COUNT(*) FROM mysql.user WHERE User='$user' AND Host='$ACCOUNT_HOST';")
    [[ "$count" == "1" ]] || { echo "ERROR: $user fue duplicado." >&2; exit 1; }
done

echo "OK: provisioning creates both accounts, applies expected grants, and is idempotent."
