#!/usr/bin/env bash
# Comprueba el retiro tras aplicar la migracion a una base de prueba.
# Uso: DB_HOST=... DB_PORT=... DB_NAME=BALBU_TECH_TEST[_LAB] \
#      DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... bash db/test-sp-listar-clientes-categorias-fecha.sh
set -eu
: "${DB_HOST:?Falta DB_HOST}"
: "${DB_PORT:?Falta DB_PORT}"
: "${DB_NAME:?Falta DB_NAME}"
: "${DB_ADMIN_USER:?Falta DB_ADMIN_USER}"
: "${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "ERROR: solo se permite una base de prueba" >&2; exit 2 ;;
esac

resultado=$(MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --protocol=tcp \
    -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --database="$DB_NAME" -N -B -e "
SELECT 'rutinas', COUNT(*) FROM information_schema.ROUTINES
 WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_TYPE = 'PROCEDURE'
   AND ROUTINE_NAME IN ('SP_LISTAR_CLIENTES', '1_SP_CATEGORIAS_POR_FECHA');
SELECT 'permisos', COUNT(*) FROM PERMISO_POR_RUTINA
 WHERE RUTINA IN ('SP_LISTAR_CLIENTES', '1_SP_CATEGORIAS_POR_FECHA');")
if [ "$resultado" != "$(printf 'rutinas\t0\npermisos\t0')" ]; then
    printf 'ERROR: quedan rutinas o permisos retirados:\n%s\n' "$resultado" >&2
    exit 1
fi
echo 'OK: ambas rutinas y sus permisos estan ausentes.'
