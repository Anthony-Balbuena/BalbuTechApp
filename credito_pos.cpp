#include "credito_pos.h"

#include <ctime>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

#include <cppconn/exception.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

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

string lineasJson(const vector<LineaFiado> &lineas)
{
    string out = "[";
    for (size_t i = 0; i < lineas.size(); ++i) {
        if (i > 0) out += ",";
        out += "{\"producto\":" + to_string(lineas[i].idProducto) +
               ",\"monto\":\"" + formatearMonto(lineas[i].monto) + "\"}";
    }
    return out + "]";
}

bool cotizar(const string &json, int idCliente, Centavos inicial, int plazo, Cotizacion &q)
{
    try {
        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL 45_SP_COTIZAR_FINANCIAMIENTO(?, ?, ?, ?)"));
        p->setString(1, json);
        p->setInt(2, idCliente);
        p->setString(3, formatearMonto(inicial));
        p->setInt(4, plazo);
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

bool cargarCedula(int idCliente)
{
    string cedula = leerDatoSeguro("Cedula del cliente (11 digitos, Enter = cancelar): ");
    if (cedula.empty()) return false;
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

void mostrarCotizacion(const Cotizacion &q)
{
    cout << "\n--- CONDICIONES ---" << endl;
    cout << "Precio total:   RD$" << q.precio << endl;
    cout << "Inicial minima: RD$" << q.inicialMinima << endl;
    cout << "A financiar:    RD$" << q.capital << endl;
    cout << "Tasa anual:     " << q.tasa << " %" << endl;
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

bool prepararFiado(const vector<LineaFiado> &lineas, PlanFiado &plan)
{
    cout << "\n--- VENTA FIADA ---" << endl;
    try {
        plan = PlanFiado{};
        for (const LineaFiado &l : lineas) plan.precio += l.monto;
        const string json = lineasJson(lineas);

        string cliStr = leerDatoSeguro("ID cliente: ");
        if (!esNumerico(cliStr)) {
            cout << ROJO << "ID cliente invalido." << RESET << endl;
            return false;
        }
        plan.idCliente = stoi(cliStr);

        Cotizacion q;
        bool aceptada = false;
        for (int intento = 1; intento <= MAX_INTENTOS && !aceptada; ++intento) {
            cout << "Total de la venta: RD$" << formatearMonto(plan.precio) << endl;
            if (!leerMonto("Inicial (RD$): ", plan.inicial)) return false;
            plan.plazoMeses = (int)leerNumeroConIntentos("Plazo en meses: ", 1, 600);
            bool frecuenciaValida = false;
            for (int intentoFrecuencia = 1; intentoFrecuencia <= MAX_INTENTOS && !frecuenciaValida;
                 ++intentoFrecuencia) {
                string f = leerDatoSeguro("Frecuencia: 1 = mensual, 2 = quincenal (Enter = mensual): ");
                if (f.empty() || f == "1") {
                    plan.frecuencia = "MENSUAL";
                    frecuenciaValida = true;
                } else if (f == "2") {
                    plan.frecuencia = "QUINCENAL";
                    frecuenciaValida = true;
                } else {
                    cout << ROJO << "Frecuencia invalida: elige 1 o 2 (intento " << intentoFrecuencia
                         << " de " << MAX_INTENTOS << ")." << RESET << endl;
                }
            }
            if (!frecuenciaValida) return false;

            if (!cotizar(json, plan.idCliente, plan.inicial, plan.plazoMeses, q)) return false;
            if (q.estado == "NO_FINANCIABLE" && q.motivo == MOTIVO_SIN_CEDULA) {
                cout << AMARILLO << "[!] " << q.motivo << RESET << endl;
                if (!cargarCedula(plan.idCliente)) return false;
                if (!cotizar(json, plan.idCliente, plan.inicial, plan.plazoMeses, q)) return false;
            }
            if (q.estado == "OK") {
                aceptada = true;
            } else {
                cout << ROJO << "No se puede financiar: " << q.motivo << RESET << endl;
                if (intento < MAX_INTENTOS) cout << "Proba con otra inicial o plazo." << endl;
            }
        }
        if (!aceptada) return false;
        mostrarCotizacion(q);

        Centavos capital = 0;
        TasaMicro tasa = 0;
        if (!parsearDecimal(q.capital, 2, capital) || !parsearDecimal(q.tasa, 6, tasa)) {
            cout << ROJO << "La cotizacion trajo montos ilegibles." << RESET << endl;
            return false;
        }
        const Frecuencia frec = plan.frecuencia == "QUINCENAL" ? Frecuencia::Quincenal : Frecuencia::Mensual;
        ResultadoCuotas cuotas = calcularCuotas({capital, plan.plazoMeses, frec, tasa, fechaDeHoy()});
        if (!cuotas.ok) {
            cout << ROJO << cuotas.error << RESET << endl;
            return false;
        }
        mostrarCuotas(cuotas.cuotas);
        plan.tasa = q.tasa;
        plan.cuotasJson = cuotasJson(cuotas.cuotas);

        if (q.requiereAprobacion) {
            // Siempre usuario, clave y motivo del gerente: la base liga la
            // autorizacion a esta propuesta (la sesion abierta no alcanza).
            cout << AMARILLO << "[!] " << (q.motivo.empty() ? "Este credito requiere excepcion." : q.motivo)
                 << " Hace falta la autorizacion de un gerente." << RESET << endl;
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

        if (plan.inicial > 0 && !elegirMetodoPago(plan.idMetodoPago, "ID metodo para la inicial: ")) return false;

        string confirmar = leerDatoSeguro("Confirmar la venta fiada? (s/n): ");
        if (confirmar != "s" && confirmar != "S") {
            cout << "Venta fiada cancelada: no se registro nada." << endl;
            return false;
        }
        return true;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
        return false;
    }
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
                                 formatearMonto(plan.inicial) + ":" + to_string(idEmpleado);
            const string clave = obtenerClaveIdempotencia(plan.identidadPago);
            unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
                "CALL 24_SP_REGISTRAR_PAGO(?, ?, ?, ?, ?, ?)"));
            p->setInt(1, idVenta);
            p->setInt(2, plan.idMetodoPago);
            p->setString(3, formatearMonto(plan.inicial));
            p->setInt(4, idEmpleado);
            p->setString(5, formatearMonto(plan.inicial));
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
            "CALL 45_SP_CREAR_FINANCIAMIENTO(?, ?, ?, ?, ?, ?, ?, ?)"));
        p->setInt(1, idVenta);
        p->setString(2, formatearMonto(plan.inicial));
        p->setInt(3, plan.plazoMeses);
        p->setString(4, plan.frecuencia);
        p->setString(5, plan.tasa);
        p->setString(6, plan.cuotasJson);
        if (plan.autorizacion.empty()) p->setNull(7, sql::DataType::VARCHAR);
        else p->setString(7, plan.autorizacion);
        p->setInt(8, idEmpleado);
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
