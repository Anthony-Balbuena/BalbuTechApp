#!/usr/bin/env bash
# (03/11/2026) Prueba de la guarda de permisos dentro de los SPs (modulo 66).
#
# Cubre:
#   1. Sin token, un SP guardado rechaza la llamada.
#   2. Con token de VENDEDOR, un SP de consulta de metodos de pago pasa.
#   3. Con el mismo token, un SP que exige CATEGORIAS_VER se rechaza.
#   4. El rechazo queda registrado en LOG_PERMISO_SP.
#
# Uso (nunca contra la base viva):
#   BALBU_PASS=<clave del admin> DB_NAME=BALBU_TECH_TEST bash db/test-permisos-sp.sh
set -u

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
# DB_PASSWORD del entorno es la clave de la app (balbu_app, ver .env); se
# guarda antes de pisarla con la del admin.
APP_USER="${DB_APP_USER:-balbu_app}"
APP_PASS="${DB_APP_PASSWORD:-${DB_PASSWORD:-}}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS (clave del usuario admin)}"

USR="prueba_perm_sp"
CED="TESTPMSP1"
# (18/11/2026) Segundo usuario, con rol SUBGERENTE: ve el modulo Empleados
# (tiene EMPLEADOS_VER) pero no debe poder pedir el recibo de nadie. Es el
# adversario real de la nomina: el heuristico de mapeo le daba el recibo a
# EMPLEADOS_VER, que es justo el permiso que el SUBGERENTE si tiene.
USR_SUB="prueba_perm_sp_sub"
CED_SUB="TESTPMSP2"

if [ "$DB_NAME" = "BALBU_TECH" ]; then
    echo "NO correr este test contra la base viva ($DB_NAME). Usa BALBU_TECH_TEST." >&2
    exit 2
fi
if [ -z "$APP_PASS" ]; then
    echo "Falta la clave de $APP_USER (DB_PASSWORD del .env) para probar como app." >&2
    exit 1
fi

QA() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASSWORD" --database="$DB_NAME" "$@"; }
# Conexion como la app: es la unica que el control tiene que frenar.
QAPP() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$APP_USER" -p"$APP_PASS" --database="$DB_NAME" "$@"; }

exigiendo=$(QA -N -e "SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE EXIGIR = 1" 2>&1)
case "$exigiendo" in
    ''|*[!0-9]*)
        echo "ERROR: no hay conexion util a $DB_HOST:$DB_PORT ($exigiendo)." >&2
        exit 1
        ;;
    0)
        echo "AVISO: ninguna rutina tiene EXIGIR = 1; el test no probaria nada." >&2
        exit 1
        ;;
esac

TMP="$(mktemp -d "${TMPDIR:-/tmp}/perm-sp.XXXXXX")"
limpiar_datos() {
    local id
    id=$(QA -N -e "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = '$USR';")
    QA -e "DELETE FROM LOG_ACCESOS WHERE USUARIO_INTENTADO = '$USR';" >/dev/null 2>&1
    case "$id" in
        ''|*[!0-9]*) : ;;
        *)
            QA -e "DELETE FROM SESIONES WHERE ID_USUARIO = $id;" >/dev/null 2>&1
            QA -e "DELETE FROM LOG_USUARIOS WHERE ID_USUARIO = $id OR ID_USUARIO_ADMIN = $id;" >/dev/null 2>&1
            ;;
    esac
    QA -e "DELETE FROM USUARIOS WHERE USUARIO = '$USR';" >/dev/null 2>&1
    QA -e "DELETE FROM EMPLEADOS WHERE CEDULA = '$CED';" >/dev/null 2>&1
    # El usuario del control de la nomina (rol SUBGERENTE).
    local id_sub
    id_sub=$(QA -N -e "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = '$USR_SUB';")
    case "$id_sub" in
        ''|*[!0-9]*) : ;;
        *) QA -e "DELETE FROM SESIONES WHERE ID_USUARIO = $id_sub;" >/dev/null 2>&1 ;;
    esac
    QA -e "DELETE FROM USUARIOS WHERE USUARIO = '$USR_SUB';" >/dev/null 2>&1
    QA -e "DELETE FROM EMPLEADOS WHERE CEDULA = '$CED_SUB';" >/dev/null 2>&1
}
limpiar() { limpiar_datos; rm -rf "$TMP"; }
trap limpiar EXIT
limpiar_datos

. "$(dirname "$0")/lib-clave-prueba.sh"
HASH=$(clave_pbkdf2 "$BALBU_PASS")
# El derivado es el ultimo campo de pbkdf2$iter$sal$hash.
DERIV="${HASH##*\$}"

QA -e "INSERT INTO EMPLEADOS (NOMBRE, CEDULA, CARGO, SALARIO, TELEFONO, EMAIL, FECHA_INGRESO)
       VALUES ('PRUEBA PERM SP', '$CED', 'PRUEBA', 1000, 'T-PMSP-1', 'perm-sp@test.local', '2026-11-03');"
EMP=$(QA -N -e "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '$CED';")
ID_ROL=$(QA -N -e "SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'VENDEDOR';")
if [ -z "$EMP" ] || [ -z "$ID_ROL" ]; then
    echo "ERROR: falta el rol VENDEDOR o no se creo el empleado de prueba." >&2
    exit 1
fi
QA -e "INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL)
       VALUES ('$USR', '$HASH', $EMP, $ID_ROL);"

# ---------------------------------------------------------------------------
# (18/11/2026) Usuario con rol SUBGERENTE para el control de la nomina. No pasa
# por el login: alcanza con una fila en SESIONES, porque lo que se prueba es la
# guarda del SP, no el login (ese ya tiene sus tests). El token se elige con
# caracteres que no usa ningun otro test para no pisar sesiones ajenas.
# ---------------------------------------------------------------------------
QA -e "INSERT INTO EMPLEADOS (NOMBRE, CEDULA, CARGO, SALARIO, TELEFONO, EMAIL, FECHA_INGRESO)
       VALUES ('PRUEBA PERM SP SUB', '$CED_SUB', 'PRUEBA', 1000, 'T-PMSP-2', 'perm-sp-sub@test.local', '2026-11-03');"
EMP_SUB=$(QA -N -e "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '$CED_SUB';")
ID_ROL_SUB=$(QA -N -e "SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'SUBGERENTE';")
if [ -z "$EMP_SUB" ] || [ -z "$ID_ROL_SUB" ]; then
    echo "ERROR: falta el rol SUBGERENTE o no se creo el empleado de prueba." >&2
    exit 1
fi
QA -e "INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL)
       VALUES ('$USR_SUB', '$HASH', $EMP_SUB, $ID_ROL_SUB);"
ID_USR_SUB=$(QA -N -e "SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = '$USR_SUB';")
TOKEN_SUB="$(printf 'p%.0s' $(seq 1 64))"
QA -e "INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA)
       VALUES ('$TOKEN_SUB', $ID_USR_SUB, DATE_ADD(NOW(), INTERVAL 1 HOUR));"

# El adversario tiene que tener de verdad el permiso viejo, si no el control no
# prueba nada: SUBGERENTE ve el modulo Empleados por EMPLEADOS_VER.
tiene_ver=$(QA -N -e "SELECT FN_TIENE_PERMISO('$USR_SUB', 'EMPLEADOS_VER');")
tiene_nomina=$(QA -N -e "SELECT FN_TIENE_PERMISO('$USR_SUB', 'GESTIONAR_NOMINA');")
if [ "$tiene_ver" != "1" ] || [ "$tiene_nomina" != "0" ]; then
    echo "ERROR: el rol SUBGERENTE no quedo con el perfil esperado (EMPLEADOS_VER=$tiene_ver GESTIONAR_NOMINA=$tiene_nomina)." >&2
    exit 1
fi

# Token real, emitido por el servidor con la clave correcta.
LOGIN=$(QA -N -e "CALL SP_LOGIN_AUTENTICAR('$USR', '$DERIV');" 2>&1 | tail -n 1)
RESULTADO=$(printf '%s' "$LOGIN" | cut -f1)
TOKEN=$(printf '%s' "$LOGIN" | cut -f9)
if [ "$RESULTADO" != "OK" ] || [ -z "$TOKEN" ]; then
    echo "ERROR: no se pudo obtener token de prueba (resultado='$RESULTADO')." >&2
    exit 1
fi

fallos=0
fallo() { echo "FALLO: $*"; fallos=$((fallos + 1)); }

# Los SP retirados y sus permisos no deben sobrevivir en la base migrada.
retirados="'SP_REPORTE_STOCK_CRITICO','SP_KARDEX_PRODUCTO','SP_KARDEX_TODOS','SP_COMPRAS_ULTIMAS','SP_REPORTE_VENTAS','SP_BUSCAR_MARCA','SP_LISTAR_MARCAS'"
for tabla in rutinas permisos; do
    if [ "$tabla" = rutinas ]; then
        cuenta=$(QA -N -e "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_TYPE = 'PROCEDURE' AND ROUTINE_NAME IN ($retirados);" 2>&1)
    else
        cuenta=$(QA -N -e "SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE RUTINA IN ($retirados);" 2>&1)
    fi
    if [ "$cuenta" != 0 ]; then
        fallo "quedan SP retirados en $tabla o fallo la consulta: $cuenta"
    fi
done

# --- 1) Sin token ---------------------------------------------------------
sin_token=$(QAPP -e "CALL SP_LISTAR_METODOS_PAGO();" 2>&1); rc_sin=$?
if ! printf '%s' "$sin_token" | grep -q "SESION INVALIDA"; then
    fallo "sin token, SP_LISTAR_METODOS_PAGO no fue rechazado (rc=$rc_sin): $sin_token"
fi

# --- 2) Con token de VENDEDOR, lo permitido pasa --------------------------
permitido=$(QAPP -e "SET @TOKEN_SESION = '$TOKEN'; CALL SP_LISTAR_METODOS_PAGO();" 2>&1)
if printf '%s' "$permitido" | grep -q "SIN PERMISO\|SESION INVALIDA"; then
    fallo "VENDEDOR no pudo consultar metodos de pago (deberia poder)"
fi

# --- 3) Con el mismo token, lo prohibido se corta -------------------------
prohibido=$(QAPP -e "SET @TOKEN_SESION = '$TOKEN'; CALL SP_LISTAR_CATEGORIAS();" 2>&1); rc_prohibido=$?
if ! printf '%s' "$prohibido" | grep -q "SIN PERMISO"; then
    fallo "VENDEDOR pudo llamar SP_LISTAR_CATEGORIAS (exige CATEGORIAS_VER; rc=$rc_prohibido): $prohibido"
fi

# --- 4) Queda registrado --------------------------------------------------
rechazos=$(QA -N -e "SELECT COUNT(*) FROM LOG_PERMISO_SP
                      WHERE RUTINA = 'SP_LISTAR_CATEGORIAS'
                        AND USUARIO = '$USR' AND RESULTADO = 'SIN_PERMISO';")
case "$rechazos" in
    ''|*[!0-9]*) fallo "no se pudo leer LOG_PERMISO_SP" ;;
    0) fallo "el rechazo no quedo registrado en LOG_PERMISO_SP" ;;
esac

# --- 5) Nomina: la puerta y la rutina exigen el mismo permiso --------------
# (18/11/2026) Con token de SUBGERENTE (tiene EMPLEADOS_VER, no tiene
# GESTIONAR_NOMINA) las tres rutinas de la nomina se cortan. La pantalla de
# nomina se abre con GESTIONAR_NOMINA; si estas rutinas quedaran mapeadas a
# EMPLEADOS_VER, cualquiera que vea el modulo Empleados podria leer el recibo de
# cualquier persona (nombre, cedula y salario) y marcarle los bonos como pagados
# sin haber entrado nunca a la pantalla.
for call in "SP_GENERAR_RECIBO_EMPLEADO($EMP)" \
            "SP_LISTAR_BONOS_PENDIENTES_EMPLEADO($EMP)" \
            "SP_PAGAR_NOMINA_EMPLEADO($EMP)"; do
    rutina="${call%%(*}"
    salida=$(QAPP -e "SET @TOKEN_SESION = '$TOKEN_SUB'; CALL $call;" 2>&1)
    if ! printf '%s' "$salida" | grep -q "SIN PERMISO"; then
        fallo "SUBGERENTE pudo llamar $rutina (exige GESTIONAR_NOMINA): $salida"
    fi
    # Y no alcanza con el error: los datos del recibo no se pueden haber ido.
    if printf '%s' "$salida" | grep -q "1000.00"; then
        fallo "$rutina devolvio el sueldo a un rol sin GESTIONAR_NOMINA"
    fi
done

# Con token de VENDEDOR (sin ninguno de los dos permisos) tambien se corta.
salida=$(QAPP -e "SET @TOKEN_SESION = '$TOKEN'; CALL SP_GENERAR_RECIBO_EMPLEADO($EMP);" 2>&1)
if ! printf '%s' "$salida" | grep -q "SIN PERMISO"; then
    fallo "VENDEDOR pudo llamar SP_GENERAR_RECIBO_EMPLEADO: $salida"
fi

# El rechazo de la nomina queda registrado igual que los otros.
rechazos_nomina=$(QA -N -e "SELECT COUNT(*) FROM LOG_PERMISO_SP
                             WHERE RUTINA = 'SP_GENERAR_RECIBO_EMPLEADO'
                               AND USUARIO = '$USR_SUB' AND RESULTADO = 'SIN_PERMISO';")
case "$rechazos_nomina" in
    ''|*[!0-9]*) fallo "no se pudo leer LOG_PERMISO_SP para la nomina" ;;
    0) fallo "el rechazo de la nomina no quedo registrado en LOG_PERMISO_SP" ;;
esac

# --- 6) Datos de sueldo: el permiso y sus roles ----------------------------
# (22/11/2026) La regla del dueno: el sueldo lo ven ADMIN, RRHH y CONTABILIDAD.
# GESTIONAR_SUELDOS tiene que existir y estar SOLO en esos tres roles.
roles_sueldo=$(QA -N -e "SELECT GROUP_CONCAT(RP.ROL_NOMBRE ORDER BY RP.ROL_NOMBRE SEPARATOR ',')
                           FROM ROL_PERMISO RP JOIN PERMISOS P ON P.ID_PERMISO = RP.ID_PERMISO
                          WHERE P.NOMBRE_PERMISO = 'GESTIONAR_SUELDOS';")
if [ "$roles_sueldo" != "ADMIN,CONTABILIDAD,RRHH" ]; then
    fallo "GESTIONAR_SUELDOS quedo en '$roles_sueldo' (esperado ADMIN,CONTABILIDAD,RRHH)"
fi

# --- 7) Sueldo: las rutinas internas no son ejecutables por la app --------
# Ninguna de estas rutinas tiene llamador C++ directo. La cuenta balbu_app
# debe recibir ERROR 1370 antes de entrar al cuerpo o a SP_EXIGIR_PERMISO.
for call in "SP_REPORTE_NOMINA_TOTAL()" \
            "SP_REGISTRAR_LIQUIDACION($EMP, CURDATE(), 1, 1000, 'RENUNCIA', 'prueba')"; do
    rutina="${call%%(*}"
    for token in "$TOKEN_SUB" "$TOKEN"; do
        salida=$(QAPP -e "SET @TOKEN_SESION = '$token'; CALL $call;" 2>&1)
        if ! printf '%s' "$salida" | grep -q "ERROR 1370"; then
            fallo "balbu_app pudo ejecutar $rutina (debe ser denegada por EXECUTE): $salida"
        fi
    done
done

# --- 8) SP_CONSULTAR_EMPLEADOS no filtra SALARIO --------------------------
# La rutina no tiene llamador C++ directo, asi que la app recibe ERROR 1370.
# Como balbu_admin se comprueba aparte que el resultado real no exponga salario.
salida_app=$(QAPP -e "SET @TOKEN_SESION = '$TOKEN_SUB'; CALL SP_CONSULTAR_EMPLEADOS(NULL, NULL);" 2>&1)
if ! printf '%s' "$salida_app" | grep -q "ERROR 1370"; then
    fallo "balbu_app pudo ejecutar SP_CONSULTAR_EMPLEADOS (debe ser denegada por EXECUTE): $salida_app"
fi
salida=$(QA -e "CALL SP_CONSULTAR_EMPLEADOS(NULL, NULL);" 2>&1)
if printf '%s' "$salida" | grep -q "ERROR"; then
    fallo "SP_CONSULTAR_EMPLEADOS fallo como admin: $salida"
fi
if ! printf '%s' "$salida" | grep -q "ID_EMPLEADO"; then
    fallo "SP_CONSULTAR_EMPLEADOS no devolvio la lista (falta el encabezado ID_EMPLEADO)"
fi
if printf '%s' "$salida" | grep -qi "SALARIO"; then
    fallo "SP_CONSULTAR_EMPLEADOS todavia devuelve la columna SALARIO"
fi
if printf '%s' "$salida" | grep -q "1000.00"; then
    fallo "SP_CONSULTAR_EMPLEADOS filtro un sueldo (1000.00)"
fi

# Y el permiso correcto si pasa no se prueba aca: de eso se ocupa
# db/test-nomina-pantalla.sh, que entra a la pantalla con un rol que tiene
# GESTIONAR_NOMINA y nada mas, dibuja el recibo, cobra y lee el detalle. Este
# archivo prueba la frontera (lo que se corta); el otro, el camino.

if [ "$fallos" -eq 0 ]; then
    echo "OK guarda de permisos en SPs (sin token, permitido, prohibido, nomina y registro)."
    exit 0
fi
echo "--- sin token ---"; printf '%s\n' "$sin_token" | head -n 3
echo "--- permitido ---"; printf '%s\n' "$permitido" | head -n 3
echo "--- prohibido ---"; printf '%s\n' "$prohibido" | head -n 3
exit 1
