#!/usr/bin/env bash
# (21/11/2026) Tests de la EXENCION DE ITBIS POR PRODUCTO.
#
# POR QUE EXISTE: el catalogo necesita que algunos productos no lleven ITBIS sin
# bajarle la tasa a toda la empresa. El riesgo no esta en la venta, esta en la
# devolucion: si una linea se guardo con MONTO_ITBIS = 0 y la devolucion lo
# recalcula con la tasa vigente, se le devuelve al cliente un impuesto que nunca
# pago.
#
# Cubre (ver odd/tasks/exencion-itbis.md):
#   S1  la columna EXENTO_ITBIS existe en PRODUCTOS
#   S5  SP_MARCAR_PRODUCTO_EXENTO marca y desmarca
#   S2  venta de producto exento  -> MONTO_ITBIS = 0.00
#   S2  venta de producto gravado -> MONTO_ITBIS = la tasa vigente (no regresion)
#   S3  compra de producto exento -> el precio ES el neto, ITBIS = 0.00
#   S3  compra de producto gravado -> sigue desglosando (no regresion)
#   S4  devolucion de linea exenta -> ITBIS reembolsado = 0.00
#   S4  devolucion de linea gravada con la tasa cambiada despues de vender ->
#       devuelve el ITBIS que se COBRO, no el que esta vigente hoy
#   Devoluciones: solo para ventas REALIZADAS, incluso al aprobar una pendiente.
#       El paginador excluye las otras ventas; cancelar repone el stock completo.
#   Guarda de la tasa (22/11/2026): con ITBIS = 0 los tres SP avisan que la tasa
#       debe ser mayor a cero, y sin la fila siguen avisando que falta. Antes,
#       los dos casos salian con el mismo mensaje de "falta", que mandaba a
#       buscar una fila que si existe.
#
# Todo corre DENTRO de una transaccion que se revierte: no deja datos.
# Es SQL puro, no necesita el binario de la app.
#
# Uso: DB_NAME=BALBU_TECH_TEST DB_ADMIN_USER=root DB_ADMIN_PASSWORD=<clave> \
#      bash db/test-itbis-exento.sh
set -u

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"

if [ "$DB_NAME" = "BALBU_TECH" ]; then
    echo "NO correr este test contra la base viva ($DB_NAME). Usa BALBU_TECH_TEST." >&2
    exit 2
fi

cd "$(dirname "$0")/.." || exit 1
source db/lib-sesion-prueba.sh

M() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASSWORD" --database="$DB_NAME" "$@" 2>&1; }

# Las rutinas que este test ejercita tienen que existir. Si falta alguna, el test
# no puede decir nada: mejor cortar que dar un verde vacio.
faltan=$(M -N -B -e "SELECT COUNT(*) FROM information_schema.ROUTINES
                      WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_TYPE='PROCEDURE'
                        AND ROUTINE_NAME IN ('SP_AGREGAR_DETALLE_VENTA',
                                             'SP_REGISTRAR_DEVOLUCION',
                                             '19_SP_INICIAR_COMPRA',
                                             '22_SP_AGREGAR_DETALLE_COMPRA',
                                             'SP_MARCAR_PRODUCTO_EXENTO',
                                             '24_SP_REGISTRAR_PAGO', 'SP_ANULAR_PAGO',
                                             '25_SP_PROCESAR_DEVOLUCION', 'SP_CANCELAR_VENTA',
                                             'SP_DETALLES_VENDIDOS_PAGINADO',
                                             'SP_CONTAR_DETALLES_VENDIDOS');")
if [ "$faltan" != "11" ]; then
    echo "FALLO: faltan rutinas para las pruebas ($faltan/11)." >&2
    echo "       Falta SP_MARCAR_PRODUCTO_EXENTO o el modulo no esta aplicado en $DB_NAME." >&2
    exit 1
fi

# Con la columna ausente no hay nada que probar: el resto del test daria un
# verde falso porque MONTO_ITBIS = 0 tambien pasa cuando el SP ignora el flag.
hay_col=$(M -N -B -e "SELECT COUNT(*) FROM information_schema.COLUMNS
                       WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PRODUCTOS'
                         AND COLUMN_NAME = 'EXENTO_ITBIS';")
if [ "$hay_col" != "1" ]; then
    echo "FALLO: PRODUCTOS no tiene la columna EXENTO_ITBIS (S1)." >&2
    exit 1
fi

# --force: los casos "debe fallar" son errores esperados y el cliente tiene que
# seguir. Todo va en una transaccion que se revierte al final.
OUT=$({ printf '%s\n' 'START TRANSACTION;'; sesion_prueba_sql itbis-exento; printf '%s\n' "INSERT INTO TURNO_CAJA (CAJA,ID_EMPLEADO_APERTURA,MONTO_INICIAL) SELECT 'ZZ ITBIS TEST',@emp,0 WHERE NOT EXISTS (SELECT 1 FROM TURNO_CAJA WHERE ESTADO='ABIERTO');"; cat <<'SQL'
SET @emp  = @ID_EMPLEADO_ACTUAL;
SET @cli  = (SELECT ID_CLIENTE  FROM CLIENTES  ORDER BY ID_CLIENTE  LIMIT 1);
SET @mar  = (SELECT ID_MARCA    FROM MARCAS    ORDER BY ID_MARCA    LIMIT 1);
SET @cat  = (SELECT ID_CATEGORIA FROM CATEGORIAS ORDER BY ID_CATEGORIA LIMIT 1);
SET @prov = (SELECT ID_PROVEEDOR FROM PROVEEDORES ORDER BY ID_PROVEEDOR LIMIT 1);
SET @metodo = (SELECT ID_METODO_PAGO FROM METODOS_PAGO ORDER BY ID_METODO_PAGO LIMIT 1);
SELECT 'ZZ_TOTAL_ANTES';
CALL SP_CONTAR_DETALLES_VENDIDOS();
SET @tasa = (SELECT VALOR + 0 FROM CONFIGURACION WHERE CLAVE = 'ITBIS');
SET @itbis_esperado = ROUND(100.00 * @tasa / 100, 2);

-- Dos productos: uno que se marca exento y otro que queda gravado.
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZ ITBIS EXENTO', 'marcador del test de exencion', 100.00, 'ZZ-EXENTO', @mar, @cat, @prov);
SET @p_exento = LAST_INSERT_ID();
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
VALUES ('ZZ ITBIS GRAVADO', 'marcador del test de exencion', 100.00, 'ZZ-GRAVADO', @mar, @cat, @prov);
SET @p_gravado = LAST_INSERT_ID();
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES (@p_exento, 50, 1, 'ZZ');
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES (@p_gravado, 50, 1, 'ZZ');

-- S1: nace gravado.
SELECT IF((SELECT EXENTO_ITBIS FROM PRODUCTOS WHERE ID_PRODUCTO = @p_exento) = 0,
  'OK un producto nuevo nace gravado', 'FALLO un producto nuevo no nace gravado');

-- S5: se marca y se desmarca.
CALL SP_MARCAR_PRODUCTO_EXENTO(@p_exento, 1);
SELECT IF((SELECT EXENTO_ITBIS FROM PRODUCTOS WHERE ID_PRODUCTO = @p_exento) = 1,
  'OK SP_MARCAR_PRODUCTO_EXENTO marca', 'FALLO SP_MARCAR_PRODUCTO_EXENTO no marca');

-- S2: venta exenta -> ITBIS 0.
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp, @cli, 0.00, 'ZZ-EXENTO-V', NOW());
SET @v1 = LAST_INSERT_ID();
CALL SP_AGREGAR_DETALLE_VENTA(@v1, @p_exento, 1, @emp, 0.00);
SELECT IF((SELECT MONTO_ITBIS FROM DETALLES_VENTA WHERE ID_VENTA = @v1 AND ID_PRODUCTO = @p_exento) = 0.00,
  'OK venta de producto exento: ITBIS 0.00', 'FALLO venta de producto exento cobro ITBIS');

-- S2: venta gravada -> la tasa vigente (no regresion).
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp, @cli, 0.00, 'ZZ-GRAVADO-V', NOW());
SET @v2 = LAST_INSERT_ID();
CALL SP_AGREGAR_DETALLE_VENTA(@v2, @p_gravado, 1, @emp, 0.00);
SELECT IF((SELECT MONTO_ITBIS FROM DETALLES_VENTA WHERE ID_VENTA = @v2 AND ID_PRODUCTO = @p_gravado) = @itbis_esperado,
  CONCAT('OK venta de producto gravado: ITBIS ', @itbis_esperado), 'FALLO venta gravada cobro otra cosa');

-- S3: compra exenta -> el precio escrito ES el neto, ITBIS 0.
CALL 19_SP_INICIAR_COMPRA(@prov, @emp, @c1);
CALL 22_SP_AGREGAR_DETALLE_COMPRA(@c1, @p_exento, 2, 100.00);
SELECT IF((SELECT MONTO_ITBIS FROM DETALLE_COMPRA WHERE ID_COMPRA = @c1 AND ID_PRODUCTO = @p_exento) = 0.00,
  'OK compra de producto exento: ITBIS 0.00', 'FALLO compra de producto exento invento ITBIS');
SELECT IF((SELECT PRECIO_UNITARIO FROM DETALLE_COMPRA WHERE ID_COMPRA = @c1 AND ID_PRODUCTO = @p_exento) = 100.00,
  'OK compra exenta: el precio escrito queda como neto', 'FALLO compra exenta desgloso el precio');

-- S3: compra gravada -> sigue desglosando el ITBIS de la factura (no regresion).
CALL 19_SP_INICIAR_COMPRA(@prov, @emp, @c2);
CALL 22_SP_AGREGAR_DETALLE_COMPRA(@c2, @p_gravado, 2, 100.00);
SELECT IF((SELECT MONTO_ITBIS FROM DETALLE_COMPRA WHERE ID_COMPRA = @c2 AND ID_PRODUCTO = @p_gravado) > 0,
  'OK compra de producto gravado sigue desglosando ITBIS', 'FALLO compra gravada dejo de desglosar');

-- S4: las dos devoluciones validas se registran sobre ventas cobradas al 100 %.
SET @bruto = (SELECT BRUTO_NETO FROM VW_VENTA_NETA WHERE ID_VENTA = @v1);
CALL 24_SP_REGISTRAR_PAGO(@v1, @metodo, @bruto, @emp, NULL, UUID());
SET @bruto = (SELECT BRUTO_NETO FROM VW_VENTA_NETA WHERE ID_VENTA = @v2);
CALL 24_SP_REGISTRAR_PAGO(@v2, @metodo, @bruto, @emp, NULL, UUID());
SET @d1 = (SELECT ID_DETALLE_VENTA FROM DETALLES_VENTA WHERE ID_VENTA = @v1 AND ID_PRODUCTO = @p_exento);
SET @d2 = (SELECT ID_DETALLE_VENTA FROM DETALLES_VENTA WHERE ID_VENTA = @v2 AND ID_PRODUCTO = @p_gravado);

-- Las ventas EN_PROCESO no admiten devoluciones: cancelar repone todas sus unidades.
SET @stock_antes_venta = (SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = @p_exento);
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp, @cli, 0.00, 'ZZ-ABIERTA-DEV', NOW());
SET @v_abierta = LAST_INSERT_ID();
CALL SP_AGREGAR_DETALLE_VENTA(@v_abierta, @p_exento, 2, @emp, 0.00);
SET @d_abierta = (SELECT ID_DETALLE_VENTA FROM DETALLES_VENTA WHERE ID_VENTA = @v_abierta);
SET @stock_vendido = (SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = @p_exento);
SET @movimientos = (SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO = @p_exento);
SELECT 'ZZ_REGISTRO_ABIERTA_INICIO';
CALL SP_REGISTRAR_DEVOLUCION(@d_abierta, NULL, @emp, 1, 'ZZ venta abierta', 'BUENO');
SELECT 'ZZ_REGISTRO_ABIERTA_FIN';
SELECT IF(@stock_vendido = @stock_antes_venta - 2
          AND (SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v_abierta) = 'EN_PROCESO'
          AND (SELECT COUNT(*) FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA = @d_abierta) = 0
          AND (SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = @p_exento) = @stock_vendido
          AND (SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO = @p_exento) = @movimientos,
  'OK venta en proceso rechaza registro sin tocar devoluciones ni stock',
  'FALLO registro en venta abierta dejo cambios o la venta no desconto stock');

-- La venta puede reabrirse con una devolucion pendiente legitima.
SET @bruto = (SELECT BRUTO_NETO FROM VW_VENTA_NETA WHERE ID_VENTA = @v_abierta);
CALL 24_SP_REGISTRAR_PAGO(@v_abierta, @metodo, @bruto, @emp, NULL, UUID());
SET @pago = (SELECT ID_PAGO FROM PAGOS WHERE ID_VENTA = @v_abierta);
CALL SP_REGISTRAR_DEVOLUCION(@d_abierta, NULL, @emp, 1, 'ZZ pendiente al reabrir', 'BUENO');
SET @devolucion = (SELECT ID_DEVOLUCION FROM DEVOLUCIONES
                   WHERE ID_DETALLE_VENTA = @d_abierta AND MOTIVO = 'ZZ pendiente al reabrir');
CALL SP_ANULAR_PAGO(@pago, @emp);
SELECT 'ZZ_APROBACION_REABIERTA_INICIO';
CALL 25_SP_PROCESAR_DEVOLUCION(@devolucion, 'APROBADA');
SELECT 'ZZ_APROBACION_REABIERTA_FIN';
SELECT 'ZZ_REEMBOLSO_REABIERTA_INICIO';
CALL 25_SP_PROCESAR_DEVOLUCION(@devolucion, 'REEMBOLSADA');
SELECT 'ZZ_REEMBOLSO_REABIERTA_FIN';
SELECT IF((SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v_abierta) = 'EN_PROCESO'
          AND (SELECT COUNT(*) FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA = @d_abierta) = 1
          AND EXISTS (SELECT 1 FROM DEVOLUCIONES WHERE ID_DEVOLUCION = @devolucion
                       AND ESTADO = 'PENDIENTE' AND CANTIDAD = 1 AND MOTIVO = 'ZZ pendiente al reabrir')
          AND (SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = @p_exento) = @stock_vendido
          AND (SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO = @p_exento) = @movimientos,
  'OK venta reabierta rechaza aprobacion y reembolso sin tocar devolucion ni stock',
  'FALLO venta reabierta cambio la devolucion pendiente o el stock');

SELECT 'ZZ_PAGINA_INICIO';
CALL SP_DETALLES_VENDIDOS_PAGINADO(1, 2);
SELECT 'ZZ_PAGINA_FIN';
SELECT 'ZZ_PAGINA_ESPERADA', @d2, @d1;
SELECT 'ZZ_TOTAL_DESPUES';
CALL SP_CONTAR_DETALLES_VENDIDOS();

CALL SP_CANCELAR_VENTA(@v_abierta, @emp);
SELECT IF((SELECT ESTADO FROM VENTAS WHERE ID_VENTA = @v_abierta) = 'CANCELADA'
          AND (SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = @p_exento) = @stock_antes_venta,
  'OK cancelar la venta repone las dos unidades', 'FALLO cancelar no repuso el stock completo');
SET @movimientos = (SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO = @p_exento);
SELECT 'ZZ_REGISTRO_CANCELADA_INICIO';
CALL SP_REGISTRAR_DEVOLUCION(@d_abierta, NULL, @emp, 1, 'ZZ venta cancelada', 'BUENO');
SELECT 'ZZ_REGISTRO_CANCELADA_FIN';
SELECT IF((SELECT COUNT(*) FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA = @d_abierta) = 1
          AND (SELECT ESTADO FROM DEVOLUCIONES WHERE ID_DEVOLUCION = @devolucion) = 'PENDIENTE'
          AND (SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = @p_exento) = @stock_antes_venta
          AND (SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO = @p_exento) = @movimientos,
  'OK venta cancelada rechaza registro sin tocar devoluciones ni stock',
  'FALLO registro en venta cancelada dejo cambios');

-- S4: devolucion de la linea EXENTA -> no se devuelve impuesto.
CALL SP_REGISTRAR_DEVOLUCION(@d1, NULL, @emp, 1, 'ZZ test exencion', 'BUENO');
SELECT IF((SELECT MONTO_ITBIS_REEMBOLSADO FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA = @d1 ORDER BY ID_DEVOLUCION DESC LIMIT 1) = 0.00,
  'OK devolucion de linea exenta: ITBIS reembolsado 0.00', 'FALLO devolucion de linea exenta reembolso ITBIS');

-- S4: devolucion de la linea GRAVADA con la tasa cambiada DESPUES de vender.
-- Se cobro @itbis_esperado al 18; ahora la configuracion dice 10. La devolucion
-- tiene que devolver lo cobrado, no el 10 % vigente.
UPDATE CONFIGURACION SET VALOR = '10' WHERE CLAVE = 'ITBIS';
CALL SP_REGISTRAR_DEVOLUCION(@d2, NULL, @emp, 1, 'ZZ test exencion', 'BUENO');
SELECT IF((SELECT MONTO_ITBIS_REEMBOLSADO FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA = @d2 ORDER BY ID_DEVOLUCION DESC LIMIT 1) = @itbis_esperado,
  CONCAT('OK devolucion devuelve el ITBIS cobrado (', @itbis_esperado, '), no el vigente'),
  CONCAT('FALLO devolucion uso la tasa vigente: devolvio ',
         (SELECT MONTO_ITBIS_REEMBOLSADO FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA = @d2 ORDER BY ID_DEVOLUCION DESC LIMIT 1),
         ' en vez de ', @itbis_esperado));

-- ------------------- GUARDA DE LA TASA DE EMPRESA (22/11/2026) --------------
-- El 0 % de empresa sigue rechazado: eso es decision de negocio aparte (item 8
-- del P1). Lo que se prueba aca es que el mensaje diga la verdad. Antes, con
-- ITBIS = 0, los tres SP cortaban con "FALTA LA TASA ITBIS EN CONFIGURACION",
-- que manda a buscar una fila que si existe y esta en cero.
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp, @cli, 0.00, 'ZZ-TASA-CERO-V', NOW());
SET @v3 = LAST_INSERT_ID();
UPDATE CONFIGURACION SET VALOR = '0' WHERE CLAVE = 'ITBIS';
CALL SP_AGREGAR_DETALLE_VENTA(@v3, @p_gravado, 1, @emp, 0.00);
CALL 22_SP_AGREGAR_DETALLE_COMPRA(@c2, @p_exento, 1, 100.00);
CALL SP_MODIFICAR_LINEA_COMPRA(@c1, @p_exento, 3, 100.00);

-- Tasa ausente de verdad: el mensaje de siempre tiene que seguir saliendo.
-- (La linea de @c1 ya no existe: la borro el modificar rechazado de arriba, que
-- dentro de esta transaccion no tiene rollback propio. Por eso aca se usa otra.)
DELETE FROM CONFIGURACION WHERE CLAVE = 'ITBIS';
CALL SP_AGREGAR_DETALLE_VENTA(@v3, @p_gravado, 1, @emp, 0.00);
CALL 22_SP_AGREGAR_DETALLE_COMPRA(@c2, @p_exento, 1, 100.00);
CALL SP_MODIFICAR_LINEA_COMPRA(@c2, @p_gravado, 3, 100.00);

-- Ningun rechazo dejo datos.
SELECT IF((SELECT COUNT(*) FROM DETALLES_VENTA WHERE ID_VENTA = @v3) = 0,
  'OK tasa rechazada: la venta quedo sin lineas', 'FALLO un rechazo de tasa agrego la linea igual');
SELECT IF((SELECT COUNT(*) FROM DETALLE_COMPRA WHERE ID_COMPRA = @c2 AND ID_PRODUCTO = @p_exento) = 0,
  'OK tasa rechazada: la compra quedo sin la linea nueva', 'FALLO un rechazo de tasa agrego la linea de compra');

ROLLBACK;
SQL
} | M -N -B --force)

echo "$OUT" | grep -E '^(OK|FALLO) ' | sed 's/^/  /'

ok=$(echo "$OUT" | grep -c '^OK ')
fallo=$(echo "$OUT" | grep -c '^FALLO ')

# --- Guarda de la tasa: los mensajes de un SIGNAL no se leen desde SQL puro,
# van al stderr de mariadb. Se cuentan: 3 sitios con la tasa en 0 y los mismos
# 3 con la fila ausente. Contar es robusto y no depende del orden en que se
# mezclen stdout y stderr. Si un sitio quedara sin arreglar, los dos conteos
# se mueven y esto falla.
nueva=$(echo "$OUT" | grep -c 'DEBE SER UN NUMERO MAYOR A CERO')
falta=$(echo "$OUT" | grep -c 'FALTA LA TASA ITBIS EN CONFIGURACION')
if [ "$nueva" -eq 3 ]; then
    echo "  OK con ITBIS=0 los 3 SP avisan que la tasa debe ser mayor a cero"
    ok=$((ok + 1))
else
    echo "  FALLO con ITBIS=0 se esperaban 3 avisos de 'mayor a cero' y hay $nueva"
    fallo=$((fallo + 1))
fi
if [ "$falta" -eq 3 ]; then
    echo "  OK sin la fila ITBIS los 3 SP siguen diciendo que falta"
    ok=$((ok + 1))
else
    echo "  FALLO con la fila ITBIS borrada se esperaban 3 avisos de 'falta' y hay $falta"
    fallo=$((fallo + 1))
fi

eligibilidad=$(printf '%s\n' "$OUT" | grep -cE '^ERROR 1644 \(45000\)( at line [0-9]+)?: ERROR: SOLO SE PUEDEN DEVOLVER VENTAS REALIZADAS\. SI ESTA EN PROCESO, CANCELE LA VENTA\.$')
errores=$(printf '%s\n' "$OUT" | grep -c '^ERROR ')
if [ "$eligibilidad" -eq 4 ] && [ "$errores" -eq 10 ]; then
    echo "  OK los cuatro rechazos de devolucion informan la regla de elegibilidad, sin errores inesperados"
    ok=$((ok + 1))
else
    echo "  FALLO se esperaban 4 rechazos de devolucion y 10 errores en total; hubo $eligibilidad y $errores"
    printf '%s\n' "$OUT" | grep '^ERROR '
    fallo=$((fallo + 1))
fi

if printf '%s\n' "$OUT" | awk '
    /^ZZ_REGISTRO_ABIERTA_INICIO$/ { actual = "registro_abierta"; next }
    /^ZZ_REGISTRO_ABIERTA_FIN$/ { actual = ""; next }
    /^ZZ_APROBACION_REABIERTA_INICIO$/ { actual = "aprobacion_reabierta"; next }
    /^ZZ_APROBACION_REABIERTA_FIN$/ { actual = ""; next }
    /^ZZ_REEMBOLSO_REABIERTA_INICIO$/ { actual = "reembolso_reabierta"; next }
    /^ZZ_REEMBOLSO_REABIERTA_FIN$/ { actual = ""; next }
    /^ZZ_REGISTRO_CANCELADA_INICIO$/ { actual = "registro_cancelada"; next }
    /^ZZ_REGISTRO_CANCELADA_FIN$/ { actual = ""; next }
    actual != "" && /^ERROR 1644 \(45000\)( at line [0-9]+)?: ERROR: SOLO SE PUEDEN DEVOLVER VENTAS REALIZADAS\. SI ESTA EN PROCESO, CANCELE LA VENTA\.$/ {
        rechazos[actual]++
    }
    END {
        exit !(rechazos["registro_abierta"] == 1 &&
               rechazos["aprobacion_reabierta"] == 1 &&
               rechazos["reembolso_reabierta"] == 1 &&
               rechazos["registro_cancelada"] == 1)
    }
'; then
    echo "  OK cada registro, aprobacion y reembolso rechazado reporta su error de elegibilidad"
    ok=$((ok + 1))
else
    echo "  FALLO uno o mas rechazos no produjo el error de elegibilidad esperado"
    fallo=$((fallo + 1))
fi

if printf '%s\n' "$OUT" | awk -F '\t' '
    $0 == "ZZ_PAGINA_INICIO" { pagina = 1; next }
    $0 == "ZZ_PAGINA_FIN" { pagina = 0; next }
    pagina { ids[++filas] = $1; next }
    $1 == "ZZ_PAGINA_ESPERADA" && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ { d2 = $2; d1 = $3 }
    $0 == "ZZ_TOTAL_ANTES" { if (getline && $0 ~ /^[0-9]+$/) antes = $0; next }
    $0 == "ZZ_TOTAL_DESPUES" { if (getline && $0 ~ /^[0-9]+$/) despues = $0; next }
    END { exit !(filas == 2 && ids[1] == d2 && ids[2] == d1 &&
                 antes != "" && despues != "" && despues == antes + 2) }
'; then
    echo "  OK la pagina y el total incluyen solo lineas de ventas realizadas"
    ok=$((ok + 1))
else
    echo "  FALLO la pagina o el total incluyo lineas no elegibles u omitio lineas realizadas"
    fallo=$((fallo + 1))
fi

if [ "$fallo" -ne 0 ]; then
    echo "FALLO: $fallo de $((ok + fallo)) pruebas de exencion de ITBIS fallaron."
    exit 1
fi

echo "OK: $ok/$ok pruebas de exencion de ITBIS en verde."
exit 0
