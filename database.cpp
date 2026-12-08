#include "database.h"
#include "seguridad.h"
#include <iostream>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <mysql_driver.h>
#include <cppconn/exception.h>
#include <cppconn/resultset.h>
#include <stdexcept>
#ifndef _WIN32
#include <sys/stat.h>
#endif

using namespace std;

sql::Connection *globalCon = nullptr;

static string envOr(const char *name, const string &dflt) {
    const char *v = std::getenv(name);
    return (v && *v) ? string(v) : dflt;
}

void inicializarConexion() {
    try {
        // En Docker: DB_HOST=db (ver .env). En Windows local: DB_HOST=127.0.0.1.
        string host = envOr("DB_HOST", "127.0.0.1");
        string port = envOr("DB_PORT", "3306");
        // (19/10/2026) Sin credenciales por defecto: viven solo en .env.
        string user = envOr("DB_USER", "");
        string pass = envOr("DB_PASSWORD", "");
        if (user.empty() || pass.empty()) {
            cout << "ERROR: faltan DB_USER/DB_PASSWORD en el entorno. Revisa tu .env (ver .env.example)." << endl;
            exit(1);
        }
        string name = envOr("DB_NAME", "BALBU_TECH");

        sql::mysql::MySQL_Driver *driver = sql::mysql::get_mysql_driver_instance();
        globalCon = driver->connect("tcp://" + host + ":" + port, user, pass);
        globalCon->setSchema(name);
    } catch (sql::SQLException &e) {
        cout << "Error en la conexion: " << e.what() << endl;
    }
}

string Recogermensaje(sql::PreparedStatement *pstmt) {
    string mensaje = "";
    try {
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        if (res && res->next()) {
            mensaje = res->getString("MENSAJE");
        }
        drenarResultados(pstmt);
    } catch (sql::SQLException &e) {
        mensaje = "Error DB: " + string(e.what());
    }
    return mensaje;
}

string generarClaveIdempotencia() {
    if (globalCon == nullptr) throw runtime_error("No hay conexión para generar la clave del pago.");
    unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("SELECT UUID() AS CLAVE"));
    unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
    if (!res || !res->next()) throw runtime_error("No se pudo generar la clave del pago.");
    string clave = res->getString("CLAVE");
    drenarResultados(pstmt.get());
    if (clave.empty()) throw runtime_error("No se pudo generar la clave del pago.");
    return clave;
}

static filesystem::path directorioClavesPendientes() {
#ifdef _WIN32
    const char *raiz = std::getenv("APPDATA");
    if (raiz == nullptr || *raiz == '\0')
        throw runtime_error("No se encontro APPDATA para guardar el intento de pago.");
    return filesystem::path(raiz) / "BalbuTechApp" / "pending-payments";
#else
    const char *raiz = std::getenv("XDG_STATE_HOME");
    if (raiz != nullptr && *raiz != '\0')
        return filesystem::path(raiz) / "balbutechapp" / "pending-payments";
    raiz = std::getenv("HOME");
    if (raiz == nullptr || *raiz == '\0')
        throw runtime_error("No se encontro HOME para guardar el intento de pago.");
    return filesystem::path(raiz) / ".local" / "state" / "balbutechapp" / "pending-payments";
#endif
}

static filesystem::path rutaClavePendiente(const string &identidadSolicitud) {
    string huella = aplicarHash(identidadSolicitud);
    if (huella.empty()) throw runtime_error("No se pudo identificar el intento de pago.");
    return directorioClavesPendientes() / huella;
}

string obtenerClaveIdempotencia(const string &identidadSolicitud) {
    if (identidadSolicitud.empty()) throw runtime_error("La identidad del intento de pago esta vacia.");
    filesystem::path ruta = rutaClavePendiente(identidadSolicitud);
    filesystem::create_directories(ruta.parent_path());

    // La creacion atomica del directorio evita que dos procesos creen claves
    // distintas para la misma solicitud. Si hay un estado incompleto, falla
    // cerrado: nunca se genera otra clave por encima de un intento incierto.
    if (!filesystem::create_directory(ruta)) {
        filesystem::path archivo = ruta / "clave";
        ifstream entrada(archivo);
        string clave;
        if (!entrada || !getline(entrada, clave) || clave.size() != 36)
            throw runtime_error("El intento de pago pendiente esta incompleto; no se enviara otro pago.");
        return clave;
    }

#ifndef _WIN32
    if (chmod(ruta.c_str(), S_IRWXU) != 0) {
        filesystem::remove_all(ruta);
        throw runtime_error("No se pudieron proteger los datos del intento de pago.");
    }
#endif

    try {
        const string clave = generarClaveIdempotencia();
        filesystem::path temporal = ruta / "clave.tmp";
        {
            ofstream salida(temporal, ios::out | ios::trunc);
            if (!salida) throw runtime_error("No se pudo guardar el intento de pago.");
            salida << clave << '\n';
            salida.flush();
            if (!salida) throw runtime_error("No se pudo guardar el intento de pago.");
        }
        filesystem::rename(temporal, ruta / "clave");
        return clave;
    } catch (...) {
        // Todavia no se llamo al SP: si no se pudo persistir la clave, es
        // seguro limpiar el intento y dejar que el usuario vuelva a intentar.
        filesystem::remove_all(ruta);
        throw;
    }
}

bool confirmarClaveIdempotencia(const string &identidadSolicitud) {
    try {
        filesystem::path ruta = rutaClavePendiente(identidadSolicitud);
        return filesystem::remove_all(ruta) > 0;
    } catch (...) {
        return false;
    }
}

// El CALL deja un result-set de cola; sin drenarlo, la proxima query
// del programa falla con "Commands out of sync".
void drenarResultados(sql::PreparedStatement *pstmt) {
    try {
        while (pstmt->getMoreResults()) {
            std::unique_ptr<sql::ResultSet> extra(pstmt->getResultSet());
        }
    } catch (...) {
        // Sin mas resultados: listo.
    }
}

void drenarResultados(sql::Statement *stmt) {
    try {
        while (stmt->getMoreResults()) {
            std::unique_ptr<sql::ResultSet> extra(stmt->getResultSet());
        }
    } catch (...) {
        // Sin mas resultados: listo.
    }
}

void mostrarCategoriasYMarcas() {
    try {
        std::unique_ptr<sql::Statement> stmt(globalCon->createStatement());
        std::unique_ptr<sql::ResultSet> resCat(stmt->executeQuery("SELECT ID_CATEGORIA, NOMBRE FROM CATEGORIAS;"));
        
        cout << "\n--- CATEGORÍAS DISPONIBLES ---" << endl;
        cout << "ID\tNombre" << endl;
        cout << "-----------------------------" << endl;
        while (resCat->next()) {
            cout << resCat->getInt("ID_CATEGORIA") << "\t" << resCat->getString("NOMBRE") << endl;
        }
        drenarResultados(stmt.get());

        std::unique_ptr<sql::ResultSet> resMar(stmt->executeQuery("SELECT ID_MARCA, NOMBRE FROM MARCAS;"));
        cout << "\n--- MARCAS DISPONIBLES ---" << endl;
        cout << "ID\tNombre" << endl;
        cout << "--------------------------" << endl;
        while (resMar->next()) {
            cout << resMar->getInt("ID_MARCA") << "\t" << resMar->getString("NOMBRE") << endl;
        }
        drenarResultados(stmt.get());
    } catch (sql::SQLException &e) {
        cout << "Error al cargar categorías o marcas: " << e.what() << endl;
    }
}

void pausar() {
    cout << "\nPresione Enter para volver...";
    // (18/10/2026) Con la entrada agotada cin.get() vuelve al instante y no
    // frena nada. Si ya hay EOF no hay Enter que esperar.
    if (cin.eof()) return;
    cin.get();
}
