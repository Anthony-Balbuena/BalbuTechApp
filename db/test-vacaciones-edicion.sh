#!/usr/bin/env bash
# (21/11/2026) Test de la edicion de solicitudes de vacaciones (item 7 del P1).
#
# SP_ACTUALIZAR_VACACIONES existia sin llamador y con dos huecos verificados:
# no re-validaba el solapamiento contra las otras solicitudes del mismo empleado
# y no miraba que la fecha nueva no quedara en el pasado. Al cablear la pantalla
# de RRHH/ADMIN los dos huecos quedan alcanzables, asi que se cierran aca.
#
# Lo que verifica:
#   1. El mapeo rutina->permiso sigue en GESTIONAR_VACACIONES_EMPLEADO con
#      EXIGIR=1 y la guarda esta puesta en el SP.
#   2. Sin sesion se corta, y con VENDEDOR (sin el permiso) tambien.
#   3. Un rango que se cruza con otra solicitud no rechazada se rechaza y la
#      fila queda intacta; una RECHAZADA no bloquea.
#   4. Correr la solicitud sobre su propio rango no se cuenta como solapamiento.
#   5. Una fecha de inicio en el pasado se rechaza y la fila queda intacta.
#   6. Con ADMIN, un rango valido se edita y devuelve el mensaje de exito.
#   7. Las reglas que ya existian (inexistente, no PENDIENTE, ya termino y
#      fin < inicio) siguen cortando con su mensaje de siempre.
#   8. La pantalla de RRHH/ADMIN ofrece editar, llama al SP con las fechas
#      tipeadas y no cambia el estado; Aprobar y Rechazar siguen igual.
#   9. El empleado edita sus pendientes, nunca las de otro empleado.
#
# Uso (nunca contra la base viva):
#   set -a; . ./.env; set +a
#   DB_HOST=127.0.0.1 DB_NAME=BALBU_TECH_TEST bash db/test-vacaciones-edicion.sh
set -u

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"

DB_ADMIN_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
DB_APP_USER="${DB_USER:-balbu_app}"
DB_APP_PASSWORD="${DB_PASSWORD:?Falta DB_PASSWORD (revisar .env)}"

if [ "$DB_NAME" = "BALBU_TECH" ]; then
    echo "NO correr este test contra la base viva ($DB_NAME). Usa BALBU_TECH_TEST." >&2
    exit 2
fi

QA() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" -p"$DB_ADMIN_PASSWORD" --database="$DB_NAME" "$@"; }
QAPP() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_APP_USER" -p"$DB_APP_PASSWORD" --database="$DB_NAME" "$@"; }

CEDULA="TESTVAC001"
TOKEN_ADMIN="test-vac-edicion-admin-$(date +%s)"
TOKEN_VEND="test-vac-edicion-vend-$(date +%s)"
TOKEN_PROPIO="test-vac-propio-$(date +%s)"
USR_PROPIO="prueba_vac_edicion"
TMP=""

limpiar() {
    QA -e "DELETE FROM SESIONES WHERE TOKEN IN ('$TOKEN_ADMIN', '$TOKEN_VEND', '$TOKEN_PROPIO');
           DELETE FROM USUARIOS WHERE USUARIO = '$USR_PROPIO';
           DELETE FROM ROL_PERMISO WHERE ROL_NOMBRE = 'PRUEBA_VAC_EDICION';
           DELETE FROM ROLES WHERE NOMBRE_ROL = 'PRUEBA_VAC_EDICION';" >/dev/null 2>&1
    QA -e "DELETE FROM VACACIONES_EMPLEADOS WHERE ID_EMPLEADO IN (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '$CEDULA');" >/dev/null 2>&1
    QA -e "DELETE FROM EMPLEADOS WHERE CEDULA IN ('$CEDULA', 'TESTVAC002');" >/dev/null 2>&1
    QA -e "DELETE FROM SESIONES WHERE TOKEN IN ('$TOKEN_ADMIN', '$TOKEN_VEND');" >/dev/null 2>&1
    [ -n "$TMP" ] && rm -rf "$TMP"
}
trap limpiar EXIT
limpiar

# La salida de la app va fuera del repo. Se crea despues del primer limpiar
# (ese limpiar tambien borra el temporal).
TMP="$(mktemp -d "${TMPDIR:-/tmp}/vac-edicion.XXXXXX")"

fallos=0
fallo() { echo "FALLO: $*" >&2; fallos=$((fallos + 1)); }

# --- 1) El SP existe, esta mapeado con EXIGIR=1 y tiene la guarda ----------
mapeo=$(QA -N -B -e "SELECT CONCAT(IFNULL(PERMISO, '(sin fila)'), '|', EXIGIR) FROM PERMISO_POR_RUTINA WHERE RUTINA = 'SP_ACTUALIZAR_VACACIONES';" 2>&1)
case "$mapeo" in
    "GESTIONAR_VACACIONES_EMPLEADO|1") : ;;
    *) fallo "mapeo de SP_ACTUALIZAR_VACACIONES inesperado: '$mapeo' (se esperaba GESTIONAR_VACACIONES_EMPLEADO|1)" ;;
esac

tiene_guarda=$(QA -N -B -e "SELECT ROUTINE_DEFINITION LIKE '%SP_EXIGIR_PERMISO%' FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = '$DB_NAME' AND ROUTINE_NAME = 'SP_ACTUALIZAR_VACACIONES';" 2>&1)
case "$tiene_guarda" in
    "1") : ;;
    *) fallo "SP_ACTUALIZAR_VACACIONES no tiene la guarda SP_EXIGIR_PERMISO (respuesta='$tiene_guarda')" ;;
esac

# --- Fixtures --------------------------------------------------------------
# Fechas relativas a hoy: el test no envejece. A = +10..+11, B = +20..+21
# (la que se edita), C = +30..+32 RECHAZADA, y una ya terminada (-10..-5).
# Todos los rangos son cortos a proposito: el trigger del tope anual cuenta
# los dias no rechazados del ano, y este test no quiere toparse con el.
QA -e "
INSERT INTO EMPLEADOS (NOMBRE, CEDULA, CARGO, SALARIO, TELEFONO, EMAIL, FECHA_INGRESO)
VALUES ('PRUEBA VACACIONES EDICION', '$CEDULA', 'PRUEBA', 1000, 'T-VE-001', 've-001@test.local', CURDATE());

SET @EMP = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '$CEDULA');

INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO, FECHA_INICIO, FECHA_FIN, ESTADO)
VALUES (@EMP, DATE_ADD(CURDATE(), INTERVAL 10 DAY), DATE_ADD(CURDATE(), INTERVAL 11 DAY), 'PENDIENTE'),
       (@EMP, DATE_ADD(CURDATE(), INTERVAL 20 DAY), DATE_ADD(CURDATE(), INTERVAL 21 DAY), 'PENDIENTE'),
       (@EMP, DATE_ADD(CURDATE(), INTERVAL 30 DAY), DATE_ADD(CURDATE(), INTERVAL 32 DAY), 'RECHAZADO'),
       (@EMP, DATE_SUB(CURDATE(), INTERVAL 10 DAY), DATE_SUB(CURDATE(), INTERVAL 5 DAY), 'PENDIENTE');

SELECT LAST_INSERT_ID();" >/dev/null 2>&1

ID_A=$(QA -N -B -e "SELECT V.ID_VACACION FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E ON E.ID_EMPLEADO = V.ID_EMPLEADO
                    WHERE E.CEDULA = '$CEDULA' AND V.ESTADO = 'PENDIENTE' AND V.FECHA_INICIO > CURDATE() ORDER BY V.FECHA_INICIO LIMIT 1;" 2>&1)
ID_B=$(QA -N -B -e "SELECT V.ID_VACACION FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E ON E.ID_EMPLEADO = V.ID_EMPLEADO
                    WHERE E.CEDULA = '$CEDULA' AND V.ESTADO = 'PENDIENTE' AND V.FECHA_INICIO > CURDATE() ORDER BY V.FECHA_INICIO LIMIT 1 OFFSET 1;" 2>&1)
ID_C=$(QA -N -B -e "SELECT V.ID_VACACION FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E ON E.ID_EMPLEADO = V.ID_EMPLEADO
                    WHERE E.CEDULA = '$CEDULA' AND V.ESTADO = 'RECHAZADO' LIMIT 1;" 2>&1)
ID_FIN=$(QA -N -B -e "SELECT V.ID_VACACION FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E ON E.ID_EMPLEADO = V.ID_EMPLEADO
                      WHERE E.CEDULA = '$CEDULA' AND V.FECHA_FIN < CURDATE() LIMIT 1;" 2>&1)
case "$ID_A|$ID_B|$ID_C|$ID_FIN" in
    ''|*[!0-9|]*) fallo "no se armaron las solicitudes de prueba (A='$ID_A' B='$ID_B' C='$ID_C' FIN='$ID_FIN')" ;;
esac

# Fechas para las pruebas, todas relativas a hoy.
D10=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 10 DAY);" 2>&1)   # inicio de A
D11=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 11 DAY);" 2>&1)   # fin de A
D12=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 12 DAY);" 2>&1)   # justo despues de A
D24=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 24 DAY);" 2>&1)   # libre
D26=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 26 DAY);" 2>&1)   # libre
D31=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 31 DAY);" 2>&1)   # dentro de C (RECHAZADA)
D33=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 33 DAY);" 2>&1)   # dentro de C (RECHAZADA)
D40=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 40 DAY);" 2>&1)
D38=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 38 DAY);" 2>&1)
DPASADO=$(QA -N -B -e "SELECT DATE_SUB(CURDATE(), INTERVAL 3 DAY);" 2>&1)
DPASADO2=$(QA -N -B -e "SELECT DATE_SUB(CURDATE(), INTERVAL 2 DAY);" 2>&1)

# Foto de la fila que se edita: despues de cada rechazo tiene que quedar igual.
foto() { QA -N -B -e "SELECT CONCAT(FECHA_INICIO, '|', FECHA_FIN, '|', ESTADO) FROM VACACIONES_EMPLEADOS WHERE ID_VACACION = $ID_B;"; }
FOTO_INICIAL=$(foto)

# --- 2) Sin sesion, el SP se corta ---------------------------------------
sin_sesion=$(QAPP -e "CALL SP_ACTUALIZAR_VACACIONES($ID_B, NULL, NULL);" 2>&1)
if ! printf '%s' "$sin_sesion" | grep -qiE "SESION INVALIDA|SIN PERMISO"; then
    fallo "sin sesion, SP_ACTUALIZAR_VACACIONES no se corto (salida='$sin_sesion')"
fi

# --- 3) Con VENDEDOR (sin GESTIONAR_VACACIONES_EMPLEADO), se corta --------
ID_VEND=$(QA -N -B -e "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'prueba.vendedor' LIMIT 1;" 2>&1)
case "$ID_VEND" in
    ''|*[!0-9]*) fallo "no se encontro el usuario de prueba 'prueba.vendedor' (id='$ID_VEND')" ;;
    *)
        QA -e "INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA) VALUES ('$TOKEN_VEND', $ID_VEND, DATE_ADD(NOW(), INTERVAL 1 HOUR));" >/dev/null 2>&1
        con_vend=$(QAPP -e "SET @TOKEN_SESION = '$TOKEN_VEND'; CALL SP_ACTUALIZAR_VACACIONES($ID_B, NULL, NULL);" 2>&1)
        if ! printf '%s' "$con_vend" | grep -qiE "SIN PERMISO|SESION INVALIDA|ESA SOLICITUD NO ES TUYA"; then
            fallo "VENDEDOR pudo llamar SP_ACTUALIZAR_VACACIONES (salida='$con_vend')"
        fi
        ;;
esac

# Sesion ADMIN: la que tiene GESTIONAR_VACACIONES_EMPLEADO.
ID_ADMIN=$(QA -N -B -e "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'admin' LIMIT 1;" 2>&1)
case "$ID_ADMIN" in
    ''|*[!0-9]*) fallo "no se encontro el usuario 'admin' (id='$ID_ADMIN')" ;;
    *) QA -e "INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA) VALUES ('$TOKEN_ADMIN', $ID_ADMIN, DATE_ADD(NOW(), INTERVAL 1 HOUR));" >/dev/null 2>&1 ;;
esac
CALL_ADMIN() { QAPP -e "SET @TOKEN_SESION = '$TOKEN_ADMIN'; CALL SP_ACTUALIZAR_VACACIONES($1, $2, $3);" 2>&1; }

# Isolated self-service role: no management permission, no borrowed identity.
. "$(dirname "$0")/lib-clave-prueba.sh"
HASH=$(clave_pbkdf2 "${BALBU_PASS:?Falta BALBU_PASS}") || exit 1
QA -e "INSERT INTO ROLES (NOMBRE_ROL) VALUES ('PRUEBA_VAC_EDICION');
INSERT INTO ROL_PERMISO (ROL_NOMBRE, ID_PERMISO)
 SELECT 'PRUEBA_VAC_EDICION', ID_PERMISO FROM PERMISOS WHERE NOMBRE_PERMISO='SOLICITAR_PERMISO';
INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL)
 SELECT '$USR_PROPIO', '$HASH', E.ID_EMPLEADO, R.ID_ROL FROM EMPLEADOS E, ROLES R
 WHERE E.CEDULA='$CEDULA' AND R.NOMBRE_ROL='PRUEBA_VAC_EDICION';
INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA)
 SELECT '$TOKEN_PROPIO', ID_USUARIO, DATE_ADD(NOW(), INTERVAL 1 HOUR)
 FROM USUARIOS WHERE USUARIO='$USR_PROPIO';" || exit 1
CALL_PROPIO() { QAPP -e "SET @TOKEN_SESION = '$TOKEN_PROPIO'; CALL SP_ACTUALIZAR_VACACIONES($1, $2, $3);" 2>&1; }
r=$(CALL_PROPIO "$ID_B" NULL NULL); rc=$?
if [ "$rc" -ne 0 ] || ! grep -Fq "EXITO: VACACIONES (ID: $ID_B)" <<<"$r" || [ "$(foto)" != "$FOTO_INICIAL" ]; then
    fallo "el propietario no pudo conservar sus fechas pendientes: $r"
fi
# Expired identity must fail closed and preserve the row.
QA -e "UPDATE SESIONES SET EXPIRA=DATE_SUB(NOW(), INTERVAL 1 HOUR) WHERE TOKEN='$TOKEN_PROPIO';" || exit 1
r=$(CALL_PROPIO "$ID_B" NULL NULL); rc=$?
if [ "$rc" -eq 0 ] || ! grep -Fq 'SESION INVALIDA' <<<"$r" || [ "$(foto)" != "$FOTO_INICIAL" ]; then
    fallo "una sesion vencida pudo editar una solicitud: $r"
fi
QA -e "UPDATE SESIONES SET EXPIRA=DATE_ADD(NOW(), INTERVAL 1 HOUR) WHERE TOKEN='$TOKEN_PROPIO';" || exit 1
QA -e "INSERT INTO EMPLEADOS (NOMBRE, CEDULA, CARGO, SALARIO, TELEFONO, EMAIL, FECHA_INGRESO)
VALUES ('PRUEBA VACACIONES AJENA', 'TESTVAC002', 'PRUEBA', 1000, 'T-VE-002', 've-002@test.local', CURDATE());
UPDATE USUARIOS SET ID_EMPLEADO=(SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='TESTVAC002') WHERE USUARIO='$USR_PROPIO';" || exit 1
r=$(CALL_PROPIO "$ID_B" NULL NULL); rc=$?
if [ "$rc" -eq 0 ] || ! grep -Fq 'ESA SOLICITUD NO ES TUYA' <<<"$r" || [ "$(foto)" != "$FOTO_INICIAL" ]; then
    fallo "otro empleado pudo editar la solicitud: $r"
fi
QA -e "UPDATE USUARIOS SET ID_EMPLEADO=(SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='$CEDULA') WHERE USUARIO='$USR_PROPIO';" || exit 1

# The same validation rules apply to self-service, including persisted state.
for args in "'$DPASADO', NULL" "'$D11', '$D12'" "'$D40', '$D38'"; do
    r=$(QAPP -e "SET @TOKEN_SESION='$TOKEN_PROPIO'; CALL SP_ACTUALIZAR_VACACIONES($ID_B, $args);" 2>&1); rc=$?
    if [ "$rc" -eq 0 ] || [ "$(foto)" != "$FOTO_INICIAL" ]; then
        fallo "una edicion propia invalida cambio fechas o devolvio exito: $r"
    fi
done
r=$(CALL_PROPIO "$ID_C" NULL NULL); rc=$?
if [ "$rc" -eq 0 ] || ! grep -Fq 'SOLO SE PUEDEN MODIFICAR VACACIONES PENDIENTES' <<<"$r"; then
    fallo "el propietario pudo editar una solicitud rechazada: $r"
fi
YEAR_TEST=$(QA -N -B -e 'SELECT YEAR(CURDATE())+2;')
r=$(CALL_PROPIO "$ID_B" "'$YEAR_TEST-02-01'" "'$YEAR_TEST-02-15'"); rc=$?
if [ "$rc" -ne 0 ] || [ "$(foto)" != "$YEAR_TEST-02-01|$YEAR_TEST-02-15|PENDIENTE" ]; then
    fallo "el propietario no pudo reservar exactamente 15 dias: $r"
fi
FOTO_CUPO=$(foto)
r=$(CALL_PROPIO "$ID_B" NULL "'$YEAR_TEST-02-16'"); rc=$?
if [ "$rc" -eq 0 ] || [ "$(foto)" != "$FOTO_CUPO" ] || ! grep -q '15 DÍAS' <<<"$r"; then
    fallo "el propietario pudo exceder el limite anual: $r"
fi
INICIO_ORIGINAL=${FOTO_INICIAL%%|*}
FIN_ORIGINAL=${FOTO_INICIAL#*|}; FIN_ORIGINAL=${FIN_ORIGINAL%%|*}
r=$(CALL_PROPIO "$ID_B" "'$INICIO_ORIGINAL'" "'$FIN_ORIGINAL'") || fallo "no se pudo restaurar el rango propio: $r"
# Only the start changes, then NULL keeps it while the end changes via UI below.
r=$(CALL_PROPIO "$ID_B" "'$FIN_ORIGINAL'" NULL); rc=$?
if [ "$rc" -ne 0 ] || [ "$(foto)" != "$FIN_ORIGINAL|$FIN_ORIGINAL|PENDIENTE" ]; then
    fallo "NULL no conservo el fin al editar el inicio: $r"
fi
r=$(CALL_PROPIO "$ID_B" "'$INICIO_ORIGINAL'" NULL) || fallo "no se pudo restaurar el inicio: $r"

# A role with management permission alone keeps its previous access; a role
# without either permission cannot use the ownership branch.
QA -e "UPDATE USUARIOS SET ID_EMPLEADO=(SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='TESTVAC002') WHERE USUARIO='$USR_PROPIO';
DELETE FROM ROL_PERMISO WHERE ROL_NOMBRE='PRUEBA_VAC_EDICION';
INSERT INTO ROL_PERMISO (ROL_NOMBRE, ID_PERMISO)
 SELECT 'PRUEBA_VAC_EDICION', ID_PERMISO FROM PERMISOS WHERE NOMBRE_PERMISO='GESTIONAR_VACACIONES_EMPLEADO';" || exit 1
r=$(CALL_PROPIO "$ID_B" NULL NULL); rc=$?
if [ "$rc" -ne 0 ] || ! grep -Fq "EXITO: VACACIONES (ID: $ID_B)" <<<"$r" || [ "$(foto)" != "$FOTO_INICIAL" ]; then
    fallo "un rol solo de gestion perdio acceso a una solicitud ajena: $r"
fi
QA -e "DELETE FROM ROL_PERMISO WHERE ROL_NOMBRE='PRUEBA_VAC_EDICION';
UPDATE USUARIOS SET ID_EMPLEADO=(SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='$CEDULA') WHERE USUARIO='$USR_PROPIO';" || exit 1
r=$(CALL_PROPIO "$ID_B" NULL NULL); rc=$?
if [ "$rc" -eq 0 ] || ! grep -Fq 'SIN PERMISO' <<<"$r" || [ "$(foto)" != "$FOTO_INICIAL" ]; then
    fallo "el propietario sin permiso pudo editar: $r"
fi
QA -e "INSERT INTO ROL_PERMISO (ROL_NOMBRE, ID_PERMISO)
 SELECT 'PRUEBA_VAC_EDICION', ID_PERMISO FROM PERMISOS WHERE NOMBRE_PERMISO='SOLICITAR_PERMISO';" || exit 1

# --- 4) Solapamiento con otra no rechazada: se rechaza y no toca la fila ---
r=$(CALL_ADMIN "$ID_B" "'$D11'" "'$D12'")
if ! printf '%s' "$r" | grep -q "YA TIENE VACACIONES PENDIENTES O APROBADAS EN ESE RANGO"; then
    fallo "un rango que se cruza con A no se rechazo (salida='$r')"
fi
if [ "$(foto)" != "$FOTO_INICIAL" ]; then
    fallo "el solapamiento rechazado igual movio la fila ($(foto) vs $FOTO_INICIAL)"
fi

# --- 5) Una RECHAZADA no bloquea ------------------------------------------
r=$(CALL_ADMIN "$ID_B" "'$D31'" "'$D33'")
if ! printf '%s' "$r" | grep -q "EXITO: VACACIONES (ID: $ID_B) ACTUALIZADAS CORRECTAMENTE"; then
    fallo "editar sobre una solicitud RECHAZADA no dio exito (salida='$r')"
fi

# --- 6) Correr sobre su propio rango no es solapamiento -------------------
r=$(CALL_ADMIN "$ID_B" "'$D31'" "'$D33'")
if ! printf '%s' "$r" | grep -q "EXITO: VACACIONES (ID: $ID_B)"; then
    fallo "repetir el mismo rango se tomo como solapamiento (salida='$r')"
fi
r=$(CALL_ADMIN "$ID_B" "'$D24'" "'$D26'")
if ! printf '%s' "$r" | grep -q "EXITO: VACACIONES (ID: $ID_B)"; then
    fallo "mover la solicitud a un rango libre no dio exito (salida='$r')"
fi

# --- 7) Fecha de inicio en el pasado: se rechaza y no toca la fila --------
FOTO_ANTES=$(foto)
r=$(CALL_ADMIN "$ID_B" "'$DPASADO'" "'$DPASADO2'")
if ! printf '%s' "$r" | grep -q "LA FECHA DE INICIO NO PUEDE SER ANTERIOR A HOY"; then
    fallo "una fecha de inicio pasada no se rechazo (salida='$r')"
fi
if [ "$(foto)" != "$FOTO_ANTES" ]; then
    fallo "la fecha pasada rechazada igual movio la fila ($(foto) vs $FOTO_ANTES)"
fi

# --- 8) Las reglas de antes siguen cortando con su mensaje ---------------
r=$(CALL_ADMIN "2147483647" "'$D24'" "'$D26'")
if ! printf '%s' "$r" | grep -q "REGISTRO DE VACACIONES NO ENCONTRADO"; then
    fallo "un ID inexistente ya no corta (salida='$r')"
fi

r=$(CALL_ADMIN "$ID_C" "'$D24'" "'$D26'")
if ! printf '%s' "$r" | grep -q "SOLO SE PUEDEN MODIFICAR VACACIONES PENDIENTES"; then
    fallo "una solicitud RECHAZADA se pudo editar (salida='$r')"
fi

r=$(CALL_ADMIN "$ID_FIN" "'$D24'" "'$D26'")
if ! printf '%s' "$r" | grep -q "NO SE PUEDEN MODIFICAR VACACIONES QUE YA TERMINARON"; then
    fallo "una solicitud ya terminada ya no corta con su mensaje (salida='$r')"
fi

r=$(CALL_ADMIN "$ID_B" "'$D40'" "'$D38'")
if ! printf '%s' "$r" | grep -q "LA FECHA DE FIN NO PUEDE SER MENOR A LA DE INICIO"; then
    fallo "el fin invertido ya no corta con su mensaje (salida='$r')"
fi

# --- 9) La pantalla de RRHH/ADMIN: editar, y las opciones de siempre ------
# Hasta aca el SP se probo suelto. Esto prueba lo que ese tramo no puede ver:
# que la pantalla de gestion ofrezca la edicion, que llame al SP con las fechas
# tipeadas, y que Aprobar y Rechazar sigan haciendo lo de siempre.
APP="${APP:-./output/app}"
LIMITE="${LIMITE:-10}"
BALBU_USER="${BALBU_USER:-admin}"
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS (clave del usuario admin)}"
export BALBU_ALLOW_DEV_LOGIN=1

if [ ! -x "$APP" ]; then
    fallo "falta el binario $APP: corre 'bash build.sh' primero"
else
    D25=$(QA -N -B -e "SELECT DATE_ADD(CURDATE(), INTERVAL 25 DAY);" 2>&1)
    # Only self-service permission: Mis vacaciones is option 2 after Mis permisos.
    printf '\n2\n3\n%s\n\n%s\n' "$ID_B" "$D24" \
        | BALBU_USER="$USR_PROPIO" BALBU_PASS="$BALBU_PASS" DB_NAME="$DB_NAME" DB_HOST="$DB_HOST" \
          timeout "$LIMITE" "$APP" >"$TMP/out-propio.txt" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ] || ! grep -Fq "EXITO: VACACIONES (ID: $ID_B)" "$TMP/out-propio.txt" \
       || [ "$(foto)" != "$D24|$D24|PENDIENTE" ]; then
        fallo "la pantalla del empleado no guardo su fecha conservando inicio/estado"
    fi
    SALIDA_APP="$TMP/out-edit.txt"

    # Entrada: Enter del "Presione Enter" del login DEV; 4 = Empleados;
    # 13 = Gestionar vacaciones; el ID de B; 3 = Editar fechas; Enter deja la
    # fecha de inicio como estaba; la fecha de fin nueva. Despues de eso el SP
    # ya se llamo: el resto lo cierra el EOF.
    printf '\n4\n13\n%s\n3\n\n%s\n' "$ID_B" "$D25" \
        | BALBU_USER="$BALBU_USER" BALBU_PASS="$BALBU_PASS" DB_NAME="$DB_NAME" DB_HOST="$DB_HOST" \
          timeout "$LIMITE" "$APP" >"$SALIDA_APP" 2>&1

    if ! grep -q "Acceso concedido \[DEV\]" "$SALIDA_APP"; then
        fallo "la pantalla de gestion no abrio (¿usuario/clave/BD?)"
    else
        if ! grep -Fq "Accion (1 Aprobar / 2 Rechazar / 3 Editar fechas):" "$SALIDA_APP"; then
            fallo "la pantalla de gestion no ofrece editar las fechas"
        fi
        if ! grep -Fq "EXITO: VACACIONES (ID: $ID_B) ACTUALIZADAS CORRECTAMENTE" "$SALIDA_APP"; then
            fallo "editar por la pantalla no devolvio el mensaje del SP"
        fi
        fin_bd=$(QA -N -B -e "SELECT FECHA_FIN FROM VACACIONES_EMPLEADOS WHERE ID_VACACION = $ID_B;")
        if [ "$fin_bd" != "$D25" ]; then
            fallo "la pantalla no guardo la fecha tipeada (fin en BD='$fin_bd', se esperaba '$D25')"
        fi
        estado_bd=$(QA -N -B -e "SELECT ESTADO FROM VACACIONES_EMPLEADOS WHERE ID_VACACION = $ID_B;")
        if [ "$estado_bd" != "PENDIENTE" ]; then
            fallo "editar las fechas cambio el estado (quedo '$estado_bd')"
        fi
    fi

    # Rechazar (la opcion 2 de siempre) sigue resolviendo la solicitud.
    SALIDA_RECH="$TMP/out-rech.txt"
    printf '\n4\n13\n%s\n2\n' "$ID_A" \
        | BALBU_USER="$BALBU_USER" BALBU_PASS="$BALBU_PASS" DB_NAME="$DB_NAME" DB_HOST="$DB_HOST" \
          timeout "$LIMITE" "$APP" >"$SALIDA_RECH" 2>&1
    if ! grep -Fq "EXITO: VACACION ID $ID_A ACTUALIZADA A ESTADO: RECHAZADO" "$SALIDA_RECH"; then
        fallo "rechazar por la pantalla no devolvio el mensaje del SP"
    fi
    estado_a=$(QA -N -B -e "SELECT ESTADO FROM VACACIONES_EMPLEADOS WHERE ID_VACACION = $ID_A;")
    if [ "$estado_a" != "RECHAZADO" ]; then
        fallo "rechazar por la pantalla dejo la solicitud en '$estado_a'"
    fi

    # Aprobar (la opcion 1) tambien.
    SALIDA_APR="$TMP/out-apr.txt"
    printf '\n4\n13\n%s\n1\n' "$ID_B" \
        | BALBU_USER="$BALBU_USER" BALBU_PASS="$BALBU_PASS" DB_NAME="$DB_NAME" DB_HOST="$DB_HOST" \
          timeout "$LIMITE" "$APP" >"$SALIDA_APR" 2>&1
    if ! grep -Fq "EXITO: VACACION ID $ID_B ACTUALIZADA A ESTADO: APROBADO" "$SALIDA_APR"; then
        fallo "aprobar por la pantalla no devolvio el mensaje del SP"
    fi
    estado_b=$(QA -N -B -e "SELECT ESTADO FROM VACACIONES_EMPLEADOS WHERE ID_VACACION = $ID_B;")
    if [ "$estado_b" != "APROBADO" ]; then
        fallo "aprobar por la pantalla dejo la solicitud en '$estado_b'"
    fi
    FOTO_APROBADA=$(foto)
    r=$(CALL_PROPIO "$ID_B" NULL NULL); rc=$?
    if [ "$rc" -eq 0 ] || ! grep -Fq 'SOLO SE PUEDEN MODIFICAR VACACIONES PENDIENTES' <<<"$r" \
       || [ "$(foto)" != "$FOTO_APROBADA" ]; then
        fallo "el propietario pudo modificar una solicitud aprobada: $r"
    fi

    # Existing return option remains 2; editing is appended as option 3.
    # Entrada: Enter del login DEV; 6 = Mis vacaciones; 2 = Volver.
    SALIDA_MIAS="$TMP/out-mias.txt"
    printf '\n6\n2\n' \
        | BALBU_USER="$BALBU_USER" BALBU_PASS="$BALBU_PASS" DB_NAME="$DB_NAME" DB_HOST="$DB_HOST" \
          timeout "$LIMITE" "$APP" >"$SALIDA_MIAS" 2>&1
    submenu_mias=$(awk '/=== MIS VACACIONES ===/{f=1} f{print} f && /Seleccione una opcion:/{exit}' "$SALIDA_MIAS")
    n_mias=$(printf '%s\n' "$submenu_mias" | grep -c '^[0-9]\+\. ' || true)
    if [ "$n_mias" -ne 3 ]; then
        fallo "Mis vacaciones muestra $n_mias opciones, se esperaban 3"
    fi
    if ! printf '%s\n' "$submenu_mias" | grep -q "Editar"; then
        fallo "Mis vacaciones no ofrece editar solicitudes pendientes"
    fi

    if [ "${VERBOSE:-0}" = "1" ]; then
        echo "--- salida de la app ---"
        sed 's/\x1b\[[0-9;]*m//g; s/^/  /' "$SALIDA_APP"
    fi
fi

if [ "$fallos" -eq 0 ]; then
    echo "OK vacaciones-edicion: solapamiento, fecha pasada, pantalla y reglas previas funcionando"
fi
exit "$fallos"
