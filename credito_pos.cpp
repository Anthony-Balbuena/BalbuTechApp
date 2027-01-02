#include "credito_pos.h"

#include <ctime>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

#include <cppconn/exception.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>
#include <cppconn/resultset_metadata.h>

#include "calculadora_credito.h"
#include "colores.h"
#include "database.h"
#include "roles.h"
#include "seguridad.h"
#include "sesion.h"
#include "tabla.h"

using namespace std;

// Reglas y flujo: ver credito_pos.h y odd/tasks/credito-cuotas.md (C3-B).

namespace {

const string MOTIVO_SIN_CEDULA = "EL CLIENTE NECESITA CEDULA PARA COMPRAR FIADO.";
const string MOTIVO_ANTIGUEDAD = "EL CLIENTE TIENE MENOS DE 6 MESES EN SU EMPLEO ACTUAL: NO CALIFICA PARA VENTA FIADA.";

struct Cotizacion {
    string estado;
    string motivo;
    string precio;
    string inicialMinima;
    string capital;
    string tasa;
    string plazoMaximo;
    bool requiereAprobacion = false;
};

string columna(sql::ResultSet *r, const string &nombre)
{
    return r->isNull(nombre) ? "" : string(r->getString(nombre));
}

string tasaDosDecimales(const string &texto)
{
    TasaMicro tasa = 0;
    if (!parsearDecimal(texto, 6, tasa) || tasa < 0) return texto;
    return formatearMonto(tasa / 10000 + (tasa % 10000 >= 5000 ? 1 : 0));
}

// (T2, topes-credito S5) Las columnas de categoria y origen llegan al final del
// resultado. Tras una vuelta atras de la migracion no existen: se leen solo si estan.
bool tieneColumna(sql::ResultSet *r, const string &nombre)
{
    sql::ResultSetMetaData *meta = r->getMetaData();
    for (unsigned int i = 1; i <= meta->getColumnCount(); ++i)
        if (meta->getColumnLabel(i) == nombre) return true;
    return false;
}

// (T2, topes-credito S5) Categoria del cliente, su tope y de donde sale: "de la categoria"
// o "manual" con el motivo que guardo el gerente.
void mostrarCategoriaTope(sql::ResultSet *r)
{
    if (!tieneColumna(r, "CATEGORIA") || !tieneColumna(r, "ORIGEN_TOPE")) return;
    const string categoria = columna(r, "CATEGORIA");
    const string tope = columna(r, "ORIGEN_TOPE") == "MANUAL" ? columna(r, "TOPE_MANUAL")
                                                              : columna(r, "TOPE_CATEGORIA");
    if (categoria.empty() || tope.empty()) return;
    cout << "Categoria de credito: " << categoria << " | Tope de credito: RD$" << tope;
    if (columna(r, "ORIGEN_TOPE") == "MANUAL") {
        const string motivo = columna(r, "TOPE_MANUAL_MOTIVO");
        cout << " (manual: " << (motivo.empty() ? "sin motivo" : motivo) << ")" << endl;
    } else {
        cout << " (de la categoria)" << endl;
    }
}

Fecha fechaDeHoy()
{
    time_t t = time(nullptr);
    tm local{};
#ifdef _WIN32
    localtime_s(&local, &t);
#else
    localtime_r(&t, &local);
#endif
    return {local.tm_year + 1900, local.tm_mon + 1, local.tm_mday};
}

bool leerMonto(const string &mensaje, Centavos &out)
{
    for (int intento = 1; intento <= MAX_INTENTOS; ++intento) {
        string texto = leerDatoSeguro(mensaje);
        Centavos v = 0;
        if (parsearDecimal(texto, 2, v) && v >= 0) {
            out = v;
            return true;
        }
        cout << ROJO << "Monto invalido: usa numeros con punto, por ejemplo 3400.50"
             << " (intento " << intento << " de " << MAX_INTENTOS << ")." << RESET << endl;
    }
    return false;
}

bool leerMontoRecibido(Centavos inicial, Centavos &recibido, Centavos &cambio)
{
    for (int intento = 1; intento <= MAX_INTENTOS; ++intento) {
        string texto = leerDatoSeguro("Monto recibido (Enter = RD$" + formatearMonto(inicial) + "): ");
        if (texto.empty()) {
            recibido = inicial;
            cambio = 0;
            return true;
        }
        Centavos valor = 0;
        if (!parsearDecimal(texto, 2, valor) || valor < 0) {
            cout << ROJO << "Monto recibido invalido: usa numeros con punto, por ejemplo 3400.50"
                 << " (intento " << intento << " de " << MAX_INTENTOS << ")." << RESET << endl;
            continue;
        }
        if (valor < inicial) {
            cout << ROJO << "El monto recibido no puede ser menor que la inicial (RD$"
                 << formatearMonto(inicial) << ")." << RESET << endl;
            continue;
        }
        recibido = valor;
        cambio = valor - inicial;
        return true;
    }
    return false;
}

string lineasJson(const vector<LineaFiado> &lineas)
{
    string out = "[";
    for (size_t i = 0; i < lineas.size(); ++i) {
        if (i > 0) out += ",";
        out += "{\"producto\":" + to_string(lineas[i].idProducto) +
               ",\"monto\":\"" + formatearMonto(lineas[i].monto) + "\"";
        if (lineas[i].idPromocion > 0) out += ",\"promo\":" + to_string(lineas[i].idPromocion);
        out += "}";
    }
    return out + "]";
}

bool cotizar(const string &json, int idCliente, Centavos inicial, int plazo, const string &frecuencia, Cotizacion &q)
{
    try {
        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL 45_SP_COTIZAR_FINANCIAMIENTO(?, ?, ?, ?, ?)"));
        p->setString(1, json);
        p->setInt(2, idCliente);
        p->setString(3, formatearMonto(inicial));
        p->setInt(4, plazo);
        p->setString(5, frecuencia);
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        bool hay = r->next();
        if (hay) {
            q.estado = columna(r.get(), "ESTADO");
            q.motivo = columna(r.get(), "MOTIVO");
            q.precio = columna(r.get(), "PRECIO_TOTAL");
            q.inicialMinima = columna(r.get(), "INICIAL_MINIMA");
            q.capital = columna(r.get(), "CAPITAL");
            q.tasa = columna(r.get(), "TASA_ANUAL");
            q.plazoMaximo = columna(r.get(), "PLAZO_MAXIMO");
            q.requiereAprobacion = columna(r.get(), "REQUIERE_APROBACION") == "1";
        }
        r.reset();
        drenarResultados(p.get());
        if (!hay) {
            cout << ROJO << "La base no devolvio la cotizacion." << RESET << endl;
            return false;
        }
        return true;
    } catch (const sql::SQLException &e) {
        cout << ROJO << "No se pudo cotizar: " << e.what() << RESET << endl;
        return false;
    }
}

void mostrarDetalleCotizacion(const string &json, int idCliente, Centavos inicial, int plazo, const string &frecuencia)
{
    try {
        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL 45_SP_DETALLE_COTIZACION(?, ?, ?, ?, ?)"));
        p->setString(1, json);
        p->setInt(2, idCliente);
        p->setString(3, formatearMonto(inicial));
        p->setInt(4, plazo);
        p->setString(5, frecuencia);
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        vector<string> detalle;
        while (r->next()) {
            string linea = columna(r.get(), "NOMBRE_PRODUCTO") + ": ";
            if (r->isNull("ID_PROMOCION")) linea += "politica general";
            else {
                const string alcance = columna(r.get(), "ALCANCE");
                linea += "promocion \"" + columna(r.get(), "NOMBRE_PROMOCION") + "\"";
                if (alcance == "MARCA") linea += " (marca " + columna(r.get(), "NOMBRE_ALCANCE") + ")";
                else if (alcance == "CATEGORIA") linea += " (categoria " + columna(r.get(), "NOMBRE_ALCANCE") + ")";
                else if (alcance == "PRODUCTO") linea += " (producto " + columna(r.get(), "NOMBRE_ALCANCE") + ")";
                else linea += " (general)";
            }
            detalle.push_back(linea + " " + tasaDosDecimales(columna(r.get(), "TASA_ANUAL")) + "%");
        }
        r.reset();
        drenarResultados(p.get());
        for (const string &linea : detalle) cout << linea << endl;
    } catch (const sql::SQLException &) {
        // El detalle es opcional: una base anterior puede no tener la rutina.
    }
}

int mostrarCondicionesPrevias(const string &json, int idCliente)
{
    try {
        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL 45_SP_CONDICIONES_PREVIAS(?, ?)"));
        p->setString(1, json);
        p->setInt(2, idCliente);
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        vector<string> detalle;
        string inicial, porcentaje;
        int maximo = 0;
        while (r->next()) {
            string linea = columna(r.get(), "NOMBRE_PRODUCTO") + ": ";
            if (r->isNull("ID_PROMOCION")) linea += "politica general";
            else {
                string alcance = columna(r.get(), "ALCANCE");
                string nombre = columna(r.get(), "NOMBRE_ALCANCE");
                linea += "promocion \"" + columna(r.get(), "NOMBRE_PROMOCION") + "\"";
                if (alcance == "MARCA") linea += " (marca " + nombre + ")";
                else if (alcance == "CATEGORIA") linea += " (categoria " + nombre + ")";
                else if (alcance == "PRODUCTO") linea += " (producto " + nombre + ")";
                else linea += " (general)";
            }
            detalle.push_back(linea);
            inicial = columna(r.get(), "INICIAL_MINIMA");
            porcentaje = columna(r.get(), "INICIAL_MINIMA_PCT");
            maximo = r->getInt("PLAZO_MAXIMO");
        }
        r.reset();
        drenarResultados(p.get());
        if (detalle.empty() || maximo < 1) return 0;
        while (porcentaje.size() > 1 && porcentaje.back() == '0' && porcentaje.find('.') != string::npos) porcentaje.pop_back();
        if (!porcentaje.empty() && porcentaje.back() == '.') porcentaje.pop_back();
        cout << "\n--- CONDICIONES DISPONIBLES ---" << endl;
        for (const string &linea : detalle) cout << linea << endl;
        cout << "Inicial minima: RD$" << inicial << " (" << porcentaje << "%)\n"
             << "Plazo maximo:   " << maximo << " meses" << endl;
        return maximo;
    } catch (const sql::SQLException &) {
        return 0;
    }
}

bool cargarCedula(int idCliente, bool confirmar = false)
{
    string cedula = leerDatoSeguro("Cedula del cliente (11 digitos, Enter = cancelar): ");
    if (cedula.empty()) return false;
    if (confirmar) {
        string respuesta = leerDatoSeguro("Guardar cedula? (s/n): ");
        if (respuesta != "s" && respuesta != "S") return false;
    }
    try {
        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL SP_ACTUALIZAR_CLIENTES(?, NULL, NULL, NULL, NULL, ?)"));
        p->setInt(1, idCliente);
        p->setString(2, cedula);
        string msg = Recogermensaje(p.get());
        drenarResultados(p.get());
        if (msg.rfind("EXITO", 0) == 0) {
            cout << VERDE << "Cedula cargada." << RESET << endl;
            return true;
        }
        cout << ROJO << msg << RESET << endl;
    } catch (const sql::SQLException &e) {
        cout << ROJO << e.what() << RESET << endl;
    }
    return false;
}

// S27: despues de guardar el perfil, informar el monto; S40: rechazar
// antes del carrito solo por el motivo de antiguedad devuelto por la base.
bool mostrarMontoMaximo(int idCliente, bool mostrarDetalle)
{
    bool permiteContinuar = true;
    try {
        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL 45_SP_MONTO_MAXIMO_FIAR(?)"));
        p->setInt(1, idCliente);
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        if (r->next()) {
            const string motivo = columna(r.get(), "MOTIVO");
            if (motivo == MOTIVO_ANTIGUEDAD) {
                cout << '\n' << ROJO << "El cliente tiene menos de 6 meses en su empleo actual: no califica para venta fiada." << RESET << endl;
                permiteContinuar = false;
            } else if (mostrarDetalle) {
            cout << "Cliente #" << idCliente << " | Cedula " << columna(r.get(), "CEDULA")
                 << " | " << columna(r.get(), "NOMBRE") << endl;
            mostrarCategoriaTope(r.get());
            const string capacidad = columna(r.get(), "CAPACIDAD_MENSUAL");
            const string disponible = columna(r.get(), "DISPONIBLE_LIMITE");
            if (!capacidad.empty() && !disponible.empty())
                cout << "Puede pagar por mes hasta: RD$" << capacidad
                     << " (30% del ingreso menos lo que ya paga)" << endl
                     << "Limite de credito disponible: RD$" << disponible << endl;
            const string monto = columna(r.get(), "MONTO_MAXIMO");
            if (!monto.empty())
                cout << VERDE << "Se le puede fiar en total hasta: RD$" << monto << RESET << endl;
            else
                cout << "No se puede calcular cuanto se le puede fiar en total: " << motivo << endl;
            }
        }
        r.reset();
        drenarResultados(p.get());
    } catch (const sql::SQLException &) {
        cout << ROJO << "No se pudo verificar si el cliente califica. Intente de nuevo." << RESET << endl;
        return false;
    }
    return permiteContinuar;
}

void mostrarCotizacion(const Cotizacion &q)
{
    cout << "\n--- CONDICIONES ---" << endl;
    cout << "Precio total:   RD$" << q.precio << endl;
    cout << "Inicial minima: RD$" << q.inicialMinima << endl;
    cout << "A financiar:    RD$" << q.capital << endl;
    cout << "Tasa anual:     " << tasaDosDecimales(q.tasa) << " %" << endl;
    cout << "Plazo maximo:   " << q.plazoMaximo << " meses" << endl;
}

void mostrarCuotas(const vector<Cuota> &cuotas)
{
    const size_t W_N = 4, W_F = 10, W_M = 12;
    const size_t ANCHO = W_N + W_F + 3 * W_M + 4 * 3;
    cout << "\n--- SIMULACION DE CUOTAS ---\n"
         << tablaCelda("N", W_N) << " | " << tablaCelda("VENCE", W_F) << " | "
         << tablaCelda("CAPITAL", W_M) << " | " << tablaCelda("INTERES", W_M) << " | "
         << tablaCelda("CUOTA", W_M) << "\n" << tablaLinea(ANCHO) << "\n";
    Centavos capital = 0, interes = 0;
    for (const Cuota &c : cuotas) {
        capital += c.capital;
        interes += c.interes;
        cout << tablaCelda(to_string(c.numero), W_N) << " | "
             << tablaCelda(formatearFecha(c.vencimiento), W_F) << " | "
             << tablaCelda(formatearMonto(c.capital), W_M) << " | "
             << tablaCelda(formatearMonto(c.interes), W_M) << " | "
             << tablaCelda(formatearMonto(c.total()), W_M) << "\n";
    }
    cout << tablaLinea(ANCHO) << "\n"
         << "Total capital RD$" << formatearMonto(capital)
         << " | total interes RD$" << formatearMonto(interes)
         << " | total a pagar en cuotas RD$" << formatearMonto(capital + interes) << endl;
}

// Excepcion gerencial (S18, T6a2b): la clave se deriva igual que en el login y
// la base la verifica, con el mismo bloqueo por intentos. El token de un uso
// queda ligado a esta propuesta exacta (cliente, carrito, inicial, plazo,
// frecuencia y tasa) y al motivo; el alta lo rechaza si algo cambia.
bool autorizarSupervisor(const string &usuario, const string &clave, const PlanFiado &plan,
                         const string &lineas, const string &motivo, string &token, string &mensaje)
{
    try {
        string sal, formato;
        int iter = 0;
        {
            unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
                "CALL SP_LOGIN_PARAMETROS(?)"));
            p->setString(1, usuario);
            unique_ptr<sql::ResultSet> r(p->executeQuery());
            if (r->next()) {
                sal = columna(r.get(), "SAL");
                iter = r->getInt("ITER");
                formato = columna(r.get(), "FORMATO");
            }
            r.reset();
            drenarResultados(p.get());
        }
        if (formato == "SHA256") {
            mensaje = "El supervisor tiene que iniciar sesion una vez antes de poder autorizar.";
            return false;
        }
        string credencial;
        if (!derivarClaveLogin(clave, sal, iter, credencial)) {
            mensaje = "No se pudo derivar la clave.";
            return false;
        }
        string resultado, minutos;
        {
            unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
                "CALL 45_SP_AUTORIZAR_CREDITO(?, ?, ?, ?, ?, ?, ?, ?, ?)"));
            p->setString(1, usuario);
            p->setString(2, credencial);
            p->setInt(3, plan.idCliente);
            p->setString(4, lineas);
            p->setString(5, formatearMonto(plan.inicial));
            p->setInt(6, plan.plazoMeses);
            p->setString(7, plan.frecuencia);
            p->setString(8, plan.tasa);
            p->setString(9, motivo);
            unique_ptr<sql::ResultSet> r(p->executeQuery());
            if (r->next()) {
                resultado = columna(r.get(), "RESULTADO");
                minutos = columna(r.get(), "MINUTOS");
                token = columna(r.get(), "TOKEN");
            }
            r.reset();
            drenarResultados(p.get());
        }
        if (resultado == "OK" && token.size() == 64) return true;
        if (resultado == "BLOQUEADO")
            mensaje = "Cuenta del supervisor bloqueada por intentos: espere " + minutos + " minuto(s).";
        else if (resultado == "INACTIVO")
            mensaje = "Ese usuario esta inactivo.";
        else if (resultado == "SIN_PERMISO")
            mensaje = "Ese usuario no tiene permiso para aprobar creditos.";
        else if (resultado == "MOTIVO")
            mensaje = "El motivo de la excepcion es obligatorio.";
        else if (resultado == "PROPUESTA")
            mensaje = "La propuesta de credito esta incompleta; vuelva a cotizar.";
        else
            mensaje = "Usuario o clave incorrectos.";
        token.clear();
        return false;
    } catch (const sql::SQLException &e) {
        mensaje = e.what();
        token.clear();
        return false;
    }
}


} // namespace

bool elegirMetodoPago(int &idMetodo, const string &mensaje)
{
    try {
        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL SP_LISTAR_METODOS_PAGO()"));
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        cout << "\n--- METODOS DE PAGO ---" << endl;
        bool hay = false;
        while (r->next()) {
            hay = true;
            cout << r->getInt("ID_METODO_PAGO") << " | " << r->getString("NOMBRE") << endl;
        }
        r.reset();
        drenarResultados(p.get());
        if (!hay) {
            cout << ROJO << "Sin metodos de pago registrados." << RESET << endl;
            return false;
        }
        idMetodo = (int)leerNumeroConIntentos(mensaje, 1, 999999999);
        return true;
    } catch (const sql::SQLException &e) {
        cout << ROJO << e.what() << RESET << endl;
        return false;
    }
}

bool seleccionarClienteCredito(int &idCliente)
{
    try {
        idCliente = (int)leerNumeroConIntentos("ID cliente: ", 1, 999999999);
        bool existe = false;
        {
            unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
                "CALL 45_SP_OBTENER_PERFIL_CREDITO(?)"));
            p->setInt(1, idCliente);
            unique_ptr<sql::ResultSet> r(p->executeQuery());
            existe = r->next();
            if (existe) cout << "Perfil actual: ingreso RD$" << columna(r.get(), "INGRESO_NETO_MENSUAL")
                             << ", inicio laboral " << columna(r.get(), "FECHA_INICIO_EMPLEO") << endl;
            r.reset();
            drenarResultados(p.get());
        }
        if (existe) {
            string actualizar = leerDatoSeguro("Actualizar perfil? (s/n): ");
            if (actualizar != "s" && actualizar != "S") return mostrarMontoMaximo(idCliente, false);
        } else cout << "El cliente no tiene perfil de credito." << endl;
        Centavos ingreso = 0;
        if (!leerMonto("Ingreso neto mensual (RD$): ", ingreso) || ingreso <= 0) return false;
        string fecha = leerDatoSeguro("Fecha inicio laboral (AAAA-MM-DD): ");
        string confirmar = leerDatoSeguro("Guardar perfil? (s/n): ");
        if (confirmar != "s" && confirmar != "S") return false;
        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL 45_SP_GUARDAR_PERFIL_CREDITO(?, ?, ?)"));
        p->setInt(1, idCliente);
        p->setString(2, formatearMonto(ingreso));
        p->setString(3, fecha);
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        bool ok = r->next() && columna(r.get(), "RESULTADO") == "OK";
        r.reset();
        drenarResultados(p.get());
        if (ok) {
            cout << "Perfil de credito guardado." << endl;
            return mostrarMontoMaximo(idCliente, true);
        }
        return false;
    } catch (const sql::SQLException &e) {
        cout << ROJO << e.what() << RESET << endl;
        return false;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
        return false;
    }
}

// (T2, topes-credito S5) Fijar o quitar el tope manual. Solo llega aqui quien tiene
// CREDITO_POLITICAS (la opcion de Ventas lo filtra y la base lo exige de nuevo).
void fijarTopeCreditoUI()
{
    cout << "\n--- FIJAR TOPE DE CREDITO DEL CLIENTE ---" << endl;
    try {
        const int idCliente = (int)leerNumeroConIntentos("ID cliente: ", 1, 999999999);
        bool quitar = false;
        Centavos tope = 0;
        for (int intento = 1;; ++intento) {
            if (intento > MAX_INTENTOS) { cout << "Tope cancelado." << endl; return; }
            string texto = leerDatoSeguro("Tope manual en RD$ (Enter o 0 = quitar el tope manual): ");
            Centavos valor = 0;
            if (texto.empty() || (parsearDecimal(texto, 2, valor) && valor == 0)) { quitar = true; break; }
            if (parsearDecimal(texto, 2, valor) && valor > 0) { tope = valor; break; }
            cout << ROJO << "Monto invalido: usa numeros con punto, por ejemplo 25000.00"
                 << " (intento " << intento << " de " << MAX_INTENTOS << ")." << RESET << endl;
        }
        string motivo;
        for (int intento = 1; motivo.empty(); ++intento) {
            if (intento > MAX_INTENTOS) { cout << "Tope cancelado: falta el motivo." << endl; return; }
            motivo = leerDatoSeguro("Motivo del tope (obligatorio): ");
            if (motivo.find_first_not_of(" \t") == string::npos) {
                motivo.clear();
                cout << ROJO << "El motivo es obligatorio." << RESET << endl;
            }
        }
        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL 45_SP_FIJAR_TOPE_CREDITO_CLIENTE(?, ?, ?)"));
        p->setInt(1, idCliente);
        if (quitar) p->setNull(2, sql::DataType::DECIMAL);
        else p->setString(2, formatearMonto(tope));
        p->setString(3, motivo);
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        const bool ok = r->next() && columna(r.get(), "RESULTADO") == "OK";
        r.reset();
        drenarResultados(p.get());
        if (ok && quitar)
            cout << VERDE << "Tope manual quitado: el cliente vuelve al tope de su categoria." << RESET << endl;
        else if (ok)
            cout << VERDE << "Tope de credito fijado: RD$" << formatearMonto(tope) << " (manual)." << RESET << endl;
    } catch (const sql::SQLException &e) {
        cout << ROJO << e.what() << RESET << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    }
}

bool cotizarFinanciamiento(const vector<LineaFiado> &lineas, int idCliente, PlanFiado &plan)
{
    try {
        const string json = lineasJson(lineas);
        Centavos inicial = 0;
        int plazo = 0;
        int diaPago = 0;
        string frecuencia;
        Frecuencia frec = Frecuencia::Mensual;
        Cotizacion elegida;
        const int plazoPrevio = mostrarCondicionesPrevias(json, idCliente);
        // Si la cotizacion no aplica (limite, inicial, capacidad...), se muestra
        // el motivo y se vuelve a pedir la inicial de la misma compra (S25).
        for (int intento = 1;; ++intento) {
            if (intento > MAX_INTENTOS) { cout << "Cotizacion cancelada." << endl; return false; }
            if (!leerMonto("Inicial (RD$): ", inicial)) return false;
            plazo = (int)leerNumeroConIntentos(plazoPrevio > 0
                ? "Plazo en meses (1 a " + to_string(plazoPrevio) + "): "
                : "Plazo en meses: ", 1, plazoPrevio > 0 ? plazoPrevio : 600);
            string f = leerDatoSeguro("Frecuencia: 1 = mensual, 2 = quincenal: ");
            if (f != "1" && f != "2") { cout << "Frecuencia invalida." << endl; continue; }
            frecuencia = f == "1" ? "MENSUAL" : "QUINCENAL";
            frec = f == "1" ? Frecuencia::Mensual : Frecuencia::Quincenal;
            diaPago = 0;
            string elegirDia = leerDatoSeguro("Elegir dia de pago? (s/n, Enter = no): ");
            if (elegirDia == "s" || elegirDia == "S") {
                if (frec == Frecuencia::Mensual)
                    diaPago = (int)leerNumeroConIntentos("Dia del mes en que paga (1-31): ", 1, 31);
                else {
                    diaPago = 1;
                    cout << "Pagara los 15 y fin de mes desde el mes siguiente." << endl;
                }
            }
            if (!cotizar(json, idCliente, inicial, plazo, frecuencia, elegida)) return false;
            if (elegida.estado == "NO_FINANCIABLE" && elegida.motivo == MOTIVO_SIN_CEDULA) {
                cout << elegida.motivo << endl;
                if (!cargarCedula(idCliente, true) || !cotizar(json, idCliente, inicial, plazo, frecuencia, elegida)) return false;
            }
            if (elegida.estado == "OK") break;
            cout << ROJO << "No se puede financiar: " << elegida.motivo << RESET << endl;
            cout << "Pruebe otra inicial, plazo o frecuencia (intento " << intento << " de "
                 << MAX_INTENTOS << ")." << endl;
        }
        mostrarCotizacion(elegida);
        mostrarDetalleCotizacion(json, idCliente, inicial, plazo, frecuencia);
        struct Alternativa { int plazo; Centavos cuota; Centavos interes; };
        vector<Alternativa> alternativas;
        int maximo = 0;
        try { maximo = stoi(elegida.plazoMaximo); } catch (const exception &) { return false; }
        // S26: la tabla va de 1 mes hasta el plazo elegido.
        for (int mes = 1; mes <= maximo && mes <= plazo; ++mes) {
            Cotizacion q = elegida;
            if (mes != plazo && !cotizar(json, idCliente, inicial, mes, frecuencia, q)) return false;
            if (q.estado != "OK") continue;
            Centavos capital = 0;
            TasaMicro tasa = 0;
            if (!parsearDecimal(q.capital, 2, capital) || !parsearDecimal(q.tasa, 6, tasa)) return false;
            ResultadoCuotas c = calcularCuotas({capital, mes, frec, tasa, fechaDeHoy(), diaPago});
            if (!c.ok || c.cuotas.empty()) continue;
            Centavos interes = 0;
            for (const Cuota &cuota : c.cuotas) {
                if (cuota.interes > INT64_MAX - interes) return false;
                interes += cuota.interes;
            }
            alternativas.push_back({mes, c.cuotas.front().total(), interes});
        }
        Centavos interesElegido = -1;
        for (const auto &a : alternativas) if (a.plazo == plazo) interesElegido = a.interes;
        if (interesElegido < 0) { cout << "No se pudo calcular el plazo elegido." << endl; return false; }
        cout << "\n--- TABLA DE ALTERNATIVAS ---\nPlazo | Cuota | Interes total | Ahorro\n";
        for (const auto &a : alternativas)
            cout << (a.plazo == plazo ? "* " : "  ") << a.plazo << " | RD$" << formatearMonto(a.cuota)
                 << " | RD$" << formatearMonto(a.interes) << " | "
                 << (a.plazo == plazo ? "—" : "RD$" + formatearMonto(interesElegido - a.interes)) << endl;

        bool aplica = false, requiere = elegida.requiereAprobacion;
        string recomendada = elegida.tasa;
        auto evaluar = [&](const string &tasa, bool mostrarBanda) -> bool {
            unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
                "CALL 45_SP_EVALUAR_TASA_CANDIDATA(?, ?, ?, ?, ?, ?)"));
            p->setString(1, json); p->setInt(2, idCliente); p->setString(3, formatearMonto(inicial));
            p->setInt(4, plazo); p->setString(5, frecuencia); p->setString(6, tasa);
            unique_ptr<sql::ResultSet> r(p->executeQuery());
            if (!r->next()) { r.reset(); drenarResultados(p.get()); return false; }
            string resultado = columna(r.get(), "RESULTADO");
            aplica = resultado == "APLICA";
            bool requiereEvaluacion = columna(r.get(), "REQUIERE_APROBACION") == "1";
            if (aplica) requiere = elegida.requiereAprobacion || requiereEvaluacion;
            const string minima = columna(r.get(), "TASA_MINIMA");
            const string maxima = columna(r.get(), "TASA_MAXIMA");
            if (mostrarBanda) {
                recomendada = columna(r.get(), "TASA_RECOMENDADA");
                cout << "Tasa recomendada: " << recomendada << " %\n"
                     << "Tasa minima: " << minima << " %\n"
                     << "Tasa maxima: " << maxima << " %" << endl;
            } else if (resultado == "APLICA") {
                cout << "este cliente se le puede aplicar esa tasa" << endl;
                if (columna(r.get(), "REQUIERE_APROBACION") == "1")
                    cout << "Requiere excepcion gerencial: " << columna(r.get(), "MOTIVO_EXCEPCION") << endl;
            } else {
                TasaMicro valor = 0, minimo = 0, maximo = 0;
                const bool fuera = parsearDecimal(tasa, 6, valor) && parsearDecimal(minima, 6, minimo)
                                   && parsearDecimal(maxima, 6, maximo) && (valor < minimo || valor > maximo);
                if (fuera)
                    cout << ROJO << "Esta tasa no esta dentro del rango del cliente y no se puede aplicar ("
                         << minima << " % a " << maxima << " %)." << RESET << endl
                         << "Se usara una que si aplique: la recomendada (" << recomendada
                         << " %) o pruebe otra dentro del rango." << endl;
                else
                    cout << ROJO << "Esta tasa no se puede aplicar: " << columna(r.get(), "MOTIVO") << RESET << endl;
            }
            r.reset(); drenarResultados(p.get());
            return true;
        };
        if (!evaluar(elegida.tasa, true) || !aplica) return false;
        string seleccionada = elegida.tasa;
        while (true) {
            string tasa = leerDatoSeguro("Tasa candidata (Enter = cancelar, c = confirmar): ");
            if (tasa.empty()) { cout << "Cotizacion cancelada." << endl; return false; }
            if (tasa == "c" || tasa == "C") {
                // S30: decir siempre que tasa queda, sobre todo si se rechazo una.
                if (seleccionada == elegida.tasa)
                    cout << "Se aplica la tasa recomendada: " << seleccionada << " %" << endl;
                else
                    cout << "Se aplica la tasa elegida: " << seleccionada << " %" << endl;
                break;
            }
            TasaMicro valor = 0;
            if (!parsearDecimal(tasa, 6, valor) || valor < 0) { cout << "Tasa invalida." << endl; continue; }
            if (!evaluar(tasa, false)) return false;
            if (aplica) seleccionada = tasa;
        }
        plan = PlanFiado{};
        plan.idCliente = idCliente;
        if (!parsearDecimal(elegida.precio, 2, plan.precio)) return false;
        plan.inicial = inicial;
        plan.plazoMeses = plazo;
        plan.diaPago = diaPago;
        plan.frecuencia = frecuencia;
        plan.tasa = seleccionada;
        cout << "Tasa seleccionada: " << plan.tasa << " %" << endl;
        Centavos capital = 0;
        TasaMicro tasa = 0;
        if (!parsearDecimal(elegida.capital, 2, capital) || !parsearDecimal(plan.tasa, 6, tasa)) return false;
        ResultadoCuotas cuotas = calcularCuotas({capital, plazo, frec, tasa, fechaDeHoy(), diaPago});
        if (!cuotas.ok) { cout << ROJO << cuotas.error << RESET << endl; return false; }
        mostrarCuotas(cuotas.cuotas);
        if (frec == Frecuencia::Quincenal) {
            cout << "Quincenal: se paga el 15 y el ultimo dia de cada mes; por eso no se elige el dia de pago." << endl;
            if (diaPago != 0)
                cout << "Como pidio elegir el dia, empieza el 15 del mes siguiente." << endl;
            else
                cout << "La primera cuota es la proxima de esas fechas despues de hoy." << endl;
        }
        if ((diaPago != 0 || frec == Frecuencia::Quincenal) && !cuotas.cuotas.empty())
            cout << "Primera cuota: " << formatearFecha(cuotas.cuotas.front().vencimiento) << endl;
        plan.cuotasJson = cuotasJson(cuotas.cuotas);

        if (plan.inicial > 0) {
            if (!elegirMetodoPago(plan.idMetodoPago, "ID metodo para la inicial: ")) return false;
            if (!leerMontoRecibido(plan.inicial, plan.montoRecibido, plan.cambio)) return false;
            cout << "Entregado: RD$" << formatearMonto(plan.montoRecibido) << endl;
            cout << "Devuelto: RD$" << formatearMonto(plan.cambio) << endl;
        }
        string confirmar = leerDatoSeguro("Confirmar la venta fiada? (s/n): ");
        if (confirmar != "s" && confirmar != "S") {
            cout << "Venta fiada cancelada: no se registro nada." << endl;
            return false;
        }
        // La clave del gerente va DESPUES de confirmar: la autorizacion es un
        // registro en la base y cancelar antes no tiene que dejar ninguno (S23).
        if (requiere) {
            cout << "Hace falta la autorizacion de un gerente." << endl;
            bool ok = false;
            for (int intento = 1; intento <= MAX_INTENTOS && !ok; ++intento) {
                string usuario = leerDatoSeguro("Usuario del gerente (Enter = cancelar): ");
                if (usuario.empty()) return false;
                string clave;
                if (!leerPassword("Clave del gerente: ", clave)) return false;
                string motivo = leerDatoSeguro("Motivo de la excepcion: ");
                string mensaje;
                ok = autorizarSupervisor(usuario, clave, plan, json, motivo, plan.autorizacion, mensaje);
                if (!ok) cout << ROJO << mensaje << RESET << endl;
            }
            if (!ok) return false;
            cout << VERDE << "Excepcion autorizada para esta cotizacion." << RESET << endl;
        }
        return true;
    } catch (const sql::SQLException &e) {
        cout << ROJO << "No se pudo cotizar: " << e.what() << RESET << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    }
    return false;
}


bool registrarFiado(int idVenta, int idEmpleado, PlanFiado &plan)
{
    try {
        // 1. El total real de la venta tiene que ser el que se cotizo.
        string totalTexto;
        {
            unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
                "CALL SP_VENTA_ENCABEZADO(?)"));
            p->setInt(1, idVenta);
            unique_ptr<sql::ResultSet> r(p->executeQuery());
            if (r->next()) totalTexto = columna(r.get(), "TOTAL_CON_IVA");
            r.reset();
            drenarResultados(p.get());
        }
        Centavos total = -1;
        if (!parsearDecimal(totalTexto, 2, total) || total != plan.precio) {
            cout << ROJO << "El total de la venta (RD$" << totalTexto << ") no coincide con el cotizado (RD$"
                 << formatearMonto(plan.precio) << ")." << RESET << endl;
            return false;
        }

        // 2. La inicial, como cualquier cobro (misma clave de idempotencia).
        if (plan.inicial > 0) {
            plan.identidadPago = "fiado:" + to_string(idVenta) + ":" + to_string(plan.idMetodoPago) + ":" +
                                 formatearMonto(plan.inicial) + ":" + formatearMonto(plan.montoRecibido) + ":" +
                                 to_string(idEmpleado);
            const string clave = obtenerClaveIdempotencia(plan.identidadPago);
            unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
                "CALL 24_SP_REGISTRAR_PAGO(?, ?, ?, ?, ?, ?)"));
            p->setInt(1, idVenta);
            p->setInt(2, plan.idMetodoPago);
            p->setString(3, formatearMonto(plan.inicial));
            p->setInt(4, idEmpleado);
            p->setString(5, formatearMonto(plan.montoRecibido));
            p->setString(6, clave);
            string msg = Recogermensaje(p.get());
            drenarResultados(p.get());
            if (msg.empty() || msg.rfind("Error DB:", 0) == 0 || msg.rfind("ERROR:", 0) == 0) {
                cout << ROJO << "La inicial no se pudo registrar: " << msg << RESET << endl;
                return false;
            }
        }

        // 3. El contrato y sus cuotas. La base vuelve a validar todo.
        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL 45_SP_CREAR_FINANCIAMIENTO(?, ?, ?, ?, ?, ?, ?, ?, ?)"));
        p->setInt(1, idVenta);
        p->setString(2, formatearMonto(plan.inicial));
        p->setInt(3, plan.plazoMeses);
        p->setString(4, plan.frecuencia);
        p->setString(5, plan.tasa);
        p->setString(6, plan.cuotasJson);
        if (plan.autorizacion.empty()) p->setNull(7, sql::DataType::VARCHAR);
        else p->setString(7, plan.autorizacion);
        p->setInt(8, idEmpleado);
        p->setInt(9, plan.diaPago);
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        string mensaje;
        if (r->next()) {
            mensaje = columna(r.get(), "MENSAJE");
            plan.idFinanciamiento = r->getInt("ID_FINANCIAMIENTO");
        }
        r.reset();
        drenarResultados(p.get());
        if (plan.idFinanciamiento <= 0) {
            cout << ROJO << "El contrato no se creo." << RESET << endl;
            return false;
        }
        cout << VERDE << mensaje << RESET << endl;
        return true;
    } catch (const sql::SQLException &e) {
        cout << ROJO << e.what() << RESET << endl;
        return false;
    } catch (const exception &e) {
        cout << ROJO << "Venta fiada fallida: " << e.what() << RESET << endl;
        return false;
    }
}

void confirmarFiado(int idVenta, const PlanFiado &plan)
{
    if (plan.inicial > 0 && !plan.identidadPago.empty() && !confirmarClaveIdempotencia(plan.identidadPago))
        cout << "[!] Inicial registrada; no se pudo limpiar el intento pendiente." << endl;
    cout << VERDE << "Venta fiada #" << idVenta << ": contrato #" << plan.idFinanciamiento
         << " activo. La venta queda EN_PROCESO hasta terminar de pagar." << RESET << endl;
}
