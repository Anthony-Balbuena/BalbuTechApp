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
    int promos = 0; // filas PROMOCION (promociones que se pisan); solo las devuelve la validacion de promociones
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

// Enlaza los argumentos en orden (NULL = nullopt).
void bindArgs(sql::PreparedStatement *p, const vector<Arg> &args)
{
    for (size_t i = 0; i < args.size(); ++i) {
        if (args[i]) p->setString(static_cast<unsigned int>(i + 1), *args[i]);
        else p->setNull(static_cast<unsigned int>(i + 1), sql::DataType::VARCHAR);
    }
}

// Llama a un procedimiento con argumentos (NULL = nullopt) y devuelve las columnas de la
// primera fila (vacio si no hay fila). Lo que el procedimiento lance llega como SQLException.
vector<string> llamar(const string &sentencia, const vector<Arg> &args, const vector<string> &columnas)
{
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(sentencia));
    bindArgs(p.get(), args);
    vector<string> valores;
    unique_ptr<sql::ResultSet> r(p->executeQuery());
    if (r->next()) {
        for (const string &nombre : columnas) valores.push_back(columna(r.get(), nombre));
    }
    r.reset();
    drenarResultados(p.get());
    return valores;
}

// Segundo resultado de un procedimiento: sus tasas (politica o promocion).
void leerTasasSiguientes(sql::PreparedStatement *p, vector<Tasa> &tasas)
{
    if (!p->getMoreResults()) return;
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
    leerTasasSiguientes(p.get(), tasas);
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

// Validacion de una tabla (politica o promocion): resultado, conteos y la lista de cada problema.
Validacion leerValidacion(const string &sentencia, const vector<Arg> &args)
{
    Validacion v;
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(sentencia));
    bindArgs(p.get(), args);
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
            if (columna(t.get(), "TIPO") == "PROMOCION") {
                ++v.promos;
                v.lineas.push_back("PROMOCION: se pisa con #" + columna(t.get(), "ID_PROMOCION_OTRA") + " (" +
                                   columna(t.get(), "NOMBRE_OTRA") + ")");
                continue;
            }
            v.lineas.push_back(columna(t.get(), "TIPO") + ": plazo " + columna(t.get(), "PLAZO_DESDE_MESES") +
                               " a " + columna(t.get(), "PLAZO_HASTA_MESES") + " meses, inicial " +
                               formatoPct(aCentesimas(columna(t.get(), "INICIAL_DESDE_PCT"))) + "% a " +
                               formatoPct(aCentesimas(columna(t.get(), "INICIAL_HASTA_PCT"))) + "%");
        }
    }
    drenarResultados(p.get());
    return v;
}

Validacion validarBorrador()
{
    return leerValidacion("CALL 45_SP_VALIDAR_BORRADOR_POLITICA()", {});
}

// Tabla de tasas en forma humana (la misma para la politica y para una promocion).
void mostrarTablaTasas(const vector<Tasa> &tasas)
{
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
    mostrarTablaTasas(tasas);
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

// prefijo: el ID de la promocion (sus tasas); vacio para el borrador de la politica.
void agregarTasaUI(const string &sentencia, const vector<Arg> &prefijo)
{
    const string desde = pedirDato("Plazo desde (meses): ", "", true, false, 0, true);
    const string hasta = pedirDato("Plazo hasta (meses, vacio = sin limite): ", "", false, true, 0, true);
    const string inicial = pedirDato("Inicial desde (%): ", "", true, false, 2, false);
    const string inicialHasta = pedirDato("Inicial hasta (%, vacio = sin limite): ", "", false, true, 2, false);
    const string tasa = pedirDato("Tasa anual (%): ", "", true, false, 6, false);
    const Arg plazoHasta = plazoHastaGuardado(hasta);
    const Arg inicialHastaBase = inicialHastaGuardado(inicialHasta);
    const string inicialBase = formatearMonto(aCentesimas(inicial));
    vector<Arg> args = prefijo;
    args.insert(args.end(), {desde, plazoHasta, inicialBase, inicialHastaBase, tasa});
    const auto fila = llamar(sentencia, args, {"ID_TASA"});
    Tasa nueva{fila.empty() ? "" : fila[0], desde, plazoHasta ? *plazoHasta : "", inicialBase,
               inicialHastaBase ? *inicialHastaBase : "", tasa};
    cout << VERDE << "Tasa agregada: #" << nueva.id << " (" << descripcionTasa(nueva) << ")." << RESET << endl;
}

// lugar: "en el borrador" o "en la promocion" (solo para el mensaje de tasa no encontrada).
void cambiarTasaUI(const vector<Tasa> &tasas, const string &sentencia, const string &lugar)
{
    const string idTexto = pedirDato("ID de la tasa: ", "", true, false, 0, true);
    const Tasa *actual = nullptr;
    for (const Tasa &t : tasas) {
        if (t.id == idTexto) actual = &t;
    }
    if (actual == nullptr) {
        cout << ROJO << "No hay una tasa #" << idTexto << " " << lugar << "." << RESET << endl;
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
    llamar(sentencia, {idTexto, desde, plazoHasta, inicialBase, inicialHastaBase, tasa}, {"ID_TASA"});
    Tasa cambiada{idTexto, desde, plazoHasta ? *plazoHasta : "", inicialBase,
                  inicialHastaBase ? *inicialHastaBase : "", tasa};
    cout << VERDE << "Tasa cambiada: #" << idTexto << " (" << descripcionTasa(cambiada) << ")." << RESET << endl;
}

void borrarTasaUI(const string &sentencia)
{
    const string idTexto = pedirDato("ID de la tasa a borrar: ", "", true, false, 0, true);
    llamar(sentencia, {idTexto}, {"ID_TASA"});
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
            case 2: intentar([&]() { agregarTasaUI("CALL 45_SP_AGREGAR_TASA_BORRADOR(?, ?, ?, ?, ?)", {}); }); break;
            case 3: intentar([&]() { cambiarTasaUI(tasas, "CALL 45_SP_CAMBIAR_TASA_BORRADOR(?, ?, ?, ?, ?, ?)", "en el borrador"); }); break;
            case 4: intentar([&]() { borrarTasaUI("CALL 45_SP_BORRAR_TASA_BORRADOR(?)"); }); break;
            case 5: intentar([&]() { validarUI(); }); break;
            case 6: intentar([&]() { fin = publicarUI(); }); break;
            case 7: intentar([&]() { fin = descartarUI(); }); break;
            case 8: return;
            default: cout << ROJO << "Opcion no valida." << RESET << endl; break;
        }
        if (fin) return;
    }
}

// ---------------------------------------------------------------------------
// Promociones de credito (odd promociones-credito, T2 / S1-S4, S6). Toda regla la decide la base
// (45_SP_*_PROMOCION); aqui solo se piden datos, se muestran rangos humanos y los mensajes de la
// base tal cual. Alcance: 1 general, 2 categoria, 3 producto, 4 marca.
// ---------------------------------------------------------------------------

struct Promocion {
    string id, nombre, inicio, fin, estado, vigencia, alcance, idProducto, idCategoria, idMarca, nombreAlcance;
    string inicialMin, plazoMax, idEmpCrea, fechaCreacion, idEmpEstado, fechaEstado;
    // (promociones-venta T2) NINGUNO (solo credito), PORCENTAJE o MONTO (por unidad) y su valor.
    string tipoDescuento, valorDescuento;
    bool usada = false;
};

// AAAA-MM-DD con digitos y guiones; que la fecha exista lo valida la base.
bool fechaISOValida(const string &texto)
{
    if (texto.size() != 10 || texto[4] != '-' || texto[7] != '-') return false;
    for (size_t i = 0; i < texto.size(); ++i) {
        if (i == 4 || i == 7) continue;
        if (!isdigit(static_cast<unsigned char>(texto[i]))) return false;
    }
    return true;
}

// Enter = porDefecto (si es obligatorio y no hay, vuelve a pedir).
string pedirTexto(const string &mensaje, const string &porDefecto, bool obligatorio)
{
    for (;;) {
        const string texto = recortar(leerDatoSeguro(mensaje));
        if (!cin) throw CancelarOperacionException();
        if (!texto.empty()) return texto;
        if (!obligatorio) return porDefecto;
        cout << ROJO << "Dato obligatorio." << RESET << endl;
    }
}

string pedirFecha(const string &mensaje, const string &porDefecto, bool obligatorio)
{
    for (;;) {
        const string texto = pedirTexto(mensaje, porDefecto, obligatorio);
        if (texto.empty() || fechaISOValida(texto)) return texto;
        cout << ROJO << "Formato invalido: use YYYY-MM-DD (ej. 2027-02-01)." << RESET << endl;
    }
}

// Enter = el alcance actual (al editar); sin actual es obligatorio.
string pedirAlcance(const string &actual)
{
    const string mensaje = actual.empty() ? "Alcance (1 = general, 2 = categoria, 3 = producto, 4 = marca): "
                                          : "Alcance (1 = general, 2 = categoria, 3 = producto, 4 = marca) [" + actual + "]: ";
    for (;;) {
        const string texto = recortar(leerDatoSeguro(mensaje));
        if (!cin) throw CancelarOperacionException();
        if (texto.empty() && !actual.empty()) return actual;
        if (texto == "1" || texto == "2" || texto == "3" || texto == "4") return texto;
        if (texto.empty()) cout << ROJO << "Dato obligatorio." << RESET << endl;
        else cout << ROJO << "Valor invalido: elija 1, 2, 3 o 4." << RESET << endl;
    }
}

// "-" o vacio = NULL (ninguna, ninguno, de la politica).
Arg valorOpcional(const string &texto)
{
    if (texto.empty() || texto == "-") return nullopt;
    return texto;
}

// Inicial minima en % de la app -> valor de la base (2 decimales).
Arg inicialGuardada(const string &texto)
{
    if (texto.empty() || texto == "-") return nullopt;
    return formatearMonto(aCentesimas(texto));
}

// Producto, marca o categoria con su nombre y su ID (la base lo devuelve en NOMBRE_ALCANCE).
string alcanceHumano(const Promocion &p)
{
    if (!p.idProducto.empty()) return "Producto: " + p.nombreAlcance + " (#" + p.idProducto + ")";
    if (!p.idMarca.empty()) return "Marca: " + p.nombreAlcance + " (#" + p.idMarca + ")";
    if (!p.idCategoria.empty()) return "Categoria: " + p.nombreAlcance + " (#" + p.idCategoria + ")";
    return "General";
}

// (promociones-venta T2) Descuento de venta de la promocion en palabras.
string descuentoHumano(const Promocion &p)
{
    if (p.tipoDescuento == "PORCENTAJE") return formatoPct(aCentesimas(p.valorDescuento)) + "% de descuento";
    if (p.tipoDescuento == "MONTO") return "RD$" + formatearMonto(aCentesimas(p.valorDescuento)) + " por unidad";
    return "Sin descuento (solo credito)";
}

// Tipo de descuento (1 sin descuento, 2 porcentaje, 3 monto por unidad) y su valor. Enter = el actual.
// Devuelve el tipo de la base y el valor (NULL sin descuento); el rango lo valida la base.
pair<string, Arg> pedirDescuento(const Promocion &actual)
{
    const string tipoActual = actual.tipoDescuento == "PORCENTAJE" ? "2" : actual.tipoDescuento == "MONTO" ? "3" : "1";
    string opcion;
    for (;;) {
        opcion = recortar(leerDatoSeguro("Descuento (1 = sin descuento, 2 = porcentaje, 3 = monto fijo por unidad) ["
                                         + tipoActual + "]: "));
        if (!cin) throw CancelarOperacionException();
        if (opcion.empty()) opcion = tipoActual;
        if (opcion == "1" || opcion == "2" || opcion == "3") break;
        cout << ROJO << "Valor invalido: elija 1, 2 o 3." << RESET << endl;
    }
    if (opcion == "1") return {"NINGUNO", nullopt};
    const bool mismoTipo = opcion == tipoActual && !actual.valorDescuento.empty();
    const string valorActual = !mismoTipo ? ""
                               : opcion == "2" ? formatoPct(aCentesimas(actual.valorDescuento))
                                               : formatearMonto(aCentesimas(actual.valorDescuento));
    const string aviso = opcion == "2" ? "Porcentaje de descuento (%)" : "Monto de descuento por unidad (RD$)";
    const string valor = pedirDato(aviso + (mismoTipo ? " [" + valorActual + "]: " : ": "), valorActual,
                                   !mismoTipo, false, 2, false);
    return {opcion == "2" ? "PORCENTAJE" : "MONTO", formatearMonto(aCentesimas(valor))};
}

string inicialPlazoHumano(const Promocion &p)
{
    if (p.inicialMin.empty() && p.plazoMax.empty()) return "de la politica";
    const string ini = p.inicialMin.empty() ? "de la politica" : formatoPct(aCentesimas(p.inicialMin)) + "%";
    const string plazo = p.plazoMax.empty() ? "de la politica" : p.plazoMax + " meses";
    return "inicial " + ini + ", plazo " + plazo;
}

// Cabecera (con auditoria y USADA) y tabla propia de una promocion. La base dice si no existe.
void leerPromocion(const string &id, Promocion &p, vector<Tasa> &tasas)
{
    unique_ptr<sql::PreparedStatement> s(globalCon->prepareStatement("CALL 45_SP_LEER_PROMOCION(?)"));
    bindArgs(s.get(), vector<Arg>{id});
    {
        unique_ptr<sql::ResultSet> r(s->executeQuery());
        if (r->next()) {
            p.id = columna(r.get(), "ID_PROMOCION");
            p.nombre = columna(r.get(), "NOMBRE");
            p.inicio = columna(r.get(), "FECHA_INICIO");
            p.fin = columna(r.get(), "FECHA_FIN");
            p.estado = columna(r.get(), "ESTADO");
            p.idProducto = columna(r.get(), "ID_PRODUCTO");
            p.idCategoria = columna(r.get(), "ID_CATEGORIA");
            p.inicialMin = columna(r.get(), "INICIAL_MINIMA_PCT");
            p.plazoMax = columna(r.get(), "PLAZO_MAXIMO_MESES");
            p.idMarca = columna(r.get(), "ID_MARCA");
            p.idEmpCrea = columna(r.get(), "ID_EMPLEADO_CREA");
            p.fechaCreacion = columna(r.get(), "FECHA_CREACION");
            p.idEmpEstado = columna(r.get(), "ID_EMPLEADO_ESTADO");
            p.fechaEstado = columna(r.get(), "FECHA_ESTADO");
            p.usada = columna(r.get(), "USADA") == "1";
            p.nombreAlcance = columna(r.get(), "NOMBRE_ALCANCE");
            p.tipoDescuento = columna(r.get(), "TIPO_DESCUENTO");
            p.valorDescuento = columna(r.get(), "VALOR_DESCUENTO");
            p.alcance = alcanceHumano(p);
        }
        r.reset();
    }
    leerTasasSiguientes(s.get(), tasas);
    drenarResultados(s.get());
}

vector<Promocion> leerPromociones()
{
    vector<Promocion> lista;
    unique_ptr<sql::PreparedStatement> s(globalCon->prepareStatement("CALL 45_SP_LISTAR_PROMOCIONES()"));
    {
        unique_ptr<sql::ResultSet> r(s->executeQuery());
        while (r->next()) {
            Promocion p;
            p.id = columna(r.get(), "ID_PROMOCION");
            p.nombre = columna(r.get(), "NOMBRE");
            p.inicio = columna(r.get(), "FECHA_INICIO");
            p.fin = columna(r.get(), "FECHA_FIN");
            p.estado = columna(r.get(), "ESTADO");
            p.vigencia = columna(r.get(), "VIGENCIA");
            p.idProducto = columna(r.get(), "ID_PRODUCTO");
            p.idCategoria = columna(r.get(), "ID_CATEGORIA");
            p.inicialMin = columna(r.get(), "INICIAL_MINIMA_PCT");
            p.plazoMax = columna(r.get(), "PLAZO_MAXIMO_MESES");
            p.idMarca = columna(r.get(), "ID_MARCA");
            p.usada = columna(r.get(), "USADA") == "1";
            p.nombreAlcance = columna(r.get(), "NOMBRE_ALCANCE");
            p.tipoDescuento = columna(r.get(), "TIPO_DESCUENTO");
            p.valorDescuento = columna(r.get(), "VALOR_DESCUENTO");
            p.alcance = alcanceHumano(p);
            lista.push_back(p);
        }
        r.reset();
    }
    drenarResultados(s.get());
    return lista;
}

void mostrarPromocion(const Promocion &p, const vector<Tasa> &tasas)
{
    cout << "\n--- PROMOCION #" << p.id << " ---" << endl;
    cout << "Nombre: " << p.nombre << endl;
    cout << "Estado: " << p.estado << endl;
    cout << "Fechas: " << p.inicio << " a " << p.fin << endl;
    cout << "Alcance: " << p.alcance << endl;
    cout << "Inicial minima: "
         << (p.inicialMin.empty() ? string("de la politica") : formatoPct(aCentesimas(p.inicialMin)) + "% (propia)")
         << endl;
    cout << "Plazo maximo: "
         << (p.plazoMax.empty() ? string("de la politica") : p.plazoMax + " meses (propio)") << endl;
    cout << "Descuento: " << descuentoHumano(p) << endl;
    cout << "Usada en creditos: " << (p.usada ? "Si" : "No") << endl;
    cout << "Creada por empleado #" << p.idEmpCrea << " el " << p.fechaCreacion << endl;
    if (p.idEmpEstado.empty()) cout << "Ultimo cambio de estado: sin registro" << endl;
    else cout << "Ultimo cambio de estado: empleado #" << p.idEmpEstado << " el " << p.fechaEstado << endl;
    if (tasas.empty()) cout << "Sin tabla propia: usa la tabla de la politica vigente." << endl;
    else mostrarTablaTasas(tasas);
}

void listarPromocionesUI()
{
    const vector<Promocion> lista = leerPromociones();
    if (lista.empty()) {
        cout << "No hay promociones." << endl;
        return;
    }
    const size_t W_ID = 6, W_NOMBRE = 24, W_FECHA = 10, W_ALCANCE = 48, W_PLAZO = 32, W_DESC = 28, W_ESTADO = 9, W_USO = 5;
    const size_t ANCHO = W_ID + W_NOMBRE + 2 * W_FECHA + W_ALCANCE + W_PLAZO + W_DESC + W_ESTADO + W_USO + 8 * 3;
    cout << "\n"
         << tablaCelda("ID", W_ID) << " | " << tablaCelda("NOMBRE", W_NOMBRE) << " | "
         << tablaCelda("DESDE", W_FECHA) << " | " << tablaCelda("HASTA", W_FECHA) << " | "
         << tablaCelda("ALCANCE", W_ALCANCE) << " | " << tablaCelda("INICIAL / PLAZO", W_PLAZO) << " | "
         << tablaCelda("DESCUENTO", W_DESC) << " | " << tablaCelda("ESTADO", W_ESTADO) << " | " << tablaCelda("USADA", W_USO) << "\n"
         << tablaLinea(ANCHO) << "\n";
    for (const Promocion &p : lista) {
        cout << tablaCelda(p.id, W_ID) << " | " << tablaCelda(p.nombre, W_NOMBRE) << " | "
             << tablaCelda(p.inicio, W_FECHA) << " | " << tablaCelda(p.fin, W_FECHA) << " | "
             << tablaCelda(p.alcance, W_ALCANCE) << " | " << tablaCelda(inicialPlazoHumano(p), W_PLAZO) << " | "
             << tablaCelda(descuentoHumano(p), W_DESC) << " | "
             << tablaCelda(p.vigencia, W_ESTADO) << " | " << tablaCelda(p.usada ? "Si" : "No", W_USO) << "\n";
    }
    cout << tablaLinea(ANCHO) << endl;
}

// Lee la promocion de vuelta (LEER) y muestra su alcance con el nombre: un ID mal elegido se ve enseguida.
void mostrarAlcanceUI(const string &id)
{
    Promocion p;
    vector<Tasa> tasas;
    leerPromocion(id, p, tasas);
    cout << "Alcance: " << p.alcance << endl;
}

// ---------------------------------------------------------------------------
// Selectores de producto y categoria (odd promociones-busqueda-producto, T1 / S1-S3). Reusan lo que
// la app ya llama: SP_CONSULTAR_PRODUCTOS_FILTRADO (busqueda por nombre o codigo; con la busqueda
// vacia trae todos, y categoria o marca se filtran aqui) y SP_LISTAR_CATEGORIAS. Solo ACTIVO, y
// las listas muestran LIMITE_LISTA filas con aviso del total. Ninguna escritura.
// ---------------------------------------------------------------------------

const size_t LIMITE_LISTA = 20;
const size_t LARGO_BUSQUEDA = 50;

struct ProductoLista {
    string id, nombre, categoria, marca, precio;
};

struct CategoriaLista {
    string id, nombre;
};

// Sin distinguir mayusculas ni minusculas (ASCII).
bool contieneTexto(const string &campo, const string &buscado)
{
    string a = campo, b = buscado;
    transform(a.begin(), a.end(), a.begin(), [](unsigned char c) { return static_cast<char>(tolower(c)); });
    transform(b.begin(), b.end(), b.begin(), [](unsigned char c) { return static_cast<char>(tolower(c)); });
    return a.find(b) != string::npos;
}

// Productos vendibles (sin repuestos, como en la venta) que coinciden con la busqueda de la base.
vector<ProductoLista> consultarProductos(const string &busqueda)
{
    vector<ProductoLista> lista;
    unique_ptr<sql::PreparedStatement> s(
        globalCon->prepareStatement("CALL SP_CONSULTAR_PRODUCTOS_FILTRADO(?, 'EXCLUIR')"));
    bindArgs(s.get(), vector<Arg>{busqueda});
    {
        unique_ptr<sql::ResultSet> r(s->executeQuery());
        while (r->next()) {
            if (columna(r.get(), "ESTADO") != "ACTIVO") continue;
            ProductoLista p;
            p.id = columna(r.get(), "ID_PRODUCTO");
            p.nombre = columna(r.get(), "NOMBRE");
            p.categoria = columna(r.get(), "CATEGORIA");
            p.marca = columna(r.get(), "MARCA");
            p.precio = columna(r.get(), "PRECIO");
            lista.push_back(p);
        }
        r.reset();
    }
    drenarResultados(s.get());
    return lista;
}

vector<CategoriaLista> consultarCategorias(const string &busqueda)
{
    vector<CategoriaLista> lista;
    unique_ptr<sql::PreparedStatement> s(globalCon->prepareStatement("CALL SP_LISTAR_CATEGORIAS()"));
    {
        unique_ptr<sql::ResultSet> r(s->executeQuery());
        while (r->next()) {
            if (columna(r.get(), "ESTADO") != "ACTIVO") continue;
            CategoriaLista c;
            c.id = columna(r.get(), "ID_CATEGORIA");
            c.nombre = columna(r.get(), "NOMBRE");
            if (busqueda.empty() || contieneTexto(c.nombre, busqueda)) lista.push_back(c);
        }
        r.reset();
    }
    drenarResultados(s.get());
    return lista;
}

// Numero de una lista de 1 a maximo. 0 = Enter; -1 = no es un numero de la lista (avisa).
long leerNumeroLista(const string &mensaje, size_t maximo)
{
    const string texto = recortar(leerDatoSeguro(mensaje));
    if (!cin) throw CancelarOperacionException();
    if (texto.empty()) return 0;
    if (valorValido(texto, 0, true)) {
        const size_t n = stoul(texto);
        if (n >= 1 && n <= maximo) return static_cast<long>(n);
    }
    cout << ROJO << "Numero invalido: elija un numero de la lista (1 a " << maximo << ")." << RESET << endl;
    return -1;
}

void avisoLimite(size_t total)
{
    if (total > LIMITE_LISTA)
        cout << "Se muestran las primeras " << LIMITE_LISTA << " de " << total
             << ". Refine la busqueda para ver las demas." << endl;
}

// Busca producto por nombre o codigo (1), categoria (2) o marca (3) y elige de la lista numerada.
// Enter en el modo o en el texto = cancelar (nullopt). Sin resultados, o numero invalido: se vuelve a buscar.
optional<ProductoLista> elegirProducto()
{
    for (;;) {
        cout << "Buscar producto por: 1. Nombre o codigo 2. Categoria 3. Marca" << endl;
        const string modo = recortar(leerDatoSeguro("Modo (1-3, Enter = cancelar): "));
        if (!cin) throw CancelarOperacionException();
        if (modo.empty()) return nullopt;
        if (modo != "1" && modo != "2" && modo != "3") {
            cout << ROJO << "Valor invalido: elija 1, 2 o 3." << RESET << endl;
            continue;
        }
        const string etiqueta = modo == "1" ? "Nombre o codigo" : modo == "2" ? "Categoria" : "Marca";
        const string texto = recortar(leerDatoSeguro(etiqueta + " a buscar (Enter = cancelar): "));
        if (!cin) throw CancelarOperacionException();
        if (texto.empty()) return nullopt;
        if (texto.size() > LARGO_BUSQUEDA) {
            cout << ROJO << "Texto demasiado largo: maximo " << LARGO_BUSQUEDA << " caracteres." << RESET << endl;
            continue;
        }
        // Nombre o codigo: la base filtra. Categoria o marca: se trae todo y se filtra por ese campo.
        vector<ProductoLista> lista;
        for (const ProductoLista &p : consultarProductos(modo == "1" ? texto : string())) {
            if (modo == "1" || (modo == "2" && contieneTexto(p.categoria, texto)) ||
                (modo == "3" && contieneTexto(p.marca, texto)))
                lista.push_back(p);
        }
        if (lista.empty()) {
            cout << ROJO << "Sin resultados para '" << texto << "'. Pruebe otra busqueda." << RESET << endl;
            continue;
        }
        const size_t visibles = min(lista.size(), LIMITE_LISTA);
        cout << "Coincidencias: " << lista.size() << endl;
        for (size_t i = 0; i < visibles; ++i) {
            const ProductoLista &p = lista[i];
            cout << "  " << i + 1 << ". " << p.nombre << " | " << p.categoria << " | " << p.marca << " | $"
                 << p.precio << endl;
        }
        avisoLimite(lista.size());
        const long n = leerNumeroLista("Numero de la lista (Enter = buscar de nuevo): ", visibles);
        if (n <= 0) continue;
        const ProductoLista &elegido = lista[static_cast<size_t>(n) - 1];
        cout << VERDE << "Producto: " << elegido.nombre << " (#" << elegido.id << ")" << RESET << endl;
        return elegido;
    }
}

// Categoria de una lista numerada (activas). Enter en el texto = todas; Enter en el numero = cancelar.
optional<CategoriaLista> elegirCategoria()
{
    for (;;) {
        const string texto = recortar(leerDatoSeguro("Categoria a buscar (Enter = todas): "));
        if (!cin) throw CancelarOperacionException();
        const vector<CategoriaLista> lista = consultarCategorias(texto);
        if (lista.empty()) {
            cout << ROJO << "Sin categorias para '" << texto << "'. Pruebe otra busqueda." << RESET << endl;
            continue;
        }
        const size_t visibles = min(lista.size(), LIMITE_LISTA);
        for (size_t i = 0; i < visibles; ++i)
            cout << "  " << i + 1 << ". " << lista[i].nombre << " (#" << lista[i].id << ")" << endl;
        avisoLimite(lista.size());
        const long n = leerNumeroLista("Numero de la categoria (Enter = cancelar): ", visibles);
        if (n == 0) return nullopt;
        if (n < 0) continue;
        const CategoriaLista &elegida = lista[static_cast<size_t>(n) - 1];
        cout << VERDE << "Categoria: " << elegida.nombre << " (#" << elegida.id << ")" << RESET << endl;
        return elegida;
    }
}

// Lista numerada de marcas activas, filtrada por nombre.
optional<CategoriaLista> elegirMarca()
{
    for (;;) {
        const string texto = recortar(leerDatoSeguro("Marca a buscar (Enter = todas): "));
        if (!cin) throw CancelarOperacionException();
        vector<CategoriaLista> lista;
        unique_ptr<sql::PreparedStatement> s(globalCon->prepareStatement("CALL 45_SP_LISTAR_MARCAS_PROMOCION()"));
        {
            unique_ptr<sql::ResultSet> r(s->executeQuery());
            while (r->next()) {
                CategoriaLista marca;
                marca.id = columna(r.get(), "ID_MARCA");
                marca.nombre = columna(r.get(), "NOMBRE");
                if (texto.empty() || contieneTexto(marca.nombre, texto)) lista.push_back(marca);
            }
        }
        drenarResultados(s.get());
        if (lista.empty()) {
            cout << ROJO << "Sin marcas para '" << texto << "'. Pruebe otra busqueda." << RESET << endl;
            continue;
        }
        const size_t visibles = min(lista.size(), LIMITE_LISTA);
        for (size_t i = 0; i < visibles; ++i)
            cout << "  " << i + 1 << ". " << lista[i].nombre << " (#" << lista[i].id << ")" << endl;
        avisoLimite(lista.size());
        const long n = leerNumeroLista("Numero de la marca (Enter = cancelar): ", visibles);
        if (n == 0) return nullopt;
        if (n < 0) continue;
        const CategoriaLista &elegida = lista[static_cast<size_t>(n) - 1];
        cout << VERDE << "Marca: " << elegida.nombre << " (#" << elegida.id << ")" << RESET << endl;
        return elegida;
    }
}

void crearPromocionUI()
{
    const string nombre = pedirTexto("Nombre de la promocion: ", "", true);
    const string inicio = pedirFecha("Desde (YYYY-MM-DD): ", "", true);
    const string fin = pedirFecha("Hasta (YYYY-MM-DD): ", "", true);
    const string alcance = pedirAlcance("");
    Arg categoria, producto, marca;
    if (alcance == "2") {
        const auto elegida = elegirCategoria();
        if (!elegida) {
            cout << "Operacion cancelada: no se creo la promocion." << endl;
            return;
        }
        categoria = elegida->id;
    }
    if (alcance == "3") {
        const auto elegido = elegirProducto();
        if (!elegido) {
            cout << "Operacion cancelada: no se creo la promocion." << endl;
            return;
        }
        producto = elegido->id;
    }
    if (alcance == "4") {
        const auto elegida = elegirMarca();
        if (!elegida) {
            cout << "Operacion cancelada: no se creo la promocion." << endl;
            return;
        }
        marca = elegida->id;
    }
    const string inicial = pedirDato("Inicial minima (%, Enter = de la politica): ", "", false, false, 2, false);
    const string plazo = pedirDato("Plazo maximo (meses, Enter = de la politica): ", "", false, false, 0, true);
    const auto descuento = pedirDescuento(Promocion{});
    const vector<Arg> args{nombre, inicio, fin, categoria, producto, inicialGuardada(inicial), valorOpcional(plazo),
                           marca, descuento.first, descuento.second};
    const auto fila = llamar("CALL 45_SP_CREAR_PROMOCION_V3(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", args, {"ID_PROMOCION"});
    if (fila.empty()) {
        cout << ROJO << "La base no devolvio la promocion creada." << RESET << endl;
        return;
    }
    cout << VERDE << "Promocion creada: #" << fila[0] << " (inactiva)." << RESET << endl;
    mostrarAlcanceUI(fila[0]);
}

// Enter en nombre, fechas, alcance o inicial/plazo deja el valor actual. Alcance: Enter = el actual;
// si el alcance no cambia, pregunta si cambia el producto, categoria o marca (Enter = no). "-" quita la
// inicial o el plazo propios (de la politica).
void editarPromocionUI(const Promocion &p)
{
    const string nombre = pedirTexto("Nombre [" + p.nombre + "]: ", p.nombre, false);
    const string inicio = pedirFecha("Desde (YYYY-MM-DD) [" + p.inicio + "]: ", p.inicio, false);
    const string fin = pedirFecha("Hasta (YYYY-MM-DD) [" + p.fin + "]: ", p.fin, false);
    const string alcanceActual = !p.idProducto.empty() ? "3" : !p.idMarca.empty() ? "4" : !p.idCategoria.empty() ? "2" : "1";
    const string alcance = pedirAlcance(alcanceActual);
    const bool cambiaAlcance = alcance != alcanceActual;
    Arg categoria, producto, marca; // NULL = sin ese alcance
    if (alcance == "2") {
        if (!cambiaAlcance && !confirmar("Cambiar la categoria " + p.nombreAlcance + " (#" + p.idCategoria + ")? (s/n) [n]: ")) {
            categoria = p.idCategoria;
        } else {
            const auto elegida = elegirCategoria();
            if (!elegida) {
                cout << "Operacion cancelada: no se cambio nada." << endl;
                return;
            }
            categoria = elegida->id;
        }
    } else if (alcance == "3") {
        if (!cambiaAlcance && !confirmar("Cambiar el producto " + p.nombreAlcance + " (#" + p.idProducto + ")? (s/n) [n]: ")) {
            producto = p.idProducto;
        } else {
            const auto elegido = elegirProducto();
            if (!elegido) {
                cout << "Operacion cancelada: no se cambio nada." << endl;
                return;
            }
            producto = elegido->id;
        }
    }
    if (alcance == "4") {
        if (!cambiaAlcance && !confirmar("Cambiar la marca " + p.nombreAlcance + " (#" + p.idMarca + ")? (s/n) [n]: ")) {
            marca = p.idMarca;
        } else {
            const auto elegida = elegirMarca();
            if (!elegida) {
                cout << "Operacion cancelada: no se cambio nada." << endl;
                return;
            }
            marca = elegida->id;
        }
    }
    const string iniActual = p.inicialMin.empty() ? "-" : formatoPct(aCentesimas(p.inicialMin));
    const string plzActual = p.plazoMax.empty() ? "-" : p.plazoMax;
    const string ini = pedirDato("Inicial minima (%, - = de la politica) [" + iniActual + "]: ", iniActual, false, true, 2, false);
    const string plz = pedirDato("Plazo maximo (meses, - = de la politica) [" + plzActual + "]: ", plzActual, false, true, 0, true);
    const auto descuento = pedirDescuento(p);
    const vector<Arg> args{p.id, nombre, inicio, fin, categoria, producto, inicialGuardada(ini), valorOpcional(plz),
                           marca, descuento.first, descuento.second};
    llamar("CALL 45_SP_EDITAR_PROMOCION_V3(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", args, {"ID_PROMOCION"});
    cout << VERDE << "Promocion editada: #" << p.id << "." << RESET << endl;
    mostrarAlcanceUI(p.id);
}

void validarPromocionUI(const string &id)
{
    const Validacion v = leerValidacion("CALL 45_SP_VALIDAR_PROMOCION(?)", {id});
    if (!v.hayFila) {
        cout << ROJO << "No se pudo validar: la base no devolvio resultado." << RESET << endl;
        return;
    }
    if (v.resultado == "VALIDO") {
        cout << VERDE << "Promocion VALIDA: sin huecos, solapes ni promociones pisadas." << RESET << endl;
        return;
    }
    if (v.resultado != "INVALIDO") {
        cout << ROJO << "Resultado de validar no reconocido: '" << v.resultado << "'." << RESET << endl;
        return;
    }
    cout << ROJO << "Promocion INVALIDA: " << v.huecos << " hueco(s), " << v.solapes << " solape(s) y " << v.promos
         << " promocion(es) pisada(s)." << RESET << endl;
    mostrarListaValidacion(v);
}

void activarPromocionUI(const string &id)
{
    if (!confirmar("Activar la promocion #" + id + "? (s/n): ")) {
        cout << "Operacion cancelada: no se cambio nada." << endl;
        return;
    }
    try {
        llamar("CALL 45_SP_ACTIVAR_PROMOCION(?)", {id}, {"RESULTADO"});
    } catch (const sql::SQLException &e) {
        const string mensaje = e.what();
        cout << ROJO << mensaje << RESET << endl;
        // Solo la tabla con huecos o solapes muestra la lista; otro error (solape, vencida) queda tal cual.
        if (esTablaInvalida(mensaje)) {
            cout << "Lista de huecos y solapes:" << endl;
            try {
                mostrarListaValidacion(leerValidacion("CALL 45_SP_VALIDAR_PROMOCION(?)", {id}));
            } catch (const sql::SQLException &e2) {
                cout << ROJO << e2.what() << RESET << endl;
            }
        }
        return;
    }
    cout << VERDE << "Promocion activada: #" << id << "." << RESET << endl;
}

void desactivarPromocionUI(const string &id)
{
    if (!confirmar("Desactivar la promocion #" + id + "? (s/n): ")) {
        cout << "Operacion cancelada: no se cambio nada." << endl;
        return;
    }
    llamar("CALL 45_SP_DESACTIVAR_PROMOCION(?)", {id}, {"RESULTADO"});
    cout << VERDE << "Promocion desactivada: #" << id << "." << RESET << endl;
}

void acortarPromocionUI(const string &id)
{
    const string nueva = pedirFecha("Nueva fecha de fin (YYYY-MM-DD): ", "", true);
    llamar("CALL 45_SP_ACORTAR_PROMOCION(?, ?)", {id, nueva}, {"RESULTADO"});
    cout << VERDE << "Fecha de fin acortada: #" << id << " hasta " << nueva << "." << RESET << endl;
}

// true si se borro (la promocion deja de existir).
bool borrarPromocionUI(const string &id)
{
    if (!confirmar("Borrar la promocion #" + id + " y sus tasas? (s/n): ")) {
        cout << "Operacion cancelada: no se cambio nada." << endl;
        return false;
    }
    llamar("CALL 45_SP_BORRAR_PROMOCION(?)", {id}, {"RESULTADO"});
    cout << VERDE << "Promocion borrada: #" << id << "." << RESET << endl;
    return true;
}

// Submenu de una promocion: relee su cabecera y tabla en cada vuelta.
void administrarPromocionUI(const string &id)
{
    const vector<string> opciones = {"Ver datos y tabla de tasas", "Editar datos", "Agregar tasa", "Cambiar tasa",
                                     "Borrar tasa", "Validar", "Activar", "Desactivar", "Acortar fecha de fin",
                                     "Borrar", "Volver"};
    int opcion = 0;
    while (true) {
        Promocion p;
        vector<Tasa> tasas;
        try {
            leerPromocion(id, p, tasas);
        } catch (const sql::SQLException &e) {
            cout << ROJO << e.what() << RESET << endl;
            return;
        }
        cout << "\n=== PROMOCION #" << id << " ===" << endl;
        for (size_t i = 0; i < opciones.size(); ++i) cout << i + 1 << ". " << opciones[i] << endl;
        cout << "=========================" << endl;
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            return;
        }
        bool fin = false;
        switch (opcion) {
            case 1: mostrarPromocion(p, tasas); break;
            case 2: intentar([&]() { editarPromocionUI(p); }); break;
            case 3: intentar([&]() { agregarTasaUI("CALL 45_SP_AGREGAR_TASA_PROMOCION(?, ?, ?, ?, ?, ?)", {Arg(id)}); }); break;
            case 4: intentar([&]() { cambiarTasaUI(tasas, "CALL 45_SP_CAMBIAR_TASA_PROMOCION(?, ?, ?, ?, ?, ?)", "en la promocion"); }); break;
            case 5: intentar([&]() { borrarTasaUI("CALL 45_SP_BORRAR_TASA_PROMOCION(?)"); }); break;
            case 6: intentar([&]() { validarPromocionUI(id); }); break;
            case 7: intentar([&]() { activarPromocionUI(id); }); break;
            case 8: intentar([&]() { desactivarPromocionUI(id); }); break;
            case 9: intentar([&]() { acortarPromocionUI(id); }); break;
            case 10: intentar([&]() { fin = borrarPromocionUI(id); }); break;
            case 11: return;
            default: cout << ROJO << "Opcion no valida." << RESET << endl; break;
        }
        if (fin) return;
    }
}

void promocionesUI()
{
    const vector<string> opciones = {"Listar promociones", "Crear promocion", "Ver o administrar una promocion", "Volver"};
    int opcion = 0;
    while (true) {
        cout << "\n=== PROMOCIONES DE CREDITO ===" << endl;
        for (size_t i = 0; i < opciones.size(); ++i) cout << i + 1 << ". " << opciones[i] << endl;
        cout << "==============================" << endl;
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            return;
        }
        switch (opcion) {
            case 1: intentar([]() { listarPromocionesUI(); }); pausar(); break;
            case 2: intentar([]() { crearPromocionUI(); }); break;
            case 3: intentar([]() {
                cout << "Enter vacio = listar promociones." << endl;
                string id;
                while (id.empty()) {
                    id = pedirDato("ID de la promocion: ", "", false, false, 0, true);
                    if (id.empty()) listarPromocionesUI();
                }
                administrarPromocionUI(id);
            }); break;
            case 4: return;
            default: cout << ROJO << "Opcion no valida." << RESET << endl; break;
        }
    }
}

} // namespace

void reglasCreditoUI()
{
    const vector<string> opciones = {"Ver politica vigente", "Editar borrador", "Promociones", "Volver"};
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
            case 3: promocionesUI(); break;
            case 4: return;
            default: cout << ROJO << "Opcion no valida." << RESET << endl; break;
        }
    }
}
