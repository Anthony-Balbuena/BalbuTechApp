#include <iostream>
#include <string>
#include <memory>
#include <stdexcept>
#include <limits>
#include <vector>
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

namespace {

enum class AccionProveedor { Agregar, Actualizar, Estado, Buscar, Listar, Volver };

struct OpcionProveedor {
    const char* etiqueta;
    const char* permiso;   // vacio = siempre visible
    AccionProveedor accion;
};

static const vector<OpcionProveedor>& opcionesProveedores() {
    static const vector<OpcionProveedor> opciones = {
        {"Agregar proveedor",            "PROVEEDORES_CREAR",  AccionProveedor::Agregar},
        {"Actualizar proveedor",         "PROVEEDORES_EDITAR", AccionProveedor::Actualizar},
        {"Cambiar estado",               "PROVEEDORES_ESTADO", AccionProveedor::Estado},
        {"Buscar proveedor",             "PROVEEDORES_VER",    AccionProveedor::Buscar},
        {"Listar proveedores",           "PROVEEDORES_VER",    AccionProveedor::Listar},
        {"Volver al Menu Principal",     "",                   AccionProveedor::Volver}
    };
    return opciones;
}

static bool puedeVerOpcion(const OpcionProveedor& opcion) {
    if (opcion.permiso == nullptr || opcion.permiso[0] == '\0') return true;
    return tienePermiso(opcion.permiso);
}

static vector<const OpcionProveedor*> opcionesVisibles() {
    vector<const OpcionProveedor*> visibles;
    for (const OpcionProveedor& opcion : opcionesProveedores()) {
        if (puedeVerOpcion(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

static void imprimirMenuProveedores(const vector<const OpcionProveedor*>& visibles) {
    cout << "\n=== MODULO PROVEEDORES ===" << endl;
    int n = 0;
    for (const OpcionProveedor* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
    cout << "===========================" << endl;
}

}  // namespace

// (08/11/2026) Igual que en Clientes y Empleados: se lista antes de pedir el
// ID. "Actualizar" muestra ID y nombre; "Cambiar estado" agrega el estado y
// trae todos, activos e inactivos. Devuelven cuantos hay para no pedir un ID
// sobre una lista vacia.
static int imprimirProveedoresParaElegir();
static int imprimirProveedoresParaEstado();

// Las reglas difieren entre alta y edicion, como en los procedimientos.
static string pedirProveedor(const string& prompt, string& valor, int campo, bool editar) {
    for (;;) {
        string nuevo = leerDatoSeguro(prompt);
        if (!cin) throw CancelarOperacionException();
        if (!editar || !nuevo.empty()) valor = nuevo;
        if (editar && valor.empty()) return valor;
        bool valido = true;
        if (campo == 0) valido = valor.find_first_not_of(" \t\n\r\f\v") != string::npos;
        if (campo == 1) valido = valor.find_first_not_of(editar ? " \t\n\r\f\v()-" : " ") != string::npos;
        if (campo == 2) valido = valor.find_first_not_of(' ') != string::npos;
        if (valido) return valor;
        cout << (campo == 0 ? "El nombre no puede estar vacio." :
                 campo == 1 ? "El telefono no puede estar vacio." : "El email no puede estar vacio.") << endl;
    }
}

void registrarProveedor() {
    cout << "\n--- REGISTRO DE PROVEEDOR ---" << endl;
    try {
        string nombre, telefono, email, direccion;
        Formulario formulario = {
            {"Nombre", "", [&]() { return pedirProveedor("Nombre completo: ", nombre, 0, false); }},
            {"Telefono", "", [&]() { return pedirProveedor("Telefono: ", telefono, 1, false); }},
            {"Email", "", [&]() { return pedirProveedor("Email: ", email, 2, false); }},
            {"Direccion", "", [&]() { return pedirProveedor("Direccion (Enter para omitir): ", direccion, 3, false); }}
        };
        pedirTodos(formulario);
        for (;;) {
            string respuesta;
            try {
                unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_INSERTAR_PROVEEDOR(?,?,?,?)"));
                pstmt->setString(1, nombre);
                pstmt->setString(2, telefono);
                pstmt->setString(3, email);
                if (direccion.empty()) pstmt->setNull(4, sql::DataType::VARCHAR); else pstmt->setString(4, direccion);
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
                cout << "Proveedor no guardado." << endl;
                return;
            }
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
        cout << "Proveedor no guardado." << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] Los datos ingresados no son válidos." << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al registrar proveedor: " << e.what() << endl;
    }
}

void actualizarProveedor() {
    cout << "\n--- ACTUALIZAR PROVEEDOR ---" << endl;
    try {
        if (imprimirProveedoresParaElegir() == 0) {
            cout << "\n[!] No hay proveedores registrados." << endl;
            return;
        }
        string idStr = leerDatoSeguro("ID del proveedor: ");
        int idProveedor = stoi(idStr);
        string nombre, telefono, email, direccion;
        Formulario formulario = {
            {"Nombre", "", [&]() { return pedirProveedor("Nuevo nombre (Enter para omitir): ", nombre, 0, true); }},
            {"Telefono", "", [&]() { return pedirProveedor("Nuevo telefono (Enter para omitir): ", telefono, 1, true); }},
            {"Email", "", [&]() { return pedirProveedor("Nuevo email (Enter para omitir): ", email, 2, true); }},
            {"Direccion", "", [&]() { return pedirProveedor("Nueva direccion (Enter para omitir): ", direccion, 3, true); }}
        };
        pedirTodos(formulario);
        for (;;) {
            string respuesta;
            try {
                unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_ACTUALIZAR_PROVEEDOR(?,?,?,?,?)"));
                pstmt->setInt(1, idProveedor);
                if (nombre.empty()) pstmt->setNull(2, sql::DataType::VARCHAR); else pstmt->setString(2, nombre);
                if (telefono.empty()) pstmt->setNull(3, sql::DataType::VARCHAR); else pstmt->setString(3, telefono);
                if (email.empty()) pstmt->setNull(4, sql::DataType::VARCHAR); else pstmt->setString(4, email);
                if (direccion.empty()) pstmt->setNull(5, sql::DataType::VARCHAR); else pstmt->setString(5, direccion);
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
                cout << "Proveedor no actualizado." << endl;
                return;
            }
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
        cout << "Proveedor no actualizado." << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] El ID debe ser numérico." << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al actualizar proveedor: " << e.what() << endl;
    }
}

void cambiarEstadoProveedor() {
    cout << "\n--- CAMBIAR ESTADO DEL PROVEEDOR ---" << endl;
    try {
        if (imprimirProveedoresParaEstado() == 0) {
            cout << "\n[!] No hay proveedores registrados." << endl;
            return;
        }

        string idStr = leerDatoSeguro("ID del proveedor: ");
        int idProveedor = stoi(idStr);

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_TOGGLE_ESTADO_PROVEEDOR(?)"));
        pstmt->setInt(1, idProveedor);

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
        cout << "\n[!] Error al cambiar estado del proveedor: " << e.what() << endl;
    }
}

// (08/11/2026) Listados paginados de 10 en 10 con paginacion.h. El encabezado y
// el dibujo de cada fila quedan aca; el LIMIT/OFFSET y el COUNT los pone el
// paginador. La tabla completa sigue usandose para las consultas por SP, que no
// se pueden paginar sin cambiar la firma del procedimiento.
static const size_t PROV_W_ID = 4, PROV_W_NOM = 22, PROV_W_TEL = 12,
                    PROV_W_MAIL = 30, PROV_W_EST = 9;
static const size_t PROV_ANCHO =
    PROV_W_ID + PROV_W_NOM + PROV_W_TEL + PROV_W_MAIL + PROV_W_EST + 4 * 3;

static void imprimirEncabezadoProveedores() {
    cout << "\n"
         << tablaCelda("ID", PROV_W_ID) << " | "
         << tablaCelda("NOMBRE", PROV_W_NOM) << " | "
         << tablaCelda("TELEFONO", PROV_W_TEL) << " | "
         << tablaCelda("EMAIL", PROV_W_MAIL) << " | "
         << tablaCelda("ESTADO", PROV_W_EST) << "\n"
         << tablaLinea(PROV_ANCHO) << "\n";
}

static void imprimirFilaProveedor(sql::ResultSet *res) {
    string estado = res->getString("ESTADO");
    cout << tablaCelda(to_string(res->getInt("ID_PROVEEDOR")), PROV_W_ID) << " | "
         << tablaCelda(res->getString("NOMBRE"), PROV_W_NOM) << " | "
         << tablaCelda(res->getString("TELEFONO"), PROV_W_TEL) << " | "
         << tablaCelda(res->getString("EMAIL"), PROV_W_MAIL) << " | "
         << tablaColorEstado(estado) << tablaCelda(estado, PROV_W_EST) << RESET << "\n"
         << tablaLinea(PROV_ANCHO) << "\n";
}

// Consulta directa, igual que el listado del menu: la guarda del modulo 66 vive
// en las rutinas, no en estas lecturas de pantalla.
static int imprimirProveedoresParaElegir() {
    const size_t W_ID = 4, W_NOM = 30;
    const size_t ANCHO = W_ID + W_NOM + 3;
    cout << "\n"
         << tablaCelda("ID", W_ID) << " | "
         << tablaCelda("NOMBRE", W_NOM) << "\n"
         << tablaLinea(ANCHO) << "\n";

    return mostrarPaginado({
        "SELECT ID_PROVEEDOR, NOMBRE FROM PROVEEDORES ORDER BY ID_PROVEEDOR",
        "SELECT COUNT(*) FROM PROVEEDORES",
        {} }, [=](sql::ResultSet *res) {
        cout << tablaCelda(to_string(res->getInt("ID_PROVEEDOR")), W_ID) << " | "
             << tablaCelda(res->getString("NOMBRE"), W_NOM) << "\n"
             << tablaLinea(ANCHO) << "\n";
    });
}

// Para cambiar el estado alcanza con ver a quien se le cambia: ID, nombre y
// estado actual. Salen todos, activos e inactivos.
static int imprimirProveedoresParaEstado() {
    const size_t W_ID = 4, W_NOM = 26, W_EST = 9;
    const size_t ANCHO = W_ID + W_NOM + W_EST + 2 * 3;
    cout << "\n"
         << tablaCelda("ID", W_ID) << " | "
         << tablaCelda("NOMBRE", W_NOM) << " | "
         << tablaCelda("ESTADO", W_EST) << "\n"
         << tablaLinea(ANCHO) << "\n";

    return mostrarPaginado({
        "SELECT ID_PROVEEDOR, NOMBRE, ESTADO FROM PROVEEDORES ORDER BY ID_PROVEEDOR",
        "SELECT COUNT(*) FROM PROVEEDORES",
        {} }, [=](sql::ResultSet *res) {
        string estado = res->getString("ESTADO");
        cout << tablaCelda(to_string(res->getInt("ID_PROVEEDOR")), W_ID) << " | "
             << tablaCelda(res->getString("NOMBRE"), W_NOM) << " | "
             << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << "\n"
             << tablaLinea(ANCHO) << "\n";
    });
}

void buscarProveedor() {
    cout << "\n--- BUSCAR PROVEEDOR ---" << endl;
    try {
        string filtro = leerDatoSeguro("Ingrese nombre o telefono o Enter para ver todos: ");
        const string like = "%" + filtro + "%";

        // (08/11/2026) Paginado con SELECT directo: PROVEEDORES si tiene grant
        // de lectura para balbu_app. Mismo criterio que SP_LISTAR_PROVEEDORES
        // (nombre o telefono, vacio = todos).
        imprimirEncabezadoProveedores();
        int encontrado = mostrarPaginado({
            "SELECT ID_PROVEEDOR, NOMBRE, TELEFONO, EMAIL, ESTADO FROM PROVEEDORES "
            "WHERE (? = '' OR NOMBRE LIKE ? OR TELEFONO LIKE ?) ORDER BY ID_PROVEEDOR",
            "SELECT COUNT(*) FROM PROVEEDORES "
            "WHERE (? = '' OR NOMBRE LIKE ? OR TELEFONO LIKE ?)",
            {filtro, like, like} }, imprimirFilaProveedor);

        if (encontrado == 0) {
            cout << "\n[!] No se encontraron resultados con: [" << (filtro.empty() ? "TODOS" : filtro) << "]" << endl;
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al buscar proveedor: " << e.what() << endl;
    }
}

void listarProveedores() {
    cout << "\n--- LISTADO DE PROVEEDORES ---" << endl;
    try {
        // (08/11/2026) Paginado con SELECT directo, igual que la busqueda.
        imprimirEncabezadoProveedores();
        int encontrado = mostrarPaginado({
            "SELECT ID_PROVEEDOR, NOMBRE, TELEFONO, EMAIL, ESTADO FROM PROVEEDORES ORDER BY ID_PROVEEDOR",
            "SELECT COUNT(*) FROM PROVEEDORES",
            {} }, imprimirFilaProveedor);

        if (encontrado == 0) {
            cout << "\n[!] No hay proveedores registrados." << endl;
        }
    } catch (const CancelarOperacionException &e) {
        // (15/11/2026) 'xxx' en el paginador es cancelar, no un error de listado.
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al listar proveedores: " << e.what() << endl;
    }
}

void ejecutarSubmenuProveedores() {
    for (;;) {
        vector<const OpcionProveedor*> visibles = opcionesVisibles();
        imprimirMenuProveedores(visibles);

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

        const OpcionProveedor& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionProveedor::Agregar:    registrarProveedor(); break;
            case AccionProveedor::Actualizar: actualizarProveedor(); break;
            case AccionProveedor::Estado:     cambiarEstadoProveedor(); break;
            case AccionProveedor::Buscar:     buscarProveedor(); break;
            case AccionProveedor::Listar:     listarProveedores(); break;
            case AccionProveedor::Volver:     return;
        }
        pausar();
    }
}

