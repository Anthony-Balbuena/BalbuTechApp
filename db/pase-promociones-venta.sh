#!/usr/bin/env bash
# Pase protegido de las migraciones T1–T3 de promociones de venta.
# Produccion: bash db/pase-promociones-venta.sh
# Ensayo permitido solo en BALBU_TECH_TEST_LAB: PASE_ENSAYO=1, puerto 3310.
set -Eeuo pipefail
umask 077

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH}"
DB_ADMIN_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_APP_USER="balbu_app"
GRANTS_VIA="${GRANTS_VIA:-sudo}"
PASE_ENSAYO="${PASE_ENSAYO:-0}"
LAB_DIR="${HOME:-.}/.local/share/balbutech-lab"
LAB_ROOT_SOCKET="$LAB_DIR/run/mariadb.sock"
LAB_DATA_DIR="$LAB_DIR/data"
PASE_DIR="${HOME:-.}/pase-promociones-venta-$(date +%Y%m%d-%H%M%S)-$$"
LOG="$PASE_DIR/pase.log"
MIG_DIR="db/migraciones"
MIGRACIONES=(
  2027-01-08-promocion-descuento.sql
  2027-01-09-venta-promocion.sql
  2027-01-10-promos-venta-carrito.sql
)
GUARDAS_T1_T3=(
  45_SP_VALIDAR_DESCUENTO_PROMOCION
  45_SP_CREAR_PROMOCION_INTERNA
  45_SP_EDITAR_PROMOCION_INTERNA
  45_SP_CREAR_PROMOCION_V2
  45_SP_EDITAR_PROMOCION_V2
  45_SP_CREAR_PROMOCION_V3
  45_SP_EDITAR_PROMOCION_V3
  45_SP_CREAR_PROMOCION
  45_SP_EDITAR_PROMOCION
  45_SP_LISTAR_PROMOCIONES
  45_SP_LEER_PROMOCION
  SP_AGREGAR_DETALLE_VENTA_INTERNA
  SP_AGREGAR_DETALLE_VENTA
  SP_AGREGAR_DETALLE_VENTA_PROMO
  SP_REGISTRAR_DEVOLUCION
  45_SP_PUEDE_CAMBIAR_PROMOCION
  45_SP_LISTAR_PROMOS_VENTA_PRODUCTO
)
GUARDAS_T1_T3_FUTURAS=(
  45_SP_VALIDAR_DESCUENTO_PROMOCION
  45_SP_CREAR_PROMOCION_V3
  45_SP_EDITAR_PROMOCION_V3
  SP_AGREGAR_DETALLE_VENTA_INTERNA
  SP_AGREGAR_DETALLE_VENTA_PROMO
  45_SP_LISTAR_PROMOS_VENTA_PRODUCTO
)

PENDIENTE='0|0|0|0|0|0|0|0|0|0'
APLICADO='2|1|3|3|2|1|1|2|2|1'
CAMBIOS_INICIADOS=0
RESPALDO=""
PROMOS_ANTES=""
DETALLES_ANTES=""

log() {
  local linea
  linea="$(date '+%H:%M:%S') $*"
  printf '%s\n' "$linea"
  if [ -d "$PASE_DIR" ]; then printf '%s\n' "$linea" >> "$LOG"; fi
}

fallo() {
  log "ERROR: $*"
  if [ "$CAMBIOS_INICIADOS" = 1 ]; then
    log "La base pudo quedar parcialmente modificada. No vuelvas a ejecutar el pase ni hagas rollback/drop automático."
    log "Dejá la app cerrada; preservá respaldo y logs para que el dueño evalúe la recuperación."
    [ -z "$RESPALDO" ] || log "Respaldo: $RESPALDO"
  else
    log "Se detuvo antes de iniciar cambios en la base."
  fi
  log "Log: $LOG"
  exit 1
}
trap 'fallo "interrumpido por el usuario o por una señal"' INT TERM HUP

sqla() {
  mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" \
    --default-character-set=utf8mb4 -N -B "$DB_NAME" -e "$1"
}

root_sql() {
  if [ "$GRANTS_VIA" = sudo ]; then
    sudo mariadb -N -B -e "$1"
  else
    MYSQL_PWD="$DB_ROOT_PASSWORD" mariadb --no-defaults --protocol=socket \
      --socket="$LAB_ROOT_SOCKET" -u root -N -B -e "$1"
  fi
}

root_file() {
  local file=$1
  if [ "$GRANTS_VIA" = sudo ]; then
    sed "s/BALBU_TECH/$DB_NAME/g" "$file" | sudo mariadb --default-character-set=utf8mb4
  else
    sed "s/BALBU_TECH/$DB_NAME/g" "$file" | \
      MYSQL_PWD="$DB_ROOT_PASSWORD" mariadb --no-defaults --protocol=socket \
        --socket="$LAB_ROOT_SOCKET" -u root --default-character-set=utf8mb4
  fi
}

estado_esquema() {
  sqla "SELECT CONCAT(
    (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='PROMOCIONES_CREDITO' AND COLUMN_NAME IN ('TIPO_DESCUENTO','VALOR_DESCUENTO')), '|',
    (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='PROMOCIONES_CREDITO' AND CONSTRAINT_NAME='CK_PROMOCION_DESCUENTO'), '|',
    (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ('45_SP_VALIDAR_DESCUENTO_PROMOCION','45_SP_CREAR_PROMOCION_V3','45_SP_EDITAR_PROMOCION_V3')), '|',
    (SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE RUTINA IN ('45_SP_CREAR_PROMOCION_V3','45_SP_EDITAR_PROMOCION_V3','45_SP_VALIDAR_DESCUENTO_PROMOCION')), '|',
    (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='DETALLES_VENTA' AND COLUMN_NAME IN ('DESCUENTO_UNITARIO','ID_PROMOCION')), '|',
    (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='DETALLES_VENTA' AND CONSTRAINT_NAME='CK_DETALLE_DESCUENTO_UNITARIO'), '|',
    (SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND CONSTRAINT_NAME='FK_DETALLE_VENTA_PROMOCION'), '|',
    (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ('SP_AGREGAR_DETALLE_VENTA_INTERNA','SP_AGREGAR_DETALLE_VENTA_PROMO')), '|',
    (SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE RUTINA IN ('SP_AGREGAR_DETALLE_VENTA_INTERNA','SP_AGREGAR_DETALLE_VENTA_PROMO')), '|',
    (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME='45_SP_LISTAR_PROMOS_VENTA_PRODUCTO'))"
}

estado_grants() {
  root_sql "SELECT COUNT(*) FROM mysql.procs_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME' AND Host IN ('localhost','%') AND Routine_type='PROCEDURE' AND Proc_priv LIKE '%Execute%' AND Routine_name IN ('45_SP_CREAR_PROMOCION_V3','45_SP_EDITAR_PROMOCION_V3','SP_AGREGAR_DETALLE_VENTA_PROMO','45_SP_LISTAR_PROMOS_VENTA_PRODUCTO')"
}

guardas_t1_t3_csv() {
  local IFS=,
  printf '%s' "${GUARDAS_T1_T3[*]}"
}

guardas_t1_t3_futuras_csv() {
  local IFS=,
  printf '%s' "${GUARDAS_T1_T3_FUTURAS[*]}"
}

guardas_t1_t3_sql() {
  local rutina
  local -a valores=()
  for rutina in "${GUARDAS_T1_T3[@]}"; do valores+=("'$rutina'"); done
  local IFS=,
  printf '%s' "${valores[*]}"
}

alcance_guardas() {
  local rutinas_sql
  rutinas_sql=$(guardas_t1_t3_sql)
  sqla "SELECT CONCAT(
    (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME NOT IN ('SP_EXIGIR_PERMISO','SP_LOGIN_PARAMETROS','SP_LOGIN_AUTENTICAR','SP_CERRAR_SESION_SERVIDOR','SP_REGISTRAR_ACCESO','SP_ESTADO_BLOQUEO_LOGIN','SP_MOVER_STOCK') AND LOCATE('SP_EXIGIR_PERMISO(', COALESCE(ROUTINE_DEFINITION,''))=0), '|',
    (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ($rutinas_sql) AND LOCATE('SP_EXIGIR_PERMISO(', COALESCE(ROUTINE_DEFINITION,''))=0))"
}

huella_detalles() {
  sqla "SELECT CONCAT(COUNT(*), '|', COALESCE(SUM(ROUND(SUBTOTAL, 2)), 0), '|',
      COALESCE(SUM(ROUND(MONTO_ITBIS, 2)), 0), '|', COALESCE(SUM(ROUND(MONTO_GANANCIA, 2)), 0))
      FROM DETALLES_VENTA"
}

validar_parametros() {
  [ "$PASE_ENSAYO" = 0 ] || [ "$PASE_ENSAYO" = 1 ] || fallo "PASE_ENSAYO debe ser 0 o 1"
  if [ "$PASE_ENSAYO" = 1 ]; then
    [ "$DB_HOST" = 127.0.0.1 ] && [ "$DB_PORT" = 3310 ] && [ "$DB_NAME" = BALBU_TECH_TEST_LAB ] \
      || fallo "ensayo requiere 127.0.0.1:3310/BALBU_TECH_TEST_LAB"
  else
    [ "$DB_HOST" = 127.0.0.1 ] && [ "$DB_PORT" = 3306 ] && [ "$DB_NAME" = BALBU_TECH ] \
      || fallo "produccion requiere 127.0.0.1:3306/BALBU_TECH; para laboratorio usa PASE_ENSAYO=1"
    [ "$GRANTS_VIA" = sudo ] || fallo "produccion requiere GRANTS_VIA=sudo"
  fi
  [ "$GRANTS_VIA" = sudo ] || [ "$GRANTS_VIA" = clave ] || fallo "GRANTS_VIA debe ser sudo o clave"
  if [ "$GRANTS_VIA" = clave ]; then
    [ "$PASE_ENSAYO" = 1 ] || fallo "GRANTS_VIA=clave solo se permite en el laboratorio"
    [ -n "${DB_ROOT_PASSWORD:-}" ] || fallo "GRANTS_VIA=clave necesita DB_ROOT_PASSWORD"
    [ -S "$LAB_ROOT_SOCKET" ] || fallo "no existe el socket local del laboratorio: $LAB_ROOT_SOCKET"
  fi
  for tool in mariadb mariadb-dump python3 sed; do
    command -v "$tool" >/dev/null || fallo "falta el programa '$tool'"
  done
  if [ "$GRANTS_VIA" = sudo ]; then command -v sudo >/dev/null || fallo "falta sudo"; fi
  [ -f db/injectar-guardas.py ] || fallo "falta db/injectar-guardas.py"
  local migration
  for migration in "${MIGRACIONES[@]}"; do
    [ -f "$MIG_DIR/$migration" ] || fallo "falta $MIG_DIR/$migration"
    [ -f "$MIG_DIR/${migration%.sql}-grants.sql" ] || fallo "falta $MIG_DIR/${migration%.sql}-grants.sql"
  done
  mkdir -m 700 "$PASE_DIR" || fallo "no se pudo crear el directorio privado $PASE_DIR"
}

confirmar_app_cerrada() {
  local respuesta
  if [ -t 0 ]; then
    read -r -p "Confirmo app CERRADA en TODAS las PC (escribí SI): " respuesta || respuesta=""
    [ "$respuesta" = SI ] || fallo "la app no fue confirmada como cerrada"
  else
    [ "${PASE_APP_CERRADA:-}" = SI ] || fallo "sin terminal hace falta PASE_APP_CERRADA=SI"
  fi
}

preflight() {
  local usuario existe privilegios esquema grants cuentas abiertos alcance guardas_totales guardas_lote
  log "PREFLIGHT sin cambios: $DB_NAME en $DB_HOST:$DB_PORT (ensayo=$PASE_ENSAYO)"
  usuario=$(sqla "SELECT CURRENT_USER()" 2>"$PASE_DIR/pf-conexion.err") \
    || fallo "no conecta como $DB_ADMIN_USER: $(head -c 240 "$PASE_DIR/pf-conexion.err")"
  log "Conexión de administración OK: $usuario"
  existe=$(sqla "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$DB_NAME'") \
    || fallo "no se pudo consultar el esquema $DB_NAME"
  [ "$existe" = 1 ] || fallo "no existe la base $DB_NAME"
  privilegios=$(sqla "SHOW GRANTS FOR CURRENT_USER()") || fallo "no se pudieron leer los grants de $DB_ADMIN_USER"
  if ! grep -Fq "ALL PRIVILEGES ON \`$DB_NAME\`.*" <<< "$privilegios" \
      && ! grep -Fq "ALL PRIVILEGES ON *.*" <<< "$privilegios"; then
    fallo "$DB_ADMIN_USER necesita ALL PRIVILEGES sobre $DB_NAME"
  fi
  log "Privilegios DDL/rutinas: OK"

  if [ "$GRANTS_VIA" = clave ]; then
    local root_target expected_root_target
    root_target=$(root_sql "SELECT CONCAT(@@port,'|',TRIM(TRAILING '/' FROM @@datadir))") \
      || fallo "no se pudo autenticar root por el socket del laboratorio"
    expected_root_target="3310|$LAB_DATA_DIR"
    [ "$root_target" = "$expected_root_target" ] \
      || fallo "socket root no corresponde al laboratorio (target=$root_target)"
    log "Root conectado al servidor del laboratorio por socket: OK"
  fi

  esquema=$(estado_esquema) || fallo "no se pudo leer el estado de las migraciones"
  grants=$(estado_grants) || fallo "no se pudo leer el estado de los grants de balbu_app"
  if [ "$esquema" = "$APLICADO" ] && [ "$grants" = 8 ]; then
    fallo "las migraciones y grants YA ESTAN APLICADAS ($esquema; grants=$grants): no se repite"
  fi
  if [ "$esquema" != "$PENDIENTE" ] || [ "$grants" != 0 ]; then
    fallo "estado a medias (esquema=$esquema; grants=$grants): no se modifica; revisar la base antes de seguir"
  fi
  log "Migraciones T1–T3 y grants: pendientes y completos como lote"

  cuentas=$(root_sql "SELECT COUNT(*) FROM mysql.user WHERE User='$DB_APP_USER' AND Host IN ('localhost','%')") \
    || fallo "no se pudo verificar las cuentas $DB_APP_USER con privilegios de root"
  [ "$cuentas" = 2 ] || fallo "se requieren las cuentas $DB_APP_USER@localhost y $DB_APP_USER@% (hay $cuentas)"
  abiertos=$(sqla "SELECT COUNT(*) FROM TURNO_CAJA WHERE ESTADO='ABIERTO'") || fallo "no se pudo consultar TURNO_CAJA"
  [ "$abiertos" = 0 ] || fallo "hay $abiertos turno(s) de caja ABIERTO: cerrá caja en todas las PC"
  log "Cuentas de app y turnos de caja: OK"
  alcance=$(alcance_guardas) || fallo "no se pudo comprobar el alcance de injectar-guardas"
  IFS='|' read -r guardas_totales guardas_lote <<< "$alcance"
  [[ "$guardas_totales" =~ ^[0-9]+$ && "$guardas_lote" =~ ^[0-9]+$ ]] || fallo "resultado inválido al comprobar el alcance de injectar-guardas"
  [ "$guardas_totales" -ge "$guardas_lote" ] || fallo "conteo inconsistente al comprobar el alcance de injectar-guardas"
  log "injectar-guardas: alcance limitado al lote T1–T3 (sin guarda=$guardas_lote; fuera del lote=$((guardas_totales - guardas_lote)))"

  mariadb-dump -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --single-transaction \
    --routines --triggers --events --no-data --default-character-set=utf8mb4 \
    "$DB_NAME" > "$PASE_DIR/pf-dump.sql" 2>"$PASE_DIR/pf-dump.err" \
    || fallo "mariadb-dump de prueba falló: $(head -c 240 "$PASE_DIR/pf-dump.err")"
  [[ "$(tail -n 1 "$PASE_DIR/pf-dump.sql")" == "-- Dump completed"* ]] \
    || fallo "el dump de prueba no terminó correctamente"
  rm -f "$PASE_DIR/pf-dump.sql"
  log "mariadb-dump de prueba sin datos: OK"

  DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_ADMIN_USER="$DB_ADMIN_USER" \
    DB_ADMIN_PASSWORD="$DB_ADMIN_PASSWORD" python3 db/injectar-guardas.py "$DB_NAME" \
    --solo-rutinas "$(guardas_t1_t3_csv)" \
    --rutinas-futuras "$(guardas_t1_t3_futuras_csv)" \
    > "$PASE_DIR/pf-guardas.log" 2>&1 || fallo "injectar-guardas.py en modo informe falló; ver $PASE_DIR/pf-guardas.log"
  log "injectar-guardas.py en modo informe: OK"
  confirmar_app_cerrada
  log "PREFLIGHT OK: nada cambió"
}

aplicar_migracion() {
  local migration=$1
  mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" \
    --default-character-set=utf8mb4 "$DB_NAME" < "$MIG_DIR/$migration"
}

aplicar_grants() {
  local migration=$1
  root_file "$MIG_DIR/${migration%.sql}-grants.sql"
}

verificar_final() {
  local esquema grants guardas permisos promos detalles
  esquema=$(estado_esquema) || return 1
  [ "$esquema" = "$APLICADO" ] || { echo "estado final de esquema inesperado: $esquema"; return 1; }
  grants=$(estado_grants) || return 1
  [ "$grants" = 8 ] || { echo "EXECUTE de balbu_app en rutinas públicas nuevas: $grants de 8"; return 1; }
  local rutinas_sql
  rutinas_sql=$(guardas_t1_t3_sql)
  guardas=$(sqla "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ($rutinas_sql) AND LOCATE('SP_EXIGIR_PERMISO(', ROUTINE_DEFINITION) > 0") || return 1
  [ "$guardas" = 17 ] || { echo "guardas SP_EXIGIR_PERMISO en rutinas modificadas: $guardas de 17"; return 1; }
  permisos=$(sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE RUTINA IN ('45_SP_CREAR_PROMOCION_V3','45_SP_EDITAR_PROMOCION_V3') AND PERMISO='CREDITO_POLITICAS' AND EXIGIR=1), '|',
      (SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE RUTINA='45_SP_VALIDAR_DESCUENTO_PROMOCION' AND PERMISO='CREDITO_POLITICAS' AND EXIGIR=0), '|',
      (SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE RUTINA IN ('SP_AGREGAR_DETALLE_VENTA_INTERNA','SP_AGREGAR_DETALLE_VENTA_PROMO'))) ") || return 1
  [ "$permisos" = '2|1|2' ] || { echo "mapa de permisos de rutinas nuevas inesperado: $permisos"; return 1; }
  promos=$(sqla "SELECT COUNT(*) FROM PROMOCIONES_CREDITO") || return 1
  [ "$promos" = "$PROMOS_ANTES" ] || { echo "cambió la cantidad de promociones existentes: $PROMOS_ANTES -> $promos"; return 1; }
  local legacy
  legacy=$(sqla "SELECT COUNT(*) FROM PROMOCIONES_CREDITO WHERE TIPO_DESCUENTO='NINGUNO' AND VALOR_DESCUENTO IS NULL") || return 1
  [ "$legacy" = "$PROMOS_ANTES" ] || { echo "promociones existentes no conservaron el valor por defecto NINGUNO: $legacy de $PROMOS_ANTES"; return 1; }
  detalles=$(huella_detalles) || return 1
  [ "$detalles" = "$DETALLES_ANTES" ] || { echo "cambiaron importes de líneas de venta: antes=$DETALLES_ANTES después=$detalles"; return 1; }
  echo "estado T1–T3=$esquema; grants públicos=$grants/8; guardas=$guardas/17; permisos=$permisos"
  echo "promociones existentes=$promos sin cambios; importes/cantidad de líneas=$detalles sin cambios"
}

main() {
  local migration guardas_scope guardas_totales guardas_lote
  validar_parametros
  log "PASE PROMOCIONES-VENTA de $DB_NAME en $DB_HOST:$DB_PORT"
  if [ -z "${DB_ADMIN_PASSWORD:-}" ]; then
    [ -t 0 ] || fallo "falta DB_ADMIN_PASSWORD y no hay terminal para pedirla"
    read -r -s -p "Contraseña de $DB_ADMIN_USER (no se muestra): " DB_ADMIN_PASSWORD
    printf '\n'
  fi
  [ -n "${DB_ADMIN_PASSWORD:-}" ] || fallo "contraseña de $DB_ADMIN_USER vacía"
  export DB_ADMIN_PASSWORD MYSQL_PWD="$DB_ADMIN_PASSWORD" DB_HOST DB_PORT DB_ADMIN_USER DB_NAME DB_APP_USER
  preflight

  PROMOS_ANTES=$(sqla "SELECT COUNT(*) FROM PROMOCIONES_CREDITO") || fallo "no se pudo contar las promociones antes del pase"
  DETALLES_ANTES=$(huella_detalles) || fallo "no se pudo calcular la huella de importes de venta antes del pase"
  RESPALDO="$PASE_DIR/respaldo-$DB_NAME-$(date +%Y%m%d-%H%M%S).sql"
  mariadb-dump -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --single-transaction \
    --routines --triggers --events --default-character-set=utf8mb4 \
    "$DB_NAME" > "$RESPALDO" 2>"$PASE_DIR/respaldo.err" \
    || fallo "no se pudo crear el respaldo: $(head -c 240 "$PASE_DIR/respaldo.err")"
  [[ "$(tail -n 1 "$RESPALDO")" == "-- Dump completed"* ]] || fallo "el respaldo no terminó correctamente"
  log "Respaldo completo confirmado: $RESPALDO"

  CAMBIOS_INICIADOS=1
  for migration in "${MIGRACIONES[@]}"; do
    log "Aplicando migración en orden: $migration"
    aplicar_migracion "$migration" > "$PASE_DIR/$migration.log" 2>&1 \
      || fallo "la migración $migration falló"
  done
  guardas_scope=$(alcance_guardas) || fallo "no se pudo comprobar el alcance de injectar-guardas"
  IFS='|' read -r guardas_totales guardas_lote <<< "$guardas_scope"
  [[ "$guardas_totales" =~ ^[0-9]+$ && "$guardas_lote" =~ ^[0-9]+$ ]] || fallo "resultado inválido al comprobar el alcance de injectar-guardas"
  [ "$guardas_totales" -ge "$guardas_lote" ] || fallo "conteo inconsistente al comprobar el alcance de injectar-guardas"
  log "injectar-guardas: lote T1–T3 limitado (sin guarda=$guardas_lote; fuera del lote=$((guardas_totales - guardas_lote)))"
  DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_ADMIN_USER="$DB_ADMIN_USER" \
    DB_ADMIN_PASSWORD="$DB_ADMIN_PASSWORD" python3 db/injectar-guardas.py "$DB_NAME" \
    --solo-rutinas "$(guardas_t1_t3_csv)" --aplicar \
    > "$PASE_DIR/guardas.log" 2>&1 || fallo "injectar-guardas.py --aplicar falló"
  log "Guardas de permisos aplicadas"

  if [ "$GRANTS_VIA" = sudo ]; then sudo -v || fallo "sudo no disponible para aplicar grants"; fi
  for migration in "${MIGRACIONES[@]}"; do
    log "Aplicando grants del archivo ${migration%.sql}-grants.sql"
    aplicar_grants "$migration" > "$PASE_DIR/${migration%.sql}-grants.log" 2>&1 \
      || fallo "falló la aplicación de grants de $migration"
  done
  verificar_final > "$PASE_DIR/verificacion.log" 2>&1 || fallo "verificación final falló; ver $PASE_DIR/verificacion.log"
  log "$(cat "$PASE_DIR/verificacion.log")"
  log "PASE PROMOCIONES-VENTA TERMINADO. La app puede volver a abrirse tras revisar este resultado."
}

main "$@"
