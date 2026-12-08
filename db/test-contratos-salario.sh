#!/usr/bin/env bash
# Regression test for the CONTRATOS.SALARIO access boundary.
set -u

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_ADMIN_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
DB_APP_USER="${DB_USER:-balbu_app}"
DB_APP_PASSWORD="${DB_PASSWORD:?Falta DB_PASSWORD (revisar .env)}"
DB_ROOT_USER="${DB_ROOT_USER:-root}"
DB_ROOT_PASSWORD="${DB_ROOT_PASSWORD:-}"

if [ "$DB_NAME" = "BALBU_TECH" ]; then
    echo "NO correr este test contra la base viva ($DB_NAME). Usa BALBU_TECH_TEST." >&2
    exit 2
fi

QA() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" -p"$DB_ADMIN_PASSWORD" --database="$DB_NAME" "$@"; }
QAPP() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_APP_USER" -p"$DB_APP_PASSWORD" --database="$DB_NAME" "$@"; }
QR() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ROOT_USER" -p"$DB_ROOT_PASSWORD" --database="$DB_NAME" "$@"; }

CEDULA="TESTSALSP1"
TOKEN_ADMIN="test-contratos-salario-admin-$(date +%s)"
TOKEN_VEND="test-contratos-salario-vend-$(date +%s)"

limpiar() {
    QA -e "DELETE FROM CONTRATOS WHERE CEDULA = '$CEDULA';" >/dev/null 2>&1
    QA -e "DELETE FROM SESIONES WHERE TOKEN IN ('$TOKEN_ADMIN', '$TOKEN_VEND');" >/dev/null 2>&1
}
trap limpiar EXIT
limpiar

fallos=0
fallo() { echo "FALLO: $*" >&2; fallos=$((fallos + 1)); }

if [ -z "$DB_ROOT_PASSWORD" ]; then
    fallo "falta DB_ROOT_PASSWORD: no se pueden verificar los grants de $DB_APP_USER"
else
    grants_salario=$(QR -N -B -e "SELECT
        (SELECT COUNT(*) FROM information_schema.COLUMN_PRIVILEGES
          WHERE GRANTEE LIKE \"'$DB_APP_USER'@%\" AND TABLE_SCHEMA = '$DB_NAME'
            AND TABLE_NAME = 'CONTRATOS' AND COLUMN_NAME = 'SALARIO'
            AND PRIVILEGE_TYPE = 'SELECT')
      + (SELECT COUNT(*) FROM information_schema.TABLE_PRIVILEGES
          WHERE GRANTEE LIKE \"'$DB_APP_USER'@%\" AND TABLE_SCHEMA = '$DB_NAME'
            AND TABLE_NAME = 'CONTRATOS' AND PRIVILEGE_TYPE = 'SELECT')
      + (SELECT COUNT(*) FROM information_schema.SCHEMA_PRIVILEGES
          WHERE GRANTEE LIKE \"'$DB_APP_USER'@%\" AND TABLE_SCHEMA = '$DB_NAME'
            AND PRIVILEGE_TYPE = 'SELECT');" 2>&1)
    case "$grants_salario" in
        ''|*[!0-9]*) fallo "no se pudieron leer los privilegios ('$grants_salario')" ;;
        0) : ;;
        *) fallo "$DB_APP_USER todavia puede leer SALARIO (grants abiertos=$grants_salario)" ;;
    esac
fi

existe_sp=$(QA -N -B -e "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = '$DB_NAME' AND ROUTINE_NAME = 'SP_CONTRATOS_PENDIENTES';" 2>&1)
[ "$existe_sp" = 1 ] || fallo "SP_CONTRATOS_PENDIENTES no existe (conteo='$existe_sp')"

mapeo=$(QA -N -B -e "SELECT CONCAT(PERMISO, '|', EXIGIR) FROM PERMISO_POR_RUTINA WHERE RUTINA = 'SP_CONTRATOS_PENDIENTES';" 2>&1)
[ "$mapeo" = "EMPLEADOS_CREAR|1" ] || fallo "mapeo inesperado: '$mapeo'"

sin_sesion=$(QAPP -e "CALL SP_CONTRATOS_PENDIENTES();" 2>&1)
printf '%s' "$sin_sesion" | grep -qiE "SESION INVALIDA|SIN PERMISO" || fallo "sin sesion no se corto"

ID_VEND=$(QA -N -B -e "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'prueba.vendedor' LIMIT 1;" 2>&1)
case "$ID_VEND" in
    ''|*[!0-9]*) fallo "no se encontro prueba.vendedor (id='$ID_VEND')" ;;
    *)
        QA -e "INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA) VALUES ('$TOKEN_VEND', $ID_VEND, DATE_ADD(NOW(), INTERVAL 1 HOUR));" >/dev/null 2>&1
        con_vend=$(QAPP -e "SET @TOKEN_SESION = '$TOKEN_VEND'; CALL SP_CONTRATOS_PENDIENTES();" 2>&1)
        printf '%s' "$con_vend" | grep -qiE "SIN PERMISO|SESION INVALIDA" || fallo "VENDEDOR pudo llamar el SP"
        ;;
esac

QA -e "INSERT INTO CONTRATOS (ID_EMPLEADO, TIPO, FECHA_INICIO, SALARIO, NOMBRE, CEDULA, CARGO, TELEFONO, EMAIL, FECHA_INGRESO, ESTADO)
       VALUES (NULL, 'FIJO', CURDATE(), 12345.67, 'PRUEBA SALARIO SP', '$CEDULA', 'PRUEBA', 'T-SALSP-1', 'sal-sp@test.local', CURDATE(), 'ACTIVO');" >/dev/null 2>&1
ID_ADMIN=$(QA -N -B -e "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'admin' LIMIT 1;" 2>&1)
case "$ID_ADMIN" in
    ''|*[!0-9]*) fallo "no se encontro admin (id='$ID_ADMIN')" ;;
    *)
        QA -e "INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA) VALUES ('$TOKEN_ADMIN', $ID_ADMIN, DATE_ADD(NOW(), INTERVAL 1 HOUR));" >/dev/null 2>&1
        con_admin=$(QAPP -e "SET @TOKEN_SESION = '$TOKEN_ADMIN'; CALL SP_CONTRATOS_PENDIENTES();" 2>&1)
        printf '%s' "$con_admin" | grep -q "$CEDULA" || fallo "ADMIN no recibio el contrato"
        printf '%s' "$con_admin" | grep -q "12345.67" || fallo "el SP no devolvio SALARIO"
        ;;
esac

if [ "$fallos" -eq 0 ]; then
    echo "OK contratos-salario: grant cerrado, SP mapeado y guarda funcionando"
fi
exit "$fallos"
