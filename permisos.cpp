#include <iostream>
#include <string>
#include <memory>
#include <vector>
#include <cstdio>
#include <mysql_connection.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

#include "permisos.h"
#include "database.h"
#include "seguridad.h"
#include "formulario.h"
#include "roles.h"
#include "colores.h"
#include "tabla.h"
#include "paginacion.h"
#include "sesion.h"

using namespace std;

// Modulo 13-PERMISOS_EMPLEADOS. Tres pantallas sobre permisos de empleado:
// - misPermisosUI(): el empleado ve su historial y pide permisos nuevos.
// - gestionarPermisosUI(): RRHH/ADMIN resuelve los pendientes.
// - verAuditoriaPermisosUI(): (12/11/2026) la bitacora del modulo 69, con quien
//   dio de alta, aprobo, rechazo o borro cada permiso.

// El usuario de la sesion no guarda el ID de empleado: se busca en USUARIOS
// por USUARIO (el mismo criterio que usa el login para entrar).
static int empleadoDeSesion() {
    if (!sesionActiva() || globalCon == nullptr) return 0;

    std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
        "SELECT ID_EMPLEADO FROM USUARIOS WHERE USUARIO = ?"));
    ps->setString(1, sesionActual.username);

    std::unique_ptr<sql::ResultSet> res(ps->executeQuery());
    int idEmpleado = 0;
    if (res->next()) {
        idEmpleado = res->isNull("ID_EMPLEADO") ? 0 : res->getInt("ID_EMPLEADO");
    }
    res.reset();
    drenarResultados(ps.get());
    return idEmpleado;
}

static bool fechaFormularioValida(const string& s) {
    if (s.size() != 10 || s[4] != '-' || s[7] != '-') return false;
    for (size_t i = 0; i < s.size(); ++i)
        if (i != 4 && i != 7 && (s[i] < '0' || s[i] > '9')) return false;
    int y = stoi(s.substr(0, 4)), m = stoi(s.substr(5, 2)), d = stoi(s.substr(8, 2));
    if (y < 1000 || m < 1 || m > 12 || d < 1) return false;
    const int dias[] = {31,28,31,30,31,30,31,31,30,31,30,31};
    int maximo = dias[m - 1] + (m == 2 && (y % 400 == 0 || (y % 4 == 0 && y % 100 != 0)));
    return d <= maximo;
}

static string pedirFechaFormulario(const string& prompt, string& valor, bool opcional = false) {
    for (;;) {
        string nuevo = leerDatoSeguro(prompt);
        if (!cin) throw CancelarOperacionException();
        if (opcional && nuevo.empty()) return valor;
        if (fechaFormularioValida(nuevo)) { valor = nuevo; return valor; }
        cout << "[!] Fecha invalida. Use YYYY-MM-DD." << endl;
    }
}

static bool mensajeDeError(const string& mensaje) {
    return mensaje.rfind("Error DB:", 0) == 0 || mensaje.rfind("ERROR:", 0) == 0;
}

static void mostrarMensaje(const string& mensaje) {
    if (mensajeDeError(mensaje)) {
        cout << ROJO << mensaje << RESET << endl;
    } else {
        cout << VERDE << mensaje << RESET << endl;
    }
}

// Historial propio, del mas reciente al mas antiguo (lo ordena el SP).
static void mostrarHistorialPropio(int idEmpleado) {
    cout << "\n--- MI HISTORIAL DE PERMISOS ---" << endl;
    try {
        std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
            "CALL SP_HISTORIAL_PERMISOS_EMPLEADO(?)"));
        ps->setInt(1, idEmpleado);
        std::unique_ptr<sql::ResultSet> res(ps->executeQuery());

        // (08/11/2026) tablaCelda en vez de printf: printf cuenta BYTES y un
        // nombre con acento o simbolo corria las columnas siguientes.
        const size_t W_TIPO = 11, W_FEC = 10, W_EST = 10, W_DES = 45;
        const size_t ANCHO = W_TIPO + W_FEC * 2 + W_EST + W_DES + 4 * 3;
        cout << "\n"
             << tablaCelda("TIPO", W_TIPO) << " | "
             << tablaCelda("INICIO", W_FEC) << " | "
             << tablaCelda("FIN", W_FEC) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("DESCRIPCION", W_DES) << "\n"
             << tablaLinea(ANCHO) << "\n";

        bool hay = false;
        while (res->next()) {
            hay = true;
            string estado = res->getString("ESTADO");
            const string& color = (estado == "APROBADO") ? VERDE
                                : (estado == "PENDIENTE") ? AMARILLO : ROJO;
            cout << tablaCelda(res->getString("TIPO_PERMISO"), W_TIPO) << " | "
                 << tablaCelda(res->getString("FECHA_INICIO"), W_FEC) << " | "
                 << tablaCelda(res->getString("FECHA_FIN"), W_FEC) << " | "
                 << color << tablaCelda(estado, W_EST) << RESET << " | "
                 << tablaCelda(res->isNull("DESCRIPCION") ? "" : res->getString("DESCRIPCION"), W_DES) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }

        if (!hay) {
            cout << "[!] Todavia no tienes solicitudes de permiso." << endl;
        }
        cout << tablaLinea(ANCHO) << endl;

        res.reset();
        drenarResultados(ps.get());
    } catch (const exception &e) {
        cout << ROJO << "No se pudo leer el historial: " << e.what() << RESET << endl;
    }
}

// Alta de una solicitud propia. El SP valida retroactivos y solapamientos;
// aca solo se pide el tipo y las fechas en el formato que espera MariaDB.
static void crearSolicitudPermiso(int idEmpleado) {
    cout << "\n--- NUEVA SOLICITUD DE PERMISO ---" << endl;
    cout << "1. MEDICO" << endl;
    cout << "2. PERSONAL" << endl;
    cout << "3. ESTUDIO" << endl;
    cout << "4. LICENCIA" << endl;
    cout << "5. SIN_SUELDO" << endl;

    static const char* tipos[] = {"MEDICO", "PERSONAL", "ESTUDIO", "LICENCIA", "SIN_SUELDO"};
    try {
        int opcionTipo = 0;
        string inicio, fin, descripcion;
        Formulario formulario = {
            {"Tipo", "", [&]() {
                opcionTipo = (int)leerNumeroConIntentos("Tipo de permiso: ", 1, 5);
                return string(tipos[opcionTipo - 1]);
            }},
            {"Fecha de inicio", "", [&]() { return pedirFechaFormulario("Fecha de inicio (YYYY-MM-DD): ", inicio); }},
            {"Fecha de fin", "", [&]() {
                for (;;) {
                    pedirFechaFormulario("Fecha de fin (YYYY-MM-DD): ", fin);
                    if (fin >= inicio) return fin;
                    cout << "[!] La fecha de fin no puede ser menor a la de inicio." << endl;
                }
            }},
            {"Descripcion", "", [&]() {
                descripcion = leerDatoSeguro("Descripcion (opcional): ");
                if (!cin) throw CancelarOperacionException();
                return descripcion;
            }}
        };
        pedirTodos(formulario);
        for (;;) {
            if (fin < inicio) {
                cout << "[!] La fecha de fin no puede ser menor a la de inicio." << endl;
                formulario[2].valor = formulario[2].pedir();
            }
            string mensaje;
            try {
                std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
                    "CALL SP_SOLICITAR_PERMISO(?, ?, ?, ?, ?)"));
                ps->setInt(1, idEmpleado);
                ps->setString(2, tipos[opcionTipo - 1]);
                ps->setString(3, inicio);
                ps->setString(4, fin);
                ps->setString(5, descripcion);
                mensaje = Recogermensaje(ps.get());
                drenarResultados(ps.get());
                if (!mensajeDeError(mensaje)) { mostrarMensaje(mensaje); return; }
            } catch (const sql::SQLException& e) { mensaje = e.what(); }
            if (!corregirTrasError(formulario, mensaje)) {
                cout << "Solicitud no guardada." << endl; return;
            }
        }
    } catch (const CancelarOperacionException&) {
        cout << "Solicitud no guardada." << endl;
    }
}

// Pantalla del empleado: historial + alta, en loop para refrescar la lista
// despues de cada solicitud. No edita ni borra.
namespace {

enum class AccionMisPermisos {
    NuevaSolicitud, Volver
};

struct OpcionMisPermisos {
    const char* etiqueta;
    const char* permiso;   // vacio = siempre visible
    AccionMisPermisos accion;
};

// (24/10/2026) Mismo patron que el resto de los submenus: lista visible
// numerada y Volver como opcion. El item del menu principal ya pide
// SOLICITAR_PERMISO, asi que hoy las dos opciones se ven siempre.
static const vector<OpcionMisPermisos>& opcionesMisPermisos() {
    static const vector<OpcionMisPermisos> opciones = {
        {"Nueva solicitud",          "SOLICITAR_PERMISO", AccionMisPermisos::NuevaSolicitud},
        {"Volver al Menu Principal", "",                 AccionMisPermisos::Volver}
    };
    return opciones;
}

static bool puedeVerOpcionMisPermisos(const OpcionMisPermisos& opcion) {
    if (opcion.permiso == nullptr || opcion.permiso[0] == '\0') return true;
    return tienePermiso(opcion.permiso);
}

static vector<const OpcionMisPermisos*> opcionesMisPermisosVisibles() {
    vector<const OpcionMisPermisos*> visibles;
    for (const OpcionMisPermisos& opcion : opcionesMisPermisos()) {
        if (puedeVerOpcionMisPermisos(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

// Numera sobre lo visible: si un rol no tiene una accion, no queda hueco.
static void imprimirMenuMisPermisos(const vector<const OpcionMisPermisos*>& visibles) {
    int n = 0;
    for (const OpcionMisPermisos* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
}

}  // namespace

void misPermisosUI() {
    if (!sesionActiva() || globalCon == nullptr) {
        cout << ROJO << "No hay sesión activa." << RESET << endl;
        return;
    }

    int idEmpleado = 0;
    try {
        idEmpleado = empleadoDeSesion();
    } catch (const exception &e) {
        cout << ROJO << "No se pudo identificar tu empleado: " << e.what() << RESET << endl;
        return;
    }

    if (idEmpleado <= 0) {
        cout << ROJO << "Tu usuario no está vinculado a un empleado. "
             << "Pide a administración que lo asocie en Usuarios." << RESET << endl;
        pausar();
        return;
    }

    int opcion = 0;
    while (true) {
        vector<const OpcionMisPermisos*> visibles = opcionesMisPermisosVisibles();
        cout << MAGENTA << "\n=== MIS PERMISOS ===" << RESET << endl;
        mostrarHistorialPropio(idEmpleado);
        cout << endl;
        imprimirMenuMisPermisos(visibles);

        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            break;
        }
        if (opcion < 1 || opcion > (int)visibles.size()) {
            cout << ROJO << "Opcion no valida." << RESET << endl;
            continue;
        }

        const OpcionMisPermisos& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionMisPermisos::NuevaSolicitud:
                try {
                    crearSolicitudPermiso(idEmpleado);
                } catch (const CancelarOperacionException &e) {
                    cout << "\n[!] " << e.what() << endl;
                } catch (const exception &e) {
                    cout << ROJO << "No se pudo crear la solicitud: " << e.what() << RESET << endl;
                }
                break;
            case AccionMisPermisos::Volver:
                return;
        }
        pausar();
    }
}

struct PermisoPendiente {
    int id;
    string nombre;
    string tipo;
    string fechaInicio;
    string fechaFin;
    string descripcion;
};

static vector<PermisoPendiente> listarPermisosPendientes() {
    vector<PermisoPendiente> pendientes;

    std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
        "CALL SP_LISTAR_PERMISOS_PENDIENTES()"));
    std::unique_ptr<sql::ResultSet> res(ps->executeQuery());
    while (res->next()) {
        PermisoPendiente p;
        p.id = res->getInt("ID_PERMISO");
        p.nombre = res->getString("NOMBRE");
        p.tipo = res->getString("TIPO_PERMISO");
        p.fechaInicio = res->getString("FECHA_INICIO");
        p.fechaFin = res->getString("FECHA_FIN");
        p.descripcion = res->isNull("DESCRIPCION") ? "" : res->getString("DESCRIPCION");
        pendientes.push_back(p);
    }
    res.reset();
    drenarResultados(ps.get());
    return pendientes;
}

// Pantalla de RRHH/ADMIN: lista pendientes, resuelve uno y vuelve a listar.
// El SP rechaza cualquier intento de resolver dos veces el mismo permiso.
void gestionarPermisosUI() {
    if (globalCon == nullptr) {
        cout << ROJO << "No hay conexión activa a la base de datos." << RESET << endl;
        return;
    }

    for (;;) {
        vector<PermisoPendiente> pendientes;
        try {
            pendientes = listarPermisosPendientes();
        } catch (const exception &e) {
            cout << ROJO << "No se pudieron listar los permisos pendientes: "
                 << e.what() << RESET << endl;
            return;
        }

        cout << MAGENTA << "\n=== PERMISOS PENDIENTES ===" << RESET << endl;
        if (pendientes.empty()) {
            cout << "[!] No hay solicitudes de permiso pendientes." << endl;
            return;
        }

        // (08/11/2026) tablaCelda en vez de printf (printf cuenta bytes).
        const size_t W_ID = 5, W_EMP = 22, W_TIPO = 11, W_FEC = 10, W_DES = 35;
        const size_t ANCHO = W_ID + W_EMP + W_TIPO + W_FEC * 2 + W_DES + 5 * 3;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("EMPLEADO", W_EMP) << " | "
             << tablaCelda("TIPO", W_TIPO) << " | "
             << tablaCelda("INICIO", W_FEC) << " | "
             << tablaCelda("FIN", W_FEC) << " | "
             << tablaCelda("DESCRIPCION", W_DES) << "\n"
             << tablaLinea(ANCHO) << "\n";
        for (const PermisoPendiente& p : pendientes) {
            cout << tablaCelda(to_string(p.id), W_ID) << " | "
                 << tablaCelda(p.nombre, W_EMP) << " | "
                 << tablaCelda(p.tipo, W_TIPO) << " | "
                 << tablaCelda(p.fechaInicio, W_FEC) << " | "
                 << tablaCelda(p.fechaFin, W_FEC) << " | "
                 << tablaCelda(p.descripcion, W_DES) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }
        cout << tablaLinea(ANCHO) << endl;

        int idPermiso = 0;
        try {
            idPermiso = (int)leerNumeroConIntentos(
                "ID del permiso a gestionar (0 = volver): ", 0, 2147483647);
        } catch (const CancelarOperacionException &e) {
            cout << "\n[!] " << e.what() << endl;
            return;
        }
        if (idPermiso == 0) return;

        const PermisoPendiente* elegido = nullptr;
        for (const PermisoPendiente& p : pendientes) {
            if (p.id == idPermiso) {
                elegido = &p;
                break;
            }
        }
        if (elegido == nullptr) {
            cout << ROJO << "[!] El ID " << idPermiso
                 << " no está en la lista de pendientes." << RESET << endl;
            pausar();
            continue;
        }

        cout << "\nPermiso #" << elegido->id << " de " << elegido->nombre
             << ": " << elegido->tipo << " del " << elegido->fechaInicio
             << " al " << elegido->fechaFin << endl;

        int accion = 0;
        try {
            accion = (int)leerNumeroConIntentos(
                "Accion (1 Aprobar / 2 Rechazar): ", 1, 2);
        } catch (const CancelarOperacionException &e) {
            cout << "\n[!] " << e.what() << endl;
            return;
        }

        const char* nuevoEstado = (accion == 1) ? "APROBADO" : "RECHAZADO";
        try {
            std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
                "CALL SP_GESTIONAR_PERMISO(?, ?)"));
            ps->setInt(1, idPermiso);
            ps->setString(2, nuevoEstado);

            string mensaje = Recogermensaje(ps.get());
            drenarResultados(ps.get());
            mostrarMensaje(mensaje);
        } catch (const exception &e) {
            cout << ROJO << "No se pudo gestionar el permiso: "
                 << e.what() << RESET << endl;
        }
        pausar();

        // Vuelve a listar: el permiso resuelto ya no aparece y, si no queda
        // ninguno, el proximo ciclo lo avisa.
    }
}

// (12/11/2026) Bitacora de permisos, de solo lectura. Las filas las escriben
// los tres triggers del modulo 69; aca no se edita ni se borra nada, a
// proposito: una auditoria que la app puede reescribir no audita.
// Paginado con el mismo helper que compras y ventas (paginacion.h): la
// bitacora crece con cada cambio de estado y no se puede volcar entera.
void verAuditoriaPermisosUI() {
    if (globalCon == nullptr) {
        cout << ROJO << "No hay conexión activa a la base de datos." << RESET << endl;
        return;
    }

    cout << MAGENTA << "\n=== AUDITORIA DE PERMISOS ===" << RESET << endl;

    const size_t W_FEC = 19, W_ACC = 14, W_EMP = 22, W_TIPO = 11, W_EST = 21, W_USU = 15;
    const size_t ANCHO = W_FEC + W_ACC + W_EMP + W_TIPO + W_EST + W_USU + 5 * 3;
    cout << "\n"
         << tablaCelda("FECHA", W_FEC) << " | "
         << tablaCelda("ACCION", W_ACC) << " | "
         << tablaCelda("EMPLEADO", W_EMP) << " | "
         << tablaCelda("TIPO", W_TIPO) << " | "
         << tablaCelda("ESTADO", W_EST) << " | "
         << tablaCelda("QUIEN", W_USU) << "\n"
         << tablaLinea(ANCHO) << "\n";

    try {
        const int total = mostrarPaginadoSP(
            "CALL SP_CONSULTAR_AUDITORIA_PERMISOS_PAGINADO(?, ?)",
            "CALL SP_CONTAR_AUDITORIA_PERMISOS()",
            {},
            [=](sql::ResultSet *res) {
                const string accion = res->getString("ACCION");
                const string &color = (accion == "ALTA")  ? VERDE
                                    : (accion == "BAJA")  ? ROJO
                                                          : AMARILLO;
                // En el alta no habia estado anterior y en la baja no hay uno
                // nuevo: se muestran como "-" y no como "NULL".
                const string antes   = res->isNull("ESTADO_ANTERIOR") ? "-" : res->getString("ESTADO_ANTERIOR");
                const string despues = res->isNull("ESTADO_NUEVO")    ? "-" : res->getString("ESTADO_NUEVO");
                const string empleado = res->isNull("EMPLEADO")
                                      ? "(empleado borrado)" : res->getString("EMPLEADO");
                const string tipo = res->isNull("TIPO_PERMISO") ? "-" : res->getString("TIPO_PERMISO");
                // Sin sesion (SQL a mano o mantenimiento) el actor queda NULL:
                // el registro existe igual y hay que decirlo, no ocultarlo.
                const string quien = res->isNull("USUARIO_ADMIN")
                                   ? "(sin sesion)" : res->getString("USUARIO_ADMIN");

                cout << tablaCelda(res->getString("FECHA_CAMBIO"), W_FEC) << " | "
                     << color << tablaCelda(accion, W_ACC) << RESET << " | "
                     << tablaCelda(empleado, W_EMP) << " | "
                     << tablaCelda(tipo, W_TIPO) << " | "
                     << tablaCelda(antes + " > " + despues, W_EST) << " | "
                     << tablaCelda(quien, W_USU) << "\n"
                     << tablaLinea(ANCHO) << "\n";
            });

        if (total == 0) {
            cout << "[!] Todavia no hay movimientos de permisos registrados." << endl;
            return;
        }
        cout << tablaLinea(ANCHO) << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo leer la auditoria: " << e.what() << RESET << endl;
    }
}
