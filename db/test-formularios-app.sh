#!/usr/bin/env bash
# S43: altas de productos y clientes por la interfaz publica.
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
# Rehusar una marca previa para no borrar datos de otra corrida.
marcas="$(N "SELECT (SELECT COUNT(*) FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ FORM%') + (SELECT COUNT(*) FROM CLIENTES WHERE NOMBRE LIKE 'ZZ FORM%');")" || exit 1
[ "$marcas" = 0 ] || { echo 'NO correr: ya existen marcas ZZ FORM.' >&2; exit 2; }
marca="$(N 'SELECT ID_MARCA FROM MARCAS ORDER BY ID_MARCA LIMIT 1;')" || exit 1
categoria="$(N 'SELECT ID_CATEGORIA FROM CATEGORIAS ORDER BY ID_CATEGORIA LIMIT 1;')" || exit 1
proveedor="$(N 'SELECT ID_PROVEEDOR FROM PROVEEDORES ORDER BY ID_PROVEEDOR LIMIT 1;')" || exit 1
for id in "$marca" "$categoria" "$proveedor"; do
    [[ "$id" =~ ^[1-9][0-9]*$ ]] || { echo 'FALLO: se necesitan marca, categoria y proveedor existentes.' >&2; exit 1; }
done
# Identificadores por proceso; comprobar colisiones antes de iniciar la app.
sufijo="$(printf '%08d' "$$")"
ced_b="1${sufijo}01"; ced_c="1${sufijo}02"; ced_e="1${sufijo}03"
tel_b="B${sufijo}"; tel_c="C${sufijo}"; tel_d="D${sufijo}"; tel_e="E${sufijo}"
mail_b="b${sufijo}@form.test"; mail_c="c${sufijo}@form.test"; mail_d="d${sufijo}@form.test"; mail_e="e${sufijo}@form.test"
cod_a="FA${sufijo}"; cod_e="FE${sufijo}"
colisiones="$(N "SELECT (SELECT COUNT(*) FROM CLIENTES WHERE CEDULA IN ('$ced_b','$ced_c','$ced_e') OR TELEFONO IN ('$tel_b','$tel_c','$tel_d','$tel_e') OR EMAIL IN ('$mail_b','$mail_c','$mail_d','$mail_e')) + (SELECT COUNT(*) FROM PRODUCTOS WHERE CODIGO IN ('$cod_a','$cod_e'));")" || exit 1
[ "$colisiones" = 0 ] || { echo 'NO correr: identificadores de prueba ya existen.' >&2; exit 2; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/formularios-app.XXXXXX")" || exit 1
APP_PID=""
limpiar_db() {
    M -e "DELETE A FROM AUDITORIA_SISTEMA A JOIN CLIENTES C ON A.TABLA_AFECTADA='CLIENTES' AND A.ID_REGISTRO_AFECTADO=C.ID_CLIENTE WHERE C.NOMBRE LIKE 'ZZ FORM%';
          DELETE I FROM INVENTARIO I JOIN PRODUCTOS P ON P.ID_PRODUCTO=I.ID_PRODUCTO WHERE P.NOMBRE LIKE 'ZZ FORM%';
          DELETE FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ FORM%';
          DELETE FROM CLIENTES WHERE NOMBRE LIKE 'ZZ FORM%';"
}
limpiar() {
    exec 3>&- 2>/dev/null || true
    if [ -n "$APP_PID" ]; then kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; fi
    limpiar_db >/dev/null || echo 'FALLO: no se pudieron borrar las marcas ZZ FORM.' >&2
    rm -rf "$TMP"
}
trap limpiar EXIT
trap '' PIPE
fail=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fail=$((fail+1)); }
igual() { [ "$1" = "$2" ] && ok "$3" || fallo "$3 (obtenido '$1', esperado '$2')"; }
escribir() { printf '%s\n' "$1" >&3 2>/dev/null; }
pos() { stat -c %s "$TMP/out"; }
esperar_desde() {
    local i tramo
    for ((i=0;i<150;i++)); do
        tramo="$(tail -c +$(( $1 + 1 )) "$TMP/out" 2>/dev/null)"
        grep -Fq -- "$2" <<<"$tramo" && return 0
        sleep 0.2
    done
    return 1
}
opcion() { sed 's/\x1b\[[0-9;]*m//g' "$TMP/out" | awk -v etiqueta="$1" 'match($0,/^[0-9]+[.] /) { s=substr($0,RLENGTH+1); sub(/ *$/, "", s); if(s==etiqueta) { n=substr($0,1,RLENGTH-2) } } END {print n}'; }
ir() { local n; n="$(opcion "$1")"; [[ "$n" =~ ^[1-9][0-9]*$ ]] || return 1; escribir "$n"; }
# Aguardar cada prompt despues del envio anterior, no uno de una pantalla vieja.
paso() {
    local inicio="$1" prompt="$2" valor="$3"
    esperar_desde "$inicio" "$prompt" || { fallo "no aparecio $prompt"; return 1; }
    escribir "$valor"
}
terminar() {
    if [ "$fail" = 0 ]; then echo 'Resultado: todo OK'; exit 0; fi
    echo "Resultado: $fail fallo(s)"; exit 1
}
mkfifo "$TMP/in" || exit 1
( timeout "$LIMITE" "$APP_ABS" <"$TMP/in" >"$TMP/out" 2>&1 ) &
APP_PID=$!
exec 3>"$TMP/in"
esperar_desde 0 'Presione Enter para continuar' || { fallo 'login no llego al menu'; terminar; }
escribir ''
esperar_desde 0 'Productos' || { fallo 'menu principal sin Productos'; terminar; }
inicio="$(pos)"; ir 'Productos' || { fallo 'no se pudo entrar a Productos'; terminar; }
esperar_desde "$inicio" 'Agregar Productos' || { fallo 'menu de productos'; terminar; }
producto() {
    local nombre="$1" codigo="$2" descripcion="$3" invalida="$4" inicio punto valor
    inicio="$(pos)"; ir 'Agregar Productos' || return 1
    paso "$inicio" 'Nombre del Producto: ' "$nombre" || return 1
    paso "$inicio" 'Codigo del producto (Ej: CPU-001): ' "$codigo" || return 1
    if [ "$invalida" = si ]; then
        paso "$inicio" 'Descripcion del Producto: ' 'corta' || return 1
        esperar_desde "$inicio" 'La descripcion necesita al menos 10 caracteres (tiene 5).' || { fallo 'a: mensaje de descripcion'; return 1; }
        ok 'a: mensaje de descripcion'
        # Contar los prompts evita perder el segundo por una carrera de salida.
        local i repeticiones=0
        for ((i=0;i<150;i++)); do
            repeticiones="$(tail -c +$((inicio+1)) "$TMP/out" | grep -o 'Descripcion del Producto: ' | wc -l)"
            [ "$repeticiones" -ge 2 ] && break
            sleep 0.2
        done
        [ "$repeticiones" -ge 2 ] || { fallo 'a: no se repitio descripcion'; return 1; }
        escribir "$descripcion"
    else
        paso "$inicio" 'Descripcion del Producto: ' "$descripcion" || return 1
    fi
    paso "$inicio" 'Marca del producto (ID-NUMERO): ' "$marca" || return 1
    paso "$inicio" 'Categoria del Producto (ID-NUMERO): ' "$categoria" || return 1
    paso "$inicio" 'Precio de compra $ (Enter = 0): ' '12.50' || return 1
    paso "$inicio" 'Precio de venta del Producto $ (sin ITBIS): ' '35.75' || return 1
    paso "$inicio" 'Exento de ITBIS? (s/N): ' 'n' || return 1
    paso "$inicio" 'ID del Proveedor (ID-NUMERO): ' "$proveedor" || return 1
    paso "$inicio" 'Imagen (ruta o URL, presione Enter para omitir): ' '' || return 1
    paso "$inicio" 'Es repuesto de garantia? (s/N): ' 'n' || return 1
    esperar_desde "$inicio" ">>> EXITO: PRODUCTO \"$nombre\" REGISTRADO CORRECTAMENTE. <<<" && ok "$nombre mensaje de exito" || fallo "$nombre mensaje de exito"
    esperar_desde "$inicio" 'Presione Enter para volver' || return 1
    valor="$(N "SELECT CONCAT(COUNT(*),'|',COALESCE(MAX(DESCRIPCION),''),'|',COALESCE(MAX(PRECIO),0),'|',COALESCE(MAX(P_COMPRA),0),'|',COALESCE(MAX(ID_CATEGORIA),0),'|',COALESCE(MAX(CODIGO),''),'|',COALESCE(MAX(ID_MARCA),0),'|',COALESCE(MAX(ID_PROVEEDOR),0)) FROM PRODUCTOS WHERE NOMBRE='$nombre';")" || valor=ERROR
    igual "$valor" "1|$descripcion|35.75|12.50|$categoria|$codigo|$marca|$proveedor" "$nombre guardado una vez con sus campos"
    escribir ''
    esperar_desde "$inicio" 'Agregar Productos'
}
producto 'ZZ FORM PROD A' "$cod_a" 'Descripcion valida A' si || { fallo 'a: flujo de producto'; terminar; }
producto 'ZZ FORM PROD E' "$cod_e" 'Descripcion valida E' no || { fallo 'e: flujo de producto'; terminar; }
inicio="$(pos)"; ir 'Volver Al Menu Principal' || { fallo 'salir de Productos'; terminar; }
esperar_desde "$inicio" 'Clientes' || { fallo 'volver al menu principal'; terminar; }
inicio="$(pos)"; ir 'Clientes' || { fallo 'entrar a Clientes'; terminar; }
esperar_desde "$inicio" 'Agregar Cliente' || { fallo 'menu de clientes'; terminar; }
cliente() {
    local nombre="$1" cedula="$2" telefono="$3" email="$4" modo="$5" inicio valor tramo
    inicio="$(pos)"; ir 'Agregar Cliente' || return 1
    paso "$inicio" 'Nombre completo: ' "$nombre" || return 1
    paso "$inicio" 'Cedula (11 digitos): ' "$cedula" || return 1
    paso "$inicio" 'Telefono: ' "$telefono" || return 1
    if [ "$modo" = email ]; then
        paso "$inicio" 'Email: ' 'luis@gmailcom' || return 1
        esperar_desde "$inicio" 'Email invalido: debe tener @ y un punto despues (ej: nombre@gmail.com).' || { fallo 'b: mensaje de email'; return 1; }
        ok 'b: mensaje de email'
        # Comprobar que se haya vuelto a preguntar antes de responder.
        local i repeticiones=0
        for ((i=0;i<150;i++)); do
            repeticiones="$(tail -c +$((inicio+1)) "$TMP/out" | grep -o 'Email: ' | wc -l)"
            [ "$repeticiones" -ge 2 ] && break
            sleep 0.2
        done
        [ "$repeticiones" -ge 2 ] || { fallo 'b: no se repitio email'; return 1; }
        escribir "$email"
    else
        paso "$inicio" 'Email: ' "$email" || return 1
    fi
    paso "$inicio" 'Direccion (Enter para omitir): ' 'Calle formulario 123' || return 1
    if [ "$modo" = corregir ] || [ "$modo" = cancelar ]; then
        esperar_desde "$inicio" 'Que campo corrige? (numero, Enter = cancelar): ' || { fallo "$nombre: falta pregunta de correccion"; return 1; }
        tramo="$(tail -c +$((inicio+1)) "$TMP/out")"
        grep -Fq "1. Nombre: $nombre" <<<"$tramo" && grep -Fq "2. Cedula: $ced_b" <<<"$tramo" && grep -Fq 'CÉDULA YA ESTÁ REGISTRADA.' <<<"$tramo" && ok "$nombre resumen y mensaje DB" || fallo "$nombre resumen o mensaje DB"
        if [ "$modo" = cancelar ]; then
            escribir ''
            esperar_desde "$inicio" 'Cliente no guardado.' && ok 'd: cancelacion visible' || fallo 'd: falta cancelacion'
        else
            escribir '2'
            # La cedula original ya aparecio; contar la segunda pregunta.
            local i repeticiones=0
            for ((i=0;i<150;i++)); do
                repeticiones="$(tail -c +$((inicio+1)) "$TMP/out" | grep -o 'Cedula (11 digitos): ' | wc -l)"
                [ "$repeticiones" -ge 2 ] && break
                sleep 0.2
            done
            [ "$repeticiones" -ge 2 ] || { fallo 'c: no se repitio cedula'; return 1; }
            escribir "$ced_c"; cedula="$ced_c"
        fi
    fi
    if [ "$modo" != cancelar ]; then
        esperar_desde "$inicio" 'Presione Enter para volver' || return 1
        tramo="$(tail -c +$((inicio+1)) "$TMP/out")"
        grep -Eq ">>> EXITO: CLIENTE \"$nombre\" INSERTADO[.] ID: [0-9]+ <<<" <<<"$tramo" && ok "$nombre mensaje de exito" || fallo "$nombre mensaje de exito"
    fi
    esperar_desde "$inicio" 'Presione Enter para volver' || return 1
    valor="$(N "SELECT CONCAT(COUNT(*),'|',COALESCE(MAX(CEDULA),''),'|',COALESCE(MAX(TELEFONO),''),'|',COALESCE(MAX(EMAIL),''),'|',COALESCE(MAX(DIRECCION),'')) FROM CLIENTES WHERE NOMBRE='$nombre';")" || valor=ERROR
    if [ "$modo" = cancelar ]; then igual "$valor" '0||||' 'd: no se creo cliente';
    else igual "$valor" "1|$cedula|$telefono|$email|Calle formulario 123" "$nombre guardado una vez con sus campos"; fi
    escribir ''
    esperar_desde "$inicio" 'Agregar Cliente'
}
cliente 'ZZ FORM CLI B' "$ced_b" "$tel_b" "$mail_b" email || { fallo 'b: flujo de cliente'; terminar; }
cliente 'ZZ FORM CLI C' "$ced_b" "$tel_c" "$mail_c" corregir || { fallo 'c: flujo de correccion'; terminar; }
cliente 'ZZ FORM CLI D' "$ced_b" "$tel_d" "$mail_d" cancelar || { fallo 'd: flujo de cancelacion'; terminar; }
cliente 'ZZ FORM CLI E' "$ced_e" "$tel_e" "$mail_e" normal || { fallo 'e: flujo de cliente'; terminar; }
limpiar_db >/dev/null || fallo 'limpieza de registros'
quedan="$(N "SELECT (SELECT COUNT(*) FROM PRODUCTOS WHERE NOMBRE LIKE 'ZZ FORM%') + (SELECT COUNT(*) FROM CLIENTES WHERE NOMBRE LIKE 'ZZ FORM%');")" || quedan=ERROR
igual "$quedan" 0 'sin registros de prueba'
terminar
