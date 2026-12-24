#include "credito_cartera.h"

#include <cctype>
#include <iostream>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>

#include <cppconn/exception.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

#include "colores.h"
#include "database.h"
#include "roles.h"
#include "seguridad.h"
#include "tabla.h"

using namespace std;

namespace {

string texto(sql::ResultSet *r, const string &campo)
{
    return r->isNull(campo) ? "" : string(r->getString(campo));
}

string monto(sql::ResultSet *r, const string &campo)
{
    const string valor = texto(r, campo);
    return valor.empty() ? "0.00" : valor;
}

string soloDigitos(const string &entrada)
{
    string salida;
    for (unsigned char c : entrada) {
        if (std::isdigit(c)) salida += static_cast<char>(c);
    }
    return salida;
}

bool seleccionarCliente(int &idCliente, string &nombre, string &cedula)
{
    const string entrada = leerDatoSeguro("Cedula (11 digitos) o ID del cliente: ");
    const string digitos = soloDigitos(entrada);
    const bool soloNumeros = !digitos.empty() &&
        entrada.find_first_not_of("0123456789- ") == string::npos;
    if (!soloNumeros || digitos.size() > 11) {
        cout << ROJO << "Escriba 11 digitos de cedula o el ID del cliente." << RESET << endl;
        return false;
    }

    const bool porCedula = digitos.size() == 11;
    int id = 0;
    if (!porCedula) {
        try {
            id = stoi(digitos);
        } catch (const out_of_range &) {
            cout << ROJO << "El ID del cliente esta fuera de rango." << RESET << endl;
            return false;
        }
    }

    unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
        porCedula ? "SELECT ID_CLIENTE, NOMBRE, CEDULA FROM CLIENTES WHERE CEDULA = ?"
                  : "SELECT ID_CLIENTE, NOMBRE, CEDULA FROM CLIENTES WHERE ID_CLIENTE = ?"));
    if (porCedula) p->setString(1, digitos);
    else p->setInt(1, id);
    unique_ptr<sql::ResultSet> r(p->executeQuery());
    if (!r->next()) {
        cout << AMARILLO << "No se encontro el cliente." << RESET << endl;
        return false;
    }
    idCliente = r->getInt("ID_CLIENTE");
    nombre = texto(r.get(), "NOMBRE");
    cedula = texto(r.get(), "CEDULA");
    r.reset();
    drenarResultados(p.get());
    return true;
}

bool tienePermisoVerCredito()
{
    if (tienePermiso("CREDITO_VER")) return true;
    cout << ROJO << "No tiene permiso CREDITO_VER para consultar credito." << RESET << endl;
    return false;
}

} // namespace

void verCarteraCreditoUI()
{
    cout << "\n--- CARTERA DE CREDITO ---" << endl;
    if (!tienePermisoVerCredito()) return;

    try {
        unique_ptr<sql::Statement> s(globalCon->createStatement());
        unique_ptr<sql::ResultSet> r(s->executeQuery(
            "SELECT F.ID_FINANCIAMIENTO, F.ID_VENTA, C.NOMBRE, C.CEDULA, "
            "DATE_FORMAT(MIN(CASE WHEN S.PENDIENTE_TOTAL > 0 THEN S.VENCIMIENTO END), '%Y-%m-%d') AS FECHA_REFERENCIA, "
            "CASE WHEN SUM(CASE WHEN S.PENDIENTE_TOTAL > 0 AND S.VENCIMIENTO < CURDATE() THEN 1 ELSE 0 END) > 0 "
            "THEN 'VENCIDA' ELSE 'PENDIENTE' END AS SITUACION, "
            "CAST(SUM(S.PENDIENTE_MORA) AS CHAR) AS MORA, "
            "CAST(SUM(S.PENDIENTE_INTERES) AS CHAR) AS INTERES, "
            "CAST(SUM(S.PENDIENTE_CAPITAL) AS CHAR) AS CAPITAL, "
            "CAST(SUM(S.PENDIENTE_TOTAL) AS CHAR) AS TOTAL "
            "FROM FINANCIAMIENTOS F "
            "JOIN CLIENTES C ON C.ID_CLIENTE = F.ID_CLIENTE "
            "JOIN VW_CUOTA_SALDO S ON S.ID_FINANCIAMIENTO = F.ID_FINANCIAMIENTO "
            "WHERE F.ESTADO = 'ACTIVO' "
            "GROUP BY F.ID_FINANCIAMIENTO, F.ID_VENTA, C.NOMBRE, C.CEDULA "
            "HAVING SUM(S.PENDIENTE_TOTAL) > 0 "
            "ORDER BY CASE WHEN SUM(CASE WHEN S.PENDIENTE_TOTAL > 0 AND S.VENCIMIENTO < CURDATE() THEN 1 ELSE 0 END) > 0 "
            "THEN 0 ELSE 1 END, FECHA_REFERENCIA, C.NOMBRE, F.ID_FINANCIAMIENTO"));

        bool hay = false;
        while (r->next()) {
            hay = true;
            cout << "Contrato #" << r->getInt("ID_FINANCIAMIENTO")
                 << " | Venta #" << r->getInt("ID_VENTA")
                 << " | Cliente: " << texto(r.get(), "NOMBRE")
                 << " (cedula " << texto(r.get(), "CEDULA") << ")" << endl;
            cout << "  Estado: " << texto(r.get(), "SITUACION")
                 << " | Vencimiento pendiente mas antiguo: " << texto(r.get(), "FECHA_REFERENCIA") << endl;
            cout << "  Pendiente: mora RD$" << monto(r.get(), "MORA")
                 << " | interes RD$" << monto(r.get(), "INTERES")
                 << " | capital RD$" << monto(r.get(), "CAPITAL")
                 << " | TOTAL RD$" << monto(r.get(), "TOTAL") << endl;
            cout << "------------------------------------------------------------" << endl;
        }
        if (!hay) cout << "[!] No hay contratos activos con saldo pendiente." << endl;
    } catch (const sql::SQLException &) {
        cout << ROJO << "No se pudo consultar la cartera de credito." << RESET << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo consultar la cartera de credito." << RESET << endl;
    }
}

void verEstadoCuentaCreditoUI()
{
    cout << "\n--- ESTADO DE CUENTA DE CREDITO ---" << endl;
    if (!tienePermisoVerCredito()) return;

    try {
        int idCliente = 0;
        string nombre, cedula;
        if (!seleccionarCliente(idCliente, nombre, cedula)) return;
        cout << "Cliente: " << nombre << " (cedula " << cedula << ")" << endl;
        cout << "Contratos del cliente:" << endl;

        unique_ptr<sql::PreparedStatement> pc(globalCon->prepareStatement(
            "SELECT F.ID_FINANCIAMIENTO, F.ID_VENTA, F.ESTADO, F.FECHA_INICIO, "
            "CAST(COALESCE(SUM(S.PENDIENTE_TOTAL),0) AS CHAR) AS SALDO "
            "FROM FINANCIAMIENTOS F LEFT JOIN VW_CUOTA_SALDO S ON S.ID_FINANCIAMIENTO = F.ID_FINANCIAMIENTO "
            "WHERE F.ID_CLIENTE = ? "
            "GROUP BY F.ID_FINANCIAMIENTO, F.ID_VENTA, F.ESTADO, F.FECHA_INICIO "
            "ORDER BY F.FECHA_INICIO DESC, F.ID_FINANCIAMIENTO DESC"));
        pc->setInt(1, idCliente);
        unique_ptr<sql::ResultSet> contratos(pc->executeQuery());
        bool hayContratos = false;
        while (contratos->next()) {
            hayContratos = true;
            cout << "Contrato #" << contratos->getInt("ID_FINANCIAMIENTO")
                 << " | Venta #" << contratos->getInt("ID_VENTA")
                 << " | " << texto(contratos.get(), "ESTADO")
                 << " | Inicio " << texto(contratos.get(), "FECHA_INICIO")
                 << " | Saldo RD$" << monto(contratos.get(), "SALDO") << endl;
        }
        contratos.reset();
        drenarResultados(pc.get());
        if (!hayContratos) {
            cout << "[!] El cliente no tiene contratos de credito." << endl;
            return;
        }

        const int idFinanciamiento = static_cast<int>(leerNumeroConIntentos(
            "ID de contrato a consultar: ", 1, numeric_limits<int>::max()));
        unique_ptr<sql::PreparedStatement> pf(globalCon->prepareStatement(
            "SELECT F.ID_FINANCIAMIENTO, F.ID_VENTA, F.ESTADO, F.PRECIO_TOTAL, F.INICIAL, F.CAPITAL, "
            "F.TASA_ANUAL, F.FRECUENCIA, F.PLAZO_MESES, F.FECHA_INICIO, C.NOMBRE, C.CEDULA, "
            "CAST(COALESCE(SUM(S.PENDIENTE_MORA),0) AS CHAR) AS MORA, "
            "CAST(COALESCE(SUM(S.PENDIENTE_INTERES),0) AS CHAR) AS INTERES, "
            "CAST(COALESCE(SUM(S.PENDIENTE_CAPITAL),0) AS CHAR) AS CAPITAL_PENDIENTE, "
            "CAST(COALESCE(SUM(S.PENDIENTE_TOTAL),0) AS CHAR) AS TOTAL_PENDIENTE "
            "FROM FINANCIAMIENTOS F JOIN CLIENTES C ON C.ID_CLIENTE = F.ID_CLIENTE "
            "LEFT JOIN VW_CUOTA_SALDO S ON S.ID_FINANCIAMIENTO = F.ID_FINANCIAMIENTO "
            "WHERE F.ID_CLIENTE = ? AND F.ID_FINANCIAMIENTO = ? "
            "GROUP BY F.ID_FINANCIAMIENTO, F.ID_VENTA, F.ESTADO, F.PRECIO_TOTAL, F.INICIAL, F.CAPITAL, "
            "F.TASA_ANUAL, F.FRECUENCIA, F.PLAZO_MESES, F.FECHA_INICIO, C.NOMBRE, C.CEDULA"));
        pf->setInt(1, idCliente);
        pf->setInt(2, idFinanciamiento);
        unique_ptr<sql::ResultSet> ficha(pf->executeQuery());
        if (!ficha->next()) {
            cout << ROJO << "El contrato no pertenece al cliente seleccionado." << RESET << endl;
            return;
        }
        const int idVenta = ficha->getInt("ID_VENTA");
        cout << "\nCONTRATO #" << idFinanciamiento << " | Venta #" << idVenta
             << " | Estado: " << texto(ficha.get(), "ESTADO") << endl;
        cout << "Inicio: " << texto(ficha.get(), "FECHA_INICIO")
             << " | Precio: RD$" << monto(ficha.get(), "PRECIO_TOTAL")
             << " | Inicial: RD$" << monto(ficha.get(), "INICIAL")
             << " | Capital financiado: RD$" << monto(ficha.get(), "CAPITAL") << endl;
        cout << "Tasa anual: " << texto(ficha.get(), "TASA_ANUAL") << "%"
             << " | Frecuencia: " << texto(ficha.get(), "FRECUENCIA")
             << " | Plazo: " << ficha->getInt("PLAZO_MESES") << " meses" << endl;
        const string saldoMora = monto(ficha.get(), "MORA");
        const string saldoInteres = monto(ficha.get(), "INTERES");
        const string saldoCapital = monto(ficha.get(), "CAPITAL_PENDIENTE");
        const string saldoTotal = monto(ficha.get(), "TOTAL_PENDIENTE");
        ficha.reset();
        drenarResultados(pf.get());
        cout << "Saldo pendiente: RD$" << saldoTotal << " (mora RD$" << saldoMora
             << ", interes RD$" << saldoInteres << ", capital RD$" << saldoCapital << ")" << endl;

        cout << "\nCUOTAS DEL CONTRATO" << endl;
        unique_ptr<sql::PreparedStatement> pq(globalCon->prepareStatement(
            "SELECT C.NUMERO, DATE_FORMAT(C.VENCIMIENTO,'%Y-%m-%d') AS VENCE, C.ESTADO, "
            "CAST(C.CAPITAL AS CHAR) AS CAPITAL, CAST(C.INTERES AS CHAR) AS INTERES, "
            "CAST(COALESCE(S.PENDIENTE_MORA,0) AS CHAR) AS MORA, "
            "CAST(COALESCE(S.PENDIENTE_INTERES,0) AS CHAR) AS INTERES_PENDIENTE, "
            "CAST(COALESCE(S.PENDIENTE_CAPITAL,0) AS CHAR) AS CAPITAL_PENDIENTE, "
            "CAST(COALESCE(S.PENDIENTE_TOTAL,0) AS CHAR) AS TOTAL_PENDIENTE "
            "FROM CUOTAS C LEFT JOIN VW_CUOTA_SALDO S ON S.ID_CUOTA = C.ID_CUOTA "
            "WHERE C.ID_FINANCIAMIENTO = ? ORDER BY C.NUMERO"));
        pq->setInt(1, idFinanciamiento);
        unique_ptr<sql::ResultSet> cuotas(pq->executeQuery());
        while (cuotas->next()) {
            cout << "Cuota " << cuotas->getInt("NUMERO") << " | vence " << texto(cuotas.get(), "VENCE")
                 << " | estado " << texto(cuotas.get(), "ESTADO")
                 << " | programado RD$" << monto(cuotas.get(), "CAPITAL") << " + RD$" << monto(cuotas.get(), "INTERES")
                 << " | pendiente mora RD$" << monto(cuotas.get(), "MORA")
                 << " + interes RD$" << monto(cuotas.get(), "INTERES_PENDIENTE")
                 << " + capital RD$" << monto(cuotas.get(), "CAPITAL_PENDIENTE")
                 << " = RD$" << monto(cuotas.get(), "TOTAL_PENDIENTE") << endl;
        }
        cuotas.reset();
        drenarResultados(pq.get());

        cout << "\nMOVIMIENTOS DE PAGO" << endl;
        unique_ptr<sql::PreparedStatement> pp(globalCon->prepareStatement(
            "SELECT P.ID_PAGO, DATE_FORMAT(P.FECHA,'%Y-%m-%d %H:%i:%s') AS FECHA, "
            "CAST(P.MONTO AS CHAR) AS MONTO, P.ESTADO, E.NOMBRE AS COBRADOR, "
            "DATE_FORMAT(P.FECHA_ANULACION,'%Y-%m-%d %H:%i:%s') AS FECHA_ANULACION, "
            "EA.NOMBRE AS ANULADOR, P.MOTIVO_ANULACION "
            "FROM PAGOS P JOIN EMPLEADOS E ON E.ID_EMPLEADO = P.ID_EMPLEADO "
            "LEFT JOIN EMPLEADOS EA ON EA.ID_EMPLEADO = P.ID_EMPLEADO_ANULA "
            "WHERE P.ID_VENTA = ? ORDER BY P.FECHA, P.ID_PAGO"));
        pp->setInt(1, idVenta);
        unique_ptr<sql::ResultSet> pagos(pp->executeQuery());
        while (pagos->next()) {
            cout << "PAGO #" << pagos->getInt("ID_PAGO") << " " << texto(pagos.get(), "ESTADO")
                 << " | Fecha: " << texto(pagos.get(), "FECHA")
                 << " | RD$" << monto(pagos.get(), "MONTO")
                 << " | Cajero: " << texto(pagos.get(), "COBRADOR") << endl;
            if (texto(pagos.get(), "ESTADO") == "ANULADO") {
                cout << "  ANULADO el " << texto(pagos.get(), "FECHA_ANULACION")
                     << " por " << texto(pagos.get(), "ANULADOR")
                     << ". Motivo: " << texto(pagos.get(), "MOTIVO_ANULACION")
                     << " (evento historico; no suma al saldo vigente)." << endl;
            }
        }
        pagos.reset();
        drenarResultados(pp.get());

        cout << "Aplicaciones por pago (mora / interes / capital):" << endl;
        unique_ptr<sql::PreparedStatement> pa(globalCon->prepareStatement(
            "SELECT P.ID_PAGO, P.ESTADO, C.NUMERO, CAST(A.MORA_APLICADA AS CHAR) AS MORA, "
            "CAST(A.INTERES_APLICADO AS CHAR) AS INTERES, CAST(A.CAPITAL_APLICADO AS CHAR) AS CAPITAL "
            "FROM APLICACIONES_PAGO A JOIN PAGOS P ON P.ID_PAGO = A.ID_PAGO "
            "JOIN CUOTAS C ON C.ID_CUOTA = A.ID_CUOTA "
            "WHERE P.ID_VENTA = ? ORDER BY P.FECHA, P.ID_PAGO, C.NUMERO"));
        pa->setInt(1, idVenta);
        unique_ptr<sql::ResultSet> aplicaciones(pa->executeQuery());
        bool hayAplicaciones = false;
        while (aplicaciones->next()) {
            hayAplicaciones = true;
            cout << "  PAGO #" << aplicaciones->getInt("ID_PAGO")
                 << " " << texto(aplicaciones.get(), "ESTADO")
                 << " -> cuota " << aplicaciones->getInt("NUMERO")
                 << ": mora RD$" << monto(aplicaciones.get(), "MORA")
                 << ", interes RD$" << monto(aplicaciones.get(), "INTERES")
                 << ", capital RD$" << monto(aplicaciones.get(), "CAPITAL");
            if (texto(aplicaciones.get(), "ESTADO") == "ANULADO") cout << " (revertido; solo historial)";
            cout << endl;
        }
        if (!hayAplicaciones) cout << "  [!] El contrato aun no tiene aplicaciones de abonos." << endl;
        aplicaciones.reset();
        drenarResultados(pa.get());
    } catch (const sql::SQLException &) {
        cout << ROJO << "No se pudo consultar el estado de cuenta del credito." << RESET << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo consultar el estado de cuenta del credito." << RESET << endl;
    }
}
