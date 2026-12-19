


-- 43-VISTAS_REPORTES.sql
-- (20/10/2026) Vistas que cruzan tablas creadas en modulos posteriores.
--
-- Por que viven aca y no en su modulo original:
-- MariaDB valida las tablas referenciadas al crear una VIEW. Estas 5 leen
-- DETALLE_COMPRA / DEVOLUCION_COMPRA (modulo 19) y DEVOLUCIONES (modulo 26),
-- que se importan despues de los modulos donde estaban definidas (19,
-- 23 y 24). En una base existente nunca fallaban porque las tablas ya estaban;
-- en una reconstruccion desde cero el CREATE VIEW fallaba y el import seguia
-- con --force, dejando la base sin estas 5 vistas.
--
-- Este modulo corre al final (despues del 42), cuando ya existen todas las
-- tablas que necesitan. No cambiar el numero sin revisar el orden del import.

/*
VW_COMPRA_NETA (15/11/2026)
La base NUMERICA de una compra, en un solo lugar. Espejo de VW_VENTA_NETA
(ventas), que ya funcionaba asi.

POR QUE EXISTE: la formula del bruto (TOTAL + ITBIS de lineas - ITBIS
devuelto) estaba escrita a mano en mas de un lugar, y en DOS estilos
distintos: VISTA_COMPRA_CON_IVA la armaba con JOIN + SUM, y
VISTA_COMPRAS_PENDIENTES_PAGO con subconsultas correlacionadas, DOS veces
en la misma vista (en el SELECT y otra vez en el WHERE). Editar una copia
y no la otra desincronizaba el reporte contra el listado de pendientes,
en silencio.

SEMANTICA (la que ya tenia compras, no la de ventas): el TOTAL de la
compra ya viene neteado del subtotal devuelto, porque el trigger
TR_PROCESAR_DEVOLUCION_COMPRA (19) hace TOTAL = TOTAL - SUBTOTAL_DEVUELTO
al procesar la devolucion. Por eso aca NO se vuelve a restar el subtotal
devuelto: solo se nete el ITBIS. Restarlo de nuevo seria contar la
devolucion dos veces y desinflar lo que se le debe al proveedor.

No lleva el JOIN con PROVEEDORES a proposito: esta es la capa de numeros,
y el nombre lo agrega quien presenta (igual que VW_VENTA_NETA, que no
junta CLIENTES).
*/
CREATE OR REPLACE VIEW VW_COMPRA_NETA AS
SELECT
    C.ID_COMPRA,
    C.ID_PROVEEDOR,
    C.FECHA,
    C.ESTADO,
    C.TOTAL AS SUBTOTAL_ORIGINAL,
    IFNULL(D.ITBIS_ORIGINAL, 0) AS ITBIS_ORIGINAL,
    IFNULL(DV.ITBIS_REEMBOLSADO, 0) AS ITBIS_REEMBOLSADO,
    ROUND(IFNULL(D.ITBIS_ORIGINAL, 0) - IFNULL(DV.ITBIS_REEMBOLSADO, 0), 2) AS ITBIS_NETO,
    ROUND(C.TOTAL + IFNULL(D.ITBIS_ORIGINAL, 0) - IFNULL(DV.ITBIS_REEMBOLSADO, 0), 2) AS BRUTO_NETO,
    IFNULL(PG.PAGADO, 0) AS PAGADO,
    ROUND(C.TOTAL + IFNULL(D.ITBIS_ORIGINAL, 0) - IFNULL(DV.ITBIS_REEMBOLSADO, 0)
          - IFNULL(PG.PAGADO, 0), 2) AS SALDO
FROM COMPRAS C
LEFT JOIN (
    SELECT ID_COMPRA, SUM(MONTO_ITBIS) AS ITBIS_ORIGINAL
      FROM DETALLE_COMPRA GROUP BY ID_COMPRA
) D ON D.ID_COMPRA = C.ID_COMPRA
LEFT JOIN (
    SELECT DC.ID_COMPRA, SUM(DV.MONTO_ITBIS_DEVUELTO) AS ITBIS_REEMBOLSADO
      FROM DEVOLUCION_COMPRA DV
      JOIN DETALLE_COMPRA DC ON DC.ID_DETALLE_COMPRA = DV.ID_DETALLE_COMPRA
     WHERE DV.ESTADO = 'PROCESADA'
     GROUP BY DC.ID_COMPRA
) DV ON DV.ID_COMPRA = C.ID_COMPRA
LEFT JOIN (
    SELECT ID_COMPRA, SUM(MONTO) AS PAGADO
      FROM PAGOS_COMPRA GROUP BY ID_COMPRA
) PG ON PG.ID_COMPRA = C.ID_COMPRA;

/*
VISTA_COMPRA_CON_IVA (11/10/2026)
La compra con su ITBIS. (15/11/2026) Los numeros salen de VW_COMPRA_NETA:
aca solo se le pone el nombre del proveedor. Las columnas y el orden son
los mismos de antes.
*/
CREATE OR REPLACE VIEW VISTA_COMPRA_CON_IVA AS
SELECT N.ID_COMPRA, P.NOMBRE AS PROVEEDOR, N.FECHA, N.ESTADO,
       N.SUBTOTAL_ORIGINAL AS SUBTOTAL,
       N.ITBIS_NETO AS ITBIS,
       N.BRUTO_NETO AS TOTAL_CON_IVA
FROM VW_COMPRA_NETA N
JOIN PROVEEDORES P ON P.ID_PROVEEDOR = N.ID_PROVEEDOR;

/*
VISTA_COMPRAS_PENDIENTES_PAGO
Las compras que aun tienen dinero de por medio: cuanto se le paga al
proveedor y cuanto falta por pagar (SALDO a BRUTO, 13/10/2026). Si el saldo
sale negativo es dinero de mas a favor (compra devuelta ya pagada). Excluye
las CANCELADAS: esas nunca se pagaron.

(15/11/2026) La formula del SALDO se escribia DOS veces en esta misma vista
(en el SELECT y otra vez en el WHERE), con subconsultas. Ahora sale una sola
vez, de VW_COMPRA_NETA: el WHERE usa el mismo `SALDO` que el SELECT, asi que
no pueden divergir.
*/
CREATE OR REPLACE VIEW VISTA_COMPRAS_PENDIENTES_PAGO AS
SELECT N.ID_COMPRA, P.NOMBRE AS PROVEEDOR, N.FECHA,
       N.SUBTOTAL_ORIGINAL AS TOTAL, N.PAGADO, N.SALDO, N.ESTADO
FROM VW_COMPRA_NETA N
JOIN PROVEEDORES P ON P.ID_PROVEEDOR = N.ID_PROVEEDOR
WHERE N.ESTADO <> 'CANCELADA'
  AND N.SALDO <> 0
ORDER BY N.FECHA DESC;

/*
VISTA_VENTA_CON_IVA (11/10/2026)
La venta con su ITBIS: SUBTOTAL (TOTAL) + ITBIS de lineas - ITBIS reembolsado
(solo APROBADA/REEMBOLSADA mueven dinero) = TOTAL final (bruto). El TOTAL no se
toca para no romper cobros ni candados.
*/
CREATE OR REPLACE VIEW VISTA_VENTA_CON_IVA AS
SELECT V.ID_VENTA, C.NOMBRE AS CLIENTE, V.FECHA, V.ESTADO,
       V.TOTAL AS SUBTOTAL,
       ROUND(IFNULL(D.ITBIS_LINEAS, 0) - IFNULL(DV.ITBIS_DEVUELTO, 0), 2) AS ITBIS,
       ROUND(V.TOTAL + IFNULL(D.ITBIS_LINEAS, 0) - IFNULL(DV.ITBIS_DEVUELTO, 0), 2) AS TOTAL_CON_IVA
FROM VENTAS V
JOIN CLIENTES C ON C.ID_CLIENTE = V.ID_CLIENTE
LEFT JOIN (
    SELECT ID_VENTA, SUM(MONTO_ITBIS) AS ITBIS_LINEAS
      FROM DETALLES_VENTA GROUP BY ID_VENTA
) D ON D.ID_VENTA = V.ID_VENTA
LEFT JOIN (
    SELECT DV2.ID_VENTA, SUM(DV.MONTO_ITBIS_REEMBOLSADO) AS ITBIS_DEVUELTO
      FROM DEVOLUCIONES DV
      JOIN DETALLES_VENTA DV2 ON DV2.ID_DETALLE_VENTA = DV.ID_DETALLE_VENTA
     WHERE DV.ESTADO IN ('APROBADA', 'REEMBOLSADA')
     GROUP BY DV2.ID_VENTA
) DV ON DV.ID_VENTA = V.ID_VENTA;

/*
VW_VENTA_NETA (29/10/2026)
El neto de una venta despues de sus devoluciones APROBADAS o REEMBOLSADAS.
VENTAS.TOTAL es el subtotal original y no se toca: la historia no se
reescribe. Esta vista es la unica definicion del BRUTO neto; la usan los
reportes, el cierre de caja y los topes de pago.
*/
CREATE OR REPLACE VIEW VW_VENTA_NETA AS
SELECT
    V.ID_VENTA,
    V.ID_CLIENTE,
    V.FECHA,
    V.ESTADO,
    V.TOTAL AS SUBTOTAL_ORIGINAL,
    IFNULL(D.ITBIS, 0) AS ITBIS_ORIGINAL,
    IFNULL(DV.SUBTOTAL_DEV, 0) AS SUBTOTAL_REEMBOLSADO,
    IFNULL(DV.ITBIS_DEV, 0) AS ITBIS_REEMBOLSADO,
    ROUND(V.TOTAL - IFNULL(DV.SUBTOTAL_DEV, 0), 2) AS SUBTOTAL_NETO,
    ROUND(IFNULL(D.ITBIS, 0) - IFNULL(DV.ITBIS_DEV, 0), 2) AS ITBIS_NETO,
    ROUND(V.TOTAL - IFNULL(DV.SUBTOTAL_DEV, 0)
          + IFNULL(D.ITBIS, 0) - IFNULL(DV.ITBIS_DEV, 0), 2) AS BRUTO_NETO,
    IFNULL(PG.PAGADO, 0) AS PAGADO,
    ROUND(V.TOTAL - IFNULL(DV.SUBTOTAL_DEV, 0)
          + IFNULL(D.ITBIS, 0) - IFNULL(DV.ITBIS_DEV, 0)
          - IFNULL(PG.PAGADO, 0), 2) AS SALDO
FROM VENTAS V
LEFT JOIN (
    SELECT ID_VENTA, SUM(MONTO_ITBIS) AS ITBIS
      FROM DETALLES_VENTA GROUP BY ID_VENTA
) D ON D.ID_VENTA = V.ID_VENTA
LEFT JOIN (
    SELECT DD.ID_VENTA,
           SUM(DV2.SUBTOTAL_REEMBOLSADO) AS SUBTOTAL_DEV,
           SUM(DV2.MONTO_ITBIS_REEMBOLSADO) AS ITBIS_DEV
      FROM DEVOLUCIONES DV2
      JOIN DETALLES_VENTA DD ON DD.ID_DETALLE_VENTA = DV2.ID_DETALLE_VENTA
     WHERE DV2.ESTADO IN ('APROBADA', 'REEMBOLSADA')
     GROUP BY DD.ID_VENTA
) DV ON DV.ID_VENTA = V.ID_VENTA
LEFT JOIN (
    SELECT ID_VENTA, SUM(MONTO) AS PAGADO
      FROM PAGOS WHERE ESTADO = 'ACTIVO' GROUP BY ID_VENTA
) PG ON PG.ID_VENTA = V.ID_VENTA;

/*
VISTA_VENTAS_PENDIENTES_PAGO
Cuanto le falta por cobrar cada venta, sobre el BRUTO neto de
VW_VENTA_NETA (subtotal e ITBIS menos lo reembolsado). Se excluyen las
ventas CANCELADAS y DEVUELTAS y las que ya estan saldadas. Una devolucion
parcial puede dejar el saldo en negativo (a favor del cliente): esas filas
no son deuda y no se listan aca.

(15/11/2026) Trae tambien FECHA y HORAS_ABIERTA (horas desde que se abrio)
para que «Cobrar venta en proceso» pueda marcar en rojo las que pasaron el
plazo de cobro. Se calcula con NOW(), asi que es la antiguedad al momento
de la consulta, no un valor guardado.

(16/12/2026) El modulo 45 (CREDITO) la redefine para dejar afuera las ventas
con un contrato de credito vivo; la version final de la base es la de alla.
*/
CREATE OR REPLACE VIEW VISTA_VENTAS_PENDIENTES_PAGO AS
SELECT
    N.ID_VENTA,
    N.ID_CLIENTE,
    N.ESTADO,
    N.SUBTOTAL_ORIGINAL AS TOTAL,
    N.PAGADO,
    N.SALDO,
    N.FECHA,
    TIMESTAMPDIFF(HOUR, N.FECHA, NOW()) AS HORAS_ABIERTA
FROM VW_VENTA_NETA N
WHERE N.ESTADO NOT IN ('CANCELADA', 'DEVUELTA')
  AND N.SALDO > 0;

/*
VW_REPORTE_VENTAS
Resumen consolidado: UNA fila por venta con el empleado que la atendio,
el cliente, el subtotal original, lo cobrado y el saldo neto de
VW_VENTA_NETA. Para CANCELADA y DEVUELTA el saldo se muestra en 0: ya no
se les cobra. Quien solo quiera lo cobrable usa VISTA_VENTAS_PENDIENTES_PAGO.
*/
CREATE OR REPLACE VIEW VW_REPORTE_VENTAS AS
SELECT
    N.ID_VENTA,
    N.FECHA,
    N.ESTADO,
    E.NOMBRE AS EMPLEADO,
    C.NOMBRE AS CLIENTE,
    V.FACTURA,
    N.SUBTOTAL_ORIGINAL AS TOTAL,
    N.PAGADO,
    CASE WHEN N.ESTADO IN ('CANCELADA', 'DEVUELTA') THEN 0
         ELSE N.SALDO END AS SALDO
FROM VW_VENTA_NETA N
JOIN VENTAS V ON V.ID_VENTA = N.ID_VENTA
JOIN EMPLEADOS E ON E.ID_EMPLEADO = V.ID_EMPLEADO
JOIN CLIENTES  C ON C.ID_CLIENTE  = V.ID_CLIENTE;

