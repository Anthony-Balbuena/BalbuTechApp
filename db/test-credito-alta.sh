#!/usr/bin/env bash
# Test del alta de la venta fiada en la base (16/12/2026, credito C3-A).
#
# Cubre (odd credito-cuotas, S10, S11, S18, S19), por la interfaz publica:
#   45_SP_COTIZAR_FINANCIAMIENTO, 45_SP_AUTORIZAR_CREDITO,
#   45_SP_CREAR_FINANCIAMIENTO y VISTA_VENTAS_PENDIENTES_PAGO.
#   - El ejemplo aprobado: celular 30,000 con promo (10 %, 12 %) + cargador
#     2,000 normal (20 %, 18 %) -> inicial minima 3,400, tasa 12.375 %.
#   - Promocion mas especifica, promocion sin matriz propia, promociones
#     ambiguas; inicial minima, plazo maximo, cedula, cuotas vencidas, limite.
#   - Alta: cada rechazo con su mensaje exacto y sin contrato; contrato,
#     lineas, cuotas, condiciones JSON; la venta sigue EN_PROCESO y sale de la
#     lista de pendientes; una venta de contado sigue en la lista.
#   - T6a2: capacidad/tenencia/mora, bandas de tasa, aprobacion sin umbral fijo.
#   - T6a2b: excepcion gerencial con motivo obligatorio y autorizacion de un
#     solo uso ligada a cliente, carrito, inicial, plazo, frecuencia y tasa;
#     nunca supera el tope global ni una tasa fuera de banda.
#
# Todo corre en UNA transaccion que se revierte al final: no deja datos.
# Uso: bash db/run-all-tests.sh --only credito-alta   (solo BALBU_TECH_TEST)
set -u

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO correr este test contra $DB_NAME. Usa BALBU_TECH_TEST." >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.." || exit 1

# try "<sentencia>": la corre y deja el mensaje de error en @err (NULL si anduvo).
try() {
    printf 'SET @err = NULL//\nBEGIN NOT ATOMIC DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT; %s; END//\n' "$1"
}
# chk "<condicion SQL>" "<descripcion>"
chk() {
    printf "SELECT IF(IFNULL((%s), 0), 'OK: %s', CONCAT('FALLO: %s :: ', IFNULL(@err, '-')))//\n" "$1" "$2" "$2"
}
# err "<mensaje exacto>" "<descripcion>": el ultimo try fallo con ese mensaje.
err() { chk "@err = '$1'" "$2"; }
# cot <etiqueta> <lineas json> <cliente> <inicial> <plazo> [frecuencia]: deja la fila marcada.
cot() {
    printf "SELECT '##%s'//\nCALL 45_SP_COTIZAR_FINANCIAMIENTO(%s, %s, %s, %s, '%s')//\n" "$1" "$2" "$3" "$4" "$5" "${6:-MENSUAL}"
}
# tasa <label> <lineas> <cliente> <inicial> <plazo> <tasa>: valida banda sin escribir.
tasa() {
    local label="$1"; shift
    printf "SELECT '##%s'//\nSET @err = NULL//\nBEGIN NOT ATOMIC DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT; CALL 45_SP_EVALUAR_TASA_CANDIDATA(%s, %s, %s, %s, 'MENSUAL', %s); END//\nSELECT CONCAT('##ERROR|', IFNULL(@err, 'NULL'))//\n" "$label" "$1" "$2" "$3" "$4" "$5"
}
tasa_freq() {
    local label="$1"; shift
    printf "SELECT '##%s'//\nSET @err = NULL//\nBEGIN NOT ATOMIC DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT; CALL 45_SP_EVALUAR_TASA_CANDIDATA(%s, %s, %s, %s, '%s', %s); END//\nSELECT CONCAT('##ERROR|', IFNULL(@err, 'NULL'))//\n" "$label" "$1" "$2" "$3" "$4" "$5" "$6"
}
# aut <etiqueta> <usuario> <credencial> <cliente> <lineas> <inicial> <plazo> <frecuencia> <tasa> <motivo SQL>
aut() {
    printf "SELECT '##%s'//\nCALL 45_SP_AUTORIZAR_CREDITO('%s', '%s', %s, %s, %s, %s, '%s', %s, %s)//\n" "$@"
}
# toma <variable>: guarda en @<variable> la ultima autorizacion emitida al gerente del test.
toma() {
    printf "SET @%s = (SELECT TOKEN FROM AUTORIZACIONES_CREDITO WHERE ID_EMPLEADO = @emp_g AND FIND_IN_SET(TOKEN, @vistos) = 0 LIMIT 1)//\nSET @vistos = CONCAT_WS(',', @vistos, @%s)//\n" "$1" "$1"
}
# cuotas "<cap/int> <cap/int> ...": JSON de cuotas mensuales desde hoy.
cuotas() {
    local n=0 out="" par
    for par in "$@"; do
        n=$((n + 1))
        [ -n "$out" ] && out="$out, "
        out="${out}JSON_OBJECT('numero', $n, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL $n MONTH), 'capital', ${par%/*}, 'interes', ${par#*/})"
    done
    printf 'JSON_ARRAY(%s)' "$out"
}
cuotas_quincenal() {
    local n=0 out="" par mes fecha
    for par in "$@"; do
        n=$((n + 1))
        mes=$(((n + 1) / 2))
        if (( n % 2 )); then
            fecha="DATE_ADD(DATE_ADD(DATE_ADD(LAST_DAY(CURDATE()), INTERVAL 1 DAY), INTERVAL 14 DAY), INTERVAL $((mes - 1)) MONTH)"
        else
            fecha="LAST_DAY(DATE_ADD(CURDATE(), INTERVAL $mes MONTH))"
        fi
        [ -n "$out" ] && out="$out, "
        out="${out}JSON_OBJECT('numero', $n, 'vencimiento', $fecha, 'capital', ${par%/*}, 'interes', ${par#*/})"
    done
    printf 'JSON_ARRAY(%s)' "$out"
}
# Calendario quincenal sin opcion: @q_inicio es el primer 15 o fin de mes.
cuotas_quincenal_default() {
    local n=0 out="" par paso mes fecha
    for par in "$@"; do
        paso="($n + IF(DAY(@q_inicio) = 15, 0, 1))"
        mes="DATE_ADD(DATE_SUB(@q_inicio, INTERVAL (DAY(@q_inicio) - 1) DAY), INTERVAL FLOOR($paso / 2) MONTH)"
        fecha="IF(MOD($paso, 2) = 0, $mes + INTERVAL 14 DAY, LAST_DAY($mes))"
        n=$((n + 1))
        [ -n "$out" ] && out="$out, "
        out="${out}JSON_OBJECT('numero', $n, 'vencimiento', $fecha, 'capital', ${par%/*}, 'interes', ${par#*/})"
    done
    printf 'JSON_ARRAY(%s)' "$out"
}
# Calendarios de calculadora_credito (C1) para los contratos del test.
V1="4645.24/294.94 4693.15/247.03 4741.54/198.64 4790.44/149.74 4839.84/100.34 4889.79/50.43"
V2="6134.40/1200.00 6226.42/1107.98 6319.81/1014.59 6414.61/919.79 6510.83/823.57 6608.49/725.91 6707.62/626.78 6808.23/526.17 6910.36/424.04 7014.01/320.39 7119.22/215.18 7226.00/108.39"
V3="4388.81/270.00 4432.70/226.11 4477.03/181.78 4521.80/137.01 4567.01/91.80 4612.65/46.13"
V17="4597.02/414.10 4663.58/347.54 4731.10/280.02 4799.60/211.52 4869.10/142.02 4939.60/71.52"
V9375="4674.41/223.44 4710.93/186.92 4747.74/150.11 4784.83/113.02 4822.21/75.64 4859.88/37.97"
VQ="2316.50/147.47 2328.45/135.52 2340.45/123.52 2352.52/111.45 2364.65/99.32 2376.84/87.13 2389.10/74.87 2401.42/62.55 2413.80/50.17 2426.25/37.72 2438.76/25.21 2451.26/12.64"
LINEAS_EJEMPLO="JSON_ARRAY(JSON_OBJECT('producto', @CEL, 'monto', '30000.00'), JSON_OBJECT('producto', @CAR, 'monto', '2000.00'))"

SQL=$(cat <<'SQL'
DELIMITER //
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci//
START TRANSACTION//

-- ---------- Datos (se revierten al final) ----------
INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZCRA CELULARES')//
SET @cat_cel = LAST_INSERT_ID()//
INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZCRA ACCESORIOS')//
SET @cat_acc = LAST_INSERT_ID()//
INSERT INTO MARCAS (NOMBRE) VALUES ('ZZCRA MARCA')//
SET @mar = LAST_INSERT_ID()//
INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
VALUES ('ZZCRA PROVEEDOR', '8097770001', 'zzcra-prov@test.local', 'TEST')//
SET @prov = LAST_INSERT_ID()//
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZ CELULAR', 'test credito', 30000.00, 'ZZCRA-CEL', @mar, @cat_cel, @prov)//
SET @CEL = LAST_INSERT_ID()//
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZ CARGADOR', 'test credito', 2000.00, 'ZZCRA-CAR', @mar, @cat_acc, @prov)//
SET @CAR = LAST_INSERT_ID()//
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZ TELEVISOR', 'test credito', 100000.00, 'ZZCRA-TV', @mar, @cat_acc, @prov)//
SET @TV = LAST_INSERT_ID()//
UPDATE PRODUCTOS SET EXENTO_ITBIS = 1 WHERE ID_PRODUCTO IN (@CEL, @CAR, @TV)//
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION)
VALUES (@CEL, 50, 1, 'ZZ'), (@CAR, 50, 1, 'ZZ'), (@TV, 50, 1, 'ZZ')//

CALL SP_INSERTAR_EMPLEADO('ZZ CRA VENDEDOR', '00177700001', 'VENDEDOR', 15000.00, '8097770011', 'zzcra-vend@test.local', NULL)//
SET @emp_v = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00177700001')//
-- S42: el turno temporal vive en la misma transaccion que los fixtures.
BEGIN NOT ATOMIC
  IF NOT EXISTS (SELECT 1 FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO') THEN
    CALL SP_ABRIR_TURNO('ZZ CRA CAJA', @emp_v, 0.00);
  END IF;
END//
CALL SP_INSERTAR_EMPLEADO('ZZ CRA GERENTE', '00177700002', 'GERENTE', 40000.00, '8097770012', 'zzcra-ger@test.local', NULL)//
SET @emp_g = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00177700002')//
SET @pepper = (SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN')//
INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL)
VALUES ('zzcra_vend', 'x', @emp_v, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'VENDEDOR')),
       ('zzcra_ger', 'x', @emp_g, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'GERENTE'))//
UPDATE USUARIOS SET CLAVE_SERVIDOR = SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zzcra'), 256)
 WHERE USUARIO IN ('zzcra_vend', 'zzcra_ger')//

CALL SP_INSERTAR_CLIENTES('ZZ CRA CLIENTE', '8097770021', 'zzcra-cli@test.local', NULL, '00277700001')//
SET @cli = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700001')//
CALL SP_INSERTAR_CLIENTES('ZZ CRA CLIENTE DOS', '8097770022', 'zzcra-cli2@test.local', NULL, '00277700002')//
SET @cli2 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700002')//
CALL SP_INSERTAR_CLIENTES('ZZ CRA CLIENTE BAJO', '8097770024', 'zzcra-cli4@test.local', NULL, '00277700003')//
SET @cli_bajo = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700003')//
CALL SP_INSERTAR_CLIENTES('ZZ CRA CLIENTE CORTO', '8097770025', 'zzcra-cli5@test.local', NULL, '00277700004')//
SET @cli_corto = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700004')//
CALL SP_INSERTAR_CLIENTES('ZZ CRA CLIENTE LIMITE', '8097770026', 'zzcra-cli6@test.local', NULL, '00277700005')//
SET @cli_limite = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700005')//
CALL SP_INSERTAR_CLIENTES('ZZ CRA CLIENTE TASA BAJA', '8097770027', 'zzcra-cli7@test.local', NULL, '00277700006')//
SET @cli_tasa_baja = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700006')//
CALL SP_INSERTAR_CLIENTES('ZZ CRA CLIENTE QUINCENAL', '8097770028', 'zzcra-cli8@test.local', NULL, '00277700007')//
SET @cli_quincenal = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700007')//
INSERT INTO CLIENTES (NOMBRE, TELEFONO, EMAIL) VALUES ('ZZ CRA SIN CEDULA', '8097770023', 'zzcra-cli3@test.local')//
SET @cli_sc = LAST_INSERT_ID()//
INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA)
VALUES (@cli, 80000.00, CURDATE() - INTERVAL 24 MONTH, @emp_v),
       (@cli2, 500000.00, CURDATE() - INTERVAL 24 MONTH, @emp_v),
       (@cli_bajo, 15000.00, CURDATE() - INTERVAL 24 MONTH, @emp_v),
       (@cli_corto, 500000.00, CURDATE() - INTERVAL 5 MONTH, @emp_v),
       (@cli_limite, 16666.67, CURDATE() - INTERVAL 24 MONTH, @emp_v),
       (@cli_tasa_baja, 16333.34, CURDATE() - INTERVAL 24 MONTH, @emp_v),
       (@cli_quincenal, 16430.00, CURDATE() - INTERVAL 24 MONTH, @emp_v)//
-- T1 topes-credito: esta prueba mide capacidad, bandas y el tope general (100,000), no la
-- categoria. Desde T1 la categoria ESTANDAR topa en 60,000; el tope manual de 100,000 deja
-- el escenario como estaba. Los topes por categoria los prueba db/test-topes-credito.sh.
UPDATE PERFIL_CREDITO_CLIENTE SET TOPE_MANUAL = 100000.00, TOPE_MANUAL_MOTIVO = 'FIXTURE ALTA: TOPE GENERAL',
       TOPE_MANUAL_EMPLEADO = @emp_g, TOPE_MANUAL_FECHA = NOW()
 WHERE ID_CLIENTE IN (@cli, @cli2, @cli_bajo, @cli_corto, @cli_limite, @cli_tasa_baja, @cli_quincenal)//
INSERT INTO METODOS_PAGO (NOMBRE) VALUES ('ZZCRA EFECTIVO')//
SET @met = LAST_INSERT_ID()//

SET @pol = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1)//
DELETE FROM TASAS_CREDITO WHERE ID_POLITICA = @pol//
INSERT INTO TASAS_CREDITO (ID_POLITICA, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
VALUES (@pol, 1, 13, 0, NULL, 18)//
INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT, ID_CATEGORIA)
VALUES ('ZZCRA NAVIDAD', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY, 10, @cat_cel)//
SET @promo = LAST_INSERT_ID()//
INSERT INTO TASAS_CREDITO (ID_PROMOCION, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
VALUES (@promo, 1, 13, 0, NULL, 12)//
SQL
)

{
    printf '%s\n' "$SQL"
    chk "(SELECT MONTO_APROBACION FROM POLITICAS_CREDITO WHERE ID_POLITICA = @pol) = 70000.00" "S18 conserva el dato legado de 70,000 sin usarlo como regla"

    # S29: misma matriz y perfil, distintos plazos; cero restaura la banda anterior.
    for plazo in 3 6 12; do
        cot "S29Q$plazo" "$LINEAS_EJEMPLO" @cli 3400 "$plazo"
        tasa "S29R$plazo" "$LINEAS_EJEMPLO" @cli 3400 "$plazo" 13.375000
    done
    tasa S29BAJA "$LINEAS_EJEMPLO" @cli 3400 6 10.374999
    printf "SET @s29_puntos = (SELECT INCREMENTO_TASA_PUNTOS FROM POLITICAS_CREDITO WHERE ID_POLITICA = @pol)//\nUPDATE POLITICAS_CREDITO SET INCREMENTO_TASA_PUNTOS = 0 WHERE ID_POLITICA = @pol//\n"
    tasa S29CERO "$LINEAS_EJEMPLO" @cli 3400 6 12.375000
    # S29 tope: un incremento enorme no desborda DECIMAL(9,6); la banda queda en 999.999999.
    printf "UPDATE POLITICAS_CREDITO SET INCREMENTO_TASA_PUNTOS = 999 WHERE ID_POLITICA = @pol//\n"
    tasa S29TOPE "$LINEAS_EJEMPLO" @cli 3400 12 999.999999
    printf "UPDATE POLITICAS_CREDITO SET INCREMENTO_TASA_PUNTOS = 0 WHERE ID_POLITICA = @pol//\n"
    # S18 queda aislado de S29: el incremento sigue en 0 hasta el ROLLBACK final.

    # ---------- Cotizar ----------
    cot Q1 "$LINEAS_EJEMPLO" @cli 3400 6
    cot Q2 "$LINEAS_EJEMPLO" @cli 3399.99 6
    cot Q3 "$LINEAS_EJEMPLO" @cli 3400 13
    cot Q4 "$LINEAS_EJEMPLO" @cli_sc 3400 6
    cot Q5 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 20000 12
    cot Q6 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '130000.00'))" @cli2 26000 12
    cot Q7 "$LINEAS_EJEMPLO" @cli 32000 6
    printf "INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT, ID_PRODUCTO) VALUES ('ZZCRA SOLO CEL', CURDATE(), CURDATE(), 5, @CEL)//\nSET @promo_cel = LAST_INSERT_ID()//\n"
    cot Q8 "$LINEAS_EJEMPLO" @cli 1900 6
    printf "UPDATE PROMOCIONES_CREDITO SET ESTADO = 'INACTIVA' WHERE ID_PROMOCION = @promo_cel//\n"
    printf "INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT, ID_CATEGORIA) VALUES ('ZZCRA OTRA CEL', CURDATE(), CURDATE(), 15, @cat_cel)//\nSET @promo_dup = LAST_INSERT_ID()//\n"
    cot Q9 "$LINEAS_EJEMPLO" @cli 3400 6
    printf "UPDATE PROMOCIONES_CREDITO SET ESTADO = 'INACTIVA' WHERE ID_PROMOCION = @promo_dup//\n"
    try "CALL 45_SP_COTIZAR_FINANCIAMIENTO('[{\"producto\": 0, \"monto\": \"10\"}]', @cli, 0, 6, 'MENSUAL')"
    err "ERROR: CADA LINEA NECESITA UN PRODUCTO EXISTENTE Y UN MONTO MAYOR QUE CERO." "cotizar rechaza un producto inexistente"
    try "CALL 45_SP_COTIZAR_FINANCIAMIENTO('no es json', @cli, 0, 6, 'MENSUAL')"
    err "ERROR: LAS LINEAS DEBEN SER UN JSON VALIDO." "cotizar rechaza un JSON invalido"

    # ---------- Venta de contado (regresion de la vista) ----------
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli, 0.00, 'ZZCRA-CONTADO', NOW())//\nSET @vc = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@vc, @CAR, 1, @emp_v, 0.00)//\n"
    chk "(SELECT COUNT(*) FROM VISTA_VENTAS_PENDIENTES_PAGO WHERE ID_VENTA = @vc) = 1" "S10 una venta de contado sin cobrar sigue en pendientes"

    # ---------- Alta: venta del ejemplo ----------
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli, 0.00, 'ZZCRA-V1', NOW())//\nSET @v1 = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v1, @CEL, 1, @emp_v, 0.00)//\nCALL SP_AGREGAR_DETALLE_VENTA(@v1, @CAR, 1, @emp_v, 0.00)//\n"
    printf "SET @ok6 = %s//\n" "$(cuotas $V1)"
    CREAR='CALL 45_SP_CREAR_FINANCIAMIENTO(@v1, 3400, 6, %s, %s, %s, NULL, @emp_v, 0)'
    CREAR_DIA='CALL 45_SP_CREAR_FINANCIAMIENTO(@v1, 3400, 6, %s, %s, %s, NULL, @emp_v, %s)'
    SIN="(SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1) = 0"
    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@ok6")"
    err "ERROR: EL PAGO INICIAL REGISTRADO NO COINCIDE CON LA INICIAL." "S11 sin la inicial registrada no hay contrato"
    chk "$SIN" "S11 el rechazo no deja contrato"
    printf "CALL 24_SP_REGISTRAR_PAGO(@v1, @met, 3400.00, @emp_v, 3400.00, UUID())//\n"
    try "$(printf "$CREAR" "'MENSUAL'" "25.000000" "@ok6")"
    err "ERROR: LA TASA PROPUESTA ESTA FUERA DE LA BANDA PERMITIDA." "S18 se rechaza tasa fuera de banda aunque difiera de la recomendada"
    try "$(printf "$CREAR" "'SEMANAL'" "12.375" "@ok6")"
    err "ERROR: LA FRECUENCIA DEBE SER MENSUAL O QUINCENAL." "S5 frecuencia invalida"
    try "$(printf "$CREAR" "'QUINCENAL'" "12.375" "@ok6")"
    err "ERROR: LA CANTIDAD O NUMERACION DE CUOTAS NO CORRESPONDE AL PLAZO." "quincenal 6 meses exige 12 cuotas"
    printf "SET @mal_suma = JSON_SET(@ok6, '\$[5].capital', 4889.80)//\n"
    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@mal_suma")"
    err "ERROR: LAS CUOTAS NO SUMAN EL CAPITAL FINANCIADO." "las cuotas tienen que sumar el capital exacto"
    printf "SET @pasada = JSON_SET(@ok6, '\$[0].vencimiento', CURDATE())//\n"
    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@pasada")"
    err "ERROR: LOS VENCIMIENTOS DEBEN SER FUTUROS Y CRECIENTES." "vencimientos futuros"
    printf "SET @desorden = JSON_SET(@ok6, '\$[2].vencimiento', DATE_ADD(CURDATE(), INTERVAL 1 MONTH))//\n"
    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@desorden")"
    err "ERROR: LOS VENCIMIENTOS DEBEN SER FUTUROS Y CRECIENTES." "vencimientos crecientes"
    printf "SET @cero = JSON_SET(@ok6, '\$[0].capital', 0)//\n"
    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@cero")"
    err "ERROR: CADA CUOTA NECESITA VENCIMIENTO, CAPITAL MAYOR QUE CERO E INTERES NO NEGATIVO." "cuota con capital 0"
    printf "SET @mal_int = JSON_SET(@ok6, '\$[0].interes', 294.95)//\n"
    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@mal_int")"
    err "ERROR: EL INTERES DE UNA CUOTA NO CORRESPONDE A LA TASA Y AL SALDO." "S4 el interes de cada cuota sale de la tasa y el saldo"
    printf "SET @desigual = JSON_SET(@ok6, '\$[1].capital', 4693.16, '\$[2].capital', 4741.53)//\n"
    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@desigual")"
    err "ERROR: LAS CUOTAS (SALVO LA ULTIMA) DEBEN SER IGUALES." "S4 cuotas iguales salvo la ultima"
    chk "$SIN" "S11 ningun rechazo dejo contrato"

    # S37: reloj fijo en enero para cubrir febrero sin depender de la fecha real.
    # La venta y su inicial ya existen; cada alta aceptada se revierte al savepoint.
    printf "SAVEPOINT s37_inicio//\nSET timestamp = UNIX_TIMESTAMP(CONCAT(YEAR(CURDATE()), '-01-01 12:00:00'))//\nUPDATE PROMOCIONES_CREDITO SET FECHA_INICIO = CURDATE() - INTERVAL 1 YEAR, FECHA_FIN = CURDATE() + INTERVAL 1 YEAR WHERE ID_PROMOCION = @promo//\nUPDATE PERFIL_CREDITO_CLIENTE SET FECHA_INICIO_EMPLEO = CURDATE() - INTERVAL 24 MONTH WHERE ID_CLIENTE = @cli//\nSAVEPOINT s37_venta//\n"
    # Cada expresion parte de la misma cuota financiera valida; solo cambia la fecha.
    for caso in corto salto ancla lejano limite15 limite47 febrero; do
        case "$caso" in
            corto) primero="CURDATE() + INTERVAL 10 DAY" ;;
            lejano) primero="CURDATE() + INTERVAL 60 DAY" ;;
            limite15) primero="CURDATE() + INTERVAL 15 DAY" ;;
            limite47) primero="CURDATE() + INTERVAL 47 DAY" ;;
            *) primero="CURDATE() + INTERVAL 29 DAY" ;;
        esac
        printf "SET @s37_fecha = %s, @s37_json = @ok6//\n" "$primero"
        for n in 0 1 2 3 4 5; do
            mes=$n
            [ "$caso" = salto ] && [ "$n" -ge 2 ] && mes=$((n + 1))
            fecha="DATE_ADD(@s37_fecha, INTERVAL $mes MONTH)"
            [ "$caso" = ancla ] && [ "$n" -eq 2 ] && fecha="DATE_ADD(DATE_ADD(LAST_DAY(DATE_ADD(@s37_fecha, INTERVAL 1 MONTH)), INTERVAL 1 DAY), INTERVAL 14 DAY)"
            printf "SET @s37_json = JSON_SET(@s37_json, '\$[%s].vencimiento', %s)//\n" "$n" "$fecha"
        done
        case "$caso" in
            corto) dia=11 ;;
            lejano) dia=1 ;;
            limite15) dia=16 ;;
            limite47) dia=17 ;;
            *) dia=30 ;;
        esac
        try "$(printf "$CREAR_DIA" "'MENSUAL'" "12.375" "@s37_json" "$dia")"
        if [ "$caso" = febrero ]; then
            chk "@err IS NULL AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1) = 1 AND (SELECT GROUP_CONCAT(DAY(C.VENCIMIENTO) ORDER BY C.NUMERO) FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO WHERE F.ID_VENTA = @v1) = CONCAT('30,', DAY(LAST_DAY(DATE_ADD(@s37_fecha, INTERVAL 1 MONTH))), ',30,30,30,30')" "S37 mensual dia 30 cruza febrero"
            printf "ROLLBACK TO SAVEPOINT s37_venta//\n"
        elif [ "$caso" = limite15 ]; then
            chk "@err IS NULL AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1) = 1" "S37 mensual acepta $caso"
            printf "ROLLBACK TO SAVEPOINT s37_venta//\n"
        elif [ "$caso" = limite47 ]; then
            err "ERROR: EL CALENDARIO DE CUOTAS NO RESPETA LA FRECUENCIA NI LOS PLAZOS PERMITIDOS." "S37 limite 47 dias defensivo: ninguna primera fecha exacta valida lo alcanza"
            chk "$SIN" "S37 limite47 no deja contrato"
        else
            err "ERROR: EL CALENDARIO DE CUOTAS NO RESPETA LA FRECUENCIA NI LOS PLAZOS PERMITIDOS." "S37 mensual rechaza $caso"
            chk "$SIN" "S37 mensual $caso no deja contrato"
        fi
    done
    printf "SET @s37_q = %s//\nSET @s37_q20 = JSON_SET(@s37_q, '\$[0].vencimiento', DATE_ADD(DATE_ADD(LAST_DAY(CURDATE()), INTERVAL 1 DAY), INTERVAL 19 DAY))//\n" "$(cuotas_quincenal $VQ)"
    try "$(printf "$CREAR" "'QUINCENAL'" "12.375" "@s37_q20")"
    err "ERROR: EL CALENDARIO DE CUOTAS NO RESPETA LA FRECUENCIA NI LOS PLAZOS PERMITIDOS." "S37 quincenal rechaza dia 20"
    chk "$SIN" "S37 quincenal dia 20 no deja contrato"
    try "$(printf "$CREAR_DIA" "'QUINCENAL'" "12.375" "@s37_q" "1")"
    chk "@err IS NULL AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1 AND FRECUENCIA = 'QUINCENAL') = 1 AND (SELECT MIN(C.VENCIMIENTO) FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO WHERE F.ID_VENTA = @v1) = DATE_ADD(LAST_DAY(CURDATE()), INTERVAL 15 DAY)" "S37 quincenal elegido empieza el 15 del mes siguiente"
    printf "ROLLBACK TO SAVEPOINT s37_venta//\n"
    try "$(printf "$CREAR" "'QUINCENAL'" "12.375" "@s37_q")"
    err "ERROR: EL CALENDARIO DE CUOTAS NO RESPETA LA FRECUENCIA NI LOS PLAZOS PERMITIDOS." "S37 sin opcion rechaza el calendario del mes siguiente"
    chk "$SIN" "S37 rechazo quincenal sin opcion no deja contrato"
    # Desde el 1 de enero: 15 de enero, 31 de enero, 15 de febrero...
    printf "SET @q_inicio = CURDATE() + INTERVAL 14 DAY//\nSET @s37_default = %s//\n" "$(cuotas_quincenal_default $VQ)"
    try "$(printf "$CREAR" "'QUINCENAL'" "12.375" "@s37_default")"
    chk "@err IS NULL AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1) = 1 AND (SELECT MIN(C.VENCIMIENTO) FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO WHERE F.ID_VENTA = @v1) = CURDATE() + INTERVAL 14 DAY" "S37 quincenal sin opcion empieza el 15 de enero"
    printf "ROLLBACK TO SAVEPOINT s37_venta//\n"
    try "$(printf "$CREAR_DIA" "'QUINCENAL'" "12.375" "@s37_default" "NULL")"
    chk "@err IS NULL AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1) = 1" "S37 NULL conserva el calendario quincenal sin opcion"
    printf "ROLLBACK TO SAVEPOINT s37_venta//\n"
    # Ejemplo R3-001: alternancia valida que omite el 15 de enero.
    printf "SET @q_inicio = LAST_DAY(CURDATE())//\nSET @s37_fin = %s//\n" "$(cuotas_quincenal_default $VQ)"
    try "$(printf "$CREAR" "'QUINCENAL'" "12.375" "@s37_fin")"
    err "ERROR: EL CALENDARIO DE CUOTAS NO RESPETA LA FRECUENCIA NI LOS PLAZOS PERMITIDOS." "S37 rechaza comenzar fin de enero cuando corresponde el 15"
    chk "$SIN" "S37 rechazo R3-001 no deja contrato"
    # Venta 15 de enero: el 30 de enero corresponde, pero febrero aun esta
    # dentro de los 47 dias y conserva la forma mensual del dia 30.
    printf "SET timestamp = UNIX_TIMESTAMP(CONCAT(YEAR(CURDATE()), '-01-15 12:00:00'))//\nSET @s37_tarde = @ok6//\n"
    for n in 0 1 2 3 4 5; do
        mes=$((n + 1))
        printf "SET @s37_mes = DATE_ADD(DATE_SUB(CURDATE(), INTERVAL (DAY(CURDATE()) - 1) DAY), INTERVAL %s MONTH)//\nSET @s37_tarde = JSON_SET(@s37_tarde, '\$[%s].vencimiento', @s37_mes + INTERVAL (LEAST(30, DAY(LAST_DAY(@s37_mes))) - 1) DAY)//\n" "$mes" "$n"
    done
    try "$(printf "$CREAR_DIA" "'MENSUAL'" "12.375" "@s37_tarde" "30")"
    err "ERROR: EL CALENDARIO DE CUOTAS NO RESPETA LA FRECUENCIA NI LOS PLAZOS PERMITIDOS." "S37 dia 30 rechaza comenzar un mes tarde"
    chk "$SIN" "S37 mensual tardio no deja contrato"
    # Primer vencimiento correcto para dia 31, pero marzo cambia al dia 30.
    printf "SET @s37_ancla = @ok6//\n"
    for n in 0 1 2 3 4 5; do
        printf "SET @s37_mes = DATE_ADD(DATE_SUB(CURDATE(), INTERVAL (DAY(CURDATE()) - 1) DAY), INTERVAL %s MONTH)//\nSET @s37_ancla = JSON_SET(@s37_ancla, '\$[%s].vencimiento', LAST_DAY(@s37_mes))//\n" "$n" "$n"
    done
    printf "SET @s37_ancla = JSON_SET(@s37_ancla, '\$[2].vencimiento', DATE_ADD(DATE_SUB(CURDATE(), INTERVAL (DAY(CURDATE()) - 1) DAY), INTERVAL 2 MONTH) + INTERVAL 29 DAY)//\n"
    try "$(printf "$CREAR_DIA" "'MENSUAL'" "12.375" "@s37_ancla" "31")"
    err "ERROR: EL CALENDARIO DE CUOTAS NO RESPETA LA FRECUENCIA NI LOS PLAZOS PERMITIDOS." "S37 dia elegido exige el ancla en todas las cuotas"
    chk "$SIN" "S37 ancla incorrecta no deja contrato"
    try "$(printf "$CREAR_DIA" "'MENSUAL'" "12.375" "@ok6" "32")"
    err "ERROR: EL DIA DE PAGO DEBE ESTAR ENTRE 1 Y 31." "S37 rechaza dia 32"
    chk "$SIN" "S37 dia fuera de rango no deja contrato"
    try "$(printf "$CREAR_DIA" "'MENSUAL'" "12.375" "@ok6" "-1")"
    err "ERROR: EL DIA DE PAGO DEBE ESTAR ENTRE 1 Y 31." "S37 rechaza dia negativo"
    chk "$SIN" "S37 dia negativo no deja contrato"
    printf "ROLLBACK TO SAVEPOINT s37_inicio//\nSET timestamp = 0//\n"

    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@ok6")"
    chk "@err IS NULL" "S11 alta del contrato del ejemplo"
    printf "SET @f1 = (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1)//\n"
    chk "(SELECT CONCAT_WS('|', ESTADO, PRECIO_TOTAL, INICIAL, CAPITAL, TASA_ANUAL, FRECUENCIA, PLAZO_MESES, IFNULL(ID_EMPLEADO_APRUEBA, 'NULL')) FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f1) = 'ACTIVO|32000.00|3400.00|28600.00|12.375000|MENSUAL|6|NULL'" "S19 contrato con tasa ponderada 12.375 y sin aprobacion porque cabe en capacidad"
    chk "(SELECT GROUP_CONCAT(CONCAT_WS(':', P.NOMBRE, IFNULL(L.ID_PROMOCION = @promo, 0), L.INICIAL_MINIMA_PCT, L.TASA_ANUAL) ORDER BY P.NOMBRE) FROM FINANCIAMIENTO_LINEAS L JOIN DETALLES_VENTA D ON D.ID_DETALLE_VENTA = L.ID_DETALLE_VENTA JOIN PRODUCTOS P ON P.ID_PRODUCTO = D.ID_PRODUCTO WHERE L.ID_FINANCIAMIENTO = @f1) = 'ZZ CARGADOR:0:20.00:18.000000,ZZ CELULAR:1:10.00:12.000000'" "S19 la promo solo aplica al celular; el cargador va normal"
    chk "(SELECT CONCAT(COUNT(*), '|', SUM(CAPITAL), '|', SUM(INTERES)) FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f1) = '6|28600.00|1041.12'" "S4/S11 seis cuotas amortizadas al 12.375 % que suman el capital"
    chk "(SELECT JSON_VALID(CONDICIONES) AND JSON_VALUE(CONDICIONES, '\$.tasa_anual') = 12.375 AND JSON_LENGTH(CONDICIONES, '\$.lineas') = 2 FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f1)" "S6 el contrato guarda la copia de las condiciones"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v1) = 'EN_PROCESO'" "S10 la venta fiada sigue EN_PROCESO"
    chk "(SELECT COUNT(*) FROM VISTA_VENTAS_PENDIENTES_PAGO WHERE ID_VENTA = @v1) = 0" "S10 la venta fiada sale de la lista de pendientes de 48 h"
    chk "(SELECT COUNT(*) FROM VISTA_VENTAS_PENDIENTES_PAGO WHERE ID_VENTA = @vc) = 1" "S10 la de contado sigue en la lista"
    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@ok6")"
    err "ERROR: LA VENTA YA TIENE UN CONTRATO DE CREDITO." "una venta, un contrato"

    # ---------- Bloqueos con deuda viva ----------
    cot Q10 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli 20000 12
    printf "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 10 DAY WHERE ID_FINANCIAMIENTO = @f1 AND NUMERO = 1//\n"
    cot Q11 "$LINEAS_EJEMPLO" @cli 3400 6
    printf "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 4 DAY WHERE ID_FINANCIAMIENTO = @f1 AND NUMERO = 1//\n"
    cot Q12 "JSON_ARRAY(JSON_OBJECT('producto', @CAR, 'monto', '2000.00'))" @cli 400 6
    cot Q13 "$LINEAS_EJEMPLO" @cli_bajo 3400 6
    cot Q14 "$LINEAS_EJEMPLO" @cli_corto 3400 6
    tasa S40T "$LINEAS_EJEMPLO" @cli_corto 3400 6 12.375000
    printf "UPDATE PERFIL_CREDITO_CLIENTE SET FECHA_INICIO_EMPLEO = CURDATE() - INTERVAL 6 MONTH WHERE ID_CLIENTE = @cli_corto//\n"
    cot S40B "$LINEAS_EJEMPLO" @cli_corto 3400 6
    tasa R1 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 20000 12 15.000000
    tasa R2 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 20000 12 23.000000
    tasa R3 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 20000 12 14.999999
    tasa R4 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 20000 12 23.000001
    # Pago completo exactamente al quinto dia de gracia: historial favorable.
    printf "SET @cuota_hist = (SELECT ID_CUOTA FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f1 AND NUMERO = 1)//\nSET @hist_cap = (SELECT CAPITAL FROM CUOTAS WHERE ID_CUOTA = @cuota_hist)//\nSET @hist_int = (SELECT INTERES FROM CUOTAS WHERE ID_CUOTA = @cuota_hist)//\nUPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 10 DAY WHERE ID_CUOTA = @cuota_hist//\nINSERT INTO PAGOS (ID_VENTA, ID_METODO_PAGO, ID_EMPLEADO, MONTO, MONTO_RECIBIDO, CLAVE_IDEMPOTENCIA, FECHA) VALUES (@v1, @met, @emp_v, @hist_cap + @hist_int, @hist_cap + @hist_int, UUID(), DATE_SUB(CURDATE(), INTERVAL 5 DAY))//\nSET @pago_hist = LAST_INSERT_ID()//\nINSERT INTO APLICACIONES_PAGO (ID_PAGO, ID_CUOTA, CAPITAL_APLICADO, INTERES_APLICADO) VALUES (@pago_hist, @cuota_hist, @hist_cap, @hist_int)//\nUPDATE CUOTAS SET ESTADO = 'PAGADA' WHERE ID_CUOTA = @cuota_hist//\n"
    tasa R5 "$LINEAS_EJEMPLO" @cli 3400 6 12.375000
    tasa R5LOW "$LINEAS_EJEMPLO" @cli 3400 6 8.375000
    tasa R5HIGH "$LINEAS_EJEMPLO" @cli 3400 6 14.375000
    # A payment outside the rolling 12-month window no longer influences the band.
    printf "UPDATE CUOTAS SET VENCIMIENTO = DATE_SUB(CURDATE(), INTERVAL 14 MONTH) WHERE ID_CUOTA = @cuota_hist//\nUPDATE PAGOS SET FECHA = DATE_SUB(CURDATE(), INTERVAL 13 MONTH) WHERE ID_PAGO = @pago_hist//\n"
    tasa R6 "$LINEAS_EJEMPLO" @cli 3400 6 12.375000
    # S35: el contrato de @cli queda LIQUIDADO con todas sus cuotas cubiertas dentro de la
    # gracia (vencen hace 10 dias, se pagan hace 5): ahora si es FAVORABLE.
    printf "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 10 DAY WHERE ID_FINANCIAMIENTO = @f1//\nUPDATE PAGOS SET FECHA = CURDATE() - INTERVAL 5 DAY WHERE ID_PAGO = @pago_hist//\nSET @v_f1 = (SELECT ID_VENTA FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f1)//\nSET @resto_f1 = (SELECT SUM(C.CAPITAL + C.INTERES) FROM CUOTAS C WHERE C.ID_FINANCIAMIENTO = @f1 AND C.ID_CUOTA <> @cuota_hist)//\nINSERT INTO PAGOS (ID_VENTA, ID_METODO_PAGO, ID_EMPLEADO, MONTO, MONTO_RECIBIDO, CLAVE_IDEMPOTENCIA, FECHA) VALUES (@v_f1, @met, @emp_v, @resto_f1, @resto_f1, UUID(), CURDATE() - INTERVAL 5 DAY)//\nSET @pago_f1 = LAST_INSERT_ID()//\nCREATE TEMPORARY TABLE TMP_S35 AS SELECT C.ID_CUOTA, C.CAPITAL, C.INTERES FROM CUOTAS C WHERE C.ID_FINANCIAMIENTO = @f1 AND C.ID_CUOTA <> @cuota_hist//\nINSERT INTO APLICACIONES_PAGO (ID_PAGO, ID_CUOTA, CAPITAL_APLICADO, INTERES_APLICADO) SELECT @pago_f1, ID_CUOTA, CAPITAL, INTERES FROM TMP_S35//\nDROP TEMPORARY TABLE TMP_S35//\nUPDATE CUOTAS SET ESTADO = 'PAGADA' WHERE ID_FINANCIAMIENTO = @f1//\nUPDATE FINANCIAMIENTOS SET ESTADO = 'LIQUIDADO' WHERE ID_FINANCIAMIENTO = @f1//\n"
    tasa S35F "$LINEAS_EJEMPLO" @cli 3400 6 8.375000

    # La tasa candidata B+5 supera la cuota base: cotizar/evaluar pasa, el alta exacta falla.
    cot Q15 "$LINEAS_EJEMPLO" @cli_limite 3400 6
    tasa RE1 "$LINEAS_EJEMPLO" @cli_limite 3400 6 17.375000
    # S33: incremento S29 en cero, tasa ponderada 12.375%; sin contratos de estos clientes aun.
    printf "SET @s33_ventas = (SELECT COUNT(*) FROM VENTAS), @s33_contratos = (SELECT COUNT(*) FROM FINANCIAMIENTOS), @s33_cuotas = (SELECT COUNT(*) FROM CUOTAS), @s33_pagos = (SELECT COUNT(*) FROM PAGOS)//\n"
    cot S33Q "$LINEAS_EJEMPLO" @cli_quincenal 3400 6 QUINCENAL
    cot S33EX "$LINEAS_EJEMPLO" @cli_tasa_baja 3400 6 QUINCENAL
    cot S33BAD "$LINEAS_EJEMPLO" @cli_quincenal 3400 6 SEMANAL
    cot S33M "$LINEAS_EJEMPLO" @cli_quincenal 3400 6 MENSUAL
    printf "SELECT '##S33NULL'//\nCALL 45_SP_COTIZAR_FINANCIAMIENTO(%s, @cli_quincenal, 3400, 6, NULL)//\n" "$LINEAS_EJEMPLO"
    chk "(SELECT COUNT(*) FROM VENTAS) = @s33_ventas AND (SELECT COUNT(*) FROM FINANCIAMIENTOS) = @s33_contratos AND (SELECT COUNT(*) FROM CUOTAS) = @s33_cuotas AND (SELECT COUNT(*) FROM PAGOS) = @s33_pagos" "S33 cotizaciones no crean ventas, contratos, cuotas ni pagos"
    # Con tasa cero se redondea cada cuota antes de duplicarla: 2383.33 * 2.
    printf "UPDATE TASAS_CREDITO SET TASA_ANUAL = 0 WHERE ID_POLITICA = @pol OR ID_PROMOCION = @promo//\n"
    cot S33ZERO "$LINEAS_EJEMPLO" @cli_bajo 3400 6 QUINCENAL
    # La tasa candidata cero en quincenal tambien redondea cada cuota antes de duplicar:
    # capacidad exacta 4766.66 (15888.87 * 30 %) cabe; con un solo redondeo daria 4766.67.
    printf "UPDATE PERFIL_CREDITO_CLIENTE SET INGRESO_NETO_MENSUAL = 15888.87 WHERE ID_CLIENTE = @cli_bajo//\n"
    tasa_freq S33ZC "$LINEAS_EJEMPLO" @cli_bajo 3400 6 QUINCENAL 0
    printf "UPDATE PERFIL_CREDITO_CLIENTE SET INGRESO_NETO_MENSUAL = 15000.00 WHERE ID_CLIENTE = @cli_bajo//\n"
    printf "UPDATE TASAS_CREDITO SET TASA_ANUAL = 18 WHERE ID_POLITICA = @pol//\nUPDATE TASAS_CREDITO SET TASA_ANUAL = 12 WHERE ID_PROMOCION = @promo//\n"
    tasa_freq FM1 "$LINEAS_EJEMPLO" @cli_quincenal 3400 6 MENSUAL 12.375000
    tasa_freq FQ1 "$LINEAS_EJEMPLO" @cli_quincenal 3400 6 QUINCENAL 12.375000
    tasa_freq F_BAD "$LINEAS_EJEMPLO" @cli_quincenal 3400 6 SEMANAL 12.375000
    # La tasa baja lleva el pago por debajo de capacidad aunque la base no quepa.
    tasa RL1 "$LINEAS_EJEMPLO" @cli_tasa_baja 3400 6 9.375000
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli_tasa_baja, 0.00, 'ZZCRA-V-TASA-BAJA', NOW())//\nSET @v_tasa_baja = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v_tasa_baja, @CEL, 1, @emp_v, 0.00)//\nCALL SP_AGREGAR_DETALLE_VENTA(@v_tasa_baja, @CAR, 1, @emp_v, 0.00)//\nCALL 24_SP_REGISTRAR_PAGO(@v_tasa_baja, @met, 3400.00, @emp_v, 3400.00, UUID())//\nSET @ok9375 = %s//\n" "$(cuotas $V9375)"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v_tasa_baja, 3400, 6, 'MENSUAL', 9.375, @ok9375, NULL, @emp_v, 0)"
    chk "@err IS NULL AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_tasa_baja) = 1" "S18 la tasa candidata que cabe en capacidad se aprueba"

    # Dos cuotas quincenales sumadas por mes caben aunque la mensual recomendada no.
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli_quincenal, 0.00, 'ZZCRA-V-QUINCENAL', NOW())//\nSET @v_quincenal = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v_quincenal, @CEL, 1, @emp_v, 0.00)//\nCALL SP_AGREGAR_DETALLE_VENTA(@v_quincenal, @CAR, 1, @emp_v, 0.00)//\nCALL 24_SP_REGISTRAR_PAGO(@v_quincenal, @met, 3400.00, @emp_v, 3400.00, UUID())//\nSET @q_inicio = IF(DAY(CURDATE()) < 15, CURDATE() + INTERVAL (15 - DAY(CURDATE())) DAY, IF(CURDATE() = LAST_DAY(CURDATE()), LAST_DAY(CURDATE()) + INTERVAL 15 DAY, LAST_DAY(CURDATE())))//\nSET @okq = %s//\n" "$(cuotas_quincenal_default $VQ)"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v_quincenal, 3400, 6, 'QUINCENAL', 12.375, @okq, NULL, @emp_v, 0)"
    chk "@err IS NULL AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_quincenal AND FRECUENCIA = 'QUINCENAL') = 1" "S18 alta quincenal con suma mensual dentro de capacidad"
    chk "(SELECT MAX(TOTAL_MENSUAL) FROM (SELECT SUM(C.CAPITAL + C.INTERES) AS TOTAL_MENSUAL FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO WHERE F.ID_VENTA = @v_quincenal GROUP BY YEAR(C.VENCIMIENTO), MONTH(C.VENCIMIENTO)) M) <= 4929.00" "S18 capacidad suma ambas cuotas quincenales del mes"

    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli_limite, 0.00, 'ZZCRA-V-LIMITE', NOW())//\nSET @v_limite = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v_limite, @CEL, 1, @emp_v, 0.00)//\nCALL SP_AGREGAR_DETALLE_VENTA(@v_limite, @CAR, 1, @emp_v, 0.00)//\nCALL 24_SP_REGISTRAR_PAGO(@v_limite, @met, 3400.00, @emp_v, 3400.00, UUID())//\nSET @ok17 = %s//\n" "$(cuotas $V17)"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v_limite, 3400, 6, 'MENSUAL', 17.375, @ok17, NULL, @emp_v, 0)"
    CAP_LIMITE="ERROR: LA CUOTA ESTIMADA SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$5000.00). AUMENTE LA INICIAL O EL PLAZO."
    err "$CAP_LIMITE" "S24 el alta rechaza la cuota exacta que pasa la capacidad"
    chk "(SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_limite) = 0" "S18 el rechazo de cuota exacta no deja contrato"

    # ---------- Aprobacion (S18) ----------
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli2, 0.00, 'ZZCRA-V2', NOW())//\nSET @v2 = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v2, @TV, 1, @emp_v, 0.00)//\nCALL 24_SP_REGISTRAR_PAGO(@v2, @met, 20000.00, @emp_v, 20000.00, UUID())//\n"
    printf "SET @ok12 = %s//\n" "$(cuotas $V2)"
    CREAR2='CALL 45_SP_CREAR_FINANCIAMIENTO(@v2, 20000, 12, '"'MENSUAL'"', 18, @ok12, %s, @emp_v, 0)'
    try "$(printf "$CREAR2" "NULL")"
    chk "@err IS NULL" "S18 80,000 se aprueba si cabe en capacidad; no existe umbral fijo"
    chk "(SELECT ID_EMPLEADO_APRUEBA IS NULL AND FECHA_APROBACION IS NULL FROM FINANCIAMIENTOS WHERE ID_VENTA = @v2)" "S18 aprobacion automatica sin aprobador gerencial"
    # Pago 6 dias despues del vencimiento: fuera de la gracia de 5 dias.
    printf "SET @cuota_tardia = (SELECT ID_CUOTA FROM CUOTAS WHERE ID_FINANCIAMIENTO = (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = @v2) AND NUMERO = 1)//\nSET @late_cap = (SELECT CAPITAL FROM CUOTAS WHERE ID_CUOTA = @cuota_tardia)//\nSET @late_int = (SELECT INTERES FROM CUOTAS WHERE ID_CUOTA = @cuota_tardia)//\nUPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 10 DAY WHERE ID_CUOTA = @cuota_tardia//\nINSERT INTO PAGOS (ID_VENTA, ID_METODO_PAGO, ID_EMPLEADO, MONTO, MONTO_RECIBIDO, CLAVE_IDEMPOTENCIA, FECHA) VALUES (@v2, @met, @emp_v, @late_cap + @late_int, @late_cap + @late_int, UUID(), DATE_SUB(CURDATE(), INTERVAL 4 DAY))//\nSET @pago_tardio = LAST_INSERT_ID()//\nINSERT INTO APLICACIONES_PAGO (ID_PAGO, ID_CUOTA, CAPITAL_APLICADO, INTERES_APLICADO) VALUES (@pago_tardio, @cuota_tardia, @late_cap, @late_int)//\nUPDATE CUOTAS SET ESTADO = 'PAGADA' WHERE ID_CUOTA = @cuota_tardia//\n"
    tasa R7 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 80000 12 18.000000
    tasa R8 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 80000 12 17.999999
    tasa R9 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 80000 12 23.000000
    tasa R10 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 80000 12 23.000001
    # S34: una cuota vencida sin pagar pasa al mes actual con su mora pendiente; la
    # capacidad baja exactamente en esa mora (las demas cuotas son iguales mes a mes).
    tasa S34A "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 80000 12 18.000000
    printf "SET @cuota_s34 = (SELECT ID_CUOTA FROM CUOTAS WHERE ID_FINANCIAMIENTO = (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = @v2) AND NUMERO = 2)//\nSET @venc_s34 = (SELECT VENCIMIENTO FROM CUOTAS WHERE ID_CUOTA = @cuota_s34)//\nUPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 20 DAY WHERE ID_CUOTA = @cuota_s34//\n"
    tasa S34B "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))" @cli2 80000 12 18.000000
    printf "SELECT '##S34D'//\nSELECT PENDIENTE_MORA FROM VW_CUOTA_SALDO WHERE ID_CUOTA = @cuota_s34//\n"
    printf "UPDATE CUOTAS SET VENCIMIENTO = @venc_s34 WHERE ID_CUOTA = @cuota_s34//\n"
    M="'ZZCRA cliente con garantia'"
    BAD="ERROR: LA AUTORIZACION GERENCIAL NO ES VALIDA PARA ESTA COTIZACION (VENCIDA, USADA O DISTINTA)."
    SOLO_CEL="JSON_ARRAY(JSON_OBJECT('producto', @CEL, 'monto', '30000.00'))"
    # S18: crear un contrato normal y vencer una cuota fuera de gracia para
    # probar la excepcion gerencial por mora, con capacidad y antiguedad suficientes.
    printf "UPDATE PERFIL_CREDITO_CLIENTE SET INGRESO_NETO_MENSUAL = 100000.00, FECHA_INICIO_EMPLEO = CURDATE() - INTERVAL 24 MONTH WHERE ID_CLIENTE = @cli_bajo//\nINSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli_bajo, 0.00, 'ZZCRA-MORA', NOW())//\nSET @v_mora = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v_mora, @CEL, 1, @emp_v, 0.00)//\nCALL SP_AGREGAR_DETALLE_VENTA(@v_mora, @CAR, 1, @emp_v, 0.00)//\nCALL 24_SP_REGISTRAR_PAGO(@v_mora, @met, 3400.00, @emp_v, 3400.00, UUID())//\n"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v_mora, 3400, 6, 'MENSUAL', 12.375, @ok6, NULL, @emp_v, 0)"
    chk "@err IS NULL AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_mora AND ID_EMPLEADO_APRUEBA IS NULL) = 1" "S18 contrato previo se aprueba sin excepcion"
    printf "UPDATE CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO SET C.VENCIMIENTO = DATE_SUB(CURDATE(), INTERVAL (F.DIAS_GRACIA + 1) DAY) WHERE F.ID_VENTA = @v_mora AND C.NUMERO = 1//\n"
    # aut3 <etiqueta> <usuario> <credencial> <motivo>: la propuesta exacta de la venta @v3.
    aut3() { aut "$1" "$2" "$3" @cli_bajo "$LINEAS_EJEMPLO" 3400 6 MENSUAL 12.375 "$4"; }
    printf "SET @vistos = ''//\n"
    aut3 A1 zzcra_ger dk-otra "$M"
    aut3 A2 zzcra_vend dk-zzcra "$M"
    aut3 AM1 zzcra_ger dk-zzcra NULL
    aut3 AM2 zzcra_ger dk-zzcra "'   '"
    aut AP1 zzcra_ger dk-zzcra NULL "$LINEAS_EJEMPLO" 3400 6 MENSUAL 12.375 "$M"
    aut AP2 zzcra_ger dk-zzcra @cli_bajo "$LINEAS_EJEMPLO" 3400 6 SEMANAL 12.375 "$M"
    chk "(SELECT COUNT(*) FROM AUTORIZACIONES_CREDITO WHERE ID_EMPLEADO = @emp_g) = 0" "S18 sin motivo o sin propuesta completa no se emite autorizacion"
    aut3 A3 zzcra_ger dk-zzcra "$M"; toma t_ok
    chk "(SELECT MOTIVO = 'ZZCRA cliente con garantia' AND HUELLA IS NOT NULL AND ID_FINANCIAMIENTO IS NULL FROM AUTORIZACIONES_CREDITO WHERE TOKEN = @t_ok)" "S18 la autorizacion guarda motivo y huella de la propuesta"
    aut A_CLI zzcra_ger dk-zzcra @cli "$LINEAS_EJEMPLO" 3400 6 MENSUAL 12.375 "$M"; toma t_cli
    aut A_CART zzcra_ger dk-zzcra @cli_bajo "$SOLO_CEL" 3400 6 MENSUAL 12.375 "$M"; toma t_cart
    aut A_INI zzcra_ger dk-zzcra @cli_bajo "$LINEAS_EJEMPLO" 3500 6 MENSUAL 12.375 "$M"; toma t_ini
    aut A_PLA zzcra_ger dk-zzcra @cli_bajo "$LINEAS_EJEMPLO" 3400 5 MENSUAL 12.375 "$M"; toma t_pla
    aut A_FRE zzcra_ger dk-zzcra @cli_bajo "$LINEAS_EJEMPLO" 3400 6 QUINCENAL 12.375 "$M"; toma t_fre
    aut A_TAS zzcra_ger dk-zzcra @cli_bajo "$LINEAS_EJEMPLO" 3400 6 MENSUAL 12.000 "$M"; toma t_tas
    aut3 A_EXP zzcra_ger dk-zzcra "$M"; toma t_exp
    printf "UPDATE AUTORIZACIONES_CREDITO SET EXPIRA = NOW() - INTERVAL 1 MINUTE WHERE TOKEN = @t_exp//\n"
    aut3 A_INA zzcra_ger dk-zzcra "$M"; toma t_ina
    aut A_BAN zzcra_ger dk-zzcra @cli_bajo "$LINEAS_EJEMPLO" 3400 6 MENSUAL 25.000 "$M"; toma t_ban
    aut A_TOPE zzcra_ger dk-zzcra @cli2 "JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '200000.00'))" 40000 12 MENSUAL 18 "$M"; toma t_tope

    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli_bajo, 0.00, 'ZZCRA-V3', NOW())//\nSET @v3 = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v3, @CEL, 1, @emp_v, 0.00)//\nCALL SP_AGREGAR_DETALLE_VENTA(@v3, @CAR, 1, @emp_v, 0.00)//\nCALL 24_SP_REGISTRAR_PAGO(@v3, @met, 3400.00, @emp_v, 3400.00, UUID())//\n"
    CREAR3='CALL 45_SP_CREAR_FINANCIAMIENTO(@v3, 3400, 6, '"'MENSUAL'"', 12.375, @ok6, %s, @emp_v, 0)'
    # 2026-12-25 S40: incluso un token valido queda intacto ante el rechazo.
    printf "UPDATE PERFIL_CREDITO_CLIENTE SET FECHA_INICIO_EMPLEO = CURDATE() - INTERVAL 2 MONTH WHERE ID_CLIENTE = @cli_bajo//\nSET @s40_pagos = (SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA = @v3)//\nSET @s40_detalles = (SELECT COUNT(*) FROM DETALLES_VENTA WHERE ID_VENTA = @v3)//\n"
    try "$(printf "$CREAR3" "@t_ok")"
    err "ERROR: EL CLIENTE TIENE MENOS DE 6 MESES EN SU EMPLEO ACTUAL: NO CALIFICA PARA VENTA FIADA." "S40 rechazo aun con autorizacion valida"
    chk "(SELECT ID_FINANCIAMIENTO IS NULL FROM AUTORIZACIONES_CREDITO WHERE TOKEN = @t_ok) AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v3) = 0 AND (SELECT COUNT(*) FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO WHERE F.ID_VENTA = @v3) = 0 AND (SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA = @v3) = @s40_pagos AND (SELECT COUNT(*) FROM DETALLES_VENTA WHERE ID_VENTA = @v3) = @s40_detalles" "S40 no consume token ni escribe contrato, cuotas, pagos o detalles"
    printf "UPDATE PERFIL_CREDITO_CLIENTE SET FECHA_INICIO_EMPLEO = CURDATE() - INTERVAL 24 MONTH WHERE ID_CLIENTE = @cli_bajo//\n"
    try "$(printf "$CREAR3" "NULL")"
    err "ERROR: ESTE CREDITO REQUIERE UNA AUTORIZACION GERENCIAL LIGADA A LA COTIZACION." "S18 no se crea sin resolver la excepcion por mora"
    for t in cli:cliente cart:carrito ini:inicial pla:plazo fre:frecuencia tas:tasa exp:vencida; do
        try "$(printf "$CREAR3" "@t_${t%%:*}")"
        err "$BAD" "S18 se rechaza autorizacion ${t#*:} distinta o invalida"
    done
    printf "UPDATE USUARIOS SET ESTADO = 'INACTIVO' WHERE USUARIO = 'zzcra_ger'//\n"
    try "$(printf "$CREAR3" "@t_ina")"
    err "$BAD" "S18 se revalida al aprobador al consumir la autorizacion"
    printf "UPDATE USUARIOS SET ESTADO = 'ACTIVO' WHERE USUARIO = 'zzcra_ger'//\n"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v3, 3400, 6, 'MENSUAL', 25.000, @ok6, @t_ban, @emp_v, 0)"
    err "ERROR: LA TASA PROPUESTA ESTA FUERA DE LA BANDA PERMITIDA." "S15/S18 la excepcion no fuerza una tasa fuera de banda"
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli2, 0.00, 'ZZCRA-V-TOPE', NOW())//\nSET @v_tope = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v_tope, @TV, 2, @emp_v, 0.00)//\n"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v_tope, 40000, 12, 'MENSUAL', 18, @ok12, @t_tope, @emp_v, 0)"
    chk "@err LIKE 'ERROR: SUPERA EL LIMITE DE CREDITO DEL CLIENTE%'" "S6/S18 la excepcion no supera el tope global"
    chk "(SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA IN (@v3, @v_tope)) = 0" "S18 rechazos de excepcion no dejan contrato"
    chk "(SELECT COUNT(*) FROM AUTORIZACIONES_CREDITO WHERE ID_EMPLEADO = @emp_g AND ID_FINANCIAMIENTO IS NOT NULL) = 0" "S18 los rechazos no consumen autorizaciones"

    try "$(printf "$CREAR3" "@t_ok")"
    chk "@err IS NULL" "S18 la autorizacion ligada a la propuesta exacta permite la excepcion"
    printf "SET @f3 = (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = @v3)//\n"
    chk "(SELECT ID_EMPLEADO_APRUEBA = @emp_g AND FECHA_APROBACION IS NOT NULL AND JSON_VALUE(CONDICIONES, '\$.motivo_autorizacion') = 'ZZCRA cliente con garantia' FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f3)" "S18 el contrato registra quien aprobo, cuando y el motivo"
    chk "(SELECT ID_FINANCIAMIENTO = @f3 FROM AUTORIZACIONES_CREDITO WHERE TOKEN = @t_ok)" "S18 la autorizacion queda consumida por ese contrato"
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli_bajo, 0.00, 'ZZCRA-V3B', NOW())//\nSET @v3b = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v3b, @CEL, 1, @emp_v, 0.00)//\nCALL SP_AGREGAR_DETALLE_VENTA(@v3b, @CAR, 1, @emp_v, 0.00)//\nCALL 24_SP_REGISTRAR_PAGO(@v3b, @met, 3400.00, @emp_v, 3400.00, UUID())//\n"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v3b, 3400, 6, 'MENSUAL', 12.375, @ok6, @t_ok, @emp_v, 0)"
    err "$BAD" "S18 la autorizacion es de un solo uso"
    chk "(SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v3b) = 0" "S18 el reuso no deja contrato"
    # Token legado sin huella, carrito truncado por group_concat_max_len, y
    # mismo carrito en otro orden y con otro formato decimal.
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli_bajo, 0.00, 'ZZCRA-V3C', NOW())//\nSET @v3c = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v3c, @CAR, 1, @emp_v, 0.00)//\nCALL SP_AGREGAR_DETALLE_VENTA(@v3c, @CEL, 1, @emp_v, 0.00)//\nCALL 24_SP_REGISTRAR_PAGO(@v3c, @met, 3400.00, @emp_v, 3400.00, UUID())//\n"
    printf "SET @t_legado = REPEAT('e', 64)//\nINSERT INTO AUTORIZACIONES_CREDITO (TOKEN, ID_USUARIO, ID_EMPLEADO, EXPIRA) SELECT @t_legado, ID_USUARIO, @emp_g, NOW() + INTERVAL 10 MINUTE FROM USUARIOS WHERE USUARIO = 'zzcra_ger'//\nSET @vistos = CONCAT_WS(',', @vistos, @t_legado)//\n"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v3c, 3400, 6, 'MENSUAL', 12.375, @ok6, @t_legado, @emp_v, 0)"
    err "$BAD" "S18 un token legado sin huella no autoriza"
    aut3 A_TRU zzcra_ger dk-zzcra "$M"; toma t_tru
    printf "SET @gcml = @@SESSION.group_concat_max_len//\nSET SESSION group_concat_max_len = 4//\n"
    aut3 ATR zzcra_ger dk-zzcra "$M"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v3c, 3400, 6, 'MENSUAL', 12.375, @ok6, @t_tru, @emp_v, 0)"
    err "$BAD" "S18 un carrito truncado no coincide con ninguna huella"
    printf "SET SESSION group_concat_max_len = @gcml//\n"
    chk "(SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v3c) = 0 AND (SELECT COUNT(*) FROM AUTORIZACIONES_CREDITO WHERE TOKEN IN (@t_legado, @t_tru) AND ID_FINANCIAMIENTO IS NOT NULL) = 0" "S18 los rechazos no dejan contrato ni consumen tokens"
    aut A_ORD zzcra_ger dk-zzcra @cli_bajo "JSON_ARRAY(JSON_OBJECT('producto', @CAR, 'monto', '2000'), JSON_OBJECT('producto', @CEL, 'monto', '30000.0'))" 3400.0 6 MENSUAL 12.375000 "$M"; toma t_ord
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v3c, 3400, 6, 'MENSUAL', 12.375, @ok6, @t_ord, @emp_v, 0)"
    chk "@err IS NULL AND (SELECT COUNT(*) FROM AUTORIZACIONES_CREDITO A JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = A.ID_FINANCIAMIENTO WHERE A.TOKEN = @t_ord AND F.ID_VENTA = @v3c) = 1" "S18 el mismo carrito en otro orden y formato decimal se consume una vez"
    # S24 (al final de los tokens, para no alterar sus conteos): ni una autorizacion gerencial valida para esa propuesta pasa la capacidad.
    aut A_LIM zzcra_ger dk-zzcra @cli_limite "$LINEAS_EJEMPLO" 3400 6 MENSUAL 17.375 "'ZZCRA capacidad'"; toma t_lim
    chk "@t_lim IS NOT NULL" "S24 se emite la autorizacion para la propuesta sobre capacidad"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v_limite, 3400, 6, 'MENSUAL', 17.375, @ok17, @t_lim, @emp_v, 0)"
    err "$CAP_LIMITE" "S24 con autorizacion gerencial tampoco se pasa la capacidad"
    chk "(SELECT ID_FINANCIAMIENTO IS NULL FROM AUTORIZACIONES_CREDITO WHERE TOKEN = @t_lim) AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_limite) = 0" "S24 el rechazo por capacidad no consume la autorizacion"
    printf "DO SLEEP(1.2)//\n"
    for n in 1 2 3 4 5; do aut3 "AF$n" zzcra_ger dk-mal "$M"; done
    aut3 A4 zzcra_ger dk-zzcra "$M"

    # ---------- S27: monto maximo a fiar (al guardar el perfil) ----------
    # Matriz de prueba: politica 18 % de 1 a 13 meses; plazo maximo 12 => +3 (S29) = 21 %.
    printf "CALL SP_INSERTAR_CLIENTES('ZZ CRA CLIENTE FIAR', '8097770029', 'zzcra-cli9@test.local', NULL, '00277700009')//\nSET @cli_fiar = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700009')//\n"
    printf "INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA) VALUES (@cli_fiar, 2735.53, CURDATE() - INTERVAL 24 MONTH, @emp_v)//\nUPDATE PERFIL_CREDITO_CLIENTE SET TOPE_MANUAL = 100000.00, TOPE_MANUAL_MOTIVO = 'FIXTURE ALTA: TOPE GENERAL', TOPE_MANUAL_EMPLEADO = @emp_g, TOPE_MANUAL_FECHA = NOW() WHERE ID_CLIENTE = @cli_fiar//\n"
    # El monto lee el ingreso: exige CREDITO_VENDER con una sesion real (vendedor).
    printf "CALL SP_LOGIN_AUTENTICAR('zzcra_vend', 'dk-zzcra')//\nSET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zzcra_vend')//\nSET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)//\nSET @ID_USUARIO_ACTUAL = @id_u//\nSET @ID_EMPLEADO_ACTUAL = @emp_v//\n"
    # S18 dejo el incremento en 0; S27 usa el valor real de la politica (S29).
    printf "UPDATE POLITICAS_CREDITO SET INCREMENTO_TASA_PUNTOS = @s29_puntos WHERE ID_POLITICA = @pol//\n"
    printf "SELECT '##F1'//\nCALL 45_SP_MONTO_MAXIMO_FIAR(@cli_fiar)//\n"
    printf "UPDATE PERFIL_CREDITO_CLIENTE SET INGRESO_NETO_MENSUAL = 1000000.00 WHERE ID_CLIENTE = @cli_fiar//\nSELECT '##F2'//\nCALL 45_SP_MONTO_MAXIMO_FIAR(@cli_fiar)//\n"
    printf "UPDATE PERFIL_CREDITO_CLIENTE SET FECHA_INICIO_EMPLEO = CURDATE() - INTERVAL 5 MONTH WHERE ID_CLIENTE = @cli_fiar//\nSELECT '##F40'//\nCALL 45_SP_MONTO_MAXIMO_FIAR(@cli_fiar)//\n"
    printf "DELETE FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = @cli_fiar//\nSELECT '##F3'//\nCALL 45_SP_MONTO_MAXIMO_FIAR(@cli_fiar)//\n"
    # Sin tasa base: la matriz cubre 1 a 12 meses (hasta 13 exclusivo); con plazo maximo 13 no hay fila.
    printf "UPDATE POLITICAS_CREDITO SET PLAZO_MAXIMO_MESES = 13 WHERE ID_POLITICA = @pol//\nSELECT '##F4'//\nCALL 45_SP_MONTO_MAXIMO_FIAR(@cli2)//\n"
    # S27: sin CREDITO_VENDER (rol CONTABILIDAD) la base no entrega el monto.
    printf "CALL SP_INSERTAR_EMPLEADO('ZZ CRA CONTABILIDAD', '00177700003', 'CONTABILIDAD', 18000.00, '8097770013', 'zzcra-cont@test.local', NULL)//\nSET @emp_c = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00177700003')//\n"
    printf "INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL) VALUES ('zzcra_cont', 'x', @emp_c, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'CONTABILIDAD'))//\nUPDATE USUARIOS SET CLAVE_SERVIDOR = SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zzcra'), 256) WHERE USUARIO = 'zzcra_cont'//\n"
    printf "CALL SP_LOGIN_AUTENTICAR('zzcra_cont', 'dk-zzcra')//\nSET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zzcra_cont')//\nSET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)//\nSET @ID_USUARIO_ACTUAL = @id_u//\n"
    try "CALL 45_SP_MONTO_MAXIMO_FIAR(@cli2)"
    err "ERROR: SIN PERMISO PARA ESTA OPERACION." "S27 sin CREDITO_VENDER la base rechaza el monto a fiar"
    printf "SELECT '##FIN'//\nROLLBACK//\n"
} > /tmp/test-credito-alta.$$.sql

OUT=$(MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 \
        -N -B --database="$DB_NAME" < /tmp/test-credito-alta.$$.sql 2>&1)
rc=$?
rm -f /tmp/test-credito-alta.$$.sql

fallos=0
fila() { printf '%s\n' "$OUT" | awk -v e="##$1" '$0 == e { getline; print; exit }'; }
espera() { # etiqueta, fila esperada (tabs), descripcion
    local f; f=$(fila "$1")
    if [ "$f" = "$2" ]; then echo "OK: $3"; else echo "FALLO: $3 (obtenido: $f)" >&2; fallos=$((fallos + 1)); fi
}
# espera_sin_id: igual que espera, sin la primera columna (el ID generado).
espera_sin_id() {
    local f; f=$(fila "$1" | cut -f2-)
    if [ "$f" = "$2" ]; then echo "OK: $3"; else echo "FALLO: $3 (obtenido: $f)" >&2; fallos=$((fallos + 1)); fi
}
T=$'\t'
espera S29Q3 "OK${T}NULL${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}0" "S29 cotizacion tres meses base"
espera S29Q6 "OK${T}NULL${T}32000.00${T}3400.00${T}28600.00${T}13.375000${T}12${T}0" "S29 cotizacion seis meses suma uno"
espera S29Q12 "OK${T}NULL${T}32000.00${T}3400.00${T}28600.00${T}15.375000${T}12${T}0" "S29 cotizacion doce meses suma tres"
espera S29R3 "APLICA${T}NULL${T}ESTANDAR${T}12.375000${T}9.375000${T}17.375000${T}24000.00${T}0${T}NULL" "S29 banda tres meses base"
espera S29R6 "APLICA${T}NULL${T}ESTANDAR${T}13.375000${T}10.375000${T}18.375000${T}24000.00${T}0${T}NULL" "S29 banda seis meses incrementada"
espera S29R12 "APLICA${T}NULL${T}ESTANDAR${T}15.375000${T}12.375000${T}20.375000${T}24000.00${T}0${T}NULL" "S29 banda doce meses incrementada"
espera S29BAJA "NO_APLICA${T}EL CLIENTE NO APLICA PARA ESA TASA; USE LA RECOMENDADA O PRUEBE OTRA DENTRO DE LA BANDA.${T}ESTANDAR${T}13.375000${T}10.375000${T}18.375000${T}24000.00${T}0${T}NULL" "S29 rechaza bajo el minimo incrementado"
espera S29CERO "APLICA${T}NULL${T}ESTANDAR${T}12.375000${T}9.375000${T}17.375000${T}24000.00${T}0${T}NULL" "S29 incremento cero conserva banda anterior"
espera S29TOPE "APLICA${T}NULL${T}ESTANDAR${T}999.999999${T}999.999999${T}999.999999${T}24000.00${T}0${T}NULL" "S29 el incremento se topa en 999.999999 sin desbordar"
espera_sin_id F1 "00277700009${T}ZZ CRA CLIENTE FIAR${T}820.66${T}100000.00${T}21.000000${T}12${T}8813.51${T}8500.00${T}NULL${T}ESTANDAR${T}60000.00${T}100000.00${T}MANUAL${T}FIXTURE ALTA: TOPE GENERAL" "S27 capital por capacidad 8813.51 se redondea hacia abajo a 8500.00"
espera_sin_id F2 "00277700009${T}ZZ CRA CLIENTE FIAR${T}300000.00${T}100000.00${T}21.000000${T}12${T}3221864.90${T}100000.00${T}NULL${T}ESTANDAR${T}60000.00${T}100000.00${T}MANUAL${T}FIXTURE ALTA: TOPE GENERAL" "S27 con ingreso alto manda el limite por cliente"
espera_sin_id F40 "00277700009${T}ZZ CRA CLIENTE FIAR${T}NULL${T}NULL${T}NULL${T}12${T}NULL${T}NULL${T}EL CLIENTE TIENE MENOS DE 6 MESES EN SU EMPLEO ACTUAL: NO CALIFICA PARA VENTA FIADA.${T}NULL${T}NULL${T}NULL${T}NULL${T}NULL" "S40 sin antiguedad suficiente no hay monto"
espera_sin_id F3 "00277700009${T}ZZ CRA CLIENTE FIAR${T}NULL${T}NULL${T}NULL${T}12${T}NULL${T}NULL${T}EL CLIENTE NO TIENE PERFIL DE CREDITO COMPLETO.${T}NULL${T}NULL${T}NULL${T}NULL${T}NULL" "S27 sin perfil no hay monto"
F4="$(fila F4 | cut -f9,10)"
if [ "$F4" = "NULL${T}NO HAY TASA BASE EN LA POLITICA PARA CALCULAR EL MONTO." ]; then echo "OK: S27 sin tasa base no inventa un monto"; else echo "FALLO: S27 sin tasa base (obtenido: $F4)" >&2; fallos=$((fallos + 1)); fi
espera Q1 "OK${T}NULL${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}0" "S19 ejemplo: inicial minima 3,400 y tasa 12.375 %"
espera Q2 "NO_FINANCIABLE${T}LA INICIAL MINIMA ES 3400.00.${T}32000.00${T}3400.00${T}28600.01${T}NULL${T}12${T}0" "S19 un centavo menos de inicial no se financia"
espera Q3 "NO_FINANCIABLE${T}EL PLAZO MAXIMO ES 12 MESES.${T}32000.00${T}3400.00${T}28600.00${T}NULL${T}12${T}0" "S6 el plazo maximo es 12 meses"
espera Q4 "NO_FINANCIABLE${T}EL CLIENTE NECESITA CEDULA PARA COMPRAR FIADO.${T}32000.00${T}NULL${T}28600.00${T}NULL${T}NULL${T}0" "S9 sin cedula no hay fiado"
espera Q5 "OK${T}NULL${T}100000.00${T}20000.00${T}80000.00${T}18.000000${T}12${T}0" "S18 80,000 se aprueba por capacidad y no por el umbral fijo de 70,000"
espera Q6 "NO_FINANCIABLE${T}SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 100000.00).${T}130000.00${T}NULL${T}104000.00${T}NULL${T}NULL${T}0" "S6 el limite de RD\$100,000 por cliente"
espera Q7 "NO_FINANCIABLE${T}LA INICIAL CUBRE TODO EL PRECIO: ES UNA VENTA DE CONTADO.${T}32000.00${T}NULL${T}0.00${T}NULL${T}NULL${T}0" "inicial igual al precio es contado"
espera Q8 "OK${T}NULL${T}32000.00${T}1900.00${T}30100.00${T}18.000000${T}12${T}0" "S19 la promo del producto gana a la de la categoria; sin matriz propia usa la de la politica"
espera Q9 "NO_FINANCIABLE${T}HAY DOS PROMOCIONES VIGENTES DEL MISMO NIVEL PARA ZZ CELULAR; CORRIJA LAS PROMOCIONES.${T}32000.00${T}NULL${T}28600.00${T}NULL${T}NULL${T}0" "S19 dos promos del mismo nivel no se adivinan"
espera Q10 "NO_FINANCIABLE${T}SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 71400.00).${T}100000.00${T}NULL${T}80000.00${T}NULL${T}NULL${T}0" "S6 el limite descuenta la deuda viva (28,600)"
espera Q11 "OK${T}REQUIERE EXCEPCION: EL CLIENTE TIENE CUOTAS VENCIDAS.${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}1" "S18 mora actual requiere excepcion, no bloqueo absoluto"
espera Q12 "OK${T}NULL${T}2000.00${T}400.00${T}1600.00${T}18.000000${T}12${T}0" "S6 vencida hace 4 dias esta dentro de la gracia"
espera Q13 "NO_FINANCIABLE${T}LA CUOTA ESTIMADA (RD\$4940.18) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$4500.00). AUMENTE LA INICIAL O EL PLAZO.${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}0" "S24 el 30% del ingreso menos obligaciones bloquea la cuota"
espera Q14 "NO_FINANCIABLE${T}EL CLIENTE TIENE MENOS DE 6 MESES EN SU EMPLEO ACTUAL: NO CALIFICA PARA VENTA FIADA.${T}32000.00${T}NULL${T}28600.00${T}NULL${T}NULL${T}0" "S40 menos de seis meses no califica"
espera S40T "NO_APLICA${T}EL CLIENTE TIENE MENOS DE 6 MESES EN SU EMPLEO ACTUAL: NO CALIFICA PARA VENTA FIADA.${T}NULL${T}NULL${T}NULL${T}NULL${T}NULL${T}0${T}NULL" "S40 tasa candidata rechazada por antiguedad"
espera S40B "OK${T}NULL${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}0" "S40 exactamente seis meses califica"
espera Q15 "OK${T}NULL${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}0" "S18 la tasa recomendada cabe antes de evaluar candidato"
espera R1 "APLICA${T}NULL${T}ESTANDAR${T}18.000000${T}15.000000${T}23.000000${T}150000.00${T}0${T}NULL" "S18 tasa base menos tres puntos aplica en banda estandar"
espera R2 "APLICA${T}NULL${T}ESTANDAR${T}18.000000${T}15.000000${T}23.000000${T}150000.00${T}0${T}NULL" "S18 tasa base mas cinco puntos aplica en banda estandar"
espera R3 "NO_APLICA${T}EL CLIENTE NO APLICA PARA ESA TASA; USE LA RECOMENDADA O PRUEBE OTRA DENTRO DE LA BANDA.${T}ESTANDAR${T}18.000000${T}15.000000${T}23.000000${T}150000.00${T}0${T}NULL" "S18 no se acepta tasa bajo banda aunque haya gerente"
espera R4 "NO_APLICA${T}EL CLIENTE NO APLICA PARA ESA TASA; USE LA RECOMENDADA O PRUEBE OTRA DENTRO DE LA BANDA.${T}ESTANDAR${T}18.000000${T}15.000000${T}23.000000${T}150000.00${T}0${T}NULL" "S18 no se acepta tasa sobre banda aunque haya gerente"
espera R5 "APLICA${T}NULL${T}ESTANDAR${T}12.375000${T}9.375000${T}17.375000${T}19059.78${T}0${T}NULL" "S35 una cuota a tiempo en contrato activo no da banda favorable"
espera R5LOW "NO_APLICA${T}EL CLIENTE NO APLICA PARA ESA TASA; USE LA RECOMENDADA O PRUEBE OTRA DENTRO DE LA BANDA.${T}ESTANDAR${T}12.375000${T}9.375000${T}17.375000${T}19059.78${T}0${T}NULL" "S35 sin contrato liquidado la tasa B-4 no aplica"
espera R5HIGH "APLICA${T}NULL${T}ESTANDAR${T}12.375000${T}9.375000${T}17.375000${T}19059.78${T}0${T}NULL" "S35 tasa B+2 aplica dentro de la banda estandar"
espera R6 "APLICA${T}NULL${T}ESTANDAR${T}12.375000${T}9.375000${T}17.375000${T}19059.78${T}0${T}NULL" "S18 el historial fuera de 12 meses vuelve a banda estandar"
espera S35F "APLICA${T}NULL${T}FAVORABLE${T}12.375000${T}8.375000${T}14.375000${T}24000.00${T}0${T}NULL" "S35 contrato liquidado todo a tiempo da banda favorable (B-4 aplica)"
espera R7 "APLICA${T}NULL${T}ELEVADO${T}18.000000${T}18.000000${T}23.000000${T}142665.60${T}0${T}NULL" "S18 pago seis dias tarde obtiene banda elevada"
espera R8 "NO_APLICA${T}EL CLIENTE NO APLICA PARA ESA TASA; USE LA RECOMENDADA O PRUEBE OTRA DENTRO DE LA BANDA.${T}ELEVADO${T}18.000000${T}18.000000${T}23.000000${T}142665.60${T}0${T}NULL" "S18 tasa inferior a banda elevada no aplica"
espera R9 "APLICA${T}NULL${T}ELEVADO${T}18.000000${T}18.000000${T}23.000000${T}142665.60${T}0${T}NULL" "S18 tasa maxima elevada B+5 aplica"
espera R10 "NO_APLICA${T}EL CLIENTE NO APLICA PARA ESA TASA; USE LA RECOMENDADA O PRUEBE OTRA DENTRO DE LA BANDA.${T}ELEVADO${T}18.000000${T}18.000000${T}23.000000${T}142665.60${T}0${T}NULL" "S18 tasa sobre banda elevada no aplica"
espera RE1 "NO_APLICA${T}LA CUOTA ESTIMADA (RD\$5011.12) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$5000.00). AUMENTE LA INICIAL O EL PLAZO.${T}ESTANDAR${T}12.375000${T}9.375000${T}17.375000${T}5000.00${T}0${T}NULL" "S24 la cuota candidata sobre capacidad se rechaza"
espera S33Q "OK${T}NULL${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}0" "S33 cotizacion quincenal cabe en capacidad"
espera S33EX "NO_FINANCIABLE${T}LA CUOTA ESTIMADA (RD\$4927.94) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$4900.00). AUMENTE LA INICIAL O EL PLAZO.${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}0" "S33 cotizacion quincenal sobre capacidad"
espera S33BAD "NO_FINANCIABLE${T}LA FRECUENCIA DEBE SER MENSUAL O QUINCENAL.${T}NULL${T}NULL${T}NULL${T}NULL${T}NULL${T}0" "S33 frecuencia invalida"
espera S33M "NO_FINANCIABLE${T}LA CUOTA ESTIMADA (RD\$4940.18) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$4929.00). AUMENTE LA INICIAL O EL PLAZO.${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}0" "S33 cotizacion mensual sin cambios"
espera S33NULL "NO_FINANCIABLE${T}LA CUOTA ESTIMADA (RD\$4940.18) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$4929.00). AUMENTE LA INICIAL O EL PLAZO.${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}0" "S33 frecuencia NULL conserva mensual"
espera S33ZERO "NO_FINANCIABLE${T}LA CUOTA ESTIMADA (RD\$4766.66) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$4500.00). AUMENTE LA INICIAL O EL PLAZO.${T}32000.00${T}3400.00${T}28600.00${T}0.000000${T}12${T}0" "S33 tasa cero redondea antes de duplicar"
espera S33ZC "APLICA${T}NULL${T}ESTANDAR${T}0.000000${T}0.000000${T}5.000000${T}4766.66${T}0${T}NULL" "S33 tasa candidata cero quincenal redondea antes de duplicar"
s34a="$(fila S34A | cut -f7)"; s34b="$(fila S34B | cut -f7)"; s34d="$(fila S34D)"
if [ -n "$s34a" ] && [ -n "$s34d" ] && awk -v a="$s34a" -v b="$s34b" -v d="$s34d" 'BEGIN { exit !(d > 0 && (a - b) - d < 0.005 && d - (a - b) < 0.005) }'; then
    echo "OK: S34 la cuota vencida suma su mora pendiente al mes actual (capacidad $s34a -> $s34b, mora $s34d)"
else
    echo "FALLO: S34 capacidad con cuota vencida (antes $s34a, despues $s34b, mora pendiente $s34d)" >&2; fallos=$((fallos + 1))
fi
espera FM1 "NO_APLICA${T}LA CUOTA ESTIMADA (RD\$4940.18) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$4929.00). AUMENTE LA INICIAL O EL PLAZO.${T}ESTANDAR${T}12.375000${T}9.375000${T}17.375000${T}4929.00${T}0${T}NULL" "S24 evaluacion mensual rechaza cuota sobre capacidad"
espera FQ1 "APLICA${T}NULL${T}ESTANDAR${T}12.375000${T}9.375000${T}17.375000${T}4929.00${T}0${T}NULL" "S18 evaluacion quincenal suma ambas cuotas al mes"
espera F_BAD "##ERROR|ERROR: LA FRECUENCIA DEBE SER MENSUAL O QUINCENAL." "S18 el evaluador rechaza frecuencia invalida"
espera RL1 "APLICA${T}NULL${T}ESTANDAR${T}12.375000${T}9.375000${T}17.375000${T}4900.00${T}0${T}NULL" "S18 la tasa baja se evalua por su cuota candidata"
espera A1 "CLAVE${T}0${T}NULL" "S18 clave erronea del supervisor"
espera A2 "SIN_PERMISO${T}0${T}NULL" "S18 un vendedor no puede autorizar"
espera AM1 "MOTIVO${T}0${T}NULL" "S18 el motivo es obligatorio"
espera AM2 "MOTIVO${T}0${T}NULL" "S18 un motivo en blanco no vale"
espera AP1 "PROPUESTA${T}0${T}NULL" "S18 la autorizacion exige el cliente de la propuesta"
espera AP2 "PROPUESTA${T}0${T}NULL" "S18 la autorizacion exige una frecuencia valida"
espera ATR "PROPUESTA${T}0${T}NULL" "S18 un carrito que no entra en la huella falla cerrado"
printf '%s\n' "$(fila A3)" | grep -qE "^OK${T}0${T}[0-9a-f]{64}$" \
    && echo "OK: S18 el gerente obtiene una autorizacion de 64 caracteres" \
    || { echo "FALLO: autorizacion del gerente (obtenido: $(fila A3))" >&2; fallos=$((fallos + 1)); }
printf '%s\n' "$(fila A4)" | grep -qE "^BLOQUEADO${T}[0-9]+${T}NULL$" \
    && echo "OK: S18 cinco claves erroneas bloquean como en el login" \
    || { echo "FALLO: bloqueo por intentos (obtenido: $(fila A4))" >&2; fallos=$((fallos + 1)); }

printf '%s\n' "$OUT" | grep -E '^(OK|FALLO): ' | grep '^OK: ' || true
n_fallo=$(printf '%s\n' "$OUT" | grep -c '^FALLO: ' || true)
printf '%s\n' "$OUT" | grep '^FALLO: ' >&2 || true
fallos=$((fallos + n_fallo))
if ! printf '%s\n' "$OUT" | grep -qx '##FIN'; then
    echo "FALLO: el script SQL no llego al final (rc=$rc)" >&2
    printf '%s\n' "$OUT" | grep -E '^ERROR' | head -5 >&2
    fallos=$((fallos + 1))
fi

echo
if [ "$fallos" -eq 0 ]; then
    echo "Resultado: todo OK"
    exit 0
fi
echo "Resultado: $fallos fallo(s)"
exit 1
