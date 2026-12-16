#ifndef DINERO_H
#define DINERO_H

#include <cstdint>
#include <string>

// ---------------------------------------------------------------------------
// (16/12/2026) Dinero exacto para el modulo de credito.
//
// Por que existe: el resto de la app pasa montos como double. Para cuotas eso
// no sirve: 40,000 / 6 tiene que cerrar al centavo (cinco de 6,666.67 y una de
// 6,666.65) y un double acumula error. Aca un monto es un entero de centavos.
//
// Solo lo usa el codigo nuevo de credito; el codigo existente no se toca.
// En MySQL los montos siguen siendo DECIMAL(12,2): 1 centavo = 0.01.
// ---------------------------------------------------------------------------

using Centavos = std::int64_t;

// Formatea centavos como "6901.93" o "-0.05" (sin separador de miles), igual
// que un DECIMAL(12,2) leido como texto. Sirve para recibos, logs y pruebas.
inline std::string formatearMonto(Centavos c)
{
    // Se trabaja en sin signo para que INT64_MIN no desborde al negarlo.
    const bool negativo = c < 0;
    const std::uint64_t abs = negativo ? 0 - static_cast<std::uint64_t>(c)
                                       : static_cast<std::uint64_t>(c);
    std::string centavos = std::to_string(abs % 100);
    if (centavos.size() < 2)
        centavos = "0" + centavos;
    return (negativo ? "-" : "") + std::to_string(abs / 100) + "." + centavos;
}

// (C3-B) Lee un DECIMAL de la base ("12.375000", "3400.00", "-1.5") como un
// entero escalado a `decimales` digitos: parsearDecimal("12.375", 6) =
// 12375000. Exacto, sin double. Rechaza vacio, separadores que no sean punto,
// letras, decimales significativos de mas ("1.235" con 2) y desbordes.
inline bool parsearDecimal(const std::string &texto, int decimales, std::int64_t &out)
{
    if (decimales < 0 || decimales > 9)
        return false;
    size_t i = 0;
    const bool negativo = !texto.empty() && texto[0] == '-';
    if (negativo)
        i = 1;
    std::int64_t valor = 0;
    int leidos = 0;     // decimales ya incorporados
    bool punto = false;
    bool digitos = false;
    for (; i < texto.size(); ++i) {
        const char c = texto[i];
        if (c == '.') {
            if (punto)
                return false;
            punto = true;
            continue;
        }
        if (c < '0' || c > '9')
            return false;
        digitos = true;
        if (punto && leidos == decimales) {
            if (c != '0')
                return false;   // decimal significativo de mas
            continue;
        }
        const std::int64_t digito = c - '0';
        if (valor > (INT64_MAX - digito) / 10)
            return false;
        valor = valor * 10 + digito;
        if (punto)
            ++leidos;
    }
    if (!digitos)
        return false;
    for (; leidos < decimales; ++leidos) {
        if (valor > INT64_MAX / 10)
            return false;
        valor *= 10;
    }
    out = negativo ? -valor : valor;
    return true;
}

#endif
