#include <iostream>
#include <string>
#include <vector>
#include <memory>
#include <stdexcept>
#include <iomanip>
#include <sstream>
#include <limits>
#include <mysql_connection.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

#include "caja.h"
#include "database.h"
#include "seguridad.h"
#include "roles.h"
#include "colores.h"
#include "sesion.h"

using namespace std;

// Modulo de caja por turnos (seccion TURNO_CAJA del 24-PAGOS.sql).
// Un turno va de la apertura al cierre; el cuadre (esperado vs real)
// lo calcula SP_CERRAR_TURNO. Las ventas requieren un turno abierto (S42).

// Pide la caja con Enter = CAJA 1 (la unica por ahora).
static string pedirCaja() {
    string caja = leerDatoSeguro("Caja (Enter = CAJA 1): ");
    if (caja.empty()) caja = "CAJA 1";
    return caja;
}

bool hayTurnoAbierto() {
    // Lectura minima de una cuenta (sin SP: es un COUNT de una fila).
    try {
        std::unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "SELECT COUNT(*) AS N FROM TURNO_CAJA WHERE ESTADO = 'ABIERTO'"));
        std::unique_ptr<sql::ResultSet> r(p->executeQuery());
        bool hay = r->next() && r->getInt("N") > 0;
        drenarResultados(p.get());
        return hay;
    } catch (const exception &) {
        return true; // sin poder consultar no molesta la venta
    }
}

static void abrirCajaUI() {
    cout << "\n--- ABRIR CAJA ---" << endl;
    try {
        string caja = pedirCaja();
        double empleadoSesion = sesionActual.idEmpleado;
        string prompt = "ID empleado: ";
        if (sesionActual.idEmpleado > 0) {
            string nombre = sesionActual.nombreUsuario;
            try {
                std::unique_ptr<sql::PreparedStatement> q(globalCon->prepareStatement(
                    "SELECT NOMBRE FROM EMPLEADOS WHERE ID_EMPLEADO = ?"));
                q->setInt(1, sesionActual.idEmpleado);
                std::unique_ptr<sql::ResultSet> r(q->executeQuery());
                if (r->next()) nombre = r->getString("NOMBRE");
                drenarResultados(q.get());
            } catch (const exception &) {
                // Sin el nombre se muestra el usuario; abrir la caja no depende de esto.
            }
            prompt = "Empleado (Enter = " + nombre + " #" + to_string(sesionActual.idEmpleado) + "): ";
        }
        double idEmp = leerNumeroConIntentos(prompt, 1, 999999999,
                                             sesionActual.idEmpleado > 0 ? &empleadoSesion : nullptr);
        double cero = 0;
        double monto = leerNumeroConIntentos("Monto inicial (Enter = 0): ", 0, 999999999, &cero);
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_ABRIR_TURNO(?, ?, ?)"));
        pstmt->setString(1, caja);
        pstmt->setInt(2, (int)idEmp);
        pstmt->setDouble(3, monto);
        string msg = Recogermensaje(pstmt.get());
        drenarResultados(pstmt.get());
        if (msg.rfind("Error DB:", 0) == 0 || msg.rfind("ERROR:", 0) == 0) {
            cout << ROJO << msg << RESET << endl;
            return;
        }
        cout << VERDE << msg << RESET << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo abrir la caja." << RESET << endl;
    }
}

static void estadoCajaUI() {
    cout << "\n--- ESTADO DE LA CAJA ---" << endl;
    try {
        string caja = pedirCaja();
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_ESTADO_TURNO(?)"));
        pstmt->setString(1, caja);
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        bool sinTurno = true;
        while (res->next()) {
            if (res->getString("ESTADO_TURNO") == "SIN TURNO") break;
            sinTurno = false;
            cout << "Turno #" << res->getInt("ID_TURNO")
                 << " (" << res->getString("CAJA") << ") | Abierto por: "
                 << res->getString("EMPLEADO_APERTURA")
                 << " | " << res->getString("FECHA_APERTURA") << endl;
            cout << "Monto apertura:  " << dinero(res->getDouble("MONTO_INICIAL")) << endl;
            cout << "Cobrado hasta ahora: " << dinero(res->getDouble("COBRADO_HASTA_AHORA")) << endl;
            cout << VERDE << "Saldo esperado en caja: "
                 << dinero(res->getDouble("SALDO_ESPERADO_VIVO")) << RESET << endl;
        }
        if (sinTurno) cout << "[!] Sin turno abierto en " << caja << "." << endl;
        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo ver el estado." << RESET << endl;
    }
}

static void cerrarCajaUI() {
    cout << "\n--- CIERRE DE CAJA (CUADRE) ---" << endl;
    try {
        string caja = pedirCaja();
        // Buscamos el turno abierto de esa caja para no pedir el ID a mano.
        int idTurno = 0;
        {
            std::unique_ptr<sql::PreparedStatement> pe(globalCon->prepareStatement(
                "CALL SP_ESTADO_TURNO(?)"));
            pe->setString(1, caja);
            std::unique_ptr<sql::ResultSet> re(pe->executeQuery());
            while (re->next()) {
                if (re->getString("ESTADO_TURNO") == "SIN TURNO") break;
                idTurno = re->getInt("ID_TURNO");
                cout << "Turno #" << idTurno << " | Abierto por: "
                     << re->getString("EMPLEADO_APERTURA") << endl;
                cout << "Monto apertura: " << dinero(re->getDouble("MONTO_INICIAL"))
                     << " | Esperado ahora: " << dinero(re->getDouble("SALDO_ESPERADO_VIVO")) << endl;
            }
            drenarResultados(pe.get());
        }
        if (idTurno == 0) {
            cout << ROJO << "Sin turno abierto en " << caja << ": nada que cerrar." << RESET << endl;
            return;
        }
        double real = leerNumeroConIntentos("Cierre real (lo que cuente): ", 0, 999999999);
        double idEmp = leerNumeroConIntentos("ID empleado que cierra: ", 1, 999999999);
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_CERRAR_TURNO(?, ?, ?)"));
        pstmt->setInt(1, idTurno);
        pstmt->setDouble(2, real);
        pstmt->setInt(3, (int)idEmp);
        // Recogermensaje drenaria el resumen; leemos los dos a mano:
        // primero el MENSAJE del cuadre, despues el resumen (getMoreResults).
        string msg;
        std::unique_ptr<sql::ResultSet> rm(pstmt->executeQuery());
        if (rm && rm->next()) msg = rm->getString("MENSAJE");
        std::unique_ptr<sql::ResultSet> res;
        if (pstmt->getMoreResults()) res.reset(pstmt->getResultSet());
        while (res && res->next()) {
            double dif = res->getDouble("DIFERENCIA");
            cout << "Turno #" << res->getInt("ID_TURNO") << " (" << res->getString("CAJA") << ") CERRADO" << endl;
            cout << "Apertura: " << res->getString("FECHA_APERTURA")
                 << " | Cierre: " << res->getString("FECHA_CIERRE") << endl;
            cout << "Abrió: " << res->getString("EMPLEADO_APERTURA")
                 << " | Cerró: " << res->getString("EMPLEADO_CIERRE") << endl;
            cout << "Monto apertura: " << dinero(res->getDouble("MONTO_INICIAL")) << endl;
            cout << "Esperado: " << dinero(res->getDouble("SALDO_ESPERADO"))
                 << " | Real: " << dinero(res->getDouble("SALDO_REAL")) << endl;
            if (dif == 0) {
                cout << VERDE << ">>> DIFERENCIA: 0 (CUADRA) <<<" << RESET << endl;
            } else if (dif < 0) {
                cout << ROJO << ">>> DIFERENCIA: " << dinero(dif) << " (FALTA) <<<" << RESET << endl;
            } else {
                cout << ">>> DIFERENCIA: +" << dinero(dif) << " (SOBRA) <<<" << endl;
            }
        }
        drenarResultados(pstmt.get());
        if (msg.rfind("Error DB:", 0) == 0 || msg.rfind("ERROR:", 0) == 0) {
            cout << ROJO << msg << RESET << endl;
        } else if (!msg.empty()) {
            cout << VERDE << msg << RESET << endl;
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const sql::SQLException &e) {
        cout << ROJO << "Error DB: " << e.what() << RESET << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo cerrar la caja." << RESET << endl;
    }
}

namespace {

enum class AccionCaja {
    Abrir, Estado, Cerrar, Volver
};

struct OpcionCaja {
    const char* etiqueta;
    const char* permiso;   // vacio = siempre visible
    AccionCaja accion;
};

// (24/10/2026) Menu por permisos: abrir, consultar y cerrar el turno piden cada
// uno el suyo. Antes la lista era fija y colgaba entera de GESTIONAR_VENTAS.
static const vector<OpcionCaja>& opcionesCaja() {
    static const vector<OpcionCaja> opciones = {
        {"Abrir caja",               "ABRIR_CAJA",     AccionCaja::Abrir},
        {"Estado de la caja",        "CONSULTAR_CAJA", AccionCaja::Estado},
        {"Cerrar caja (cuadre)",     "CERRAR_CAJA",    AccionCaja::Cerrar},
        {"Volver al Menu Principal", "",               AccionCaja::Volver}
    };
    return opciones;
}

static bool puedeVerOpcion(const OpcionCaja& opcion) {
    if (opcion.permiso == nullptr || opcion.permiso[0] == '\0') return true;
    return tienePermiso(opcion.permiso);
}

static vector<const OpcionCaja*> opcionesVisibles() {
    vector<const OpcionCaja*> visibles;
    for (const OpcionCaja& opcion : opcionesCaja()) {
        if (puedeVerOpcion(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

// Numera sobre lo visible: si un rol no tiene una accion, no queda hueco.
static void imprimirMenuCaja(const vector<const OpcionCaja*>& visibles) {
    cout << "\n=== MODULO DE CAJA ===" << endl;
    int n = 0;
    for (const OpcionCaja* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
    cout << "======================" << endl;
}

}  // namespace

void ejecutarSubmenuCaja() {
    int opcion = 0;

    while (true) {
        vector<const OpcionCaja*> visibles = opcionesVisibles();
        imprimirMenuCaja(visibles);
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            break;
        }
        if (opcion < 1 || opcion > (int)visibles.size()) {
            cout << ROJO << "Opcion no valida." << RESET << endl;
            continue;
        }

        const OpcionCaja& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionCaja::Abrir:  abrirCajaUI(); break;
            case AccionCaja::Estado: estadoCajaUI(); break;
            case AccionCaja::Cerrar: cerrarCajaUI(); break;
            case AccionCaja::Volver: return;
        }
        pausar();
    }
}
