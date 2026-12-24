#!/usr/bin/env bash
# Prueba de db/verificar-orden-triggers.sh con archivos de entrada (sin base):
# orden correcto -> 0; un trigger fuera de lugar -> 1 nombrando el grupo;
# un trigger faltante -> 1; un trigger ajeno extra en el grupo no molesta.
set -u
cd "$(dirname "$0")/.." || exit 2
TMP="$(mktemp -d "${TMPDIR:-/tmp}/orden-triggers.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
fallos=0
ok() { echo "OK    $1"; }
fallo() { echo "FALLO $1: $2"; fallos=$((fallos + 1)); }

T=$'\t'
correcto() {
    cat <<EOF
DETALLE_COMPRA${T}AFTER${T}INSERT${T}1${T}TR_CALCULAR_TOTAL_COMPRA
DETALLE_COMPRA${T}AFTER${T}INSERT${T}2${T}TR_ACTUALIZAR_STOCK_COMPRA
DETALLE_COMPRA${T}AFTER${T}INSERT${T}3${T}TR_AUDITORIA_MOVIMIENTO_COMPRA
DETALLE_COMPRA${T}AFTER${T}INSERT${T}4${T}TR_ACTUALIZAR_COSTO_COMPRA
DETALLE_COMPRA${T}AFTER${T}INSERT${T}5${T}TR_HISTORIAL_COMPRA
DETALLE_COMPRA${T}AFTER${T}DELETE${T}1${T}TR_RECALCULAR_TOTAL_COMPRA
DETALLE_COMPRA${T}AFTER${T}DELETE${T}2${T}TR_ACTUALIZAR_STOCK_BORRADO_COMPRA
DETALLE_COMPRA${T}AFTER${T}DELETE${T}3${T}TR_AUDITORIA_BORRADO_COMPRA
DETALLE_COMPRA${T}AFTER${T}DELETE${T}4${T}TR_RECALCULAR_COSTO_BORRADO_COMPRA
DETALLES_VENTA${T}BEFORE${T}INSERT${T}1${T}TR_BLOQUEAR_VENTA_FINALIZADA
DETALLES_VENTA${T}BEFORE${T}INSERT${T}2${T}TR_VALIDAR_STOCK_DETALLE_VENTA
DETALLES_VENTA${T}AFTER${T}INSERT${T}1${T}TR_AUDITORIA_MOVIMIENTO_VENTA
DETALLES_VENTA${T}AFTER${T}INSERT${T}2${T}TR_ACTUALIZAR_TOTAL_VENTA
DETALLES_VENTA${T}AFTER${T}INSERT${T}3${T}TR_HISTORIAL_VENTA
COMPRAS${T}AFTER${T}UPDATE${T}1${T}TR_CAMBIO_ESTADO_COMPRA
COMPRAS${T}AFTER${T}UPDATE${T}2${T}TR_RECALCULAR_COSTO_COMPRA_CANCELADA
COMPRAS${T}AFTER${T}UPDATE${T}3${T}TR_MAPA_COMPRA_RECIBIDA
VENTAS${T}AFTER${T}UPDATE${T}1${T}TR_CAMBIO_ESTADO_VENTA
VENTAS${T}AFTER${T}UPDATE${T}2${T}TR_REGISTRAR_GARANTIA_VENTA
EOF
}

# 1. Orden correcto.
correcto > "$TMP/ok.tsv"
salida="$(bash db/verificar-orden-triggers.sh --desde-archivo "$TMP/ok.tsv")"; rc=$?
[ "$rc" -eq 0 ] && ok "orden correcto sale con 0" || fallo "orden correcto" "rc=$rc"
printf '%s\n' "$salida" | grep -qx 'Resultado: orden de triggers correcto' && ok "orden correcto lo informa" || fallo "orden correcto" "sin mensaje final"

# 2. Historial de compra antes del costo (lo que pasa al reimportar 19 solo).
correcto | sed "s/${T}4${T}TR_ACTUALIZAR_COSTO_COMPRA/${T}6${T}TR_ACTUALIZAR_COSTO_COMPRA/" > "$TMP/mal.tsv"
salida="$(bash db/verificar-orden-triggers.sh --desde-archivo "$TMP/mal.tsv")"; rc=$?
[ "$rc" -eq 1 ] && ok "fuera de orden sale con 1" || fallo "fuera de orden" "rc=$rc"
printf '%s\n' "$salida" | grep -q '^FALLO DETALLE_COMPRA AFTER INSERT: esperado' && ok "fuera de orden nombra el grupo" || fallo "fuera de orden" "no nombro el grupo"
[ "$(printf '%s\n' "$salida" | grep -c '^FALLO')" -eq 1 ] && ok "fuera de orden solo marca ese grupo" || fallo "fuera de orden" "marco otros grupos"

# 3. Falta la garantia.
correcto | grep -v TR_REGISTRAR_GARANTIA_VENTA > "$TMP/falta.tsv"
salida="$(bash db/verificar-orden-triggers.sh --desde-archivo "$TMP/falta.tsv")"; rc=$?
[ "$rc" -eq 1 ] && printf '%s\n' "$salida" | grep -q '^FALLO VENTAS AFTER UPDATE' && ok "trigger faltante se detecta" || fallo "faltante" "rc=$rc"

# 4. Un trigger ajeno en el medio no cambia el resultado.
{ correcto; printf 'VENTAS\tAFTER\tUPDATE\t3\tTR_OTRO_AJENO\n'; } > "$TMP/extra.tsv"
bash db/verificar-orden-triggers.sh --desde-archivo "$TMP/extra.tsv" >/dev/null; rc=$?
[ "$rc" -eq 0 ] && ok "trigger ajeno no molesta" || fallo "ajeno" "rc=$rc"

# 5. Archivo inexistente.
bash db/verificar-orden-triggers.sh --desde-archivo "$TMP/no-existe.tsv" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && ok "archivo inexistente sale con 2" || fallo "archivo inexistente" "rc=$rc"

echo
if [ "$fallos" -eq 0 ]; then echo "Resultado: todo OK"; exit 0; fi
echo "Resultado: $fallos fallo(s)"; exit 1
