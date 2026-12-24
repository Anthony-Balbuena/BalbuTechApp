#!/usr/bin/env bash
# Test de abonos, mora, pago anticipado, liquidacion y reversos del credito
# (odd credito-cuotas, T4a: S12, S13, S20, S21; regresiones S10 y contado).
#
# Interfaz publica: CALL a 45_SP_REGISTRAR_ABONO, 45_SP_COTIZAR_CANCELACION,
# 45_SP_REVERSAR_ABONO, 24_SP_REGISTRAR_PAGO, SP_ANULAR_PAGO, SP_ABRIR_TURNO,
# SP_CERRAR_TURNO, SP_CERRAR_TURNO y lectura de VW_CUOTA_SALDO / VW_VENTA_NETA.
#
# Cada rechazo se comprueba con su mensaje exacto y con una foto (snapshot) de
# PAGOS, APLICACIONES_PAGO y CUOTAS antes y despues: nada cambia.
#
# Todo corre en UNA transaccion que se revierte al final: no deja datos.
# Solo BALBU_TECH_TEST o BALBU_TECH_TEST_LAB (guarda abajo). Uso:
#   DB_NAME=BALBU_TECH_TEST_LAB DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... \
#     bash db/test-credito-abonos.sh
set -u

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO correr este test contra $DB_NAME. Usa BALBU_TECH_TEST o BALBU_TECH_TEST_LAB." >&2; exit 2 ;;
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
# ok "<descripcion>": el ultimo try no fallo.
ok() { chk "@err IS NULL" "$1"; }
# snap <venta> <financiamiento>: foto de lo que un rechazo no debe tocar.
snap() {
    printf "(SELECT CONCAT((SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA = %s), '|', (SELECT COUNT(*) FROM APLICACIONES_PAGO WHERE ID_CUOTA IN (SELECT ID_CUOTA FROM CUOTAS WHERE ID_FINANCIAMIENTO = %s)), '|', (SELECT GROUP_CONCAT(CONCAT(NUMERO, ':', ESTADO, ':', CAPITAL, ':', INTERES) ORDER BY NUMERO) FROM CUOTAS WHERE ID_FINANCIAMIENTO = %s), '|', (SELECT IFNULL(SUM(MONTO), 0) FROM PAGOS WHERE ID_VENTA = %s)))" "$1" "$2" "$2" "$1"
}
# contrato <n>: venta de 30,000 (celular exento), inicial 6,000 por caja y
# contrato 12 % a 6 meses (capital 24,000) con el calendario de C1.
contrato() {
    local n="$1"
    cat <<SQL
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @c$n, 0.00, 'ZZCAB-V$n', NOW())//
SET @v$n = LAST_INSERT_ID()//
CALL SP_AGREGAR_DETALLE_VENTA(@v$n, @prod, 1, @emp_v, 0.00)//
CALL 24_SP_REGISTRAR_PAGO(@v$n, @met, 6000.00, @emp_v, 6000.00, UUID())//
SET @err = NULL//
BEGIN NOT ATOMIC DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
  CALL 45_SP_CREAR_FINANCIAMIENTO(@v$n, 6000.00, 6, 'MENSUAL', 12.000000, @cal, NULL, @emp_v, 0); END//
SET @f$n = (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = @v$n)//
SQL
}
# S18: perfil elegible para que estos casos ejerciten abonos, no rechazo por perfil.
perfil() {
    printf 'INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA) VALUES (@c%s, 20000.00, DATE_SUB(CURDATE(), INTERVAL 12 MONTH), @emp_v)//\n' "$1"
}

SQL=$(cat <<'SQL'
DELIMITER //
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci//
START TRANSACTION//

-- ---------- Datos (se revierten al final) ----------
INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZCAB CATEGORIA')//
SET @cat = LAST_INSERT_ID()//
INSERT INTO MARCAS (NOMBRE) VALUES ('ZZCAB MARCA')//
SET @mar = LAST_INSERT_ID()//
INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION)
VALUES ('ZZCAB PROVEEDOR', '8097780001', 'zzcab-prov@test.local', 'TEST')//
SET @prov = LAST_INSERT_ID()//
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZ CAB PRODUCTO', 'test abonos credito', 30000.00, 'ZZCAB-PROD', @mar, @cat, @prov)//
SET @prod = LAST_INSERT_ID()//
UPDATE PRODUCTOS SET EXENTO_ITBIS = 1 WHERE ID_PRODUCTO = @prod//
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES (@prod, 500, 1, 'ZZCAB')//

CALL SP_INSERTAR_EMPLEADO('ZZ CAB VENDEDOR', '00199900001', 'VENDEDOR', 15000.00, '8097780011', 'zzcab-vend@test.local', NULL)//
SET @emp_v = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00199900001')//
CALL SP_INSERTAR_EMPLEADO('ZZ CAB GERENTE', '00199900002', 'GERENTE', 40000.00, '8097780012', 'zzcab-ger@test.local', NULL)//
SET @emp_g = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00199900002')//
CALL SP_INSERTAR_EMPLEADO('ZZ CAB CONTADOR', '00199900003', 'CONTABILIDAD', 20000.00, '8097780013', 'zzcab-cont@test.local', NULL)//
SET @emp_c = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00199900003')//
INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL) VALUES
    ('zzcab_vend', 'x', @emp_v, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'VENDEDOR')),
    ('zzcab_ger', 'x', @emp_g, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'GERENTE')),
    ('zzcab_cont', 'x', @emp_c, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'CONTABILIDAD'))//

INSERT INTO METODOS_PAGO (NOMBRE) VALUES ('ZZCAB EFECTIVO')//
SET @met = LAST_INSERT_ID()//

-- Matriz de tasas de la politica: 12 % para cualquier plazo e inicial.
SET @pol = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1)//
DELETE FROM TASAS_CREDITO WHERE ID_POLITICA = @pol//
INSERT INTO TASAS_CREDITO (ID_POLITICA, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
VALUES (@pol, 1, 13, 0, NULL, 12)//

-- Calendario de C1 (capital 24,000; 12 % anual; 6 mensuales). Vencimientos desde hoy.
SET @cal = JSON_ARRAY(
    JSON_OBJECT('numero', 1, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 1 MONTH), 'capital', 3901.16, 'interes', 240.00),
    JSON_OBJECT('numero', 2, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 2 MONTH), 'capital', 3940.17, 'interes', 200.99),
    JSON_OBJECT('numero', 3, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 3 MONTH), 'capital', 3979.57, 'interes', 161.59),
    JSON_OBJECT('numero', 4, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 4 MONTH), 'capital', 4019.37, 'interes', 121.79),
    JSON_OBJECT('numero', 5, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 5 MONTH), 'capital', 4059.56, 'interes', 81.60),
    JSON_OBJECT('numero', 6, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 6 MONTH), 'capital', 4100.17, 'interes', 41.00))//

-- Cajas: T1 queda abierta todo el test; T2 se cierra a mitad (caja cerrada).
CALL SP_ABRIR_TURNO('ZZCAB-CAJA-1', @emp_v, 0.00)//
SET @t1 = (SELECT ID_TURNO FROM TURNO_CAJA WHERE CAJA = 'ZZCAB-CAJA-1' AND ESTADO = 'ABIERTO')//
CALL SP_ABRIR_TURNO('ZZCAB-CAJA-2', @emp_v, 0.00)//
SET @t2 = (SELECT ID_TURNO FROM TURNO_CAJA WHERE CAJA = 'ZZCAB-CAJA-2' AND ESTADO = 'ABIERTO')//

CALL SP_INSERTAR_CLIENTES('ZZ CAB CLIENTE 1', '8097780021', 'zzcab-cli1@test.local', NULL, '00288800001')//
SET @c1 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800001')//
CALL SP_INSERTAR_CLIENTES('ZZ CAB CLIENTE 2', '8097780022', 'zzcab-cli2@test.local', NULL, '00288800002')//
SET @c2 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800002')//
CALL SP_INSERTAR_CLIENTES('ZZ CAB CLIENTE 3', '8097780023', 'zzcab-cli3@test.local', NULL, '00288800003')//
SET @c3 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800003')//
CALL SP_INSERTAR_CLIENTES('ZZ CAB CLIENTE 4', '8097780024', 'zzcab-cli4@test.local', NULL, '00288800004')//
SET @c4 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800004')//
CALL SP_INSERTAR_CLIENTES('ZZ CAB CLIENTE 5', '8097780025', 'zzcab-cli5@test.local', NULL, '00288800005')//
SET @c5 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800005')//
CALL SP_INSERTAR_CLIENTES('ZZ CAB CLIENTE 0', '8097780026', 'zzcab-cli0@test.local', NULL, '00288800006')//
SET @c0 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800006')//

-- ---------- Contratos ----------
SQL
)
{
    printf '%s\n' "$SQL"
    for n in 1 2 3 4 5; do perfil "$n"; done
    contrato 1
    contrato 2
    contrato 3
    contrato 4
    contrato 5
    cat <<'SQL'
-- Contado sin contrato (regresion): venta 30,000 de contado.
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @c0, 0.00, 'ZZCAB-V0', NOW())//
SET @v0 = LAST_INSERT_ID()//
CALL SP_AGREGAR_DETALLE_VENTA(@v0, @prod, 1, @emp_v, 0.00)//
SQL

    # ---------- C1: abonos, rechazos, replay y turno cerrado ----------
    chk "(SELECT ESTADO FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f1) = 'ACTIVO'" "S11 contrato C1 creado y activo"
    printf "SET @s1 = %s//\n" "$(snap @v1 @f1)"
    printf "SET @kA = UUID()//\nSET @kB = UUID()//\nSET @kG = UUID()//\nSET @kI = UUID()//\nSET @kM1 = UUID()//\nSET @kM2 = UUID()//\nSET @kM3 = UUID()//\nSET @kE1 = UUID()//\nSET @kE2 = UUID()//\nSET @kQ = UUID()//\nSET @kL = UUID()//\n"
    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 1000.00, @emp_v, @t1, @kA)"
    ok "S12 abono parcial con turno abierto"
    printf "SET @pA = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kA)//\n"
    chk "(SELECT CONCAT(COUNT(*), '|', SUM(CAPITAL_APLICADO), '|', SUM(INTERES_APLICADO)) FROM APLICACIONES_PAGO WHERE ID_PAGO = @pA) = '1|1000.00|0.00'" "S14.2 el abono parcial se aplica todo a capital de la cuota 1"
    chk "(SELECT ESTADO FROM PAGOS WHERE ID_PAGO = @pA) = 'ACTIVO' AND (SELECT ID_TURNO FROM PAGOS WHERE ID_PAGO = @pA) = @t1" "S12 el pago queda ACTIVO y ligado al turno de cobro"
    chk "(SELECT ESTADO FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f1 AND NUMERO = 1) = 'PARCIAL'" "S12 la cuota 1 queda PARCIAL"
    chk "(SELECT SUM(PENDIENTE_TOTAL) FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = @f1) = 23000.00" "S14.2 saldo tras el parcial: 24,000 - 1,000"

    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 500.00, @emp_v, @t2, @kB)"
    ok "S12 segundo abono con la caja 2 (aun abierta)"
    printf "SET @pB = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kB)//\n"
    printf "CALL SP_CERRAR_TURNO(@t2, 0.00, @emp_v)//\n"

    printf "SET @s1b = %s//\n" "$(snap @v1 @f1)"
    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 100.00, @emp_v, @t2, UUID())"
    err "ERROR: NO HAY UN TURNO DE CAJA ABIERTO PARA COBRAR EL ABONO." "S12 turno cerrado: el abono se rechaza"
    chk "$(snap @v1 @f1) = @s1b" "S12 el rechazo por turno cerrado no toca PAGOS, aplicaciones ni cuotas"
    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 100.00, @emp_v, NULL, UUID())"
    err "ERROR: NO HAY UN TURNO DE CAJA ABIERTO PARA COBRAR EL ABONO." "S12 sin turno (NULL) tambien se rechaza"
    chk "$(snap @v1 @f1) = @s1b" "S12 sin turno no cambia nada"

    try "CALL 45_SP_REVERSAR_ABONO(@pB, 'PRUEBA CAJA CERRADA', @emp_g)"
    err "ERROR: EL TURNO DE CAJA DEL ABONO YA ESTA CERRADO; NO SE PUEDE REVERSAR." "S13 reverso con el turno de cobro cerrado se rechaza"
    chk "(SELECT ESTADO FROM PAGOS WHERE ID_PAGO = @pB) = 'ACTIVO'" "S13 el abono de caja cerrada sigue ACTIVO"

    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 100.00, @emp_c, @t1, UUID())"
    err "ERROR: NO TIENE PERMISO CREDITO_COBRAR PARA REGISTRAR ABONOS." "S16 sin CREDITO_COBRAR no se cobra"
    chk "$(snap @v1 @f1) = @s1b" "S16 el rechazo por permiso no cambia nada"

    printf "SET @s1c = %s//\n" "$(snap @v1 @f1)"
    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 22501.00, @emp_v, @t1, UUID())"
    err "ERROR: EL ABONO SUPERA LO QUE DEBE EL CONTRATO." "S12 el excedente se rechaza"
    chk "$(snap @v1 @f1) = @s1c" "S12 el excedente no deja ni PAGOS ni aplicaciones ni cuotas tocadas"

    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 4500.00, @emp_v, @t1, @kG)"
    ok "S14.2 abono que cubre el resto de la cuota 1 y parte de la 2"
    printf "SET @pG = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kG)//\n"
    chk "(SELECT CONCAT(COUNT(*), '|', SUM(CAPITAL_APLICADO + INTERES_APLICADO + MORA_APLICADA)) FROM APLICACIONES_PAGO WHERE ID_PAGO = @pG) = '2|4500.00'" "S14.2 las aplicaciones suman el importe recibido"
    chk "(SELECT CAPITAL_APLICADO FROM APLICACIONES_PAGO A JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA WHERE A.ID_PAGO = @pG AND C.NUMERO = 2) = 2098.84" "S14.2 el excedente de la cuota 1 pasa a la cuota 2 (FIFO)"
    chk "(SELECT SUM(PENDIENTE_TOTAL) FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = @f1) = 18000.00" "S14.2 saldo correcto tras varias cuotas: 18,000"
    chk "(SELECT ESTADO FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f1 AND NUMERO = 1) = 'PAGADA'" "S21 la cuota 1 queda PAGADA"
    chk "(SELECT INTERES_CONDONADO FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f1 AND NUMERO = 1) = 240.00" "S21 el interes no devengado de la cuota 1 queda condonado y registrado"

    printf "SET @s1d = %s//\n" "$(snap @v1 @f1)"
    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 1000.00, @emp_v, @t1, @kI)"
    ok "S12 abono para probar idempotencia"
    printf "SET @pI = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kI)//\nSET @s1e = %s//\n" "$(snap @v1 @f1)"
    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 1000.00, @emp_v, @t1, @kI)"
    ok "S12 replay con los mismos datos devuelve el pago original"
    chk "(SELECT COUNT(*) FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kI) = 1 AND $(snap @v1 @f1) = @s1e" "S14.4 replay: un unico pago y ninguna fila nueva"
    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 999.00, @emp_v, @t1, @kI)"
    err "ERROR: LA CLAVE DE IDEMPOTENCIA YA SE USO CON OTROS DATOS DE PAGO." "S12 misma clave con otro monto se rechaza"
    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 1000.00, @emp_v, @t1, 'zzzzzzzz-zzzz-zzzz-zzzz-zzzzzzzzzzzz')"
    err "ERROR: LA CLAVE DE IDEMPOTENCIA DEBE SER UN UUID VALIDO." "S12 clave que no es UUID se rechaza"
    chk "(SELECT SUM(PENDIENTE_TOTAL) FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = @f1) = 17000.00" "S14.2 saldo despues de los replays: 17,000"
    printf "SELECT '##RPLA'//\nCALL 45_SP_REGISTRAR_ABONO(@f1, @met, 1000.00, @emp_v, @t1, @kA)//\n"
    chk "(SELECT SALDO_RESTANTE FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kA) = 23000.00 AND (SELECT COUNT(*) FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kA) = 1" "S22 el abono guarda su foto (saldo 23,000 al cobrarlo) y el replay no crea otro pago"

    # ---------- C2: mora (S20) ----------
    chk "(SELECT CONCAT(MORA_PCT, '|', DIAS_GRACIA) FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f2) = '5.00|5'" "S6 el contrato guarda su copia de mora (5 %) y de gracia (5 dias)"
    printf "UPDATE POLITICAS_CREDITO SET MORA_PCT = 10.00, DIAS_GRACIA = 0 WHERE VIGENTE = 1//\n"
    printf "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 3 DAY WHERE ID_FINANCIAMIENTO = @f2 AND NUMERO = 1//\n"
    try "CALL 45_SP_REGISTRAR_ABONO(@f2, @met, 1000.00, @emp_v, @t1, @kM1)"
    ok "S20 pago dentro de los 5 dias de gracia"
    chk "(SELECT CONCAT(MORA_APLICADA, '|', INTERES_APLICADO, '|', CAPITAL_APLICADO) FROM APLICACIONES_PAGO A JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA WHERE P.CLAVE_IDEMPOTENCIA = @kM1 AND C.NUMERO = 1) = '0.00|240.00|760.00'" "S20 dentro de la gracia no hay mora; el interes vencido se cobra completo"
    chk "(SELECT MORA_CARGADA FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f2 AND NUMERO = 1) = 0.00" "S20 sin mora registrada dentro de la gracia"

    printf "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 10 DAY WHERE ID_FINANCIAMIENTO = @f2 AND NUMERO = 1//\n"
    try "CALL 45_SP_REGISTRAR_ABONO(@f2, @met, 500.00, @emp_v, @t1, @kM2)"
    ok "S20 pago pasados los 5 dias de gracia"
    chk "(SELECT CONCAT(MORA_GENERADA, '|', MORA_APLICADA) FROM APLICACIONES_PAGO A JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA WHERE P.CLAVE_IDEMPOTENCIA = @kM2 AND C.NUMERO = 1) = '207.06|207.06'" "S20 mora = 5 % de la cuota (4,141.16) = 207.06, cobrada antes que el capital"
    chk "(SELECT MORA_CARGADA FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f2 AND NUMERO = 1) = 207.06" "S20 la mora queda registrada en la cuota"
    try "CALL 45_SP_REGISTRAR_ABONO(@f2, @met, 100.00, @emp_v, @t1, @kM3)"
    ok "S20 otro pago sobre la misma cuota"
    chk "(SELECT CONCAT(MORA_GENERADA, '|', MORA_APLICADA) FROM APLICACIONES_PAGO A JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA WHERE P.CLAVE_IDEMPOTENCIA = @kM3 AND C.NUMERO = 1) = '0.00|0.00'" "S20 la mora se cobra una sola vez por cuota"
    chk "(SELECT MORA_CARGADA FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f2 AND NUMERO = 1) = 207.06" "S20 la mora registrada no crece en un segundo pago"

    printf "UPDATE POLITICAS_CREDITO SET MORA_PCT = 5.00, DIAS_GRACIA = 5 WHERE VIGENTE = 1//\n"
    chk "(SELECT CONCAT(MORA_PCT, '|', DIAS_GRACIA) FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f2) = '5.00|5'" "S6 la politica cambiada despues de crear el contrato no cambia su copia"

    # ---------- C3: pago anticipado y devengo proporcional (S21) ----------
    printf "UPDATE FINANCIAMIENTOS SET FECHA_INICIO = CURDATE() - INTERVAL 20 DAY WHERE ID_FINANCIAMIENTO = @f3//\n"
    printf "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() + INTERVAL 11 DAY WHERE ID_FINANCIAMIENTO = @f3 AND NUMERO = 1//\n"
    try "CALL 45_SP_REGISTRAR_ABONO(@f3, @met, 200.00, @emp_v, @t1, @kE1)"
    ok "S21 pago en un periodo en curso"
    chk "(SELECT CONCAT(INTERES_APLICADO, '|', CAPITAL_APLICADO) FROM APLICACIONES_PAGO A JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO WHERE P.CLAVE_IDEMPOTENCIA = @kE1) = '154.84|45.16'" "S21 interes proporcional a 20 de 31 dias, half-up: 240 x 20 / 31 = 154.84"
    try "CALL 45_SP_REGISTRAR_ABONO(@f3, @met, 7796.17, @emp_v, @t1, @kE2)"
    ok "S21 pago anticipado que cancela la cuota 1 y la 2"
    chk "(SELECT CONCAT(A1.CAPITAL_APLICADO, '|', A1.INTERES_APLICADO, '|', A2.CAPITAL_APLICADO, '|', A2.INTERES_APLICADO) FROM APLICACIONES_PAGO A1 JOIN CUOTAS C1 ON C1.ID_CUOTA = A1.ID_CUOTA AND C1.NUMERO = 1 JOIN APLICACIONES_PAGO A2 ON A2.ID_PAGO = A1.ID_PAGO JOIN CUOTAS C2 ON C2.ID_CUOTA = A2.ID_CUOTA AND C2.NUMERO = 2 JOIN PAGOS P ON P.ID_PAGO = A1.ID_PAGO WHERE P.CLAVE_IDEMPOTENCIA = @kE2) = '3856.00|0.00|3940.17|0.00'" "S21 cuota futura: interes 0; el capital se aplica completo"
    chk "(SELECT CONCAT(ESTADO, '|', INTERES_CONDONADO) FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f3 AND NUMERO = 1) = 'PAGADA|85.16'" "S21 cuota 1 PAGADA con 85.16 de interes no devengado condonado"
    chk "(SELECT CONCAT(ESTADO, '|', INTERES_CONDONADO) FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f3 AND NUMERO = 2) = 'PAGADA|200.99'" "S21 cuota futura PAGADA con su interes completo condonado"

    # ---------- C4: cotizacion de cancelacion y liquidacion exacta (S12, S21) ----------
    printf "UPDATE FINANCIAMIENTOS SET FECHA_INICIO = CURDATE() - INTERVAL 40 DAY WHERE ID_FINANCIAMIENTO = @f4//\n"
    printf "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 10 DAY WHERE ID_FINANCIAMIENTO = @f4 AND NUMERO = 1//\n"
    printf "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() + INTERVAL 21 DAY WHERE ID_FINANCIAMIENTO = @f4 AND NUMERO = 2//\n"
    printf "SELECT '##Q4'//\nCALL 45_SP_COTIZAR_CANCELACION(@f4)//\n"
    printf "SET @q4 = (SELECT SUM(PENDIENTE_TOTAL) FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = @f4)//\n"
    chk "@q4 = 24511.90" "S21 cancelacion = mora 207.06 + interes devengado 304.84 + capital 24,000"
    try "CALL 45_SP_REGISTRAR_ABONO(@f4, @met, @q4, @emp_v, @t1, @kQ)"
    ok "S12 pago exacto de la cancelacion"
    chk "(SELECT ESTADO FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f4) = 'LIQUIDADO'" "S12 contrato LIQUIDADO al cobrar la ultima cuota"
    chk "(SELECT COUNT(*) FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f4 AND ESTADO <> 'PAGADA') = 0" "S12 todas las cuotas PAGADA"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v4) = 'REALIZADA'" "S12 la venta pasa a REALIZADA al liquidar"
    chk "(SELECT CONCAT(COUNT(*), '|', SUM(MONTO)) FROM BONOS_EMPLEADOS WHERE ID_EMPLEADO = @emp_v AND DESCRIPCION = CONCAT('Comisión por venta #', @v4) AND ESTADO = 'PENDIENTE') = '1|300.00'" "S12 bono del 1 % sobre el subtotal, una sola vez"
    chk "(SELECT SUM(INTERES_CONDONADO) FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f4) = 542.13" "S21 interes condonado total al liquidar: 542.13"

    # ---------- C5: reverso de la liquidacion (S13) ----------
    try "CALL 45_SP_REGISTRAR_ABONO(@f5, @met, 24000.00, @emp_v, @t1, @kL)"
    ok "S12 liquidacion de C5 con un solo abono"
    printf "SET @pL = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kL)//\n"
    chk "(SELECT ESTADO FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f5) = 'LIQUIDADO' AND (SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v5) = 'REALIZADA'" "S12 C5 liquidado y venta REALIZADA"
    printf "SET @sl = %s//\n" "$(snap @v5 @f5)"
    try "CALL 45_SP_REVERSAR_ABONO(@pL, 'MOTIVO DE PRUEBA', @emp_v)"
    err "ERROR: NO TIENE PERMISO CREDITO_REVERSAR PARA ANULAR ABONOS." "S16 el vendedor no puede reversar"
    try "CALL 45_SP_REVERSAR_ABONO(@pL, NULL, @emp_g)"
    err "ERROR: EL REVERSO NECESITA UN MOTIVO." "S13 el reverso exige motivo (NULL)"
    try "CALL 45_SP_REVERSAR_ABONO(@pL, '   ', @emp_g)"
    err "ERROR: EL REVERSO NECESITA UN MOTIVO." "S13 el reverso exige motivo (en blanco)"
    chk "$(snap @v5 @f5) = @sl" "S13 los rechazos del reverso no cambian nada"
    chk "(SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @v5) AND ESTADO = 'PENDIENTE') = 1 AND (SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @v5) AND ESTADO = 'PAGADO') = 0" "T4c antes del reverso existe un bono PENDIENTE y ninguno PAGADO"
    printf "SELECT '##MSGPEND'//\n"
    try "CALL 45_SP_REVERSAR_ABONO(@pL, 'ERROR DE COBRO', @emp_g)"
    ok "S13 reverso autorizado por el gerente con turno abierto"
    chk "(SELECT CONCAT(ESTADO, '|', ID_EMPLEADO_ANULA, '|', MOTIVO_ANULACION, '|', (FECHA_ANULACION IS NOT NULL)) FROM PAGOS WHERE ID_PAGO = @pL) = CONCAT('ANULADO|', @emp_g, '|ERROR DE COBRO|1')" "S13 el pago queda ANULADO con quien, cuando y motivo"
    chk "(SELECT COUNT(*) FROM APLICACIONES_PAGO WHERE ID_PAGO = @pL) = 6" "S13 el historial de aplicaciones queda intacto"
    chk "(SELECT ESTADO FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f5) = 'ACTIVO'" "S13 LIQUIDADO vuelve a ACTIVO"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v5) = 'EN_PROCESO'" "S13 la venta vuelve a EN_PROCESO"
    chk "CONCAT((SELECT ESTADO FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f5), '|', (SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v5)) = 'ACTIVO|EN_PROCESO'" "T4f-9e reverso de un abono con capital en contrato LIQUIDADO: ACTIVO y EN_PROCESO"
    chk "(SELECT COUNT(*) FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f5 AND ESTADO = 'PENDIENTE' AND INTERES_CONDONADO = 0) = 6" "S13 las cuotas vuelven a PENDIENTE sin interes condonado"
    chk "(SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE ID_EMPLEADO = @emp_v AND DESCRIPCION = CONCAT('Comisión por venta #', @v5)) = 0" "S13 se retira el bono PENDIENTE de la venta reabierta sin dejar otro bono"
    try "CALL 45_SP_REVERSAR_ABONO(@pL, 'OTRA VEZ', @emp_g)"
    err "ERROR: EL ABONO YA ESTA ANULADO." "S13 no se reversa dos veces"

    # ---------- Contrato sin copia de mora: cae a la politica vigente (S6) ----------
    printf "UPDATE FINANCIAMIENTOS SET MORA_PCT = NULL, DIAS_GRACIA = NULL WHERE ID_FINANCIAMIENTO = @f5//\n"
    printf "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 10 DAY WHERE ID_FINANCIAMIENTO = @f5 AND NUMERO = 1//\n"
    printf "UPDATE POLITICAS_CREDITO SET MORA_PCT = 7.00 WHERE VIGENTE = 1//\n"
    chk "(SELECT MORA_TOTAL FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = @f5 AND NUMERO = 1) = 289.88" "S6 contrato sin copia: la mora usa la politica vigente (7 % de 4,141.16 = 289.88)"
    printf "UPDATE POLITICAS_CREDITO SET MORA_PCT = 5.00 WHERE VIGENTE = 1//\n"

    # ---------- R3-001: inicial anulada y vuelta a registrar (S11) ----------
    printf "CALL SP_INSERTAR_CLIENTES('ZZ CAB CLIENTE 6', '8097780027', 'zzcab-cli6@test.local', NULL, '00288800007')//\nSET @c6 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800007')//\n"
    perfil 6
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @c6, 0.00, 'ZZCAB-V6', NOW())//\nSET @v6 = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v6, @prod, 1, @emp_v, 0.00)//\n"
    printf "SET @kI6a = UUID()//\nSET @kI6b = UUID()//\nCALL 24_SP_REGISTRAR_PAGO(@v6, @met, 6000.00, @emp_v, 6000.00, @kI6a)//\nSET @pI6 = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kI6a)//\nCALL SP_ANULAR_PAGO(@pI6, @emp_v)//\n"
    chk "(SELECT ESTADO FROM PAGOS WHERE ID_PAGO = @pI6) = 'ANULADO'" "R3-001 la inicial anulada queda ANULADO antes de volver a registrarla"
    try "CALL 24_SP_REGISTRAR_PAGO(@v6, @met, 6000.00, @emp_v, 6000.00, @kI6b)"
    ok "R3-001 la inicial se vuelve a registrar despues de anular la primera"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v6, 6000.00, 6, 'MENSUAL', 12.000000, @cal, NULL, @emp_v, 0)"
    ok "R3-001 con la inicial anulada no bloquea el alta del contrato"
    chk "(SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v6 AND ESTADO = 'ACTIVO') = 1" "R3-001 el contrato existe: la inicial cuenta solo los pagos ACTIVO"

    # ---------- R3-002: replay del abono que liquido el contrato (S12, receipt) ----------
    printf "CALL SP_INSERTAR_CLIENTES('ZZ CAB CLIENTE 7', '8097780028', 'zzcab-cli7@test.local', NULL, '00288800008')//\nSET @c7 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800008')//\n"
    perfil 7
    printf "%s\n" "$(contrato 7)"
    chk "@err IS NULL AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v7) = 1" "R3-002 contrato 7 (base para el liquidado)"
    printf "SET @kLq = UUID()//\nSET @nLq = (SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA = @v7)//\n"
    try "CALL 45_SP_REGISTRAR_ABONO(@f7, @met, 24000.00, @emp_v, @t1, @kLq)"
    ok "R3-002 el abono que liquida el contrato (24,000 = todo lo que debe)"
    chk "(SELECT CONCAT(ESTADO, '|', (SELECT COUNT(*) FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f7 AND ESTADO <> 'PAGADA')) FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f7) = 'LIQUIDADO|0'" "R3-002 el contrato queda LIQUIDADO"
    printf "SET @pLq = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kLq)//\n"
    printf "SELECT '##IDLQ'//\nSELECT @pLq//\nSELECT '##RLQ'//\nCALL 45_SP_REGISTRAR_ABONO(@f7, @met, 24000.00, @emp_v, @t1, @kLq)//\n"
    chk "(SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA = @v7) = @nLq + 1 AND (SELECT COUNT(*) FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kLq) = 1" "R3-002 el replay no inserta pago ni aplicaciones (un solo pago por clave)"
    chk "(SELECT CONCAT(SALDO_RESTANTE, '|', CONTRATO_ESTADO_COBRO) FROM PAGOS WHERE ID_PAGO = @pLq) = '0.00|LIQUIDADO'" "S22 la foto del cobro queda guardada: saldo 0.00 y contrato LIQUIDADO"

    # ---------- R3-001 (revision): reverso de un abono que solo cubrio mora e interes ----------
    # Un abono temprano cubre mora + interes de la cuota 1 (vencida y pasada la gracia), un abono
    # posterior paga el resto y liquida el contrato. Al reversar el temprano, todas las cuotas
    # siguen PAGADA: el contrato debe quedar LIQUIDADO y la venta REALIZADA, con su bono.
    printf "CALL SP_INSERTAR_CLIENTES('ZZ CAB CLIENTE 8', '8097780029', 'zzcab-cli8@test.local', NULL, '00288800009')//\nSET @c8 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800009')//\n"
    perfil 8
    printf "%s\n" "$(contrato 8)"
    chk "@err IS NULL AND (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v8) = 1" "R3-001 contrato 8 creado (base del reverso)"
    printf "UPDATE FINANCIAMIENTOS SET FECHA_INICIO = CURDATE() - INTERVAL 40 DAY WHERE ID_FINANCIAMIENTO = @f8//\n"
    printf "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 10 DAY WHERE ID_FINANCIAMIENTO = @f8 AND NUMERO = 1//\n"
    printf "SET @kE8 = UUID()//\nSET @kL8 = UUID()//\n"
    printf "SET @mi8 = (SELECT PENDIENTE_MORA + PENDIENTE_INTERES FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = @f8 AND NUMERO = 1)//\n"
    try "CALL 45_SP_REGISTRAR_ABONO(@f8, @met, @mi8, @emp_v, @t1, @kE8)"
    ok "R3-001 abono temprano: mora 207.06 + interes 240.00 de la cuota 1"
    printf "SET @pE8 = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kE8)//\n"
    chk "(SELECT CONCAT(MORA_APLICADA, '|', INTERES_APLICADO, '|', CAPITAL_APLICADO) FROM APLICACIONES_PAGO A JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA WHERE A.ID_PAGO = @pE8 AND C.NUMERO = 1) = '207.06|240.00|0.00'" "R3-001 el abono temprano solo cubrio mora e interes (capital 0)"
    printf "SET @qL8 = (SELECT SUM(PENDIENTE_TOTAL) FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = @f8)//\n"
    try "CALL 45_SP_REGISTRAR_ABONO(@f8, @met, @qL8, @emp_v, @t1, @kL8)"
    ok "R3-001 abono posterior: paga el resto (todo el capital) y liquida el contrato"
    chk "(SELECT CONCAT(F.ESTADO, '|', V.ESTADO, '|', (SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @v8) AND ESTADO = 'PENDIENTE')) FROM FINANCIAMIENTOS F JOIN VENTAS V ON V.ID_VENTA = F.ID_VENTA WHERE F.ID_FINANCIAMIENTO = @f8) = 'LIQUIDADO|REALIZADA|1'" "R3-001 antes del reverso: LIQUIDADO, REALIZADA y un bono PENDIENTE"
    try "CALL 45_SP_REVERSAR_ABONO(@pE8, 'REVERSO R3-001', @emp_g)"
    ok "R3-001 reverso del abono temprano por el gerente"
    chk "(SELECT CONCAT(ESTADO, '|', ID_EMPLEADO_ANULA, '|', MOTIVO_ANULACION) FROM PAGOS WHERE ID_PAGO = @pE8) = CONCAT('ANULADO|', @emp_g, '|REVERSO R3-001')" "R3-001 el abono temprano queda ANULADO con su rastro"
    chk "(SELECT COUNT(*) FROM APLICACIONES_PAGO WHERE ID_PAGO = @pE8) = 1" "R3-001 la aplicacion del abono anulado queda como historia"
    chk "(SELECT COUNT(*) FROM CUOTAS WHERE ID_FINANCIAMIENTO = @f8 AND ESTADO <> 'PAGADA') = 0" "R3-001 todas las cuotas siguen PAGADA tras el reverso"
    chk "(SELECT ESTADO FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f8) = 'LIQUIDADO'" "R3-001 el contrato sigue LIQUIDADO (no hay nada que cobrar)"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v8) = 'REALIZADA'" "R3-001 la venta sigue REALIZADA"
    chk "(SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @v8) AND ESTADO = 'PENDIENTE') = 1" "R3-001 el bono del 1 % no se retira"
    chk "(SELECT SUM(PENDIENTE_TOTAL) FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = @f8) = 0" "R3-001 no queda saldo: un abono nuevo seria exceso"

    # ---------- Regresion: contado (S10, S12, SP_ANULAR_PAGO) ----------
    printf "SET @kC1 = UUID()//\nSET @kC2 = UUID()//\n"
    try "CALL 24_SP_REGISTRAR_PAGO(@v0, @met, 10000.00, @emp_v, 10000.00, @kC1)"
    ok "regresion: cobro de contado de 10,000 sin contrato"
    try "CALL 24_SP_REGISTRAR_PAGO(@v0, @met, 10000.00, @emp_v, 10000.00, @kC1)"
    ok "regresion: replay del cobro de contado devuelve EXITO"
    chk "(SELECT COUNT(*) FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kC1) = 1" "regresion: el replay de contado no duplica el pago"
    try "CALL 24_SP_REGISTRAR_PAGO(@v0, @met, 10001.00, @emp_v, 10001.00, @kC1)"
    err "ERROR: LA CLAVE DE IDEMPOTENCIA YA SE USO CON OTROS DATOS DE PAGO." "regresion: contado con la misma clave y otros datos se rechaza"
    try "CALL 24_SP_REGISTRAR_PAGO(@v0, @met, 20000.00, @emp_v, 20000.00, @kC2)"
    ok "regresion: segundo cobro de contado que cubre la venta"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v0) = 'REALIZADA'" "regresion: contado cubierto pasa a REALIZADA (sin contrato)"
    printf "SET @pC2 = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kC2)//\n"
    try "CALL SP_ANULAR_PAGO(@pC2, @emp_v)"
    ok "regresion: SP_ANULAR_PAGO de contado"
    chk "(SELECT CONCAT(COUNT(*), '|', ESTADO, '|', ID_EMPLEADO_ANULA) FROM PAGOS WHERE ID_PAGO = @pC2 GROUP BY ESTADO) = CONCAT('1|ANULADO|', @emp_v)" "regresion: SP_ANULAR_PAGO marca ANULADO y no borra el pago"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v0) = 'EN_PROCESO'" "regresion: al anular el contado la venta vuelve a EN_PROCESO"
    chk "(SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @v0) AND ESTADO = 'PENDIENTE') = 0" "regresion: se retira el bono del 1 % al anular el contado"
    chk "(SELECT PAGADO FROM VW_VENTA_NETA WHERE ID_VENTA = @v0) = 10000.00" "S12 los reportes (VW_VENTA_NETA) no cuentan el pago ANULADO"
    try "CALL SP_ANULAR_PAGO(@pC2, @emp_v)"
    err "ERROR: EL PAGO YA ESTA ANULADO." "regresion: no se anula dos veces"
    # Regresion: cancelar venta y cuadre de turno con pagos ANULADO (touched: SP_CANCELAR_VENTA,
    # SP_CERRAR_TURNO, VISTA_RESUMEN_PAGOS).
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @c0, 0.00, 'ZZCAB-VX', NOW())//\nSET @vx = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@vx, @prod, 1, @emp_v, 0.00)//\nSET @kX1 = UUID()//\n"
    try "CALL 24_SP_REGISTRAR_PAGO(@vx, @met, 1000.00, @emp_v, 1000.00, @kX1)"
    ok "regresion: cobro de contado parcial en una venta a cancelar"
    printf "SET @px1 = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kX1)//\n"
    try "CALL SP_CANCELAR_VENTA(@vx, @emp_v)"
    err "ERROR: LA VENTA TIENE PAGOS REGISTRADOS, NO SE PUEDE CANCELAR." "regresion: una venta con pago ACTIVO no se cancela (mensaje de siempre)"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @vx) = 'EN_PROCESO'" "regresion: la venta rechazada sigue EN_PROCESO"
    try "CALL SP_ANULAR_PAGO(@px1, @emp_v)"
    ok "regresion: anular el unico pago de la venta"
    chk "(SELECT ESTADO FROM VISTA_RESUMEN_PAGOS WHERE ID_PAGO = @px1) = 'ANULADO'" "S12 el listado de pagos muestra el pago ANULADO"
    try "CALL SP_CANCELAR_VENTA(@vx, @emp_v)"
    ok "S12 una venta cuyo unico pago esta ANULADO se puede cancelar"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @vx) = 'CANCELADA'" "S12 la venta queda CANCELADA"

    printf "CALL SP_ABRIR_TURNO('ZZCAB-CAJA-3', @emp_v, 0.00)//\nSET @t3 = (SELECT ID_TURNO FROM TURNO_CAJA WHERE CAJA = 'ZZCAB-CAJA-3' AND ESTADO = 'ABIERTO')//\n"
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @c0, 0.00, 'ZZCAB-VT', NOW())//\nSET @vt = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@vt, @prod, 1, @emp_v, 0.00)//\nSET @kT1 = UUID()//\nSET @kT2 = UUID()//\n"
    try "CALL 24_SP_REGISTRAR_PAGO(@vt, @met, 700.00, @emp_v, 700.00, @kT1)"
    try "CALL 24_SP_REGISTRAR_PAGO(@vt, @met, 300.00, @emp_v, 300.00, @kT2)"
    printf "SET @pT2 = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kT2)//\n"
    try "CALL SP_ANULAR_PAGO(@pT2, @emp_v)"
    ok "regresion: anular un cobro de contado dentro de un turno"
    printf "CALL SP_CERRAR_TURNO(@t3, 700.00, @emp_v)//\n"
    chk "(SELECT SALDO_ESPERADO FROM TURNO_CAJA WHERE ID_TURNO = @t3) = (SELECT IFNULL(SUM(MONTO), 0) FROM PAGOS WHERE ESTADO = 'ACTIVO' AND FECHA >= (SELECT FECHA_APERTURA FROM TURNO_CAJA WHERE ID_TURNO = @t3) AND FECHA <= NOW())" "regresion: el cuadre del turno (SALDO_ESPERADO) no cuenta el cobro ANULADO"

    printf "SELECT '##CIERRE'//\nCALL SP_CIERRE_CAJA(CURDATE())//\n"
    printf "SELECT '##CIERREX'//\nSELECT (SELECT IFNULL(SUM(MONTO), 0) FROM PAGOS WHERE FECHA >= CURDATE() AND FECHA < CURDATE() + INTERVAL 1 DAY AND ESTADO = 'ACTIVO')//\n"
    printf "SELECT '##CONTADO_FIADA'//\n"
    printf "SET @s1f = %s//\n" "$(snap @v1 @f1)"
    try "CALL 24_SP_REGISTRAR_PAGO(@v1, @met, 100.00, @emp_v, 100.00, UUID())"
    err "ERROR: LA VENTA ES FIADA; LOS COBROS SE REGISTRAN COMO ABONO A LA CUOTA." "S12 cobro de contado sobre venta fiada se rechaza"
    chk "$(snap @v1 @f1) = @s1f" "S12 el rechazo de contado sobre fiado no cambia PAGOS"
    printf "SET @pIni1 = (SELECT ID_PAGO FROM PAGOS WHERE ID_VENTA = @v1 LIMIT 1)//\n"
    try "CALL SP_ANULAR_PAGO(@pIni1, @emp_v)"
    err "ERROR: LA VENTA ES FIADA; EL PAGO SE REVIERTE CON EL REVERSO DE ABONO." "S13 SP_ANULAR_PAGO no anula la inicial de una venta fiada"
    chk "(SELECT ESTADO FROM PAGOS WHERE ID_PAGO = @pIni1) = 'ACTIVO'" "S13 la inicial de la venta fiada sigue ACTIVA"

    # ---------- T4f: endurecimiento y avisos de la revision de T4a (S12, S13, L22) ----------
    # 9a: abono nuevo sobre contrato LIQUIDADO (no es replay): se rechaza y no escribe.
    printf "SET @kF9a = UUID()//\nSET @s4f = %s//\n" "$(snap @v4 @f4)"
    try "CALL 45_SP_REGISTRAR_ABONO(@f4, @met, 100.00, @emp_v, @t1, @kF9a)"
    err "ERROR: EL CONTRATO NO ESTA ACTIVO." "T4f-9a abono nuevo sobre contrato LIQUIDADO se rechaza"
    chk "$(snap @v4 @f4) = @s4f AND (SELECT COUNT(*) FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kF9a) = 0" "T4f-9a el rechazo por contrato LIQUIDADO no escribe pagos, aplicaciones ni cuotas"

    # 9c: la inicial existe pero esta toda ANULADA: el alta del contrato no la acepta.
    printf "CALL SP_INSERTAR_CLIENTES('ZZ CAB CLIENTE 9', '8097780030', 'zzcab-cli9@test.local', NULL, '00288800010')//\nSET @c9 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00288800010')//\n"
    perfil 9
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @c9, 0.00, 'ZZCAB-V9', NOW())//\nSET @v9 = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@v9, @prod, 1, @emp_v, 0.00)//\n"
    printf "SET @kI9 = UUID()//\nCALL 24_SP_REGISTRAR_PAGO(@v9, @met, 6000.00, @emp_v, 6000.00, @kI9)//\nSET @pI9 = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kI9)//\nCALL SP_ANULAR_PAGO(@pI9, @emp_v)//\n"
    try "CALL 45_SP_CREAR_FINANCIAMIENTO(@v9, 6000.00, 6, 'MENSUAL', 12.000000, @cal, NULL, @emp_v, 0)"
    err "ERROR: EL PAGO INICIAL REGISTRADO NO COINCIDE CON LA INICIAL." "T4f-9c inicial solo anulada: el alta del contrato se rechaza"
    chk "(SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v9) = 0" "T4f-9c no queda contrato con una inicial anulada"

    # 3: UPDATE directo de PAGOS a ANULADO (cobro de contado que cubrio la venta).
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @c0, 0.00, 'ZZCAB-VD', NOW())//\nSET @vd = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@vd, @prod, 1, @emp_v, 0.00)//\n"
    printf "SET @kD1 = UUID()//\nCALL 24_SP_REGISTRAR_PAGO(@vd, @met, 30000.00, @emp_v, 30000.00, @kD1)//\nSET @pD1 = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kD1)//\n"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @vd) = 'REALIZADA' AND (SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @vd) AND ESTADO = 'PENDIENTE') = 1" "T4f-3 contado que cubre la venta: REALIZADA con su bono PENDIENTE"
    try "UPDATE PAGOS SET ESTADO = 'ANULADO', FECHA_ANULACION = NOW(), ID_EMPLEADO_ANULA = @emp_v WHERE ID_PAGO = @pD1"
    ok "T4f-3 UPDATE directo de PAGOS a ANULADO se acepta"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @vd) = 'EN_PROCESO' AND (SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @vd) AND ESTADO = 'PENDIENTE') = 0 AND (SELECT ESTADO FROM PAGOS WHERE ID_PAGO = @pD1) = 'ANULADO'" "T4f-3 el UPDATE directo a ANULADO reabre la venta y retira su bono PENDIENTE"
    try "CALL 24_SP_REGISTRAR_PAGO(@vd, @met, 30000.00, @emp_v, 30000.00, UUID())"
    ok "T4f-10 se vuelve a cubrir la venta reabierta"
    chk "(SELECT CONCAT(ESTADO, '|', (SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @vd))) FROM VENTAS WHERE ID_VENTA = @vd) = 'REALIZADA|1'" "T4f-10 al volver a cubrir la venta se crea un solo bono"

    # 10 (contado): el bono ya fue pagado; anular el cobro avisa y no crea un segundo bono.
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @c0, 0.00, 'ZZCAB-VB', NOW())//\nSET @vb = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@vb, @prod, 1, @emp_v, 0.00)//\n"
    printf "SET @kB1 = UUID()//\nCALL 24_SP_REGISTRAR_PAGO(@vb, @met, 30000.00, @emp_v, 30000.00, @kB1)//\nSET @pB1 = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kB1)//\nSET @bB1 = (SELECT ID_BONO FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @vb) AND ESTADO = 'PENDIENTE')//\nCALL SP_PAGAR_BONO(@bB1)//\n"
    printf "SELECT '##MSGB1'//\nCALL SP_ANULAR_PAGO(@pB1, @emp_v)//\n"
    chk "(SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @vb) = 'EN_PROCESO'" "T4f-10 anular el cobro de contado con bono ya pagado reabre la venta"
    printf "SET @kB2 = UUID()//\n"
    try "CALL 24_SP_REGISTRAR_PAGO(@vb, @met, 30000.00, @emp_v, 30000.00, @kB2)"
    ok "T4f-10 se vuelve a cubrir la venta con bono ya pagado"
    chk "(SELECT CONCAT(ESTADO, '|', (SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @vb)), '|', (SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @vb) AND ESTADO = 'PAGADO')) FROM VENTAS WHERE ID_VENTA = @vb) = 'REALIZADA|1|1'" "T4f-10 la re-liquidacion no crea un segundo bono de una venta con bono ya pagado"

    # 10 (fiado): reverso de la liquidacion con el bono ya pagado; re-liquidar no crea otro bono.
    printf "SET @bF7 = (SELECT ID_BONO FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @v7) AND ESTADO = 'PENDIENTE')//\nCALL SP_PAGAR_BONO(@bF7)//\n"
    chk "(SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE ID_BONO = @bF7 AND ESTADO = 'PAGADO') = 1" "T4c antes del reverso el bono esta PAGADO"
    printf "SELECT '##MSGF7'//\nCALL 45_SP_REVERSAR_ABONO(@pLq, 'REVERSO T4F-10', @emp_g)//\n"
    chk "(SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE ID_BONO = @bF7 AND ESTADO = 'PAGADO') = 1" "T4c el bono PAGADO permanece tras el reverso"
    chk "CONCAT((SELECT ESTADO FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f7), '|', (SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v7)) = 'ACTIVO|EN_PROCESO'" "T4f-10 el reverso de la liquidacion deja el contrato ACTIVO y la venta EN_PROCESO"
    printf "SET @sF7 = (SELECT SUM(PENDIENTE_TOTAL) FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = @f7)//\n"
    try "CALL 45_SP_REGISTRAR_ABONO(@f7, @met, @sF7, @emp_v, @t1, UUID())"
    ok "T4f-10 se vuelve a liquidar el contrato tras el reverso"
    chk "CONCAT((SELECT ESTADO FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = @f7), '|', (SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v7), '|', (SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @v7)), '|', (SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', @v7) AND ESTADO = 'PAGADO')) = 'LIQUIDADO|REALIZADA|1|1'" "T4f-10 la re-liquidacion no inserta un segundo bono para el contrato"

    # 6: identidad del empleado por sesion (FN_USUARIO_SESION, modulo 66). Sin sesion no cambia nada.
    printf "INSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA) VALUES ('ZZCAB-TOKEN-VEND', (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zzcab_vend'), NOW() + INTERVAL 1 HOUR)//\nINSERT INTO SESIONES (TOKEN, ID_USUARIO, EXPIRA) VALUES ('ZZCAB-TOKEN-GER', (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zzcab_ger'), NOW() + INTERVAL 1 HOUR)//\nSET @TOKEN_SESION = 'ZZCAB-TOKEN-VEND'//\nSET @kS1 = UUID()//\nSET @kS1b = UUID()//\nSET @sS1 = %s//\n" "$(snap @v1 @f1)"
    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 100.00, @emp_g, @t1, @kS1)"
    err "ERROR: EL EMPLEADO NO COINCIDE CON LA SESION." "T4f-6 abono con un empleado distinto al de la sesion se rechaza"
    chk "$(snap @v1 @f1) = @sS1 AND (SELECT COUNT(*) FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kS1) = 0" "T4f-6 el rechazo por sesion no escribe pagos ni cuotas"
    try "CALL 45_SP_REGISTRAR_ABONO(@f1, @met, 100.00, @emp_v, @t1, @kS1b)"
    ok "T4f-6 abono con el empleado de la sesion"
    printf "SET @pS2 = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kS1b)//\nSET @TOKEN_SESION = 'ZZCAB-TOKEN-GER'//\n"
    try "CALL 45_SP_REVERSAR_ABONO(@pS2, 'REVERSO SESION', @emp_v)"
    err "ERROR: EL EMPLEADO NO COINCIDE CON LA SESION." "T4f-6 reverso con un empleado distinto al de la sesion se rechaza"
    chk "(SELECT ESTADO FROM PAGOS WHERE ID_PAGO = @pS2) = 'ACTIVO'" "T4f-6 el reverso rechazado no anula el abono"
    try "CALL 45_SP_REVERSAR_ABONO(@pS2, 'REVERSO SESION', @emp_g)"
    ok "T4f-6 reverso con el empleado de la sesion"
    printf "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, @c0, 0.00, 'ZZCAB-VC', NOW())//\nSET @vc = LAST_INSERT_ID()//\nCALL SP_AGREGAR_DETALLE_VENTA(@vc, @prod, 1, @emp_v, 0.00)//\nSET @kC3 = UUID()//\n"
    try "CALL 24_SP_REGISTRAR_PAGO(@vc, @met, 1000.00, @emp_v, 1000.00, @kC3)"
    printf "SET @pC3 = (SELECT ID_PAGO FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = @kC3)//\nSET @TOKEN_SESION = 'ZZCAB-TOKEN-VEND'//\n"
    try "CALL SP_ANULAR_PAGO(@pC3, @emp_g)"
    err "ERROR: EL EMPLEADO NO COINCIDE CON LA SESION." "T4f-6 anular un cobro con un empleado distinto al de la sesion se rechaza"
    chk "(SELECT ESTADO FROM PAGOS WHERE ID_PAGO = @pC3) = 'ACTIVO'" "T4f-6 la anulacion rechazada no toca el cobro"
    try "CALL SP_ANULAR_PAGO(@pC3, @emp_v)"
    ok "T4f-6 anular un cobro con el empleado de la sesion"
    printf "SET @TOKEN_SESION = NULL//\n"

    printf "SELECT '##FIN'//\nROLLBACK//\n"
} > /tmp/test-credito-abonos.$$.sql

OUT=$(MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 \
        --force -N -B --database="$DB_NAME" < /tmp/test-credito-abonos.$$.sql 2>&1)
rc=$?
rm -f /tmp/test-credito-abonos.$$.sql

fallos=0
fila() { printf '%s\n' "$OUT" | awk -v e="##$1" '$0 == e { getline; print; exit }'; }
T=$'\t'
if [ "$(fila Q4)" = "207.06${T}304.84${T}24000.00${T}24511.90" ]; then
    echo "OK: S21 la cotizacion de cancelacion devuelve mora, interes, capital y total"
else
    echo "FALLO: cotizacion de cancelacion (obtenido: $(fila Q4))" >&2
    fallos=$((fallos + 1))
fi
idlq=$(fila IDLQ)
rlq=$(fila RLQ)
rlq_id=$(printf '%s' "$rlq" | awk -F'\t' '{print $2}')
rlq_saldo=$(printf '%s' "$rlq" | awk -F'\t' '{print $6}')
rlq_estado=$(printf '%s' "$rlq" | awk -F'\t' '{print $7}')
if [ -n "$idlq" ] && [ "$rlq_id" = "$idlq" ] && [ "$rlq_saldo" = "0.00" ] && [ "$rlq_estado" = "LIQUIDADO" ]; then
    echo "OK: R3-002 el replay devuelve el pago original ($idlq), saldo 0.00 y contrato LIQUIDADO"
else
    echo "FALLO: R3-002 replay del abono que liquido (id '$rlq_id' vs '$idlq', saldo '$rlq_saldo', estado '$rlq_estado')" >&2
    fallos=$((fallos + 1))
fi
rpla=$(fila RPLA | awk -F'\t' '{print $6}')
if [ "$rpla" = "23000.00" ]; then
    echo "OK: S22 el replay del primer abono devuelve su saldo de entonces (23000.00), no el de hoy"
else
    echo "FALLO: replay del primer abono devolvio SALDO_RESTANTE '$rpla' (se esperaba 23000.00)" >&2
    fallos=$((fallos + 1))
fi
cierre_sp=$(printf '%s\n' "$OUT" | awk '$0 == "##CIERRE" { getline; split($0, c, "\t"); print c[4]; exit }')
cierre_sql=$(fila CIERREX)
if [ -n "$cierre_sp" ] && [ "$cierre_sp" = "$cierre_sql" ]; then
    echo "OK: S12 el cierre de caja (COBRADO) no cuenta pagos ANULADOS ($cierre_sp)"
else
    echo "FALLO: cierre de caja COBRADO (SP: '$cierre_sp', SQL activo: '$cierre_sql')" >&2
    fallos=$((fallos + 1))
fi

msg_b1=$(fila MSGB1)
msg_f7=$(fila MSGF7)
msg_pend=$(fila MSGPEND)
case "$msg_pend" in
    *'AVISO: EL BONO DE LA VENTA YA FUE PAGADO.'*) echo 'FALLO: T4c reverso de bono PENDIENTE advierte incorrectamente que fue pagado' >&2; fallos=$((fallos + 1)) ;;
    *'EXITO'*) echo 'OK: T4c reverso de bono PENDIENTE no advierte bono pagado' ;;
    *) echo "FALLO: T4c falta mensaje exitoso del reverso de bono PENDIENTE (obtenido: $msg_pend)" >&2; fallos=$((fallos + 1)) ;;
esac
case "$msg_b1" in
    *'AVISO: EL BONO DE LA VENTA YA FUE PAGADO.'*) echo 'OK: T4f-10 anular el cobro de contado avisa que el bono ya fue pagado' ;;
    *) echo "FALLO: T4f-10 mensaje de anular el cobro de contado sin aviso del bono pagado (obtenido: $msg_b1)" >&2; fallos=$((fallos + 1)) ;;
esac
case "$msg_f7" in
    *'AVISO: EL BONO DE LA VENTA YA FUE PAGADO.'*) echo 'OK: T4f-10 el reverso de la liquidacion avisa que el bono ya fue pagado' ;;
    *) echo "FALLO: T4f-10 mensaje del reverso sin aviso del bono pagado (obtenido: $msg_f7)" >&2; fallos=$((fallos + 1)) ;;
esac

printf '%s\n' "$OUT" | grep -E '^OK: ' || true
n_fallo=$(printf '%s\n' "$OUT" | grep -c '^FALLO: ' || true)
printf '%s\n' "$OUT" | grep '^FALLO: ' >&2 || true
fallos=$((fallos + n_fallo))
n_sql=$(printf '%s\n' "$OUT" | grep -c '^ERROR' || true)
if [ "$n_sql" -gt 0 ]; then
    echo "FALLO: $n_sql error(es) SQL fuera de las aserciones:" >&2
    printf '%s\n' "$OUT" | grep '^ERROR' | head -10 >&2
    fallos=$((fallos + n_sql))
fi
if ! printf '%s\n' "$OUT" | grep -qx '##FIN'; then
    echo "FALLO: el script SQL no llego al final (rc=$rc)" >&2
    fallos=$((fallos + 1))
fi

echo
if [ "$fallos" -eq 0 ]; then
    echo "Resultado: todo OK"
    exit 0
fi
echo "Resultado: $fallos fallo(s)"
exit 1
