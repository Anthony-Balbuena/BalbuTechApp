#!/usr/bin/env bash
# Promociones de venta T1b: descuento de la promocion en la linea de venta (S1, S2, S5).
#
# Cubre por la interfaz publica (SP_AGREGAR_DETALLE_VENTA_PROMO, SP_AGREGAR_DETALLE_VENTA,
# SP_REGISTRAR_DEVOLUCION):
#   - MONTO: descuento fijo por unidad (S2); SUBTOTAL, ITBIS y ganancia sobre lo cobrado;
#   - PORCENTAJE: % sobre el precio; la linea guarda la promocion usada;
#   - promocion sin descuento (solo credito): la linea la guarda sin descontar;
#   - rechazos (no existe, inactiva, fuera de fecha, no aplica al producto, descuento mayor
#     al precio) con su mensaje y sin agregar lineas;
#   - la venta sin promocion (descuento manual en %) no cambia;
#   - la devolucion reembolsa lo cobrado con el descuento por unidad;
#   - una promocion usada en una venta no se borra;
#   - el selector del carrito devuelve todas las promociones activas/vigentes con descuento aplicables,
#     y excluye las solo credito, futuras, de otro producto o con monto fijo mayor al precio.
# Toda la fixture vive en una transaccion que se revierte al final (ROLLBACK).
# Uso: PERMITIR_BALBU_TECH=1 DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... bash db/test-venta-promocion.sh
set -u
DB_HOST=${DB_HOST:-127.0.0.1}
DB_PORT=${DB_PORT:-3306}
DB_NAME=${DB_NAME:-BALBU_TECH}
if [[ $DB_NAME != BALBU_TECH || ${PERMITIR_BALBU_TECH:-} != 1 ]]; then
    echo 'ERROR: solo BALBU_TECH con PERMITIR_BALBU_TECH=1.' >&2
    exit 2
fi
: "${DB_ADMIN_USER:?Falta DB_ADMIN_USER}" "${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
source "$(dirname "$0")/lib-sesion-prueba.sh" || exit 1
IFS= read -r run_id < /proc/sys/kernel/random/uuid || exit 1
run_id=${run_id//-/}
sesion=$(sesion_prueba_sql "vpro$run_id" GERENTE) || exit 1
tmp=$(mktemp -d) || exit 1
trap 'rm -f "$tmp/stdout" "$tmp/stderr"; rmdir "$tmp"' EXIT

MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
    -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --default-character-set=utf8mb4 \
    -N -B --database="$DB_NAME" >"$tmp/stdout" 2>"$tmp/stderr" <<SQL
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;
START TRANSACTION;
$sesion
INSERT INTO TURNO_CAJA (CAJA, ID_EMPLEADO_APERTURA, MONTO_INICIAL)
SELECT 'ZZ PROMO VENTA', @emp, 0 WHERE NOT EXISTS (SELECT 1 FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO');
DELIMITER //
SET @run = '$run_id'//
SET @cli = (SELECT ID_CLIENTE FROM CLIENTES ORDER BY ID_CLIENTE LIMIT 1)//
SET @prov = (SELECT ID_PROVEEDOR FROM PROVEEDORES ORDER BY ID_PROVEEDOR LIMIT 1)//
SET @metodo = (SELECT ID_METODO_PAGO FROM METODOS_PAGO ORDER BY ID_METODO_PAGO LIMIT 1)//
SET @tasa = (SELECT VALOR + 0 FROM CONFIGURACION WHERE CLAVE = 'ITBIS')//
INSERT INTO MARCAS (NOMBRE) VALUES (CONCAT('ZZ VPRO MAR ', @run))//
SET @mar = LAST_INSERT_ID()//
INSERT INTO CATEGORIAS (NOMBRE) VALUES (CONCAT('ZZ VPRO CAT ', @run))//
SET @cat = LAST_INSERT_ID()//
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES (CONCAT('ZZ VPRO A ', @run), 'test', 1000.00, CONCAT('VA', LEFT(@run, 18)), @mar, @cat, @prov)//
SET @pa = LAST_INSERT_ID()//
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES (CONCAT('ZZ VPRO B ', @run), 'test', 300.00, CONCAT('VB', LEFT(@run, 18)), @mar, @cat, @prov)//
SET @pb = LAST_INSERT_ID()//
UPDATE PRODUCTOS SET P_COMPRA = 400.00 WHERE ID_PRODUCTO = @pa//
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES (@pa, 50, 1, 'ZZ'), (@pb, 50, 1, 'ZZ')//
-- Promociones: se crean con V3 y se activan (salvo la inactiva).
CALL 45_SP_CREAR_PROMOCION_V3(CONCAT('ZZ VPRO MONTO ', @run), CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 1 DAY, NULL, @pa, NULL, NULL, NULL, 'MONTO', 100.00)//
SET @pm = (SELECT MAX(ID_PROMOCION) FROM PROMOCIONES_CREDITO)//
CALL 45_SP_ACTIVAR_PROMOCION(@pm)//
CALL 45_SP_CREAR_PROMOCION_V3(CONCAT('ZZ VPRO PCT ', @run), CURDATE(), CURDATE(), NULL, NULL, NULL, NULL, @mar, 'PORCENTAJE', 10.00)//
SET @pp = (SELECT MAX(ID_PROMOCION) FROM PROMOCIONES_CREDITO)//
CALL 45_SP_ACTIVAR_PROMOCION(@pp)//
CALL 45_SP_CREAR_PROMOCION_V3(CONCAT('ZZ VPRO CREDITO ', @run), CURDATE(), CURDATE(), @cat, NULL, 10.00, 6, NULL, 'NINGUNO', NULL)//
SET @pc = (SELECT MAX(ID_PROMOCION) FROM PROMOCIONES_CREDITO)//
CALL 45_SP_ACTIVAR_PROMOCION(@pc)//
CALL 45_SP_CREAR_PROMOCION_V3(CONCAT('ZZ VPRO GRANDE ', @run), CURDATE(), CURDATE(), NULL, @pb, NULL, NULL, NULL, 'MONTO', 300.01)//
SET @pg = (SELECT MAX(ID_PROMOCION) FROM PROMOCIONES_CREDITO)//
CALL 45_SP_ACTIVAR_PROMOCION(@pg)//
CALL 45_SP_CREAR_PROMOCION_V3(CONCAT('ZZ VPRO INACTIVA ', @run), CURDATE(), CURDATE(), NULL, @pb, NULL, NULL, NULL, 'MONTO', 10.00)//
SET @pi = (SELECT MAX(ID_PROMOCION) FROM PROMOCIONES_CREDITO)//
CALL 45_SP_CREAR_PROMOCION_V3(CONCAT('ZZ VPRO FUTURA ', @run), CURDATE() + INTERVAL 5 DAY, CURDATE() + INTERVAL 9 DAY, NULL, @pa, NULL, NULL, NULL, 'MONTO', 10.00)//
SET @pf = (SELECT MAX(ID_PROMOCION) FROM PROMOCIONES_CREDITO)//
CALL 45_SP_ACTIVAR_PROMOCION(@pf)//
SELECT IF((SELECT COUNT(*) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION IN (@pm, @pp, @pc, @pg, @pf) AND ESTADO = 'ACTIVA') = 5, 'OK: fixtures activas', 'FALLO: fixtures activas')//
-- El selector devuelve las promos de producto/marca aplicables a @pa y deja fuera la promo solo de credito
-- (categoria), la futura y el producto @pb. La unica de @pb tiene un monto mayor que su precio.
SELECT 'SELECTOR_PA_BEGIN'//
CALL 45_SP_LISTAR_PROMOS_VENTA_PRODUCTO(@pa)//
SELECT 'SELECTOR_PA_END'//
SELECT 'SELECTOR_PB_BEGIN'//
CALL 45_SP_LISTAR_PROMOS_VENTA_PRODUCTO(@pb)//
SELECT 'SELECTOR_PB_END'//

-- MONTO por unidad: 3 x (1000 - 100) = 2700.
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp, @cli, 0.00, CONCAT('ZZVM', LEFT(@run, 12)), NOW())//
SET @v1 = LAST_INSERT_ID()//
CALL SP_AGREGAR_DETALLE_VENTA_PROMO(@v1, @pa, 3, @emp, @pm)//
SELECT IF((SELECT ID_PROMOCION = @pm AND DESCUENTO_UNITARIO = 100.00 AND PORCENTAJE_DESCUENTO = 0.00 AND PRECIO_UNITARIO = 1000.00
           AND SUBTOTAL = 2700.00 AND MONTO_ITBIS = ROUND(2700.00 * @tasa / 100, 2) AND MONTO_GANANCIA = 2700.00 - 1200.00
           FROM DETALLES_VENTA WHERE ID_VENTA = @v1 AND ID_PRODUCTO = @pa), 'OK: monto por unidad', 'FALLO: monto por unidad')//
-- La lectura de factura devuelve el descuento fijo como ultima columna.
SELECT 'FACTURA_MONTO_BEGIN'//
CALL SP_VENTA_LINEAS(@v1)//
SELECT 'FACTURA_MONTO_END'//
-- PORCENTAJE (promo de la marca): 2 x 1000 x 90 % = 1800.
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp, @cli, 0.00, CONCAT('ZZVP', LEFT(@run, 12)), NOW())//
SET @v2 = LAST_INSERT_ID()//
CALL SP_AGREGAR_DETALLE_VENTA_PROMO(@v2, @pa, 2, @emp, @pp)//
SELECT IF((SELECT ID_PROMOCION = @pp AND DESCUENTO_UNITARIO = 0.00 AND PORCENTAJE_DESCUENTO = 10.00 AND SUBTOTAL = 1800.00
           AND MONTO_ITBIS = ROUND(1800.00 * @tasa / 100, 2) AND MONTO_GANANCIA = 1800.00 - 800.00
           FROM DETALLES_VENTA WHERE ID_VENTA = @v2 AND ID_PRODUCTO = @pa), 'OK: porcentaje', 'FALLO: porcentaje')//
-- Solo credito (categoria): guarda la promo sin descontar.
CALL SP_AGREGAR_DETALLE_VENTA_PROMO(@v2, @pb, 1, @emp, @pc)//
SELECT IF((SELECT ID_PROMOCION = @pc AND DESCUENTO_UNITARIO = 0.00 AND PORCENTAJE_DESCUENTO = 0.00 AND SUBTOTAL = 300.00
           FROM DETALLES_VENTA WHERE ID_VENTA = @v2 AND ID_PRODUCTO = @pb), 'OK: promo solo credito', 'FALLO: promo solo credito')//
-- Sin promocion: el descuento manual sigue igual.
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp, @cli, 0.00, CONCAT('ZZVS', LEFT(@run, 12)), NOW())//
SET @v3 = LAST_INSERT_ID()//
CALL SP_AGREGAR_DETALLE_VENTA(@v3, @pb, 1, @emp, 5.00)//
SELECT IF((SELECT ID_PROMOCION IS NULL AND DESCUENTO_UNITARIO = 0.00 AND PORCENTAJE_DESCUENTO = 5.00 AND SUBTOTAL = 285.00
           AND MONTO_ITBIS = ROUND(285.00 * @tasa / 100, 2)
           FROM DETALLES_VENTA WHERE ID_VENTA = @v3 AND ID_PRODUCTO = @pb), 'OK: venta sin promocion', 'FALLO: venta sin promocion')//

-- Rechazos: mensaje exacto y ninguna linea nueva.
CREATE TEMPORARY TABLE ZZ_RECHAZOS (N INT, PROD INT, PROMO INT, MSG VARCHAR(200))//
INSERT INTO ZZ_RECHAZOS VALUES
 (1, @pb, 2147483647, 'ERROR: LA PROMOCION NO EXISTE.'),
 (2, @pb, NULL, 'ERROR: LA PROMOCION NO EXISTE.'),
 (3, @pb, @pi, 'ERROR: LA PROMOCION NO ESTA ACTIVA.'),
 (4, @pa, @pf, 'ERROR: LA PROMOCION NO ESTA VIGENTE HOY.'),
 (5, @pb, @pm, 'ERROR: LA PROMOCION NO APLICA A ESTE PRODUCTO.'),
 (6, @pb, @pg, 'ERROR: EL DESCUENTO DE LA PROMOCION SUPERA EL PRECIO DEL PRODUCTO.')//
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp, @cli, 0.00, CONCAT('ZZVR', LEFT(@run, 12)), NOW())//
SET @v4 = LAST_INSERT_ID()//
BEGIN NOT ATOMIC
 DECLARE i INT DEFAULT 1;
 DECLARE v_prod INT; DECLARE v_promo INT; DECLARE v_msg VARCHAR(200);
 WHILE i <= 6 DO
   SELECT PROD, PROMO, MSG INTO v_prod, v_promo, v_msg FROM ZZ_RECHAZOS WHERE N = i;
   SET @lineas = (SELECT COUNT(*) FROM DETALLES_VENTA);
   SET @stock = (SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = v_prod);
   SET @err = NULL;
   BEGIN
     DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
     CALL SP_AGREGAR_DETALLE_VENTA_PROMO(@v4, v_prod, 1, @emp, v_promo);
   END;
   SELECT IF(@err = v_msg AND @lineas = (SELECT COUNT(*) FROM DETALLES_VENTA)
             AND @stock = (SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = v_prod),
             CONCAT('OK: rechazo ', i), CONCAT('FALLO: rechazo ', i, ': ', IFNULL(@err, 'NULL')));
   SET i = i + 1;
 END WHILE;
END//
DROP TEMPORARY TABLE ZZ_RECHAZOS//

-- Devolucion de 1 unidad de la linea con MONTO: reembolsa 900 (lo cobrado), no 1000.
SET @bruto = (SELECT BRUTO_NETO FROM VW_VENTA_NETA WHERE ID_VENTA = @v1)//
SELECT IF(@bruto = ROUND(2700.00 + ROUND(2700.00 * @tasa / 100, 2), 2), 'OK: total de la venta con descuento', CONCAT('FALLO: total de la venta con descuento: ', IFNULL(@bruto, 'NULL')))//
CALL 24_SP_REGISTRAR_PAGO(@v1, @metodo, @bruto, @emp, NULL, UUID())//
SET @d1 = (SELECT ID_DETALLE_VENTA FROM DETALLES_VENTA WHERE ID_VENTA = @v1 AND ID_PRODUCTO = @pa)//
CALL SP_REGISTRAR_DEVOLUCION(@d1, NULL, @emp, 1, 'ZZ test promo', 'BUENO')//
SELECT IF((SELECT SUBTOTAL_REEMBOLSADO = 900.00 AND MONTO_ITBIS_REEMBOLSADO = ROUND(ROUND(2700.00 * @tasa / 100, 2) / 3, 2)
           AND MONTO_GANANCIA_REEMBOLSADA = 500.00
           FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA = @d1 ORDER BY ID_DEVOLUCION DESC LIMIT 1), 'OK: devolucion con monto por unidad', 'FALLO: devolucion con monto por unidad')//
-- Una promocion usada en una venta no se borra (la linea la referencia).
CALL 45_SP_DESACTIVAR_PROMOCION(@pp)//
SET @err = NULL//
BEGIN NOT ATOMIC DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
CALL 45_SP_BORRAR_PROMOCION(@pp); END//
SELECT IF(@err = 'ERROR: LA PROMOCION YA FUE USADA EN UNA VENTA; NO SE PUEDE BORRAR.' AND (SELECT COUNT(*) FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @pp) = 1,
          'OK: usada en venta no se borra', CONCAT('FALLO: usada en venta no se borra: ', IFNULL(@err, 'NULL')))//
DELIMITER ;
ROLLBACK;
SELECT '##FIN';
SQL
rc=$?
out=$(sed -E 's/[0-9a-f]{64}/[TOKEN REDACTADO]/g' "$tmp/stdout")
err=$(<"$tmp/stderr")

fallos=0
check() { if [[ $2 == "$3" ]]; then echo "OK: $1"; else echo "FALLO: $1 (obtenido: ${2:-<vacio>}; esperado: $3)"; fallos=$((fallos + 1)); fi; }
grep -E '^(OK|FALLO): ' <<<"$out"
fallos=$((fallos + $(grep -c '^FALLO: ' <<<"$out")))
check "aserciones SQL" "$(grep -c '^OK: ' <<<"$out")" 14
factura_monto="$(awk '/^FACTURA_MONTO_BEGIN$/ {capturando=1; next} /^FACTURA_MONTO_END$/ {capturando=0} capturando' <<<"$out")"
check "factura devuelve descuento unitario MONTO" "$(awk -F '\t' 'NF == 8 && $8 == "100.00" {n++} END {print n+0}' <<<"$factura_monto")" 1
selector_pa="$(awk '/^SELECTOR_PA_BEGIN$/ {capturando=1; next} /^SELECTOR_PA_END$/ {capturando=0} capturando' <<<"$out")"
selector_pb="$(awk '/^SELECTOR_PB_BEGIN$/ {capturando=1; next} /^SELECTOR_PB_END$/ {capturando=0} capturando' <<<"$out")"
check "selector @pa incluye promo de producto y marca" "$(grep -Ec 'ZZ VPRO (MONTO|PCT) ' <<<"$selector_pa" || true)" 2
check "selector @pa excluye solo credito y futura" "$(grep -Ec 'ZZ VPRO (CREDITO|FUTURA|GRANDE) ' <<<"$selector_pa" || true)" 0
check "selector @pb incluye su promo de marca" "$(grep -Ec 'ZZ VPRO PCT ' <<<"$selector_pb" || true)" 1
check "selector @pb excluye promo de credito y monto excesivo" "$(grep -Ec 'ZZ VPRO (CREDITO|GRANDE|FUTURA) ' <<<"$selector_pb" || true)" 0
check "corrida completa" "$(tail -n1 <<<"$out")" "##FIN"
check "mariadb sin error" "$rc|$err" "0|"
if [[ $fallos -eq 0 ]]; then echo "Resultado: todo OK"; else echo "Resultado: $fallos fallo(s)"; exit 1; fi
