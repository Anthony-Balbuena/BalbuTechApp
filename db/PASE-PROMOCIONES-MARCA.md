# Pase de promociones de crédito por marca — preparación pendiente

**Todavía no hay un pase de marca listo para usar.** El pase anterior,
`db/pase-promociones-credito.sh`, aplica la migración del 3 de enero, no la de marca del
4 de enero. No lo uses como sustituto ni ejecutes la migración de marca por tu cuenta
siguiendo esta nota.

La migración de marca requiere que el pase anterior esté completo. Antes de cualquier
pase real hay que cerrar la caja y la app en todas las PC, comprobar los prerrequisitos,
respaldar la base y conservar los permisos de cada cuenta de la app. El dueño hace el
pase real. El dueño indicó que `BALBU_TECH` en `127.0.0.1:3306` es la única base de
trabajo y que sus datos son de prueba. No se deben usar otras bases. La consulta que
hizo el dueño no encontró la columna `ID_MARCA` ni las tres rutinas de marca buscadas;
todavía hay que comprobar los prerrequisitos y la visibilidad de los objetos. El pase
de marca y sus pruebas siguen pendientes: no ejecutar migraciones con esta nota.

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
y la conexión (TOCTOU), o tras reinicio. La ruta no se ha probado con MariaDB ni sudo
reales y no acredita el respaldo. La migración sigue incondicionalmente bloqueada.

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

El archivo `db/migraciones/2027-01-04-promociones-marca-grants.sql` contiene seis
concesiones `EXECUTE` solamente para las tres rutinas nuevas y las dos cuentas
`balbu_app` autorizadas. No lo ejecutes ahora: solo se puede aplicar después de que el
dueño ejecute la migración, se verifique el estado resultante y se coordine el pase. No
usa el helper general `db/aplicar-grants.sh`, que tiene alcance más amplio y consultas
fuera de la autorización actual. La prueba estructural no verifica permisos efectivos
en MariaDB.

## Pendiente antes de entregar

Faltan completar el pase de marca y sus pruebas, verificarlo sobre la única base
autorizada y decidir cómo recuperar fallos parciales. La prueba previa en laboratorio
de otras partes no sustituye esa verificación. Esta guía no acredita que se haya
completado ninguno de esos pasos.

## Ajuste T6: agregar tasa a promoción activa/usada

Después de completar el pase base, el dueño puede aplicar `db/migraciones/2027-01-07-tasa-promo-usada.sql` para permitir únicamente agregar una tasa nueva no solapada a una promoción activa o usada. El rango afecta futuras cotizaciones; contratos existentes conservan los valores guardados. No se habilitan editar o borrar tasas existentes ni editar/borrar datos de una promoción usada. El rollback correspondiente restaura la rutina anterior y vuelve a bloquear esas altas. Esta migración no se ha ejecutado ni verificado en MariaDB; no conectes a BALBU_TECH para pruebas automatizadas.
