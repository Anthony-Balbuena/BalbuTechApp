#!/usr/bin/env bash
# Prueba de EXECUTE minimo para la cuenta de la app (balbu_app).
#
# Cubre:
#   A. Sin base (estatico):
#      1. `db/check-app-sps.sh --inventario` sale del codigo C++ (CALL ... y
#         SELECT FN_... dentro de literales) y no cuenta CALL en comentarios.
#      2. Una llamada compuesta en tiempo de ejecucion ("CALL " + nombre) NO se
#         puede inventariar: el inventario falla en vez de omitirla en silencio.
#      3. db/grant-minimos.sql otorga EXECUTE exactamente sobre ese inventario y
#         ya no otorga EXECUTE sobre todo el esquema.
#   B. Servidor MariaDB DESECHABLE (datadir en mktemp -d, nunca el servidor
#      real ni BALBU_TECH):
#      4. Se importan los modulos reales con db/import.sh; el import avisa que
#         los EXECUTE por rutina se pierden al recrear rutinas.
#      5. Se simulan grants viejos: EXECUTE sobre todo el esquema y un EXECUTE
#         por rutina sobre una rutina interna (sobrevive al REVOKE de esquema).
#      6. db/aplicar-grants.sh los limpia y deja EXECUTE solo en el inventario,
#         en todas las cuentas balbu_app ('%' y 'localhost').
#      7. Como app: ve exactamente las rutinas del inventario, las llamadas de
#         la app corren y las rutinas internas dan 1370 (execute denied).
#      8. Recrear una rutina (DROP + CREATE, lo que hacen import.sh e
#         injectar-guardas.py) se lleva su EXECUTE: --verificar lo detecta y
#         una segunda aplicacion lo repone (idempotente).
#      9. test-permisos-sp.sh sigue pasando con el allowlist: los SP internos
#         dan 1370 a balbu_app y el resultado protegido se comprueba como admin.
#
# Requisitos: mariadb, mariadbd, mariadb-install-db, mariadb-admin y python3 en
# el PATH. No usa .env ni credenciales del servidor real.
#
# Uso: bash db/test-grants-minimos.sh
#      GRANTS_SOLO_ESTATICO=1 GRANT_MINIMOS_SQL=/ruta/otro.sql bash db/test-grants-minimos.sh
#        GRANT_MINIMOS_SQL: SQL a comparar (por defecto db/grant-minimos.sql); sirve
#        para el RED contra `git show HEAD:db/grant-minimos.sql`.
#        GRANTS_SOLO_ESTATICO=1: corre solo la parte A (sin servidor desechable).
# Sale 0 si todo pasa, 1 si algo falla, 2 si no se pudo armar el entorno.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2
GRANT_SQL="${GRANT_MINIMOS_SQL:-db/grant-minimos.sql}"
[ -f "$GRANT_SQL" ] || { echo "ERROR: no existe $GRANT_SQL" >&2; exit 2; }

fallos=0
fallo() { echo "FALLO: $*" >&2; fallos=$((fallos + 1)); }
ok() { echo "ok: $*"; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/grants-minimos.XXXXXX")"
SRV_PID=""
limpiar() {
    if [ -n "$SRV_PID" ] && kill -0 "$SRV_PID" 2>/dev/null; then
        mariadb-admin --no-defaults -S "$TMP/sock" -uroot -p"$ROOT_PASS" shutdown >/dev/null 2>&1 \
            || kill "$SRV_PID" 2>/dev/null
        for _ in $(seq 1 40); do kill -0 "$SRV_PID" 2>/dev/null || break; sleep 0.25; done
    fi
    rm -rf "$TMP"
}
trap limpiar EXIT

# ---------------------------------------------------------------- A. estatico
INV="$TMP/inventario.txt"
if ! bash db/check-app-sps.sh --inventario > "$INV" 2> "$TMP/inv.err"; then
    fallo "check-app-sps.sh --inventario fallo: $(head -n 3 "$TMP/inv.err")"
fi
n_inv=$(grep -c . "$INV" || true)
if [ "${n_inv:-0}" -lt 100 ]; then
    fallo "inventario sospechosamente corto ($n_inv rutinas)"
fi
for esperado in "PROCEDURE SP_LOGIN_AUTENTICAR" "PROCEDURE SP_REGISTRAR_DEVOLUCION" \
                "PROCEDURE 11_SP_ASISTENCIA_HOY" "PROCEDURE SP_LISTAR_BONOS_PAGINADO" \
                "FUNCTION FN_TASA_ITBIS" "FUNCTION FN_TIENE_PERMISO"; do
    grep -qxF "$esperado" "$INV" || fallo "el inventario no incluye '$esperado'"
done
for interna in SP_EXIGIR_PERMISO SP_MOVER_STOCK FN_USUARIO_SESION SP_REPORTE_NOMINA_TOTAL; do
    grep -qE " $interna\$" "$INV" && fallo "el inventario incluye la rutina interna $interna"
done
[ "$fallos" -eq 0 ] && ok "inventario desde C++: $n_inv rutinas"

# Fixture: comentario con CALL (no cuenta), literal (cuenta), compuesta (falla).
FIX="$TMP/fixture"; mkdir -p "$FIX"
cat > "$FIX/a.cpp" <<'CPP'
// CALL SP_COMENTADO(?)
/* "CALL SP_COMENTADO_BLOQUE(?)" */
void f() { q("CALL SP_LITERAL(?, ?)"); q("SELECT FN_LITERAL() AS X"); q("call `11_SP_MIN`()"); }
CPP
fix_out=$(APP_SRC_DIR="$FIX" bash db/check-app-sps.sh --inventario 2>&1); rc=$?
if [ "$rc" -ne 0 ] || [ "$fix_out" != "$(printf 'FUNCTION FN_LITERAL\nPROCEDURE 11_SP_MIN\nPROCEDURE SP_LITERAL')" ]; then
    fallo "inventario del fixture (rc=$rc): $(printf '%s' "$fix_out" | tr '\n' '|')"
else
    ok "inventario ignora comentarios y toma literales"
fi
cat > "$FIX/b.cpp" <<'CPP'
void g(const std::string& sp) { q("CALL " + sp + "(?)"); }
CPP
dyn_out=$(APP_SRC_DIR="$FIX" bash db/check-app-sps.sh --inventario 2>&1); rc=$?
if [ "$rc" -ne 2 ] || ! printf '%s' "$dyn_out" | grep -q "b.cpp:1"; then
    fallo "una llamada compuesta no hizo fallar el inventario (rc=$rc): $dyn_out"
else
    ok "llamada compuesta detectada (b.cpp:1)"
fi

# grant-minimos.sql == inventario.
grep -oE "^GRANT EXECUTE ON (PROCEDURE|FUNCTION) \`__DB__\`\.\`[A-Za-z0-9_]+\`" "$GRANT_SQL" \
    | sed -E 's/^GRANT EXECUTE ON (PROCEDURE|FUNCTION) `__DB__`\.`([A-Za-z0-9_]+)`/\1 \2/' \
    | sort -u > "$TMP/sql.txt"
if [ ! -s "$TMP/sql.txt" ]; then
    fallo "grant-minimos.sql no tiene ningun GRANT EXECUTE por rutina"
elif ! diff -u "$INV" "$TMP/sql.txt" > "$TMP/diff.txt"; then
    fallo "grant-minimos.sql no coincide con el inventario C++:"; sed 's/^/    /' "$TMP/diff.txt" >&2
else
    ok "grant-minimos.sql otorga EXECUTE exactamente sobre el inventario"
fi
if grep -qiE "^GRANT[^;]*EXECUTE[^;]*ON +\`__DB__\`\.\*" "$GRANT_SQL"; then
    fallo "grant-minimos.sql todavia otorga EXECUTE sobre todo el esquema"
fi
[ "$fallos" -eq 0 ] && ok "ningun EXECUTE sobre todo el esquema"

# Lecturas directas: toda tabla o vista que el C++ lee con FROM/JOIN necesita
# SELECT en grant-minimos.sql (tabla completa o por columna). Si falta, la app
# da "SELECT command denied" en cobro y cartera despues del pase.
APP_SRC_T="${APP_SRC_DIR:-$ROOT}"
leidas=$(for f in "$APP_SRC_T"/*.cpp "$APP_SRC_T"/*.h; do
    [ -f "$f" ] && grep -oE '(FROM|JOIN)[[:space:]]+`?[A-Za-z_][A-Za-z0-9_]*`?' "$f"
done | sed -E 's/^(FROM|JOIN)[[:space:]]+`?//; s/`?$//' | sort -u)
# El GRANT de columnas ocupa varias lineas: se junta el archivo antes de buscar.
con_select=$(tr '\n' ' ' < "$GRANT_SQL" | grep -oE 'GRANT SELECT [^;]*;' \
    | grep -oE 'ON `__DB__`\.[A-Za-z0-9_]+' | sed -E 's/.*\.//' | sort -u)
sin_select=$(comm -23 <(printf '%s\n' "$leidas" | grep .) <(printf '%s\n' "$con_select" | grep .))
if [ -z "$leidas" ]; then
    fallo "no se encontro ninguna lectura FROM/JOIN en $APP_SRC_T"
elif [ -n "$sin_select" ]; then
    fallo "la app lee con FROM/JOIN objetos sin GRANT SELECT en $GRANT_SQL:"
    printf '%s\n' "$sin_select" | sed 's/^/    /' >&2
else
    ok "$(printf '%s\n' "$leidas" | grep -c .) objetos leidos por la app tienen SELECT"
fi
if [ "${GRANTS_SOLO_ESTATICO:-0}" = 1 ]; then
    if [ "$fallos" -eq 0 ]; then echo "OK grants minimos (estatico): $GRANT_SQL = inventario C++"; exit 0; fi
    echo "FALLARON $fallos chequeo(s) estaticos en $GRANT_SQL." >&2
    exit 1
fi

# ---------------------------------------------------------------- B. aislado
for bin in mariadb mariadbd mariadb-install-db mariadb-admin python3; do
    if ! command -v "$bin" >/dev/null 2>&1; then
        echo "ERROR: falta $bin; no se puede armar el servidor desechable." >&2
        exit 2
    fi
done

ROOT_PASS="root_$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
ADMIN_PASS="adm_$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
APP_PASS="app_$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
DB="GRANTS_PRUEBA"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')

if ! mariadb-install-db --no-defaults --datadir="$TMP/data" --auth-root-authentication-method=normal \
        --skip-test-db > "$TMP/install.log" 2>&1; then
    echo "ERROR: mariadb-install-db fallo:" >&2; tail -n 5 "$TMP/install.log" >&2; exit 2
fi
mariadbd --no-defaults --datadir="$TMP/data" --socket="$TMP/sock" --pid-file="$TMP/pid" \
    --bind-address=127.0.0.1 --port="$PORT" --skip-name-resolve \
    --log-error="$TMP/err.log" > /dev/null 2>&1 &
SRV_PID=$!
for _ in $(seq 1 60); do
    mariadb --no-defaults -S "$TMP/sock" -uroot -e "SELECT 1" > /dev/null 2>&1 && break
    sleep 0.25
done
RS() { mariadb --no-defaults -S "$TMP/sock" -uroot -p"$ROOT_PASS" "$@"; }
if ! mariadb --no-defaults -S "$TMP/sock" -uroot -e "ALTER USER root@localhost IDENTIFIED BY '$ROOT_PASS'" 2> "$TMP/boot.err"; then
    echo "ERROR: el servidor desechable no arranco: $(cat "$TMP/boot.err")" >&2
    tail -n 5 "$TMP/err.log" >&2; exit 2
fi
# root por TCP (aplicar-grants.sh entra con DB_HOST): con --skip-name-resolve
# 127.0.0.1 no coincide con root@localhost.
RS -e "CREATE USER IF NOT EXISTS root@'127.0.0.1';
       ALTER USER root@'127.0.0.1' IDENTIFIED BY '$ROOT_PASS';
       GRANT ALL PRIVILEGES ON *.* TO root@'127.0.0.1' WITH GRANT OPTION;" \
    || { echo "ERROR: no se pudo crear root@127.0.0.1 en el servidor desechable." >&2; exit 2; }
# Barrera: TODO lo que sigue va por TCP a $PORT; tiene que ser este datadir.
datadir=$(mariadb --no-defaults -h 127.0.0.1 -P "$PORT" -uroot -p"$ROOT_PASS" -N -B -e "SELECT @@datadir" 2>&1)
case "$datadir" in
    "$TMP/data"|"$TMP/data/") : ;;
    *) echo "ERROR: el puerto $PORT no es el servidor desechable ($datadir)." >&2; exit 2 ;;
esac
RS -e "CREATE DATABASE $DB;
       CREATE USER balbu_admin@'%' IDENTIFIED BY '$ADMIN_PASS';
       GRANT ALL PRIVILEGES ON $DB.* TO balbu_admin@'%';
       CREATE USER balbu_app@'%' IDENTIFIED BY '$APP_PASS';
       CREATE USER balbu_app@'localhost' IDENTIFIED BY '$APP_PASS';" \
    || { echo "ERROR: no se pudieron crear las cuentas de prueba." >&2; exit 2; }

export DB_HOST=127.0.0.1 DB_PORT="$PORT" DB_NAME="$DB" DB_APP_USER=balbu_app
export DB_ADMIN_USER=balbu_admin DB_ADMIN_PASSWORD="$ADMIN_PASS" DB_ROOT_PASSWORD="$ROOT_PASS"

bash db/import.sh > "$TMP/import.log" 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then
    echo "ERROR: el import de modulos en el servidor desechable fallo (rc=$rc):" >&2
    grep -E "ERROR|Import" "$TMP/import.log" | head -n 10 >&2
    exit 2
fi
if grep -q "EXECUTE" "$TMP/import.log" && grep -q "aplicar-grants.sh" "$TMP/import.log"; then
    ok "import.sh avisa que los EXECUTE por rutina hay que reponerlos"
else
    fallo "import.sh no aviso sobre los EXECUTE por rutina perdidos"
fi

# check-app-sps.sh usa el mismo inventario para ver que las rutinas existan.
# Solo se mira esa linea: guardas y mapeo los cubren otros tests.
bash db/check-app-sps.sh > "$TMP/check.log" 2>&1
if grep -qxF "Faltantes: 0 (verificados $n_inv)." "$TMP/check.log"; then
    ok "check-app-sps.sh: las $n_inv rutinas del inventario existen"
else
    fallo "check-app-sps.sh no verifico el inventario: $(grep -E 'Falta|FALTA|ERROR' "$TMP/check.log" | head -n 5)"
fi

# Grants viejos: esquema completo + una rutina interna por cuenta.
for h in "%" "localhost"; do
    RS -e "GRANT EXECUTE ON \`$DB\`.* TO balbu_app@'$h';
           GRANT EXECUTE ON PROCEDURE \`$DB\`.SP_EXIGIR_PERMISO TO balbu_app@'$h';
           GRANT EXECUTE ON FUNCTION \`$DB\`.FN_USUARIO_SESION TO balbu_app@'$h';" \
        || fallo "no se pudieron sembrar los grants viejos para '$h'"
done

if ! bash db/aplicar-grants.sh "$DB" > "$TMP/grants1.log" 2>&1; then
    fallo "aplicar-grants.sh fallo:"; tail -n 15 "$TMP/grants1.log" | sed 's/^/    /' >&2
else
    ok "aplicar-grants.sh aplico y verifico"
fi

APP_TCP() { mariadb --no-defaults -h 127.0.0.1 -P "$PORT" -ubalbu_app -p"$APP_PASS" --database="$DB" "$@"; }
APP_SOCK() { mariadb --no-defaults -S "$TMP/sock" -ubalbu_app -p"$APP_PASS" --database="$DB" "$@"; }

for via in APP_TCP APP_SOCK; do
    cuenta=$($via -N -B -e "SELECT CURRENT_USER()" 2>&1)
    # Lo que la app puede ejecutar = lo que ve en information_schema.ROUTINES.
    $via -N -B -e "SELECT CONCAT(ROUTINE_TYPE,' ',ROUTINE_NAME) FROM information_schema.ROUTINES
                    WHERE ROUTINE_SCHEMA='$DB'" 2>&1 | sort -u > "$TMP/visibles.txt"
    if ! diff -u "$INV" "$TMP/visibles.txt" > "$TMP/vis.diff"; then
        fallo "[$cuenta] rutinas ejecutables != inventario:"; head -n 20 "$TMP/vis.diff" | sed 's/^/    /' >&2
    else
        ok "[$cuenta] ejecuta exactamente las $n_inv rutinas del inventario"
    fi

    # Llamadas reales de la app (mismas sentencias que el C++).
    tasa=$($via -N -B -e "SELECT FN_TASA_ITBIS() AS TASA" 2>&1)
    printf '%s' "$tasa" | grep -qE '^[0-9]+(\.[0-9]+)?$' || fallo "[$cuenta] SELECT FN_TASA_ITBIS() fallo: $tasa"
    perm=$($via -N -B -e "SELECT IFNULL(FN_TIENE_PERMISO(1, 'X'), 0) AS PERMISO" 2>&1)
    printf '%s' "$perm" | grep -qE '^[0-9]+$' || fallo "[$cuenta] FN_TIENE_PERMISO fallo: $perm"
    login=$($via -e "CALL SP_LOGIN_PARAMETROS('nadie_prueba')" 2>&1); rc=$?
    { [ "$rc" -eq 0 ] && ! printf '%s' "$login" | grep -q "1370"; } \
        || fallo "[$cuenta] CALL SP_LOGIN_PARAMETROS fallo: $login"
    # Sin token la guarda corta; lo que importa es que NO es 1370 (si corrio).
    met=$($via -e "CALL SP_LISTAR_METODOS_PAGO()" 2>&1)
    printf '%s' "$met" | grep -q "1370" && fallo "[$cuenta] SP_LISTAR_METODOS_PAGO denegado por EXECUTE: $met"

    # Rutinas internas: 1370, incluida la que tenia grant viejo por rutina.
    for sentencia in "CALL SP_EXIGIR_PERMISO('SP_LISTAR_METODOS_PAGO')" \
                     "SELECT FN_USUARIO_SESION()" \
                     "CALL SP_MOVER_STOCK(1, 1, 1, 'X', 'X')" \
                     "CALL SP_REPORTE_NOMINA_TOTAL()"; do
        sal=$($via -e "$sentencia" 2>&1)
        if ! printf '%s' "$sal" | grep -q "ERROR 1370"; then
            fallo "[$cuenta] '$sentencia' no fue denegada por EXECUTE: $sal"
        fi
    done
done
[ "$fallos" -eq 0 ] && ok "llamadas de la app corren; internas denegadas (1370)"

# Recrear una rutina se lleva su EXECUTE. --verificar lo detecta.
recrear=$(mariadb --no-defaults -h 127.0.0.1 -P "$PORT" -ubalbu_admin -p"$ADMIN_PASS" --database="$DB" \
    -N -B -e "SHOW CREATE PROCEDURE SP_LOGIN_PARAMETROS" 2>&1 | cut -f3 | sed 's/\\n/\n/g; s/\\t/\t/g')
printf 'DROP PROCEDURE SP_LOGIN_PARAMETROS;\nDELIMITER //\n%s\n//\nDELIMITER ;\n' "$recrear" \
    | mariadb --no-defaults -h 127.0.0.1 -P "$PORT" -ubalbu_admin -p"$ADMIN_PASS" --database="$DB" 2> "$TMP/recrear.err" \
    || fallo "no se pudo recrear SP_LOGIN_PARAMETROS: $(cat "$TMP/recrear.err")"
sal=$(APP_TCP -e "CALL SP_LOGIN_PARAMETROS('nadie_prueba')" 2>&1)
printf '%s' "$sal" | grep -q "ERROR 1370" || fallo "tras recrear, el EXECUTE no se perdio (premisa del test): $sal"
ver=$(bash db/aplicar-grants.sh --verificar "$DB" 2>&1); rc=$?
if [ "$rc" -ne 1 ] || ! printf '%s' "$ver" | grep -q "SP_LOGIN_PARAMETROS"; then
    fallo "--verificar no detecto el EXECUTE perdido (rc=$rc): $(printf '%s' "$ver" | tail -n 5)"
else
    ok "--verificar detecta el EXECUTE perdido al recrear la rutina"
fi
antes=$(RS -N -B -e "SELECT COUNT(*) FROM mysql.procs_priv WHERE User='balbu_app'")
bash db/aplicar-grants.sh "$DB" > "$TMP/grants2.log" 2>&1 || fallo "segunda aplicacion fallo: $(tail -n 5 "$TMP/grants2.log")"
bash db/aplicar-grants.sh "$DB" > "$TMP/grants3.log" 2>&1 || fallo "tercera aplicacion fallo: $(tail -n 5 "$TMP/grants3.log")"
despues=$(RS -N -B -e "SELECT COUNT(*) FROM mysql.procs_priv WHERE User='balbu_app'")
esperado=$((n_inv * 2))
[ "$despues" = "$esperado" ] || fallo "procs_priv tiene $despues filas de balbu_app (esperado $esperado; antes $antes)"
sal=$(APP_TCP -e "CALL SP_LOGIN_PARAMETROS('nadie_prueba')" 2>&1) || fallo "tras reaplicar, SP_LOGIN_PARAMETROS sigue fallando: $sal"
bash db/aplicar-grants.sh --verificar "$DB" > "$TMP/ver2.log" 2>&1 || fallo "--verificar falla tras reaplicar: $(tail -n 5 "$TMP/ver2.log")"
[ "$fallos" -eq 0 ] && ok "reaplicar repone el EXECUTE y es idempotente ($despues filas)"

# La bateria de permisos tambien se ejecuta dentro del servidor desechable, ya
# con el allowlist aplicado. Una importacion limpia deja EXIGIR apagado; activar
# las cinco guardas que esta bateria cubre hace que el fixture reproduzca el
# entorno de TEST sin cambiar ningun servidor persistente.
guardas_test=$(RS --database="$DB" -N -B -e "UPDATE PERMISO_POR_RUTINA SET EXIGIR=1 WHERE RUTINA IN
    ('SP_LISTAR_METODOS_PAGO','SP_LISTAR_CATEGORIAS','SP_GENERAR_RECIBO_EMPLEADO',
     'SP_LISTAR_BONOS_PENDIENTES_EMPLEADO','SP_PAGAR_NOMINA_EMPLEADO');
    SELECT IF(COUNT(*)=5, 'OK', 'FALTA') FROM PERMISO_POR_RUTINA WHERE EXIGIR=1 AND RUTINA IN
    ('SP_LISTAR_METODOS_PAGO','SP_LISTAR_CATEGORIAS','SP_GENERAR_RECIBO_EMPLEADO',
     'SP_LISTAR_BONOS_PENDIENTES_EMPLEADO','SP_PAGAR_NOMINA_EMPLEADO');" 2>&1); rc_guardas=$?
if [ "$rc_guardas" -ne 0 ] || [ "$guardas_test" != "OK" ]; then
    fallo "no se pudieron habilitar las guardas del test-permisos-sp en el servidor desechable (rc=$rc_guardas: $guardas_test)"
else
    if DB_APP_PASSWORD="$APP_PASS" BALBU_PASS="$APP_PASS" bash db/test-permisos-sp.sh \
            > "$TMP/test-permisos-sp.log" 2>&1; then
        ok "test-permisos-sp.sh compatible con EXECUTE minimo"
    else
        fallo "test-permisos-sp.sh fallo con EXECUTE minimo:"
        tail -n 20 "$TMP/test-permisos-sp.log" | sed 's/^/    /' >&2
    fi
fi

if [ "$fallos" -eq 0 ]; then
    echo "OK grants minimos: inventario C++ = EXECUTE otorgado; internas denegadas; recreacion detectada."
    exit 0
fi
echo "FALLARON $fallos chequeo(s)." >&2
exit 1
