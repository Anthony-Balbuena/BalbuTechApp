#ifndef CALCULADORA_CREDITO_H
#define CALCULADORA_CREDITO_H

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include "dinero.h"

// ---------------------------------------------------------------------------
// (16/12/2026) Calculadora de credito (ventas fiadas). Funciones puras: no
// tocan MySQL, ni la consola, ni Qt. La consola, el SP y la futura API usan el
// mismo calculo, y las pruebas lo corren sin base
// (db/test-calculadora-credito.sh).
//
// Reglas (odd/tasks/credito-cuotas.md, S3-S5 y S15):
//   - Sin interes: cuota = capital / n redondeada half-up al centavo; la
//     ultima cuota absorbe la diferencia.
//   - Con interes: cuota amortizada sobre saldo, P*r / (1 - (1+r)^-n). La
//     tasa es nominal anual; r = tasa/12 (mensual) o tasa/24 (quincenal). El
//     interes de cada periodo es saldo * r redondeado half-up al centavo; la
//     ultima cuota liquida el saldo exacto.
//   - Sin dia elegido: quincenal = 15 y fin de mes; mensual = dia de venta,
//     limitado al ultimo dia del mes. Con opcion: mensual usa el dia elegido
//     desde venta + 15 dias; quincenal comienza el 15 del mes siguiente.
//   - El plazo se mide en meses: 6 meses = 6 mensuales = 12 quincenales.
//   - La tasa sale de una matriz por plazo e inicial; la frecuencia no la
//     cambia. En los rangos, el inferior esta incluido y el superior no.
// ---------------------------------------------------------------------------

enum class Frecuencia { Mensual, Quincenal };

struct Fecha {
    int anio;
    int mes; // 1..12
    int dia; // 1..31
};

bool operator==(const Fecha &a, const Fecha &b);
bool esBisiesto(int anio);
int diasDelMes(int anio, int mes);
std::string formatearFecha(const Fecha &f); // "2026-12-31"; "" si no es valida

// Tasa nominal anual en millonesimas de punto porcentual, la misma precision
// que DECIMAL(9,6): 12.5 % = 12'500'000. Cero = sin interes.
using TasaMicro = std::int64_t;
constexpr TasaMicro TASA_UNIDAD = 1'000'000; // 1.000000 %

// Porcentaje en puntos basicos: 20 % = 2000, 100 % = 10000.
using PuntosBasicos = int;

struct CondicionesCredito {
    Centavos capital;       // monto a financiar (total - inicial), > 0
    int plazoMeses;         // >= 1
    Frecuencia frecuencia;
    TasaMicro tasaAnual;    // >= 0
    Fecha fechaVenta;
    int diaPago = 0; // 0 = calendario anterior; 1..31 = opcion elegida
};

struct Cuota {
    int numero;             // 1..n
    Fecha vencimiento;
    Centavos capital;
    Centavos interes;
    Centavos total() const { return capital + interes; }
};

struct ResultadoCuotas {
    bool ok;
    std::string error;      // vacio si ok
    std::vector<Cuota> cuotas;
};

// Cuotas por frecuencia: plazoMeses (mensual) o 2 * plazoMeses (quincenal).
int cantidadCuotas(int plazoMeses, Frecuencia f);

// Calendario: diaPago 0 conserva el calendario anterior; 1..31 activa la
// opcion elegida (en quincenal importa solo que este activa). Fuera de rango
// devuelve un vector vacio.
std::vector<Fecha> calcularVencimientos(const Fecha &venta, int cantidad,
                                        Frecuencia f, int diaPago = 0);

// Plan completo. Rechaza (ok = false) diaPago fuera de 0..31, capital <= 0, plazo < 1, tasa < 0,
// desbordes y cualquier plan con una cuota <= 0 (capital demasiado chico
// para tantas cuotas). Sum(capital de las cuotas) == capital siempre.
ResultadoCuotas calcularCuotas(const CondicionesCredito &c);

// (C3-B) JSON de cuotas para 45_SP_CREAR_FINANCIAMIENTO:
// [{"numero":1,"vencimiento":"2026-02-28","capital":"5.00","interes":"0.00"}]
std::string cuotasJson(const std::vector<Cuota> &cuotas);

// Una fila de la matriz de tasas. Rangos [min, max); max vacio = sin tope.
struct FilaTasa {
    int id;
    int plazoMinMeses;
    std::optional<int> plazoMaxMeses;
    PuntosBasicos inicialMin;
    std::optional<PuntosBasicos> inicialMax;
    TasaMicro tasaAnual;
};

enum class EstadoTasa { Encontrada, NoFinanciable, Ambigua };

struct ResultadoTasa {
    EstadoTasa estado;
    std::optional<FilaTasa> fila; // solo si Encontrada
};

// Busca la fila para un plazo y una inicial. El porcentaje de inicial se
// compara exacto (inicial / precioTotal, sin redondear). Sin fila =
// NoFinanciable; mas de una fila = Ambigua (matriz mal cargada: no se adivina).
// precioTotal <= 0, inicial < 0, inicial > precioTotal o plazo < 1 =
// NoFinanciable.
ResultadoTasa seleccionarTasa(const std::vector<FilaTasa> &matriz,
                              int plazoMeses, Centavos inicial,
                              Centavos precioTotal);

#endif
