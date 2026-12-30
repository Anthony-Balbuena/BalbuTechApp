# Pase chico: topes de crédito por categoría y por cliente

Cambia la base real `BALBU_TECH` (solo esquema de crédito, sin tocar contratos ni pagos):

- `POLITICAS_CREDITO`: topes por categoría `TOPE_FAVORABLE` 100000, `TOPE_ESTANDAR` 60000,
  `TOPE_ELEVADO` 30000, con CHECK: ninguno puede pasar `LIMITE_CLIENTE`.
- `PERFIL_CREDITO_CLIENTE`: tope manual por cliente (`TOPE_MANUAL`, motivo, empleado y fecha).
- Cálculo único del tope y de la deuda, usado por cotizar, crear el financiamiento y el monto
  máximo a fiar. Quien fija el tope manual necesita el permiso `CREDITO_POLITICAS` (ADMIN y GERENTE).

Se corre **una sola vez**, después de los pases grande, de retiro y de alineación de compras.
Con la app cerrada y la caja cerrada en todas las PC.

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

## Correr el pase

Estos comandos son para **fish** (la terminal de esta PC; en bash `read -P` y `set -e` significan otra cosa).

Pide la contraseña de `balbu_admin` sin mostrarla:

```
read -s -P "Clave balbu_admin: " p
```

```
env DB_ADMIN_PASSWORD=$p bash db/archivo/pases/pase-topes-credito.sh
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

- `falta el pase de retiro` o `falta el pase de alineacion`: corre primero `db/archivo/pases/pase-retiro-sp.sh` o `db/archivo/pases/pase-alinear-compras.sh` (y si falta el grande, `db/archivo/pases/pase-produccion.sh`).
- `el lote de topes YA ESTA APLICADO`: ya se corrió antes; no hace falta nada más.
- `estado a medias del lote de topes`: **no sigas**; avísame con el texto exacto.
- `LIMITE_CLIENTE = ...: menor que 100000`: los topes 100000/60000/30000 no caben en el techo general. **No sigas**; avísame.

El script aplica la migración (columnas, CHECK y los dos procedimientos de tope), vuelve a poner las guardas de permiso, da el permiso de ejecutar el procedimiento de fijar tope a **cada** cuenta `balbu_app` (por ejemplo `'%'` y `'localhost'`), revisa que los permisos de rutina de las demás rutinas no hayan cambiado, verifica los topes (valores 100000/60000/30000 exactos) y revisa el orden de triggers.

El log completo queda en la carpeta `~/pase-topes-credito-*` (la más reciente: `ls -td ~/pase-topes-credito-*`), archivo `pase.log`.

## Después

1. Busca en el log la línea `PASE TOPES-CREDITO TERMINADO`.
2. Cotiza un crédito de prueba a un cliente con perfil: debe mostrar `Se le puede fiar en total hasta` y no debe aparecer ningún `denied`.
3. Lo que cambia para el negocio: **desde ahora, el tope de cada cliente es el de su categoría** (ESTANDAR 60000, FAVORABLE 100000, ELEVADO 30000), salvo que tenga tope manual. Eso aplica también a la app vieja, porque la regla vive en la base. Los contratos ya creados no cambian.
4. Para fijar topes a mano (ADMIN y GERENTE) hace falta instalar la app de esta rama. La app vieja sigue funcionando.
5. Si alguna pantalla dice `denied`, avísame con el texto exacto y no sigas usando la app sin revisar.

El paso 8 (`verificar-esquema`) es solo informativo. En producción `balbu_admin` no puede crear su base temporal, así que puede mostrar `1044`: es normal y no frena el pase. Si muestra diferencias en COLUMNAS de `POLITICAS_CREDITO`, es solo el orden de las columnas nuevas (quedan al final de la tabla); no cambia nombres ni tipos.

## Plan B (si algo falla después del respaldo)

Con el plan B **la app vieja debe seguir instalada**.

El script imprime tres comandos, uno por línea. Cópialos tal como salen, en este orden:

1. Vacía la base y la recrea (`sudo mariadb -e "DROP DATABASE ..."`).
2. Restaura la base desde el respaldo (`cat ... | sudo mariadb ... BALBU_TECH`).
3. Vuelve a poner los permisos de cada cuenta `balbu_app` como estaban (`cat ... | sudo mariadb`).

Si no los ves en pantalla, están al final del log:

```
grep -h -E "^(sudo mariadb|cat )" ~/pase-topes-credito-*/pase.log | tail -n 3
```

Después de restaurar, abre la app vieja y confirma que ves las compras y ventas de antes del pase.

## Vuelta atrás (no forma parte del pase)

`db/migraciones/2026-12-30-topes-credito-rollback.sql` revierte el cambio. Se niega si hay topes manuales guardados (es decisión tuya, con respaldo). Úsalo solo si lo pides expresamente.
