# Pase chico: promociones de crédito desde la app

Cambia la base real `BALBU_TECH` para que puedas administrar las **promociones de crédito** desde
**Ventas → Reglas de crédito → Promociones** (crear, ver, editar, tasas propias, validar, activar,
desactivar, acortar y borrar). No cambia ningún contrato existente, ninguna venta ni ninguna política.

## Qué cambia para el negocio

- **Nada cambia para las ventas** hasta que tú crees y **actives** una promoción. Mientras no tengas
  ninguna activa, todo se comporta igual que hoy.
- Producción hoy no tiene promociones: el pase no crea ninguna.
- Una promoción nace **inactiva**. Al activarla, la app valida fechas, solapes con otras promociones del
  mismo nivel y la tabla de tasas propia (si la tiene).
- **Vuelta atrás:** una vez que alguien crea o cambia una promoción desde la app, el rollback **se niega**.
  Eso protege el registro de quién y cuándo la tocó. Si lo necesitas, se decide con respaldo.

## Antes

1. Cierra la caja en todas las PC. Ningún turno debe quedar abierto.
2. Cierra la app en **todas** las PC.
3. Trae `main` ya con esta PR mergeada:

```
cd ~/Desktop/BalbuTechApp
```

```
git pull
```

Este pase va **después** de los pases de topes (`db/archivo/pases/PASE-TOPES-CREDITO.md`), de reglas (`db/archivo/pases/PASE-REGLAS-CREDITO.md`),
de techo (`db/archivo/pases/PASE-TECHO-CREDITO.md`) y de capacidad de pago (`db/archivo/pases/PASE-CAPACIDAD-CREDITO.md`). Si falta uno, el
script se detiene sin cambiar nada.

## Correr el pase

Estos comandos son para **fish** (la terminal de esta PC; en bash `read -P` y `set -e` significan otra cosa).

Pide la contraseña de `balbu_admin` sin mostrarla:

```
read -s -P "Clave balbu_admin: " p
```

```
env DB_ADMIN_PASSWORD=$p bash db/pase-promociones-credito.sh
```

Al terminar, borra la variable de la sesión:

```
set -e p
```

El script te pide, en este orden:

- Tu contraseña de Linux para `sudo` (preflight y paso 4, permisos por socket de root).
- Confirmar con `SI` que la app está cerrada en todas las PC.

Si ves `PREFLIGHT OK`, empieza el cambio. Si ves `ERROR` antes de eso, **no se cambió nada**: corrige lo que dice y vuelve a correr.

Mensajes que te pueden salir antes del cambio (no se cambió nada):

- `falta el pase de techo`, `falta el pase de capacidad`, `falta o esta a medias el pase de topes` o
  `falta el lote de reglas de credito`: corre primero el pase que dice.
- `las promociones YA ESTAN APLICADAS`: ya se corrió antes; no hace falta nada más.
- `estado a medias de las promociones`: **no sigas**; avísame con el texto exacto.
- `estado a medias de la capacidad de pago` o `estado a medias del techo de deuda`: **no sigas**; avísame.
- `debe haber exactamente 1 politica vigente`: **no sigas**; avísame.
- `hay N turno(s) de caja ABIERTO`: cierra la caja en todas las PC y vuelve a correr.

El script hace esto, en orden: respaldo de la base y de los permisos de cada cuenta `balbu_app`; aplica la
migración (3 columnas de auditoría, 15 procedimientos nuevos, 12 públicos y 3 internos, y sus permisos);
vuelve a poner las guardas de permiso; aplica los permisos de la app y comprueba que **no cambiaron** los
demás (ni los de cada cuenta fuera de promociones, ni los permisos de rutina, ni la política, ni las
promociones y tasas que ya existían); verifica que cada procedimiento público tiene su permiso y guarda,
que los internos no tienen permiso de ejecución para la app, y que cada cuenta `balbu_app` puede ejecutar
los 12 públicos; corre la revisión de la app (`db/check-app-sps.sh`, debe terminar sin error) y revisa el orden de triggers.

El log completo queda en la carpeta `~/pase-promociones-credito-*` (la más reciente: `ls -td ~/pase-promociones-credito-*`), archivo `pase.log`.

## Después

1. Busca en el log la línea `PASE PROMOCIONES-CREDITO TERMINADO`.
2. **Abre la app nueva de esta rama con F5** (compílala). Hasta que la compiles, la app vieja no muestra la
   pestaña **Promociones**. Las ventas siguen igual.
3. Para usarlas: **Ventas → Reglas de crédito → Promociones**, crea la promoción, carga sus tasas si quieres
   tasas propias, **Validar** y luego **Activar**. Hasta que la actives, no afecta a ningún crédito.
4. Si alguna pantalla dice `denied`, avísame con el texto exacto y no sigas usando la app sin revisar.

El paso 9 (`verificar-esquema`) es solo informativo: puede mostrar diferencias de orden de columnas que dejaron
pases anteriores. No frena el pase.

## Plan B (solo si el pase ya empezó a cambiar la base)

El script muestra el plan B **solo** si falla después de empezar la migración. Si dice
`Se detuvo antes de cambiar nada ... NO restaures nada`, la base sigue como estaba: **no uses el plan B**.

Con el plan B **la app vieja debe seguir instalada**.

El script imprime tres comandos, uno por línea. Cópialos tal como salen, en este orden:

1. Vacía la base y la recrea (`sudo mariadb -e "DROP DATABASE ..."`).
2. Restaura la base desde el respaldo (`cat ... | sudo mariadb ... BALBU_TECH`).
3. Vuelve a poner los permisos de cada cuenta `balbu_app` como estaban (`cat ... | sudo mariadb`).

Si no los ves en pantalla, están al final del log:

```
grep -h -E "^(sudo mariadb|cat )" ~/pase-promociones-credito-*/pase.log | tail -n 3
```

Si el mensaje dice `el pase cambio grants, permisos, politica o promociones que no debia tocar`,
`la verificacion de las promociones no quedo completa`, `no se pudo leer la huella de grants despues del pase`
o `las promociones o sus tasas cambiaron`, el pase ya cambió la base: **no lo repitas automáticamente**.
Usa el plan B y avísame. Si dice `no se pudo leer la huella de grants antes del pase` o
`no se pudo leer la huella de promociones antes del pase`, no se cambió nada: avísame con el texto exacto.

Después de restaurar, abre la app vieja y confirma que ves las ventas y los créditos de antes del pase.

## Vuelta atrás (no forma parte del pase)

`db/migraciones/2027-01-03-promociones-credito-rollback.sql` quita los 15 procedimientos, sus permisos y las
3 columnas de auditoría. **Se niega** si **alguna** promoción tiene `FECHA_ULTIMO_CAMBIO`: la creó, editó,
cambió o activó o desactivó la app. Quitar esa auditoría (quién y cuándo) es decisión tuya, con respaldo.
Las promociones cargadas solo por SQL, sin esa marca, no bloquean. Úsalo solo si lo pides expresamente.

## Pruebas del control del pase (sin base)

```
python3 db/test-pase-promociones-credito-offline.py
```

Ejecuta el script en una carpeta temporal con clientes SQL simulados. Comprueba que el pase se detenga antes de
escribir si las promociones ya están aplicadas, si están a medias, si falta el pase de techo, de reglas, de topes
o de capacidad, si hay dos políticas vigentes, turnos abiertos o falta la confirmación de app cerrada; que una
huella de grants o de promociones que no se puede leer frene antes del cambio; que el plan B aparezca solo después
de empezar a cambiar; y que un cambio en grants, permisos, política o promociones existentes, una guarda que falta,
un permiso que no está o un EXECUTE de más en una rutina interna frenen el pase. No se conecta a MariaDB.
