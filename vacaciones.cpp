#include <iostream>
#include <string>
#include <memory>
#include <vector>
#include <cstdio>
#include <mysql_connection.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

#include "vacaciones.h"
#include "database.h"
#include "seguridad.h"
#include "formulario.h"
#include "roles.h"
#include "colores.h"
#include "tabla.h"
#include "sesion.h"

using namespace std;

// Modulo 12-VACACIONES_EMPLEADOS. Se mantiene separado de permisos.cpp para
// no mezclar dos modulos: cada uno tiene sus propios SP y su propia pantalla.
// Dos pantallas sobre los mismos SP:
// - misVacacionesUI(): el empleado ve su historial, solicita y edita pendientes propias.
// - gestionarVacacionesUI(): RRHH/ADMIN aprueba, rechaza o corrige las fechas
//   de las pendientes. La propiedad se comprueba tambien dentro del SP.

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

// Historial propio, de la solicitud mas reciente a la mas antigua (lo ordena
// el SP). Una solicitud PENDIENTE todavia no es una ausencia firme.
static void mostrarHistorialPropio(int idEmpleado) {
    cout << "\n--- MI HISTORIAL DE VACACIONES ---" << endl;
    try {
        std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
            "CALL SP_HISTORIAL_VACACIONES_EMPLEADO(?)"));
        ps->setInt(1, idEmpleado);
        std::unique_ptr<sql::ResultSet> res(ps->executeQuery());

        const size_t W_ID = 5, W_INI = 10, W_FIN = 10, W_EST = 10, W_REG = 19;
        const size_t ANCHO = W_ID + W_INI + W_FIN + W_EST + W_REG + 4 * 3;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("INICIO", W_INI) << " | "
             << tablaCelda("FIN", W_FIN) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("REGISTRO", W_REG) << "\n"
             << tablaLinea(ANCHO) << "\n";
        bool hay = false;
        while (res->next()) {
            hay = true;
            string estado = res->getString("ESTADO");
            const string& color = (estado == "APROBADO") ? VERDE
                                : (estado == "PENDIENTE") ? AMARILLO : ROJO;
            cout << tablaCelda(to_string(res->getInt("ID_VACACION")), W_ID) << " | "
                 << tablaCelda(res->getString("FECHA_INICIO"), W_INI) << " | "
                 << tablaCelda(res->getString("FECHA_FIN"), W_FIN) << " | "
                 << color << tablaCelda(estado, W_EST) << RESET << " | "
                 << tablaCelda(res->getString("FECHA_REGISTRO"), W_REG) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }

        if (!hay) {
            cout << "[!] Todavia no tienes solicitudes de vacaciones." << endl;
        }

        res.reset();
        drenarResultados(ps.get());
    } catch (const exception &e) {
        cout << ROJO << "No se pudo leer el historial: " << e.what() << RESET << endl;
    }
}

// Alta de una solicitud propia. El SP valida retroactivos, solapamiento y el
// tope de 15 dias; aca solo se piden las fechas en el formato de MariaDB.
static void crearSolicitudVacaciones(int idEmpleado) {
    cout << "\n--- NUEVA SOLICITUD DE VACACIONES ---" << endl;
    cout << "Las fechas se piden como YYYY-MM-DD (pueden ser futuras)." << endl;

    try {
        string inicio, fin;
        Formulario formulario = {
            {"Fecha de inicio", "", [&]() { return pedirFechaFormulario("Fecha de inicio (YYYY-MM-DD): ", inicio); }},
            {"Fecha de fin", "", [&]() {
                for (;;) {
                    pedirFechaFormulario("Fecha de fin (YYYY-MM-DD): ", fin);
                    if (fin >= inicio) return fin;
                    cout << "[!] La fecha de fin no puede ser menor a la de inicio." << endl;
                }
            }}
        };
        pedirTodos(formulario);
        for (;;) {
            if (fin < inicio) {
                cout << "[!] La fecha de fin no puede ser menor a la de inicio." << endl;
                formulario[1].valor = formulario[1].pedir();
            }
            string mensaje;
            try {
                std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
                    "CALL SP_SOLICITAR_VACACIONES(?, ?, ?)"));
                ps->setInt(1, idEmpleado);
                ps->setString(2, inicio);
                ps->setString(3, fin);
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

static void editarSolicitudPropia(int idEmpleado);

// Refresh the employee history after creating or editing a request.
namespace {

enum class AccionMisVacaciones {
    NuevaSolicitud, Volver, EditarSolicitud
};

struct OpcionMisVacaciones {
    const char* etiqueta;
    const char* permiso;   // vacio = siempre visible
    AccionMisVacaciones accion;
};

// (24/10/2026) Mismo patron que el resto de los submenus: lista visible
// numerada y Volver como opcion. El item del menu principal ya pide
// SOLICITAR_PERMISO; Volver conserva su numero para no cambiar la navegacion.
static const vector<OpcionMisVacaciones>& opcionesMisVacaciones() {
    static const vector<OpcionMisVacaciones> opciones = {
        {"Nueva solicitud",          "SOLICITAR_PERMISO", AccionMisVacaciones::NuevaSolicitud},
        {"Volver al Menu Principal", "",                 AccionMisVacaciones::Volver},
        {"Editar solicitud pendiente", "SOLICITAR_PERMISO", AccionMisVacaciones::EditarSolicitud}
    };
    return opciones;
}

static bool puedeVerOpcionMisVacaciones(const OpcionMisVacaciones& opcion) {
    if (opcion.permiso == nullptr || opcion.permiso[0] == '\0') return true;
    return tienePermiso(opcion.permiso);
}

static vector<const OpcionMisVacaciones*> opcionesMisVacacionesVisibles() {
    vector<const OpcionMisVacaciones*> visibles;
    for (const OpcionMisVacaciones& opcion : opcionesMisVacaciones()) {
        if (puedeVerOpcionMisVacaciones(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

// Numera sobre lo visible: si un rol no tiene una accion, no queda hueco.
static void imprimirMenuMisVacaciones(const vector<const OpcionMisVacaciones*>& visibles) {
    int n = 0;
    for (const OpcionMisVacaciones* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
}

}  // namespace

void misVacacionesUI() {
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
        vector<const OpcionMisVacaciones*> visibles = opcionesMisVacacionesVisibles();
        cout << MAGENTA << "\n=== MIS VACACIONES ===" << RESET << endl;
        mostrarHistorialPropio(idEmpleado);
        cout << endl;
        imprimirMenuMisVacaciones(visibles);

        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            break;
        }
        if (opcion < 1 || opcion > (int)visibles.size()) {
            cout << ROJO << "Opcion no valida." << RESET << endl;
            continue;
        }

        const OpcionMisVacaciones& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionMisVacaciones::NuevaSolicitud:
                try {
                    crearSolicitudVacaciones(idEmpleado);
                } catch (const CancelarOperacionException &e) {
                    cout << "\n[!] " << e.what() << endl;
                } catch (const exception &e) {
                    cout << ROJO << "No se pudo crear la solicitud: " << e.what() << RESET << endl;
                }
                break;
            case AccionMisVacaciones::Volver:
                return;
            case AccionMisVacaciones::EditarSolicitud:
                try {
                    editarSolicitudPropia(idEmpleado);
                } catch (const CancelarOperacionException &e) {
                    cout << "\n[!] " << e.what() << endl;
                } catch (const exception &e) {
                    cout << ROJO << "No se pudieron editar las fechas: " << e.what() << RESET << endl;
                }
                break;
        }
        pausar();
    }
}

struct VacacionPendiente {
    int id;
    string nombre;
    string fechaInicio;
    string fechaFin;
    string fechaRegistro;
};

static vector<VacacionPendiente> listarVacacionesPendientes() {
    vector<VacacionPendiente> pendientes;

    std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
        "CALL SP_LISTAR_VACACIONES_PENDIENTES()"));
    std::unique_ptr<sql::ResultSet> res(ps->executeQuery());
    while (res->next()) {
        VacacionPendiente v;
        v.id = res->getInt("ID_VACACION");
        v.nombre = res->getString("NOMBRE");
        v.fechaInicio = res->getString("FECHA_INICIO");
        v.fechaFin = res->getString("FECHA_FIN");
        v.fechaRegistro = res->getString("FECHA_REGISTRO");
        pendientes.push_back(v);
    }
    res.reset();
    drenarResultados(ps.get());
    return pendientes;
}

// Editar las fechas de una solicitud PENDIENTE (21/11/2026). El SP re-valida
// el solapamiento contra las otras solicitudes del empleado y que la fecha no
// quede en el pasado: aca solo se piden las fechas. Enter deja la que estaba.
static void editarFechasVacacion(const VacacionPendiente& v) {
    cout << "\n--- EDITAR FECHAS DE LA SOLICITUD #" << v.id << " ---" << endl;
    cout << "Actual: del " << v.fechaInicio << " al " << v.fechaFin
         << ". Deja en blanco lo que no quieras cambiar." << endl;

    try {
        string inicio, fin;
        Formulario formulario = {
            {"Fecha de inicio", "", [&]() {
                return pedirFechaFormulario("Nueva fecha de inicio (YYYY-MM-DD, Enter = igual): ", inicio, true);
            }},
            {"Fecha de fin", "", [&]() {
                return pedirFechaFormulario("Nueva fecha de fin (YYYY-MM-DD, Enter = igual): ", fin, true);
            }}
        };
        pedirTodos(formulario);
        if (inicio.empty() && fin.empty()) {
            cout << AMARILLO << "[!] No cambiaste ninguna fecha." << RESET << endl;
            return;
        }
        for (;;) {
            string mensaje;
            const string& inicioEfectivo = inicio.empty() ? v.fechaInicio : inicio;
            const string& finEfectivo = fin.empty() ? v.fechaFin : fin;
            if (finEfectivo < inicioEfectivo) {
                mensaje = "ERROR: LA FECHA DE FIN NO PUEDE SER MENOR A LA DE INICIO.";
            } else {
                try {
                    std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
                        "CALL SP_ACTUALIZAR_VACACIONES(?, ?, ?)"));
                    ps->setInt(1, v.id);
                    if (inicio.empty()) ps->setNull(2, sql::DataType::DATE);
                    else ps->setString(2, inicio);
                    if (fin.empty()) ps->setNull(3, sql::DataType::DATE);
                    else ps->setString(3, fin);
                    mensaje = Recogermensaje(ps.get());
                    drenarResultados(ps.get());
                    if (!mensajeDeError(mensaje)) { mostrarMensaje(mensaje); return; }
                } catch (const sql::SQLException& e) { mensaje = e.what(); }
            }
            if (!corregirTrasError(formulario, mensaje)) {
                cout << "Solicitud no guardada." << endl; return;
            }
        }
    } catch (const CancelarOperacionException&) {
        cout << "Solicitud no guardada." << endl;
    }
}

static void editarSolicitudPropia(int idEmpleado) {
    vector<VacacionPendiente> pendientes;
    std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
        "CALL SP_HISTORIAL_VACACIONES_EMPLEADO(?)"));
    ps->setInt(1, idEmpleado);
    std::unique_ptr<sql::ResultSet> res(ps->executeQuery());
    while (res->next()) {
        if (res->getString("ESTADO") == "PENDIENTE") {
            pendientes.push_back({res->getInt("ID_VACACION"), "",
                res->getString("FECHA_INICIO"), res->getString("FECHA_FIN"), ""});
        }
    }
    res.reset();
    drenarResultados(ps.get());
    if (pendientes.empty()) {
        cout << "[!] No tienes solicitudes pendientes para editar." << endl;
        return;
    }
    int id = (int)leerNumeroConIntentos("ID de tu solicitud pendiente (0 = volver): ", 0, 2147483647);
    if (id == 0) return;
    for (const auto& v : pendientes) {
        if (v.id == id) {
            editarFechasVacacion(v);
            return;
        }
    }
    cout << ROJO << "[!] Ese ID no pertenece a tus solicitudes pendientes." << RESET << endl;
}

// Pantalla de RRHH/ADMIN: lista pendientes, resuelve una y vuelve a listar.
// El SP rechaza cualquier intento de resolver dos veces la misma solicitud.
void gestionarVacacionesUI() {
    if (globalCon == nullptr) {
        cout << ROJO << "No hay conexión activa a la base de datos." << RESET << endl;
        return;
    }

    for (;;) {
        vector<VacacionPendiente> pendientes;
        try {
            pendientes = listarVacacionesPendientes();
        } catch (const exception &e) {
            cout << ROJO << "No se pudieron listar las vacaciones pendientes: "
                 << e.what() << RESET << endl;
            return;
        }

        cout << MAGENTA << "\n=== VACACIONES PENDIENTES ===" << RESET << endl;
        if (pendientes.empty()) {
            cout << "[!] No hay solicitudes de vacaciones pendientes." << endl;
            return;
        }

        const size_t W_ID = 5, W_NOM = 22, W_INI = 10, W_FIN = 10, W_REG = 19;
        const size_t ANCHO = W_ID + W_NOM + W_INI + W_FIN + W_REG + 4 * 3;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("EMPLEADO", W_NOM) << " | "
             << tablaCelda("INICIO", W_INI) << " | "
             << tablaCelda("FIN", W_FIN) << " | "
             << tablaCelda("REGISTRO", W_REG) << "\n"
             << tablaLinea(ANCHO) << "\n";
        for (const VacacionPendiente& v : pendientes) {
            cout << tablaCelda(to_string(v.id), W_ID) << " | "
                 << tablaCelda(v.nombre, W_NOM) << " | "
                 << tablaCelda(v.fechaInicio, W_INI) << " | "
                 << tablaCelda(v.fechaFin, W_FIN) << " | "
                 << tablaCelda(v.fechaRegistro, W_REG) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }

        int idVacacion = 0;
        try {
            idVacacion = (int)leerNumeroConIntentos(
                "ID de la vacacion a gestionar (0 = volver): ", 0, 2147483647);
        } catch (const CancelarOperacionException &e) {
            cout << "\n[!] " << e.what() << endl;
            return;
        }
        if (idVacacion == 0) return;

        const VacacionPendiente* elegida = nullptr;
        for (const VacacionPendiente& v : pendientes) {
            if (v.id == idVacacion) {
                elegida = &v;
                break;
            }
        }
        if (elegida == nullptr) {
            cout << ROJO << "[!] El ID " << idVacacion
                 << " no está en la lista de pendientes." << RESET << endl;
            pausar();
            continue;
        }

        cout << "\nVacacion #" << elegida->id << " de " << elegida->nombre
             << " del " << elegida->fechaInicio << " al " << elegida->fechaFin << endl;

        int accion = 0;
        try {
            accion = (int)leerNumeroConIntentos(
                "Accion (1 Aprobar / 2 Rechazar / 3 Editar fechas): ", 1, 3);
        } catch (const CancelarOperacionException &e) {
            cout << "\n[!] " << e.what() << endl;
            return;
        }

        // (21/11/2026) Editar no resuelve la solicitud: mueve las fechas y
        // vuelve a listar. El estado lo cambian 1 y 2, como siempre.
        if (accion == 3) {
            try {
                editarFechasVacacion(*elegida);
            } catch (const CancelarOperacionException &e) {
                cout << "\n[!] " << e.what() << endl;
            } catch (const exception &e) {
                cout << ROJO << "No se pudieron editar las fechas: "
                     << e.what() << RESET << endl;
            }
            pausar();
            continue;
        }

        const char* nuevoEstado = (accion == 1) ? "APROBADO" : "RECHAZADO";
        try {
            std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
                "CALL SP_GESTIONAR_VACACION(?, ?)"));
            ps->setInt(1, idVacacion);
            ps->setString(2, nuevoEstado);

            string mensaje = Recogermensaje(ps.get());
            drenarResultados(ps.get());
            mostrarMensaje(mensaje);
        } catch (const exception &e) {
            cout << ROJO << "No se pudo gestionar la vacacion: "
                 << e.what() << RESET << endl;
        }
        pausar();

        // Vuelve a listar: la solicitud resuelta ya no aparece y, si no queda
        // ninguna, el proximo ciclo lo avisa.
    }
}
