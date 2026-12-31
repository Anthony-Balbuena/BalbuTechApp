#!/usr/bin/env bash
# Read-only preflight and backup only; migration and database writes remain disabled.
if [[ ${DB_HOST-} != 127.0.0.1 || ${DB_PORT-} != 3306 || ${DB_NAME-} != BALBU_TECH ]]; then
  printf '%s\n' 'ERROR: destino invalido; use DB_HOST=127.0.0.1 DB_PORT=3306 DB_NAME=BALBU_TECH.' >&2
  exit 1
fi
if [[ ${PASE_APP_CERRADA-} != SI ]]; then
  printf '%s\n' 'ERROR: cierre la app en todas las PC y confirme PASE_APP_CERRADA=SI.' >&2
  exit 1
fi
# Socket mode is opt-in. Listener evidence is a point-in-time gate, not a lock.
if [[ ${PASE_SOCKET-} == SI ]]; then
  unset MYSQL_PWD DB_ADMIN_PASSWORD DB_ADMIN_USER
  listener_identity() {
    local tcp unix line state recv send addr peer rest pid1='' pid2 stat tail
    local re='^users:\(\("mariadbd",pid=([0-9]+),fd=[0-9]+\)\)$'
    local unix_re='users:\(\("mariadbd",pid=([0-9]+),fd=[0-9]+\)\)$'
    tcp=$(sudo -n ss -H -ltnp '( sport = :3306 )' 2>/dev/null) || return 1
    unix=$(sudo -n ss -H -lxnp 2>/dev/null) || return 1
    [[ -n $tcp ]] || return 1
    local ipv4=0 ipv6=0
    while IFS= read -r line; do
      read -r state recv send addr peer rest <<< "$line"
      [[ $state == LISTEN && $rest =~ $re ]] || return 1
      pid2=${BASH_REMATCH[1]}
      [[ -z $pid1 || $pid1 == "$pid2" ]] || return 1
      pid1=$pid2
      case $addr in
        0.0.0.0:3306|127.0.0.1:3306) ((ipv4+=1)) ;;
        '[::]:3306'|'[::1]:3306') ((ipv6+=1)) ;;
        *) return 1 ;;
      esac
    done <<< "$tcp"
    [[ $ipv4 == 1 && $ipv6 -le 1 ]] || return 1
    local matches=0
    while IFS= read -r line; do
      # Unix ss columns: type state recv send path inode peer inode users.
      local typ path inode owner
      read -r typ state recv send path inode <<< "$line"
      [[ $path == /run/mysqld/mysqld.sock ]] || continue
      ((matches+=1))
      [[ $typ == u_str && $state == LISTEN && $line != *'users:'*'users:'* && $line =~ $unix_re ]] || return 1
      pid2=${BASH_REMATCH[1]}
    done <<< "$unix"
    [[ $matches == 1 && $pid1 == "$pid2" && $pid1 =~ ^[1-9][0-9]*$ ]] || return 1
    IFS= read -r stat < "/proc/$pid1/stat" || return 1
    [[ $stat == *') '* ]] || return 1
    tail=${stat##*) }
    local -a fields
    read -r -a fields <<< "$tail"
    [[ ${fields[19]-} =~ ^[0-9]+$ ]] || return 1
    printf '%s:%s\n' "$pid1" "${fields[19]}"
  }
  if ! socket_identity=$(listener_identity); then
    printf '%s\n' 'ERROR: no se pudo verificar el listener local.' >&2
    exit 1
  fi
  socket_client() {
    local client=$1 identity arg
    unset MYSQL_PWD
    shift
    identity=$(listener_identity) || return 1
    [[ $identity == "$socket_identity" ]] || return 1
    local -a args=(--no-defaults --protocol=SOCKET --socket=/run/mysqld/mysqld.sock)
    [[ $client == mariadb ]] && args+=(--database=BALBU_TECH)
    for arg in "$@"; do
      case $arg in
        --no-defaults|--protocol=TCP|--host=127.0.0.1|--port=3306|--user=*|--database=BALBU_TECH|BALBU_TECH) ;;
        *) args+=("$arg") ;;
      esac
    done
    [[ $client == mariadb-dump ]] && args+=(BALBU_TECH)
    sudo -n "$client" "${args[@]}"
  }
  mariadb() { socket_client mariadb "$@"; }
  mariadb-dump() { socket_client mariadb-dump "$@"; }
fi
if { [[ ${PASE_SOCKET-} != SI ]] && [[ -z ${DB_ADMIN_USER-} || -z ${DB_ADMIN_PASSWORD-} ]]; } ||
   ! identity=$(MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --protocol=TCP --host=127.0.0.1 --port=3306 \
     --user="$DB_ADMIN_USER" --database=BALBU_TECH --batch --skip-column-names \
     '--execute=SELECT DATABASE(), @@port;' 2>/dev/null) ||
   [[ $identity != $'BALBU_TECH\t3306' ]]; then
  printf '%s\n' 'ERROR: no se pudo verificar la identidad de BALBU_TECH:3306.' >&2
  exit 1
fi
# Positive prerequisites only: this does not classify absent or existing ID_MARCA.
schema_query="SELECT DATABASE() = 'BALBU_TECH' AND @@port = 3306 AND (SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('PROMOCIONES_CREDITO', 'MARCAS') AND TABLE_TYPE = 'BASE TABLE' AND ENGINE = 'InnoDB') = 2 AND (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND COLUMN_NAME IN ('ID_CATEGORIA', 'ID_PRODUCTO') AND DATA_TYPE = 'int' AND IS_NULLABLE = 'YES' AND COLUMN_TYPE NOT LIKE '%unsigned%') = 2 AND (SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'MARCAS' AND COLUMN_NAME = 'ID_MARCA' AND DATA_TYPE = 'int' AND COLUMN_TYPE NOT LIKE '%unsigned%' AND IS_NULLABLE = 'NO') = 1 AND (SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND CONSTRAINT_NAME = 'CK_PROMOCION_ALCANCE' AND CONSTRAINT_TYPE = 'CHECK') = 1;"
# SHOW CREATE and metadata share one client session; this is not atomic against
# concurrent privilege or schema changes. Never persist or print the DDL.
schema_query="${schema_query%;} AND (("
schema_query+="(SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND COLUMN_NAME = 'ID_MARCA') = 0 AND "
schema_query+="(SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND CONSTRAINT_NAME = 'FK_PROMOCION_MARCA') = 0 AND "
schema_query+="(SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND CONSTRAINT_NAME = 'CK_PROMOCION_ALCANCE' AND LOWER(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CHECK_CLAUSE, CHAR(96), ''), ' ', ''), CHAR(13), ''), CHAR(10), ''), CHAR(9), '')) IN ('id_categoriaisnullorid_productoisnull', '(id_categoriaisnullorid_productoisnull)')) = 1) OR ("
schema_query+="(SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND COLUMN_NAME = 'ID_MARCA' AND DATA_TYPE = 'int' AND IS_NULLABLE = 'YES' AND COLUMN_TYPE NOT LIKE '%unsigned%') = 1 AND "
schema_query+="(SELECT COUNT(*) FROM information_schema.CHECK_CONSTRAINTS WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND CONSTRAINT_NAME = 'CK_PROMOCION_ALCANCE' AND LOWER(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(CHECK_CLAUSE, CHAR(96), ''), ' ', ''), CHAR(13), ''), CHAR(10), ''), CHAR(9), '')) = '((id_categoriaisnotnull)+(id_productoisnotnull)+(id_marcaisnotnull)<=1)') = 1 AND "
schema_query+="(SELECT COUNT(*) FROM information_schema.TABLE_CONSTRAINTS WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND CONSTRAINT_NAME = 'FK_PROMOCION_MARCA' AND CONSTRAINT_TYPE = 'FOREIGN KEY') = 1 AND "
schema_query+="(SELECT COUNT(*) FROM information_schema.KEY_COLUMN_USAGE WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND CONSTRAINT_NAME = 'FK_PROMOCION_MARCA') = 1 AND "
schema_query+="(SELECT COUNT(*) FROM information_schema.KEY_COLUMN_USAGE WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND CONSTRAINT_NAME = 'FK_PROMOCION_MARCA' AND COLUMN_NAME = 'ID_MARCA' AND ORDINAL_POSITION = 1 AND POSITION_IN_UNIQUE_CONSTRAINT = 1 AND REFERENCED_TABLE_SCHEMA = DATABASE() AND REFERENCED_TABLE_NAME = 'MARCAS' AND REFERENCED_COLUMN_NAME = 'ID_MARCA') = 1 AND "
schema_query+="(SELECT COUNT(*) FROM information_schema.REFERENTIAL_CONSTRAINTS WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND CONSTRAINT_NAME = 'FK_PROMOCION_MARCA' AND UPDATE_RULE = 'RESTRICT' AND DELETE_RULE = 'RESTRICT') = 1));"
if ! schema=$(MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --protocol=TCP --host=127.0.0.1 --port=3306 \
    --user="$DB_ADMIN_USER" --database=BALBU_TECH --batch --skip-column-names \
    "--execute=SHOW CREATE TABLE BALBU_TECH.PROMOCIONES_CREDITO; $schema_query" 2>/dev/null) || [[ $schema != *$'\n1' ]]; then
  printf '%s\n' 'ERROR: no se pudieron verificar los prerequisitos de esquema.' >&2
  exit 1
fi
# A new private directory avoids replacing any existing backup or following an
# existing output-directory symlink. Failed or incomplete dumps remain as evidence.
umask 077
pase_dir=${PASE_DIR:-"$HOME/pase-promociones-marca-$(date +%Y%m%d-%H%M%S)"}
if ! mkdir -m 700 -- "$pase_dir" 2>/dev/null; then
  printf '%s\n' 'ERROR: no se pudo crear el directorio privado del respaldo.' >&2
  exit 1
fi
printf 'Directorio de evidencia: %q\n' "$pase_dir"
respaldo="$pase_dir/respaldo-BALBU_TECH.sql"
set -o noclobber
if ! MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb-dump --no-defaults --protocol=TCP --host=127.0.0.1 --port=3306 \
    --user="$DB_ADMIN_USER" --single-transaction --routines --triggers --events \
    --default-character-set=utf8mb4 BALBU_TECH > "$respaldo" 2>/dev/null ||
   [[ ! -s $respaldo ]] || [[ $(tail -n 1 -- "$respaldo") != '-- Dump completed'* ]]; then
  printf '%s\n' 'ERROR: no se pudo guardar el respaldo completo; conservar evidencia.' >&2
  exit 1
fi
# An empty metadata result can mean absence or insufficient visibility; it is
# not a schema classification or evidence that migration is compatible.
marca_query="SELECT COLUMN_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND COLUMN_NAME = 'ID_MARCA';"
if ! marca_columna=$(MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --protocol=TCP --host=127.0.0.1 --port=3306 \
    --user="$DB_ADMIN_USER" --database=BALBU_TECH --batch --skip-column-names \
    "--execute=$marca_query" 2>/dev/null) || [[ -n $marca_columna && $marca_columna != ID_MARCA ]]; then
  printf '%s\n' 'ERROR: no se pudo consultar la columna de marca; conservar evidencia.' >&2
  exit 1
fi
# Each field is hex of its SQL text representation; SQL NULL remains NULL,
# distinct from empty strings and the literal text "NULL". One line per row.
# These independent reads are evidence, not a validated restore or a
# transactionally consistent copy of the backup.
snapshot() {
  local tabla=$1 clave=$2 columnas=$3 archivo=${4:-$1} columna expresiones= separador=
  for columna in $columnas; do
    expresiones+="${separador}HEX(CAST($columna AS BINARY))"
    separador=', '
  done
  MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --protocol=TCP --host=127.0.0.1 --port=3306 \
    --user="$DB_ADMIN_USER" --database=BALBU_TECH --default-character-set=utf8mb4 --batch --skip-column-names \
    "--execute=SELECT $expresiones FROM $tabla ORDER BY $clave;" > "$pase_dir/$archivo.tsv" 2>/dev/null
}
if [[ $marca_columna == ID_MARCA ]] &&
   ! snapshot PROMOCIONES_CREDITO ID_PROMOCION 'ID_PROMOCION ID_MARCA' PROMOCIONES_CREDITO_MARCA; then
  printf '%s\n' 'ERROR: no se pudo capturar datos de credito; conservar evidencia.' >&2
  exit 1
fi
if ! snapshot POLITICAS_CREDITO ID_POLITICA 'ID_POLITICA NOMBRE INICIAL_MINIMA_PCT PLAZO_MAXIMO_MESES LIMITE_CLIENTE DIAS_GRACIA REQUIERE_APROBACION MONTO_APROBACION BLOQUEAR_SI_VENCIDO MORA_PCT INCREMENTO_TASA_PUNTOS INCREMENTO_TASA_MESES TOPE_FAVORABLE TOPE_ESTANDAR TOPE_ELEVADO CAPACIDAD_PCT VIGENTE ID_EMPLEADO_CREA FECHA_CREACION ESTADO BORRADOR_UNICO ID_EMPLEADO_PUBLICA FECHA_PUBLICACION' ||
   ! snapshot PROMOCIONES_CREDITO ID_PROMOCION 'ID_PROMOCION NOMBRE FECHA_INICIO FECHA_FIN INICIAL_MINIMA_PCT PLAZO_MAXIMO_MESES ID_CATEGORIA ID_PRODUCTO ESTADO ID_EMPLEADO_CREA FECHA_CREACION ID_EMPLEADO_ESTADO FECHA_ESTADO FECHA_ULTIMO_CAMBIO' ||
   ! snapshot TASAS_CREDITO ID_TASA 'ID_TASA ID_POLITICA ID_PROMOCION PLAZO_MIN_MESES PLAZO_MAX_MESES INICIAL_MIN_PCT INICIAL_MAX_PCT TASA_ANUAL' ||
   ! snapshot FINANCIAMIENTOS ID_FINANCIAMIENTO 'ID_FINANCIAMIENTO ID_VENTA ID_CLIENTE ID_POLITICA PRECIO_TOTAL INICIAL CAPITAL TASA_ANUAL FRECUENCIA PLAZO_MESES FECHA_INICIO ESTADO CONDICIONES ID_EMPLEADO_CREA ID_EMPLEADO_APRUEBA FECHA_CREACION FECHA_APROBACION MORA_PCT DIAS_GRACIA' ||
   ! snapshot FINANCIAMIENTO_LINEAS ID_LINEA 'ID_LINEA ID_FINANCIAMIENTO ID_DETALLE_VENTA MONTO ID_PROMOCION ID_TASA INICIAL_MINIMA_PCT PLAZO_MAXIMO_MESES TASA_ANUAL'; then
  printf '%s\n' 'ERROR: no se pudo capturar datos de credito; conservar evidencia.' >&2
  exit 1
fi
# Only account names and hosts, encoded as hex; this is not a grant backup.
cuentas="$pase_dir/cuentas-balbu_app.tsv"
cuentas_query="SELECT HEX(CAST(User AS BINARY)), HEX(CAST(Host AS BINARY)) FROM mysql.user WHERE BINARY User = BINARY 'balbu_app' ORDER BY BINARY User, BINARY Host;"
if ! MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --protocol=TCP --host=127.0.0.1 --port=3306 \
    --user="$DB_ADMIN_USER" --database=BALBU_TECH --default-character-set=utf8mb4 --batch --skip-column-names \
    "--execute=$cuentas_query" > "$cuentas" 2>/dev/null || [[ ! -s $cuentas ]]; then
  printf '%s\n' 'ERROR: no se pudieron enumerar cuentas balbu_app; conservar evidencia.' >&2
  exit 1
fi
# Validate every encoded account before querying any of them. Unsupported host
# bytes stop inspection rather than silently omitting an account.
grant_error() {
  printf '%s\n' 'ERROR: no se pudo obtener la huella de grants; conservar evidencia.' >&2
  exit 1
}
if IFS= read -r -d '' _ < "$cuentas"; then grant_error; fi
mapfile -d '' -t lineas < "$cuentas" # Preserve newlines, including a missing final newline.
[[ ${#lineas[@]} == 1 && ${lineas[0]} == *$'\n' ]] || grant_error
mapfile -t filas < "$cuentas"
declare -a hosts=() hosts_hex=()
declare -A vistos=()
for fila in "${filas[@]}"; do
  [[ $fila =~ ^62616C62755F617070$'\t'([0-9A-F]+)$ ]] || grant_error
  hex=${BASH_REMATCH[1]}
  (( ${#hex} % 2 == 0 )) || grant_error
  host=
  for (( i=0; i<${#hex}; i+=2 )); do
    byte=$((16#${hex:i:2}))
    if ! (( (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) ||
            (byte >= 48 && byte <= 57) || byte == 46 || byte == 95 ||
            byte == 37 || byte == 58 || byte == 45 )); then
      grant_error
    fi
    printf -v caracter '%b' "\\x${hex:i:2}"
    host+=$caracter
  done
  [[ -n $host && ! ${vistos[$hex]+present} ]] || grant_error
  vistos[$hex]=1
  hosts+=("$host")
  hosts_hex+=("$hex")
done
(( ${#hosts[@]} > 0 )) || grant_error
# Diagnostic fingerprints only: not a grant backup or proof of completeness,
# effective role privileges, restoration, or stable ordering across versions.
set -o pipefail
declare -a grant_digests=()
for (( i=0; i<${#hosts[@]}; i++ )); do
  if ! huella=$(MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --protocol=TCP --host=127.0.0.1 --port=3306 \
      --user="$DB_ADMIN_USER" --database=BALBU_TECH --default-character-set=utf8mb4 --batch --skip-column-names \
      "--execute=SHOW GRANTS FOR 'balbu_app'@'${hosts[i]}';" 2>/dev/null | \
      awk 'NF && $0 ~ /^GRANT[[:space:]]+/ { n++; print; next } { exit 1 } END { if (!n) exit 1 }' | \
      sha256sum 2>/dev/null) ||
     [[ ! $huella =~ ^[0-9a-f]{64}\ \ -$ ]] ||
     [[ $huella == 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855  -' ]]; then
    grant_error
  fi
  grant_digests+=("${huella:0:64}")
done
exec 3> "$pase_dir/huellas-grants-balbu_app.tsv" || grant_error
for (( i=0; i<${#hosts[@]}; i++ )); do
  printf '62616C62755F617070\t%s\t%s\n' "${hosts_hex[i]}" "${grant_digests[i]}" >&3 || grant_error
done
exec 3>&-
printf '%s\n' 'ERROR: pase de marca no esta listo; no ejecutar la migracion. Grants pendientes; respaldo no validado para restauracion.' >&2
exit 1
