#!/usr/bin/env bash
# Pase chico a produccion de BALBU_TECH: capacidad de pago editable (odd capacidad-credito-editable,
# T3 / S6). Migracion 2027-01-02-capacidad-credito.sql: POLITICAS_CREDITO.CAPACIDAD_PCT (30 por
# defecto, 1..100) y las seis rutinas que la usan (monto maximo, condiciones, alta, editar, leer,
# crear borrador). Antes el 30 % era 0.30 fijo en las tres primeras.
#
# Uso (desde la carpeta del repo, una sola linea):
#   env DB_ADMIN_PASSWORD=$p bash db/archivo/pases/pase-capacidad-credito.sh
# Guia para el dueno: db/archivo/pases/PASE-CAPACIDAD-CREDITO.md
#
# Requiere los pases de topes, reglas y techo ya aplicados. Si falta uno, o si el lote de capacidad
# esta a medias, o si ya se aplico, se detiene antes de cambiar nada. Con turno de caja abierto, se detiene.
#
# Parametros (variables de entorno; por defecto = produccion):
#   DB_HOST=127.0.0.1  DB_PORT=3306  DB_NAME=BALBU_TECH
#   DB_ADMIN_USER=balbu_admin  DB_APP_USER=balbu_app
#   GRANTS_VIA=sudo    root por socket con sudo (produccion). Otro valor: clave
#                      (solo ensayo: root con contrasena, DB_ROOT_PASSWORD).
#   DB_ADMIN_PASSWORD  contrasena de balbu_admin; si falta se pide sin mostrarla.
#   PASE_DIR=...       carpeta del respaldo y del log (por defecto ~/pase-capacidad-credito-FECHA)
#
# Solo ENSAYO en el laboratorio (nunca en produccion):
#   PASE_ENSAYO=1 DB_HOST=127.0.0.1 DB_PORT=3310   (rechaza cualquier otro puerto)
#   PASE_MIGRACIONES_DIR=...  carpeta alternativa de migraciones, para forzar un fallo
#   PASE_APP_CERRADA=SI       sin terminal, confirma que la app esta cerrada
#
# Orden: preflight (sin cambios) -> 1 respaldo + huellas -> 2 migracion -> 3 guardas ->
# 4 grants (cada cuenta balbu_app; los EXECUTE no deben cambiar) -> 5 control (permisos, politica
# vigente y todas las politicas iguales) -> 6 verificar capacidad (columna, 30 en todas las filas,
# 0.30 fuera, 11 parametros, guardas) -> 7 check-app-sps (PASS) -> 8 orden de triggers ->
# 9 verificar-esquema (informativo).
# Se detiene ante el primer error. Plan B solo si ya empezo a cambiar la base. Log: $PASE_DIR/pase.log.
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
PASE_DIR="${PASE_DIR:-$HOME/pase-capacidad-credito-$(date +%Y%m%d-%H%M%S)}"
# Marca que se pasa a "sudo env" como DB_ROOT_PASSWORD: root entra por socket
# (auth unix_socket), que ignora la contrasena; solo hace falta que no este vacia.
RAIZ_SOCKET_MARCA="socket-sudo"

# Lote del pase: una migracion, con su rollback al lado.
MIGRACIONES=(
  2027-01-02-capacidad-credito.sql
)

# Prerrequisitos (estados completos, iguales a los de sus pases).
TOPES_ESTADO_APLICADO="3|4|3|2|1|2"
RGL_APLICADO="4|1|1|1|14|14"
TECHO_APLICADO="0|2"
TECHO_PENDIENTE="2|0"
TECHO_RUTINAS=(45_SP_TOPE_CREDITO_CLIENTE 45_SP_FIJAR_TOPE_CREDITO_CLIENTE)
# Estado de la capacidad: [columna CAPACIDAD_PCT | CHECK | rutinas con 0.30 | parametros de EDITAR].
# Pendiente = 0|0|3|10 (como en modulos/45 antes de la capacidad); aplicada = 1|1|0|11.
CAP_PENDIENTE="0|0|3|10"
CAP_APLICADO="1|1|0|11"
# Rutinas que antes tenian el 0.30 fijo (sus cuerpos con 0.30 cuentan en el estado pendiente).
CAP_CON_030=(45_SP_MONTO_MAXIMO_FIAR 45_SP_CONDICIONES_CREDITO 45_SP_CREAR_FINANCIAMIENTO)
# Rutinas que la migracion recrea: todas deben quedar con su guarda SP_EXIGIR_PERMISO.
CAP_RUTINAS=(45_SP_MONTO_MAXIMO_FIAR 45_SP_CONDICIONES_CREDITO 45_SP_CREAR_FINANCIAMIENTO
             45_SP_EDITAR_BORRADOR_POLITICA 45_SP_LEER_POLITICA 45_SP_CREAR_BORRADOR_POLITICA)
MSG_CONTROL="el pase cambio grants, permisos o politica que no debia tocar"
# Lista SQL de nombres ('a','b',...) para IN (...).
en_lista() { local r="" n; for n in "$@"; do r+="${r:+,}'$n'"; done; printf '%s' "$r"; }
LISTA_CON_030="$(en_lista "${CAP_CON_030[@]}")"

mkdir -p "$PASE_DIR"
LOG="$PASE_DIR/pase.log"
TS_INICIO=$(date +%s)
RESPALDO=""
GRANTS_ANTES=""
RESPALDO_OK=0
# 1 justo antes del primer paso que escribe en la base (la migracion). Solo entonces el
# plan B (borrar y restaurar) se muestra: antes no hay nada que restaurar.
CAMBIOS_OK=0
VIGENTE_ANTES=""
POLITICAS_ANTES=""
PERMISOS_ANTES=""
GRANTS_HUELLA_ANTES=""
PASOS=()

log() {
  local linea
  linea="$(date '+%H:%M:%S') $*"
  printf '%s\n' "$linea"
  printf '%s\n' "$linea" >> "$LOG"
}

plan_b() {
  # Lineas de comando SIN prefijo ni hora: el dueno las copia tal cual, en orden.
  # Una linea por comando, sin '<' (fish no lo usa): se pasa el archivo con cat.
  log "PLAN B - volver al respaldo (la app VIEJA debe seguir instalada; no instales la nueva)."
  log "Copia cada linea tal como sale, en orden (1, 2, 3):"
  printf '%s\n' "sudo mariadb -e \"DROP DATABASE $DB_NAME; CREATE DATABASE $DB_NAME CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;\"" | tee -a "$LOG"
  printf '%s\n' "cat $RESPALDO | sudo mariadb --default-character-set=utf8mb4 $DB_NAME" | tee -a "$LOG"
  printf '%s\n' "cat $GRANTS_ANTES | sudo mariadb" | tee -a "$LOG"
}

# Plan B solo si el pase ya empezo a cambiar la base; antes no hay nada que restaurar.
fallo() {
  log "ERROR: $*"
  if [ "$CAMBIOS_OK" = 1 ]; then
    log "El pase se detuvo DESPUES de empezar a cambiar la base."
    plan_b
  elif [ "$RESPALDO_OK" = 1 ]; then
    log "Se detuvo antes de cambiar nada: la base $DB_NAME sigue como estaba. NO restaures nada."
    log "El respaldo de hoy quedo en $RESPALDO (no hace falta usarlo)."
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
  for f in db/injectar-guardas.py db/aplicar-grants.sh db/grant-minimos.sql \
           db/check-app-sps.sh db/verificar-orden-triggers.sh db/verificar-esquema.sh; do
    [ -f "$f" ] || fallo "falta $f en el repo"
  done
  [ "${#MIGRACIONES[@]}" -eq 1 ] || fallo "la lista de migraciones no tiene 1 entrada"
  for m in "${MIGRACIONES[@]}"; do
    [ -f "$MIG_DIR/$m" ] || fallo "falta la migracion $MIG_DIR/$m"
    [ -f "$MIG_DIR/${m%.sql}-rollback.sql" ] || fallo "falta el rollback de $m en $MIG_DIR"
  done
  # Ninguna migracion del lote puede quedar fuera de la lista (no se aplicaria).
  local f n en_lista_m
  for f in "$MIG_DIR"/2027-01-02-*.sql; do
    [ -f "$f" ] || continue
    n=$(basename "$f")
    [[ "$n" == *-rollback.sql ]] && continue
    en_lista_m=0
    for m in "${MIGRACIONES[@]}"; do [ "$m" = "$n" ] && en_lista_m=1; done
    [ "$en_lista_m" = 1 ] || fallo "la migracion $n existe en $MIG_DIR pero NO esta en la lista MIGRACIONES del script (no se aplicaria)"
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
# tables_priv de la base). Sirve para comparar antes y despues del pase.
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

# Huella de TODO PERMISO_POR_RUTINA: la capacidad no agrega ni cambia permisos.
huella_permisos() {
  local out
  out=$(sqla "SELECT CONCAT_WS('|', RUTINA, PERMISO, EXIGIR) FROM PERMISO_POR_RUTINA ORDER BY RUTINA, PERMISO, EXIGIR") || return 1
  printf '%s\n' "$out" | md5sum | cut -c1-16
}

# Huella de la politica VIGENTE y de su tabla de tasas (columnas que existian antes del pase).
huella_vigente() {
  local out
  out=$(sqla "SET SESSION group_concat_max_len = 1000000; SELECT COALESCE((SELECT SHA2(CONCAT_WS('|', P.ID_POLITICA, P.NOMBRE,
      P.INICIAL_MINIMA_PCT, P.PLAZO_MAXIMO_MESES, P.LIMITE_CLIENTE, P.TOPE_FAVORABLE, P.TOPE_ESTANDAR,
      P.TOPE_ELEVADO, P.DIAS_GRACIA, P.MORA_PCT, P.INCREMENTO_TASA_PUNTOS, P.INCREMENTO_TASA_MESES,
      P.REQUIERE_APROBACION, P.MONTO_APROBACION, P.BLOQUEAR_SI_VENCIDO,
      (SELECT IFNULL(GROUP_CONCAT(CONCAT_WS(',', T.PLAZO_MIN_MESES, IFNULL(T.PLAZO_MAX_MESES, 'N'),
          T.INICIAL_MIN_PCT, IFNULL(T.INICIAL_MAX_PCT, 'N'), T.TASA_ANUAL) ORDER BY T.ID_TASA SEPARATOR ';'), '')
         FROM TASAS_CREDITO T WHERE T.ID_POLITICA = P.ID_POLITICA)), 256)
    FROM POLITICAS_CREDITO P WHERE P.VIGENTE = 1), 'SIN_VIGENTE')") || return 1
  printf '%s\n' "$out" | tail -n 1
}

# Huella de TODAS las politicas (historicas, vigente y borrador), con las columnas que existian
# antes del pase: ningun valor historico cambia ni se pierde (la columna nueva queda fuera a proposito).
huella_politicas() {
  local out
  out=$(sqla "SET SESSION group_concat_max_len = 1000000; SELECT IFNULL(SHA2(GROUP_CONCAT(CONCAT_WS('|', ID_POLITICA,
      NOMBRE, IFNULL(VIGENTE, 'N'), ESTADO, INICIAL_MINIMA_PCT, PLAZO_MAXIMO_MESES, LIMITE_CLIENTE,
      TOPE_FAVORABLE, TOPE_ESTANDAR, TOPE_ELEVADO, DIAS_GRACIA, MORA_PCT, INCREMENTO_TASA_PUNTOS,
      INCREMENTO_TASA_MESES, REQUIERE_APROBACION, MONTO_APROBACION, BLOQUEAR_SI_VENCIDO)
      ORDER BY ID_POLITICA SEPARATOR ';'), 256), 'SIN_POLITICAS') FROM POLITICAS_CREDITO") || return 1
  printf '%s\n' "$out" | tail -n 1
}

# Estado del lote de reglas (consulta; la misma para preflight y verificacion).
estado_reglas() {
  sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND COLUMN_NAME IN ('ESTADO','BORRADOR_UNICO','ID_EMPLEADO_PUBLICA','FECHA_PUBLICACION')), '|',
      (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND CONSTRAINT_NAME='CK_POLITICA_ESTADO'), '|',
      (SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND CONSTRAINT_NAME='UQ_POLITICA_BORRADOR'), '|',
      (SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND CONSTRAINT_NAME='FK_POLITICA_PUBLICA'), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ('45_SP_CREAR_BORRADOR_POLITICA','45_SP_DESCARTAR_BORRADOR_POLITICA','45_SP_EDITAR_BORRADOR_POLITICA','45_SP_AGREGAR_TASA_BORRADOR','45_SP_CAMBIAR_TASA_BORRADOR','45_SP_BORRAR_TASA_BORRADOR','45_SP_VALIDAR_BORRADOR_POLITICA','45_SP_PUBLICAR_BORRADOR_POLITICA','45_SP_LEER_POLITICA_VIGENTE','45_SP_LEER_BORRADOR_POLITICA','45_SP_EMPLEADO_SESION_POLITICA','45_SP_CALCULAR_HUECOS_BORRADOR','45_SP_VALIDAR_TASA_BORRADOR','45_SP_LEER_POLITICA')), '|',
      (SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE PERMISO='CREDITO_POLITICAS' AND ((RUTINA IN ('45_SP_CREAR_BORRADOR_POLITICA','45_SP_DESCARTAR_BORRADOR_POLITICA','45_SP_EDITAR_BORRADOR_POLITICA','45_SP_AGREGAR_TASA_BORRADOR','45_SP_CAMBIAR_TASA_BORRADOR','45_SP_BORRAR_TASA_BORRADOR','45_SP_VALIDAR_BORRADOR_POLITICA','45_SP_PUBLICAR_BORRADOR_POLITICA','45_SP_LEER_POLITICA_VIGENTE','45_SP_LEER_BORRADOR_POLITICA') AND EXIGIR=1) OR (RUTINA IN ('45_SP_EMPLEADO_SESION_POLITICA','45_SP_CALCULAR_HUECOS_BORRADOR','45_SP_VALIDAR_TASA_BORRADOR','45_SP_LEER_POLITICA') AND EXIGIR=0))))"
}

# Estado del techo: rutinas con 100000 en el cuerpo | rutinas con el techo nuevo.
estado_techo() {
  local lista
  lista="$(en_lista "${TECHO_RUTINAS[@]}")"
  sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ($lista) AND LOCATE('100000', ROUTINE_DEFINITION) > 0), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ($lista) AND LOCATE('IFNULL(LIMITE_CLIENTE, 0.00)', ROUTINE_DEFINITION) > 0))"
}

# Estado de la capacidad: columna | CHECK | rutinas con 0.30 | parametros de EDITAR (ver CAP_APLICADO).
estado_capacidad() {
  sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND COLUMN_NAME='CAPACIDAD_PCT'), '|',
      (SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND CONSTRAINT_NAME='CK_POLITICA_CAPACIDAD_PCT'), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ($LISTA_CON_030) AND LOCATE('0.30', ROUTINE_DEFINITION) > 0), '|',
      (SELECT COUNT(*) FROM information_schema.PARAMETERS WHERE SPECIFIC_SCHEMA='$DB_NAME' AND SPECIFIC_NAME='45_SP_EDITAR_BORRADOR_POLITICA' AND ORDINAL_POSITION > 0))"
}

preflight() {
  log "PREFLIGHT (no cambia nada)"
  local usuario existe grants est vigentes abiertos rc n_cuentas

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

  # 1) Pase de topes aplicado (prerrequisito, igual que los pases de reglas y techo).
  est=$(sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND COLUMN_NAME IN ('TOPE_FAVORABLE','TOPE_ESTANDAR','TOPE_ELEVADO')), '|',
      (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='PERFIL_CREDITO_CLIENTE' AND COLUMN_NAME IN ('TOPE_MANUAL','TOPE_MANUAL_MOTIVO','TOPE_MANUAL_EMPLEADO','TOPE_MANUAL_FECHA')), '|',
      (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO' AND CONSTRAINT_NAME IN ('CK_POLITICA_TOPE_FAVORABLE','CK_POLITICA_TOPE_ESTANDAR','CK_POLITICA_TOPE_ELEVADO')), '|',
      (SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND TABLE_NAME='PERFIL_CREDITO_CLIENTE' AND CONSTRAINT_NAME IN ('CK_PERFIL_TOPE_MANUAL','CK_PERFIL_TOPE_MOTIVO')), '|',
      (SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS WHERE CONSTRAINT_SCHEMA='$DB_NAME' AND CONSTRAINT_NAME='FK_PERFIL_TOPE_EMPLEADO'), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ('45_SP_TOPE_CREDITO_CLIENTE','45_SP_FIJAR_TOPE_CREDITO_CLIENTE')))") \
    || fallo "no se pudo leer el estado del pase de topes"
  [ "$est" = "$TOPES_ESTADO_APLICADO" ] \
    || fallo "falta o esta a medias el pase de topes (estado $est; completo=$TOPES_ESTADO_APLICADO): correr antes db/archivo/pases/pase-topes-credito.sh"
  log "  pase de topes (db/archivo/pases/pase-topes-credito.sh): aplicado"

  # 2) Pase de reglas aplicado.
  est=$(estado_reglas) || fallo "no se pudo leer el estado del lote de reglas"
  [ "$est" = "$RGL_APLICADO" ] \
    || fallo "falta el lote de reglas de credito (estado $est; completo=$RGL_APLICADO): correr antes db/archivo/pases/pase-reglas-credito.sh"
  log "  pase de reglas (db/archivo/pases/pase-reglas-credito.sh): aplicado"

  # 3) Pase de techo aplicado (la capacidad se monta sobre las rutinas del techo).
  est=$(estado_techo) || fallo "no se pudo leer el estado del techo de deuda"
  case "$est" in
    "$TECHO_APLICADO") log "  pase de techo (db/archivo/pases/pase-techo-credito.sh): aplicado" ;;
    "$TECHO_PENDIENTE") fallo "falta el pase de techo (estado $est; completo=$TECHO_APLICADO): correr antes db/archivo/pases/pase-techo-credito.sh" ;;
    *) fallo "estado a medias del techo de deuda ($est; completo=$TECHO_APLICADO): revisar la base antes de seguir" ;;
  esac

  # 4) Estado de la capacidad: pendiente; aplicada = ya se corrio; cualquier otra cosa = a medias.
  est=$(estado_capacidad) || fallo "no se pudo leer el estado de la capacidad de pago"
  case "$est" in
    "$CAP_PENDIENTE") log "  capacidad de pago: pendiente (columna no existe, 0.30 fijo en 3 rutinas, EDITAR con 10 parametros)" ;;
    "$CAP_APLICADO") fallo "la capacidad de pago YA ESTA APLICADA ($est): no se repite" ;;
    *) fallo "estado a medias de la capacidad de pago ($est; pendiente=$CAP_PENDIENTE, aplicada=$CAP_APLICADO): revisar la base antes de seguir" ;;
  esac

  # 5) Exactamente una politica vigente (la que usan las ventas hoy).
  vigentes=$(sqla "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE VIGENTE = 1") || fallo "no se pudo leer la politica vigente"
  [ "$vigentes" = 1 ] || fallo "debe haber exactamente 1 politica vigente (hay $vigentes); no se cambio nada"
  log "  politica vigente: 1 (se conserva igual tras el pase)"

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
  log "  cuentas $DB_APP_USER en el servidor: $n_cuentas (sus EXECUTE no deben cambiar)"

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
    echo "-- Grants de $DB_APP_USER ANTES del pase capacidad-credito ($(date '+%F %T')). Generado por pase-capacidad-credito.sh."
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

# Control: la capacidad no agrega ni cambia permisos de rutina, la politica vigente ni
# ninguna otra politica (historica o borrador).
f_control() {
  local permisos_despues vig_despues pol_despues
  permisos_despues=$(huella_permisos) || return 1
  echo "huella PERMISO_POR_RUTINA, antes: $PERMISOS_ANTES"
  echo "huella PERMISO_POR_RUTINA, despues: $permisos_despues"
  [ "$PERMISOS_ANTES" = "$permisos_despues" ] || { echo "PERMISO_POR_RUTINA cambio"; return 1; }
  vig_despues=$(huella_vigente) || return 1
  echo "politica vigente, antes: $VIGENTE_ANTES"
  echo "politica vigente, despues: $vig_despues"
  [ "$VIGENTE_ANTES" = "$vig_despues" ] && [ "$vig_despues" != SIN_VIGENTE ] || { echo "politica vigente cambio"; return 1; }
  pol_despues=$(huella_politicas) || return 1
  echo "politicas (todas las filas), antes: $POLITICAS_ANTES"
  echo "politicas (todas las filas), despues: $pol_despues"
  [ "$POLITICAS_ANTES" = "$pol_despues" ] || { echo "las politicas cambiaron"; return 1; }
}

# Confirma la capacidad: columna + CHECK, 1 solo 0.30 no queda, EDITAR con 11 parametros,
# CAPACIDAD_PCT = 30 en todas las filas y en la vigente, y guarda SP_EXIGIR_PERMISO en las seis rutinas.
f_verificar_capacidad() {
  local est filas vig n_guardas guarda_sql="" n
  est=$(estado_capacidad) || return 1
  echo "estado capacidad (columna|CHECK|0.30|parametros EDITAR) = $est (esperado $CAP_APLICADO)"
  [ "$est" = "$CAP_APLICADO" ] || return 1

  filas=$(sqla "SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE CAPACIDAD_PCT <> 30.00") || return 1
  echo "filas de POLITICAS_CREDITO con CAPACIDAD_PCT distinto de 30: $filas (esperado 0)"
  [ "$filas" = 0 ] || return 1
  vig=$(sqla "SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE VIGENTE = 1") || return 1
  echo "CAPACIDAD_PCT de la politica vigente: $vig (esperado 30.00)"
  [ "$vig" = 30.00 ] || return 1

  for n in "${CAP_RUTINAS[@]}"; do
    [ -n "$guarda_sql" ] && guarda_sql+=" OR "
    guarda_sql+="(ROUTINE_NAME='$n' AND LOCATE(\"CALL SP_EXIGIR_PERMISO('$n')\", ROUTINE_DEFINITION) > 0)"
  done
  n_guardas=$(sqla "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ($guarda_sql)") || return 1
  echo "guardas SP_EXIGIR_PERMISO en las ${#CAP_RUTINAS[@]} rutinas de la capacidad: $n_guardas de ${#CAP_RUTINAS[@]}"
  [ "$n_guardas" = "${#CAP_RUTINAS[@]}" ] || return 1
}

# check-app-sps: cada rutina que llama la app existe y tiene el permiso del mapeo.
f_check_app() {
  env DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_NAME="$DB_NAME" \
    DB_ADMIN_USER="$DB_ADMIN_USER" DB_ADMIN_PASSWORD="$DB_ADMIN_PASSWORD" bash db/check-app-sps.sh
}

f_orden() { bash db/verificar-orden-triggers.sh; }

f_esquema() { bash db/verificar-esquema.sh; }

main() {
  local m total n s rc p grants_huella
  log "PASE CAPACIDAD-CREDITO de $DB_NAME en $DB_HOST:$DB_PORT (ensayo=$PASE_ENSAYO)"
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

  # Paso 1: respaldo + grants de cada cuenta balbu_app + huellas. Solo se acepta si el dump termina bien.
  # Hasta el paso 2 no se cambia nada: el plan B no se muestra todavia.
  RESPALDO="$PASE_DIR/respaldo-$DB_NAME-$(date +%Y%m%d-%H%M%S).sql"
  GRANTS_ANTES="$PASE_DIR/grants-$DB_APP_USER-antes-$(date +%Y%m%d-%H%M%S).sql"
  correr "1 respaldo" "$PASE_DIR/1-respaldo.err" f_respaldo || fallo "el respaldo o los grants de $DB_APP_USER no se guardaron"
  RESPALDO_OK=1
  log "  respaldo: $RESPALDO ($(du -h "$RESPALDO" | cut -f1))"
  log "  grants de $DB_APP_USER antes del pase: $GRANTS_ANTES ($(grep -c '^GRANT ' "$GRANTS_ANTES") GRANT)"
  GRANTS_HUELLA_ANTES=$(huella_grants) || fallo "no se pudo leer la huella de grants antes del pase"
  log "  huella de grants de $DB_APP_USER antes: $GRANTS_HUELLA_ANTES"
  PERMISOS_ANTES=$(huella_permisos) || fallo "no se pudo leer la huella de PERMISO_POR_RUTINA antes del pase"
  log "  huella de PERMISO_POR_RUTINA antes: $PERMISOS_ANTES"
  VIGENTE_ANTES=$(huella_vigente) || fallo "no se pudo leer la politica vigente antes del pase"
  log "  huella de la politica vigente antes: $VIGENTE_ANTES"
  POLITICAS_ANTES=$(huella_politicas) || fallo "no se pudo leer las politicas antes del pase"
  log "  huella de todas las politicas antes: $POLITICAS_ANTES"

  # Desde aca el pase escribe en la base: un fallo muestra el plan B.
  CAMBIOS_OK=1
  # Paso 2: migracion de la capacidad (DROP + CREATE de seis rutinas, columna y CHECK).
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
  grants_huella=$(huella_grants) || fallo "no se pudo leer la huella de grants despues del pase"
  log "  huella de grants de $DB_APP_USER despues: $grants_huella"
  if [ "$grants_huella" != "$GRANTS_HUELLA_ANTES" ]; then
    log "  EXECUTE de $DB_APP_USER distintos antes y despues del paso 4 (huellas arriba)"
    fallo "$MSG_CONTROL"
  fi

  correr "5 control (permisos, politica vigente y politicas iguales)" "$PASE_DIR/5-control.log" f_control \
    || fallo "$MSG_CONTROL"

  correr "6 verificar capacidad (columna, 30 en todas las filas, sin 0.30, 11 parametros, guardas)" \
    "$PASE_DIR/6-capacidad.log" f_verificar_capacidad \
    || fallo "la verificacion de la capacidad no quedo completa"
  log "  CAPACIDAD_PCT = 30 en todas las filas (la vigente tambien): OK"

  correr "7 check-app-sps (la app encuentra cada rutina con su permiso)" "$PASE_DIR/7-check-app.log" f_check_app \
    || fallo "check-app-sps no pasa"

  correr "8 orden de triggers" "$PASE_DIR/8-orden.log" f_orden \
    || fallo "el orden de triggers no es el esperado"

  # Paso 9: INFORMATIVO. Su resultado no frena el pase.
  if correr "9 verificar-esquema (informativo)" "$PASE_DIR/9-esquema.log" f_esquema; then
    log "  verificar-esquema: sin diferencias (informativo)"
  else
    log "  verificar-esquema: diferencias o no pudo correr. INFORMATIVO: NO frena el pase."
    log "  Detalle en $PASE_DIR/9-esquema.log (CHECKS y RUTINAS deben salir sin diferencias)."
  fi

  total=$(( $(date +%s) - TS_INICIO ))
  log "RESUMEN DE TIEMPOS:"
  for p in ${PASOS[@]+"${PASOS[@]}"}; do
    IFS='|' read -r n s rc <<< "$p"
    log "  $n: ${s} s (rc=$rc)"
  done
  log "Total: ${total} s. Respaldo: $RESPALDO. Log: $LOG"
  log "PASE CAPACIDAD-CREDITO TERMINADO. El 30 % sigue igual hasta que lo cambies en Reglas de credito."
}

main "$@"
