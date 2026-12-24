#!/usr/bin/env bash
# S42: rechazo de venta y cobro sin turno; venta anterior con turno.
# Tres conexiones independientes, cada una revierte todos sus fixtures.
set -u
DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
case "$DB_NAME" in BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;; *) echo "NO correr: base no es de prueba ($DB_NAME)." >&2; exit 2;; esac
M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@"; }
N() { M -N -B -e "$1"; }
turnos="$(N "SELECT COUNT(*) FROM TURNO_CAJA WHERE ESTADO='ABIERTO';")" || exit 1
if [ "$turnos" != 0 ]; then echo "NO correr: se requieren cero turnos abiertos en $DB_NAME." >&2; exit 2; fi
antes="$(N 'SELECT CONCAT((SELECT COUNT(*) FROM VENTAS),"|",(SELECT COUNT(*) FROM PAGOS));')" || exit 1
fixture="$(N 'SELECT CONCAT(COALESCE((SELECT MIN(ID_EMPLEADO) FROM EMPLEADOS),0),"|",COALESCE((SELECT MIN(ID_CLIENTE) FROM CLIENTES),0),"|",COALESCE((SELECT MIN(ID_METODO_PAGO) FROM METODOS_PAGO),0),"|",COALESCE((SELECT MIN(ID_ROL) FROM ROLES WHERE NOMBRE_ROL="ADMIN"),0));')" || exit 1
IFS='|' read -r emp cli metodo rol <<<"$fixture"
for v in "$emp" "$cli" "$metodo" "$rol"; do [[ "$v" =~ ^[1-9][0-9]*$ ]] || { echo 'FALLO: faltan empleado, cliente, metodo o rol ADMIN.' >&2; exit 1; }; done
TMP="$(mktemp -d "${TMPDIR:-/tmp}/caja-s42.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
fallos=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fallos=$((fallos+1)); }
# Crea una sesion ADMIN temporal, usando el patron de test-credito-alta.
# El usuario, login y sesion estan dentro de la transaccion y se revierten.
cabecera() {
    printf '%s\n' 'START TRANSACTION;'
    printf 'SET @emp=%s, @cli=%s, @met=%s, @rol=%s;\n' "$emp" "$cli" "$metodo" "$rol"
    # USUARIOS.ID_EMPLEADO es unico: un empleado propio (revertido) para el usuario temporal.
    printf '%s\n' "CALL SP_INSERTAR_EMPLEADO('ZZ CAJA S42', '00177799042', 'VENDEDOR', 18000.00, '8097779042', 'zzcaja-s42@test.local', NULL);" \
      "SET @emp=(SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='00177799042');"
    printf '%s\n' "SET @usr=CONCAT('zzt', SUBSTRING(REPLACE(UUID(),'-',''),1,20));" \
      "SET @pepper=(SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE='PEPPER_LOGIN');" \
      "INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL, CLAVE_SERVIDOR) VALUES (@usr, 'x', @emp, @rol, SHA2(CONCAT(IFNULL(@pepper,''),'dk-caja-s42'),256));" \
      "SET @id_u=LAST_INSERT_ID();" \
      "CALL SP_LOGIN_AUTENTICAR(@usr, 'dk-caja-s42');" \
      "SET @TOKEN_SESION=(SELECT TOKEN FROM SESIONES WHERE ID_USUARIO=@id_u AND EXPIRA>NOW() ORDER BY EXPIRA DESC LIMIT 1);" \
      "SET @ID_USUARIO_ACTUAL=@id_u, @ID_EMPLEADO_ACTUAL=@emp;"
}
# --force deja ejecutar ROLLBACK aun despues del SIGNAL. stdout/stderr separados.
{ cabecera; printf '%s\n' 'CALL 21_SP_INICIAR_VENTA(@emp,@cli,@v);' 'ROLLBACK;'; } | M -N -B --force >"$TMP/a.out" 2>"$TMP/a.err" || true
if grep -Fq 'ERROR: NO HAY UN TURNO DE CAJA ABIERTO. ABRA LA CAJA ANTES DE VENDER.' "$TMP/a.err"; then ok 'sin turno: venta rechazada'; else fallo 'sin turno: falta error exacto de venta'; head -3 "$TMP/a.err" >&2; fi
actual="$(N 'SELECT CONCAT((SELECT COUNT(*) FROM VENTAS),"|",(SELECT COUNT(*) FROM PAGOS));')" || exit 1
[ "$actual" = "$antes" ] && ok 'venta rechazada no deja filas' || fallo "venta rechazada cambio conteos: $antes -> $actual"
{ cabecera; printf '%s\n' "INSERT INTO VENTAS (ID_EMPLEADO,ID_CLIENTE,TOTAL) VALUES (@emp,@cli,0);" 'SET @v=LAST_INSERT_ID();' 'CALL 24_SP_REGISTRAR_PAGO(@v,@met,1.00,@emp,1.00,UUID());' 'ROLLBACK;'; } | M -N -B --force >"$TMP/b.out" 2>"$TMP/b.err" || true
if grep -Fq 'ERROR: NO HAY UN TURNO DE CAJA ABIERTO. ABRA LA CAJA ANTES DE COBRAR.' "$TMP/b.err"; then ok 'sin turno: pago rechazado'; else fallo 'sin turno: falta error exacto de pago'; head -3 "$TMP/b.err" >&2; fi
actual="$(N 'SELECT CONCAT((SELECT COUNT(*) FROM VENTAS),"|",(SELECT COUNT(*) FROM PAGOS));')" || exit 1
[ "$actual" = "$antes" ] && ok 'pago rechazado no deja filas' || fallo "pago rechazado cambio conteos: $antes -> $actual"
{ cabecera; printf '%s\n' "INSERT INTO TURNO_CAJA (CAJA,ID_EMPLEADO_APERTURA,MONTO_INICIAL) VALUES ('ZZ CAJATEST',@emp,0);" 'CALL 21_SP_INICIAR_VENTA(@emp,@cli,@v);' "SELECT CONCAT('VENTA_OK=',IFNULL(@v,0));" 'ROLLBACK;'; } | M -N -B --force >"$TMP/c.out" 2>"$TMP/c.err" || true
if [ ! -s "$TMP/c.err" ] && ! grep -qi 'ERROR' "$TMP/c.out" && grep -Eq '^VENTA_OK=[1-9][0-9]*$' "$TMP/c.out"; then ok 'con turno: venta iniciada'; else fallo 'con turno: venta no se inicio limpiamente'; head -3 "$TMP/c.err" "$TMP/c.out" >&2; fi
# (d) Un reintento con la misma clave devuelve el pago original aunque el
# turno ya no este abierto (R3-001): el chequeo del turno va despues de la clave.
{ cabecera; printf '%s\n' "INSERT INTO TURNO_CAJA (CAJA,ID_EMPLEADO_APERTURA,MONTO_INICIAL) VALUES ('ZZ CAJATEST D',@emp,0);" \
    'INSERT INTO VENTAS (ID_EMPLEADO, ID_CLIENTE, TOTAL) VALUES (@emp, @cli, 100.00);' 'SET @vd=LAST_INSERT_ID(), @kd=UUID();' \
    'CALL 24_SP_REGISTRAR_PAGO(@vd,@met,1.00,@emp,1.00,@kd);' "DELETE FROM TURNO_CAJA WHERE CAJA='ZZ CAJATEST D';" \
    'CALL 24_SP_REGISTRAR_PAGO(@vd,@met,1.00,@emp,1.00,@kd);' "SELECT CONCAT('PAGOS_CLAVE=',COUNT(*)) FROM PAGOS WHERE CLAVE_IDEMPOTENCIA=@kd;" 'ROLLBACK;'; } | M -N -B --force >"$TMP/d.out" 2>"$TMP/d.err" || true
if ! grep -q 'ERROR' "$TMP/d.err" && [ "$(grep -c '^EXITO: TOTAL A PAGAR' "$TMP/d.out")" = 2 ] && grep -qx 'PAGOS_CLAVE=1' "$TMP/d.out"; then ok 'reintento sin turno: devuelve el pago original'; else fallo 'reintento sin turno: no devolvio el pago original'; grep 'ERROR' "$TMP/d.err" | head -3 >&2; fi
quedan="$(N "SELECT COUNT(*) FROM TURNO_CAJA WHERE CAJA LIKE 'ZZ CAJATEST%';")" || exit 1
[ "$quedan" = 0 ] && ok 'sin turnos de prueba' || fallo "quedaron $quedan turnos ZZ CAJATEST"
actual="$(N 'SELECT CONCAT((SELECT COUNT(*) FROM VENTAS),"|",(SELECT COUNT(*) FROM PAGOS));')" || exit 1
[ "$actual" = "$antes" ] && ok 'conteos finales sin cambios' || fallo "conteos finales: $antes -> $actual"
if [ "$fallos" = 0 ]; then echo 'Resultado: todo OK'; exit 0; fi
echo "Resultado: $fallos fallo(s)"; exit 1
