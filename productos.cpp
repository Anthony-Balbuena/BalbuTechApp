#include <iostream>
#include <string>
#include <vector>
#include <utility>
#include <cstdio>
#include <cmath>
#include <memory>
#include <stdexcept>
#include <limits>
#include <mysql_connection.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/resultset.h>

#include "database.h"
#include "sesion.h"
#include "seguridad.h"
#include "formulario.h"
#include "paginacion.h"
#include "roles.h"
#include "colores.h"
#include "tabla.h"

using namespace std;

namespace {

// El SP normaliza espacios antes de validar el nombre y la descripcion.
static string limpiarProducto(const string& texto) {
    string limpio;
    bool espacio = false;
    for (unsigned char c : texto) {
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\v' || c == '\f') {
            espacio = !limpio.empty();
        } else {
            if (espacio) limpio += ' ';
            limpio += static_cast<char>(c);
            espacio = false;
        }
    }
    return limpio;
}

static size_t largoUtf8Producto(const string& texto) {
    size_t largo = 0;
    for (unsigned char c : texto) if ((c & 0xc0) != 0x80) ++largo;
    return largo;
}

enum class AccionProducto {
    Agregar, Actualizar, Estado, Buscar, ConsultarInventario, ReporteStock, Volver
};

struct OpcionProducto {
    const char* etiqueta;
    const char* permiso;   // vacio = siempre visible
    AccionProducto accion;
};

// (22/10/2026) Menu por permisos: las tres acciones de escritura piden
// GESTIONAR_PRODUCTOS y las tres de consulta CONSULTAR_PRODUCTOS. Antes la lista
// era fija y despachaba por numero, asi que un rol que solo consulta
// (CONTABILIDAD tiene CONSULTAR_PRODUCTOS) veia igual el alta, la baja y la
// actualizacion.
static const vector<OpcionProducto>& opcionesProductos() {
    static const vector<OpcionProducto> opciones = {
        {"Agregar Productos",           "GESTIONAR_PRODUCTOS", AccionProducto::Agregar},
        {"Actualizar Datos",            "GESTIONAR_PRODUCTOS", AccionProducto::Actualizar},
        {"Activar/Desactivar Producto", "GESTIONAR_PRODUCTOS", AccionProducto::Estado},
        {"Buscar Producto",             "CONSULTAR_PRODUCTOS", AccionProducto::Buscar},
        {"Consultar Inventario",        "CONSULTAR_PRODUCTOS", AccionProducto::ConsultarInventario},
        {"Reporte De Stock",            "CONSULTAR_PRODUCTOS", AccionProducto::ReporteStock},
        {"Volver Al Menu Principal",    "",                     AccionProducto::Volver}
    };
    return opciones;
}

static bool puedeVerOpcion(const OpcionProducto& opcion) {
    if (opcion.permiso == nullptr || opcion.permiso[0] == '\0') return true;
    return tienePermiso(opcion.permiso);
}

static vector<const OpcionProducto*> opcionesVisibles() {
    vector<const OpcionProducto*> visibles;
    for (const OpcionProducto& opcion : opcionesProductos()) {
        if (puedeVerOpcion(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

// Numera sobre lo visible: si un rol no tiene una accion, no queda hueco.
static void imprimirMenuProductos(const vector<const OpcionProducto*>& visibles) {
    cout << "\n=== MODULO DE PRODUCTOS ===" << endl;
    int n = 0;
    for (const OpcionProducto* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
    cout << "===========================" << endl;
}

}  // namespace

void registrarProducto() {
    cout << "\n---- REGISTRO DE PRODUCTO ---" << endl;

    vector<pair<int, string>> marcas, categorias, proveedores;
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL PARA_INSERTAR_PRODUCTO()"));
        bool results = pstmt->execute();

        if (results) {
            std::unique_ptr<sql::ResultSet> res(pstmt->getResultSet());
            while (res && res->next()) {
                categorias.emplace_back(res->getInt("ID_CATEGORIA"), res->getString("NOMBRE"));
            }
        }

        if (pstmt->getMoreResults()) {
            std::unique_ptr<sql::ResultSet> res(pstmt->getResultSet());
            while (res && res->next()) {
                marcas.emplace_back(res->getInt("ID_MARCA"), res->getString("NOMBRE"));
            }
        }

        if (pstmt->getMoreResults()) {
            std::unique_ptr<sql::ResultSet> res(pstmt->getResultSet());
            while (res && res->next()) {
                proveedores.emplace_back(res->getInt("ID_PROVEEDOR"), res->getString("NOMBRE"));
            }
        }

        drenarResultados(pstmt.get());
    } catch (const sql::SQLException &e) {
        cerr << ROJO << "Error al mostrar las listas: " << RESET << e.what() << endl;
    }

    auto mostrarLista = [](const char *titulo, const vector<pair<int, string>> &v) {
        cout << CIAN << "\n--- " << titulo << " ---\n" << RESET;
        if (v.empty()) cout << "[!] Sin registros." << endl;
        for (auto &p : v) {
            cout << CIAN << "ID: " << RESET << p.first
                 << CIAN << " | " << RESET << p.second << endl;
        }
    };

    try {
        string nombre, codigo, descripcion, imagen, exentoResp, esRep;
        int idMarca = 0, idCategoria = 0, idProveedor = 0, esRepuesto = 0;
        double compra = 0, precio = 0;
        bool exento = false;
        bool corregirResumen = false;
        auto mostrarResumenPrecio = [&]() {
            try {
                std::unique_ptr<sql::PreparedStatement> pt(globalCon->prepareStatement(
                    "SELECT FN_TASA_ITBIS() AS TASA"));
                std::unique_ptr<sql::ResultSet> rt(pt->executeQuery());
                double tasa = 18.0;
                if (rt->next()) tasa = rt->getDouble("TASA");
                drenarResultados(pt.get());
                if (exento) {
                    cout << CIAN << "El cliente pagara: $" << (long long)llround(precio)
                         << " (EXENTO de ITBIS)" << RESET << endl;
                } else {
                    cout << CIAN << "El cliente pagara: $" << (long long)llround(precio * (100.0 + tasa) / 100.0)
                         << " (ITBIS incluido)" << RESET << endl;
                }
            } catch (...) {}
        };

        Formulario formulario = {
            {"Nombre", "", [&]() {
                for (;;) {
                    nombre = leerDatoSeguro("\nNombre del Producto: ");
                    if (!limpiarProducto(nombre).empty()) return nombre;
                    cout << "El nombre no puede estar vacio." << endl;
                }
            }},
            {"Codigo", "", [&]() {
                codigo = leerDatoSeguro("\nCodigo del producto (Ej: CPU-001): ");
                return codigo;
            }},
            {"Descripcion", "", [&]() {
                for (;;) {
                    descripcion = leerDatoSeguro("\nDescripcion del Producto: ");
                    size_t largo = largoUtf8Producto(limpiarProducto(descripcion));
                    if (largo >= 10) return descripcion;
                    cout << "La descripcion necesita al menos 10 caracteres (tiene "
                         << largo << ")." << endl;
                }
            }},
            {"Marca", "", [&]() {
                mostrarLista("MARCAS", marcas);
                idMarca = (int)leerNumeroConIntentos("\nMarca del producto (ID-NUMERO): ", 1, 999999999);
                return to_string(idMarca);
            }},
            {"Categoria", "", [&]() {
                mostrarLista("CATEGORIAS", categorias);
                for (int intento = 0; intento < MAX_INTENTOS; ++intento) {
                    idCategoria = (int)leerNumeroConIntentos("\nCategoria del Producto (ID-NUMERO): ", 1, 999999999);
                    for (const auto& categoria : categorias)
                        if (categoria.first == idCategoria) return to_string(idCategoria);
                    cout << "La categoria no existe." << endl;
                }
                throw CancelarOperacionException();
            }},
            {"Precio de compra", "", [&]() {
                double cero = 0;
                compra = leerNumeroConIntentos("\nPrecio de compra $ (Enter = 0): ", 0, 999999999.99, &cero);
                return to_string(compra);
            }},
            {"Precio de venta", "", [&]() {
                precio = leerNumeroConIntentos("\nPrecio de venta del Producto $ (sin ITBIS): ", 0.01, 999999999.99);
                corregirResumen = true;
                return to_string(precio);
            }},
            {"Exento de ITBIS", "", [&]() {
                exentoResp = leerDatoSeguro("\nExento de ITBIS? (s/N): ");
                exento = (exentoResp == "s" || exentoResp == "S" ||
                          exentoResp == "si" || exentoResp == "SI");
                corregirResumen = true;
                return exentoResp;
            }},
            {"Proveedor", "", [&]() {
                mostrarLista("PROVEEDORES", proveedores);
                idProveedor = (int)leerNumeroConIntentos("\nID del Proveedor (ID-NUMERO): ", 1, 999999999);
                return to_string(idProveedor);
            }},
            {"Imagen", "", [&]() {
                imagen = leerDatoSeguro("\nImagen (ruta o URL, presione Enter para omitir): ");
                return imagen;
            }},
            {"Repuesto de garantia", "", [&]() {
                esRep = leerDatoSeguro("\nEs repuesto de garantia? (s/N): ");
                esRepuesto = (esRep == "s" || esRep == "S" || esRep == "si" || esRep == "SI") ? 1 : 0;
                return esRep;
            }}
        };
        pedirTodos(formulario);
        mostrarResumenPrecio();

        string respuesta;
        for (;;) {
            try {
                std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_INSERTAR_PRODUCTO(?,?,?,?,?,?,?,?,?,?)"));
                pstmt->setString(1, nombre);
                pstmt->setString(2, descripcion);
                pstmt->setDouble(3, compra);
                pstmt->setDouble(4, precio);
                pstmt->setString(5, codigo);
                pstmt->setInt(6, idMarca);
                pstmt->setInt(7, idCategoria);
                pstmt->setInt(8, idProveedor);
                if (imagen.empty()) pstmt->setNull(9, sql::DataType::VARCHAR);
                else pstmt->setString(9, imagen);
                pstmt->setInt(10, esRepuesto);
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
            corregirResumen = false;
            if (!corregirTrasError(formulario, respuesta)) {
                cout << "Producto no guardado." << endl;
                return;
            }
            if (corregirResumen) mostrarResumenPrecio();
        }

        // (21/11/2026) Si se marco exento y el alta salio bien, se aplica el flag
        // sobre el producto recien creado. El ID se lee con LAST_INSERT_ID() (funcion
        // de sesion, no requiere privilegios sobre PRODUCTOS: balbu_app no los tiene)
        // y no hubo otro INSERT despues del del SP.
        if (exento && respuesta.rfind("EXITO", 0) == 0) {
            int idNuevo = 0;
            std::unique_ptr<sql::PreparedStatement> pId(globalCon->prepareStatement("SELECT LAST_INSERT_ID() AS ID"));
            std::unique_ptr<sql::ResultSet> rId(pId->executeQuery());
            if (rId->next()) idNuevo = rId->getInt("ID");
            drenarResultados(pId.get());

            if (idNuevo > 0) {
                std::unique_ptr<sql::PreparedStatement> pEx(globalCon->prepareStatement(
                    "CALL SP_MARCAR_PRODUCTO_EXENTO(?, 1)"));
                pEx->setInt(1, idNuevo);
                string msgEx = Recogermensaje(pEx.get());
                cout << CIAN << ">>> " << msgEx << " <<<" << RESET << endl;
                drenarResultados(pEx.get());
            }
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
        cout << "Producto no guardado." << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] Error: Ingresaste letras en campos numéricos (ID o Precio)." << endl;
    } catch (const exception &e) {
        cout << "\n [!] ERROR DE SISTEMA: " << e.what() << endl;
    }
}

void actualizarProducto() {
    cout << "\n--- ACTUALIZAR DATOS DE PRODUCTO ---" << endl;

    try {
        // (08/11/2026) Paginado de 10 en 10: antes traia todos los productos con
        // categoria y marca en un bloque larguisimo.
        const size_t W_ID = 5, W_PROD = 25, W_PRE = 10, W_CAT = 20, W_MAR = 15, W_ITB = 8;
        const size_t ANCHO = W_ID + W_PROD + W_PRE + W_CAT + W_MAR + W_ITB + 5 * 3;
        cout << CIAN << "\n--- LISTADO GENERAL DE PRODUCTOS, CATEGORIAS Y MARCAS ---\n" << RESET;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("PRODUCTO", W_PROD) << " | "
             << tablaCelda("PRECIO", W_PRE) << " | "
             << tablaCelda("CATEGORIA", W_CAT) << " | "
             << tablaCelda("MARCA", W_MAR) << " | "
             << tablaCelda("ITBIS", W_ITB) << "\n"
             << tablaLinea(ANCHO) << "\n";

        mostrarPaginadoSP(
            "CALL PARA_ACTUALIZARDATOS_PAGINADO(?, ?)",
            "CALL SP_CONTAR_PRODUCTOS()",
            {},
            [=](sql::ResultSet *res) {
                char precio[24];
                snprintf(precio, sizeof(precio), "$%.2f", (double)res->getDouble("PRECIO"));
                // (21/11/2026) El estado de exencion se muestra en la lista: es la
                // pantalla desde la que se marca y desmarca.
                const char *itbis = res->getInt("EXENTO_ITBIS") == 1 ? "EXENTO" : "GRAVADO";
                cout << tablaCelda(to_string(res->getInt("ID_PRODUCTO")), W_ID) << " | "
                     << tablaCelda(res->getString("PRODUCTO"), W_PROD) << " | "
                     << tablaCelda(precio, W_PRE) << " | "
                     << tablaCelda(res->getString("CATEGORIA"), W_CAT) << " | "
                     << tablaCelda(res->getString("MARCA"), W_MAR) << " | "
                     << tablaCelda(itbis, W_ITB) << "\n"
                     << tablaLinea(ANCHO) << "\n";
            });
    } catch (const CancelarOperacionException &e) {
        // (15/11/2026) El paginador lee su tecla con leerDatoSeguro, asi que 'xxx'
        // lanza CancelarOperacionException. Este try solo atrapaba sql::SQLException
        // (hermano de std::exception, no hijo) y la excepcion salia hasta main:
        // std::terminate y 'Aborted (core dumped)'.
        // Cancelar aca es abandonar la pantalla, no seguir pidiendo el ID.
        cout << "\n[!] " << e.what() << endl;
        cout << "Producto no actualizado." << endl;
        return;
    } catch (const sql::SQLException &e) {
        cerr << CIAN << "Error al mostrar las listas: " << RESET << e.what() << endl;
    }

    bool actualizado = false;
    try {
        int idProducto = (int)leerNumeroConIntentos("ID del producto a modificar (NUMERO): ", 1, 999999999);

        cout << "\nNota: Presione Enter sin escribir nada para conservar el valor actual." << endl;
        cout << "----------------------------------------------------------------------" << endl;

        string nombre, codigo, descripcion, imagenRaw, esRep;
        double vPrecio = -1, vCosto = -1;
        int vMarca = -1, vCat = -1, vProv = -1;
        auto pedirTexto = [](const string& prompt, string& valor) {
            string nuevo = leerDatoSeguro(prompt);
            if (!cin) throw CancelarOperacionException();
            if (!nuevo.empty()) valor = nuevo;
        };
        auto mostrarNumero = [](double valor) {
            return valor < 0 ? string("(sin cambio)") : to_string(valor);
        };
        Formulario formulario = {
            {"ID producto", to_string(idProducto), [&]() {
                double actual = idProducto;
                idProducto = (int)leerNumeroConIntentos("ID del producto a modificar (NUMERO): ", 1, 999999999, &actual);
                return to_string(idProducto);
            }},
            {"Nombre", "", [&]() {
                for (;;) {
                    string nuevo = leerDatoSeguro("Nuevo nombre: ");
                    if (!cin) throw CancelarOperacionException();
                    if (nuevo.empty()) return nombre;
                    if (!limpiarProducto(nuevo).empty()) { nombre = nuevo; return nombre; }
                    cout << "El nombre no puede estar vacio." << endl;
                }
            }},
            {"Codigo", "", [&]() { pedirTexto("Nuevo codigo: ", codigo); return codigo; }},
            {"Descripcion", "", [&]() {
                for (;;) {
                    string nuevo = leerDatoSeguro("Nueva descripcion: ");
                    if (!cin) throw CancelarOperacionException();
                    if (nuevo.empty()) return descripcion;
                    string limpio = limpiarProducto(nuevo);
                    size_t largo = largoUtf8Producto(limpio);
                    if (limpio.empty() || largo >= 10) { descripcion = nuevo; return descripcion; }
                    cout << "La descripcion necesita al menos 10 caracteres (tiene " << largo << ")." << endl;
                }
            }},
            {"Precio", "", [&]() {
                vPrecio = leerNumeroConIntentos("Nuevo precio $ (Enter = " + mostrarNumero(vPrecio) + "): ", 0.01, 999999999.99, &vPrecio);
                return mostrarNumero(vPrecio);
            }},
            {"Marca", "", [&]() {
                double actual = vMarca;
                vMarca = (int)leerNumeroConIntentos("Nueva Marca (ID NUMERO, Enter = " + mostrarNumero(actual) + "): ", 1, 999999999, &actual);
                return vMarca < 0 ? string("(sin cambio)") : to_string(vMarca);
            }},
            {"Categoria", "", [&]() {
                double actual = vCat;
                vCat = (int)leerNumeroConIntentos("Nueva Categoria (ID NUMERO, Enter = " + mostrarNumero(actual) + "): ", 1, 999999999, &actual);
                return vCat < 0 ? string("(sin cambio)") : to_string(vCat);
            }},
            {"Proveedor", "", [&]() {
                double actual = vProv;
                vProv = (int)leerNumeroConIntentos("Nuevo Proveedor (ID NUMERO, Enter = " + mostrarNumero(actual) + "): ", 1, 999999999, &actual);
                return vProv < 0 ? string("(sin cambio)") : to_string(vProv);
            }},
            {"Imagen", "", [&]() { pedirTexto("Nueva Imagen (ruta o URL, Enter para omitir): ", imagenRaw); return imagenRaw; }},
            {"Precio de compra", "", [&]() {
                vCosto = leerNumeroConIntentos("Precio de compra $ (Enter = " + mostrarNumero(vCosto) + "): ", 0, 999999999.99, &vCosto);
                return mostrarNumero(vCosto);
            }},
            {"Repuesto de garantia", "", [&]() {
                pedirTexto("Es repuesto de garantia? (s/N, Enter = no cambiar): ", esRep);
                return esRep;
            }}
        };
        // El ID ya se pidio antes de la nota; conservar el orden de pantalla.
        for (size_t i = 1; i < formulario.size(); ++i)
            formulario[i].valor = formulario[i].pedir();

        for (;;) {
            string respuesta;
            try {
                std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_ACTUALIZAR_PRODUCTOS(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"));
                pstmt->setInt(1, idProducto);
                if (nombre.empty()) pstmt->setNull(2, sql::DataType::VARCHAR); else pstmt->setString(2, nombre);
                if (descripcion.empty()) pstmt->setNull(3, sql::DataType::VARCHAR); else pstmt->setString(3, descripcion);
                if (vPrecio < 0) pstmt->setNull(4, sql::DataType::DOUBLE); else pstmt->setDouble(4, vPrecio);
                if (codigo.empty()) pstmt->setNull(5, sql::DataType::VARCHAR); else pstmt->setString(5, codigo);
                if (vMarca < 0) pstmt->setNull(6, sql::DataType::INTEGER); else pstmt->setInt(6, vMarca);
                if (vCat < 0) pstmt->setNull(7, sql::DataType::INTEGER); else pstmt->setInt(7, vCat);
                if (vProv < 0) pstmt->setNull(8, sql::DataType::INTEGER); else pstmt->setInt(8, vProv);
                if (imagenRaw.empty()) pstmt->setNull(9, sql::DataType::VARCHAR); else pstmt->setString(9, imagenRaw);
                if (vCosto < 0) pstmt->setNull(10, sql::DataType::DOUBLE); else pstmt->setDouble(10, vCosto);
                if (esRep.empty()) pstmt->setNull(11, sql::DataType::INTEGER);
                else pstmt->setInt(11, (esRep == "s" || esRep == "S" || esRep == "si" || esRep == "SI") ? 1 : 0);
                respuesta = Recogermensaje(pstmt.get());
                if (respuesta.rfind("Error DB:", 0) != 0 && respuesta.rfind("ERROR:", 0) != 0) {
                    cout << "\n--------------------------------------------" << endl;
                    cout << ">>> " << respuesta << " <<<" << endl;
                    cout << "--------------------------------------------" << endl;
                    drenarResultados(pstmt.get());
                    actualizado = true;
                    break;
                }
            } catch (const sql::SQLException& e) {
                respuesta = e.what();
            }
            if (!corregirTrasError(formulario, respuesta)) {
                cout << "Producto no actualizado." << endl;
                return;
            }
        }

        // (21/11/2026) Exencion de ITBIS: es ortogonal al UPDATE del producto (no se
        // le agrega un parametro a SP_ACTUALIZAR_PRODUCTOS), asi que se cambia con su
        // propia rutina. Enter = no tocar el estado actual.
        string exentoResp = leerDatoSeguro("Exento de ITBIS? (s/N, Enter = no cambiar): ");
        if (!exentoResp.empty()) {
            const int exento = (exentoResp == "s" || exentoResp == "S" ||
                                exentoResp == "si" || exentoResp == "SI") ? 1 : 0;
            std::unique_ptr<sql::PreparedStatement> pEx(globalCon->prepareStatement(
                "CALL SP_MARCAR_PRODUCTO_EXENTO(?, ?)"));
            pEx->setInt(1, idProducto);
            pEx->setInt(2, exento);
            string msgEx = Recogermensaje(pEx.get());
            cout << CIAN << ">>> " << msgEx << " <<<" << RESET << endl;
            drenarResultados(pEx.get());
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
        if (!actualizado) cout << "Producto no actualizado." << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] Error: Formato numérico incorrecto en la entrada." << endl;
    } catch (const exception &e) {
        cout << "\n [!] ERROR DE DB: " << e.what() << endl;
    }
}

void cambiarEstadoProducto() {
    cout << "\n --- DESACTIVAR/ACTIVAR ESTADO DEL PRODUCTO ---" << endl;

    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL PARA_ACTIVARODESACTIVAR_PROC()"));
        bool results = pstmt->execute();

        if (results) {
            std::unique_ptr<sql::ResultSet> res(pstmt->getResultSet());
            cout << CIAN << "\n--- LISTADO DE LOS PRODUCTOS Y SU ESTADO ---\n" << RESET << endl;
            while (res->next()) {
                cout << CIAN << "\n | ID Producto: " << RESET << res->getInt("ID_PRODUCTO")
                     << CIAN << "\n | Nombre: " << RESET << res->getString("Nombre")
                     << CIAN << "\n | Estado: " << RESET << res->getString("ESTADO") << endl;
            }
        }

        drenarResultados(pstmt.get());
    } catch (const sql::SQLException &e) {
        cerr << ROJO << "Error al mostrar la lista: " << RESET << e.what() << endl;
    }

    try {
        int idProducto = (int)leerNumeroConIntentos("Ingrese el ID del producto (NUMERO): ", 1, 999999999);

        // (29/10/2026) Deja el actor en la conexion para que el trigger
        // TR_LOG_CAMBIO_ESTADO_PRODUCTO (modulo 9) no caiga al empleado 1.
        // La subconsulta devuelve NULL si el empleado de la sesion no existe.
        std::unique_ptr<sql::PreparedStatement> pActor(globalCon->prepareStatement(
            "SET @ID_EMPLEADO_ACTUAL = (SELECT ID_EMPLEADO FROM EMPLEADOS WHERE ID_EMPLEADO = ?)"
        ));
        pActor->setInt(1, sesionActual.idEmpleado);
        pActor->execute();
        drenarResultados(pActor.get());

        std::unique_ptr<sql::PreparedStatement> pMotivo(globalCon->prepareStatement(
            "SET @MOTIVO_CAMBIO = 'Cambio desde Productos'"
        ));
        pMotivo->execute();
        drenarResultados(pMotivo.get());

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement("CALL SP_TOGGLE_ESTADO_PRODUCTOS(?)"));
        pstmt->setInt(1, idProducto);

        string respuesta = Recogermensaje(pstmt.get());
        cout << "\n--------------------------------------------" << endl;
        cout << ">>> " << respuesta << " <<<" << endl;
        cout << "--------------------------------------------" << endl;

        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const invalid_argument&) {
        cout << "\n[!] Error: El ID debe ser un número entero." << endl;
    } catch (const exception &e) {
        cout << "\n [!] ERROR DE BASE DE DATOS: " << e.what() << endl;
    }
}

void buscarProducto() {
    cout << "\n--- BUSCAR PRODUCTOS ---" << endl;

    try {
        string busqueda = leerDatoSeguro("Ingrese (NOMBRE O CODIGO DEL PRODUCTO) o Enter para todos: ");

        // (08/11/2026) Paginado de 10 en 10 con el par de SPs del modulo 9.
        // No se puede usar SELECT directo: balbu_app no tiene privilegios sobre
        // PRODUCTOS (recorte del 03/11), la lectura pasa por SPs DEFINER.
        // El dibujo va con tablaCelda, no con printf("%-25.25s"): printf cuenta
        // BYTES y un caracter como '™' ocupa 3 bytes y 1 columna, asi que la
        // fila se corria (caso Core™ i7-12700KF).
        const size_t W_ID = 5, W_COD = 10, W_NOM = 25, W_MAR = 12, W_CAT = 20,
                     W_PRE = 10, W_COS = 10, W_CAN = 8, W_EST = 8;
        const size_t ANCHO = W_ID + W_COD + W_NOM + W_MAR + W_CAT + W_PRE + W_COS
                           + W_CAN + W_EST + 8 * 3;

        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("CODIGO", W_COD) << " | "
             << tablaCelda("NOMBRE", W_NOM) << " | "
             << tablaCelda("MARCA", W_MAR) << " | "
             << tablaCelda("CATEGORIA", W_CAT) << " | "
             << tablaCelda("PRECIO", W_PRE) << " | "
             << tablaCelda("P.COMPRA", W_COS) << " | "
             << tablaCelda("CANTIDAD", W_CAN) << " | "
             << tablaCelda("ESTADO", W_EST) << "\n"
             << tablaLinea(ANCHO) << "\n";

        // (15/11/2026) Un vendedor no ve los repuestos, y esta pantalla es el
        // camino por donde hoy ve stock (columna CANTIDAD = STOCK_ACTUAL). El
        // permiso decide el filtro; va como literal para no pelear con el binding
        // del paginador (que agrega pagina y porPagina al final).
        const bool verRepuestos = tienePermiso("REPUESTO_VER");
        int encontrado = mostrarPaginadoSP(
            verRepuestos ? "CALL SP_CONSULTAR_PRODUCTOS_PAGINADO(?, ?, ?, 'INCLUIR')"
                         : "CALL SP_CONSULTAR_PRODUCTOS_PAGINADO(?, ?, ?, 'EXCLUIR')",
            verRepuestos ? "CALL SP_CONTAR_PRODUCTOS_FILTRADOS(?, 'INCLUIR')"
                         : "CALL SP_CONTAR_PRODUCTOS_FILTRADOS(?, 'EXCLUIR')",
            {busqueda},
            [=](sql::ResultSet *res) {
                string costoStr;
                try {
                    double costo = res->getDouble("P_COMPRA");
                    costoStr = res->wasNull() ? "---" : ("$" + to_string((long long)llround(costo)));
                } catch (...) { costoStr = "---"; }
                int stock = 0;
                try { stock = res->getInt("STOCK"); } catch (...) { stock = 0; }
                char bufPrecio[16];
                snprintf(bufPrecio, sizeof(bufPrecio), "$%.0f", (double)res->getDouble("PRECIO"));
                string estado = res->getString("ESTADO");
                cout << tablaCelda(to_string(res->getInt("ID_PRODUCTO")), W_ID) << " | "
                     << tablaCelda(res->getString("CODIGO"), W_COD) << " | "
                     << tablaCelda(res->getString("NOMBRE"), W_NOM) << " | "
                     << tablaCelda(res->getString("MARCA"), W_MAR) << " | "
                     << tablaCelda(res->getString("CATEGORIA"), W_CAT) << " | "
                     << tablaCelda(bufPrecio, W_PRE) << " | "
                     << tablaCelda(costoStr, W_COS) << " | "
                     << tablaCelda(to_string(stock), W_CAN) << " | "
                     << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << "\n"
                     << tablaLinea(ANCHO) << "\n";
            });

        cout << tablaLinea(ANCHO) << endl;

        if (encontrado == 0) {
            cout << "\n [!] No se encontraron productos con el filtro: ["
                 << (busqueda.empty() ? "TODOS" : busqueda) << "]" << endl;
        }

    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << "\n [!] ERROR DE BASE DE DATOS: " << e.what() << endl;
    }
}

void consultarInventario() {
    cout << "\n============================================\n";
    cout << "        CONSULTA DE INVENTARIO BALBU_TECH     \n";
    cout << "============================================\n";

    try {
        cout << "Ingrese término de búsqueda (Código, Nombre o Categoría)\n";
        string busqueda = leerDatoSeguro("[Presione Enter para listar todo el inventario]: ");

        const size_t W_ID = 6, W_COD = 10, W_PROD = 25, W_CAT = 20, W_MARCA = 12,
                     W_STOCK = 6, W_MIN = 7, W_PRECIO = 9, W_EST = 10;
        const size_t ANCHO = W_ID + W_COD + W_PROD + W_CAT + W_MARCA + W_STOCK +
                             W_MIN + W_PRECIO + W_EST + 8 * 3;
        const string linea(ANCHO, '-');

        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("CODIGO", W_COD) << " | "
             << tablaCelda("PRODUCTO", W_PROD) << " | "
             << tablaCelda("CATEGORIA", W_CAT) << " | "
             << tablaCelda("MARCA", W_MARCA) << " | "
             << tablaCelda("STOCK", W_STOCK) << " | "
             << tablaCelda("MINIMO", W_MIN) << " | "
             << tablaCelda("PRECIO", W_PRECIO) << " | "
             << tablaCelda("ESTATUS", W_EST) << "\n"
             << linea << "\n";

        // (08/11/2026) Paginado de 10 en 10: el inventario completo no entra en
        // una pantalla y ademas traia todo de la base.
        int cont = mostrarPaginadoSP(
            "CALL SP_CONSULTAR_INVENTARIO_PAGINADO(?, ?, ?)",
            "CALL SP_CONTAR_INVENTARIO(?)",
            {busqueda},
            [=](sql::ResultSet *res) {
                char precio[24];
                snprintf(precio, sizeof(precio), "$%.0f", (double)res->getDouble("PRECIO"));
                string estatus;
                try { estatus = res->getString("ESTATUS_STOCK"); } catch (...) { estatus = "OK"; }
                const string &color = tablaColorEstado(estatus);
                cout << tablaCelda(to_string(res->getInt("ID_PRODUCTO")), W_ID) << " | "
                     << tablaCelda(res->getString("CODIGO"), W_COD) << " | "
                     << tablaCelda(res->getString("NOMBRE"), W_PROD) << " | "
                     << tablaCelda(res->getString("CATEGORIA"), W_CAT) << " | "
                     << tablaCelda(res->getString("MARCA"), W_MARCA) << " | "
                     << tablaCelda(to_string(res->getInt("STOCK_ACTUAL")), W_STOCK) << " | "
                     << tablaCelda(to_string(res->getInt("STOCK_MINIMO")), W_MIN) << " | "
                     << tablaCelda(precio, W_PRECIO) << " | "
                     << color << tablaCelda(estatus, W_EST) << RESET << "\n"
                     << linea << "\n";
            });

        if (cont == 0) {
            cout << "\n[!] No se encontraron registros en el inventario que coincidan con: \"" << busqueda << "\"\n";
        } else {
            cout << "\n[+] Total de filas: " << cont << "\n";
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << "\n [!] ERROR DE SISTEMA AL CONSULTAR INVENTARIO: " << e.what() << endl;
    }
}

void reporteStockCritico() {
    cout << "\n======================================================\n";
    cout << "        REPORTE DE STOCK CRÍTICO (BALBU_TECH)         \n";
    cout << "======================================================\n";
    cout << " Listando productos que están en o por debajo de su mínimo:\n\n";

    try {
        const size_t W_PROD = 30, W_STOCK = 10, W_MIN = 10, W_FALTA = 9;
        const size_t ANCHO = W_PROD + W_STOCK + W_MIN + W_FALTA + 3 * 3;
        const string linea(ANCHO, '-');

        cout << tablaCelda("PRODUCTO", W_PROD) << " | "
             << tablaCelda("STOCK ACT.", W_STOCK) << " | "
             << tablaCelda("STOCK MIN.", W_MIN) << " | "
             << tablaCelda("FALTANTE", W_FALTA) << "\n"
             << linea << "\n";

        // (08/11/2026) Paginado de 10 en 10.
        const int encontrados = mostrarPaginadoSP(
            "CALL SP_REPORTE_STOCK_CRITICO_PAGINADO(?, ?)",
            "CALL SP_CONTAR_STOCK_CRITICO()",
            {},
            [=](sql::ResultSet *res) {
                cout << tablaCelda(res->getString("NOMBRE"), W_PROD) << " | "
                     << tablaCelda(to_string(res->getInt("STOCK_ACTUAL")), W_STOCK) << " | "
                     << tablaCelda(to_string(res->getInt("STOCK_MINIMO")), W_MIN) << " | "
                     << tablaCelda(to_string(res->getInt("CANTIDAD_FALTANTE")), W_FALTA) << "\n"
                     << linea << "\n";
            });

        if (encontrados == 0) {
            cout << "\n [OK] No hay productos con stock critico en este momento." << endl;
        } else {
            cout << "\n [!] Alerta: " << encontrados << " producto(s) requieren reabastecimiento." << endl;
        }
    } catch (const CancelarOperacionException &e) {
        // (15/11/2026) Mismo caso que la lista de actualizar: 'xxx' en el
        // paginador de stock critico no era sql::SQLException y abortaba la app.
        cout << "\n[!] " << e.what() << endl;
    } catch (const sql::SQLException &e) {
        cout << "\n [!] ERROR DE BASE DE DATOS AL GENERAR REPORTE: " << e.what() << endl;
    }
}

// Submenú de productos: muestra el menú, lee la opción y llama a la acción.
// (Antes el menú solo se imprimía y volvía sin hacer nada.)
void ejecutarSubmenuProductos() {
    int opcion = 0;

    while (true) {
        vector<const OpcionProducto*> visibles = opcionesVisibles();
        imprimirMenuProductos(visibles);
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            break;
        }
        if (opcion < 1 || opcion > (int)visibles.size()) {
            cout << ROJO << "Opcion no valida." << RESET << endl;
            continue;
        }

        const OpcionProducto& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionProducto::Agregar:  registrarProducto(); break;
            case AccionProducto::Actualizar: actualizarProducto(); break;
            case AccionProducto::Estado:   cambiarEstadoProducto(); break;
            case AccionProducto::Buscar:   buscarProducto(); break;
            case AccionProducto::ConsultarInventario: consultarInventario(); break;
            case AccionProducto::ReporteStock: reporteStockCritico(); break;
            case AccionProducto::Volver:   return;
        }
        pausar();
    }
}

