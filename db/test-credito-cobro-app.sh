#!/usr/bin/env bash
# Test de credito en la app (T4b/T5: cobranza, cartera y estado de cuenta).
# Maneja la app real por un FIFO, igual que test-credito-pos.sh.
#
# Cubre:
#   1. Ventas -> "Cobrar cuota (credito)": cliente por cedula, abono parcial de
#      1,000.00 -> recibo en pantalla y recibos/REC-<ID_PAGO>.txt con el monto,
#      el saldo y el desglose; el PAGO queda ACTIVO, ligado al turno, saldo 23,000.00.
#   2. Cobro con "t" (cancelacion total) -> contrato LIQUIDADO, venta REALIZADA,
#      un bono PENDIENTE de 1 %.
#   3. "Reimprimir recibo" del abono parcial -> mismo contenido, sin ANULADO.
#   4. "Reversar abono" con motivo -> pago ANULADO con motivo y quien; contrato
#      vuelve a ACTIVO, venta EN_PROCESO, bono PENDIENTE retirado.
#   5. "Reimprimir recibo" del abono reversado -> marcado ANULADO.
#   6. Permisos: un VENDEDOR (lab_vendedor) ve "Cobrar cuota (credito)" pero NO
#      "Reversar abono" (no tiene CREDITO_REVERSAR).
#
# Datos: fixtures marcados ZZ COBRO, creados por SQL (SP de venta, inicial,
# contrato) y borrados al salir. Solo BALBU_TECH_TEST o BALBU_TECH_TEST_LAB. Uso (lab):
#   DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH_TEST_LAB \
#   DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... BALBU_USER=admin BALBU_PASS=... \
#   LAB_VENDOR_USER=lab_vendedor LAB_VENDOR_PASSWORD=... bash db/test-credito-cobro-app.sh
# ESCRIBE y COMMITEA (la app es otra conexion). Escribe recibos/REC-<id>.txt
# solo de sus propios pagos y los borra al salir.
set -u
export BALBU_ALLOW_DEV_LOGIN=1

APP="${APP:-./output/app}"
LIMITE="${LIMITE:-300}"   # tope de la sesion de la app (segundos)
DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:?Falta DB_ADMIN_USER}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
BALBU_USER="${BALBU_USER:?Falta BALBU_USER}"
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS}"
VENDEDOR_USER="${LAB_VENDOR_USER:?Falta LAB_VENDOR_USER}"
VENDEDOR_PASS="${LAB_VENDOR_PASSWORD:?Falta LAB_VENDOR_PASSWORD}"

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO correr este test contra $DB_NAME. Usa BALBU_TECH_TEST o BALBU_TECH_TEST_LAB." >&2; exit 2 ;;
esac

# La app lee DB_* de su entorno (database.cpp).
export DB_HOST DB_PORT DB_NAME DB_USER="$DB_USER" DB_PASSWORD

cd "$(dirname "$0")/.." || exit 1
. db/lib-triggers-prueba.sh || exit 1
TRIGGERS_LIMPIEZA_FALLO=0
if [ ! -x "$APP" ]; then
    echo "FALTA el binario $APP: corre 'bash build.sh' primero." >&2
    exit 1
fi
APP_ABS="$(pwd)/${APP#./}"

M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@" 2>&1; }
N() { M -N -B -e "$1"; }
# Foto determinista del contenido completo de los pagos de un turno.
foto_turno() {
    N "SELECT CONCAT(COUNT(*), '|', IFNULL(SHA2(GROUP_CONCAT(SHA2(CONCAT_WS(CHAR(31), ID_PAGO, ID_VENTA, ID_METODO_PAGO, MONTO, ID_EMPLEADO, MONTO_RECIBIDO, COALESCE(CLAVE_IDEMPOTENCIA,'<NULL>'), ESTADO, COALESCE(SALDO_RESTANTE,'<NULL>'), COALESCE(CONTRATO_ESTADO_COBRO,'<NULL>'), COALESCE(ID_TURNO,'<NULL>'), COALESCE(DATE_FORMAT(FECHA_ANULACION,'%Y-%m-%d %H:%i:%s'),'<NULL>'), COALESCE(ID_EMPLEADO_ANULA,'<NULL>'), COALESCE(MOTIVO_ANULACION,'<NULL>')), 256) ORDER BY ID_PAGO SEPARATOR ''), 256), 'EMPTY')) FROM PAGOS WHERE ID_TURNO = $1;"
}

# Reusa un unico turno preexistente sin tocarlo; con varios la app pediria elegir.
# Sin turnos, el test crea y elimina su propio turno ZZ COBRO CAJA.
TURNOS_PREVIOS="$(N "SELECT COUNT(*) FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO';")"
if ! [[ "$TURNOS_PREVIOS" =~ ^[0-9]+$ ]] || [ "$TURNOS_PREVIOS" -gt 1 ]; then
    echo "NO correr: se requieren cero o un turno abierto en $DB_NAME (obtenido: ${TURNOS_PREVIOS:-?})." >&2
    exit 2
fi
TURNO_PREEXISTENTE=""
SALDO_TURNO_PREVIO=""
if [ "$TURNOS_PREVIOS" = "1" ]; then
    TURNO_PREEXISTENTE="$(N "SELECT ID_TURNO FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO';")"
    SALDO_TURNO_PREVIO="$(foto_turno "$TURNO_PREEXISTENTE")"
fi

limpiar_db() {
    local limpieza_rc=0
    [ "$TRIGGERS_LIMPIEZA_FALLO" = 0 ] || return 1
    if [ "$TRIGGERS_PRUEBA_LISTO" != 1 ]; then
        if [ -n "$TRIGGERS_PRUEBA_TMP" ] || ! triggers_guardar TR_BLOQUEAR_BORRADO_VENTA; then
            echo 'FALLO: no se guardaron los triggers; no se borro nada' >&2
            TRIGGERS_LIMPIEZA_FALLO=1
            return 1
        fi
    fi
    M --force >"${TMP:-/dev/null}/limpieza.txt" 2>&1 <<'SQL' || limpieza_rc=1
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_VENTA;
SET @ventas = (SELECT GROUP_CONCAT(V.ID_VENTA) FROM VENTAS V
                 JOIN CLIENTES C ON C.ID_CLIENTE = V.ID_CLIENTE
                WHERE C.NOMBRE LIKE 'ZZ COBRO%');
-- Orden por llaves foraneas: aplicaciones -> cuotas -> contrato -> pagos -> venta.
DELETE A FROM APLICACIONES_PAGO A JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO
 WHERE FIND_IN_SET(P.ID_VENTA, @ventas);
DELETE C FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
 WHERE FIND_IN_SET(F.ID_VENTA, @ventas);
DELETE FROM FINANCIAMIENTO_LINEAS WHERE ID_FINANCIAMIENTO IN
    (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE FIND_IN_SET(ID_VENTA, @ventas));
DELETE FROM AUTORIZACIONES_CREDITO WHERE ID_FINANCIAMIENTO IN
    (SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE FIND_IN_SET(ID_VENTA, @ventas));
DELETE FROM FINANCIAMIENTOS WHERE FIND_IN_SET(ID_VENTA, @ventas);
DELETE FROM PAGOS WHERE FIND_IN_SET(ID_VENTA, @ventas) OR ID_TURNO IN
    (SELECT ID_TURNO FROM TURNO_CAJA WHERE CAJA = 'ZZ COBRO CAJA');
DELETE FROM BONOS_EMPLEADOS WHERE DESCRIPCION IN
    (SELECT CONCAT('Comisión por venta #', ID_VENTA) FROM VENTAS WHERE FIND_IN_SET(ID_VENTA, @ventas));
DELETE FROM HISTORIAL_ESTADOS_VENTA WHERE FIND_IN_SET(ID_VENTA, @ventas);
-- Las lineas (DETALLES_VENTA) caen por ON DELETE CASCADE al borrar la venta; el
-- trigger de borrado de lineas no se dispara por cascada.
DELETE FROM VENTAS WHERE FIND_IN_SET(ID_VENTA, @ventas);
DELETE FROM TURNO_CAJA WHERE CAJA = 'ZZ COBRO CAJA';
DELETE FROM TASAS_CREDITO WHERE ID_PROMOCION IN
    (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZ COBRO PROMO');
DELETE FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZ COBRO PROMO';
DELETE FROM HISTORIAL_MOVIMIENTOS_PRODUCTO WHERE ID_PRODUCTO IN
    (SELECT ID_PRODUCTO FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ COBRO%');
DELETE FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO IN
    (SELECT ID_PRODUCTO FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ COBRO%');
DELETE FROM INVENTARIO WHERE ID_PRODUCTO IN
    (SELECT ID_PRODUCTO FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ COBRO%');
DELETE FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ COBRO%';
DELETE FROM CATEGORIAS WHERE NOMBRE = 'ZZ COBRO CAT';
DELETE FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE IN
    (SELECT ID_CLIENTE FROM CLIENTES WHERE NOMBRE LIKE 'ZZ COBRO%');
DELETE FROM CLIENTES WHERE NOMBRE LIKE 'ZZ COBRO%';
DELETE FROM METODOS_PAGO WHERE NOMBRE = 'ZZ COBRO EFECTIVO';
SQL
    triggers_restaurar || { echo 'FALLO: restauracion de triggers' >&2; TRIGGERS_LIMPIEZA_FALLO=1; limpieza_rc=1; }
    [ "$limpieza_rc" = 0 ] || { TRIGGERS_LIMPIEZA_FALLO=1; return 1; }
}
TMP="$(mktemp -d "${TMPDIR:-/tmp}/credito-cobro.XXXXXX")"
RECIBOS_TEST=()
limpiar() {
    local rc=$?
    trap - EXIT
    limpiar_db || rc=1
    if [ "$TRIGGERS_PRUEBA_LISTO" = 1 ]; then triggers_restaurar || { echo 'FALLO: restauracion de triggers al salir' >&2; TRIGGERS_LIMPIEZA_FALLO=1; }; fi
    triggers_limpiar_tmp || rc=1
    [ "$TRIGGERS_LIMPIEZA_FALLO" = 0 ] || rc=1
    # La limpieza corre con --force: si algo falla, no se ve. Se verifica el resultado.
    local quedan
    quedan="$(N "SELECT COUNT(*) FROM CLIENTES WHERE NOMBRE LIKE 'ZZ COBRO%';")"
    if [ "$quedan" != "0" ]; then
        echo "AVISO: quedaron fixtures ZZ COBRO en $DB_NAME (limpieza incompleta)." >&2
    fi
    if [ -n "$TURNO_PREEXISTENTE" ]; then
        saldo_actual="$(foto_turno "$TURNO_PREEXISTENTE")"
        if [ "$saldo_actual" != "$SALDO_TURNO_PREVIO" ]; then
            echo "FALLO limpieza: el turno preexistente #$TURNO_PREEXISTENTE cambió ($SALDO_TURNO_PREVIO -> $saldo_actual)." >&2
            fail=1
        fi
    fi
    for f in "${RECIBOS_TEST[@]}"; do rm -f "recibos/REC-$f.txt"; done
    rmdir recibos 2>/dev/null || true
    # KEEP_TMP=1 deja la salida de la app para revisarla (diagnostico).
    if [ "${KEEP_TMP:-0}" = "1" ]; then echo "Salida de la app conservada en $TMP"; else rm -rf "$TMP"; fi
    [ "${fail:-0}" = 0 ] || rc=1
    exit "$rc"
}
trap limpiar EXIT

fail=0
ok()    { echo "OK    $1"; }
fallo() { echo "FALLO $1: $2"; fail=1; }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3" "obtenido '$1', esperado '$2'"; fi; }

# ---------------------------------------------------------------------------
# Escenario: cliente con cedula, celular de 30,000 exento; inicial 6,000 y
# contrato a 6 meses al 12 % (capital 24,000) creado con 45_SP_CREAR_FINANCIAMIENTO.
# ---------------------------------------------------------------------------
echo "--- 0. escenario ---"
limpiar_db || exit 1
# S42: el escenario vende y cobra, asi que el turno se abre antes.
if [ "$TURNOS_PREVIOS" = "0" ]; then
    M -e "SET @emp = (SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO = '$BALBU_USER'); CALL SP_ABRIR_TURNO('ZZ COBRO CAJA', @emp, 0.00);" >/dev/null
    TURNO_COBRO="$(N "SELECT ID_TURNO FROM TURNO_CAJA WHERE CAJA = 'ZZ COBRO CAJA' AND ESTADO = 'ABIERTO';")"
else
    TURNO_COBRO="$TURNO_PREEXISTENTE"
fi
M --force >/dev/null 2>&1 <<SQL
SET @mar = (SELECT ID_MARCA FROM MARCAS ORDER BY ID_MARCA LIMIT 1);
SET @prov = (SELECT ID_PROVEEDOR FROM PROVEEDORES ORDER BY ID_PROVEEDOR LIMIT 1);
SET @emp = (SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO = '$BALBU_USER');
INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZ COBRO CAT');
SET @cat = LAST_INSERT_ID();
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR, EXENTO_ITBIS)
VALUES ('ZZ COBRO CELULAR', 'marcador cobro credito', 30000.00, 'ZZ-COBRO', @mar, @cat, @prov, 1);
SET @prod = LAST_INSERT_ID();
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES (@prod, 10, 1, 'ZZ');
INSERT INTO CLIENTES (NOMBRE, CEDULA, TELEFONO, EMAIL)
VALUES ('ZZ COBRO CLIENTE', '00577700001', '8095770001', 'zz.cobro1@correo.test');
SET @cli = LAST_INSERT_ID();
-- T6a2a: perfil elegible para que el contrato se autoapruebe por capacidad.
INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA)
VALUES (@cli, 100000.00, CURDATE() - INTERVAL 24 MONTH, @emp);
INSERT INTO METODOS_PAGO (NOMBRE) VALUES ('ZZ COBRO EFECTIVO');
SET @met = LAST_INSERT_ID();
INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT, ID_CATEGORIA)
VALUES ('ZZ COBRO PROMO', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY, 10, @cat);
INSERT INTO TASAS_CREDITO (ID_PROMOCION, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
VALUES (LAST_INSERT_ID(), 1, 13, 0, NULL, 12);
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp, @cli, 0.00, 'ZZCOBRO-V1', NOW());
SET @v = LAST_INSERT_ID();
CALL SP_AGREGAR_DETALLE_VENTA(@v, @prod, 1, @emp, 0.00);
CALL 24_SP_REGISTRAR_PAGO(@v, @met, 6000.00, @emp, 6000.00, UUID());
SET @cal = JSON_ARRAY(
    JSON_OBJECT('numero', 1, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 1 MONTH), 'capital', 3901.16, 'interes', 240.00),
    JSON_OBJECT('numero', 2, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 2 MONTH), 'capital', 3940.17, 'interes', 200.99),
    JSON_OBJECT('numero', 3, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 3 MONTH), 'capital', 3979.57, 'interes', 161.59),
    JSON_OBJECT('numero', 4, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 4 MONTH), 'capital', 4019.37, 'interes', 121.79),
    JSON_OBJECT('numero', 5, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 5 MONTH), 'capital', 4059.56, 'interes', 81.60),
    JSON_OBJECT('numero', 6, 'vencimiento', DATE_ADD(CURDATE(), INTERVAL 6 MONTH), 'capital', 4100.17, 'interes', 41.00));
CALL 45_SP_CREAR_FINANCIAMIENTO(@v, 6000.00, 6, 'MENSUAL', 12.000000, @cal, NULL, @emp, 0);
INSERT INTO VENTAS (ESTADO, ID_EMPLEADO, ID_CLIENTE, TOTAL, FACTURA, FECHA)
VALUES ('EN_PROCESO', @emp, @cli, 0.00, 'ZZCOBRO-V2', NOW());
SET @v2 = LAST_INSERT_ID();
CALL SP_AGREGAR_DETALLE_VENTA(@v2, @prod, 1, @emp, 0.00);
CALL 24_SP_REGISTRAR_PAGO(@v2, @met, 30000.00, @emp, 30000.00, UUID());
SQL
venta="$(N "SELECT ID_VENTA FROM VENTAS WHERE FACTURA = 'ZZCOBRO-V1';")"
fin="$(N "SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA = ${venta:-0};")"
met="$(N "SELECT ID_METODO_PAGO FROM METODOS_PAGO WHERE NOMBRE = 'ZZ COBRO EFECTIVO';")"
if [[ "$venta" =~ ^[0-9]+$ && "$fin" =~ ^[0-9]+$ && "$met" =~ ^[0-9]+$ ]]; then
    igual "$(N "SELECT CONCAT(ESTADO, '|', CAPITAL) FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = $fin;")" \
          "ACTIVO|24000.00" "escenario: contrato ACTIVO de 24,000.00"
else
    echo "FALLO: no se pudo armar el escenario (venta/contrato/metodo)." >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Manejo de la app por FIFO
# ---------------------------------------------------------------------------
APP_PID=""
# abrir_app <salida> <usuario> <clave>: arranca la app con esa sesion (DEV login).
abrir_app() {
    local fifo="$TMP/in"
    rm -f "$fifo"; mkfifo "$fifo"
    ( env BALBU_USER="$2" BALBU_PASS="$3" timeout "$LIMITE" "$APP_ABS" <"$fifo" >"$1" 2>&1 ) &
    APP_PID=$!
    exec 3>"$fifo"
}
# Si la app ya cerro el FIFO, la escritura falla y el caso queda FALLO (no se corta el script).
trap '' PIPE
escribir() { printf '%b' "$1" >&3 2>/dev/null || true; }
# esperar <salida> <texto fijo>: espera hasta que aparezca el texto.
esperar() {
    for _ in $(seq 1 300); do
        grep -qF -- "$2" "$1" 2>/dev/null && return 0
        sleep 0.2
    done
    return 1
}
# Tamano en bytes de la salida: todo lo que aparezca despues es nuevo.
desplazamiento() { stat -c %s "$1"; }
# esperar_desde <salida> <desplazamiento> <a> [b]: imprime el texto (a o b) que
# aparezca DESPUES del desplazamiento; ignora lo que ya estaba en pantalla.
esperar_desde() {
    local tramo
    for _ in $(seq 1 300); do
        tramo="$(tail -c +$(( $2 + 1 )) "$1" 2>/dev/null)"
        if grep -qF -- "$3" <<<"$tramo"; then echo "$3"; return 0; fi
        if [ -n "${4:-}" ] && grep -qF -- "$4" <<<"$tramo"; then echo "$4"; return 0; fi
        sleep 0.2
    done
    return 1
}
# esperar_opcion <salida> <regex>: espera una linea de menu "N. etiqueta".
esperar_opcion() {
    for _ in $(seq 1 300); do
        sed 's/\x1b\[[0-9;]*m//g' "$1" 2>/dev/null | grep -Eq -- "$2" && return 0
        sleep 0.2
    done
    return 1
}
# numero_opcion <salida> <etiqueta exacta>: numero de la ultima aparicion en el menu.
numero_opcion() {
    sed 's/\x1b\[[0-9;]*m//g' "$1" | grep -E -- "^[0-9]+\. $2 *\$" | tail -1 | cut -d. -f1
}
cerrar_app() { exec 3>&-; wait "$APP_PID" 2>/dev/null || true; }
# Entra al submenu de Ventas desde el menu principal (la app ya mostro el menu).
ir_a_ventas() {
    local out="$1" n
    esperar_opcion "$out" '^[0-9]+\. Ventas *$' || return 1
    n="$(numero_opcion "$out" 'Ventas')"
    escribir "$n\n"
    esperar_opcion "$out" '^[0-9]+\. Volver al Menu Principal' || return 1
}
# elegir_en_ventas <salida> <etiqueta>: elige una opcion del submenu de Ventas.
elegir_en_ventas() {
    local out="$1" etiqueta="$2" n
    esperar_opcion "$out" "^[0-9]+\\. $etiqueta *\$" || return 1
    n="$(numero_opcion "$out" "$etiqueta")"
    escribir "$n\n"
}
# Cuenta las apariciones de un texto (sin colores) en la salida.
veces() { sed 's/\x1b\[[0-9;]*m//g' "$1" | grep -cF -- "$2"; }
# Ultimo ID_PAGO de recibo que la app dijo haber guardado en la salida.
recibo_guardado() { sed 's/\x1b\[[0-9;]*m//g' "$1" | grep -o 'recibos/REC-[0-9]*\.txt' | tail -1 | grep -o '[0-9]*'; }

# ===========================================================================
# CASO 1-5: caja del admin (puede cobrar, reimprimir y reversar)
# ===========================================================================
echo "--- 1. cobrar cuota parcial, recibo ---"
out="$TMP/admin.txt"
abrir_app "$out" "$BALBU_USER" "$BALBU_PASS"
esperar "$out" "Presione Enter para continuar" && escribir '\n'
if ir_a_ventas "$out" && elegir_en_ventas "$out" 'Cobrar cuota \(credito\)'; then
    for label in "Cartera de credito" "Estado de cuenta"; do
        if sed 's/\x1b\[[0-9;]*m//g' "$out" | grep -Fq "$label"; then
            ok "T5 menu visible: $label"
        else
            fallo "T5 menu" "falta la opcion '$label' con CREDITO_VER"
        fi
    done
    esperar "$out" "Cedula (11 digitos) o ID del cliente: "
    base="$(desplazamiento "$out")"
    escribir '9999999999\n'
    esperar_desde "$out" "$base" "Escriba 11 digitos de cedula o el ID del cliente." >/dev/null && ok "ID fuera de rango se rechaza limpiamente" || fallo "ID fuera de rango" "no mostro validacion"
    esperar_desde "$out" "$base" "Presione Enter para volver" >/dev/null && escribir '\n'
else
    fallo "menu" "no se pudo probar ID fuera de rango"
fi
base_a="$(desplazamiento "$out")"
if elegir_en_ventas "$out" 'Cobrar cuota \(credito\)'; then
    esperar_desde "$out" "$base_a" "Cedula (11 digitos) o ID del cliente: " >/dev/null && escribir '00577700001\n'
    esperar_desde "$out" "$base_a" "Monto a cobrar" >/dev/null && escribir '1000.00\n'
    sed 's/\x1b\[[0-9;]*m//g' "$out" | grep -Fq "| tasa 12.000000 % |" && ok "S28 Cobrar cuota muestra la tasa del contrato" \
        || fallo "S28 tasa" "Cobrar cuota no muestra la tasa"
    esperar_desde "$out" "$base_a" "ID metodo para el abono: " >/dev/null && escribir "$met\n"
    esperar_desde "$out" "$base_a" "Confirmar el abono de RD\$1000.00? (s/n): " >/dev/null && escribir 's\n'
    esperar_desde "$out" "$base_a" "Recibo guardado" >/dev/null && ok "la app guardo el recibo del abono" \
        || fallo "recibo" "no informo el archivo del recibo"
    esperar_desde "$out" "$base_a" "Presione Enter para volver" >/dev/null && escribir '\n'
else
    fallo "menu" "no aparece la opcion 'Cobrar cuota (credito)' en Ventas"
fi
id_a="$(recibo_guardado "$out")"
[[ "$id_a" =~ ^[0-9]+$ ]] && RECIBOS_TEST+=("$id_a")

igual "$(N "SELECT CONCAT(ESTADO, '|', MONTO, '|', SALDO_RESTANTE, '|', CONTRATO_ESTADO_COBRO) FROM PAGOS WHERE ID_PAGO = ${id_a:-0};")" \
      "ACTIVO|1000.00|23000.00|ACTIVO" "S12 abono parcial: PAGO ACTIVO, saldo 23,000.00 en la foto"
igual "$(N "SELECT ID_TURNO FROM PAGOS WHERE ID_PAGO = ${id_a:-0};")" \
      "$TURNO_COBRO" "S12 el pago queda ligado al turno abierto"
igual "$(N "SELECT CAPITAL_APLICADO FROM APLICACIONES_PAGO WHERE ID_PAGO = ${id_a:-0} AND ID_CUOTA IN (SELECT ID_CUOTA FROM CUOTAS WHERE NUMERO = 1);")" \
      "1000.00" "S12 el abono va a la cuota mas antigua (capital)"
if [ -n "$id_a" ] && [ -f "recibos/REC-$id_a.txt" ]; then
    ok "archivo recibos/REC-$id_a.txt creado"
    igual "$(grep -cE 'Monto cobrado: +RD\$1000\.00$' "recibos/REC-$id_a.txt")" "1" "S22 el recibo trae el monto cobrado"
    igual "$(grep -c 'Saldo restante: RD\$23000.00' "recibos/REC-$id_a.txt")" "1" "S22 el recibo trae el saldo restante"
    igual "$(grep -c 'Cajero: ' "recibos/REC-$id_a.txt")" "1" "S22 el recibo trae el cajero"
    igual "$(grep -c 'Desglose por cuota' "recibos/REC-$id_a.txt")" "1" "S22 el recibo trae el desglose por cuota"
else
    fallo "archivo" "no existe recibos/REC-${id_a:-?}.txt"
fi

echo "--- 2. cancelacion total con t: liquida ---"
base_b="$(desplazamiento "$out")"
if elegir_en_ventas "$out" 'Cobrar cuota \(credito\)'; then
    esperar_desde "$out" "$base_b" "Cedula (11 digitos) o ID del cliente: " >/dev/null && escribir '00577700001\n'
    esperar_desde "$out" "$base_b" "Monto a cobrar" >/dev/null && escribir 't\n'
    esperar_desde "$out" "$base_b" "ID metodo para el abono: " >/dev/null && escribir "$met\n"
    esperar_desde "$out" "$base_b" "Confirmar el abono de RD\$23000.00? (s/n): " >/dev/null && escribir 's\n'
    esperar_desde "$out" "$base_b" "CONTRATO LIQUIDADO" >/dev/null && ok "la app informo el contrato liquidado" \
        || fallo "liquidar" "no informo CONTRATO LIQUIDADO"
    esperar_desde "$out" "$base_b" "Presione Enter para volver" >/dev/null && escribir '\n'
else
    fallo "menu" "no aparece 'Cobrar cuota (credito)' para la cancelacion"
fi
id_b="$(tail -c +$((base_b + 1)) "$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -o 'recibos/REC-[0-9]*\.txt' | tail -1 | grep -o '[0-9]*')"
[[ "$id_b" =~ ^[0-9]+$ ]] && RECIBOS_TEST+=("$id_b")
if [[ "$id_b" =~ ^[0-9]+$ && "$id_a" =~ ^[0-9]+$ && "$id_b" != "$id_a" ]]; then
    ok "el segundo cobro tiene recibo distinto"
else
    fallo "segundo recibo" "no se obtuvo un ID distinto del primer cobro"
fi
igual "$(N "SELECT ESTADO FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = $fin;")" "LIQUIDADO" "S12 cancelacion total: contrato LIQUIDADO"
igual "$(N "SELECT ESTADO FROM VENTAS WHERE ID_VENTA = $venta;")" "REALIZADA" "S12 cancelacion total: venta REALIZADA"
igual "$(N "SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', $venta) AND ESTADO = 'PENDIENTE';")" \
      "1" "S12 cancelacion total: un bono PENDIENTE"

echo "--- 3. reimprimir el abono parcial ---"
base_reimpresion="$(desplazamiento "$out")"
if elegir_en_ventas "$out" 'Reimprimir recibo'; then
    esperar_desde "$out" "$base_reimpresion" "ID del abono" >/dev/null && escribir "$id_a\n"
    esperar_desde "$out" "$base_reimpresion" "Presione Enter para volver" >/dev/null && escribir '\n'
    tramo="$(tail -c +$((base_reimpresion + 1)) "$out" | sed 's/\x1b\[[0-9;]*m//g')"
    if grep -qE 'Monto cobrado: +RD\$1000\.00' <<<"$tramo"; then ok "S22 la reimpresion muestra el abono"
    else fallo "reimpresion" "no muestra el monto del abono"; fi
    if ! grep -qF "ANULADO" <<<"$tramo"; then ok "S22 reimpresion de un abono vigente no dice ANULADO"
    else fallo "reimpresion" "un abono vigente aparece como ANULADO"; fi
else
    fallo "menu" "no aparece la opcion 'Reimprimir recibo'"
fi

echo "--- 4. reversar el cobro total con motivo ---"
base_reverso="$(desplazamiento "$out")"
if elegir_en_ventas "$out" 'Reversar abono'; then
    esperar_desde "$out" "$base_reverso" "ID pago a reversar: " >/dev/null && escribir "$id_b\n"
    esperar_desde "$out" "$base_reverso" "Motivo del reverso (obligatorio): " >/dev/null && escribir 'ERROR DE COBRO PRUEBA\n'
    esperar_desde "$out" "$base_reverso" "Reversar el abono #$id_b? (s/n): " >/dev/null && escribir 's\n'
    esperar_desde "$out" "$base_reverso" "ANULADO" >/dev/null && ok "la app confirmo el reverso" || fallo "reverso" "no confirmo el reverso"
    esperar_desde "$out" "$base_reverso" "Presione Enter para volver" >/dev/null && escribir '\n'
else
    fallo "menu" "no aparece la opcion 'Reversar abono' para el admin"
fi
igual "$(N "SELECT CONCAT(ESTADO, '|', MOTIVO_ANULACION) FROM PAGOS WHERE ID_PAGO = ${id_b:-0};")" \
      "ANULADO|ERROR DE COBRO PRUEBA" "S13 el pago queda ANULADO con motivo"
igual "$(N "SELECT ESTADO FROM FINANCIAMIENTOS WHERE ID_FINANCIAMIENTO = $fin;")" "ACTIVO" "S13 el contrato vuelve a ACTIVO"
igual "$(N "SELECT ESTADO FROM VENTAS WHERE ID_VENTA = $venta;")" "EN_PROCESO" "S13 la venta vuelve a EN_PROCESO"
igual "$(N "SELECT COUNT(*) FROM BONOS_EMPLEADOS WHERE DESCRIPCION = CONCAT('Comisión por venta #', $venta);")" \
      "0" "S13 se retira el bono PENDIENTE"

echo "--- 5. reimprimir el abono reversado ---"
base_reimpresion="$(desplazamiento "$out")"
if elegir_en_ventas "$out" 'Reimprimir recibo'; then
    esperar_desde "$out" "$base_reimpresion" "ID del abono" >/dev/null && escribir "$id_b\n"
    esperar_desde "$out" "$base_reimpresion" "Presione Enter para volver" >/dev/null && escribir '\n'
    if tail -c +$((base_reimpresion + 1)) "$out" | grep -qF "ANULADO"; then ok "S22 el recibo reimpreso de un abono anulado dice ANULADO"
    else fallo "reimpresion ANULADO" "no aparece ANULADO"; fi
else
    fallo "menu" "no aparece 'Reimprimir recibo' en la segunda visita"
fi
if [ -n "$id_b" ] && [ -f "recibos/REC-$id_b.txt" ] && grep -q 'ANULADO' "recibos/REC-$id_b.txt"; then
    ok "el archivo del recibo anulado queda marcado ANULADO"
else
    fallo "archivo ANULADO" "recibos/REC-${id_b:-?}.txt no quedo marcado"
fi

echo "--- 5b. anular pago: fiado rechazado con pista; contado sigue igual ---"
id_fiado_ini="$(N "SELECT ID_PAGO FROM PAGOS WHERE ID_VENTA = $venta AND ID_TURNO IS NULL ORDER BY ID_PAGO LIMIT 1;")"
venta2="$(N "SELECT ID_VENTA FROM VENTAS WHERE FACTURA = 'ZZCOBRO-V2';")"
id_contado="$(N "SELECT ID_PAGO FROM PAGOS WHERE ID_VENTA = ${venta2:-0} LIMIT 1;")"
emp_admin="$(N "SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO = '$BALBU_USER';")"
# Anular pago lista los pagos; con mas de una pagina pide la tecla de paginacion.
anular_pago() {
    # Cada desplazamiento se toma ANTES de escribir: la app responde al instante.
    local id="$1" q base
    base="$(desplazamiento "$out")"
    elegir_en_ventas "$out" 'Anular pago' || return 1
    q="$(esperar_desde "$out" "$base" "ID pago: " "Opcion: ")" || return 1
    if [ "$q" = "Opcion: " ]; then
        base="$(desplazamiento "$out")"
        escribir '\n'
        esperar_desde "$out" "$base" "ID pago: " >/dev/null || return 1
    fi
    base="$(desplazamiento "$out")"
    escribir "$id\n"
    esperar_desde "$out" "$base" "ID empleado que anula: " >/dev/null || return 1
    base="$(desplazamiento "$out")"
    escribir "$emp_admin\n"
    esperar_desde "$out" "$base" "Presione Enter para volver" >/dev/null || return 1
    escribir '\n'
}
if anular_pago "$id_fiado_ini"; then
    if [ "$(sed 's/\x1b\[[0-9;]*m//g' "$out" | grep -c 'Para un abono de venta fiada use')" -ge 1 ]; then
        ok "Anular pago: la venta fiada se rechaza y la pantalla apunta a Reversar abono"
    else
        fallo "anular fiado" "no mostro la pista de Reversar abono"
    fi
else
    fallo "anular fiado" "no se pudo recorrer Anular pago"
fi
igual "$(N "SELECT ESTADO FROM PAGOS WHERE ID_PAGO = ${id_fiado_ini:-0};")" "ACTIVO" "Anular pago: el pago inicial fiado sigue ACTIVO"
if anular_pago "$id_contado" && [ "$(sed 's/\x1b\[[0-9;]*m//g' "$out" | grep -c "PAGO #$id_contado ANULADO")" -ge 1 ]; then
    ok "PRESERVE Anular pago de contado sigue anulando"
else
    fallo "anular contado" "el pago de contado no se anulo"
fi
igual "$(N "SELECT ESTADO FROM PAGOS WHERE ID_PAGO = ${id_contado:-0};")" "ANULADO" "PRESERVE el pago de contado queda ANULADO (no se borra)"

echo "--- 5c. T5 cartera vencida y estado de cuenta ---"
# Envejece una cuota solo dentro del fixture ZZ COBRO, que se elimina al salir.
M -e "UPDATE CUOTAS SET VENCIMIENTO = CURDATE() - INTERVAL 10 DAY WHERE ID_FINANCIAMIENTO = $fin AND NUMERO = 1;" >/dev/null
saldo_t5="$(N "SELECT CAST(SUM(PENDIENTE_TOTAL) AS DECIMAL(12,2)) FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO = $fin;")"
foto_t5() {
    N "SELECT CONCAT((SELECT IFNULL(GROUP_CONCAT(CONCAT(ID_PAGO,':',ESTADO,':',MONTO,':',COALESCE(MOTIVO_ANULACION,'')) ORDER BY ID_PAGO SEPARATOR ';'),'') FROM PAGOS WHERE ID_VENTA = $venta), '|', (SELECT IFNULL(GROUP_CONCAT(CONCAT(C.NUMERO,':',C.ESTADO,':',DATE_FORMAT(C.VENCIMIENTO,'%Y-%m-%d'),':',CAST(S.PENDIENTE_TOTAL AS CHAR)) ORDER BY C.NUMERO SEPARATOR ';'),'') FROM CUOTAS C JOIN VW_CUOTA_SALDO S ON S.ID_CUOTA=C.ID_CUOTA WHERE C.ID_FINANCIAMIENTO=$fin));"
}
foto_t5_antes="$(foto_t5)"
base_t5="$(desplazamiento "$out")"
if sed 's/\x1b\[[0-9;]*m//g' "$out" | grep -Fq 'Cartera de credito'; then
    if elegir_en_ventas "$out" 'Cartera de credito'; then
        esperar_desde "$out" "$base_t5" "CARTERA DE CREDITO" >/dev/null
        if esperar_desde "$out" "$base_t5" "VENCIDA" >/dev/null; then ok "T5 cartera clasifica la cuota vencida"; else fallo "T5 cartera" "no marco VENCIDA"; fi
        tramo_t5="$(tail -c +$((base_t5 + 1)) "$out" | sed 's/\x1b\[[0-9;]*m//g')"
        grep -Fq "$fin" <<<"$tramo_t5" && ok "T5 cartera incluye el contrato" || fallo "T5 cartera" "no incluye el contrato $fin"
        grep -Fq "RD\$$saldo_t5" <<<"$tramo_t5" && ok "T5 cartera saldo viene de VW_CUOTA_SALDO" || fallo "T5 cartera" "no muestra saldo RD\$$saldo_t5"
        esperar_desde "$out" "$base_t5" "Presione Enter para volver" >/dev/null && escribir '\n'
    else
        fallo "T5 cartera" "no se pudo elegir la opcion"
    fi
else
    fallo "T5 cartera" "no aparece la opcion en Ventas"
fi
base_t5="$(desplazamiento "$out")"
if sed 's/\x1b\[[0-9;]*m//g' "$out" | grep -Fq 'Estado de cuenta'; then
    if elegir_en_ventas "$out" 'Estado de cuenta'; then
        esperar_desde "$out" "$base_t5" "Cedula (11 digitos) o ID del cliente: " >/dev/null && escribir '00577700001\n'
        esperar_desde "$out" "$base_t5" "Contratos del cliente" >/dev/null
        esperar_desde "$out" "$base_t5" "ID de contrato a consultar: " >/dev/null && escribir "$fin\n"
        esperar_desde "$out" "$base_t5" "MOVIMIENTOS DE PAGO" >/dev/null
        tramo_t5="$(tail -c +$((base_t5 + 1)) "$out" | sed 's/\x1b\[[0-9;]*m//g')"
        reverso_auditoria="$(N "SELECT CONCAT(DATE_FORMAT(P.FECHA_ANULACION,'%Y-%m-%d %H:%i:%s'),'|',E.NOMBRE) FROM PAGOS P JOIN EMPLEADOS E ON E.ID_EMPLEADO=P.ID_EMPLEADO_ANULA WHERE P.ID_PAGO=$id_b;")"
        reverso_fecha="${reverso_auditoria%%|*}"
        reverso_actor="${reverso_auditoria#*|}"
        grep -Fq "PAGO #$id_a ACTIVO" <<<"$tramo_t5" && ok "T5 estado muestra el abono activo" || fallo "T5 estado" "falta el pago activo $id_a"
        grep -Fq "Cuota 1 |" <<<"$tramo_t5" && ok "T5 estado muestra el calendario de cuotas" || fallo "T5 estado" "falta la cuota 1"
        grep -Fq "PAGO #$id_a ACTIVO -> cuota" <<<"$tramo_t5" && ok "T5 estado muestra la aplicacion activa" || fallo "T5 estado" "falta la aplicacion activa del pago $id_a"
        grep -Fq "PAGO #$id_b ANULADO" <<<"$tramo_t5" && ok "T5 estado conserva el reverso" || fallo "T5 estado" "falta el pago anulado $id_b"
        grep -Fq "PAGO #$id_b ANULADO -> cuota" <<<"$tramo_t5" && ok "T5 estado conserva las aplicaciones anuladas como historia" || fallo "T5 estado" "falta la aplicacion historica del pago $id_b"
        grep -Fq "revertido; solo historial" <<<"$tramo_t5" && ok "T5 estado marca asignaciones anuladas como solo historicas" || fallo "T5 estado" "no marco la aplicacion anulada como historica"
        grep -Fq "ANULADO el $reverso_fecha por $reverso_actor. Motivo:" <<<"$tramo_t5" && ok "T5 estado muestra fecha y actor del reverso" || fallo "T5 estado" "falta fecha/actor ($reverso_fecha | $reverso_actor)"
        grep -Fq "ERROR DE COBRO PRUEBA" <<<"$tramo_t5" && ok "T5 estado muestra el motivo del reverso" || fallo "T5 estado" "falta motivo del reverso"
        grep -Fq "Saldo pendiente: RD\$$saldo_t5" <<<"$tramo_t5" && ok "T5 estado muestra saldo vigente" || fallo "T5 estado" "no muestra saldo RD\$$saldo_t5"
        esperar_desde "$out" "$base_t5" "Presione Enter para volver" >/dev/null && escribir '\n'
    else
        fallo "T5 estado" "no se pudo elegir la opcion"
    fi
else
    fallo "T5 estado" "no aparece la opcion en Ventas"
fi
igual "$(foto_t5)" "$foto_t5_antes" "T5 las pantallas de solo lectura no mutan pagos ni cuotas"

escribir '20\n19\n'
cerrar_app

# ===========================================================================
# CASO 6: un VENDEDOR no ve la reversa (no tiene CREDITO_REVERSAR)
# ===========================================================================
echo "--- 6. permisos: VENDEDOR sin reversa ---"
outv="$TMP/vendedor.txt"
abrir_app "$outv" "$VENDEDOR_USER" "$VENDEDOR_PASS"
esperar "$outv" "Presione Enter para continuar" && escribir '\n'
if ir_a_ventas "$outv"; then
    if esperar_opcion "$outv" '^[0-9]+\. Cobrar cuota \(credito\) *$'; then
        ok "VENDEDOR ve 'Cobrar cuota (credito)' (CREDITO_COBRAR)"
    else
        fallo "permiso cobrar" "el VENDEDOR no ve 'Cobrar cuota (credito)'"
    fi
    if [ "$(sed 's/\x1b\[[0-9;]*m//g' "$outv" | grep -c 'Reversar abono')" = "0" ]; then
        ok "VENDEDOR no ve 'Reversar abono' (no tiene CREDITO_REVERSAR)"
    else
        fallo "permiso reversar" "el VENDEDOR ve 'Reversar abono'"
    fi
else
    fallo "menu vendedor" "no entra a Ventas"
fi
escribir '0\n0\n0\n'
cerrar_app

# Limpieza visible: los fixtures ZZ COBRO deben quedar borrados antes del resumen.
limpiar_db || exit 1
if [ "$(N "SELECT COUNT(*) FROM CLIENTES WHERE NOMBRE LIKE 'ZZ COBRO%';")" != "0" ]; then
    grep -i "error" "$TMP/limpieza.txt" 2>/dev/null | head -3 >&2
fi
igual "$(N "SELECT COUNT(*) FROM CLIENTES WHERE NOMBRE LIKE 'ZZ COBRO%';")" "0" "limpieza: sin clientes de prueba"
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE FACTURA LIKE 'ZZCOBRO%';")" "0" "limpieza: sin ventas de prueba"
igual "$(N "SELECT COUNT(*) FROM TURNO_CAJA WHERE CAJA = 'ZZ COBRO CAJA';")" "0" "limpieza: sin turno de prueba"
if [ -n "$TURNO_PREEXISTENTE" ]; then
    igual "$(foto_turno "$TURNO_PREEXISTENTE")" \
          "$SALDO_TURNO_PREVIO" "limpieza: los pagos preexistentes del turno no cambian"
fi

echo
if [ "$fail" -eq 0 ]; then
    echo "Resultado: todo OK"
    exit 0
fi
echo "Resultado: hubo fallos (salidas en $TMP mientras corre)"
exit 1
