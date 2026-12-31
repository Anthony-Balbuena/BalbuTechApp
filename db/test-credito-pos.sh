#!/usr/bin/env bash
# Test de la venta fiada desde la caja (16/12/2026, credito C3-B).
#
# Maneja la app real por un FIFO, igual que db/test-cierre-atomico.sh.
# Cubre (odd credito-cuotas, S2, S10, S11, S14.5, S19):
#   1. Venta fiada completa: cotizar -> cliente, carrito, inicial, plazo,
#      frecuencia -> simulacion -> metodo de la inicial -> confirmar. Queda
#      UN contrato ACTIVO con la tasa de la promocion, 6 cuotas que suman el
#      capital y el interes amortizado, la inicial cobrada, el stock
#      descontado una vez y la venta EN_PROCESO fuera de la lista de
#      pendientes.
#   2. Fallo dentro del cierre (criterio 5): con la app esperando
#      "Confirmar la venta fiada?" se cambia la inicial minima desde
#      otra conexion; el alta la rechaza y NO queda nada: ni venta, ni
#      lineas, ni pago, ni contrato, y el stock vuelve solo.
#
# Uso:
#   DB_NAME=BALBU_TECH_TEST BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER=<u> BALBU_PASS=<p> \
#   bash db/test-credito-pos.sh
# ESCRIBE y COMMITEA (la app es otra conexion): usa marcadores ZZ POSCRED y
# los borra al salir. Para el fallo cerrado de T3, deja fuera y vuelve a crear la rutina del selector;
# la limpieza tambien la repone si la prueba corta. Solo corre contra BALBU_TECH_TEST o LAB.
set -u
export BALBU_ALLOW_DEV_LOGIN=1

APP="${APP:-./output/app}"
LIMITE="${LIMITE:-60}"
DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
# database.cpp usa DB_USER/DB_PASSWORD (no DB_ADMIN_*): exportar el acceso
# administrativo de la base descartable para que la app pueda iniciar.
export DB_USER DB_PASSWORD
# seed-admin actualiza la cuenta admin vinculada al empleado test fijo. Limpio
# sus intentos fallidos en esta base descartable para aislarla de la batería.
BALBU_USER="admin"
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS}"
export BALBU_USER BALBU_PASS

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO correr este test contra $DB_NAME. Usa BALBU_TECH_TEST." >&2; exit 2 ;;
esac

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

# Solo sobrevive estado de pruebas en BALBU_TECH_TEST o BALBU_TECH_TEST_LAB: los intentos fallidos
# previos bloquean el usuario por unos minutos. Se limpia únicamente el fixture.
M -e "DELETE FROM LOG_ACCESOS WHERE USUARIO = '$BALBU_USER';" >/dev/null
bash db/seed-admin.sh "$BALBU_USER" "$BALBU_PASS" ADMIN >/dev/null

SELECTOR_PROMO_DROPPED=0
restaurar_selector_promo() {
    [ "$SELECTOR_PROMO_DROPPED" = 1 ] || return 0
    M < db/migraciones/2027-01-10-promos-venta-carrito.sql >/dev/null || return 1
    # El usuario de test crea la rutina al reponerla y conserva EXECUTE en la BD de laboratorio;
    # los GRANT de balbu_app se aplican aparte por el pase de migracion.
    SELECTOR_PROMO_DROPPED=0
}

limpiar_db() {
    local limpieza_rc=0
    restaurar_selector_promo || limpieza_rc=1
    [ "$TRIGGERS_LIMPIEZA_FALLO" = 0 ] || return 1
    if [ "$TRIGGERS_PRUEBA_LISTO" != 1 ]; then
        if [ -n "$TRIGGERS_PRUEBA_TMP" ] || ! triggers_guardar TR_BLOQUEAR_BORRADO_VENTA; then
            echo 'FALLO: no se guardaron los triggers; no se borro nada' >&2
            TRIGGERS_LIMPIEZA_FALLO=1
            return 1
        fi
    fi
    M --force >/dev/null 2>&1 <<'SQL' || limpieza_rc=1
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_VENTA;
SET @ventas = (SELECT GROUP_CONCAT(V.ID_VENTA) FROM VENTAS V
                 JOIN CLIENTES C ON C.ID_CLIENTE = V.ID_CLIENTE
                WHERE C.NOMBRE LIKE 'ZZ POSCRED%');
DELETE FROM AUTORIZACIONES_CREDITO WHERE MOTIVO = 'ZZ POSCRED EXCEPCION';
DELETE A FROM AUTORIZACIONES_CREDITO A JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = A.ID_FINANCIAMIENTO
 WHERE FIND_IN_SET(F.ID_VENTA, @ventas);
DELETE C FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO
 WHERE FIND_IN_SET(F.ID_VENTA, @ventas);
DELETE L FROM FINANCIAMIENTO_LINEAS L JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = L.ID_FINANCIAMIENTO
 WHERE FIND_IN_SET(F.ID_VENTA, @ventas);
DELETE FROM FINANCIAMIENTOS WHERE FIND_IN_SET(ID_VENTA, @ventas);
DELETE FROM PAGOS WHERE FIND_IN_SET(ID_VENTA, @ventas);
DELETE FROM HISTORIAL_ESTADOS_VENTA WHERE FIND_IN_SET(ID_VENTA, @ventas);
DELETE FROM VENTAS WHERE FIND_IN_SET(ID_VENTA, @ventas);
DELETE FROM TASAS_CREDITO WHERE ID_PROMOCION IN
    (SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZ POSCRED PROMO');
DELETE FROM PROMOCIONES_CREDITO WHERE NOMBRE LIKE 'ZZ POSCRED%';
DELETE FROM HISTORIAL_MOVIMIENTOS_PRODUCTO WHERE ID_PRODUCTO IN
    (SELECT ID_PRODUCTO FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ POSCRED%');
DELETE FROM MOVIMIENTOS_INVENTARIO WHERE ID_PRODUCTO IN
    (SELECT ID_PRODUCTO FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ POSCRED%');
DELETE FROM INVENTARIO WHERE ID_PRODUCTO IN
    (SELECT ID_PRODUCTO FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ POSCRED%');
DELETE FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ POSCRED%';
DELETE FROM CATEGORIAS WHERE NOMBRE = 'ZZ POSCRED CAT';
DELETE FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE IN
    (SELECT ID_CLIENTE FROM CLIENTES WHERE NOMBRE LIKE 'ZZ POSCRED%');
DELETE FROM CLIENTES WHERE NOMBRE LIKE 'ZZ POSCRED%';
DELETE FROM METODOS_PAGO WHERE NOMBRE = 'ZZ POSCRED EFECTIVO';
SQL
    triggers_restaurar || { echo 'FALLO: restauracion de triggers' >&2; TRIGGERS_LIMPIEZA_FALLO=1; limpieza_rc=1; }
    [ "$limpieza_rc" = 0 ] || { TRIGGERS_LIMPIEZA_FALLO=1; return 1; }
}
TMP="$(mktemp -d "${TMPDIR:-/tmp}/credito-pos.XXXXXX")"
. db/lib-turno-prueba.sh
limpiar() {
    local rc=$?
    trap - EXIT
    limpiar_db || rc=1
    if [ "$TRIGGERS_PRUEBA_LISTO" = 1 ]; then triggers_restaurar || { echo 'FALLO: restauracion de triggers al salir' >&2; TRIGGERS_LIMPIEZA_FALLO=1; }; fi
    triggers_limpiar_tmp || rc=1
    [ "$TRIGGERS_LIMPIEZA_FALLO" = 0 ] || rc=1
    turno_prueba_limpiar || rc=1
    rm -rf "$TMP"
    exit "$rc"
}
trap limpiar EXIT

fail=0
ok()    { echo "OK    $1"; }
fallo() { echo "FALLO $1: $2"; fail=1; }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3" "obtenido '$1', esperado '$2'"; fi; }

# ---------------------------------------------------------------------------
# Escenario: dos clientes con cedula, un celular de 30,000 (exento, para que
# los montos sean exactos) en una categoria con promocion propia: inicial 10 %
# y matriz [1,13) meses x [0 %, sin tope) al 12 %.
# ---------------------------------------------------------------------------
echo "--- 0. escenario ---"
limpiar_db || exit 1
# S42: vender exige un turno abierto; si no hay ninguno se abre uno de prueba.
turno_prueba_asegurar || { echo "FALLO: no se pudo asegurar un turno de caja de prueba." >&2; exit 1; }
M --force >/dev/null 2>&1 <<'SQL'
SET @mar = (SELECT ID_MARCA FROM MARCAS ORDER BY ID_MARCA LIMIT 1);
SET @prov = (SELECT ID_PROVEEDOR FROM PROVEEDORES ORDER BY ID_PROVEEDOR LIMIT 1);
INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZ POSCRED CAT');
SET @cat = LAST_INSERT_ID();
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR, EXENTO_ITBIS)
VALUES ('ZZ POSCRED CELULAR', 'marcador credito pos', 30000.00, 'ZZ-POSCRED', @mar, @cat, @prov, 1);
SET @p = LAST_INSERT_ID();
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES (@p, 10, 1, 'ZZ');
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR, EXENTO_ITBIS)
VALUES ('ZZ POSCRED CONTADO', 'fixture venta promo contado', 1000.00, 'ZZ-POSCRED-CASH', @mar, @cat, @prov, 1);
SET @cashp = LAST_INSERT_ID();
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES (@cashp, 10, 1, 'ZZ');
INSERT INTO CLIENTES (NOMBRE, CEDULA, TELEFONO, EMAIL)
VALUES ('ZZ POSCRED UNO', '00399900001', '8093990001', 'zz.poscred1@correo.test'),
       ('ZZ POSCRED DOS', '00399900002', '8093990002', 'zz.poscred2@correo.test');
-- T6a2a: perfil elegible (ingreso y antiguedad) para que la venta fiada se
-- autoapruebe por capacidad y el flujo no pida excepcion gerencial.
INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA)
SELECT C.ID_CLIENTE, 100000.00, CURDATE() - INTERVAL 24 MONTH,
       (SELECT ID_EMPLEADO FROM EMPLEADOS ORDER BY ID_EMPLEADO LIMIT 1)
  FROM CLIENTES C WHERE C.NOMBRE LIKE 'ZZ POSCRED%';
INSERT INTO METODOS_PAGO (NOMBRE) VALUES ('ZZ POSCRED EFECTIVO');
INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT, ID_CATEGORIA)
VALUES ('ZZ POSCRED PROMO', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY, 10, @cat);
INSERT INTO TASAS_CREDITO (ID_PROMOCION, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
VALUES (LAST_INSERT_ID(), 1, 13, 0, NULL, 12);
-- T3: producto con descuento fijo para elegir desde Promo en contado.
INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, ESTADO, ID_PRODUCTO, TIPO_DESCUENTO, VALOR_DESCUENTO)
VALUES ('ZZ POSCRED CONTADO PROMO', CURDATE() - INTERVAL 1 DAY, CURDATE() + INTERVAL 30 DAY,
        'ACTIVA', @cashp, 'MONTO', 500.00);
SQL
prod="$(N "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE NOMBRE = 'ZZ POSCRED CELULAR';")"
cli1="$(N "SELECT ID_CLIENTE FROM CLIENTES WHERE NOMBRE = 'ZZ POSCRED UNO';")"
cli2="$(N "SELECT ID_CLIENTE FROM CLIENTES WHERE NOMBRE = 'ZZ POSCRED DOS';")"
met="$(N "SELECT ID_METODO_PAGO FROM METODOS_PAGO WHERE NOMBRE = 'ZZ POSCRED EFECTIVO';")"
promo="$(N "SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE = 'ZZ POSCRED PROMO';")"
cashprod="$(N "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE NOMBRE = 'ZZ POSCRED CONTADO';")"
if [[ "$prod" =~ ^[0-9]+$ && "$cashprod" =~ ^[0-9]+$ && "$cli1" =~ ^[0-9]+$ && "$cli2" =~ ^[0-9]+$ && "$met" =~ ^[0-9]+$ && "$promo" =~ ^[0-9]+$ ]]; then
    ok "escenario armado (producto #$prod, clientes #$cli1 y #$cli2)"
else
    echo "FALLO: no se pudo armar el escenario." >&2
    exit 1
fi

APP_PID=""
abrir_app() {
    local fifo="$TMP/in"
    rm -f "$fifo"; mkfifo "$fifo"
    ( timeout "$LIMITE" "$APP_ABS" <"$fifo" >"$1" 2>&1 ) &
    APP_PID=$!
    exec 3>"$fifo"
}
escribir() { printf '%b' "$1" >&3; }
esperar() {
    for _ in $(seq 1 150); do
        grep -qF -- "$2" "$1" 2>/dev/null && return 0
        sleep 0.2
    done
    return 1
}
cerrar_app() { exec 3>&- 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; }
recibir_inicial() {
    local out="$1" recibido="${2:-}"
    esperar "$out" "Monto recibido (Enter = " || { fallo "monto recibido" "no pidio el efectivo entregado"; return 1; }
    if [ -n "$recibido" ]; then escribir "$recibido\n"; else escribir '\n'; fi
    esperar "$out" "Entregado: " || { fallo "monto recibido" "no mostro cuanto entrego el cliente"; return 1; }
    esperar "$out" "Devuelto: " || { fallo "cambio" "no mostro el cambio"; return 1; }
}

# Deja la app esperando confirmacion, tras cotizar por el flujo independiente.
fiado() {
    local out="$1" cli="$2" candidata="${3:-}"
    cotizacion "$out" "$cli" existente "${4:-1}" "${5:-}" || return 1
    if [ -n "$candidata" ]; then
        escribir "$candidata\n"
        esperar "$out" "Esta tasa no esta dentro del rango del cliente y no se puede aplicar" || return 1
    fi
    escribir 'c\n'
    if [ -n "$candidata" ]; then
        esperar "$out" "Se aplica la tasa recomendada: 13.000000 %" || { fallo "S30 tasa recomendada" "no aviso que usa la recomendada"; return 1; }
    fi
    esperar "$out" "Tasa seleccionada: 13.000000 %" || { fallo "tasa seleccionada" "no uso recomendada"; return 1; }
    esperar "$out" "SIMULACION DE CUOTAS" || { fallo "simulacion" "no mostro las cuotas"; return 1; }
    esperar "$out" "ID metodo para la inicial: " && escribir "$met\n"
    recibir_inicial "$out" "${6:-}" || return 1
    esperar "$out" "Confirmar la venta fiada? (s/n): " || { fallo "confirmacion" "no pidio confirmar"; return 1; }
}

cotizacion() {
    local out="$1" cli="$2" perfil="$3" frecuencia="${4:-1}" opcion="${5:-}"
    abrir_app "$out"
    escribir '\n13\n20\n'
    esperar "$out" "ID cliente: " || return 1
    escribir "$cli\n"
    if [ "$perfil" = nuevo ]; then
        esperar "$out" "Ingreso neto mensual" || return 1
        escribir '100000\n2020-01-01\ns\n'
    else
        esperar "$out" "Actualizar perfil" || return 1
        escribir 'n\n'
    fi
    esperar "$out" "Producto: " || return 1
    escribir "$prod\n1\n\n\n"
    esperar "$out" "Inicial (RD\$): " || return 1
    if grep -qF 'Descuento % (Enter = 0): ' "$out"; then
        fallo "carrito fiado" "todavia ofrece descuento manual"
        return 1
    fi
    escribir "3000\n6\n$frecuencia\n$opcion\n"
    esperar "$out" "Tasa candidata" || return 1
}

# S40: rechazar antes del carrito tanto al cargar como al guardar el perfil.
fecha_s40="$(N 'SELECT CURDATE() - INTERVAL 3 MONTH;')"
N "UPDATE PERFIL_CREDITO_CLIENTE SET FECHA_INICIO_EMPLEO='$fecha_s40' WHERE ID_CLIENTE=$cli2;" >/dev/null
for perfil_s40 in existente actualizado; do
    out_s40="$TMP/s40-$perfil_s40.txt"
    abrir_app "$out_s40"
    escribir '\n13\n20\n'
    if esperar "$out_s40" 'ID cliente: '; then
        escribir "$cli2\n"
        if esperar "$out_s40" 'Actualizar perfil'; then
            if [ "$perfil_s40" = actualizado ]; then
                escribir "s\n123456\n$fecha_s40\ns\n"
                esperar "$out_s40" 'Perfil de credito guardado.' || fallo 'S40 perfil' 'no guardo el perfil'
            else
                escribir 'n\n'
            fi
            esperar "$out_s40" 'El cliente tiene menos de 6 meses en su empleo actual: no califica para venta fiada.' || fallo 'S40 antiguedad' 'no informo el rechazo'
        else
            fallo 'S40 antiguedad' 'no llego al perfil'
        fi
    else
        fallo 'S40 antiguedad' 'no llego a cliente'
    fi
    escribir '0\n0\n0\n'; cerrar_app
    sed 's/\x1b\[[0-9;]*m//g' "$out_s40" | grep -qxF 'El cliente tiene menos de 6 meses en su empleo actual: no califica para venta fiada.' && ok "S40 $perfil_s40 mensaje exacto" || fallo "S40 $perfil_s40" 'mensaje no es una linea exacta'
    grep -qF 'Producto: ' "$out_s40" && fallo "S40 $perfil_s40" 'pidio producto' || ok "S40 $perfil_s40 sin carrito"
    igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE=$cli2;")" 0 "S40 $perfil_s40 sin venta"
    igual "$(N "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_CLIENTE=$cli2;")" 0 "S40 $perfil_s40 sin financiamiento"
done
igual "$(N "SELECT CONCAT(INGRESO_NETO_MENSUAL, '|', FECHA_INICIO_EMPLEO) FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE=$cli2;")" "123456.00|$fecha_s40" 'S40 guarda el perfil antes del rechazo'

# El limite inclusivo de seis meses llega al carrito y se cancela vacio.
N "UPDATE PERFIL_CREDITO_CLIENTE SET FECHA_INICIO_EMPLEO=CURDATE() - INTERVAL 6 MONTH WHERE ID_CLIENTE=$cli2;" >/dev/null
out_s40="$TMP/s40-seis-meses.txt"
abrir_app "$out_s40"
escribir '\n13\n20\n'
if esperar "$out_s40" 'ID cliente: '; then
    escribir "$cli2\n"
    if esperar "$out_s40" 'Actualizar perfil'; then
        escribir 'n\n'
        esperar "$out_s40" 'Producto: ' && ok 'S40 seis meses llega al carrito' || fallo 'S40 seis meses' 'no llego al carrito'
        escribir '\n'
    else
        fallo 'S40 seis meses' 'no llego al perfil'
    fi
else
    fallo 'S40 seis meses' 'no llego a cliente'
fi
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE=$cli2;")" 0 'S40 seis meses cancelado sin venta'
igual "$(N "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_CLIENTE=$cli2;")" 0 'S40 seis meses cancelado sin financiamiento'
N "UPDATE PERFIL_CREDITO_CLIENTE SET INGRESO_NETO_MENSUAL=100000, FECHA_INICIO_EMPLEO=CURDATE() - INTERVAL 24 MONTH WHERE ID_CLIENTE=$cli2;" >/dev/null

# ===========================================================================
# CASO 1: venta fiada completa
# ===========================================================================
echo "--- 1. venta fiada completa ---"
out1="$TMP/caso1.txt"
if fiado "$out1" "$cli1" "" 1 "" $'2999\n3300'; then
    escribir 's\n'
    esperar "$out1" "La venta queda EN_PROCESO hasta terminar de pagar." \
        && ok "la caja confirmo el contrato" || fallo "confirmacion" "no informo el contrato"
fi
escribir '0\n0\n0\n'
cerrar_app
sed 's/\x1b\[[0-9;]*m//g' "$out1" > "$TMP/caso1.limpio"

venta1="$(N "SELECT MAX(ID_VENTA) FROM VENTAS WHERE ID_CLIENTE = $cli1;")"
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE = $cli1;")" "1" "S10 una sola venta (la fiada no crea ventas extra)"
igual "$(N "SELECT ESTADO FROM VENTAS WHERE ID_VENTA = ${venta1:-0};")" "EN_PROCESO" "S10 la venta fiada queda EN_PROCESO"
igual "$(N "SELECT CONCAT_WS('|', ESTADO, PRECIO_TOTAL, INICIAL, CAPITAL, TASA_ANUAL, FRECUENCIA, PLAZO_MESES) FROM FINANCIAMIENTOS WHERE ID_VENTA = ${venta1:-0};")" \
      "ACTIVO|30000.00|3000.00|27000.00|13.000000|MENSUAL|6" "S2/S19 contrato con la tasa de la promocion"
igual "$(N "SELECT CONCAT(COUNT(*), '|', SUM(C.CAPITAL), '|', SUM(C.INTERES)) FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO WHERE F.ID_VENTA = ${venta1:-0};")" \
      "6|27000.00|1032.93" "S4/S11 seis cuotas amortizadas al 13 % (12 % + 1 por plazo 6, S29) que suman el capital"
igual "$(N "SELECT CONCAT(COUNT(*), '|', IFNULL(SUM(MONTO), 0), '|', IFNULL(SUM(MONTO_RECIBIDO), 0)) FROM PAGOS WHERE ID_VENTA = ${venta1:-0};")" "1|3000.00|3300.00" "S11 se cobra solo la inicial y se registra lo recibido"
grep -qF "El monto recibido no puede ser menor que la inicial" "$TMP/caso1.limpio" && ok "no acepta efectivo menor que la inicial" || fallo "monto recibido" "acepto menos que la inicial"
grep -qE 'Entregado: RD\$3,?300\.00' "$TMP/caso1.limpio" && ok "muestra el efectivo entregado" || fallo "monto recibido" "no mostro RD\$3300.00"
grep -qE 'Devuelto: RD\$300\.00' "$TMP/caso1.limpio" && ok "muestra el vuelto" || fallo "cambio" "no mostro RD\$300.00"
igual "$(N "SELECT ID_PROMOCION FROM FINANCIAMIENTO_LINEAS L JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = L.ID_FINANCIAMIENTO WHERE F.ID_VENTA = ${venta1:-0};")" "$promo" "S19 la linea guarda la promocion aplicada"
igual "$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = $prod;")" "9" "S10 el stock baja una sola vez"
igual "$(N "SELECT COUNT(*) FROM VISTA_VENTAS_PENDIENTES_PAGO WHERE ID_VENTA = ${venta1:-0};")" "0" "S10 la venta fiada no aparece en pendientes de 48 h"

# ===========================================================================
# CASO 2: falla el alta dentro del cierre -> no queda nada (criterio 5)
# ===========================================================================
echo "--- 2. fallo dentro del cierre: todo o nada ---"
out2="$TMP/caso2.txt"
if fiado "$out2" "$cli2"; then
    # Todavia no hay transaccion: se sube la inicial minima que se acaba de
    # cotizar. (Desde T6a2a otra tasa dentro de la banda es valida, asi que el
    # cambio que invalida la propuesta es la inicial.)
    N "UPDATE PROMOCIONES_CREDITO SET INICIAL_MINIMA_PCT = 20 WHERE ID_PROMOCION = $promo;" >/dev/null
    escribir 's\n'
    esperar "$out2" "se revirtió completa" \
        && ok "la caja informo que no se registro nada" || fallo "reverso" "no informo el reverso"
    esperar "$out2" "LA INICIAL MINIMA ES 6000.00" \
        && ok "la base explico por que (la inicial minima cambio)" || fallo "motivo" "no mostro el motivo"
fi
escribir '\nn\n0\n0\n0\n'
cerrar_app
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE = $cli2;")" "0" "S14.5 no quedo la venta"
igual "$(N "SELECT COUNT(*) FROM PAGOS P JOIN VENTAS V ON V.ID_VENTA = P.ID_VENTA WHERE V.ID_CLIENTE = $cli2;")" "0" "S14.5 no quedo la inicial"
igual "$(N "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_CLIENTE = $cli2;")" "0" "S14.5 no quedo contrato"
igual "$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = $prod;")" "9" "S14.5 el stock volvio solo"

# Cotizador independiente: conservar simulacion y cancelacion.
N "UPDATE PROMOCIONES_CREDITO SET INICIAL_MINIMA_PCT = 10 WHERE ID_PROMOCION = $promo;" >/dev/null

out3="$TMP/cotizacion.txt"
stock_antes="$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = $prod;")"
if cotizacion "$out3" "$cli2" existente; then
    escribir '12\n'
    esperar "$out3" "este cliente se le puede aplicar esa tasa" || fallo "tasa aplicable" "no mostro mensaje"
    escribir '50\n'
    esperar "$out3" "Esta tasa no esta dentro del rango del cliente y no se puede aplicar" || fallo "tasa fuera de banda" "no mostro mensaje"
    escribir '\n'
    esperar "$out3" "Cotizacion cancelada" || fallo "cancelacion" "no informo cancelacion"
else
    fallo "cotizador" "no llego a tasa candidata"
fi
escribir '0\n0\n0\n'; cerrar_app
for mensaje in 'TABLA DE ALTERNATIVAS' 'Tasa recomendada:' 'Tasa minima:' 'Tasa maxima:'; do
    grep -qF "$mensaje" "$out3" && ok "$mensaje" || fallo "cotizacion" "falta $mensaje"
done
# S26: eligiendo 6 meses, la tabla muestra solo 1..6.
tabla3="$(sed 's/\x1b\[[0-9;]*m//g' "$out3" | sed -n '/TABLA DE ALTERNATIVAS/,/Tasa recomendada:/p')"
igual "$(printf '%s\n' "$tabla3" | grep -cE '^[* ] [0-9]+ \| RD\$')" 6 "S26 tabla con 6 filas al elegir 6 meses"
igual "$(printf '%s\n' "$tabla3" | grep -cE '^[* ] (7|8|9|10|11|12) \| RD\$')" 0 "S26 tabla sin plazos mayores al elegido"

# S25: si la cotizacion no aplica, vuelve a pedir la inicial de la misma compra.
out9="$TMP/reintento-inicial.txt"
abrir_app "$out9"
escribir '\n13\n20\n'
if esperar "$out9" "ID cliente: "; then
    escribir "$cli2\n"
    esperar "$out9" "Actualizar perfil" && escribir 'n\n'
    esperar "$out9" "Producto: " && escribir "$prod\n1\n\n\n"
    esperar "$out9" "Inicial (RD\$): " && escribir '0\n6\n1\n\n'
    esperar "$out9" "No se puede financiar" || fallo "S25 inicial" "no informo el motivo"
    for _ in $(seq 1 50); do [ "$(grep -o 'Inicial (RD\$): ' "$out9" | wc -l)" -ge 2 ] && break; sleep 0.2; done
    igual "$(grep -o 'Inicial (RD\$): ' "$out9" | wc -l)" 2 "S25 vuelve a pedir la inicial"
    escribir '3000\n6\n1\n\n'
    esperar "$out9" "Tasa candidata" && escribir '\n'
    esperar "$out9" "Cotizacion cancelada" || fallo "S25 inicial" "no siguio la misma cotizacion"
else
    fallo "S25 inicial" "no llego a cliente"
fi
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE = $cli2;")" 0 "S25 reintentar no crea venta"
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE = $cli2;")" 0 "cancelar no crea venta"
igual "$(N "SELECT COUNT(*) FROM PAGOS P JOIN VENTAS V ON V.ID_VENTA=P.ID_VENTA WHERE V.ID_CLIENTE=$cli2;")" 0 "cancelar no crea pago"
igual "$(N "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_CLIENTE=$cli2;")" 0 "cancelar no crea contrato"
igual "$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$prod;")" "$stock_antes" "cancelar no cambia stock"

N "DELETE FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE=$cli2;" >/dev/null
out4="$TMP/perfil.txt"
if cotizacion "$out4" "$cli2" nuevo; then
    escribir '\n'
    esperar "$out4" "Cotizacion cancelada" || fallo "perfil" "no cancelo"
else
    fallo "perfil" "no llego a tasa candidata"
fi
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT CONCAT(INGRESO_NETO_MENSUAL, '|', FECHA_INICIO_EMPLEO) FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE=$cli2;")" '100000.00|2020-01-01' "perfil elegido queda guardado al cancelar"
# S27: al guardar el perfil se ve el cliente, su capacidad, el limite y cuanto se le puede fiar.
ced2="$(N "SELECT CEDULA FROM CLIENTES WHERE ID_CLIENTE=$cli2;")"
p4="$(sed 's/\x1b\[[0-9;]*m//g' "$out4")"
printf '%s\n' "$p4" | grep -qF "Cliente #$cli2 | Cedula $ced2 | ZZ POSCRED DOS" && ok "S27 muestra ID, cedula y nombre al guardar el perfil" || fallo "S27 perfil" "no mostro ID, cedula y nombre"
printf '%s\n' "$p4" | grep -qxF 'Puede pagar por mes hasta: RD$30000.00 (30% del ingreso menos lo que ya paga)' && ok "S38 muestra capacidad mensual" || fallo "S38 perfil" "no mostro capacidad mensual"
# topes-credito (T1/S4): el limite disponible es el tope de su categoria (ESTANDAR 60000 sin historial), no el techo general.
printf '%s\n' "$p4" | grep -qxF 'Limite de credito disponible: RD$60000.00' && ok "S38 muestra limite disponible (tope de categoria)" || fallo "S38 perfil" "no mostro limite disponible"
printf '%s\n' "$p4" | grep -qE '^(Se le puede fiar en total hasta: RD\$[0-9]+00\.00|No se puede calcular cuanto se le puede fiar en total: .+)$' && ok "S27 muestra el monto a fiar (multiplo de 500) o el motivo" || fallo "S27 perfil" "no mostro el monto a fiar"

# Una candidata rechazada no sustituye la recomendada.
out5="$TMP/rechazada.txt"
if fiado "$out5" "$cli2" 50; then
    escribir 's\n'
    esperar "$out5" "La venta queda EN_PROCESO hasta terminar de pagar." || fallo "tasa rechazada" "no confirmo"
else
    fallo "tasa rechazada" "no llego a confirmar"
fi
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT TASA_ANUAL FROM FINANCIAMIENTOS WHERE ID_CLIENTE=$cli2;")" '13.000000' "candidata rechazada conserva recomendada"

# S24: la capacidad no se salta con gerente; la app muestra el motivo y vuelve a la inicial.
N "UPDATE PERFIL_CREDITO_CLIENTE SET INGRESO_NETO_MENSUAL=1000 WHERE ID_CLIENTE=$cli2;" >/dev/null
out10="$TMP/capacidad.txt"
abrir_app "$out10"
escribir '\n13\n20\n'
if esperar "$out10" "ID cliente: "; then
    escribir "$cli2\n"
    esperar "$out10" "Actualizar perfil" && escribir 'n\n'
    esperar "$out10" "Producto: " && escribir "$prod\n1\n\n\n"
    esperar "$out10" "Inicial (RD\$): " && escribir '3000\n6\n1\n\n'
    esperar "$out10" "SUPERA LA CAPACIDAD MENSUAL DEL CLIENTE" || fallo "S24 capacidad" "no mostro el motivo de capacidad"
    for _ in $(seq 1 50); do [ "$(grep -o 'Inicial (RD\$): ' "$out10" | wc -l)" -ge 2 ] && break; sleep 0.2; done
    igual "$(grep -o 'Inicial (RD\$): ' "$out10" | wc -l)" 2 "S24 sobre capacidad vuelve a pedir la inicial"
    grep -qF "Usuario del gerente" "$out10" && fallo "S24 capacidad" "pidio gerente" || ok "S24 sobre capacidad no pide gerente"
else
    fallo "S24 capacidad" "no llego a cliente"
fi
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE = $cli2 AND ESTADO = 'EN_PROCESO' AND ID_VENTA NOT IN (SELECT ID_VENTA FROM FINANCIAMIENTOS);")" 0 "S24 rechazo por capacidad no deja venta"

# Excepcion por mora en el contrato previo, con antiguedad y capacidad suficientes:
# motivo vacio rechazado y autorizacion admin.
N "UPDATE PERFIL_CREDITO_CLIENTE SET INGRESO_NETO_MENSUAL=100000, FECHA_INICIO_EMPLEO=CURDATE() - INTERVAL 24 MONTH WHERE ID_CLIENTE=$cli2;
   UPDATE CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO=C.ID_FINANCIAMIENTO
      SET C.VENCIMIENTO=DATE_SUB(CURDATE(), INTERVAL (F.DIAS_GRACIA + 1) DAY)
    WHERE F.ID_CLIENTE=$cli2 AND F.ESTADO='ACTIVO' AND C.NUMERO=1;" >/dev/null
igual "$(N "SELECT COUNT(*) FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO=C.ID_FINANCIAMIENTO WHERE F.ID_CLIENTE=$cli2 AND F.ESTADO='ACTIVO' AND C.ESTADO <> 'PAGADA' AND C.VENCIMIENTO + INTERVAL F.DIAS_GRACIA DAY < CURDATE();")" 1 "S18 cuota vencida requiere excepcion gerencial"
# Cancelar en "Confirmar la venta fiada?" no deja venta ni autorizacion:
# la clave del gerente se pide recien despues de confirmar.
tok0="$(N "SELECT COUNT(*) FROM AUTORIZACIONES_CREDITO;")"
ven0="$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE=$cli2;")"
stock0="$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = $prod;")"
out8="$TMP/excepcion-cancelada.txt"
if cotizacion "$out8" "$cli2" existente; then
    escribir 'c\n'
    esperar "$out8" "ID metodo para la inicial: " && escribir "$met\n"
    recibir_inicial "$out8" || fallo "excepcion cancelada" "no manejo el monto inicial"
    if esperar "$out8" "Confirmar la venta fiada? (s/n): "; then
        escribir 'n\n'
        esperar "$out8" "Venta fiada cancelada: no se registro nada." || fallo "excepcion cancelada" "no informo la cancelacion"
    else
        fallo "excepcion cancelada" "pidio otra cosa antes de confirmar"
    fi
else
    fallo "excepcion cancelada" "no llego a cotizar"
fi
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT COUNT(*) FROM AUTORIZACIONES_CREDITO;")" "$tok0" "S23 cancelar no deja autorizacion gerencial"
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE=$cli2;")" "$ven0" "S23 cancelar no deja venta"
igual "$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = $prod;")" "$stock0" "S23 cancelar no toca stock"

out7="$TMP/excepcion.txt"
if cotizacion "$out7" "$cli2" existente; then
    escribir 'c\n'
    esperar "$out7" "ID metodo para la inicial: " && escribir "$met\n"
    recibir_inicial "$out7" || fallo "excepcion" "no manejo el monto inicial"
    esperar "$out7" "Confirmar la venta fiada? (s/n): " && escribir 's\n'
    if esperar "$out7" "Usuario del gerente (Enter = cancelar): "; then
        escribir "$BALBU_USER\n$BALBU_PASS\n\n"
        esperar "$out7" "El motivo de la excepcion es obligatorio." || fallo "excepcion" "acepto motivo vacio"
        escribir "$BALBU_USER\n$BALBU_PASS\nZZ POSCRED EXCEPCION\n"
        esperar "$out7" "Excepcion autorizada para esta cotizacion." || fallo "excepcion" "no autorizo"
        esperar "$out7" "La venta queda EN_PROCESO hasta terminar de pagar." || fallo "excepcion" "no confirmo"
    else
        fallo "excepcion" "no pidio gerente"
    fi
else
    fallo "excepcion" "no llego a cotizar"
fi
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_CLIENTE=$cli2 AND ID_EMPLEADO_APRUEBA IS NOT NULL;")" 1 "excepcion registra aprobador"

# R3-001: una consulta fallida no puede continuar y cerrar una venta sin la promo elegida.
if ! M -e "DROP PROCEDURE 45_SP_LISTAR_PROMOS_VENTA_PRODUCTO;" >/dev/null; then
    fallo "promo fallo cerrado" "no pudo provocar el error del selector"; exit 1
fi
SELECTOR_PROMO_DROPPED=1
venta_fail_antes="$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE=$cli1;")"
stock_fail_antes="$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$cashprod;")"
out6fail="$TMP/rapida-promo-falla.txt"
abrir_app "$out6fail"
escribir "\n13\n1\n$cashprod\n1\n\n\n1\n"
esperar "$out6fail" "No se pudieron listar las promociones" || fallo "promo fallo cerrado" "no recibio el error de consulta"
sleep 0.2
if grep -qF 'Venta cancelada: no se pudo validar la promocion seleccionada.' "$out6fail"; then
    ok "promo fallo cerrado: cancela el carrito"
else
    fallo "promo fallo cerrado" "no cancelo tras fallar el selector"
fi
escribir "\nn\n0\n0\n0\n"; cerrar_app
if grep -qF 'Cerrar venta? (s/n): ' "$out6fail"; then fallo "promo fallo cerrado" "permitio cerrar tras fallar el selector"; else ok "promo fallo cerrado: no ofrece cerrar"; fi
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE=$cli1;")" "$venta_fail_antes" "promo fallo cerrado: no crea venta"
igual "$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$cashprod;")" "$stock_fail_antes" "promo fallo cerrado: no toca stock"
restaurar_selector_promo || fallo "promo fallo cerrado" "no restauro el selector"

out6="$TMP/rapida.txt"
abrir_app "$out6"
escribir "\n13\n1\n$cashprod\n1\n\n\n"
esperar "$out6" "Promo: numero de linea (Enter = continuar): " || fallo "venta rapida" "no ofrece Promo en el carrito"
if grep -qF 'Descuento % (Enter = 0): ' "$out6"; then fallo "venta rapida" "todavia ofrece descuento manual"; else ok "venta rapida sin descuento manual"; fi
escribir "1\n"
esperar "$out6" "Promociones para ZZ POSCRED CONTADO:" || fallo "promo contado" "no lista las promociones del producto"
esperar "$out6" "Numero de promo (Enter = conservar actual): " || fallo "promo contado" "no permite elegir promocion"
escribir "1\n\n"
esperar "$out6" "Promo: ZZ POSCRED CONTADO PROMO" || fallo "promo contado" "no muestra la promocion elegida en carrito"
esperar "$out6" "Cerrar venta? (s/n): " || fallo "venta rapida" "prompt incorrecto"
if grep -qF 'f = fiado' "$out6"; then fallo "venta rapida" "ofrece fiado"; else ok "venta rapida sin fiado"; fi
escribir "s\n$cli1\nn\n"
esperar "$out6" "Queda EN_PROCESO para cobrar despues." || fallo "contado" "no conservo cierre sin pago"
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT COUNT(*) FROM VENTAS V JOIN DETALLES_VENTA D ON D.ID_VENTA=V.ID_VENTA WHERE V.ID_CLIENTE=$cli1 AND V.ESTADO='EN_PROCESO' AND D.ID_PRODUCTO=$cashprod AND D.ID_PROMOCION=(SELECT ID_PROMOCION FROM PROMOCIONES_CREDITO WHERE NOMBRE='ZZ POSCRED CONTADO PROMO') AND D.SUBTOTAL=500.00;")" 1 "venta rapida guarda promocion y monto descontado"

# S37: verificar las fechas de los contratos por la interfaz real.
# date suma meses desde el dia 1 para evitar desbordes de fin de mes.
fecha_clamp() {
    local mes="$1" dia="$2" ultimo
    ultimo="$(date -d "$mes +1 month -1 day" +%d)"
    if (( 10#$dia > 10#$ultimo )); then dia="$ultimo"; fi
    printf '%s-%02d\n' "${mes%-01}" "$((10#$dia))"
}
N "UPDATE PERFIL_CREDITO_CLIENTE SET INGRESO_NETO_MENSUAL=1000000, FECHA_INICIO_EMPLEO=CURDATE() - INTERVAL 24 MONTH WHERE ID_CLIENTE=$cli2;" >/dev/null
for caso in mensual quincenal normal; do
    # Cada caso crea un contrato de RD$27,000: se dan por liquidados los anteriores
    # para no chocar con el limite de RD$100,000 por cliente.
    N "UPDATE FINANCIAMIENTOS SET ESTADO='LIQUIDADO' WHERE ID_CLIENTE=$cli2 AND ESTADO='ACTIVO';" >/dev/null
    hoy="$(N 'SELECT CURDATE();')"
    mes="${hoy%-*}-01"
    siguiente="$(date -d "$mes +1 month" +%F)"
    case "$caso" in
        mensual)
            frecuencia=1; opcion='s\n30'
            limite="$(date -d "$hoy +15 days" +%F)"
            primero="$(fecha_clamp "$mes" 30)"
            if [[ "$primero" < "$limite" ]]; then mes="$siguiente"; primero="$(fecha_clamp "$mes" 30)"; fi
            segundo="$(fecha_clamp "$(date -d "$mes +1 month" +%F)" 30)"
            ;;
        quincenal)
            frecuencia=2; opcion='S'
            primero="${siguiente%-01}-15"
            segundo="$(date -d "$siguiente +1 month -1 day" +%F)"
            ;;
        normal)
            frecuencia=1; opcion='n'
            primero="$(fecha_clamp "$siguiente" "${hoy##*-}")"
            ;;
    esac
    out="$TMP/s37-$caso.txt"
    anterior="$(N "SELECT COALESCE(MAX(ID_VENTA),0) FROM VENTAS WHERE ID_CLIENTE=$cli2;")"
    if fiado "$out" "$cli2" '' "$frecuencia" "$opcion"; then
        if [ "$caso" = mensual ]; then
            grep -qF 'Quincenal:' "$out" && fallo 'S39 mensual' 'mostro explicacion quincenal' || ok 'S39 mensual sin explicacion quincenal'
        fi
        if [ "$caso" != normal ]; then
            grep -qF "Primera cuota: $primero" "$out" && ok "S37 $caso muestra primera cuota" || fallo "S37 $caso" "no mostro primera cuota $primero"
        else
            grep -qF 'Primera cuota:' "$out" && fallo "S37 normal" "mostro primera cuota elegida" || ok "S37 normal sin aviso de opcion"
        fi
        if [ "$caso" = quincenal ]; then
            grep -qF 'Pagara los 15 y fin de mes desde el mes siguiente.' "$out" && ok 'S37 aviso quincenal' || fallo 'S37 aviso quincenal' 'no mostro aviso'
            grep -qxF 'Quincenal: se paga el 15 y el ultimo dia de cada mes; por eso no se elige el dia de pago.' "$out" && ok 'S39 calendario quincenal' || fallo 'S39 quincenal' 'no explico calendario'
            grep -qxF 'Como pidio elegir el dia, empieza el 15 del mes siguiente.' "$out" && ok 'S39 opcion quincenal' || fallo 'S39 quincenal' 'no explico inicio'
            grep -qF 'Dia del mes en que paga' "$out" && fallo 'S37 quincenal' 'pidio dia' || ok 'S37 quincenal no pide dia'
        fi
        escribir 's\n'
        esperar "$out" 'La venta queda EN_PROCESO hasta terminar de pagar.' || fallo "S37 $caso" 'no confirmo contrato'
    else
        fallo "S37 $caso" 'no llego a confirmar'
    fi
    escribir '0\n0\n0\n'; cerrar_app
    venta="$(N "SELECT COALESCE(MAX(ID_VENTA),0) FROM VENTAS WHERE ID_CLIENTE=$cli2 AND ID_VENTA > $anterior;")"
    igual "$(N "SELECT C.VENCIMIENTO FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO=C.ID_FINANCIAMIENTO WHERE F.ID_VENTA=$venta AND C.NUMERO=1;")" "$primero" "S37 $caso primer vencimiento guardado"
    if [ "$caso" != normal ]; then
        igual "$(N "SELECT C.VENCIMIENTO FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO=C.ID_FINANCIAMIENTO WHERE F.ID_VENTA=$venta AND C.NUMERO=2;")" "$segundo" "S37 $caso segundo vencimiento guardado"
    fi
done

# S39: sin elegir dia, la primera fecha es el proximo 15 o fin de mes.
N "UPDATE FINANCIAMIENTOS SET ESTADO='LIQUIDADO' WHERE ID_CLIENTE=$cli2 AND ESTADO='ACTIVO';" >/dev/null
hoy="$(N 'SELECT CURDATE();')"
mes="${hoy%-*}-01"
if (( 10#${hoy##*-} < 15 )); then
    primero="${mes%-01}-15"
else
    primero="$(date -d "$mes +1 month -1 day" +%F)"
    if [ "$primero" = "$hoy" ]; then
        primero="$(date -d "$mes +1 month" +%Y-%m)-15"
    fi
fi
out="$TMP/s39-quincenal-sin-opcion.txt"
ven0="$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE=$cli2;")"
stock0="$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$prod;")"
if fiado "$out" "$cli2" '' 2 n; then
    grep -qxF 'Quincenal: se paga el 15 y el ultimo dia de cada mes; por eso no se elige el dia de pago.' "$out" && ok 'S39 calendario sin opcion' || fallo 'S39 sin opcion' 'no explico calendario'
    grep -qxF 'La primera cuota es la proxima de esas fechas despues de hoy.' "$out" && ok 'S39 inicio sin opcion' || fallo 'S39 sin opcion' 'no explico inicio'
    grep -qxF "Primera cuota: $primero" "$out" && ok 'S39 primera cuota sin opcion' || fallo 'S39 sin opcion' "no mostro primera cuota $primero"
    escribir 'n\n'
    esperar "$out" 'Venta fiada cancelada: no se registro nada.' || fallo 'S39 sin opcion' 'no informo cancelacion'
else
    fallo 'S39 sin opcion' 'no llego a confirmar'
fi
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE=$cli2;")" "$ven0" 'S39 cancelar no crea venta'
igual "$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$prod;")" "$stock0" 'S39 cancelar no cambia stock'

echo
if [ "$fail" -eq 0 ]; then
    echo "Resultado: todo OK"
    exit 0
fi
echo "Resultado: hubo fallos (salidas en $TMP mientras corre)"
exit 1
