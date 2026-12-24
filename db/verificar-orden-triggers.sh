#!/usr/bin/env bash
# Comprueba el orden (ACTION_ORDER) de los triggers que dependen unos de otros.
#
# Por que importa: MariaDB ejecuta los triggers de una misma tabla/momento/evento
# en el orden en que se crearon. Si se reimporta un modulo suelto (19 COMPRAS,
# 21 VENTAS), sus triggers se recrean al final del grupo y, por ejemplo, el
# historial guardaria el stock de antes del movimiento o el costo se calcularia
# antes de mover el stock. Despues de reimportar 19 o 21, reimportar 32
# (historial) y 25 (garantias) y correr este chequeo.
#
# Solo lectura. Uso:
#   DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH_TEST_LAB \
#   DB_ADMIN_USER=... DB_ADMIN_PASSWORD=... bash db/verificar-orden-triggers.sh
#   bash db/verificar-orden-triggers.sh --desde-archivo orden.tsv   (pruebas)
# El archivo tiene filas "TABLA<TAB>MOMENTO<TAB>EVENTO<TAB>ORDEN<TAB>TRIGGER".
# Sale con 0 si todo esta en orden y con 1 si falta un trigger o hay uno fuera
# de lugar.
set -u

# Grupo "TABLA MOMENTO EVENTO" y su cadena esperada, del primero al ultimo.
ESPERADO=(
    "DETALLE_COMPRA AFTER INSERT|TR_CALCULAR_TOTAL_COMPRA TR_ACTUALIZAR_STOCK_COMPRA TR_AUDITORIA_MOVIMIENTO_COMPRA TR_ACTUALIZAR_COSTO_COMPRA TR_HISTORIAL_COMPRA"
    "DETALLE_COMPRA AFTER DELETE|TR_RECALCULAR_TOTAL_COMPRA TR_ACTUALIZAR_STOCK_BORRADO_COMPRA TR_AUDITORIA_BORRADO_COMPRA TR_RECALCULAR_COSTO_BORRADO_COMPRA"
    "DETALLES_VENTA BEFORE INSERT|TR_BLOQUEAR_VENTA_FINALIZADA TR_VALIDAR_STOCK_DETALLE_VENTA"
    "DETALLES_VENTA AFTER INSERT|TR_AUDITORIA_MOVIMIENTO_VENTA TR_ACTUALIZAR_TOTAL_VENTA TR_HISTORIAL_VENTA"
    "COMPRAS AFTER UPDATE|TR_CAMBIO_ESTADO_COMPRA TR_RECALCULAR_COSTO_COMPRA_CANCELADA TR_MAPA_COMPRA_RECIBIDA"
    "VENTAS AFTER UPDATE|TR_CAMBIO_ESTADO_VENTA TR_REGISTRAR_GARANTIA_VENTA"
)

if [ "${1:-}" = "--desde-archivo" ]; then
    [ -r "${2:-}" ] || { echo "ERROR: no se puede leer el archivo '${2:-}'." >&2; exit 2; }
    ACTUAL="$(cat "$2")"
else
    : "${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
    ACTUAL="$(MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "${DB_HOST:-127.0.0.1}" -P "${DB_PORT:-3306}" -u "${DB_ADMIN_USER:-balbu_admin}" \
        -N -B --database="${DB_NAME:-BALBU_TECH_TEST}" -e "
        SELECT EVENT_OBJECT_TABLE, ACTION_TIMING, EVENT_MANIPULATION, ACTION_ORDER, TRIGGER_NAME
          FROM information_schema.TRIGGERS
         WHERE TRIGGER_SCHEMA = DATABASE()
         ORDER BY 1, 2, 3, 4;" 2>&1)" || { echo "ERROR: no se pudo consultar la base: $ACTUAL" >&2; exit 2; }
fi

fallos=0
for linea in "${ESPERADO[@]}"; do
    grupo="${linea%%|*}"
    esperado="${linea#*|}"
    read -r tabla momento evento <<<"$grupo"
    # Triggers reales del grupo, en su orden de ejecucion.
    real="$(printf '%s\n' "$ACTUAL" | awk -F'\t' -v t="$tabla" -v m="$momento" -v e="$evento" \
        '$1 == t && $2 == m && $3 == e { print $4 "\t" $5 }' | sort -n | cut -f2 | tr '\n' ' ' | sed 's/ $//')"
    # Se comparan solo los triggers esperados, en el orden en que aparecen.
    filtrado=""
    for tr in $real; do
        case " $esperado " in *" $tr "*) filtrado="${filtrado:+$filtrado }$tr" ;; esac
    done
    if [ "$filtrado" = "$esperado" ]; then
        echo "OK    $grupo: $esperado"
    else
        echo "FALLO $grupo: esperado [$esperado], en la base [${real:-ninguno}]"
        fallos=$((fallos + 1))
    fi
done

echo
if [ "$fallos" -eq 0 ]; then
    echo "Resultado: orden de triggers correcto"
    exit 0
fi
echo "Resultado: $fallos grupo(s) fuera de orden o incompletos. Reimportar 32 y 25 (y revisar FOLLOWS/PRECEDES) y volver a correr."
exit 1
