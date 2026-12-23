#include <iostream>
#include <string>
#include <memory>
#include <stdexcept>
#include <limits>
#include <vector>
#include <cctype>
#include <algorithm>
#include <mysql_connection.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

#include "roles.h"
#include "database.h"
#include "seguridad.h"
#include "colores.h"
#include "tabla.h"
#include "sesion.h"
#include "categorias.h"
#include "marcas.h"
#include "productos.h"
#include "proveedores.h"
#include "metodos_pago.h"
#include "empleados.h"
#include "permisos.h"
#include "vacaciones.h"
#include "caja.h"
#include "clientes.h"
#include "usuarios.h"
#include "ventas.h"
#include "compras.h"
#include "inventario.h"
#include "accesos.h"

using namespace std;

// ---------------------------------------------------------------------------
// Permisos: la base es la unica fuente de verdad (C-3, 20/10/2026).
// ---------------------------------------------------------------------------

// Recorta espacios de los extremos.
static string recortar(const string& s) {
    size_t i = s.find_first_not_of(" \t\r\n");
    if (i == string::npos) return "";
    size_t f = s.find_last_not_of(" \t\r\n");
    return s.substr(i, f - i + 1);
}

// Obtiene la lista de permisos que tiene un rol concreto (consulta la base).
vector<std::string> obtenerPermisosPorRol(const std::string& rol) {
    std::vector<std::string> permisos;
    if (globalCon == nullptr) return permisos;

    try {
        std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
            "SELECT P.NOMBRE_PERMISO FROM ROL_PERMISO RP "
            "INNER JOIN PERMISOS P ON P.ID_PERMISO = RP.ID_PERMISO "
            "WHERE RP.ROL_NOMBRE = ? ORDER BY P.NOMBRE_PERMISO"));
        ps->setString(1, rol);

        std::unique_ptr<sql::ResultSet> res(ps->executeQuery());
        while (res->next()) {
            permisos.push_back(res->getString("NOMBRE_PERMISO"));
        }
        drenarResultados(ps.get());
    } catch (const exception&) {
        permisos.clear();
    }

    return permisos;
}

// Verifica si el usuario autenticado tiene permiso para ejecutar una accion.
// Sin atajo local: la funcion de la base es la unica respuesta.
bool tienePermiso(const string& accion) {
    if (!sesionActiva() || globalCon == nullptr) {
        return false;
    }

    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "SELECT IFNULL(FN_TIENE_PERMISO(?, ?), 0) AS PERMISO"
        ));
        pstmt->setString(1, sesionActual.username);
        pstmt->setString(2, accion);

        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        bool permitido = false;

        if (res->next()) {
            permitido = res->getInt("PERMISO") == 1;
        }

        drenarResultados(pstmt.get());
        return permitido;
    } catch (const exception&) {
        return false;
    }
}

// Permisos efectivos del usuario logueado. Se consulta por USUARIO (no por
// nombre de rol): si el rol se renombra, la sesion sigue mostrando lo correcto.
static vector<string> permisosDelUsuario(const string& usuario) {
    vector<string> permisos;
    if (globalCon == nullptr) return permisos;

    try {
        std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
            "SELECT P.NOMBRE_PERMISO FROM USUARIOS U "
            "INNER JOIN ROLES R ON R.ID_ROL = U.ID_ROL "
            "INNER JOIN ROL_PERMISO RP ON RP.ROL_NOMBRE = R.NOMBRE_ROL "
            "INNER JOIN PERMISOS P ON P.ID_PERMISO = RP.ID_PERMISO "
            "WHERE U.USUARIO = ? ORDER BY P.NOMBRE_PERMISO"));
        ps->setString(1, usuario);

        std::unique_ptr<sql::ResultSet> res(ps->executeQuery());
        while (res->next()) {
            permisos.push_back(res->getString("NOMBRE_PERMISO"));
        }
        drenarResultados(ps.get());
    } catch (const exception&) {
        permisos.clear();
    }

    return permisos;
}

// Muestra todos los permisos efectivos del usuario de la sesion activa.
void mostrarPermisosActuales() {
    if (!sesionActiva()) {
        cout << ROJO << "No hay sesión activa." << RESET << endl;
        pausar();
        return;
    }

    cout << AZUL << "\nPermisos para: " << sesionActual.username
         << " (" << sesionActual.nombreRol << ")" << RESET << endl;

    vector<string> permisos = permisosDelUsuario(sesionActual.username);
    if (permisos.empty()) {
        cout << "Sin permisos asignados." << endl;
        pausar();
        return;
    }

    for (const string& permiso : permisos) {
        cout << "- " << permiso << endl;
    }

    // (07/11/2026) Sin pausa la lista (58 lineas para ADMIN) se iba con el
    // redibujado del menu y parecia que la opcion no hacia nada.
    cout << "\nTotal: " << permisos.size() << " permisos." << endl;
    pausar();
}

// ---------------------------------------------------------------------------
// Menu principal dinamico: se arma con los permisos reales de la base.
// ---------------------------------------------------------------------------

enum class AccionMenu {
    Asistencia, Roles, Usuarios, Empleados, MisPermisos, MisVacaciones, Clientes, Proveedores, Categorias, Marcas,
    Productos, MetodosPago, Ventas, Compras, Inventario, Caja,
    LogAccesos, VerPermisos, CerrarSesion
};

struct ItemMenu {
    const char* etiqueta;
    vector<string> permisos;  // cualquiera de estos habilita; vacio = siempre
    AccionMenu accion;
};

// Orden fijo (el del menu historico de ADMIN): cada rol ve el subconjunto que
// le permiten sus permisos. Agregar un modulo = agregar un item aca.
// (30/10/2026) Ventas se abre tambien con los permisos de Garantias: si no,
// CONTABILIDAD tendria GARANTIAS_CONSULTAR y no podria llegar a usarlo.
static const vector<ItemMenu>& itemsMenuPrincipal() {
    static const vector<ItemMenu> items = {
        {"Asistencia",       {"REGISTRAR_ASISTENCIA", "CONSULTAR_ASISTENCIA",
                              "JUSTIFICAR_ASISTENCIA"},                     AccionMenu::Asistencia},
        {"Roles",            {"GESTIONAR_ROLES"},                          AccionMenu::Roles},
        {"Usuarios",         {"USUARIOS_VER", "USUARIOS_CREAR", "USUARIOS_EDITAR", "USUARIOS_ESTADO", "USUARIOS_CLAVE"}, AccionMenu::Usuarios},
        {"Empleados",        {"EMPLEADOS_VER", "EMPLEADOS_CREAR", "EMPLEADOS_EDITAR", "EMPLEADOS_BAJA",
                              "GESTIONAR_PERMISOS_EMPLEADO", "GESTIONAR_VACACIONES_EMPLEADO",
                              "GESTIONAR_BONOS_EMPLEADO",
                              // (18/11/2026) Sin esta linea, un rol que solo tiene
                              // GESTIONAR_NOMINA no ve el item «Empleados» y la
                              // pantalla de nomina queda inalcanzable aunque la
                              // tenga: el permiso de la puerta y el del submenu
                              // tienen que ser el mismo.
                              "GESTIONAR_NOMINA",
                              "GESTIONAR_CONTRATOS"}, AccionMenu::Empleados},
        {"Mis permisos",     {"SOLICITAR_PERMISO"},                        AccionMenu::MisPermisos},
        {"Mis vacaciones",   {"SOLICITAR_PERMISO"},                        AccionMenu::MisVacaciones},
        {"Clientes",         {"CLIENTES_VER", "CLIENTES_CREAR", "CLIENTES_EDITAR", "CLIENTES_ESTADO"}, AccionMenu::Clientes},
        {"Proveedores",      {"PROVEEDORES_VER", "PROVEEDORES_CREAR",
                              "PROVEEDORES_EDITAR", "PROVEEDORES_ESTADO"},  AccionMenu::Proveedores},
        {"Categorias",       {"CATEGORIAS_VER", "CATEGORIAS_CREAR",
                              "CATEGORIAS_EDITAR", "CATEGORIAS_ESTADO"},    AccionMenu::Categorias},
        {"Marcas",           {"MARCAS_VER", "MARCAS_CREAR",
                              "MARCAS_EDITAR", "MARCAS_ESTADO"},            AccionMenu::Marcas},
        {"Productos",        {"GESTIONAR_PRODUCTOS", "CONSULTAR_PRODUCTOS"}, AccionMenu::Productos},
        {"Metodos de pago",  {"METODOS_PAGO_VER", "METODOS_PAGO_CREAR",
                              "METODOS_PAGO_EDITAR", "METODOS_PAGO_ESTADO"}, AccionMenu::MetodosPago},
        {"Ventas",           {"GESTIONAR_VENTAS", "GARANTIAS_REGISTRAR",
                              "GARANTIAS_RECLAMAR", "GARANTIAS_FINALIZAR",
                              "GARANTIAS_CONSULTAR", "GARANTIAS_ASIGNAR",
                              "GARANTIAS_AVANZAR", "CREDITO_COBRAR",
                              "CREDITO_VER", "CREDITO_REVERSAR"},          AccionMenu::Ventas},
        {"Compras",          {"COMPRAS_VER", "COMPRAS_REGISTRAR", "COMPRAS_PAGAR",
                              "COMPRAS_CANCELAR", "COMPRAS_DEVOLVER", "COMPRAS_REPORTES"}, AccionMenu::Compras},
        {"Inventario",       {"INVENTARIO_VER", "INVENTARIO_AJUSTAR",
                              "INVENTARIO_COSTO"},                         AccionMenu::Inventario},
        {"Caja (turnos)",    {"CONSULTAR_CAJA", "ABRIR_CAJA",
                              "CERRAR_CAJA"},                              AccionMenu::Caja},
        {"Accesos",          {"GESTIONAR_ROLES", "CONSULTAR_REPORTES", "USUARIOS_VER"}, AccionMenu::LogAccesos},
        {"Ver permisos",     {"GESTIONAR_ROLES"},                          AccionMenu::VerPermisos},
        {"Cerrar sesión",    {},                                           AccionMenu::CerrarSesion}
    };
    return items;
}

static bool puedeVerItem(const ItemMenu& item) {
    if (item.permisos.empty()) return true;
    for (const string& permiso : item.permisos) {
        if (tienePermiso(permiso)) return true;
    }
    return false;
}

// Arma una sola vez la lista visible (evita una consulta por item dos veces).
static vector<const ItemMenu*> menuVisible() {
    vector<const ItemMenu*> visibles;
    for (const ItemMenu& item : itemsMenuPrincipal()) {
        if (puedeVerItem(item)) visibles.push_back(&item);
    }
    return visibles;
}

static void imprimirMenu(const vector<const ItemMenu*>& visibles) {
    cout << MAGENTA << "\n=== MENU PRINCIPAL BALBU_TECH ===" << RESET << endl;
    cout << AZUL << "Usuario activo: " << sesionActual.username << RESET << endl;
    cout << AZUL << "Rol: " << sesionActual.nombreRol << RESET << endl;
    cout << "----------------------------------------" << endl;

    int n = 0;
    for (const ItemMenu* item : visibles) {
        cout << ++n << ". " << item->etiqueta << endl;
    }

    cout << "----------------------------------------" << endl;
}

// Genera el menú principal según los permisos del usuario autenticado.
void mostrarMenuSegunRol() {
    imprimirMenu(menuVisible());
}

// Ejecuta la navegación del sistema con la misma lista visible del menú.
void ejecutarMenuSegunRol() {
    int opcion = 0;

    do {
        vector<const ItemMenu*> visibles = menuVisible();
        imprimirMenu(visibles);

        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            break;
        }

        if (opcion < 1 || opcion > (int)visibles.size()) {
            cout << ROJO << "Opcion no valida." << RESET << endl;
            continue;
        }

        const ItemMenu& elegido = *visibles[opcion - 1];
        // (15/11/2026) Red de seguridad de 'xxx': la cancelacion viaja como
        // CancelarOperacionException y una pantalla que se olvide de atraparla
        // (o que atrape solo sql::SQLException) llegaba hasta main sin catch:
        // std::terminate y 'Aborted (core dumped)'. Aca se corta la pantalla y
        // se vuelve al menu, que es justo lo que promete el mensaje.
        try {
            switch (elegido.accion) {
                case AccionMenu::Asistencia:  ejecutarSubmenuAsistencia(); break;
                case AccionMenu::Roles:       ejecutarSubmenuRoles(); break;
                case AccionMenu::Usuarios:    ejecutarSubmenuUsuarios(); break;
                case AccionMenu::Empleados:   ejecutarSubmenuEmpleados(); break;
                case AccionMenu::MisPermisos: misPermisosUI(); break;
                case AccionMenu::MisVacaciones: misVacacionesUI(); break;
                case AccionMenu::Clientes:    ejecutarSubmenuClientes(); break;
                case AccionMenu::Proveedores: ejecutarSubmenuProveedores(); break;
                case AccionMenu::Categorias:  ejecutarSubmenuCategorias(); break;
                case AccionMenu::Marcas:      ejecutarSubmenuMarcas(); break;
                case AccionMenu::Productos:   ejecutarSubmenuProductos(); break;
                case AccionMenu::MetodosPago: ejecutarSubmenuMetodosPago(); break;
                case AccionMenu::Ventas:      ejecutarSubmenuVentas(); break;
                case AccionMenu::Compras:     ejecutarSubmenuCompras(); break;
                case AccionMenu::Inventario:  ejecutarSubmenuInventario(); break;
                case AccionMenu::Caja:        ejecutarSubmenuCaja(); break;
                case AccionMenu::LogAccesos:  ejecutarSubmenuAccesos(); break;
                case AccionMenu::VerPermisos: mostrarPermisosActuales(); break;
                case AccionMenu::CerrarSesion:
                    cerrarSesion();
                    cout << VERDE << "Sesión cerrada correctamente." << RESET << endl;
                    return;
            }
        } catch (const CancelarOperacionException &e) {
            cout << "\n[!] " << e.what() << endl;
        }
    } while (opcion != 0);
}

// Muestra las opciones del módulo de roles para administración del sistema.
// Acciones que se definen mas abajo: el menu se arma antes que ellas.
static void cambiarPermisoDeRol(bool asignar);
static void cambiarEstadoRol();
static void verPermisosDeRol();

namespace {

enum class AccionRol {
    Agregar, Actualizar, Buscar, Listar, AsignarPermiso, QuitarPermiso, VerPermisos,
    CambiarEstado, Volver
};

struct OpcionRol {
    const char* etiqueta;
    const char* permiso;   // vacio = siempre visible
    AccionRol accion;
};

// (24/10/2026) Mismo patron que el resto de los submenus: lista visible
// numerada y Volver como opcion. Hoy todas las acciones piden GESTIONAR_ROLES,
// que es lo que ya exige el item del menu principal; la estructura queda lista
// para separar consulta de gestion si hace falta.
static const vector<OpcionRol>& opcionesRoles() {
    static const vector<OpcionRol> opciones = {
        {"Agregar Rol",              "GESTIONAR_ROLES", AccionRol::Agregar},
        {"Actualizar Rol",           "GESTIONAR_ROLES", AccionRol::Actualizar},
        {"Buscar Rol",               "GESTIONAR_ROLES", AccionRol::Buscar},
        {"Listar Roles",             "GESTIONAR_ROLES", AccionRol::Listar},
        {"Asignar permiso a rol",    "GESTIONAR_ROLES", AccionRol::AsignarPermiso},
        {"Quitar permiso a rol",     "GESTIONAR_ROLES", AccionRol::QuitarPermiso},
        {"Ver permisos de un rol",   "GESTIONAR_ROLES", AccionRol::VerPermisos},
        {"Activar/desactivar rol",   "GESTIONAR_ROLES", AccionRol::CambiarEstado},
        {"Volver al Menu Principal", "",                AccionRol::Volver}
    };
    return opciones;
}

static bool puedeVerOpcionRol(const OpcionRol& opcion) {
    if (opcion.permiso == nullptr || opcion.permiso[0] == '\0') return true;
    return tienePermiso(opcion.permiso);
}

static vector<const OpcionRol*> opcionesRolesVisibles() {
    vector<const OpcionRol*> visibles;
    for (const OpcionRol& opcion : opcionesRoles()) {
        if (puedeVerOpcionRol(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

// Numera sobre lo visible: si un rol no tiene una accion, no queda hueco.
static void imprimirMenuRoles(const vector<const OpcionRol*>& visibles) {
    cout << "\n=== MODULO DE ROLES ===" << endl;
    int n = 0;
    for (const OpcionRol* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
    cout << "=======================" << endl;
}

}  // namespace

void ejecutarSubmenuRoles() {
    int opcion = 0;

    while (true) {
        vector<const OpcionRol*> visibles = opcionesRolesVisibles();
        imprimirMenuRoles(visibles);
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            break;
        }
        if (opcion < 1 || opcion > (int)visibles.size()) {
            cout << ROJO << "Opcion no valida." << RESET << endl;
            continue;
        }

        const OpcionRol& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionRol::Agregar:        registrarRol(); break;
            case AccionRol::Actualizar:     actualizarRol(); break;
            case AccionRol::Buscar:         buscarRol(); break;
            case AccionRol::Listar:         listarRoles(); break;
            case AccionRol::AsignarPermiso: cambiarPermisoDeRol(true); break;
            case AccionRol::QuitarPermiso:  cambiarPermisoDeRol(false); break;
            case AccionRol::VerPermisos:    verPermisosDeRol(); break;
            case AccionRol::CambiarEstado:  cambiarEstadoRol(); break;
            case AccionRol::Volver:         return;
        }
        pausar();
    }
}

// Registra un nuevo rol en la base de datos con validación básica de entrada.
void registrarRol() {
    cout << "\n--- REGISTRO DE ROL ---" << endl;
    try {
        string nombreRol = leerDatoSeguro("Nombre del rol: ");

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_INSERTAR_ROL(?)"));
        pstmt->setString(1, nombreRol);

        string respuesta = Recogermensaje(pstmt.get());
        cout << "\n--------------------------------------------" << endl;
        cout << ">>> " << respuesta << " <<<" << endl;
        cout << "--------------------------------------------" << endl;

        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al registrar rol: " << e.what() << endl;
    }
}

// Actualiza el nombre de un rol existente verificando que el ID sea válido.
void actualizarRol() {
    cout << "\n--- ACTUALIZAR ROL ---" << endl;
    try {
        string idStr = leerDatoSeguro("ID del rol: ");
        int idRol = stoi(idStr);

        string nombre = leerDatoSeguro("Nuevo nombre del rol: ");

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_ACTUALIZAR_ROL(?, ?)"));
        pstmt->setInt(1, idRol);

        if (nombre.empty()) pstmt->setNull(2, sql::DataType::VARCHAR);
        else pstmt->setString(2, nombre);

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
        cout << "\n[!] Error al actualizar rol: " << e.what() << endl;
    }
}

static int imprimirTablaRoles(sql::ResultSet *res) {
    const size_t W_ID = 5, W_NOM = 25, W_ESTADO = 10;
    const size_t ANCHO = W_ID + W_NOM + W_ESTADO + 6;
    cout << "\n"
         << tablaCelda("ID", W_ID) << " | "
         << tablaCelda("NOMBRE DEL ROL", W_NOM) << " | "
         << tablaCelda("ESTADO", W_ESTADO) << "\n"
         << tablaLinea(ANCHO) << "\n";
    int n = 0;
    while (res->next()) {
        ++n;
        cout << tablaCelda(to_string(res->getInt("ID_ROL")), W_ID) << " | "
             << tablaCelda(res->getString("NOMBRE_ROL"), W_NOM) << " | "
             << tablaCelda(res->getString("ESTADO"), W_ESTADO) << "\n"
             << tablaLinea(ANCHO) << "\n";
    }
    return n;
}

// Busca roles por coincidencia de nombre y muestra los resultados encontrados.
void buscarRol() {
    cout << "\n--- BUSCAR ROLES ---" << endl;
    try {
        string busqueda = leerDatoSeguro("Ingrese nombre del rol o Enter para ver todos: ");

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_BUSCAR_ROLES(?)"));
        pstmt->setString(1, busqueda);

        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        bool encontrado = imprimirTablaRoles(res.get()) > 0;

        if (!encontrado) {
            cout << "\n[!] No se hallaron roles con el filtro: [" << (busqueda.empty() ? "TODOS" : busqueda) << "]" << endl;
        }

        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al buscar rol: " << e.what() << endl;
    }
}

// Lista todos los roles registrados en el sistema para consulta rápida.
void listarRoles() {
    cout << "\n--- LISTADO DE ROLES ---" << endl;
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_LISTAR_ROLES()"));
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());

        struct RolListado { int id; string nombre, estado; };
        vector<RolListado> filas;
        while (res->next()) {
            filas.push_back({res->getInt("ID_ROL"), res->getString("NOMBRE_ROL"),
                             res->getString("ESTADO")});
        }
        sort(filas.begin(), filas.end(), [](const RolListado& a, const RolListado& b) {
            return a.id < b.id;
        });
        const size_t W_ID = 5, W_NOM = 25, W_ESTADO = 10;
        const size_t ANCHO = W_ID + W_NOM + W_ESTADO + 6;
        cout << "\n" << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("NOMBRE DEL ROL", W_NOM) << " | "
             << tablaCelda("ESTADO", W_ESTADO) << "\n" << tablaLinea(ANCHO) << "\n";
        for (const RolListado& fila : filas) {
            cout << tablaCelda(to_string(fila.id), W_ID) << " | "
                 << tablaCelda(fila.nombre, W_NOM) << " | "
                 << tablaCelda(fila.estado, W_ESTADO) << "\n" << tablaLinea(ANCHO) << "\n";
        }

        if (filas.empty()) {
            cout << "\n[!] No hay roles registrados." << endl;
        }

        drenarResultados(pstmt.get());
    } catch (const exception &e) {
        cout << "\n[!] Error al listar roles: " << e.what() << endl;
    }
}

// Muestra los roles con su ID (para elegir en las acciones de permisos).
static void mostrarRolesDisponibles() {
    try {
        std::unique_ptr<sql::Statement> st(globalCon->createStatement());
        std::unique_ptr<sql::ResultSet> res(st->executeQuery(
            "SELECT ID_ROL, NOMBRE_ROL, ESTADO FROM ROLES ORDER BY ID_ROL"));
        cout << "\nRoles (ID | NOMBRE | ESTADO):" << endl;
        while (res->next()) {
            cout << "  " << res->getInt("ID_ROL") << ". "
                 << res->getString("NOMBRE_ROL") << " | "
                 << res->getString("ESTADO") << endl;
        }
        drenarResultados(st.get());
    } catch (const exception&) {
        cout << ROJO << "No se pudieron listar los roles." << RESET << endl;
    }
}

// Muestra los permisos disponibles (los que existen en la tabla).
static void mostrarPermisosDisponibles() {
    try {
        std::unique_ptr<sql::Statement> st(globalCon->createStatement());
        std::unique_ptr<sql::ResultSet> res(st->executeQuery(
            "SELECT NOMBRE_PERMISO FROM PERMISOS ORDER BY NOMBRE_PERMISO"));
        cout << "\nPermisos disponibles:" << endl;
        while (res->next()) {
            cout << "  - " << res->getString("NOMBRE_PERMISO") << endl;
        }
        drenarResultados(st.get());
    } catch (const exception&) {
        cout << ROJO << "No se pudieron listar los permisos." << RESET << endl;
    }
}

// Acepta el nombre del rol o su ID: la lista muestra ambos y obligar al
// nombre exacto era una trampa. Devuelve el NOMBRE_ROL canonico, o vacio si
// la entrada no corresponde a ningun rol.
static string resolverNombreRol(const string& entrada) {
    string valor = recortar(entrada);
    if (valor.empty()) return "";

    bool esId = true;
    for (char c : valor) {
        if (!isdigit((unsigned char)c)) { esId = false; break; }
    }

    try {
        std::unique_ptr<sql::PreparedStatement> ps;
        if (esId) {
            ps.reset(globalCon->prepareStatement(
                "SELECT NOMBRE_ROL FROM ROLES WHERE ID_ROL = ?"));
            ps->setInt(1, stoi(valor));
        } else {
            ps.reset(globalCon->prepareStatement(
                "SELECT NOMBRE_ROL FROM ROLES WHERE NOMBRE_ROL = ?"));
            ps->setString(1, valor);
        }
        std::unique_ptr<sql::ResultSet> res(ps->executeQuery());
        string nombre;
        if (res->next()) nombre = res->getString("NOMBRE_ROL");
        drenarResultados(ps.get());
        return nombre;
    } catch (const exception&) {
        return "";
    }
}

// Pide rol (nombre o ID) y permiso por nombre exacto, y llama al SP.
static void cambiarEstadoRol() {
    try {
        mostrarRolesDisponibles();
        const int idRol = stoi(leerDatoSeguro("ID del rol a activar/desactivar: "));
        const string confirmar = leerDatoSeguro("Confirma el cambio de estado (S/N): ");
        if (confirmar != "S" && confirmar != "s") {
            cout << "Cambio cancelado. No se modificó el rol." << endl;
            return;
        }

        std::unique_ptr<sql::PreparedStatement> ps(
            globalCon->prepareStatement("CALL SP_TOGGLE_ESTADO_ROL(?)"));
        ps->setInt(1, idRol);
        cout << "\n" << Recogermensaje(ps.get()) << endl;
        drenarResultados(ps.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] El ID debe ser numérico." << endl;
    } catch (const exception &e) {
        cout << "\n[!] No se pudo cambiar el estado del rol: " << e.what() << endl;
    }
}

static void cambiarPermisoDeRol(bool asignar) {
    try {
        mostrarRolesDisponibles();
        string rol = resolverNombreRol(leerDatoSeguro("Rol (nombre o ID): "));
        if (rol.empty()) {
            cout << ROJO << "Rol no encontrado. Usa el nombre o el ID de la lista." << RESET << endl;
            return;
        }

        mostrarPermisosDisponibles();
        string permiso = recortar(leerDatoSeguro("Permiso (nombre exacto): "));
        if (permiso.empty()) {
            cout << "Cancelado." << endl;
            return;
        }

        const char* sql = asignar
            ? "CALL SP_ASIGNAR_PERMISO_A_ROL(?, ?)"
            : "CALL SP_QUITAR_PERMISO_A_ROL(?, ?)";
        std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(sql));
        ps->setString(1, rol);
        ps->setString(2, permiso);

        cout << "\n" << Recogermensaje(ps.get()) << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo cambiar el permiso: " << e.what() << RESET << endl;
    }
}

// Lista los permisos actuales de un rol.
static void verPermisosDeRol() {
    try {
        mostrarRolesDisponibles();
        string rol = resolverNombreRol(leerDatoSeguro("Rol (nombre o ID): "));
        if (rol.empty()) {
            cout << ROJO << "Rol no encontrado. Usa el nombre o el ID de la lista." << RESET << endl;
            return;
        }

        std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
            "CALL SP_LISTAR_PERMISOS_POR_ROL(?)"));
        ps->setString(1, rol);
        std::unique_ptr<sql::ResultSet> res(ps->executeQuery());

        const size_t W_ID = 5, W_PERM = 30, W_DESC = 50;
        const size_t ANCHO = W_ID + W_PERM + W_DESC + 2 * 3;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("PERMISO", W_PERM) << " | "
             << tablaCelda("DESCRIPCION", W_DESC) << "\n"
             << tablaLinea(ANCHO) << "\n";
        bool hay = false;
        while (res->next()) {
            hay = true;
            string desc = res->isNull("DESCRIPCION") ? string() : (string)res->getString("DESCRIPCION");
            cout << tablaCelda(to_string(res->getInt("ID_PERMISO")), W_ID) << " | "
                 << tablaCelda(res->getString("NOMBRE_PERMISO"), W_PERM) << " | "
                 << tablaCelda(desc, W_DESC) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }
        if (!hay) {
            cout << "[!] Ese rol no tiene permisos asignados." << endl;
        }

        drenarResultados(ps.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudieron ver los permisos: " << e.what() << RESET << endl;
    }
}

// Submenú de roles: lee la opción y llama a la acción.
