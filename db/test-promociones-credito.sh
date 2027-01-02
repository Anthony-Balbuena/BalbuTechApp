#!/usr/bin/env bash
# Promociones de credito desde la base (odd promociones-credito, T1: S1-S4, S6, S7).
#
# Cubre, por la interfaz publica (45_SP_*_PROMOCION*, 45_SP_LISTAR/LEER_PROMOCION*):
#   - S1: crear (siempre INACTIVA, id de vuelta), editar, tabla de tasas (agregar, cambiar,
#     borrar), validar (VALIDO/INVALIDO con la lista), leer y listar (VIGENTE, FUTURA, VENCIDA,
#     INACTIVA y USADA).
#   - S2: con una linea financiada la promocion no se edita, no cambia su tabla ni se borra;
#     desactivar y acortar siguen permitidos. Activa: datos y tabla no se cambian (desactivar antes).
#   - S8: permite activar promociones solapadas, incluso del mismo alcance;
#     la fecha de fin ya pasada se rechaza.
#   - S4: tabla propia completa (sin huecos ni solapes en plazo 1..maximo efectivo e inicial
#     minima efectiva..100); sin tabla propia = valida (usa la politica); el efectivo hereda de
#     la politica vigente cuando la promocion lo deja en NULL.
#   - S6: alta con empleado y fecha de creacion; activar y desactivar guardan quien y cuando.
#   - S3/S5/S7: la promocion elegida aporta condiciones; sin seleccion se usa la politica.
#     Una promocion invalida se rechaza y no hay seleccion automatica.
#   - Permisos: VENDEDOR rechazado en cada procedimiento publico sin cambios; GERENTE y ADMIN pasan.
#
# Toda la fixture vive en UNA transaccion que se revierte al final (ROLLBACK): las rutinas
# solo abren transaccion propia si @@in_transaction = 0, asi que no confirman la de la prueba.
# Las fechas de solape son de 2031 y las categorias/productos usan el marcador ZZPR.
# Solo corre contra BALBU_TECH con confirmacion explicita y respaldo previo.
# Uso: PERMITIR_BALBU_TECH=1 DB_NAME=BALBU_TECH DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... bash db/test-promociones-credito.sh
set -u

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH}"

case "$DB_NAME" in
    BALBU_TECH)
        if [ "${PERMITIR_BALBU_TECH:-}" != 1 ]; then
            echo 'NO correr este test sin PERMITIR_BALBU_TECH=1 y un respaldo previo.' >&2
            exit 2
        fi ;;
    *) echo "NO correr este test contra $DB_NAME. Solo se permite BALBU_TECH con PERMITIR_BALBU_TECH=1." >&2; exit 2 ;;
esac


DB_USER="${DB_ADMIN_USER:?Falta DB_ADMIN_USER}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"

# --force: un error esperado no corta la corrida; cada asercion queda en su linea.
M() {
    MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --force \
        --default-character-set=utf8mb4 -N -B --database="$DB_NAME" "$@" 2>&1
}

# MH: igual que M pero con encabezados de columna (sin -N).
MH() {
    MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --force \
        --default-character-set=utf8mb4 -B --database="$DB_NAME" "$@" 2>&1
}

# ---------- Constructores del script SQL ----------
SQL="DELIMITER //
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci//
START TRANSACTION//
"
s()   { SQL+="$1//"$'\n'; }                                            # sentencia sin resultado propio
mk()  { SQL+="SELECT 'M|$1'//"$'\n'; }                                 # marcador antes de una llamada con filas
rd()  { SQL+="SELECT CONCAT('R|$1|', IFNULL(($2), 'NULL'))//"$'\n'; }  # valor escalar (una fila)
try() { # <etiqueta> <CALL>: captura el mensaje de error de la base ("NULL" si no hubo)
    SQL+="SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    $2;
END//
SELECT CONCAT('E|$1|', IFNULL(@err, 'NULL'))//
"
}
login() { # <usuario> <expresion del empleado>: sesion del usuario para los procedimientos
    s "CALL SP_LOGIN_AUTENTICAR('$1', 'dk-zzpr')"
    s "SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = '$1')"
    s "SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)"
    s "SET @ID_USUARIO_ACTUAL = @id_u"
    s "SET @ID_EMPLEADO_ACTUAL = $2"
}
# Foto de promociones, tasas y lineas financiadas: sirve para probar que un rechazo no cambia nada.
SNAP="SHA2(CONCAT(IFNULL((SELECT GROUP_CONCAT(CONCAT_WS(',', ID_PROMOCION, NOMBRE, FECHA_INICIO, FECHA_FIN,
    ESTADO, IFNULL(ID_PRODUCTO, 'N'), IFNULL(ID_CATEGORIA, 'N'), IFNULL(INICIAL_MINIMA_PCT, 'N'),
    IFNULL(PLAZO_MAXIMO_MESES, 'N'), IFNULL(ID_EMPLEADO_ESTADO, 'N'), IFNULL(FECHA_ESTADO, 'N'),
    IFNULL(FECHA_ULTIMO_CAMBIO, 'N')) ORDER BY ID_PROMOCION SEPARATOR ';') FROM PROMOCIONES_CREDITO), ''), '|',
    IFNULL((SELECT GROUP_CONCAT(CONCAT_WS(',', ID_TASA, IFNULL(ID_PROMOCION, 'N'), IFNULL(ID_POLITICA, 'N'),
    PLAZO_MIN_MESES, IFNULL(PLAZO_MAX_MESES, 'N'), INICIAL_MIN_PCT, IFNULL(INICIAL_MAX_PCT, 'N'), TASA_ANUAL)
    ORDER BY ID_TASA SEPARATOR ';') FROM TASAS_CREDITO), ''), '|',
    (SELECT COUNT(*) FROM FINANCIAMIENTO_LINEAS)), 256)"
# rechazo <etiqueta> <CALL>: el procedimiento falla y la foto de los datos queda igual.
rechazo() {
    s "SET @S_$1 = $SNAP"
    try "$1" "$2"
    rd "$1_SIN_CAMBIO" "SELECT IF($SNAP = @S_$1, 'SAME', 'DIFERENTE')"
}

M_PERMISO='ERROR: SIN PERMISO PARA ESTA OPERACION.'
M_NOEXISTE='ERROR: LA PROMOCION NO EXISTE.'
M_USADA='ERROR: LA PROMOCION YA FUE USADA EN UN CREDITO; SOLO SE PUEDE DESACTIVAR O ACORTAR.'
M_USADA_BORRAR='ERROR: LA PROMOCION YA FUE USADA EN UN CREDITO; NO SE PUEDE BORRAR.'
M_ACTIVA_CAMBIAR='ERROR: DESACTIVE LA PROMOCION ANTES DE CAMBIARLA.'
M_ACTIVA_BORRAR='ERROR: DESACTIVE LA PROMOCION ANTES DE BORRARLA.'
M_NO_TASA_PROMO='ERROR: LA TASA NO ESTA EN UNA PROMOCION.'
M_YA_ACTIVA='ERROR: LA PROMOCION YA ESTA ACTIVA.'
M_YA_INACTIVA='ERROR: LA PROMOCION YA ESTA INACTIVA.'
M_VENCIDA='ERROR: LA PROMOCION YA VENCIO; NO SE PUEDE ACTIVAR.'
M_ACORTAR_ANTES='ERROR: LA NUEVA FECHA DE FIN ES ANTERIOR AL INICIO.'
M_ACORTAR_SOLO='ERROR: ACORTAR SOLO PUEDE ADELANTAR LA FECHA DE FIN.'
M_FALTA_FIN='ERROR: FALTA LA NUEVA FECHA DE FIN.'
M_NOMBRE='ERROR: EL NOMBRE DE LA PROMOCION ES OBLIGATORIO.'
M_NOMBRE_LARGO='ERROR: EL NOMBRE PASA DE 80 CARACTERES.'
M_FECHAS='ERROR: FALTAN LAS FECHAS DE LA PROMOCION.'
M_FIN_ANTES='ERROR: LA FECHA DE FIN ES ANTERIOR A LA DE INICIO.'
M_ALCANCE='ERROR: LA PROMOCION ES DE UN PRODUCTO O DE UNA CATEGORIA, NO DE LAS DOS.'
M_PRODUCTO='ERROR: EL PRODUCTO NO EXISTE.'
M_CATEGORIA='ERROR: LA CATEGORIA NO EXISTE.'
M_INICIAL='ERROR: LA INICIAL MINIMA DEBE ESTAR ENTRE 0 Y 100.'
M_PLAZO='ERROR: EL PLAZO MAXIMO DEBE ESTAR ENTRE 1 Y 600 MESES.'
M_SOLAPE_TASA='ERROR: EL RANGO DE PLAZO E INICIAL SE SOLAPA CON OTRA FILA DE LA MISMA TABLA DE TASAS.'
M_TASA_RANGO='ERROR: EL PLAZO DESDE DEBE SER DE 1 MES O MAS.'

# ---------- Fixture ----------
s "CALL SP_INSERTAR_EMPLEADO('ZZ PR VENDEDOR', '00266600001', 'VENDEDOR', 15000.00, '8097770031', 'zzpr-ven@test.local', NULL)"
s "SET @emp_v = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00266600001')"
s "CALL SP_INSERTAR_EMPLEADO('ZZ PR GERENTE', '00266600002', 'GERENTE', 40000.00, '8097770032', 'zzpr-ger@test.local', NULL)"
s "SET @emp_g = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00266600002')"
s "CALL SP_INSERTAR_EMPLEADO('ZZ PR ADMIN', '00266600003', 'ADMIN', 40000.00, '8097770033', 'zzpr-adm@test.local', NULL)"
s "SET @emp_a = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00266600003')"
s "SET @pepper = (SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN')"
s "INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL, CLAVE_SERVIDOR)
VALUES ('zzpr_ven', 'x', @emp_v, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'VENDEDOR'), SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zzpr'), 256)),
       ('zzpr_ger', 'x', @emp_g, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'GERENTE'), SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zzpr'), 256)),
       ('zzpr_adm', 'x', @emp_a, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'ADMIN'), SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zzpr'), 256))"
s "INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZPR CATEGORIA')"
s "SET @cat = LAST_INSERT_ID()"
s "INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZPR OTRA CATEGORIA')"
s "SET @cat2 = LAST_INSERT_ID()"
s "INSERT INTO MARCAS (NOMBRE) VALUES ('ZZPR MARCA')"
s "SET @mar = LAST_INSERT_ID()"
s "INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION) VALUES ('ZZPR PROVEEDOR', '8097770051', 'zzpr-prov@test.local', 'TEST')"
s "SET @prov = LAST_INSERT_ID()"
s "INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZPR CELULAR', 'test promociones', 10000.00, 'ZZPR-CEL', @mar, @cat, @prov)"
s "SET @prod = LAST_INSERT_ID()"
s "INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZPR ACCESORIO', 'test promociones', 2000.00, 'ZZPR-ACC', @mar, @cat2, @prov)"
s "SET @prod2 = LAST_INSERT_ID()"
s "CALL SP_INSERTAR_CLIENTES('ZZ PR CLIENTE', '8097770061', 'zzpr-cli@test.local', NULL, '00277800001')"
s "SET @cli = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277800001')"
s "INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA)
VALUES (@cli, 500000.00, CURDATE() - INTERVAL 24 MONTH, @emp_g)"
s "UPDATE PERFIL_CREDITO_CLIENTE SET TOPE_MANUAL = 100000.00, TOPE_MANUAL_MOTIVO = 'FIXTURE PROMOCIONES',
       TOPE_MANUAL_EMPLEADO = @emp_g, TOPE_MANUAL_FECHA = NOW() WHERE ID_CLIENTE = @cli"
s "SET @vig = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1)"
s "SET @pi = (SELECT INICIAL_MINIMA_PCT FROM POLITICAS_CREDITO WHERE VIGENTE = 1)"
s "SET @pp = (SELECT PLAZO_MAXIMO_MESES FROM POLITICAS_CREDITO WHERE VIGENTE = 1)"
s "SET @tpol = (SELECT MIN(ID_TASA) FROM TASAS_CREDITO WHERE ID_POLITICA = @vig)"
login zzpr_ger "@emp_g"

# ---------- S7 (base): cotizacion antes de cualquier promocion de prueba ----------
mk Q_BASE
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00')), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_BASE_FIN'"

# ---------- S1: alta (siempre INACTIVA, con su empleado) ----------
try CRE1 "CALL 45_SP_CREAR_PROMOCION('ZZPR G1', '2031-01-01', '2031-01-31', NULL, NULL, 10.00, 12)"
s "SET @g1 = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR G1')"
rd CRE1_ID "SELECT @g1"
rd CRE1_ESTADO "SELECT CONCAT(ESTADO, '|', ID_EMPLEADO_CREA = @emp_g, '|', IFNULL(FECHA_ESTADO, 'NULL'), '|', IFNULL(ID_EMPLEADO_ESTADO, 'NULL')) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @g1"
rechazo CRE_NOMBRE "CALL 45_SP_CREAR_PROMOCION('   ', '2031-02-01', '2031-02-28', NULL, NULL, NULL, NULL)"
rechazo CRE_NOMBRE_LARGO "CALL 45_SP_CREAR_PROMOCION(REPEAT('X', 81), '2031-02-01', '2031-02-28', NULL, NULL, NULL, NULL)"
rechazo CRE_FECHAS "CALL 45_SP_CREAR_PROMOCION('ZZPR X', NULL, '2031-02-28', NULL, NULL, NULL, NULL)"
rechazo CRE_FIN_ANTES "CALL 45_SP_CREAR_PROMOCION('ZZPR X', '2031-02-28', '2031-02-01', NULL, NULL, NULL, NULL)"
rechazo CRE_ALCANCE "CALL 45_SP_CREAR_PROMOCION('ZZPR X', '2031-02-01', '2031-02-28', @cat, @prod, NULL, NULL)"
rechazo CRE_PRODUCTO "CALL 45_SP_CREAR_PROMOCION('ZZPR X', '2031-02-01', '2031-02-28', NULL, 999999999, NULL, NULL)"
rechazo CRE_CATEGORIA "CALL 45_SP_CREAR_PROMOCION('ZZPR X', '2031-02-01', '2031-02-28', 999999999, NULL, NULL, NULL)"
rechazo CRE_INICIAL "CALL 45_SP_CREAR_PROMOCION('ZZPR X', '2031-02-01', '2031-02-28', NULL, NULL, 150.00, NULL)"
rechazo CRE_PLAZO "CALL 45_SP_CREAR_PROMOCION('ZZPR X', '2031-02-01', '2031-02-28', NULL, NULL, NULL, 0)"

# S1: editar una promocion inactiva y sin uso.
try ED_G1 "CALL 45_SP_EDITAR_PROMOCION(@g1, 'ZZPR G1 EDITADA', '2031-01-01', '2031-01-31', NULL, NULL, 10.00, 12)"
rechazo ED_G1_FIN "CALL 45_SP_EDITAR_PROMOCION(@g1, 'ZZPR G1 EDITADA', '2031-01-31', '2031-01-01', NULL, NULL, 10.00, 12)"
rd ED_G1_NOMBRE "SELECT NOMBRE FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @g1"

# S1: tabla de tasas de una promocion inactiva.
try AG_G1_A "CALL 45_SP_AGREGAR_TASA_PROMOCION(@g1, 1, 13, 10.00, NULL, 10.000000)"
s "SET @tg1 = (SELECT ID_TASA FROM TASAS_CREDITO WHERE ID_PROMOCION = @g1 LIMIT 1)"
rd TG1_FILAS "SELECT COUNT(*) FROM TASAS_CREDITO WHERE ID_PROMOCION = @g1"
rechazo AG_TASA_PLAZO "CALL 45_SP_AGREGAR_TASA_PROMOCION(@g1, 0, 7, 0.00, NULL, 5.000000)"
rechazo AG_TASA_SOLAPE "CALL 45_SP_AGREGAR_TASA_PROMOCION(@g1, 1, 7, 0.00, NULL, 5.000000)"
rechazo AG_TASA_TASA "CALL 45_SP_AGREGAR_TASA_PROMOCION(@g1, 13, 24, 0.00, NULL, -1.000000)"
rechazo CH_TASA_POLITICA "CALL 45_SP_CAMBIAR_TASA_PROMOCION(@tpol, 1, 13, 10.00, NULL, 5.000000)"
rechazo BR_TASA_POLITICA "CALL 45_SP_BORRAR_TASA_PROMOCION(@tpol)"
rechazo CH_TASA_NOEXISTE "CALL 45_SP_CAMBIAR_TASA_PROMOCION(999999999, 1, 13, 10.00, NULL, 5.000000)"
rechazo BR_TASA_NOEXISTE "CALL 45_SP_BORRAR_TASA_PROMOCION(999999999)"
try CH_G1 "CALL 45_SP_CAMBIAR_TASA_PROMOCION(@tg1, 1, 13, 10.00, NULL, 11.000000)"
rd CH_G1_TASA "SELECT TASA_ANUAL FROM TASAS_CREDITO WHERE ID_TASA = @tg1"

# S1: validar y leer (la promocion de 10 % y 12 meses cubre con su fila).
mk VAL_G1
s "CALL 45_SP_VALIDAR_PROMOCION(@g1)"
s "SELECT 'M|VAL_G1_FIN'"
mk LEER_G1
s "CALL 45_SP_LEER_PROMOCION(@g1)"
s "SELECT 'M|LEER_G1_FIN'"

# ---------- S2 y S3: promocion usada; solapes entre niveles ----------
try CRE_USO "CALL 45_SP_CREAR_PROMOCION('ZZPR USADA', '2031-03-01', '2031-03-31', NULL, NULL, 10.00, 12)"
s "SET @puso = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR USADA')"
try AG_USO "CALL 45_SP_AGREGAR_TASA_PROMOCION(@puso, 1, 13, 10.00, NULL, 8.000000)"
s "SET @tuso = (SELECT ID_TASA FROM TASAS_CREDITO WHERE ID_PROMOCION = @puso)"
try ACT_USO "CALL 45_SP_ACTIVAR_PROMOCION(@puso)"
rd ACT_USO_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @puso"
# Una linea financiada que usa la promocion (las claves externas se omiten: fixture).
s "SET FOREIGN_KEY_CHECKS = 0"
s "INSERT INTO FINANCIAMIENTOS (ID_VENTA, ID_CLIENTE, ID_POLITICA, PRECIO_TOTAL, INICIAL, CAPITAL, TASA_ANUAL, FRECUENCIA, PLAZO_MESES, FECHA_INICIO, ESTADO, CONDICIONES, ID_EMPLEADO_CREA)
VALUES (999000001, @cli, @vig, 1000.00, 0.00, 1000.00, 10.000000, 'MENSUAL', 6, CURDATE(), 'PENDIENTE', '{}', @emp_g)"
s "SET @fin_fake = LAST_INSERT_ID()"
s "INSERT INTO FINANCIAMIENTO_LINEAS (ID_FINANCIAMIENTO, ID_DETALLE_VENTA, MONTO, ID_PROMOCION, ID_TASA, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, TASA_ANUAL)
VALUES (@fin_fake, 999000001, 1000.00, @puso, @tuso, 10.00, 12, 8.000000)"
s "SET FOREIGN_KEY_CHECKS = 1"
rechazo USO_EDITAR "CALL 45_SP_EDITAR_PROMOCION(@puso, 'ZZPR USADA 2', '2031-03-01', '2031-03-31', NULL, NULL, 10.00, 12)"
try USO_AGREGAR "CALL 45_SP_AGREGAR_TASA_PROMOCION(@puso, 13, 24, 10.00, NULL, 9.000000)"
rechazo USO_AGREGAR_SOLAPE "CALL 45_SP_AGREGAR_TASA_PROMOCION(@puso, 13, 24, 10.00, NULL, 9.500000)"
rd USO_TASAS "SELECT COUNT(*) FROM TASAS_CREDITO WHERE ID_PROMOCION = @puso"
rd USO_HIST_TASA "SELECT TASA_ANUAL FROM FINANCIAMIENTO_LINEAS WHERE ID_PROMOCION = @puso"
rechazo USO_CAMBIAR "CALL 45_SP_CAMBIAR_TASA_PROMOCION(@tuso, 1, 13, 10.00, NULL, 9.000000)"
rechazo USO_BORRAR_TASA "CALL 45_SP_BORRAR_TASA_PROMOCION(@tuso)"
rechazo USO_BORRAR "CALL 45_SP_BORRAR_PROMOCION(@puso)"
try USO_ACORTAR "CALL 45_SP_ACORTAR_PROMOCION(@puso, '2031-03-15')"
rd USO_ACORTADA "SELECT FECHA_FIN = '2031-03-15' FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @puso"
rechazo USO_ACORTAR_MAS "CALL 45_SP_ACORTAR_PROMOCION(@puso, '2031-04-01')"
rechazo USO_ACORTAR_ANTES "CALL 45_SP_ACORTAR_PROMOCION(@puso, '2030-12-31')"
rechazo USO_ACORTAR_NULL "CALL 45_SP_ACORTAR_PROMOCION(@puso, NULL)"
try USO_DESACTIVAR "CALL 45_SP_DESACTIVAR_PROMOCION(@puso)"
rd USO_DESACTIVADA "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @puso"
rechazo USO_DESACTIVAR_DOS "CALL 45_SP_DESACTIVAR_PROMOCION(@puso)"

# S3: solapes entre promociones ACTIVAS del mismo nivel.
try CRE_A "CALL 45_SP_CREAR_PROMOCION('ZZPR A', '2031-05-01', '2031-05-31', NULL, NULL, NULL, NULL)"
s "SET @pa = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR A')"
rd CRE_A_ID "SELECT @pa"
try ACT_A "CALL 45_SP_ACTIVAR_PROMOCION(@pa)"
rd ACT_A_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pa"
try CRE_B "CALL 45_SP_CREAR_PROMOCION('ZZPR B', '2031-05-15', '2031-06-15', NULL, NULL, NULL, NULL)"
s "SET @pb = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR B')"
try ACT_B "CALL 45_SP_ACTIVAR_PROMOCION(@pb)"
rd ACT_B_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pb"
try CRE_C "CALL 45_SP_CREAR_PROMOCION('ZZPR C', '2031-05-15', '2031-06-15', NULL, @prod, NULL, NULL)"
s "SET @pc = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR C')"
rd CRE_C_ID "SELECT @pc"
try ACT_C "CALL 45_SP_ACTIVAR_PROMOCION(@pc)"
rd ACT_C_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pc"
try CRE_D "CALL 45_SP_CREAR_PROMOCION('ZZPR D', '2031-05-15', '2031-06-15', @cat, NULL, NULL, NULL)"
s "SET @pd = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR D')"
try ACT_D "CALL 45_SP_ACTIVAR_PROMOCION(@pd)"
rd ACT_D_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pd"
try CRE_E "CALL 45_SP_CREAR_PROMOCION('ZZPR E', '2031-06-10', '2031-06-20', NULL, @prod, NULL, NULL)"
s "SET @pe = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR E')"
try ACT_E "CALL 45_SP_ACTIVAR_PROMOCION(@pe)"
rd ACT_E_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pe"
try CRE_F "CALL 45_SP_CREAR_PROMOCION('ZZPR F', '2031-05-31', '2031-06-10', NULL, NULL, NULL, NULL)"
s "SET @pf = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR F')"
try ACT_F "CALL 45_SP_ACTIVAR_PROMOCION(@pf)"
rd ACT_F_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pf"
try CRE_G "CALL 45_SP_CREAR_PROMOCION('ZZPR G', '2031-06-01', '2031-06-10', NULL, NULL, NULL, NULL)"
s "SET @pg = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR G')"
try ACT_G "CALL 45_SP_ACTIVAR_PROMOCION(@pg)"
rd ACT_G_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pg"
try CRE_V "CALL 45_SP_CREAR_PROMOCION('ZZPR V', CURDATE() - INTERVAL 20 DAY, CURDATE() - INTERVAL 11 DAY, NULL, NULL, NULL, NULL)"
s "SET @pv = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR V')"
rechazo ACT_V "CALL 45_SP_ACTIVAR_PROMOCION(@pv)"
rechazo ACT_YA "CALL 45_SP_ACTIVAR_PROMOCION(@pa)"

# ---------- S4: tabla propia completa; sin tabla = valida; efectivo heredado ----------
try CRE_T "CALL 45_SP_CREAR_PROMOCION('ZZPR T', '2031-07-01', '2031-07-31', NULL, @prod2, 20.00, 12)"
s "SET @pt = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR T')"
try AG_T1 "CALL 45_SP_AGREGAR_TASA_PROMOCION(@pt, 1, 7, 20.00, NULL, 5.000000)"
mk VAL_T
s "CALL 45_SP_VALIDAR_PROMOCION(@pt)"
s "SELECT 'M|VAL_T_FIN'"
rechazo ACT_T_HUECO "CALL 45_SP_ACTIVAR_PROMOCION(@pt)"
rechazo AG_T_SOLAPE "CALL 45_SP_AGREGAR_TASA_PROMOCION(@pt, 5, 8, 20.00, NULL, 6.000000)"
try AG_T2 "CALL 45_SP_AGREGAR_TASA_PROMOCION(@pt, 7, 13, 20.00, NULL, 6.000000)"
try ACT_T "CALL 45_SP_ACTIVAR_PROMOCION(@pt)"
rd ACT_T_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pt"
try CRE_I "CALL 45_SP_CREAR_PROMOCION('ZZPR I', '2031-08-01', '2031-08-31', NULL, @prod2, 20.00, 12)"
s "SET @pi_p = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR I')"
try AG_I1 "CALL 45_SP_AGREGAR_TASA_PROMOCION(@pi_p, 1, 13, 20.00, 50.00, 5.000000)"
mk VAL_I
s "CALL 45_SP_VALIDAR_PROMOCION(@pi_p)"
s "SELECT 'M|VAL_I_FIN'"
rechazo ACT_I_INICIAL "CALL 45_SP_ACTIVAR_PROMOCION(@pi_p)"
try CRE_N "CALL 45_SP_CREAR_PROMOCION('ZZPR N', '2031-09-01', '2031-09-30', NULL, @prod2, NULL, NULL)"
s "SET @pn = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR N')"
mk VAL_N
s "CALL 45_SP_VALIDAR_PROMOCION(@pn)"
s "SELECT 'M|VAL_N_FIN'"
try ACT_N "CALL 45_SP_ACTIVAR_PROMOCION(@pn)"
rd ACT_N_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pn"
try CRE_NI "CALL 45_SP_CREAR_PROMOCION('ZZPR NI', '2031-10-01', '2031-10-31', NULL, NULL, NULL, NULL)"
s "SET @pni = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR NI')"
try AG_NI "CALL 45_SP_AGREGAR_TASA_PROMOCION(@pni, 1, @pp + 1, @pi, NULL, 4.000000)"
mk VAL_NI
s "CALL 45_SP_VALIDAR_PROMOCION(@pni)"
s "SELECT 'M|VAL_NI_FIN'"
try ACT_NI "CALL 45_SP_ACTIVAR_PROMOCION(@pni)"
rd ACT_NI_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pni"

# R3-002: una TMP_CHOQUES_PROMOCION que quedo de una llamada anterior no rompe la validacion.
s "CREATE TEMPORARY TABLE TMP_CHOQUES_PROMOCION (BASURA INT)"
mk VAL_TMP
s "CALL 45_SP_VALIDAR_PROMOCION(@pn)"
s "SELECT 'M|VAL_TMP_FIN'"
# R3-003 (pin): la activacion bloquea la politica vigente antes de leer la competencia (ver comentario en el SP).
rd ACT_LOCK "SELECT LOCATE('SELECT COUNT(*) INTO v_bloqueo FROM POLITICAS_CREDITO WHERE VIGENTE = 1 FOR UPDATE', ROUTINE_DEFINITION) > 0 AND LOCATE('SELECT COUNT(*) INTO v_bloqueo FROM POLITICAS_CREDITO WHERE VIGENTE = 1 FOR UPDATE', ROUTINE_DEFINITION) < LOCATE('CALL 45_SP_CALCULAR_CHOQUES_PROMOCION(P_ID_PROMOCION)', ROUTINE_DEFINITION) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_NAME = '45_SP_ACTIVAR_PROMOCION'"

# ---------- S6: quien y cuando al activar y al desactivar ----------
rd ACT_A_AUDITORIA "SELECT CONCAT(ID_EMPLEADO_ESTADO = @emp_g, '|', IFNULL(FECHA_ESTADO, 'NULL')) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pa"

# ---------- S7: condiciones de la promocion elegida ----------
try CRE_GEN "CALL 45_SP_CREAR_PROMOCION('ZZPR GEN HOY', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY, NULL, NULL, 10.00, 12)"
s "SET @pgen = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR GEN HOY')"
try AG_GEN "CALL 45_SP_AGREGAR_TASA_PROMOCION(@pgen, 1, 13, 10.00, NULL, 6.000000)"
try ACT_GEN "CALL 45_SP_ACTIVAR_PROMOCION(@pgen)"
mk Q_GEN
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pgen)), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_GEN_FIN'"
try CRE_CAT "CALL 45_SP_CREAR_PROMOCION('ZZPR CAT HOY', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY, @cat, NULL, 20.00, 18)"
s "SET @pcat = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR CAT HOY')"
try AG_CAT "CALL 45_SP_AGREGAR_TASA_PROMOCION(@pcat, 1, 19, 20.00, NULL, 9.500000)"
try ACT_CAT "CALL 45_SP_ACTIVAR_PROMOCION(@pcat)"
mk Q_CAT
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pcat)), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_CAT_FIN'"
try CRE_PROD "CALL 45_SP_CREAR_PROMOCION('ZZPR PROD HOY', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY, NULL, @prod, 5.00, 24)"
s "SET @pprod = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR PROD HOY')"
try AG_PROD "CALL 45_SP_AGREGAR_TASA_PROMOCION(@pprod, 1, 25, 5.00, NULL, 7.000000)"
try ACT_PROD "CALL 45_SP_ACTIVAR_PROMOCION(@pprod)"
mk Q_PROD
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pprod)), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_PROD_FIN'"
# S3/S5/S7/S8: otra promocion vigente del mismo producto; ninguna se elige automaticamente.
try CRE_PROD2 "CALL 45_SP_CREAR_PROMOCION('ZZPR PROD 2 HOY', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY, NULL, @prod, 15.00, 12)"
s "SET @pprod2 = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR PROD 2 HOY')"
try ACT_PROD2 "CALL 45_SP_ACTIVAR_PROMOCION(@pprod2)"
rd PROD2_ESTADO "SELECT ESTADO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pprod2"
mk Q_SIN
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00')), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_SIN_FIN'"
# Interfaz publica de condiciones: promo explicita NULL tambien usa la politica.
mk Q_PROMO_NULL
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', NULL)), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_PROMO_NULL_FIN'"
mk Q_PRIMERA_SOLAPADA
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pprod)), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_PRIMERA_SOLAPADA_FIN'"
mk Q_GEN_ELEGIDA
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pgen)), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_GEN_ELEGIDA_FIN'"
mk Q_PROD2
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pprod2)), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_PROD2_FIN'"
# S7: dos propuestas identicas salvo la promocion deben ligar huellas distintas.
mk AUTH_PRIMERA
s "CALL 45_SP_AUTORIZAR_CREDITO('zzpr_ger', 'dk-zzpr', @cli, JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pprod)), 3000.00, 6, 'MENSUAL', 10.000000, 'ZZPR HUELLA A')"
s "SELECT 'M|AUTH_PRIMERA_FIN'"
mk AUTH_SEGUNDA
s "CALL 45_SP_AUTORIZAR_CREDITO('zzpr_ger', 'dk-zzpr', @cli, JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pprod2)), 3000.00, 6, 'MENSUAL', 10.000000, 'ZZPR HUELLA B')"
s "SELECT 'M|AUTH_SEGUNDA_FIN'"
rd AUTH_HUELLAS "SELECT IF(COUNT(*) = 2 AND COUNT(DISTINCT HUELLA) = 2, 'DISTINTAS', 'INVALIDO') FROM AUTORIZACIONES_CREDITO WHERE MOTIVO IN ('ZZPR HUELLA A', 'ZZPR HUELLA B') AND ID_EMPLEADO = @emp_g"
mk TASA_ELEGIDA
s "CALL 45_SP_EVALUAR_TASA_CANDIDATA(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pprod)), @cli, 3000.00, 6, 'MENSUAL', 7.000000)"
s "SELECT 'M|TASA_ELEGIDA_FIN'"
try CRE_SIN_COND "CALL 45_SP_CREAR_PROMOCION('ZZPR SIN COND', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY, NULL, @prod, NULL, NULL)"
s "SET @psin = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR SIN COND')"
try ACT_SIN_COND "CALL 45_SP_ACTIVAR_PROMOCION(@psin)"
mk Q_SIN_COND
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @psin)), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_SIN_COND_FIN'"
mk PREVIAS_ELEGIDA
s "CALL 45_SP_CONDICIONES_PREVIAS(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pprod)), @cli)"
s "SELECT 'M|PREVIAS_ELEGIDA_FIN'"
mk DETALLE_ELEGIDA
s "CALL 45_SP_DETALLE_COTIZACION(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pprod)), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|DETALLE_ELEGIDA_FIN'"
rd PROD_ELEGIDA_ID "SELECT @pprod"
mk LISTA_FIADO
s "CALL 45_SP_LISTAR_PROMOS_FIADO_PRODUCTO(@prod)"
s "SELECT 'M|LISTA_FIADO_FIN'"
mk LISTA_CONTADO
s "CALL 45_SP_LISTAR_PROMOS_VENTA_PRODUCTO(@prod)"
s "SELECT 'M|LISTA_CONTADO_FIN'"
rechazo PROMO_INEXISTENTE "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', 999999999)), @cli, 3000.00, 6, 'MENSUAL')"
rechazo PROMO_OTRO_PRODUCTO "CALL 45_SP_CONDICIONES_PREVIAS(JSON_ARRAY(JSON_OBJECT('producto', @prod2, 'monto', '10000.00', 'promo', @pprod)), @cli)"
rechazo PROMO_FUTURA "CALL 45_SP_DETALLE_COTIZACION(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pc)), @cli, 3000.00, 6, 'MENSUAL')"

# Listado con las cuatro promociones de prueba ya activas (VIGENTE, FUTURA, VENCIDA, INACTIVA).
s "UPDATE PROMOCIONES_CREDITO SET ESTADO = 'ACTIVA' WHERE ID_PROMOCION = @pv"
mk LST
s "CALL 45_SP_LISTAR_PROMOCIONES()"
s "SELECT 'M|LST_FIN'"
# S1 nombre del alcance: LEER de la promocion de categoria y de la de producto.
s "SET @pdc = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR D')"
s "SET @pcp = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZPR C')"
mk LEER_CAT
s "CALL 45_SP_LEER_PROMOCION(@pdc)"
s "SELECT 'M|LEER_CAT_FIN'"
mk LEER_PROD
s "CALL 45_SP_LEER_PROMOCION(@pcp)"
s "SELECT 'M|LEER_PROD_FIN'"
try DES_PROD "CALL 45_SP_DESACTIVAR_PROMOCION(@pprod)"
rechazo PROMO_INACTIVA "CALL 45_SP_EVALUAR_TASA_CANDIDATA(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pprod)), @cli, 3000.00, 6, 'MENSUAL', 10.000000)"
mk Q_CAT2
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00', 'promo', @pcat)), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_CAT2_FIN'"
try DES_CAT "CALL 45_SP_DESACTIVAR_PROMOCION(@pcat)"
try DES_GEN "CALL 45_SP_DESACTIVAR_PROMOCION(@pgen)"
mk Q_FIN
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(JSON_ARRAY(JSON_OBJECT('producto', @prod, 'monto', '10000.00')), @cli, 3000.00, 6, 'MENSUAL')"
s "SELECT 'M|Q_FIN_FIN'"

# ADMIN lee la promocion antes de las pruebas de escritura del vendedor. Una conexion
# root/balbu_admin omite la guarda SP_EXIGIR_PERMISO y esas pruebas pueden borrarla.
login zzpr_adm "@emp_a"
mk LEER_ADMIN
try LEER_ADMIN_CALL "CALL 45_SP_LEER_PROMOCION(@g1)"
s "SELECT 'M|LEER_ADMIN_FIN'"

# ---------- S5: VENDEDOR rechazado en cada procedimiento publico, sin cambios ----------
login zzpr_ven "@emp_v"
rechazo V_CREAR "CALL 45_SP_CREAR_PROMOCION('ZZPR VEND', '2031-12-01', '2031-12-31', NULL, NULL, NULL, NULL)"
rechazo V_EDITAR "CALL 45_SP_EDITAR_PROMOCION(@g1, 'ZZPR X', '2031-01-01', '2031-01-31', NULL, NULL, 10.00, 12)"
rechazo V_AGREGAR "CALL 45_SP_AGREGAR_TASA_PROMOCION(@g1, 13, 24, 10.00, NULL, 9.000000)"
rechazo V_CAMBIAR "CALL 45_SP_CAMBIAR_TASA_PROMOCION(@tg1, 1, 13, 10.00, NULL, 9.000000)"
rechazo V_BORRAR_TASA "CALL 45_SP_BORRAR_TASA_PROMOCION(@tg1)"
rechazo V_VALIDAR "CALL 45_SP_VALIDAR_PROMOCION(@g1)"
rechazo V_ACTIVAR "CALL 45_SP_ACTIVAR_PROMOCION(@g1)"
rechazo V_DESACTIVAR "CALL 45_SP_DESACTIVAR_PROMOCION(@pa)"
rechazo V_ACORTAR "CALL 45_SP_ACORTAR_PROMOCION(@pa, '2031-05-20')"
rechazo V_BORRAR "CALL 45_SP_BORRAR_PROMOCION(@g1)"
rechazo V_LISTAR "CALL 45_SP_LISTAR_PROMOCIONES()"
rechazo V_LEER "CALL 45_SP_LEER_PROMOCION(@g1)"

# ADMIN: tambien tiene CREDITO_POLITICAS y su empleado queda en la desactivacion.
login zzpr_adm "@emp_a"
try DES_ADMIN "CALL 45_SP_DESACTIVAR_PROMOCION(@pg)"
rd DES_ADMIN_QUIEN "SELECT CONCAT(ID_EMPLEADO_ESTADO = @emp_a, '|', IFNULL(FECHA_ESTADO, 'NULL')) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pg"
try BOR_ADMIN "CALL 45_SP_BORRAR_PROMOCION(@pv)"
rd BOR_ADMIN_NO "SELECT COUNT(*) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pv"

# ---------- Cierre ----------
rd FIN "SELECT 1"
SQL+="SET FOREIGN_KEY_CHECKS = 1//
ROLLBACK//
DELIMITER ;
"

OUT=$(printf '%s' "$SQL" | M)
rc=$?
# Encabezados de columna: segunda corrida, tambien revertida.
OUT_H=$(printf '%s' "$SQL" | MH)
# cabecera <etiqueta>: linea de encabezados del primer resultado que sigue al marcador M|<etiqueta>.
cabecera() {
    printf '%s\n' "$OUT_H" | awk -v L="M|$1" '$0 == L { n++; if (n == 2) { getline; print; exit } }'
}
fallos=0

ok() { echo "OK: $1"; }
falla() { echo "FALLO: $1" >&2; fallos=$((fallos + 1)); }
# val <etiqueta>: valor de la linea R|<etiqueta>|valor.
val() { printf '%s\n' "$OUT" | grep -E "^R\|$1\|" | tail -n 1 | sed "s/^R|$1|//"; }
# err <etiqueta>: mensaje de la linea E|<etiqueta>|mensaje ("NULL" si no hubo error).
err() { printf '%s\n' "$OUT" | grep -E "^E\|$1\|" | tail -n 1 | sed "s/^E|$1|//"; }
# fila <etiqueta> <campos cut>: primera fila con tabs despues de M|<etiqueta> (hasta el siguiente marcador).
fila() {
    printf '%s\n' "$OUT" | awk -v L="M|$1" '
        $0 == L { p = 1; next }
        /^M\|/ { p = 0 }
        p && index($0, "\t") > 0 { print; exit }' | cut -f"$2" | tr '\t' '|'
}
# columna <etiqueta> <nombre> <n>: columna n de la fila del listado cuyo NOMBRE (columna 2) es <nombre>.
columna() {
    printf '%s\n' "$OUT" | awk -F'\t' -v L="M|$1" -v N="$2" -v C="$3" '
        $0 == L { p = 1; next }
        /^M\|/ { p = 0 }
        p && $2 == N { print $C; exit }'
}
esperar() { # <descripcion> <obtenido> <esperado>
    if [ "$2" = "$3" ]; then ok "$1"; else falla "$1 (obtenido: ${2:-<vacio>}; esperado: $3)"; fi
}
# rech <etiqueta> <mensaje> <descripcion>: mensaje exacto y datos sin cambios.
rech() {
    esperar "$3: mensaje exacto" "$(err "$1")" "$2"
    esperar "$3: no cambia datos" "$(val "$1_SIN_CAMBIO")" "SAME"
}

# S7 base: sin promocion la cotizacion es la de la politica (referencia de S7).
Q_BASE_V=$(fila Q_BASE 1,4,6,7)

# S1
esperar "S1 crear: sin error" "$(err CRE1)" "NULL"
esperar "S1 crear: id devuelto (entero)" "$(val CRE1_ID | grep -cE '^[0-9]+$')" "1"
esperar "S1 crear: queda INACTIVA, con su empleado y sin activacion" "$(val CRE1_ESTADO)" "INACTIVA|1|NULL|NULL"
rech CRE_NOMBRE "$M_NOMBRE" "S1 crear: nombre vacio"
rech CRE_NOMBRE_LARGO "$M_NOMBRE_LARGO" "S1 crear: nombre de mas de 80"
rech CRE_FECHAS "$M_FECHAS" "S1 crear: sin fecha de inicio"
rech CRE_FIN_ANTES "$M_FIN_ANTES" "S1 crear: fin antes de inicio"
rech CRE_ALCANCE "$M_ALCANCE" "S1 crear: producto y categoria a la vez"
rech CRE_PRODUCTO "$M_PRODUCTO" "S1 crear: producto inexistente"
rech CRE_CATEGORIA "$M_CATEGORIA" "S1 crear: categoria inexistente"
rech CRE_INICIAL "$M_INICIAL" "S1 crear: inicial minima fuera de 0..100"
rech CRE_PLAZO "$M_PLAZO" "S1 crear: plazo maximo fuera de 1..600"
esperar "S1 editar: sin error (inactiva y sin uso)" "$(err ED_G1)" "NULL"
esperar "S1 editar: nombre nuevo" "$(val ED_G1_NOMBRE)" "ZZPR G1 EDITADA"
rech ED_G1_FIN "$M_FIN_ANTES" "S1 editar: fin antes de inicio"
esperar "S1 tabla: fila agregada sin error" "$(err AG_G1_A)" "NULL"
esperar "S1 tabla: una fila de la promocion" "$(val TG1_FILAS)" "1"
rech AG_TASA_PLAZO "$M_TASA_RANGO" "S1 tabla: plazo desde 0"
rech AG_TASA_SOLAPE "$M_SOLAPE_TASA" "S1 tabla: fila que se solapa con la de la promocion"
rech AG_TASA_TASA "ERROR: LA TASA ANUAL DEBE ESTAR ENTRE 0 Y 1000." "S1 tabla: tasa negativa"
rech CH_TASA_POLITICA "$M_NO_TASA_PROMO" "S1 tabla: no cambia una fila de la politica"
rech BR_TASA_POLITICA "$M_NO_TASA_PROMO" "S1 tabla: no borra una fila de la politica"
rech CH_TASA_NOEXISTE "$M_NO_TASA_PROMO" "S1 tabla: cambiar una fila que no existe"
rech BR_TASA_NOEXISTE "$M_NO_TASA_PROMO" "S1 tabla: borrar una fila que no existe"
esperar "S1 tabla: cambiar fila propia sin error" "$(err CH_G1)" "NULL"
esperar "S1 tabla: tasa cambiada" "$(val CH_G1_TASA)" "11.000000"
esperar "S1 validar: VALIDO, sin huecos ni solapes ni promociones que se pisen" \
    "$(fila VAL_G1 2,3,4,5)" "VALIDO|0|0|0"
esperar "S1 leer: cabecera de la promocion editada e inactiva" \
    "$(fila LEER_G1 1,2,5)" "$(val CRE1_ID)|ZZPR G1 EDITADA|INACTIVA"

# S2 usada
esperar "S2 usada: activar sin error (sin solape ni tabla incompleta)" "$(err ACT_USO)" "NULL"
rech USO_EDITAR "$M_USADA" "S2 usada: editar datos rechazado"
esperar "S2 usada: agregar rango no solapado a promo activa/usada" "$(err USO_AGREGAR)" "NULL"
esperar "S2 usada: conserva tasa original y agrega solo una fila" "$(val USO_TASAS)" "2"
esperar "S2 usada: no recalcula la tasa guardada en el credito" "$(val USO_HIST_TASA)" "8.000000"
rech USO_AGREGAR_SOLAPE "$M_SOLAPE_TASA" "S13 usada: solape rechazado sin cambiar datos"
rech USO_CAMBIAR "$M_USADA" "S2 usada: cambiar tasa rechazado"
rech USO_BORRAR_TASA "$M_USADA" "S2 usada: borrar tasa rechazado"
rech USO_BORRAR "$M_USADA_BORRAR" "S2 usada: borrar rechazado"
esperar "S2 usada: acortar sin error" "$(err USO_ACORTAR)" "NULL"
esperar "S2 usada: acortar deja la nueva fecha de fin" "$(val USO_ACORTADA)" "1"
rech USO_ACORTAR_MAS "$M_ACORTAR_SOLO" "S2 usada: acortar no alarga"
rech USO_ACORTAR_ANTES "$M_ACORTAR_ANTES" "S2 usada: acortar antes del inicio"
rech USO_ACORTAR_NULL "$M_FALTA_FIN" "S2 usada: acortar sin fecha"
esperar "S2 usada: desactivar sin error" "$(err USO_DESACTIVAR)" "NULL"
esperar "S2 usada: queda INACTIVA" "$(val USO_DESACTIVADA)" "INACTIVA"
rech USO_DESACTIVAR_DOS "$M_YA_INACTIVA" "S2 usada: desactivar dos veces"

# S8: promociones solapadas pueden activarse, incluso en el mismo alcance.
esperar "S8 activar A" "$(err ACT_A)" "NULL"
esperar "S8 A activa" "$(val ACT_A_ESTADO)" "ACTIVA"
esperar "S8 activar B general solapada" "$(err ACT_B)" "NULL"
esperar "S8 B activa" "$(val ACT_B_ESTADO)" "ACTIVA"
esperar "S8 C producto activa" "$(val ACT_C_ESTADO)" "ACTIVA"
esperar "S8 D categoria activa" "$(val ACT_D_ESTADO)" "ACTIVA"
esperar "S8 activar E mismo producto" "$(err ACT_E)" "NULL"
esperar "S8 E activa" "$(val ACT_E_ESTADO)" "ACTIVA"
esperar "S8 activar F ultimo dia inclusivo" "$(err ACT_F)" "NULL"
esperar "S8 F activa" "$(val ACT_F_ESTADO)" "ACTIVA"
esperar "S3 G (empieza el dia despues de A): activa" "$(val ACT_G_ESTADO)" "ACTIVA"
rech ACT_V "$M_VENCIDA" "S3 fecha de fin ya pasada"
rech ACT_YA "$M_YA_ACTIVA" "S3 activar una ya activa"

# S4 tabla propia
rech ACT_T_HUECO "ERROR: NO SE ACTIVA: LA TABLA DE TASAS TIENE 1 HUECO(S) Y 0 SOLAPE(S). VEA LA VALIDACION." \
    "S4 tabla con hueco en plazo 7..12"
esperar "S4 T: validar lista INVALIDO con 1 hueco" "$(fila VAL_T 2,3,4,5)" "INVALIDO|1|0|0"
rech AG_T_SOLAPE "$M_SOLAPE_TASA" "S4 tabla: fila que se solapa"
esperar "S4 T: completar la tabla sin error" "$(err AG_T2)" "NULL"
esperar "S4 T: activar con tabla completa" "$(val ACT_T_ESTADO)" "ACTIVA"
esperar "S4 I: validar lista el hueco de inicial 50..100" "$(fila VAL_I 2,3,4,5)" "INVALIDO|1|0|0"
rech ACT_I_INICIAL "ERROR: NO SE ACTIVA: LA TABLA DE TASAS TIENE 1 HUECO(S) Y 0 SOLAPE(S). VEA LA VALIDACION." \
    "S4 tabla sin cubrir inicial 50..100"
esperar "S4 N: sin tabla propia es VALIDO" "$(fila VAL_N 2,3,4,5)" "VALIDO|0|0|0"
esperar "S4 N: activa sin tabla" "$(val ACT_N_ESTADO)" "ACTIVA"
esperar "S4 NI: tabla que cubre el plazo y la inicial de la politica: VALIDO" \
    "$(fila VAL_NI 2,3,4,5)" "VALIDO|0|0|0"
esperar "S4 NI: activa con efectivo heredado" "$(val ACT_NI_ESTADO)" "ACTIVA"
esperar "R3-002: validar con una tabla temporal previa sigue VALIDO" "$(fila VAL_TMP 2,3,4,5)" "VALIDO|0|0|0"
esperar "R3-003: activar bloquea la politica vigente antes del chequeo de solapes" "$(val ACT_LOCK)" "1"

# S6
esperar "S6 activar A: quien (gerente) y cuando (fecha de activacion)" \
    "$(val ACT_A_AUDITORIA | grep -cE '^1\|20[0-9]{2}-')" "1"

# S3/S5/S7: se usan las condiciones de la promocion elegida, sin prioridad automatica.
Q_GEN_V=$(fila Q_GEN 1,4,6,7)
Q_CAT_V=$(fila Q_CAT 1,4,6,7)
Q_PROD_V=$(fila Q_PROD 1,4,6,7)
Q_CAT2_V=$(fila Q_CAT2 1,4,6,7)
Q_FIN_V=$(fila Q_FIN 1,4,6,7)
esperar "S7 general elegida: inicial minima 1000.00 y plazo 12" \
    "$(printf '%s' "$Q_GEN_V" | cut -d'|' -f1,2,4)" "OK|1000.00|12"
esperar "S7 categoria elegida: inicial 2000.00, plazo 18" \
    "$(printf '%s' "$Q_CAT_V" | cut -d'|' -f1,2,4)" "OK|2000.00|18"
esperar "S7 producto elegido: inicial 500.00, plazo 24" \
    "$(printf '%s' "$Q_PROD_V" | cut -d'|' -f1,2,4)" "OK|500.00|24"
esperar "S7 cotizaciones devuelven fila (no pasan vacias)" "$(printf '%s\n' "$Q_BASE_V" "$Q_GEN_V" "$Q_CAT_V" "$Q_PROD_V" | grep -c '|')" "4"
esperar "S7 categoria explicitamente elegida tras apagar producto" "$Q_CAT2_V" "$Q_CAT_V"
esperar "S7 todo apagado: igual a la cotizacion de antes" "$Q_FIN_V" "$Q_BASE_V"
esperar "S8 segunda promo del producto se activa" "$(err ACT_PROD2)" "NULL"
esperar "S8 segunda promo queda activa" "$(val PROD2_ESTADO)" "ACTIVA"
esperar "S7 sin promo no selecciona aun con dos promos" "$(fila Q_SIN 1,4,6,7)" "$Q_BASE_V"
esperar "S7 promo NULL explicita usa politica general" "$(fila Q_PROMO_NULL 1,4,6,7)" "$Q_BASE_V"
esperar "S7 general elegida no pierde contra producto" "$(fila Q_GEN_ELEGIDA 1,4,6,7)" "$Q_GEN_V"
esperar "S5 primera promo elegida con solape conserva condiciones" "$(fila Q_PRIMERA_SOLAPADA 1,4,6,7)" "$Q_PROD_V"
esperar "S5 segunda promo elegida aplica su inicial y plazo" "$(fila Q_PROD2 1,4,7)" "OK|1500.00|12"
esperar "S7 autorizar primera promocion" "$(fila AUTH_PRIMERA 1)" "OK"
esperar "S7 autorizar segunda promocion" "$(fila AUTH_SEGUNDA 1)" "OK"
esperar "S7 huella cambia al elegir otra promocion" "$(val AUTH_HUELLAS)" "DISTINTAS"
esperar "S3 promo sin condiciones activa" "$(err ACT_SIN_COND)" "NULL"
esperar "S3 promo sin condiciones usa politica" "$(fila Q_SIN_COND 1,4,6,7)" "$Q_BASE_V"
esperar "S7 evaluar usa tasa recomendada de promo elegida" "$(fila TASA_ELEGIDA 4)" "$(printf '%s' "$Q_PROD_V" | cut -d'|' -f3)"
esperar "S7 previas conserva promo elegida" "$(fila PREVIAS_ELEGIDA 3)" "$(val PROD_ELEGIDA_ID)"
esperar "S7 detalle conserva promo elegida" "$(fila DETALLE_ELEGIDA 3)" "$(val PROD_ELEGIDA_ID)"
esperar "S3 lista fiado incluye promo solo credito" "$(columna LISTA_FIADO 'ZZPR PROD HOY' 3)" "NINGUNO"
esperar "S3 lista contado excluye promo solo credito" "$(columna LISTA_CONTADO 'ZZPR PROD HOY' 3)" ""
rech PROMO_INEXISTENTE "ERROR: LA PROMOCION NO ESTA ACTIVA, VIGENTE O NO APLICA AL PRODUCTO." "S7 promo inexistente"
rech PROMO_OTRO_PRODUCTO "ERROR: LA PROMOCION NO ESTA ACTIVA, VIGENTE O NO APLICA AL PRODUCTO." "S7 promo fuera de alcance"
rech PROMO_FUTURA "ERROR: LA PROMOCION NO ESTA ACTIVA, VIGENTE O NO APLICA AL PRODUCTO." "S7 promo futura"
rech PROMO_INACTIVA "ERROR: LA PROMOCION NO ESTA ACTIVA, VIGENTE O NO APLICA AL PRODUCTO." "S7 promo inactiva"
# La tasa de cada promocion se suma al mismo aumento por plazo de la politica (plazo 6 en todas).
inc_g=$(awk -v g="$(printf '%s' "$Q_GEN_V" | cut -d'|' -f3)" 'BEGIN { printf "%.6f", g - 6 }')
inc_c=$(awk -v c="$(printf '%s' "$Q_CAT_V" | cut -d'|' -f3)" 'BEGIN { printf "%.6f", c - 9.5 }')
inc_p=$(awk -v p="$(printf '%s' "$Q_PROD_V" | cut -d'|' -f3)" 'BEGIN { printf "%.6f", p - 7 }')
esperar "S7 tasas: categoria y producto suman el mismo aumento por plazo que la general" "$inc_c $inc_p" "$inc_g $inc_g"
esperar "S7 listado: VIGENTE la general de hoy" "$(columna LST 'ZZPR GEN HOY' 6)" "VIGENTE"
esperar "S7 listado: FUTURA la A de 2031" "$(columna LST 'ZZPR A' 6)" "FUTURA"
esperar "S7 listado: VENCIDA la activa con fin pasado" "$(columna LST 'ZZPR V' 6)" "VENCIDA"
esperar "S7 listado: INACTIVA la desactivada" "$(columna LST 'ZZPR USADA' 6)" "INACTIVA"
esperar "S7 listado: la usada lo marca" "$(columna LST 'ZZPR USADA' 13)" "1"
esperar "S1 alcance: LISTAR termina en TIPO_DESCUENTO y VALOR_DESCUENTO" "$(cabecera LST | awk -F'\t' '{print $(NF-1)"|"$NF}')" "TIPO_DESCUENTO|VALOR_DESCUENTO"
esperar "S1 alcance: LEER termina en TIPO_DESCUENTO y VALOR_DESCUENTO" "$(cabecera LEER_G1 | awk -F'\t' '{print $(NF-1)"|"$NF}')" "TIPO_DESCUENTO|VALOR_DESCUENTO"
esperar "S1 alcance: listar general = General" "$(columna LST 'ZZPR G1 EDITADA' 14)" "General"
esperar "S1 alcance: listar categoria = nombre de la categoria" "$(columna LST 'ZZPR D' 14)" "ZZPR CATEGORIA"
esperar "S1 alcance: listar producto = nombre del producto" "$(columna LST 'ZZPR C' 14)" "ZZPR CELULAR"
esperar "S1 alcance: leer general = General" "$(fila LEER_G1 15)" "General"
esperar "S1 alcance: leer categoria = nombre de la categoria" "$(fila LEER_CAT 15)" "ZZPR CATEGORIA"
esperar "S1 alcance: leer producto = nombre del producto" "$(fila LEER_PROD 15)" "ZZPR CELULAR"
esperar "S7 listado: ACTIVA la de producto antes de apagarla" "$(columna LST 'ZZPR PROD HOY' 5)" "ACTIVA"

# S5: VENDEDOR y ADMIN
esperar "S5 ADMIN: leer sin error" "$(err LEER_ADMIN_CALL)" "NULL"
esperar "S5 ADMIN: lee la promocion" "$(fila LEER_ADMIN 1,2)" "$(val CRE1_ID)|ZZPR G1 EDITADA"
esperar "S6 ADMIN desactiva: queda su empleado y la fecha" \
    "$(val DES_ADMIN_QUIEN | grep -cE '^1\|20[0-9]{2}-')" "1"
esperar "S5 ADMIN: borrar una promocion ACTIVA se rechaza (hay que desactivarla antes)" "$(err BOR_ADMIN)" "$M_ACTIVA_BORRAR"
esperar "S5 ADMIN: la promocion activa sigue en la base" "$(val BOR_ADMIN_NO)" "1"

if ! printf '%s\n' "$OUT" | grep -qE '^R\|FIN\|1$'; then
    falla "la corrida SQL no llego al final (rc=$rc)"
fi
if [ "$fallos" -ne 0 ]; then
    echo "Resultado: $fallos fallo(s)"
    exit 1
fi
echo 'Resultado: todo OK'
