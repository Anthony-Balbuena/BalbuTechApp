#ifndef CREDITO_COBRO_H
#define CREDITO_COBRO_H

// ---------------------------------------------------------------------------
// (20/12/2026) Pantallas de abonos de credito en Ventas (odd credito-cuotas,
// T4b: S12, S13, S22). Las opciones del submenu de Ventas las llaman:
//
//   Cobrar cuota (credito)  CREDITO_COBRAR   cliente -> contrato -> cuotas ->
//                                            monto (Enter = proxima cuota,
//                                            t = cancelacion) -> metodo ->
//                                            confirmar -> 45_SP_REGISTRAR_ABONO
//                                            -> recibo en pantalla y archivo.
//   Reimprimir recibo       CREDITO_COBRAR o CREDITO_VER: rearma el recibo desde
//                                            la base (foto del cobro); un abono
//                                            anulado sale marcado ANULADO.
//   Reversar abono          CREDITO_REVERSAR motivo obligatorio, solo abonos de
//                                            un turno todavia ABIERTO; llama a
//                                            45_SP_REVERSAR_ABONO.
//
// Los recibos van a recibos/REC-<ID_PAGO>.txt (UTF-8, carpeta relativa al
// directorio de trabajo, ignorada por git). Un replay de la misma clave devuelve
// el mismo pago y por eso el mismo contenido.
// ---------------------------------------------------------------------------

void cobrarCuotaUI();
void reimprimirReciboUI();
void reversarAbonoUI();

#endif
