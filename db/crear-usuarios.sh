#!/usr/bin/env bash
# Creates the database accounts used by the application and maintenance tools.
#
# Usage (with .env loaded):
#   DB_HOST=127.0.0.1 bash db/crear-usuarios.sh BALBU_TECH_TEST
#
# The script is idempotent. It creates or resets the passwords for the accounts
# named by DB_APP_USER and DB_ADMIN_USER, grants maintenance access, and
# delegates the app grants to aplicar-grants.sh so there is one owner for the
# least-privilege matrix.
set -euo pipefail

DB="${1:-}"
ALLOW_LIVE="${2:-}"
if [[ -z "$DB" || ( -n "$ALLOW_LIVE" && "$ALLOW_LIVE" != "--allow-live" ) ]]; then
    echo "Uso: DB_ROOT_PASSWORD=... bash $0 ESQUEMA [--allow-live]" >&2
    exit 1
fi

case "$DB" in
    *[!A-Za-z0-9_]*|"")
        echo "ERROR: nombre de esquema invalido: '$DB'." >&2
        exit 2
        ;;
esac
if [[ "$DB" == "BALBU_TECH" && "$ALLOW_LIVE" != "--allow-live" ]]; then
    echo "ERROR: BALBU_TECH es la base viva; agrega --allow-live para provisionarla." >&2
    exit 2
fi

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
ROOT_PASSWORD="${DB_ROOT_PASSWORD:-}"
APP_USER="${DB_APP_USER:-balbu_app}"
ADMIN_USER="${DB_ADMIN_USER:-balbu_admin}"
APP_PASSWORD="${DB_APP_PASSWORD:-${DB_PASSWORD:-}}"
ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:-}"
ACCOUNT_HOST="${DB_ACCOUNT_HOST:-%}"

if [[ -z "$ROOT_PASSWORD" || -z "$APP_PASSWORD" || -z "$ADMIN_PASSWORD" ]]; then
    echo "ERROR: se requieren DB_ROOT_PASSWORD, DB_APP_PASSWORD/DB_PASSWORD y DB_ADMIN_PASSWORD." >&2
    exit 2
fi
if [[ "$APP_USER" == "$ADMIN_USER" ]]; then
    echo "ERROR: DB_APP_USER y DB_ADMIN_USER deben ser cuentas distintas." >&2
    exit 2
fi
for account in "$APP_USER" "$ADMIN_USER"; do
    case "$account" in
        *[!A-Za-z0-9_.-]*|"")
            echo "ERROR: nombre de cuenta invalido: '$account'." >&2
            exit 2
            ;;
    esac
done
case "$ACCOUNT_HOST" in
    *[!A-Za-z0-9_.:%-]*|"")
        echo "ERROR: host de cuenta invalido: '$ACCOUNT_HOST'." >&2
        exit 2
        ;;
esac

SQL_DIR="$(dirname "$0")"
MYSQL_CNF="$(mktemp)"
chmod 600 "$MYSQL_CNF"
trap 'rm -f "$MYSQL_CNF"' EXIT
cat >"$MYSQL_CNF" <<EOF
[client]
host=$DB_HOST
port=$DB_PORT
user=root
password=$ROOT_PASSWORD
EOF
MARIADB=(mariadb --defaults-extra-file="$MYSQL_CNF")

sql_quote() {
    printf '%s' "$1" | python3 -c '
import sys
value = sys.stdin.read()
print("\047" + value.replace("\\", "\\\\").replace("\047", "\\\047") + "\047", end="")
'
}

run_sql() {
    printf '%s\n' "$1" | "${MARIADB[@]}" --database="$DB"
}

DB_Q="$(sql_quote "$DB")"
APP_ACCOUNT="$(sql_quote "$APP_USER")@$(sql_quote "$ACCOUNT_HOST")"
ADMIN_ACCOUNT="$(sql_quote "$ADMIN_USER")@$(sql_quote "$ACCOUNT_HOST")"
APP_PASSWORD_Q="$(sql_quote "$APP_PASSWORD")"
ADMIN_PASSWORD_Q="$(sql_quote "$ADMIN_PASSWORD")"

if [[ "$(printf 'SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME=%s;' "$DB_Q" | "${MARIADB[@]}" -N -B)" != "1" ]]; then
    echo "ERROR: el esquema '$DB' no existe." >&2
    exit 2
fi

run_sql "CREATE USER IF NOT EXISTS $APP_ACCOUNT IDENTIFIED BY $APP_PASSWORD_Q;
ALTER USER $APP_ACCOUNT IDENTIFIED BY $APP_PASSWORD_Q;
CREATE USER IF NOT EXISTS $ADMIN_ACCOUNT IDENTIFIED BY $ADMIN_PASSWORD_Q;
ALTER USER $ADMIN_ACCOUNT IDENTIFIED BY $ADMIN_PASSWORD_Q;
GRANT ALL PRIVILEGES ON \`$DB\`.* TO $ADMIN_ACCOUNT;
FLUSH PRIVILEGES;"

TABLE_COUNT="$(printf 'SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA=%s AND TABLE_TYPE=\"BASE TABLE\";' "$DB_Q" | "${MARIADB[@]}" -N -B)"
if [[ "$TABLE_COUNT" == "0" ]]; then
    echo "OK: cuentas creadas para '$DB'; se aplicaran los privilegios de la app despues de importar las tablas."
    exit 0
fi

DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_ROOT_PASSWORD="$ROOT_PASSWORD" \
DB_APP_USER="$APP_USER" MYSQL_DEFAULTS_EXTRA_FILE="$MYSQL_CNF" \
bash "$SQL_DIR/aplicar-grants.sh" "$DB"

echo "OK: cuentas provisionadas para '$DB': $APP_USER@$ACCOUNT_HOST y $ADMIN_USER@$ACCOUNT_HOST."
echo "OK: privilegios minimos de la aplicacion verificados por db/aplicar-grants.sh."
