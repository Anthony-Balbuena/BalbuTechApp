#!/usr/bin/env bash
set -eu

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PROFILE_TEST="$SCRIPT_DIR/test-credito-perfil.sh"
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT
STUB_DIR="$TMP_DIR/bin"
mkdir -p "$STUB_DIR"

cat > "$STUB_DIR/mariadb" <<'STUB'
#!/usr/bin/env bash
printf 'called\n' >> "${MARIADB_STUB_LOG:?}"
exit 97
STUB
chmod +x "$STUB_DIR/mariadb"

failures=0
fail() {
    printf 'FALLO: %s\n' "$1" >&2
    failures=$((failures + 1))
}

run_profile_test() {
    local name="$1"
    : > "$TMP_DIR/calls"
    : > "$TMP_DIR/stdout"
    : > "$TMP_DIR/stderr"
    set +e
    PATH="$STUB_DIR:$PATH" \
        DB_NAME="$name" \
        DB_ADMIN_USER=guard-test \
        DB_ADMIN_PASSWORD=guard-test \
        MARIADB_STUB_LOG="$TMP_DIR/calls" \
        bash "$PROFILE_TEST" > "$TMP_DIR/stdout" 2> "$TMP_DIR/stderr"
    profile_status=$?
    set -e
}

assert_allowed() {
    local name="$1"
    run_profile_test "$name"
    local calls
    calls=$(grep -c '^called$' "$TMP_DIR/calls" || true)
    if [[ "$profile_status" != 1 || "$calls" != 1 ]] \
        || grep -Fq 'NO correr este test' "$TMP_DIR/stderr"; then
        fail "${name} debe pasar el guard y llegar una sola vez al cliente MariaDB simulado (status=$profile_status, calls=$calls)"
    else
        printf 'OK: permitido exactamente %s\n' "$name"
    fi
}

assert_rejected() {
    local name="$1"
    run_profile_test "$name"
    local expected="NO correr este test contra ${name}. Usa BALBU_TECH_TEST o BALBU_TECH_TEST_LAB."
    printf '%s\n' "$expected" > "$TMP_DIR/expected-stderr"
    if [[ "$profile_status" != 2 ]] \
        || [[ -s "$TMP_DIR/stdout" ]] \
        || [[ -s "$TMP_DIR/calls" ]] \
        || ! cmp -s "$TMP_DIR/expected-stderr" "$TMP_DIR/stderr"; then
        fail "${name} debe salir 2, sin stdout ni cliente MariaDB, y con el mensaje exacto de rechazo"
    else
        printf 'OK: rechazado exactamente %s\n' "$name"
    fi
}

assert_allowed BALBU_TECH_TEST
assert_allowed BALBU_TECH_TEST_LAB
assert_rejected BALBU_TECH_TEST_EXTRA
assert_rejected BALBU_TECH_TESTING
assert_rejected BALBU_TECH_TEST_V92

if [[ "$failures" -ne 0 ]]; then
    printf 'Resultado: %s fallo(s)\n' "$failures" >&2
    exit 1
fi
printf 'Resultado: guard exacto OK\n'
