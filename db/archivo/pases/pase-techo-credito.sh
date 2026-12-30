#!/usr/bin/env bash
# Pase chico a produccion de BALBU_TECH: techo de deuda editable (odd techo-credito-editable,
# T3 / S6). Migracion 2027-01-01-techo-credito.sql: 45_SP_TOPE_CREDITO_CLIENTE y
# 45_SP_FIJAR_TOPE_CREDITO_CLIENTE toman el techo de LIMITE_CLIENTE de la politica vigente
# (ya no LEAST(..., 100000) fijo). NO agrega columnas, permisos ni procedimientos.
#
# Uso (desde la carpeta del repo, una sola linea):
#   env DB_ADMIN_PASSWORD=$p bash db/archivo/pases/pase-techo-credito.sh
# Guia para el dueno: db/archivo/pases/PASE-TECHO-CREDITO.md
#
# Requiere el pase de topes (db/archivo/pases/pase-topes-credito.sh) y el de reglas (db/archivo/pases/pase-reglas-credito.sh)
# ya aplicados. Si falta uno, o si el lote de techo esta a medias, o si ya se aplico, se detiene
# antes de cambiar nada. Con turno de caja abierto, se detiene.
#
# Parametros (variables de entorno; por defecto = produccion):
#   DB_HOST=127.0.0.1  DB_PORT=3306  DB_NAME=BALBU_TECH
#   DB_ADMIN_USER=balbu_admin  DB_APP_USER=balbu_app
#   GRANTS_VIA=sudo    root por socket con sudo (produccion). Otro valor: clave
#                      (solo ensayo: root con contrasena, DB_ROOT_PASSWORD).
#   DB_ADMIN_PASSWORD  contrasena de balbu_admin; si falta se pide sin mostrarla.
#   PASE_DIR=...       carpeta del respaldo y del log (por defecto ~/pase-techo-credito-FECHA)
#
# Solo ENSAYO en el laboratorio (nunca en produccion):
#   PASE_ENSAYO=1 DB_HOST=127.0.0.1 DB_PORT=3310   (rechaza cualquier otro puerto)
#   PASE_MIGRACIONES_DIR=...  carpeta alternativa de migraciones, para forzar un fallo
#   PASE_APP_CERRADA=SI       sin terminal, confirma que la app esta cerrada
#
# Orden: preflight (sin cambios) -> 1 respaldo + huellas -> 2 migracion -> 3 guardas ->
# 4 grants (cada cuenta balbu_app; los EXECUTE no deben cambiar) -> 5 control (permisos de
# rutina y politica vigente iguales) -> 6 verificar techo (estado, guardas, limite) ->
# 7 check-app-sps (PASS) -> 8 orden de triggers -> 9 verificar-esquema (informativo).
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
PASE_DIR="${PASE_DIR:-$HOME/pase-techo-credito-$(date +%Y%m%d-%H%M%S)}"
# Marca que se pasa a "sudo env" como DB_ROOT_PASSWORD: root entra por socket
# (auth unix_socket), que ignora la contrasena; solo hace falta que no este vacia.
RAIZ_SOCKET_MARCA="socket-sudo"

# Lote del pase: una migracion, con su rollback al lado.
MIGRACIONES=(
  2027-01-01-techo-credito.sql
)

# Prerrequisitos (estados completos, iguales a los de sus pases).
TOPES_ESTADO_APLICADO="3|4|3|2|1|2"
RGL_APLICADO="4|1|1|1|14|14"
# Estado del techo: [rutinas con 100000 en el cuerpo | rutinas con IFNULL(LIMITE_CLIENTE, 0.00)].
# Pendiente = 2|0 (como en modulos/45 antes del techo); aplicado = 0|2. Otra cosa = a medias.
TECHO_PENDIENTE="2|0"
TECHO_APLICADO="0|2"
TECHO_RUTINAS=(45_SP_TOPE_CREDITO_CLIENTE 45_SP_FIJAR_TOPE_CREDITO_CLIENTE)
MSG_CONTROL="el pase cambio grants, permisos o politica que no debia tocar"
# Lista SQL de nombres ('a','b',...) para IN (...).
en_lista() { local r="" n; for n in "$@"; do r+="${r:+,}'$n'"; done; printf '%s' "$r"; }
LISTA_TECHO="$(en_lista "${TECHO_RUTINAS[@]}")"

mkdir -p "$PASE_DIR"
LOG="$PASE_DIR/pase.log"
TS_INICIO=$(date +%s)
RESPALDO=""
GRANTS_ANTES=""
RESPALDO_OK=0
# 1 justo antes del primer paso que escribe en la base (la migracion). Solo entonces el
# plan B (borrar y restaurar) tiene sentido.
CAMBIOS_OK=0
VIGENTE_ANTES=""
PERMISOS_ANTES=""
GRANTS_HUELLA_ANTES=""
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
  for f in "$MIG_DIR"/2027-01-01-*.sql; do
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

# Huella de TODO PERMISO_POR_RUTINA: el techo no agrega ni cambia permisos.
huella_permisos() {
  local out
  out=$(sqla "SELECT CONCAT_WS('|', RUTINA, PERMISO, EXIGIR) FROM PERMISO_POR_RUTINA ORDER BY RUTINA, PERMISO, EXIGIR") || return 1
  printf '%s\n' "$out" | md5sum | cut -c1-16
}

# Huella de la politica VIGENTE y de su tabla de tasas: el pase no debe cambiar sus valores.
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
  sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ($LISTA_TECHO) AND LOCATE('100000', ROUTINE_DEFINITION) > 0), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ROUTINE_NAME IN ($LISTA_TECHO) AND LOCATE('IFNULL(LIMITE_CLIENTE, 0.00)', ROUTINE_DEFINITION) > 0))"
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

  # 1) Pase de topes aplicado (prerrequisito, igual que pase-reglas-credito.sh).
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

  # 2) Pase de reglas aplicado (prerrequisito: el techo vive en la politica con ESTADO).
  est=$(estado_reglas) || fallo "no se pudo leer el estado del lote de reglas"
  [ "$est" = "$RGL_APLICADO" ] \
    || fallo "falta el lote de reglas de credito (estado $est; completo=$RGL_APLICADO): correr antes db/archivo/pases/pase-reglas-credito.sh"
  log "  pase de reglas (db/archivo/pases/pase-reglas-credito.sh): aplicado"

  # 3) Estado del techo: pendiente o aplicado; cualquier otra cosa = a medias.
  est=$(estado_techo) || fallo "no se pudo leer el estado del techo de deuda"
  case "$est" in
    "$TECHO_PENDIENTE") log "  techo de deuda: pendiente (las dos rutinas aun tienen 100000)" ;;
    "$TECHO_APLICADO") fallo "el techo de deuda YA ESTA APLICADO ($est): no se repite" ;;
    *) fallo "estado a medias del techo de deuda ($est; pendiente=$TECHO_PENDIENTE, aplicado=$TECHO_APLICADO): revisar la base antes de seguir" ;;
  esac

  # 4) Exactamente una politica vigente (la que usan las ventas hoy).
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
    echo "-- Grants de $DB_APP_USER ANTES del pase techo-credito ($(date '+%F %T')). Generado por pase-techo-credito.sh."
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

# Control: el techo no agrega ni cambia permisos de rutina ni la politica vigente.
f_control() {
  local permisos_despues vig_despues
  permisos_despues=$(huella_permisos) || return 1
  echo "huella PERMISO_POR_RUTINA, antes: $PERMISOS_ANTES"
  echo "huella PERMISO_POR_RUTINA, despues: $permisos_despues"
  [ "$PERMISOS_ANTES" = "$permisos_despues" ] || { echo "PERMISO_POR_RUTINA cambio"; return 1; }
  vig_despues=$(huella_vigente) || return 1
  echo "politica vigente, antes: $VIGENTE_ANTES"
  echo "politica vigente, despues: $vig_despues"
  [ "$VIGENTE_ANTES" = "$vig_despues" ] && [ "$vig_despues" != SIN_VIGENTE ] || { echo "politica vigente cambio"; return 1; }
}

# Confirma el techo: las dos rutinas sin 100000 y con LIMITE_CLIENTE; guarda CALL
# SP_EXIGIR_PERMISO en las dos (la migracion las recrea sin guarda y el paso 3 la reinyecta).
f_verificar_techo() {
  local est n_guardas guarda_sql="" n lim
  est=$(estado_techo) || return 1
  echo "estado techo (100000|LIMITE_CLIENTE) = $est (esperado $TECHO_APLICADO)"
  [ "$est" = "$TECHO_APLICADO" ] || return 1

  for n in "${TECHO_RUTINAS[@]}"; do
    [ -n "$guarda_sql" ] && guarda_sql+=" OR "
    guarda_sql+="(ROUTINE_NAME='$n' AND LOCATE(\"CALL SP_EXIGIR_PERMISO('$n')\", ROUTINE_DEFINITION) > 0)"
  done
  n_guardas=$(sqla "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_TYPE='PROCEDURE' AND ($guarda_sql)") || return 1
  echo "guardas SP_EXIGIR_PERMISO en las ${#TECHO_RUTINAS[@]} rutinas del techo: $n_guardas de ${#TECHO_RUTINAS[@]}"
  [ "$n_guardas" = "${#TECHO_RUTINAS[@]}" ] || return 1

  lim=$(sqla "SELECT LIMITE_CLIENTE FROM POLITICAS_CREDITO WHERE VIGENTE = 1") || return 1
  echo "limite general (LIMITE_CLIENTE) de la politica vigente: $lim"
  [ -n "$lim" ] || return 1
}

# check-app-sps: cada rutina que llama la app existe y tiene el permiso del mapeo.
f_check_app() {
  env DB_HOST="$DB_HOST" DB_PORT="$DB_PORT" DB_NAME="$DB_NAME" \
    DB_ADMIN_USER="$DB_ADMIN_USER" DB_ADMIN_PASSWORD="$DB_ADMIN_PASSWORD" bash db/check-app-sps.sh
}

f_orden() { bash db/verificar-orden-triggers.sh; }

f_esquema() { bash db/verificar-esquema.sh; }

main() {
  local m total n s rc p grants_huella lim
  log "PASE TECHO-CREDITO de $DB_NAME en $DB_HOST:$DB_PORT (ensayo=$PASE_ENSAYO)"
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
  lim=$(sqla "SELECT LIMITE_CLIENTE FROM POLITICAS_CREDITO WHERE VIGENTE = 1") \
    || fallo "no se pudo leer LIMITE_CLIENTE de la politica vigente antes del pase"
  log "  limite general (LIMITE_CLIENTE) de la politica vigente: $lim"
  plan_b referencia

  # Desde aca el pase escribe en la base: un fallo muestra el plan B.
  CAMBIOS_OK=1
  # Paso 2: migracion del techo (dos procedimientos, DROP + CREATE).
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

  correr "5 control (permisos de rutina y politica vigente iguales)" "$PASE_DIR/5-control.log" f_control \
    || fallo "$MSG_CONTROL"

  correr "6 verificar techo (dos rutinas sin 100000, guardas, limite vigente)" \
    "$PASE_DIR/6-techo.log" f_verificar_techo \
    || fallo "la verificacion del techo no quedo completa"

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
  log "PASE TECHO-CREDITO TERMINADO. El limite general no cambia: sigue igual hasta que lo subas en Reglas de credito."
}

main "$@"
