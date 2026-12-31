#!/bin/bash
# Verifica que existan todas las rutinas que la app C++ invoca directo.
# Uso local:   DB_HOST=127.0.0.1 bash db/check-app-sps.sh
# Inventario:  bash db/check-app-sps.sh --inventario   (sin base ni credenciales)
#
# (06/12/2026) El inventario ya no es una lista a mano: estaba desfasada (23
# rutinas que la app llama no figuraban y 8 que ya no llama si). Ahora se
# deriva del codigo en cada corrida y es la MISMA lista que
# db/grant-minimos.sql otorga con EXECUTE (db/test-grants-minimos.sh compara
# las dos). Reglas de extraccion, sobre *.cpp y *.h de APP_SRC_DIR (por
# defecto la raiz del repo, el mismo glob que build.sh):
#   - Se quitan comentarios // y /* */ (respetando literales), asi que un CALL
#     comentado ya no cuenta.
#   - PROCEDURE: "... CALL NOMBRE" o "... call `NOMBRE`" dentro de un literal.
#   - FUNCTION:  "... FN_NOMBRE(" dentro de un literal (todas las funciones
#     del esquema usan el prefijo FN_).
#   - Una llamada compuesta en tiempo de ejecucion ("CALL " + sp,
#     "CALL SP_" + sufijo, "... FN_" + x) no se puede resolver: el inventario
#     FALLA con exit 2 y la ubicacion, en vez de omitirla en silencio.
#
# (18/10/2026) Antes mentia: si TODAS las conexiones fallaban (host malo, DB
# apagada) igual imprimia "Faltantes: 0", porque el contador solo sumaba con
# c="0" y una conexion fallida deja c vacio. Ahora hace pre-chequeo de conexion
# y trata cualquier respuesta vacia como error: falla en rojo con exit 1.
set -u

APP_SRC_DIR="${APP_SRC_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"

# Imprime "file:linea:codigo" sin comentarios C/C++ (los literales se respetan).
sin_comentarios() {
  awk '
    FNR == 1 { bloque = 0 }
    {
      out = ""; n = length($0); i = 1; cad = ""
      while (i <= n) {
        ch = substr($0, i, 1); dos = substr($0, i, 2)
        if (bloque) {
          if (dos == "*/") { bloque = 0; i += 2 } else { i++ }
          continue
        }
        if (cad != "") {
          out = out ch
          if (ch == "\\") { out = out substr($0, i + 1, 1); i += 2; continue }
          if (ch == cad) cad = ""
          i++; continue
        }
        if (dos == "//") break
        if (dos == "/*") { bloque = 1; out = out " "; i += 2; continue }
        if (ch == "\"" || ch == "\047") cad = ch
        out = out ch; i++
      }
      print FILENAME ":" FNR ":" out
    }' "$@"
}

# Inventario "PROCEDURE NOMBRE" / "FUNCTION NOMBRE", ordenado y sin repetidos.
# Sale 2 si no hay fuentes o si hay una llamada compuesta.
inventario() {
  local fuentes=() f limpio dinamicas
  for f in "$APP_SRC_DIR"/*.cpp "$APP_SRC_DIR"/*.h; do
    [ -f "$f" ] && fuentes+=("$f")
  done
  if [ "${#fuentes[@]}" -eq 0 ]; then
    echo "ERROR: no hay *.cpp/*.h en '$APP_SRC_DIR'; no se puede armar el inventario." >&2
    return 2
  fi
  limpio=$(sin_comentarios "${fuentes[@]}")
  dinamicas=$(printf '%s\n' "$limpio" | grep -E \
      '(CALL|call)[[:space:]]*`?"|(CALL|call)[[:space:]]+`?[A-Za-z0-9_]*`?"[[:space:]]*\+|FN_[A-Za-z0-9_]*"[[:space:]]*\+' || true)
  if [ -n "$dinamicas" ]; then
    echo "ERROR: llamada(s) compuesta(s) en tiempo de ejecucion; el inventario no las puede resolver:" >&2
    printf '%s\n' "$dinamicas" | sed -E "s|^$APP_SRC_DIR/||; s/^([^:]*:[0-9]+):.*/  \\1/" >&2
    echo "  Usar un literal con el nombre completo (\"CALL SP_X(?)\")." >&2
    return 2
  fi
  {
    printf '%s\n' "$limpio" | grep -oE '"[^"]*(CALL|call)[[:space:]]+`?[A-Za-z0-9_]+' \
      | sed -E 's/.*(CALL|call)[[:space:]]+`?/PROCEDURE /'
    printf '%s\n' "$limpio" | grep -oE '"[^"]*FN_[A-Za-z0-9_]+[[:space:]]*\(' \
      | grep -oE 'FN_[A-Za-z0-9_]+' | sed 's/^/FUNCTION /'
  } | sort -u
}

case "${1:-}" in
  --inventario)
    inventario
    exit $?
    ;;
  -h|--help)
    echo "Uso: bash db/check-app-sps.sh [--inventario]"
    exit 0
    ;;
esac

if ! INVENTARIO=$(inventario); then
  exit 2
fi
DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH}"
# (19/10/2026) Verificacion con usuario admin dedicado; sin claves por defecto.
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD (revisar .env)}"
Q() { mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -p"$DB_PASSWORD" --database="$DB_NAME" -N -e "$1" 2>&1; }

# 0) Pre-chequeo de conexion: sin esto un host malo daba falso "Faltantes: 0".
if ! preq=$(Q "SELECT 1"); then
  echo "ERROR: no hay conexion a $DB_HOST:$DB_PORT (base $DB_NAME, usuario $DB_USER)." >&2
  echo "       Respuesta: $preq" >&2
  echo "       Local: DB_HOST=127.0.0.1 bash db/check-app-sps.sh" >&2
  exit 1
fi

missing=0
checked=0
conn_errors=0
while read -r tipo p; do
  [ -z "$p" ] && continue
  checked=$((checked+1))
  c=$(Q "SELECT COUNT(*) FROM information_schema.routines WHERE routine_schema='$DB_NAME' AND ROUTINE_NAME='$p' AND ROUTINE_TYPE='$tipo'")
  if [ -z "$c" ] || ! printf '%s' "$c" | grep -qE '^[0-9]+$'; then
    echo "ERROR: no se pudo verificar $tipo $p (respuesta no valida: '$c')." >&2
    missing=$((missing+1))
    conn_errors=$((conn_errors+1))
  elif [ "$c" = "0" ]; then
    echo "FALTA: $tipo $p"
    missing=$((missing+1))
  fi
done <<< "$INVENTARIO"

if [ "$missing" -gt 0 ]; then
  echo "Faltantes: $missing de $checked."
  [ "$conn_errors" -gt 0 ] && echo "Incluye $conn_errors sin poder verificar (error de conexion)."
  exit 1
fi
echo "Faltantes: 0 (verificados $checked)."

# (03/11/2026) Cobertura de la guarda de permisos: si un modulo se reimporta o
# se agrega un SP nuevo, aca se ve. Sin esto la guarda se pierde en silencio,
# que es exactamente como se rompio el lockout cuando se recortaron grants.
sin_guarda=$(Q "SELECT COUNT(*) FROM information_schema.ROUTINES
                 WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE'
                   AND ROUTINE_NAME NOT IN ('SP_EXIGIR_PERMISO','SP_LOGIN_PARAMETROS',
                       'SP_LOGIN_AUTENTICAR','SP_CERRAR_SESION_SERVIDOR',
                       'SP_REGISTRAR_ACCESO','SP_ESTADO_BLOQUEO_LOGIN',
                       'SP_MOVER_STOCK')
                   AND ROUTINE_DEFINITION NOT LIKE '%SP_EXIGIR_PERMISO%'")
case "$sin_guarda" in
  ''|*[!0-9]*)
    echo "AVISO: no se pudo verificar la cobertura de guardas ('$sin_guarda')." >&2
    exit 1
    ;;
  0) echo "Guardas de permiso: cobertura completa." ;;
  *)
    echo "FALTA la guarda en $sin_guarda procedimiento(s)." >&2
    echo "  Corre: python3 db/injectar-guardas.py $DB_NAME --aplicar" >&2
    exit 1
    ;;
esac

# (07/11/2026) Mapeo rutina -> permiso de las pantallas que comparten flujo.
# El heuristico de db/mapear-permisos.sql solo mira el nombre de la rutina, asi
# que estas quedaron con el permiso de otra area y el rol que llegaba a la
# pantalla recibia SIN_PERMISO. Si una reimportacion las pisa, esto lo grita.
mal_mapeo=0
checkeadas=0
while IFS='|' read -r rutina permiso; do
  if [ -z "$rutina" ]; then continue; fi
  checkeadas=$((checkeadas+1))
  actual=$(Q "SELECT IFNULL(PERMISO,'(sin fila)') FROM PERMISO_POR_RUTINA WHERE RUTINA='$rutina'")
  if [ "$actual" != "$permiso" ]; then
    echo "MAPEO INCORRECTO: $rutina espera $permiso y tiene '$actual'"
    mal_mapeo=$((mal_mapeo+1))
  fi
done <<'MAPEO'
24_SP_REGISTRAR_PAGO|GESTIONAR_VENTAS
SP_ANULAR_PAGO|GESTIONAR_VENTAS
SP_REPORTE_VENTAS_PAGINADO|CONSULTAR_REPORTES
SP_CONTAR_REPORTE_VENTAS|CONSULTAR_REPORTES
SP_REGISTRAR_GARANTIA|GARANTIAS_REGISTRAR
SP_LINEAS_VENTA_CON_GARANTIA|GARANTIAS_REGISTRAR
27_SP_REGISTRAR_RECLAMO_GARANTIA|GARANTIAS_RECLAMAR
SP_CONSULTAR_GARANTIAS|GARANTIAS_CONSULTAR
SP_CONSULTAR_RECLAMOS|GARANTIAS_CONSULTAR
SP_CONSULTAR_ASIGNACIONES|GARANTIAS_CONSULTAR
SP_TECNICOS_DISPONIBLES|GARANTIAS_ASIGNAR
SP_MARCAR_GARANTIAS_VENCIDAS|GARANTIAS_CONSULTAR
SP_ASIGNAR_TECNICO_RECLAMO|GARANTIAS_ASIGNAR
SP_REGISTRAR_AVANCE_REPARACION|GARANTIAS_AVANZAR
SP_FINALIZAR_RECLAMO|GARANTIAS_FINALIZAR
SP_HISTORIAL_VACACIONES_EMPLEADO|SOLICITAR_PERMISO
SP_HISTORIAL_PERMISOS_EMPLEADO|SOLICITAR_PERMISO
SP_LISTAR_BONOS_PAGINADO|GESTIONAR_BONOS_EMPLEADO
SP_CONTAR_BONOS|GESTIONAR_BONOS_EMPLEADO
SP_REGISTRAR_BONO|GESTIONAR_BONOS_EMPLEADO
SP_PAGAR_BONO|GESTIONAR_BONOS_EMPLEADO
SP_ANULAR_BONO|GESTIONAR_BONOS_EMPLEADO
SP_LISTAR_BONOS_PENDIENTES_EMPLEADO|GESTIONAR_NOMINA
SP_GENERAR_RECIBO_EMPLEADO|GESTIONAR_NOMINA
SP_PAGAR_NOMINA_EMPLEADO|GESTIONAR_NOMINA
SP_REPORTE_NOMINA_TOTAL|GESTIONAR_SUELDOS
SP_REGISTRAR_LIQUIDACION|GESTIONAR_SUELDOS
SP_CONSULTAR_AUDITORIA_PERMISOS_PAGINADO|GESTIONAR_PERMISOS_EMPLEADO
SP_CONTAR_AUDITORIA_PERMISOS|GESTIONAR_PERMISOS_EMPLEADO
20_SP_REGISTRAR_AJUSTE_INVENTARIO|INVENTARIO_AJUSTAR
SP_CONSULTAR_INVENTARIO|CONSULTAR_PRODUCTOS
PARA_ACT_DESAC_USUARIOS|USUARIOS_ESTADO
SP_VENTAS_GARANTIZABLES|GARANTIAS_REGISTRAR
SP_CONSULTAR_PRODUCTOS_PAGINADO|CONSULTAR_PRODUCTOS
SP_CONTAR_PRODUCTOS_FILTRADOS|CONSULTAR_PRODUCTOS
SP_COMPRAS_ULTIMAS_PAGINADO|COMPRAS_VER
SP_ASIGNAR_FACTURA_COMPRA|COMPRAS_REGISTRAR
SP_ASIGNAR_FACTURA_VENTA|GESTIONAR_VENTAS
SP_CONTAR_COMPRAS|COMPRAS_VER
SP_COMPRAS_PENDIENTES_PAGINADO|COMPRAS_VER
SP_CONTAR_COMPRAS_PENDIENTES|COMPRAS_VER
SP_VENTAS_PENDIENTES_PAGINADO|GESTIONAR_VENTAS
SP_CONTAR_VENTAS_PENDIENTES|GESTIONAR_VENTAS
SP_VENTAS_BORRADOR_VIEJO|GESTIONAR_VENTAS
SP_PAGOS_ULTIMOS_PAGINADO|GESTIONAR_VENTAS
SP_CONTAR_PAGOS|GESTIONAR_VENTAS
SP_DETALLES_VENDIDOS_PAGINADO|GESTIONAR_VENTAS
SP_CONTAR_DETALLES_VENDIDOS|GESTIONAR_VENTAS
SP_HISTORIAL_VENTA_PAGINADO|CONSULTAR_HISTORIAL_VENTA
SP_CONTAR_HISTORIAL_VENTA|CONSULTAR_HISTORIAL_VENTA
PARA_ACTUALIZARDATOS_PAGINADO|GESTIONAR_PRODUCTOS
SP_CONTAR_PRODUCTOS|GESTIONAR_PRODUCTOS
SP_CONSULTAR_INVENTARIO_PAGINADO|CONSULTAR_PRODUCTOS
SP_CONTAR_INVENTARIO|CONSULTAR_PRODUCTOS
SP_REPORTE_STOCK_CRITICO_PAGINADO|CONSULTAR_PRODUCTOS
SP_CONTAR_STOCK_CRITICO|CONSULTAR_PRODUCTOS
SP_KARDEX_PAGINADO|INVENTARIO_VER
SP_CONTAR_MOVIMIENTOS|INVENTARIO_VER
# (20/12/2026, T4a) Abonos, reversos y cotizacion de cancelacion del credito.
45_SP_REGISTRAR_ABONO|CREDITO_COBRAR
45_SP_COTIZAR_CANCELACION|CREDITO_COBRAR
45_SP_REVERSAR_ABONO|CREDITO_REVERSAR
# (T1 topes-credito, S3) Tope manual del cliente: fijar o quitar exige CREDITO_POLITICAS.
45_SP_FIJAR_TOPE_CREDITO_CLIENTE|CREDITO_POLITICAS
# (T2 reglas-credito, S6) Politica y tasas desde la app: todas exigen CREDITO_POLITICAS.
45_SP_LEER_POLITICA_VIGENTE|CREDITO_POLITICAS
45_SP_LEER_BORRADOR_POLITICA|CREDITO_POLITICAS
45_SP_CREAR_BORRADOR_POLITICA|CREDITO_POLITICAS
45_SP_DESCARTAR_BORRADOR_POLITICA|CREDITO_POLITICAS
45_SP_EDITAR_BORRADOR_POLITICA|CREDITO_POLITICAS
45_SP_AGREGAR_TASA_BORRADOR|CREDITO_POLITICAS
45_SP_CAMBIAR_TASA_BORRADOR|CREDITO_POLITICAS
45_SP_BORRAR_TASA_BORRADOR|CREDITO_POLITICAS
45_SP_VALIDAR_BORRADOR_POLITICA|CREDITO_POLITICAS
45_SP_PUBLICAR_BORRADOR_POLITICA|CREDITO_POLITICAS
# (T2 promociones-credito, S1-S4, S6) Promociones desde la app: todas exigen CREDITO_POLITICAS.
45_SP_LISTAR_PROMOCIONES|CREDITO_POLITICAS
45_SP_LEER_PROMOCION|CREDITO_POLITICAS
45_SP_CREAR_PROMOCION|CREDITO_POLITICAS
45_SP_EDITAR_PROMOCION|CREDITO_POLITICAS
45_SP_CREAR_PROMOCION_V2|CREDITO_POLITICAS
45_SP_EDITAR_PROMOCION_V2|CREDITO_POLITICAS
45_SP_LISTAR_MARCAS_PROMOCION|CREDITO_POLITICAS
45_SP_AGREGAR_TASA_PROMOCION|CREDITO_POLITICAS
45_SP_CAMBIAR_TASA_PROMOCION|CREDITO_POLITICAS
45_SP_BORRAR_TASA_PROMOCION|CREDITO_POLITICAS
45_SP_VALIDAR_PROMOCION|CREDITO_POLITICAS
45_SP_ACTIVAR_PROMOCION|CREDITO_POLITICAS
45_SP_DESACTIVAR_PROMOCION|CREDITO_POLITICAS
45_SP_ACORTAR_PROMOCION|CREDITO_POLITICAS
45_SP_BORRAR_PROMOCION|CREDITO_POLITICAS
MAPEO
if [ "$mal_mapeo" -gt 0 ]; then
  echo "Mapeo rutina->permiso: $mal_mapeo rutina(s) con el permiso equivocado." >&2
  echo "  Corre: mariadb ... --database=$DB_NAME < db/mapear-permisos.sql" >&2
  exit 1
fi
# (factura de venta) La guarda de EXIGIR no la mira el mapeo de arriba: con
# EXIGIR=0 el SP acepta llamadas sin sesion. mapear-permisos.sql la deja en 0.
exigir_factura_venta=$(Q "SELECT IFNULL(EXIGIR,0) FROM PERMISO_POR_RUTINA WHERE RUTINA='SP_ASIGNAR_FACTURA_VENTA'")
if [ "$exigir_factura_venta" != "1" ]; then
  echo "GUARDA DESACTIVADA: SP_ASIGNAR_FACTURA_VENTA debe tener EXIGIR=1 (tiene '$exigir_factura_venta')." >&2
  echo "  No correr db/mapear-permisos.sql sin corregirlo: lo deja en 0." >&2
  exit 1
fi
echo "Mapeo rutina->permiso: $checkeadas rutinas verificadas; SP_ASIGNAR_FACTURA_VENTA exige GESTIONAR_VENTAS."
exit 0
