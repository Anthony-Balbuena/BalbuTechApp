# Pase a producción de BALBU_TECH (una página)

Migra la base real a la versión de `main` (crédito, caja y formularios).
El script se detiene ante el primer error, deja un log y guarda un respaldo.
Corre **en esta PC, con la app cerrada, fuera de horario**.

## Antes (hacer todo esto primero)

1. Cierra la caja en todas las PC (Caja > Cerrar caja). Ningún turno debe quedar abierto.
2. Cierra la app en **todas** las PC.
3. Ten a mano la contraseña de `balbu_admin` y tu contraseña de Linux (para `sudo`).
4. Trae `main` actualizado (el script y esta guía deben estar ya en `main`):

```
cd ~/Desktop/BalbuTechApp
```

```
git pull
```

## Correr el pase

```
bash db/archivo/pases/pase-produccion.sh
```

Las 19 migraciones se aplican en el orden en que se escribieron (no por nombre de archivo): la lista está en el script. Si el script dice que hay una migración del rango 2026-12-16 a 2026-12-26 que no está en su lista, se detiene antes de cambiar nada.

El script te pide, en este orden:

- La contraseña de `balbu_admin` (no se muestra mientras la escribes).
- Tu contraseña de Linux para `sudo`, si la pide (antes del paso 4). Es el único uso de `sudo` además del plan B.
- Confirmar con `SI` que la app está cerrada en todas las PC.

Los permisos mínimos se aplican a **cada** cuenta `balbu_app` del servidor (por ejemplo `'%'` y `'localhost'`). Si no existe ninguna, el script se detiene antes de cambiar nada.

Si ves `PREFLIGHT OK`, empieza el cambio. Si ves `ERROR` antes de eso, **no se cambió nada**: corrige lo que dice y vuelve a correr.

Al final muestra los tiempos de cada paso. El log completo queda en la carpeta `~/pase-produccion-*` del pase (la más reciente: `ls -td ~/pase-produccion-*`), archivo `pase.log`.

## Después (obligatorio)

1. **Instala ahora la app nueva** (compilada desde `main`) en cada PC.
2. Prueba de humo (5 minutos), con tu usuario:
   - Entra con tu usuario y contraseña.
   - Caja (turnos) > Abrir caja.
   - Ventas > Venta rápida: un producto, `Cerrar venta` s, `Pagar ahora` s, EFECTIVO, monto recibido mayor al total. Debe mostrar el vuelto.
   - Ventas > Cotizar financiamiento: un cliente con perfil, un producto, inicial y plazo. Si dice `NO HAY TASA`, es porque la base real aún no tiene promociones de crédito cargadas: no es un fallo del pase.
3. **Para vender hay que abrir la caja.** Sin turno abierto la app no inicia ninguna venta.

## Plan B (si algo falla después del respaldo)

Con el plan B **la app vieja debe seguir instalada**; no instales la nueva.

El script imprime tres comandos, uno por línea, sin números ni hora. Son los que tienes que copiar tal como salen, en este orden:

1. Vacía la base y la recrea (`sudo mariadb -e "DROP DATABASE ..."`).
2. Restaura la base desde el respaldo que guardó el script (`cat ... | sudo mariadb ... BALBU_TECH`).
3. Vuelve a poner los permisos de cada cuenta `balbu_app` (una por host) exactamente como estaban antes del pase (`cat ... | sudo mariadb`). El archivo lo guardó el script junto al respaldo.

Si no los ves en pantalla, están al final del log:

```
grep -h -E "^(sudo mariadb|cat )" ~/pase-produccion-*/pase.log | tail -n 3
```

Después de restaurar, abre la app vieja y confirma que ves las ventas de antes del pase.

El `sudo` solo se usa en el paso 4 (permisos, por socket de root) y en el plan B.
El paso 8 (`verificar-esquema`) es solo informativo: si marca diferencias o dice que no pudo correr, no detiene el pase. Puede decir que no pudo correr porque `balbu_admin` no tiene permiso CREATE para su base temporal; eso no es un fallo del pase.
