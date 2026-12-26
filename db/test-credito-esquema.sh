#!/usr/bin/env bash
# Test del esquema de credito (16/12/2026, credito C2-B; modulos/45-CREDITO.sql).
#
# Cubre (odd credito-cuotas, S6, S7, S15, S16, S17):
#   1. Las seis tablas existen y la politica base se siembra UNA vez con los
#      valores de S6; no puede haber dos politicas vigentes.
#   2. Promociones: la fecha de fin no puede ser anterior al inicio y no se
#      puede apuntar a una categoria y a un producto a la vez.
#   3. Tasas: cada fila pertenece a la politica O a una promocion; los rangos
#      son [min, max) y un trigger rechaza los que se solapan dentro de la
#      misma tabla (al insertar y al actualizar) sin cambiar nada.
#   4. Contratos, cuotas y aplicaciones: claves unicas, CHECK y triggers
#      declarados (el comportamiento con ventas reales lo cubren C3 y C4).
#   5. Permisos CREDITO_* con la matriz exacta de S16.
#
# Uso (lo corre la bateria, que carga las credenciales):
#   bash db/run-all-tests.sh --only credito-esquema
# ESCRIBE: marcadores ZZCRE y los borra al salir. Solo BALBU_TECH_TEST.
set -u

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO correr este test contra $DB_NAME. Usa BALBU_TECH_TEST." >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.." || exit 1

fallos=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fallos=$((fallos + 1)); }

Q() {
    MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 \
        -N -B --database="$DB_NAME" -e "$1" 2>&1
}

# Capture IDs in the same connection as each successful INSERT.
ID_POL=''
ID_PROMO=''
ID_POL_EXTRA=()
ID_PROMO_EXTRA=()
ID_TASAS_EXTRA=()
IFS= read -r marcador < /proc/sys/kernel/random/uuid || exit 1
marcador=${marcador//-/}
limpiar() {
    local id
    for id in "${ID_TASAS_EXTRA[@]}"; do
        Q "DELETE FROM TASAS_CREDITO WHERE ID_TASA = $id;" >/dev/null
    done
    for id in "$ID_PROMO" "${ID_PROMO_EXTRA[@]}"; do
        [[ $id =~ ^[0-9]+$ ]] || continue
        Q "DELETE FROM TASAS_CREDITO WHERE ID_PROMOCION = $id;" >/dev/null
        Q "DELETE FROM PROMOCIONES_CREDITO WHERE ID_PROMOCION = $id;" >/dev/null
    done
    for id in "$ID_POL" "${ID_POL_EXTRA[@]}"; do
        [[ $id =~ ^[0-9]+$ ]] || continue
        Q "DELETE FROM TASAS_CREDITO WHERE ID_POLITICA = $id;" >/dev/null
        Q "DELETE FROM POLITICAS_CREDITO WHERE ID_POLITICA = $id;" >/dev/null
    done
}
trap limpiar EXIT

igual() { # obtenido esperado descripcion
    if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3 (obtenido: $1; esperado: $2)"; fi
}

# espera_error <sql> <texto esperado> <consulta de conteo> <descripcion>
espera_error() {
    local antes salida despues
    antes=$(Q "$3")
    # Record an unexpectedly successful negative INSERT for cleanup.
    salida=$(Q "$1 SELECT LAST_INSERT_ID();")
    if [[ $salida =~ ^[0-9]+$ ]] && [ "$salida" != 0 ]; then
        case "$1" in
            *"INSERT INTO POLITICAS_CREDITO"*) ID_POL_EXTRA+=("$salida") ;;
            *"INSERT INTO PROMOCIONES_CREDITO"*) ID_PROMO_EXTRA+=("$salida") ;;
            *"INSERT INTO TASAS_CREDITO"*) ID_TASAS_EXTRA+=("$salida") ;;
        esac
    fi
    despues=$(Q "$3")
    if printf '%s' "$salida" | grep -qF "$2" && [ "$antes" = "$despues" ]; then
        ok "$4"
    else
        fallo "$4 (salida: $salida; conteo $antes -> $despues)"
    fi
}

# 1. Tablas y politica base.
for t in POLITICAS_CREDITO PROMOCIONES_CREDITO TASAS_CREDITO FINANCIAMIENTOS FINANCIAMIENTO_LINEAS \
         AUTORIZACIONES_CREDITO CUOTAS APLICACIONES_PAGO; do
    n=$(Q "SELECT COUNT(*) FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$t' AND ENGINE = 'InnoDB';")
    igual "$n" "1" "tabla $t existe (InnoDB)"
done
base=$(Q "SELECT CONCAT_WS('|', INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE,
                          DIAS_GRACIA, REQUIERE_APROBACION, MONTO_APROBACION, BLOQUEAR_SI_VENCIDO, VIGENTE)
            FROM POLITICAS_CREDITO WHERE VIGENTE = 1;")
igual "$base" "20.00|12|100000.00|5|1|70000.00|1|1" "S6/S18 politica base: 20%, 12 meses, RD\$100,000, 5 dias, aprobacion sobre 70,000"
igual "$(Q "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE NOMBRE = 'POLITICA BASE';")" "1" \
    "S6 la politica base se siembra una sola vez"
# Rate fixtures use a historical policy, never the active business policy.

# S29: los valores por defecto pertenecen al esquema, no a una politica editada.
igual "$(Q "SELECT COUNT(*) FROM information_schema.COLUMNS
             WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'POLITICAS_CREDITO'
               AND COLUMN_NAME = 'INCREMENTO_TASA_PUNTOS' AND DATA_TYPE = 'decimal'
               AND NUMERIC_SCALE = 6 AND CAST(COLUMN_DEFAULT AS DECIMAL(9,6)) = 1.000000;")" "1" \
    "S29 incremento configurable de un punto por defecto"
igual "$(Q "SELECT COUNT(*) FROM information_schema.COLUMNS
             WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'POLITICAS_CREDITO'
               AND COLUMN_NAME = 'INCREMENTO_TASA_MESES' AND DATA_TYPE IN ('int', 'smallint', 'tinyint')
               AND CAST(COLUMN_DEFAULT AS UNSIGNED) = 3;")" "1" \
    "S29 tramo configurable de tres meses por defecto"
igual "$(Q "SELECT COUNT(*) FROM information_schema.ROUTINES
             WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_TYPE = 'PROCEDURE'
               AND ROUTINE_NAME = '45_SP_MONTO_MAXIMO_FIAR';")" "1" \
    "S27 existe el procedimiento publico de monto maximo"

CUENTA_POL="SELECT COUNT(*) FROM POLITICAS_CREDITO;"
espera_error "INSERT INTO POLITICAS_CREDITO (NOMBRE, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO, VIGENTE, ESTADO)
              VALUES ('ZZCRE $marcador DOBLE', 10, 6, 5000, 5000, 5000, 5000, 1, 'VIGENTE');" \
    "UQ_POLITICA_VIGENTE" "$CUENTA_POL" "S17 no puede haber dos politicas vigentes"
espera_error "INSERT INTO POLITICAS_CREDITO (NOMBRE, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO, VIGENTE)
              VALUES ('ZZCRE $marcador PCT', 120, 6, 5000, 5000, 5000, 5000, NULL);" \
    "CK_POLITICA_INICIAL" "$CUENTA_POL" "S17 la inicial minima no pasa de 100%"
ID_POL=$(Q "INSERT INTO POLITICAS_CREDITO (NOMBRE, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE, TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO, VIGENTE)
            VALUES ('ZZCRE $marcador HISTORICA', 25, 6, 5000, 5000, 5000, 5000, NULL); SELECT LAST_INSERT_ID();")
[[ $ID_POL =~ ^[0-9]+$ ]] && [ "$ID_POL" != 0 ] || { fallo "no se pudo crear la politica historica"; ID_POL=''; exit 1; }
igual "$(Q "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE ID_POLITICA = $ID_POL;")" "1" \
    "S17 una version no vigente (VIGENTE NULL) convive con la vigente"

# 2. Promociones.
CUENTA_PROMO="SELECT COUNT(*) FROM PROMOCIONES_CREDITO;"
espera_error "INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT)
              VALUES ('ZZCRE $marcador AL REVES', '2026-12-31', '2026-12-01', 10);" \
    "CK_PROMOCION_FECHAS" "$CUENTA_PROMO" "S7 la promocion no puede terminar antes de empezar"
cat_id=$(Q "SELECT MIN(ID_CATEGORIA) FROM CATEGORIAS;")
prod_id=$(Q "SELECT MIN(ID_PRODUCTO) FROM PRODUCTOS;")
espera_error "INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT, ID_CATEGORIA, ID_PRODUCTO)
              VALUES ('ZZCRE $marcador DOBLE ALCANCE', '2026-12-01', '2026-12-31', 10, 1, 1);" \
    "CK_PROMOCION_ALCANCE" "$CUENTA_PROMO" "S7 una promocion no apunta a categoria y producto a la vez"
ID_PROMO=$(Q "INSERT INTO PROMOCIONES_CREDITO (NOMBRE, FECHA_INICIO, FECHA_FIN, INICIAL_MINIMA_PCT)
   VALUES ('ZZCRE $marcador NAVIDAD', '2026-12-01', '2026-12-31', 10); SELECT LAST_INSERT_ID();")
if [[ $ID_PROMO =~ ^[0-9]+$ ]] && [ "$ID_PROMO" != 0 ]; then
    ok "S7 promocion de Navidad con 10% de inicial"
else
    fallo "no se pudo crear la promocion"
    ID_PROMO=''
    exit 1
fi
: "${cat_id:=}" "${prod_id:=}"

# 3. Tasas: rangos [min, max) y solapes.
CUENTA_TASAS="SELECT COUNT(*) FROM TASAS_CREDITO;"
fila() { # dueno(POL|PROMO) plazo_min plazo_max inicial_min inicial_max
    local pol="NULL" promo="NULL"
    [ "$1" = "POL" ] && pol="$ID_POL"
    [ "$1" = "PROMO" ] && promo="$ID_PROMO"
    echo "INSERT INTO TASAS_CREDITO (ID_POLITICA, ID_PROMOCION, PLAZO_MIN_MESES, PLAZO_MAX_MESES,
                                     INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
          VALUES ($pol, $promo, $2, $3, $4, $5, 77.123456);"
}
SOLAPE="ERROR: EL RANGO DE PLAZO E INICIAL SE SOLAPA CON OTRA FILA DE LA MISMA TABLA DE TASAS."

salida=$(Q "$(fila POL 1 4 20 30)")
igual "$salida" "" "S15 alta de fila [1,4) x [20,30)"
salida=$(Q "$(fila POL 4 7 20 30)")
igual "$salida" "" "S15 fila contigua [4,7) x [20,30) no se solapa (superior excluido)"
salida=$(Q "$(fila POL 1 4 30 NULL)")
igual "$salida" "" "S15 fila [1,4) x [30,sin tope) contigua en inicial"
espera_error "$(fila POL 3 5 25 26)" "$SOLAPE" "$CUENTA_TASAS" "S15 rechaza un rango que se solapa"
espera_error "$(fila POL 6 NULL 10 21)" "$SOLAPE" "$CUENTA_TASAS" "S15 rechaza un solape con plazo sin tope"
salida=$(Q "$(fila PROMO 1 4 10 30)")
igual "$salida" "" "S15 la promocion tiene su propia tabla (mismo rango, otra tabla)"
espera_error "$(fila PROMO 2 3 15 16)" "$SOLAPE" "$CUENTA_TASAS" "S15 tambien rechaza solapes dentro de la tabla de la promocion"
espera_error "$(fila NONE 1 4 20 30)" "CK_TASA_DUENO" "$CUENTA_TASAS" "S15 una fila sin politica ni promocion se rechaza"
espera_error "INSERT INTO TASAS_CREDITO (ID_POLITICA, ID_PROMOCION, PLAZO_MIN_MESES, PLAZO_MAX_MESES, INICIAL_MIN_PCT, INICIAL_MAX_PCT, TASA_ANUAL)
              VALUES ($ID_POL, $ID_PROMO, 20, 24, 20, 30, 77.123456);" \
    "CK_TASA_DUENO" "$CUENTA_TASAS" "S15 una fila no puede ser de la politica y de la promocion"
espera_error "$(fila POL 9 9 20 30)" "CK_TASA_PLAZO" "$CUENTA_TASAS" "S15 plazo maximo tiene que ser mayor que el minimo"
espera_error "$(fila POL 9 12 40 40)" "CK_TASA_INICIAL" "$CUENTA_TASAS" "S15 inicial maxima tiene que ser mayor que la minima"

id_47=$(Q "SELECT ID_TASA FROM TASAS_CREDITO WHERE ID_POLITICA = $ID_POL AND PLAZO_MIN_MESES = 4 AND TASA_ANUAL = 77.123456;")
salida=$(Q "UPDATE TASAS_CREDITO SET PLAZO_MIN_MESES = 3 WHERE ID_TASA = $id_47;")
rango=$(Q "SELECT PLAZO_MIN_MESES FROM TASAS_CREDITO WHERE ID_TASA = $id_47;")
if printf '%s' "$salida" | grep -qF "$SOLAPE" && [ "$rango" = "4" ]; then
    ok "S15 el trigger tambien frena un UPDATE que genera solape"
else
    fallo "UPDATE con solape (salida: $salida; plazo_min: $rango)"
fi
salida=$(Q "UPDATE TASAS_CREDITO SET TASA_ANUAL = 77.123456, PLAZO_MAX_MESES = 8 WHERE ID_TASA = $id_47;")
igual "$salida$(Q "SELECT PLAZO_MAX_MESES FROM TASAS_CREDITO WHERE ID_TASA = $id_47;")" "8" \
    "S15 actualizar una fila sin solape (no choca consigo misma)"

# 4. Contratos, cuotas y aplicaciones (estructura).
idx() { # tabla indice -> "1" si es UNIQUE con esas columnas
    Q "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX)
         FROM information_schema.STATISTICS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$1' AND INDEX_NAME = '$2' AND NON_UNIQUE = 0;"
}
igual "$(idx FINANCIAMIENTOS UQ_FINANCIAMIENTO_VENTA)" "ID_VENTA" "S17 una venta tiene un solo contrato"
igual "$(idx CUOTAS UQ_CUOTA_NUMERO)" "ID_FINANCIAMIENTO,NUMERO" "S17 UNIQUE(financiamiento, numero) en CUOTAS"
igual "$(idx APLICACIONES_PAGO UQ_APLICACION_PAGO_CUOTA)" "ID_PAGO,ID_CUOTA" "S17 un pago se aplica una vez por cuota"
igual "$(idx FINANCIAMIENTO_LINEAS UQ_FINANCIAMIENTO_LINEA_DETALLE)" "ID_DETALLE_VENTA" "S19 cada linea de venta entra en un solo contrato"
igual "$(idx AUTORIZACIONES_CREDITO UQ_AUTORIZACION_FINANCIAMIENTO)" "ID_FINANCIAMIENTO" "S18 una autorizacion aprueba un solo contrato"
ck() { Q "SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS
          WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = '$1'
            AND CONSTRAINT_NAME = '$2' AND CONSTRAINT_TYPE = 'CHECK';"; }
igual "$(ck FINANCIAMIENTOS CK_FINANCIAMIENTO_CAPITAL)" "1" "S17 CHECK capital = precio - inicial"
igual "$(ck FINANCIAMIENTOS CK_FINANCIAMIENTO_CONDICIONES)" "1" "S17 condiciones aceptadas guardadas como JSON valido"
igual "$(ck APLICACIONES_PAGO CK_APLICACION_MONTO)" "1" "S17 una aplicacion mueve algo de dinero"
regla=$(Q "SELECT DELETE_RULE FROM information_schema.REFERENTIAL_CONSTRAINTS
            WHERE CONSTRAINT_SCHEMA = DATABASE() AND CONSTRAINT_NAME = 'FK_APLICACION_PAGO';")
igual "$regla" "RESTRICT" "S10 borrar un pago aplicado a cuotas queda bloqueado (reverso en C4)"
trg=$(Q "SELECT GROUP_CONCAT(TRIGGER_NAME ORDER BY TRIGGER_NAME) FROM information_schema.TRIGGERS
          WHERE TRIGGER_SCHEMA = DATABASE() AND EVENT_OBJECT_TABLE IN ('TASAS_CREDITO', 'APLICACIONES_PAGO');")
igual "$trg" "TR_APLICACION_VALIDAR,TR_TASA_SIN_SOLAPE_INS,TR_TASA_SIN_SOLAPE_UPD" \
    "S17 triggers de solape y de aplicacion declarados"
saldo=$(Q "SELECT COUNT(*) FROM information_schema.COLUMNS
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('FINANCIAMIENTOS', 'CUOTAS')
              AND COLUMN_NAME LIKE '%SALDO%';")
igual "$saldo" "0" "S17 el saldo no se guarda en ninguna columna (se calcula)"

# 5. Permisos (matriz de S16).
matriz=$(Q "SELECT GROUP_CONCAT(CONCAT(P.NOMBRE_PERMISO, ':', RP.ROL_NOMBRE)
                                ORDER BY P.NOMBRE_PERMISO, RP.ROL_NOMBRE SEPARATOR ' ')
              FROM PERMISOS P JOIN ROL_PERMISO RP ON RP.ID_PERMISO = P.ID_PERMISO
             WHERE P.NOMBRE_PERMISO LIKE 'CREDITO\\_%';")
esperada="CREDITO_APROBAR:ADMIN CREDITO_APROBAR:GERENTE CREDITO_APROBAR:SUBGERENTE"
esperada+=" CREDITO_COBRAR:ADMIN CREDITO_COBRAR:GERENTE CREDITO_COBRAR:SUBGERENTE CREDITO_COBRAR:VENDEDOR"
esperada+=" CREDITO_POLITICAS:ADMIN CREDITO_POLITICAS:GERENTE"
esperada+=" CREDITO_REVERSAR:ADMIN CREDITO_REVERSAR:GERENTE"
esperada+=" CREDITO_VENDER:ADMIN CREDITO_VENDER:GERENTE CREDITO_VENDER:SUBGERENTE CREDITO_VENDER:VENDEDOR"
esperada+=" CREDITO_VER:ADMIN CREDITO_VER:CONTABILIDAD CREDITO_VER:GERENTE CREDITO_VER:SUBGERENTE CREDITO_VER:VENDEDOR"
igual "$matriz" "$esperada" "S16 matriz de permisos de credito exacta"

# 6. Promociones desde la app (odd promociones-credito, S5, S6): auditoria y permisos.
igual "$(Q "SELECT COUNT(*) FROM information_schema.COLUMNS
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO'
              AND COLUMN_NAME IN ('ID_EMPLEADO_CREA', 'FECHA_CREACION', 'ID_EMPLEADO_ESTADO', 'FECHA_ESTADO', 'FECHA_ULTIMO_CAMBIO');")" "5" \
    "S6 promociones: alta, activacion y ultimo cambio guardan empleado y fecha"
igual "$(Q "SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS
            WHERE CONSTRAINT_SCHEMA = DATABASE() AND CONSTRAINT_NAME = 'FK_PROMOCION_ESTADO_EMPLEADO'
              AND REFERENCED_TABLE_NAME = 'EMPLEADOS';")" "1" "S6 quien activo o desactivo es un empleado valido"
igual "$(Q "SELECT COUNT(*) FROM PERMISO_POR_RUTINA
            WHERE PERMISO = 'CREDITO_POLITICAS' AND EXIGIR = 1 AND RUTINA LIKE '45\\_SP\\_%PROMOCION%';")" "12" \
    "S5 los 12 procedimientos publicos de promociones exigen CREDITO_POLITICAS"
igual "$(Q "SELECT COUNT(*) FROM PERMISO_POR_RUTINA
            WHERE PERMISO = 'CREDITO_POLITICAS' AND EXIGIR = 0 AND RUTINA IN ('45_SP_VALIDAR_DATOS_PROMOCION',
            '45_SP_PUEDE_CAMBIAR_PROMOCION', '45_SP_CALCULAR_CHOQUES_PROMOCION');")" "3" \
    "S5 los internos de promociones no exigen (la puerta que los llama ya exigio)"

echo
if [ "$fallos" -eq 0 ]; then
    echo "Resultado: todo OK"
    exit 0
fi
echo "Resultado: $fallos fallo(s)"
exit 1
