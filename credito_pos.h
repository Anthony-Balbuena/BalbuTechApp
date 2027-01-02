#ifndef CREDITO_POS_H
#define CREDITO_POS_H

#include <string>
#include <vector>

#include "dinero.h"

// ---------------------------------------------------------------------------
// Venta fiada desde la cotizacion independiente (S11, S18, S19, S23).
//
// Tres pasos, para no esperar teclado con una transaccion abierta:
//   1. cotizarFinanciamiento: TODO lo interactivo, ANTES de abrir la transaccion:
//      cliente (y su cedula si le falta), inicial, plazo, frecuencia,
//      cotizacion de la base, simulacion de cuotas (calculadora_credito),
//      metodo de pago, monto recibido/vuelto, confirmacion y, si hace falta,
//      clave y motivo del gerente (despues de confirmar: cancelar no deja autorizacion).
//   2. registrarFiado: DENTRO de la transaccion del cierre (despues de las
//      lineas): verifica el total, registra la inicial y lo recibido, y crea el contrato.
//      Si devuelve false, el cierre revierte todo (S11).
//   3. confirmarFiado: despues del commit, limpia la clave de idempotencia del
//      pago inicial y muestra el resumen.
// ---------------------------------------------------------------------------

struct LineaFiado {
    int idProducto = 0;
    std::string nombre;
    Centavos monto = 0; // total de la linea con descuento e ITBIS
    int idPromocion = 0; // 0 = politica general
};

struct PlanFiado {
    int idCliente = 0;
    Centavos precio = 0;
    Centavos inicial = 0;
    Centavos montoRecibido = 0; // efectivo entregado; el pago registrado sigue siendo la inicial
    Centavos cambio = 0;
    int plazoMeses = 0;
    int diaPago = 0;            // 0 = calendario normal
    std::string frecuencia;     // "MENSUAL" | "QUINCENAL"
    std::string tasa;           // tal como la cotizo la base ("12.375000")
    std::string cuotasJson;     // calendario de calculadora_credito
    std::string autorizacion;   // token del supervisor ("" si no hizo falta)
    int idMetodoPago = 0;       // 0 si la inicial es 0
    std::string identidadPago;  // para la clave de idempotencia de la inicial
    int idFinanciamiento = 0;   // lo completa registrarFiado
};

// El perfil se carga antes del carrito; false si se cancela o no es financiable.
bool seleccionarClienteCredito(int &idCliente);
bool cotizarFinanciamiento(const std::vector<LineaFiado> &lineas, int idCliente, PlanFiado &plan);

// (T2, topes-credito S5) Opcion "Fijar tope de credito del cliente" (CREDITO_POLITICAS).
// Pide cliente, monto (Enter o 0 = quitar el tope manual) y motivo obligatorio; la base
// guarda el tope con el motivo y el empleado, o rechaza y no cambia nada.
void fijarTopeCreditoUI();

// Corre dentro de la transaccion del cierre. false = revertir todo.
bool registrarFiado(int idVenta, int idEmpleado, PlanFiado &plan);

// Despues del commit.
void confirmarFiado(int idVenta, const PlanFiado &plan);

// (T4b) Lista los metodos de pago y pide el ID. false si no hay ninguno o se cancela.
// La usan la inicial del fiado y el cobro de cuotas (credito_cobro.cpp).
bool elegirMetodoPago(int &idMetodo, const std::string &mensaje = "ID metodo para la inicial: ");

#endif
