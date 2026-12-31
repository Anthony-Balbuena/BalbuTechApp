# Pase de promociones de crédito por marca — estado y límites

**Estado reportado por el dueño (2026-12-31):** aplicó en `BALBU_TECH` las migraciones
`2027-01-04-promociones-marca.sql`, `2027-01-05-cotizacion-promocion-por-linea.sql`,
`2027-01-06-condiciones-previas-credito.sql` y `2027-01-07-tasa-promo-usada.sql`, junto
con los grants separados autorizados para las rutinas nuevas de detalle y vista previa.
Las verificaciones de rutina/permisos dieron 1; la migración T6 de tasas verificó rutina
1 y alta sin el guardia 1. También probó manualmente la app: promoción por marca,
condiciones previas y alta de tasa #2 (18 %) en promoción activa/usada.

Esto registra lo que informó y mostró el dueño; no prueba una restauración del respaldo,
no sustituye pruebas automatizadas aisladas y no autoriza conectar otras bases. El pase
`db/pase-promociones-credito.sh` no sustituye las migraciones de marca; esta guía tampoco
es un comando para volver a aplicarlas.

## Preparación de socket local (no validada)

`PASE_SOCKET=SI` selecciona sudo no interactivo y el socket fijo
`/run/mysqld/mysqld.sock`; sin esa opción se conserva TCP. Se exigen las guardas de
`BALBU_TECH`, `127.0.0.1:3306` y app cerrada antes de sudo. En modo socket, los clientes
se conectan solo a `/run/mysqld/mysqld.sock`; `ss` debe identificar el mismo PID de
`mariadbd` en ese socket y en los listeners TCP del puerto 3306. Puede aceptar listeners
wildcard observados (`0.0.0.0:3306`, `[::]:3306`) como evidencia de identidad del proceso,
pero **no** demuestra aislamiento de red ni control de firewall. La salida de `SHOW GRANTS`
se acepta solo si todas sus líneas son filas `GRANT` no vacías; no se guarda ni muestra el
texto. `/proc` debe conservar el tiempo de inicio
del proceso. Cualquier evidencia ausente, contradictoria o ambigua detiene el pase.
Es evidencia operativa puntual, no un bloqueo: puede haber cambios entre la comprobación
y la conexión (TOCTOU), o tras reinicio. El modo automatizado del script de pase no se usó para aplicar las migraciones; el dueño
aplicó los archivos SQL directamente desde su terminal. Eso no acredita el respaldo ni
una restauración, y no verifica el comportamiento de esta ruta automatizada.

## Rutinas y permisos

La migración forward usa `CREATE OR REPLACE PROCEDURE`: la [documentación de MariaDB](https://mariadb.com/docs/server/server-usage/stored-routines/stored-procedures/create-procedure)
indica que conserva los permisos existentes específicos de la rutina, a diferencia de
`DROP` seguido de `CREATE`. Esta retención no se ha verificado en vivo en `BALBU_TECH`.
Las rutinas nuevas necesitan grants explícitos revisados para las cuentas de la app por
separado; este cambio no los concede ni autoriza aplicarlos. Tampoco acredita que el
pase esté listo o que se haya validado su recuperación.

## Si un futuro pase se detiene

Antes de que empiecen los cambios no hay nada que restaurar. Después de que empiecen,
**no repitas automáticamente el pase ni ejecutes un rollback no verificado**. Mantén
la app cerrada, conserva el respaldo, el archivo de permisos y el log, y entrega esa
evidencia al dueño para decidir una recuperación autorizada por separado. Esta parada
no es una restauración y no demuestra que la base esté recuperada.

El rollback de marca se probó en laboratorio en dos situaciones concretas: rechazó la
vuelta atrás cuando había una promoción por marca y se ejecutó en un estado limpio sin
promociones por marca. Si hay promociones por marca, se niega a revertir; no borres ni
modifiques promociones para eludir esa protección. Esos resultados **no prueban** que
el rollback repare una migración interrumpida a mitad de camino. Recrear o restaurar una
base tampoco está verificado como recuperación de este pase; una operación de ese tipo
requiere una decisión y autorización separadas. Ante una restricción de restauración o
borrado, detente y no la eludas.

## Prueba offline de la guarda inicial

Desde la raíz del proyecto:

```bash
python3 db/test-pase-promociones-marca-offline.py
```

La prueba usa clientes simulados; no se conecta a MariaDB. Comprueba que se rechazan
destinos distintos de `BALBU_TECH:3306` y que se exige confirmar el cierre de la app
antes de invocar un cliente. En el destino permitido, el script consulta la identidad
y algunos prerrequisitos de esquema en modo de solo lectura. Después intenta guardar un
respaldo local y capturar datos de crédito, y se detiene: todavía no ejecuta la migración.
El script informa el directorio de evidencia al crearlo, incluso si luego falla el respaldo.
Las capturas son lecturas independientes: no garantizan consistencia entre sí ni con el
respaldo, y todavía no se comparan con datos posteriores. Si los metadatos muestran
`ID_MARCA`, se captura también esa asociación. El preflight exige que `SHOW CREATE TABLE`
tenga éxito y consulta metadatos en la misma sesión, sin guardar ni mostrar el DDL. Acepta
solo el esquema pre-marca con CHECK anterior reconocido y sin columna ni FK de marca, o
el esquema de marca con el CHECK agrupado y las restricciones verificadas; una
expresión que deje `<= 1` aplicado solo al término de marca se rechaza. Estados
ambiguos se rechazan. Es
una clasificación práctica de esa sesión, no una prueba atómica: cerrar la app reduce,
pero no elimina, cambios concurrentes de privilegios o esquema entre consultas y otras
conexiones. Tampoco acredita que el esquema esté listo para migrar. La semántica SQL y
la visibilidad reales no están verificadas por la prueba simulada. El script también intenta enumerar únicamente
`User` y `Host` de `balbu_app` en `mysql.user`, según la excepción autorizada. Para esas
cuentas calcula huellas diagnósticas de `SHOW GRANTS` sin guardar ni mostrar la salida
completa; solo abre el archivo cuando todas las cuentas devuelven filas `GRANT`
válidas, sin dejar un conjunto parcial por una respuesta posterior inválida. Si falla la
escritura al archivo, el proceso se detiene y el artefacto debe tratarse como incompleto.
Las huellas no respaldan permisos ni prueban que se puedan restaurar. La prueba
no verifica una conexión real, que el respaldo se pueda restaurar, la migración ni una
restauración. Los permisos siguen pendientes.

## Grants mínimos de las rutinas nuevas

La migración cambia las rutinas existentes a `CREATE OR REPLACE PROCEDURE`; MariaDB
documenta que esa forma conserva los privilegios actuales de la rutina, a diferencia
de `DROP` + `CREATE`. Esto no se ha verificado en vivo en el servidor del dueño.

El dueño confirmó que aplicó los seis `GRANT EXECUTE` de
`2027-01-04-promociones-marca-grants.sql` y los grants separados de las rutinas nuevas
de detalle y vista previa. La migración `2027-01-07-tasa-promo-usada.sql` usa
`CREATE OR REPLACE`, sin grants nuevos; la consulta del dueño verificó la rutina, no la
retención efectiva de permisos. No se usó `db/aplicar-grants.sh`, que tiene alcance más
amplio. No repetir grants ni migraciones a ciegas.

## Pendiente antes de entregar

El dueño confirmó el pase y las pruebas manuales de la app. La restauración del respaldo
no se ensayó; la suite automatizada de base de datos no se ejecutó contra `BALBU_TECH` y
debe permanecer limitada a bases de prueba. Si una futura migración falla parcialmente,
no repetirla ni ejecutar rollback a ciegas: detenerse y revisar el estado antes de acordar
una reparación.

## Ajuste T6: agregar tasa a promoción activa/usada

Después de completar el pase base, el dueño puede aplicar `db/migraciones/2027-01-07-tasa-promo-usada.sql` para permitir únicamente agregar una tasa nueva no solapada a una promoción activa o usada. El rango afecta futuras cotizaciones; contratos existentes conservan los valores guardados. No se habilitan editar o borrar tasas existentes ni editar/borrar datos de una promoción usada. El rollback correspondiente restaura la rutina anterior y vuelve a bloquear esas altas. Esta migración no se ha ejecutado ni verificado en MariaDB; no conectes a BALBU_TECH para pruebas automatizadas.
