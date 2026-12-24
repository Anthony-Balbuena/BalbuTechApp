#!/usr/bin/env bash
# S14.4 / L28: un solo fixture sintetico persistente en el laboratorio autorizado.
# No borra filas ni cambia triggers o turnos. Una segunda ejecucion se niega a
# crear otro fixture; requiere decision del propietario para cualquier limpieza.
set -u

DB_HOST="${DB_HOST:-}"
DB_PORT="${DB_PORT:-}"
DB_NAME="${DB_NAME:-}"
if [[ "$DB_HOST" != 127.0.0.1 || "$DB_PORT" != 3310 || "$DB_NAME" != BALBU_TECH_TEST_LAB ]]; then
    echo 'FALLO: requiere 127.0.0.1:3310/BALBU_TECH_TEST_LAB explicitamente.' >&2
    exit 2
fi
DB_USER="${DB_ADMIN_USER:?Falta DB_ADMIN_USER}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME" -N -B "$@"; }

# Los nombres y la cedula son reservados exclusivamente para este unico fixture.
# El lock serializa preflight/creacion entre instancias de esta misma prueba.
setup=$(M <<'SQL'
SET @lock = GET_LOCK('balbu-t4c-replay-fixture', 10);
DELIMITER //
BEGIN NOT ATOMIC
  IF @lock <> 1 OR @lock IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No se pudo reservar el fixture T4c';
  END IF;
  IF (SELECT COUNT(*) FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO') <> 1 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Se requiere exactamente un turno abierto';
  END IF;
  IF EXISTS (SELECT 1 FROM VENTAS WHERE FACTURA = 'ZZT4CREPLAY-V1')
     OR EXISTS (SELECT 1 FROM CLIENTES WHERE CEDULA = '00888800128' OR NOMBRE = 'ZZ T4C REPLAY CLIENTE')
     OR EXISTS (SELECT 1 FROM CATEGORIAS WHERE NOMBRE = 'ZZ T4C REPLAY CAT')
     OR EXISTS (SELECT 1 FROM PRODUCTOS WHERE CODIGO = 'ZZT4CREPLAY' OR NOMBRE = 'ZZ T4C REPLAY PRODUCTO')
     OR EXISTS (SELECT 1 FROM METODOS_PAGO WHERE NOMBRE = 'ZZ T4C REPLAY EFECTIVO')
     OR EXISTS (SELECT 1 FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZ T4C REPLAY PROMO') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Fixture T4c o marcador ya existe: no crear duplicado';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM MARCAS) OR NOT EXISTS (SELECT 1 FROM PROVEEDORES)
     OR NOT EXISTS (SELECT 1 FROM USUARIOS U JOIN ROLES R ON R.ID_ROL = U.ID_ROL
         JOIN ROL_PERMISO RP ON RP.ROL_NOMBRE = R.NOMBRE_ROL
         JOIN PERMISOS P ON P.ID_PERMISO = RP.ID_PERMISO
         WHERE U.ESTADO = 'ACTIVO' AND P.NOMBRE_PERMISO = 'CREDITO_COBRAR') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Faltan marca, proveedor o empleado autorizado';
  END IF;
END//
DELIMITER ;
START TRANSACTION;
SET @turno = (SELECT ID_TURNO FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO');
SET @emp = (SELECT U.ID_EMPLEADO FROM USUARIOS U JOIN ROLES R ON R.ID_ROL = U.ID_ROL
 JOIN ROL_PERMISO RP ON RP.ROL_NOMBRE = R.NOMBRE_ROL JOIN PERMISOS P ON P.ID_PERMISO = RP.ID_PERMISO
 WHERE U.ESTADO = 'ACTIVO' AND P.NOMBRE_PERMISO = 'CREDITO_COBRAR' ORDER BY U.ID_USUARIO LIMIT 1);
SET @mar = (SELECT ID_MARCA FROM MARCAS ORDER BY ID_MARCA LIMIT 1);
SET @prov = (SELECT ID_PROVEEDOR FROM PROVEEDORES ORDER BY ID_PROVEEDOR LIMIT 1);
INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZ T4C REPLAY CAT');
SET @cat = LAST_INSERT_ID();
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR, EXENTO_ITBIS)
VALUES ('ZZ T4C REPLAY PRODUCTO', 'Fixture persistente autorizado L28', 30000.00, 'ZZT4CREPLAY', @mar, @cat, @prov, 1);
SET @prod = LAST_INSERT_ID();
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES (@prod, 10, 1, 'ZZ T4C');
INSERT INTO CLIENTES (NOMBRE, CEDULA, TELEFONO, EMAIL) VALUES ('ZZ T4C REPLAY CLIENTE', '00888800128', '8095780128', 'zzt4creplay@fixture.test');
SET @cli = LAST_INSERT_ID();
INSERT INTO METODOS_PAGO (NOMBRE) VALUES ('ZZ T4C REPLAY EFECTIVO');
SET @met = LAST_INSERT_ID();
INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT, ID_CATEGORIA)
VALUES ('ZZ T4C REPLAY PROMO', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY, 10, @cat);
INSERT INTO TASAS_CREDITO (ID_PROMOCION, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
VALUES (LAST_INSERT_ID(), 1, 13, 0, NULL, 12);
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp, @cli, 0.00, 'ZZT4CREPLAY-V1', NOW());
SET @venta = LAST_INSERT_ID();
CALL SP_AGREGAR_DETALLE_VENTA(@venta, @prod, 1, @emp, 0.00);
CALL 24_SP_REGISTRAR_PAGO(@venta, @met, 6000.00, @emp, 6000.00, UUID());
SET @cal = JSON_ARRAY(
 JSON_OBJECT('numero',1,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 1 MONTH),'capital',3901.16,'interes',240.00),
 JSON_OBJECT('numero',2,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 2 MONTH),'capital',3940.17,'interes',200.99),
 JSON_OBJECT('numero',3,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 3 MONTH),'capital',3979.57,'interes',161.59),
 JSON_OBJECT('numero',4,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 4 MONTH),'capital',4019.37,'interes',121.79),
 JSON_OBJECT('numero',5,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 5 MONTH),'capital',4059.56,'interes',81.60),
 JSON_OBJECT('numero',6,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 6 MONTH),'capital',4100.17,'interes',41.00));
CALL 45_SP_CREAR_FINANCIAMIENTO(@venta, 6000.00, 6, 'MENSUAL', 12.000000, @cal, NULL, @emp, 0);
SET @fin = (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = @venta);
SET @clave = UUID();
DELIMITER //
BEGIN NOT ATOMIC
 IF @fin IS NULL OR @turno IS NULL THEN
   SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Fixture incompleto';
 END IF;
END//
DELIMITER ;
COMMIT;
SELECT CONCAT('##FIXTURE|', @fin, '|', @venta, '|', @met, '|', @emp, '|', @turno, '|', @clave);
DO RELEASE_LOCK('balbu-t4c-replay-fixture');
SQL
) || { echo 'FALLO: preflight o creacion del fixture; revisar marcadores antes de reintentar.' >&2; exit 1; }
fixture=$(printf '%s\n' "$setup" | awk -F'|' '$1 == "##FIXTURE" {print; exit}')
IFS='|' read -r marker fin venta met emp turno clave <<< "$fixture"
if [[ "$marker" != '##FIXTURE' || ! "$fin" =~ ^[0-9]+$ || ! "$venta" =~ ^[0-9]+$ || ! "$met" =~ ^[0-9]+$ || ! "$emp" =~ ^[0-9]+$ || ! "$turno" =~ ^[0-9]+$ || ! "$clave" =~ ^[0-9a-fA-F-]{36}$ ]]; then
    echo 'FALLO: IDs del fixture invalidos; inspeccionar marcador persistente.' >&2; exit 1
fi
echo "Fixture persistente L28: venta $venta, contrato $fin, turno existente $turno."

# Las conexiones anuncian su presencia con locks independientes y no llaman al
# SP hasta observar a la otra. Cada transaccion mantiene el bloqueo del contrato
# tres segundos tras el CALL, de modo que el competidor espera el primer commit.
tmp=$(mktemp -d "${TMPDIR:-/tmp}/credito-replay.XXXXXX") || exit 1
trap 'rm -f "$tmp/a" "$tmp/b"; rmdir "$tmp"' EXIT
worker() {
    local own="$1" peer="$2"
    M <<SQL
SET @ready = GET_LOCK('balbu-t4c-replay-$own', 10);
DELIMITER //
BEGIN NOT ATOMIC
 DECLARE n INT DEFAULT 0;
 IF @ready <> 1 OR @ready IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No se obtuvo lock de barrera'; END IF;
 WHILE IS_USED_LOCK('balbu-t4c-replay-$peer') IS NULL AND n < 150 DO
   DO SLEEP(0.1); SET n = n + 1;
 END WHILE;
 IF IS_USED_LOCK('balbu-t4c-replay-$peer') IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Timeout esperando otra conexion'; END IF;
END//
DELIMITER ;
SELECT CONCAT('##CONNECTION|', CONNECTION_ID());
START TRANSACTION;
SELECT '##RECEIPT';
CALL 45_SP_REGISTRAR_ABONO($fin, $met, 1000.00, $emp, $turno, '$clave');
SELECT '##END';
DO SLEEP(3);
COMMIT;
DO RELEASE_LOCK('balbu-t4c-replay-$own');
SQL
}
worker a b >"$tmp/a" 2>&1 & pa=$!
worker b a >"$tmp/b" 2>&1 & pb=$!
ra=0; rb=0
wait "$pa" || ra=$?
wait "$pb" || rb=$?
if (( ra != 0 || rb != 0 )); then
    echo "FALLO: conexiones (rc $ra/$rb); fixture persistente venta $venta; no reintentar a ciegas." >&2
    printf '%s\n' '--- conexion a ---' >&2; awk '{print}' "$tmp/a" >&2
    printf '%s\n' '--- conexion b ---' >&2; awk '{print}' "$tmp/b" >&2
    exit 1
fi
ca=$(awk -F'|' '$1 == "##CONNECTION" {print $2}' "$tmp/a")
cb=$(awk -F'|' '$1 == "##CONNECTION" {print $2}' "$tmp/b")
a=$(awk '/^##RECEIPT$/ {p=1; next} /^##END$/ {p=0} p' "$tmp/a")
b=$(awk '/^##RECEIPT$/ {p=1; next} /^##END$/ {p=0} p' "$tmp/b")
id=$(printf '%s\n' "$a" | awk -F'\t' 'NR==1 {print $2}')
if [[ ! "$ca" =~ ^[0-9]+$ || ! "$cb" =~ ^[0-9]+$ || "$ca" == "$cb" || ! "$id" =~ ^[0-9]+$ || "$a" != "$b" ]]; then
    echo 'FALLO: conexiones no distintas o recibos/IDs diferentes.' >&2; exit 1
fi
expected=$(printf 'EXITO: ABONO #%s REGISTRADO. SALDO RESTANTE: 23000.00.\t%s\t%s\t%s\t1000.00\t23000.00\tACTIVO\n1\t0.00\t0.00\t1000.00' "$id" "$id" "$fin" "$venta")
if [[ "$a" != "$expected" ]]; then
    echo "FALLO: recibo o desglose inesperado: $a" >&2; exit 1
fi
state=$(M -e "SELECT CONCAT((SELECT COUNT(*) FROM PAGOS WHERE CLAVE_IDEMPOTENCIA = '$clave'), '|', (SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA = $venta), '|', (SELECT COUNT(*) FROM APLICACIONES_PAGO WHERE ID_PAGO = $id), '|', (SELECT COALESCE(SUM(CAPITAL_APLICADO + INTERES_APLICADO + MORA_APLICADA),0) FROM APLICACIONES_PAGO WHERE ID_PAGO = $id), '|', (SELECT SUM(PENDIENTE_TOTAL) FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = $fin));") || { echo 'FALLO: no se pudo comprobar estado persistido.' >&2; exit 1; }
if [[ "$state" != '1|2|1|1000.00|23000.00' ]]; then
    echo "FALLO: pagos/aplicaciones/saldo inesperados: $state" >&2; exit 1
fi
echo "OK: dos conexiones ($ca, $cb), un abono $id, un desglose y saldo 23000.00."
