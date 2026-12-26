#include "credito_reglas.h"

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <iostream>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <vector>

#include <cppconn/datatype.h>
#include <cppconn/exception.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

#include "colores.h"
#include "database.h"
#include "dinero.h"
#include "formulario.h"
#include "seguridad.h"
#include "tabla.h"

using namespace std;

// Reglas de negocio: ver modulos/45-CREDITO.md (seccion de reglas de credito desde la app).
// Rangos: la base guarda [min, max) y "max vacio = sin limite". La app muestra y pide los
// rangos inclusivos ("1 a 6 meses", "20% a 49.99%"): "hasta" de la app + 1 (plazo) o + 0.01 (%)
// es el limite guardado; "hasta" 100 % o mas = sin limite.

namespace {

using Arg = optional<string>; // nullopt = NULL

struct Politica {
    bool existe = false;
    string id, estado, inicialMin, plazoMax, limite, topeFav, topeEst, topeEle;
    string gracia, mora, incPuntos, incMeses, capacidad, idEmpPub, fechaPub;
};

// Valores guardados: hasta vacio = sin limite.
struct Tasa {
    string id, plazoDesde, plazoHasta, inicialDesde, inicialHasta, tasa;
};

// Resultado de 45_SP_VALIDAR_BORRADOR_POLITICA: solo VALIDO es valido. Sin fila = error.
struct Validacion {
    bool hayFila = false;
    string resultado, huecos, solapes;
    vector<string> lineas;
};

string columna(sql::ResultSet *r, const string &nombre)
{
    return r->isNull(nombre) ? "" : string(r->getString(nombre));
}

string recortar(const string &texto)
{
    const auto inicio = texto.find_first_not_of(" \t\r\n");
    if (inicio == string::npos) return "";
    const auto fin = texto.find_last_not_of(" \t\r\n");
    return texto.substr(inicio, fin - inicio + 1);
}

// 1234 con escala 2 -> "12.34". `minimo` = decimales que siempre se muestran.
string formatoDecimal(Centavos v, int escala, int minimo)
{
    const bool negativo = v < 0;
    const uint64_t absoluto = negativo ? 0 - static_cast<uint64_t>(v) : static_cast<uint64_t>(v);
    uint64_t divisor = 1;
    for (int i = 0; i < escala; ++i) divisor *= 10;
    string frac;
    if (escala > 0) {
        frac = to_string(absoluto % divisor);
        frac = string(static_cast<size_t>(escala) - frac.size(), '0') + frac;
    }
    while (static_cast<int>(frac.size()) > minimo && !frac.empty() && frac.back() == '0') frac.pop_back();
    while (static_cast<int>(frac.size()) < minimo) frac += '0';
    return string(negativo ? "-" : "") + to_string(absoluto / divisor) + (frac.empty() ? "" : "." + frac);
}

// Porcentaje en centesimas: "20", "7.50", "49.99".
string formatoPct(Centavos c)
{
    return c % 100 == 0 ? formatoDecimal(c, 2, 0) : formatoDecimal(c, 2, 2);
}

// Tasa o aumento en millonesimas: "18.50", "12.375", "1.00".
string formatoTasa(const string &texto)
{
    Centavos v = 0;
    return parsearDecimal(texto, 6, v) ? formatoDecimal(v, 6, 2) : texto;
}

Centavos aCentesimas(const string &texto)
{
    Centavos v = 0;
    return parsearDecimal(texto, 2, v) ? v : 0;
}

string plazoHumano(const Tasa &t)
{
    if (t.plazoHasta.empty()) return t.plazoDesde + " meses a sin limite";
    return t.plazoDesde + " a " + to_string(stoi(t.plazoHasta) - 1) + " meses";
}

string inicialHumano(const Tasa &t)
{
    const Centavos desde = aCentesimas(t.inicialDesde);
    if (t.inicialHasta.empty()) return formatoPct(desde) + "% a sin limite";
    return formatoPct(desde) + "% a " + formatoPct(aCentesimas(t.inicialHasta) - 1) + "%";
}

string descripcionTasa(const Tasa &t)
{
    return "plazo " + plazoHumano(t) + ", inicial " + inicialHumano(t) + ", tasa " + formatoTasa(t.tasa) + "%";
}

// Entradas de la app -> valores de la base.
Arg plazoHastaGuardado(const string &texto)
{
    if (texto.empty() || texto == "-") return nullopt;
    return to_string(stoi(texto) + 1);
}

Arg inicialHastaGuardado(const string &texto)
{
    if (texto.empty() || texto == "-") return nullopt;
    const Centavos c = aCentesimas(texto);
    if (c >= 10000) return nullopt; // 100 % o mas: sin limite
    return formatearMonto(c + 1);
}

bool valorValido(const string &texto, int decimales, bool entero)
{
    if (entero) {
        return !texto.empty() && texto.size() <= 9 &&
               all_of(texto.begin(), texto.end(), [](unsigned char c) { return isdigit(c) != 0; });
    }
    Centavos v = 0;
    return parsearDecimal(texto, decimales, v);
}

// Lee un dato. Enter = porDefecto (si es obligatorio y no hay, vuelve a pedir). sinLimite
// acepta "-". Un dato que no es numero se repite; la base valida los limites.
string pedirDato(const string &mensaje, const string &porDefecto, bool obligatorio, bool sinLimite,
                 int decimales, bool entero)
{
    for (;;) {
        const string texto = recortar(leerDatoSeguro(mensaje));
        if (!cin) throw CancelarOperacionException();
        if (texto.empty()) {
            if (!obligatorio) return porDefecto;
            cout << ROJO << "Dato obligatorio." << RESET << endl;
            continue;
        }
        if (sinLimite && texto == "-") return texto;
        if (valorValido(texto, decimales, entero)) return texto;
        cout << ROJO << (entero ? "Valor invalido: use un numero entero, por ejemplo 6."
                                : "Valor invalido: use numeros con punto, por ejemplo 49.99.")
             << RESET << endl;
    }
}

// La base rechaza publicar con su conteo: "...TABLA DE TASAS TIENE n HUECO(S) Y m SOLAPE(S)...".
// Solo ese mensaje habilita la lista de huecos; cualquier otro error se muestra tal cual.
bool esTablaInvalida(const string &mensaje)
{
    return mensaje.find("LA TABLA DE TASAS TIENE ") != string::npos &&
           mensaje.find(" HUECO(S) Y ") != string::npos &&
           mensaje.find(" SOLAPE(S)") != string::npos;
}

bool confirmar(const string &mensaje)
{
    const string respuesta = leerDatoSeguro(mensaje);
    if (!cin) throw CancelarOperacionException();
    return respuesta == "s" || respuesta == "S";
}

// Llama a un procedimiento con argumentos (NULL = nullopt) y devuelve las columnas de la
// primera fila (vacio si no hay fila). Lo que el procedimiento lance llega como SQLException.
vector<string> llamar(const string &sentencia, const vector<Arg> &args, const vector<string> &columnas)
{
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(sentencia));
    for (size_t i = 0; i < args.size(); ++i) {
        if (args[i]) p->setString(static_cast<unsigned int>(i + 1), *args[i]);
        else p->setNull(static_cast<unsigned int>(i + 1), sql::DataType::VARCHAR);
    }
    vector<string> valores;
    unique_ptr<sql::ResultSet> r(p->executeQuery());
    if (r->next()) {
        for (const string &nombre : columnas) valores.push_back(columna(r.get(), nombre));
    }
    r.reset();
    drenarResultados(p.get());
    return valores;
}

// Lee la politica (primer resultado) y sus tasas (segundo resultado).
void leerPolitica(const string &sentencia, Politica &pol, vector<Tasa> &tasas)
{
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(sentencia));
    {
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        if (r->next()) {
            pol.existe = true;
            pol.id = columna(r.get(), "ID_POLITICA");
            pol.estado = columna(r.get(), "ESTADO");
            pol.inicialMin = columna(r.get(), "INICIAL_MINIMA_PCT");
            pol.plazoMax = columna(r.get(), "PLAZO_MAXIMO_MESES");
            pol.limite = columna(r.get(), "LIMITE_CLIENTE");
            pol.topeFav = columna(r.get(), "TOPE_FAVORABLE");
            pol.topeEst = columna(r.get(), "TOPE_ESTANDAR");
            pol.topeEle = columna(r.get(), "TOPE_ELEVADO");
            pol.gracia = columna(r.get(), "DIAS_GRACIA");
            pol.mora = columna(r.get(), "MORA_PCT");
            pol.incPuntos = columna(r.get(), "INCREMENTO_TASA_PUNTOS");
            pol.incMeses = columna(r.get(), "INCREMENTO_TASA_MESES");
            pol.capacidad = columna(r.get(), "CAPACIDAD_PCT");
            pol.idEmpPub = columna(r.get(), "ID_EMPLEADO_PUBLICA");
            pol.fechaPub = columna(r.get(), "FECHA_PUBLICACION");
        }
        r.reset();
    }
    if (p->getMoreResults()) {
        unique_ptr<sql::ResultSet> t(p->getResultSet());
        while (t->next()) {
            Tasa fila;
            fila.id = columna(t.get(), "ID_TASA");
            fila.plazoDesde = columna(t.get(), "PLAZO_DESDE_MESES");
            fila.plazoHasta = columna(t.get(), "PLAZO_HASTA_MESES");
            fila.inicialDesde = columna(t.get(), "INICIAL_DESDE_PCT");
            fila.inicialHasta = columna(t.get(), "INICIAL_HASTA_PCT");
            fila.tasa = columna(t.get(), "TASA_ANUAL");
            tasas.push_back(fila);
        }
    }
    drenarResultados(p.get());
}

void leerVigente(Politica &pol, vector<Tasa> &tasas)
{
    leerPolitica("CALL 45_SP_LEER_POLITICA_VIGENTE()", pol, tasas);
}

void leerBorrador(Politica &pol, vector<Tasa> &tasas)
{
    leerPolitica("CALL 45_SP_LEER_BORRADOR_POLITICA()", pol, tasas);
}

Validacion validarBorrador()
{
    Validacion v;
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement("CALL 45_SP_VALIDAR_BORRADOR_POLITICA()"));
    {
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        if (r->next()) {
            v.hayFila = true;
            v.resultado = columna(r.get(), "RESULTADO");
            v.huecos = columna(r.get(), "HUECOS");
            v.solapes = columna(r.get(), "SOLAPES");
        }
        r.reset();
    }
    if (p->getMoreResults()) {
        unique_ptr<sql::ResultSet> t(p->getResultSet());
        while (t->next()) {
            v.lineas.push_back(columna(t.get(), "TIPO") + ": plazo " + columna(t.get(), "PLAZO_DESDE_MESES") +
                               " a " + columna(t.get(), "PLAZO_HASTA_MESES") + " meses, inicial " +
                               formatoPct(aCentesimas(columna(t.get(), "INICIAL_DESDE_PCT"))) + "% a " +
                               formatoPct(aCentesimas(columna(t.get(), "INICIAL_HASTA_PCT"))) + "%");
        }
    }
    drenarResultados(p.get());
    return v;
}

void mostrarPolitica(const string &titulo, const Politica &p, const vector<Tasa> &tasas)
{
    cout << "\n--- " << titulo << " ---" << endl;
    cout << "Inicial minima: " << formatoPct(aCentesimas(p.inicialMin)) << "%" << endl;
    cout << "Plazo maximo: " << p.plazoMax << " meses" << endl;
    cout << "Limite general de credito (techo de deuda por cliente): RD$" << formatearMonto(aCentesimas(p.limite))
         << endl;
    cout << "Topes por categoria: favorable RD$" << formatearMonto(aCentesimas(p.topeFav))
         << " | estandar RD$" << formatearMonto(aCentesimas(p.topeEst))
         << " | elevado RD$" << formatearMonto(aCentesimas(p.topeEle)) << endl;
    cout << "Dias de gracia: " << p.gracia << endl;
    cout << "Mora: " << formatoPct(aCentesimas(p.mora)) << "%" << endl;
    cout << "Aumento por plazo: " << formatoTasa(p.incPuntos) << " puntos cada " << p.incMeses << " meses" << endl;
    cout << "Capacidad de pago (% del ingreso para cuotas): " << formatoPct(aCentesimas(p.capacidad)) << "%" << endl;
    if (p.estado != "BORRADOR") {
        if (p.fechaPub.empty()) cout << "Publicacion: sin registro desde la app" << endl;
        else cout << "Publicada: " << p.fechaPub << " (empleado #" << p.idEmpPub << ")" << endl;
    }
    if (tasas.empty()) {
        cout << "Sin tasas cargadas." << endl;
        return;
    }
    const size_t W_ID = 6, W_PLAZO = 22, W_INI = 22, W_TASA = 14;
    const size_t ANCHO = W_ID + W_PLAZO + W_INI + W_TASA + 3 * 3;
    cout << "\n"
         << tablaCelda("ID", W_ID) << " | " << tablaCelda("PLAZO", W_PLAZO) << " | "
         << tablaCelda("INICIAL", W_INI) << " | " << tablaCelda("TASA ANUAL %", W_TASA) << "\n"
         << tablaLinea(ANCHO) << "\n";
    for (const Tasa &t : tasas) {
        cout << tablaCelda(t.id, W_ID) << " | " << tablaCelda(plazoHumano(t), W_PLAZO) << " | "
             << tablaCelda(inicialHumano(t), W_INI) << " | " << tablaCelda(formatoTasa(t.tasa), W_TASA) << "\n";
    }
    cout << tablaLinea(ANCHO) << endl;
}

void mostrarListaValidacion(const Validacion &v)
{
    for (const string &linea : v.lineas) cout << linea << endl;
}

// Un error de la base (o una cancelacion) no tira la pantalla: se muestra y se vuelve al menu.
template <typename Accion>
void intentar(Accion accion)
{
    try {
        accion();
    } catch (const sql::SQLException &e) {
        cout << ROJO << e.what() << RESET << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    }
}

void verPoliticaVigenteUI()
{
    Politica pol;
    vector<Tasa> tasas;
    leerVigente(pol, tasas);
    if (!pol.existe) {
        cout << "No hay politica de credito vigente." << endl;
        return;
    }
    mostrarPolitica("POLITICA VIGENTE (#" + pol.id + ")", pol, tasas);
}

// Campo del formulario de la politica: Enter deja el valor actual (el que guarda la base).
void agregarCampo(Formulario &f, const string &etiqueta, const string &valorBase, const string &mostrado,
                  int decimales, bool entero)
{
    CampoFormulario campo;
    campo.etiqueta = etiqueta;
    campo.valor = valorBase;
    campo.pedir = [=]() {
        return pedirDato(etiqueta + " [" + mostrado + "]: ", valorBase, false, false, decimales, entero);
    };
    f.push_back(campo);
}

void cambiarValoresUI(const Politica &b)
{
    Formulario f;
    agregarCampo(f, "Inicial minima (%)", b.inicialMin, formatoPct(aCentesimas(b.inicialMin)), 2, false);
    agregarCampo(f, "Plazo maximo (meses)", b.plazoMax, b.plazoMax, 0, true);
    // El limite general es el techo de deuda por cliente (LIMITE_CLIENTE): si cambia, se confirma.
    const size_t posLimite = f.size();
    agregarCampo(f, "Limite general de credito (techo de deuda por cliente, RD$)", b.limite,
                 formatearMonto(aCentesimas(b.limite)), 2, false);
    agregarCampo(f, "Tope favorable (RD$)", b.topeFav, formatearMonto(aCentesimas(b.topeFav)), 2, false);
    agregarCampo(f, "Tope estandar (RD$)", b.topeEst, formatearMonto(aCentesimas(b.topeEst)), 2, false);
    agregarCampo(f, "Tope elevado (RD$)", b.topeEle, formatearMonto(aCentesimas(b.topeEle)), 2, false);
    agregarCampo(f, "Dias de gracia", b.gracia, b.gracia, 0, true);
    agregarCampo(f, "Mora (%)", b.mora, formatoPct(aCentesimas(b.mora)), 2, false);
    agregarCampo(f, "Aumento por plazo (puntos)", b.incPuntos, formatoTasa(b.incPuntos), 6, false);
    agregarCampo(f, "Aumento por plazo cada (meses)", b.incMeses, b.incMeses, 0, true);
    // Capacidad de pago (CAPACIDAD_PCT, 1 a 100): la base valida el rango; si cambia, se confirma.
    const size_t posCapacidad = f.size();
    agregarCampo(f, "Capacidad de pago (% del ingreso para cuotas)", b.capacidad,
                 formatoPct(aCentesimas(b.capacidad)), 2, false);
    pedirTodos(f);
    const Centavos limiteAntes = aCentesimas(b.limite);
    const Centavos limiteDespues = aCentesimas(f[posLimite].valor);
    if (limiteAntes != limiteDespues) {
        cout << "Limite general de credito (techo de deuda por cliente): RD$" << formatearMonto(limiteAntes)
             << " -> RD$" << formatearMonto(limiteDespues) << endl;
        if (!confirmar("Confirmar el cambio del limite general? (s/n): ")) {
            cout << "Cambio cancelado: el borrador sigue igual." << endl;
            return;
        }
    }
    const Centavos capacidadAntes = aCentesimas(b.capacidad);
    const Centavos capacidadDespues = aCentesimas(f[posCapacidad].valor);
    if (capacidadAntes != capacidadDespues) {
        cout << "Capacidad de pago (% del ingreso para cuotas): " << formatoPct(capacidadAntes) << "% -> "
             << formatoPct(capacidadDespues) << "%" << endl;
        if (!confirmar("Confirmar el cambio de la capacidad de pago? (s/n): ")) {
            cout << "Cambio cancelado: el borrador sigue igual." << endl;
            return;
        }
    }
    vector<Arg> args;
    for (const CampoFormulario &campo : f) args.push_back(campo.valor);
    llamar("CALL 45_SP_EDITAR_BORRADOR_POLITICA(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", args, {"RESULTADO"});
    cout << VERDE << "Politica del borrador actualizada." << RESET << endl;
}

void agregarTasaUI()
{
    const string desde = pedirDato("Plazo desde (meses): ", "", true, false, 0, true);
    const string hasta = pedirDato("Plazo hasta (meses, vacio = sin limite): ", "", false, true, 0, true);
    const string inicial = pedirDato("Inicial desde (%): ", "", true, false, 2, false);
    const string inicialHasta = pedirDato("Inicial hasta (%, vacio = sin limite): ", "", false, true, 2, false);
    const string tasa = pedirDato("Tasa anual (%): ", "", true, false, 6, false);
    const Arg plazoHasta = plazoHastaGuardado(hasta);
    const Arg inicialHastaBase = inicialHastaGuardado(inicialHasta);
    const string inicialBase = formatearMonto(aCentesimas(inicial));
    const auto fila = llamar("CALL 45_SP_AGREGAR_TASA_BORRADOR(?, ?, ?, ?, ?)",
                             {desde, plazoHasta, inicialBase, inicialHastaBase, tasa}, {"ID_TASA"});
    Tasa nueva{fila.empty() ? "" : fila[0], desde, plazoHasta ? *plazoHasta : "", inicialBase,
               inicialHastaBase ? *inicialHastaBase : "", tasa};
    cout << VERDE << "Tasa agregada: #" << nueva.id << " (" << descripcionTasa(nueva) << ")." << RESET << endl;
}

void cambiarTasaUI(const vector<Tasa> &tasas)
{
    const string idTexto = pedirDato("ID de la tasa: ", "", true, false, 0, true);
    const Tasa *actual = nullptr;
    for (const Tasa &t : tasas) {
        if (t.id == idTexto) actual = &t;
    }
    if (actual == nullptr) {
        cout << ROJO << "No hay una tasa #" << idTexto << " en el borrador." << RESET << endl;
        return;
    }
    // Enter deja el valor actual, mostrado en la forma que la app usa (inclusivo, "-" = sin limite).
    const string dPlazoDesde = actual->plazoDesde;
    const string dPlazoHasta = actual->plazoHasta.empty() ? "-" : to_string(stoi(actual->plazoHasta) - 1);
    const string dInicial = formatoPct(aCentesimas(actual->inicialDesde));
    const string dInicialHasta = actual->inicialHasta.empty()
                                     ? "-" : formatoPct(aCentesimas(actual->inicialHasta) - 1);
    const string dTasa = formatoTasa(actual->tasa);
    const string desde = pedirDato("Plazo desde (meses) [" + dPlazoDesde + "]: ", dPlazoDesde, false, false, 0, true);
    const string hasta = pedirDato("Plazo hasta (meses, - = sin limite) [" + dPlazoHasta + "]: ", dPlazoHasta,
                                   false, true, 0, true);
    const string inicial = pedirDato("Inicial desde (%) [" + dInicial + "]: ", dInicial, false, false, 2, false);
    const string inicialHasta = pedirDato("Inicial hasta (%, - = sin limite) [" + dInicialHasta + "]: ",
                                          dInicialHasta, false, true, 2, false);
    const string tasa = pedirDato("Tasa anual (%) [" + dTasa + "]: ", dTasa, false, false, 6, false);
    const Arg plazoHasta = plazoHastaGuardado(hasta);
    const Arg inicialHastaBase = inicialHastaGuardado(inicialHasta);
    const string inicialBase = formatearMonto(aCentesimas(inicial));
    llamar("CALL 45_SP_CAMBIAR_TASA_BORRADOR(?, ?, ?, ?, ?, ?)",
           {idTexto, desde, plazoHasta, inicialBase, inicialHastaBase, tasa}, {"ID_TASA"});
    Tasa cambiada{idTexto, desde, plazoHasta ? *plazoHasta : "", inicialBase,
                  inicialHastaBase ? *inicialHastaBase : "", tasa};
    cout << VERDE << "Tasa cambiada: #" << idTexto << " (" << descripcionTasa(cambiada) << ")." << RESET << endl;
}

void borrarTasaUI()
{
    const string idTexto = pedirDato("ID de la tasa a borrar: ", "", true, false, 0, true);
    llamar("CALL 45_SP_BORRAR_TASA_BORRADOR(?)", {idTexto}, {"ID_TASA"});
    cout << VERDE << "Tasa borrada: #" << idTexto << "." << RESET << endl;
}

void validarUI()
{
    const Validacion v = validarBorrador();
    // "sin huecos ni solapes" solo si la base devolvio VALIDO; sin fila o sin resultado conocido = error.
    if (!v.hayFila) {
        cout << ROJO << "No se pudo validar: la base no devolvio resultado." << RESET << endl;
        return;
    }
    if (v.resultado == "VALIDO") {
        cout << VERDE << "Borrador VALIDO: sin huecos ni solapes." << RESET << endl;
        return;
    }
    if (v.resultado != "INVALIDO") {
        cout << ROJO << "Resultado de validar no reconocido: '" << v.resultado << "'." << RESET << endl;
        return;
    }
    cout << ROJO << "Borrador INVALIDO: " << v.huecos << " hueco(s) y " << v.solapes << " solape(s)."
         << RESET << endl;
    mostrarListaValidacion(v);
}

// true si se publico (el borrador deja de existir).
bool publicarUI()
{
    if (!confirmar("Publicar la politica del borrador? (s/n): ")) {
        cout << "Publicacion cancelada: no se cambio nada." << endl;
        return false;
    }
    try {
        llamar("CALL 45_SP_PUBLICAR_BORRADOR_POLITICA()", {}, {"RESULTADO"});
    } catch (const sql::SQLException &e) {
        const string mensaje = e.what();
        cout << ROJO << mensaje << RESET << endl;
        // Solo la tabla invalida (conteo de huecos y solapes) muestra la lista. Otro error queda tal cual.
        if (esTablaInvalida(mensaje)) {
            cout << "Lista de huecos y solapes:" << endl;
            try {
                mostrarListaValidacion(validarBorrador());
            } catch (const sql::SQLException &e2) {
                cout << ROJO << e2.what() << RESET << endl;
            }
        }
        return false;
    }
    cout << VERDE << "Politica publicada: la version nueva es la vigente." << RESET << endl;
    return true;
}

// true si se descarto.
bool descartarUI()
{
    if (!confirmar("Descartar el borrador? (s/n): ")) {
        cout << "Descarte cancelado: el borrador sigue igual." << endl;
        return false;
    }
    llamar("CALL 45_SP_DESCARTAR_BORRADOR_POLITICA()", {}, {"RESULTADO"});
    cout << VERDE << "Borrador descartado." << RESET << endl;
    return true;
}

void editarBorradorUI()
{
    try {
        const auto creado = llamar("CALL 45_SP_CREAR_BORRADOR_POLITICA()", {}, {"CREADO", "ID_POLITICA"});
        if (creado.size() < 2) throw runtime_error("la base no devolvio el borrador");
        cout << VERDE << (creado[0] == "1" ? "Borrador creado" : "Borrador existente") << ": #" << creado[1]
             << "." << RESET << endl;
    } catch (const sql::SQLException &e) {
        cout << ROJO << e.what() << RESET << endl;
        return;
    } catch (const exception &e) {
        cout << ROJO << "Borrador no disponible: " << e.what() << RESET << endl;
        return;
    }

    const vector<string> opciones = {"Cambiar valores de la politica", "Agregar tasa", "Cambiar tasa",
                                     "Borrar tasa", "Validar", "Publicar", "Descartar", "Volver"};
    int opcion = 0;
    while (true) {
        Politica borrador;
        vector<Tasa> tasas;
        try {
            leerBorrador(borrador, tasas);
        } catch (const sql::SQLException &e) {
            cout << ROJO << e.what() << RESET << endl;
            return;
        }
        if (!borrador.existe) {
            cout << "No hay borrador de politica de credito." << endl;
            return;
        }
        mostrarPolitica("BORRADOR (#" + borrador.id + ")", borrador, tasas);
        cout << "\n=== BORRADOR DE CREDITO ===" << endl;
        for (size_t i = 0; i < opciones.size(); ++i) cout << i + 1 << ". " << opciones[i] << endl;
        cout << "===========================" << endl;
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            return;
        }
        bool fin = false;
        switch (opcion) {
            case 1: intentar([&]() { cambiarValoresUI(borrador); }); break;
            case 2: intentar([&]() { agregarTasaUI(); }); break;
            case 3: intentar([&]() { cambiarTasaUI(tasas); }); break;
            case 4: intentar([&]() { borrarTasaUI(); }); break;
            case 5: intentar([&]() { validarUI(); }); break;
            case 6: intentar([&]() { fin = publicarUI(); }); break;
            case 7: intentar([&]() { fin = descartarUI(); }); break;
            case 8: return;
            default: cout << ROJO << "Opcion no valida." << RESET << endl; break;
        }
        if (fin) return;
    }
}

} // namespace

void reglasCreditoUI()
{
    const vector<string> opciones = {"Ver politica vigente", "Editar borrador", "Volver"};
    int opcion = 0;
    while (true) {
        cout << "\n=== REGLAS DE CREDITO ===" << endl;
        for (size_t i = 0; i < opciones.size(); ++i) cout << i + 1 << ". " << opciones[i] << endl;
        cout << "=========================" << endl;
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            return;
        }
        switch (opcion) {
            case 1: intentar([]() { verPoliticaVigenteUI(); }); pausar(); break;
            case 2: editarBorradorUI(); break;
            case 3: return;
            default: cout << ROJO << "Opcion no valida." << RESET << endl; break;
        }
    }
}
