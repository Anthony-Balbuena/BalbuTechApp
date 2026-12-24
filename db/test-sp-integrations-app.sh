#!/usr/bin/env bash
# S2/T2: interfaz publica de las cuatro consultas. Solo laboratorio aislado.
# Requiere DB_USER/DB_PASSWORD de la app, DB_ADMIN_USER/DB_ADMIN_PASSWORD y
# BALBU_USER/BALBU_PASS de un usuario con EMPLEADOS_VER, USUARIOS_VER y
# GESTIONAR_ROLES. No carga .env. La autenticacion conserva LOG_ACCESOS y
# puede avanzar contadores; este laboratorio debe estar aislado y sin otros
# procesos. No prueba cumpleanos: no hay fecha de nacimiento.
set -u
DB_HOST="${DB_HOST:-127.0.0.1}"
DB_PORT="${DB_PORT:-3310}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST_LAB}"
if [ "$DB_HOST" != 127.0.0.1 ] || [ "$DB_PORT" != 3310 ] || [ "$DB_NAME" != BALBU_TECH_TEST_LAB ]; then
    echo 'NO correr: solo 127.0.0.1:3310/BALBU_TECH_TEST_LAB.' >&2; exit 2
fi
: "${DB_USER:?Falta DB_USER}" "${DB_PASSWORD:?Falta DB_PASSWORD}"
: "${DB_ADMIN_USER:?Falta DB_ADMIN_USER}" "${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
: "${BALBU_USER:?Falta BALBU_USER}" "${BALBU_PASS:?Falta BALBU_PASS}"
export DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD BALBU_USER BALBU_PASS BALBU_ALLOW_DEV_LOGIN=1
APP="${APP:-./output/app}"
cd "$(dirname "$0")/.." || exit 1
[ -x "$APP" ] || { echo "FALTA el binario $APP" >&2; exit 1; }
case "$APP" in /*) ;; *) APP="$(pwd)/${APP#./}";; esac
M() { MYSQL_PWD="$DB_ADMIN_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_ADMIN_USER" --database="$DB_NAME" "$@"; }
N() { M -N -B -e "$1"; }
# El login borra sesiones vencidas de cualquier usuario. Rehusar el laboratorio
# si alguna podria vencer durante la corrida acotada (timeout 180 segundos).
proximas="$(N 'SELECT COUNT(*) FROM SESIONES WHERE EXPIRA <= DATE_ADD(NOW(), INTERVAL 10 MINUTE);')" || exit 1
[ "$proximas" = 0 ] || { echo 'NO correr: hay sesiones vencidas o proximas a vencer.' >&2; exit 2; }
# No se exige un mes vacío: la verificación identifica el empleado fixture
# entre cualquier aniversario existente. El caso informativo vacío se valida
# solo en un laboratorio que realmente no tenga aniversarios activos.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sp-integraciones-app.XXXXXX")" || exit 1
pid=''; fail=0; iniciado=0
# Solo letras y digitos: nombres cortos para que la tabla no los trunque.
tag="$(printf '%x%x' "$$" "$RANDOM")"
emp="EMP${tag}"; cumple="ANIV${tag}"; usr="usr${tag}"
ced1="C${tag}1"; ced2="C${tag}2"; tel1="T${tag}1"; tel2="T${tag}2"
mail1="${tag}1@qa.test"; mail2="${tag}2@qa.test"
rolz="Z${tag}"; rola="A${tag}"
fallo() { echo "FALLO: $1" >&2; fail=$((fail+1)); }
limpiar() {
    local rc=$? quedan
    trap - EXIT
    exec 3>&- || true
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
    if [ "$iniciado" = 1 ]; then
        # No se deshabilitan triggers ni se borran registros de auditoria/login.
        M -e "DELETE FROM USUARIOS WHERE USUARIO='$usr' AND ID_EMPLEADO IN (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='$ced1'); DELETE FROM EMPLEADOS WHERE CEDULA IN ('$ced1','$ced2') AND NOMBRE IN ('$emp','$cumple'); DELETE FROM ROLES WHERE NOMBRE_ROL IN ('$rolz','$rola');" || fallo 'limpieza de fixtures'
        quedan="$(N "SELECT (SELECT COUNT(*) FROM USUARIOS WHERE USUARIO='$usr') + (SELECT COUNT(*) FROM EMPLEADOS WHERE CEDULA IN ('$ced1','$ced2')) + (SELECT COUNT(*) FROM ROLES WHERE NOMBRE_ROL IN ('$rolz','$rola'));")" || { quedan=ERROR; fallo 'conteo de residuos'; }
        [ "$quedan" = 0 ] || fallo "quedan fixtures: $quedan"
    fi
    rm -rf -- "$TMP"
    if [ "$rc" -ne 0 ] && [ "$fail" -eq 0 ]; then fallo 'ejecucion interrumpida'; fi
    echo 'Nota QA: se conservan auditoria/login y pueden avanzar contadores.'
    echo "Resultado: $fail fallo(s)"
    [ "$fail" -eq 0 ]
}
trap limpiar EXIT
trap '' PIPE
colisiones="$(N "SELECT (SELECT COUNT(*) FROM EMPLEADOS WHERE CEDULA IN ('$ced1','$ced2') OR TELEFONO IN ('$tel1','$tel2') OR EMAIL IN ('$mail1','$mail2') OR NOMBRE IN ('$emp','$cumple')) + (SELECT COUNT(*) FROM CONTRATOS WHERE CEDULA IN ('$ced1','$ced2')) + (SELECT COUNT(*) FROM USUARIOS WHERE USUARIO='$usr') + (SELECT COUNT(*) FROM ROLES WHERE NOMBRE_ROL IN ('$rolz','$rola'));")" || exit 1
[ "$colisiones" = 0 ] || { fallo 'colision de fixture'; exit 1; }
iniciado=1
# Primer rol alfabeticamente posterior al segundo: distingue orden por ID.
M -e "INSERT INTO ROLES (NOMBRE_ROL) VALUES ('$rolz'),('$rola'); INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO) VALUES ('$emp','$ced1','QA',1000,'$tel1','$mail1',DATE_SUB(CURDATE(), INTERVAL 1 MONTH)),('$cumple','$ced2','QA',1000,'$tel2','$mail2',CURDATE()); INSERT INTO USUARIOS (USUARIO,CONTRASENA,ID_EMPLEADO,ID_ROL) SELECT '$usr','fixture-no-login',E.ID_EMPLEADO,R.ID_ROL FROM EMPLEADOS E JOIN ROLES R ON R.NOMBRE_ROL='$rolz' WHERE E.CEDULA='$ced1';" || { fallo 'crear fixtures'; exit 1; }
ids="$(N "SELECT (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='$ced2'),(SELECT ID_USUARIO FROM USUARIOS WHERE USUARIO='$usr'),(SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL='$rolz'),(SELECT ID_ROL FROM ROLES WHERE NOMBRE_ROL='$rola');")" || exit 1
IFS=$'\t' read -r idemp idusr idz ida <<<"$ids"
[[ "$idemp" =~ ^[0-9]+$ && "$idusr" =~ ^[0-9]+$ && "$idz" =~ ^[0-9]+$ && "$ida" =~ ^[0-9]+$ ]] && [ "$idz" -lt "$ida" ] || { fallo 'identificadores de fixture'; exit 1; }
pos() { stat -c %s "$TMP/out"; }
esperar() { local i; for ((i=0;i<150;i++)); do tail -c +$(($1+1)) "$TMP/out" | grep -Fq -- "$2" && return 0; sleep .2; done; fallo "no aparecio $2"; return 1; }
escribir() { printf '%s\n' "$1" >&3; }
opcion() { tail -c +$((menu+1)) "$TMP/out" | sed 's/\x1b\[[0-9;]*m//g' | awk -v e="$1" 'match($0,/^[0-9]+[.] /) { s=substr($0,RLENGTH+1); sub(/ *$/, "", s); if(s==e) n=substr($0,1,RLENGTH-2) } END {print n}'; }
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || { fallo "falta opcion $1"; return 1; }; cursor="$(pos)"; escribir "$n"; }
volver_pausa() { esperar "$1" 'Presione Enter para volver' || return 1; menu="$(pos)"; escribir ''; esperar "$menu" "$2"; }
contiene() { tail -c +$(($1+1)) "$TMP/out" | grep -Fq -- "$2" || { fallo "falta $2"; return 1; }; }
mkfifo "$TMP/in" || exit 1
( timeout 180 "$APP" <"$TMP/in" >"$TMP/out" 2>&1 ) & pid=$!
exec 3>"$TMP/in"
esperar 0 'Presione Enter para continuar' || exit 1
menu="$(pos)"; escribir ''; esperar "$menu" 'Empleados' || exit 1
ir 'Empleados' && esperar "$cursor" 'Aniversarios laborales del mes' || exit 1
menu="$cursor"; ir 'Aniversarios laborales del mes' || exit 1
inicio="$cursor"; esperar "$inicio" 'Presione Enter para volver' || exit 1
contiene "$inicio" 'FECHA DE INGRESO' && contiene "$inicio" "$cumple" && contiene "$inicio" "$idemp |" || exit 1
volver_pausa "$inicio" 'Buscar Empleado' || exit 1
ir 'Buscar Empleado' || exit 1
inicio="$cursor"; esperar "$inicio" 'Ingrese nombre' || exit 1
escribir "$emp"; esperar "$inicio" 'Presione Enter para volver' || exit 1
contiene "$inicio" "$emp" && contiene "$inicio" "$ced1" || exit 1
volver_pausa "$inicio" 'Buscar Empleado' || exit 1
ir 'Buscar Empleado' || exit 1
inicio="$cursor"; esperar "$inicio" 'Ingrese nombre' || exit 1
escribir ''; esperar "$inicio" 'Presione Enter para volver' || exit 1
contiene "$inicio" "$emp" && contiene "$inicio" "$ced1" || exit 1
volver_pausa "$inicio" 'Buscar Empleado' || exit 1
ir 'Volver al Menu Principal' && esperar "$cursor" 'Usuarios' || exit 1
menu="$cursor"; ir 'Usuarios' && esperar "$cursor" 'Buscar Usuario' || exit 1
menu="$cursor"; ir 'Buscar Usuario' || exit 1
inicio="$cursor"; esperar "$inicio" 'Ingrese nombre de usuario o empleado' || exit 1
escribir "$emp"; esperar "$inicio" 'Presione Enter para volver' || exit 1
contiene "$inicio" "$idusr | $usr | ACTIVO" || exit 1
volver_pausa "$inicio" 'Buscar Usuario' || exit 1
ir 'Volver al Menu Principal' && esperar "$cursor" 'Roles' || exit 1
menu="$cursor"; ir 'Roles' && esperar "$cursor" 'Listar Roles' || exit 1
menu="$cursor"; ir 'Listar Roles' || exit 1
inicio="$cursor"; esperar "$inicio" 'Presione Enter para volver' || exit 1
tramo="$(tail -c +$((inicio+1)) "$TMP/out" | sed 's/\x1b\[[0-9;]*m//g')"
printf '%s\n' "$tramo" | awk -v z="$rolz" -v a="$rola" -v iz="$idz" -v ia="$ida" '
  index($0,z) && $1==iz { p=NR } index($0,a) && $1==ia { q=NR }
  END { exit !(p && q && p<q) }' || { fallo 'roles no estan en orden ID'; exit 1; }
echo 'OK: aniversarios, busquedas y orden de roles'
exit 0
