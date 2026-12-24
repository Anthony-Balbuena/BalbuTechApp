#!/usr/bin/env bash
# F2/S1-S2: catalogos y usuarios por la interfaz publica.
set -u
APP="${APP:-./output/app}"
LIMITE="${LIMITE:-180}"
DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"
BALBU_USER="${BALBU_USER:?Falta BALBU_USER}"
BALBU_PASS="${BALBU_PASS:?Falta BALBU_PASS}"
export DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD BALBU_USER BALBU_PASS BALBU_ALLOW_DEV_LOGIN=1
case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO correr: base no es de prueba autorizada ($DB_NAME)." >&2; exit 2 ;;
esac
cd "$(dirname "$0")/.." || exit 1
[ -x "$APP" ] || { echo "FALTA el binario $APP" >&2; exit 1; }
case "$APP" in /*) APP_ABS="$APP" ;; *) APP_ABS="$(pwd)/${APP#./}" ;; esac
M() { MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 --database="$DB_NAME" "$@"; }
N() { M -N -B -e "$1"; }
contar() { N "SELECT (SELECT COUNT(*) FROM USUARIOS WHERE USUARIO LIKE 'zz.formf2%') + (SELECT COUNT(*) FROM EMPLEADOS WHERE NOMBRE LIKE 'ZZ FORMF2%') + (SELECT COUNT(*) FROM PROVEEDORES WHERE NOMBRE LIKE 'ZZ FORMF2%') + (SELECT COUNT(*) FROM CATEGORIAS WHERE NOMBRE LIKE 'ZZ FORMF2%');"; }
marcas="$(contar)" || exit 1
[ "$marcas" = 0 ] || { echo 'NO correr: ya existen marcas ZZ FORMF2.' >&2; exit 2; }
rol="$(N "SELECT ID_ROL FROM ROLES WHERE ESTADO='ACTIVO' ORDER BY ID_ROL LIMIT 1;")" || exit 1
[[ "$rol" =~ ^[1-9][0-9]*$ ]] || { echo 'NO correr: falta rol activo.' >&2; exit 1; }
sufijo="$(printf '%08d' "$$")"
# Los identificadores no deben pertenecer a registros ajenos ni contratos.
colisiones="$(N "SELECT (SELECT COUNT(*) FROM PROVEEDORES WHERE TELEFONO LIKE 'F2${sufijo}%' OR EMAIL LIKE 'f2${sufijo}%@form.test') + (SELECT COUNT(*) FROM EMPLEADOS WHERE CEDULA LIKE 'F2${sufijo}%' OR TELEFONO LIKE 'F2${sufijo}%' OR EMAIL LIKE 'f2${sufijo}%@form.test') + (SELECT COUNT(*) FROM CONTRATOS WHERE CEDULA LIKE 'F2${sufijo}%');")" || exit 1
[ "$colisiones" = 0 ] || { echo 'NO correr: identificadores de prueba ya existen.' >&2; exit 2; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/formularios-f2-app.XXXXXX")" || exit 1
APP_PID=""
fail=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fail=$((fail+1)); }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3 (obtenido '$1', esperado '$2')"; fi; }
limpiar_db() {
    M -e "DELETE L FROM LOG_ACCESOS L JOIN USUARIOS U ON U.ID_USUARIO=L.ID_USUARIO WHERE U.USUARIO LIKE 'zz.formf2%';
          DELETE S FROM SESIONES S JOIN USUARIOS U ON U.ID_USUARIO=S.ID_USUARIO WHERE U.USUARIO LIKE 'zz.formf2%';
          DELETE L FROM LOG_USUARIOS L JOIN USUARIOS U ON U.ID_USUARIO=L.ID_USUARIO WHERE U.USUARIO LIKE 'zz.formf2%';
          DELETE FROM USUARIOS WHERE USUARIO LIKE 'zz.formf2%';
          DELETE FROM EMPLEADOS WHERE NOMBRE LIKE 'ZZ FORMF2%';
          DELETE A FROM AUDITORIA_SISTEMA A JOIN PROVEEDORES P ON A.TABLA_AFECTADA='PROVEEDORES' AND A.ID_REGISTRO_AFECTADO=P.ID_PROVEEDOR WHERE P.NOMBRE LIKE 'ZZ FORMF2%';
          DELETE FROM PROVEEDORES WHERE NOMBRE LIKE 'ZZ FORMF2%';
          DELETE FROM AUDITORIA_SISTEMA WHERE TABLA_AFECTADA='PROVEEDORES' AND ACCION='DELETE' AND VALOR_ANTERIOR LIKE 'Nombre: ZZ FORMF2%';
          DELETE FROM CATEGORIAS WHERE NOMBRE LIKE 'ZZ FORMF2%';"
}
detener() {
    exec 3>&- || true
    if [ -n "$APP_PID" ]; then kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; APP_PID=""; fi
}
limpiar() {
    local rc=$? quedan
    trap - EXIT
    detener
    limpiar_db >/dev/null || fallo 'limpieza de registros ZZ FORMF2'
    quedan="$(contar)" || quedan=ERROR
    igual "$quedan" 0 'sin registros de prueba'
    rm -rf "$TMP"
    if [ "$rc" -ne 0 ] && [ "$fail" -eq 0 ]; then fallo 'ejecucion interrumpida'; fi
    if [ "$fail" -eq 0 ]; then echo 'Resultado: todo OK'; exit 0; fi
    echo "Resultado: $fail fallo(s)"; exit 1
}
trap limpiar EXIT
trap '' PIPE
escribir() { printf '%s\n' "$1" >&3 2>/dev/null; }
pos() { stat -c %s "$TMP/out"; }
esperar_desde() {
    local i tramo
    for ((i=0;i<150;i++)); do
        tramo="$(tail -c +$(($1+1)) "$TMP/out" 2>/dev/null)"
        grep -Fq -- "$2" <<<"$tramo" && return 0
        sleep 0.2
    done
    return 1
}
opcion() { sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk -v etiqueta="$1" 'match($0,/^[0-9]+[.] /) { s=substr($0,RLENGTH+1); sub(/ *$/, "", s); if(s==etiqueta) n=substr($0,1,RLENGTH-2) } END {print n}'; }
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || { fallo "opcion $1"; return 1; }; cursor="$(pos)"; escribir "$n"; }
pedir() {
    local prompt="$1" valor="$2"
    esperar_desde "$cursor" "$prompt" || { fallo "no aparecio $prompt"; return 1; }
    cursor="$(pos)"; escribir "$valor"
}
ver() { esperar_desde "$1" "$2" && ok "$3" || { fallo "$3"; return 1; }; }
seleccionar_id() {
    local id="$1" prompt="$2" i tramo
    for ((i=0;i<150;i++)); do
        tramo="$(tail -c +$((cursor+1)) "$TMP/out" 2>/dev/null)"
        if grep -Fq "$prompt" <<<"$tramo"; then cursor="$(pos)"; escribir "$id"; return 0; fi
        if grep -Fq '[Enter] continuar' <<<"$tramo" && grep -Fq 'Opcion: ' <<<"$tramo"; then
            cursor="$(pos)"; escribir ''; pedir "$prompt" "$id"; return $?
        fi
        sleep 0.2
    done
    fallo "no aparecio seleccion $prompt"; return 1
}
volver() {
    esperar_desde "$cursor" 'Presione Enter para volver' || { fallo 'pausa de pantalla'; return 1; }
    cursor="$(pos)"; escribir ''
    esperar_desde "$cursor" "$1" || { fallo "menu $1"; return 1; }
}
# Cada caso arranca una app y entra desde su propio menu principal.
iniciar() {
    local modulo="$1" entrada="$2"
    detener
    : >"$TMP/out"
    [ -p "$TMP/in" ] || mkfifo "$TMP/in" || { fallo 'crear fifo'; return 1; }
    ( timeout "$LIMITE" "$APP_ABS" <"$TMP/in" >"$TMP/out" 2>&1 ) &
    APP_PID=$!
    exec 3>"$TMP/in"
    esperar_desde 0 'Presione Enter para continuar' || { fallo 'login'; return 1; }
    cursor="$(pos)"; escribir ''
    esperar_desde "$cursor" "$modulo" && ir "$modulo" && esperar_desde "$cursor" "$entrada" || { fallo "menu $modulo"; return 1; }
}
fixture_emp() {
    local letra="$1"
    M -e "INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO) VALUES ('ZZ FORMF2 EMP $letra','F2${sufijo}${letra}','CAJERO',1000,'F2${sufijo}${letra}','f2${sufijo}${letra}@form.test',CURRENT_DATE);" || { fallo "fixture empleado $letra"; return 1; }
}
prov_datos() { pedir 'Nombre completo: ' "$1" && pedir 'Telefono: ' "$2" && pedir 'Email: ' "$3" && pedir 'Direccion (Enter para omitir): ' "$4"; }
cat_datos() { pedir 'Nombre de la categoria: ' "$1" && pedir 'Descripcion (Enter para omitir): ' "$2" && pedir 'Icono (Enter para omitir): ' "$3"; }
fila_prov() { N "SELECT CONCAT(COUNT(*),'|',COALESCE(MAX(TELEFONO),''),'|',COALESCE(MAX(EMAIL),''),'|',COALESCE(MAX(DIRECCION),'')) FROM PROVEEDORES WHERE NOMBRE='$1';"; }
fila_cat() { N "SELECT CONCAT(COUNT(*),'|',COALESCE(MAX(DESCRIPCION),''),'|',COALESCE(MAX(ICONO_URL),'')) FROM CATEGORIAS WHERE NOMBRE='$1';"; }

# a — S1/S2: telefono vacio, re-pregunta y conservacion del resto.
caso_a() {
    iniciar Proveedores 'Agregar proveedor' && ir 'Agregar proveedor' && pedir 'Nombre completo: ' 'ZZ FORMF2 PROV A' || return 1
    inicio="$cursor"; pedir 'Telefono: ' '' || return 1
    ver "$inicio" 'El telefono no puede estar vacio.' 'a: telefono vacio' || return 1
    pedir 'Telefono: ' "F2${sufijo}A" && pedir 'Email: ' "f2${sufijo}a@form.test" && pedir 'Direccion (Enter para omitir): ' 'Calle A' || return 1
    ver "$inicio" 'EXITO: PROVEEDOR "ZZ FORMF2 PROV A" INSERTADO. ID: ' 'a: exito' || return 1
    valor="$(fila_prov 'ZZ FORMF2 PROV A')" || valor=ERROR
    igual "$valor" "1|F2${sufijo}A|f2${sufijo}a@form.test|Calle A" 'a: fila creada una vez'
}
# b — S1: email duplicado, corregir y cancelar, con fixture propio.
caso_b() {
    M -e "INSERT INTO PROVEEDORES (NOMBRE,TELEFONO,EMAIL,DIRECCION) VALUES ('ZZ FORMF2 PROV OTRO','F2${sufijo}B0','f2${sufijo}b0@form.test','Calle otro');" || { fallo 'b: fixture'; return 1; }
    iniciar Proveedores 'Agregar proveedor' && ir 'Agregar proveedor' && prov_datos 'ZZ FORMF2 PROV B' "F2${sufijo}B1" "f2${sufijo}b0@form.test" 'Calle B' || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' 3 && pedir 'Email: ' "f2${sufijo}b1@form.test" || return 1
    ver "$inicio" 'EXITO: PROVEEDOR "ZZ FORMF2 PROV B" INSERTADO. ID: ' 'b: exito' || return 1
    valor="$(fila_prov 'ZZ FORMF2 PROV B')" || valor=ERROR; igual "$valor" "1|F2${sufijo}B1|f2${sufijo}b1@form.test|Calle B" 'b: fila corregida'
    volver 'Agregar proveedor' && ir 'Agregar proveedor' && prov_datos 'ZZ FORMF2 PROV B CANCEL' "F2${sufijo}B2" "f2${sufijo}b0@form.test" 'Calle cancel' || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' '' || return 1
    ver "$inicio" 'Proveedor no guardado.' 'b: cancelacion' || return 1
    valor="$(fila_prov 'ZZ FORMF2 PROV B CANCEL')" || valor=ERROR; igual "$valor" '0|||' 'b: sin fila cancelada'
}
# c — S1/S2: en edicion Enter omite; colision de email y conservacion.
caso_c() {
    M -e "INSERT INTO PROVEEDORES (NOMBRE,TELEFONO,EMAIL,DIRECCION) VALUES ('ZZ FORMF2 PROV C','F2${sufijo}C1','f2${sufijo}c1@form.test','Calle C'),('ZZ FORMF2 PROV C OTRO','F2${sufijo}C2','f2${sufijo}c2@form.test','Calle otro');" || { fallo 'c: fixture'; return 1; }
    local id; id="$(N "SELECT ID_PROVEEDOR FROM PROVEEDORES WHERE NOMBRE='ZZ FORMF2 PROV C';")" || return 1
    iniciar Proveedores 'Actualizar proveedor' && ir 'Actualizar proveedor' && seleccionar_id "$id" 'ID del proveedor: ' && pedir 'Nuevo nombre (Enter para omitir): ' '' && pedir 'Nuevo telefono (Enter para omitir): ' '' && pedir 'Nuevo email (Enter para omitir): ' "f2${sufijo}c2@form.test" && pedir 'Nueva direccion (Enter para omitir): ' '' || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' 3 && pedir 'Nuevo email (Enter para omitir): ' "f2${sufijo}c3@form.test" || return 1
    ver "$inicio" "EXITO: DATOS ACTUALIZADOS PARA EL PROVEEDOR ID: $id" 'c: exito' || return 1
    valor="$(fila_prov 'ZZ FORMF2 PROV C')" || valor=ERROR; igual "$valor" "1|F2${sufijo}C1|f2${sufijo}c3@form.test|Calle C" 'c: fila actualizada y conservada'
}
# d — S1/S2: limite 50 y colision con correccion; fixture propio.
caso_d() {
    M -e "INSERT INTO CATEGORIAS (NOMBRE,DESCRIPCION,ICONO_URL) VALUES ('ZZ FORMF2 CAT OTRO','Otro','otro');" || { fallo 'd: fixture'; return 1; }
    iniciar Categorias 'Agregar Categoria' && ir 'Agregar Categoria' || return 1
    inicio="$cursor"; pedir 'Nombre de la categoria: ' '123456789012345678901234567890123456789012345678901' || return 1
    ver "$inicio" 'ERROR: EL NOMBRE NO PUEDE PASAR DE 50 CARACTERES.' 'd: limite nombre' || return 1
    cat_datos 'ZZ FORMF2 CAT D' 'Descripcion D' 'icono D' || return 1
    ver "$inicio" 'EXITO: CATEGORÍA "ZZ FORMF2 CAT D" INSERTADA. ID: ' 'd: exito limite' || return 1
    valor="$(fila_cat 'ZZ FORMF2 CAT D')" || valor=ERROR; igual "$valor" '1|Descripcion D|icono D' 'd: fila limite'
    volver 'Agregar Categoria' && ir 'Agregar Categoria' && cat_datos 'ZZ FORMF2 CAT OTRO' 'Descripcion D2' 'icono D2' || return 1
    inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' 1 && pedir 'Nombre de la categoria: ' 'ZZ FORMF2 CAT D2' || return 1
    ver "$inicio" 'EXITO: CATEGORÍA "ZZ FORMF2 CAT D2" INSERTADA. ID: ' 'd: exito correccion' || return 1
    valor="$(fila_cat 'ZZ FORMF2 CAT D2')" || valor=ERROR; igual "$valor" '1|Descripcion D2|icono D2' 'd: fila corregida'
}
# e — S1/S2: rol no numerico y usuario duplicado, empleados dedicados.
caso_e() {
    fixture_emp E1 && fixture_emp E2 || return 1
    local e1 e2
    e1="$(N "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE NOMBRE='ZZ FORMF2 EMP E1';")" || return 1
    e2="$(N "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE NOMBRE='ZZ FORMF2 EMP E2';")" || return 1
    M -e "INSERT INTO USUARIOS (ID_EMPLEADO,ID_ROL,USUARIO,CONTRASENA) VALUES ($e1,$rol,'zz.formf2.otro','fixture');" || { fallo 'e: fixture usuario'; return 1; }
    iniciar Usuarios 'Agregar Usuario' && ir 'Agregar Usuario' && pedir 'Nombre del Usuario: ' 'ZZ FORMF2 OTRO' && pedir 'Clave: ' 'ClaveTemporalF2' || return 1
    inicio="$cursor"; pedir 'ID del rol (Numero): ' 'invalido' || return 1
    ver "$inicio" '[!] Error: Formato numérico inválido en los campos ID.' 'e: rol invalido' || return 1
    pedir 'ID del rol (Numero): ' "$rol" && pedir 'ID del empleado (NUMERO): ' "$e2" || return 1
    pedir 'Que campo corrige? (numero, Enter = cancelar): ' 1 && pedir 'Nombre del Usuario: ' 'ZZ FORMF2 E' || return 1
    ver "$inicio" 'EXITO: USUARIO "zz.formf2.e" CREADO.' 'e: exito' || return 1
    valor="$(N "SELECT CONCAT(COUNT(*),'|',COALESCE(MAX(ID_ROL),0),'|',COALESCE(MAX(ID_EMPLEADO),0)) FROM USUARIOS WHERE USUARIO='zz.formf2.e';")" || valor=ERROR
    igual "$valor" "1|$rol|$e2" 'e: usuario creado una vez'
}
# f — S2/preservacion: altas y ediciones validas con fixtures independientes.
caso_f() {
    fixture_emp F || return 1
    local emp id
    emp="$(N "SELECT ID_EMPLEADO FROM EMPLEADOS WHERE NOMBRE='ZZ FORMF2 EMP F';")" || return 1
    iniciar Proveedores 'Agregar proveedor' && ir 'Agregar proveedor' && prov_datos 'ZZ FORMF2 PROV F' "F2${sufijo}F" "f2${sufijo}f@form.test" 'Calle F' || return 1
    inicio="$cursor"; ver "$inicio" 'EXITO: PROVEEDOR "ZZ FORMF2 PROV F" INSERTADO. ID: ' 'f: alta proveedor' || return 1
    valor="$(fila_prov 'ZZ FORMF2 PROV F')" || valor=ERROR; igual "$valor" "1|F2${sufijo}F|f2${sufijo}f@form.test|Calle F" 'f: fila proveedor alta'
    id="$(N "SELECT ID_PROVEEDOR FROM PROVEEDORES WHERE NOMBRE='ZZ FORMF2 PROV F';")" || return 1
    volver 'Actualizar proveedor' && ir 'Actualizar proveedor' && seleccionar_id "$id" 'ID del proveedor: ' && pedir 'Nuevo nombre (Enter para omitir): ' '' && pedir 'Nuevo telefono (Enter para omitir): ' '' && pedir 'Nuevo email (Enter para omitir): ' '' && pedir 'Nueva direccion (Enter para omitir): ' 'Calle F editada' || return 1
    inicio="$cursor"; ver "$inicio" "EXITO: DATOS ACTUALIZADOS PARA EL PROVEEDOR ID: $id" 'f: edicion proveedor' || return 1
    valor="$(fila_prov 'ZZ FORMF2 PROV F')" || valor=ERROR; igual "$valor" "1|F2${sufijo}F|f2${sufijo}f@form.test|Calle F editada" 'f: fila proveedor editada'
    iniciar Categorias 'Agregar Categoria' && ir 'Agregar Categoria' && cat_datos 'ZZ FORMF2 CAT F' 'Descripcion F' 'icono F' || return 1
    inicio="$cursor"; ver "$inicio" 'EXITO: CATEGORÍA "ZZ FORMF2 CAT F" INSERTADA. ID: ' 'f: alta categoria' || return 1
    valor="$(fila_cat 'ZZ FORMF2 CAT F')" || valor=ERROR; igual "$valor" '1|Descripcion F|icono F' 'f: fila categoria alta'
    id="$(N "SELECT ID_CATEGORIA FROM CATEGORIAS WHERE NOMBRE='ZZ FORMF2 CAT F';")" || return 1
    volver 'Actualizar Categoria' && ir 'Actualizar Categoria' && pedir 'ID de la categoria: ' "$id" && pedir 'Nuevo nombre (Enter para omitir): ' '' && pedir 'Nueva descripcion (Enter para omitir): ' 'Descripcion F editada' && pedir 'Nuevo icono (Enter para omitir): ' '' || return 1
    inicio="$cursor"; ver "$inicio" "EXITO: CATEGORÍA ID $id ACTUALIZADA." 'f: edicion categoria' || return 1
    valor="$(fila_cat 'ZZ FORMF2 CAT F')" || valor=ERROR; igual "$valor" '1|Descripcion F editada|icono F' 'f: fila categoria editada'
    iniciar Usuarios 'Agregar Usuario' && ir 'Agregar Usuario' && pedir 'Nombre del Usuario: ' 'ZZ FORMF2 F' && pedir 'Clave: ' 'ClaveTemporalF2' && pedir 'ID del rol (Numero): ' "$rol" && pedir 'ID del empleado (NUMERO): ' "$emp" || return 1
    inicio="$cursor"; ver "$inicio" 'EXITO: USUARIO "zz.formf2.f" CREADO.' 'f: alta usuario' || return 1
    valor="$(N "SELECT CONCAT(COUNT(*),'|',COALESCE(MAX(ID_ROL),0),'|',COALESCE(MAX(ID_EMPLEADO),0)) FROM USUARIOS WHERE USUARIO='zz.formf2.f';")" || valor=ERROR
    igual "$valor" "1|$rol|$emp" 'f: fila usuario'
}
# F2_CASE permite al laboratorio ejecutar cada caso contra la version RED.
for caso in a b c d e f; do
    [ -z "${F2_CASE:-}" ] || [ "$F2_CASE" = "$caso" ] || continue
    "caso_$caso" || fallo "$caso: flujo incompleto"
    detener
done
exit 0
