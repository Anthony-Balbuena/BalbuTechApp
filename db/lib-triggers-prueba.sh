#!/usr/bin/env bash
# Source after configuring DB_HOST, DB_PORT, DB_NAME, DB_ADMIN_USER and
# DB_ADMIN_PASSWORD. IMPORTANT: never drop any trigger unless triggers_guardar
# returned zero. On failure the snapshot is incomplete and cannot restore it.
# Keep TRIGGERS_PRUEBA_TMP until restoration succeeds; the caller owns cleanup.
TRIGGERS_PRUEBA_TMP=''
TRIGGERS_PRUEBA_LISTA=()
TRIGGERS_PRUEBA_LISTO=0

_triggers_prueba_db() {
    MYSQL_PWD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "${DB_HOST:-db}" -P "${DB_PORT:-3306}" -u "${DB_ADMIN_USER:-balbu_admin}" \
        --database="${DB_NAME:-BALBU_TECH_TEST}" -N -B "$@"
}

_triggers_prueba_fila() {
    # NAME has been validated by triggers_guardar. Base64 avoids client batch
    # escaping and preserves embedded tabs, newlines and quotes in the body.
    _triggers_prueba_db -e "SELECT CONCAT_WS('|',
      REPLACE(TO_BASE64(t.ACTION_STATEMENT), CHAR(10), ''),
      REPLACE(TO_BASE64(t.ACTION_TIMING), CHAR(10), ''),
      REPLACE(TO_BASE64(t.EVENT_MANIPULATION), CHAR(10), ''),
      REPLACE(TO_BASE64(t.EVENT_OBJECT_TABLE), CHAR(10), ''),
      REPLACE(TO_BASE64(t.ACTION_ORDER), CHAR(10), ''),
      REPLACE(TO_BASE64(t.SQL_MODE), CHAR(10), ''),
      REPLACE(TO_BASE64(t.DEFINER), CHAR(10), ''),
      REPLACE(TO_BASE64(t.CHARACTER_SET_CLIENT), CHAR(10), ''),
      REPLACE(TO_BASE64(t.COLLATION_CONNECTION), CHAR(10), ''),
      REPLACE(TO_BASE64(COALESCE((SELECT p.TRIGGER_NAME FROM information_schema.TRIGGERS p
        WHERE p.TRIGGER_SCHEMA=t.TRIGGER_SCHEMA AND p.EVENT_OBJECT_TABLE=t.EVENT_OBJECT_TABLE
          AND p.ACTION_TIMING=t.ACTION_TIMING AND p.EVENT_MANIPULATION=t.EVENT_MANIPULATION
          AND p.ACTION_ORDER=t.ACTION_ORDER-1), '')), CHAR(10), ''),
      REPLACE(TO_BASE64(MD5(t.ACTION_STATEMENT)), CHAR(10), ''))
      FROM information_schema.TRIGGERS t
      WHERE t.TRIGGER_SCHEMA=DATABASE() AND t.TRIGGER_NAME='$1';"
}

# Decode, validate and save one row. An empty result records an absent trigger.
_triggers_prueba_guardar_fila() {
    python3 -c '
import base64, json, pathlib, re, sys
path = pathlib.Path(sys.argv[1])
try:
    raw = sys.stdin.read().rstrip("\n")
    if not raw:
        path.write_text("null\n", encoding="utf-8")
        sys.exit(0)
    fields = raw.split("|")
    if len(fields) != 11:
        raise ValueError("fila incompleta o duplicada")
    values = [base64.b64decode(x, validate=True).decode("utf-8") for x in fields]
    action, timing, event, table, order, mode, definer, charset, collation, previous, md5 = values
    if (not action or timing not in ("BEFORE", "AFTER") or event not in ("INSERT", "UPDATE", "DELETE")
            or not table or not order.isdigit() or int(order) < 1 or not definer.rpartition("@")[0]
            or not definer.rpartition("@")[2] or not re.fullmatch(r"[A-Za-z0-9_]+", charset)
            or not re.fullmatch(r"[A-Za-z0-9_]+", collation)
            or not re.fullmatch(r"[0-9a-fA-F]{32}", md5) or (int(order) > 1 and not previous)):
        raise ValueError("metadatos incompletos")
    path.write_text(json.dumps(values, ensure_ascii=True) + "\n", encoding="utf-8")
except (ValueError, UnicodeError, OSError) as exc:
    print("FALLO: captura de trigger invalida: " + str(exc), file=sys.stderr)
    sys.exit(1)
' "$1"
}

triggers_guardar() {
    local nombre fila
    local -a nombres=()
    [ "$#" -gt 0 ] || { echo 'FALLO: faltan nombres de triggers; no borrar triggers' >&2; return 1; }
    [ -z "${TRIGGERS_PRUEBA_TMP:-}" ] || { echo 'FALLO: ya hay triggers guardados; no borrar triggers' >&2; return 1; }
    for nombre in "$@"; do
        [[ "$nombre" =~ ^[A-Za-z0-9_$]+$ ]] || { echo "FALLO: nombre de trigger invalido: $nombre; no borrar triggers" >&2; return 1; }
        case " ${nombres[*]-} " in *" $nombre "*) echo "FALLO: trigger repetido: $nombre; no borrar triggers" >&2; return 1;; esac
        nombres+=("$nombre")
    done
    TRIGGERS_PRUEBA_LISTA=("${nombres[@]}")
    TRIGGERS_PRUEBA_LISTO=0
    TRIGGERS_PRUEBA_TMP="$(mktemp -d "${TMPDIR:-/tmp}/triggers-prueba.XXXXXX")" || return 1
    for nombre in "${TRIGGERS_PRUEBA_LISTA[@]}"; do
        if ! fila="$(_triggers_prueba_fila "$nombre")" ||
           ! printf '%s\n' "$fila" | _triggers_prueba_guardar_fila "$TRIGGERS_PRUEBA_TMP/$nombre.json"; then
            echo "FALLO: no se pudo guardar trigger $nombre; no borrar triggers" >&2
            return 1
        fi
    done
    TRIGGERS_PRUEBA_LISTO=1
}

_triggers_prueba_sql() {
    python3 -c '
import json, pathlib, sys
root, name, fallback = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3] == "1"
try:
    action, timing, event, table, order, mode, definer, charset, collation, previous, md5 = json.loads((root / (name + ".json")).read_text(encoding="utf-8"))
    def quote(value):
        return "`" + value.replace("`", "``") + "`"
    user, _, host = definer.rpartition("@")
    creator = "" if fallback else "DEFINER=" + quote(user) + "@" + quote(host) + " "
    follows = " FOLLOWS " + quote(previous) if int(order) > 1 else ""
    statement = "CREATE " + creator + "TRIGGER " + quote(name) + " " + timing + " " + event + " ON " + quote(table) + " FOR EACH ROW" + follows + " " + action
    delimiter = "$$"
    while delimiter in statement:
        delimiter += "_X"
    print("SET NAMES " + charset + " COLLATE " + collation + ";")
    print("SET SESSION sql_mode=CONVERT(UNHEX(\x27" + mode.encode("utf-8").hex() + "\x27) USING utf8mb4);")
    print("DELIMITER " + delimiter)
    print(statement + delimiter)
    print("DELIMITER ;")
except (ValueError, TypeError, OSError) as exc:
    print("FALLO: no se pudo preparar " + name + ": " + str(exc), file=sys.stderr)
    sys.exit(1)
' "$TRIGGERS_PRUEBA_TMP" "$1" "$2"
}

# Compare decoded metadata; only the remembered fallback DEFINER may differ.
_triggers_prueba_comparar() {
    python3 -c '
import json, pathlib, sys
root, name = pathlib.Path(sys.argv[1]), sys.argv[2]
try:
    saved = json.loads((root / (name + ".json")).read_text(encoding="utf-8"))
    current = json.loads((root / (name + ".actual")).read_text(encoding="utf-8"))
    if saved is None or current is None:
        sys.exit(1)
    if any(saved[i] != current[i] for i in (1, 2, 3, 4, 5, 7, 8, 10)):
        sys.exit(1)
    if saved[6] != current[6]:
        fallback = root / (name + ".fallback")
        if not fallback.exists() or fallback.read_text(encoding="utf-8") != current[6]:
            sys.exit(1)
except (ValueError, TypeError, IndexError, OSError):
    sys.exit(1)
' "$TRIGGERS_PRUEBA_TMP" "$1"
}

triggers_restaurar() {
    local nombre fila sql error ordenados fallo=0 fallback
    [ "${TRIGGERS_PRUEBA_LISTO:-0}" = 1 ] || { echo 'FALLO: no hay una captura completa de triggers' >&2; return 1; }
    # Create predecessors first, even if the caller supplied names out of order.
    ordenados="$(python3 -c '
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
try:
    entries = [(json.loads((root / (name + ".json")).read_text(encoding="utf-8")), name) for name in sys.argv[2:]]
    for data, name in sorted((item for item in entries if item[0] is not None), key=lambda item: int(item[0][4])):
        print(name)
except (ValueError, TypeError, IndexError, OSError) as exc:
    print("FALLO: captura de triggers invalida: " + str(exc), file=sys.stderr)
    sys.exit(1)
' "$TRIGGERS_PRUEBA_TMP" "${TRIGGERS_PRUEBA_LISTA[@]}")" || return 1
    [ -n "$ordenados" ] || return 0
    while IFS= read -r nombre; do
        fallback=0
        if ! fila="$(_triggers_prueba_fila "$nombre")"; then
            echo "FALLO: trigger $nombre no quedo igual" >&2; fallo=1; continue
        fi
        if [ -z "$fila" ]; then
            if ! sql="$(_triggers_prueba_sql "$nombre" 0)"; then
                echo "FALLO: trigger $nombre no quedo igual" >&2; fallo=1; continue
            fi
            if ! error="$(printf '%s\n' "$sql" | _triggers_prueba_db 2>&1)"; then
                if ! sql="$(_triggers_prueba_sql "$nombre" 1)"; then
                    printf '%s\n' "$error" >&2
                    echo "FALLO: trigger $nombre no quedo igual" >&2; fallo=1; continue
                fi
                if ! printf '%s\n' "$sql" | _triggers_prueba_db; then
                    printf '%s\n' "$error" >&2
                    echo "FALLO: trigger $nombre no quedo igual" >&2; fallo=1; continue
                fi
                fallback=1
                echo "AVISO: trigger $nombre recreado con el usuario actual" >&2
            fi
            if ! fila="$(_triggers_prueba_fila "$nombre")"; then
                echo "FALLO: trigger $nombre no quedo igual" >&2; fallo=1; continue
            fi
        fi
        if ! printf '%s\n' "$fila" | _triggers_prueba_guardar_fila "$TRIGGERS_PRUEBA_TMP/$nombre.actual"; then
            echo "FALLO: trigger $nombre no quedo igual" >&2; fallo=1; continue
        fi
        if [ "$fallback" = 1 ]; then
            if ! python3 -c 'import json, pathlib, sys; root=pathlib.Path(sys.argv[1]); name=sys.argv[2]; data=json.loads((root / (name + ".actual")).read_text(encoding="utf-8")); (root / (name + ".fallback")).write_text(data[6], encoding="utf-8")' "$TRIGGERS_PRUEBA_TMP" "$nombre"; then
                echo "FALLO: trigger $nombre no quedo igual" >&2; fallo=1; continue
            fi
        fi
        if ! _triggers_prueba_comparar "$nombre"; then
            echo "FALLO: trigger $nombre no quedo igual" >&2; fallo=1
        fi
    done <<<"$ordenados"
    [ "$fallo" = 0 ]
}

triggers_limpiar_tmp() {
    if [ -n "${TRIGGERS_PRUEBA_TMP:-}" ]; then
        rm -rf -- "$TRIGGERS_PRUEBA_TMP" || return 1
    fi
    TRIGGERS_PRUEBA_TMP=''
    TRIGGERS_PRUEBA_LISTA=()
    TRIGGERS_PRUEBA_LISTO=0
}
