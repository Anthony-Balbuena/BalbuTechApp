# Pase protegido: promociones de venta T1–T3

Este pase aplica las migraciones de descuentos y selección de promociones en el carrito. No despliega el binario de la aplicación, no incluye T4 (venta fiada) y no sustituye el pase de producción general. El dueño ejecuta el pase real; esta sesión no aplica SQL a `BALBU_TECH`.

## Ruta rápida de producción

1. Usá un checkout que ya contenga este pase y las tres migraciones listadas abajo. No uses `db/pase-promociones-credito.sh`: ese pase corresponde a `2027-01-03`.
2. Fuera de horario, cerrá caja y la aplicación en todas las PC. Debe haber cero turnos abiertos.
3. Ejecutá desde la raíz del repositorio:

   ```bash
   bash db/pase-promociones-venta.sh
   ```

   El destino predeterminado y único de producción es `127.0.0.1:3306/BALBU_TECH`. El pase solicita la contraseña de `balbu_admin` sin mostrarla si no está ya disponible en el entorno, usa `sudo` para grants de root y pide confirmar que la app está cerrada. Para los clientes MariaDB, guarda las credenciales en archivos de opciones temporales `0600` dentro de un directorio `0700`; no usa `MYSQL_PWD` ni pone la contraseña en argv, y elimina esos archivos al salir.
4. Leé el resumen y los archivos de verificación antes de reabrir la app. El pase no instala ni actualiza la aplicación.

No pongas contraseñas en la línea de comandos, el historial del shell ni este documento. El script no lee `.env`.

## Ensayo seguro

Las pruebas offline no conectan a MariaDB:

```bash
python3 db/test-pase-promociones-venta-offline.py
python3 db/test-injectar-guardas-scope-offline.py
```

El pase solo permite un ensayo de base de datos en `127.0.0.1:3310/BALBU_TECH_TEST_LAB`. En modo laboratorio, la ruta de grants usa el socket local `$HOME/.local/share/balbutech-lab/run/mariadb.sock` y comprueba que corresponde al servidor en el directorio `$HOME/.local/share/balbutech-lab/data` escuchando en el puerto 3310; no intenta autenticar `root` por TCP.

Para esta instalación local, los scripts del laboratorio guardan el secreto de root en `credentials.env`. En la terminal protegida, cargalo sin imprimirlo:

```bash
set +x
set -a
. "$HOME/.local/share/balbutech-lab/credentials.env"
set +a
```

Con `DB_ADMIN_PASSWORD` ya disponible en el entorno protegido y el secreto de root cargado desde el archivo del laboratorio, ejecutá los selectores no secretos. El pase convierte ambos secretos en archivos temporales protegidos y borra esos archivos al terminar; no los pasa por `MYSQL_PWD` ni argv:

```bash
PASE_ENSAYO=1 DB_HOST=127.0.0.1 DB_PORT=3310 DB_NAME=BALBU_TECH_TEST_LAB GRANTS_VIA=clave \
  bash db/pase-promociones-venta.sh
```

No agregues contraseñas a esa línea. Si el lote ya está aplicado o quedó a medias, el pase se detiene: no borres ni restaures la base de laboratorio para forzar un ensayo.

Las pruebas funcionales existentes de T1/T1b/T3 también deben apuntar explícitamente solo a `BALBU_TECH_TEST_LAB`. Con `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_ADMIN_USER` y `DB_ADMIN_PASSWORD` ya configurados en el entorno protegido, ejecutá:

```bash
bash db/test-promociones-descuento.sh
bash db/test-venta-promocion.sh
```

Nunca corras esas pruebas contra `BALBU_TECH`.

## Qué revisa y aplica

| Orden | Archivo | Alcance |
|---|---|---|
| 1 | `db/migraciones/2027-01-08-promocion-descuento.sql` | Tipo/valor de descuento y rutinas V3 de promoción. |
| 2 | `db/migraciones/2027-01-09-venta-promocion.sql` | Descuento unitario y promoción guardada en la línea de venta. |
| 3 | `db/migraciones/2027-01-10-promos-venta-carrito.sql` | Selector de promociones aplicables en el carrito de contado. |
| 4 | `db/injectar-guardas.py` | Reinyecta guardas solo en las 17 rutinas del lote. El informe previo usa `--rutinas-futuras` para permitir que falten únicamente las seis rutinas que crean las migraciones; esa excepción no se permite con `--aplicar`. Sin `--solo-rutinas` conserva el alcance global usado por otros pases. |
| 5 | Los tres archivos `*-grants.sql` del lote | Otorga `EXECUTE` solo a las rutinas públicas nuevas, para `balbu_app@localhost` y `balbu_app@%`. En el laboratorio el pase adapta el nombre de esquema al destino de ensayo. |

Antes de escribir, el preflight exige conexión administrativa con `ALL PRIVILEGES` sobre la base, las dos cuentas `balbu_app` esperadas, cero turnos abiertos, dump de prueba disponible, estado completamente pendiente y confirmación de app cerrada. El pase entrega explícitamente a `injectar-guardas.py` la lista de las 17 rutinas T1–T3; rutinas no incluidas quedan fuera aunque no tengan guarda. En el informe previo, se permiten ausentes solo las seis rutinas que crean estas migraciones; cualquier otra faltante detiene el pase. Después de migrar, la aplicación no usa esa excepción y exige las 17 rutinas. El inyector mantiene su comportamiento global cuando otros pases no especifican `--solo-rutinas`. Cualquier estado parcial o ya aplicado detiene el pase sin ejecutar migraciones.

Después de respaldar la base completa en un directorio privado (`umask 077`, permisos `0700`), aplica los archivos en el orden mostrado y verifica estructura, mapa de permisos, guardas, los ocho grants públicos esperados, cantidad de promociones y huella agregada de las líneas de venta (cantidad e importes). El respaldo y los logs quedan en el directorio privado `~/pase-promociones-venta-<fecha>-<pid>/`.

## Si algo falla

- **Antes de iniciar migraciones:** no se cambió la base; corregí el preflight antes de decidir otro intento.
- **Después de iniciar una migración:** la base puede quedar parcial. La app debe seguir cerrada. No repitas el pase, no ejecutes rollbacks y no hagas `DROP DATABASE` automáticamente. Conservá el respaldo y todos los logs para que el dueño evalúe la recuperación.
- **Si falla un archivo de grants:** puede haber grants parciales; no vuelvas a ejecutar el pase completo. Conservá el respaldo y el log para revisar el estado exacto.

El pase no ofrece un Plan B destructivo ni autoriza restauraciones. Una recuperación o reversión es una decisión separada del dueño.
