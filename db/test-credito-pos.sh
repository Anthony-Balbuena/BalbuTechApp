#!/usr/bin/env bash
# Test de la venta fiada desde la caja (16/12/2026, credito C3-B).
#
# Maneja la app real por un FIFO, igual que db/test-cierre-atomico.sh.
# Cubre (odd credito-cuotas, S2, S10, S11, S14.5, S19):
#   1. Venta fiada completa: cotizar -> cliente, carrito, inicial, plazo,
#      frecuencia -> simulacion -> metodo de la inicial -> confirmar. Queda
#      UN contrato ACTIVO con la tasa de la politica general, 6 cuotas que suman el
#      capital y el interes amortizado, la inicial cobrada, el stock
#      descontado una vez y la venta EN_PROCESO fuera de la lista de
#      pendientes.
#   2. Fallo dentro del cierre (criterio 5): con la app esperando
#      "Confirmar la venta fiada?" se cambia la antiguedad laboral del
#      cliente fixture desde otra conexion; el alta la rechaza y NO queda nada: ni venta, ni
#      lineas, ni pago, ni contrato, y el stock vuelve solo.
#
# Uso:
#   Con BALBU_PASS y DB_ADMIN_PASSWORD en el entorno y un respaldo previo:
#   PERMITIR_BALBU_TECH=1 bash db/test-credito-pos.sh
# ESCRIBE y COMMITEA: las ventas fixture y sus referencias pueden quedar.
# La rutina del selector se restaura al salir, incluso tras una interrupcion.
set -u
export BALBU_ALLOW_DEV_LOGIN=1

APP="${APP:-./output/app}"
LIMITE="${LIMITE:-60}"
DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH}"
if [[ "$DB_NAME" != BALBU_TECH || "${PERMITIR_BALBU_TECH:-}" != 1 ]]; then
    echo 'NO correr: solo BALBU_TECH con PERMITIR_BALBU_TECH=1.' >&2
    exit 2
fi
# Al iniciar, la app cancela borradores vacios vencidos y el login elimina
# sesiones expiradas de todos los usuarios: es mantenimiento normal aceptado.
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
# database.cpp usa DB_USER/DB_PASSWORD (no DB_ADMIN_*): exportar el acceso
# administrativo de la base descartable para que la app pueda iniciar.
export DB_USER DB_PASSWORD
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS para la cuenta fixture}"
export BALBU_PASS

cd "$(dirname "$0")/.." || exit 1
if [ ! -x "$APP" ]; then
    echo "FALTA el binario $APP: corre 'bash build.sh' primero." >&2
    exit 1
fi
APP_ABS="$(pwd)/${APP#./}"

M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@" 2>&1; }
N() { M -N -B -e "$1"; }

. db/lib-sesion-prueba.sh || exit 1
sesion_prueba_db() { M -N -B "$@"; }

SELECTOR_PROMO_DROPPED=0
restaurar_selector_promo() {
    local existe
    existe=$(N "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA=DATABASE() AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME='45_SP_LISTAR_PROMOS_VENTA_PRODUCTO';") || {
        echo 'FALLO: no se pudo comprobar el selector de promociones' >&2; return 1;
    }
    if [ "$existe" = 0 ]; then
        # La migracion ya contiene SP_EXIGIR_PERMISO('GESTIONAR_VENTAS').
        SELECTOR_PROMO_DROPPED=1
        M < db/migraciones/2027-01-10-promos-venta-carrito.sql >/dev/null || {
            echo 'FALLO: no se pudo recrear el selector de promociones' >&2; return 1;
        }
    elif [ "$existe" != 1 ]; then
        echo 'FALLO: resultado invalido al comprobar el selector de promociones' >&2; return 1
    fi
    if [ "$SELECTOR_PROMO_DROPPED" = 1 ]; then
        M < db/migraciones/2027-01-10-promos-venta-carrito-grants.sql >/dev/null || {
            echo 'FALLO: no se pudieron restaurar los grants del selector' >&2; return 1;
        }
    fi
    existe=$(N "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA=DATABASE() AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME='45_SP_LISTAR_PROMOS_VENTA_PRODUCTO';") || {
        echo 'FALLO: no se pudo verificar el selector de promociones' >&2; return 1;
    }
    [ "$existe" = 1 ] || { echo 'FALLO: falta el selector de promociones tras restaurarlo' >&2; return 1; }
    SELECTOR_PROMO_DROPPED=0
}

SELECTOR_FIADO_DROPPED=0
restaurar_selector_fiado() {
    local existe cuerpo
    existe=$(N "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA=DATABASE() AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME='45_SP_LISTAR_PROMOS_FIADO_PRODUCTO';") || {
        echo 'FALLO: no se pudo comprobar el selector de promociones fiadas' >&2; return 1;
    }
    if [ "$existe" = 0 ]; then
        SELECTOR_FIADO_DROPPED=1
        # Extraer solo este CREATE, no ejecutar las demas rutinas de la migracion.
        cuerpo=$(awk '
            /^CREATE PROCEDURE 45_SP_LISTAR_PROMOS_FIADO_PRODUCTO\(/ { n++; dentro=1; print "DELIMITER //" }
            dentro { print }
            dentro && /^END \/\/$/ { dentro=0; terminado++; print "DELIMITER ;" }
            END { if (n != 1 || terminado != 1 || dentro) exit 1 }
        ' db/migraciones/2027-01-11-promos-venta-fiado.sql) || {
            echo 'FALLO: no se pudo extraer el selector de promociones fiadas' >&2; return 1;
        }
        M <<< "$cuerpo" >/dev/null || {
            echo 'FALLO: no se pudo recrear el selector de promociones fiadas' >&2; return 1;
        }
    elif [ "$existe" != 1 ]; then
        echo 'FALLO: resultado invalido al comprobar el selector de promociones fiadas' >&2; return 1
    fi
    if [ "$SELECTOR_FIADO_DROPPED" = 1 ]; then
        M < db/migraciones/2027-01-11-promos-venta-fiado-grants.sql >/dev/null || {
            echo 'FALLO: no se pudieron restaurar los grants del selector fiado' >&2; return 1;
        }
    fi
    existe=$(N "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA=DATABASE() AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME='45_SP_LISTAR_PROMOS_FIADO_PRODUCTO';") || {
        echo 'FALLO: no se pudo verificar el selector de promociones fiadas' >&2; return 1;
    }
    [ "$existe" = 1 ] || { echo 'FALLO: falta el selector de promociones fiadas tras restaurarlo' >&2; return 1; }
    SELECTOR_FIADO_DROPPED=0
}

# Los IDs se asignan inmediatamente al crear cada fila; cero no identifica fixtures.
cli1=0 cli2=0 cli_promo=0 cli_solo_credito=0 promo=0 cashpromo=0 tasa=0 promo_fiado=0 tasa_fiado=0 promo_solo_credito=0 tasa_solo_credito=0
limpiar_db() {
    # Cada sentencia apunta a una sola fila, para que una FK no frene las otras.
    M >/dev/null <<SQL
DELIMITER //
BEGIN NOT ATOMIC
DECLARE CONTINUE HANDLER FOR 1451 SET @fk_retenida=1;
DELETE FROM TASAS_CREDITO WHERE ID_TASA=$tasa;
DELETE FROM TASAS_CREDITO WHERE ID_TASA=$tasa_fiado;
DELETE FROM TASAS_CREDITO WHERE ID_TASA=$tasa_solo_credito;
DELETE FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION=$promo_solo_credito;
DELETE FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION=$promo_fiado;
DELETE FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION=$promo;
DELETE FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION=$cashpromo;
DELETE FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE=$cli1;
DELETE FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE=$cli2;
DELETE FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE=$cli_promo;
DELETE FROM PERFIL_CREDITO_CLIENTE WHERE ID_CLIENTE=$cli_solo_credito;
END //
DELIMITER ;
SQL
}
TMP="$(mktemp -d "${TMPDIR:-/tmp}/credito-pos.XXXXXX")"
. db/lib-turno-prueba.sh
limpiar() {
    local rc=$?
    trap - EXIT
    trap '' INT TERM
    restaurar_selector_promo || rc=1
    restaurar_selector_fiado || rc=1
    limpiar_db || { echo 'FALLO: limpieza de fixtures' >&2; rc=1; }
    local turno_error
    if ! turno_error=$(turno_prueba_limpiar 2>&1); then
        if [[ $turno_error == *'ERROR 1451 '* && ${TURNO_PRUEBA_ID:-} =~ ^[1-9][0-9]*$ && ${SESION_PRUEBA_ID_EMPLEADO:-} =~ ^[1-9][0-9]*$ ]]; then
            # El pago conserva el turno; cerrarlo mediante la rutina normal.
            N "CALL SP_CERRAR_TURNO($TURNO_PRUEBA_ID, 0, $SESION_PRUEBA_ID_EMPLEADO);" >/dev/null || { echo 'FALLO: cierre del turno fixture' >&2; rc=1; }
        else
            echo "FALLO: limpieza del turno: $turno_error" >&2
            rc=1
        fi
    fi
    sesion_prueba_poscred_borrar || { echo 'FALLO: no se pudo borrar la cuenta fixture' >&2; rc=1; }
    # Las salidas guardadas tampoco conservan la clave de la cuenta fixture.
    local f
    for f in "$TMP"/*.txt; do
        [[ -f $f ]] || continue
        python3 -c 'import os, sys; p = sys.argv[1]; d = open(p, "rb").read(); open(p, "wb").write(d.replace(os.environ["BALBU_PASS"].encode(), b"[REDACTADO]"))' "$f" || { echo "FALLO: no se pudo redactar $f" >&2; rm -f "$f"; rc=1; }
        chmod 600 "$f"
    done
    echo "Salidas de la app conservadas en: $TMP" >&2
    exit "$rc"
}
trap limpiar EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sesion_prueba_poscred_crear "POSCRED-${$}-${RANDOM}" || { echo 'FALLO: no se pudo crear la cuenta fixture' >&2; exit 1; }
BALBU_USER=$SESION_PRUEBA_USUARIO
export BALBU_USER

fail=0
ok()    { echo "OK    $1"; }
fallo() {
    echo "FALLO $1: $2"; fail=1
    if [[ -n ${APP_OUT:-} && -f $APP_OUT ]]; then
        echo "Ultimas 40 lineas de $APP_OUT:" >&2
        # Nunca enviar la clave al log de la prueba, aun si la app la mostrara.
        tail -n 40 "$APP_OUT" | python3 -c 'import os, sys; sys.stdout.buffer.write(sys.stdin.buffer.read().replace(os.environ["BALBU_PASS"].encode(), b"[REDACTADO]"))' >&2
    fi
}
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3" "obtenido '$1', esperado '$2'"; fi; }
# La factura imprime nombres truncados a 25 columnas; exigir una sola
# fila del producto dentro de la factura y devolver exclusivamente DESC.
descuento_factura() {
    sed 's/\x1b\[[0-9;]*m//g' "$1" | awk -F '|' -v nombre="$2" '
        /--- FACTURA #/ { factura=1; next }
        factura && NF == 7 {
            producto=$1; gsub(/^[[:space:]]+|[[:space:]]+$/, "", producto)
            if (producto == substr(nombre, 1, 25)) {
                desc=$4; gsub(/^[[:space:]]+|[[:space:]]+$/, "", desc); n++
            }
        }
        END { if (n == 1) print desc }
    '
}

# ---------------------------------------------------------------------------
# Escenario: dos clientes con cedula, un celular de 30,000 (exento, para que
# los montos sean exactos) en una categoria con promocion propia: inicial 10 %
# y matriz [1,13) meses x [0 %, sin tope) al 12 %.
# ---------------------------------------------------------------------------
echo "--- 0. escenario ---"
# S42: vender exige un turno abierto; si no hay ninguno se abre uno de prueba.
turno_prueba_asegurar || { echo "FALLO: no se pudo asegurar un turno de caja de prueba." >&2; exit 1; }
sufijo=$(python3 -c 'import secrets; print(f"{secrets.randbelow(100000000):08d}")') || exit 1
[[ $sufijo =~ ^[0-9]{8}$ ]] || exit 1
crear_id() {
    local id
    id=$(N "$1; SELECT LAST_INSERT_ID();") || return 1
    [[ $id =~ ^[1-9][0-9]*$ ]] || return 1
    printf '%s' "$id"
}
cat=$(crear_id "INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZ POSCRED CAT $sufijo')") || exit 1
prod=$(crear_id "INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR, EXENTO_ITBIS) VALUES ('ZZ POSCRED CELULAR $sufijo', 'marcador credito pos', 30000, 'ZP$sufijo', (SELECT MIN(ID_MARCA) FROM MARCAS), $cat, (SELECT MIN(ID_PROVEEDOR) FROM PROVEEDORES), 1)") || exit 1
cashprod=$(crear_id "INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR, EXENTO_ITBIS) VALUES ('ZZ POSCRED CONTADO $sufijo', 'fixture venta promo contado', 1000, 'ZC$sufijo', (SELECT MIN(ID_MARCA) FROM MARCAS), $cat, (SELECT MIN(ID_PROVEEDOR) FROM PROVEEDORES), 1)") || exit 1
N "INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES ($prod,10,1,'ZZ'),($cashprod,10,1,'ZZ');" >/dev/null || exit 1
cli1=$(crear_id "INSERT INTO CLIENTES (NOMBRE,CEDULA,TELEFONO,EMAIL) VALUES ('ZZ POSCRED UNO','9${sufijo}01','8${sufijo}1','zz.poscred1.${sufijo}@correo.test')") || { cli1=0; exit 1; }
cli2=$(crear_id "INSERT INTO CLIENTES (NOMBRE,CEDULA,TELEFONO,EMAIL) VALUES ('ZZ POSCRED DOS','9${sufijo}02','8${sufijo}2','zz.poscred2.${sufijo}@correo.test')") || { cli2=0; exit 1; }
N "INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA) VALUES ($cli1,100000,CURDATE()-INTERVAL 24 MONTH,$SESION_PRUEBA_ID_EMPLEADO),($cli2,100000,CURDATE()-INTERVAL 24 MONTH,$SESION_PRUEBA_ID_EMPLEADO);" >/dev/null || exit 1
met=$(crear_id "INSERT INTO METODOS_PAGO (NOMBRE) VALUES ('ZZ POSCRED EFECTIVO $sufijo')") || exit 1
promo=$(crear_id "INSERT INTO PROMOCIONES_CREDITO (NOMBRE,FECHA_INICIO,FECHA_FIN,INICIAL_MINIMA_PCT,ID_CATEGORIA) VALUES ('ZZ POSCRED PROMO',CURDATE()-INTERVAL 1 DAY,CURDATE()+INTERVAL 30 DAY,10,$cat)") || { promo=0; exit 1; }
tasa=$(crear_id "INSERT INTO TASAS_CREDITO (ID_PROMOCION,PLAZO_MIN_MESES,PLAZO_MAX_MESES,INICIAL_MIN_PCT,INICIAL_MAX_PCT,TASA_ANUAL) VALUES ($promo,1,13,0,NULL,12)") || { tasa=0; exit 1; }
cashpromo=$(crear_id "INSERT INTO PROMOCIONES_CREDITO (NOMBRE,FECHA_INICIO,FECHA_FIN,ESTADO,ID_PRODUCTO,TIPO_DESCUENTO,VALOR_DESCUENTO) VALUES ('ZZ POSCRED CONTADO PROMO',CURDATE()-INTERVAL 1 DAY,CURDATE()+INTERVAL 30 DAY,'ACTIVA',$cashprod,'MONTO',500)") || { cashpromo=0; exit 1; }
ok "escenario armado (producto #$prod, clientes #$cli1 y #$cli2)"

# Politica sin promo: modulos/45-CREDITO.sql:1002-1009,1097-1112,1135-1140.
politica=$(N "SELECT CONCAT_WS('|', ID_POLITICA, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, INCREMENTO_TASA_PUNTOS, INCREMENTO_TASA_MESES, CAPACIDAD_PCT, LIMITE_CLIENTE, TOPE_ESTANDAR) FROM POLITICAS_CREDITO WHERE VIGENTE=1;") || { echo 'FALLO: no se pudo leer la politica vigente' >&2; exit 1; }
[[ -n $politica ]] || { echo 'SKIP: falta politica de credito vigente'; exit 3; }
IFS='|' read -r politica_id politica_inicial politica_plazo incremento_puntos incremento_meses capacidad_pct limite_general tope_estandar <<< "$politica"
matriz=$(N "SELECT CONCAT_WS('|', ID_TASA, PLAZO_MIN_MESES, COALESCE(PLAZO_MAX_MESES,0), INICIAL_MIN_PCT, COALESCE(INICIAL_MAX_PCT,100), TASA_ANUAL) FROM TASAS_CREDITO WHERE ID_POLITICA=$politica_id AND ID_PROMOCION IS NULL ORDER BY ID_TASA;") || { echo 'FALLO: no se pudo leer la matriz de tasas' >&2; exit 1; }
[[ -n $matriz ]] || { echo 'SKIP: falta matriz de tasas de la politica vigente'; exit 3; }
# Entre las bandas validas, preferir 6 meses o el menor plazo >= 2.
elegida=$(printf '%s\n' "$matriz" | awk -F'|' -v minimo="$politica_inicial" -v maximo="$politica_plazo" '
{ plazo=($2<=6 && ($3==0 || 6<$3) && maximo>=6) ? 6 : ($2<2 ? 2 : $2);
  pct=($4>minimo ? $4 : minimo); inicial=int(30000*pct+0.999999)/100;
  if (inicial<0.01) inicial=0.01;
  if (plazo<=maximo && ($3==0 || plazo<$3) && inicial<30000 && inicial*100<30000*$5 && (!best || plazo==6 || (best!=6 && plazo<best))) {
    best=plazo; resultado=sprintf("%.2f|%d|%s", inicial, plazo, $6)
  }
}
END { if (best) print resultado }
')
[[ -n $elegida ]] || { echo 'SKIP: falta una banda de tasa con plazo e inicial validos'; exit 3; }
IFS='|' read -r inicial plazo tasa_base <<< "$elegida"
# calculadora_credito.cpp:20-23,31-37,192-212: mensual, 12 periodos/ano;
# cuota fija half-up y ultima cuota por saldo, con interes half-up por periodo.
calculado=$(python3 - "$inicial" "$plazo" "$tasa_base" "$incremento_puntos" "$incremento_meses" <<'PY'
from decimal import Decimal, ROUND_HALF_UP, getcontext
import sys
getcontext().prec = 50
D = Decimal
inicial, n, base, puntos, meses = D(sys.argv[1]), int(sys.argv[2]), D(sys.argv[3]), D(sys.argv[4]), int(sys.argv[5])
tasa = min(base + ((n-1)//meses)*puntos, D('999.999999'))
capital = D('30000') - inicial
r = tasa / D(1200)
cent = D('.01')
redondear = lambda v: v.quantize(cent, rounding=ROUND_HALF_UP)
cuota = redondear(capital / n if not r else capital*r/(1-(1+r)**(-n)))
saldo, interes_total = capital, D(0)
for k in range(1, n+1):
    interes = redondear(saldo*r)
    amortizacion = saldo if k == n else cuota-interes
    if amortizacion <= 0 or amortizacion > saldo:
        sys.exit(3)
    saldo -= amortizacion
    interes_total += interes
ultima = amortizacion + interes
# ESTANDAR sin historial: modulos/45-CREDITO.sql:1127-1140.
incremento = ((n-1)//meses)*puntos
minima = min(max(base-D(3), D(0)) + incremento, D('999.999999'))
maxima = min(base+D(5) + incremento, D('999.999999'))
rechazada = str(maxima+D('.000001')) if maxima < D('999.999999') else ('0' if minima > 0 else '')
print(f'{capital:.2f}|{tasa:.6f}|{cuota:.2f}|{ultima:.2f}|{interes_total:.2f}|{inicial+D(300):.2f}|{max(inicial-D(".01"),D(0)):.2f}|{rechazada}')
PY
) || { echo 'SKIP: plazo y tasa no permiten amortizar el capital fixture'; exit 3; }
IFS='|' read -r capital tasa_esperada cuota ultima_cuota interes_total recibido recibido_menor tasa_rechazada <<< "$calculado"

APP_PID=""
abrir_app() {
    local fifo="$TMP/in"
    APP_OUT=$1
    echo "Salida de la app: $APP_OUT"
    rm -f "$fifo"; mkfifo "$fifo"
    ( timeout "$LIMITE" "$APP_ABS" <"$fifo" >"$1" 2>&1 ) &
    APP_PID=$!
    exec 3>"$fifo"
}
escribir() {
    local rc=0
    trap '' PIPE
    printf '%b' "$1" >&3 || rc=$?
    trap - PIPE
    if (( rc != 0 )); then
        fallo 'FIFO' 'la app cerro la entrada antes de recibir los datos'
        return "$rc"
    fi
}
esperar() {
    for _ in $(seq 1 150); do
        grep -qF -- "$2" "$1" 2>/dev/null && return 0
        sleep 0.2
    done
    return 1
}
cerrar_app() { exec 3>&- 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; }
continuar_sin_promo() {
    local out="$1" veces="${2:-1}" prompt='Promo: numero de linea (Enter = continuar): '
    for _ in $(seq 1 150); do
        if [ "$(grep -oF "$prompt" "$out" | wc -l)" -ge "$veces" ]; then
            escribir '\n'
            return $?
        fi
        sleep 0.2
    done
    fallo 'carrito fiado' 'no mostro el prompt de Promo'
    return 1
}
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
        esperar "$out" "Se aplica la tasa recomendada: $tasa_esperada %" || { fallo "S30 tasa recomendada" "no aviso que usa la recomendada"; return 1; }
    fi
    esperar "$out" "Tasa seleccionada: $tasa_esperada %" || { fallo "tasa seleccionada" "no uso recomendada"; return 1; }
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
    continuar_sin_promo "$out" || return 1
    esperar "$out" "Inicial (RD\$): " || return 1
    if grep -qF 'Descuento % (Enter = 0): ' "$out"; then
        fallo "carrito fiado" "todavia ofrece descuento manual"
        return 1
    fi
    escribir "$inicial\n$plazo\n$frecuencia\n$opcion\n"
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
if fiado "$out1" "$cli1" "" 1 "" "$recibido_menor\n$recibido"; then
    escribir 's\n'
    esperar "$out1" "La venta queda EN_PROCESO hasta terminar de pagar." \
        && ok "la caja confirmo el contrato" || fallo "confirmacion" "no informo el contrato"
fi
escribir '0\n0\n0\n'
cerrar_app
sed 's/\x1b\[[0-9;]*m//g' "$out1" > "$TMP/caso1.limpio"
igual "$(descuento_factura "$out1" "ZZ POSCRED CELULAR $sufijo")" '-' 'S13 factura sin descuento muestra guion'

venta1="$(N "SELECT MAX(ID_VENTA) FROM VENTAS WHERE ID_CLIENTE = $cli1;")"
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE = $cli1;")" "1" "S10 una sola venta (la fiada no crea ventas extra)"
igual "$(N "SELECT ESTADO FROM VENTAS WHERE ID_VENTA = ${venta1:-0};")" "EN_PROCESO" "S10 la venta fiada queda EN_PROCESO"
igual "$(N "SELECT CONCAT_WS('|', ESTADO, PRECIO_TOTAL, INICIAL, CAPITAL, TASA_ANUAL, FRECUENCIA, PLAZO_MESES) FROM FINANCIAMIENTOS WHERE ID_VENTA = ${venta1:-0};")" \
      "ACTIVO|30000.00|$inicial|$capital|$tasa_esperada|MENSUAL|$plazo" "S2/S19 contrato con tasa de politica general"
igual "$(N "SELECT CONCAT(COUNT(*), '|', SUM(C.CAPITAL), '|', SUM(C.INTERES)) FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = C.ID_FINANCIAMIENTO WHERE F.ID_VENTA = ${venta1:-0};")" \
      "$plazo|$capital|$interes_total" "S4/S11 cuotas amortizadas suman capital e interes"
igual "$(N "SELECT CONCAT(C.CAPITAL+C.INTERES) FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO=C.ID_FINANCIAMIENTO WHERE F.ID_VENTA=${venta1:-0} AND C.NUMERO=1;")" "$([ "$plazo" = 1 ] && printf '%s' "$ultima_cuota" || printf '%s' "$cuota")" "S4 primera cuota"
igual "$(N "SELECT CONCAT(C.CAPITAL+C.INTERES) FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO=C.ID_FINANCIAMIENTO WHERE F.ID_VENTA=${venta1:-0} AND C.NUMERO=$plazo;")" "$ultima_cuota" "S4 ultima cuota ajustada"
igual "$(N "SELECT CONCAT(COUNT(*), '|', IFNULL(SUM(MONTO), 0), '|', IFNULL(SUM(MONTO_RECIBIDO), 0)) FROM PAGOS WHERE ID_VENTA = ${venta1:-0};")" "1|$inicial|$recibido" "S11 se cobra solo la inicial y se registra lo recibido"
grep -qF "El monto recibido no puede ser menor que la inicial" "$TMP/caso1.limpio" && ok "no acepta efectivo menor que la inicial" || fallo "monto recibido" "acepto menos que la inicial"
grep -qF "Entregado: RD\$$recibido" "$TMP/caso1.limpio" && ok "muestra el efectivo entregado" || fallo "monto recibido" "no mostro el monto recibido"
grep -qE 'Devuelto: RD\$300\.00' "$TMP/caso1.limpio" && ok "muestra el vuelto" || fallo "cambio" "no mostro RD\$300.00"
igual "$(N "SELECT COALESCE(CAST(ID_PROMOCION AS CHAR),'SIN_PROMO') FROM FINANCIAMIENTO_LINEAS L JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO = L.ID_FINANCIAMIENTO WHERE F.ID_VENTA = ${venta1:-0};")" "SIN_PROMO" "S19 la linea usa la politica general sin promocion"
igual "$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = $prod;")" "9" "S10 el stock baja una sola vez"
igual "$(N "SELECT COUNT(*) FROM VISTA_VENTAS_PENDIENTES_PAGO WHERE ID_VENTA = ${venta1:-0};")" "0" "S10 la venta fiada no aparece en pendientes de 48 h"

# S3/S4/S7: cliente y producto independientes preservan los otros casos.
echo "--- 1b. venta fiada con promocion elegida ---"
prod_promo=$(crear_id "INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR, EXENTO_ITBIS) VALUES ('ZZ POSCRED FIADO $sufijo', 'fixture promo fiada', 30000, 'ZF$sufijo', (SELECT MIN(ID_MARCA) FROM MARCAS), $cat, (SELECT MIN(ID_PROVEEDOR) FROM PROVEEDORES), 1)") || exit 1
N "INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION) VALUES ($prod_promo,10,1,'ZZ');" >/dev/null || exit 1
cli_promo=$(crear_id "INSERT INTO CLIENTES (NOMBRE,CEDULA,TELEFONO,EMAIL) VALUES ('ZZ POSCRED PROMO','9${sufijo}03','8${sufijo}3','zz.poscredp.${sufijo}@correo.test')") || { cli_promo=0; exit 1; }
N "INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA) VALUES ($cli_promo,100000,CURDATE()-INTERVAL 24 MONTH,$SESION_PRUEBA_ID_EMPLEADO);" >/dev/null || exit 1
promo_fiado=$(crear_id "INSERT INTO PROMOCIONES_CREDITO (NOMBRE,FECHA_INICIO,FECHA_FIN,ESTADO,ID_PRODUCTO,TIPO_DESCUENTO,VALOR_DESCUENTO,INICIAL_MINIMA_PCT,PLAZO_MAXIMO_MESES) VALUES ('ZZ POSCRED FIADO PROMO',CURDATE()-INTERVAL 1 DAY,CURDATE()+INTERVAL 30 DAY,'ACTIVA',$prod_promo,'MONTO',3000,10,6)") || { promo_fiado=0; exit 1; }
tasa_fiado=$(crear_id "INSERT INTO TASAS_CREDITO (ID_PROMOCION,PLAZO_MIN_MESES,PLAZO_MAX_MESES,INICIAL_MIN_PCT,INICIAL_MAX_PCT,TASA_ANUAL) VALUES ($promo_fiado,1,7,0,NULL,12)") || { tasa_fiado=0; exit 1; }
# Como en L50, el incremento por plazo procede de la politica general.
read -r precio_promo inicial_promo tasa_promo < <(python3 - "$incremento_puntos" "$incremento_meses" <<'PY'
from decimal import Decimal, ROUND_HALF_UP
import sys
D = Decimal
precio = D('30000') - D('3000')
inicial = (precio * D('10') / 100).quantize(D('.01'), rounding=ROUND_HALF_UP)
tasa = min(D('12') + (5 // int(sys.argv[2])) * D(sys.argv[1]), D('999.999999'))
print(f'{precio:.2f} {inicial:.2f} {tasa:.6f}')
PY
)
out_promo="$TMP/fiado-promo.txt"
abrir_app "$out_promo"
escribir '\n13\n20\n'
if esperar "$out_promo" 'ID cliente: '; then
    escribir "$cli_promo\n"
    esperar "$out_promo" 'Actualizar perfil' && escribir 'n\n'
    esperar "$out_promo" 'Producto: ' && escribir "$prod_promo\n1\n\n\n"
    if esperar "$out_promo" 'Promo: numero de linea (Enter = continuar): '; then
        escribir '1\n'
        if esperar "$out_promo" 'Numero de promo (Enter = conservar actual): '; then
            # La lista puede incluir promociones ajenas: elegir por ID de esta corrida.
            opcion_promo=$(awk -v id="#$promo_fiado" '$2 == id { sub(/\./,"",$1); print $1; exit }' "$out_promo")
            if [[ $opcion_promo =~ ^[1-9][0-9]*$ ]]; then
                escribir "$opcion_promo\n"
                continuar_sin_promo "$out_promo" 2 || fallo 'S4 promo' 'no volvio al prompt de Promo'
                if esperar "$out_promo" 'Inicial (RD$): '; then
                    escribir "$inicial_promo\n6\n1\n\n"
                    if esperar "$out_promo" 'Tasa candidata'; then
                        grep -qF "Precio total:   RD\$$precio_promo" "$out_promo" && ok 'S3/S4 cotizacion usa precio descontado' || fallo 'S3/S4 cotizacion' 'no mostro el precio descontado'
                        grep -qF "Inicial minima: RD\$$inicial_promo" "$out_promo" && ok 'S3 inicial minima promocional' || fallo 'S3 inicial minima' 'no mostro la inicial promocional'
                        grep -qF 'Plazo maximo:   6 meses' "$out_promo" && ok 'S3 plazo maximo promocional' || fallo 'S3 plazo maximo' 'no mostro el plazo promocional'
                        escribir 'c\n'
                        esperar "$out_promo" "Tasa seleccionada: $tasa_promo %" || fallo 'S3 tasa promocional' 'no selecciono la tasa promocional'
                        esperar "$out_promo" 'ID metodo para la inicial: ' && escribir "$met\n"
                        if recibir_inicial "$out_promo" && esperar "$out_promo" 'Confirmar la venta fiada? (s/n): '; then
                            escribir 's\n'
                            esperar "$out_promo" 'La venta queda EN_PROCESO hasta terminar de pagar.' || fallo 'S3/S4 cierre promo' 'no confirmo el contrato'
                        else
                            fallo 'S3/S4 cierre promo' 'no llego a la confirmacion'
                        fi
                    else
                        fallo 'S3/S4 cotizacion promo' 'no llego a tasa candidata'
                    fi
                else
                    fallo 'S3/S4 promo' 'no llego a la inicial'
                fi
            else
                fallo 'S4 promo' 'no encontro la promocion fixture en la lista'
            fi
        else
            fallo 'S4 promo' 'no mostro la lista de promociones'
        fi
    else
        fallo 'S4 promo' 'no ofrecio Promo en el carrito fiado'
    fi
else
    fallo 'S4 promo' 'no llego al cliente'
fi
escribir '0\n0\n0\n'; cerrar_app
igual "$(descuento_factura "$out_promo" "ZZ POSCRED FIADO $sufijo")" '3000.00' 'S13 factura muestra descuento fijo en DESC'
igual "$(N "SELECT CONCAT_WS('|', F.PRECIO_TOTAL,F.INICIAL,F.PLAZO_MESES,F.TASA_ANUAL) FROM FINANCIAMIENTOS F WHERE F.ID_CLIENTE=$cli_promo;")" "$precio_promo|$inicial_promo|6|$tasa_promo" 'S3/S7 contrato usa condiciones de la promo'
igual "$(N "SELECT CONCAT_WS('|',D.ID_PROMOCION,D.DESCUENTO_UNITARIO) FROM DETALLES_VENTA D JOIN VENTAS V ON V.ID_VENTA=D.ID_VENTA WHERE V.ID_CLIENTE=$cli_promo AND D.ID_PRODUCTO=$prod_promo;")" "$promo_fiado|3000.00" 'S4 detalle guarda promo y descuento unitario'

# S3/S5: ambas promociones aplican al mismo producto; se elige la que solo
# tiene credito. Otro cliente evita interferir con el contrato anterior.
echo '--- 1c. promo solo credito y varias promos aplicables ---'
cli_solo_credito=$(crear_id "INSERT INTO CLIENTES (NOMBRE,CEDULA,TELEFONO,EMAIL) VALUES ('ZZ POSCRED SOLO CREDITO','9${sufijo}04','8${sufijo}4','zz.poscredsc.${sufijo}@correo.test')") || { cli_solo_credito=0; exit 1; }
N "INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE, INGRESO_NETO_MENSUAL, FECHA_INICIO_EMPLEO, ID_EMPLEADO_ACTUALIZA) VALUES ($cli_solo_credito,100000,CURDATE()-INTERVAL 24 MONTH,$SESION_PRUEBA_ID_EMPLEADO);" >/dev/null || exit 1
promo_solo_credito=$(crear_id "INSERT INTO PROMOCIONES_CREDITO (NOMBRE,FECHA_INICIO,FECHA_FIN,ESTADO,ID_PRODUCTO,TIPO_DESCUENTO,VALOR_DESCUENTO,INICIAL_MINIMA_PCT,PLAZO_MAXIMO_MESES) VALUES ('ZZ POSCRED SOLO CREDITO',CURDATE()-INTERVAL 1 DAY,CURDATE()+INTERVAL 30 DAY,'ACTIVA',$prod_promo,'NINGUNO',NULL,20,6)") || { promo_solo_credito=0; exit 1; }
tasa_solo_credito=$(crear_id "INSERT INTO TASAS_CREDITO (ID_PROMOCION,PLAZO_MIN_MESES,PLAZO_MAX_MESES,INICIAL_MIN_PCT,INICIAL_MAX_PCT,TASA_ANUAL) VALUES ($promo_solo_credito,1,7,0,NULL,15)") || { tasa_solo_credito=0; exit 1; }
tasa_solo_esperada=$(python3 - "$incremento_puntos" "$incremento_meses" <<'PY'
from decimal import Decimal
import sys
tasa = min(Decimal('15') + (5 // int(sys.argv[2])) * Decimal(sys.argv[1]), Decimal('999.999999'))
print(f'{tasa:.6f}')
PY
) || exit 1
out_solo_credito="$TMP/fiado-solo-credito.txt"
abrir_app "$out_solo_credito"
escribir '\n13\n20\n'
if esperar "$out_solo_credito" 'ID cliente: '; then
    escribir "$cli_solo_credito\n"
    esperar "$out_solo_credito" 'Actualizar perfil' && escribir 'n\n'
    esperar "$out_solo_credito" 'Producto: ' && escribir "$prod_promo\n1\n\n\n"
    if esperar "$out_solo_credito" 'Promo: numero de linea (Enter = continuar): '; then
        escribir '1\n'
        if esperar "$out_solo_credito" 'Numero de promo (Enter = conservar actual): '; then
            grep -qF "#$promo_fiado ZZ POSCRED FIADO PROMO" "$out_solo_credito" && ok 'S5 lista promo con descuento' || fallo 'S5 lista' 'falta promo con descuento'
            grep -qF "#$promo_solo_credito ZZ POSCRED SOLO CREDITO" "$out_solo_credito" && ok 'S5 lista promo solo credito' || fallo 'S5 lista' 'falta promo solo credito'
            opcion_solo_credito=$(awk -v id="#$promo_solo_credito" '$2 == id { sub(/\./,"",$1); print $1; exit }' "$out_solo_credito")
            if [[ $opcion_solo_credito =~ ^[1-9][0-9]*$ ]]; then
                escribir "$opcion_solo_credito\n"
                continuar_sin_promo "$out_solo_credito" 2 || fallo 'S5 promo' 'no volvio al prompt de Promo'
                if esperar "$out_solo_credito" 'Inicial (RD$): '; then
                    escribir '6000\n6\n1\n\n'
                    if esperar "$out_solo_credito" 'Tasa candidata'; then
                        grep -qF 'Precio total:   RD$30000.00' "$out_solo_credito" && ok 'S3 promo solo credito sin descuento' || fallo 'S3 precio' 'no mostro el precio sin descuento'
                        grep -qF 'Inicial minima: RD$6000.00' "$out_solo_credito" && ok 'S3 inicial solo credito' || fallo 'S3 inicial' 'no mostro la inicial de la promo'
                        grep -qF 'Plazo maximo:   6 meses' "$out_solo_credito" && ok 'S3 plazo solo credito' || fallo 'S3 plazo' 'no mostro el plazo de la promo'
                        escribir 'c\n'
                        esperar "$out_solo_credito" "Tasa seleccionada: $tasa_solo_esperada %" || fallo 'S3 tasa solo credito' 'no selecciono la tasa de la promo'
                        esperar "$out_solo_credito" 'ID metodo para la inicial: ' && escribir "$met\n"
                        if recibir_inicial "$out_solo_credito" && esperar "$out_solo_credito" 'Confirmar la venta fiada? (s/n): '; then
                            escribir 's\n'
                            esperar "$out_solo_credito" 'La venta queda EN_PROCESO hasta terminar de pagar.' || fallo 'S3 cierre solo credito' 'no confirmo el contrato'
                        else
                            fallo 'S3 cierre solo credito' 'no llego a la confirmacion'
                        fi
                    else
                        fallo 'S3 cotizacion solo credito' 'no llego a tasa candidata'
                    fi
                else
                    fallo 'S3 promo solo credito' 'no llego a la inicial'
                fi
            else
                fallo 'S5 promo' 'no encontro la promo solo credito de esta corrida'
            fi
        else
            fallo 'S5 lista' 'no mostro la lista de promociones'
        fi
    else
        fallo 'S5 promo' 'no ofrecio Promo en el carrito fiado'
    fi
else
    fallo 'S3 promo solo credito' 'no llego al cliente'
fi
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT CONCAT_WS('|',F.PRECIO_TOTAL,F.INICIAL,F.PLAZO_MESES,F.TASA_ANUAL) FROM FINANCIAMIENTOS F WHERE F.ID_CLIENTE=$cli_solo_credito;")" "30000.00|6000.00|6|$tasa_solo_esperada" 'S3 contrato usa condiciones solo credito'
igual "$(N "SELECT CONCAT_WS('|',D.ID_PROMOCION,D.DESCUENTO_UNITARIO,D.SUBTOTAL) FROM DETALLES_VENTA D JOIN VENTAS V ON V.ID_VENTA=D.ID_VENTA WHERE V.ID_CLIENTE=$cli_solo_credito AND D.ID_PRODUCTO=$prod_promo;")" "$promo_solo_credito|0.00|30000.00" 'S3 detalle guarda promo sin descuento'

# ===========================================================================
# CASO 2: falla el alta dentro del cierre -> no queda nada (criterio 5)
# ===========================================================================
echo "--- 2. fallo dentro del cierre: todo o nada ---"
out2="$TMP/caso2.txt"
if fiado "$out2" "$cli2"; then
    # El cierre vuelve a validar el perfil dentro de la transaccion de venta.
    # Solo se altera el cliente fixture, nunca la politica general.
    N "UPDATE PERFIL_CREDITO_CLIENTE SET FECHA_INICIO_EMPLEO=CURDATE() WHERE ID_CLIENTE=$cli2;" >/dev/null || exit 1
    escribir 's\n'
    esperar "$out2" "se revirtió completa" \
        && ok "la caja informo que no se registro nada" || fallo "reverso" "no informo el reverso"
    esperar "$out2" "EL CLIENTE TIENE MENOS DE 6 MESES EN SU EMPLEO ACTUAL: NO CALIFICA PARA VENTA FIADA." \
        && ok "la base explico por que (antiguedad laboral)" || fallo "motivo" "no mostro el motivo"
fi
escribir '\nn\n0\n0\n0\n'
cerrar_app
igual "$(N "SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE = $cli2;")" "0" "S14.5 no quedo la venta"
igual "$(N "SELECT COUNT(*) FROM PAGOS P JOIN VENTAS V ON V.ID_VENTA = P.ID_VENTA WHERE V.ID_CLIENTE = $cli2;")" "0" "S14.5 no quedo la inicial"
igual "$(N "SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_CLIENTE = $cli2;")" "0" "S14.5 no quedo contrato"
igual "$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = $prod;")" "9" "S14.5 el stock volvio solo"

# Restaurar el perfil fixture para los casos siguientes.
N "UPDATE PERFIL_CREDITO_CLIENTE SET FECHA_INICIO_EMPLEO=CURDATE() - INTERVAL 24 MONTH WHERE ID_CLIENTE=$cli2;" >/dev/null || exit 1
# Cotizador independiente: conservar simulacion y cancelacion.

out3="$TMP/cotizacion.txt"
stock_antes="$(N "SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO = $prod;")"
if cotizacion "$out3" "$cli2" existente; then
    escribir "$tasa_esperada\n"
    esperar "$out3" "este cliente se le puede aplicar esa tasa" || fallo "tasa aplicable" "no mostro mensaje"
    if [ -n "$tasa_rechazada" ]; then
        escribir "$tasa_rechazada\n"
        esperar "$out3" "Esta tasa no esta dentro del rango del cliente y no se puede aplicar" || fallo "tasa fuera de banda" "no mostro mensaje"
    else
        echo 'SKIP: no existe tasa representable fuera de la banda del cliente'
    fi
    escribir '\n'
    esperar "$out3" "Cotizacion cancelada" || fallo "cancelacion" "no informo cancelacion"
else
    fallo "cotizador" "no llego a tasa candidata"
fi
escribir '0\n0\n0\n'; cerrar_app
for mensaje in 'TABLA DE ALTERNATIVAS' 'Tasa recomendada:' 'Tasa minima:' 'Tasa maxima:'; do
    grep -qF "$mensaje" "$out3" && ok "$mensaje" || fallo "cotizacion" "falta $mensaje"
done
# S26: la tabla incluye el plazo elegido y no incluye plazos mayores;
# plazos menores sin banda financiable se omiten.
tabla3="$(sed 's/\x1b\[[0-9;]*m//g' "$out3" | sed -n '/TABLA DE ALTERNATIVAS/,/Tasa recomendada:/p')"
printf '%s\n' "$tabla3" | grep -qE "^\\* $plazo \\| RD\\$" && ok 'S26 tabla incluye plazo elegido' || fallo 'S26 tabla' 'falta plazo elegido'
igual "$(printf '%s\n' "$tabla3" | awk -v plazo="$plazo" '/^[* ] [0-9]+ \| RD\$/ { sub(/^[* ]+/, ""); if ($1+0 > plazo) n++ } END { print n+0 }')" 0 "S26 tabla sin plazos mayores al elegido"

# S25: si la cotizacion no aplica, vuelve a pedir la inicial de la misma compra.
out9="$TMP/reintento-inicial.txt"
abrir_app "$out9"
escribir '\n13\n20\n'
if esperar "$out9" "ID cliente: "; then
    escribir "$cli2\n"
    esperar "$out9" "Actualizar perfil" && escribir 'n\n'
    esperar "$out9" "Producto: " && escribir "$prod\n1\n\n\n"
    continuar_sin_promo "$out9"
    esperar "$out9" "Inicial (RD\$): " && escribir "30000\n$plazo\n1\n\n"
    esperar "$out9" "No se puede financiar" || fallo "S25 inicial" "no informo el motivo"
    for _ in $(seq 1 50); do [ "$(grep -o 'Inicial (RD\$): ' "$out9" | wc -l)" -ge 2 ] && break; sleep 0.2; done
    igual "$(grep -o 'Inicial (RD\$): ' "$out9" | wc -l)" 2 "S25 vuelve a pedir la inicial"
    escribir "$inicial\n$plazo\n1\n\n"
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
# Sin contratos ni tope manual: capacidad = ingreso * porcentaje; limite =
# min(tope ESTANDAR, techo). modulos/45-CREDITO.sql:671-675,718-729,873-876,898.
read -r capacidad_esperada limite_esperado < <(awk -v pct="$capacidad_pct" -v techo="$limite_general" -v tope="$tope_estandar" 'BEGIN { printf "%.2f %.2f\n", 100000*pct/100, (tope<techo ? tope : techo) }')
printf '%s\n' "$p4" | grep -qxF "Puede pagar por mes hasta: RD\$$capacidad_esperada (30% del ingreso menos lo que ya paga)" && ok "S38 muestra capacidad mensual" || fallo "S38 perfil" "no mostro capacidad mensual"
printf '%s\n' "$p4" | grep -qxF "Limite de credito disponible: RD\$$limite_esperado" && ok "S38 muestra limite disponible (tope de categoria)" || fallo "S38 perfil" "no mostro limite disponible"
printf '%s\n' "$p4" | grep -qE '^(Se le puede fiar en total hasta: RD\$[0-9]+00\.00|No se puede calcular cuanto se le puede fiar en total: .+)$' && ok "S27 muestra el monto a fiar (multiplo de 500) o el motivo" || fallo "S27 perfil" "no mostro el monto a fiar"

# Una candidata rechazada no sustituye la recomendada; si no existe una
# tasa representable fuera de la banda se conserva la venta para otros casos.
[ -n "$tasa_rechazada" ] || echo 'SKIP: no existe tasa representable fuera de la banda para S30'
out5="$TMP/rechazada.txt"
if fiado "$out5" "$cli2" "$tasa_rechazada"; then
    escribir 's\n'
    esperar "$out5" "La venta queda EN_PROCESO hasta terminar de pagar." || fallo "tasa rechazada" "no confirmo"
else
    fallo "tasa rechazada" "no llego a confirmar"
fi
escribir '0\n0\n0\n'; cerrar_app
venta2=$(N "SELECT ID_VENTA FROM FINANCIAMIENTOS WHERE ID_CLIENTE=$cli2;") || exit 1
[[ $venta2 =~ ^[1-9][0-9]*$ ]] || { echo 'FALLO: venta fixture no identificada' >&2; exit 1; }
ventas_liquidar=$venta2
igual "$(N "SELECT TASA_ANUAL FROM FINANCIAMIENTOS WHERE ID_VENTA=$venta2;")" "$tasa_esperada" "candidata rechazada conserva recomendada"

# S24: la capacidad no se salta con gerente; la app muestra el motivo y vuelve a la inicial.
N "UPDATE PERFIL_CREDITO_CLIENTE SET INGRESO_NETO_MENSUAL=1000 WHERE ID_CLIENTE=$cli2;" >/dev/null
out10="$TMP/capacidad.txt"
abrir_app "$out10"
escribir '\n13\n20\n'
if esperar "$out10" "ID cliente: "; then
    escribir "$cli2\n"
    esperar "$out10" "Actualizar perfil" && escribir 'n\n'
    esperar "$out10" "Producto: " && escribir "$prod\n1\n\n\n"
    continuar_sin_promo "$out10"
    esperar "$out10" "Inicial (RD\$): " && escribir "$inicial\n$plazo\n1\n\n"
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
# motivo vacio rechazado y autorizacion del gerente fixture.
N "UPDATE PERFIL_CREDITO_CLIENTE SET INGRESO_NETO_MENSUAL=100000, FECHA_INICIO_EMPLEO=CURDATE() - INTERVAL 24 MONTH WHERE ID_CLIENTE=$cli2;
   UPDATE CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO=C.ID_FINANCIAMIENTO
      SET C.VENCIMIENTO=DATE_SUB(CURDATE(), INTERVAL (F.DIAS_GRACIA + 1) DAY)
    WHERE F.ID_VENTA=$venta2 AND F.ESTADO='ACTIVO' AND C.NUMERO=1;" >/dev/null
igual "$(N "SELECT COUNT(*) FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO=C.ID_FINANCIAMIENTO WHERE F.ID_CLIENTE=$cli2 AND F.ESTADO='ACTIVO' AND C.ESTADO <> 'PAGADA' AND C.VENCIMIENTO + INTERVAL F.DIAS_GRACIA DAY < CURDATE();")" 1 "S18 cuota vencida requiere excepcion gerencial"

# S7: la app pide aprobacion despues de confirmar y cierra inmediatamente;
# no permite cambiar la promo entre ambas operaciones. Reproducir el cierre
# con las rutinas publicas en una sola transaccion, como hace la app.
# A y B no descuentan el precio; todos los demas datos de la huella coinciden.
marca_s7="POSCRED-S7-$sufijo"
salida_s7=$(M -N -B <<SQL
START TRANSACTION;
$(sesion_prueba_sql "$marca_s7" ADMIN)
SET @lineas_a=JSON_ARRAY(JSON_OBJECT('producto',$prod_promo,'monto','30000.00','promo',$promo));
CALL 45_SP_AUTORIZAR_CREDITO(@usr,'dk-$marca_s7',$cli2,@lineas_a,27000.00,1,'MENSUAL',15.000000,'ZZ POSCRED S7');
SET @aut_s7=(SELECT TOKEN FROM AUTORIZACIONES_CREDITO WHERE ID_USUARIO=@id_u AND MOTIVO='ZZ POSCRED S7' AND ID_FINANCIAMIENTO IS NULL);
SELECT CONCAT('S7_TOKEN|',IF(@aut_s7 IS NOT NULL,1,0));
CALL 21_SP_INICIAR_VENTA(@emp,$cli2,@venta_s7);
CALL SP_AGREGAR_DETALLE_VENTA_PROMO(@venta_s7,$prod_promo,1,@emp,$promo_solo_credito);
CALL 24_SP_REGISTRAR_PAGO(@venta_s7,$met,27000.00,@emp,27000.00,UUID());
SELECT CONCAT('S7_PREVIO|',COUNT(*),'|',COALESCE(MAX(ID_PROMOCION),0),'|',COALESCE(MAX(SUBTOTAL+MONTO_ITBIS),0)) FROM DETALLES_VENTA WHERE ID_VENTA=@venta_s7;
SELECT CONCAT('S7_PAGO_PREVIO|',COUNT(*)) FROM PAGOS WHERE ID_VENTA=@venta_s7;
SET @cuotas_s7=JSON_ARRAY(JSON_OBJECT('numero',1,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 1 MONTH),'capital',3000.00,'interes',37.50));
SET @error_s7=NULL;
DELIMITER //
BEGIN NOT ATOMIC
 DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @error_s7=MESSAGE_TEXT;
 CALL 45_SP_CREAR_FINANCIAMIENTO(@venta_s7,27000.00,1,'MENSUAL',15.000000,@cuotas_s7,@aut_s7,@emp,0);
END //
DELIMITER ;
SELECT CONCAT('S7_ERROR|',IFNULL(@error_s7,'SIN ERROR'));
SELECT CONCAT('S7_TOKEN_INTACTO|',COUNT(*)) FROM AUTORIZACIONES_CREDITO WHERE TOKEN=@aut_s7 AND ID_FINANCIAMIENTO IS NULL;
ROLLBACK;
SELECT CONCAT('S7_RESTANTES|',
 (SELECT COUNT(*) FROM VENTAS WHERE ID_VENTA=@venta_s7),'|',
 (SELECT COUNT(*) FROM DETALLES_VENTA WHERE ID_VENTA=@venta_s7),'|',
 (SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA=@venta_s7),'|',
 (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_VENTA=@venta_s7));
SQL
) || fallo 'S7 cierre con promo cambiada' 'fallo la preparacion SQL o la transaccion'
valor_s7() { printf '%s\n' "$salida_s7" | awk -F'|' -v clave="$1" '$1==clave {sub(/^[^|]*\|/, ""); print; exit}'; }
igual "$(valor_s7 S7_TOKEN)" 1 'S7 se obtuvo autorizacion para promo A'
igual "$(valor_s7 S7_PREVIO)" "1|$promo_solo_credito|30000.00" 'S7 detalle previo usa promo B con el mismo monto'
igual "$(valor_s7 S7_PAGO_PREVIO)" 1 'S7 inicial registrada antes de validar autorizacion'
igual "$(valor_s7 S7_ERROR)" 'ERROR: LA AUTORIZACION GERENCIAL NO ES VALIDA PARA ESTA COTIZACION (VENCIDA, USADA O DISTINTA).' 'S7 rechazo exacto por promo cambiada'
igual "$(valor_s7 S7_TOKEN_INTACTO)" 1 'S7 rechazo no consume autorizacion'
igual "$(valor_s7 S7_RESTANTES)" '0|0|0|0' 'S7 cierre revertido sin venta, detalle, pago ni contrato'

# Cancelar en "Confirmar la venta fiada?" no deja venta ni autorizacion:
# la clave del gerente se pide recien despues de confirmar.
tok0="$(N "SELECT COUNT(*) FROM AUTORIZACIONES_CREDITO WHERE ID_USUARIO=$SESION_PRUEBA_ID_USUARIO;")"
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
igual "$(N "SELECT COUNT(*) FROM AUTORIZACIONES_CREDITO WHERE ID_USUARIO=$SESION_PRUEBA_ID_USUARIO;")" "$tok0" "S23 cancelar no deja autorizacion gerencial"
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
venta_ex=$(N "SELECT ID_VENTA FROM FINANCIAMIENTOS WHERE ID_CLIENTE=$cli2 AND ID_EMPLEADO_APRUEBA=$SESION_PRUEBA_ID_EMPLEADO;") || exit 1
[[ $venta_ex =~ ^[1-9][0-9]*$ ]] || { echo 'FALLO: venta de excepcion no identificada' >&2; exit 1; }
ventas_liquidar="$ventas_liquidar,$venta_ex"

# R3-001 fiado: ante un error de lista se cancela antes de cotizar o cerrar.
# La foto solo incluye el cliente y producto creados por esta corrida.
foto_fiado_sql="SELECT CONCAT_WS('|', (SELECT COUNT(*) FROM VENTAS WHERE ID_CLIENTE=$cli1), (SELECT COUNT(*) FROM DETALLES_VENTA D JOIN VENTAS V ON V.ID_VENTA=D.ID_VENTA WHERE V.ID_CLIENTE=$cli1), (SELECT COUNT(*) FROM PAGOS P JOIN VENTAS V ON V.ID_VENTA=P.ID_VENTA WHERE V.ID_CLIENTE=$cli1), (SELECT COUNT(*) FROM FINANCIAMIENTOS WHERE ID_CLIENTE=$cli1), (SELECT STOCK_ACTUAL FROM INVENTARIO WHERE ID_PRODUCTO=$prod_promo));"
foto_fiado_antes=$(N "$foto_fiado_sql") || { fallo 'fiado promo fallo cerrado' 'no pudo tomar foto inicial'; exit 1; }
SELECTOR_FIADO_DROPPED=1
if ! M -e 'DROP PROCEDURE 45_SP_LISTAR_PROMOS_FIADO_PRODUCTO;' >/dev/null; then
    fallo 'fiado promo fallo cerrado' 'no pudo provocar el error del selector'; exit 1
fi
out_fiado_fail="$TMP/fiado-promo-falla.txt"
abrir_app "$out_fiado_fail"
escribir '\n13\n20\n'
if esperar "$out_fiado_fail" 'ID cliente: '; then
    escribir "$cli1\n"
    esperar "$out_fiado_fail" 'Actualizar perfil' && escribir 'n\n'
    esperar "$out_fiado_fail" 'Producto: ' && escribir "$prod_promo\n1\n\n\n"
    if esperar "$out_fiado_fail" 'Promo: numero de linea (Enter = continuar): '; then
        escribir '1\n'
        esperar "$out_fiado_fail" 'No se pudieron listar las promociones' && ok 'fiado promo fallo cerrado: informa error' || fallo 'fiado promo fallo cerrado' 'no informo el error'
        esperar "$out_fiado_fail" 'Venta cancelada: no se pudo validar la promocion seleccionada.' && ok 'fiado promo fallo cerrado: cancela' || fallo 'fiado promo fallo cerrado' 'no cancelo el carrito'
    else
        fallo 'fiado promo fallo cerrado' 'no llego a Promo'
    fi
else
    fallo 'fiado promo fallo cerrado' 'no llego al cliente'
fi
escribir '\n0\n0\n0\n'; cerrar_app
if grep -qF 'Confirmar la venta fiada? (s/n): ' "$out_fiado_fail"; then
    fallo 'fiado promo fallo cerrado' 'permitio confirmar la venta'
else
    ok 'fiado promo fallo cerrado: no ofrece confirmar'
fi
foto_fiado_despues=$(N "$foto_fiado_sql") || { fallo 'fiado promo fallo cerrado' 'no pudo tomar foto final'; exit 1; }
igual "$foto_fiado_despues" "$foto_fiado_antes" 'fiado promo fallo cerrado: sin venta, detalle, pago, contrato ni cambio de stock'
restaurar_selector_fiado || fallo 'fiado promo fallo cerrado' 'no restauro el selector'

# R3-001: una consulta fallida no puede continuar y cerrar una venta sin la promo elegida.
SELECTOR_PROMO_DROPPED=1
if ! M -e "DROP PROCEDURE 45_SP_LISTAR_PROMOS_VENTA_PRODUCTO;" >/dev/null; then
    fallo "promo fallo cerrado" "no pudo provocar el error del selector"; exit 1
fi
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
esperar "$out6" "Promociones para ZZ POSCRED CONTADO $sufijo:" || fallo "promo contado" "no lista las promociones del producto"
esperar "$out6" "Numero de promo (Enter = conservar actual): " || fallo "promo contado" "no permite elegir promocion"
escribir "1\n\n"
esperar "$out6" "Promo: ZZ POSCRED CONTADO PROMO" || fallo "promo contado" "no muestra la promocion elegida en carrito"
esperar "$out6" "Cerrar venta? (s/n): " || fallo "venta rapida" "prompt incorrecto"
if grep -qF 'f = fiado' "$out6"; then fallo "venta rapida" "ofrece fiado"; else ok "venta rapida sin fiado"; fi
escribir "s\n$cli1\nn\n"
esperar "$out6" "Queda EN_PROCESO para cobrar despues." || fallo "contado" "no conservo cierre sin pago"
escribir '0\n0\n0\n'; cerrar_app
igual "$(N "SELECT COUNT(*) FROM VENTAS V JOIN DETALLES_VENTA D ON D.ID_VENTA=V.ID_VENTA WHERE V.ID_CLIENTE=$cli1 AND V.ESTADO='EN_PROCESO' AND D.ID_PRODUCTO=$cashprod AND D.ID_PROMOCION=$cashpromo AND D.SUBTOTAL=500.00;")" 1 "venta rapida guarda promocion y monto descontado"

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
    N "UPDATE FINANCIAMIENTOS SET ESTADO='LIQUIDADO' WHERE ID_VENTA IN ($ventas_liquidar) AND ESTADO='ACTIVO';" >/dev/null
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
    [[ $venta =~ ^[1-9][0-9]*$ ]] || { echo 'FALLO: venta fixture no identificada' >&2; exit 1; }
    ventas_liquidar="$ventas_liquidar,$venta"
    igual "$(N "SELECT C.VENCIMIENTO FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO=C.ID_FINANCIAMIENTO WHERE F.ID_VENTA=$venta AND C.NUMERO=1;")" "$primero" "S37 $caso primer vencimiento guardado"
    if [ "$caso" != normal ]; then
        igual "$(N "SELECT C.VENCIMIENTO FROM CUOTAS C JOIN FINANCIAMIENTOS F ON F.ID_FINANCIAMIENTO=C.ID_FINANCIAMIENTO WHERE F.ID_VENTA=$venta AND C.NUMERO=2;")" "$segundo" "S37 $caso segundo vencimiento guardado"
    fi
done

# S39: sin elegir dia, la primera fecha es el proximo 15 o fin de mes.
N "UPDATE FINANCIAMIENTOS SET ESTADO='LIQUIDADO' WHERE ID_VENTA IN ($ventas_liquidar) AND ESTADO='ACTIVO';" >/dev/null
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
echo "Resultado: hubo fallos (salidas en $TMP)"
exit 1
