# Pase chico: retiro de SP y permisos nuevos

Retira 9 procedimientos que la app ya no usa y aplica los permisos mínimos
nuevos a la base real `BALBU_TECH`. Las pantallas nuevas de auditoría,
empleados, roles y usuarios dan "denied" si no se corre.

Se corre **una sola vez**, después de mergear las dos PR (auditoría y
sp-pendientes-qa), **y antes de usar las pantallas nuevas**.
Con la app cerrada y la caja cerrada en todas las PC.

## Antes

1. Cierra la caja en todas las PC. Ningún turno debe quedar abierto.
2. Cierra la app en **todas** las PC.
3. Trae `main` ya con las dos PR mergeadas:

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
env DB_ADMIN_PASSWORD=$p bash db/archivo/pases/pase-retiro-sp.sh
```

Al terminar, borra la variable de la sesión:

```
set -e p
```

El script te pide, en este orden:

- Tu contraseña de Linux para `sudo` (preflight y paso 4, permisos por socket de root).
- Confirmar con `SI` que la app está cerrada en todas las PC.

Si ves `PREFLIGHT OK`, empieza el cambio. Si ves `ERROR` antes de eso, **no se cambió nada**: corrige lo que dice y vuelve a correr.

Si ves `el lote de retiro YA ESTA APLICADO`, ya se corrió antes: no hace falta nada más.

El script aplica las 2 migraciones del lote, los permisos mínimos de **cada** cuenta `balbu_app` (por ejemplo `'%'` y `'localhost'`), verifica que las 9 rutinas ya no existan y revisa el orden de triggers.

El log completo queda en la carpeta `~/pase-retiro-sp-*` (la más reciente: `ls -td ~/pase-retiro-sp-*`), archivo `pase.log`.

## Después

1. Usa las pantallas nuevas: Accesos (auditoría y log de usuarios), Empleados (aniversarios y búsqueda), Roles (listar) y Usuarios (búsqueda).
2. Si alguna dice `denied`, avísame con el texto exacto y no sigas usando la app vieja sin revisar.

## Plan B (si algo falla después del respaldo)

Con el plan B **la app vieja debe seguir instalada**.

El script imprime tres comandos, uno por línea. Cópialos tal como salen, en este orden:

1. Vacía la base y la recrea (`sudo mariadb -e "DROP DATABASE ..."`).
2. Restaura la base desde el respaldo (`cat ... | sudo mariadb ... BALBU_TECH`).
3. Vuelve a poner los permisos de cada cuenta `balbu_app` como estaban (`cat ... | sudo mariadb`).

Si no los ves en pantalla, están al final del log:

```
grep -h -E "^(sudo mariadb|cat )" ~/pase-retiro-sp-*/pase.log | tail -n 3
```

Después de restaurar, abre la app vieja y confirma que ves las ventas de antes del pase.

El paso 7 (`verificar-esquema`) es solo informativo: si marca diferencias o no puede correr, no detiene el pase.
