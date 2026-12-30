#!/usr/bin/env bash
# Pase chico a produccion de BALBU_TECH: topes de credito por categoria y por cliente
# (odd topes-credito, T1/T3, S2-S4 y S6). Migracion 2026-12-30-topes-credito.sql
# (columnas y CHECK de topes, SP de calculo y de fijar tope), guardas, grants de
# balbu_app (EXECUTE de 45_SP_FIJAR_TOPE_CREDITO_CLIENTE) y permisos de rutina.
#
# Uso (desde la carpeta del repo, una sola linea):
#   env DB_ADMIN_PASSWORD=$p bash db/archivo/pases/pase-topes-credito.sh
# Guia para el dueno: db/archivo/pases/PASE-TOPES-CREDITO.md
#
# Requiere el pase grande (db/archivo/pases/pase-produccion.sh), el de retiro (db/archivo/pases/pase-retiro-sp.sh)
# y el de alineacion (db/archivo/pases/pase-alinear-compras.sh) ya aplicados. Si falta alguno, o si el
# tope de LIMITE_CLIENTE es menor que 100000, se detiene antes de cambiar nada. Si el
# lote ya se aplico, tambien se detiene. Si quedo a medias, se detiene y no toca nada.
#
# Parametros (variables de entorno; por defecto = produccion):
#   DB_HOST=127.0.0.1  DB_PORT=3306  DB_NAME=BALBU_TECH
#   DB_ADMIN_USER=balbu_admin  DB_APP_USER=balbu_app
#   GRANTS_VIA=sudo    root por socket con sudo (produccion). Otro valor: clave
#                      (solo ensayo: root con contrasena, DB_ROOT_PASSWORD).
#   DB_ADMIN_PASSWORD  contrasena de balbu_admin; si falta se pide sin mostrarla.
#   PASE_DIR=...       carpeta del respaldo y del log (por defecto ~/pase-topes-credito-FECHA)
#
# Solo ENSAYO en el laboratorio (nunca en produccion):
#   PASE_ENSAYO=1 DB_HOST=127.0.0.1 DB_PORT=3310   (rechaza cualquier otro puerto)
#   PASE_MIGRACIONES_DIR=...  carpeta alternativa de migraciones, para forzar un fallo
#   PASE_APP_CERRADA=SI       sin terminal, confirma que la app esta cerrada
#
# Orden: preflight (sin cambios) -> 1 respaldo -> 2 migracion -> 3 guardas ->
# 4 grants (cada cuenta balbu_app) -> 5 mapear-permisos (con control de cambios) ->
# 6 verificar topes -> 7 orden de triggers -> 8 verificar-esquema (informativo).
# Se detiene ante el primer error. Log: $PASE_DIR/pase.log.
set -euo pipefail
# El respaldo y el archivo de grants llevan hashes de contrasenas: solo el dueno los lee.
umask 077

REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$REPO"

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH}"
DB_ADMIN_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_APP_USER="${DB_APP_USER:-balbu_app}"
GRANTS_VIA="${GRANTS_VIA:-sudo}"
PASE_ENSAYO="${PASE_ENSAYO:-0}"
MIG_OVERRIDE="${PASE_MIGRACIONES_DIR:-}"
MIG_DIR="${MIG_OVERRIDE:-db/migraciones}"
PASE_DIR="${PASE_DIR:-$HOME/pase-topes-credito-$(date +%Y%m%d-%H%M%S)}"
# Marca que se pasa a "sudo env" como DB_ROOT_PASSWORD: root entra por socket
# (auth unix_socket), que ignora la contrasena; solo hace falta que no este vacia.
RAIZ_SOCKET_MARCA="socket-sudo"

# Lote del pase: una migracion, con su rollback al lado.
MIGRACIONES=(
  2026-12-30-topes-credito.sql
)

LIMITE_MINIMO=100000.00
# Estado del lote: [columnas POLITICAS, columnas PERFIL, CHECK POLITICAS, CHECK PERFIL,
# FK, SP nuevos]. Pendiente = todo 0; aplicado = todo completo. Cualquier otra cosa = a medias.
ESTADO_PENDIENTE="0|0|0|0|0|0"
ESTADO_APLICADO="3|4|3|2|1|2"
SP_TOPE=45_SP_TOPE_CREDITO_CLIENTE
SP_FIJAR=45_SP_FIJAR_TOPE_CREDITO_CLIENTE
CAPS_ESPERADOS="100000.00/60000.00/30000.00"

# Pase de alineacion (prerrequisito): sus 2 CHECK nuevos y el cuerpo nuevo de 22.
SP_COMPRA=22_SP_AGREGAR_DETALLE_COMPRA
CK_NUEVOS=(CK_POLITICA_INCREMENTO_PUNTOS CK_POLITICA_INCREMENTO_MESES)
CUERPO_NUEVO_SQL="LOCATE('INTO V_BLOQUEO', ROUTINE_DEFINITION) > 0 AND LOCATE('INTO V_BLOQUEO', ROUTINE_DEFINITION) < LOCATE('IF NOT EXISTS (SELECT 1 FROM COMPRAS', ROUTINE_DEFINITION)"

mkdir -p "$PASE_DIR"
LOG="$PASE_DIR/pase.log"
TS_INICIO=$(date +%s)
RESPALDO=""
GRANTS_ANTES=""
RESPALDO_OK=0
PASOS=()

log() {
  local linea
  linea="$(date '+%H:%M:%S') $*"
  printf '%s\n' "$linea"
  printf '%s\n' "$linea" >> "$LOG"
}

plan_b() { # [referencia]
  # Lineas de comando SIN prefijo ni hora: el dueno las copia tal cual, en orden.
  # Una linea por comando, sin '<' (fish no lo usa): se pasa el archivo con cat.
  # Con "referencia" (tras el respaldo, sin fallo) solo se dejan anotadas: borran
  # la base, asi que no deben parecer una instruccion para correr ahora.
  if [ "${1:-}" = referencia ]; then
    log "PLAN B anotado SOLO por si algo falla. NO CORRAS ESTAS LINEAS AHORA: borran la base."
    log "Si el pase falla, el script te lo dice y te muestra estas mismas lineas."
  else
    log "PLAN B - volver al respaldo (la app VIEJA debe seguir instalada; no instales la nueva)."
    log "Copia cada linea tal como sale, en orden (1, 2, 3):"
  fi
  printf '%s\n' "sudo mariadb -e \"DROP DATABASE $DB_NAME; CREATE DATABASE $DB_NAME CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;\"" | tee -a "$LOG"
  printf '%s\n' "cat $RESPALDO | sudo mariadb --default-character-set=utf8mb4 $DB_NAME" | tee -a "$LOG"
  printf '%s\n' "cat $GRANTS_ANTES | sudo mariadb" | tee -a "$LOG"
}

# Antes del respaldo no se cambio nada en la base. Despues, se indica el plan B.
fallo() {
  log "ERROR: $*"
  if [ "$RESPALDO_OK" = 1 ]; then
    log "El pase se detuvo DESPUES del respaldo."
    plan_b
  else
    log "Se detuvo antes de cambiar nada: la base $DB_NAME sigue como estaba."
  fi
  log "Log completo: $LOG"
  exit 1
}

trap 'fallo "interrumpido por el usuario o por una senal"' INT TERM HUP

# Ejecuta una funcion como paso: salida a archivo, tiempo y resultado.
correr() { # <nombre> <archivo_log> <funcion> [args...]
  local nombre=$1 salida=$2 fn=$3 rc t0 t1 extracto
  shift 3
  log "> $nombre"
  t0=$(date +%s)
  if "$fn" "$@" > "$salida" 2>&1; then rc=0; else rc=$?; fi
  t1=$(date +%s)
  PASOS+=("$nombre|$((t1 - t0))|$rc")
  if [ "$rc" -eq 0 ]; then
    log "  OK en $((t1 - t0)) s (salida: $salida)"
    return 0
  fi
  extracto=$(tail -n 15 "$salida" 2>/dev/null | sed 's/^/    /' || true)
  log "  FALLO rc=$rc en $((t1 - t0)) s. Ultimas lineas de $salida:"
  log "$extracto"
  return "$rc"
}

validar_parametros() {
  [[ "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]] || fallo "DB_NAME invalido: '$DB_NAME'"
  case "$DB_NAME" in
    BALBU_TECH_TEST*) fallo "nunca se pasa una base BALBU_TECH_TEST* con este script" ;;
  esac
  if [ "$PASE_ENSAYO" = 1 ]; then
    [ "$DB_HOST" = 127.0.0.1 ] && [ "$DB_PORT" = 3310 ] \
      || fallo "ensayo solo en 127.0.0.1:3310 (DB_HOST=$DB_HOST DB_PORT=$DB_PORT)"
  else
    [ "$DB_NAME" = BALBU_TECH ] \
      || fallo "DB_NAME=$DB_NAME: solo BALBU_TECH en produccion (los ensayos usan PASE_ENSAYO=1)"
    [ "$DB_HOST" = 127.0.0.1 ] && [ "$DB_PORT" = 3306 ] \
      || fallo "produccion es 127.0.0.1:3306 (DB_HOST=$DB_HOST DB_PORT=$DB_PORT); los ensayos usan PASE_ENSAYO=1"
    [ -z "$MIG_OVERRIDE" ] || fallo "PASE_MIGRACIONES_DIR solo existe en el ensayo (PASE_ENSAYO=1)"
  fi
  case "$GRANTS_VIA" in
    sudo|clave) ;;
    *) fallo "GRANTS_VIA debe ser sudo o clave" ;;
  esac
  for t in mariadb mariadb-dump python3; do
    command -v "$t" > /dev/null || fallo "falta el programa '$t'"
  done
  if [ "$GRANTS_VIA" = sudo ]; then
    command -v sudo > /dev/null || fallo "falta sudo (GRANTS_VIA=sudo)"
  else
    [ -n "${DB_ROOT_PASSWORD:-}" ] || fallo "GRANTS_VIA=clave necesita DB_ROOT_PASSWORD"
  fi
  for f in db/injectar-guardas.py db/aplicar-grants.sh db/grant-minimos.sql db/mapear-permisos.sql \
           db/verificar-orden-triggers.sh db/verificar-esquema.sh; do
    [ -f "$f" ] || fallo "falta $f en el repo"
  done
  # El EXECUTE de la puerta nueva tiene que venir en el archivo de grants del repo.
  grep -q "45_SP_FIJAR_TOPE_CREDITO_CLIENTE" db/grant-minimos.sql \
    || fallo "db/grant-minimos.sql no trae el EXECUTE de $SP_FIJAR (falta la app de esta rama)"
  [ "${#MIGRACIONES[@]}" -eq 1 ] || fallo "la lista de migraciones no tiene 1 entrada"
  for m in "${MIGRACIONES[@]}"; do
    [ -f "$MIG_DIR/$m" ] || fallo "falta la migracion $MIG_DIR/$m"
    [ -f "$MIG_DIR/${m%.sql}-rollback.sql" ] || fallo "falta el rollback de $m en $MIG_DIR"
  done
  # Ninguna migracion del lote puede quedar fuera de la lista (no se aplicaria).
  local f n en_lista
  for f in "$MIG_DIR"/2026-12-30-*.sql; do
    [ -f "$f" ] || continue
    n=$(basename "$f")
    [[ "$n" == *-rollback.sql ]] && continue
    en_lista=0
    for m in "${MIGRACIONES[@]}"; do [ "$m" = "$n" ] && en_lista=1; done
    [ "$en_lista" = 1 ] || fallo "la migracion $n existe en $MIG_DIR pero NO esta en la lista MIGRACIONES del script (no se aplicaria)"
  done
  export DB_HOST DB_PORT DB_NAME DB_ADMIN_USER DB_APP_USER
}

# Consulta SQL como balbu_admin (contrasena por MYSQL_PWD, nunca en la linea de comandos).
sqla() {
  mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" \
    --default-character-set=utf8mb4 -N -B "$DB_NAME" -e "$1"
}

# SQL como root: el mismo canal que los grants (socket con sudo, o clave en el ensayo).
root_sql() { # <sql>
  if [ "$GRANTS_VIA" = sudo ]; then
    sudo mariadb -N -B -e "$1"
  else
    MYSQL_PWD="$DB_ROOT_PASSWORD" mariadb -h "$DB_HOST" -P "$DB_PORT" -u root -N -B -e "$1"
  fi
}

# Huella de los grants de cada cuenta balbu_app (SHOW GRANTS por host + procs_priv y
# tables_priv de la base). Sirve para comparar antes, despues y tras el plan B.
huella_grants() {
  local hosts h tmp
  tmp="$PASE_DIR/huella-$RANDOM.tmp"
  hosts=$(root_sql "SELECT Host FROM mysql.user WHERE User='$DB_APP_USER' ORDER BY Host") || return 1
  {
    while IFS= read -r h; do
      [ -n "$h" ] || continue
      root_sql "SHOW GRANTS FOR '$DB_APP_USER'@'$h'" || return 1
    done <<< "$hosts"
    root_sql "SELECT CONCAT_WS('|', Host, Db, User, Routine_name, Routine_type, Grantor, Proc_priv) FROM mysql.procs_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME' ORDER BY Host, Routine_type, Routine_name" || return 1
    root_sql "SELECT CONCAT_WS('|', Host, Db, User, Table_name, Table_priv, Column_priv) FROM mysql.tables_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME' ORDER BY Host, Table_name" || return 1
  } > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  md5sum < "$tmp" | cut -c1-16
  rm -f "$tmp"
}

# Huella de PERMISO_POR_RUTINA sin las dos rutinas nuevas: el mapeo de las demas no debe cambiar.
huella_permisos() {
  sqla "SELECT CONCAT_WS('|', RUTINA, PERMISO, EXIGIR) FROM PERMISO_POR_RUTINA WHERE RUTINA NOT IN ('$SP_TOPE','$SP_FIJAR') ORDER BY RUTINA, PERMISO, EXIGIR" \
    | md5sum | cut -c1-16
}

preflight() {
  log "PREFLIGHT (no cambia nada)"
  local usuario existe grants est lote abiertos r rc n_rutinas n_permisos n_cuentas limite

  usuario=$(sqla "SELECT CURRENT_USER()" 2> "$PASE_DIR/pf-conexion.err") \
    || fallo "no conecta como $DB_ADMIN_USER a $DB_HOST:$DB_PORT: $(head -c 300 "$PASE_DIR/pf-conexion.err")"
  log "  conexion OK como $usuario ($DB_HOST:$DB_PORT)"

  existe=$(sqla "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$DB_NAME'") \
    || fallo "no se pudo consultar el esquema $DB_NAME"
  [ "$existe" = 1 ] || fallo "no existe la base $DB_NAME"

  grants=$(sqla "SHOW GRANTS FOR CURRENT_USER()") || fallo "no se pudo leer los privilegios de $DB_ADMIN_USER"
  if ! grep -Fq "ALL PRIVILEGES ON \`$DB_NAME\`.*" <<< "$grants" \
     && ! grep -Fq "ALL PRIVILEGES ON *.*" <<< "$grants"; then
    fallo "$DB_ADMIN_USER no tiene ALL PRIVILEGES sobre $DB_NAME: el pase necesita DDL y rutinas"
  fi
  log "  privilegios de $DB_ADMIN_USER sobre $DB_NAME: OK"

  # 1) Pase grande aplicado: sus 5 marcas y el parametro P_DIA_PAGO.
  est=$(sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='CLIENTES' AND COLUMN_NAME='CEDULA'), '|',
      (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO'), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_NAME='SP_RESUMEN_VENTAS_DIA'), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_NAME='21_SP_INICIAR_VENTA' AND ROUTINE_DEFINITION LIKE '%TURNO DE CAJA ABIERTO%'), '|',
      (SELECT COUNT(*) FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA='$DB_NAME' AND SPECIFIC_NAME='45_SP_CREAR_FINANCIAMIENTO' AND PARAMETER_NAME='P_DIA_PAGO'))") \
    || fallo "no se pudieron leer las marcas del pase grande"
  case "$est" in
    "1|1|1|1|1") log "  pase grande (db/archivo/pases/pase-produccion.sh): aplicado (5 marcas)" ;;
    "0|0|0|0|0") fallo "falta el pase grande: BALBU_TECH no tiene sus marcas. Correr antes db/archivo/pases/pase-produccion.sh" ;;
    *) fallo "pase grande incompleto (marcas $est): revisar la base antes de seguir" ;;
  esac

  # 2) Pase de retiro aplicado: las 9 rutinas retiradas y sus filas de permiso ya no estan.
  n_rutinas=$(sqla "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_NAME IN ('SP_REPORTE_STOCK_CRITICO','SP_KARDEX_PRODUCTO','SP_KARDEX_TODOS','SP_COMPRAS_ULTIMAS','SP_REPORTE_VENTAS','SP_BUSCAR_MARCA','SP_LISTAR_MARCAS','SP_LISTAR_CLIENTES','1_SP_CATEGORIAS_POR_FECHA')") \
    || fallo "no se pudo contar las rutinas del pase de retiro"
  n_permisos=$(sqla "SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE RUTINA IN ('SP_REPORTE_STOCK_CRITICO','SP_KARDEX_PRODUCTO','SP_KARDEX_TODOS','SP_COMPRAS_ULTIMAS','SP_REPORTE_VENTAS','SP_BUSCAR_MARCA','SP_LISTAR_MARCAS','SP_LISTAR_CLIENTES','1_SP_CATEGORIAS_POR_FECHA')") \
    || fallo "no se pudo contar PERMISO_POR_RUTINA del pase de retiro"
  [ "$n_rutinas" = 0 ] && [ "$n_permisos" = 0 ] \
    || fallo "falta el pase de retiro (db/archivo/pases/pase-retiro-sp.sh): quedan $n_rutinas de 9 rutinas y $n_permisos filas de permiso"
  log "  pase de retiro (db/archivo/pases/pase-retiro-sp.sh): aplicado (0 de 9 rutinas, 0 filas de permiso)"

  # 3) Pase de alineacion aplicado (prerrequisito de este): 2 CHECK nuevos y 22 con el cuerpo nuevo.
  lote=$(sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND CONSTRAINT_NAME IN ('${CK_NUEVOS[0]}','${CK_NUEVOS[1]}')), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_NAME='$SP_COMPRA' AND $CUERPO_NUEVO_SQL))") \
    || fallo "no se pudo leer el estado del pase de alineacion"
  case "$lote" in
    "2|1") log "  pase de alineacion (db/archivo/pases/pase-alinear-compras.sh): aplicado (2 CHECK y 22 nuevo)" ;;
    "0|0") fallo "falta el pase de alineacion: correr antes db/archivo/pases/pase-alinear-compras.sh (no se cambio nada)" ;;
    *) fallo "estado a medias del pase de alineacion (CHECK|22 = $lote): revisar la base antes de seguir" ;;
  esac

  # 4) Estado del lote de topes: pendiente o completo; cualquier otra cosa = a medias.
  est=$(sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND COLUMN_NAME IN ('TOPE_FAVORABLE','TOPE_ESTANDAR','TOPE_ELEVADO')), '|',
      (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='PERFIL_CREDITO_CLIENTE' AND COLUMN_NAME IN ('TOPE_MANUAL','TOPE_MANUAL_MOTIVO','TOPE_MANUAL_EMPLEADO','TOPE_MANUAL_FECHA')), '|',
      (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND CONSTRAINT_NAME IN ('CK_POLITICA_TOPE_FAVORABLE','CK_POLITICA_TOPE_ESTANDAR','CK_POLITICA_TOPE_ELEVADO')), '|',
      (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='PERFIL_CREDITO_CLIENTE' AND CONSTRAINT_NAME IN ('CK_PERFIL_TOPE_MANUAL','CK_PERFIL_TOPE_MOTIVO')), '|',
      (SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND CONSTRAINT_NAME='FK_PERFIL_TOPE_EMPLEADO'), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ('$SP_TOPE','$SP_FIJAR')))") \
    || fallo "no se pudo leer el estado del lote de topes"
  case "$est" in
    "$ESTADO_PENDIENTE") log "  lote de topes: pendiente (ninguna columna, CHECK, FK ni SP nuevo)" ;;
    "$ESTADO_APLICADO") fallo "el lote de topes YA ESTA APLICADO ($est): no se repite" ;;
    *) fallo "estado a medias del lote de topes ($est; completo=$ESTADO_APLICADO): revisar la base antes de seguir" ;;
  esac

  # 5) LIMITE_CLIENTE: los topes de categoria (100000/60000/30000) tienen que caber en el CHECK.
  limite=$(sqla "SELECT CONCAT(COUNT(*), '|', IFNULL(MAX(LIMITE_CLIENTE), 'NULL')) FROM POLITICAS_CREDITO WHERE VIGENTE = 1") \
    || fallo "no se pudo leer LIMITE_CLIENTE de la politica vigente"
  [ "${limite%%|*}" = 1 ] || fallo "debe haber exactamente 1 politica vigente (hay ${limite%%|*}); no se cambio nada"
  limite=${limite#*|}
  awk -v l="$limite" -v m="$LIMITE_MINIMO" 'BEGIN { exit !(l+0 >= m+0) }' \
    || fallo "LIMITE_CLIENTE = $limite: menor que $LIMITE_MINIMO. Los topes 100000/60000/30000 no caben en el CHECK (CK_POLITICA_TOPE_*). Sube el techo general o cambia el plan antes de pasar esto. No se cambio nada."
  log "  LIMITE_CLIENTE de la politica vigente: $limite (>= $LIMITE_MINIMO, caben los topes)"

  abiertos=$(sqla "SELECT COUNT(*) FROM TURNO_CAJA WHERE ESTADO='ABIERTO'") || fallo "no se pudo leer TURNO_CAJA"
  if [ "$abiertos" != 0 ]; then
    fallo "hay $abiertos turno(s) de caja ABIERTO: cerrar caja en todas las PC antes del pase"
  fi
  log "  turnos de caja abiertos: 0 (correcto)"

  # Cada metodo que usan los pasos: se prueba sin cambiar nada.
  mariadb-dump -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --single-transaction \
    --routines --triggers --events --no-data --default-character-set=utf8mb4 \
    "$DB_NAME" > "$PASE_DIR/pf-dump.sql" 2> "$PASE_DIR/pf-dump.err" \
    || fallo "mariadb-dump no funciona con $DB_ADMIN_USER: $(head -c 300 "$PASE_DIR/pf-dump.err")"
  [[ "$(tail -n 1 "$PASE_DIR/pf-dump.sql")" == "-- Dump completed"* ]] \
    || fallo "el dump de prueba no termino bien"
  rm -f "$PASE_DIR/pf-dump.sql"
  log "  mariadb-dump (prueba sin datos): OK"

  python3 db/injectar-guardas.py "$DB_NAME" > "$PASE_DIR/pf-guardas.log" 2>&1 \
    || fallo "injectar-guardas.py (modo informe) falla: ver $PASE_DIR/pf-guardas.log"
  log "  injectar-guardas.py (modo informe, sin --aplicar): OK"

  if [ "$GRANTS_VIA" = sudo ]; then
    log "  pidiendo sudo: escribi tu contrasena de Linux si la pide"
    sudo -v || fallo "no hay permiso sudo para el usuario actual"
    rc=0
    sudo env DB_ROOT_PASSWORD="$RAIZ_SOCKET_MARCA" DB_APP_USER="$DB_APP_USER" \
      bash db/aplicar-grants.sh --verificar "$DB_NAME" > "$PASE_DIR/pf-grants.log" 2>&1 || rc=$?
  else
    rc=0
    env DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_ROOT_PASSWORD="$DB_ROOT_PASSWORD" \
      DB_APP_USER="$DB_APP_USER" bash db/aplicar-grants.sh --verificar "$DB_NAME" \
      > "$PASE_DIR/pf-grants.log" 2>&1 || rc=$?
  fi
  # 0 y 1 son normales antes del pase (1 = aun sin grants). 2 = sin conexion o sin cuenta de app.
  [ "$rc" -ne 2 ] || fallo "aplicar-grants no conecta como root o falta la cuenta $DB_APP_USER: ver $PASE_DIR/pf-grants.log"
  log "  aplicar-grants (solo verificar): conexion OK (rc=$rc)"

  # Cada cuenta balbu_app del servidor recibe los grants (p. ej. '%' y 'localhost').
  n_cuentas=$(root_sql "SELECT COUNT(*) FROM mysql.user WHERE User='$DB_APP_USER'" 2> "$PASE_DIR/pf-cuentas.err") \
    || fallo "no se pudo leer mysql.user como root: $(head -c 300 "$PASE_DIR/pf-cuentas.err")"
  [ "$n_cuentas" -ge 1 ] 2>/dev/null || fallo "no existe ninguna cuenta $DB_APP_USER en el servidor (no se cambio nada)"
  log "  cuentas $DB_APP_USER en el servidor: $n_cuentas (cada una recibe los grants minimos)"

  bash db/verificar-orden-triggers.sh > "$PASE_DIR/pf-orden.log" 2>&1 && rc=0 || rc=$?
  [ "$rc" -ne 2 ] || fallo "verificar-orden-triggers no puede consultar la base: ver $PASE_DIR/pf-orden.log"
  if [ "$rc" -eq 0 ]; then
    log "  verificar-orden-triggers (solo lectura): en orden"
  else
    log "  verificar-orden-triggers (solo lectura): AVISO, fuera de orden antes del pase (rc=$rc). Ver $PASE_DIR/pf-orden.log"
  fi

  if [ -t 0 ]; then
    read -r -p "Confirmo que la app esta CERRADA en TODAS las PC (escribi SI): " r || r=""
    [ "$r" = SI ] || fallo "no confirmado: la app no esta cerrada en todas las PC"
  else
    [ "${PASE_APP_CERRADA:-}" = SI ] || fallo "sin terminal: hace falta PASE_APP_CERRADA=SI (app cerrada en todas las PC)"
  fi
  log "  app cerrada en todas las PC: confirmado"
  log "PREFLIGHT OK: todo listo, nada cambiado todavia"
}

# Guarda los grants de CADA cuenta de la app (una por host en mysql.user) ANTES
# del pase. El archivo, aplicado tal cual, quita lo que el pase agrego sobre la
# base y deja lo que habia en cada cuenta.
# - Grants de tabla/columna/base/global: SHOW GRANTS (sin rutinas). Las filas de
#   mysql.tables_priv y columns_priv se borran antes: DROP DATABASE no las quita.
# - EXECUTE por rutina: filas de mysql.procs_priv tal cual. Se insertan directo
#   porque GRANT sobre una rutina que ya no existe falla (ERROR 1305) y cortaria
#   el plan B a medio camino.
guardar_grants_app() { # <archivo>
  local out=$1 hosts h n g
  hosts=$(root_sql "SELECT Host FROM mysql.user WHERE User='$DB_APP_USER' ORDER BY Host") || return 1
  [ -n "$hosts" ] || { echo "no hay cuentas $DB_APP_USER en mysql.user" >&2; return 1; }
  n=$(root_sql "SELECT COUNT(*) FROM mysql.procs_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME'") || return 1
  {
    echo "-- Grants de $DB_APP_USER ANTES del pase topes-credito ($(date '+%F %T')). Generado por pase-topes-credito.sh."
    echo "-- procs_priv de $DB_APP_USER en $DB_NAME antes del pase: $n fila(s)."
    echo "-- Cuentas: $(printf '%s' "$hosts" | tr '\n' ' ')"
    echo "-- 1) Quita los grants sobre $DB_NAME que el pase pudo agregar (todas las cuentas)."
    echo "DELETE FROM mysql.procs_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME';"
    echo "DELETE FROM mysql.tables_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME';"
    echo "DELETE FROM mysql.columns_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME';"
    echo "DELETE FROM mysql.db WHERE User='$DB_APP_USER' AND Db='$DB_NAME';"
    # Sin este FLUSH, los GRANT de abajo se calculan desde la cache ACL vieja.
    echo "FLUSH PRIVILEGES;"
    echo "-- 2) Vuelve a poner exactamente lo que habia antes del pase, cuenta por cuenta."
    while IFS= read -r h; do
      [ -n "$h" ] || continue
      g=$(root_sql "SHOW GRANTS FOR '$DB_APP_USER'@'$h'") || return 1
      echo "-- cuenta '$DB_APP_USER'@'$h'"
      # Sin grants de tabla/base la lista puede quedar vacia: no es error.
      printf '%s\n' "$g" | { grep -v -E ' ON (PROCEDURE|FUNCTION) ' || true; } | sed 's/$/;/'
    done <<< "$hosts"
    root_sql "SELECT CONCAT('INSERT INTO mysql.procs_priv (Host,Db,User,Routine_name,Routine_type,Grantor,Proc_priv) VALUES (', QUOTE(Host),',',QUOTE(Db),',',QUOTE(User),',',QUOTE(Routine_name),',',QUOTE(Routine_type),',',QUOTE(Grantor),',',QUOTE(Proc_priv),');') FROM mysql.procs_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME' ORDER BY Host, Routine_type, Routine_name" || return 1
    echo "FLUSH PRIVILEGES;"
  } > "$out"
  grep -q '^GRANT ' "$out" || { echo "no se guardo ningun GRANT de $DB_APP_USER" >&2; return 1; }
  [ "$(tail -n 1 "$out")" = "FLUSH PRIVILEGES;" ] || return 1
}

f_respaldo() {
  mariadb-dump -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --single-transaction \
    --routines --triggers --events --default-character-set=utf8mb4 \
    "$DB_NAME" > "$RESPALDO" || return 1
  [[ "$(tail -n 1 "$RESPALDO")" == "-- Dump completed"* ]] || return 1
  guardar_grants_app "$GRANTS_ANTES"
}

f_migracion() { # <archivo>
  mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" \
    --default-character-set=utf8mb4 "$DB_NAME" < "$1"
}

f_guardas() { python3 db/injectar-guardas.py "$DB_NAME" --aplicar; }

f_grants() {
  if [ "$GRANTS_VIA" = sudo ]; then
    sudo env DB_ROOT_PASSWORD="$RAIZ_SOCKET_MARCA" DB_APP_USER="$DB_APP_USER" \
      bash db/aplicar-grants.sh "$DB_NAME"
  else
    env DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_ROOT_PASSWORD="$DB_ROOT_PASSWORD" \
      DB_APP_USER="$DB_APP_USER" bash db/aplicar-grants.sh "$DB_NAME"
  fi
}

# Permisos de rutina (db/mapear-permisos.sql). Control: las rutinas que ya tenian
# permiso no pueden cambiar; solo se agregan las dos nuevas.
f_mapear() {
  local antes despues
  antes=$(huella_permisos) || return 1
  echo "huella PERMISO_POR_RUTINA sin rutinas nuevas, antes: $antes"
  MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" \
    --default-character-set=utf8mb4 "$DB_NAME" < db/mapear-permisos.sql || return 1
  despues=$(huella_permisos) || return 1
  echo "huella PERMISO_POR_RUTINA sin rutinas nuevas, despues: $despues"
  [ "$antes" = "$despues" ] || { echo "mapear-permisos CAMBIO permisos de rutinas que ya existian"; return 1; }
}

# Confirma el lote: columnas y CHECK de topes, FK, SP nuevos con guarda, EXIGIR de fijar,
# caps de categoria exactos y EXECUTE de balbu_app sobre fijar en CADA cuenta (y ninguno
# sobre el calculo interno).
f_verificar_topes() {
  local est n_cuentas n_exec_fijar n_exec_tope
  est=$(sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND COLUMN_NAME IN ('TOPE_FAVORABLE','TOPE_ESTANDAR','TOPE_ELEVADO')), '|',
      (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='PERFIL_CREDITO_CLIENTE' AND COLUMN_NAME IN ('TOPE_MANUAL','TOPE_MANUAL_MOTIVO','TOPE_MANUAL_EMPLEADO','TOPE_MANUAL_FECHA')), '|',
      (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND CONSTRAINT_NAME IN ('CK_POLITICA_TOPE_FAVORABLE','CK_POLITICA_TOPE_ESTANDAR','CK_POLITICA_TOPE_ELEVADO')), '|',
      (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='PERFIL_CREDITO_CLIENTE' AND CONSTRAINT_NAME IN ('CK_PERFIL_TOPE_MANUAL','CK_PERFIL_TOPE_MOTIVO')), '|',
      (SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND CONSTRAINT_NAME='FK_PERFIL_TOPE_EMPLEADO'), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ('$SP_TOPE','$SP_FIJAR')), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_NAME='$SP_TOPE' AND LOCATE(\"CALL SP_EXIGIR_PERMISO('$SP_TOPE')\", ROUTINE_DEFINITION) > 0), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_NAME='$SP_FIJAR' AND LOCATE(\"CALL SP_EXIGIR_PERMISO('$SP_FIJAR')\", ROUTINE_DEFINITION) > 0), '|',
      (SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE RUTINA='$SP_FIJAR' AND PERMISO='CREDITO_POLITICAS' AND EXIGIR=1), '|',
      (SELECT CONCAT(TOPE_FAVORABLE, '/', TOPE_ESTANDAR, '/', TOPE_ELEVADO) FROM POLITICAS_CREDITO WHERE VIGENTE = 1))") \
    || return 1
  n_cuentas=$(root_sql "SELECT COUNT(*) FROM mysql.user WHERE User='$DB_APP_USER'") || return 1
  n_exec_fijar=$(root_sql "SELECT COUNT(*) FROM mysql.procs_priv WHERE Db='$DB_NAME' AND Routine_name='$SP_FIJAR' AND Routine_type='PROCEDURE' AND User='$DB_APP_USER' AND FIND_IN_SET('Execute', Proc_priv) > 0") || return 1
  n_exec_tope=$(root_sql "SELECT COUNT(*) FROM mysql.procs_priv WHERE Db='$DB_NAME' AND Routine_name='$SP_TOPE' AND User='$DB_APP_USER'") || return 1
  echo "cols_pol|cols_perf|ck_pol|ck_perf|fk|sp|guarda_tope|guarda_fijar|fijar_exigir_politicas|caps = $est"
  echo "execute_fijar=$n_exec_fijar de cuentas=$n_cuentas; filas_procs_priv_tope=$n_exec_tope"
  [ "$est" = "3|4|3|2|1|2|1|1|1|$CAPS_ESPERADOS" ] || return 1
  [ "$n_exec_fijar" -ge 1 ] && [ "$n_exec_fijar" = "$n_cuentas" ] || return 1
  [ "$n_exec_tope" = 0 ] || return 1
}

f_orden() { bash db/verificar-orden-triggers.sh; }

f_esquema() { bash db/verificar-esquema.sh; }

main() {
  local m n s rc total
  log "PASE TOPES-CREDITO de $DB_NAME en $DB_HOST:$DB_PORT (ensayo=$PASE_ENSAYO)"
  log "Log: $LOG"
  validar_parametros

  if [ -z "${DB_ADMIN_PASSWORD:-}" ]; then
    [ -t 0 ] || fallo "falta DB_ADMIN_PASSWORD y no hay terminal para pedirla"
    read -r -s -p "Contrasena de $DB_ADMIN_USER (no se muestra): " DB_ADMIN_PASSWORD
    echo
  fi
  [ -n "${DB_ADMIN_PASSWORD:-}" ] || fallo "contrasena de $DB_ADMIN_USER vacia"
  export DB_ADMIN_PASSWORD MYSQL_PWD="$DB_ADMIN_PASSWORD"
  if [ "$GRANTS_VIA" = clave ]; then export DB_ROOT_PASSWORD; fi

  preflight

  # Paso 1: respaldo + grants de cada cuenta balbu_app. Solo se acepta si el dump termina bien.
  RESPALDO="$PASE_DIR/respaldo-$DB_NAME-$(date +%Y%m%d-%H%M%S).sql"
  GRANTS_ANTES="$PASE_DIR/grants-$DB_APP_USER-antes-$(date +%Y%m%d-%H%M%S).sql"
  correr "1 respaldo" "$PASE_DIR/1-respaldo.err" f_respaldo || fallo "el respaldo o los grants de $DB_APP_USER no se guardaron"
  RESPALDO_OK=1
  log "  respaldo: $RESPALDO ($(du -h "$RESPALDO" | cut -f1))"
  log "  grants de $DB_APP_USER antes del pase: $GRANTS_ANTES ($(grep -c '^GRANT ' "$GRANTS_ANTES") GRANT)"
  log "  huella de grants de $DB_APP_USER antes: $(huella_grants)"
  plan_b referencia

  # Paso 2: migracion del lote (columnas, CHECK, FK y SP de topes).
  for m in "${MIGRACIONES[@]}"; do
    correr "2 migracion $m" "$PASE_DIR/2-$m.log" f_migracion "$MIG_DIR/$m" \
      || fallo "la migracion $m fallo"
  done

  correr "3 guardas (injectar-guardas --aplicar)" "$PASE_DIR/3-guardas.log" f_guardas \
    || fallo "injectar-guardas fallo"

  if [ "$GRANTS_VIA" = sudo ]; then
    log "  pidiendo sudo para el paso 4: escribi tu contrasena de Linux si la pide"
    sudo -v || fallo "sudo no disponible para el paso 4"
  fi
  correr "4 grants (cada $DB_APP_USER)" "$PASE_DIR/4-grants.log" f_grants \
    || fallo "aplicar-grants fallo"
  log "  huella de grants de $DB_APP_USER despues: $(huella_grants)"

  correr "5 mapear-permisos (sin cambiar rutinas que ya tenian permiso)" "$PASE_DIR/5-mapear.log" f_mapear \
    || fallo "mapear-permisos fallo o cambio permisos existentes (ver $PASE_DIR/5-mapear.log)"

  correr "6 verificar topes (columnas, CHECK, guardas, EXECUTE de cada cuenta, caps)" "$PASE_DIR/6-topes.log" f_verificar_topes \
    || fallo "la verificacion de topes no quedo completa (ver $PASE_DIR/6-topes.log)"

  correr "7 orden de triggers" "$PASE_DIR/7-orden.log" f_orden \
    || fallo "el orden de triggers no es el esperado"

  # Paso 8: INFORMATIVO. Su resultado no frena el pase.
  if correr "8 verificar-esquema (informativo)" "$PASE_DIR/8-esquema.log" f_esquema; then
    log "  verificar-esquema: sin diferencias (informativo)"
  else
    log "  verificar-esquema: diferencias o no pudo correr. INFORMATIVO: NO frena el pase."
    log "  Detalle en $PASE_DIR/8-esquema.log (CHECKS y RUTINAS deben salir sin diferencias)."
  fi

  total=$(( $(date +%s) - TS_INICIO ))
  log "RESUMEN DE TIEMPOS:"
  for p in ${PASOS[@]+"${PASOS[@]}"}; do
    IFS='|' read -r n s rc <<< "$p"
    log "  $n: ${s} s (rc=$rc)"
  done
  log "Total: ${total} s. Respaldo: $RESPALDO. Log: $LOG"
  log "PASE TOPES-CREDITO TERMINADO. Los contratos existentes no cambian. Instala la app de esta rama para fijar topes a mano."
}

main "$@"
