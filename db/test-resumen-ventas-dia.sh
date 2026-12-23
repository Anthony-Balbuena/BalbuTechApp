#!/usr/bin/env bash
# S41: resumen de ventas del dia; todos los fixtures se revierten.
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
conteos="SELECT CONCAT((SELECT COUNT(*) FROM VENTAS),'|',(SELECT COUNT(*) FROM PAGOS),'|',(SELECT COUNT(*) FROM FINANCIAMIENTOS),'|',(SELECT COUNT(*) FROM TURNO_CAJA));"
antes="$(N "$conteos")" || exit 1
rol="$(N "SELECT COALESCE(MIN(ID_ROL),0) FROM ROLES WHERE NOMBRE_ROL='ADMIN';")" || exit 1
[[ "$rol" =~ ^[1-9][0-9]*$ ]] || { echo 'FALLO: falta rol ADMIN.' >&2; exit 1; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/resumen-s41.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
fallos=0
ok() { echo "OK: $1"; }
fallo() { echo "FALLO: $1" >&2; fallos=$((fallos+1)); }
# Ambas fotos son CALL reales en la misma transaccion sobre CURDATE(). Se
# comparan deltas, evitando depender de ventas y cobros previos del laboratorio.
# Un metodo nuevo permite detectar inequivocamente su fila aun con datos previos.
{
  printf 'SET @rol=%s;\n' "$rol"
  printf '%s\n' "START TRANSACTION;" \
    "CALL SP_INSERTAR_EMPLEADO('ZZ RESUMEN S41', '00177799041', 'VENDEDOR', 18000.00, '8097779041', 'zzresumen-s41@test.local', NULL);" \
    "SET @emp=(SELECT ID_EMPLEADO FROM EMPLEADOS WHERE CEDULA='00177799041');" \
    "SET @usr=CONCAT('zzt', SUBSTRING(REPLACE(UUID(),'-',''),1,20));" \
    "SET @pepper=(SELECT VALOR FROM SECRETO_SISTEMA WHERE CLAVE='PEPPER_LOGIN');" \
    "INSERT INTO USUARIOS (USUARIO, CONTRASENA, ID_EMPLEADO, ID_ROL, CLAVE_SERVIDOR) VALUES (@usr, 'x', @emp, @rol, SHA2(CONCAT(IFNULL(@pepper,''),'dk-resumen-s41'),256));" \
    "SET @id_u=LAST_INSERT_ID();" "CALL SP_LOGIN_AUTENTICAR(@usr, 'dk-resumen-s41');" \
    "SET @TOKEN_SESION=(SELECT TOKEN FROM SESIONES WHERE ID_USUARIO=@id_u AND EXPIRA>NOW() ORDER BY EXPIRA DESC LIMIT 1);" \
    "SET @ID_USUARIO_ACTUAL=@id_u, @ID_EMPLEADO_ACTUAL=@emp;" \
    "SELECT '##ANTES';" "CALL SP_RESUMEN_VENTAS_DIA(CURDATE());" \
    "SELECT '##CIERRE_ANTES';" "CALL SP_CIERRE_CAJA(CURDATE());" \
    "INSERT INTO TURNO_CAJA (CAJA,ID_EMPLEADO_APERTURA,MONTO_INICIAL) VALUES ('ZZ RESUMEN S41',@emp,0);" \
    "SET @turno=LAST_INSERT_ID();" \
    "INSERT INTO CATEGORIAS (NOMBRE) VALUES ('ZZ RESUMEN S41');" "SET @cat=LAST_INSERT_ID();" \
    "INSERT INTO MARCAS (NOMBRE) VALUES ('ZZ RESUMEN S41');" "SET @mar=LAST_INSERT_ID();" \
    "INSERT INTO PROVEEDORES (NOMBRE,TELEFONO,EMAIL,DIRECCION) VALUES ('ZZ RESUMEN S41','8097779043','zzresumen-prov@test.local','TEST');" "SET @prov=LAST_INSERT_ID();" \
    "INSERT INTO PRODUCTOS (NOMBRE,DESCRIPCION,PRECIO,CODIGO,ID_MARCA,ID_CATEGORIA,ID_PROVEEDOR) VALUES ('ZZ CONTADO S41','test resumen ventas',40000,'ZZ-S41-C',@mar,@cat,@prov),('ZZ FIADA S41','test resumen ventas',44000,'ZZ-S41-F',@mar,@cat,@prov);" \
    "SET @pc=(SELECT ID_PRODUCTO FROM PRODUCTOS WHERE CODIGO='ZZ-S41-C'), @pf=(SELECT ID_PRODUCTO FROM PRODUCTOS WHERE CODIGO='ZZ-S41-F');" \
    "UPDATE PRODUCTOS SET EXENTO_ITBIS=1 WHERE ID_PRODUCTO IN (@pc,@pf);" \
    "INSERT INTO INVENTARIO (ID_PRODUCTO,STOCK_ACTUAL,STOCK_MINIMO,UBICACION) VALUES (@pc,10,1,'ZZ'),(@pf,10,1,'ZZ');" \
    "CALL SP_INSERTAR_CLIENTES('ZZ RESUMEN CLIENTE','8097779044','zzresumen-cli@test.local',NULL,'00277799041');" \
    "SET @cli=(SELECT ID_CLIENTE FROM CLIENTES WHERE CEDULA='00277799041');" \
    "INSERT INTO PERFIL_CREDITO_CLIENTE (ID_CLIENTE,INGRESO_NETO_MENSUAL,FECHA_INICIO_EMPLEO,ID_EMPLEADO_ACTUALIZA) VALUES (@cli,500000,CURDATE()-INTERVAL 24 MONTH,@emp);" \
    "INSERT INTO METODOS_PAGO (NOMBRE) VALUES ('ZZ RESUMEN S41');" "SET @met=LAST_INSERT_ID();" \
    "INSERT INTO PROMOCIONES_CREDITO (NOMBRE,FECHA_INICIO,FECHA_FIN,INICIAL_MINIMA_PCT,ID_CATEGORIA) VALUES ('ZZ RESUMEN PROMO',CURDATE()-INTERVAL 1 DAY,CURDATE()+INTERVAL 30 DAY,10,@cat);" \
    "SET @promo=LAST_INSERT_ID();" \
    "INSERT INTO TASAS_CREDITO (ID_PROMOCION,PLAZO_MIN_MESES,PLAZO_MAX_MESES,INICIAL_MIN_PCT,INICIAL_MAX_PCT,TASA_ANUAL) VALUES (@promo,1,13,0,NULL,12);" \
    "INSERT INTO VENTAS (ESTADO,ID_EMPLEADO,ID_CLIENTE,TOTAL,FACTURA,FECHA) VALUES ('EN_PROCESO',@emp,@cli,0,'ZZ-S41-C',NOW());" "SET @vc=LAST_INSERT_ID();" \
    "CALL SP_AGREGAR_DETALLE_VENTA(@vc,@pc,1,@emp,0);" "CALL 24_SP_REGISTRAR_PAGO(@vc,@met,40000,@emp,40000,UUID());" \
    "INSERT INTO VENTAS (ESTADO,ID_EMPLEADO,ID_CLIENTE,TOTAL,FACTURA,FECHA) VALUES ('EN_PROCESO',@emp,@cli,0,'ZZ-S41-F',NOW());" "SET @vf=LAST_INSERT_ID();" \
    "CALL SP_AGREGAR_DETALLE_VENTA(@vf,@pf,1,@emp,0);" "CALL 24_SP_REGISTRAR_PAGO(@vf,@met,20000,@emp,20000,UUID());" \
    "SET @cal=JSON_ARRAY(JSON_OBJECT('numero',1,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 1 MONTH),'capital',3901.16,'interes',240.00),JSON_OBJECT('numero',2,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 2 MONTH),'capital',3940.17,'interes',200.99),JSON_OBJECT('numero',3,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 3 MONTH),'capital',3979.57,'interes',161.59),JSON_OBJECT('numero',4,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 4 MONTH),'capital',4019.37,'interes',121.79),JSON_OBJECT('numero',5,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 5 MONTH),'capital',4059.56,'interes',81.60),JSON_OBJECT('numero',6,'vencimiento',DATE_ADD(CURDATE(),INTERVAL 6 MONTH),'capital',4100.17,'interes',41.00));" \
    "CALL 45_SP_CREAR_FINANCIAMIENTO(@vf,20000,6,'MENSUAL',12.000000,@cal,NULL,@emp,0);" \
    "SET @fin=(SELECT ID_FINANCIAMIENTO FROM FINANCIAMIENTOS WHERE ID_VENTA=@vf), @clave=UUID();" \
    "CALL 45_SP_REGISTRAR_ABONO(@fin,@met,5000,@emp,@turno,@clave);" \
    "SELECT '##SALDO';" "SELECT COALESCE(SUM(PENDIENTE_TOTAL),0) FROM VW_CUOTA_SALDO WHERE ID_FINANCIAMIENTO=@fin;" \
    "SELECT '##CAPITAL';" "SELECT COALESCE(SUM(A.CAPITAL_APLICADO),0) FROM APLICACIONES_PAGO A JOIN PAGOS P ON P.ID_PAGO=A.ID_PAGO WHERE P.CLAVE_IDEMPOTENCIA=@clave;" \
    "SELECT '##DESPUES';" "CALL SP_RESUMEN_VENTAS_DIA(CURDATE());" \
    "SELECT '##CIERRE_DESPUES';" "CALL SP_CIERRE_CAJA(CURDATE());"
  printf '%s\n' 'DELIMITER //' \
    'SET @err=NULL//' \
    'BEGIN NOT ATOMIC DECLARE CONTINUE HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 @err=MESSAGE_TEXT; CALL SP_RESUMEN_VENTAS_DIA(NULL); END//' \
    "SELECT '##NULL',@err//" 'ROLLBACK//' "SELECT '##FIN'//" 'DELIMITER ;'
} | M -N -B --force >"$TMP/out" 2>"$TMP/err"
rc=$?
if [ "$rc" != 0 ] || [ -s "$TMP/err" ]; then fallo "ejecucion SQL rc=$rc"; head -20 "$TMP/err" >&2; fi
python3 - "$TMP/out" >"$TMP/check" <<'PY'
import sys
from decimal import Decimal
lines = open(sys.argv[1], encoding='utf-8').read().splitlines()
def check(condition, message):
    print(('OK: ' if condition else 'FALLO: ') + message)
    return int(not condition)
def section(name):
    start=lines.index('##'+name)+1
    end=next((i for i in range(start,len(lines)) if lines[i].startswith('##')),len(lines))
    return [line.split('\t') for line in lines[start:end]]
def num(x): return Decimal(x)
fail=0
try:
    a,b=section('ANTES'),section('DESPUES')
    ca,cb=section('CIERRE_ANTES'),section('CIERRE_DESPUES')
    for i,(name,delta) in enumerate(zip(('total','contado','iniciales','cuotas'),(65000,40000,20000,5000))):
        fail+=check(num(b[0][i])-num(a[0][i])==delta,'delta '+name)
    fail+=check(sum(map(num,b[0][1:4]))==num(b[0][0]),'origenes suman total')
    fail+=check(num(a[0][0])==num(ca[0][3]) and num(b[0][0])==num(cb[0][3]),'cierre coincide antes y despues')
    def tipos(rows): return {r[0]:r for r in rows if len(r)==4 and r[0] in ('CONTADO','FIADA')}
    ta,tb=tipos(a),tipos(b)
    fail+=check(set(ta)=={'CONTADO','FIADA'} and set(tb)=={'CONTADO','FIADA'},'ambos tipos presentes')
    for tipo,monto in [('CONTADO',40000),('FIADA',44000)]:
        fail+=check(int(tb[tipo][1])-int(ta[tipo][1])==1 and num(tb[tipo][2])-num(ta[tipo][2])==monto,'ventas '+tipo)
    saldo=num(section('SALDO')[0][0]); capital=num(section('CAPITAL')[0][0])
    fail+=check(capital==5000 and saldo==24000-capital and num(tb['FIADA'][3])-num(ta['FIADA'][3])==saldo,'saldo fiado y capital aplicado')
    fail+=check(tb['CONTADO'][3]=='NULL','saldo contado es NULL')
    method=[r for r in b if len(r)==3 and r[0]=='ZZ RESUMEN S41']
    fail+=check(len(method)==1 and int(method[0][1])==3 and num(method[0][2])==65000 and not any(r[0]=='ZZ RESUMEN S41' for r in a),'metodo: tres operaciones y 65000')
    fail+=check('##NULL\tERROR: INGRESE LA FECHA DEL CIERRE.' in lines,'fecha nula error exacto')
    fail+=check('##FIN' in lines,'rollback alcanzado')
except (ValueError,IndexError,KeyError,ArithmeticError) as exc:
    fail+=check(False,'salida incompleta o invalida: '+str(exc))
sys.exit(bool(fail))
PY
check_rc=$?
check_fallos=0
while IFS= read -r linea; do
    case "$linea" in
        'FALLO: '*) printf '%s\n' "$linea" >&2; check_fallos=$((check_fallos+1));;
        *) printf '%s\n' "$linea";;
    esac
done <"$TMP/check"
fallos=$((fallos+check_fallos))
if [ "$check_rc" != 0 ] && [ "$check_fallos" = 0 ]; then fallo "no se pudo ejecutar el analizador (rc=$check_rc)"; fi
actual="$(N "$conteos")" || exit 1
[ "$actual" = "$antes" ] && ok 'conteos finales sin cambios' || fallo "conteos finales: $antes -> $actual"
if [ "$fallos" = 0 ]; then echo 'Resultado: todo OK'; exit 0; fi
echo "Resultado: $fallos fallo(s)"; exit 1
