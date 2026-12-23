#include <iostream>
#include <string>
#include <memory>
#include <stdexcept>
#include <limits>
#include <vector>
#include <cctype>
#include <mysql_connection.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

#include "database.h"
#include "seguridad.h"
#include "formulario.h"
#include "paginacion.h"
#include "roles.h"
#include "colores.h"
#include "tabla.h"

using namespace std;

// ---------------------------------------------------------------------------
// Submenu dinamico: cada accion pide su permiso fino. Igual que el menu
// principal (roles.cpp) y los submenus de Usuarios y Empleados, la lista
// visible se arma antes de imprimir/numerar.
// ---------------------------------------------------------------------------
namespace {

enum class AccionCliente { Agregar, Actualizar, Estado, Buscar, Listar, Volver };

struct OpcionCliente {
    const char* etiqueta;
    const char* permiso;   // vacio = siempre visible
    AccionCliente accion;
};

static const vector<OpcionCliente>& opcionesClientes() {
    static const vector<OpcionCliente> opciones = {
        {"Agregar Cliente",           "CLIENTES_CREAR",  AccionCliente::Agregar},
        {"Actualizar Cliente",        "CLIENTES_EDITAR", AccionCliente::Actualizar},
        {"Cambiar Estado",            "CLIENTES_ESTADO", AccionCliente::Estado},
        {"Buscar Cliente",            "CLIENTES_VER",    AccionCliente::Buscar},
        {"Listar Clientes",           "CLIENTES_VER",    AccionCliente::Listar},
        {"Volver al Menu Principal",  "",                AccionCliente::Volver}
    };
    return opciones;
}

static bool puedeVerOpcion(const OpcionCliente& opcion) {
    if (opcion.permiso == nullptr || opcion.permiso[0] == '\0') return true;
    return tienePermiso(opcion.permiso);
}

static vector<const OpcionCliente*> opcionesVisibles() {
    vector<const OpcionCliente*> visibles;
    for (const OpcionCliente& opcion : opcionesClientes()) {
        if (puedeVerOpcion(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

// Numera sobre lo visible: si un rol no tiene una accion, no queda hueco.
static void imprimirMenuClientes(const vector<const OpcionCliente*>& visibles) {
    cout << "\n=== MODULO DE CLIENTES ===" << endl;
    int n = 0;
    for (const OpcionCliente* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
    cout << "=========================" << endl;
}

}  // namespace

static bool cedulaClienteValida(const string& cedula) {
    string limpia;
    for (unsigned char c : cedula)
        if (c != '-' && !isspace(c)) limpia += static_cast<char>(c);
    return limpia.size() == 11 && limpia.find_first_not_of("0123456789") == string::npos;
}

void registrarCliente() {
    cout << "\n--- REGISTRO DE CLIENTE ---" << endl;
    try {
        string nombre, cedula, telefono, email, direccion;
        Formulario formulario = {
            {"Nombre", "", [&]() {
                for (;;) {
                    nombre = leerDatoSeguro("Nombre completo: ");
                    if (!cin) throw CancelarOperacionException();
                    if (nombre.find_first_not_of(" \t\n\r\f\v") != string::npos) return nombre;
                    cout << "El nombre no puede estar vacio." << endl;
                }
            }},
            {"Cedula", "", [&]() {
                for (;;) {
                    cedula = leerDatoSeguro("Cedula (11 digitos): ");
                    if (!cin) throw CancelarOperacionException();
                    if (cedulaClienteValida(cedula)) return cedula;
                    cout << "La cedula debe tener 11 digitos." << endl;
                }
            }},
            {"Telefono", "", [&]() {
                for (;;) {
                    telefono = leerDatoSeguro("Telefono: ");
                    if (!cin) throw CancelarOperacionException();
                    // TRIM de MariaDB quita espacios, no exige un formato numerico.
                    if (telefono.find_first_not_of(' ') != string::npos) return telefono;
                    cout << "El telefono es obligatorio." << endl;
                }
            }},
            {"Email", "", [&]() {
                for (;;) {
                    email = leerDatoSeguro("Email: ");
                    if (!cin) throw CancelarOperacionException();
                    auto arroba = email.find('@');
                    if (arroba != string::npos && email.find('.', arroba + 1) != string::npos)
                        return email;
                    cout << "Email invalido: debe tener @ y un punto despues (ej: nombre@gmail.com)." << endl;
                }
            }},
            {"Direccion", "", [&]() {
                direccion = leerDatoSeguro("Direccion (Enter para omitir): ");
                if (!cin) throw CancelarOperacionException();
                return direccion;
            }}
        };
        pedirTodos(formulario);

        for (;;) {
            string respuesta;
            try {
                std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_INSERTAR_CLIENTES(?,?,?,?,?)"));
                pstmt->setString(1, nombre);
                pstmt->setString(2, telefono);
                pstmt->setString(3, email);
                if (direccion.empty()) pstmt->setNull(4, sql::DataType::VARCHAR);
                else pstmt->setString(4, direccion);
                pstmt->setString(5, cedula);

                respuesta = Recogermensaje(pstmt.get());
                if (respuesta.rfind("Error DB:", 0) != 0) {
                    cout << "\n--------------------------------------------" << endl;
                    cout << ">>> " << respuesta << " <<<" << endl;
                    cout << "--------------------------------------------" << endl;
                    drenarResultados(pstmt.get());
                    break;
                }
            } catch (const sql::SQLException& e) {
                respuesta = e.what();
            }
            if (!corregirTrasError(formulario, respuesta)) {
                cout << "Cliente no guardado." << endl;
                return;
            }
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
        cout << "Cliente no guardado." << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al registrar cliente: " << e.what() << endl;
    }
}

// (07/11/2026) Actualizar y cambiar estado muestran primero los clientes
// registrados: el ID deja de ser un dato que haya que memorizar. Devuelven
// cuantos hay para no pedir un ID sobre una lista vacia.
static int imprimirClientesParaElegir();
static int imprimirClientesParaEstado();

void actualizarCliente() {
    cout << "\n--- ACTUALIZAR CLIENTE ---" << endl;
    try {
        if (imprimirClientesParaElegir() == 0) {
            cout << "\n[!] No hay clientes registrados." << endl;
            return;
        }

        string idStr = leerDatoSeguro("ID del cliente: ");
        int idCliente = stoi(idStr);

        string nombre, telefono, email, direccion, cedula;
        auto pedir = [](const string& prompt, string& valor) {
            string nuevo = leerDatoSeguro(prompt);
            if (!cin) throw CancelarOperacionException();
            if (!nuevo.empty()) valor = nuevo;
        };
        Formulario formulario = {
            {"Nombre", "", [&]() {
                for (;;) {
                    pedir("Nuevo nombre (Enter para omitir): ", nombre);
                    if (nombre.empty() || nombre.find_first_not_of(" \t\n\r\f\v") != string::npos) return nombre;
                    cout << "El nombre no puede estar vacio." << endl;
                }
            }},
            {"Telefono", "", [&]() {
                for (;;) {
                    pedir("Nuevo telefono (Enter para omitir): ", telefono);
                    if (telefono.empty() || telefono.find_first_not_of(" \t\n\r\f\v()-") != string::npos) return telefono;
                    cout << "El telefono es obligatorio." << endl;
                }
            }},
            {"Email", "", [&]() {
                for (;;) {
                    pedir("Nuevo email (Enter para omitir): ", email);
                    string limpio;
                    for (char c : email) if (c != ' ') limpio += c;
                    auto arroba = limpio.find('@');
                    if (email.empty() || (arroba != string::npos && limpio.find('.', arroba + 1) != string::npos)) return email;
                    cout << "Email invalido: debe tener @ y un punto despues (ej: nombre@gmail.com)." << endl;
                }
            }},
            {"Direccion", "", [&]() { pedir("Nueva direccion (Enter para omitir): ", direccion); return direccion; }},
            {"Cedula", "", [&]() {
                for (;;) {
                    pedir("Nueva cedula (Enter para omitir): ", cedula);
                    if (cedula.empty() || cedulaClienteValida(cedula)) return cedula;
                    cout << "La cedula debe tener 11 digitos." << endl;
                }
            }}
        };
        pedirTodos(formulario);
        for (;;) {
        string respuesta;
        try {

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_ACTUALIZAR_CLIENTES(?, ?, ?, ?, ?, ?)"));
        pstmt->setInt(1, idCliente);

        if (nombre.empty()) pstmt->setNull(2, sql::DataType::VARCHAR); else pstmt->setString(2, nombre);
        if (telefono.empty()) pstmt->setNull(3, sql::DataType::VARCHAR); else pstmt->setString(3, telefono);
        if (email.empty()) pstmt->setNull(4, sql::DataType::VARCHAR); else pstmt->setString(4, email);
        if (direccion.empty()) pstmt->setNull(5, sql::DataType::VARCHAR); else pstmt->setString(5, direccion);
        if (cedula.empty()) pstmt->setNull(6, sql::DataType::VARCHAR); else pstmt->setString(6, cedula);

        respuesta = Recogermensaje(pstmt.get());
        if (respuesta.rfind("Error DB:", 0) != 0 && respuesta.rfind("ERROR:", 0) != 0) {
            cout << "\n--------------------------------------------" << endl;
            cout << ">>> " << respuesta << " <<<" << endl;
            cout << "--------------------------------------------" << endl;
            drenarResultados(pstmt.get());
            break;
        }
        } catch (const sql::SQLException& e) { respuesta = e.what(); }
        if (!corregirTrasError(formulario, respuesta)) {
            cout << "Cliente no actualizado." << endl;
            return;
        }
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
        cout << "Cliente no actualizado." << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] El ID debe ser numérico." << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al actualizar cliente: " << e.what() << endl;
    }
}

void cambiarEstadoCliente() {
    cout << "\n--- CAMBIAR ESTADO DEL CLIENTE ---" << endl;
    try {
        if (imprimirClientesParaEstado() == 0) {
            cout << "\n[!] No hay clientes registrados." << endl;
            return;
        }

        string idStr = leerDatoSeguro("ID del cliente: ");
        int idCliente = stoi(idStr);

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_TOGGLE_ESTADO_CLIENTES(?)"));
        pstmt->setInt(1, idCliente);

        string respuesta = Recogermensaje(pstmt.get());
        cout << "\n--------------------------------------------" << endl;
        cout << ">>> " << respuesta << " <<<" << endl;
        cout << "--------------------------------------------" << endl;

        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] El ID debe ser numérico." << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al cambiar estado del cliente: " << e.what() << endl;
    }
}

// (08/11/2026) Listados paginados de 10 en 10 con paginacion.h. El encabezado
// y el dibujo de cada fila quedan aca; el LIMIT/OFFSET y el COUNT los pone el
// paginador, que es el mismo que va a consumir la pantalla de Qt.
static const size_t CLI_W_ID = 4, CLI_W_NOM = 22, CLI_W_TEL = 12,
                    CLI_W_MAIL = 30, CLI_W_EST = 9;
static const size_t CLI_ANCHO =
    CLI_W_ID + CLI_W_NOM + CLI_W_TEL + CLI_W_MAIL + CLI_W_EST + 4 * 3;

static void imprimirEncabezadoClientes() {
    cout << "\n"
         << tablaCelda("ID", CLI_W_ID) << " | "
         << tablaCelda("NOMBRE", CLI_W_NOM) << " | "
         << tablaCelda("TELEFONO", CLI_W_TEL) << " | "
         << tablaCelda("EMAIL", CLI_W_MAIL) << " | "
         << tablaCelda("ESTADO", CLI_W_EST) << "\n"
         << tablaLinea(CLI_ANCHO) << "\n";
}

static void imprimirFilaCliente(sql::ResultSet *res) {
    string estado = res->getString("ESTADO");
    cout << tablaCelda(to_string(res->getInt("ID_CLIENTE")), CLI_W_ID) << " | "
         << tablaCelda(res->getString("NOMBRE"), CLI_W_NOM) << " | "
         << tablaCelda(res->getString("TELEFONO"), CLI_W_TEL) << " | "
         << tablaCelda(res->getString("EMAIL"), CLI_W_MAIL) << " | "
         << tablaColorEstado(estado) << tablaCelda(estado, CLI_W_EST) << RESET << "\n"
         << tablaLinea(CLI_ANCHO) << "\n";
}

// Misma consulta directa que el listado del menu: la guarda del modulo 66 vive
// en las rutinas, no en estas lecturas de pantalla.
static int imprimirClientesParaElegir() {
    imprimirEncabezadoClientes();
    return mostrarPaginado({
        "SELECT ID_CLIENTE, NOMBRE, TELEFONO, EMAIL, ESTADO FROM CLIENTES ORDER BY ID_CLIENTE",
        "SELECT COUNT(*) FROM CLIENTES",
        {} }, imprimirFilaCliente);
}

// Para cambiar el estado alcanza con ver a quien se le cambia: ID, nombre y
// estado actual.
static int imprimirClientesParaEstado() {
    const size_t W_ID = 4, W_NOM = 26, W_EST = 9;
    const size_t ANCHO = W_ID + W_NOM + W_EST + 2 * 3;
    cout << "\n"
         << tablaCelda("ID", W_ID) << " | "
         << tablaCelda("NOMBRE", W_NOM) << " | "
         << tablaCelda("ESTADO", W_EST) << "\n"
         << tablaLinea(ANCHO) << "\n";

    return mostrarPaginado({
        "SELECT ID_CLIENTE, NOMBRE, ESTADO FROM CLIENTES ORDER BY ID_CLIENTE",
        "SELECT COUNT(*) FROM CLIENTES",
        {} }, [=](sql::ResultSet *res) {
        string estado = res->getString("ESTADO");
        cout << tablaCelda(to_string(res->getInt("ID_CLIENTE")), W_ID) << " | "
             << tablaCelda(res->getString("NOMBRE"), W_NOM) << " | "
             << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << "\n"
             << tablaLinea(ANCHO) << "\n";
    });
}

void buscarCliente() {
    cout << "\n--- BUSCAR CLIENTE ---" << endl;
    try {
        string filtro = leerDatoSeguro("Ingrese nombre, email o telefono o Enter para ver todos: ");
        const string like = "%" + filtro + "%";

        imprimirEncabezadoClientes();
        int encontrado = mostrarPaginado({
            "SELECT ID_CLIENTE, NOMBRE, TELEFONO, EMAIL, ESTADO FROM CLIENTES "
            "WHERE (? = '' OR NOMBRE LIKE ? OR EMAIL LIKE ? OR TELEFONO LIKE ?) "
            "ORDER BY ID_CLIENTE",
            "SELECT COUNT(*) FROM CLIENTES "
            "WHERE (? = '' OR NOMBRE LIKE ? OR EMAIL LIKE ? OR TELEFONO LIKE ?)",
            {filtro, like, like, like} }, imprimirFilaCliente);

        if (encontrado == 0) {
            cout << "\n[!] No se encontraron clientes con: [" << (filtro.empty() ? "TODOS" : filtro) << "]" << endl;
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al buscar cliente: " << e.what() << endl;
    }
}

void listarClientes() {
    cout << "\n--- LISTADO DE CLIENTES ---" << endl;
    try {
        imprimirEncabezadoClientes();
        int encontrado = mostrarPaginado({
            "SELECT ID_CLIENTE, NOMBRE, TELEFONO, EMAIL, ESTADO FROM CLIENTES ORDER BY ID_CLIENTE",
            "SELECT COUNT(*) FROM CLIENTES",
            {} }, imprimirFilaCliente);

        if (encontrado == 0) {
            cout << "\n[!] No hay clientes registrados." << endl;
        }
    } catch (const CancelarOperacionException &e) {
        // (15/11/2026) 'xxx' en el paginador es cancelar, no un error de listado.
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al listar clientes: " << e.what() << endl;
    }
}

// Submenu de clientes: arma la lista visible con los permisos de la sesion,
// numera sobre lo visible y despacha por accion.
void ejecutarSubmenuClientes() {
    for (;;) {
        vector<const OpcionCliente*> visibles = opcionesVisibles();
        imprimirMenuClientes(visibles);

        int opcion = 0;
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            return;
        }
        if (opcion < 1 || opcion > (int)visibles.size()) {
            cout << ROJO << "Opcion no valida." << RESET << endl;
            continue;
        }

        const OpcionCliente& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionCliente::Agregar:     registrarCliente(); break;
            case AccionCliente::Actualizar:  actualizarCliente(); break;
            case AccionCliente::Estado:      cambiarEstadoCliente(); break;
            case AccionCliente::Buscar:      buscarCliente(); break;
            case AccionCliente::Listar:      listarClientes(); break;
            case AccionCliente::Volver:      return;
        }
        pausar();
    }
}

