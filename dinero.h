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

#endif
