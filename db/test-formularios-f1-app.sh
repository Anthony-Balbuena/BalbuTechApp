#!/usr/bin/env bash
# F1/S1-S2: ediciones y alta de empleado por la interfaz publica.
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
marcas="$(N "SELECT (SELECT COUNT(*) FROM CLIENTES WHERE NOMBRE LIKE 'ZZ FORMF1%') + (SELECT COUNT(*) FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ FORMF1%') + (SELECT COUNT(*) FROM EMPLEADOS WHERE NOMBRE LIKE 'ZZ FORMF1%');")" || exit 1
[ "$marcas" = 0 ] || { echo 'NO correr: ya existen marcas ZZ FORMF1.' >&2; exit 2; }
marca="$(N 'SELECT ID_MARCA FROM MARCAS ORDER BY ID_MARCA LIMIT 1;')" || exit 1
categoria="$(N 'SELECT ID_CATEGORIA FROM CATEGORIAS ORDER BY ID_CATEGORIA LIMIT 1;')" || exit 1
proveedor="$(N 'SELECT ID_PROVEEDOR FROM PROVEEDORES ORDER BY ID_PROVEEDOR LIMIT 1;')" || exit 1
for id in "$marca" "$categoria" "$proveedor"; do
    [[ "$id" =~ ^[1-9][0-9]*$ ]] || { echo 'NO correr: faltan marca, categoria o proveedor.' >&2; exit 1; }
done
sufijo="$(printf '%08d' "$$")"
ced1="1${sufijo}01"; ced2="1${sufijo}02"; ced3="1${sufijo}03"
emp1="E${sufijo}1"; emp2="E${sufijo}2"; emp3="E${sufijo}3"
tel1="C${sufijo}1"; tel2="C${sufijo}2"; tele1="T${sufijo}1"; tele2="T${sufijo}2"; tele3="T${sufijo}3"
mail1="c${sufijo}1@form.test"; mail2="c${sufijo}2@form.test"; mail3="c${sufijo}3@form.test"
maile1="e${sufijo}1@form.test"; maile2="e${sufijo}2@form.test"; maile3="e${sufijo}3@form.test"
cod1="F1A${sufijo}"; cod2="F1B${sufijo}"; cod3="F1C${sufijo}"
colisiones="$(N "SELECT (SELECT COUNT(*) FROM CLIENTES WHERE CEDULA IN ('$ced1','$ced2','$ced3') OR TELEFONO IN ('$tel1','$tel2') OR EMAIL IN ('$mail1','$mail2','$mail3')) + (SELECT COUNT(*) FROM PRODUCTOS WHERE CODIGO IN ('$cod1','$cod2','$cod3')) + (SELECT COUNT(*) FROM EMPLEADOS WHERE CEDULA IN ('$emp1','$emp2','$emp3') OR TELEFONO IN ('$tele1','$tele2','$tele3') OR EMAIL IN ('$maile1','$maile2','$maile3')) + (SELECT COUNT(*) FROM CONTRATOS WHERE CEDULA IN ('$emp1','$emp2','$emp3'));")" || exit 1
[ "$colisiones" = 0 ] || { echo 'NO correr: identificadores de prueba ya existen.' >&2; exit 2; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/formularios-f1-app.XXXXXX")" || exit 1
APP_PID=""
fail=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fail=$((fail+1)); }
igual() { if [ "$1" = "$2" ]; then ok "$3"; else fallo "$3 (obtenido '$1', esperado '$2')"; fi; }
limpiar_db() {
    M -e "DELETE A FROM AUDITORIA_SISTEMA A JOIN CLIENTES C ON A.TABLA_AFECTADA='CLIENTES' AND A.ID_REGISTRO_AFECTADO=C.ID_CLIENTE WHERE C.NOMBRE LIKE 'ZZ FORMF1%';
          DELETE A FROM AUDITORIA_SISTEMA A JOIN PRODUCTOS P ON A.TABLA_AFECTADA='PRODUCTOS' AND A.ID_REGISTRO_AFECTADO=P.ID_PRODUCTO WHERE P.NOMBRE LIKE 'ZZ FORMF1%';
          DELETE H FROM HISTORIAL_ESTADOS_PRODUCTO H JOIN PRODUCTOS P ON P.ID_PRODUCTO=H.ID_PRODUCTO WHERE P.NOMBRE LIKE 'ZZ FORMF1%';
          DELETE I FROM INVENTARIO I JOIN PRODUCTOS P ON P.ID_PRODUCTO=I.ID_PRODUCTO WHERE P.NOMBRE LIKE 'ZZ FORMF1%';
          DELETE FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ FORMF1%';
          DELETE FROM CLIENTES WHERE NOMBRE LIKE 'ZZ FORMF1%';
          DELETE FROM EMPLEADOS WHERE NOMBRE LIKE 'ZZ FORMF1%';"
}
limpiar() {
    local rc=$?
    trap - EXIT
    exec 3>&- || true
    if [ -n "$APP_PID" ]; then kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; fi
    limpiar_db >/dev/null || fallo 'limpieza de registros ZZ FORMF1'
    rm -rf "$TMP"
    if [ "$rc" -ne 0 ] && [ "$fail" -eq 0 ]; then fallo 'ejecucion interrumpida'; fi
    if [ "$fail" -eq 0 ]; then echo 'Resultado: todo OK'; exit 0; fi
    echo "Resultado: $fail fallo(s)"; exit 1
}
trap limpiar EXIT
trap '' PIPE
# El trap esta instalado antes del primer INSERT. Contratos con estas cedulas
# ya se descartaron: TR_VINCULAR_CONTRATO no modificara datos ajenos.
M -e "INSERT INTO CLIENTES (NOMBRE,CEDULA,TELEFONO,EMAIL,DIRECCION) VALUES ('ZZ FORMF1 CLI','$ced1','$tel1','$mail1','Calle 1'),('ZZ FORMF1 CLI OTRO','$ced2','$tel2','$mail2','Calle 2');
      INSERT INTO PRODUCTOS (NOMBRE,DESCRIPCION,PRECIO,P_COMPRA,CODIGO,ID_MARCA,ID_CATEGORIA,ID_PROVEEDOR) VALUES ('ZZ FORMF1 PROD','Descripcion original',35.75,12.50,'$cod1',$marca,$categoria,$proveedor),('ZZ FORMF1 PROD OTRO','Descripcion original',35.75,12.50,'$cod2',$marca,$categoria,$proveedor);
      INSERT INTO EMPLEADOS (NOMBRE,CEDULA,CARGO,SALARIO,TELEFONO,EMAIL,FECHA_INGRESO) VALUES ('ZZ FORMF1 EMP OTRO','$emp1','CAJERO',1000,'$tele1','$maile1',CURRENT_DATE);" || { fallo 'crear fixture'; exit 1; }
cli="$(N "SELECT ID_CLIENTE FROM CLIENTES WHERE NOMBRE='ZZ FORMF1 CLI';")" || { fallo 'ID cliente'; exit 1; }
prod="$(N "SELECT ID_PRODUCTO FROM PRODUCTOS WHERE NOMBRE='ZZ FORMF1 PROD';")" || { fallo 'ID producto'; exit 1; }
for id in "$cli" "$prod"; do [[ "$id" =~ ^[1-9][0-9]*$ ]] || { fallo 'ID fixture invalido'; exit 1; }; done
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
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || return 1; cursor="$(pos)"; escribir "$n"; }
pedir() {
    local prompt="$1" valor="$2"
    esperar_desde "$cursor" "$prompt" || { fallo "no aparecio $prompt"; return 1; }
    cursor="$(pos)"; escribir "$valor"
}
ver() { esperar_desde "$1" "$2" && ok "$3" || { fallo "$3"; return 1; }; }
# Acepta tanto listados cortos como el paginador de multiples paginas.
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
cliente_fila() { N "SELECT CONCAT(NOMBRE,'|',CEDULA,'|',TELEFONO,'|',EMAIL,'|',DIRECCION) FROM CLIENTES WHERE ID_CLIENTE=$cli;"; }
producto_fila() { N "SELECT CONCAT(NOMBRE,'|',DESCRIPCION,'|',PRECIO,'|',P_COMPRA,'|',CODIGO,'|',ID_MARCA,'|',ID_CATEGORIA,'|',ID_PROVEEDOR) FROM PRODUCTOS WHERE ID_PRODUCTO=$prod;"; }
cliente_inicio() { ir 'Actualizar Cliente' && seleccionar_id "$cli" 'ID del cliente: '; }
cliente_campos() {
    pedir 'Nuevo nombre (Enter para omitir): ' '' && pedir 'Nuevo telefono (Enter para omitir): ' '' &&
    pedir 'Nuevo email (Enter para omitir): ' "$1" && pedir 'Nueva direccion (Enter para omitir): ' '' &&
    pedir 'Nueva cedula (Enter para omitir): ' "$2"
}
producto_inicio() { ir 'Actualizar Datos' && seleccionar_id "$prod" 'ID del producto a modificar (NUMERO): '; }
producto_fin_campos() {
    pedir 'Nuevo precio $ (Enter = (sin cambio)): ' '' && pedir 'Nueva Marca (ID NUMERO, Enter = (sin cambio)): ' '' &&
    pedir 'Nueva Categoria (ID NUMERO, Enter = (sin cambio)): ' '' && pedir 'Nuevo Proveedor (ID NUMERO, Enter = (sin cambio)): ' '' &&
    pedir 'Nueva Imagen (ruta o URL, Enter para omitir): ' '' && pedir 'Precio de compra $ (Enter = (sin cambio)): ' '' &&
    pedir 'Es repuesto de garantia? (s/N, Enter = no cambiar): ' ''
}
producto_exito() {
    ver "$1" ">>> EXITO: EL PRODUCTO \"ZZ FORMF1 PROD\" FUE ACTUALIZADO. (CÓDIGO: $cod_actual) <<<" "$2 mensaje de exito" && pedir 'Exento de ITBIS? (s/N, Enter = no cambiar): ' '' && volver 'Agregar Productos'
}
mkfifo "$TMP/in" || { fallo 'crear fifo'; exit 1; }
( timeout "$LIMITE" "$APP_ABS" <"$TMP/in" >"$TMP/out" 2>&1 ) &
APP_PID=$!
exec 3>"$TMP/in"
esperar_desde 0 'Presione Enter para continuar' || { fallo 'login'; exit 1; }
cursor="$(pos)"; escribir ''
esperar_desde "$cursor" 'Clientes' && ir 'Clientes' && esperar_desde "$cursor" 'Actualizar Cliente' || { fallo 'menu clientes'; exit 1; }
# a: email invalido se repite; Enter conserva los demas campos.
cliente_inicio || exit 1
pedir 'Nuevo nombre (Enter para omitir): ' '' && pedir 'Nuevo telefono (Enter para omitir): ' '' || exit 1
inicio="$cursor"; pedir 'Nuevo email (Enter para omitir): ' 'luis@gmailcom' || exit 1
ver "$inicio" 'Email invalido: debe tener @ y un punto despues (ej: nombre@gmail.com).' 'a: email invalido' || exit 1
pedir 'Nuevo email (Enter para omitir): ' "$mail3" && pedir 'Nueva direccion (Enter para omitir): ' '' && pedir 'Nueva cedula (Enter para omitir): ' '' || exit 1
ver "$inicio" ">>> EXITO: EL CLIENTE \"ZZ FORMF1 CLI\" FUE ACTUALIZADO. (EMAIL: $mail3) <<<" 'a: exito' && volver 'Actualizar Cliente' || exit 1
valor="$(cliente_fila)" || valor=ERROR; igual "$valor" "ZZ FORMF1 CLI|$ced1|$tel1|$mail3|Calle 1" 'a: fila cliente'
# b: duplicado, resumen, reparacion; luego cancelar sin modificar.
cliente_inicio && cliente_campos '' "$ced2" || exit 1
inicio="$cursor"; ver "$inicio" 'Que campo corrige? (numero, Enter = cancelar): ' 'b: correccion' || exit 1
ver "$inicio" "5. Cedula: $ced2" 'b: resumen' || exit 1
cursor="$(pos)"; escribir 5; pedir 'Nueva cedula (Enter para omitir): ' "$ced3" || exit 1
ver "$inicio" ">>> EXITO: EL CLIENTE \"ZZ FORMF1 CLI\" FUE ACTUALIZADO. (EMAIL: $mail3) <<<" 'b: exito' && volver 'Actualizar Cliente' || exit 1
valor="$(cliente_fila)" || valor=ERROR; igual "$valor" "ZZ FORMF1 CLI|$ced3|$tel1|$mail3|Calle 1" 'b: fila corregida'
cliente_inicio && cliente_campos '' "$ced2" || exit 1
inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' '' || exit 1
ver "$inicio" 'Cliente no actualizado.' 'b: cancelacion' && volver 'Actualizar Cliente' || exit 1
valor="$(cliente_fila)" || valor=ERROR; igual "$valor" "ZZ FORMF1 CLI|$ced3|$tel1|$mail3|Calle 1" 'b: fila sin cambios'
# f: edicion valida anterior.
cliente_inicio && cliente_campos '' '' || exit 1
inicio="$cursor"; ver "$inicio" ">>> EXITO: EL CLIENTE \"ZZ FORMF1 CLI\" FUE ACTUALIZADO. (EMAIL: $mail3) <<<" 'f: cliente exito' && volver 'Actualizar Cliente' || exit 1
valor="$(cliente_fila)" || valor=ERROR; igual "$valor" "ZZ FORMF1 CLI|$ced3|$tel1|$mail3|Calle 1" 'f: cliente conservado'
ir 'Volver al Menu Principal' && esperar_desde "$cursor" 'Productos' && ir 'Productos' && esperar_desde "$cursor" 'Actualizar Datos' || { fallo 'menu productos'; exit 1; }
# S3: alta rechazada por codigo duplicado; corregir codigo no repite el resumen.
inicio_alta="$(pos)"; ir 'Agregar Productos' || exit 1
pedir 'Nombre del Producto: ' 'ZZ FORMF1 PROD ALTA' && pedir 'Codigo del producto (Ej: CPU-001): ' "$cod1" &&
pedir 'Descripcion del Producto: ' 'Descripcion valida alta' && pedir 'Marca del producto (ID-NUMERO): ' "$marca" &&
pedir 'Categoria del Producto (ID-NUMERO): ' "$categoria" && pedir 'Precio de compra $ (Enter = 0): ' '12.50' &&
pedir 'Precio de venta del Producto $ (sin ITBIS): ' '35.75' && pedir 'Exento de ITBIS? (s/N): ' 'n' &&
pedir 'ID del Proveedor (ID-NUMERO): ' "$proveedor" && pedir 'Imagen (ruta o URL, presione Enter para omitir): ' '' &&
pedir 'Es repuesto de garantia? (s/N): ' 'n' || exit 1
ver "$inicio_alta" 'Que campo corrige? (numero, Enter = cancelar): ' 'S3 alta duplicada' || exit 1
valor="$(N "SELECT COUNT(*) FROM PRODUCTOS WHERE NOMBRE='ZZ FORMF1 PROD ALTA';")" || valor=ERROR
igual "$valor" 0 'S3 alta rechazada sin insertar'
cursor="$(pos)"; escribir 2; pedir 'Codigo del producto (Ej: CPU-001): ' "$cod3" || exit 1
ver "$inicio_alta" '>>> EXITO: PRODUCTO "ZZ FORMF1 PROD ALTA" REGISTRADO CORRECTAMENTE. <<<' 'S3 alta corregida' || exit 1
resumen="$(tail -c +$((inicio_alta+1)) "$TMP/out" | grep -cF 'El cliente pagara: $')"
igual "$resumen" 1 'S3 resumen aparece una sola vez al corregir codigo'
valor="$(N "SELECT CONCAT(COUNT(*),'|',COALESCE(MAX(CODIGO),''),'|',COALESCE(MAX(PRECIO),0)) FROM PRODUCTOS WHERE NOMBRE='ZZ FORMF1 PROD ALTA';")" || valor=ERROR
igual "$valor" "1|$cod3|35.75" 'S3 alta guardada una vez'
volver 'Agregar Productos' || exit 1
# Reservar cod3 para las ediciones siguientes sin borrar el producto creado.
cod3="F1D${sufijo}"
valor="$(N "SELECT COUNT(*) FROM PRODUCTOS WHERE CODIGO='$cod3';")" || valor=ERROR
[ "$valor" = 0 ] || { fallo 'S3 codigo de edicion ya existe'; exit 1; }
# c: descripcion corta, re-pregunta y conservacion de campos.
producto_inicio && pedir 'Nuevo nombre: ' '' && pedir 'Nuevo codigo: ' '' || exit 1
inicio="$cursor"; pedir 'Nueva descripcion: ' 'corta' || exit 1
ver "$inicio" 'La descripcion necesita al menos 10 caracteres (tiene 5).' 'c: descripcion corta' || exit 1
cod_actual="$cod1"
pedir 'Nueva descripcion: ' 'Descripcion valida F1' && producto_fin_campos && producto_exito "$inicio" 'c' || exit 1
valor="$(producto_fila)" || valor=ERROR; igual "$valor" "ZZ FORMF1 PROD|Descripcion valida F1|35.75|12.50|$cod1|$marca|$categoria|$proveedor" 'c: fila producto'
# d: precio escrito, codigo duplicado, Enter al corregir precio y luego codigo.
producto_inicio && pedir 'Nuevo nombre: ' '' && pedir 'Nuevo codigo: ' "$cod2" && pedir 'Nueva descripcion: ' '' &&
pedir 'Nuevo precio $ (Enter = (sin cambio)): ' '48.25' && pedir 'Nueva Marca (ID NUMERO, Enter = (sin cambio)): ' '' &&
pedir 'Nueva Categoria (ID NUMERO, Enter = (sin cambio)): ' '' && pedir 'Nuevo Proveedor (ID NUMERO, Enter = (sin cambio)): ' '' &&
pedir 'Nueva Imagen (ruta o URL, Enter para omitir): ' '' && pedir 'Precio de compra $ (Enter = (sin cambio)): ' '' &&
pedir 'Es repuesto de garantia? (s/N, Enter = no cambiar): ' '' || exit 1
inicio="$cursor"; ver "$inicio" 'Que campo corrige? (numero, Enter = cancelar): ' 'd: correccion' && ver "$inicio" "3. Codigo: $cod2" 'd: resumen' || exit 1
valor="$(producto_fila)" || valor=ERROR; igual "$valor" "ZZ FORMF1 PROD|Descripcion valida F1|35.75|12.50|$cod1|$marca|$categoria|$proveedor" 'd: rechazo sin cambios'
cursor="$(pos)"; escribir 5; pedir 'Nuevo precio $ (Enter = 48.250000): ' '' || exit 1
pedir 'Que campo corrige? (numero, Enter = cancelar): ' 3 || exit 1
cod_actual="$cod3"
pedir 'Nuevo codigo: ' "$cod3" && producto_exito "$inicio" 'd' || exit 1
valor="$(producto_fila)" || valor=ERROR; igual "$valor" "ZZ FORMF1 PROD|Descripcion valida F1|48.25|12.50|$cod3|$marca|$categoria|$proveedor" 'd: precio escrito conservado'
producto_inicio && pedir 'Nuevo nombre: ' '' && pedir 'Nuevo codigo: ' '' && pedir 'Nueva descripcion: ' '' && producto_fin_campos || exit 1
inicio="$cursor"; producto_exito "$inicio" 'f: producto' || exit 1
valor="$(producto_fila)" || valor=ERROR; igual "$valor" "ZZ FORMF1 PROD|Descripcion valida F1|48.25|12.50|$cod3|$marca|$categoria|$proveedor" 'f: producto conservado'
ir 'Volver Al Menu Principal' && esperar_desde "$cursor" 'Empleados' && ir 'Empleados' && esperar_desde "$cursor" 'Agregar Empleado' || { fallo 'menu empleados'; exit 1; }
empleado_inicio() {
    local i tramo
    ir 'Agregar Empleado' || return 1
    # Puede haber contratos sin empleado; elegir cero sin asumir su presencia.
    for ((i=0;i<150;i++)); do
        tramo="$(tail -c +$((cursor+1)) "$TMP/out" 2>/dev/null)"
        if grep -Fq 'Elegir: ' <<<"$tramo"; then cursor="$(pos)"; escribir 0; return 0; fi
        if grep -Fq 'Nombre Completo: ' <<<"$tramo"; then return 0; fi
        sleep 0.2
    done
    fallo 'inicio de alta empleado'; return 1
}
empleado_datos() {
    pedir 'Nombre Completo: ' "$1" && pedir 'Cedula: ' "$2" && pedir 'Cargo: ' 'CAJERO' && pedir 'Salario: ' "$3" &&
    pedir 'Telefono: ' "$4" && pedir 'Email: ' "$5" && pedir 'Fecha de ingreso (AAAA-MM-DD, Enter = hoy): ' ''
}
# e: salario cero, cedula duplicada y reparacion.
empleado_inicio && pedir 'Nombre Completo: ' 'ZZ FORMF1 EMP' && pedir 'Cedula: ' "$emp1" && pedir 'Cargo: ' 'CAJERO' || exit 1
inicio="$cursor"; pedir 'Salario: ' '0' || exit 1
ver "$inicio" 'El salario debe ser mayor a 0 y menor a 100,000,000.' 'e: salario invalido' || exit 1
pedir 'Salario: ' '1000' && pedir 'Telefono: ' "$tele2" && pedir 'Email: ' "$maile2" && pedir 'Fecha de ingreso (AAAA-MM-DD, Enter = hoy): ' '' || exit 1
ver "$inicio" 'Que campo corrige? (numero, Enter = cancelar): ' 'e: correccion' && ver "$inicio" "2. Cedula: $emp1" 'e: resumen' || exit 1
cursor="$(pos)"; escribir 2; pedir 'Cedula: ' "$emp2" || exit 1
ver "$inicio" '>>> EXITO: EMPLEADO "ZZ FORMF1 EMP" INSERTADO. ID: ' 'e: exito' && volver 'Agregar Empleado' || exit 1
valor="$(N "SELECT CONCAT(COUNT(*),'|',COALESCE(MAX(CEDULA),''),'|',COALESCE(MAX(SALARIO),0),'|',COALESCE(MAX(TELEFONO),''),'|',COALESCE(MAX(EMAIL),'')) FROM EMPLEADOS WHERE NOMBRE='ZZ FORMF1 EMP';")" || valor=ERROR
igual "$valor" "1|$emp2|1000.00|$tele2|$maile2" 'e: empleado creado una vez'
empleado_inicio && empleado_datos 'ZZ FORMF1 EMP CANCEL' "$emp1" '1000' "$tele3" "$maile3" || exit 1
inicio="$cursor"; pedir 'Que campo corrige? (numero, Enter = cancelar): ' '' || exit 1
ver "$inicio" 'Empleado no guardado.' 'e: cancelacion' && volver 'Agregar Empleado' || exit 1
valor="$(N "SELECT COUNT(*) FROM EMPLEADOS WHERE NOMBRE='ZZ FORMF1 EMP CANCEL';")" || valor=ERROR; igual "$valor" 0 'e: empleado no creado'
# f: alta sin rechazo con valores nuevos.
empleado_inicio && empleado_datos 'ZZ FORMF1 EMP VALIDO' "$emp3" '1000' "$tele3" "$maile3" || exit 1
inicio="$cursor"; ver "$inicio" '>>> EXITO: EMPLEADO "ZZ FORMF1 EMP VALIDO" INSERTADO. ID: ' 'f: empleado exito' && volver 'Agregar Empleado' || exit 1
valor="$(N "SELECT CONCAT(COUNT(*),'|',COALESCE(MAX(CEDULA),''),'|',COALESCE(MAX(SALARIO),0),'|',COALESCE(MAX(TELEFONO),''),'|',COALESCE(MAX(EMAIL),'')) FROM EMPLEADOS WHERE NOMBRE='ZZ FORMF1 EMP VALIDO';")" || valor=ERROR
igual "$valor" "1|$emp3|1000.00|$tele3|$maile3" 'f: empleado valido'
exit 0
