#include "formulario.h"
#include "seguridad.h"

#include <iostream>
#include <sstream>
#include <cctype>

namespace {
// Las etiquetas no llevan tildes; los mensajes del servidor si pueden llevarlas.
std::string clave(const std::string& texto) {
    std::string resultado;
    for (std::size_t i = 0; i < texto.size(); ++i) {
        unsigned char c = static_cast<unsigned char>(texto[i]);
        if (c == 0xc3 && i + 1 < texto.size()) {
            unsigned char siguiente = static_cast<unsigned char>(texto[i + 1]);
            const char* vocal = nullptr;
            switch (siguiente) {
                case 0x81: case 0xa1: vocal = "A"; break;
                case 0x89: case 0xa9: vocal = "E"; break;
                case 0x8d: case 0xad: vocal = "I"; break;
                case 0x93: case 0xb3: vocal = "O"; break;
                case 0x9a: case 0xba: vocal = "U"; break;
            }
            if (vocal) { resultado += vocal; ++i; continue; }
        }
        resultado += static_cast<char>(std::toupper(c));
    }
    return resultado;
}

std::string mensajeLimpio(std::string mensaje) {
    for (const std::string ruido : {">>>", "<<<", "Error DB:", "ERROR:"}) {
        std::string::size_type pos;
        while ((pos = mensaje.find(ruido)) != std::string::npos)
            mensaje.erase(pos, ruido.size());
    }
    const auto inicio = mensaje.find_first_not_of(" \t\r\n");
    if (inicio == std::string::npos) return "";
    return mensaje.substr(inicio, mensaje.find_last_not_of(" \t\r\n") - inicio + 1);
}
}

void pedirTodos(Formulario& formulario) {
    for (auto& campo : formulario) campo.valor = campo.pedir();
}

bool corregirTrasError(Formulario& formulario, const std::string& mensajeDb) {
    std::cout << "\n" << mensajeLimpio(mensajeDb) << "\n";
    for (std::size_t i = 0; i < formulario.size(); ++i)
        std::cout << i + 1 << ". " << formulario[i].etiqueta << ": " << formulario[i].valor << "\n";
    const std::string mensaje = clave(mensajeDb);
    for (std::size_t i = 0; i < formulario.size(); ++i) {
        const std::string etiqueta = clave(formulario[i].etiqueta);
        if (!etiqueta.empty() && mensaje.find(etiqueta) != std::string::npos) {
            std::cout << "Campo relacionado: " << i + 1 << ". " << formulario[i].etiqueta << "\n";
            break;
        }
    }
    for (;;) {
        std::string entrada = leerDatoSeguro("Que campo corrige? (numero, Enter = cancelar): ");
        if (entrada.empty() || !std::cin) return false;
        std::istringstream lectura(entrada);
        std::size_t numero = 0;
        char extra;
        if (lectura >> numero && !(lectura >> extra) && numero > 0 && numero <= formulario.size()) {
            auto& campo = formulario[numero - 1];
            campo.valor = campo.pedir();
            return true;
        }
        std::cout << "Seleccione un numero de la lista." << std::endl;
    }
}
