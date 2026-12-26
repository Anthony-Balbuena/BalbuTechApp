#!/usr/bin/env bash
# Capacidad de pago editable (odd capacidad-credito-editable, T1: S1, S2, S3, S4, S6).
#
# Cubre, por la interfaz publica (CALL) y con la politica publicada por los procedimientos de borrador:
#   - S6 (fase 0, valor 30 = el de hoy): monto maximo, cotizar y crear dan lo mismo que antes,
#     con los mismos mensajes (capacidad = 30 % del ingreso menos la obligacion mensual).
#   - S1/S2 (fase 1, 40 publicado): la capacidad pasa a 40 % en monto maximo, cotizar y crear. Una
#     cuota que supera 30 % y no 40 % pasa; una que supera 40 % se rechaza con el mensaje exacto.
#     La obligacion vigente se resta igual.
#   - S1/S2 (fase 2, 20 publicado): la capacidad baja en los tres lugares.
#   - S3: 1 y 100 se aceptan; 0, 100.01 y NULL se rechazan con mensaje en espanol y sin cambios;
#     el CHECK de la tabla tambien rechaza un valor fuera de 1..100.
#   - S4: CREAR_BORRADOR copia el valor de la vigente; LEER_*_POLITICA lo devuelven al final de la
#     cabecera; VENDEDOR rechazado al editar y al leer la vigente.
#
# Toda la fixture vive en UNA transaccion que se revierte al final (ROLLBACK): las politicas
# publicadas y la fixture tambien se deshacen. Sin DDL.
# Solo corre contra BALBU_TECH_TEST o BALBU_TECH_TEST_LAB.
# Uso: DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH_TEST_LAB DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... bash db/test-capacidad-credito.sh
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
# Snapshot del borrador (cambia si cambia cualquier campo, incluido el porcentaje).
borr_sum() { printf '%s' "(SELECT SHA2(CONCAT_WS('|', ID_POLITICA, ESTADO, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES,
    LIMITE_CLIENTE, TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO, DIAS_GRACIA, MORA_PCT,
    INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES, CAPACIDAD_PCT), 256)
    FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR')"; }

# Deuda viva de un cliente: contrato ACTIVO con una cuota de 1000 que vence en 5 dias (fixture, se revierte).
deuda() { # <variable cliente> <etiqueta>
    s "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
       VALUES ('EN_PROCESO', @emp_v, $1, 0.00, 'ZZCP-DEUDA-$2', NOW())"
    s "SET @vd_$2 = LAST_INSERT_ID()"
    s "INSERT INTO FINANCIAMIENTOS (ID_VENTA, ID_CLIENTE, ID_POLITICA, PRECIO_TOTAL, INICIAL, CAPITAL, TASA_ANUAL,
       FRECUENCIA, PLAZO_MESES, FECHA_INICIO, ESTADO, CONDICIONES, ID_EMPLEADO_CREA, MORA_PCT, DIAS_GRACIA)
       VALUES (@vd_$2, $1, @pol, 1000.00, 0.00, 1000.00, 18.000000, 'MENSUAL', 1, CURDATE(), 'ACTIVO', '{}', @emp_v, 5.00, 5)"
    s "SET @fd_$2 = LAST_INSERT_ID()"
    s "INSERT INTO CUOTAS (ID_FINANCIAMIENTO, NUMERO, VENCIMIENTO, CAPITAL, INTERES)
       VALUES (@fd_$2, 1, CURDATE() + INTERVAL 5 DAY, 1000.00, 0.00)"
}
# Cliente con perfil completo (fixture): <variable> <nombre> <cedula> <ingreso mensual>.
cliente() {
    s "CALL SP_INSERTAR_CLIENTES('$2', '8097990${3: -3}', 'zzcp-$3@test.local', NULL, '$3')"
    s "SET @$1 = (SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA = '$3')"
    s "INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA)
       VALUES (@$1, $4, CURDATE() - INTERVAL 24 MONTH, @emp_v)"
}
# Venta en proceso con pago inicial: <variable> <factura> <cliente SQL> <producto SQL> <inicial>.
venta() {
    s "INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA) VALUES ('EN_PROCESO', @emp_v, $3, 0.00, '$2', NOW())"
    s "SET @$1 = LAST_INSERT_ID()"
    s "CALL SP_AGREGAR_DETALLE_VENTA(@$1, $4, 1, @emp_v, 0.00)"
    s "CALL 24_SP_REGISTRAR_PAGO(@$1, @met, $5, @emp_v, $5, UUID())"
}
# Politica en borrador (fixture): crea o reutiliza, reemplaza sus tasas por una banda completa.
# Luego el llamador edita (EDITAR lleva el porcentaje como ultimo argumento).
banda_borrador() {
    s "SET @draft = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR')"
    s "DELETE FROM TASAS_CREDITO WHERE ID_POLITICA = @draft"
    s "INSERT INTO TASAS_CREDITO (ID_POLITICA, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
       VALUES (@draft, 1, 13, 0, NULL, 18.000000)"
}
publicar() { try "$1" "CALL 45_SP_PUBLICAR_BORRADOR_POLITICA()"; }
login() { # <usuario> <clave>: deja la sesion de ese empleado como activa
    s "CALL SP_LOGIN_AUTENTICAR('$1', '$2')"
    s "SET @id_u = (SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO = '$1')"
    s "SET @TOKEN_SESION = (SELECT TOKEN FROM SESIONES WHERE ID_USUARIO = @id_u AND EXPIRA > NOW() ORDER BY EXPIRA DESC LIMIT 1)"
    s "SET @ID_USUARIO_ACTUAL = @id_u"
}

# Fila de la primera tabla de un marcador: columna $2 (numero) de la primera fila con tabs.
fila() { # <etiqueta> <columna>
    printf '%s\n' "$OUT" | awk -v L="M|$1" '
        $0 == L { p = 1; next }
        /^M\|/ { p = 0 }
        p && index($0, "\t") > 0 { print; exit }' | cut -f"$2" | tr '\t' '|'
}

# ---------- Fixture (se revierte al final) ----------
s "INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZCP CATEGORIA')"
s "SET @cat = LAST_INSERT_ID()"
s "INSERT INTO MARCAS (NOMBRE) VALUES ('ZZCP MARCA')"
s "SET @mar = LAST_INSERT_ID()"
s "INSERT INTO PROVEEDORES (NOMBRE, TELEFONO, EMAIL, DIRECCION) VALUES ('ZZCP PROVEEDOR', '8097990101', 'zzcp-prov@test.local', 'TEST')"
s "SET @prov = LAST_INSERT_ID()"
# Articulos por precio exacto: A 6250 (inicial 1250), B 8125 (inicial 1625), C 5000 (inicial 1000).
s "INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
   VALUES ('ZZCP ARTICULO A', 'test capacidad', 6250.00, 'ZZCP-A', @mar, @cat, @prov)"
s "SET @pa = LAST_INSERT_ID()"
s "INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
   VALUES ('ZZCP ARTICULO B', 'test capacidad', 8125.00, 'ZZCP-B', @mar, @cat, @prov)"
s "SET @pb = LAST_INSERT_ID()"
s "INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
   VALUES ('ZZCP ARTICULO C', 'test capacidad', 5000.00, 'ZZCP-C', @mar, @cat, @prov)"
s "SET @pc = LAST_INSERT_ID()"
s "UPDATE PRODUCTOS SET EXENTO_ITBIS = 1 WHERE ID_PRODUCTO IN (@pa, @pb, @pc)"
s "INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES (@pa, 50, 1, 'ZZCP'), (@pb, 50, 1, 'ZZCP'), (@pc, 50, 1, 'ZZCP')"
s "CALL SP_INSERTAR_EMPLEADO('ZZ CP VENDEDOR', '00188800001', 'VENDEDOR', 15000.00, '8097990111', 'zzcp-ven@test.local', NULL)"
s "SET @emp_v = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00188800001')"
s "CALL SP_INSERTAR_EMPLEADO('ZZ CP GERENTE', '00188800002', 'GERENTE', 40000.00, '8097990112', 'zzcp-ger@test.local', NULL)"
s "SET @emp_g = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA = '00188800002')"
s "SET @pepper = (SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE = 'PEPPER_LOGIN')"
s "INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL, CLAVE_SERVIDOR)
   VALUES ('zzcp_ven', 'x', @emp_v, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'VENDEDOR'), SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zzcp'), 256)),
          ('zzcp_ger', 'x', @emp_g, (SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL = 'GERENTE'), SHA2(CONCAT(IFNULL(@pepper, ''), 'dk-zzcp'), 256))"
# Clientes: 8000 de ingreso (monto maximo), 15000 (cotizar y alta, cada uno sin contratos previos).
cliente c8 "ZZ CP INGRESO 8000" 00288800108 8000.00
cliente c15 "ZZ CP COTIZA 15000" 00288800115 15000.00
cliente cd "ZZ CP DEUDA 15000" 00288800116 15000.00
cliente c0 "ZZ CP ALTA OK 2026" 00288800120 15000.00
cliente r0 "ZZ CP ALTA RECHAZO 2026" 00288800121 15000.00
cliente c1 "ZZ CP ALTA OK 40" 00288800140 15000.00
cliente r1 "ZZ CP ALTA RECHAZO 40" 00288800141 15000.00
cliente r2 "ZZ CP ALTA RECHAZO 20" 00288800160 15000.00

s "INSERT INTO METODOS_PAGO (NOMBRE) VALUES ('ZZCP EFECTIVO')"
s "SET @met = LAST_INSERT_ID()"
s "BEGIN NOT ATOMIC IF NOT EXISTS (SELECT 1 FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO') THEN CALL SP_ABRIR_TURNO('ZZ CP CAJA', @emp_v, 0.00); END IF; END"

# Lineas de cotizacion por precio (el monto de la linea es el precio): 5000, 6250, 8125, 2500.
s "SET @LP5000 = JSON_ARRAY(JSON_OBJECT('producto', @pc, 'monto', '5000.00'))"
s "SET @LP6250 = JSON_ARRAY(JSON_OBJECT('producto', @pa, 'monto', '6250.00'))"
s "SET @LP8125 = JSON_ARRAY(JSON_OBJECT('producto', @pb, 'monto', '8125.00'))"
s "SET @LP2500 = JSON_ARRAY(JSON_OBJECT('producto', @pc, 'monto', '2500.00'))"
# Cuotas de alta (una sola cuota a 1 mes; interes = 1.5 % del capital).
s "SET @J4000 = JSON_ARRAY(JSON_OBJECT('numero', 1, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 1 MONTH), 'capital', 4000.00, 'interes', 60.00))"
s "SET @J5000 = JSON_ARRAY(JSON_OBJECT('numero', 1, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 1 MONTH), 'capital', 5000.00, 'interes', 75.00))"
s "SET @J6500 = JSON_ARRAY(JSON_OBJECT('numero', 1, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 1 MONTH), 'capital', 6500.00, 'interes', 97.50))"

# Sesion del GERENTE (CREDITO_VENDER y CREDITO_POLITICAS).
login zzcp_ger dk-zzcp
s "SET @ID_EMPLEADO_ACTUAL = @emp_g"

# ========== FASE 0: valor 30 (el de hoy). Politica vigente con la banda de la prueba ==========
s "SET @pol = (SELECT ID_POLITICA FROM POLITICAS_CREDITO WHERE VIGENTE = 1)"
s "UPDATE POLITICAS_CREDITO SET INCREMENTO_TASA_PUNTOS = 0.000000 WHERE ID_POLITICA = @pol"
s "DELETE FROM TASAS_CREDITO WHERE ID_POLITICA = @pol"
s "INSERT INTO TASAS_CREDITO (ID_POLITICA, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
   VALUES (@pol, 1, 13, 0, NULL, 18.000000)"
rd P0_PCT "SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE VIGENTE = 1"
mk P0_LV
s "CALL 45_SP_LEER_POLITICA_VIGENTE()"
# Obligacion de 1000 para cd: capacidad 30 % de 15000 = 4500 menos 1000 = 3500.
deuda @cd P0
mk P0_MM8
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@c8)"
mk P0_MMD
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@cd)"
mk P0_Q_OK
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@LP5000, @c15, 1000.00, 1, 'MENSUAL')"
mk P0_Q_RECHAZO
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@LP6250, @c15, 1250.00, 1, 'MENSUAL')"
mk P0_QD_RECHAZO
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@LP5000, @cd, 1000.00, 1, 'MENSUAL')"
venta v0a ZZCP-V0A @c0 @pc 1000.00
try P0_CR_OK "CALL 45_SP_CREAR_FINANCIAMIENTO(@v0a, 1000.00, 1, 'MENSUAL', 18.000000, @J4000, NULL, @emp_v, 0)"
rd P0_CR_OK_CAP "SELECT CAPITAL FROM FINANCIAMIENTOS WHERE ID_VENTA = @v0a"
venta v0r ZZCP-V0R @r0 @pa 1250.00
try P0_CR_RECHAZO "CALL 45_SP_CREAR_FINANCIAMIENTO(@v0r, 1250.00, 1, 'MENSUAL', 18.000000, @J5000, NULL, @emp_v, 0)"
rd P0_CR_RECHAZO_SIN "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v0r"

# ========== FASE 1: 40 publicado ==========
# S4: el borrador nuevo copia el valor de la vigente (30).
try P1_CR "CALL 45_SP_CREAR_BORRADOR_POLITICA()"
mk P1_LB30
s "CALL 45_SP_LEER_BORRADOR_POLITICA()"
banda_borrador
try P1_ED "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 40.00)"
publicar P1_PUB
mk P1_LV40
s "CALL 45_SP_LEER_POLITICA_VIGENTE()"
mk P1_MM8
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@c8)"
mk P1_MMD
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@cd)"
mk P1_Q_OK
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@LP6250, @c15, 1250.00, 1, 'MENSUAL')"
mk P1_Q_MAS
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@LP8125, @c15, 1625.00, 1, 'MENSUAL')"
mk P1_QD_OK
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@LP5000, @cd, 1000.00, 1, 'MENSUAL')"
mk P1_QD_RECHAZO
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@LP6250, @cd, 1250.00, 1, 'MENSUAL')"
venta v1a ZZCP-V1A @c1 @pa 1250.00
try P1_CR_OK "CALL 45_SP_CREAR_FINANCIAMIENTO(@v1a, 1250.00, 1, 'MENSUAL', 18.000000, @J5000, NULL, @emp_v, 0)"
rd P1_CR_OK_CAP "SELECT CAPITAL FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1a"
venta v1r ZZCP-V1R @r1 @pb 1625.00
try P1_CR_MAS "CALL 45_SP_CREAR_FINANCIAMIENTO(@v1r, 1625.00, 1, 'MENSUAL', 18.000000, @J6500, NULL, @emp_v, 0)"
rd P1_CR_MAS_SIN "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v1r"

# ========== FASE 2: 20 publicado; validacion de 1..100 en el borrador ==========
try P2_CR "CALL 45_SP_CREAR_BORRADOR_POLITICA()"
mk P2_LB40
s "CALL 45_SP_LEER_BORRADOR_POLITICA()"
banda_borrador
try P2_ED_1 "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 1.00)"
rd P2_PCT_1 "SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR'"
try P2_ED_100 "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 100.00)"
rd P2_PCT_100 "SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR'"
rd P2_SNAP_100 "$(borr_sum)"
try P2_ED_0 "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 0)"
rd P2_SNAP_0 "$(borr_sum)"
try P2_ED_101 "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 100.01)"
rd P2_SNAP_101 "$(borr_sum)"
try P2_ED_NULL "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, NULL)"
rd P2_SNAP_NULL "$(borr_sum)"
try CK_TAB "UPDATE POLITICAS_CREDITO SET CAPACIDAD_PCT = 0 WHERE ESTADO = 'BORRADOR'"
rd P2_SNAP_CK "$(borr_sum)"
# VENDEDOR: la guarda rechaza la edicion (sin cambios) y la lectura de la vigente.
login zzcp_ven dk-zzcp
s "SET @ID_EMPLEADO_ACTUAL = @emp_v"
try P2_VEND_ED "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 15.00)"
rd P2_VEND_SNAP "$(borr_sum)"
try P2_VEND_LV "CALL 45_SP_LEER_POLITICA_VIGENTE()"
login zzcp_ger dk-zzcp
s "SET @ID_EMPLEADO_ACTUAL = @emp_g"
try P2_ED_20 "CALL 45_SP_EDITAR_BORRADOR_POLITICA(20, 12, 100000.00, 100000.00, 60000.00, 30000.00, 5, 5.00, 0, 3, 20.00)"
rd P2_PCT_20 "SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE ESTADO = 'BORRADOR'"
publicar P2_PUB
mk P2_LV20
s "CALL 45_SP_LEER_POLITICA_VIGENTE()"
mk P2_MM8
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@c8)"
mk P2_MMD
s "CALL 45_SP_MONTO_MAXIMO_FIAR(@cd)"
mk P2_Q_OK
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@LP2500, @c15, 500.00, 1, 'MENSUAL')"
mk P2_Q_RECHAZO
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@LP5000, @c15, 1000.00, 1, 'MENSUAL')"
mk P2_QD_RECHAZO
s "CALL 45_SP_COTIZAR_FINANCIAMIENTO(@LP5000, @cd, 1000.00, 1, 'MENSUAL')"
venta v2r ZZCP-V2R @r2 @pc 1000.00
try P2_CR_RECHAZO "CALL 45_SP_CREAR_FINANCIAMIENTO(@v2r, 1000.00, 1, 'MENSUAL', 18.000000, @J4000, NULL, @emp_v, 0)"
rd P2_CR_RECHAZO_SIN "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA = @v2r"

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
# Un valor vacio (la linea no salio: error de SQL o de la fixture) nunca cuenta como igual.
esperar() { # <descripcion> <obtenido> <esperado>
    if [ -n "$2" ] && [ "$2" = "$3" ]; then ok "$1"; else falla "$1 (obtenido: ${2:-<vacio>}; esperado: $3)"; fi
}

# ---- FASE 0 (S6): con 30 todo igual que hoy ----
esperar "S4 vigente: CAPACIDAD_PCT 30.00 tras migrar (valor por defecto)" "$(val P0_PCT)" "30.00"
esperar "S4 LEER_POLITICA_VIGENTE: CAPACIDAD_PCT al final de la cabecera (30.00)" "$(fila P0_LV 16)" "30.00"
esperar "S6 monto maximo 8000 de ingreso: capacidad 2400 (30 %)" "$(fila P0_MM8 4)" "2400.00"
esperar "S6 monto maximo 8000 de ingreso: capital por capacidad 26178.01" "$(fila P0_MM8 8)" "26178.01"
esperar "S6 monto maximo 8000 de ingreso: MONTO_MAXIMO 26000.00" "$(fila P0_MM8 9)" "26000.00"
esperar "S6 monto maximo con deuda 1000: capacidad 3500 (4500 - 1000)" "$(fila P0_MMD 4)" "3500.00"
esperar "S6 monto maximo con deuda 1000: MONTO_MAXIMO 38000.00" "$(fila P0_MMD 9)" "38000.00"
esperar "S6 cotizar cuota 4060 bajo 4500: OK" "$(fila P0_Q_OK 1)" "OK"
esperar "S6 cotizar cuota 5075 sobre 4500: mensaje exacto" "$(fila P0_Q_RECHAZO 2)" \
    "LA CUOTA ESTIMADA (RD\$5075.00) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$4500.00). AUMENTE LA INICIAL O EL PLAZO."
esperar "S6 cotizar con deuda: cuota 4060 sobre 3500: mensaje exacto" "$(fila P0_QD_RECHAZO 2)" \
    "LA CUOTA ESTIMADA (RD\$4060.00) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$3500.00). AUMENTE LA INICIAL O EL PLAZO."
esperar "S6 alta cuota 4060 bajo 4500: OK" "$(err P0_CR_OK)" "NULL"
esperar "S6 alta: contrato de 4000" "$(val P0_CR_OK_CAP)" "4000.00"
esperar "S6 alta cuota 5075 sobre 4500: mensaje exacto" "$(err P0_CR_RECHAZO)" \
    "ERROR: LA CUOTA ESTIMADA SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$4500.00). AUMENTE LA INICIAL O EL PLAZO."
esperar "S6 alta rechazada no deja contrato" "$(val P0_CR_RECHAZO_SIN)" "0"

# ---- FASE 1 (S1, S2, S4): 40 publicado ----
esperar "S4 borrador nuevo copia el 30 de la vigente" "$(fila P1_LB30 16)" "30.00"
esperar "S3 editar con 40 (11 argumentos) sin error" "$(err P1_ED)" "NULL"
esperar "S1 publicar 40: sin error" "$(err P1_PUB)" "NULL"
esperar "S4 vigente publicada con 40.00" "$(fila P1_LV40 16)" "40.00"
esperar "S1 monto maximo 8000 de ingreso al 40 %: capacidad 3200" "$(fila P1_MM8 4)" "3200.00"
esperar "S1 monto maximo al 40 %: capital por capacidad 34904.01" "$(fila P1_MM8 8)" "34904.01"
esperar "S1 monto maximo al 40 %: MONTO_MAXIMO 34500.00" "$(fila P1_MM8 9)" "34500.00"
esperar "S1 monto maximo con deuda 1000 al 40 %: capacidad 5000 (6000 - 1000)" "$(fila P1_MMD 4)" "5000.00"
esperar "S1 monto maximo con deuda al 40 %: MONTO_MAXIMO 54500.00" "$(fila P1_MMD 9)" "54500.00"
esperar "S1 cotizar cuota 5075 (sobre el 30 %, bajo el 40 %): OK" "$(fila P1_Q_OK 1)" "OK"
esperar "S1 cotizar cuota 6597.50 sobre 40 %: mensaje exacto" "$(fila P1_Q_MAS 2)" \
    "LA CUOTA ESTIMADA (RD\$6597.50) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$6000.00). AUMENTE LA INICIAL O EL PLAZO."
esperar "S1 cotizar con deuda: cuota 4060 bajo 5000 al 40 %: OK" "$(fila P1_QD_OK 1)" "OK"
esperar "S1 cotizar con deuda: cuota 5075 sobre 5000 al 40 %: mensaje exacto" "$(fila P1_QD_RECHAZO 2)" \
    "LA CUOTA ESTIMADA (RD\$5075.00) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$5000.00). AUMENTE LA INICIAL O EL PLAZO."
esperar "S1 alta cuota 5075 bajo 6000 al 40 %: OK" "$(err P1_CR_OK)" "NULL"
esperar "S1 alta al 40 %: contrato de 5000" "$(val P1_CR_OK_CAP)" "5000.00"
esperar "S1 alta cuota 6597.50 sobre 6000 al 40 %: mensaje exacto" "$(err P1_CR_MAS)" \
    "ERROR: LA CUOTA ESTIMADA SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$6000.00). AUMENTE LA INICIAL O EL PLAZO."
esperar "S1 alta rechazada al 40 % no deja contrato" "$(val P1_CR_MAS_SIN)" "0"

# ---- FASE 2 (S1, S3, S4): 20 publicado y validacion 1..100 ----
esperar "S4 borrador nuevo copia el 40 de la vigente" "$(fila P2_LB40 16)" "40.00"
esperar "S3 acepta 1 (limite inferior)" "$(err P2_ED_1)" "NULL"
esperar "S3 guarda 1.00" "$(val P2_PCT_1)" "1.00"
esperar "S3 acepta 100 (limite superior)" "$(err P2_ED_100)" "NULL"
esperar "S3 guarda 100.00" "$(val P2_PCT_100)" "100.00"
esperar "S3 rechaza 0 con mensaje en espanol" "$(err P2_ED_0)" \
    "ERROR: LA CAPACIDAD DE PAGO DEBE ESTAR ENTRE 1 Y 100 POR CIENTO."
esperar "S3 0 rechazado no cambia el borrador" "$(val P2_SNAP_0)" "$(val P2_SNAP_100)"
esperar "S3 rechaza 100.01 con mensaje en espanol" "$(err P2_ED_101)" \
    "ERROR: LA CAPACIDAD DE PAGO DEBE ESTAR ENTRE 1 Y 100 POR CIENTO."
esperar "S3 100.01 rechazado no cambia el borrador" "$(val P2_SNAP_101)" "$(val P2_SNAP_100)"
esperar "S3 rechaza NULL con mensaje en espanol" "$(err P2_ED_NULL)" "ERROR: FALTA UN VALOR DE LA POLITICA."
esperar "S3 NULL rechazado no cambia el borrador" "$(val P2_SNAP_NULL)" "$(val P2_SNAP_100)"
esperar "S4 VENDEDOR: editar rechazado por la guarda" "$(err P2_VEND_ED)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S4 VENDEDOR: el borrador no cambia tras su intento" "$(val P2_VEND_SNAP)" "$(val P2_SNAP_NULL)"
esperar "S4 VENDEDOR: leer la vigente rechazado por la guarda" "$(err P2_VEND_LV)" \
    "ERROR: SIN PERMISO PARA ESTA OPERACION."
esperar "S3 editar con 20 sin error" "$(err P2_ED_20)" "NULL"
esperar "S1 publicar 20: sin error" "$(err P2_PUB)" "NULL"
esperar "S4 vigente publicada con 20.00" "$(fila P2_LV20 16)" "20.00"
esperar "S1 monto maximo 8000 de ingreso al 20 %: capacidad 1600" "$(fila P2_MM8 4)" "1600.00"
esperar "S1 monto maximo al 20 %: MONTO_MAXIMO 17000.00" "$(fila P2_MM8 9)" "17000.00"
esperar "S1 monto maximo con deuda al 20 %: capacidad 2000 (3000 - 1000)" "$(fila P2_MMD 4)" "2000.00"
esperar "S1 monto maximo con deuda al 20 %: MONTO_MAXIMO 21500.00" "$(fila P2_MMD 9)" "21500.00"
esperar "S1 cotizar cuota 2030 bajo 3000 al 20 %: OK" "$(fila P2_Q_OK 1)" "OK"
esperar "S1 cotizar cuota 4060 sobre 3000 al 20 %: mensaje exacto" "$(fila P2_Q_RECHAZO 2)" \
    "LA CUOTA ESTIMADA (RD\$4060.00) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$3000.00). AUMENTE LA INICIAL O EL PLAZO."
esperar "S1 cotizar con deuda: cuota 4060 sobre 2000 al 20 %: mensaje exacto" "$(fila P2_QD_RECHAZO 2)" \
    "LA CUOTA ESTIMADA (RD\$4060.00) SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$2000.00). AUMENTE LA INICIAL O EL PLAZO."
esperar "S1 alta cuota 4060 sobre 3000 al 20 %: mensaje exacto" "$(err P2_CR_RECHAZO)" \
    "ERROR: LA CUOTA ESTIMADA SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE (RD\$3000.00). AUMENTE LA INICIAL O EL PLAZO."
esperar "S1 alta rechazada al 20 % no deja contrato" "$(val P2_CR_RECHAZO_SIN)" "0"
esperar "S3 CHECK de la tabla rechaza 0 con su nombre (CK_POLITICA_CAPACIDAD_PCT)" \
    "$(err CK_TAB | grep -c 'CK_POLITICA_CAPACIDAD_PCT')" "1"
esperar "S3 CHECK rechazado no cambia el borrador" "$(val P2_SNAP_CK)" "$(val P2_SNAP_100)"

# ---------- Rollback (2027-01-02): su guarda mira TODAS las politicas, no solo vigente/borrador ----------
# Se ejecuta el encabezado real del rollback (la guarda; el DDL viene despues y no se toca) dentro
# de una transaccion que se revierte. historica: una politica no vigente con 40 -> debe negarse.
# todo30: sin esa fila -> no debe negarse.
ROLLBACK_CAP="${ROLLBACK_CAP:-$(dirname "$0")/migraciones/2027-01-02-capacidad-credito-rollback.sql}"
rollback_guarda() { # <caso: historica|todo30>
    local encabezado sql
    encabezado=$(awk '/^-- ---- Rutinas de main/{exit} {print}' "$ROLLBACK_CAP")
    sql="START TRANSACTION;
"
    if [ "$1" = historica ]; then
        sql+="INSERT INTO POLITICAS_CREDITO (NOMBRE, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, DIAS_GRACIA,
            REQUIERE_APROBACION, MONTO_APROBACION, BLOQUEAR_SI_VENCIDO, MORA_PCT, INCREMENTO_TASA_PUNTOS,
            INCREMENTO_TASA_MESES, TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO, CAPACIDAD_PCT, VIGENTE, ESTADO, ID_EMPLEADO_CREA)
            SELECT CONCAT(NOMBRE, ' ZZCP HIST'), INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, DIAS_GRACIA,
            REQUIERE_APROBACION, MONTO_APROBACION, BLOQUEAR_SI_VENCIDO, MORA_PCT, INCREMENTO_TASA_PUNTOS,
            INCREMENTO_TASA_MESES, TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO, 40.00, NULL, 'HISTORICA', ID_EMPLEADO_CREA
            FROM POLITICAS_CREDITO WHERE VIGENTE = 1;
"
    fi
    sql+="$encabezado
ROLLBACK;
"
    printf '%s' "$sql" | M
}
esperar "rollback se niega si una politica historica tiene 40 (no solo vigente/borrador)" \
    "$(rollback_guarda historica | grep -c '^ERROR .*NO SE REVIERTE SIN DECISION')" "1"
esperar "rollback no se niega con todas las politicas en 30" \
    "$(rollback_guarda todo30 | grep -c '^ERROR .*NO SE REVIERTE SIN DECISION')" "0"

if ! printf '%s\n' "$OUT" | grep -qE '^R\|FIN\|1$'; then
    falla "la corrida SQL no llego al final (rc=$rc)"
fi
if [ "$fallos" -ne 0 ]; then
    echo "Resultado: $fallos fallo(s)"
    exit 1
fi
echo 'Resultado: todo OK'
