#include "credito_cobro.h"

#include <cctype>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

#include <cppconn/exception.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

#include "colores.h"
#include "credito_pos.h"
#include "database.h"
#include "dinero.h"
#include "roles.h"
#include "seguridad.h"
#include "sesion.h"
#include "tabla.h"

using namespace std;

// Flujo y reglas: ver credito_cobro.h, modulos/45-CREDITO.md y odd/tasks/credito-cuotas.md (S12, S13, S22).

namespace {

const string CARPETA_RECIBOS = "recibos";

string columna(sql::ResultSet *r, const string &nombre)
{
    return r->isNull(nombre) ? "" : string(r->getString(nombre));
}

// Quita "ERROR: " y lo que venga antes (el prefijo de la conexion), para mostrar
// el mensaje que escribio la base.
string mensajeDeBase(const string &what)
{
    const size_t pos = what.find("ERROR: ");
    return pos == string::npos ? what : what.substr(pos);
}

// Corte de conexion (no un rechazo de la base): el resultado puede ser incierto.
bool errorDeConexion(const sql::SQLException &e)
{
    const string estado = e.getSQLState();
    const int codigo = e.getErrorCode();
    return estado.rfind("08", 0) == 0 || codigo == 2006 || codigo == 2013 || codigo == 2055;
}

// Digitos de una entrada: "001-1234567-8" -> "00112345678". Lo demas se descarta.
string soloDigitos(const string &entrada)
{
    string out;
    for (unsigned char c : entrada)
        if (std::isdigit(c)) out += static_cast<char>(c);
    return out;
}

// ---------------------------------------------------------------------------
// Turno, cliente y contrato
// ---------------------------------------------------------------------------

struct TurnoAbierto {
    int id = 0;
    string caja;
};

vector<TurnoAbierto> turnosAbiertos()
{
    vector<TurnoAbierto> turnos;
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
        "SELECT ID_TURNO, CAJA FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO' ORDER BY ID_TURNO"));
    unique_ptr<sql::ResultSet> r(p->executeQuery());
    while (r->next()) turnos.push_back({r->getInt("ID_TURNO"), columna(r.get(), "CAJA")});
    r.reset();
    drenarResultados(p.get());
    return turnos;
}

// El cobro va al turno ABIERTO. Con uno solo no se pregunta; con varios, se elige.
bool elegirTurno(int &idTurno)
{
    const vector<TurnoAbierto> turnos = turnosAbiertos();
    if (turnos.empty()) {
        cout << ROJO << "No hay un turno de caja abierto: abra la caja antes de cobrar." << RESET << endl;
        return false;
    }
    if (turnos.size() == 1) {
        idTurno = turnos[0].id;
        return true;
    }
    cout << "\n--- TURNOS ABIERTOS ---" << endl;
    for (const TurnoAbierto &t : turnos) cout << "Turno #" << t.id << " (" << t.caja << ")" << endl;
    const int elegido = (int)leerNumeroConIntentos("ID del turno para cobrar: ", 1, 999999999);
    for (const TurnoAbierto &t : turnos) {
        if (t.id == elegido) {
            idTurno = elegido;
            return true;
        }
    }
    cout << ROJO << "Ese turno no esta abierto." << RESET << endl;
    return false;
}

bool elegirCliente(int &idCliente, string &nombre)
{
    const string entrada = leerDatoSeguro("Cedula (11 digitos) o ID del cliente: ");
    const string digitos = soloDigitos(entrada);
    // Solo digitos (la cedula puede traer guiones o espacios). 11 digitos = cedula; si no, ID.
    const bool soloNumeros = !digitos.empty() && entrada.find_first_not_of("0123456789- ") == string::npos;
    if (!soloNumeros || digitos.size() > 11) {
        cout << ROJO << "Escriba 11 digitos de cedula o el ID del cliente." << RESET << endl;
        return false;
    }
    const bool porCedula = digitos.size() == 11;
    int id = 0;
    if (!porCedula) {
        try { id = stoi(digitos); }
        catch (const out_of_range &) {
            cout << ROJO << "Escriba 11 digitos de cedula o el ID del cliente." << RESET << endl;
            return false;
        }
    }
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
        porCedula ? "SELECT ID_CLIENTE, NOMBRE FROM CLIENTES WHERE CEDULA = ?"
                  : "SELECT ID_CLIENTE, NOMBRE FROM CLIENTES WHERE ID_CLIENTE = ?"));
    if (porCedula) p->setString(1, digitos);
    else p->setInt(1, id);
    unique_ptr<sql::ResultSet> r(p->executeQuery());
    const bool hay = r->next();
    if (hay) {
        idCliente = r->getInt("ID_CLIENTE");
        nombre = columna(r.get(), "NOMBRE");
    }
    r.reset();
    drenarResultados(p.get());
    if (!hay) cout << ROJO << "No existe un cliente con ese dato." << RESET << endl;
    return hay;
}

struct ContratoActivo {
    int id = 0;
    int venta = 0;
    string capital;
    string tasa;
    string frecuencia;
    int plazo = 0;
};

vector<ContratoActivo> contratosActivos(int idCliente)
{
    vector<ContratoActivo> lista;
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
        "SELECT ID_FINANCIAMIENTO, ID_VENTA, CAPITAL, TASA_ANUAL, FRECUENCIA, PLAZO_MESES "
        "FROM FINANCIAMIENTOS WHERE ID_CLIENTE = ? AND ESTADO = 'ACTIVO' ORDER BY ID_FINANCIAMIENTO"));
    p->setInt(1, idCliente);
    unique_ptr<sql::ResultSet> r(p->executeQuery());
    while (r->next()) {
        ContratoActivo c;
        c.id = r->getInt("ID_FINANCIAMIENTO");
        c.venta = r->getInt("ID_VENTA");
        c.capital = columna(r.get(), "CAPITAL");
        c.tasa = columna(r.get(), "TASA_ANUAL");
        c.frecuencia = columna(r.get(), "FRECUENCIA");
        c.plazo = r->getInt("PLAZO_MESES");
        lista.push_back(c);
    }
    r.reset();
    drenarResultados(p.get());
    return lista;
}

bool elegirContrato(int idCliente, ContratoActivo &elegido)
{
    const vector<ContratoActivo> lista = contratosActivos(idCliente);
    if (lista.empty()) {
        cout << ROJO << "El cliente no tiene contratos activos." << RESET << endl;
        return false;
    }
    auto mostrar = [](const ContratoActivo &c) {
        cout << "Contrato #" << c.id << " | venta #" << c.venta << " | capital RD$" << c.capital
             << " | tasa " << c.tasa << " % | " << c.plazo << " meses " << c.frecuencia << endl;
    };
    if (lista.size() == 1) {
        elegido = lista[0];
        mostrar(elegido);
        return true;
    }
    cout << "\n--- CONTRATOS ACTIVOS ---" << endl;
    for (const ContratoActivo &c : lista) mostrar(c);
    const int id = (int)leerNumeroConIntentos("ID del contrato: ", 1, 999999999);
    for (const ContratoActivo &c : lista) {
        if (c.id == id) {
            elegido = c;
            return true;
        }
    }
    cout << ROJO << "Ese contrato no es activo de este cliente." << RESET << endl;
    return false;
}

// ---------------------------------------------------------------------------
// Cuotas y monto
// ---------------------------------------------------------------------------

struct FilaCuota {
    int numero = 0;
    string vence;
    string mora, interes, capital, total, estado;
    Centavos totalCentavos = 0;
};

vector<FilaCuota> cuotasPendientes(int idFinanciamiento)
{
    vector<FilaCuota> filas;
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
        "SELECT V.NUMERO, DATE_FORMAT(V.VENCIMIENTO, '%d/%m/%Y') AS VENCE, V.PENDIENTE_MORA, "
        "V.PENDIENTE_INTERES, V.PENDIENTE_CAPITAL, V.PENDIENTE_TOTAL, C.ESTADO "
        "FROM VW_CUOTA_SALDO V JOIN CUOTAS C ON C.ID_CUOTA = V.ID_CUOTA "
        "WHERE V.ID_FINANCIAMIENTO = ? ORDER BY V.NUMERO"));
    p->setInt(1, idFinanciamiento);
    unique_ptr<sql::ResultSet> r(p->executeQuery());
    while (r->next()) {
        FilaCuota f;
        f.numero = r->getInt("NUMERO");
        f.vence = columna(r.get(), "VENCE");
        f.mora = columna(r.get(), "PENDIENTE_MORA");
        f.interes = columna(r.get(), "PENDIENTE_INTERES");
        f.capital = columna(r.get(), "PENDIENTE_CAPITAL");
        f.total = columna(r.get(), "PENDIENTE_TOTAL");
        f.estado = columna(r.get(), "ESTADO");
        parsearDecimal(f.total, 2, f.totalCentavos);
        filas.push_back(f);
    }
    r.reset();
    drenarResultados(p.get());
    return filas;
}

// Cancelacion de hoy (mora + interes devengado + capital), con 45_SP_COTIZAR_CANCELACION.
bool cotizarCancelacion(int idFinanciamiento, Centavos &total, string &mora, string &interes, string &capital)
{
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement("CALL 45_SP_COTIZAR_CANCELACION(?)"));
    p->setInt(1, idFinanciamiento);
    unique_ptr<sql::ResultSet> r(p->executeQuery());
    const bool hay = r->next();
    string texto;
    if (hay) {
        mora = columna(r.get(), "MORA_PENDIENTE");
        interes = columna(r.get(), "INTERES_DEVENGADO_PENDIENTE");
        capital = columna(r.get(), "CAPITAL_PENDIENTE");
        texto = columna(r.get(), "TOTAL_CANCELACION");
    }
    r.reset();
    drenarResultados(p.get());
    return hay && parsearDecimal(texto, 2, total);
}

// Enter = proxima cuota (la mas antigua con saldo); "t" = cancelacion total.
bool leerMontoAbono(Centavos proxima, Centavos total, Centavos &monto)
{
    for (int intento = 1; intento <= MAX_INTENTOS; ++intento) {
        const string entrada = leerDatoSeguro(
            "Monto a cobrar (Enter = proxima cuota, t = cancelacion total): ");
        if (entrada.empty()) {
            monto = proxima;
        } else if (entrada == "t" || entrada == "T") {
            monto = total;
        } else if (!parsearDecimal(entrada, 2, monto) || monto <= 0) {
            cout << ROJO << "Monto invalido: use un numero con punto, por ejemplo 1500.00 (intento "
                 << intento << " de " << MAX_INTENTOS << ")." << RESET << endl;
            continue;
        }
        if (monto <= 0) {
            cout << ROJO << "No hay saldo pendiente para cobrar." << RESET << endl;
            return false;
        }
        return true;
    }
    return false;
}

void mostrarCuotas(const vector<FilaCuota> &filas)
{
    const size_t W_N = 4, W_F = 10, W_M = 12, W_E = 9;
    const size_t ANCHO = W_N + W_F + 4 * W_M + W_E + 5 * 3;
    cout << "\n--- CUOTAS DEL CONTRATO ---\n"
         << tablaCelda("N", W_N) << " | " << tablaCelda("VENCE", W_F) << " | "
         << tablaCelda("MORA", W_M) << " | " << tablaCelda("INTERES", W_M) << " | "
         << tablaCelda("CAPITAL", W_M) << " | " << tablaCelda("TOTAL", W_M) << " | "
         << tablaCelda("ESTADO", W_E) << "\n" << tablaLinea(ANCHO) << "\n";
    for (const FilaCuota &f : filas) {
        cout << tablaCelda(to_string(f.numero), W_N) << " | " << tablaCelda(f.vence, W_F) << " | "
             << tablaCelda(f.mora, W_M) << " | " << tablaCelda(f.interes, W_M) << " | "
             << tablaCelda(f.capital, W_M) << " | " << tablaCelda(f.total, W_M) << " | "
             << tablaColorEstado(f.estado) << tablaCelda(f.estado, W_E) << RESET << "\n";
    }
    cout << tablaLinea(ANCHO) << endl;
}

// ---------------------------------------------------------------------------
// Recibo (S22): se arma siempre desde la base (foto del cobro en PAGOS y sus
// APLICACIONES_PAGO), asi la pantalla, el archivo y la reimpresion coinciden.
// ---------------------------------------------------------------------------

bool construirRecibo(int idPago, string &texto)
{
    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
        "SELECT P.ID_PAGO, DATE_FORMAT(P.FECHA, '%d/%m/%Y %H:%i') AS FECHA, P.ESTADO, P.MONTO, "
        "P.SALDO_RESTANTE, P.CONTRATO_ESTADO_COBRO, F.ID_FINANCIAMIENTO, F.ID_VENTA, "
        "C.NOMBRE AS CLIENTE, C.CEDULA, M.NOMBRE AS METODO, E.NOMBRE AS CAJERO, "
        "DATE_FORMAT(P.FECHA_ANULACION, '%d/%m/%Y %H:%i') AS FECHA_ANULACION, "
        "P.MOTIVO_ANULACION, EA.NOMBRE AS ANULO "
        "FROM PAGOS P "
        "JOIN FINANCIAMIENTOS F ON F.ID_VENTA = P.ID_VENTA "
        "JOIN CLIENTES C ON C.ID_CLIENTE = F.ID_CLIENTE "
        "JOIN METODOS_PAGO M ON M.ID_METODO_PAGO = P.ID_METODO_PAGO "
        "JOIN EMPLEADOS E ON E.ID_EMPLEADO = P.ID_EMPLEADO "
        "LEFT JOIN EMPLEADOS EA ON EA.ID_EMPLEADO = P.ID_EMPLEADO_ANULA "
        "WHERE P.ID_PAGO = ? AND P.SALDO_RESTANTE IS NOT NULL"));
    p->setInt(1, idPago);
    unique_ptr<sql::ResultSet> r(p->executeQuery());
    const bool hay = r->next();
    if (!hay) {
        r.reset();
        drenarResultados(p.get());
        return false;
    }
    const bool anulado = columna(r.get(), "ESTADO") == "ANULADO";
    const string id = to_string(r->getInt("ID_PAGO"));
    string cuerpo;
    cuerpo += "RECIBO DE ABONO - BALBU TECH";
    cuerpo += anulado ? "   *** ANULADO ***\n" : "\n";
    cuerpo += "--------------------------------------------------------------\n";
    cuerpo += "Recibo:         REC-" + id + "\n";
    cuerpo += "Fecha:          " + columna(r.get(), "FECHA") + "\n";
    cuerpo += "Cliente:        " + columna(r.get(), "CLIENTE") + " (cedula " + columna(r.get(), "CEDULA") + ")\n";
    cuerpo += "Contrato:       #" + to_string(r->getInt("ID_FINANCIAMIENTO")) + " (venta #" +
              to_string(r->getInt("ID_VENTA")) + ")\n";
    cuerpo += "Monto cobrado:  RD$" + columna(r.get(), "MONTO") + "\n";
    cuerpo += "Metodo:         " + columna(r.get(), "METODO") + "\n";
    const string saldo = columna(r.get(), "SALDO_RESTANTE");
    const string estadoContrato = columna(r.get(), "CONTRATO_ESTADO_COBRO");
    const string cajero = columna(r.get(), "CAJERO");
    const string fechaAnulacion = columna(r.get(), "FECHA_ANULACION");
    const string motivo = columna(r.get(), "MOTIVO_ANULACION");
    const string anulo = columna(r.get(), "ANULO");
    r.reset();
    drenarResultados(p.get());

    // Desglose por cuota: mora -> interes -> capital, como se aplico.
    cuerpo += "\nDesglose por cuota:\n";
    const size_t W_N = 6, W_M = 12;
    cuerpo += tablaCelda("Cuota", W_N) + " | " + tablaCelda("Mora", W_M) + " | " +
              tablaCelda("Interes", W_M) + " | " + tablaCelda("Capital", W_M) + "\n";
    unique_ptr<sql::PreparedStatement> pc(globalCon->prepareStatement(
        "SELECT C.NUMERO, A.MORA_APLICADA, A.INTERES_APLICADO, A.CAPITAL_APLICADO "
        "FROM APLICACIONES_PAGO A JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA "
        "WHERE A.ID_PAGO = ? ORDER BY C.NUMERO"));
    pc->setInt(1, idPago);
    unique_ptr<sql::ResultSet> rc(pc->executeQuery());
    while (rc->next()) {
        cuerpo += tablaCelda(to_string(rc->getInt("NUMERO")), W_N) + " | " +
                  tablaCelda(columna(rc.get(), "MORA_APLICADA"), W_M) + " | " +
                  tablaCelda(columna(rc.get(), "INTERES_APLICADO"), W_M) + " | " +
                  tablaCelda(columna(rc.get(), "CAPITAL_APLICADO"), W_M) + "\n";
    }
    rc.reset();
    drenarResultados(pc.get());

    cuerpo += "\nSaldo restante: RD$" + saldo + "\n";
    cuerpo += "Estado del contrato al cobro: " + estadoContrato + "\n";
    cuerpo += "Cajero: " + cajero + "\n";
    if (anulado) {
        cuerpo += "ANULADO el " + fechaAnulacion + " por " + anulo + ". Motivo: " + motivo + "\n";
    }
    texto = cuerpo;
    return true;
}

// Muestra el recibo y lo guarda en recibos/REC-<ID_PAGO>.txt (sobrescribe).
bool mostrarYGuardarRecibo(int idPago)
{
    string texto;
    if (!construirRecibo(idPago, texto)) {
        cout << ROJO << "No hay un abono de credito con ID " << idPago << "." << RESET << endl;
        return false;
    }
    cout << "\n" << texto;
    try {
        const filesystem::path carpeta(CARPETA_RECIBOS);
        filesystem::create_directories(carpeta);
        const filesystem::path archivo = carpeta / ("REC-" + to_string(idPago) + ".txt");
        ofstream salida(archivo, ios::out | ios::binary | ios::trunc);
        salida << texto;
        salida.flush();
        if (!salida) throw runtime_error("escritura");
        cout << VERDE << "Recibo guardado en " << archivo.generic_string() << RESET << endl;
        return true;
    } catch (const exception &) {
        cout << AMARILLO << "[!] No se pudo guardar el archivo del recibo en recibos/." << RESET << endl;
        return false;
    }
}

// ---------------------------------------------------------------------------
// Abono (45_SP_REGISTRAR_ABONO). Una clave por confirmacion; ante una respuesta
// incierta se conserva para conciliacion, sin repetir sobre una conexion rota.
// ---------------------------------------------------------------------------

bool registrarAbono(int idFinanciamiento, int idMetodo, Centavos monto, int idEmpleado, int idTurno,
                    const string &clave, int &idPago, string &mensaje)
{
    const string conciliacion = "Resultado desconocido: NO cobre de nuevo. Anote la clave " + clave +
        ". Contacte al administrador para conciliar en la base: buscar PAGOS por "
        "CLAVE_IDEMPOTENCIA con esa clave y obtener ID_PAGO y ESTADO. "
        "Si existe, use Reimprimir recibo con ID_PAGO. Si no aparece, "
        "no asuma que fallo: espere a que termine la transaccion y confirme "
        "el resultado antes de cualquier nuevo cobro.";
    try {
            unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
                "CALL 45_SP_REGISTRAR_ABONO(?, ?, ?, ?, ?, ?)"));
            p->setInt(1, idFinanciamiento);
            p->setInt(2, idMetodo);
            p->setString(3, formatearMonto(monto));
            p->setInt(4, idEmpleado);
            p->setInt(5, idTurno);
            p->setString(6, clave);
            unique_ptr<sql::ResultSet> r(p->executeQuery());
            const bool hay = r->next();
            if (hay) {
                mensaje = columna(r.get(), "MENSAJE");
                idPago = r->getInt("ID_PAGO");
            }
            r.reset();
            drenarResultados(p.get());
            if (!hay || idPago <= 0) {
                mensaje = conciliacion;
                return false;
            }
            return true;
    } catch (const sql::SQLException &e) {
        if (!errorDeConexion(e)) {
            mensaje = mensajeDeBase(e.what());
            return false;
        }
        mensaje = conciliacion;
        return false;
    }
}

} // namespace

void cobrarCuotaUI()
{
    cout << "\n--- COBRAR CUOTA (CREDITO) ---" << endl;
    try {
        if (!tienePermiso("CREDITO_COBRAR")) {
            cout << ROJO << "No tiene permiso CREDITO_COBRAR para cobrar abonos." << RESET << endl;
            return;
        }
        const int idEmpleado = sesionActual.idEmpleado;
        if (idEmpleado <= 0) {
            cout << ROJO << "No hay un empleado en la sesion." << RESET << endl;
            return;
        }
        int idTurno = 0;
        if (!elegirTurno(idTurno)) return;

        int idCliente = 0;
        string nombre;
        if (!elegirCliente(idCliente, nombre)) return;
        cout << "Cliente: " << nombre << endl;

        ContratoActivo contrato;
        if (!elegirContrato(idCliente, contrato)) return;

        const vector<FilaCuota> cuotas = cuotasPendientes(contrato.id);
        mostrarCuotas(cuotas);
        Centavos proxima = 0;
        for (const FilaCuota &f : cuotas) {
            if (f.totalCentavos > 0) {
                proxima = f.totalCentavos;
                cout << "Proxima cuota a cobrar: #" << f.numero << " por RD$" << f.total << endl;
                break;
            }
        }
        Centavos total = 0;
        string mora, interes, capital;
        if (!cotizarCancelacion(contrato.id, total, mora, interes, capital)) {
            cout << ROJO << "No se pudo calcular la cancelacion del contrato." << RESET << endl;
            return;
        }
        cout << "Cancelacion total hoy: RD$" << formatearMonto(total) << " (mora RD$" << mora
             << " + interes devengado RD$" << interes << " + capital RD$" << capital << ")" << endl;
        if (total <= 0) {
            cout << ROJO << "El contrato no tiene saldo pendiente." << RESET << endl;
            return;
        }

        Centavos monto = 0;
        if (!leerMontoAbono(proxima, total, monto)) return;

        int idMetodo = 0;
        if (!elegirMetodoPago(idMetodo, "ID metodo para el abono: ")) return;

        const string confirmar = leerDatoSeguro("Confirmar el abono de RD$" + formatearMonto(monto) + "? (s/n): ");
        if (confirmar != "s" && confirmar != "S") {
            cout << "Abono cancelado: no se registro nada." << endl;
            return;
        }

        const string clave = generarClaveIdempotencia();
        int idPago = 0;
        string mensaje;
        if (!registrarAbono(contrato.id, idMetodo, monto, idEmpleado, idTurno, clave, idPago, mensaje)) {
            cout << ROJO << ">>> " << mensaje << " <<<" << RESET << endl;
            return;
        }
        cout << VERDE << mensaje << RESET << endl;
        mostrarYGuardarRecibo(idPago);
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const sql::SQLException &e) {
        cout << ROJO << mensajeDeBase(e.what()) << RESET << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo cobrar el abono: " << e.what() << RESET << endl;
    }
}

void reimprimirReciboUI()
{
    cout << "\n--- REIMPRIMIR RECIBO ---" << endl;
    try {
        if (!tienePermiso("CREDITO_COBRAR") && !tienePermiso("CREDITO_VER")) {
            cout << ROJO << "No tiene permiso para ver recibos de credito." << RESET << endl;
            return;
        }
        const int idPago = (int)leerNumeroConIntentos("ID del abono: ", 1, 999999999);
        mostrarYGuardarRecibo(idPago);
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const sql::SQLException &e) {
        cout << ROJO << mensajeDeBase(e.what()) << RESET << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo reimprimir el recibo: " << e.what() << RESET << endl;
    }
}

void reversarAbonoUI()
{
    cout << "\n--- REVERSAR ABONO ---" << endl;
    cout << "Solo abonos cobrados en un turno todavia ABIERTO. El abono queda ANULADO con su motivo." << endl;
    try {
        if (!tienePermiso("CREDITO_REVERSAR")) {
            cout << ROJO << "No tiene permiso CREDITO_REVERSAR para anular abonos." << RESET << endl;
            return;
        }
        const int idEmpleado = sesionActual.idEmpleado;
        if (idEmpleado <= 0) {
            cout << ROJO << "No hay un empleado en la sesion." << RESET << endl;
            return;
        }

        unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "SELECT P.ID_PAGO, DATE_FORMAT(P.FECHA, '%d/%m/%Y %H:%i') AS FECHA, P.MONTO, "
            "C.NOMBRE AS CLIENTE, F.ID_FINANCIAMIENTO, T.CAJA "
            "FROM PAGOS P JOIN TURNO_CAJA T ON T.ID_TURNO = P.ID_TURNO AND T.ESTADO = 'ABIERTO' "
            "JOIN FINANCIAMIENTOS F ON F.ID_VENTA = P.ID_VENTA "
            "JOIN CLIENTES C ON C.ID_CLIENTE = F.ID_CLIENTE "
            "WHERE P.ESTADO = 'ACTIVO' AND P.SALDO_RESTANTE IS NOT NULL "
            "ORDER BY P.ID_PAGO DESC LIMIT 20"));
        unique_ptr<sql::ResultSet> r(p->executeQuery());
        const size_t W_ID = 8, W_FEC = 16, W_MON = 12, W_CLI = 24, W_CAJ = 12;
        cout << "\n" << tablaCelda("ID_PAGO", W_ID) << " | " << tablaCelda("FECHA", W_FEC) << " | "
             << tablaCelda("MONTO", W_MON) << " | " << tablaCelda("CLIENTE", W_CLI) << " | "
             << tablaCelda("CAJA", W_CAJ) << "\n"
             << tablaLinea(W_ID + W_FEC + W_MON + W_CLI + W_CAJ + 4 * 3) << "\n";
        int filas = 0;
        while (r->next()) {
            ++filas;
            cout << tablaCelda(to_string(r->getInt("ID_PAGO")), W_ID) << " | "
                 << tablaCelda(columna(r.get(), "FECHA"), W_FEC) << " | "
                 << tablaCelda(columna(r.get(), "MONTO"), W_MON) << " | "
                 << tablaCelda(columna(r.get(), "CLIENTE"), W_CLI) << " | "
                 << tablaCelda(columna(r.get(), "CAJA"), W_CAJ) << "\n";
        }
        r.reset();
        drenarResultados(p.get());
        if (filas == 0) {
            cout << "[!] No hay abonos de turnos abiertos para reversar." << endl;
            return;
        }

        const int idPago = (int)leerNumeroConIntentos("ID pago a reversar: ", 1, 999999999);
        string motivo;
        for (int intento = 1; intento <= MAX_INTENTOS; ++intento) {
            motivo = leerDatoSeguro("Motivo del reverso (obligatorio): ");
            if (!motivo.empty()) break;
            cout << ROJO << "El reverso necesita un motivo (intento " << intento << " de " << MAX_INTENTOS
                 << ")." << RESET << endl;
        }
        if (motivo.empty()) return;

        const string confirmar = leerDatoSeguro("Reversar el abono #" + to_string(idPago) + "? (s/n): ");
        if (confirmar != "s" && confirmar != "S") {
            cout << "Reverso cancelado: no se cambio nada." << endl;
            return;
        }

        unique_ptr<sql::PreparedStatement> pr(globalCon->prepareStatement(
            "CALL 45_SP_REVERSAR_ABONO(?, ?, ?)"));
        pr->setInt(1, idPago);
        pr->setString(2, motivo);
        pr->setInt(3, idEmpleado);
        string respuesta;
        try {
            unique_ptr<sql::ResultSet> rr(pr->executeQuery());
            if (rr->next()) respuesta = columna(rr.get(), "MENSAJE");
            rr.reset();
            drenarResultados(pr.get());
        } catch (const sql::SQLException &e) {
            drenarResultados(pr.get());
            cout << "\n--------------------------------------------" << endl;
            cout << ROJO << ">>> " << mensajeDeBase(e.what()) << " <<<" << RESET << endl;
            cout << "--------------------------------------------" << endl;
            return;
        }
        cout << "\n--------------------------------------------" << endl;
        cout << VERDE << ">>> " << respuesta << " <<<" << RESET << endl;
        cout << "--------------------------------------------" << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const sql::SQLException &e) {
        cout << ROJO << mensajeDeBase(e.what()) << RESET << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo reversar el abono: " << e.what() << RESET << endl;
    }
}
