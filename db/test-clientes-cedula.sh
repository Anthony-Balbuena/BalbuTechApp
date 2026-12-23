#!/usr/bin/env bash
# Test de la cedula obligatoria en altas de clientes (16/12/2026, credito C2-A).
#
# Cubre (odd credito-cuotas, S9):
#   1. Esquema: CLIENTES.CEDULA existe justo despues de NOMBRE, es UNIQUE y su
#      CHECK rechaza un valor que no sean 11 digitos.
#   2. SP_INSERTAR_CLIENTES: sin cedula, con formato invalido o duplicada falla
#      con su mensaje exacto y no inserta nada; con guiones la guarda en 11
#      digitos.
#   3. SP_ACTUALIZAR_CLIENTES: NULL no cambia la cedula; '' no la borra; una
#      cedula de otro cliente se rechaza; un cliente viejo SIN cedula se sigue
#      pudiendo editar (comportamiento previo).
#   4. Regresiones de lo que ya hacian los SP: telefono duplicado y campos
#      obligatorios con sus mensajes de siempre.
#
# Uso (lo corre la bateria, que carga las credenciales):
#   bash db/run-all-tests.sh --only clientes-cedula
# ESCRIBE: usa marcadores zzced- y los borra al salir. Solo BALBU_TECH_TEST.
set -u

DB_HOST="${DB_HOST:-db}"
DB_PORT="${DB_PORT:-3306}"
DB_NAME="${DB_NAME:-BALBU_TECH_TEST}"
DB_USER="${DB_ADMIN_USER:-balbu_admin}"
DB_PASSWORD="${DB_ADMIN_PASSWORD:?Falta DB_ADMIN_PASSWORD}"

case "$DB_NAME" in
    BALBU_TECH_TEST|BALBU_TECH_TEST_LAB) ;;
    *) echo "NO correr este test contra $DB_NAME. Usa BALBU_TECH_TEST." >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.." || exit 1

fallos=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fallos=$((fallos + 1)); }

Q() {
    MYSQL_PWD="$DB_PASSWORD" mariadb --no-defaults --skip-ssl --protocol=tcp \
        -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" --default-character-set=utf8mb4 \
        -N -B --database="$DB_NAME" -e "$1" 2>&1
}

limpiar() {
    Q "DELETE FROM CLIENTES WHERE EMAIL LIKE 'zzced-%@test.local';" >/dev/null
}
trap limpiar EXIT
limpiar

marcados() { Q "SELECT COUNT(*) FROM CLIENTES WHERE EMAIL LIKE 'zzced-%@test.local';"; }

# espera_error <sql> <mensaje exacto> <descripcion>: falla con ese mensaje y la
# cantidad de clientes marcados no cambia.
espera_error() {
    local antes salida despues
    antes=$(marcados)
    salida=$(Q "$1")
    despues=$(marcados)
    if printf '%s' "$salida" | grep -qF "$2" && [ "$antes" = "$despues" ]; then
        ok "$3"
    else
        fallo "$3 (salida: $salida; filas $antes -> $despues)"
    fi
}

# 1. Esquema.
pos=$(Q "SELECT GROUP_CONCAT(COLUMN_NAME ORDER BY ORDINAL_POSITION)
           FROM information_schema.COLUMNS
          WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'CLIENTES'
            AND COLUMN_NAME IN ('NOMBRE', 'CEDULA', 'TELEFONO');")
[ "$pos" = "NOMBRE,CEDULA,TELEFONO" ] && ok "CEDULA va despues de NOMBRE" \
    || fallo "orden de columnas: $pos"
tipo=$(Q "SELECT CONCAT(COLUMN_TYPE, ':', IS_NULLABLE) FROM information_schema.COLUMNS
           WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'CLIENTES' AND COLUMN_NAME = 'CEDULA';")
[ "$tipo" = "char(11):YES" ] && ok "CEDULA es CHAR(11) NULL" || fallo "tipo de CEDULA: $tipo"
uq=$(Q "SELECT COUNT(*) FROM information_schema.STATISTICS
         WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'CLIENTES'
           AND INDEX_NAME = 'UQ_CLIENTE_CEDULA' AND NON_UNIQUE = 0;")
[ "$uq" = "1" ] && ok "UQ_CLIENTE_CEDULA es unico" || fallo "falta UQ_CLIENTE_CEDULA ($uq)"
espera_error "INSERT INTO CLIENTES (NOMBRE, CEDULA, TELEFONO, EMAIL)
              VALUES ('ZZ CED CHECK', '123', '8099990000', 'zzced-check@test.local');" \
    "CK_CLIENTE_CEDULA" "el CHECK rechaza una cedula que no son 11 digitos"

# 2. Alta.
alta() { # nombre telefono email cedula(SQL literal)
    Q "CALL SP_INSERTAR_CLIENTES('$1', '$2', '$3', NULL, $4);"
}
espera_error "CALL SP_INSERTAR_CLIENTES('ZZ CED A', '8099990001', 'zzced-a@test.local', NULL, NULL);" \
    "ERROR: LA CÉDULA ES OBLIGATORIA." "alta sin cedula (NULL) se rechaza"
espera_error "CALL SP_INSERTAR_CLIENTES('ZZ CED A', '8099990001', 'zzced-a@test.local', NULL, '  ');" \
    "ERROR: LA CÉDULA ES OBLIGATORIA." "alta con cedula vacia se rechaza"
espera_error "CALL SP_INSERTAR_CLIENTES('ZZ CED A', '8099990001', 'zzced-a@test.local', NULL, '0011234567');" \
    "ERROR: LA CÉDULA DEBE TENER 11 DÍGITOS." "alta con 10 digitos se rechaza"
espera_error "CALL SP_INSERTAR_CLIENTES('ZZ CED A', '8099990001', 'zzced-a@test.local', NULL, '0011234567X');" \
    "ERROR: LA CÉDULA DEBE TENER 11 DÍGITOS." "alta con una letra se rechaza"

salida=$(alta "ZZ CED A" "8099990001" "zzced-a@test.local" "'001-1234567-8'")
guardada=$(Q "SELECT CEDULA FROM CLIENTES WHERE EMAIL = 'zzced-a@test.local';")
if printf '%s' "$salida" | grep -qF 'EXITO: CLIENTE "ZZ CED A" INSERTADO. ID:' && [ "$guardada" = "00112345678" ]; then
    ok "alta con guiones guarda 00112345678 y responde el mensaje de siempre"
else
    fallo "alta valida (salida: $salida; guardada: $guardada)"
fi

espera_error "CALL SP_INSERTAR_CLIENTES('ZZ CED B', '8099990002', 'zzced-b@test.local', NULL, '00112345678');" \
    "ERROR: ESTA CÉDULA YA ESTÁ REGISTRADA." "alta con cedula duplicada se rechaza"
# Regresiones del alta.
espera_error "CALL SP_INSERTAR_CLIENTES('ZZ CED B', '8099990001', 'zzced-b@test.local', NULL, '00200000002');" \
    "ERROR: ESTE TELÉFONO YA ESTÁ REGISTRADO." "regresion: telefono duplicado sigue rechazado"
espera_error "CALL SP_INSERTAR_CLIENTES('', '8099990002', 'zzced-b@test.local', NULL, '00200000002');" \
    "ERROR: NOMBRE, TELÉFONO Y EMAIL SON OBLIGATORIOS." "regresion: campos obligatorios siguen exigidos"

# 3. Actualizar.
alta "ZZ CED B" "8099990002" "zzced-b@test.local" "'00200000002'" >/dev/null
id_a=$(Q "SELECT ID_CLIENTE FROM CLIENTES WHERE EMAIL = 'zzced-a@test.local';")
id_b=$(Q "SELECT ID_CLIENTE FROM CLIENTES WHERE EMAIL = 'zzced-b@test.local';")

salida=$(Q "CALL SP_ACTUALIZAR_CLIENTES($id_a, 'ZZ CED A2', NULL, NULL, NULL, NULL);")
fila=$(Q "SELECT CONCAT(NOMBRE, '|', CEDULA) FROM CLIENTES WHERE ID_CLIENTE = $id_a;")
if printf '%s' "$salida" | grep -qF 'EXITO: EL CLIENTE "ZZ CED A2" FUE ACTUALIZADO.' && [ "$fila" = "ZZ CED A2|00112345678" ]; then
    ok "actualizar con cedula NULL no la cambia"
else
    fallo "actualizar con NULL (salida: $salida; fila: $fila)"
fi

cedula_a() { Q "SELECT CEDULA FROM CLIENTES WHERE ID_CLIENTE = $id_a;"; }
salida=$(Q "CALL SP_ACTUALIZAR_CLIENTES($id_a, NULL, NULL, NULL, NULL, ' - ');")
printf '%s' "$salida" | grep -qF "ERROR: LA CÉDULA NO SE PUEDE BORRAR." && [ "$(cedula_a)" = "00112345678" ] \
    && ok "actualizar no deja borrar la cedula" || fallo "borrar cedula (salida: $salida)"
salida=$(Q "CALL SP_ACTUALIZAR_CLIENTES($id_a, NULL, NULL, NULL, NULL, '123');")
printf '%s' "$salida" | grep -qF "ERROR: LA CÉDULA DEBE TENER 11 DÍGITOS." && [ "$(cedula_a)" = "00112345678" ] \
    && ok "actualizar rechaza formato invalido" || fallo "formato al actualizar (salida: $salida)"
salida=$(Q "CALL SP_ACTUALIZAR_CLIENTES($id_a, NULL, NULL, NULL, NULL, '002-0000000-2');")
printf '%s' "$salida" | grep -qF "ERROR: LA CÉDULA YA PERTENECE A OTRO CLIENTE." && [ "$(cedula_a)" = "00112345678" ] \
    && ok "actualizar rechaza la cedula de otro cliente" || fallo "cedula ajena (salida: $salida)"
Q "CALL SP_ACTUALIZAR_CLIENTES($id_a, NULL, NULL, NULL, NULL, '003-0000000-3');" >/dev/null
[ "$(cedula_a)" = "00300000003" ] && ok "actualizar carga una cedula nueva normalizada" \
    || fallo "cedula nueva: $(cedula_a)"
salida=$(Q "CALL SP_ACTUALIZAR_CLIENTES($id_a, NULL, '8099990002', NULL, NULL, NULL);")
printf '%s' "$salida" | grep -qF "ERROR: EL TELÉFONO YA PERTENECE A OTRO CLIENTE." \
    && ok "regresion: telefono ajeno sigue rechazado al actualizar" || fallo "telefono ajeno (salida: $salida)"

# Cliente viejo, sin cedula (como los que existian antes de la migracion).
Q "INSERT INTO CLIENTES (NOMBRE, TELEFONO, EMAIL) VALUES ('ZZ CED VIEJO', '8099990003', 'zzced-viejo@test.local');" >/dev/null
id_v=$(Q "SELECT ID_CLIENTE FROM CLIENTES WHERE EMAIL = 'zzced-viejo@test.local';")
salida=$(Q "CALL SP_ACTUALIZAR_CLIENTES($id_v, NULL, NULL, NULL, 'CALLE 1', NULL);")
fila=$(Q "SELECT CONCAT(DIRECCION, '|', COALESCE(CEDULA, 'NULL')) FROM CLIENTES WHERE ID_CLIENTE = $id_v;")
if printf '%s' "$salida" | grep -qF 'FUE ACTUALIZADO' && [ "$fila" = "CALLE 1|NULL" ]; then
    ok "cliente viejo sin cedula se sigue pudiendo editar"
else
    fallo "cliente viejo (salida: $salida; fila: $fila)"
fi

echo
if [ "$fallos" -eq 0 ]; then
    echo "Resultado: todo OK"
    exit 0
fi
echo "Resultado: $fallos fallo(s)"
exit 1
