# Pase chico: alinear compras y crédito

Cambia dos cosas en la base real `BALBU_TECH`:

- `22_SP_AGREGAR_DETALLE_COMPRA`: la versión que bloquea primero `PRODUCTOS` y luego
  `INVENTARIO`. Evita el deadlock al registrar compras del mismo producto.
- Los dos CHECK de `POLITICAS_CREDITO` (`INCREMENTO_TASA_PUNTOS` e
  `INCREMENTO_TASA_MESES`) con los nombres `CK_POLITICA_INCREMENTO_*` de `modulos/`.

Se corre **una sola vez**, después de los pases grande y de retiro.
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
env DB_ADMIN_PASSWORD=$p bash db/archivo/pases/pase-alinear-compras.sh
```

Al terminar, borra la variable de la sesión:

```
set -e p
```

El script te pide, en este orden:

- Tu contraseña de Linux para `sudo` (preflight y paso 4, permisos por socket de root).
- Confirmar con `SI` que la app está cerrada en todas las PC.

Si ves `PREFLIGHT OK`, empieza el cambio. Si ves `ERROR` antes de eso, **no se cambió nada**: corrige lo que dice y vuelve a correr.

Si ves `falta el pase de retiro`, primero corre `db/archivo/pases/pase-retiro-sp.sh` (y si falta el grande, `db/archivo/pases/pase-produccion.sh`).

Si ves `el lote de alineacion YA ESTA APLICADO`, ya se corrió antes: no hace falta nada más.

Si ves `estado a medias del lote`, **no sigas**: avísame con el texto exacto. No se cambió nada.

El script aplica la migración (recrea `22_SP_AGREGAR_DETALLE_COMPRA` y renombra los dos CHECK), vuelve a poner la guarda de permiso en ese procedimiento, da los permisos mínimos de **cada** cuenta `balbu_app` (por ejemplo `'%'` y `'localhost'`), verifica que los CHECK tengan el nombre nuevo y que el procedimiento tenga el cuerpo nuevo, y revisa el orden de triggers.

El log completo queda en la carpeta `~/pase-alinear-compras-*` (la más reciente: `ls -td ~/pase-alinear-compras-*`), archivo `pase.log`.

## Después

1. Busca en el log la línea `PASE ALINEAR-COMPRAS TERMINADO`.
2. Registra una compra de prueba con un producto y confirma que no aparece ningún `denied`.
3. Si alguna pantalla de compras dice `denied`, avísame con el texto exacto y no sigas usando la app sin revisar.

El paso 7 (`verificar-esquema`) es solo informativo. En producción `balbu_admin` no puede crear su base temporal, así que va a mostrar `1044`: es normal y no frena el pase.

## Plan B (si algo falla después del respaldo)

Con el plan B **la app vieja debe seguir instalada**.

El script imprime tres comandos, uno por línea. Cópialos tal como salen, en este orden:

1. Vacía la base y la recrea (`sudo mariadb -e "DROP DATABASE ..."`).
2. Restaura la base desde el respaldo (`cat ... | sudo mariadb ... BALBU_TECH`).
3. Vuelve a poner los permisos de cada cuenta `balbu_app` como estaban (`cat ... | sudo mariadb`).

Si no los ves en pantalla, están al final del log:

```
grep -h -E "^(sudo mariadb|cat )" ~/pase-alinear-compras-*/pase.log | tail -n 3
```

Después de restaurar, abre la app vieja y confirma que ves las compras de antes del pase.
