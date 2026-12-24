#include <iostream>
#include <string>
#include <memory>
#include <stdexcept>
#include <limits>
#include <cmath>
#include <cstdio>
#include <vector>
#include <utility>
#include <mysql_connection.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>
#include <cppconn/resultset_metadata.h>

#include "database.h"
#include "seguridad.h"
#include "formulario.h"
#include "paginacion.h"
#include "roles.h"
#include "sesion.h"
#include "contrato.h"
#include "permisos.h"
#include "vacaciones.h"
#include "bonos.h"
#include "nomina.h"
#include "colores.h"
#include "tabla.h"

using namespace std;

// ---------------------------------------------------------------------------
// Submenu dinamico: cada accion pide su permiso fino. Igual que el menu
// principal (roles.cpp) y el submenu de Usuarios, la lista visible se arma
// antes de imprimir/numerar.
// ---------------------------------------------------------------------------
namespace {

enum class AccionEmpleado {
    Agregar, Actualizar, Despedir, Reactivar, Buscar, Listar, Aniversarios,
    GenerarContrato, SubirContrato, VerContratos, FinalizarContrato,
    Permisos, AuditoriaPermisos, Vacaciones, Bonos, Nomina, Volver
};

struct OpcionEmpleado {
    const char* etiqueta;
    const char* permiso;   // vacio = siempre visible
    AccionEmpleado accion;
};

static const vector<OpcionEmpleado>& opcionesEmpleados() {
    static const vector<OpcionEmpleado> opciones = {
        {"Agregar Empleado",             "EMPLEADOS_CREAR",                 AccionEmpleado::Agregar},
        {"Actualizar Datos",             "EMPLEADOS_EDITAR",                AccionEmpleado::Actualizar},
        {"Despedir Empleado",            "EMPLEADOS_BAJA",                  AccionEmpleado::Despedir},
        {"Reactivar Empleado",           "EMPLEADOS_BAJA",                  AccionEmpleado::Reactivar},
        {"Buscar Empleado",              "EMPLEADOS_VER",                   AccionEmpleado::Buscar},
        {"Listar Empleados",             "EMPLEADOS_VER",                   AccionEmpleado::Listar},
        {"Aniversarios laborales del mes", "EMPLEADOS_VER",                AccionEmpleado::Aniversarios},
        {"Generar contrato",             "GESTIONAR_CONTRATOS",             AccionEmpleado::GenerarContrato},
        {"Subir contrato (al firmar)",   "GESTIONAR_CONTRATOS",             AccionEmpleado::SubirContrato},
        {"Ver contratos",                "GESTIONAR_CONTRATOS",             AccionEmpleado::VerContratos},
        {"Finalizar contrato",           "GESTIONAR_CONTRATOS",             AccionEmpleado::FinalizarContrato},
        {"Gestionar permisos",           "GESTIONAR_PERMISOS_EMPLEADO",     AccionEmpleado::Permisos},
        {"Ver auditoria de permisos",    "GESTIONAR_PERMISOS_EMPLEADO",     AccionEmpleado::AuditoriaPermisos},
        {"Gestionar vacaciones",         "GESTIONAR_VACACIONES_EMPLEADO",   AccionEmpleado::Vacaciones},
        // (18/11/2026) Modulo 14: los bonos existian sin pantalla (los carga el
        // trigger del 1 % de las ventas). Mismo criterio que vacaciones: es
        // plata de un empleado y la maneja RRHH, no cualquiera.
        {"Gestionar bonos",              "GESTIONAR_BONOS_EMPLEADO",        AccionEmpleado::Bonos},
        // (18/11/2026) Nomina: el recibo del mes con los bonos incluidos y el
        // acto de pagarlo. Permiso propio y no el de bonos: bonos es cargar y
        // anular plata suelta, esto es cerrar el mes de una persona.
        {"Nomina (recibo y pago)",       "GESTIONAR_NOMINA",                AccionEmpleado::Nomina},
        {"Volver al Menu Principal",     "",                                AccionEmpleado::Volver}
    };
    return opciones;
}

static bool puedeVerOpcion(const OpcionEmpleado& opcion) {
    if (opcion.permiso == nullptr || opcion.permiso[0] == '\0') return true;
    return tienePermiso(opcion.permiso);
}

static vector<const OpcionEmpleado*> opcionesVisibles() {
    vector<const OpcionEmpleado*> visibles;
    for (const OpcionEmpleado& opcion : opcionesEmpleados()) {
        if (puedeVerOpcion(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

// Numera sobre lo visible: si un rol no tiene una accion, no queda hueco.
static void imprimirMenuEmpleados(const vector<const OpcionEmpleado*>& visibles) {
    cout << "\n=== MODULO DE EMPLEADOS ===" << endl;
    int n = 0;
    for (const OpcionEmpleado* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
    cout << "=============================" << endl;
}

}  // namespace

void registrarEmpleado() {
    cout << "\n--- REGISTRO DE EMPLEADO ---" << endl;
    try {
        string nombre, cedula, cargo, telefono, email, fechaIngreso;
        double salario = 0.0;
        bool precargado = false;

        // (19/10/2026) Contratos firmados sin empleado: el alta se precarga con
        // lo que dice el papel. El vinculo del contrato lo hace TR_VINCULAR_CONTRATO.
        struct Pendiente { int id; string nombre, cedula, cargo, telefono, email, fecha; double salario; };
        vector<Pendiente> pend;
        {
            std::unique_ptr<sql::PreparedStatement> pp(globalCon->prepareStatement(
                "CALL SP_CONTRATOS_PENDIENTES()"));
            std::unique_ptr<sql::ResultSet> rp(pp->executeQuery());
            while (rp->next()) {
                Pendiente p;
                p.id = rp->getInt("ID_CONTRATO");
                p.nombre = rp->getString("NOMBRE");
                p.cedula = rp->getString("CEDULA");
                p.cargo = rp->getString("CARGO");
                p.telefono = rp->isNull("TELEFONO") ? "" : rp->getString("TELEFONO");
                p.email = rp->isNull("EMAIL") ? "" : rp->getString("EMAIL");
                p.fecha = rp->isNull("FECHA_INGRESO") ? "" : rp->getString("FECHA_INGRESO");
                p.salario = rp->getDouble("SALARIO");
                pend.push_back(p);
            }
            drenarResultados(pp.get());
        }

        if (!pend.empty()) {
            cout << "\nContratos firmados sin empleado:" << endl;
            for (size_t i = 0; i < pend.size(); i++) {
                printf("  %zu. %s - %s - %s - %.2f - ingreso %s\n",
                       i + 1, pend[i].nombre.c_str(), pend[i].cedula.c_str(),
                       pend[i].cargo.c_str(), pend[i].salario,
                       pend[i].fecha.c_str());
            }
            cout << "  0. Dar de alta a alguien sin contrato" << endl;
            int op = (int)leerNumeroConIntentos("Elegir: ", 0, (double)pend.size());
            if (op > 0) {
                const Pendiente &p = pend[op - 1];
                nombre = p.nombre;
                cedula = p.cedula;
                cargo = p.cargo;
                telefono = p.telefono;
                email = p.email;
                fechaIngreso = p.fecha;
                salario = p.salario;
                precargado = true;
                cout << "\nDatos cargados del contrato #" << p.id << "." << endl;
            }
        }

        // Enter deja el valor del contrato. Un "-" del borrador no sirve como
        // dato real: se vuelve a pedir.
        auto pedirConDefault = [](const string &etiqueta, const string &actual) {
            if (actual.empty() || actual == "-") return leerDatoSeguro(etiqueta);
            string v = leerDatoSeguro(etiqueta + " [" + actual + "]: ");
            return v.empty() ? actual : v;
        };

        Formulario formulario = {
            {"Nombre", nombre, [&]() {
                for (;;) {
                    string nuevo = leerDatoSeguro("Nombre Completo: ");
                    if (!cin) throw CancelarOperacionException();
                    if (nuevo.find_first_not_of(" \t\n\r\f\v") != string::npos) {
                        nombre = nuevo;
                        return nombre;
                    }
                    cout << "El nombre no puede estar vacio." << endl;
                }
            }},
            {"Cedula", cedula, [&]() {
                for (;;) {
                    string nuevo = leerDatoSeguro("Cedula: ");
                    if (!cin) throw CancelarOperacionException();
                    if (nuevo.find_first_not_of(" \t\n\r\f\v-") != string::npos) {
                        cedula = nuevo;
                        return cedula;
                    }
                    cout << "La cedula es obligatoria." << endl;
                }
            }},
            {"Cargo", cargo, [&]() {
                cargo = leerDatoSeguro("Cargo: ");
                if (!cin) throw CancelarOperacionException();
                return cargo;
            }},
            {"Salario", precargado ? to_string(salario) : string(), [&]() {
                for (;;) {
                    string texto = leerDatoSeguro("Salario: ");
                    if (!cin) throw CancelarOperacionException();
                    try {
                        size_t fin = 0;
                        double nuevo = stod(texto, &fin);
                        if (fin == texto.size() && isfinite(nuevo) &&
                            round(nuevo * 100.0) >= 1 && round(nuevo * 100.0) <= 9999999999.0) {
                            salario = nuevo;
                            return to_string(salario);
                        }
                    } catch (const invalid_argument&) {
                    } catch (const out_of_range&) {
                    }
                    cout << "El salario debe ser mayor a 0 y menor a 100,000,000." << endl;
                }
            }},
            {"Telefono", telefono, [&]() {
                telefono = pedirConDefault("Telefono: ", telefono);
                if (!cin) throw CancelarOperacionException();
                return telefono;
            }},
            {"Email", email, [&]() {
                email = pedirConDefault("Email: ", email);
                if (!cin) throw CancelarOperacionException();
                return email;
            }},
            {"Fecha de ingreso", fechaIngreso, [&]() {
                if (fechaIngreso.empty())
                    fechaIngreso = leerDatoSeguro("Fecha de ingreso (AAAA-MM-DD, Enter = hoy): ");
                else
                    fechaIngreso = pedirConDefault("Fecha de ingreso (AAAA-MM-DD): ", fechaIngreso);
                if (!cin) throw CancelarOperacionException();
                return fechaIngreso;
            }}
        };
        // Los primeros cuatro datos de un contrato ya estan cargados y no se
        // preguntaban en el alta; permanecen disponibles para correccion.
        for (size_t i = precargado ? 4 : 0; i < formulario.size(); ++i)
            formulario[i].valor = formulario[i].pedir();

        for (;;) {
            string respuesta;
            try {
                std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
                    "CALL SP_INSERTAR_EMPLEADO(?, ?, ?, ?, ?, ?, ?)"));
                pstmt->setString(1, nombre);
                pstmt->setString(2, cedula);
                pstmt->setString(3, cargo);
                pstmt->setDouble(4, salario);
                pstmt->setString(5, telefono);
                pstmt->setString(6, email);
                if (fechaIngreso.empty()) pstmt->setNull(7, sql::DataType::DATE);
                else pstmt->setString(7, fechaIngreso);
                respuesta = Recogermensaje(pstmt.get());
                if (respuesta.rfind("Error DB:", 0) != 0 && respuesta.rfind("ERROR:", 0) != 0) {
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
                cout << "Empleado no guardado." << endl;
                return;
            }
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
        cout << "Empleado no guardado." << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] El salario debe ser numérico." << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al registrar empleado: " << e.what() << endl;
    }
}

// (07/11/2026) Antes se pedia el ID a ciegas. Se lista ID y nombre para
// elegir; mismo patron que "Actualizar Cliente".
// (08/11/2026) Con filtro de estado: "Reactivar" solo ofrece los INACTIVOS,
// asi no se pide a ciegas el ID de un despedido.
static int imprimirEmpleadosParaElegir(const string &estado = "") {
    const size_t W_ID = 4, W_NOM = 30;
    const size_t ANCHO = W_ID + W_NOM + 3;
    cout << "\n"
         << tablaCelda("ID", W_ID) << " | "
         << tablaCelda("NOMBRE", W_NOM) << "\n"
         << tablaLinea(ANCHO) << "\n";

    // (08/11/2026) Paginado de 10 en 10: el filtro va en las dos consultas
    // (filas y COUNT) con el mismo parametro.
    const string filtro = estado.empty() ? "" : " WHERE ESTADO = ?";
    const vector<string> params = estado.empty() ? vector<string>{}
                                                 : vector<string>{estado};

    return mostrarPaginado({
        "SELECT ID_EMPLEADO, NOMBRE FROM EMPLEADOS" + filtro + " ORDER BY ID_EMPLEADO",
        "SELECT COUNT(*) FROM EMPLEADOS" + filtro,
        params }, [=](sql::ResultSet *res) {
        cout << tablaCelda(to_string(res->getInt("ID_EMPLEADO")), W_ID) << " | "
             << tablaCelda(res->getString("NOMBRE"), W_NOM) << "\n"
             << tablaLinea(ANCHO) << "\n";
    });
}

void actualizarEmpleado() {
    cout << "\n--- ACTUALIZAR EMPLEADO ---" << endl;
    try {
        if (imprimirEmpleadosParaElegir() == 0) {
            cout << "\n[!] No hay empleados registrados." << endl;
            return;
        }

        string idStr = leerDatoSeguro("ID del empleado: ");
        int idEmpleado = stoi(idStr);

        string nombre = leerDatoSeguro("Nuevo nombre (Enter para omitir): ");
        string cedula = leerDatoSeguro("Nueva cédula (Enter para omitir): ");
        string email = leerDatoSeguro("Nuevo email (Enter para omitir): ");
        string cargo = leerDatoSeguro("Nuevo cargo (Enter para omitir): ");
        string telefono = leerDatoSeguro("Nuevo telefono (Enter para omitir): ");
        string salStr = leerDatoSeguro("Nuevo salario (0 para omitir): ");
        double salario = salStr.empty() ? 0 : stod(salStr);

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_ACTUALIZAR_EMPLEADO(?, ?, ?, ?, ?, ?, ?)"));
        pstmt->setInt(1, idEmpleado);

        if (nombre.empty()) pstmt->setNull(2, sql::DataType::VARCHAR); else pstmt->setString(2, nombre);
        if (cedula.empty()) pstmt->setNull(3, sql::DataType::VARCHAR); else pstmt->setString(3, cedula);
        if (email.empty()) pstmt->setNull(4, sql::DataType::VARCHAR); else pstmt->setString(4, email);
        if (cargo.empty()) pstmt->setNull(5, sql::DataType::VARCHAR); else pstmt->setString(5, cargo);
        if (telefono.empty()) pstmt->setNull(6, sql::DataType::VARCHAR); else pstmt->setString(6, telefono);
        if (salario <= 0) pstmt->setNull(7, sql::DataType::DOUBLE); else pstmt->setDouble(7, salario);

        string respuesta = Recogermensaje(pstmt.get());
        cout << "\n--------------------------------------------" << endl;
        cout << ">>> " << respuesta << " <<<" << endl;
        cout << "--------------------------------------------" << endl;

        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] El ID o el salario deben ser numéricos." << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al actualizar empleado: " << e.what() << endl;
    }
}

void despedirEmpleado() {
    cout << "\n--- DESPEDIR EMPLEADO ---" << endl;
    try {
        if (imprimirEmpleadosParaElegir() == 0) {
            cout << "\n[!] No hay empleados registrados." << endl;
            return;
        }

        string idStr = leerDatoSeguro("ID del empleado: ");
        int idEmpleado = stoi(idStr);

        string fecha = leerDatoSeguro("Fecha (YYYY-MM-DD) o Enter para hoy: ");

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_DESPEDIR_EMPLEADO(?, ?)"));
        pstmt->setInt(1, idEmpleado);

        if (fecha.empty()) {
            pstmt->setNull(2, sql::DataType::DATE);
        } else {
            pstmt->setString(2, fecha);
        }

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
        cout << "\n[!] Error al despedir empleado: " << e.what() << endl;
    }
}

void reactivarEmpleado() {
    cout << "\n--- REACTIVAR EMPLEADO ---" << endl;
    try {
        if (imprimirEmpleadosParaElegir("INACTIVO") == 0) {
            cout << "\n[!] No hay empleados despedidos para reactivar." << endl;
            return;
        }

        string idStr = leerDatoSeguro("ID del empleado: ");
        int idEmpleado = stoi(idStr);
        string salStr = leerDatoSeguro("Nuevo salario: ");
        double nuevoSalario = stod(salStr);

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_REACTIVAR_EMPLEADO(?, ?)"));
        pstmt->setInt(1, idEmpleado);
        pstmt->setDouble(2, nuevoSalario);

        string respuesta = Recogermensaje(pstmt.get());
        cout << "\n--------------------------------------------" << endl;
        cout << ">>> " << respuesta << " <<<" << endl;
        cout << "--------------------------------------------" << endl;

        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] El ID y el salario deben ser numéricos." << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al reactivar empleado: " << e.what() << endl;
    }
}

static int imprimirTablaEmpleados(sql::ResultSet *res) {
    const size_t W_ID = 4, W_NOM = 22, W_CED = 12, W_CAR = 28, W_EST = 9;
    const size_t ANCHO = W_ID + W_NOM + W_CED + W_CAR + W_EST + 4 * 3;
    cout << "\n"
         << tablaCelda("ID", W_ID) << " | "
         << tablaCelda("NOMBRE", W_NOM) << " | "
         << tablaCelda("CEDULA", W_CED) << " | "
         << tablaCelda("CARGO", W_CAR) << " | "
         << tablaCelda("ESTADO", W_EST) << "\n"
         << tablaLinea(ANCHO) << "\n";
    int n = 0;
    while (res->next()) {
        ++n;
        string estado = res->getString("ESTADO");
        cout << tablaCelda(to_string(res->getInt("ID_EMPLEADO")), W_ID) << " | "
             << tablaCelda(res->getString("NOMBRE"), W_NOM) << " | "
             << tablaCelda(res->getString("CEDULA"), W_CED) << " | "
             << tablaCelda(res->getString("CARGO"), W_CAR) << " | "
             << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << "\n"
             << tablaLinea(ANCHO) << "\n";
    }
    return n;
}

void buscarEmpleado() {
    cout << "\n--- BUSCAR EMPLEADO ---" << endl;
    try {
        string filtro = leerDatoSeguro("Ingrese nombre, cédula o cargo o Enter para ver todos: ");

        // El SP rechaza blanco; conservar el listado anterior solo para Enter.
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            filtro.empty() ? "SELECT ID_EMPLEADO, NOMBRE, CEDULA, CARGO, ESTADO FROM EMPLEADOS ORDER BY ID_EMPLEADO"
                           : "CALL SP_BUSQUEDA_RAPIDA_EMPLEADOS(?)"));
        if (!filtro.empty()) pstmt->setString(1, filtro);

        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        bool encontrado = imprimirTablaEmpleados(res.get()) > 0;

        if (!encontrado) {
            cout << "\n[!] No se encontraron empleados con: [" << (filtro.empty() ? "TODOS" : filtro) << "]" << endl;
        }

        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << "\n[!] Error al buscar empleado: " << e.what() << endl;
    }
}

static void aniversariosLaborales() {
    cout << "\n--- ANIVERSARIOS LABORALES DEL MES ---" << endl;
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_ANIVERSARIOS_MES()"));
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        if (res->getMetaData()->getColumnCount() == 1) {
            if (res->next()) cout << res->getString("MENSAJE") << endl;
        } else {
            cout << "ID | NOMBRE | CARGO | FECHA DE INGRESO | ANOS EN EMPRESA" << endl;
            while (res->next()) {
                cout << res->getInt("ID_EMPLEADO") << " | "
                     << res->getString("NOMBRE") << " | "
                     << res->getString("CARGO") << " | "
                     << res->getString("FECHA_INGRESO") << " | "
                     << res->getInt("ANOS_EN_EMPRESA") << endl;
            }
        }
        res.reset();
        drenarResultados(pstmt.get());
    } catch (const exception &e) {
        cout << "\n[!] Error al consultar aniversarios laborales: " << e.what() << endl;
    }
}

void listarEmpleados() {
    cout << "\n--- LISTADO DE EMPLEADOS ---" << endl;
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("SELECT ID_EMPLEADO, NOMBRE, CEDULA, CARGO, ESTADO FROM EMPLEADOS ORDER BY ID_EMPLEADO"));
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());

        bool encontrado = imprimirTablaEmpleados(res.get()) > 0;

        if (!encontrado) {
            cout << "\n[!] No hay empleados registrados." << endl;
        }

        drenarResultados(pstmt.get());
    } catch (const exception &e) {
        cout << "\n[!] Error al listar empleados: " << e.what() << endl;
    }
}

static void marcarAsistenciaAuto() {
    cout << "\n--- MARCAR ASISTENCIA ---" << endl;
    try {
        int idEmp = sesionActual.idEmpleado;
        if (idEmp <= 0) {
            cout << ROJO << "Tu usuario no tiene un empleado asociado." << RESET << endl;
            return;
        }
        std::unique_ptr<sql::PreparedStatement> ph(globalCon->prepareStatement("SELECT CURTIME() AS HORA"));
        std::unique_ptr<sql::ResultSet> rh(ph->executeQuery());
        string hora = "12:00:00";
        if (rh->next()) hora = rh->getString("HORA");
        drenarResultados(ph.get());
        string tipo = (hora < "12:00:00") ? "ENTRADA" : "SALIDA";
        cout << "Hora BD: " << hora << " -> " << tipo << endl;
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_REGISTRAR_ASISTENCIA(?, ?)"));
        pstmt->setInt(1, idEmp);
        pstmt->setString(2, tipo);
        string msg = Recogermensaje(pstmt.get());
        drenarResultados(pstmt.get());
        bool espejo = (msg.find("YA TIENE REGISTRO DE ENTRADA") != string::npos ||
                        msg.find("NO TIENE REGISTRO DE ENTRADA") != string::npos);
        if (msg.rfind("Error DB:", 0) == 0 || msg.rfind("ERROR:", 0) == 0) {
            cout << ROJO << msg << RESET << endl;
            if (!espejo) return;
            string otro = (tipo == "ENTRADA") ? "SALIDA" : "ENTRADA";
            string r = leerDatoSeguro(("Marcar " + otro + " en su lugar? (s/n): ").c_str());
            if (r != "s" && r != "S") return;
            std::unique_ptr<sql::PreparedStatement> p2(globalCon->prepareStatement("CALL SP_REGISTRAR_ASISTENCIA(?, ?)"));
            p2->setInt(1, idEmp);
            p2->setString(2, otro);
            cout << ">>> " << Recogermensaje(p2.get()) << " <<<" << endl;
            drenarResultados(p2.get());
            return;
        }
        cout << VERDE << msg << RESET << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo marcar asistencia." << RESET << endl;
    }
}

static bool fechaValidaEmpleados(const string &s) {
    // AAAA-MM-DD simple, igual que en ventas (sin bisiestos finos: la BD valida).
    if (s.size() != 10 || s[4] != '-' || s[7] != '-') return false;
    for (size_t i = 0; i < s.size(); i++) {
        if (i == 4 || i == 7) continue;
        if (!isdigit(static_cast<unsigned char>(s[i]))) return false;
    }
    return true;
}

static void mostrarReporteAsistencia(int idEmp, const string& ini, const string& fin) {
    std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL 11_SP_REPORTE_ASISTENCIA_INDIVIDUAL(?, ?, ?)"));
    pstmt->setInt(1, idEmp);
    pstmt->setString(2, ini);
    pstmt->setString(3, fin);
    std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
    printf("\n%-12s | %-8s | %-8s | %-6s | %-10s\n", "FECHA", "ENTRADA", "SALIDA", "HORAS", "ESTADO");
    bool hay = false;
    while (res->next()) {
        hay = true;
        string ent("--:--:--"), sal("--:--:--"), est("?");
        try { ent = res->getString("HORA_ENTRADA").c_str(); } catch (...) {}
        try { sal = res->getString("HORA_SALIDA").c_str(); } catch (...) {}
        double hs = 0.0;
        try { hs = res->getDouble("HORAS_TRABAJADAS"); } catch (...) {}
        try { est = res->getString("ESTADO").c_str(); } catch (...) {}
        printf("%-12.12s | %-8.8s | %-8.8s | %-6.2f | %-10.10s\n",
               res->getString("FECHA").c_str(), ent.c_str(), sal.c_str(), hs, est.c_str());
    }
    if (!hay) cout << "[!] Sin registros." << endl;
    drenarResultados(pstmt.get());
}

static void verAsistenciaUI() {
    cout << "\n--- VER ASISTENCIA ---" << endl;
    try {
        int idEmp = (int)leerNumeroConIntentos("ID empleado: ", 1, 999999999);
        string ini = leerDatoSeguro("Desde (AAAA-MM-DD): ");
        string fin = leerDatoSeguro("Hasta (AAAA-MM-DD): ");
        if (!fechaValidaEmpleados(ini) || !fechaValidaEmpleados(fin) || ini > fin) {
            cout << ROJO << "Rango invalido. Use AAAA-MM-DD." << RESET << endl;
            return;
        }
        mostrarReporteAsistencia(idEmp, ini, fin);
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo ver la asistencia." << RESET << endl;
    }
}

// Mi asistencia: solo la propia, con el empleado de la sesion.
static void miAsistenciaUI() {
    cout << "\n--- MI ASISTENCIA ---" << endl;
    try {
        int idEmp = sesionActual.idEmpleado;
        if (idEmp <= 0) {
            cout << ROJO << "Tu usuario no tiene un empleado asociado." << RESET << endl;
            return;
        }
        string iniDef, finDef;
        std::unique_ptr<sql::PreparedStatement> pd(globalCon->prepareStatement(
            "SELECT DATE_FORMAT(CURDATE(), '%Y-%m-01') AS INI, CURDATE() AS FIN"));
        std::unique_ptr<sql::ResultSet> rd(pd->executeQuery());
        if (rd->next()) {
            iniDef = rd->getString("INI");
            finDef = rd->getString("FIN");
        }
        drenarResultados(pd.get());

        string ini = leerDatoSeguro("Desde (AAAA-MM-DD, Enter = " + iniDef + "): ");
        string fin = leerDatoSeguro("Hasta (AAAA-MM-DD, Enter = " + finDef + "): ");
        if (ini.empty()) ini = iniDef;
        if (fin.empty()) fin = finDef;
        if (!fechaValidaEmpleados(ini) || !fechaValidaEmpleados(fin) || ini > fin) {
            cout << ROJO << "Rango invalido. Use AAAA-MM-DD." << RESET << endl;
            return;
        }
        mostrarReporteAsistencia(idEmp, ini, fin);
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo ver tu asistencia." << RESET << endl;
    }
}

// (17/10/2026) Asistencia v2 - justificar: cambia el estado de UN dia ya
// marcado (AUSENTE/TARDE/PERMISO) con motivo. Bloquea fechas > 7 dias via
// 11_SP_BLOQUEAR_EDICION_ANTIGUA. Lo habilitan JUSTIFICAR_ASISTENCIA (ADMIN,
// GERENTE, SUBGERENTE y RRHH).
static void justificarAsistenciaUI() {
    cout << "\n--- JUSTIFICAR ASISTENCIA ---" << endl;
    try {
        int idEmp = (int)leerNumeroConIntentos("ID empleado: ", 1, 999999999);
        string fecha = leerDatoSeguro("Fecha (AAAA-MM-DD): ");
        if (!fechaValidaEmpleados(fecha)) {
            cout << ROJO << "Fecha invalida. Use AAAA-MM-DD." << RESET << endl;
            return;
        }
        cout << "Nuevo estado: 1. AUSENTE  2. TARDE  3. PERMISO" << endl;
        int opEst = (int)leerNumeroConIntentos("Opcion: ", 1, 3);
        string estado = (opEst == 1) ? "AUSENTE" : (opEst == 2) ? "TARDE" : "PERMISO";
        string motivo = leerDatoSeguro("Motivo: ");
        if (motivo.empty()) {
            cout << ROJO << "El motivo es obligatorio." << RESET << endl;
            return;
        }
        // Freno 1: la BD bloquea ediciones de mas de 7 dias.
        std::unique_ptr<sql::PreparedStatement> pb(globalCon->prepareStatement(
            "CALL 11_SP_BLOQUEAR_EDICION_ANTIGUA(?, ?)"));
        pb->setInt(1, idEmp);
        pb->setString(2, fecha);
        std::unique_ptr<sql::ResultSet> rb(pb->executeQuery());
        bool permitido = false;
        while (rb->next()) {
            string est;
            try { est = rb->getString("ESTADO"); } catch (...) {}
            if (est == "ACCESO PERMITIDO") permitido = true;
        }
        drenarResultados(pb.get());
        if (!permitido) {
            cout << ROJO << "Fecha bloqueada: no se puede justificar mas de 7 dias atras." << RESET << endl;
            return;
        }
        // Freno 2: el SP falla si ese dia no tiene registro.
        std::unique_ptr<sql::PreparedStatement> p(globalCon->prepareStatement(
            "CALL 11_SP_JUSTIFICAR_ASISTENCIA(?, ?, ?, ?)"));
        p->setInt(1, idEmp);
        p->setString(2, fecha);
        p->setString(3, estado);
        p->setString(4, motivo);
        string msg = Recogermensaje(p.get());
        drenarResultados(p.get());
        if (msg.rfind("Error DB:", 0) == 0 || msg.rfind("ERROR:", 0) == 0)
            cout << ROJO << msg << RESET << endl;
        else
            cout << VERDE << msg << RESET << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo justificar la asistencia: " << e.what() << RESET << endl;
    }
}

// (17/10/2026) Asistencia v2 - reporte del dia: todos los activos con su
// estado (AUSENTE si no marco). Cuenta presentes/tardes/ausentes/permisos.
static void asistenciaHoyUI() {
    cout << "\n--- ASISTENCIA DEL DIA ---" << endl;
    try {
        string fecha = leerDatoSeguro("Fecha (AAAA-MM-DD, Enter = hoy): ");
        if (!fecha.empty() && !fechaValidaEmpleados(fecha)) {
            cout << ROJO << "Fecha invalida. Use AAAA-MM-DD." << RESET << endl;
            return;
        }
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL 11_SP_ASISTENCIA_HOY(?)"));
        if (fecha.empty()) pstmt->setNull(1, sql::DataType::DATE);
        else pstmt->setString(1, fecha);
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        const size_t W_ID = 5, W_NOM = 22, W_CAR = 12, W_EST = 10,
                     W_ENT = 10, W_HRS = 6;
        const size_t ANCHO = W_ID + W_NOM + W_CAR + W_EST + W_ENT + W_HRS + 5 * 3;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("NOMBRE", W_NOM) << " | "
             << tablaCelda("CARGO", W_CAR) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("ENTRADA", W_ENT) << " | "
             << tablaCelda("HORAS", W_HRS) << "\n"
             << tablaLinea(ANCHO) << "\n";
        int nPres = 0, nTarde = 0, nAus = 0, nPerm = 0;
        bool hay = false;
        while (res->next()) {
            hay = true;
            string est; try { est = res->getString("ESTADO"); } catch (...) {}
            string ent("--:--:--"); try { ent = res->getString("HORA_ENTRADA"); } catch (...) {}
            double hs = 0.0; try { hs = res->getDouble("HORAS"); } catch (...) {}
            if (est == "PRESENTE") nPres++;
            else if (est == "TARDE") nTarde++;
            else if (est == "PERMISO") nPerm++;
            else nAus++;
            char bufHs[16];
            snprintf(bufHs, sizeof(bufHs), "%.2f", hs);
            cout << tablaCelda(to_string(res->getInt("ID_EMPLEADO")), W_ID) << " | "
                 << tablaCelda(res->getString("NOMBRE"), W_NOM) << " | "
                 << tablaCelda(res->getString("CARGO"), W_CAR) << " | "
                 << tablaColorEstado(est) << tablaCelda(est, W_EST) << RESET << " | "
                 << tablaCelda(ent, W_ENT) << " | "
                 << tablaCelda(bufHs, W_HRS) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }
        if (!hay) cout << "[!] Sin empleados activos." << endl;
        else {
            cout << "\nResumen: " << VERDE << nPres << " presentes" << RESET
                 << " | " << AMARILLO << nTarde << " tardes" << RESET
                 << " | " << CIAN << nPerm << " permisos" << RESET
                 << " | " << ROJO << nAus << " ausentes" << RESET << endl;
        }
        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo ver la asistencia del dia." << RESET << endl;
    }
}

// (17/10/2026) Asistencia v2 - historial de asistencia de UN empleado.
static void historialAsistenciaUI() {
    cout << "\n--- HISTORIAL DE ASISTENCIA ---" << endl;
    try {
        string filtro = leerDatoSeguro("Ingrese ID, nombre o cedula o Enter para ver todos: ");
        vector<pair<int,string>> empleados;
        std::unique_ptr<sql::PreparedStatement> pe(globalCon->prepareStatement(
            "SELECT ID_EMPLEADO, NOMBRE, CEDULA FROM EMPLEADOS "
            "WHERE (? = '' OR NOMBRE LIKE CONCAT('%', ?, '%') "
            "       OR CEDULA LIKE CONCAT('%', ?, '%') "
            "       OR ID_EMPLEADO = CAST(? AS UNSIGNED)) "
            "ORDER BY ID_EMPLEADO"));
        pe->setString(1, filtro); pe->setString(2, filtro);
        pe->setString(3, filtro); pe->setString(4, filtro);
        std::unique_ptr<sql::ResultSet> re(pe->executeQuery());
        while (re->next()) {
            empleados.push_back({re->getInt("ID_EMPLEADO"), (string)re->getString("NOMBRE")});
        }
        drenarResultados(pe.get());
        if (empleados.empty()) {
            cout << "[!] Ningun empleado coincide con: [" << (filtro.empty() ? "TODOS" : filtro) << "]" << endl;
            return;
        }
        for (auto &e : empleados) {
            string mes = leerDatoSeguro("Mes para " + to_string(e.first) + " - " + e.second + " (AAAA-MM): ");
            if (mes.size() != 7 || mes[4] != '-') {
                cout << ROJO << "Mes invalido. Use AAAA-MM." << RESET << endl;
                continue;
            }
            std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
                "CALL 11_SP_RESUMEN_ASISTENCIA_MES(?, ?)"));
            pstmt->setInt(1, e.first);
            pstmt->setString(2, mes);
            std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
            printf("\n%-22.22s | %-5s\n", e.second.c_str(), mes.c_str());
            printf("%s\n", string(36, '-').c_str());
            if (res->next()) {
                printf("%-16s: %d\n", "Dias marcados", res->getInt("DIAS_MARCADOS"));
                printf("%-16s: %.2f\n", "Horas totales", (double)res->getDouble("HORAS_TOTALES"));
                printf("%-16s: %d\n", "Presencias", res->getInt("PRESENCIAS"));
                printf("%-16s: %d\n", "Tardanzas", res->getInt("TARDANZAS"));
                printf("%-16s: %d\n", "Ausencias", res->getInt("AUSENCIAS"));
                printf("%-16s: %d\n", "Permisos", res->getInt("PERMISOS"));
            } else {
                cout << "[!] Ese empleado no marco asistencia en " << mes << "." << endl;
            }
            drenarResultados(pstmt.get());
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo ver el historial." << RESET << endl;
    }
}

// Submenu de empleados: arma la lista visible con los permisos de la sesion,
// numera sobre lo visible y despacha por accion.
void ejecutarSubmenuEmpleados() {
    for (;;) {
        vector<const OpcionEmpleado*> visibles = opcionesVisibles();
        imprimirMenuEmpleados(visibles);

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

        const OpcionEmpleado& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionEmpleado::Agregar:           registrarEmpleado(); break;
            case AccionEmpleado::Actualizar:        actualizarEmpleado(); break;
            case AccionEmpleado::Despedir:          despedirEmpleado(); break;
            case AccionEmpleado::Reactivar:         reactivarEmpleado(); break;
            case AccionEmpleado::Buscar:            buscarEmpleado(); break;
            case AccionEmpleado::Listar:            listarEmpleados(); break;
            case AccionEmpleado::Aniversarios:      aniversariosLaborales(); break;
            case AccionEmpleado::GenerarContrato:   generarContratoUI(); break;
            case AccionEmpleado::SubirContrato:     subirContratoUI(); break;
            case AccionEmpleado::VerContratos:      consultarContratosUI(); break;
            case AccionEmpleado::FinalizarContrato: finalizarContratoUI(); break;
            case AccionEmpleado::Permisos:          gestionarPermisosUI(); break;
            case AccionEmpleado::AuditoriaPermisos: verAuditoriaPermisosUI(); break;
            case AccionEmpleado::Vacaciones:        gestionarVacacionesUI(); break;
            case AccionEmpleado::Bonos:             gestionarBonosUI(); break;
            case AccionEmpleado::Nomina:            gestionarNominaUI(); break;
            case AccionEmpleado::Volver:            return;
        }
        pausar();
    }
}

// ---------------------------------------------------------------------------
// Submenu de Asistencia (23/10/2026): la asistencia deja de vivir dentro de
// Empleados. Marcar y Mi asistencia son para todos; los reportes quedan para
// quien tenga CONSULTAR_ASISTENCIA (VENDEDOR no lo tiene).
// ---------------------------------------------------------------------------
enum class AccionAsistencia {
    Marcar, MiAsistencia, Ver, Hoy, Historial, Justificar, Volver
};

struct OpcionAsistencia {
    const char* etiqueta;
    const char* permiso;
    AccionAsistencia accion;
};

static const vector<OpcionAsistencia>& opcionesAsistencia() {
    static const vector<OpcionAsistencia> opciones = {
        {"Marcar entrada/salida",     "REGISTRAR_ASISTENCIA",  AccionAsistencia::Marcar},
        {"Mi asistencia",             "REGISTRAR_ASISTENCIA",  AccionAsistencia::MiAsistencia},
        {"Ver asistencia",            "CONSULTAR_ASISTENCIA",  AccionAsistencia::Ver},
        {"Asistencia del dia",        "CONSULTAR_ASISTENCIA",  AccionAsistencia::Hoy},
        {"Historial de asistencia",   "CONSULTAR_ASISTENCIA",  AccionAsistencia::Historial},
        {"Justificar asistencia",     "JUSTIFICAR_ASISTENCIA", AccionAsistencia::Justificar},
        {"Volver al Menu Principal",  "",                      AccionAsistencia::Volver}
    };
    return opciones;
}

static bool puedeVerAsistencia(const OpcionAsistencia& opcion) {
    if (opcion.permiso == nullptr || opcion.permiso[0] == '\0') return true;
    return tienePermiso(opcion.permiso);
}

static vector<const OpcionAsistencia*> opcionesAsistenciaVisibles() {
    vector<const OpcionAsistencia*> visibles;
    for (const OpcionAsistencia& opcion : opcionesAsistencia()) {
        if (puedeVerAsistencia(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

static void imprimirMenuAsistencia(const vector<const OpcionAsistencia*>& visibles) {
    cout << "\n=== MODULO DE ASISTENCIA ===" << endl;
    int n = 0;
    for (const OpcionAsistencia* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
    cout << "============================" << endl;
}

void ejecutarSubmenuAsistencia() {
    for (;;) {
        vector<const OpcionAsistencia*> visibles = opcionesAsistenciaVisibles();
        imprimirMenuAsistencia(visibles);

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

        const OpcionAsistencia& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionAsistencia::Marcar:       marcarAsistenciaAuto(); break;
            case AccionAsistencia::MiAsistencia: miAsistenciaUI(); break;
            case AccionAsistencia::Ver:          verAsistenciaUI(); break;
            case AccionAsistencia::Hoy:          asistenciaHoyUI(); break;
            case AccionAsistencia::Historial:    historialAsistenciaUI(); break;
            case AccionAsistencia::Justificar:   justificarAsistenciaUI(); break;
            case AccionAsistencia::Volver:       return;
        }
        pausar();
    }
}

