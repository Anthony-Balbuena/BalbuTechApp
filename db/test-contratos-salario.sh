#!/usr/bin/env bash
# (21/11/2026) Test de SP_CONTRATOS_PENDIENTES: cierra el leak de CONTRATOS.SALARIO.
#
# El flujo de contratos pendientes (empleados.cpp) leia SALARIO con SELECT
# directo. Ahora lo lee por SP, con guarda EMPLEADOS_CREAR. Este test verifica:
#   1. balbu_app ya no puede SELECT SALARIO de CONTRATOS.
#   2. SP_CONTRATOS_PENDIENTES existe y esta mapeado a EMPLEADOS_CREAR con EXIGIR=1.
#   3. Sin sesion, el SP se corta.
#   4. Con sesion VENDEDOR (sin EMPLEADOS_CREAR), se corta.
#   5. Con sesion ADMIN (con EMPLEADOS_CREAR), devuelve el contrato huerfano.
#
# Uso (nunca contra la base viva):
#   set -a; . ./.env; set +a
#   DB_HOST=127.0.0.1 DB_NAME=BALBU_TECH_TEST bash db/test-contratos-salario.sh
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

# --- 1) balbu_app ya no puede SELECT SALARIO de CONTRATOS ------------------
# Un SELECT a nivel columna, tabla o esquema sirve para leer SALARIO. Se
# revisan los tres: si cualquiera queda abierto, el leak sigue vivo.
if [ -z "$DB_ROOT_PASSWORD" ]; then
    fallo "falta DB_ROOT_PASSWORD: sin root no se pueden verificar los grants de $DB_APP_USER"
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
        ''|*[!0-9]*)
            fallo "no se pudieron leer los privilegios de $DB_APP_USER sobre CONTRATOS ('$grants_salario')"
            ;;
        0) : ;;
        *)
            fallo "$DB_APP_USER todavia puede leer SALARIO de CONTRATOS (grants abiertos=$grants_salario)"
            ;;
    esac
fi

# --- 2) El SP existe y esta mapeado con EXIGIR=1 --------------------------
existe_sp=$(QA -N -B -e "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = '$DB_NAME' AND ROUTINE_NAME = 'SP_CONTRATOS_PENDIENTES';" 2>&1)
case "$existe_sp" in
    1) : ;;
    *) fallo "SP_CONTRATOS_PENDIENTES no existe (conteo='$existe_sp')" ;;
esac

mapeo=$(QA -N -B -e "SELECT CONCAT(PERMISO, '|', EXIGIR) FROM PERMISO_POR_RUTINA WHERE RUTINA = 'SP_CONTRATOS_PENDIENTES';" 2>&1)
case "$mapeo" in
    "EMPLEADOS_CREAR|1") : ;;
    *) fallo "mapeo de SP_CONTRATOS_PENDIENTES inesperado: '$mapeo' (se esperaba EMPLEADOS_CREAR|1)" ;;
esac

# --- 3) Sin sesion, el SP se corta ---------------------------------------
sin_sesion=$(QAPP -e "CALL SP_CONTRATOS_PENDIENTES();" 2>&1)
if ! printf '%s' "$sin_sesion" | grep -qiE "SESION INVALIDA|SIN PERMISO"; then
    fallo "sin sesion, SP_CONTRATOS_PENDIENTES no se corto (salida='$sin_sesion')"
fi

# --- 4) Con sesion VENDEDOR (sin EMPLEADOS_CREAR), se corta --------------
ID_VEND=$(QA -N -B -e "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'prueba.vendedor' LIMIT 1;" 2>&1)
case "$ID_VEND" in
    ''|*[!0-9]*)
        fallo "no se encontro el usuario de prueba 'prueba.vendedor' (id='$ID_VEND')"
        ;;
    *)
        QA -e "INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA) VALUES ('$TOKEN_VEND', $ID_VEND, DATE_ADD(NOW(), INTERVAL 1 HOUR));" >/dev/null 2>&1
        con_vend=$(QAPP -e "SET @TOKEN_SESION = '$TOKEN_VEND'; CALL SP_CONTRATOS_PENDIENTES();" 2>&1)
        if ! printf '%s' "$con_vend" | grep -qiE "SIN PERMISO|SESION INVALIDA"; then
            fallo "VENDEDOR pudo llamar SP_CONTRATOS_PENDIENTES (salida='$con_vend')"
        fi
        ;;
esac

# --- 5) Con sesion ADMIN, devuelve el contrato huerfano -------------------
QA -e "INSERT INTO CONTRATOS (ID_EMPLEADO, TIPO, FECHA_INICIO, SALARIO, NOMBRE, CEDULA, CARGO, TELEFONO, EMAIL, FECHA_INGRESO, ESTADO)
       VALUES (NULL, 'FIJO', '2026-11-21', 12345.67, 'PRUEBA SALARIO SP', '$CEDULA', 'PRUEBA', 'T-SALSP-1', 'sal-sp@test.local', '2026-11-21', 'ACTIVO');" >/dev/null 2>&1

ID_ADMIN=$(QA -N -B -e "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'admin' LIMIT 1;" 2>&1)
case "$ID_ADMIN" in
    ''|*[!0-9]*)
        fallo "no se encontro el usuario 'admin' (id='$ID_ADMIN')"
        ;;
    *)
        QA -e "INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA) VALUES ('$TOKEN_ADMIN', $ID_ADMIN, DATE_ADD(NOW(), INTERVAL 1 HOUR));" >/dev/null 2>&1
        con_admin=$(QAPP -e "SET @TOKEN_SESION = '$TOKEN_ADMIN'; CALL SP_CONTRATOS_PENDIENTES();" 2>&1)
        if ! printf '%s' "$con_admin" | grep -q "$CEDULA"; then
            fallo "ADMIN no recibio el contrato pendiente (salida='$con_admin')"
        fi
        if ! printf '%s' "$con_admin" | grep -q "12345.67"; then
            fallo "el SP no devolvio el SALARIO del contrato pendiente (salida='$con_admin')"
        fi
        ;;
esac

if [ "$fallos" -eq 0 ]; then
    echo "OK contratos-salario: grant cerrado, SP mapeado y guarda funcionando"
fi
exit "$fallos"
