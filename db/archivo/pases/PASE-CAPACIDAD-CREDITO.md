# Pase chico: capacidad de pago editable

Cambia la base real `BALBU_TECH` para que el porcentaje del ingreso que puede ir a cuotas (hoy fijo en **30 %**)
sea un valor de la política. No cambia ningún contrato existente ni ninguna venta.

## Qué cambia para el negocio

- **Nada cambia para las ventas hasta que tú cambies el %** en **Ventas → Reglas de crédito**. Mientras esté en 30,
  todo se comporta igual que hoy: monto máximo, cotizar y crear el crédito, y los mensajes de capacidad.
- Si lo cambias, el nuevo % aplica a esos tres lugares a la vez. Los contratos que ya existen no cambian.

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

Este pase va **después** de los pases de topes (`db/archivo/pases/PASE-TOPES-CREDITO.md`), de reglas (`db/archivo/pases/PASE-REGLAS-CREDITO.md`)
y de techo (`db/archivo/pases/PASE-TECHO-CREDITO.md`). Si falta uno, el script se detiene sin cambiar nada.

## Correr el pase

Estos comandos son para **fish** (la terminal de esta PC; en bash `read -P` y `set -e` significan otra cosa).

Pide la contraseña de `balbu_admin` sin mostrarla:

```
read -s -P "Clave balbu_admin: " p
```

```
env DB_ADMIN_PASSWORD=$p bash db/archivo/pases/pase-capacidad-credito.sh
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

- `falta el pase de techo`: corre primero `db/archivo/pases/pase-techo-credito.sh`.
- `falta o esta a medias el pase de topes` o `falta el lote de reglas de credito`: corre primero el pase que dice.
- `la capacidad de pago YA ESTA APLICADA`: ya se corrió antes; no hace falta nada más.
- `estado a medias de la capacidad de pago`: **no sigas**; avísame con el texto exacto.
- `debe haber exactamente 1 politica vigente`: **no sigas**; avísame.
- `hay N turno(s) de caja ABIERTO`: cierra la caja en todas las PC y vuelve a correr.

El script hace esto, en orden: respaldo de la base y de los permisos de cada cuenta `balbu_app`; aplica la
migración (agrega el % de capacidad, con valor 30 en todas las políticas, y recrea seis procedimientos);
vuelve a poner las guardas de permiso; aplica los permisos de la app y comprueba que **no cambiaron**
(ni los de cada cuenta, ni los de rutina, ni ninguna política); verifica que el % sigue en 30 en todas las
filas, que ya no queda el 30 fijo en el cálculo y que cada procedimiento tiene su guarda de permiso; corre la
revisión de la app (`db/check-app-sps.sh`, debe salir PASS) y revisa el orden de triggers.

El log completo queda en la carpeta `~/pase-capacidad-credito-*` (la más reciente: `ls -td ~/pase-capacidad-credito-*`), archivo `pase.log`.

## Después

1. Busca en el log la línea `PASE CAPACIDAD-CREDITO TERMINADO`.
2. **Abre la app nueva de esta rama con F5** (compílala). Hasta que la compiles, la app vieja deja de poder
   usar **Cambiar valores** en Reglas de crédito: es normal y se arregla con la app nueva. Las ventas siguen igual.
3. Si quieres cambiar el %: **Ventas → Reglas de crédito → Cambiar valores de la política**, escribe el
   porcentaje, la app te muestra `antes -> después` y te pide confirmar (`s`). Después **Validar** y **Publicar**,
   igual que con las tasas. Cancelar (`n`) no cambia nada.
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
grep -h -E "^(sudo mariadb|cat )" ~/pase-capacidad-credito-*/pase.log | tail -n 3
```

Si el mensaje dice `el pase cambio grants, permisos o politica que no debia tocar`, `no se pudo leer la huella de grants despues del pase`,
`la verificacion de la capacidad no quedo completa` o `las politicas cambiaron`, el pase ya cambió la base: **no lo repitas
automáticamente**. Usa el plan B y avísame. Si dice `no se pudo leer la huella de grants antes del pase`,
no se cambió nada: avísame con el texto exacto.

Después de restaurar, abre la app vieja y confirma que ves las ventas y los créditos de antes del pase.

## Vuelta atrás (no forma parte del pase)

`db/migraciones/2027-01-02-capacidad-credito-rollback.sql` vuelve el 30 % fijo en el cálculo y quita la columna.
**Se niega** si **cualquier** política (la vigente, una histórica o el borrador) tiene un % distinto de 30: quitar la
columna borraría ese valor y volver al 30 fijo sería una decisión tuya, con respaldo. Úsalo solo si lo pides expresamente.

## Pruebas del control del pase (sin base)

```
python3 db/archivo/pases/test-pase-capacidad-credito-offline.py
```

Ejecuta el script en una carpeta temporal con clientes SQL simulados. Comprueba que el pase se detenga antes de
escribir si la capacidad ya está aplicada, si está a medias, si falta el pase de techo, de reglas o de topes, si hay
dos políticas vigentes o turnos abiertos; que la plan B aparezca solo después de empezar a cambiar; y que una huella
de grants, un cambio de permisos o de política, una guarda que falta o una política con % distinto de 30 frenen el pase.
No se conecta a MariaDB.
