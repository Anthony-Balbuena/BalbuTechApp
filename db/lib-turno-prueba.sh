#!/usr/bin/env bash
# Source from tests after configuring DB_HOST/DB_PORT/DB_NAME/DB_ADMIN_USER/
# DB_ADMIN_PASSWORD. Only the row created by this shell is removed. The caller
# must first remove any PAGOS referring to it.
TURNO_PRUEBA_ID=""
_turno_prueba_db() {
    MYSQL_PWD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "${DB_HOST:-db}" -P "${DB_PORT:-3306}" -u "${DB_ADMIN_USER:-balbu_admin}" \
        --database="${DB_NAME:-BALBU_TECH_TEST}" -N -B "$@"
}
turno_prueba_asegurar() {
    local n emp result usuario_hex
    DB_NAME=${DB_NAME:-BALBU_TECH}
    if [[ $DB_NAME != BALBU_TECH || ${PERMITIR_BALBU_TECH:-} != 1 ]]; then
        echo 'NO correr: solo BALBU_TECH con PERMITIR_BALBU_TECH=1.' >&2; return 2
    fi
    [ -z "$TURNO_PRUEBA_ID" ] || return 0
    n="$(_turno_prueba_db -e "SELECT COUNT(*) FROM TURNO_CAJA WHERE ESTADO='ABIERTO';")" || return 1
    [[ "$n" =~ ^[0-9]+$ ]] || return 1
    [ "$n" = 0 ] || { echo 'FALLO: hay un turno abierto; cierre la caja antes de correr la prueba.' >&2; return 1; }
    # HEX evita interpolar nombres de usuario en SQL como texto ejecutable.
    usuario_hex="$(printf %s "${BALBU_USER:-}" | od -An -tx1 | tr -d ' \n')"
    emp="$(_turno_prueba_db -e "SELECT COALESCE((SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO = CONVERT(UNHEX('$usuario_hex') USING utf8mb4) AND ID_EMPLEADO IS NOT NULL LIMIT 1), (SELECT MIN(ID_EMPLEADO) FROM EMPLEADOS));")" || return 1
    [[ "$emp" =~ ^[1-9][0-9]*$ ]] || { echo 'FALLO: no hay empleado para turno de prueba.' >&2; return 1; }
    result="$(_turno_prueba_db -e "INSERT INTO TURNO_CAJA (CAJA, ID_EMPLEADO_APERTURA, MONTO_INICIAL) VALUES ('ZZ PRUEBA CAJA', $emp, 0); SELECT LAST_INSERT_ID();")" || return 1
    [[ "$result" =~ ^[1-9][0-9]*$ ]] || return 1
    TURNO_PRUEBA_ID="$result"
}
turno_prueba_limpiar() {
    [ -n "$TURNO_PRUEBA_ID" ] || return 0
    [[ "$TURNO_PRUEBA_ID" =~ ^[1-9][0-9]*$ ]] || return 1
    _turno_prueba_db -e "DELETE FROM TURNO_CAJA WHERE ID_TURNO = $TURNO_PRUEBA_ID AND CAJA = 'ZZ PRUEBA CAJA';" || return 1
    TURNO_PRUEBA_ID=""
}
