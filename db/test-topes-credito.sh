#!/usr/bin/env bash
# Topes de credito por categoria y por cliente (odd topes-credito, T1: S2-S4, S6).
#
# Cubre, por la interfaz publica (45_SP_MONTO_MAXIMO_FIAR, 45_SP_COTIZAR_FINANCIAMIENTO,
# 45_SP_CREAR_FINANCIAMIENTO, 45_SP_FIJAR_TOPE_CREDITO_CLIENTE y CHECKs de POLITICAS_CREDITO):
#   - S2: topes FAVORABLE/ESTANDAR/ELEVADO 100000/60000/30000 y CHECK contra LIMITE_CLIENTE.
#   - S3: tope manual por encima y por debajo de la categoria, techo general, motivo
#     obligatorio, registro de quien/cuando, quitar vuelve a la categoria, CREDITO_POLITICAS.
#   - S4: monto maximo, cotizar y crear dan la misma cifra para el mismo cliente.
#   - S6: el contrato creado antes de los cambios queda identico.
#
# Toda la fixture vive en UNA transaccion que se revierte al final.
# Solo corre contra BALBU_TECH_TEST o BALBU_TECH_TEST_LAB.
# Uso: DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH_TEST_LAB DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... bash db/test-topes-credito.sh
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

# --force: un error esperado o un rol que aun no existe no corta la corrida; cada
# asercion queda en su linea y el resultado sale al final.
M() {
    MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --force \
        --default-character-set=utf8mb4 -N -B --database="$DB_NAME" "$@" 2>&1
}

# Serie de cuotas del calendario de 6 meses (capital/interes exactos de la calculadora)
# para el contrato de ejemplo: celular 30,000 + cargador 2,000, inicial 3,400, tasa 12.375 %.
CUOTAS_V1=$(
    n=0; out=""
    for par in 4645.24/294.94 4693.15/247.03 4741.54/198.64 4790.44/149.74 4839.84/100.34 4889.79/50.43; do
        n=$((n + 1))
        [ -n "$out" ] && out="$out, "
        out="${out}JSON_OBJECT('numero', $n, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL $n MONTH), 'capital', ${par%/*}, 'interes', ${par#*/})"
    done
    printf 'JSON_ARRAY(%s)' "$out"
)

SQL=$(cat <<'SQL'
DELIMITER //
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci//
START TRANSACTION//

-- ---------- Fixture (se revierte al final) ----------
INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZTT CELULARES')//
SET @cat_cel = LAST_INSERT_ID()//
INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZTT ACCESORIOS')//
SET @cat_acc = LAST_INSERT_ID()//
INSERT INTO MARCAS (NOMBRE) VALUES ('ZZTT MARCA')//
SET @mar = LAST_INSERT_ID()//
INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
VALUES ('ZZTT PROVEEDOR', '8097880001', 'zztt-prov@test.local', 'TEST')//
SET @prov = LAST_INSERT_ID()//
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZTT CELULAR', 'test topes', 30000.00, 'ZZTT-CEL', @mar, @cat_cel, @prov)//
SET @CEL = LAST_INSERT_ID()//
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZTT CARGADOR', 'test topes', 2000.00, 'ZZTT-CAR', @mar, @cat_acc, @prov)//
SET @CAR = LAST_INSERT_ID()//
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZTT TELEVISOR', 'test topes', 100000.00, 'ZZTT-TV', @mar, @cat_acc, @prov)//
SET @TV = LAST_INSERT_ID()//
UPDATE PRODUCTOS SET EXENTO_ITBIS = 1 WHERE ID_PRODUCTO IN (@CEL, @CAR, @TV)//
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION)
VALUES (@CEL, 50, 1, 'ZZTT'), (@CAR, 50, 1, 'ZZTT'), (@TV, 50, 1, 'ZZTT')//

CALL SP_INSERTAR_EMPLEADO('ZZ TT VENDEDOR', '00188800001', 'VENDEDOR', 15000.00, '8097880011', 'zztt-vend@test.local', NULL)//
SET @emp_v = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00188800001')//
BEGIN NOT ATOMIC
    IF NOT EXISTS (SELECT 1 FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO') THEN
        CALL SP_ABRIR_TURNO('ZZ TT CAJA', @emp_v, 0.00);
    END IF;
END//
CALL SP_INSERTAR_EMPLEADO('ZZ TT GERENTE', '00188800002', 'GERENTE', 40000.00, '8097880012', 'zztt-ger@test.local', NULL)//
SET @emp_g = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00188800002')//
SET @pepper = (SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN')//
INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL)
VALUES ('zztt_vend', 'x', @emp_v, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'VENDEDOR')),
       ('zztt_ger', 'x', @emp_g, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'GERENTE'))//
UPDATE USUARIOS SET CLAVE_SERVIDOR = SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zztt'), 256)
 WHERE USUARIO IN ('zztt_vend', 'zztt_ger')//

CALL SP_INSERTAR_CLIENTES('ZZ TT EST', '8097880021', 'zztt-est@test.local', NULL, '00288800001')//
SET @cli_est = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800001')//
CALL SP_INSERTAR_CLIENTES('ZZ TT ELE', '8097880022', 'zztt-ele@test.local', NULL, '00288800002')//
SET @cli_ele = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800002')//
CALL SP_INSERTAR_CLIENTES('ZZ TT FAV', '8097880023', 'zztt-fav@test.local', NULL, '00288800003')//
SET @cli_fav = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800003')//
CALL SP_INSERTAR_CLIENTES('ZZ TT SIN PERFIL', '8097880024', 'zztt-sp@test.local', NULL, '00288800004')//
SET @cli_sp = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800004')//
-- Ingreso alto: la capacidad mensual no es la que limita; manda el tope.
INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA)
VALUES (@cli_est, 500000.00, CURDATE() - INTERVAL 24 MONTH, @emp_v),
       (@cli_ele, 500000.00, CURDATE() - INTERVAL 24 MONTH, @emp_v),
       (@cli_fav, 500000.00, CURDATE() - INTERVAL 24 MONTH, @emp_v)//
INSERT INTO METODOS_PAGO (NOMBRE) VALUES ('ZZTT EFECTIVO')//
SET @met = LAST_INSERT_ID()//
SET @pol = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1)//
DELETE FROM TASAS_CREDITO WHERE ID_POLITICA = @pol//
INSERT INTO TASAS_CREDITO (ID_POLITICA, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
VALUES (@pol, 1, 13, 0, NULL, 18)//
INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT, ID_CATEGORIA)
VALUES ('ZZTT NAVIDAD', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY, 10, @cat_cel)//
SET @promo = LAST_INSERT_ID()//
INSERT INTO TASAS_CREDITO (ID_PROMOCION, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
VALUES (@promo, 1, 13, 0, NULL, 12)//

SET @L_EJ = JSON_ARRAY(JSON_OBJECT('producto', @CEL, 'monto', '30000.00'),
                       JSON_OBJECT('producto', @CAR, 'monto', '2000.00'))//
SET @L_TV100 = JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))//
SET @L_TV250 = JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '250000.00'))//
SET @CUOTAS_V1 = __CUOTAS_V1__//

-- Ventas en proceso (sin contrato) para cotizar y crear.
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp_v, @cli_est, 0.00, 'ZZTT-EST', NOW())//
SET @v_est = LAST_INSERT_ID()//
CALL SP_AGREGAR_DETALLE_VENTA(@v_est, @TV, 1, @emp_v, 0.00)//
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp_v, @cli_ele, 0.00, 'ZZTT-ELE1', NOW())//
SET @v_ele1 = LAST_INSERT_ID()//
CALL SP_AGREGAR_DETALLE_VENTA(@v_ele1, @CEL, 1, @emp_v, 0.00)//
CALL SP_AGREGAR_DETALLE_VENTA(@v_ele1, @CAR, 1, @emp_v, 0.00)//
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp_v, @cli_ele, 0.00, 'ZZTT-ELE2', NOW())//
SET @v_ele2 = LAST_INSERT_ID()//
CALL SP_AGREGAR_DETALLE_VENTA(@v_ele2, @TV, 1, @emp_v, 0.00)//
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp_v, @cli_fav, 0.00, 'ZZTT-FAV1', NOW())//
SET @v_fav1 = LAST_INSERT_ID()//
CALL SP_AGREGAR_DETALLE_VENTA(@v_fav1, @CEL, 1, @emp_v, 0.00)//
CALL SP_AGREGAR_DETALLE_VENTA(@v_fav1, @CAR, 1, @emp_v, 0.00)//

-- Sesion del GERENTE (tiene CREDITO_VENDER y CREDITO_POLITICAS): guarda de las llamadas.
CALL SP_LOGIN_AUTENTICAR('zztt_ger', 'dk-zztt')//
SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zztt_ger')//
SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)//
SET @ID_USUARIO_ACTUAL = @id_u//
SET @ID_EMPLEADO_ACTUAL = @emp_g//
SELECT CONCAT('R|EMP_G|', @emp_g)//

-- ---------- S2: topes de categoria y CHECK contra LIMITE_CLIENTE ----------
SELECT CONCAT('R|SEED|', IFNULL(CONCAT_WS('|', TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO), 'NULL'))
  FROM POLITICAS_CREDITO WHERE VIGENTE = 1//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    UPDATE POLITICAS_CREDITO SET TOPE_FAVORABLE = 100001.00 WHERE VIGENTE = 1;
END//
SELECT CONCAT('E|CK_FAV|', IFNULL(@err, 'NULL'))//
UPDATE POLITICAS_CREDITO SET TOPE_FAVORABLE = 100000.00 WHERE VIGENTE = 1//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    UPDATE POLITICAS_CREDITO SET LIMITE_CLIENTE = 50000.00 WHERE VIGENTE = 1;
END//
SELECT CONCAT('E|CK_LIM|', IFNULL(@err, 'NULL'))//
UPDATE POLITICAS_CREDITO SET LIMITE_CLIENTE = 100000.00 WHERE VIGENTE = 1//
SELECT CONCAT('R|LIM_TRAS|', LIMITE_CLIENTE) FROM POLITICAS_CREDITO WHERE VIGENTE = 1//

-- ---------- S2/S4: ESTANDAR (sin historial): tope 60000 ----------
SELECT 'M|MM_EST'//
CALL 45_SP_MONTO_MAXIMO_FIAR(@cli_est)//
SELECT 'M|Q_EST_OK'//
CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV100, @cli_est, 40000.00, 12, 'MENSUAL')//
SELECT 'M|Q_EST_MAS'//
CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV100, @cli_est, 39999.00, 12, 'MENSUAL')//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_CREAR_FINANCIAMIENTO(@v_est, 39999.00, 12, 'MENSUAL', 18.000000, JSON_ARRAY(), NULL, @emp_v, 0);
END//
SELECT CONCAT('E|CR_EST|', IFNULL(@err, 'NULL'))//
SELECT CONCAT('R|CR_EST_SIN_CONTRATO|', (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_est))//

-- ---------- S3: tope manual (sesion del gerente abierta arriba) ----------

SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli_sp, 20000.00, 'ZZ TT sin perfil');
END//
SELECT CONCAT('E|FIJ_SIN_PERFIL|', IFNULL(@err, 'NULL'))//

SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli_est, 45000.00, 'ZZ TT revision');
END//
SELECT CONCAT('E|FIJ_MAN1|', IFNULL(@err, 'NULL'))//
SELECT CONCAT('R|TOPE_MAN1|', IFNULL(CONCAT_WS('|', TOPE_MANUAL, TOPE_MANUAL_MOTIVO, TOPE_MANUAL_EMPLEADO,
       TOPE_MANUAL_FECHA IS NOT NULL), 'NULL')) FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = @cli_est//
SELECT 'M|MM_MAN1'//
CALL 45_SP_MONTO_MAXIMO_FIAR(@cli_est)//
SELECT 'M|Q_MAN_MAS'//
CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV100, @cli_est, 54999.00, 12, 'MENSUAL')//
SELECT 'M|Q_MAN_OK'//
CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV100, @cli_est, 55000.00, 12, 'MENSUAL')//

-- Por encima de la categoria (90000 <= techo 100000).
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli_est, 90000.00, 'ZZ TT subir');
END//
SELECT CONCAT('E|FIJ_MAN2|', IFNULL(@err, 'NULL'))//
SELECT 'M|MM_MAN2'//
CALL 45_SP_MONTO_MAXIMO_FIAR(@cli_est)//

-- Rechazos: cada uno con su mensaje y sin cambiar el tope vigente (90000, motivo 'ZZ TT subir').
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli_est, 100001.00, 'ZZ TT sobre techo');
END//
SELECT CONCAT('E|FIJ_TECHO|', IFNULL(@err, 'NULL'))//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli_est, 0.00, 'ZZ TT cero');
END//
SELECT CONCAT('E|FIJ_CERO|', IFNULL(@err, 'NULL'))//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli_est, 50000.00, '   ');
END//
SELECT CONCAT('E|FIJ_MOTIVO|', IFNULL(@err, 'NULL'))//
SELECT CONCAT('R|TOPE_MAN_TRAS_RECHAZOS|', IFNULL(CONCAT_WS('|', TOPE_MANUAL, TOPE_MANUAL_MOTIVO), 'NULL'))
  FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = @cli_est//

-- VENDEDOR: tiene CREDITO_VENDER pero no CREDITO_POLITICAS.
CALL SP_LOGIN_AUTENTICAR('zztt_vend', 'dk-zztt')//
SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zztt_vend')//
SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)//
SET @ID_USUARIO_ACTUAL = @id_u//
SET @ID_EMPLEADO_ACTUAL = @emp_v//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli_est, 20000.00, 'ZZ TT vendedor');
END//
SELECT CONCAT('E|FIJ_VEND|', IFNULL(@err, 'NULL'))//
SELECT CONCAT('R|TOPE_MAN_TRAS_VEND|', IFNULL(CONCAT_WS('|', TOPE_MANUAL, TOPE_MANUAL_MOTIVO), 'NULL'))
  FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = @cli_est//
CALL SP_LOGIN_AUTENTICAR('zztt_ger', 'dk-zztt')//
SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zztt_ger')//
SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)//
SET @ID_USUARIO_ACTUAL = @id_u//
SET @ID_EMPLEADO_ACTUAL = @emp_g//

-- Quitar el manual: vuelve a la categoria (60000) y queda registrado quien/motivo del cambio.
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli_est, NULL, 'ZZ TT quitar');
END//
SELECT CONCAT('E|FIJ_QUITAR|', IFNULL(@err, 'NULL'))//
SELECT CONCAT('R|TOPE_QUITADO|', IFNULL(CONCAT_WS('|', IFNULL(TOPE_MANUAL, 'NULL'), TOPE_MANUAL_MOTIVO,
       TOPE_MANUAL_EMPLEADO), 'NULL')) FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = @cli_est//
SELECT 'M|MM_QUITADO'//
CALL 45_SP_MONTO_MAXIMO_FIAR(@cli_est)//

-- L5 (verificador T1): tope manual exactamente igual al techo general (100000) se acepta y se guarda.
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli_est, 100000.00, 'ZZ TT techo exacto');
END//
SELECT CONCAT('E|FIJ_TECHO_EXACTO|', IFNULL(@err, 'NULL'))//
SELECT CONCAT('R|TOPE_TECHO_EXACTO|', IFNULL(CONCAT_WS('|', TOPE_MANUAL, TOPE_MANUAL_MOTIVO), 'NULL'))
  FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = @cli_est//
SELECT 'M|MM_TECHO_EXACTO'//
CALL 45_SP_MONTO_MAXIMO_FIAR(@cli_est)//

-- ---------- S6: contrato de referencia (ESTANDAR, antes de cualquier cambio de tope) ----------
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 24_SP_REGISTRAR_PAGO(@v_ele1, @met, 3400.00, @emp_v, 3400.00, UUID());
END//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_CREAR_FINANCIAMIENTO(@v_ele1, 3400.00, 6, 'MENSUAL', 12.375000, @CUOTAS_V1, NULL, @emp_v, 0);
END//
SELECT CONCAT('E|CR_A|', IFNULL(@err, 'NULL'))//
SET @f_ele = (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_ele1)//
SELECT CONCAT('R|CONTRATO_A|', IFNULL((SELECT CONCAT_WS('|', ESTADO, CAPITAL, TASA_ANUAL)
       FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f_ele), 'NULL'))//
SET @snap_a = (SELECT SHA2(CONCAT_WS('|', ESTADO, PRECIO_TOTAL, INICIAL, CAPITAL, TASA_ANUAL, FRECUENCIA,
               PLAZO_MESES, CONDICIONES), 256) FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f_ele)//

-- ---------- S2/S4: ELEVADO (pago 4 dias tarde, gracia 5): tope 30000 ----------
-- Cuota 1 (4645.24 + 294.94) pagada tarde: deuda 23954.76 -> disponible 6045.24.
SET @cuota1 = (SELECT ID_CUOTA FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f_ele AND NUMERO = 1)//
UPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 10 DAY WHERE ID_CUOTA = @cuota1//
INSERT INTO PAGOS (ID_VENTA, ID_METODO_PAGO, ID_EMPLEADO, MONTO, MONTO_RECIBIDO, CLAVE_IDEMPOTENCIA, FECHA)
VALUES (@v_ele1, @met, @emp_v, 4940.18, 4940.18, UUID(), CURDATE() - INTERVAL 4 DAY)//
SET @p_late = LAST_INSERT_ID()//
INSERT INTO APLICACIONES_PAGO (ID_PAGO, ID_CUOTA, CAPITAL_APLICADO, INTERES_APLICADO)
VALUES (@p_late, @cuota1, 4645.24, 294.94)//
UPDATE CUOTAS SET ESTADO = 'PAGADA' WHERE ID_CUOTA = @cuota1//
SELECT 'M|MM_ELE'//
CALL 45_SP_MONTO_MAXIMO_FIAR(@cli_ele)//
SELECT 'M|Q_ELE_MAS'//
CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV100, @cli_ele, 93953.00, 12, 'MENSUAL')//
SELECT 'M|Q_ELE_OK'//
CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV100, @cli_ele, 93955.00, 12, 'MENSUAL')//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_CREAR_FINANCIAMIENTO(@v_ele2, 93953.00, 12, 'MENSUAL', 18.000000, JSON_ARRAY(), NULL, @emp_v, 0);
END//
SELECT CONCAT('E|CR_ELE|', IFNULL(@err, 'NULL'))//
SELECT CONCAT('R|CR_ELE_SIN_CONTRATO|', (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_ele2))//

-- ---------- S2/S4: FAVORABLE (contrato liquidado a tiempo): tope 100000 ----------
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 24_SP_REGISTRAR_PAGO(@v_fav1, @met, 3400.00, @emp_v, 3400.00, UUID());
END//
SET @err = NULL//
BEGIN NOT ATOMIC
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
    CALL 45_SP_CREAR_FINANCIAMIENTO(@v_fav1, 3400.00, 6, 'MENSUAL', 12.375000, @CUOTAS_V1, NULL, @emp_v, 0);
END//
SELECT CONCAT('E|CR_FAV_A|', IFNULL(@err, 'NULL'))//
SET @f_fav = (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_fav1)//
UPDATE CUOTAS SET VENCIMIENTO = CURDATE() WHERE ID_FINANCIAMIENTO = @f_fav//
INSERT INTO PAGOS (ID_VENTA, ID_METODO_PAGO, ID_EMPLEADO, MONTO, MONTO_RECIBIDO, CLAVE_IDEMPOTENCIA, FECHA)
VALUES (@v_fav1, @met, @emp_v, (SELECT SUM(CAPITAL + INTERES) FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f_fav),
        (SELECT SUM(CAPITAL + INTERES) FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f_fav), UUID(), CURDATE() - INTERVAL 1 DAY)//
SET @p_fav = LAST_INSERT_ID()//
-- Tabla temporal: un trigger de APLICACIONES_PAGO escribe CUOTAS (ERROR 1442 si se lee de ahi).
CREATE TEMPORARY TABLE TMP_TT_FAV AS SELECT ID_CUOTA, CAPITAL, INTERES FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f_fav//
INSERT INTO APLICACIONES_PAGO (ID_PAGO, ID_CUOTA, CAPITAL_APLICADO, INTERES_APLICADO)
SELECT @p_fav, ID_CUOTA, CAPITAL, INTERES FROM TMP_TT_FAV//
DROP TEMPORARY TABLE TMP_TT_FAV//
UPDATE CUOTAS SET ESTADO = 'PAGADA' WHERE ID_FINANCIAMIENTO = @f_fav//
UPDATE FINANCIAMIENTOS SET ESTADO = 'LIQUIDADO' WHERE ID_FINANCIAMIENTO = @f_fav//
SELECT 'M|MM_FAV'//
CALL 45_SP_MONTO_MAXIMO_FIAR(@cli_fav)//
SELECT 'M|Q_FAV_MAS'//
CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV250, @cli_fav, 149999.00, 12, 'MENSUAL')//
SELECT 'M|Q_FAV_OK'//
CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV250, @cli_fav, 150000.00, 12, 'MENSUAL')//

-- ---------- S6: el contrato de referencia no cambio ----------
SELECT CONCAT('R|SNAP_A|', IF((SELECT SHA2(CONCAT_WS('|', ESTADO, PRECIO_TOTAL, INICIAL, CAPITAL, TASA_ANUAL, FRECUENCIA,
       PLAZO_MESES, CONDICIONES), 256) FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f_ele) = @snap_a, 'SAME', 'CHANGED'))//
SELECT CONCAT('R|CONTRATOS_ELE_FAV|', (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_CLIENTE IN (@cli_ele, @cli_fav)))//
SELECT 'R|FIN|1'//
ROLLBACK//
DELIMITER ;
SQL
)
# Los cuotas van como expresion SQL (no como texto de bash), para no mezclar comillas.
SQL="${SQL//__CUOTAS_V1__/$CUOTAS_V1}"

OUT=$(printf '%s\n' "$SQL" | M)
rc=$?
fallos=0

ok() { echo "OK: $1"; }
falla() { echo "FALLO: $1" >&2; fallos=$((fallos + 1)); }
# val <etiqueta>: valor de la linea R|<etiqueta>|valor.
val() { printf '%s\n' "$OUT" | grep -E "^R\|$1\|" | tail -n 1 | sed "s/^R|$1|//"; }
# err <etiqueta>: mensaje de la linea E|<etiqueta>|mensaje (NULL si no hubo error).
err() { printf '%s\n' "$OUT" | grep -E "^E\|$1\|" | tail -n 1 | sed "s/^E|$1|//"; }
# fila <etiqueta> <campos cut>: primera fila con tabs que sigue a M|<etiqueta>, con '|' como separador.
fila() {
    printf '%s\n' "$OUT" | awk -v L="M|$1" '
        $0 == L { p = 1; next }
        /^M\|/ { p = 0 }
        p && index($0, "\t") > 0 { print; exit }' | cut -f"$2" | tr '\t' '|'
}
esperar() { # <descripcion> <obtenido> <esperado>
    if [ "$2" = "$3" ]; then ok "$1"; else falla "$1 (obtenido: ${2:-<vacio>}; esperado: $3)"; fi
}
contiene() { # <descripcion> <obtenido> <fragmento fijo>
    case "$2" in
        *"$3"*) ok "$1" ;;
        *) falla "$1 (obtenido: ${2:-<vacio>}; esperado contener: $3)" ;;
    esac
}

# S2: semilla y CHECK
esperar "S2 semilla de topes 100000 / 60000 / 30000" "$(val SEED)" "100000.00|60000.00|30000.00"
contiene "S2 CHECK rechaza tope FAVORABLE sobre el techo LIMITE_CLIENTE" "$(err CK_FAV)" "CK_POLITICA_TOPE_FAVORABLE"
contiene "S2 CHECK rechaza bajar LIMITE_CLIENTE debajo de un tope de categoria" "$(err CK_LIM)" "CK_POLITICA_TOPE_"
esperar "S2 el rechazo deja LIMITE_CLIENTE en 100000" "$(val LIM_TRAS)" "100000.00"

# S2/S4 ESTANDAR
esperar "S2 ESTANDAR: monto maximo = tope de categoria 60000" "$(fila MM_EST 5,9,10)" "60000.00|60000.00|NULL"
esperar "S4 ESTANDAR: cotizar 60000 de capital pasa el tope" "$(fila Q_EST_OK 1,2)" "OK|NULL"
esperar "S4 ESTANDAR: cotizar 60001 se rechaza con DISPONIBLE 60000" "$(fila Q_EST_MAS 1,2)" \
    "NO_FINANCIABLE|SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 60000.00)."
esperar "S4 ESTANDAR: crear 60001 se rechaza con el mismo DISPONIBLE" "$(err CR_EST)" \
    "ERROR: SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 60000.00)."
esperar "S4 el rechazo de crear no deja contrato" "$(val CR_EST_SIN_CONTRATO)" "0"

# S3 tope manual
esperar "S3 fijar tope de un cliente sin perfil se rechaza" "$(err FIJ_SIN_PERFIL)" \
    "ERROR: EL CLIENTE NO TIENE PERFIL DE CREDITO: GUARDE EL PERFIL ANTES DE FIJAR EL TOPE."
esperar "S3 fijar tope 45000 (debajo de la categoria) con GERENTE" "$(err FIJ_MAN1)" "NULL"
esperar "S3 registra tope, motivo, empleado que fijo y fecha" "$(val TOPE_MAN1)" "45000.00|ZZ TT revision|$(val EMP_G)|1"
esperar "S3 monto maximo usa el tope manual 45000" "$(fila MM_MAN1 5,9,10)" "45000.00|45000.00|NULL"
esperar "S3 cotizar 45001 (sobre el manual) se rechaza con DISPONIBLE 45000" "$(fila Q_MAN_MAS 1,2)" \
    "NO_FINANCIABLE|SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 45000.00)."
esperar "S3 cotizar 45000 con tope manual pasa" "$(fila Q_MAN_OK 1,2)" "OK|NULL"
esperar "S3 tope manual por encima de la categoria (90000) se acepta" "$(err FIJ_MAN2)" "NULL"
esperar "S3 monto maximo usa el tope manual 90000" "$(fila MM_MAN2 5,9,10)" "90000.00|90000.00|NULL"
esperar "S3 tope sobre el techo general: mensaje exacto" "$(err FIJ_TECHO)" \
    "ERROR: EL TOPE MANUAL NO PUEDE SUPERAR EL LIMITE GENERAL DE CREDITO (RD\$100000.00)."
esperar "S3 tope cero: mensaje exacto" "$(err FIJ_CERO)" "ERROR: EL TOPE MANUAL DEBE SER MAYOR QUE CERO."
esperar "S3 motivo vacio: mensaje exacto" "$(err FIJ_MOTIVO)" "ERROR: EL MOTIVO DEL TOPE ES OBLIGATORIO."
esperar "S3 los rechazos no cambian el tope ni el motivo" "$(val TOPE_MAN_TRAS_RECHAZOS)" "90000.00|ZZ TT subir"
esperar "S3 VENDEDOR sin CREDITO_POLITICAS: error exacto del guardia" "$(err FIJ_VEND)" "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S3 el VENDEDOR rechazado no cambia el tope" "$(val TOPE_MAN_TRAS_VEND)" "90000.00|ZZ TT subir"
esperar "S3 quitar el tope manual con motivo" "$(err FIJ_QUITAR)" "NULL"
esperar "S3 quitar deja TOPE_MANUAL vacio y registra quien/motivo del cambio" "$(val TOPE_QUITADO)" "NULL|ZZ TT quitar|$(val EMP_G)"
esperar "S3 sin tope manual vuelve al de categoria (60000)" "$(fila MM_QUITADO 5,9,10)" "60000.00|60000.00|NULL"
esperar "L5 tope manual igual al techo (100000) se acepta" "$(err FIJ_TECHO_EXACTO)" "NULL"
esperar "L5 el tope igual al techo queda guardado con su motivo" "$(val TOPE_TECHO_EXACTO)" "100000.00|ZZ TT techo exacto"
esperar "L5 con tope 100000 el disponible es 100000.00" "$(fila MM_TECHO_EXACTO 5)" "100000.00"

# S2/S4 ELEVADO
esperar "S2 ELEVADO: disponible = tope 30000 menos deuda viva 23954.76" "$(fila MM_ELE 5,9,10)" "6045.24|6000.00|NULL"
esperar "S4 ELEVADO: cotizar 6047 se rechaza con DISPONIBLE 6045.24" "$(fila Q_ELE_MAS 1,2)" \
    "NO_FINANCIABLE|SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 6045.24)."
esperar "S4 ELEVADO: cotizar 6045 pasa" "$(fila Q_ELE_OK 1,2)" "OK|NULL"
esperar "S4 ELEVADO: crear 6047 se rechaza con el mismo DISPONIBLE" "$(err CR_ELE)" \
    "ERROR: SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 6045.24)."
esperar "S4 el rechazo de crear ELEVADO no deja contrato" "$(val CR_ELE_SIN_CONTRATO)" "0"

# S2/S4 FAVORABLE
esperar "S6 el contrato de referencia se crea con el alta actual" "$(err CR_A)" "NULL"
esperar "S6 el alta de la venta FAVORABLE de referencia se crea" "$(err CR_FAV_A)" "NULL"
esperar "S2 FAVORABLE: monto maximo = tope 100000" "$(fila MM_FAV 5,9,10)" "100000.00|100000.00|NULL"
esperar "S4 FAVORABLE: cotizar 100001 se rechaza con DISPONIBLE 100000" "$(fila Q_FAV_MAS 1,2)" \
    "NO_FINANCIABLE|SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 100000.00)."
esperar "S4 FAVORABLE: cotizar 100000 pasa" "$(fila Q_FAV_OK 1,2)" "OK|NULL"

# S6: contratos existentes sin cambios
esperar "S6 el contrato creado antes de los topes no cambia" "$(val SNAP_A)" "SAME"
esperar "S6 la prueba no deja contratos de los rechazos" "$(val CONTRATOS_ELE_FAV)" "2"
esperar "la prueba llego al final y revierte la transaccion" "$(val FIN)" "1"

if [ "$rc" -ne 0 ] && ! printf '%s\n' "$OUT" | grep -qF 'R|FIN|1'; then
    falla "la corrida SQL fallo antes del final (rc=$rc)"
fi
if [ "$fallos" -ne 0 ]; then
    echo "Resultado: $fallos fallo(s)"
    exit 1
fi
echo 'Resultado: todo OK'
