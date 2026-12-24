#!/usr/bin/env bash
# Test de "Devolucion de venta" por ID (menu Ventas -> Devolucion de venta).
#
# Cubre (odd/tasks/devolucion-id-y-grants-execute.md, S1-S2 y S5):
#   1. Registro FALLIDO con una devolucion PENDIENTE vieja en la misma linea:
#      la pantalla se detiene, NO ofrece aprobar/rechazar y la devolucion vieja
#      sigue PENDIENTE (antes la app buscaba "la ultima PENDIENTE del detalle"
#      y terminaba aprobando la vieja).
#   2. Registro EXITOSO con otra PENDIENTE vieja en la misma linea: la pantalla
#      muestra el ID que devolvio SP_REGISTRAR_DEVOLUCION y aprueba ESE ID; la
#      vieja no se toca.
#   3. Rechazo sobre el ID recien registrado (mismo flujo, opcion r).
#
# Uso:
#   DB_NAME=BALBU_TECH_TEST BALBU_ALLOW_DEV_LOGIN=1 BALBU_USER=<u> BALBU_PASS=<p> \
#   bash db/test-ventas-devolucion-id.sh
# o, con el .env del repo: bash db/run-all-tests.sh --only devolucion-id
# Limpia las ventas y productos de esta ejecucion al salir.
set -u
export BALBU_ALLOW_DEV_LOGIN=1

APP="${APP:-./output/app}"
LIMITE="${LIMITE:-20}"
DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
BALBU_USER="${BALBU_USER:-admin}"
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS}"

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) : ;;
    *)
        echo "NO correr este test contra $DB_NAME. Usa BALBU_TECH_TEST." >&2
        exit 2
        ;;
esac

cd "$(dirname "$0")/.." || exit 1
. db/lib-triggers-prueba.sh || exit 1
TRIGGERS_LIMPIEZA_FALLO=0

if [ ! -x "$APP" ]; then
    echo "FALTA el binario $APP: corre 'bash build.sh' primero." >&2
    exit 1
fi

APP_ABS="$(pwd)/${APP#./}"
M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults -N -B -h "$DB_HOST" -P "$DB_PORT" \
        -u "$DB_USER" --database="$DB_NAME" -e "$1"; }

fail=0
ok()    { echo "OK    $1"; }
fallo() { echo "FALLO $1: $2"; fail=1; }

# El test crea productos propios; no modifica inventario preexistente.
base="$(M "SELECT (SELECT COALESCE(MAX(ID_VENTA),0) FROM VENTAS),(SELECT COALESCE(MAX(ID_PRODUCTO),0) FROM PRODUCTOS),(SELECT COALESCE(MAX(ID_DETALLE_VENTA),0) FROM DETALLES_VENTA),(SELECT COALESCE(MAX(ID_PAGO),0) FROM PAGOS),(SELECT COALESCE(MAX(ID_DEVOLUCION),0) FROM DEVOLUCIONES),(SELECT COALESCE(MAX(ID_BONO),0) FROM BONOS_EMPLEADOS),(SELECT COALESCE(MAX(ID_HISTORIAL_ESTADO),0) FROM HISTORIAL_ESTADOS_VENTA),(SELECT COALESCE(MAX(ID_MOVIMIENTO),0) FROM MOVIMIENTOS_INVENTARIO),(SELECT COALESCE(MAX(ID_MOVIMIENTO),0) FROM HISTORIAL_MOVIMIENTOS_PRODUCTO),(SELECT COALESCE(MAX(ID_HISTORIAL),0) FROM HISTORIAL_ESTADOS_PRODUCTO),(SELECT COALESCE(MAX(ID_INVENTARIO),0) FROM INVENTARIO);")" || exit 1
IFS=$'\t' read -r bv bp bdet bpa bd bb bh bm bhm bhp bi <<<"$base"
for n in "$bv" "$bp" "$bdet" "$bpa" "$bd" "$bb" "$bh" "$bm" "$bhm" "$bhp" "$bi"; do
    [[ "$n" =~ ^[0-9]+$ ]] || exit 1
done
conteos() { M "SELECT (SELECT COUNT(*) FROM VENTAS),(SELECT COUNT(*) FROM PAGOS),(SELECT COUNT(*) FROM DEVOLUCIONES),(SELECT COUNT(*) FROM DETALLES_VENTA),(SELECT COUNT(*) FROM BONOS_EMPLEADOS),(SELECT COUNT(*) FROM PRODUCTOS),(SELECT COUNT(*) FROM INVENTARIO),(SELECT COUNT(*) FROM HISTORIAL_ESTADOS_VENTA),(SELECT COUNT(*) FROM MOVIMIENTOS_INVENTARIO),(SELECT COUNT(*) FROM HISTORIAL_MOVIMIENTOS_PRODUCTO),(SELECT COUNT(*) FROM HISTORIAL_ESTADOS_PRODUCTO),(SELECT COALESCE(GROUP_CONCAT(CONCAT(ID_PRODUCTO,':',STOCK_ACTUAL) ORDER BY ID_PRODUCTO SEPARATOR ','),'') FROM INVENTARIO WHERE ID_PRODUCTO<=$bp);"; }
antes="$(conteos)" || exit 1
RUN_ID="$(( $(date +%s) % 100000 ))$$"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/ventas-devolucion-id.XXXXXX")" || exit 1
. db/lib-turno-prueba.sh
limpiar() {
    local rc=$? actual triggers
    trap - EXIT
    if triggers_guardar TR_BLOQUEAR_BORRADO_VENTA TR_BLOQUEAR_BORRADO_DEVOLUCION; then
    # Materializar IDs antes de DELETE PAGOS: su trigger actualiza VENTAS.
    MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --force -N -B -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --database="$DB_NAME" <<SQL || fallo 'limpieza DB' 'error SQL; revisar residuos y triggers'
SET @ps=(SELECT GROUP_CONCAT(ID_PRODUCTO) FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND CODIGO IN ('ZZDVF$RUN_ID','ZZDVA$RUN_ID','ZZDVR$RUN_ID'));
SET @vs=(SELECT GROUP_CONCAT(ID_VENTA) FROM VENTAS WHERE ID_VENTA>$bv AND FACTURA IN ('ZZ DEVID F $RUN_ID','ZZ DEVID A $RUN_ID','ZZ DEVID R $RUN_ID'));
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_VENTA;
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_DEVOLUCION;
DELETE D FROM DEVOLUCIONES D JOIN DETALLES_VENTA DV ON DV.ID_DETALLE_VENTA=D.ID_DETALLE_VENTA WHERE D.ID_DEVOLUCION>$bd AND DV.ID_DETALLE_VENTA>$bdet AND FIND_IN_SET(DV.ID_VENTA,@vs);
DELETE FROM PAGOS WHERE ID_PAGO>$bpa AND FIND_IN_SET(ID_VENTA,@vs);
DELETE FROM BONOS_EMPLEADOS WHERE ID_BONO>$bb AND DESCRIPCION LIKE 'Comisión por venta #%' AND FIND_IN_SET(SUBSTRING_INDEX(DESCRIPCION,'#',-1),@vs);
DELETE FROM HISTORIAL_ESTADOS_VENTA WHERE ID_HISTORIAL_ESTADO>$bh AND FIND_IN_SET(ID_VENTA,@vs);
DELETE FROM VENTAS WHERE ID_VENTA>$bv AND FIND_IN_SET(ID_VENTA,@vs);
DELETE FROM HISTORIAL_MOVIMIENTOS_PRODUCTO WHERE ID_MOVIMIENTO>$bhm AND FIND_IN_SET(ID_PRODUCTO,@ps);
DELETE FROM MOVIMIENTOS_INVENTARIO WHERE ID_MOVIMIENTO>$bm AND FIND_IN_SET(ID_PRODUCTO,@ps);
DELETE FROM HISTORIAL_ESTADOS_PRODUCTO WHERE ID_HISTORIAL>$bhp AND FIND_IN_SET(ID_PRODUCTO,@ps);
DELETE FROM INVENTARIO WHERE ID_INVENTARIO>$bi AND FIND_IN_SET(ID_PRODUCTO,@ps);
DELETE FROM PRODUCTO_PROVEEDOR WHERE FIND_IN_SET(ID_PRODUCTO,@ps);
DELETE FROM PRODUCTOS WHERE ID_PRODUCTO>$bp AND FIND_IN_SET(ID_PRODUCTO,@ps);
SQL
        triggers_restaurar || { fallo 'triggers' 'no se pudieron restaurar'; TRIGGERS_LIMPIEZA_FALLO=1; }
    else
        fallo 'triggers' 'no se pudieron guardar; no se borro nada'
        TRIGGERS_LIMPIEZA_FALLO=1
    fi
    if [ "$TRIGGERS_PRUEBA_LISTO" = 1 ]; then
        triggers_restaurar || { fallo 'triggers' 'fallo la restauracion al salir'; TRIGGERS_LIMPIEZA_FALLO=1; }
    fi
    triggers_limpiar_tmp || { fallo 'triggers' 'fallo limpieza temporal'; TRIGGERS_LIMPIEZA_FALLO=1; }
    [ "$TRIGGERS_LIMPIEZA_FALLO" = 0 ] || fail=1
    turno_prueba_limpiar || fallo 'limpieza turno' 'no se pudo borrar el turno de prueba'
    actual="$(conteos)" || actual=ERROR
    [ "$actual" = "$antes" ] && ok 'conteos y stock restaurados' || fallo 'conteos y stock' "antes=$antes despues=$actual"
    triggers="$(M "SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA=DATABASE() AND TRIGGER_NAME IN ('TR_BLOQUEAR_BORRADO_VENTA','TR_BLOQUEAR_BORRADO_DEVOLUCION');")" || triggers=ERROR
    [ "$triggers" = 2 ] && ok 'triggers restaurados' || fallo 'triggers' "encontrados=$triggers"
    rm -rf "$TMP"
    [ "$rc" -eq 0 ] || fail=1
    exit "$fail"
}
trap limpiar EXIT
# S42: vender exige un turno abierto; si no hay ninguno se abre uno de prueba.
turno_prueba_asegurar || { echo "FALLO: no se pudo asegurar un turno de caja de prueba." >&2; exit 1; }
correr() {   # $1 = entrada (printf), $2 = salida (sin colores)
    printf '%b' "$1" | timeout "$LIMITE" "$APP_ABS" >"$2.raw" 2>&1
    local rc=$?
    sed 's/\x1b\[[0-9;]*m//g' "$2.raw" > "$2"
    return "$rc"
}

EMP="$(M "SELECT MIN(ID_EMPLEADO) FROM EMPLEADOS;")"
CLI="$(M "SELECT MIN(ID_CLIENTE) FROM CLIENTES;")"
MET="$(M "SELECT MIN(ID_METODO_PAGO) FROM METODOS_PAGO;")"
if ! [[ "$EMP" =~ ^[0-9]+$ && "$CLI" =~ ^[0-9]+$ && "$MET" =~ ^[0-9]+$ ]]; then
    echo "FALLO: falta empleado, cliente o metodo de pago en $DB_NAME (¿base caida?)." >&2
    exit 1
fi

# Crea un producto con stock 10 y una venta REALIZADA (pagada) de 2 unidades.
# Imprime el ID_DETALLE_VENTA.
venta_fixture() {
    local code="ZZDV$1$RUN_ID"
    M "START TRANSACTION;
SET @ID_USUARIO_ACTUAL = 1;
SET @mar=(SELECT MIN(ID_MARCA) FROM MARCAS);
SET @cat=(SELECT MIN(ID_CATEGORIA) FROM CATEGORIAS);
SET @prov=(SELECT MIN(ID_PROVEEDOR) FROM PROVEEDORES);
INSERT INTO PRODUCTOS (NOMBRE, DESCRIPCION, PRECIO, CODIGO, ID_MARCA, ID_CATEGORIA, ID_PROVEEDOR)
 VALUES ('ZZ DEVID $1 $RUN_ID','fixture devolucion por id',100.00,'$code',@mar,@cat,@prov);
SET @prod = LAST_INSERT_ID();
INSERT INTO INVENTARIO (ID_PRODUCTO, STOCK_ACTUAL, STOCK_MINIMO, UBICACION)
 VALUES (@prod,10,1,'ZZ');
CALL 21_SP_INICIAR_VENTA($EMP, $CLI, @venta);
UPDATE VENTAS SET FACTURA='ZZ DEVID $1 $RUN_ID' WHERE ID_VENTA=@venta;
CALL SP_AGREGAR_DETALLE_VENTA(@venta, @prod, 2, $EMP, 0);
SELECT BRUTO_NETO INTO @bruto FROM VW_VENTA_NETA WHERE ID_VENTA=@venta;
CALL 24_SP_REGISTRAR_PAGO(@venta, $MET, @bruto, $EMP, NULL, UUID());
COMMIT;" >/dev/null || return 1
    M "SELECT DV.ID_DETALLE_VENTA FROM DETALLES_VENTA DV
         JOIN PRODUCTOS P ON P.ID_PRODUCTO = DV.ID_PRODUCTO
         JOIN VENTAS V ON V.ID_VENTA = DV.ID_VENTA
        WHERE P.CODIGO='$code' AND V.ESTADO='REALIZADA';"
}
# Registra una devolucion PENDIENTE directa (la "vieja"); imprime su ID.
pendiente_vieja() {   # $1 = detalle, $2 = cantidad
    M "CALL SP_REGISTRAR_DEVOLUCION($1, NULL, $EMP, $2, 'ZZ DEVID vieja', 'BUENO');" | cut -f2
}
# Teclas para pasar el paginado de lineas vendidas (Enter si hay mas de 10).
pagina() { [ "$(M 'CALL SP_CONTAR_DETALLES_VENDIDOS();')" -le 10 ] || printf '\\n'; }
estado() { M "SELECT ESTADO FROM DEVOLUCIONES WHERE ID_DEVOLUCION=$1;"; }
cuantas() { M "SELECT COUNT(*) FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA=$1;"; }
stock_de() { M "SELECT I.STOCK_ACTUAL FROM INVENTARIO I JOIN DETALLES_VENTA DV
                 ON DV.ID_PRODUCTO=I.ID_PRODUCTO WHERE DV.ID_DETALLE_VENTA=$1;"; }

PROMPT_DECISION="Aprobar / Rechazar / Enter deja PENDIENTE"

# ---------------------------------------------------------------------------
# 1. Registro fallido con PENDIENTE vieja: no se aprueba nada.
# ---------------------------------------------------------------------------
echo "--- 1. registro fallido con una PENDIENTE vieja en la linea ---"
DET1="$(venta_fixture F)"
[[ "$DET1" =~ ^[0-9]+$ ]] || { echo "FALLO: no se pudo crear la venta del caso 1." >&2; exit 1; }
OLD1="$(pendiente_vieja "$DET1" 2)"
[[ "$OLD1" =~ ^[0-9]+$ ]] || { echo "FALLO: no se pudo registrar la PENDIENTE vieja del caso 1." >&2; exit 1; }
N1="$(cuantas "$DET1")"
S1="$(stock_de "$DET1")"

# La linea vendio 2 y la vieja ya reserva 2: pedir 1 mas excede el tope.
# Se manda 'a' por si la app (mal) ofrece aprobar.
out1="$TMP/caso1.txt"
correr "\\n13\\n5\\n$(pagina)$DET1\\n$EMP\\n1\\nZZ DEVID falla\\n\\n\\na\\n\\n" "$out1"
rc1=$?

grep -q "Acceso concedido \[DEV\]" "$out1" \
    || fallo "login del test" "no entro (¿BALBU_USER/BALBU_PASS invalidos?)"
if [ "$rc1" -eq 0 ]; then
    ok "caso 1: la app termino con codigo 0"
else
    fallo "caso 1: salida de la app" "codigo $rc1"
fi
if grep -q "LA CANTIDAD SUPERA EL L" "$out1"; then
    ok "caso 1: muestra el error de SP_REGISTRAR_DEVOLUCION"
else
    fallo "caso 1: mensaje" "no mostro el error de tope de cantidad"
fi
if grep -q "No se registro la devolucion: no se aprueba ni se rechaza nada." "$out1"; then
    ok "caso 1: avisa que se detiene sin aprobar ni rechazar"
else
    fallo "caso 1: aviso" "no dijo que se detenia"
fi
if grep -q "$PROMPT_DECISION" "$out1"; then
    fallo "caso 1: decision" "ofrecio aprobar/rechazar tras un registro fallido"
else
    ok "caso 1: no ofrece aprobar/rechazar"
fi
e1="$(estado "$OLD1")"
if [ "$e1" = "PENDIENTE" ]; then
    ok "caso 1: la devolucion vieja #$OLD1 sigue PENDIENTE"
else
    fallo "caso 1: devolucion vieja" "#$OLD1 quedo en '$e1'"
fi
n1b="$(cuantas "$DET1")"; s1b="$(stock_de "$DET1")"
if [ "$n1b" = "$N1" ] && [ "$s1b" = "$S1" ]; then
    ok "caso 1: sin devoluciones nuevas ($n1b) y stock igual ($s1b)"
else
    fallo "caso 1: efectos" "devoluciones $N1->$n1b, stock $S1->$s1b"
fi

# ---------------------------------------------------------------------------
# 2. Registro exitoso con PENDIENTE vieja: se aprueba el ID recien creado.
# ---------------------------------------------------------------------------
echo "--- 2. registro exitoso + aprobar el ID devuelto ---"
DET2="$(venta_fixture A)"
[[ "$DET2" =~ ^[0-9]+$ ]] || { echo "FALLO: no se pudo crear la venta del caso 2." >&2; exit 1; }
OLD2="$(pendiente_vieja "$DET2" 1)"
[[ "$OLD2" =~ ^[0-9]+$ ]] || { echo "FALLO: no se pudo registrar la PENDIENTE vieja del caso 2." >&2; exit 1; }
out2="$TMP/caso2.txt"
correr "\\n13\\n5\\n$(pagina)$DET2\\n$EMP\\n1\\nZZ DEVID aprueba\\n\\n\\na\\n\\n" "$out2"
rc2=$?
NEW2="$(M "SELECT MAX(ID_DEVOLUCION) FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA=$DET2;")"
[ "$rc2" -eq 0 ] && ok "caso 2: la app termino con codigo 0" || fallo "caso 2: salida de la app" "codigo $rc2"
if [[ "$NEW2" =~ ^[0-9]+$ ]] && [ "$NEW2" != "$OLD2" ] \
   && grep -q "Devolucion #$NEW2 registrada como PENDIENTE." "$out2"; then
    ok "caso 2: muestra el ID devuelto por el registro (#$NEW2)"
else
    fallo "caso 2: ID mostrado" "no mostro 'Devolucion #$NEW2 registrada como PENDIENTE.'"
fi
grep -q "MARCADA COMO APROBADA" "$out2" \
    && ok "caso 2: la app informa la aprobacion" \
    || fallo "caso 2: mensaje de aprobacion" "no aparecio 'MARCADA COMO APROBADA'"
e2n="$(estado "$NEW2")"; e2o="$(estado "$OLD2")"
if [ "$e2n" = "APROBADA" ] && [ "$e2o" = "PENDIENTE" ]; then
    ok "caso 2: #$NEW2 APROBADA y la vieja #$OLD2 sigue PENDIENTE"
else
    fallo "caso 2: estados" "nueva #$NEW2='$e2n', vieja #$OLD2='$e2o'"
fi

# ---------------------------------------------------------------------------
# 3. Rechazo del ID recien registrado.
# ---------------------------------------------------------------------------
echo "--- 3. registro exitoso + rechazar el ID devuelto ---"
DET3="$(venta_fixture R)"
[[ "$DET3" =~ ^[0-9]+$ ]] || { echo "FALLO: no se pudo crear la venta del caso 3." >&2; exit 1; }
OLD3="$(pendiente_vieja "$DET3" 1)"
[[ "$OLD3" =~ ^[0-9]+$ ]] || { echo "FALLO: no se pudo registrar la PENDIENTE vieja del caso 3." >&2; exit 1; }
out3="$TMP/caso3.txt"
correr "\\n13\\n5\\n$(pagina)$DET3\\n$EMP\\n1\\nZZ DEVID rechaza\\n\\n\\nr\\nZZ DEVID motivo rechazo\\n\\n" "$out3"
rc3=$?
NEW3="$(M "SELECT MAX(ID_DEVOLUCION) FROM DEVOLUCIONES WHERE ID_DETALLE_VENTA=$DET3;")"
[ "$rc3" -eq 0 ] && ok "caso 3: la app termino con codigo 0" || fallo "caso 3: salida de la app" "codigo $rc3"
e3n="$(estado "$NEW3")"; e3o="$(estado "$OLD3")"
if [ "$NEW3" != "$OLD3" ] && [ "$e3n" = "RECHAZADA" ] && [ "$e3o" = "PENDIENTE" ]; then
    ok "caso 3: #$NEW3 RECHAZADA y la vieja #$OLD3 sigue PENDIENTE"
else
    fallo "caso 3: estados" "nueva #$NEW3='$e3n', vieja #$OLD3='$e3o'"
fi

if [ "$fail" -ne 0 ]; then
    for f in "$out1" "$out2" "$out3"; do
        [ -f "$f" ] || continue
        echo "----- $(basename "$f") (ultimas 40 lineas) -----"
        tail -n 40 "$f"
    done
fi

echo
if [ "$fail" -eq 0 ]; then
    echo "TODOS LOS TESTS DE DEVOLUCION POR ID OK"
else
    echo "TESTS DE DEVOLUCION POR ID: FALLAS ARRIBA"
fi
exit "$fail"
