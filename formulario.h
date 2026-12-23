#ifndef FORMULARIO_H
#define FORMULARIO_H

#include <functional>
#include <string>
#include <vector>

struct CampoFormulario {
    std::string etiqueta;
    std::string valor;
    std::function<std::string()> pedir;
};

using Formulario = std::vector<CampoFormulario>;

void pedirTodos(Formulario& formulario);
bool corregirTrasError(Formulario& formulario, const std::string& mensajeDb);

#endif
