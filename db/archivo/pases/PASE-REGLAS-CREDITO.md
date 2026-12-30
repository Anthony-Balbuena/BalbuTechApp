# Pase chico: reglas de crédito desde la app

Cambia la base real `BALBU_TECH` (solo esquema de crédito, sin tocar contratos, pagos ni la política vigente):

- `POLITICAS_CREDITO`: columna `ESTADO` (`BORRADOR`, `VIGENTE`, `HISTORICA`), con CHECK que la ata a `VIGENTE`;
  a lo sumo un borrador; quién y cuándo publicó cada versión.
- Procedimientos para crear, editar, validar, publicar y descartar el borrador de la política, y para
  agregar, cambiar y borrar sus filas de tasas. Solo `ADMIN` y `GERENTE` (permiso `CREDITO_POLITICAS`).
- La base real hoy **no tiene tasas**: después del pase, cargas tu tabla desde la app.

Se corre **una sola vez**, después del pase de topes de crédito (`db/archivo/pases/PASE-TOPES-CREDITO.md`).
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
env DB_ADMIN_PASSWORD=$p bash db/archivo/pases/pase-reglas-credito.sh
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
- `el lote de reglas YA ESTA APLICADO`: ya se corrió antes; no hace falta nada más.
- `estado a medias del lote de reglas`: **no sigas**; avísame con el texto exacto.
- `ya existen permisos para rutinas del lote de reglas`: se detectó un mapeo previo, incluso si tiene otro permiso o valor de `EXIGIR`. **No sigas**; hay que revisar ese estado sin sobrescribirlo.
- `debe haber exactamente 1 politica vigente`: **no sigas**; avísame.
- `hay N turno(s) de caja ABIERTO`: cierra la caja en todas las PC y vuelve a correr.

El script aplica la migración (columna `ESTADO`, CHECK, borrador único, quién y cuándo publica y los procedimientos),
vuelve a poner las guardas de permiso, da permiso de ejecutar cada procedimiento a **cada** cuenta `balbu_app`,
revisa que los permisos de las demás rutinas no hayan cambiado, verifica que la política vigente siga igual, corre
la revisión de la app (`db/check-app-sps.sh`, debe salir PASS) y revisa el orden de triggers.

El log completo queda en la carpeta `~/pase-reglas-credito-*` (la más reciente: `ls -td ~/pase-reglas-credito-*`), archivo `pase.log`.

## Después

1. Busca en el log la línea `PASE REGLAS-CREDITO TERMINADO`.
2. Instala la app de esta rama. Entra como ADMIN o GERENTE: **Ventas → Reglas de credito → Editar borrador**.
3. Carga tu tabla de tasas (plazo desde/hasta en meses, inicial desde/hasta en %, tasa anual %). Un plazo "hasta" o una inicial "hasta" vacíos = sin límite. Después: **Validar** (debe decir `VALIDO`) y **Publicar**.
4. Lo que cambia para el negocio: **nada cambia hasta que publiques**. Antes de publicar, cotizar un crédito dice `NO HAY TASA`. Después, la cotización usa la tabla publicada. Los contratos ya creados no cambian.
5. Si alguna pantalla dice `denied`, avísame con el texto exacto y no sigas usando la app sin revisar.

El paso 9 (`verificar-esquema`) es solo informativo. En producción `balbu_admin` no puede crear su base temporal, así que puede mostrar `1044`: es normal y no frena el pase. Si muestra diferencias en COLUMNAS de `POLITICAS_CREDITO`, es solo el orden de las columnas nuevas (quedan al final de la tabla); no cambia nombres ni tipos.

Si aparece `no se pudo leer la huella de grants antes del pase` o `no se pudo leer la huella de grants despues del pase`, el script termina con error: **no lo tomes como un pase terminado ni lo repitas automáticamente**. Conserva el log para revisar en qué paso se detuvo. El primer mensaje ocurre antes de la migración; el segundo, después de aplicar los grants y antes de mapear los permisos. Ambos ocurren después del respaldo.

## Plan B (si algo falla después del respaldo)

Con el plan B **la app vieja debe seguir instalada**.

El script imprime tres comandos, uno por línea. Cópialos tal como salen, en este orden:

1. Vacía la base y la recrea (`sudo mariadb -e "DROP DATABASE ..."`).
2. Restaura la base desde el respaldo (`cat ... | sudo mariadb ... BALBU_TECH`).
3. Vuelve a poner los permisos de cada cuenta `balbu_app` como estaban (`cat ... | sudo mariadb`).

Si no los ves en pantalla, están al final del log:

```
grep -h -E "^(sudo mariadb|cat )" ~/pase-reglas-credito-*/pase.log | tail -n 3
```

Después de restaurar, abre la app vieja y confirma que ves las compras y ventas de antes del pase.

## Vuelta atrás (no forma parte del pase)

`db/migraciones/2026-12-31-reglas-credito-rollback.sql` revierte el cambio. Se niega si hay un borrador o si alguna
política fue publicada desde la app (es decisión tuya, con respaldo). Úsalo solo si lo pides expresamente.

## Pruebas del control del pase (sin base)

```
python3 db/archivo/pases/test-pase-reglas-credito-offline.py
```

Ejecuta el script completo en una carpeta temporal con clientes SQL simulados. Comprueba que un mapeo previo inesperado frene antes de escribir, que los errores de huella frenen el pase, y que se conserven los caminos de respaldo con `GRANT USAGE` y permisos de rutina para ambos hosts. También comprueba el rechazo de un lote ya aplicado. No se conecta a MariaDB ni prueba una restauración real.

Seguimiento de los avisos de T3:

- **R2/R4:** reproducidos y corregidos; los tres casos de error fallaron antes de la corrección y luego pasaron.
- **R1:** no reproducido con respuestas simuladas de `SHOW GRANTS` que incluyen `GRANT USAGE`, incluso sin otros privilegios. No se cambió el respaldo ni se eliminó su control. Este ensayo no confirma la respuesta de una versión concreta del servidor.
- **R3:** contradicho por las aserciones existentes de `db/test-reglas-credito.sh`: cada una de las diez llamadas de VENDEDOR debe devolver exactamente `ERROR: SIN PERMISO PARA ESTA OPERACION.`, además de dejar el estado sin cambios. No se modificó ese test ni se volvió a ejecutarlo contra una base en esta unidad.
