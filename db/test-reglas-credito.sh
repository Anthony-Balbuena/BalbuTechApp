#!/usr/bin/env bash
# Reglas de credito desde la app (odd reglas-credito, T1: S2, S4, S5; T3: bordes y VENDEDOR por procedimiento).
#   - T3 (L5): VENDEDOR rechazado por la guarda en CADA uno de los 10 procedimientos publicos, con
#     el mensaje exacto y sin cambios (una comprobacion por llamada). GERENTE permitido: ya cubierto
#     por las llamadas de GERENTE del bloque S2 (crear, editar, agregar, cambiar, borrar, validar,
#     publicar, descartar y leer borrador/vigente).
#   - T3 bordes: inicial hasta 100 deja el 100 % sin cubrir; sin tope (NULL) lo cubre; plazo = PLAZO_MAXIMO
#     (12) sin cubrir es HUECO y cubierto (hasta 13 exclusivo) es VALIDO.
#
# Cubre, por la interfaz publica (45_SP_*_BORRADOR_*, 45_SP_LEER_*, 45_SP_MONTO_MAXIMO_FIAR):
#   - S2: crear el borrador copia la vigente y sus tasas; uno solo; editar valores con
#     mensajes exactos; agregar, cambiar y borrar tasas del borrador (solape con el mensaje
#     de la base); validar con la lista exacta de huecos; publicar rechazado con huecos sin
#     cambiar nada; publicar completo: la vigente pasa a historial con quien y cuando; descartar.
#   - S4: el primer borrador (sin publicacion desde la app) arranca con INCREMENTO 0; el
#     siguiente, despues de publicar, copia el aumento publicado.
#   - S5: CREDITO_POLITICAS: VENDEDOR rechazado por la guarda (sin cambios); GERENTE y ADMIN
#     pasan; las lecturas tambien exigen el permiso.
#   - Ventas: el monto maximo usa la politica vigente aunque haya un borrador con otras
#     tasas; ningun procedimiento de venta menciona el borrador.
#
# Toda la fixture vive en UNA transaccion que se revierte al final (ROLLBACK). No hay DDL
# (un DDL dentro de la transaccion la confirmaria).
# Solo corre contra BALBU_TECH_TEST o BALBU_TECH_TEST_LAB.
# Uso: DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH_TEST_LAB DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... bash db/test-reglas-credito.sh
set -u

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:?Falta DB_ADMIN_USER}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO correr este test contra $DB_NAME. Usa BALBU_TECH_TEST o BALBU_TECH_TEST_LAB." >&2; exit 2 ;;
esac

# --force: un error esperado no corta la corrida; cada asercion queda en su linea.
M() {
    MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --force \
        --default-character-set=utf8mb4 -N -B --database="$DB_NAME" "$@" 2>&1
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

# Politica(s) que cumplen una condicion ($1): suma de sus campos (cambia si cambia cualquiera).
pol_sum()  { printf '%s' "(SELECT SHA2(CONCAT_WS('|', ID_POLITICA, IFNULL(VIGENTE, 'N'), ESTADO, NOMBRE,
    INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, DIAS_GRACIA, REQUIERE_APROBACION, MONTO_APROBACION,
    BLOQUEAR_SI_VENCIDO, MORA_PCT, INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES, TOPE_FAVORABLE,
    TOPE_ESTANDAR, TOPE_ELEVADO, IFNULL(ID_EMPLEADO_CREA, 'N'), IFNULL(ID_EMPLEADO_PUBLICA, 'N'),
    IFNULL(FECHA_PUBLICACION, 'N')), 256) FROM POLITICAS_CREDITO WHERE $1)"; }
# Valores editables de la politica ($1), sin el aumento por plazo (S4 lo verifica aparte) ni ESTADO/VIGENTE.
pol_vals() { printf '%s' "(SELECT SHA2(CONCAT_WS('|', NOMBRE, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE,
    DIAS_GRACIA, REQUIERE_APROBACION, MONTO_APROBACION, BLOQUEAR_SI_VENCIDO, MORA_PCT,
    INCREMENTO_TASA_MESES, TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO), 256) FROM POLITICAS_CREDITO WHERE $1)"; }
# Tabla de tasas de la politica $1 (id de politica, expresion SQL): suma ordenada de sus filas.
tasas_sum() { printf '%s' "(SELECT SHA2(IFNULL(GROUP_CONCAT(CONCAT_WS(',', PLAZO_MIN_MESES, IFNULL(PLAZO_MAX_MESES, 'N'),
    INICIAL_MIN_PCT, IFNULL(INICIAL_MAX_PCT, 'N'), TASA_ANUAL) ORDER BY PLAZO_MIN_MESES, INICIAL_MIN_PCT, ID_TASA
    SEPARATOR ';'), ''), 256) FROM TASAS_CREDITO WHERE ID_POLITICA = $1)"; }

# ---------- Fixture (se revierte al final) ----------
s "CALL SP_INSERTAR_EMPLEADO('ZZ RC VENDEDOR', '00199900001', 'VENDEDOR', 15000.00, '8097770011', 'zzrc-ven@test.local', NULL)"
s "SET @emp_v = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00199900001')"
s "CALL SP_INSERTAR_EMPLEADO('ZZ RC GERENTE', '00199900002', 'GERENTE', 40000.00, '8097770012', 'zzrc-ger@test.local', NULL)"
s "SET @emp_g = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00199900002')"
s "CALL SP_INSERTAR_EMPLEADO('ZZ RC ADMIN', '00199900003', 'ADMIN', 40000.00, '8097770013', 'zzrc-adm@test.local', NULL)"
s "SET @emp_a = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00199900003')"
s "SET @pepper = (SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN')"
s "INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL, CLAVE_SERVIDOR)
VALUES ('zzrc_ven', 'x', @emp_v, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'VENDEDOR'), SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zzrc'), 256)),
       ('zzrc_ger', 'x', @emp_g, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'GERENTE'), SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zzrc'), 256)),
       ('zzrc_adm', 'x', @emp_a, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'ADMIN'), SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zzrc'), 256))"
s "CALL SP_INSERTAR_CLIENTES('ZZ RC CLIENTE', '8097770001', 'zzrc-cli@test.local', NULL, '00277700001')"
s "SET @cli = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700001')"
s "INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA)
VALUES (@cli, 500000.00, CURDATE() - INTERVAL 24 MONTH, @emp_g)"
# Referencias de la politica vigente de la base (no se modifica hasta publicar la prueba).
s "SET @vigente0 = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1)"
s "SET @snap_active0 = ($(pol_sum 'VIGENTE = 1'))"
s "SET @snap_active_vals0 = ($(pol_vals 'VIGENTE = 1'))"
s "SET @snap_active_rates0 = ($(tasas_sum '@vigente0'))"

# ---------- Sesion del GERENTE (CREDITO_POLITICAS) ----------
s "CALL SP_LOGIN_AUTENTICAR('zzrc_ger', 'dk-zzrc')"
s "SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zzrc_ger')"
s "SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)"
s "SET @ID_USUARIO_ACTUAL = @id_u"
s "SET @ID_EMPLEADO_ACTUAL = @emp_g"

# ---------- S2: crear el borrador ----------
try CR1 "CALL 45_SP_CREAR_BORRADOR_POLITICA()"
s "SET @draft = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR')"
rd DRAFT_ID "SELECT @draft"
rd CR1_UNO "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR'"
rd CR1_COPIA "SELECT IF($(pol_vals 'ID_POLITICA = @draft') = @snap_active_vals0, 'SAME', 'DIFERENTE')"
rd CR1_ESTADO "SELECT CONCAT(ESTADO, '|', IFNULL(VIGENTE, 'NULL')) FROM POLITICAS_CREDITO WHERE ID_POLITICA = @draft"
rd CR1_INCREMENTO_CERO "SELECT IF(INCREMENTO_TASA_PUNTOS = 0, 'CERO', CAST(INCREMENTO_TASA_PUNTOS AS CHAR)) FROM POLITICAS_CREDITO WHERE ID_POLITICA = @draft"
rd CR1_TASAS_COPIA "SELECT IF($(tasas_sum '@draft') = @snap_active_rates0, 'SAME', 'DIFERENTE')"
rd CR1_VIGENTE_SIN_CAMBIO "SELECT IF($(pol_sum 'VIGENTE = 1') = @snap_active0, 'SAME', 'DIFERENTE')"
mk CR2
try CR2 "CALL 45_SP_CREAR_BORRADOR_POLITICA()"
rd CR2_UNO "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR'"

# ---------- S2: editar valores (mensajes exactos; nada cambia si falla) ----------
s "SET @snap_draft0 = ($(pol_sum "ESTADO = 'BORRADOR'"))"
try ED_INICIAL_NEG "CALL 45_SP_EDITAR_BORRADOR_POLITICA(-1, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 30.00)"
try ED_TOPE_SOBRE_LIMITE "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 50000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 30.00)"
try ED_GRACIA_NEG "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, -1, 5.00, 0, 3, 30.00)"
try ED_PLAZO_CERO "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 0, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 30.00)"
try ED_MESES_CERO "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 0, 30.00)"
rd ED_RECHAZOS_SIN_CAMBIO "SELECT IF($(pol_sum "ESTADO = 'BORRADOR'") = @snap_draft0, 'SAME', 'DIFERENTE')"
try ED_OK "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 2.5, 3, 30.00)"
rd ED_VALORES "SELECT CONCAT_WS('|', INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, DIAS_GRACIA, MORA_PCT, INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES) FROM POLITICAS_CREDITO WHERE ID_POLITICA = @draft"
rd ED_VIGENTE_SIN_CAMBIO "SELECT IF($(pol_sum 'VIGENTE = 1') = @snap_active0, 'SAME', 'DIFERENTE')"

# ---------- S2: tasas del borrador (se parte de cero: la copia ya se verifico arriba) ----------
s "DELETE FROM TASAS_CREDITO WHERE ID_POLITICA = @draft"
try AG_A "CALL 45_SP_AGREGAR_TASA_BORRADOR(1, 7, 20.00, 50.00, 18.000000)"
try AG_SOLAPE "CALL 45_SP_AGREGAR_TASA_BORRADOR(1, 7, 30.00, 40.00, 15.000000)"
try AG_PLAZO_CERO "CALL 45_SP_AGREGAR_TASA_BORRADOR(0, 7, 50.00, NULL, 12.000000)"
try AG_TASA_NEG "CALL 45_SP_AGREGAR_TASA_BORRADOR(7, 13, 20.00, NULL, -0.500000)"
rd AG_RECHAZOS_CUENTA "SELECT COUNT(*) FROM TASAS_CREDITO WHERE ID_POLITICA = @draft"
try AG_B "CALL 45_SP_AGREGAR_TASA_BORRADOR(1, 7, 50.00, NULL, 12.000000)"
try AG_C "CALL 45_SP_AGREGAR_TASA_BORRADOR(7, 13, 20.00, NULL, 20.000000)"
s "SET @tB = (SELECT ID_TASA FROM TASAS_CREDITO WHERE ID_POLITICA = @draft AND PLAZO_MIN_MESES = 1 AND INICIAL_MIN_PCT = 50.00)"
s "SET @tC = (SELECT ID_TASA FROM TASAS_CREDITO WHERE ID_POLITICA = @draft AND PLAZO_MIN_MESES = 7)"
try CH_C_OK "CALL 45_SP_CAMBIAR_TASA_BORRADOR(@tC, 7, 13, 20.00, NULL, 21.000000)"
rd CH_C_VALOR "SELECT TASA_ANUAL FROM TASAS_CREDITO WHERE ID_TASA = @tC"
s "SET @snap_rates_rej = ($(tasas_sum '@draft'))"
try CH_C_SOLAPE "CALL 45_SP_CAMBIAR_TASA_BORRADOR(@tC, 1, 7, 40.00, 60.00, 21.000000)"
s "SET @tActiva = (SELECT ID_TASA FROM TASAS_CREDITO WHERE ID_POLITICA = @vigente0 ORDER BY ID_TASA LIMIT 1)"
try CH_AJENA "CALL 45_SP_CAMBIAR_TASA_BORRADOR(@tActiva, 1, 7, 20.00, NULL, 99.000000)"
try BR_AJENA "CALL 45_SP_BORRAR_TASA_BORRADOR(@tActiva)"
rd RECHAZOS_TASAS_SIN_CAMBIO "SELECT IF($(tasas_sum '@draft') = @snap_rates_rej, 'SAME', 'DIFERENTE')"
rd ACTIVA_TASAS_SIN_CAMBIO "SELECT IF($(tasas_sum '@vigente0') = @snap_active_rates0, 'SAME', 'DIFERENTE')"

# ---------- S2: validar (lista exacta de huecos) y publicar rechazado ----------
try BR_B "CALL 45_SP_BORRAR_TASA_BORRADOR(@tB)"
mk VAL_INV
s "CALL 45_SP_VALIDAR_BORRADOR_POLITICA()"
s "SELECT 'M|VAL_INV_FIN'//"
s "SET @snap_draft_pre_pub = ($(pol_sum "ESTADO = 'BORRADOR'"))"
s "SET @snap_rates_pre_pub = ($(tasas_sum '@draft'))"
try PUB_HUECO "CALL 45_SP_PUBLICAR_BORRADOR_POLITICA()"
rd PUB_HUECO_SIN_CAMBIO "SELECT CONCAT(IF($(pol_sum "ESTADO = 'BORRADOR'") = @snap_draft_pre_pub, 'SAME', 'DIFERENTE'), '|', IF($(tasas_sum '@draft') = @snap_rates_pre_pub, 'SAME', 'DIFERENTE'), '|', IF($(pol_sum 'VIGENTE = 1') = @snap_active0, 'SAME', 'DIFERENTE'))"
try AG_B2 "CALL 45_SP_AGREGAR_TASA_BORRADOR(1, 7, 50.00, NULL, 12.000000)"
mk VAL_OK
s "CALL 45_SP_VALIDAR_BORRADOR_POLITICA()"
s "SELECT 'M|VAL_OK_FIN'//"

# ---------- S2: publicar ----------
try PUB_OK "CALL 45_SP_PUBLICAR_BORRADOR_POLITICA()"
rd PUB_VIGENTE_ES_BORRADOR "SELECT IF((SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1) = @draft, 'SI', 'NO')"
rd PUB_ANTERIOR_HISTORICA "SELECT CONCAT(ESTADO, '|', IFNULL(VIGENTE, 'NULL')) FROM POLITICAS_CREDITO WHERE ID_POLITICA = @vigente0"
rd PUB_ANTERIOR_SIN_CAMBIO "SELECT IF($(pol_vals 'ID_POLITICA = @vigente0') = @snap_active_vals0, 'SAME', 'DIFERENTE')"
rd PUB_QUIEN_CUANDO "SELECT CONCAT(IF(ID_EMPLEADO_PUBLICA = @emp_g, 'GERENTE', 'OTRO'), '|', IF(FECHA_PUBLICACION IS NULL, 'SIN_FECHA', 'CON_FECHA')) FROM POLITICAS_CREDITO WHERE ID_POLITICA = @draft"
rd PUB_SIN_BORRADOR "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR'"
rd PUB_TASAS_VIGENTE "SELECT COUNT(*) FROM TASAS_CREDITO WHERE ID_POLITICA = @draft"
rd PUB_TASAS_HISTORIA_SIN_CAMBIO "SELECT IF($(tasas_sum '@vigente0') = @snap_active_rates0, 'SAME', 'DIFERENTE')"

# ---------- S4: el borrador siguiente copia el aumento ya publicado ----------
try CR3 "CALL 45_SP_CREAR_BORRADOR_POLITICA()"
s "SET @draft2 = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR')"
rd CR3_INCREMENTO_PUBLICADO "SELECT CAST(INCREMENTO_TASA_PUNTOS AS CHAR) FROM POLITICAS_CREDITO WHERE ID_POLITICA = @draft2"

# ---------- Ventas: el monto maximo ignora el borrador ----------
rd VENTAS_NO_MENCIONAN_BORRADOR "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_NAME IN ('45_SP_CONDICIONES_CREDITO', '45_SP_COTIZAR_FINANCIAMIENTO', '45_SP_CREAR_FINANCIAMIENTO', '45_SP_AUTORIZAR_CREDITO', '45_SP_MONTO_MAXIMO_FIAR', '45_SP_EVALUAR_TASA_CANDIDATA', '45_SP_TOPE_CREDITO_CLIENTE') AND ROUTINE_DEFINITION LIKE '%BORRADOR%'"
mk MM_ANTES
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@cli)"
s "SELECT 'M|MM_ANTES_FIN'//"
# Borrador nuevo con tasa 99 en la banda que usa el monto maximo (plazo 12, inicial 20).
s "SET @tC2 = (SELECT ID_TASA FROM TASAS_CREDITO WHERE ID_POLITICA = @draft2 AND PLAZO_MIN_MESES = 7)"
try CH_BORRADOR_TASA "CALL 45_SP_CAMBIAR_TASA_BORRADOR(@tC2, 7, 13, 20.00, NULL, 99.000000)"
mk MM_CON_BORRADOR
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@cli)"
s "SELECT 'M|MM_CON_BORRADOR_FIN'//"

# ---------- S2: descartar ----------
try DESC_OK "CALL 45_SP_DESCARTAR_BORRADOR_POLITICA()"
rd DESC_BORRADOR_BORRADO "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR'"
rd DESC_TASAS_BORRADAS "SELECT COUNT(*) FROM TASAS_CREDITO WHERE ID_POLITICA = @draft2"
rd DESC_VIGENTE_INTACTA "SELECT IF((SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1) = @draft, 'SI', 'NO')"
try DESC_OTRA_VEZ "CALL 45_SP_DESCARTAR_BORRADOR_POLITICA()"
mk LB_SIN
try LB_SIN_E "CALL 45_SP_LEER_BORRADOR_POLITICA()"
s "SELECT 'M|LB_SIN_FIN'//"

# ---------- Bordes (S2): plazo = PLAZO_MAXIMO y inicial de 100 % ----------
# Politica del borrador: PLAZO_MAXIMO 12, INICIAL_MINIMA 20. Los rangos de la base son [min, max).
try BD_CR "CALL 45_SP_CREAR_BORRADOR_POLITICA()"
s "SET @draftB = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR')"
s "DELETE FROM TASAS_CREDITO WHERE ID_POLITICA = @draftB"
try BD_ED "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 30.00)"
# Plazo 1 a 11 (hasta 12 exclusivo): el mes 12 = PLAZO_MAXIMO queda sin cubrir.
try BD_P1 "CALL 45_SP_AGREGAR_TASA_BORRADOR(1, 12, 20.00, NULL, 10.000000)"
s "SET @tBD = (SELECT ID_TASA FROM TASAS_CREDITO WHERE ID_POLITICA = @draftB)"
mk BD_PLAZO_SIN
s "CALL 45_SP_VALIDAR_BORRADOR_POLITICA()"
s "SELECT 'M|BD_PLAZO_SIN_FIN'//"
# Plazo 1 a 12 (hasta 13 exclusivo): el mes 12 queda cubierto.
try BD_P1_OK "CALL 45_SP_CAMBIAR_TASA_BORRADOR(@tBD, 1, 13, 20.00, NULL, 10.000000)"
mk BD_PLAZO_CON
s "CALL 45_SP_VALIDAR_BORRADOR_POLITICA()"
s "SELECT 'M|BD_PLAZO_CON_FIN'//"
# Inicial hasta 100 (exclusivo 100.00): el 100 % queda sin cubrir.
try BD_I_100 "CALL 45_SP_CAMBIAR_TASA_BORRADOR(@tBD, 1, 13, 20.00, 100.00, 10.000000)"
mk BD_INI_SIN
s "CALL 45_SP_VALIDAR_BORRADOR_POLITICA()"
s "SELECT 'M|BD_INI_SIN_FIN'//"
# Sin tope (NULL): la fila cubre el 100 %.
try BD_I_NULL "CALL 45_SP_CAMBIAR_TASA_BORRADOR(@tBD, 1, 13, 20.00, NULL, 10.000000)"
mk BD_INI_CON
s "CALL 45_SP_VALIDAR_BORRADOR_POLITICA()"
s "SELECT 'M|BD_INI_CON_FIN'//"
try BD_DESC "CALL 45_SP_DESCARTAR_BORRADOR_POLITICA()"

# ---------- S5: lecturas y guardas ----------
mk LV
try LV_E "CALL 45_SP_LEER_POLITICA_VIGENTE()"
s "SELECT 'M|LV_FIN'//"
try CR4 "CALL 45_SP_CREAR_BORRADOR_POLITICA()"
s "SET @draft3 = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR')"
rd DRAFT3_ID "SELECT @draft3"
s "SET @snap_draft3 = ($(pol_sum "ESTADO = 'BORRADOR'"))"
s "SET @snap_rates3 = ($(tasas_sum '@draft3'))"
mk LB_CON
try LB_CON_E "CALL 45_SP_LEER_BORRADOR_POLITICA()"
s "SELECT 'M|LB_CON_FIN'//"

# VENDEDOR: sin CREDITO_POLITICAS, nada se lee ni se cambia. Cada procedimiento publico se llama
# aparte y despues se compara borrador, tasas y vigente con la foto de antes del VENDEDOR.
s "SET @snap_vig_vend = ($(pol_sum 'VIGENTE = 1'))"
s "CALL SP_LOGIN_AUTENTICAR('zzrc_ven', 'dk-zzrc')"
s "SET @id_v = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zzrc_ven')"
s "SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_v AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)"
s "SET @ID_USUARIO_ACTUAL = @id_v"
s "SET @ID_EMPLEADO_ACTUAL = @emp_v"
VEND_SNAP="SELECT CONCAT(IF($(pol_sum "ESTADO = 'BORRADOR'") = @snap_draft3, 'SAME', 'DIFERENTE'), '|', IF($(tasas_sum '@draft3') = @snap_rates3, 'SAME', 'DIFERENTE'), '|', IF($(pol_sum 'VIGENTE = 1') = @snap_vig_vend, 'SAME', 'DIFERENTE'))"
vend() { try "$1" "$2"; rd "$1_SIN_CAMBIO" "$VEND_SNAP"; }
vend V_CREAR "CALL 45_SP_CREAR_BORRADOR_POLITICA()"
vend V_EDITAR "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 30.00)"
vend V_AGREGAR "CALL 45_SP_AGREGAR_TASA_BORRADOR(1, 7, 20.00, NULL, 10.000000)"
vend V_CAMBIAR "CALL 45_SP_CAMBIAR_TASA_BORRADOR(@draft3, 7, 13, 20.00, NULL, 5.000000)"
vend V_BORRAR "CALL 45_SP_BORRAR_TASA_BORRADOR(@draft3)"
vend V_VALIDAR "CALL 45_SP_VALIDAR_BORRADOR_POLITICA()"
vend V_PUBLICAR "CALL 45_SP_PUBLICAR_BORRADOR_POLITICA()"
vend V_DESCARTAR "CALL 45_SP_DESCARTAR_BORRADOR_POLITICA()"
vend V_LEER_VIGENTE "CALL 45_SP_LEER_POLITICA_VIGENTE()"
vend V_LEER_BORRADOR "CALL 45_SP_LEER_BORRADOR_POLITICA()"

# ADMIN: tambien tiene CREDITO_POLITICAS.
s "CALL SP_LOGIN_AUTENTICAR('zzrc_adm', 'dk-zzrc')"
s "SET @id_a = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zzrc_adm')"
s "SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_a AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)"
s "SET @ID_USUARIO_ACTUAL = @id_a"
s "SET @ID_EMPLEADO_ACTUAL = @emp_a"
mk LV_ADMIN
try LV_ADMIN_E "CALL 45_SP_LEER_POLITICA_VIGENTE()"
s "SELECT 'M|LV_ADMIN_FIN'//"

# ---------- Cierre ----------
rd FIN "SELECT 1"
SQL+="ROLLBACK//
DELIMITER ;
"

OUT=$(printf '%s' "$SQL" | M)
rc=$?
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
# huecos <etiqueta>: filas de 5 columnas (TIPO, plazo desde/hasta, inicial desde/hasta) tras el marcador.
huecos() {
    printf '%s\n' "$OUT" | awk -F'\t' -v L="M|$1" '
        $0 == L { p = 1; next }
        /^M\|/ { p = 0 }
        p && NF == 5 { printf "%s%s|%s|%s|%s|%s", (n++ ? ";" : ""), $1, $2, $3, $4, $5 }
        END { if (n == 0) printf "NONE" }'
    echo
}
esperar() { # <descripcion> <obtenido> <esperado>
    if [ "$2" = "$3" ]; then ok "$1"; else falla "$1 (obtenido: ${2:-<vacio>}; esperado: $3)"; fi
}

# S2: crear
esperar "S2 crear borrador: sin error" "$(err CR1)" "NULL"
esperar "S2 crear borrador: hay exactamente uno" "$(val CR1_UNO)" "1"
esperar "S2 crear borrador: copia los valores de la politica vigente" "$(val CR1_COPIA)" "SAME"
esperar "S2 crear borrador: queda BORRADOR sin VIGENTE" "$(val CR1_ESTADO)" "BORRADOR|NULL"
esperar "S2 crear borrador: copia todas las tasas de la vigente" "$(val CR1_TASAS_COPIA)" "SAME"
esperar "S2 la vigente no cambia al crear el borrador" "$(val CR1_VIGENTE_SIN_CAMBIO)" "SAME"
esperar "S2 crear otra vez devuelve el mismo borrador (CREADO 0)" "$(fila CR2 1,3)" "OK|0"
esperar "S2 crear otra vez no crea un segundo borrador" "$(val CR2_UNO)" "1"
esperar "S2 crear otra vez: sin error" "$(err CR2)" "NULL"

# S4: aumento por plazo en 0 mientras no haya publicacion desde la app
esperar "S4 primer borrador (sin publicacion desde la app) arranca con INCREMENTO 0" "$(val CR1_INCREMENTO_CERO)" "CERO"

# S2: editar valores
esperar "S2 editar: inicial minima negativa, mensaje exacto" "$(err ED_INICIAL_NEG)" \
    "ERROR: LA INICIAL MINIMA DEBE ESTAR ENTRE 0 Y 100."
esperar "S2 editar: plazo maximo 0, mensaje exacto" "$(err ED_PLAZO_CERO)" \
    "ERROR: EL PLAZO MAXIMO DEBE ESTAR ENTRE 1 Y 600 MESES."
esperar "S2 editar: tope favorable sobre el limite general, mensaje exacto" "$(err ED_TOPE_SOBRE_LIMITE)" \
    "ERROR: EL TOPE FAVORABLE DEBE SER MAYOR QUE CERO Y NO SUPERAR EL LIMITE GENERAL."
esperar "S2 editar: gracia negativa, mensaje exacto" "$(err ED_GRACIA_NEG)" \
    "ERROR: LOS DIAS DE GRACIA NO PUEDEN SER NEGATIVOS."
esperar "S2 editar: meses del aumento 0, mensaje exacto" "$(err ED_MESES_CERO)" \
    "ERROR: LOS MESES DEL AUMENTO POR PLAZO DEBEN SER 1 O MAS."
esperar "S2 los rechazos de editar no cambian el borrador" "$(val ED_RECHAZOS_SIN_CAMBIO)" "SAME"
esperar "S2 editar valido: sin error" "$(err ED_OK)" "NULL"
esperar "S2 editar valido: valores guardados en el borrador" "$(val ED_VALORES)" "20.00|12|100000.00|5|5.00|2.500000|3"
esperar "S2 editar no toca la politica vigente" "$(val ED_VIGENTE_SIN_CAMBIO)" "SAME"

# S2: tasas
esperar "S2 agregar tasa A: sin error" "$(err AG_A)" "NULL"
esperar "S2 agregar tasa solapada: mensaje de la base" "$(err AG_SOLAPE)" \
    "ERROR: EL RANGO DE PLAZO E INICIAL SE SOLAPA CON OTRA FILA DE LA MISMA TABLA DE TASAS."
esperar "S2 agregar tasa con plazo desde 0: mensaje exacto" "$(err AG_PLAZO_CERO)" \
    "ERROR: EL PLAZO DESDE DEBE SER DE 1 MES O MAS."
esperar "S2 agregar tasa negativa: mensaje exacto" "$(err AG_TASA_NEG)" \
    "ERROR: LA TASA ANUAL DEBE ESTAR ENTRE 0 Y 1000."
esperar "S2 los rechazos de agregar no dejan filas (queda solo A)" "$(val AG_RECHAZOS_CUENTA)" "1"
esperar "S2 agregar tasa B: sin error" "$(err AG_B)" "NULL"
esperar "S2 agregar tasa C: sin error" "$(err AG_C)" "NULL"
esperar "S2 cambiar tasa del borrador: sin error" "$(err CH_C_OK)" "NULL"
esperar "S2 cambiar tasa del borrador: valor nuevo guardado" "$(val CH_C_VALOR)" "21.000000"
esperar "S2 cambiar tasa a un rango solapado: mensaje de la base" "$(err CH_C_SOLAPE)" \
    "ERROR: EL RANGO DE PLAZO E INICIAL SE SOLAPA CON OTRA FILA DE LA MISMA TABLA DE TASAS."
esperar "S2 cambiar una tasa de la vigente: mensaje exacto" "$(err CH_AJENA)" \
    "ERROR: LA TASA NO ESTA EN EL BORRADOR DE POLITICA."
esperar "S2 borrar una tasa de la vigente: mensaje exacto" "$(err BR_AJENA)" \
    "ERROR: LA TASA NO ESTA EN EL BORRADOR DE POLITICA."
esperar "S2 los rechazos de tasas no cambian el borrador" "$(val RECHAZOS_TASAS_SIN_CAMBIO)" "SAME"
esperar "S2 los rechazos de tasas no tocan la vigente" "$(val ACTIVA_TASAS_SIN_CAMBIO)" "SAME"
esperar "S2 borrar tasa B: sin error" "$(err BR_B)" "NULL"

# S2: validar (lista exacta de huecos)
esperar "S2 validar con un hueco: INVALIDO, 1 hueco, 0 solapes" "$(fila VAL_INV 2,3,4)" "INVALIDO|1|0"
esperar "S2 validar: lista exacta del hueco (plazo 1-6, inicial 50.00-100.00)" \
    "$(huecos VAL_INV)" "HUECO|1|6|50.00|100.00"
esperar "S2 publicar con hueco: mensaje exacto con la cuenta" "$(err PUB_HUECO)" \
    "ERROR: NO SE PUBLICA: LA TABLA DE TASAS TIENE 1 HUECO(S) Y 0 SOLAPE(S). VEA LA VALIDACION."
esperar "S2 publicar rechazado no cambia borrador, tasas ni vigente" "$(val PUB_HUECO_SIN_CAMBIO)" \
    "SAME|SAME|SAME"
esperar "S2 agregar la tasa que faltaba: sin error" "$(err AG_B2)" "NULL"
esperar "S2 validar completo: VALIDO sin huecos ni solapes" "$(fila VAL_OK 2,3,4)" "VALIDO|0|0"
esperar "S2 validar completo: ninguna fila de lista" "$(huecos VAL_OK)" "NONE"

# S2: publicar
esperar "S2 publicar completo: sin error" "$(err PUB_OK)" "NULL"
esperar "S2 publicar: la vigente es el borrador que se publico" "$(val PUB_VIGENTE_ES_BORRADOR)" "SI"
esperar "S2 publicar: la anterior queda HISTORICA sin VIGENTE" "$(val PUB_ANTERIOR_HISTORICA)" "HISTORICA|NULL"
esperar "S2 publicar: la anterior conserva sus valores" "$(val PUB_ANTERIOR_SIN_CAMBIO)" "SAME"
esperar "S2 publicar: registra quien (GERENTE de la sesion) y cuando" "$(val PUB_QUIEN_CUANDO)" "GERENTE|CON_FECHA"
esperar "S2 publicar: no queda ningun borrador" "$(val PUB_SIN_BORRADOR)" "0"
esperar "S2 publicar: la nueva vigente tiene sus 3 tasas" "$(val PUB_TASAS_VIGENTE)" "3"
esperar "S2 publicar: las tasas de la anterior no cambian" "$(val PUB_TASAS_HISTORIA_SIN_CAMBIO)" "SAME"

# S4: el siguiente borrador copia el aumento publicado
esperar "S4 borrador despues de publicar copia el aumento publicado (2.500000)" \
    "$(val CR3_INCREMENTO_PUBLICADO)" "2.500000"

# Ventas: ignoran el borrador
esperar "ventas: ningun procedimiento de venta menciona el borrador" "$(val VENTAS_NO_MENCIONAN_BORRADOR)" "0"
esperar "ventas: monto maximo con la vigente usa la tasa publicada (base 21 + aumento 7.5 = 28.500000)" "$(fila MM_ANTES 6)" "28.500000"
esperar "ventas: monto maximo con un borrador de tasa 99 sigue en 28.500000" "$(fila MM_CON_BORRADOR 6)" "28.500000"

# S2: descartar
esperar "S2 descartar: sin error" "$(err DESC_OK)" "NULL"
esperar "S2 descartar: no queda borrador" "$(val DESC_BORRADOR_BORRADO)" "0"
esperar "S2 descartar: se borran sus tasas" "$(val DESC_TASAS_BORRADAS)" "0"
esperar "S2 descartar: la vigente sigue siendo la publicada" "$(val DESC_VIGENTE_INTACTA)" "SI"
esperar "S2 descartar sin borrador: mensaje exacto" "$(err DESC_OTRA_VEZ)" \
    "ERROR: NO HAY BORRADOR DE POLITICA DE CREDITO PARA DESCARTAR."
esperar "S5 leer borrador sin borrador: sin filas" "$(fila LB_SIN 1)" ""
esperar "S5 leer borrador sin borrador: sin error" "$(err LB_SIN_E)" "NULL"

# S2 bordes: plazo = PLAZO_MAXIMO (12) y inicial de 100 %
esperar "S2 bordes: editar la politica del borrador de prueba (plazo 12, inicial 20): sin error" "$(err BD_ED)" "NULL"
esperar "S2 bordes: agregar plazo 1 a 11 (hasta 12 sin incluir): sin error" "$(err BD_P1)" "NULL"
esperar "S2 bordes: el plazo 12 (= PLAZO_MAXIMO) sin cubrir es HUECO" "$(fila BD_PLAZO_SIN 2,3,4)" "INVALIDO|1|0"
esperar "S2 bordes: la lista marca el HUECO exacto del plazo 12 (inicial 20 a 100)" \
    "$(huecos BD_PLAZO_SIN)" "HUECO|12|12|20.00|100.00"
esperar "S2 bordes: plazo 1 a 12 cubierto: sin error al cambiar" "$(err BD_P1_OK)" "NULL"
esperar "S2 bordes: plazo 12 cubierto (hasta 13 sin incluir): VALIDO" "$(fila BD_PLAZO_CON 2,3,4)" "VALIDO|0|0"
esperar "S2 bordes: sin huecos con el plazo 12 cubierto" "$(huecos BD_PLAZO_CON)" "NONE"
esperar "S2 bordes: sin error al poner inicial hasta 100" "$(err BD_I_100)" "NULL"
esperar "S2 bordes: inicial hasta 100 deja el 100 % sin cubrir (HUECO 100.00 a 100.00)" \
    "$(fila BD_INI_SIN 2,3,4)" "INVALIDO|1|0"
esperar "S2 bordes: la lista marca el HUECO del 100 %" "$(huecos BD_INI_SIN)" "HUECO|1|12|100.00|100.00"
esperar "S2 bordes: sin error al quitar el tope de inicial (NULL)" "$(err BD_I_NULL)" "NULL"
esperar "S2 bordes: fila sin tope (NULL) cubre el 100 %: VALIDO" "$(fila BD_INI_CON 2,3,4)" "VALIDO|0|0"
esperar "S2 bordes: sin huecos con el 100 % cubierto" "$(huecos BD_INI_CON)" "NONE"
esperar "S2 bordes: sin error al descartar el borrador de prueba" "$(err BD_DESC)" "NULL"

# S5: lecturas
esperar "S5 leer vigente: la politica publicada" "$(fila LV 1,2)" "$(val DRAFT_ID)|VIGENTE"
esperar "S5 leer vigente: sin error" "$(err LV_E)" "NULL"
esperar "S5 leer borrador: el borrador nuevo" "$(fila LB_CON 1,2)" "$(val DRAFT3_ID)|BORRADOR"
esperar "S5 leer borrador: sin error" "$(err LB_CON_E)" "NULL"

# S5: guardas
esperar "S5 VENDEDOR: crear borrador rechazado por la guarda" "$(err V_CREAR)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S5 VENDEDOR: editar rechazado por la guarda" "$(err V_EDITAR)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S5 VENDEDOR: agregar tasa rechazado por la guarda" "$(err V_AGREGAR)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S5 VENDEDOR: cambiar tasa rechazado por la guarda" "$(err V_CAMBIAR)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S5 VENDEDOR: borrar tasa rechazado por la guarda" "$(err V_BORRAR)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S5 VENDEDOR: validar rechazado por la guarda" "$(err V_VALIDAR)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S5 VENDEDOR: publicar rechazado por la guarda" "$(err V_PUBLICAR)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S5 VENDEDOR: descartar rechazado por la guarda" "$(err V_DESCARTAR)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S5 VENDEDOR: leer vigente rechazado por la guarda" "$(err V_LEER_VIGENTE)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S5 VENDEDOR: leer borrador rechazado por la guarda" "$(err V_LEER_BORRADOR)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
# Cada procedimiento publico: el VENDEDOR no cambia borrador, tasas ni vigente (una prueba por llamada).
for p in CREAR EDITAR AGREGAR CAMBIAR BORRAR VALIDAR PUBLICAR DESCARTAR LEER_VIGENTE LEER_BORRADOR; do
    esperar "S5 VENDEDOR $p: no cambia borrador, tasas ni vigente" "$(val V_${p}_SIN_CAMBIO)" "SAME|SAME|SAME"
done
esperar "S5 ADMIN: lee la politica vigente (pantalla de administracion)" \
    "$(fila LV_ADMIN 1,2)" "$(val DRAFT_ID)|VIGENTE"
esperar "S5 ADMIN: sin error" "$(err LV_ADMIN_E)" "NULL"

if ! printf '%s\n' "$OUT" | grep -qE '^R\|FIN\|1$'; then
    falla "la corrida SQL no llego al final (rc=$rc)"
fi
if [ "$fallos" -ne 0 ]; then
    echo "Resultado: $fallos fallo(s)"
    exit 1
fi
echo 'Resultado: todo OK'
