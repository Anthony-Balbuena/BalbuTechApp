#!/usr/bin/env bash
# Vacation approval quota: enforce the per-cargo cap on every requested day.
# Runs only against BALBU_TECH_TEST; uses isolated employee and request fixtures.
set -u

DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_ADMIN_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:?Missing DB_ADMIN_PASSWORD}"
DB_APP_USER="${DB_USER:-balbu_app}"
DB_APP_PASSWORD="${DB_PASSWORD:?Missing DB_PASSWORD}"

case "$DB_NAME" in BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;; *) echo 'Use a TEST database.' >&2; exit 2 ;; esac
[[ "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]] || exit 2

QA() { MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --database="$DB_NAME" -N -B "$@"; }
QAPP() { MYSQL_PWD="$DB_APP_PASSWORD" mariadb --no-defaults -h "$DB_HOST" -P "$DB_PORT" -u "$DB_APP_USER" --database="$DB_NAME" -N -B "$@"; }

SUFFIX="$$"
TOKEN="vac-cupo-$SUFFIX"
CARGO4="VQ4$SUFFIX"
CARGO3="VQ3$SUFFIX"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/vac-cupo.XXXXXX")"

cleanup_fixtures() {
    QA -e "DELETE FROM SESIONES WHERE TOKEN='$TOKEN';
           DELETE V FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E ON E.ID_EMPLEADO=V.ID_EMPLEADO
             WHERE E.CEDULA LIKE 'VQA${SUFFIX}%';
           DELETE FROM EMPLEADOS WHERE CEDULA LIKE 'VQA${SUFFIX}%';" >/dev/null 2>&1
}
cleanup() {
    cleanup_fixtures
    rm -rf "$TMP"
}
trap cleanup EXIT
cleanup_fixtures

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

# Each cargo has four or three active employees. Future dates keep the fixture
# deterministic and prove the rule covers the full requested interval, not today.
QA -e "INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO)
VALUES ('Quota 4 A','VQA${SUFFIX}A','$CARGO4',1000,'VQA${SUFFIX}A','vqa${SUFFIX}a@test.local',CURDATE()),
       ('Quota 4 B','VQA${SUFFIX}B','$CARGO4',1000,'VQA${SUFFIX}B','vqa${SUFFIX}b@test.local',CURDATE()),
       ('Quota 4 C','VQA${SUFFIX}C','$CARGO4',1000,'VQA${SUFFIX}C','vqa${SUFFIX}c@test.local',CURDATE()),
       ('Quota 4 D','VQA${SUFFIX}D','$CARGO4',1000,'VQA${SUFFIX}D','vqa${SUFFIX}d@test.local',CURDATE()),
       ('Quota 3 A','VQA${SUFFIX}E','$CARGO3',1000,'VQA${SUFFIX}E','vqa${SUFFIX}e@test.local',CURDATE()),
       ('Quota 3 B','VQA${SUFFIX}F','$CARGO3',1000,'VQA${SUFFIX}F','vqa${SUFFIX}f@test.local',CURDATE()),
       ('Quota 3 C','VQA${SUFFIX}G','$CARGO3',1000,'VQA${SUFFIX}G','vqa${SUFFIX}g@test.local',CURDATE());
INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO,FECHA_INICIO,FECHA_FIN,ESTADO)
SELECT ID_EMPLEADO,DATE_ADD(CURDATE(),INTERVAL 11 DAY),DATE_ADD(CURDATE(),INTERVAL 11 DAY),'APROBADO'
FROM EMPLEADOS WHERE CEDULA='VQA${SUFFIX}A';
INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO,FECHA_INICIO,FECHA_FIN,ESTADO)
SELECT ID_EMPLEADO,DATE_ADD(CURDATE(),INTERVAL 10 DAY),DATE_ADD(CURDATE(),INTERVAL 12 DAY),'PENDIENTE'
FROM EMPLEADOS WHERE CEDULA='VQA${SUFFIX}B';
INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO,FECHA_INICIO,FECHA_FIN,ESTADO)
SELECT ID_EMPLEADO,DATE_ADD(CURDATE(),INTERVAL 10 DAY),DATE_ADD(CURDATE(),INTERVAL 12 DAY),'PENDIENTE'
FROM EMPLEADOS WHERE CEDULA='VQA${SUFFIX}C';
INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO,FECHA_INICIO,FECHA_FIN,ESTADO)
SELECT ID_EMPLEADO,DATE_ADD(CURDATE(),INTERVAL 31 DAY),DATE_ADD(CURDATE(),INTERVAL 31 DAY),'APROBADO'
FROM EMPLEADOS WHERE CEDULA='VQA${SUFFIX}E';
INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO,FECHA_INICIO,FECHA_FIN,ESTADO)
SELECT ID_EMPLEADO,DATE_ADD(CURDATE(),INTERVAL 31 DAY),DATE_ADD(CURDATE(),INTERVAL 31 DAY),'PENDIENTE'
FROM EMPLEADOS WHERE CEDULA='VQA${SUFFIX}F';
INSERT INTO SESIONES (TOKEN,ID_USUARIO,EXPIRA)
SELECT '$TOKEN',ID_USUARIO,DATE_ADD(NOW(),INTERVAL 1 HOUR) FROM USUARIOS WHERE USUARIO='admin';" || exit 1

QA -e "INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO,ESTADO)
VALUES ('Quota 3 inactive','VQA${SUFFIX}H','$CARGO3',1000,'VQA${SUFFIX}H','vqa${SUFFIX}h@test.local',CURDATE(),'INACTIVO');
INSERT INTO VACACIONES_EMPLEADOS (ID_EMPLEADO,FECHA_INICIO,FECHA_FIN,ESTADO)
SELECT ID_EMPLEADO,CURDATE(),CURDATE(),'APROBADO' FROM EMPLEADOS WHERE CEDULA='VQA${SUFFIX}G';" || exit 1

ID_B="$(QA -N -B -e "SELECT V.ID_VACACION FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E USING(ID_EMPLEADO) WHERE E.CEDULA='VQA${SUFFIX}B';")"
ID_C="$(QA -N -B -e "SELECT V.ID_VACACION FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E USING(ID_EMPLEADO) WHERE E.CEDULA='VQA${SUFFIX}C';")"
ID_F="$(QA -N -B -e "SELECT V.ID_VACACION FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E USING(ID_EMPLEADO) WHERE E.CEDULA='VQA${SUFFIX}F';")"
if [[ ! "$ID_B" =~ ^[0-9]+$ || ! "$ID_C" =~ ^[0-9]+$ || ! "$ID_F" =~ ^[0-9]+$ ]]; then
    echo 'FAIL: vacation fixtures were not created' >&2
    exit 1
fi

# Four active staff: at most two may be out. A is approved only on day 11;
# B and C span days 10-12. Keep the winning transaction open briefly so the
# other approval contends on the same cargo locks. Exactly one may be approved.
QAPP -e "SET @TOKEN_SESION='$TOKEN'; START TRANSACTION; CALL SP_GESTIONAR_VACACION($ID_B,'APROBADO'); DO SLEEP(1); COMMIT;" >"$TMP/concurrent-b.log" 2>&1 &
PID_B=$!
QAPP -e "SET @TOKEN_SESION='$TOKEN'; START TRANSACTION; CALL SP_GESTIONAR_VACACION($ID_C,'APROBADO'); DO SLEEP(1); COMMIT;" >"$TMP/concurrent-c.log" 2>&1 &
PID_C=$!
wait "$PID_B"; RC_B=$?
wait "$PID_C"; RC_C=$?
STATE_B="$(QA -N -B -e "SELECT ESTADO FROM VACACIONES_EMPLEADOS WHERE ID_VACACION=$ID_B;")"
STATE_C="$(QA -N -B -e "SELECT ESTADO FROM VACACIONES_EMPLEADOS WHERE ID_VACACION=$ID_C;")"
APPROVED_FOUR="$(QA -N -B -e "SELECT COUNT(*) FROM VACACIONES_EMPLEADOS V JOIN EMPLEADOS E USING(ID_EMPLEADO) WHERE E.CARGO='$CARGO4' AND E.ESTADO='ACTIVO' AND V.ESTADO='APROBADO' AND V.FECHA_INICIO<=DATE_ADD(CURDATE(),INTERVAL 11 DAY) AND V.FECHA_FIN>=DATE_ADD(CURDATE(),INTERVAL 11 DAY);")"
if { [ "$STATE_B" = 'APROBADO' ] && [ "$STATE_C" = 'PENDIENTE' ]; } || { [ "$STATE_C" = 'APROBADO' ] && [ "$STATE_B" = 'PENDIENTE' ]; }; then
    :
else
    fail "concurrent approvals must resolve exactly one request (B=$STATE_B rc=$RC_B, C=$STATE_C rc=$RC_C)"
fi
if [ "$APPROVED_FOUR" != 2 ]; then
    fail "concurrent approvals exceeded or underfilled the cap: $APPROVED_FOUR active absences"
fi

# The losing row remains unchanged after the race and cannot be approved later.
if [ "$STATE_B" = 'PENDIENTE' ]; then REJECT_ID="$ID_B"; else REJECT_ID="$ID_C"; fi
BEFORE_REJECT="$(QA -N -B -e "SELECT CONCAT(ESTADO,'|',FECHA_INICIO,'|',FECHA_FIN) FROM VACACIONES_EMPLEADOS WHERE ID_VACACION=$REJECT_ID;")"
r="$(QAPP -e "SET @TOKEN_SESION='$TOKEN'; CALL SP_GESTIONAR_VACACION($REJECT_ID,'APROBADO');" 2>&1)"; rc=$?
AFTER_REJECT="$(QA -N -B -e "SELECT CONCAT(ESTADO,'|',FECHA_INICIO,'|',FECHA_FIN) FROM VACACIONES_EMPLEADOS WHERE ID_VACACION=$REJECT_ID;")"
if [ "$rc" -eq 0 ] || ! grep -qi 'CUPO' <<<"$r"; then
    fail "the remaining request must be rejected at the cap: $r"
fi
if [ "$AFTER_REJECT" != "$BEFORE_REJECT" ]; then
    fail "rejected approval changed the vacation row: before='$BEFORE_REJECT' after='$AFTER_REJECT'"
fi

# Three active staff plus one inactive staff: floor(3/2)=1. The current-day
# helper must exclude the inactive employee; one approved absence consumes the
# cap. Approval of the pending future request must also remain rejected.
helper="$(QA -N -B -e "CALL SP_VALIDAR_CUPO_VACACIONES('$CARGO3', @DISP); SELECT @DISP;")"
if [ "$helper" != "0" ]; then
    fail "current-day helper must use active headcount and floor: got '$helper'"
fi
BEFORE_F="$(QA -N -B -e "SELECT CONCAT(ESTADO,'|',FECHA_INICIO,'|',FECHA_FIN) FROM VACACIONES_EMPLEADOS WHERE ID_VACACION=$ID_F;")"
r="$(QAPP -e "SET @TOKEN_SESION='$TOKEN'; CALL SP_GESTIONAR_VACACION($ID_F,'APROBADO');" 2>&1)"; rc=$?
AFTER_F="$(QA -N -B -e "SELECT CONCAT(ESTADO,'|',FECHA_INICIO,'|',FECHA_FIN) FROM VACACIONES_EMPLEADOS WHERE ID_VACACION=$ID_F;")"
if [ "$rc" -eq 0 ] || ! grep -qi 'CUPO' <<<"$r"; then
    fail "odd headcount must cap at floor(total/2): $r"
fi
if [ "$AFTER_F" != "$BEFORE_F" ]; then
    fail "odd-headcount rejection changed the vacation row: before='$BEFORE_F' after='$AFTER_F'"
fi

if [ "$failures" -eq 0 ]; then echo 'OK vacation quota: interval cap, threshold, odd headcount, rejection is read-only'; fi
exit "$failures"
