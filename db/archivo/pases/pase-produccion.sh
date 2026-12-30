#!/usr/bin/env bash
# Pase a produccion de BALBU_TECH: credito, caja y formularios.
#
# Uso (desde la carpeta del repo, una sola linea):
#   bash db/archivo/pases/pase-produccion.sh
# Guia para el dueno: db/archivo/pases/PASE-PRODUCCION.md
#
# Parametros (variables de entorno; por defecto = produccion):
#   DB_HOST=127.0.0.1  DB_PORT=3306  DB_NAME=BALBU_TECH
#   DB_ADMIN_USER=balbu_admin  DB_APP_USER=balbu_app
#   GRANTS_VIA=sudo    root por socket con sudo (produccion). Otro valor: clave
#                      (solo ensayo: root con contrasena, DB_ROOT_PASSWORD).
#   PASE_DIR=...       carpeta del respaldo y del log (por defecto ~/pase-produccion-FECHA)
#
# Solo ENSAYO en el laboratorio (nunca en produccion):
#   PASE_ENSAYO=1 DB_HOST=127.0.0.1 DB_PORT=3310   (rechaza cualquier otro puerto)
#   PASE_MIGRACIONES_DIR=...  carpeta alternativa de migraciones, para forzar un fallo
#   PASE_APP_CERRADA=SI       sin terminal, confirma que la app esta cerrada
#
# Orden: preflight (sin cambios) -> 1 respaldo -> 2 migraciones (19) ->
# 3 guardas -> 4 grants -> 5 mapear permisos -> 6 EXIGIR de SP_RESUMEN_VENTAS_DIA ->
# 7 orden de triggers (obligatorio) -> 8 verificar-esquema (informativo).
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
PASE_DIR="${PASE_DIR:-$HOME/pase-produccion-$(date +%Y%m%d-%H%M%S)}"
# Marca que se pasa a "sudo env" como DB_ROOT_PASSWORD: root entra por socket
# (auth unix_socket), que ignora la contrasena; solo hace falta que no este vacia.
RAIZ_SOCKET_MARCA="socket-sudo"

# Orden de AUTORIA (primer commit de cada archivo), no orden por nombre. Varias
# migraciones recrean las mismas rutinas (p. ej. 45_SP_CREAR_FINANCIAMIENTO): por
# nombre, 2026-12-24-credito-quincenal corre despues de calendario/dia-pago y
# pisa sus cambios (P_DIA_PAGO, validacion de calendario, mora). Cada archivo
# nuevo de este rango debe agregarse aqui en su lugar de autoria.
MIGRACIONES=(
  2026-12-16-clientes-cedula.sql
  2026-12-16-credito-esquema.sql
  2026-12-20-credito-abonos.sql
  2026-12-19-credito-perfil.sql
  2026-12-21-credito-politica-a2a.sql
  2026-12-22-credito-autorizacion-a2b.sql
  2026-12-23-credito-tasa-plazo.sql
  2026-12-23-credito-capacidad.sql
  2026-12-23-credito-monto-maximo.sql
  2026-12-24-credito-quincenal.sql
  2026-12-24-credito-mora-capacidad.sql
  2026-12-24-credito-favorable.sql
  2026-12-24-login-concurrencia.sql
  2026-12-24-credito-calendario.sql
  2026-12-24-credito-dia-pago.sql
  2026-12-25-caja-abierta-para-vender.sql
  2026-12-25-credito-antiguedad.sql
  2026-12-25-resumen-ventas-dia.sql
  2026-12-26-turno-venta-bloqueo.sql
)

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
           db/mapear-permisos.sql db/verificar-orden-triggers.sh db/verificar-esquema.sh; do
    [ -f "$f" ] || fallo "falta $f en el repo"
  done
  [ "${#MIGRACIONES[@]}" -eq 19 ] || fallo "la lista de migraciones no tiene 19 entradas"
  for m in "${MIGRACIONES[@]}"; do
    [ -f "$MIG_DIR/$m" ] || fallo "falta la migracion $MIG_DIR/$m"
  done
  # Ninguna migracion del rango del pase puede quedar fuera de la lista (no se aplicaria).
  local f n en_lista
  for f in "$MIG_DIR"/2026-12-*.sql; do
    [ -f "$f" ] || continue
    n=$(basename "$f")
    [[ "$n" == *-rollback.sql ]] && continue
    [[ "$n" =~ ^2026-12-(1[6-9]|2[0-6])- ]] || continue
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

preflight() {
  log "PREFLIGHT (no cambia nada)"
  local usuario existe grants est abiertos r rc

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

  # Marcas de las migraciones: columna, tabla, rutina nueva y cuerpo de 21_SP_INICIAR_VENTA.
  est=$(sqla "SELECT CONCAT(
      (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='CLIENTES' AND COLUMN_NAME='CEDULA'), '|',
      (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA='$DB_NAME' AND TABLE_NAME='POLITICAS_CREDITO'), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_NAME='SP_RESUMEN_VENTAS_DIA'), '|',
      (SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA='$DB_NAME' AND ROUTINE_NAME='21_SP_INICIAR_VENTA' AND ROUTINE_DEFINITION LIKE '%TURNO DE CAJA ABIERTO%'))") \
    || fallo "no se pudieron leer las marcas de migracion"
  case "$est" in
    "0|0|0|0") log "  migraciones: ninguna aplicada (correcto)" ;;
    "1|1|1|1") fallo "la base ya esta migrada (las 4 marcas estan): el pase no se repite" ;;
    *) fallo "estado de migracion parcial (marcas $est): revisar la base antes de seguir" ;;
  esac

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

  # S17: el pase recorta CADA cuenta balbu_app (p. ej. '%' y 'localhost'). Sin ninguna, no hay nada que recortar: se corta aqui, sin cambios.
  n_cuentas=$(root_sql "SELECT COUNT(*) FROM mysql.user WHERE User='$DB_APP_USER'" 2> "$PASE_DIR/pf-cuentas.err") \
    || fallo "no se pudo leer mysql.user como root: $(head -c 300 "$PASE_DIR/pf-cuentas.err")"
  [ "$n_cuentas" -ge 1 ] 2>/dev/null || fallo "no existe ninguna cuenta $DB_APP_USER en el servidor (no se cambio nada)"
  log "  cuentas $DB_APP_USER en el servidor: $n_cuentas (cada una recibe los grants minimos)"

  bash db/verificar-orden-triggers.sh > "$PASE_DIR/pf-orden.log" 2>&1 && rc=0 || rc=$?
  [ "$rc" -ne 2 ] || fallo "verificar-orden-triggers no puede consultar la base: ver $PASE_DIR/pf-orden.log"
  log "  verificar-orden-triggers (solo lectura): conexion OK (rc=$rc)"

  if [ -t 0 ]; then
    read -r -p "Confirmo que la app esta CERRADA en TODAS las PC (escribi SI): " r || r=""
    [ "$r" = SI ] || fallo "no confirmado: la app no esta cerrada en todas las PC"
  else
    [ "${PASE_APP_CERRADA:-}" = SI ] || fallo "sin terminal: hace falta PASE_APP_CERRADA=SI (app cerrada en todas las PC)"
  fi
  log "  app cerrada en todas las PC: confirmado"
  log "PREFLIGHT OK: todo listo, nada cambiado todavia"
}

# SQL como root: el mismo canal que los grants (socket con sudo, o clave en el ensayo).
root_sql() { # <sql>
  if [ "$GRANTS_VIA" = sudo ]; then
    sudo mariadb -N -B -e "$1"
  else
    MYSQL_PWD="$DB_ROOT_PASSWORD" mariadb -h "$DB_HOST" -P "$DB_PORT" -u root -N -B -e "$1"
  fi
}

# Guarda los grants de CADA cuenta de la app (una por host en mysql.user) ANTES
# del pase. El archivo, aplicado tal cual, quita lo que el pase agrego sobre la
# base y deja lo que habia en cada cuenta.
# - Grants de tabla/columna/base/global: SHOW GRANTS (sin rutinas). Las filas de
#   mysql.tables_priv y columns_priv se borran antes: DROP DATABASE no las quita,
#   y MariaDB guarda tambien en tables_priv los GRANT por columna.
# - EXECUTE por rutina: filas de mysql.procs_priv tal cual. Se insertan directo
#   porque GRANT sobre una rutina que ya no existe falla (ERROR 1305) y cortaria
#   el plan B a medio camino.
guardar_grants_app() { # <archivo>
  local out=$1 hosts h n
  hosts=$(root_sql "SELECT Host FROM mysql.user WHERE User='$DB_APP_USER' ORDER BY Host") || return 1
  [ -n "$hosts" ] || { echo "no hay cuentas $DB_APP_USER en mysql.user" >&2; return 1; }
  n=$(root_sql "SELECT COUNT(*) FROM mysql.procs_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME'") || return 1
  {
    echo "-- Grants de $DB_APP_USER ANTES del pase ($(date '+%F %T')). Generado por pase-produccion.sh."
    echo "-- procs_priv de $DB_APP_USER en $DB_NAME antes del pase: $n fila(s)."
    echo "-- Cuentas: $(printf '%s' "$hosts" | tr '\n' ' ')"
    echo "-- 1) Quita los grants sobre $DB_NAME que el pase pudo agregar (todas las cuentas)."
    echo "DELETE FROM mysql.procs_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME';"
    echo "DELETE FROM mysql.tables_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME';"
    echo "DELETE FROM mysql.columns_priv WHERE User='$DB_APP_USER' AND Db='$DB_NAME';"
    echo "DELETE FROM mysql.db WHERE User='$DB_APP_USER' AND Db='$DB_NAME';"
    # Sin este FLUSH, los GRANT de abajo se calculan desde la cache ACL vieja (con
    # el UPDATE de RUTA_DOCUMENTO del pase) y lo escriben de nuevo en tables_priv.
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

f_mapear() {
  mariadb -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" \
    --default-character-set=utf8mb4 "$DB_NAME" < db/mapear-permisos.sql
}

f_exigir() {
  sqla "UPDATE PERMISO_POR_RUTINA SET EXIGIR=1 WHERE RUTINA='SP_RESUMEN_VENTAS_DIA' AND PERMISO='CONSULTAR_CAJA'" || return 1
  local r
  r=$(sqla "SELECT CONCAT(PERMISO,'|',EXIGIR) FROM PERMISO_POR_RUTINA WHERE RUTINA='SP_RESUMEN_VENTAS_DIA'") || return 1
  echo "SP_RESUMEN_VENTAS_DIA -> $r"
  [ "$r" = "CONSULTAR_CAJA|1" ]
}

f_orden() { bash db/verificar-orden-triggers.sh; }

f_esquema() { bash db/verificar-esquema.sh; }

main() {
  local m n s rc total
  log "PASE A PRODUCCION de $DB_NAME en $DB_HOST:$DB_PORT (ensayo=$PASE_ENSAYO)"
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

  # Paso 1: respaldo. Solo se acepta si el dump termina con "-- Dump completed".
  RESPALDO="$PASE_DIR/respaldo-$DB_NAME-$(date +%Y%m%d-%H%M%S).sql"
  GRANTS_ANTES="$PASE_DIR/grants-$DB_APP_USER-antes-$(date +%Y%m%d-%H%M%S).sql"
  correr "1 respaldo" "$PASE_DIR/1-respaldo.err" f_respaldo || fallo "el respaldo o los grants de $DB_APP_USER no se guardaron"
  RESPALDO_OK=1
  log "  respaldo: $RESPALDO ($(du -h "$RESPALDO" | cut -f1))"
  log "  grants de $DB_APP_USER antes del pase: $GRANTS_ANTES ($(grep -c '^GRANT ' "$GRANTS_ANTES") GRANT)"
  plan_b referencia

  # Paso 2: migraciones en el orden de autoria de MIGRACIONES (no por nombre);
  # se detiene en el primer error.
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
  correr "4 grants ($DB_APP_USER)" "$PASE_DIR/4-grants.log" f_grants \
    || fallo "aplicar-grants fallo"

  correr "5 mapear permisos" "$PASE_DIR/5-mapear.log" f_mapear \
    || fallo "mapear-permisos fallo"

  correr "6 EXIGIR SP_RESUMEN_VENTAS_DIA" "$PASE_DIR/6-exigir.log" f_exigir \
    || fallo "no quedo EXIGIR=1 para SP_RESUMEN_VENTAS_DIA (CONSULTAR_CAJA)"

  correr "7 orden de triggers" "$PASE_DIR/7-orden.log" f_orden \
    || fallo "el orden de triggers no es el esperado"

  # Paso 8: INFORMATIVO. Su resultado no frena el pase.
  if correr "8 verificar-esquema (informativo)" "$PASE_DIR/8-esquema.log" f_esquema; then
    log "  verificar-esquema: sin diferencias (informativo)"
  else
    log "  verificar-esquema: diferencias o no pudo correr. INFORMATIVO: NO frena el pase."
    log "  Detalle en $PASE_DIR/8-esquema.log (corregir modulos/ aparte)."
  fi

  total=$(( $(date +%s) - TS_INICIO ))
  log "RESUMEN DE TIEMPOS:"
  for p in ${PASOS[@]+"${PASOS[@]}"}; do
    IFS='|' read -r n s rc <<< "$p"
    log "  $n: ${s} s (rc=$rc)"
  done
  log "Total: ${total} s. Respaldo: $RESPALDO. Log: $LOG"
  log "PASE TERMINADO. AHORA: instalar la app NUEVA (build de main) en cada PC."
  log "Para vender hay que ABRIR LA CAJA: sin turno abierto no se inicia ninguna venta."
}

main "$@"
