#!/usr/bin/env bash
# Techo de deuda editable (odd techo-credito-editable, T1: S1, S3, S6).
#
# Cubre, por la interfaz publica (CALL), con la politica publicada por los procedimientos de borrador:
#   - S6: con LIMITE_CLIENTE = 100000 el tope, cotizar, crear y "se le puede fiar hasta"
#     dan lo mismo que antes (mismos mensajes exactos, contratos sin cambios).
#   - S1: con LIMITE_CLIENTE = 150000 el techo sube: deuda + capital 120000 dentro del tope
#     manual pasa; por encima de 150000 se rechaza; el tope manual acepta 150000 y rechaza 150001.
#     Con LIMITE_CLIENTE = 80000 el techo baja en cotizar, crear, monto maximo y tope manual.
#     Las categorias no superan LIMITE_CLIENTE (CHECK y validacion del borrador).
#   - Con LIMITE 150000 y TOPE_FAVORABLE 150000 (sin tope manual): FAVORABLE cotiza y crea hasta
#     150000; un cliente con deuda 50000 crea 80000 (total 130000) y no 160000 mas; ESTANDAR se
#     queda en TOPE_ESTANDAR (60000) aunque el limite general sea 150000.
#   - S3: VENDEDOR rechazado por la guarda al editar (sin cambios).
#
# Toda la fixture vive en UNA transaccion que se revierte al final (ROLLBACK): la politica
# "publicada" de estas pruebas tambien se deshace. Sin DDL.
# Solo corre contra BALBU_TECH_TEST o BALBU_TECH_TEST_LAB.
# Uso: DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH_TEST_LAB DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... bash db/test-techo-credito.sh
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
# Snapshot de la politica que cumple $1 (cambia si cambia cualquier campo).
pol_sum()  { printf '%s' "(SELECT SHA2(CONCAT_WS('|', ID_POLITICA, IFNULL(VIGENTE, 'N'), ESTADO, NOMBRE,
    INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, DIAS_GRACIA, REQUIERE_APROBACION, MONTO_APROBACION,
    BLOQUEAR_SI_VENCIDO, MORA_PCT, INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES, TOPE_FAVORABLE,
    TOPE_ESTANDAR, TOPE_ELEVADO, IFNULL(ID_EMPLEADO_CREA, 'N'), IFNULL(ID_EMPLEADO_PUBLICA, 'N'),
    IFNULL(FECHA_PUBLICACION, 'N')), 256) FROM POLITICAS_CREDITO WHERE $1)"; }
# Valor de una columna de la politica o del cliente, como texto (para "sin cambios").
tope_manual() { printf '%s' "(SELECT IFNULL(TOPE_MANUAL, 'NULL') FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE = @cli)"; }

# Deuda viva de @cli: un contrato ACTIVO con una sola cuota pendiente (fixture, se revierte).
deuda() { # <etiqueta> <capital>
    s "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
       VALUES ('EN_PROCESO', @emp_v, @cli, 0.00, 'ZZTC-DEUDA-$1', NOW())"
    s "SET @vd = LAST_INSERT_ID()"
    s "INSERT INTO FINANCIAMIENTOS (ID_VENTA, ID_CLIENTE, ID_POLITICA, PRECIO_TOTAL, INICIAL, CAPITAL, TASA_ANUAL,
       FRECUENCIA, PLAZO_MESES, FECHA_INICIO, ESTADO, CONDICIONES, ID_EMPLEADO_CREA, MORA_PCT, DIAS_GRACIA)
       VALUES (@vd, @cli, @pol, $2, 0.00, $2, 18.000000, 'MENSUAL', 1, CURDATE(), 'ACTIVO', '{}', @emp_v, 5.00, 5)"
    s "SET @fd = LAST_INSERT_ID()"
    s "INSERT INTO CUOTAS (ID_FINANCIAMIENTO, NUMERO, VENCIMIENTO, CAPITAL, INTERES)
       VALUES (@fd, 1, CURDATE() + INTERVAL 30 DAY, $2, 0.00)"
}

# Politica en borrador: crea (o reutiliza), reemplaza sus tasas por una banda completa y edita.
# Argumentos: <etiqueta> y los 10 valores de EDITAR (inicial, plazo, limite, fav, est, ele, gracia, mora, puntos, meses).
borrador() {
    try "$1_CR" "CALL 45_SP_CREAR_BORRADOR_POLITICA()"
    s "SET @draft = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR')"
    s "DELETE FROM TASAS_CREDITO WHERE ID_POLITICA = @draft"
    s "INSERT INTO TASAS_CREDITO (ID_POLITICA, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
       VALUES (@draft, 1, 13, 0, NULL, 18.000000)"
    try "$1_ED" "CALL 45_SP_EDITAR_BORRADOR_POLITICA($2, 30.00)"
}
publicar() { try "$1" "CALL 45_SP_PUBLICAR_BORRADOR_POLITICA()"; }

# Fila de la primera tabla de LEER_*: columna $2 (numero) de la fila con tabs tras el marcador.
fila() { # <etiqueta> <columna>
    printf '%s\n' "$OUT" | awk -v L="M|$1" '
        $0 == L { p = 1; next }
        /^M\|/ { p = 0 }
        p && index($0, "\t") > 0 { print; exit }' | cut -f"$2" | tr '\t' '|'
}

# ---------- Fixture (se revierte al final) ----------
s "INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZTC CELULARES')"
s "SET @cat = LAST_INSERT_ID()"
s "INSERT INTO MARCAS (NOMBRE) VALUES ('ZZTC MARCA')"
s "SET @mar = LAST_INSERT_ID()"
s "INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION) VALUES ('ZZTC PROVEEDOR', '8097990001', 'zztc-prov@test.local', 'TEST')"
s "SET @prov = LAST_INSERT_ID()"
s "INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
   VALUES ('ZZTC TELEVISOR', 'test techo', 100000.00, 'ZZTC-TV', @mar, @cat, @prov)"
s "SET @TV = LAST_INSERT_ID()"
s "UPDATE PRODUCTOS SET EXENTO_ITBIS = 1 WHERE ID_PRODUCTO = @TV"
s "INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES (@TV, 50, 1, 'ZZTC')"
s "CALL SP_INSERTAR_EMPLEADO('ZZ TC VENDEDOR', '00177700001', 'VENDEDOR', 15000.00, '8097990011', 'zztc-ven@test.local', NULL)"
s "SET @emp_v = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00177700001')"
s "CALL SP_INSERTAR_EMPLEADO('ZZ TC GERENTE', '00177700002', 'GERENTE', 40000.00, '8097990012', 'zztc-ger@test.local', NULL)"
s "SET @emp_g = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00177700002')"
s "SET @pepper = (SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN')"
s "INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL, CLAVE_SERVIDOR)
   VALUES ('zztc_ven', 'x', @emp_v, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'VENDEDOR'), SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zztc'), 256)),
          ('zztc_ger', 'x', @emp_g, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'GERENTE'), SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zztc'), 256))"
s "CALL SP_INSERTAR_CLIENTES('ZZ TC CLIENTE', '8097990021', 'zztc-cli@test.local', NULL, '00277700101')"
s "SET @cli = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700101')"
s "INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA)
   VALUES (@cli, 500000.00, CURDATE() - INTERVAL 24 MONTH, @emp_v)"
s "SET @pol = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1)"
s "DELETE FROM TASAS_CREDITO WHERE ID_POLITICA = @pol"
s "INSERT INTO TASAS_CREDITO (ID_POLITICA, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
   VALUES (@pol, 1, 13, 0, NULL, 18.000000)"
s "SET @L_TV = JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '100000.00'))"
s "SET @L_TV250 = JSON_ARRAY(JSON_OBJECT('producto', @TV, 'monto', '250000.00'))"
s "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
   VALUES ('EN_PROCESO', @emp_v, @cli, 0.00, 'ZZTC-VTA', NOW())"
s "SET @v_c1 = LAST_INSERT_ID()"
s "CALL SP_AGREGAR_DETALLE_VENTA(@v_c1, @TV, 1, @emp_v, 0.00)"

# Sesion del GERENTE (CREDITO_VENDER y CREDITO_POLITICAS).
s "CALL SP_LOGIN_AUTENTICAR('zztc_ger', 'dk-zztc')"
s "SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zztc_ger')"
s "SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)"
s "SET @ID_USUARIO_ACTUAL = @id_u"
s "SET @ID_EMPLEADO_ACTUAL = @emp_g"

# ========== FASE A: LIMITE_CLIENTE = 100000 (la politica base): debe quedar igual que hoy (S6) ==========
mk A_MM1
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@cli)"
mk A_COT_SIN_DEUDA
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV, @cli, 40000.00, 12, 'MENSUAL')"
deuda A1 50000.00
mk A_MM2
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@cli)"
mk A_COT_EXCEDE
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV, @cli, 40000.00, 12, 'MENSUAL')"
try A_FIJ_OK "CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli, 100000.00, 'ZZTC tope igual al limite')"
try A_FIJ_MAS "CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli, 100001.00, 'ZZTC sobre el limite')"
rd A_TM_TRAS_RECHAZO "$(tope_manual)"
mk A_MM3
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@cli)"
mk A_COT_OK
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV, @cli, 50000.00, 12, 'MENSUAL')"
mk A_COT_RECHAZO
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV, @cli, 40000.00, 12, 'MENSUAL')"
try A_CR_RECHAZO "CALL 45_SP_CREAR_FINANCIAMIENTO(@v_c1, 40000.00, 12, 'MENSUAL', 18.000000, JSON_ARRAY(), NULL, @emp_v, 0)"
rd A_CR_SIN_CONTRATO "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_c1"

# ========== FASE B: LIMITE_CLIENTE = 150000 (publicado por el borrador) ==========
borrador B0 "20, 12, 150000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3"
# Rechazos de borrador (sin cambios): tope de categoria sobre el limite.
rd B_SNAP0 "$(pol_sum "ESTADO = 'BORRADOR'")"
try B_ED_FAV_SOBRE "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 150000.00, 160000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 30.00)"
rd B_SNAP1 "$(pol_sum "ESTADO = 'BORRADOR'")"
# VENDEDOR: la guarda rechaza la edicion (sin cambios).
s "CALL SP_LOGIN_AUTENTICAR('zztc_ven', 'dk-zztc')"
s "SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zztc_ven')"
s "SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)"
s "SET @ID_USUARIO_ACTUAL = @id_u"
s "SET @ID_EMPLEADO_ACTUAL = @emp_v"
try B_VEND_EDITAR "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 150000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 30.00)"
rd B_VEND_SNAP "$(pol_sum "ESTADO = 'BORRADOR'")"
s "CALL SP_LOGIN_AUTENTICAR('zztc_ger', 'dk-zztc')"
s "SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = 'zztc_ger')"
s "SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)"
s "SET @ID_USUARIO_ACTUAL = @id_u"
s "SET @ID_EMPLEADO_ACTUAL = @emp_g"
publicar B_PUB
rd B_VIGENTE_LIMITE "SELECT LIMITE_CLIENTE FROM POLITICAS_CREDITO WHERE VIGENTE = 1"
mk B_LV
s "CALL 45_SP_LEER_POLITICA_VIGENTE()"
mk B_LB_VACIO
s "CALL 45_SP_LEER_BORRADOR_POLITICA()"
# Tope manual: acepta hasta el limite general (150000), rechaza por encima.
try B_FIJ_140 "CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli, 140000.00, 'ZZTC manual 140000')"
try B_FIJ_160 "CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli, 160000.00, 'ZZTC manual 160000')"
rd B_TM_TRAS_160 "$(tope_manual)"
mk B_MM
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@cli)"
mk B_COT_120
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV, @cli, 30000.00, 12, 'MENSUAL')"
try B_FIJ_150 "CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli, 150000.00, 'ZZTC manual 150000')"
try B_FIJ_150_MAS "CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli, 150001.00, 'ZZTC manual 150001')"
mk B_COT_SOBRE
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV250, @cli, 90000.00, 12, 'MENSUAL')"
try B_FIJ_140_FIN "CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli, 140000.00, 'ZZTC manual 140000 final')"

# ========== FASE B2 (S1): LIMITE 150000 y TOPE_FAVORABLE 150000 (publicado por el borrador) ==========
# Sin tope manual: manda la categoria y el techo general.
#   F: FAVORABLE con deuda viva 50000 (total hasta 150000).  G: FAVORABLE sin deuda.  E: ESTANDAR.
borrador BF "20, 12, 150000.00, 150000.00, 60000.00, 30000.00, 5, 5.00, 0, 3"
publicar BF_PUB
rd BF_VIG "SELECT CONCAT(LIMITE_CLIENTE, '|', TOPE_FAVORABLE) FROM POLITICAS_CREDITO WHERE VIGENTE = 1"

# Metodo de pago y turno de caja (REGISTRAR_PAGO los exige), igual que test-credito-alta.sh.
s "INSERT INTO METODOS_PAGO (NOMBRE) VALUES ('ZZTC EFECTIVO B2')"
s "SET @met = LAST_INSERT_ID()"
s "BEGIN NOT ATOMIC IF NOT EXISTS (SELECT 1 FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO') THEN CALL SP_ABRIR_TURNO('ZZ TC CAJA', @emp_v, 0.00); END IF; END"
s "CALL SP_INSERTAR_CLIENTES('ZZ TC FAV DEUDA', '8097990031', 'zztc-f@test.local', NULL, '00277700111')"
s "SET @cli_f = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700111')"
s "CALL SP_INSERTAR_CLIENTES('ZZ TC FAV LIBRE', '8097990032', 'zztc-g@test.local', NULL, '00277700112')"
s "SET @cli_g = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700112')"
s "CALL SP_INSERTAR_CLIENTES('ZZ TC ESTANDAR', '8097990033', 'zztc-e@test.local', NULL, '00277700113')"
s "SET @cli_e = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '00277700113')"
s "INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA)
   VALUES (@cli_f, 2000000.00, CURDATE() - INTERVAL 24 MONTH, @emp_v), (@cli_g, 2000000.00, CURDATE() - INTERVAL 24 MONTH, @emp_v),
          (@cli_e, 2000000.00, CURDATE() - INTERVAL 24 MONTH, @emp_v)"
# venta_b2 <variable> <factura> <cliente SQL> <cantidad de TV> <inicial registrada>: venta en proceso con pago inicial.
venta_b2() {
    s "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, $3, 0.00, '$2', NOW())"
    s "SET @$1 = LAST_INSERT_ID()"
    s "CALL SP_AGREGAR_DETALLE_VENTA(@$1, @TV, $4, @emp_v, 0.00)"
    s "CALL 24_SP_REGISTRAR_PAGO(@$1, @met, $5, @emp_v, $5, UUID())"
}
# Historial FAVORABLE de <cliente SQL>: contrato de 50000 pagado a tiempo y LIQUIDADO (fixture, se revierte).
hist_b2() {
    venta_b2 "vh_$2" "ZZTC-H-$2" "$1" 1 50000.00
    s "CALL 45_SP_CREAR_FINANCIAMIENTO(@vh_$2, 50000.00, 1, 'MENSUAL', 18.000000, JSON_ARRAY(JSON_OBJECT('numero', 1, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 1 MONTH), 'capital', 50000.00, 'interes', 750.00)), NULL, @emp_v, 0)"
    s "SET @fh_$2 = (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = @vh_$2)"
    s "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() WHERE ID_FINANCIAMIENTO = @fh_$2"
    s "INSERT INTO PAGOS (ID_VENTA, ID_METODO_PAGO, ID_EMPLEADO, MONTO, MONTO_RECIBIDO, CLAVE_IDEMPOTENCIA, FECHA) VALUES (@vh_$2, @met, @emp_v, 50750.00, 50750.00, UUID(), CURDATE() - INTERVAL 1 DAY)"
    s "SET @ph_$2 = LAST_INSERT_ID()"
    s "CREATE TEMPORARY TABLE TMP_ZZTC_H AS SELECT ID_CUOTA, CAPITAL, INTERES FROM CUOTAS WHERE ID_FINANCIAMIENTO = @fh_$2"
    s "INSERT INTO APLICACIONES_PAGO (ID_PAGO, ID_CUOTA, CAPITAL_APLICADO, INTERES_APLICADO) SELECT @ph_$2, ID_CUOTA, CAPITAL, INTERES FROM TMP_ZZTC_H"
    s "DROP TEMPORARY TABLE TMP_ZZTC_H"
    s "UPDATE CUOTAS SET ESTADO = 'PAGADA' WHERE ID_FINANCIAMIENTO = @fh_$2"
    s "UPDATE FINANCIAMIENTOS SET ESTADO = 'LIQUIDADO' WHERE ID_FINANCIAMIENTO = @fh_$2"
}
hist_b2 "@cli_f" f
hist_b2 "@cli_g" g

# F: deuda viva 50000 (ACTIVO) con la categoria FAVORABLE: quedan 100000 hasta el techo 150000.
s "SET @cli_guardado = @cli"
s "SET @cli = @cli_f"
deuda D_F 50000.00
s "SET @cli = @cli_guardado"
venta_b2 vf1 ZZTC-F1 "@cli_f" 1 20000.00
s "SET @ok_f1 = JSON_ARRAY(JSON_OBJECT('numero', 1, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 1 MONTH), 'capital', 80000.00, 'interes', 1200.00))"
try D_F_OK "CALL 45_SP_CREAR_FINANCIAMIENTO(@vf1, 20000.00, 1, 'MENSUAL', 18.000000, @ok_f1, NULL, @emp_v, 0)"
rd D_F_CAP "SELECT CAPITAL FROM FINANCIAMIENTOS WHERE ID_VENTA = @vf1"
rd D_F_SNAP1 "SELECT CONCAT(COUNT(*), '|', IFNULL(SUM(CAPITAL), 0)) FROM FINANCIAMIENTOS WHERE ID_CLIENTE = @cli_f"
venta_b2 vf2 ZZTC-F2 "@cli_f" 1 20000.00
try D_F_REJ "CALL 45_SP_CREAR_FINANCIAMIENTO(@vf2, 20000.00, 1, 'MENSUAL', 18.000000, JSON_ARRAY(), NULL, @emp_v, 0)"
rd D_F_SNAP2 "SELECT CONCAT(COUNT(*), '|', IFNULL(SUM(CAPITAL), 0)) FROM FINANCIAMIENTOS WHERE ID_CLIENTE = @cli_f"
rd D_F_SIN "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @vf2"

# G: FAVORABLE sin deuda: cotiza y crea hasta 150000 y no mas.
mk G_Q_OK
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV250, @cli_g, 100000.00, 12, 'MENSUAL')"
mk G_Q_MAS
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV250, @cli_g, 99999.00, 12, 'MENSUAL')"
venta_b2 vg2 ZZTC-G2 "@cli_g" 2 40000.00
try G_CR_REJ "CALL 45_SP_CREAR_FINANCIAMIENTO(@vg2, 40000.00, 1, 'MENSUAL', 18.000000, JSON_ARRAY(), NULL, @emp_v, 0)"
rd G_SIN "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @vg2"
venta_b2 vg1 ZZTC-G1 "@cli_g" 2 50000.00
s "SET @ok_g1 = JSON_ARRAY(JSON_OBJECT('numero', 1, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 1 MONTH), 'capital', 150000.00, 'interes', 2250.00))"
try G_CR_OK "CALL 45_SP_CREAR_FINANCIAMIENTO(@vg1, 50000.00, 1, 'MENSUAL', 18.000000, @ok_g1, NULL, @emp_v, 0)"
rd G_CAP "SELECT CAPITAL FROM FINANCIAMIENTOS WHERE ID_VENTA = @vg1"

# E: ESTANDAR sin historial: el techo de categoria es 60000 aunque el limite general sea 150000.
mk E_Q_OK
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV, @cli_e, 40000.00, 12, 'MENSUAL')"
mk E_Q_MAS
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV, @cli_e, 39999.00, 12, 'MENSUAL')"
venta_b2 ve1 ZZTC-E1 "@cli_e" 1 39999.00
try E_CR_REJ "CALL 45_SP_CREAR_FINANCIAMIENTO(@ve1, 39999.00, 12, 'MENSUAL', 18.000000, JSON_ARRAY(), NULL, @emp_v, 0)"
rd E_SIN "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @ve1"
venta_b2 ve2 ZZTC-E2 "@cli_e" 1 40000.00
s "SET @ok_e2 = JSON_ARRAY(JSON_OBJECT('numero', 1, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 1 MONTH), 'capital', 60000.00, 'interes', 900.00))"
try E_CR_OK "CALL 45_SP_CREAR_FINANCIAMIENTO(@ve2, 40000.00, 1, 'MENSUAL', 18.000000, @ok_e2, NULL, @emp_v, 0)"
rd E_CAP "SELECT CAPITAL FROM FINANCIAMIENTOS WHERE ID_VENTA = @ve2"

# ========== FASE C: LIMITE_CLIENTE = 80000: el techo baja en todo ==========
borrador C0 "20, 12, 80000.00, 60000.00, 60000.00, 30000.00, 5, 5.00, 0, 3"
publicar C_PUB
rd C_VIGENTE_LIMITE "SELECT LIMITE_CLIENTE FROM POLITICAS_CREDITO WHERE VIGENTE = 1"
mk C_MM
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@cli)"
mk C_COT_EXCEDE
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV, @cli, 60000.00, 12, 'MENSUAL')"
mk C_COT_OK
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@L_TV, @cli, 70000.00, 12, 'MENSUAL')"
try C_CR_RECHAZO "CALL 45_SP_CREAR_FINANCIAMIENTO(@v_c1, 60000.00, 12, 'MENSUAL', 18.000000, JSON_ARRAY(), NULL, @emp_v, 0)"
try C_FIJ_85 "CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(@cli, 85000.00, 'ZZTC sobre 80000')"
rd C_TM "$(tope_manual)"
rd C_CR_SIN_CONTRATO "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v_c1"

SQL+="ROLLBACK//
SELECT 'R|FIN|1'//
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
esperar() { # <descripcion> <obtenido> <esperado>
    if [ "$2" = "$3" ]; then ok "$1"; else falla "$1 (obtenido: ${2:-<vacio>}; esperado: $3)"; fi
}

# ---- FASE A (S6, hoy): mismos resultados con LIMITE 100000 ----
esperar "S6 monto maximo sin deuda: disponible 60000 (tope de categoria ESTANDAR)" "$(fila A_MM1 5)" "60000.00"
esperar "S6 cotizar sin deuda: 40000 de inicial pasa el tope" "$(fila A_COT_SIN_DEUDA 1)" "OK"
esperar "S6 monto maximo con deuda 50000: disponible 10000" "$(fila A_MM2 5)" "10000.00"
esperar "S6 cotizar que excede: mensaje exacto" "$(fila A_COT_EXCEDE 2)" \
    "SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 10000.00)."
esperar "S6 tope manual igual al limite (100000) acepta" "$(err A_FIJ_OK)" "NULL"
esperar "S6 tope manual sobre 100000: mensaje exacto" "$(err A_FIJ_MAS)" \
    "ERROR: EL TOPE MANUAL NO PUEDE SUPERAR EL LIMITE GENERAL DE CREDITO (RD\$100000.00)."
esperar "S6 tope manual rechazado no cambia el tope (100000.00)" "$(val A_TM_TRAS_RECHAZO)" "100000.00"
esperar "S6 monto maximo con tope manual 100000: disponible 50000" "$(fila A_MM3 5)" "50000.00"
esperar "S6 cotizar 50000 de capital dentro del tope: OK" "$(fila A_COT_OK 1)" "OK"
esperar "S6 cotizar 60000 de capital: mensaje exacto con disponible 50000" "$(fila A_COT_RECHAZO 2)" \
    "SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 50000.00)."
esperar "S6 crear rechazado: mensaje exacto" "$(err A_CR_RECHAZO)" \
    "ERROR: SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 50000.00)."
esperar "S6 crear rechazado no deja contrato" "$(val A_CR_SIN_CONTRATO)" "0"

# ---- FASE B (S1): LIMITE 150000 publicado ----
esperar "S1 borrador: sin error al crear" "$(err B0_CR)" "NULL"
esperar "S1 editar borrador con tope de categoria sobre el limite: sin error (10 argumentos)" "$(err B0_ED)" "NULL"
esperar "S1 tope de categoria FAVORABLE sobre el limite rechazado (mensaje de hoy)" "$(err B_ED_FAV_SOBRE)" \
    "ERROR: EL TOPE FAVORABLE DEBE SER MAYOR QUE CERO Y NO SUPERAR EL LIMITE GENERAL."
esperar "S1 rechazo del borrador no cambia nada" "$(val B_SNAP1)" "$(val B_SNAP0)"
esperar "S3 VENDEDOR: editar rechazado por la guarda" "$(err B_VEND_EDITAR)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S3 VENDEDOR: el borrador no cambia tras su intento" "$(val B_VEND_SNAP)" "$(val B_SNAP1)"
esperar "S1 publicar: sin error" "$(err B_PUB)" "NULL"
esperar "S1 publicado: LIMITE_CLIENTE 150000" "$(val B_VIGENTE_LIMITE)" "150000.00"
esperar "S1 leer vigente: LIMITE_CLIENTE 150000" "$(fila B_LV 6)" "150000.00"
esperar "S1 tope manual 140000 acepta con LIMITE 150000" "$(err B_FIJ_140)" "NULL"
esperar "S1 tope manual 160000 rechazado con el mensaje del limite 150000" "$(err B_FIJ_160)" \
    "ERROR: EL TOPE MANUAL NO PUEDE SUPERAR EL LIMITE GENERAL DE CREDITO (RD\$150000.00)."
esperar "S1 tope manual rechazado no cambia el tope (140000.00)" "$(val B_TM_TRAS_160)" "140000.00"
esperar "S1 monto maximo con manual 140000: disponible 90000" "$(fila B_MM 5)" "90000.00"
esperar "S1 deuda 50000 + capital 70000 (120000) dentro del tope manual: OK" "$(fila B_COT_120 1)" "OK"
esperar "S1 tope manual 150000 acepta (igual al limite)" "$(err B_FIJ_150)" "NULL"
esperar "S1 tope manual 150001 rechazado" "$(err B_FIJ_150_MAS)" \
    "ERROR: EL TOPE MANUAL NO PUEDE SUPERAR EL LIMITE GENERAL DE CREDITO (RD\$150000.00)."
esperar "S1 deuda 50000 + capital 160000 sobre 150000: rechazado con disponible 100000" "$(fila B_COT_SOBRE 2)" \
    "SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 100000.00)."
esperar "S1 tope manual final 140000 acepta" "$(err B_FIJ_140_FIN)" "NULL"

# ---- FASE C (S1): LIMITE 80000: el techo baja en cotizar, crear, monto maximo y tope manual ----
esperar "S1 borrador de 80000: sin error" "$(err C0_ED)" "NULL"
esperar "S1 publicado: LIMITE_CLIENTE 80000" "$(val C_VIGENTE_LIMITE)" "80000.00"
esperar "S1 monto maximo con LIMITE 80000 y deuda 50000: disponible 30000" "$(fila C_MM 5)" "30000.00"
esperar "S1 cotizar 60000 de capital: mensaje con disponible 30000" "$(fila C_COT_EXCEDE 2)" \
    "SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 30000.00)."
esperar "S1 cotizar 30000 de capital (total 80000 = techo 80000): OK" "$(fila C_COT_OK 1)" "OK"
esperar "S1 crear rechazado con el techo 80000: mensaje exacto" "$(err C_CR_RECHAZO)" \
    "ERROR: SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 30000.00)."
esperar "S1 tope manual 85000 rechazado con el techo 80000" "$(err C_FIJ_85)" \
    "ERROR: EL TOPE MANUAL NO PUEDE SUPERAR EL LIMITE GENERAL DE CREDITO (RD\$80000.00)."
esperar "S1 tope manual rechazado no cambia (140000.00)" "$(val C_TM)" "140000.00"
esperar "S1 crear rechazado no deja contrato" "$(val C_CR_SIN_CONTRATO)" "0"

# ---- FASE B2 (S1): LIMITE 150000 y TOPE_FAVORABLE 150000 ----
esperar "S1 publicado: LIMITE_CLIENTE 150000 y TOPE_FAVORABLE 150000" "$(val BF_VIG)" "150000.00|150000.00"
esperar "S1 FAVORABLE con deuda 50000: crear 80000 (total 130000 dentro de 150000) pasa" "$(err D_F_OK)" "NULL"
esperar "S1 contrato de 80000 creado para el cliente con deuda" "$(val D_F_CAP)" "80000.00"
esperar "S1 crear con total 210000 sobre 150000 rechazado: mensaje con DISPONIBLE 20000.00" "$(err D_F_REJ)" \
    "ERROR: SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 20000.00)."
esperar "S1 el rechazo no cambia los contratos del cliente" "$(val D_F_SNAP2)" "$(val D_F_SNAP1)"
esperar "S1 el rechazo no deja contrato en la venta" "$(val D_F_SIN)" "0"
esperar "S1 FAVORABLE sin deuda: cotizar 150000 de capital (techo 150000) OK" "$(fila G_Q_OK 1)" "OK"
esperar "S1 FAVORABLE cotizar 150001 de capital (inicial 99999): mensaje con DISPONIBLE 150000.00" "$(fila G_Q_MAS 2)" \
    "SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 150000.00)."
esperar "S1 FAVORABLE crear 160000 sobre 150000: mensaje con DISPONIBLE 150000.00" "$(err G_CR_REJ)" \
    "ERROR: SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 150000.00)."
esperar "S1 FAVORABLE el rechazo no deja contrato" "$(val G_SIN)" "0"
esperar "S1 FAVORABLE crear 150000 (cap exacto) OK" "$(err G_CR_OK)" "NULL"
esperar "S1 FAVORABLE contrato de 150000" "$(val G_CAP)" "150000.00"
esperar "S1 ESTANDAR con LIMITE 150000 sigue en 60000: cotizar 60000 OK" "$(fila E_Q_OK 1)" "OK"
esperar "S1 ESTANDAR cotizar 60001: mensaje con DISPONIBLE 60000.00" "$(fila E_Q_MAS 2)" \
    "SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 60000.00)."
esperar "S1 ESTANDAR crear 60001: mensaje con DISPONIBLE 60000.00" "$(err E_CR_REJ)" \
    "ERROR: SUPERA EL LIMITE DE CREDITO DEL CLIENTE (DISPONIBLE: 60000.00)."
esperar "S1 ESTANDAR el rechazo no deja contrato" "$(val E_SIN)" "0"
esperar "S1 ESTANDAR crear 60000 (cap exacto) OK" "$(err E_CR_OK)" "NULL"
esperar "S1 ESTANDAR contrato de 60000" "$(val E_CAP)" "60000.00"

if ! printf '%s\n' "$OUT" | grep -qE '^R\|FIN\|1$'; then
    falla "la corrida SQL no llego al final (rc=$rc)"
fi
if [ "$fallos" -ne 0 ]; then
    echo "Resultado: $fallos fallo(s)"
    exit 1
fi
echo 'Resultado: todo OK'
