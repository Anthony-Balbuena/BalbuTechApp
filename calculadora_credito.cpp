#include "calculadora_credito.h"

#include <cmath>
#include <cstdio>

// Reglas y supuestos: ver calculadora_credito.h y odd/tasks/credito-cuotas.md.

namespace {

// Mayor monto que entra en DECIMAL(12,2): 9,999,999,999.99.
constexpr Centavos MAXIMO_DECIMAL_12_2 = 999'999'999'999LL;

// Divide redondeando half-up (las mitades se alejan de cero). Solo se llama
// con num >= 0 y den > 0.
__int128 dividirRedondeado(__int128 num, __int128 den)
{
    return (num * 2 + den) / (den * 2);
}

int periodosPorAnio(Frecuencia f)
{
    return f == Frecuencia::Mensual ? 12 : 24;
}

bool fechaValida(const Fecha &f)
{
    return f.anio >= 1 && f.anio <= 9999 && f.mes >= 1 && f.mes <= 12 &&
           f.dia >= 1 && f.dia <= diasDelMes(f.anio, f.mes);
}

// Interes de un periodo: saldo * tasaAnual / (100 % * periodos), half-up.
// El producto va en 128 bits: 1e12 centavos * 1e8 micro-% no entra en 64.
Centavos interesDelPeriodo(Centavos saldo, TasaMicro tasaAnual, int periodos)
{
    const __int128 den = static_cast<__int128>(100) * TASA_UNIDAD * periodos;
    return static_cast<Centavos>(
        dividirRedondeado(static_cast<__int128>(saldo) * tasaAnual, den));
}

ResultadoCuotas error(const std::string &mensaje)
{
    return {false, mensaje, {}};
}

bool enRango(long long valor, long long min, const std::optional<long long> &max)
{
    return valor >= min && (!max || valor < *max);
}

} // namespace

bool operator==(const Fecha &a, const Fecha &b)
{
    return a.anio == b.anio && a.mes == b.mes && a.dia == b.dia;
}

bool esBisiesto(int anio)
{
    return (anio % 4 == 0 && anio % 100 != 0) || anio % 400 == 0;
}

int diasDelMes(int anio, int mes)
{
    static const int dias[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (mes < 1 || mes > 12)
        return 0;
    return (mes == 2 && esBisiesto(anio)) ? 29 : dias[mes - 1];
}

std::string formatearFecha(const Fecha &f)
{
    if (!fechaValida(f))
        return "";
    char buf[16];
    std::snprintf(buf, sizeof buf, "%04d-%02d-%02d", f.anio, f.mes, f.dia);
    return buf;
}

int cantidadCuotas(int plazoMeses, Frecuencia f)
{
    if (f == Frecuencia::Mensual)
        return plazoMeses;
    if (f == Frecuencia::Quincenal)
        return plazoMeses * 2;
    return 0; // valor fuera del enum (dato corrupto o cast): no hay cuotas
}

std::string cuotasJson(const std::vector<Cuota> &cuotas)
{
    std::string out = "[";
    for (size_t i = 0; i < cuotas.size(); ++i) {
        const Cuota &c = cuotas[i];
        if (i > 0)
            out += ",";
        out += "{\"numero\":" + std::to_string(c.numero) +
               ",\"vencimiento\":\"" + formatearFecha(c.vencimiento) +
               "\",\"capital\":\"" + formatearMonto(c.capital) +
               "\",\"interes\":\"" + formatearMonto(c.interes) + "\"}";
    }
    return out + "]";
}

std::vector<Fecha> calcularVencimientos(const Fecha &venta, int cantidad,
                                        Frecuencia f, int diaPago)
{
    std::vector<Fecha> res;
    if (cantidad <= 0 || !fechaValida(venta) || diaPago < 0 || diaPago > 31)
        return res;
    res.reserve(cantidad);

    if (diaPago != 0 && f == Frecuencia::Mensual) {
        // La primera fecha elegida debe ser al menos venta + 15 dias.
        Fecha minimo = venta;
        minimo.dia += 15;
        if (minimo.dia > diasDelMes(minimo.anio, minimo.mes)) {
            minimo.dia -= diasDelMes(minimo.anio, minimo.mes);
            if (++minimo.mes > 12) { minimo.mes = 1; ++minimo.anio; }
        }
        int anio = minimo.anio;
        int mes = minimo.mes;
        int dia = diaPago < diasDelMes(anio, mes) ? diaPago : diasDelMes(anio, mes);
        if (dia < minimo.dia && ++mes > 12) { mes = 1; ++anio; }
        while (static_cast<int>(res.size()) < cantidad) {
            const int ultimo = diasDelMes(anio, mes);
            res.push_back({anio, mes, diaPago < ultimo ? diaPago : ultimo});
            if (++mes > 12) { mes = 1; ++anio; }
        }
        return res;
    }

    if (f == Frecuencia::Mensual) {
        // Se ancla al dia de la venta: 31/01 -> 28/02 -> 31/03, no 28/03.
        for (int k = 1; k <= cantidad; ++k) {
            const int total = venta.mes - 1 + k;
            const int anio = venta.anio + total / 12;
            const int mes = total % 12 + 1;
            const int ultimo = diasDelMes(anio, mes);
            res.push_back({anio, mes, venta.dia < ultimo ? venta.dia : ultimo});
        }
        return res;
    }

    // Quincenal: dias 15 y fin de mes, estrictamente despues de la venta.
    int anio = venta.anio;
    int mes = venta.mes;
    bool tocaQuince = venta.dia < 15;
    if (diaPago != 0) {
        tocaQuince = true;
        if (++mes > 12) { mes = 1; ++anio; }
    } else if (!tocaQuince && venta.dia == diasDelMes(anio, mes)) {
        // Vendido el ultimo dia: el proximo es el 15 del mes siguiente.
        tocaQuince = true;
        if (++mes > 12) { mes = 1; ++anio; }
    }
    while (static_cast<int>(res.size()) < cantidad) {
        if (tocaQuince) {
            res.push_back({anio, mes, 15});
        } else {
            res.push_back({anio, mes, diasDelMes(anio, mes)});
            if (++mes > 12) { mes = 1; ++anio; }
        }
        tocaQuince = !tocaQuince;
    }
    return res;
}

ResultadoCuotas calcularCuotas(const CondicionesCredito &c)
{
    if (c.capital <= 0)
        return error("El monto a financiar debe ser mayor que cero.");
    if (c.capital > MAXIMO_DECIMAL_12_2)
        return error("El monto a financiar supera el maximo permitido.");
    if (c.plazoMeses < 1 || c.plazoMeses > 600)
        return error("El plazo debe estar entre 1 y 600 meses.");
    if (c.tasaAnual < 0 || c.tasaAnual > 1000 * TASA_UNIDAD)
        return error("La tasa anual debe estar entre 0% y 1000%.");
    if (!fechaValida(c.fechaVenta))
        return error("La fecha de venta no es valida.");
    if (c.diaPago < 0 || c.diaPago > 31)
        return error("El dia de pago debe estar entre 1 y 31.");
    if (c.frecuencia != Frecuencia::Mensual && c.frecuencia != Frecuencia::Quincenal)
        return error("La frecuencia debe ser mensual o quincenal.");

    const int n = cantidadCuotas(c.plazoMeses, c.frecuencia);
    const int periodos = periodosPorAnio(c.frecuencia);
    const std::vector<Fecha> venc =
        calcularVencimientos(c.fechaVenta, n, c.frecuencia, c.diaPago);
    if (static_cast<int>(venc.size()) != n || venc.back().anio > 9999)
        return error("El plazo termina despues del anio 9999.");

    // Cuota fija (todas menos la ultima). Sin interes: capital / n half-up.
    // Con interes: formula amortizada en long double, redondeada al centavo;
    // de ahi en adelante todo es aritmetica entera.
    Centavos cuotaFija;
    if (c.tasaAnual == 0) {
        cuotaFija = static_cast<Centavos>(dividirRedondeado(c.capital, n));
    } else {
        const long double r = static_cast<long double>(c.tasaAnual) /
                              (100.0L * TASA_UNIDAD * periodos);
        const long double cuota =
            c.capital * r / (1.0L - std::pow(1.0L + r, -static_cast<long double>(n)));
        cuotaFija = static_cast<Centavos>(std::floor(cuota + 0.5L));
    }

    ResultadoCuotas res{true, "", {}};
    res.cuotas.reserve(n);
    Centavos saldo = c.capital;
    for (int k = 1; k <= n; ++k) {
        const Centavos interes = interesDelPeriodo(saldo, c.tasaAnual, periodos);
        // La ultima cuota liquida el saldo exacto: ahi cae el redondeo.
        const Centavos capital = (k == n) ? saldo : cuotaFija - interes;
        if (capital <= 0 || capital > saldo)
            return error("El monto a financiar es demasiado chico para esa "
                         "cantidad de cuotas.");
        saldo -= capital;
        res.cuotas.push_back({k, venc[k - 1], capital, interes});
    }
    return res;
}

ResultadoTasa seleccionarTasa(const std::vector<FilaTasa> &matriz,
                              int plazoMeses, Centavos inicial,
                              Centavos precioTotal)
{
    const ResultadoTasa noFinanciable{EstadoTasa::NoFinanciable, std::nullopt};
    if (plazoMeses < 1 || precioTotal <= 0 || inicial < 0 || inicial > precioTotal)
        return noFinanciable;

    std::optional<FilaTasa> elegida;
    for (const FilaTasa &f : matriz) {
        const std::optional<long long> plazoMax =
            f.plazoMaxMeses ? std::optional<long long>(*f.plazoMaxMeses) : std::nullopt;
        if (!enRango(plazoMeses, f.plazoMinMeses, plazoMax))
            continue;

        // inicial / precio >= min/10000  <=>  inicial*10000 >= min*precio.
        // Exacto en 128 bits: no se redondea el porcentaje.
        const __int128 inicial10k = static_cast<__int128>(inicial) * 10000;
        if (inicial10k < static_cast<__int128>(f.inicialMin) * precioTotal)
            continue;
        if (f.inicialMax &&
            inicial10k >= static_cast<__int128>(*f.inicialMax) * precioTotal)
            continue;

        if (elegida)
            return {EstadoTasa::Ambigua, std::nullopt};
        elegida = f;
    }
    if (!elegida)
        return noFinanciable;
    return {EstadoTasa::Encontrada, elegida};
}
