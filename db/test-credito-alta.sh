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
#   - Aprobacion por encima de 70,000: sin clave se rechaza; clave erronea,
#     usuario sin permiso, autorizacion de un solo uso, vencida y bloqueo por
#     intentos.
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
    BALBU_TECH_TEST*) ;;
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
# cot <etiqueta> <lineas json> <cliente> <inicial> <plazo>: deja la fila marcada.
cot() {
    printf "SELECT '##%s'//\nCALL 45_SP_COTIZAR_FINANCIAMIENTO(%s, %s, %s, %s)//\n" "$1" "$2" "$3" "$4" "$5"
}
# aut <etiqueta> <usuario> <credencial>
aut() {
    printf "SELECT '##%s'//\nCALL 45_SP_AUTORIZAR_CREDITO('%s', '%s')//\n" "$1" "$2" "$3"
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
# Calendarios de calculadora_credito (C1) para los contratos del test.
V1="4645.24/294.94 4693.15/247.03 4741.54/198.64 4790.44/149.74 4839.84/100.34 4889.79/50.43"
V2="6134.40/1200.00 6226.42/1107.98 6319.81/1014.59 6414.61/919.79 6510.83/823.57 6608.49/725.91 6707.62/626.78 6808.23/526.17 6910.36/424.04 7014.01/320.39 7119.22/215.18 7226.00/108.39"
V3="4388.81/270.00 4432.70/226.11 4477.03/181.78 4521.80/137.01 4567.01/91.80 4612.65/46.13"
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
INSERT INTO CLIENTES (NOMBRE, TELEFONO, EMAIL) VALUES ('ZZ CRA SIN CEDULA', '8097770023', 'zzcra-cli3@test.local')//
SET @cli_sc = LAST_INSERT_ID()//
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
    chk "(SELECT MONTO_APROBACION FROM POLITICAS_CREDITO WHERE ID_POLITICA = @pol) = 70000.00" "S18 la politica base trae el tope de 70,000"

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
    try "CALL 45_SP_COTIZAR_FINANCIAMIENTO('[{\"producto\": 0, \"monto\": \"10\"}]', @cli, 0, 6)"
    err "ERROR: CADA LINEA NECESITA UN PRODUCTO EXISTENTE Y UN MONTO MAYOR QUE CERO." "cotizar rechaza un producto inexistente"
    try "CALL 45_SP_COTIZAR_FINANCIAMIENTO('no es json', @cli, 0, 6)"
    err "ERROR: LAS LINEAS DEBEN SER UN JSON VALIDO." "cotizar rechaza un JSON invalido"

    # ---------- Venta de contado (regresion de la vista) ----------
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli, 0.00, 'ZZCRA-CONTADO', NOW())//\nSET @vc = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@vc, @CAR, 1, @emp_v, 0.00)//\n"
    chk "(SELECT COUNT(*) FROM VISTA_VENTAS_PENDIENTES_PAGO WHERE ID_VENTA = @vc) = 1" "S10 una venta de contado sin cobrar sigue en pendientes"

    # ---------- Alta: venta del ejemplo ----------
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli, 0.00, 'ZZCRA-V1', NOW())//\nSET @v1 = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v1, @CEL, 1, @emp_v, 0.00)//\nCALL SP_AGREGAR_DETALLE_VENTA(@v1, @CAR, 1, @emp_v, 0.00)//\n"
    printf "SET @ok6 = %s//\n" "$(cuotas $V1)"
    CREAR='CALL 45_SP_CREAR_FINANCIAMIENTO(@v1, 3400, 6, %s, %s, %s, NULL, @emp_v)'
    SIN="(SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1) = 0"
    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@ok6")"
    err "ERROR: EL PAGO INICIAL REGISTRADO NO COINCIDE CON LA INICIAL." "S11 sin la inicial registrada no hay contrato"
    chk "$SIN" "S11 el rechazo no deja contrato"
    printf "CALL 24_SP_REGISTRAR_PAGO(@v1, @met, 3400.00, @emp_v, 3400.00, UUID())//\n"
    try "$(printf "$CREAR" "'MENSUAL'" "12.000000" "@ok6")"
    err "ERROR: LAS CONDICIONES CAMBIARON; VUELVA A COTIZAR." "S19 una tasa distinta a la cotizada se rechaza"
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

    try "$(printf "$CREAR" "'MENSUAL'" "12.375" "@ok6")"
    chk "@err IS NULL" "S11 alta del contrato del ejemplo"
    printf "SET @f1 = (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1)//\n"
    chk "(SELECT CONCAT_WS('|', ESTADO, PRECIO_TOTAL, INICIAL, CAPITAL, TASA_ANUAL, FRECUENCIA, PLAZO_MESES, IFNULL(ID_EMPLEADO_APRUEBA, 'NULL')) FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f1) = 'ACTIVO|32000.00|3400.00|28600.00|12.375000|MENSUAL|6|NULL'" "S19 contrato con tasa ponderada 12.375 y sin aprobacion (28,600 < 70,000)"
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

    # ---------- Aprobacion (S18) ----------
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli2, 0.00, 'ZZCRA-V2', NOW())//\nSET @v2 = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v2, @TV, 1, @emp_v, 0.00)//\nCALL 24_SP_REGISTRAR_PAGO(@v2, @met, 20000.00, @emp_v, 20000.00, UUID())//\n"
    printf "SET @ok12 = %s//\n" "$(cuotas $V2)"
    CREAR2='CALL 45_SP_CREAR_FINANCIAMIENTO(@v2, 20000, 12, '"'MENSUAL'"', 18, @ok12, %s, @emp_v)'
    try "$(printf "$CREAR2" "NULL")"
    err "ERROR: ESTE CREDITO SUPERA EL MONTO DE APROBACION Y REQUIERE LA CLAVE DE UN SUPERVISOR." "S18 80,000 > 70,000 sin clave se rechaza"
    aut A1 zzcra_ger dk-otra
    aut A2 zzcra_vend dk-zzcra
    aut A3 zzcra_ger dk-zzcra
    printf "SET @tok = (SELECT TOKEN FROM AUTORIZACIONES_CREDITO WHERE ID_EMPLEADO = @emp_g ORDER BY FECHA DESC LIMIT 1)//\n"
    printf "SET @t2 = JSON_SET(@ok12, '\$[11].interes', 1)//\n"
    try "$(printf "$CREAR2" "'no-existe'")"
    err "ERROR: LA AUTORIZACION DEL SUPERVISOR NO ES VALIDA, VENCIO O YA SE USO." "S18 una autorizacion inventada no sirve"
    try "$(printf "$CREAR2" "@tok")"
    chk "@err IS NULL" "S18 con la clave del gerente se crea"
    chk "(SELECT ID_EMPLEADO_APRUEBA = @emp_g AND FECHA_APROBACION IS NOT NULL FROM FINANCIAMIENTOS WHERE ID_VENTA = @v2)" "S18 queda registrado quien aprobo"
    chk "(SELECT ID_FINANCIAMIENTO IS NOT NULL FROM AUTORIZACIONES_CREDITO WHERE TOKEN = @tok)" "S18 la autorizacion queda consumida"
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @cli2, 0.00, 'ZZCRA-V3', NOW())//\nSET @v3 = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v3, @CEL, 1, @emp_v, 0.00)//\n"
    printf "SET @lim = (SELECT LIMITE_CLIENTE FROM POLITICAS_CREDITO WHERE ID_POLITICA = @pol)//\nUPDATE POLITICAS_CREDITO SET LIMITE_CLIENTE = 500000, MONTO_APROBACION = 1000 WHERE ID_POLITICA = @pol//\n"
    printf "CALL 24_SP_REGISTRAR_PAGO(@v3, @met, 3000.00, @emp_v, 3000.00, UUID())//\n"
    printf "SET @ok3 = %s//\n" "$(cuotas $V3)"
    CREAR3='CALL 45_SP_CREAR_FINANCIAMIENTO(@v3, 3000, 6, '"'MENSUAL'"', 12, @ok3, %s, @emp_v)'
    try "$(printf "$CREAR3" "@tok")"
    err "ERROR: LA AUTORIZACION DEL SUPERVISOR NO ES VALIDA, VENCIO O YA SE USO." "S18 la autorizacion es de un solo uso"
    printf "INSERT INTO AUTORIZACIONES_CREDITO (TOKEN, ID_USUARIO, ID_EMPLEADO, EXPIRA) VALUES (REPEAT('e', 64), (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zzcra_ger'), @emp_g, NOW() - INTERVAL 1 MINUTE)//\n"
    try "$(printf "$CREAR3" "REPEAT('e', 64)")"
    err "ERROR: LA AUTORIZACION DEL SUPERVISOR NO ES VALIDA, VENCIO O YA SE USO." "S18 una autorizacion vencida no sirve"
    aut A5 zzcra_ger dk-zzcra
    printf "SET @tok2 = (SELECT TOKEN FROM AUTORIZACIONES_CREDITO WHERE ID_EMPLEADO = @emp_g AND ID_FINANCIAMIENTO IS NULL AND EXPIRA > NOW() ORDER BY FECHA DESC LIMIT 1)//\n"
    printf "UPDATE USUARIOS SET ESTADO = 'INACTIVO' WHERE USUARIO = 'zzcra_ger'//\n"
    try "$(printf "$CREAR3" "@tok2")"
    err "ERROR: LA AUTORIZACION DEL SUPERVISOR NO ES VALIDA, VENCIO O YA SE USO." "S18 la clave de un supervisor desactivado despues ya no sirve"
    printf "UPDATE USUARIOS SET ESTADO = 'ACTIVO' WHERE USUARIO = 'zzcra_ger'//\n"
    chk "(SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v3) = 0" "S18 los rechazos no dejan contrato"
    try "$(printf "$CREAR3" "@tok2")"
    chk "@err IS NULL" "S18 con el supervisor activo de nuevo, la misma clave sirve"
    printf "DO SLEEP(1.2)//\n"
    for n in 1 2 3 4 5; do aut "AF$n" zzcra_ger dk-mal; done
    aut A4 zzcra_ger dk-zzcra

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
T=$'\t'
espera Q1 "OK${T}NULL${T}32000.00${T}3400.00${T}28600.00${T}12.375000${T}12${T}0" "S19 ejemplo: inicial minima 3,400 y tasa 12.375 %"
espera Q2 "NO_FINANCIABLE${T}LA INICIAL MINIMA ES 3400.00.${T}32000.00${T}3400.00${T}28600.01${T}NULL${T}12${T}0" "S19 un centavo menos de inicial no se financia"
espera Q3 "NO_FINANCIABLE${T}EL PLAZO MAXIMO ES 12 MESES.${T}32000.00${T}3400.00${T}28600.00${T}NULL${T}12${T}0" "S6 el plazo maximo es 12 meses"
espera Q4 "NO_FINANCIABLE${T}EL CLIENTE NECESITA CEDULA PARA COMPRAR FIADO.${T}32000.00${T}NULL${T}28600.00${T}NULL${T}NULL${T}0" "S9 sin cedula no hay fiado"
espera Q5 "OK${T}NULL${T}100000.00${T}20000.00${T}80000.00${T}18.000000${T}12${T}1" "S18 80,000 a financiar pide aprobacion"
espera Q6 "NO_FINANCIABLE${T}SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 100000.00).${T}130000.00${T}NULL${T}104000.00${T}NULL${T}NULL${T}0" "S6 el limite de RD\$100,000 por cliente"
espera Q7 "NO_FINANCIABLE${T}LA INICIAL CUBRE TODO EL PRECIO: ES UNA VENTA DE CONTADO.${T}32000.00${T}NULL${T}0.00${T}NULL${T}NULL${T}0" "inicial igual al precio es contado"
espera Q8 "OK${T}NULL${T}32000.00${T}1900.00${T}30100.00${T}18.000000${T}12${T}0" "S19 la promo del producto gana a la de la categoria; sin matriz propia usa la de la politica"
espera Q9 "NO_FINANCIABLE${T}HAY DOS PROMOCIONES VIGENTES DEL MISMO NIVEL PARA ZZ CELULAR; CORRIJA LAS PROMOCIONES.${T}32000.00${T}NULL${T}28600.00${T}NULL${T}NULL${T}0" "S19 dos promos del mismo nivel no se adivinan"
espera Q10 "NO_FINANCIABLE${T}SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 71400.00).${T}100000.00${T}NULL${T}80000.00${T}NULL${T}NULL${T}0" "S6 el limite descuenta la deuda viva (28,600)"
espera Q11 "NO_FINANCIABLE${T}EL CLIENTE TIENE CUOTAS VENCIDAS.${T}32000.00${T}NULL${T}28600.00${T}NULL${T}NULL${T}0" "S6 cuota vencida hace 10 dias (gracia 5) bloquea"
espera Q12 "OK${T}NULL${T}2000.00${T}400.00${T}1600.00${T}18.000000${T}12${T}0" "S6 vencida hace 4 dias esta dentro de la gracia"
espera A1 "CLAVE${T}0${T}NULL" "S18 clave erronea del supervisor"
espera A2 "SIN_PERMISO${T}0${T}NULL" "S18 un vendedor no puede autorizar"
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
