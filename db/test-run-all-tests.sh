#!/usr/bin/env bash
# Test del runner de la bateria (db/run-all-tests.sh).
# Uso: bash db/test-run-all-tests.sh
#
# No toca la base: solo verifica el contrato del runner con --help, --dry-run
# y la guarda que le impide correr contra la base viva.
set -u

cd "$(dirname "$0")/.." || exit 1

RUNNER="./db/run-all-tests.sh"
fallos=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fallos=$((fallos + 1)); }

if [ ! -x "$RUNNER" ]; then
    echo "FALLO: falta $RUNNER" >&2
    exit 1
fi

# 1. --help documenta el uso y sale 0.
salida=$("$RUNNER" --help 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "--help sale 0" || fallo "--help salio $rc"
printf '%s' "$salida" | grep -qi "uso" && ok "--help documenta el uso" || fallo "--help no documenta el uso"

# 2. --dry-run lista los tests sin ejecutarlos.
salida=$("$RUNNER" --dry-run 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "--dry-run sale 0" || fallo "--dry-run salio $rc"
printf '%s' "$salida" | grep -q "test-nomina.sh" && ok "--dry-run lista test-nomina" || fallo "--dry-run no lista test-nomina"
printf '%s' "$salida" | grep -q "BALBU_TECH_TEST" && ok "--dry-run muestra la base" || fallo "--dry-run no muestra la base"
printf '%s' "$salida" | grep -q "build" && ok "--dry-run lista el build" || fallo "--dry-run no lista el build"

# 3. Se niega a correr contra la base viva.
salida=$(DB_NAME=BALBU_TECH "$RUNNER" --dry-run 2>&1); rc=$?
[ "$rc" -eq 2 ] && ok "se niega contra BALBU_TECH" || fallo "no se nego contra BALBU_TECH (rc=$rc)"
printf '%s' "$salida" | grep -q "BALBU_TECH_TEST" && ok "explica la base correcta" || fallo "no explica la base correcta"

if [ "$fallos" -eq 0 ]; then
    echo "OK runner de la bateria"
    exit 0
fi
echo "FALLOS: $fallos" >&2
exit 1
