#ifndef CREDITO_POS_H
#define CREDITO_POS_H

#include <string>
#include <vector>

#include "dinero.h"

// ---------------------------------------------------------------------------
// (16/12/2026) Venta fiada en el POS (credito C3-B; odd credito-cuotas, S2,
// S5, S10, S11, S18, S19). La usa ventaRapida (ventas.cpp) cuando el vendedor
// tiene CREDITO_VENDER y responde "f" en "Cerrar venta?".
//
// Tres pasos, para no esperar teclado con una transaccion abierta:
//   1. prepararFiado: TODO lo interactivo, ANTES de abrir la transaccion:
//      cliente (y su cedula si le falta), inicial, plazo, frecuencia,
//      cotizacion de la base, simulacion de cuotas (calculadora_credito),
//      clave del supervisor si hace falta, metodo de pago y confirmacion.
//   2. registrarFiado: DENTRO de la transaccion del cierre (despues de las
//      lineas): verifica el total, registra la inicial y crea el contrato.
//      Si devuelve false, el cierre revierte todo (S11).
//   3. confirmarFiado: despues del commit, limpia la clave de idempotencia del
//      pago inicial y muestra el resumen.
// ---------------------------------------------------------------------------

struct LineaFiado {
    int idProducto = 0;
    std::string nombre;
    Centavos monto = 0; // total de la linea con descuento e ITBIS
};

struct PlanFiado {
    int idCliente = 0;
    Centavos precio = 0;
    Centavos inicial = 0;
    int plazoMeses = 0;
    std::string frecuencia;     // "MENSUAL" | "QUINCENAL"
    std::string tasa;           // tal como la cotizo la base ("12.375000")
    std::string cuotasJson;     // calendario de calculadora_credito
    std::string autorizacion;   // token del supervisor ("" si no hizo falta)
    int idMetodoPago = 0;       // 0 si la inicial es 0
    std::string identidadPago;  // para la clave de idempotencia de la inicial
    int idFinanciamiento = 0;   // lo completa registrarFiado
};

// Cotizacion independiente: el perfil se carga antes del carrito; no cierra venta.
bool seleccionarClienteCredito(int &idCliente);
void cotizarFinanciamiento(const std::vector<LineaFiado> &lineas, int idCliente);

// Devuelve false si el vendedor cancela o la venta no es financiable.
bool prepararFiado(const std::vector<LineaFiado> &lineas, PlanFiado &plan);

// Corre dentro de la transaccion del cierre. false = revertir todo.
bool registrarFiado(int idVenta, int idEmpleado, PlanFiado &plan);

// Despues del commit.
void confirmarFiado(int idVenta, const PlanFiado &plan);

// (T4b) Lista los metodos de pago y pide el ID. false si no hay ninguno o se cancela.
// La usan la inicial del fiado y el cobro de cuotas (credito_cobro.cpp).
bool elegirMetodoPago(int &idMetodo, const std::string &mensaje = "ID metodo para la inicial: ");

#endif
