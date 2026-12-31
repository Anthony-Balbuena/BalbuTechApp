#!/usr/bin/env bash
# Promociones de venta T1a: tipo y valor de descuento en la promocion (S1, S2, S3).
#
# Cubre por la interfaz publica (45_SP_CREAR/EDITAR_PROMOCION_V3, V2, legacy, LEER, LISTAR):
#   - alta con PORCENTAJE, MONTO (por unidad) y NINGUNO (solo condiciones de credito);
#   - rechazos con su mensaje, sin crear ni cambiar filas;
#   - edicion V3 cambia el descuento; edicion V2 y alta legacy no lo pierden ni lo inventan;
#   - LEER y LISTAR agregan TIPO_DESCUENTO y VALOR_DESCUENTO al final;
#   - VENDEDOR no puede crear ni editar con V3.
# Toda la fixture vive en una transaccion que se revierte al final (ROLLBACK).
# Solo corre contra el laboratorio configurado explicitamente.
# Uso: DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH_TEST_LAB DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... bash db/test-promociones-descuento.sh
set -u
if [[ ${DB_HOST-} != 127.0.0.1 || ${DB_PORT-} != 3310 || ${DB_NAME-} != BALBU_TECH_TEST_LAB ]]; then
    echo 'ERROR: configurar explicitamente 127.0.0.1:3310/BALBU_TECH_TEST_LAB.' >&2
    exit 2
fi
: "${DB_ADMIN_USER:?Falta DB_ADMIN_USER}" "${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
source "$(dirname "$0")/lib-sesion-prueba.sh" || exit 1
IFS= read -r run_id < /proc/sys/kernel/random/uuid || exit 1
run_id=${run_id//-/}
sesion_gerente=$(sesion_prueba_sql "desc$run_id" GERENTE) || exit 1
sesion_vendedor=$(sesion_prueba_sql "dven$run_id" VENDEDOR) || exit 1
sesion_vendedor=${sesion_vendedor//zzsesion@test.local/zzsesionv@test.local}
sesion_vendedor=${sesion_vendedor//8097779042/8097779043}
tmp=$(mktemp -d) || exit 1
trap 'rm -f "$tmp/stdout" "$tmp/stderr"; rmdir "$tmp"' EXIT

# Foto de una promocion: todas las columnas que el alta y la edicion pueden tocar.
FOTO="JSON_ARRAY(NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, ID_CATEGORIA, ID_PRODUCTO, ID_MARCA, ESTADO, TIPO_DESCUENTO, VALOR_DESCUENTO)"

MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
    -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --default-character-set=utf8mb4 \
    -N -B --database="$DB_NAME" >"$tmp/stdout" 2>"$tmp/stderr" <<SQL
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;
START TRANSACTION;
$sesion_gerente
DELIMITER //
SET @run = '$run_id'//
-- Alta V3: porcentaje, monto por unidad y sin descuento.
SET @n1 = CONCAT('ZZ DESC PCT ', @run)//
CALL 45_SP_CREAR_PROMOCION_V3(@n1, '2097-01-01', '2097-01-31', NULL, NULL, NULL, NULL, NULL, 'PORCENTAJE', 10.00)//
SET @p1 = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = @n1)//
SELECT IF((SELECT TIPO_DESCUENTO = 'PORCENTAJE' AND VALOR_DESCUENTO = 10.00 AND ESTADO = 'INACTIVA' FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p1), 'OK: alta porcentaje', 'FALLO: alta porcentaje')//
SET @n2 = CONCAT('ZZ DESC MONTO ', @run)//
CALL 45_SP_CREAR_PROMOCION_V3(@n2, '2097-01-01', '2097-01-31', NULL, NULL, NULL, NULL, NULL, 'MONTO', 500.00)//
SET @p2 = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = @n2)//
SELECT IF((SELECT TIPO_DESCUENTO = 'MONTO' AND VALOR_DESCUENTO = 500.00 FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p2), 'OK: alta monto', 'FALLO: alta monto')//
SET @n3 = CONCAT('ZZ DESC NINGUNO ', @run)//
CALL 45_SP_CREAR_PROMOCION_V3(@n3, '2097-01-01', '2097-01-31', NULL, NULL, 20.00, 12, NULL, 'NINGUNO', NULL)//
SET @p3 = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = @n3)//
SELECT IF((SELECT TIPO_DESCUENTO = 'NINGUNO' AND VALOR_DESCUENTO IS NULL AND INICIAL_MINIMA_PCT = 20.00 AND PLAZO_MAXIMO_MESES = 12 FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p3), 'OK: alta solo credito', 'FALLO: alta solo credito')//
-- Alta legacy: queda sin descuento.
SET @n4 = CONCAT('ZZ DESC LEGACY ', @run)//
CALL 45_SP_CREAR_PROMOCION(@n4, '2097-01-01', '2097-01-31', NULL, NULL, NULL, NULL)//
SET @p4 = (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = @n4)//
SELECT IF((SELECT TIPO_DESCUENTO = 'NINGUNO' AND VALOR_DESCUENTO IS NULL FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p4), 'OK: legacy sin descuento', 'FALLO: legacy sin descuento')//
-- Rechazos: mensaje exacto, sin filas nuevas y sin cambiar las existentes.
CREATE TEMPORARY TABLE ZZ_RECHAZOS (N INT, TIPO VARCHAR(20), VALOR DECIMAL(10,2), MSG VARCHAR(200))//
INSERT INTO ZZ_RECHAZOS VALUES
 (1, 'PORCENTAJE', 0.00, 'ERROR: EL PORCENTAJE DE DESCUENTO DEBE ESTAR ENTRE 0.01 Y 100.'),
 (2, 'PORCENTAJE', 100.01, 'ERROR: EL PORCENTAJE DE DESCUENTO DEBE ESTAR ENTRE 0.01 Y 100.'),
 (3, 'PORCENTAJE', NULL, 'ERROR: EL PORCENTAJE DE DESCUENTO DEBE ESTAR ENTRE 0.01 Y 100.'),
 (4, 'MONTO', 0.00, 'ERROR: EL MONTO DE DESCUENTO DEBE SER MAYOR A 0.'),
 (5, 'MONTO', -5.00, 'ERROR: EL MONTO DE DESCUENTO DEBE SER MAYOR A 0.'),
 (6, 'NINGUNO', 5.00, 'ERROR: UNA PROMOCION SIN DESCUENTO NO LLEVA VALOR.'),
 (7, 'REGALO', 5.00, 'ERROR: EL TIPO DE DESCUENTO NO ES VALIDO.'),
 (8, NULL, NULL, 'ERROR: EL TIPO DE DESCUENTO NO ES VALIDO.')//
BEGIN NOT ATOMIC
 DECLARE i INT DEFAULT 1;
 DECLARE v_tipo VARCHAR(20); DECLARE v_valor DECIMAL(10,2); DECLARE v_msg VARCHAR(200);
 WHILE i <= 8 DO
   SELECT TIPO, VALOR, MSG INTO v_tipo, v_valor, v_msg FROM ZZ_RECHAZOS WHERE N = i;
   SET @cuenta = (SELECT COUNT(*) FROM PROMOCIONES_CREDITO);
   SET @err = NULL;
   BEGIN
     DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
     CALL 45_SP_CREAR_PROMOCION_V3(CONCAT('ZZ DESC MAL ', @run), '2097-01-01', '2097-01-31', NULL, NULL, NULL, NULL, NULL, v_tipo, v_valor);
   END;
   SELECT IF(@err = v_msg AND @cuenta = (SELECT COUNT(*) FROM PROMOCIONES_CREDITO),
             CONCAT('OK: alta rechazada ', i), CONCAT('FALLO: alta rechazada ', i, ': ', IFNULL(@err, 'NULL')));
   SET @antes = (SELECT $FOTO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p1);
   SET @err = NULL;
   BEGIN
     DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
     CALL 45_SP_EDITAR_PROMOCION_V3(@p1, @n1, '2097-01-01', '2097-01-31', NULL, NULL, NULL, NULL, NULL, v_tipo, v_valor);
   END;
   SELECT IF(@err = v_msg AND @antes = (SELECT $FOTO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p1),
             CONCAT('OK: edicion rechazada ', i), CONCAT('FALLO: edicion rechazada ', i, ': ', IFNULL(@err, 'NULL')));
   SET i = i + 1;
 END WHILE;
END//
DROP TEMPORARY TABLE ZZ_RECHAZOS//
-- Edicion V3 cambia el descuento.
CALL 45_SP_EDITAR_PROMOCION_V3(@p1, @n1, '2097-01-01', '2097-01-31', NULL, NULL, NULL, NULL, NULL, 'MONTO', 250.50)//
SELECT IF((SELECT TIPO_DESCUENTO = 'MONTO' AND VALOR_DESCUENTO = 250.50 FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p1), 'OK: edicion v3', 'FALLO: edicion v3')//
-- Edicion V2 conserva el descuento que ya tenia.
CALL 45_SP_EDITAR_PROMOCION_V2(@p2, @n2, '2097-02-01', '2097-02-28', NULL, NULL, NULL, NULL, NULL)//
SELECT IF((SELECT TIPO_DESCUENTO = 'MONTO' AND VALOR_DESCUENTO = 500.00 AND FECHA_INICIO = '2097-02-01' FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p2), 'OK: v2 conserva descuento', 'FALLO: v2 conserva descuento')//
-- Edicion legacy tambien lo conserva.
CALL 45_SP_EDITAR_PROMOCION(@p2, @n2, '2097-03-01', '2097-03-31', NULL, NULL, NULL, NULL)//
SELECT IF((SELECT TIPO_DESCUENTO = 'MONTO' AND VALOR_DESCUENTO = 500.00 AND FECHA_INICIO = '2097-03-01' FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p2), 'OK: legacy conserva descuento', 'FALLO: legacy conserva descuento')//
DELIMITER ;
-- LEER y LISTAR: las dos columnas nuevas van al final.
SELECT '##LEER';
CALL 45_SP_LEER_PROMOCION(@p2);
SELECT '##LISTAR';
CALL 45_SP_LISTAR_PROMOCIONES();
SELECT '##FIN_LISTAR', @p2;
$sesion_vendedor
DELIMITER //
SET @antes = (SELECT $FOTO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p1)//
SET @cuenta = (SELECT COUNT(*) FROM PROMOCIONES_CREDITO)//
SET @err = NULL//
BEGIN NOT ATOMIC DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
CALL 45_SP_CREAR_PROMOCION_V3(CONCAT('ZZ DESC VEND ', @run), '2097-01-01', '2097-01-31', NULL, NULL, NULL, NULL, NULL, 'PORCENTAJE', 5.00); END//
SELECT IF(@err = 'ERROR: SIN PERMISO PARA ESTA OPERACION.' AND @cuenta = (SELECT COUNT(*) FROM PROMOCIONES_CREDITO), 'OK: vendedor no crea', CONCAT('FALLO: vendedor no crea: ', IFNULL(@err, 'NULL')))//
SET @err = NULL//
BEGIN NOT ATOMIC DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err = MESSAGE_TEXT;
CALL 45_SP_EDITAR_PROMOCION_V3(@p1, @n1, '2097-01-01', '2097-01-31', NULL, NULL, NULL, NULL, NULL, 'PORCENTAJE', 5.00); END//
SELECT IF(@err = 'ERROR: SIN PERMISO PARA ESTA OPERACION.' AND @antes = (SELECT $FOTO FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = @p1), 'OK: vendedor no edita', CONCAT('FALLO: vendedor no edita: ', IFNULL(@err, 'NULL')))//
DELIMITER ;
ROLLBACK;
SELECT '##FIN';
SQL
rc=$?
out=$(sed -E 's/[0-9a-f]{64}/[TOKEN REDACTADO]/g' "$tmp/stdout")
err=$(<"$tmp/stderr")

fallos=0
check() { if [[ $2 == "$3" ]]; then echo "OK: $1"; else echo "FALLO: $1 (obtenido: ${2:-<vacio>}; esperado: $3)"; fallos=$((fallos + 1)); fi; }

# Lineas OK/FALLO de las aserciones SQL.
grep -E '^(OK|FALLO): ' <<<"$out"
fallos=$((fallos + $(grep -c '^FALLO: ' <<<"$out")))
check "aserciones SQL" "$(grep -c '^OK: ' <<<"$out")" 25

# LEER: la cabecera de la promocion termina en MONTO y 500.00.
leer=$(awk '$0=="##LEER"{f=1;next} f{print;exit}' <<<"$out")
check "LEER termina en TIPO_DESCUENTO y VALOR_DESCUENTO" "$(awk -F'\t' '{print $(NF-1)"|"$NF}' <<<"$leer")" "MONTO|500.00"
# LISTAR: la fila de la promocion termina igual.
p2=$(awk -F'\t' '$1=="##FIN_LISTAR"{print $2}' <<<"$out")
fila=$(awk -F'\t' -v id="$p2" '$0=="##LISTAR"{f=1;next} $1=="##FIN_LISTAR"{f=0} f && $1==id{print;exit}' <<<"$out")
check "LISTAR termina en TIPO_DESCUENTO y VALOR_DESCUENTO" "$(awk -F'\t' '{print $(NF-1)"|"$NF}' <<<"$fila")" "MONTO|500.00"
check "corrida completa" "$(tail -n1 <<<"$out")" "##FIN"
check "mariadb sin error" "$rc|$err" "0|"

if [[ $fallos -eq 0 ]]; then echo "Resultado: todo OK"; else echo "Resultado: $fallos fallo(s)"; exit 1; fi
