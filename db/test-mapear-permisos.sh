#!/usr/bin/env bash
# Prueba de db/mapear-permisos.sql: un PERMISO ya cargado no pasa a NULL.
#
# Solo corre contra la COPIA DE ENSAYO del laboratorio (127.0.0.1:3310, base
# BALBU_TECH). Rechaza cualquier otro host, puerto o base. No usa .env.
#
# Lo que prueba: se pone SP_ACTUALIZAR_CONFIGURACION_EMPRESA con
# PERMISO=GESTIONAR_CONFIGURACION y EXIGIR=1 (como en produccion), se corre
# mapear-permisos.sql dentro de una transaccion y se lee el resultado antes de
# hacer ROLLBACK. La copia queda como estaba.
#
# Uso (la contrasena va por MYSQL_PWD, nunca en la linea de comandos):
#   MYSQL_PWD=... DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH \
#     DB_ADMIN_USER=balbu_admin bash db/test-mapear-permisos.sh
# Sale 0 si pasa, 1 si falla, 2 si el destino no es la copia de ensayo.
set -uo pipefail

DB_HOST="${DB_HOST:-}"
DB_PORT="${DB_PORT:-}"
DB_NAME="${DB_NAME:-}"
DB_ADMIN_USER="${DB_ADMIN_USER:-balbu_admin}"

if [ "$DB_HOST" != 127.0.0.1 ] || [ "$DB_PORT" != 3310 ] || [ "$DB_NAME" != BALBU_TECH ]; then
    echo "RECHAZADO: esta prueba solo corre contra la copia de ensayo 127.0.0.1:3310/BALBU_TECH" \
         "(DB_HOST=$DB_HOST DB_PORT=$DB_PORT DB_NAME=$DB_NAME)." >&2
    exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2
# MAPEO_SQL permite probar otra version del mapeo (p. ej. la de HEAD para el RED).
MAPEO="${MAPEO_SQL:-$ROOT/db/mapear-permisos.sql}"
[ -f "$MAPEO" ] || { echo "ERROR: falta $MAPEO" >&2; exit 2; }

# Barrera extra: el servidor tiene que ser el del laboratorio (datadir del lab).
DATADIR=$(MYSQL_PWD="${MYSQL_PWD:-}" mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" -N -B -e "SELECT @@datadir" 2>&1) || {
    echo "RECHAZADO: no conecta al laboratorio: $DATADIR" >&2; exit 2; }
case "$DATADIR" in
    *balbutech-lab*) ;;
    *) echo "RECHAZADO: el servidor en $DB_HOST:$DB_PORT no es el laboratorio (datadir=$DATADIR)." >&2; exit 2 ;;
esac

RUTINA=SP_ACTUALIZAR_CONFIGURACION_EMPRESA
SALIDA=$(mktemp "${TMPDIR:-/tmp}/mapear-permisos.XXXXXX")
trap 'rm -f "$SALIDA"' EXIT

{
    echo "START TRANSACTION;"
    echo "INSERT INTO PERMISO_POR_RUTINA (RUTINA, PERMISO, EXIGIR) VALUES ('$RUTINA', 'GESTIONAR_CONFIGURACION', 1)"
    echo "  ON DUPLICATE KEY UPDATE PERMISO = VALUES(PERMISO), EXIGIR = VALUES(EXIGIR);"
    cat "$MAPEO"
    echo "SELECT CONCAT('RESULTADO|', IFNULL(PERMISO, 'NULL'), '|', EXIGIR) FROM PERMISO_POR_RUTINA WHERE RUTINA = '$RUTINA';"
    echo "ROLLBACK;"
} | mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --default-character-set=utf8mb4 \
        -N -B "$DB_NAME" > "$SALIDA" 2>&1
rc=$?

if [ "$rc" -ne 0 ]; then
    echo "FALLO: mapear-permisos.sql no corrio (rc=$rc):" >&2
    tail -n 10 "$SALIDA" >&2
    exit 1
fi

res=$(grep '^RESULTADO|' "$SALIDA" | cut -d'|' -f2-)
if [ "$res" = "GESTIONAR_CONFIGURACION|1" ]; then
    echo "ok: $RUTINA conserva PERMISO=GESTIONAR_CONFIGURACION EXIGIR=1 tras mapear-permisos"
    exit 0
fi
echo "FALLO: $RUTINA quedo en '$res' (esperado GESTIONAR_CONFIGURACION|1): el mapeo pisa el permiso con NULL." >&2
exit 1
