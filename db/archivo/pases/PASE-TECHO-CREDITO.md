# Pase chico: techo de deuda editable

Cambia la base real `BALBU_TECH` solo en dos procedimientos: el techo de deuda por cliente deja de ser
100000 fijo y pasa a ser el **límite general de crédito** de la política vigente (`LIMITE_CLIENTE`).
No agrega columnas, permisos ni tablas. No toca contratos, pagos ni la política vigente.

## Qué cambia para el negocio

- **Nada cambia hasta que tú subas o bajes el límite general** en **Ventas → Reglas de credito**.
- Con el límite en **100000**, todo se comporta igual que hoy: cotizar, crear el crédito, "Se le puede fiar hasta" y el tope manual.
- Si lo cambias, el nuevo valor aplica a todos esos lugares a la vez. Los contratos que ya existen no cambian.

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

Este pase va **después** del pase de topes (`db/archivo/pases/PASE-TOPES-CREDITO.md`) y del pase de reglas (`db/archivo/pases/PASE-REGLAS-CREDITO.md`). Si falta uno, el script se detiene sin cambiar nada.

## Correr el pase

Estos comandos son para **fish** (la terminal de esta PC; en bash `read -P` y `set -e` significan otra cosa).

Pide la contraseña de `balbu_admin` sin mostrarla:

```
read -s -P "Clave balbu_admin: " p
```

```
env DB_ADMIN_PASSWORD=$p bash db/archivo/pases/pase-techo-credito.sh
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

- `falta o esta a medias el pase de topes`: corre primero `db/archivo/pases/pase-topes-credito.sh`.
- `falta el lote de reglas de credito`: corre primero `db/archivo/pases/pase-reglas-credito.sh`.
- `el techo de deuda YA ESTA APLICADO`: ya se corrió antes; no hace falta nada más.
- `estado a medias del techo de deuda`: **no sigas**; avísame con el texto exacto.
- `debe haber exactamente 1 politica vigente`: **no sigas**; avísame.
- `hay N turno(s) de caja ABIERTO`: cierra la caja en todas las PC y vuelve a correr.

El script hace esto, en orden: respaldo de la base y de los permisos de cada cuenta `balbu_app`; aplica la
migración (los dos procedimientos del techo); vuelve a poner las guardas de permiso; aplica los permisos de la app
y comprueba que **no cambiaron** (ni los de cada cuenta, ni los de rutina, ni la política vigente); verifica que
el techo ya usa el límite general y que el límite vigente sigue como estaba; corre la revisión de la app
(`db/check-app-sps.sh`, debe salir PASS) y revisa el orden de triggers.

El log completo queda en la carpeta `~/pase-techo-credito-*` (la más reciente: `ls -td ~/pase-techo-credito-*`), archivo `pase.log`.

## Después

1. Busca en el log la línea `PASE TECHO-CREDITO TERMINADO`.
2. Instala la app de esta rama. El límite general sigue en 100000: no cambia nada hasta que lo cambies.
3. Si quieres subir o bajar el límite: **Ventas → Reglas de credito → Cambiar valores de la politica**, escribe el
   límite general, la app te muestra `antes -> despues` y te pide confirmar (`s`). Después **Validar** y **Publicar**,
   igual que con las tasas. Cancelar (`n`) no cambia nada.
4. Si alguna pantalla dice `denied`, avísame con el texto exacto y no sigas usando la app sin revisar.

El paso 9 (`verificar-esquema`) es solo informativo: puede mostrar diferencias de orden de columnas de
`POLITICAS_CREDITO` que dejó el pase de reglas. No frena el pase.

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
grep -h -E "^(sudo mariadb|cat )" ~/pase-techo-credito-*/pase.log | tail -n 3
```

Si el mensaje dice `el pase cambio grants, permisos o politica que no debia tocar`, o
`no se pudo leer la huella de grants despues del pase`, el pase ya cambió la base: **no lo repitas
automáticamente**. Usa el plan B y avísame. Si dice `no se pudo leer la huella de grants antes del pase`,
no se cambió nada: avísame con el texto exacto.

Después de restaurar, abre la app vieja y confirma que ves las ventas y los créditos de antes del pase.

## Vuelta atrás (no forma parte del pase)

`db/migraciones/2027-01-01-techo-credito-rollback.sql` vuelve el techo a 100000 fijo. **Se niega** si el límite general
vigente no es 100000: volver al techo fijo sería una decisión tuya, con respaldo. Úsalo solo si lo pides expresamente.

## Pruebas del control del pase (sin base)

```
python3 db/archivo/pases/test-pase-techo-credito-offline.py
```

Ejecuta el script en una carpeta temporal con clientes SQL simulados. Comprueba que el pase se detenga antes de
escribir si el techo ya está aplicado, si está a medias, si falta el pase de reglas o de topes, si hay dos políticas
vigentes o turnos abiertos; y que los errores de huella y cualquier cambio de permisos o de política frenen el pase
después del respaldo. No se conecta a MariaDB.
