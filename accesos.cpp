#include <iostream>
#include <string>
#include <memory>
#include <vector>
#include <cstdio>
#include <mysql_connection.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

#include "accesos.h"
#include "database.h"
#include "seguridad.h"
#include "roles.h"
#include "colores.h"
#include "tabla.h"
#include "paginacion.h"

using namespace std;

// Modulo 28-LOG_ACCESOS: bitacora de los intentos de login. La llena
// login.cpp en cada intento; aca solo se consulta y se limpia. Entra
// unicamente ADMIN, por el permiso GESTIONAR_ROLES del menu principal.

// Ultimos 50 intentos, del mas reciente al mas viejo.
static void listarAccesos() {
    cout << "\n--- ULTIMOS 50 ACCESOS ---" << endl;
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_REPORTAR_ACCESOS()"));
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());

        const size_t W_FECHA = 19, W_USER = 20, W_RES = 10;
        const size_t ANCHO = W_FECHA + W_USER + W_RES + 2 * 3;
        cout << "\n"
             << tablaCelda("FECHA", W_FECHA) << " | "
             << tablaCelda("USUARIO", W_USER) << " | "
             << tablaCelda("RESULTADO", W_RES) << "\n"
             << tablaLinea(ANCHO) << "\n";
        bool hay = false;
        while (res->next()) {
            hay = true;
            string estado = res->getString("ESTADO_INTENTO");
            const string& color = (estado == "EXITOSO") ? VERDE
                                : (estado == "INACTIVO") ? AMARILLO : ROJO;
            cout << tablaCelda(res->getString("FECHA_ACCESO"), W_FECHA) << " | "
                 << tablaCelda(res->getString("USUARIO_INTENTADO"), W_USER) << " | "
                 << color << tablaCelda(estado, W_RES) << RESET << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }

        if (!hay) {
            cout << "[!] No hay accesos registrados." << endl;
        }

        drenarResultados(pstmt.get());
    } catch (const exception &e) {
        cout << ROJO << "No se pudieron listar los accesos: " << e.what() << RESET << endl;
    }
}

// Borra los intentos de mas de N dias (Enter = 120, el valor historico).
static void limpiarAccesos() {
    cout << "\n--- LIMPIAR ACCESOS ANTIGUOS ---" << endl;
    try {
        double cientoVeinte = 120;
        double dias = leerNumeroConIntentos("Dias a conservar (Enter = 120): ", 1, 3650, &cientoVeinte);

        string r = leerDatoSeguro("Confirma la limpieza? (s/n): ");
        if (r != "s" && r != "S") {
            cout << "Cancelado." << endl;
            return;
        }

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_LIMPIAR_LOGS_ANTIGUOS(?)"));
        pstmt->setInt(1, (int)dias);

        string msg = Recogermensaje(pstmt.get());
        drenarResultados(pstmt.get());
        if (msg.rfind("Error DB:", 0) == 0 || msg.rfind("ERROR:", 0) == 0) {
            cout << ROJO << msg << RESET << endl;
        } else {
            cout << VERDE << msg << RESET << endl;
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo limpiar el log: " << e.what() << RESET << endl;
    }
}

namespace {

// Los SP no reciben pagina: conservar el resultado y usar la navegacion comun.
static void mostrarFilas(sql::PreparedStatement* ps, const vector<string>& columnas) {
    vector<vector<string>> filas;
    unique_ptr<sql::ResultSet> res(ps->executeQuery());
    while (res->next()) {
        vector<string> fila;
        for (const string& columna : columnas)
            fila.push_back(res->isNull(columna) ? "-" : string(res->getString(columna)));
        filas.push_back(fila);
    }
    res.reset();
    drenarResultados(ps);
    if (filas.empty()) { cout << "Sin registros." << endl; return; }
    navegarPaginas(static_cast<int>(filas.size()), 10, [&](int pagina) {
        for (size_t i = 0; i < columnas.size(); ++i)
            cout << (i ? " | " : "") << columnas[i];
        cout << endl;
        size_t inicio = static_cast<size_t>((pagina - 1) * 10);
        for (size_t i = inicio; i < filas.size() && i < inicio + 10; ++i) {
            for (size_t j = 0; j < columnas.size(); ++j)
                cout << (j ? " | " : "") << filas[i][j];
            cout << endl;
        }
    });
}

static void verAuditoria() {
    try {
        cout << "\n--- AUDITORIA DEL SISTEMA (ultimos 500 registros) ---" << endl;
        unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
            "CALL 6_SP_LISTAR_AUDITORIA_GENERAL(NULL, NULL, NULL)"));
        mostrarFilas(ps.get(), {"FECHA_HORA", "TABLA_AFECTADA", "ACCION",
                                "ID_REGISTRO_AFECTADO", "USUARIO_SISTEMA"});
        string tabla = leerDatoSeguro("Tabla para consultar historial (Enter para volver): ");
        if (tabla.empty() || cin.eof()) return;
        double id = leerNumeroConIntentos("ID del registro: ", 1, 2147483647);
        unique_ptr<sql::PreparedStatement> historial(globalCon->prepareStatement(
            "CALL 6_SP_CONSULTAR_HISTORIAL_REGISTRO(?, ?)"));
        historial->setString(1, tabla);
        historial->setInt(2, static_cast<int>(id));
        cout << "\n--- HISTORIAL DEL REGISTRO ---" << endl;
        mostrarFilas(historial.get(), {"ID_AUDITORIA", "ACCION", "USUARIO_SISTEMA",
                                       "FECHA_HORA", "VALOR_ANTERIOR", "VALOR_NUEVO"});
    } catch (const CancelarOperacionException&) { throw; }
      catch (const exception& e) { cout << "No se pudo consultar la auditoria: " << e.what() << endl; }
}

static void verLogUsuarios() {
    try {
        cout << "\n--- LOG DE USUARIOS (ultimos 100 registros) ---" << endl;
        unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
            "CALL SP_OBTENER_LOG_USUARIOS()"));
        mostrarFilas(ps.get(), {"ID_LOG", "USUARIO_AFECTADO", "ACCION", "VALOR_ANTERIOR",
                                "VALOR_NUEVO", "FECHA_CAMBIO", "USUARIO_ADMIN"});
    } catch (const CancelarOperacionException&) { throw; }
      catch (const exception& e) { cout << "No se pudo consultar el log de usuarios: " << e.what() << endl; }
}

enum class AccionAccesos {
    Ver, Limpiar, Auditoria, LogUsuarios, Volver
};

struct OpcionAccesos {
    const char* etiqueta;
    const char* permiso;   // vacio = siempre visible
    AccionAccesos accion;
};

// (24/10/2026) Mismo patron que el resto de los submenus: lista visible
// numerada y Volver como opcion. El item del menu principal ya pide
// GESTIONAR_ROLES, asi que hoy las tres opciones se ven siempre.
static const vector<OpcionAccesos>& opcionesAccesos() {
    static const vector<OpcionAccesos> opciones = {
        {"Ver ultimos accesos",      "GESTIONAR_ROLES", AccionAccesos::Ver},
        {"Limpiar accesos antiguos", "GESTIONAR_ROLES", AccionAccesos::Limpiar},
        {"Auditoria del sistema",    "CONSULTAR_REPORTES", AccionAccesos::Auditoria},
        {"Log de usuarios",          "USUARIOS_VER", AccionAccesos::LogUsuarios},
        {"Volver al Menu Principal", "",                AccionAccesos::Volver}
    };
    return opciones;
}

static bool puedeVerOpcionAccesos(const OpcionAccesos& opcion) {
    if (opcion.permiso == nullptr || opcion.permiso[0] == '\0') return true;
    return tienePermiso(opcion.permiso);
}

static vector<const OpcionAccesos*> opcionesAccesosVisibles() {
    vector<const OpcionAccesos*> visibles;
    for (const OpcionAccesos& opcion : opcionesAccesos()) {
        if (puedeVerOpcionAccesos(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

// Numera sobre lo visible: si un rol no tiene una accion, no queda hueco.
static void imprimirMenuAccesos(const vector<const OpcionAccesos*>& visibles) {
    cout << "\n=== MODULO DE ACCESOS ===" << endl;
    int n = 0;
    for (const OpcionAccesos* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
    cout << "=========================" << endl;
}

}  // namespace

void ejecutarSubmenuAccesos() {
    int opcion = 0;

    while (true) {
        vector<const OpcionAccesos*> visibles = opcionesAccesosVisibles();
        imprimirMenuAccesos(visibles);
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            break;
        }
        if (opcion < 1 || opcion > (int)visibles.size()) {
            cout << ROJO << "Opcion no valida." << RESET << endl;
            continue;
        }

        const OpcionAccesos& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionAccesos::Ver:     listarAccesos(); break;
            case AccionAccesos::Limpiar: limpiarAccesos(); break;
            case AccionAccesos::Auditoria: verAuditoria(); break;
            case AccionAccesos::LogUsuarios: verLogUsuarios(); break;
            case AccionAccesos::Volver:  return;
        }
        pausar();
    }
}
