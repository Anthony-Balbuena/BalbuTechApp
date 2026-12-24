#!/usr/bin/env bash
# T8d / S36: dos o mas intentos de clave en paralelo no pueden saltarse el
# bloqueo de 5 fallos en 15 minutos de SP_LOGIN_AUTENTICAR.
#
#  1-2. Con 4 fallos previos, 6 intentos simultaneos con clave mala (llegando
#       mientras otra sesion retiene la fila del usuario) dejan exactamente
#       1 fallo nuevo (el quinto) y 5 respuestas BLOQUEADO.
#  3. Ya bloqueado, ni la clave correcta entra.
#
# Uso (laboratorio):
#   set -a; . ~/.local/share/balbutech-lab/credentials.env; set +a
#   bash db/test-login-concurrencia.sh
set -u

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) : ;;
    *) echo "NO correr este test fuera de BALBU_TECH_TEST o BALBU_TECH_TEST_LAB ($DB_NAME)." >&2; exit 2 ;;
esac

USR="zz_t8d_login"
CED="00177708801"
CLAVE="t8d-correcta"

Q() {
    MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -N -B --database="$DB_NAME" -e "$1" 2>&1
}

TMP="$(mktemp -d "${TMPDIR:-/tmp}/login-conc.XXXXXX")"
limpiar_datos() {
    local id
    id=$(Q "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = '$USR';")
    Q "DELETE FROM LOG_ACCESOS WHERE USUARIO_INTENTADO = '$USR';" >/dev/null
    case "$id" in
        ''|*[!0-9]*) : ;;
        *) Q "DELETE FROM SESIONES WHERE ID_USUARIO = $id;" >/dev/null
           Q "DELETE FROM LOG_USUARIOS WHERE ID_USUARIO = $id OR ID_USUARIO_ADMIN = $id;" >/dev/null ;;
    esac
    Q "DELETE FROM USUARIOS WHERE USUARIO = '$USR';" >/dev/null
    Q "DELETE FROM EMPLEADOS WHERE CEDULA = '$CED';" >/dev/null
}
limpiar() { wait 2>/dev/null; limpiar_datos; rm -rf "$TMP"; }
trap limpiar EXIT

fallos=0
ok() { echo "OK    $1"; }
fallo() { echo "FALLO $1: $2"; fallos=$((fallos + 1)); }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3" "obtenido '$1', esperado '$2'"; fi; }

pre=$(Q "SELECT COUNT(*) FROM LOG_ACCESOS;")
if ! printf '%s' "$pre" | grep -qE '^[0-9]+$'; then
    echo "ERROR: sin conexion util a $DB_HOST:$DB_PORT ($DB_NAME): $pre" >&2
    exit 1
fi

limpiar_datos
salida=$(Q "CALL SP_INSERTAR_EMPLEADO('ZZ T8D LOGIN', '$CED', 'VENDEDOR', 15000.00, '8097778801', 'zz-t8d@test.local', NULL);
INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL)
SELECT '$USR', 'x', E.ID_EMPLEADO, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'VENDEDOR')
  FROM EMPLEADOS E WHERE E.CEDULA = '$CED';
UPDATE USUARIOS SET CLAVE_SERVIDOR = SHA2(CONCAT(IFNULL((SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN'), ''), '$CLAVE'), 256)
 WHERE USUARIO = '$USR';")
ID=$(Q "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = '$USR';")
case "$ID" in ''|*[!0-9]*) echo "ERROR: no se pudo crear el usuario de prueba: $salida $ID" >&2; exit 1 ;; esac

login() { Q "CALL SP_LOGIN_AUTENTICAR('$USR', '$1');" | cut -f1 | head -1; }

# --- 1 y 2. Seis intentos simultaneos con 4 fallos previos ---------------------
# Para que la carrera sea determinista, otra sesion retiene la fila del usuario
# mientras llegan los seis intentos. Sin serializar el conteo, los seis leen
# "4 fallos", prueban la clave y quedan 10 fallos; serializado, solo el primero
# prueba la clave (quinto fallo) y los demas ven el bloqueo.
Q "DELETE FROM LOG_ACCESOS WHERE USUARIO_INTENTADO = '$USR';
CALL SP_REGISTRAR_ACCESO($ID, '$USR', 'FALLIDO');
CALL SP_REGISTRAR_ACCESO($ID, '$USR', 'FALLIDO');
CALL SP_REGISTRAR_ACCESO($ID, '$USR', 'FALLIDO');
CALL SP_REGISTRAR_ACCESO($ID, '$USR', 'FALLIDO');" >/dev/null
igual "$(Q "SELECT COUNT(*) FROM LOG_ACCESOS WHERE USUARIO_INTENTADO = '$USR' AND ESTADO_INTENTO = 'FALLIDO';")" 4 "S36 fixture con 4 fallos previos"
Q "START TRANSACTION; SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = '$USR' FOR UPDATE; DO SLEEP(3); COMMIT;" >/dev/null &
retiene=$!
sleep 0.5
for i in 1 2 3 4 5 6; do login "mala-$i" > "$TMP/r$i" & done
wait
claves=$(cat "$TMP"/r* | grep -cx 'CLAVE')
bloqueos=$(cat "$TMP"/r* | grep -cx 'BLOQUEADO')
igual "$claves" 1 "S36 solo un intento simultaneo llega a probar la clave"
igual "$bloqueos" 5 "S36 los otros cinco quedan BLOQUEADO"
igual "$(Q "SELECT COUNT(*) FROM LOG_ACCESOS WHERE USUARIO_INTENTADO = '$USR' AND ESTADO_INTENTO = 'FALLIDO';")" 5 "S36 quedan exactamente 5 fallos registrados"

# --- 3. Bloqueado, ni la clave correcta entra ----------------------------------
igual "$(login "$CLAVE")" "BLOQUEADO" "S36 bloqueado, la clave correcta tambien espera"
igual "$(Q "SELECT COUNT(*) FROM SESIONES WHERE ID_USUARIO = $ID;")" 0 "S36 bloqueado no emite sesion"

echo
if [ "$fallos" -eq 0 ]; then echo "Resultado: todo OK"; else echo "Resultado: $fallos fallo(s)"; fi
[ "$fallos" -eq 0 ]
