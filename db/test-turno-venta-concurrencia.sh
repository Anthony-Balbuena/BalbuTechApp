#!/usr/bin/env bash
# S2/R4-002: venta y pago deben serializarse con el cierre del turno.
set -u
set -o pipefail
DB_HOST=${DB_HOST:-}; DB_PORT=${DB_PORT:-}; DB_NAME=${DB_NAME:-}
if [[ $DB_HOST != 127.0.0.1 || $DB_PORT != 3310 || $DB_NAME != BALBU_TECH_TEST_LAB ]]; then
    echo 'NO correr: requiere 127.0.0.1:3310/BALBU_TECH_TEST_LAB.' >&2; exit 2
fi
DB_USER=${DB_ADMIN_USER:?Falta DB_ADMIN_USER}
DB_PASSWORD=${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}
cd "$(dirname "$0")/.." || exit 1
. db/lib-sesion-prueba.sh
. db/lib-triggers-prueba.sh || exit 1
sesion_prueba_db() {
    MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 \
        --database="$DB_NAME" -N -B "$@"
}
Q() { sesion_prueba_db -e "$1"; }
fallos=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fallos=$((fallos+1)); }
igual() { if [[ $1 == "$2" ]]; then ok "$3"; else fallo "$3 (obtenido '$1', esperado '$2')"; fi; }

# El login existente elimina sesiones vencidas globalmente; no tocar datos ajenos.
pre=$(Q "SELECT CONCAT((SELECT COUNT(*) FROM TURNO_CAJA WHERE ESTADO='ABIERTO'),'|',(SELECT COUNT(*) FROM TURNO_CAJA WHERE CAJA='ZZ TURNOVENTA CAJA'),'|',(SELECT COUNT(*) FROM SESIONES WHERE EXPIRA<NOW() + INTERVAL 1 HOUR));") || exit 1
if [[ $pre != '0|0|0' ]]; then
    echo "NO correr: turno abierto, marca ocupada o sesiones proximas a vencer ($pre)." >&2; exit 2
fi
libre=$(Q "SELECT CONCAT((SELECT COUNT(*) FROM PAGOS WHERE CLAVE_IDEMPOTENCIA IN ('11111111-1111-4111-8111-111111111111','22222222-2222-4222-8222-222222222222')),'|',(SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA=DATABASE() AND TRIGGER_NAME='TR_BLOQUEAR_BORRADO_VENTA'));") || exit 1
[[ $libre == '0|1' ]] || { echo 'NO correr: claves ocupadas o falta el trigger de venta.' >&2; exit 2; }
counts() {
    Q "SELECT CONCAT_WS('|',(SELECT COUNT(*) FROM TURNO_CAJA),(SELECT COUNT(*) FROM VENTAS),(SELECT COUNT(*) FROM PAGOS),(SELECT COUNT(*) FROM HISTORIAL_ESTADOS_VENTA),(SELECT COUNT(*) FROM BONOS_EMPLEADOS),(SELECT COUNT(*) FROM EMPLEADOS),(SELECT COUNT(*) FROM USUARIOS),(SELECT COUNT(*) FROM SESIONES),(SELECT COUNT(*) FROM LOG_ACCESOS),(SELECT COUNT(*) FROM LOG_USUARIOS),(SELECT COUNT(*) FROM LOG_PERMISO_SP));"
}
antes=$(counts) || exit 1
cli=$(Q 'SELECT ID_CLIENTE FROM CLIENTES ORDER BY ID_CLIENTE LIMIT 1;') || exit 1
met=$(Q "SELECT ID_METODO_PAGO FROM METODOS_PAGO WHERE NOMBRE='EFECTIVO' ORDER BY ID_METODO_PAGO LIMIT 1;") || exit 1
[[ $cli =~ ^[1-9][0-9]*$ && $met =~ ^[1-9][0-9]*$ ]] || { echo 'NO correr: faltan cliente o metodo EFECTIVO.' >&2; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/turnoventa.XXXXXX") || exit 1
marca="turnoventa-$$-$(date +%s)"
pida=''; pidb=''; creado=0
limpiar_fixture() {
    local limpieza_rc=0
    if ! triggers_guardar TR_BLOQUEAR_BORRADO_VENTA; then
        fallo 'no se guardo el trigger; no se borro el fixture'
        return 1
    fi
    # Solo ventas de nuestro empleado, que no existia antes de la prueba.
    sesion_prueba_db --force <<SQL >/dev/null || limpieza_rc=1
DROP TRIGGER IF EXISTS TR_BLOQUEAR_BORRADO_VENTA;
DELETE P FROM PAGOS P JOIN VENTAS V ON V.ID_VENTA=P.ID_VENTA WHERE V.ID_EMPLEADO=$SESION_PRUEBA_ID_EMPLEADO;
DELETE B FROM BONOS_EMPLEADOS B JOIN VENTAS V ON B.DESCRIPCION=CONCAT('Comisión por venta #',V.ID_VENTA) WHERE V.ID_EMPLEADO=$SESION_PRUEBA_ID_EMPLEADO;
DELETE H FROM HISTORIAL_ESTADOS_VENTA H JOIN VENTAS V ON V.ID_VENTA=H.ID_VENTA WHERE V.ID_EMPLEADO=$SESION_PRUEBA_ID_EMPLEADO;
DELETE FROM VENTAS WHERE ID_EMPLEADO=$SESION_PRUEBA_ID_EMPLEADO;
DELETE FROM TURNO_CAJA WHERE CAJA='ZZ TURNOVENTA CAJA' AND ID_EMPLEADO_APERTURA=$SESION_PRUEBA_ID_EMPLEADO;
SQL
    triggers_restaurar || { fallo 'restauracion de trigger tras limpieza'; limpieza_rc=1; }
    [[ $limpieza_rc == 0 ]] || { fallo 'limpieza de ventas, pagos o turno'; return 1; }
    [[ $(Q "SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA=DATABASE() AND TRIGGER_NAME='TR_BLOQUEAR_BORRADO_VENTA';") == 1 ]] || { fallo 'trigger de venta no restaurado'; return 1; }
}
limpiar() {
    local rc=$? despues restaurado=1
    trap - EXIT
    [[ -z $pida ]] || wait "$pida" 2>/dev/null || true
    [[ -z $pidb ]] || wait "$pidb" 2>/dev/null || true
    if (( creado )); then limpiar_fixture || true; fi
    if [[ ${TRIGGERS_PRUEBA_LISTO:-0} == 1 ]]; then
        triggers_restaurar || { fallo 'restauracion de trigger al salir'; restaurado=0; }
    fi
    sesion_prueba_usuario_borrar || fallo 'limpieza de usuario y sesion'
    despues=$(counts) || despues=ERROR
    igual "$despues" "$antes" 'conteos restaurados'
    if (( restaurado )); then triggers_limpiar_tmp || fallo 'limpieza temporal de trigger'
    else echo "AVISO: captura conservada en $TRIGGERS_PRUEBA_TMP" >&2; fi
    rm -f "$tmp/a" "$tmp/b" "$tmp/probe"
    rmdir "$tmp" || fallo 'directorio temporal'
    if (( fallos )); then echo "Resultado: $fallos fallo(s)"; exit 1; fi
    if (( rc != 0 )); then echo 'FALLO: salida anticipada' >&2; echo 'Resultado: 1 fallo(s)'; exit 1; fi
    echo 'Resultado: todo OK'
}
trap limpiar EXIT
if ! sesion_prueba_usuario_crear "$marca" ADMIN; then fallo 'crear usuario de prueba'; exit 1; fi
creado=1
emp=$SESION_PRUEBA_ID_EMPLEADO

abrir() {
    Q "INSERT INTO TURNO_CAJA(CAJA,ID_EMPLEADO_APERTURA,MONTO_INICIAL) VALUES ('ZZ TURNOVENTA CAJA',$emp,0); SELECT LAST_INSERT_ID();"
}
# Las conexiones autentican en transacciones previas: SP_LOGIN_AUTENTICAR
# bloquea la fila del usuario, lo que de otro modo falsearia la medicion.
trabajador_a() {
    local tipo=$1 turno=$2 venta=${3:-0} lock_a="tv-${marca}-${1}-a" lock_b="tv-${marca}-${1}-b"
    { printf '%s\n' 'START TRANSACTION;'; sesion_prueba_login_sql "$marca"; printf '%s\n' "COMMIT; START TRANSACTION;"
      cat <<SQL
DELIMITER //
BEGIN NOT ATOMIC
 DECLARE n INT DEFAULT 0;
 WHILE IS_USED_LOCK('$lock_b') IS NULL AND n < 150 DO DO SLEEP(0.1); SET n=n+1; END WHILE;
 IF IS_USED_LOCK('$lock_b') IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Timeout B'; END IF;
END //
DELIMITER ;
SQL
      if [[ $tipo == venta ]]; then
          printf '%s\n' "CALL 21_SP_INICIAR_VENTA($emp,$cli,@v); SELECT CONCAT('##VENTA|',@v);"
      else
          printf '%s\n' "CALL 24_SP_REGISTRAR_PAGO($venta,$met,10.00,$emp,10.00,'11111111-1111-4111-8111-111111111111');"
      fi
      cat <<SQL
SET @ready=GET_LOCK('$lock_a',0);
DELIMITER //
BEGIN NOT ATOMIC IF @ready<>1 OR @ready IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='No se obtuvo lock A'; END IF; END //
DELIMITER ;
DO SLEEP(4);
COMMIT;
DO RELEASE_LOCK('$lock_a');
SQL
    } | sesion_prueba_db | awk -F '\t' '$1 != "OK"'
}
trabajador_b() {
    local tipo=$1 turno=$2 lock_a="tv-${marca}-${1}-a" lock_b="tv-${marca}-${1}-b"
    # Login confirmado primero; el CALL de cierre corre en autocommit como la app.
    { printf '%s\n' 'START TRANSACTION;'; sesion_prueba_login_sql "$marca"; printf '%s\n' 'COMMIT;'
      cat <<SQL
SET @ready=GET_LOCK('$lock_b',0);
DELIMITER //
BEGIN NOT ATOMIC
 DECLARE n INT DEFAULT 0;
 IF @ready<>1 OR @ready IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='No se obtuvo lock B'; END IF;
 WHILE IS_USED_LOCK('$lock_a') IS NULL AND n < 150 DO DO SLEEP(0.1); SET n=n+1; END WHILE;
 IF IS_USED_LOCK('$lock_a') IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Timeout A'; END IF;
END //
DELIMITER ;
SET @inicio=SYSDATE(6);
CALL SP_CERRAR_TURNO($turno,0,$emp);
SET @fin=SYSDATE(6);
SELECT CONCAT('##ESPERA|',TIMESTAMPDIFF(MICROSECOND,@inicio,@fin));
DO RELEASE_LOCK('$lock_b');
SQL
    } | sesion_prueba_db | awk -F '\t' '$1 != "OK"'
}
carrera() {
    local tipo=$1 turno=$2 venta=${3:-0} ra=0 rb=0 espera
    trabajador_a "$tipo" "$turno" "$venta" >"$tmp/a" 2>&1 & pida=$!
    trabajador_b "$tipo" "$turno" >"$tmp/b" 2>&1 & pidb=$!
    wait "$pida" || ra=$?; pida=''
    wait "$pidb" || rb=$?; pidb=''
    if (( ra || rb )); then
        fallo "$tipo: conexiones rc=$ra/$rb"; awk '{print}' "$tmp/a" "$tmp/b" >&2; return 1
    fi
    espera=$(awk -F'|' '$1=="##ESPERA" {print $2}' "$tmp/b")
    if [[ $espera =~ ^[0-9]+$ ]] && (( espera >= 2500000 )); then ok "$tipo: cierre espero $espera microsegundos"; else fallo "$tipo: cierre no espero 2.5 segundos ($espera)"; fi
}

# Caso venta: A guarda antes del cierre; luego se rechaza una nueva venta.
turno=$(abrir) || { fallo 'abrir turno venta'; exit 1; }
[[ $turno =~ ^[1-9][0-9]*$ ]] || { fallo 'ID turno venta invalido'; exit 1; }
carrera venta "$turno" || exit 1
venta_a=$(awk -F'|' '$1=="##VENTA" {print $2}' "$tmp/a")
[[ $venta_a =~ ^[1-9][0-9]*$ ]] || { fallo 'ID venta invalido'; exit 1; }
igual "$(Q "SELECT COUNT(*) FROM VENTAS V JOIN TURNO_CAJA T ON T.ID_TURNO=$turno WHERE V.ID_VENTA=$venta_a AND V.ID_EMPLEADO=$emp AND T.ESTADO='CERRADO' AND V.FECHA BETWEEN T.FECHA_APERTURA AND T.FECHA_CIERRE;")" 1 'venta de A existe dentro del turno cerrado'
probe_rc=0
{ printf '%s\n' 'START TRANSACTION;'; sesion_prueba_login_sql "$marca"; printf '%s\n' "COMMIT; CALL 21_SP_INICIAR_VENTA($emp,$cli,@v);"; } | sesion_prueba_db 2>"$tmp/probe" | awk -F '\t' '$1 != "OK"' >>"$tmp/probe" || probe_rc=$?
if (( probe_rc != 0 )) && grep -Fxq 'ERROR 1644 (45000) at line 1: ERROR: NO HAY UN TURNO DE CAJA ABIERTO. ABRA LA CAJA ANTES DE VENDER.' "$tmp/probe"; then
    ok 'venta posterior rechazada con el mensaje esperado'
elif (( probe_rc != 0 )) && grep -Eq '^ERROR 1644 \(45000\) at line [0-9]+: ERROR: NO HAY UN TURNO DE CAJA ABIERTO\. ABRA LA CAJA ANTES DE VENDER\.$' "$tmp/probe"; then
    ok 'venta posterior rechazada con el mensaje esperado'
else fallo 'venta posterior no rechazo con el mensaje exacto'; awk '{print}' "$tmp/probe" >&2; fi
igual "$(Q "SELECT COUNT(*) FROM VENTAS WHERE ID_EMPLEADO=$emp;")" 1 'rechazo no creo venta'

# Caso pago: fixture sin detalles y pago parcial; el cierre debe incluirlo.
turno_pago=$(abrir) || { fallo 'abrir turno pago'; exit 1; }
[[ $turno_pago =~ ^[1-9][0-9]*$ ]] || { fallo 'ID turno pago invalido'; exit 1; }
venta_pago=$(Q "INSERT INTO VENTAS(ID_EMPLEADO,ID_CLIENTE,TOTAL) VALUES($emp,$cli,100.00); SELECT LAST_INSERT_ID();") || { fallo 'crear venta para pago'; exit 1; }
[[ $venta_pago =~ ^[1-9][0-9]*$ ]] || { fallo 'ID venta pago invalido'; exit 1; }
carrera pago "$turno_pago" "$venta_pago" || exit 1
igual "$(Q "SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA=$venta_pago AND MONTO=10.00 AND ESTADO='ACTIVO';")" 1 'pago de A existe'
igual "$(Q "SELECT COUNT(*) FROM TURNO_CAJA WHERE ID_TURNO=$turno_pago AND ESTADO='CERRADO' AND SALDO_ESPERADO=10.00;")" 1 'cuadre incluye el pago'
# R3-001: el replay autentico todavia funciona despues del cierre.
probe_rc=0
{ printf '%s\n' 'START TRANSACTION;'; sesion_prueba_login_sql "$marca"; printf '%s\n' "COMMIT; CALL 24_SP_REGISTRAR_PAGO($venta_pago,$met,10.00,$emp,10.00,'11111111-1111-4111-8111-111111111111');"; } | sesion_prueba_db 2>"$tmp/probe" | awk -F '\t' '$1 != "OK"' >>"$tmp/probe" || probe_rc=$?
if (( probe_rc == 0 )) && grep -Fq 'EXITO: TOTAL A PAGAR 10.00, RECIBIDO 10.00, DEVUELTO 0.00.' "$tmp/probe"; then ok 'replay de pago despues del cierre'; else fallo 'replay de pago despues del cierre'; fi
probe_rc=0
{ printf '%s\n' 'START TRANSACTION;'; sesion_prueba_login_sql "$marca"; printf '%s\n' "COMMIT; CALL 24_SP_REGISTRAR_PAGO($venta_pago,$met,10.00,$emp,10.00,'22222222-2222-4222-8222-222222222222');"; } | sesion_prueba_db 2>"$tmp/probe" | awk -F '\t' '$1 != "OK"' >>"$tmp/probe" || probe_rc=$?
if (( probe_rc != 0 )) && grep -Eq '^ERROR 1644 \(45000\) at line [0-9]+: ERROR: NO HAY UN TURNO DE CAJA ABIERTO\. ABRA LA CAJA ANTES DE COBRAR\.$' "$tmp/probe"; then ok 'pago nuevo posterior rechazado'; else fallo 'pago nuevo posterior no rechazo con el mensaje exacto'; fi
igual "$(Q "SELECT COUNT(*) FROM PAGOS WHERE ID_VENTA=$venta_pago;")" 1 'replay y rechazo no duplicaron pago'
exit 0
