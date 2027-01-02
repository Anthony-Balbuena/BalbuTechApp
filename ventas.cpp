#include <cctype>
#include <cmath>
#include <cstdio>
#include <functional>
#include <iostream>
#include <limits>
#include <memory>
#include <string>
#include <vector>
#include <cppconn/resultset.h>
#include <cppconn/statement.h>
#include "colores.h"
#include "database.h"
#include "dinero.h"
#include "seguridad.h"
#include "paginacion.h"
#include "caja.h"
#include "roles.h"
#include "sesion.h"
#include "tabla.h"
#include "web_export.h"
#include "credito_pos.h"
#include "credito_cobro.h"
#include "credito_cartera.h"
#include "credito_reglas.h"
#include "ventas.h"
#include "formulario.h"

using namespace std;

struct LineaCarrito {
    int idProducto = 0;
    string codigo;
    string nombre;
    double precio = 0.0;
    int cantidad = 0;
    double descuento = 0.0; // % manual, se conserva solo en el flujo fiado hasta T4
    int idPromocion = 0;
    string nombrePromocion;
    string tipoDescuentoPromocion;
    double valorDescuentoPromocion = 0.0;
    // (21/11/2026) Producto exento de ITBIS: la linea no suma impuesto. Es el
    // mismo flag que la base usa en SP_AGREGAR_DETALLE_VENTA, para que la vista
    // previa del carrito cuadre con lo que se guarda.
    bool exento = false;
};

namespace {

enum class AccionVenta {
    VentaRapida, VerVentaIVA, CancelarVenta, AnularPago, Devolucion,
    ReporteRango, CierreCaja, Ganancias, CobrarVenta, ReportePeriodo,
    GananciasPeriodo, Garantias, Historial, ExportarWeb, CobrarCuota, ReimprimirRecibo,
    ReversarAbono, CarteraCredito, EstadoCuentaCredito, CotizarCredito, AsignarFactura,
    FijarTopeCredito, ReglasCredito, Volver
};

struct OpcionVenta {
    const char* etiqueta;
    vector<const char*> permisos;   // vacio = siempre visible; si no, cualquiera alcanza

    AccionVenta accion;
};

// (22/10/2026) Menu por permisos: las acciones sobre una venta piden
// GESTIONAR_VENTAS y las de lectura/reportes CONSULTAR_REPORTES. Antes la lista
// era fija y despachaba por numero, asi que un rol con GESTIONAR_VENTAS pero sin
// CONSULTAR_REPORTES veia igual los reportes (y la exportacion web, que era el
// unico caso con chequeo adentro del switch).
// (23/10/2026) El historial de venta tiene permiso propio
// (CONSULTAR_HISTORIAL_VENTA) para que VENDEDOR lo vea sin CONSULTAR_REPORTES.
// (30/10/2026) Garantias dejo de colgar de GESTIONAR_VENTAS: ahora se abre con
// cualquiera de sus cuatro permisos (modulo 62). Por eso una opcion puede pedir
// una lista de permisos y alcanza con tener uno.
static const vector<OpcionVenta>& opcionesVentas() {
    static const vector<OpcionVenta> opciones = {
        {"Venta rapida (carrito)",       {"GESTIONAR_VENTAS"},   AccionVenta::VentaRapida},
        {"Ver venta con IVA",            {"GESTIONAR_VENTAS"},   AccionVenta::VerVentaIVA},
        {"Cancelar venta",               {"GESTIONAR_VENTAS"},   AccionVenta::CancelarVenta},
        {"Anular pago",                  {"GESTIONAR_VENTAS"},   AccionVenta::AnularPago},
        {"Devolucion de venta",          {"GESTIONAR_VENTAS"},   AccionVenta::Devolucion},
        {"Reporte por rango",            {"CONSULTAR_REPORTES"}, AccionVenta::ReporteRango},
        {"Resumen de ventas del dia",    {"GESTIONAR_VENTAS"},   AccionVenta::CierreCaja},
        {"Ganancias",                    {"CONSULTAR_REPORTES"}, AccionVenta::Ganancias},
        {"Cobrar venta",                 {"GESTIONAR_VENTAS"},   AccionVenta::CobrarVenta},
        {"Reporte por periodo",          {"CONSULTAR_REPORTES"}, AccionVenta::ReportePeriodo},
        {"Ganancias por periodo",        {"CONSULTAR_REPORTES"}, AccionVenta::GananciasPeriodo},
        {"Garantias",                    {"GARANTIAS_REGISTRAR", "GARANTIAS_RECLAMAR",
                                          "GARANTIAS_FINALIZAR", "GARANTIAS_CONSULTAR",
                                          "GARANTIAS_ASIGNAR", "GARANTIAS_AVANZAR"},
                                                               AccionVenta::Garantias},
        {"Historial de venta",           {"CONSULTAR_HISTORIAL_VENTA"}, AccionVenta::Historial},
        {"Exportar datos para la web",   {"CONSULTAR_REPORTES"}, AccionVenta::ExportarWeb},
        // (20/12/2026, T4b) Abonos de credito: cobrar, reimprimir y reversar (S12, S13, S22).
        // Van al final para no renumerar las opciones que ya existian.
        {"Cobrar cuota (credito)",       {"CREDITO_COBRAR"},     AccionVenta::CobrarCuota},
        {"Reimprimir recibo",            {"CREDITO_COBRAR", "CREDITO_VER"}, AccionVenta::ReimprimirRecibo},
        {"Reversar abono",               {"CREDITO_REVERSAR"},   AccionVenta::ReversarAbono},
        // (T5, S25) Consultas de cartera/estado de cuenta, solo lectura.
        {"Cartera de credito",            {"CREDITO_VER"},        AccionVenta::CarteraCredito},
        {"Estado de cuenta",              {"CREDITO_VER"},        AccionVenta::EstadoCuentaCredito},
        {"Cotizar financiamiento",       {"CREDITO_VENDER"},     AccionVenta::CotizarCredito},
        // Factura de un numero ya asignado (SP_ASIGNAR_FACTURA_VENTA, GESTIONAR_VENTAS).
        // Va antes de Volver: no renumera las opciones que ya existian.
        {"Asignar factura de venta",     {"GESTIONAR_VENTAS"},  AccionVenta::AsignarFactura},
        // (T2, topes-credito S5) Tope manual del cliente: ADMIN y GERENTE (CREDITO_POLITICAS).
        {"Fijar tope de credito del cliente", {"CREDITO_POLITICAS"}, AccionVenta::FijarTopeCredito},
        // (odd reglas-credito, T2 / S6) Politica y tabla de tasas: ADMIN y GERENTE (CREDITO_POLITICAS).
        {"Reglas de credito",            {"CREDITO_POLITICAS"}, AccionVenta::ReglasCredito},
        {"Volver al Menu Principal",     {},                    AccionVenta::Volver}
    };
    return opciones;
}

static bool puedeVerOpcion(const OpcionVenta& opcion) {
    if (opcion.permisos.empty()) return true;
    for (const char* permiso : opcion.permisos) {
        if (permiso != nullptr && permiso[0] != '\0' && tienePermiso(permiso)) return true;
    }
    return false;
}

static vector<const OpcionVenta*> opcionesVisibles() {
    vector<const OpcionVenta*> visibles;
    for (const OpcionVenta& opcion : opcionesVentas()) {
        if (puedeVerOpcion(opcion)) visibles.push_back(&opcion);
    }
    return visibles;
}

// Numera sobre lo visible: si un rol no tiene una accion, no queda hueco.
static void imprimirMenuVentas(const vector<const OpcionVenta*>& visibles) {
    cout << "\n=== MODULO DE VENTAS ===" << endl;
    int n = 0;
    for (const OpcionVenta* opcion : visibles) {
        cout << ++n << ". " << opcion->etiqueta << endl;
    }
    cout << "========================" << endl;
}

}  // namespace

static bool buscarPorId(int id, LineaCarrito &out) {
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_PRODUCTOS_FILTRADO(?, 'EXCLUIR')"));
        pstmt->setString(1, to_string(id));
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        bool ok = false;
        while (!ok && res->next()) {
            if (res->getInt("ID_PRODUCTO") == id && res->getString("ESTADO") == "ACTIVO") {
                out.idProducto = id;
                out.codigo = res->getString("CODIGO");
                out.nombre = res->getString("NOMBRE");
                out.precio = res->getDouble("PRECIO");
                out.exento = res->getInt("EXENTO_ITBIS") == 1;
                ok = true;
            }
        }
        drenarResultados(pstmt.get());
        return ok;
    } catch (const exception &) {
        return false;
    }
}

static bool buscarPorCodigo(const string &codigo, LineaCarrito &out) {
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_PRODUCTOS_FILTRADO(?, 'EXCLUIR')"));
        pstmt->setString(1, codigo);
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        bool ok = false;
        while (!ok && res->next()) {
            if (res->getString("CODIGO") == codigo && res->getString("ESTADO") == "ACTIVO") {
                out.idProducto = res->getInt("ID_PRODUCTO");
                out.codigo = codigo;
                out.nombre = res->getString("NOMBRE");
                out.precio = res->getDouble("PRECIO");
                out.exento = res->getInt("EXENTO_ITBIS") == 1;
                ok = true;
            }
        }
        drenarResultados(pstmt.get());
        return ok;
    } catch (const exception &) {
        return false;
    }
}

static int stockDe(int idProducto) {
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_INVENTARIO(?, 'EXCLUIR')"));
        pstmt->setString(1, to_string(idProducto));
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        int stock = 0;
        while (res->next()) {
            if (res->getInt("ID_PRODUCTO") == idProducto) {
                try { stock = res->getInt("STOCK_ACTUAL"); } catch (...) { stock = 0; }
                break;
            }
        }
        drenarResultados(pstmt.get());
        return stock;
    } catch (const exception &) {
        return 0;
    }
}

static bool resolverProducto(const string &entrada, LineaCarrito &out) {
    if (esNumerico(entrada)) {
        if (buscarPorId(stoi(entrada), out)) return true;
    }
    if (buscarPorCodigo(entrada, out)) return true;
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_PRODUCTOS_FILTRADO(?, 'EXCLUIR')"));
        pstmt->setString(1, entrada);
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        struct Cand { int id; string codigo; string nombre; double precio; bool exento; };
        vector<Cand> lista;
        while (res->next()) {
            Cand c;
            c.id = res->getInt("ID_PRODUCTO");
            c.codigo = res->getString("CODIGO");
            c.nombre = res->getString("NOMBRE");
            c.precio = res->getDouble("PRECIO");
            c.exento = res->getInt("EXENTO_ITBIS") == 1;
            lista.push_back(c);
        }
        drenarResultados(pstmt.get());
        if (lista.empty()) return false;
        if (lista.size() == 1) {
            out.idProducto = lista[0].id;
            out.codigo = lista[0].codigo;
            out.nombre = lista[0].nombre;
            out.precio = lista[0].precio;
            out.exento = lista[0].exento;
            return true;
        }
        cout << "\nCoincidencias:" << endl;
        for (auto &c : lista) {
            cout << c.id << " | " << c.codigo << " | " << c.nombre << " | $" << c.precio;
            if (c.exento) cout << " (EXENTO de ITBIS)";
            cout << endl;
        }
        int pick = (int)leerNumeroConIntentos("ID elegido: ", 1, 999999999);
        return buscarPorId(pick, out);
    } catch (const CancelarOperacionException &) {
        // (15/11/2026) 'xxx' lo muestra la pantalla que pidio el producto.
        throw;
    } catch (const exception &) {
        return false;
    }
}

static double tasaIVA() {
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "SELECT FN_TASA_ITBIS() AS TASA"));
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        double tasa = 18.0;
        if (res->next()) tasa = res->getDouble("TASA");
        drenarResultados(pstmt.get());
        return tasa > 0 ? tasa : 18.0;
    } catch (const exception &) {
        return 18.0;
    }
}

// (17/10/2026) Aviso de stock minimo: NO bloquea, solo avisa.
// cantPorDescontar = lo que falta descontar (pre-venta: lo del carrito;
// post-venta: 0 porque el descuento ya ocurrio).
static void avisoStockCritico(int idProducto, int cantPorDescontar) {
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_INVENTARIO(?, 'EXCLUIR')"));
        pstmt->setString(1, to_string(idProducto));
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        while (res->next()) {
            if (res->getInt("ID_PRODUCTO") != idProducto) continue;
            int stock = 0, minimo = 0;
            try { stock = res->getInt("STOCK_ACTUAL"); } catch (...) {}
            try { minimo = res->getInt("STOCK_MINIMO"); } catch (...) {}
            int quedan = stock - cantPorDescontar;
            if (quedan <= minimo) {
                string estado = (quedan <= 0) ? "AGOTADO" : "CRITICO";
                cout << AMARILLO << "[!] " << res->getString("NOMBRE")
                     << ": quedan " << quedan << " (minimo " << minimo
                     << ") - " << estado << ", considera reponer." << RESET << endl;
            }
            break;
        }
        drenarResultados(pstmt.get());
    } catch (const exception &) {
        // Sin poder consultar no molesta la venta.
    }
}

static double precioNetoUnitario(const LineaCarrito &l) {
    if (l.idPromocion > 0 && l.tipoDescuentoPromocion == "PORCENTAJE")
        return l.precio * (100.0 - l.valorDescuentoPromocion) / 100.0;
    if (l.idPromocion > 0 && l.tipoDescuentoPromocion == "MONTO")
        return l.precio - l.valorDescuentoPromocion;
    return l.precio * (100.0 - l.descuento) / 100.0;
}

static void mostrarCarrito(const vector<LineaCarrito> &carrito, double tasa) {
    cout << "\n--- CARRITO ---" << endl;
    double total = 0.0;
    for (size_t i = 0; i < carrito.size(); ++i) {
        auto &l = carrito[i];
        // (21/11/2026) La tasa es POR LINEA: un producto exento no suma ITBIS, que
        // es lo mismo que guarda SP_AGREGAR_DETALLE_VENTA. Antes se aplicaba una
        // sola tasa a todo el carrito y un exento mostraba un impuesto que la base
        // ya no cobra.
        const double tasaLinea = l.exento ? 0.0 : tasa;
        // Bruto con descuento; ITBIS redondeado por linea (igual que la base).
        double unitNeto = precioNetoUnitario(l);
        double neto = round(unitNeto * l.cantidad * 100.0) / 100.0;
        double parcial = neto + round(neto * tasaLinea) / 100.0;
        double unitIVA = round(unitNeto * (100.0 + tasaLinea) * 100.0) / 10000.0;
        total += parcial;
        cout << (i + 1) << ". " << l.nombre << " x" << l.cantidad;
        if (l.idPromocion > 0) cout << " | Promo: " << l.nombrePromocion;
        else if (l.descuento > 0) cout << " -" << l.descuento << "%";
        cout << " | $" << unitIVA << (l.exento ? " EXENTO de ITBIS" : " con ITBIS")
             << " | total $" << parcial << endl;
    }
    cout << "Total a pagar: $" << total << endl;
}

struct CierreVenta {
    int idVenta = 0;
    int idEmpleado = 0;
    double subtotal = 0.0;
    double bruto = 0.0;
};

static void mostrarFactura(int idVenta);

static void pagarVenta(const CierreVenta &c) {
    if (c.idVenta <= 0) return;
    try {
        std::unique_ptr<sql::PreparedStatement> pl(globalCon->prepareStatement(
            "CALL SP_LISTAR_METODOS_PAGO()"));
        std::unique_ptr<sql::ResultSet> rl(pl->executeQuery());
        cout << "\n--- METODOS DE PAGO ---" << endl;
        vector<int> metodos;
        while (rl->next()) {
            metodos.push_back(rl->getInt("ID_METODO_PAGO"));
            cout << metodos.back() << " | " << rl->getString("NOMBRE") << endl;
        }
        if (metodos.empty()) cout << "Sin metodos registrados." << endl;
        drenarResultados(pl.get());
        if (metodos.empty()) return;

        int idMetodo;
        for (;;) {
            double entrada = leerNumeroConIntentos("ID metodo: ", 1, 999999999);
            idMetodo = static_cast<int>(entrada);
            bool existe = false;
            for (int metodo : metodos) if (entrada == metodo) existe = true;
            if (existe) break;
            cout << "Seleccione un metodo de la lista." << endl;
        }
        // (11/10/2026) Se cobra el BRUTO; los triggers ya comparan contra el bruto.
        cout << "Total a pagar = $" << c.bruto << endl;
        double recibido = leerNumeroConIntentos("Monto recibido (Enter = " + dinero(c.bruto) + "): ", c.bruto, 999999999, &c.bruto);
        if (recibido != c.bruto) cout << "Monto recibido: $" << recibido << endl;
        const string identidadPago = to_string(c.idVenta) + ":" + to_string(idMetodo) + ":" +
                                     dinero(c.bruto) + ":" + to_string(c.idEmpleado) + ":" + dinero(recibido);
        const string claveIdempotencia = obtenerClaveIdempotencia(identidadPago);
        std::unique_ptr<sql::PreparedStatement> pp(globalCon->prepareStatement(
            "CALL 24_SP_REGISTRAR_PAGO(?, ?, ?, ?, ?, ?)"));
        pp->setInt(1, c.idVenta);
        pp->setInt(2, idMetodo);
        pp->setDouble(3, c.bruto);
        pp->setInt(4, c.idEmpleado);
        pp->setDouble(5, recibido);
        pp->setString(6, claveIdempotencia);
        string msg = Recogermensaje(pp.get());
        drenarResultados(pp.get());
        if (msg.empty() || msg.rfind("Error DB:", 0) == 0 || msg.rfind("ERROR:", 0) == 0) {
            cout << ROJO << msg << RESET << endl;
            if (msg.empty()) cout << "[!] No se confirmo el resultado; el reintento conservara la misma clave." << endl;
        } else {
            cout << VERDE << msg << RESET << endl;
            if (!confirmarClaveIdempotencia(identidadPago))
                cout << "[!] Pago registrado; no se pudo limpiar el intento pendiente. "
                        "El reintento conservara la misma clave." << endl;
        }

        std::unique_ptr<sql::PreparedStatement> pe(globalCon->prepareStatement(
            "CALL SP_VENTA_ESTADO(?)"));
        pe->setInt(1, c.idVenta);
        std::unique_ptr<sql::ResultSet> re(pe->executeQuery());
        if (re->next()) cout << "Estado final: " << re->getString("ESTADO") << endl;
        drenarResultados(pe.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "Pago fallido: " << e.what() << RESET << endl;
    }
}

// ---------------------------------------------------------------------------
// Guard de transaccion para el cierre de venta (15/11/2026)
// ---------------------------------------------------------------------------
// Abre una transaccion en la conexion global y la revierte al salir del scope
// si nadie confirmo. Es RAII a proposito: el riesgo real de meter transacciones
// donde hoy no habia ninguna es que un camino de error se olvide del rollback y
// la conexion quede en transaccion. Con el destructor no hay como olvidarse:
// vale para return, para continue y para una excepcion.
class TransaccionVenta {
    bool viva = false;
public:
    TransaccionVenta() {
        try {
            globalCon->setAutoCommit(false);
            viva = true;
        } catch (...) {
            viva = false;
        }
    }
    bool activa() const { return viva; }
    void confirmar() {
        if (!viva) return;
        globalCon->commit();
        globalCon->setAutoCommit(true);
        viva = false;
    }
    bool revertir() {
        if (!viva) return false;
        // Solo se marca terminada si el ROLLBACK y el autocommit funcionaron;
        // si no, el destructor vuelve a intentarlo y la conexion no queda
        // con una transaccion abierta.
        try {
            globalCon->rollback();
            globalCon->setAutoCommit(true);
        } catch (...) {
            return false;
        }
        viva = false;
        return true;
    }
    ~TransaccionVenta() {
        if (!viva) return;
        try {
            globalCon->rollback();
            globalCon->setAutoCommit(true);
        } catch (...) {
            // En el destructor no se propaga: si el rollback falla, el problema
            // reaparece en la proxima operacion sobre la conexion.
        }
    }
    TransaccionVenta(const TransaccionVenta &) = delete;
    TransaccionVenta &operator=(const TransaccionVenta &) = delete;
};

// (15/11/2026) CIERRE ATOMICO. Antes no habia transaccion: la cabecera y cada
// linea se commitaban solas, asi que una caida en el medio (crash, red, alguien
// cierra la terminal) dejaba un carrito a medias con el stock ya descontado, y
// nada lo detectaba. Ahora la cabecera, TODAS las lineas y el descuento de stock
// van en una sola transaccion: o queda la venta completa, o no queda nada.
//
// El descuento lo hace TR_AUDITORIA_MOVIMIENTO_VENTA, que corre dentro de la
// MISMA transaccion, asi que el rollback tambien devuelve el stock. Por eso ya
// no hace falta compensar con SP_CANCELAR_VENTA cuando una linea falla: la
// compensacion a mano era justamente lo que no cubria la caida.
//
// No elimina el EN_PROCESO: el pago sigue siendo un paso aparte
// (24_SP_REGISTRAR_PAGO). Lo que garantiza es que el carrito sea todo o nada.
//
// (16/12/2026, credito C3-B) Dos parametros opcionales para la venta fiada:
//   idClienteFijo     el cliente ya elegido (no se vuelve a pedir; un solo
//                     intento);
//   antesDeConfirmar  corre DENTRO de la transaccion, despues de las lineas y
//                     antes del commit (inicial + contrato). Si devuelve false
//                     se revierte todo, igual que una linea que falla.
// Sin ellos, la venta de contado se comporta exactamente como antes.
// Mensajes propios del SP (modulos/21-VENTAS.sql:683,689,696,700,
// 706,712,724,733,740,746,757,761); no aceptar errores arbitrarios.
static string validacionDetalle(const string &error) {
    static const char *mensajes[] = {
        "ERROR: STOCK INSUFICIENTE, INTENTE DE NUEVO.",
        "ERROR: LA VENTA NO EXISTE.",
        "ERROR: EL EMPLEADO NO EXISTE.",
        "ERROR: EL EMPLEADO NO COINCIDE CON EL DE LA VENTA.",
        "ERROR: LA CANTIDAD DEBE SER MAYOR A CERO.",
        "ERROR: EL DESCUENTO DEBE ESTAR ENTRE 0 Y 100.",
        "ERROR: EL PRODUCTO NO EXISTE.",
        "ERROR: ESE PRODUCTO ES UN REPUESTO DE GARANTIA Y NO SE VENDE.",
        "ERROR: STOCK INSUFICIENTE.",
        "ERROR: EL PRODUCTO YA ESTA EN ESTA VENTA.",
        "ERROR: FALTA LA TASA ITBIS EN CONFIGURACION.",
        "ERROR: LA TASA ITBIS DEBE SER UN NUMERO MAYOR A CERO.",
        "ERROR: LA PROMOCION NO EXISTE.",
        "ERROR: LA PROMOCION NO ESTA ACTIVA.",
        "ERROR: LA PROMOCION NO ESTA VIGENTE HOY.",
        "ERROR: LA PROMOCION NO APLICA A ESTE PRODUCTO.",
        "ERROR: EL DESCUENTO DE LA PROMOCION SUPERA EL PRECIO DEL PRODUCTO."
    };
    for (const char *mensaje : mensajes)
        if (error == string("Error DB: ") + mensaje) return mensaje;
    return "";
}

static bool asignarPromocion(LineaCarrito &linea, bool fiado = false);

static bool corregirLinea(vector<LineaCarrito> &carrito, size_t indice, const string &mensaje, bool fiado) {
    LineaCarrito &l = carrito[indice];
    cout << "Linea con problema: " << l.nombre << " x" << l.cantidad
         << (l.idPromocion > 0 ? " (promo #" + to_string(l.idPromocion) + ")" : " (descuento " + to_string(l.descuento) + "%): ")
         << mensaje << endl;
    const bool conPromo = l.idPromocion > 0;
    string opcion = leerDatoSeguro(conPromo
        ? "Corregir cantidad (c), elegir otra promo (p), quitar la linea (q) o Enter para volver: "
        : "Corregir cantidad (c), quitar la linea (q) o Enter para volver: ");
    if (opcion == "q" || opcion == "Q") {
        carrito.erase(carrito.begin() + indice);
        return true;
    }
    if (opcion == "c" || opcion == "C") {
        double uno = 1;
        int cantidad = (int)leerNumeroConIntentos("Cantidad (1): ", 1, 999999999, &uno);
        int stock = stockDe(l.idProducto);
        if (cantidad > stock) {
            cout << ROJO << "Stock insuficiente. Hay " << stock << "." << RESET << endl;
            return false;
        }
        l.cantidad = cantidad;
        return true;
    }
    if ((opcion == "p" || opcion == "P") && conPromo) return asignarPromocion(l, fiado);
    return false;
}

static CierreVenta cerrarVenta(vector<LineaCarrito> &carrito, int idClienteFijo = 0,
                               const function<bool(int idVenta)> &antesDeConfirmar = nullptr,
                               bool *corregida = nullptr) {
    CierreVenta out;
    if (carrito.empty()) return out;
    int idEmp = sesionActual.idEmpleado, idCli = 0, idVenta = 0;
    if (idEmp <= 0) {
        cout << ROJO << "La sesión no tiene un empleado asociado." << RESET << endl;
        return out;
    }
    try {
        bool iniciada = false;
        const int intentos = idClienteFijo > 0 ? 1 : MAX_INTENTOS;
        for (int intento = 1; intento <= intentos && !iniciada; ++intento) {
            // El ID se pide ANTES de abrir la transaccion: no se espera teclado
            // con una transaccion abierta.
            string cliStr = idClienteFijo > 0 ? to_string(idClienteFijo) : leerDatoSeguro("ID cliente: ");
            if (!esNumerico(cliStr)) {
                cout << ROJO << "ID cliente invalido (intento " << intento << " de " << MAX_INTENTOS << ")." << RESET << endl;
                continue;
            }
            idCli = stoi(cliStr);

            // Cada intento es su propia transaccion. Si algo falla aca, el guard
            // la revierte y la cabecera de ese intento no queda.
            TransaccionVenta tx;
            if (!tx.activa()) {
                cout << ROJO << "No se pudo abrir la transacción del cierre." << RESET << endl;
                return out;
            }
            try {
                std::unique_ptr<sql::Statement> stmt(globalCon->createStatement());
                stmt->execute("CALL 21_SP_INICIAR_VENTA(" + to_string(idEmp) + ", " + to_string(idCli) + ", @nv)");
                {
                    // La llamada deja el MENSAJE como result-set pendiente: hay que
                    // consumirlo antes de pedir @nv o cae "Commands out of sync".
                    std::unique_ptr<sql::ResultSet> r0(stmt->getResultSet());
                    if (r0) { while (r0->next()) {} }
                }
                drenarResultados(stmt.get());
                std::unique_ptr<sql::Statement> stmt2(globalCon->createStatement());
                std::unique_ptr<sql::ResultSet> resId(stmt2->executeQuery("SELECT @nv AS IDV"));
                idVenta = 0;
                if (resId->next()) {
                    try { idVenta = resId->getInt("IDV"); } catch (...) { idVenta = 0; }
                }
                drenarResultados(stmt2.get());
                if (idVenta <= 0) {
                    cout << ROJO << "No se pudo iniciar la venta (intento " << intento << " de " << MAX_INTENTOS << ")." << RESET << endl;
                    continue;   // el guard revierte la cabecera de este intento
                }
            } catch (const CancelarOperacionException &) {
                throw;
            } catch (const exception &e) {
                idVenta = 0;
                cout << ROJO << e.what() << " (intento " << intento << " de " << MAX_INTENTOS << ")." << RESET << endl;
                continue;   // idem: la cabecera de este intento no queda
            }

            // Las lineas van en la MISMA transaccion que la cabecera.
            bool lineaFallo = false;
            size_t indiceFallo = 0;
            string mensajeFallo;
            for (auto &l : carrito) {
                try {
                    const bool conPromo = l.idPromocion > 0;
                    std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
                        conPromo ? "CALL SP_AGREGAR_DETALLE_VENTA_PROMO(?, ?, ?, ?, ?)"
                                 : "CALL SP_AGREGAR_DETALLE_VENTA(?, ?, ?, ?, ?)"));
                    pstmt->setInt(1, idVenta);
                    pstmt->setInt(2, l.idProducto);
                    pstmt->setInt(3, l.cantidad);
                    pstmt->setInt(4, idEmp);
                    if (conPromo) pstmt->setInt(5, l.idPromocion);
                    else pstmt->setDouble(5, l.descuento);
                    string rLinea = Recogermensaje(pstmt.get());
                    drenarResultados(pstmt.get());
                    if (rLinea.rfind("Error DB:", 0) == 0) throw runtime_error(rLinea);
                } catch (const exception &e) {
                    cout << ROJO << "Linea " << l.nombre << " fallo: " << e.what() << RESET << endl;
                    mensajeFallo = validacionDetalle(e.what());
                    indiceFallo = &l - carrito.data();
                    lineaFallo = true;
                    break;
                }
            }
            if (lineaFallo) {
                // El guard revierte al volver: cabecera, lineas ya cargadas y su
                // descuento de stock desaparecen juntos. No queda nada a medias.
                cout << "No se registró nada: la venta #" << idVenta
                     << " se revirtió completa (el stock volvió solo)." << endl;
                if (!mensajeFallo.empty() && tx.revertir()) {
                    bool cambio = corregirLinea(carrito, indiceFallo, mensajeFallo, idClienteFijo > 0);
                    if (corregida) *corregida = cambio;
                }
                return out;
            }

            if (antesDeConfirmar && !antesDeConfirmar(idVenta)) {
                cout << "No se registró nada: la venta #" << idVenta
                     << " se revirtió completa (el stock volvió solo)." << endl;
                return out;
            }

            tx.confirmar();   // cabecera + lineas + stock, de un solo golpe
            iniciada = true;
        }
        if (!iniciada) {
            cout << ROJO << "Venta no iniciada. El carrito se mantiene: volve a elegir Cerrar." << RESET << endl;
            return out;
        }
        cout << VERDE << "Venta #" << idVenta << " iniciada." << RESET << endl;

        // Aviso con el stock real ya descontado (lo pedido: alerta al vender).
        for (auto &l : carrito) avisoStockCritico(l.idProducto, 0);

        std::unique_ptr<sql::PreparedStatement> pv(globalCon->prepareStatement(
            "CALL SP_VENTA_ENCABEZADO(?)"));
        pv->setInt(1, idVenta);
        std::unique_ptr<sql::ResultSet> res(pv->executeQuery());
        if (res->next()) {
            out.idVenta = idVenta;
            out.idEmpleado = idEmp;
            out.subtotal = res->getDouble("SUBTOTAL");
            out.bruto = res->getDouble("TOTAL_CON_IVA");
        }
        drenarResultados(pv.get());
        if (out.idVenta > 0) {
            cout << "\n=========== BALBUTECH ===========" << endl;
            cout << "--- FACTURA #" << idVenta << " ---" << endl;
            mostrarFactura(idVenta);
        }
        return out;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "Error al cerrar la venta: " << e.what() << RESET << endl;
    }
    return out;
}

static void listarProductosParaVenta(double tasa) {
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_INVENTARIO('', 'EXCLUIR')"));
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        // (08/11/2026) tablaCelda: printf cuenta bytes y un nombre con acento
        // o simbolo (Core™) corria las columnas de la derecha.
        const size_t W_ID = 5, W_COD = 10, W_NOM = 25, W_PRE = 10, W_STK = 6, W_EST = 10;
        const size_t ANCHO = W_ID + W_COD + W_NOM + W_PRE + W_STK + W_EST + 5 * 3;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("CODIGO", W_COD) << " | "
             << tablaCelda("NOMBRE", W_NOM) << " | "
             << tablaCelda("P+IVA", W_PRE) << " | "
             << tablaCelda("STOCK", W_STK) << " | "
             << tablaCelda("ESTATUS", W_EST) << "\n"
             << tablaLinea(ANCHO) << "\n";
        bool hay = false;
        while (res->next()) {
            hay = true;
            int stock = 0;
            try { stock = res->getInt("STOCK_ACTUAL"); } catch (...) { stock = 0; }
            string estatus = "OK";
            try { estatus = res->getString("ESTATUS_STOCK"); } catch (...) {}
            // (21/11/2026) Un producto exento se lista sin recargo: su precio de
            // venta ya es lo que paga el cliente.
            bool exento = false;
            try { exento = res->getInt("EXENTO_ITBIS") == 1; } catch (...) {}
            const double tasaLinea = exento ? 0.0 : tasa;
            double conIVA = round((double)res->getDouble("PRECIO") * (100.0 + tasaLinea)) / 100.0;
            char precio[24];
            snprintf(precio, sizeof(precio), "%.2f", conIVA);
            cout << tablaCelda(to_string(res->getInt("ID_PRODUCTO")), W_ID) << " | "
                 << tablaCelda(res->getString("CODIGO"), W_COD) << " | "
                 << tablaCelda(res->getString("NOMBRE"), W_NOM) << " | "
                 << tablaCelda(precio, W_PRE) << " | "
                 << tablaCelda(to_string(stock), W_STK) << " | ";
            const string &c = (estatus == "AGOTADO" || estatus == "CR\u00cdTICO") ? ROJO
                              : (estatus == "STOCK BAJO") ? AMARILLO : VERDE;
            cout << c << tablaCelda(estatus, W_EST) << RESET << endl;
        }
        if (!hay) cout << "[!] Sin productos activos." << endl;
        drenarResultados(pstmt.get());
    } catch (const exception &) {
        cout << ROJO << "No se pudo listar productos." << RESET << endl;
    }
}

static bool armarCarrito(vector<LineaCarrito> &carrito, double tasa, bool cancelarTodo) {
    listarProductosParaVenta(tasa);
    cout << "Codigo de barra, ID o nombre. Vacio para cerrar." << endl;
    while (true) {
        try {
        string entrada;
        try {
            entrada = leerDatoSeguro("Producto: ");
        } catch (const CancelarOperacionException &e) {
            cout << "\n[!] " << e.what() << endl;
            if (cancelarTodo) return false;
            break;
        }
        if (entrada.empty()) break;
        LineaCarrito prod;
        if (!resolverProducto(entrada, prod)) {
            cout << ROJO << "Sin coincidencia." << RESET << endl;
            continue;
        }
        double dUno = 1;
        int cant = (int)leerNumeroConIntentos("Cantidad (1): ", 1, 999999999, &dUno);
        // El descuento manual se reemplaza por la eleccion explicita de promociones en el carrito.
        int enCarrito = 0;
        for (auto &l : carrito) {
            if (l.idProducto == prod.idProducto) enCarrito = l.cantidad;
        }
        int stock = stockDe(prod.idProducto);
        if (cant + enCarrito > stock) {
            cout << ROJO << "Stock insuficiente. Hay " << stock << "." << RESET << endl;
            continue;
        }
        bool existe = false;
        for (auto &l : carrito) {
            if (l.idProducto == prod.idProducto) {
                l.cantidad += cant;
                existe = true;
                break;
            }
        }
        if (!existe) {
            prod.cantidad = cant;
            carrito.push_back(prod);
        }
        mostrarCarrito(carrito, tasa);
        // Aviso post-agregado: cuánto quedaría si se cierra la venta ahora.
        int totalEnCarrito = 0;
        for (auto &l : carrito) {
            if (l.idProducto == prod.idProducto) totalEnCarrito = l.cantidad;
        }
        avisoStockCritico(prod.idProducto, totalEnCarrito);
        } catch (const CancelarOperacionException &e) {
            cout << "\n[!] " << e.what() << endl;
            if (cancelarTodo) return false;
            break;
        }
    }
    if (!carrito.empty()) mostrarCarrito(carrito, tasa);
    else cout << "Carrito vacio." << endl;
    if (carrito.empty()) return false;
    return true;
}

static vector<LineaFiado> lineasCredito(const vector<LineaCarrito> &carrito, double tasa) {
    vector<LineaFiado> lineas;
    for (const auto &l : carrito) {
        // El mismo redondeo de la vista y del cierre de venta existente.
        const double tasaLinea = l.exento ? 0.0 : tasa;
        const Centavos neto = llround(precioNetoUnitario(l) * l.cantidad * 100.0);
        const Centavos itbis = llround((double)neto * tasaLinea / 100.0);
        lineas.push_back({l.idProducto, l.nombre, neto + itbis, l.idPromocion});
    }
    return lineas;
}

struct PromocionVentaUI {
    int id = 0;
    string nombre, tipo, alcance;
    double valor = 0.0;
};

static bool asignarPromocion(LineaCarrito &linea, bool fiado) {
    vector<PromocionVentaUI> promociones;
    try {
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            fiado ? "CALL 45_SP_LISTAR_PROMOS_FIADO_PRODUCTO(?)"
                  : "CALL 45_SP_LISTAR_PROMOS_VENTA_PRODUCTO(?)"));
        pstmt->setInt(1, linea.idProducto);
        std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
        while (res->next()) {
            PromocionVentaUI p;
            p.id = res->getInt("ID_PROMOCION");
            p.nombre = res->getString("NOMBRE");
            p.tipo = res->getString("TIPO_DESCUENTO");
            p.valor = res->getDouble("VALOR_DESCUENTO");
            p.alcance = res->getString("ALCANCE");
            promociones.push_back(p);
        }
        drenarResultados(pstmt.get());
    } catch (const exception &e) {
        cout << ROJO << "No se pudieron listar las promociones: " << e.what() << RESET << endl;
        return false;
    }
    cout << "Promociones para " << linea.nombre << ":" << endl;
    cout << "0. Sin promocion" << (linea.idPromocion == 0 ? " [actual]" : "") << endl;
    for (size_t i = 0; i < promociones.size(); ++i) {
        const auto &p = promociones[i];
        cout << i + 1 << ". #" << p.id << " " << p.nombre << " (" << p.alcance << "): ";
        if (p.tipo == "PORCENTAJE") cout << p.valor << "%";
        else if (p.tipo == "MONTO") cout << "RD$" << p.valor << " por unidad";
        else cout << "sin descuento";
        if (linea.idPromocion == p.id) cout << " [actual]";
        cout << endl;
    }
    if (promociones.empty()) cout << "No hay promociones vigentes aplicables." << endl;
    int opcionActual = 0;
    for (size_t i = 0; i < promociones.size(); ++i)
        if (promociones[i].id == linea.idPromocion) opcionActual = static_cast<int>(i + 1);
    const double opcionPorDefecto = opcionActual;
    const int opcion = static_cast<int>(leerNumeroConIntentos(
        "Numero de promo (Enter = conservar actual): ", 0, static_cast<double>(promociones.size()),
        &opcionPorDefecto));
    if (opcion == 0) {
        linea.idPromocion = 0;
        linea.nombrePromocion.clear();
        linea.tipoDescuentoPromocion.clear();
        linea.valorDescuentoPromocion = 0.0;
        return true;
    }
    if (opcion < 1 || static_cast<size_t>(opcion) > promociones.size()) return false;
    const auto &p = promociones[static_cast<size_t>(opcion - 1)];
    linea.idPromocion = p.id;
    linea.nombrePromocion = p.nombre;
    linea.tipoDescuentoPromocion = p.tipo;
    linea.valorDescuentoPromocion = p.valor;
    linea.descuento = 0.0;
    return true;
}

static void ventaRapida() {
    cout << "\n--- VENTA RAPIDA ---" << endl;
    if (!hayTurnoAbierto()) {
        cout << ROJO << "No hay un turno de caja abierto: abra la caja antes de vender (Caja > Abrir caja)." << RESET << endl;
        return;
    }
    double tasa = tasaIVA();
    vector<LineaCarrito> carrito;
    if (!armarCarrito(carrito, tasa, false)) return;
    while (true) {
        double dNingunoQ2 = -1;
        int qid = (int)leerNumeroConIntentos("Quitar algo? (ID producto, Enter = no): ", 1, 999999999, &dNingunoQ2);
        if (qid >= 0) {
            size_t antes = carrito.size();
            for (auto it = carrito.begin(); it != carrito.end(); ) {
                if (it->idProducto == qid) it = carrito.erase(it);
                else ++it;
            }
            if (carrito.size() == antes) cout << ROJO << "Ese ID no esta en el carrito." << RESET << endl;
            if (carrito.empty()) { cout << "Carrito vacio." << endl; return; }
            mostrarCarrito(carrito, tasa);
        }
        while (true) {
            const double continuar = -1;
            const int indicePromo = static_cast<int>(leerNumeroConIntentos(
                "Promo: numero de linea (Enter = continuar): ", 1, static_cast<double>(carrito.size()), &continuar));
            if (indicePromo < 0) break;
            if (!asignarPromocion(carrito[static_cast<size_t>(indicePromo - 1)])) {
                cout << ROJO << "Venta cancelada: no se pudo validar la promocion seleccionada." << RESET << endl;
                return;
            }
            mostrarCarrito(carrito, tasa);
        }
        string cerrar = leerDatoSeguro("Cerrar venta? (s/n): ");
        if (cerrar != "s" && cerrar != "S") {
            cout << "Venta no guardada." << endl;
            return;
        }
        CierreVenta c = cerrarVenta(carrito);
        if (c.idVenta <= 0) {
            if (carrito.empty()) { cout << "Carrito vacio." << endl; return; }
            continue;
        }
        string pagar = leerDatoSeguro("Pagar ahora? (s/n): ");
        if (pagar == "s" || pagar == "S") pagarVenta(c);
        else cout << "Queda EN_PROCESO para cobrar despues." << endl;
        return;
    }
}

static void cotizarFinanciamientoUI() {
    cout << "\n--- COTIZAR FINANCIAMIENTO ---" << endl;
    if (!hayTurnoAbierto()) {
        cout << ROJO << "No hay un turno de caja abierto: abra la caja antes de vender (Caja > Abrir caja)." << RESET << endl;
        return;
    }
    int cliente = 0;
    if (!seleccionarClienteCredito(cliente)) return;
    double tasa = tasaIVA();
    vector<LineaCarrito> carrito;
    if (!armarCarrito(carrito, tasa, true)) return;
    try {
        while (true) {
            double ninguno = -1;
            int id = (int)leerNumeroConIntentos("Quitar algo? (ID producto, Enter = no): ", 1, 999999999, &ninguno);
            if (id < 0) break;
            bool encontrado = false;
            for (auto it = carrito.begin(); it != carrito.end();) {
                if (it->idProducto == id) { it = carrito.erase(it); encontrado = true; }
                else ++it;
            }
            if (!encontrado) cout << ROJO << "Ese ID no esta en el carrito." << RESET << endl;
            if (carrito.empty()) { cout << "Carrito vacio." << endl; return; }
            mostrarCarrito(carrito, tasa);
        }
        while (true) {
            while (true) {
                const double continuar = -1;
                const int indicePromo = static_cast<int>(leerNumeroConIntentos(
                    "Promo: numero de linea (Enter = continuar): ", 1, static_cast<double>(carrito.size()), &continuar));
                if (indicePromo < 0) break;
                if (!asignarPromocion(carrito[static_cast<size_t>(indicePromo - 1)], true)) {
                    cout << ROJO << "Venta cancelada: no se pudo validar la promocion seleccionada." << RESET << endl;
                    return;
                }
                mostrarCarrito(carrito, tasa);
            }
            PlanFiado plan;
            if (!cotizarFinanciamiento(lineasCredito(carrito, tasa), cliente, plan)) return;
            bool corregida = false;
            CierreVenta c = cerrarVenta(carrito, plan.idCliente, [&](int idVenta) {
                return registrarFiado(idVenta, sesionActual.idEmpleado, plan);
            }, &corregida);
            if (c.idVenta > 0) { confirmarFiado(c.idVenta, plan); return; }
            if (!corregida) return;
            if (carrito.empty()) { cout << "Carrito vacio." << endl; return; }
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    }
}

static void mostrarFactura(int idVenta) {
    try {
        std::unique_ptr<sql::PreparedStatement> ph(globalCon->prepareStatement(
            "CALL SP_VENTA_ENCABEZADO(?)"));
        ph->setInt(1, idVenta);
        std::unique_ptr<sql::ResultSet> rh(ph->executeQuery());
        if (!rh->next()) {
            cout << ROJO << "No existe esa venta." << RESET << endl;
            drenarResultados(ph.get());
            return;
        }
        int vId = rh->getInt("ID_VENTA");
        string vCli = rh->getString("CLIENTE");
        string vFecha = rh->getString("FECHA");
        string vEstado = rh->getString("ESTADO");
        double vSub = rh->getDouble("SUBTOTAL");
        double vItbis = rh->getDouble("ITBIS");
        double vTotal = rh->getDouble("TOTAL_CON_IVA");
        drenarResultados(ph.get());

        cout << "\nID: " << vId << " | Cliente: " << vCli
             << " | Fecha: " << vFecha << " | Estado: "
             << tablaColorEstado(vEstado) << vEstado << RESET << "\n";

        std::unique_ptr<sql::PreparedStatement> pl(globalCon->prepareStatement(
            "CALL SP_VENTA_LINEAS(?)"));
        pl->setInt(1, idVenta);
        std::unique_ptr<sql::ResultSet> rl(pl->executeQuery());
        const size_t W_PROD = 25, W_CANT = 4, W_PUNIT = 10, W_DESC = 8,
                     W_ITBIS = 10, W_SUB = 10, W_TOT = 10;
        const size_t ANCHO = W_PROD + W_CANT + W_PUNIT + W_DESC + W_ITBIS +
                             W_SUB + W_TOT + 6 * 3;
        cout << "\n"
             << tablaCelda("Nombre del producto", W_PROD) << " | "
             << tablaCelda("Cant", W_CANT) << " | "
             << tablaCelda("P.UNIT", W_PUNIT) << " | "
             << tablaCelda("DESC", W_DESC) << " | "
             << tablaCelda("ITBIS", W_ITBIS) << " | "
             << tablaCelda("Subtotal", W_SUB) << " | "
             << tablaCelda("Total", W_TOT) << "\n"
             << tablaLinea(ANCHO) << "\n";
        while (rl->next()) {
            double pct = rl->getDouble("PORCENTAJE_DESCUENTO");
            string descCol = "-";
            if (pct > 0) {
                char porcentaje[16];
                snprintf(porcentaje, sizeof(porcentaje), "-%.4g%%", pct);
                descCol = porcentaje;
            } else {
                Centavos descuento = 0;
                if (parsearDecimal(rl->getString("DESCUENTO_UNITARIO"), 2, descuento) && descuento > 0)
                    descCol = formatearMonto(descuento);
            }
            char pUnit[24], itbis[24], sub[24], tot[24];
            snprintf(pUnit, sizeof(pUnit), "%.2f", (double)rl->getDouble("PRECIO_UNITARIO"));
            snprintf(itbis, sizeof(itbis), "%.2f", (double)rl->getDouble("MONTO_ITBIS"));
            snprintf(sub, sizeof(sub), "%.2f", (double)rl->getDouble("SUBTOTAL"));
            snprintf(tot, sizeof(tot), "%.2f", (double)rl->getDouble("TOTAL_LINEA"));
            cout << tablaCelda(rl->getString("NOMBRE"), W_PROD) << " | "
                 << tablaCelda(to_string(rl->getInt("CANTIDAD")), W_CANT) << " | "
                 << tablaCelda(pUnit, W_PUNIT) << " | "
                 << tablaCelda(descCol, W_DESC) << " | "
                 << tablaCelda(itbis, W_ITBIS) << " | "
                 << tablaCelda(sub, W_SUB) << " | "
                 << tablaCelda(tot, W_TOT) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }
        drenarResultados(pl.get());

        char vItbisStr[24], vSubStr[24], vTotStr[24];
        snprintf(vItbisStr, sizeof(vItbisStr), "%.2f", vItbis);
        snprintf(vSubStr, sizeof(vSubStr), "%.2f", vSub);
        snprintf(vTotStr, sizeof(vTotStr), "%.2f", vTotal);
        cout << tablaCelda("Total a pagar =", W_PROD) << " | "
             << tablaCelda("", W_CANT) << " | "
             << tablaCelda("", W_PUNIT) << " | "
             << tablaCelda("", W_DESC) << " | "
             << tablaCelda(vItbisStr, W_ITBIS) << " | "
             << tablaCelda(vSubStr, W_SUB) << " | "
             << tablaCelda(vTotStr, W_TOT) << "\n"
             << tablaLinea(ANCHO) << "\n";
    } catch (const exception &) {
        cout << ROJO << "No se pudo mostrar la factura." << RESET << endl;
    }
}

static void verPagosDeVenta(int idVenta) {
    try {
        std::unique_ptr<sql::PreparedStatement> pl(globalCon->prepareStatement(
            "CALL SP_PAGOS_POR_VENTA(?)"));
        pl->setInt(1, idVenta);
        std::unique_ptr<sql::ResultSet> rl(pl->executeQuery());
        // (08/11/2026) tablaCelda (printf contaba bytes).
        const size_t W_PAG = 7, W_MET = 12, W_MON = 10, W_EMP = 15;
        const size_t ANCHO = W_PAG + W_MET + W_MON * 2 + W_EMP + 4 * 3;
        cout << "\n"
             << tablaCelda("ID_PAGO", W_PAG) << " | "
             << tablaCelda("METODO", W_MET) << " | "
             << tablaCelda("MONTO", W_MON) << " | "
             << tablaCelda("RECIBIDO", W_MON) << " | "
             << tablaCelda("EMPLEADO", W_EMP) << "\n"
             << tablaLinea(ANCHO) << "\n";
        bool hay = false;
        while (rl->next()) {
            hay = true;
            char monto[24], recibido[24];
            snprintf(monto, sizeof(monto), "%.2f", (double)rl->getDouble("MONTO"));
            snprintf(recibido, sizeof(recibido), "%.2f", (double)rl->getDouble("MONTO_RECIBIDO"));
            cout << tablaCelda(to_string(rl->getInt("ID_PAGO")), W_PAG) << " | "
                 << tablaCelda(rl->getString("NOMBRE_METODO"), W_MET) << " | "
                 << tablaCelda(monto, W_MON) << " | "
                 << tablaCelda(recibido, W_MON) << " | "
                 << tablaCelda(rl->getString("NOMBRE_EMPLEADO"), W_EMP) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }
        if (!hay) cout << "[!] La venta no tiene pagos." << endl;
        drenarResultados(pl.get());
    } catch (const exception &) {
        cout << ROJO << "No se pudieron ver los pagos." << RESET << endl;
    }
}

static void verVentaConIVA() {
    cout << "\n--- VENTAS REGISTRADAS ---" << endl;

    try {
        // (15/11/2026) Paginado de 10 en 10. Antes traia las 20 ultimas e
        // imprimia la factura COMPLETA de las 20: una venta vieja quedaba
        // inalcanzable y la pantalla tapaba la terminal. Ahora se lista y el
        // detalle se pide por ID, igual que cobrar y anular pago.
        const size_t W_ID = 6, W_FEC = 19, W_CLI = 20, W_EST = 12, W_MON = 12;
        const size_t ANCHO = W_ID + W_FEC + W_CLI + W_EST + W_MON * 3 + 6 * 3;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("FECHA", W_FEC) << " | "
             << tablaCelda("CLIENTE", W_CLI) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("SUBTOTAL", W_MON) << " | "
             << tablaCelda("ITBIS", W_MON) << " | "
             << tablaCelda("TOTAL", W_MON) << "\n"
             << tablaLinea(ANCHO) << "\n";

        const int hay = mostrarPaginadoSP(
            "CALL SP_VENTAS_ULTIMAS_PAGINADO(?, ?)",
            "CALL SP_CONTAR_VENTAS_ULTIMAS()",
            {},
            [=](sql::ResultSet *res) {
                char sub[24], itb[24], tot[24];
                snprintf(sub, sizeof(sub), "%.2f", (double)res->getDouble("SUBTOTAL"));
                snprintf(itb, sizeof(itb), "%.2f", (double)res->getDouble("ITBIS"));
                snprintf(tot, sizeof(tot), "%.2f", (double)res->getDouble("TOTAL_CON_IVA"));
                string estado = res->getString("ESTADO");
                cout << tablaCelda(to_string(res->getInt("ID_VENTA")), W_ID) << " | "
                     << tablaCelda(res->getString("FECHA"), W_FEC) << " | "
                     << tablaCelda(res->getString("CLIENTE"), W_CLI) << " | "
                     << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << " | "
                     << tablaCelda(sub, W_MON) << " | "
                     << tablaCelda(itb, W_MON) << " | "
                     << tablaCelda(tot, W_MON) << "\n"
                     << tablaLinea(ANCHO) << "\n";
            });

        if (hay == 0) {
            cout << "[!] Sin ventas registradas." << endl;
            return;
        }

        double dNinguno = -1;
        int vFactura = (int)leerNumeroConIntentos(
            "Ver factura completa de una venta? ID (Enter = omitir): ",
            1, 999999999, &dNinguno);
        if (vFactura >= 0) mostrarFactura(vFactura);

        int vPagos = (int)leerNumeroConIntentos(
            "Ver pagos de una venta? ID (Enter = omitir): ",
            1, 999999999, &dNinguno);
        if (vPagos >= 0) verPagosDeVenta(vPagos);
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "Error al consultar ventas." << RESET << endl;
    }
}

// Asigna un numero de factura ya existente a una venta. La pantalla no genera
// NCF ni numeracion fiscal; el SP valida vacio, existencia, estado y duplicado
// por cliente, y el resultado (EXITO o ERROR) se muestra tal cual lo devuelve.
static void asignarFacturaVentaUI() {
    cout << "\n--- ASIGNAR FACTURA DE VENTA ---" << endl;
    try {
        int idVenta = (int)leerNumeroConIntentos("ID venta: ", 1, 999999999);
        string factura = leerDatoSeguro("Numero de factura (max. 30 caracteres): ");
        size_t caracteres = 0;
        for (unsigned char c : factura) {
            if ((c & 0xC0) != 0x80) ++caracteres;
        }
        if (caracteres > 30) {
            cout << ROJO << "[!] La factura admite como maximo 30 caracteres." << RESET << endl;
            return;
        }
        std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
            "CALL SP_ASIGNAR_FACTURA_VENTA(?, ?)"));
        ps->setInt(1, idVenta);
        ps->setString(2, factura);
        string mensaje = Recogermensaje(ps.get());
        drenarResultados(ps.get());
        const bool error = mensaje.rfind("Error DB:", 0) == 0 || mensaje.rfind("ERROR:", 0) == 0;
        cout << (error ? ROJO : VERDE) << mensaje << RESET << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo asignar la factura: " << e.what() << RESET << endl;
    }
}

static void cancelarVentaUI() {
    cout << "\n--- CANCELAR VENTA ---" << endl;
    cout << "Solo ventas EN_PROCESO sin pagos. Repone el stock." << endl;
    try {
        std::unique_ptr<sql::PreparedStatement> pl(globalCon->prepareStatement(
            "CALL SP_VENTAS_ULTIMAS()"));
        std::unique_ptr<sql::ResultSet> rl(pl->executeQuery());
        // (08/11/2026) tablaCelda (printf contaba bytes).
        const size_t W_ID = 6, W_CLI = 20, W_EST = 10, W_TOT = 10;
        const size_t ANCHO = W_ID + W_CLI + W_EST + W_TOT + 3 * 3;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("CLIENTE", W_CLI) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("TOTAL", W_TOT) << "\n"
             << tablaLinea(ANCHO) << "\n";
        while (rl->next()) {
            char total[24];
            snprintf(total, sizeof(total), "%.2f", (double)rl->getDouble("TOTAL_CON_IVA"));
            string estado = rl->getString("ESTADO");
            cout << tablaCelda(to_string(rl->getInt("ID_VENTA")), W_ID) << " | "
                 << tablaCelda(rl->getString("CLIENTE"), W_CLI) << " | "
                 << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << " | "
                 << tablaCelda(total, W_TOT) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }
        drenarResultados(pl.get());

        int idVentaCanc = (int)leerNumeroConIntentos("ID venta: ", 1, 999999999);
        int idEmpCanc = (int)leerNumeroConIntentos("ID empleado (dueno): ", 1, 999999999);
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_CANCELAR_VENTA(?, ?)"));
        pstmt->setInt(1, idVentaCanc);
        pstmt->setInt(2, idEmpCanc);
        string respuesta = Recogermensaje(pstmt.get());
        cout << "\n--------------------------------------------" << endl;
        cout << ">>> " << respuesta << " <<<" << endl;
        cout << "--------------------------------------------" << endl;
        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo cancelar (verificá estado, pagos y dueno)." << RESET << endl;
    }
}

static void anularPagoUI() {
    cout << "\n--- ANULAR PAGO ---" << endl;
    cout << "Si la venta estaba REALIZADA, vuelve a EN_PROCESO y cae el bono." << endl;
    try {
        // (08/11/2026) Paginado de 10 en 10 y con tablaCelda: printf contaba
        // bytes y un nombre con acento o simbolo desalineaba la fila.
        const size_t W_PAG = 7, W_VEN = 6, W_MET = 12, W_MON = 10, W_EMP = 15;
        const size_t ANCHO = W_PAG + W_VEN + W_MET + W_MON * 2 + W_EMP + 5 * 3;
        cout << "\n"
             << tablaCelda("ID_PAGO", W_PAG) << " | "
             << tablaCelda("VENTA", W_VEN) << " | "
             << tablaCelda("METODO", W_MET) << " | "
             << tablaCelda("MONTO", W_MON) << " | "
             << tablaCelda("RECIBIDO", W_MON) << " | "
             << tablaCelda("EMPLEADO", W_EMP) << "\n"
             << tablaLinea(ANCHO) << "\n";

        const int hayPagos = mostrarPaginadoSP(
            "CALL SP_PAGOS_ULTIMOS_PAGINADO(?, ?)",
            "CALL SP_CONTAR_PAGOS()",
            {},
            [=](sql::ResultSet *res) {
                char monto[24], recibido[24];
                snprintf(monto, sizeof(monto), "%.2f", (double)res->getDouble("MONTO"));
                snprintf(recibido, sizeof(recibido), "%.2f", (double)res->getDouble("MONTO_RECIBIDO"));
                cout << tablaCelda(to_string(res->getInt("ID_PAGO")), W_PAG) << " | "
                     << tablaCelda(to_string(res->getInt("ID_VENTA")), W_VEN) << " | "
                     << tablaCelda(res->getString("NOMBRE_METODO"), W_MET) << " | "
                     << tablaCelda(monto, W_MON) << " | "
                     << tablaCelda(recibido, W_MON) << " | "
                     << tablaCelda(res->getString("NOMBRE_EMPLEADO"), W_EMP) << "\n"
                     << tablaLinea(ANCHO) << "\n";
            });

        if (hayPagos == 0) {
            cout << "[!] No hay pagos registrados." << endl;
            return;
        }

        int idPagoAnula = (int)leerNumeroConIntentos("ID pago: ", 1, 999999999);
        int idEmpAnula = (int)leerNumeroConIntentos("ID empleado que anula: ", 1, 999999999);
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_ANULAR_PAGO(?, ?)"));
        pstmt->setInt(1, idPagoAnula);
        pstmt->setInt(2, idEmpAnula);
        string respuesta = Recogermensaje(pstmt.get());
        cout << "\n--------------------------------------------" << endl;
        cout << ">>> " << respuesta << " <<<" << endl;
        cout << "--------------------------------------------" << endl;
        // (T4b, S13) Una venta fiada no se anula por aqui: la base lo rechaza y el abono se reversa.
        if (respuesta.find("FIADA") != string::npos) {
            cout << AMARILLO << "Para un abono de venta fiada use \"Reversar abono\" (motivo obligatorio)."
                 << RESET << endl;
        }
        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo anular el pago." << RESET << endl;
    }
}

static bool fechaValida(const string &s) {
    if (s.size() != 10 || s[4] != '-' || s[7] != '-') return false;
    int y = 0, m = 0, d = 0;
    if (sscanf(s.c_str(), "%d-%d-%d", &y, &m, &d) != 3) return false;
    return y >= 2000 && y <= 2100 && m >= 1 && m <= 12 && d >= 1 && d <= 31;
}

static void cierreCajaUI() {
    cout << "\n--- RESUMEN DE VENTAS DEL DIA ---" << endl;
    try {
        string fecha = leerDatoSeguro("Fecha (AAAA-MM-DD): ");
        if (!fechaValida(fecha)) {
            cout << ROJO << "Formato invalido. Use AAAA-MM-DD." << RESET << endl;
            return;
        }
        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_RESUMEN_VENTAS_DIA(?)"));
        pstmt->setString(1, fecha);
        {
            std::unique_ptr<sql::ResultSet> r1(pstmt->executeQuery());
            if (r1->next()) {
                printf("\nFecha: %s\n\nDINERO QUE ENTRO HOY: RD$%.2f\n"
                       "  Ventas al contado ............ RD$%.2f\n"
                       "  Iniciales de ventas fiadas ... RD$%.2f\n"
                       "  Cuotas cobradas .............. RD$%.2f\n",
                       fecha.c_str(), (double)r1->getDouble("DINERO_TOTAL"),
                       (double)r1->getDouble("CONTADO"),
                       (double)r1->getDouble("INICIALES_FIADAS"),
                       (double)r1->getDouble("CUOTAS"));
            }
        }
        cout << "\nPOR METODO DE PAGO\n";
        if (pstmt->getMoreResults()) {
            std::unique_ptr<sql::ResultSet> r2(pstmt->getResultSet());
            bool hayCobros = false;
            while (r2 && r2->next()) {
                hayCobros = true;
                printf("  %s (%d operaciones): RD$%.2f\n",
                       r2->getString("METODO").c_str(), r2->getInt("OPERACIONES"),
                       (double)r2->getDouble("COBRADO"));
            }
            if (!hayCobros) cout << "  Sin cobros.\n";
        }
        cout << "\nVENTAS DEL DIA\n";
        if (pstmt->getMoreResults()) {
            std::unique_ptr<sql::ResultSet> r3(pstmt->getResultSet());
            while (r3 && r3->next()) {
                const string tipo = r3->getString("TIPO");
                if (tipo == "CONTADO")
                    printf("  Al contado: %d por RD$%.2f\n", r3->getInt("CANTIDAD"),
                           (double)r3->getDouble("MONTO"));
                else if (tipo == "FIADA")
                    printf("  Fiadas: %d por RD$%.2f (falta cobrar RD$%.2f)\n",
                           r3->getInt("CANTIDAD"), (double)r3->getDouble("MONTO"),
                           (double)r3->getDouble("POR_COBRAR"));
            }
        }
        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo generar el cierre." << RESET << endl;
    }
}

static void reporteVentasUI() {
    cout << "\n--- REPORTE DE VENTAS ---" << endl;
    try {
        string ini = leerDatoSeguro("Fecha inicio (AAAA-MM-DD): ");
        string fin = leerDatoSeguro("Fecha fin (AAAA-MM-DD): ");
        if (!fechaValida(ini) || !fechaValida(fin)) {
            cout << ROJO << "Formato invalido. Use AAAA-MM-DD." << RESET << endl;
            return;
        }
        // (08/11/2026) Paginado: el rango no tiene tope, un mes puede traer
        // cientos de ventas. Se dibuja con tablaCelda porque printf contaba
        // bytes y los nombres con acentos desalineaban la tabla.
        const size_t W_ID = 6, W_FEC = 19, W_EST = 10, W_EMP = 15,
                     W_CLI = 20, W_MON = 10;
        const size_t ANCHO = W_ID + W_FEC + W_EST + W_EMP + W_CLI + W_MON * 3 + 7 * 3;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("FECHA", W_FEC) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("EMPLEADO", W_EMP) << " | "
             << tablaCelda("CLIENTE", W_CLI) << " | "
             << tablaCelda("TOTAL", W_MON) << " | "
             << tablaCelda("PAGADO", W_MON) << " | "
             << tablaCelda("SALDO", W_MON) << "\n"
             << tablaLinea(ANCHO) << "\n";

        const int hay = mostrarPaginadoSP(
            "CALL SP_REPORTE_VENTAS_PAGINADO(?, ?, ?, ?)",
            "CALL SP_CONTAR_REPORTE_VENTAS(?, ?)",
            {ini, fin},
            [=](sql::ResultSet *res) {
                char total[24], pagado[24], saldo[24];
                snprintf(total, sizeof(total), "%.2f", (double)res->getDouble("TOTAL"));
                snprintf(pagado, sizeof(pagado), "%.2f", (double)res->getDouble("PAGADO"));
                snprintf(saldo, sizeof(saldo), "%.2f", (double)res->getDouble("SALDO"));
                string estado = res->getString("ESTADO");
                cout << tablaCelda(to_string(res->getInt("ID_VENTA")), W_ID) << " | "
                     << tablaCelda(res->getString("FECHA"), W_FEC) << " | "
                     << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << " | "
                     << tablaCelda(res->getString("EMPLEADO"), W_EMP) << " | "
                     << tablaCelda(res->getString("CLIENTE"), W_CLI) << " | "
                     << tablaCelda(total, W_MON) << " | "
                     << tablaCelda(pagado, W_MON) << " | "
                     << tablaCelda(saldo, W_MON) << "\n"
                     << tablaLinea(ANCHO) << "\n";
            });

        if (hay == 0) cout << "[!] Sin ventas en el rango." << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo generar el reporte." << RESET << endl;
    }
}

static int diasEnMes(int ano, int mes) {
    if (mes == 2) {
        if ((ano % 4 == 0 && ano % 100 != 0) || (ano % 400 == 0)) return 29;
        return 28;
    }
    if (mes == 4 || mes == 6 || mes == 9 || mes == 11) return 30;
    return 31;
}

static const char *nombreMes(int mes) {
    static const char *nombres[] = {"", "Enero", "Febrero", "Marzo", "Abril", "Mayo", "Junio",
                                   "Julio", "Agosto", "Septiembre", "Octubre", "Noviembre", "Diciembre"};
    if (mes < 1 || mes > 12) return "";
    return nombres[mes];
}

static string fmt2(int n) {
    char buf[8];
    snprintf(buf, sizeof(buf), "%02d", n);
    return string(buf);
}

static void reportePeriodoUI() {
    cout << "\n--- REPORTE POR PERIODO ---" << endl;
    try {
        int ano = (int)leerNumeroConIntentos("Ano del reporte (ej. 2026): ", 2000, 2100);
        int mesInicio = (int)leerNumeroConIntentos("Mes inicial (1-12): ", 1, 12);
        int mesFin = (int)leerNumeroConIntentos("Mes final (1-12): ", 1, 12);
        if (ano < 2000 || ano > 2100 || mesInicio < 1 || mesInicio > 12 ||
            mesFin < 1 || mesFin > 12 || mesInicio > mesFin) {
            cout << ROJO << "Rango de meses invalido." << RESET << endl;
            return;
        }

        int transGlobal = 0;
        double subGlobal = 0.0, itbisGlobal = 0.0, brutoGlobal = 0.0;

        for (int m = mesInicio; m <= mesFin; ++m) {
            int maxDias = diasEnMes(ano, m);
            cout << "\n[Mes: " << nombreMes(m) << " " << ano << "]" << endl;
            cout << "  1. Mes completo" << endl;
            cout << "  2. Rango de dias (max " << maxDias << ")" << endl;
            double dUno = 1;
            string modoStr = leerNumeroConIntentos("Opcion: ", 1, 2, &dUno) == 2 ? "2" : "1";

            int dIni = 1, dFin = maxDias;
            string filtro = "Mes completo";
            if (modoStr == "2") {
                dIni = (int)leerNumeroConIntentos("Dia de inicio (1-" + to_string(maxDias) + "): ", 1, maxDias);
                dFin = (int)leerNumeroConIntentos("Dia de fin (1-" + to_string(maxDias) + "): ", dIni, maxDias);
                filtro = "Dias " + to_string(dIni) + " al " + to_string(dFin);
            }

            string desde = to_string(ano) + "-" + fmt2(m) + "-" + fmt2(dIni);
            string hasta = to_string(ano) + "-" + fmt2(m) + "-" + fmt2(dFin);

            std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
                "CALL SP_REPORTE_PERIODO(?, ?)"));
            pstmt->setString(1, desde);
            pstmt->setString(2, hasta);
            std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
            int trans = 0;
            double sub = 0.0, itbis = 0.0, bruto = 0.0;
            if (res->next()) {
                trans = res->getInt("TRANSACCIONES");
                sub = res->getDouble("SUBTOTAL");
                itbis = res->getDouble("ITBIS");
                bruto = res->getDouble("BRUTO");
            }
            drenarResultados(pstmt.get());

            transGlobal += trans;
            subGlobal += sub;
            itbisGlobal += itbis;
            brutoGlobal += bruto;

            cout << "\n--------------------------------------------------" << endl;
            cout << " [ " << nombreMes(m) << " " << ano << " ]" << endl;
            cout << "--------------------------------------------------" << endl;
            printf(" %-14s: %s\n", "Filtro", filtro.c_str());
            printf(" %-14s: %d\n", "Transacciones", trans);
            printf(" %-14s: $%.2f\n", "Subtotal", sub);
            printf(" %-14s: $%.2f\n", "ITBIS", itbis);
            printf(" %-14s: $%.2f\n", "Total", bruto);
        }

        cout << "\n===================================================" << endl;
        cout << " RESUMEN CONSOLIDADO (" << nombreMes(mesInicio) << " - " << nombreMes(mesFin) << " " << ano << ")" << endl;
        cout << "===================================================" << endl;
        printf(" %-14s: %d\n", "Transacciones", transGlobal);
        printf(" %-14s: $%.2f\n", "Subtotal", subGlobal);
        printf(" %-14s: $%.2f\n", "ITBIS", itbisGlobal);
        printf(" %-14s: $%.2f\n", "Gran total", brutoGlobal);
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo generar el reporte." << RESET << endl;
    }
}

static void reportePeriodoGananciaUI() {
    cout << "\n--- GANANCIAS POR PERIODO (sin IVA) ---" << endl;
    try {
        int ano = (int)leerNumeroConIntentos("Ano del reporte (ej. 2026): ", 2000, 2100);
        int mesInicio = (int)leerNumeroConIntentos("Mes inicial (1-12): ", 1, 12);
        int mesFin = (int)leerNumeroConIntentos("Mes final (1-12): ", 1, 12);
        if (ano < 2000 || ano > 2100 || mesInicio < 1 || mesInicio > 12 ||
            mesFin < 1 || mesFin > 12 || mesInicio > mesFin) {
            cout << ROJO << "Rango de meses invalido." << RESET << endl;
            return;
        }

        int transGlobal = 0;
        double subGlobal = 0.0, brutaGlobal = 0.0, devGlobal = 0.0, netaGlobal = 0.0;

        for (int m = mesInicio; m <= mesFin; ++m) {
            int maxDias = diasEnMes(ano, m);
            cout << "\n[Mes: " << nombreMes(m) << " " << ano << "]" << endl;
            cout << "  1. Mes completo" << endl;
            cout << "  2. Rango de dias (max " << maxDias << ")" << endl;
            double dUno = 1;
            string modoStr = leerNumeroConIntentos("Opcion: ", 1, 2, &dUno) == 2 ? "2" : "1";

            int dIni = 1, dFin = maxDias;
            string filtro = "Mes completo";
            if (modoStr == "2") {
                dIni = (int)leerNumeroConIntentos("Dia de inicio (1-" + to_string(maxDias) + "): ", 1, maxDias);
                dFin = (int)leerNumeroConIntentos("Dia de fin (1-" + to_string(maxDias) + "): ", dIni, maxDias);
                filtro = "Dias " + to_string(dIni) + " al " + to_string(dFin);
            }

            string desde = to_string(ano) + "-" + fmt2(m) + "-" + fmt2(dIni);
            string hasta = to_string(ano) + "-" + fmt2(m) + "-" + fmt2(dFin);

            std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
                "CALL SP_REPORTE_PERIODO_GANANCIA(?, ?)"));
            pstmt->setString(1, desde);
            pstmt->setString(2, hasta);
            std::unique_ptr<sql::ResultSet> res(pstmt->executeQuery());
            int trans = 0;
            double sub = 0.0, bruta = 0.0, dev = 0.0, neta = 0.0;
            if (res->next()) {
                trans = res->getInt("TRANSACCIONES");
                sub = res->getDouble("SUBTOTAL");
                bruta = res->getDouble("BRUTA");
                dev = res->getDouble("DEVUELTA");
                neta = res->getDouble("NETA");
            }
            drenarResultados(pstmt.get());

            transGlobal += trans;
            subGlobal += sub;
            brutaGlobal += bruta;
            devGlobal += dev;
            netaGlobal += neta;

            cout << "\n--------------------------------------------------" << endl;
            cout << " [ " << nombreMes(m) << " " << ano << " ]" << endl;
            cout << "--------------------------------------------------" << endl;
            printf(" %-14s: %s\n", "Filtro", filtro.c_str());
            printf(" %-14s: %d\n", "Transacciones", trans);
            printf(" %-14s: $%.2f\n", "Subtotal", sub);
            printf(" %-14s: $%.2f\n", "Ganancia bruta", bruta);
            printf(" %-14s: $%.2f\n", "Devuelta", dev);
            printf(" %-14s: $%.2f\n", "Ganancia neta", neta);
        }

        cout << "\n===================================================" << endl;
        cout << " RESUMEN CONSOLIDADO (" << nombreMes(mesInicio) << " - " << nombreMes(mesFin) << " " << ano << ")" << endl;
        cout << "===================================================" << endl;
        printf(" %-14s: %d\n", "Transacciones", transGlobal);
        printf(" %-14s: $%.2f\n", "Subtotal", subGlobal);
        printf(" %-14s: $%.2f\n", "Ganancia bruta", brutaGlobal);
        printf(" %-14s: $%.2f\n", "Devuelta", devGlobal);
        printf(" %-14s: $%.2f\n", "Ganancia neta", netaGlobal);
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo generar el reporte." << RESET << endl;
    }
}

static void devolucionVentaUI() {
    cout << "\n--- DEVOLUCION DE VENTA ---" << endl;
    cout << "Registra la devolucion PENDIENTE y luego aprueba o rechaza." << endl;
    try {
        // (08/11/2026) Paginado de 10 en 10 con tablaCelda (printf contaba bytes).
        const size_t W_DET = 8, W_VEN = 6, W_PRO = 25, W_CAN = 4;
        const size_t ANCHO = W_DET + W_VEN + W_PRO + W_CAN + 3 * 3;
        cout << "\n"
             << tablaCelda("ID_DET", W_DET) << " | "
             << tablaCelda("VENTA", W_VEN) << " | "
             << tablaCelda("PRODUCTO", W_PRO) << " | "
             << tablaCelda("CANT", W_CAN) << "\n"
             << tablaLinea(ANCHO) << "\n";

        const int hayDetalles = mostrarPaginadoSP(
            "CALL SP_DETALLES_VENDIDOS_PAGINADO(?, ?)",
            "CALL SP_CONTAR_DETALLES_VENDIDOS()",
            {},
            [=](sql::ResultSet *res) {
                cout << tablaCelda(to_string(res->getInt("ID_DETALLE_VENTA")), W_DET) << " | "
                     << tablaCelda(to_string(res->getInt("ID_VENTA")), W_VEN) << " | "
                     << tablaCelda(res->getString("NOMBRE"), W_PRO) << " | "
                     << tablaCelda(to_string(res->getInt("CANTIDAD")), W_CAN) << "\n"
                     << tablaLinea(ANCHO) << "\n";
            });

        if (hayDetalles == 0) {
            cout << "[!] No hay lineas vendidas registradas." << endl;
            return;
        }

        int idDet = 0, idEmp = 0, cantDev = 0, gId = -1;
        string motivo, cond;
        auto numero = [](const string& prompt, int& destino, bool opcional) {
            for (;;) {
                string entrada = leerDatoSeguro(prompt);
                if (!cin) throw CancelarOperacionException();
                if (opcional && entrada.empty()) { destino = -1; return string("sin garantia"); }
                try {
                    size_t fin = 0;
                    long valor = stol(entrada, &fin);
                    if (fin == entrada.size() && valor >= 1 && valor <= numeric_limits<int>::max()) {
                        destino = static_cast<int>(valor);
                        return to_string(destino);
                    }
                } catch (const exception&) {}
                cout << "Valor invalido: escriba un entero mayor a 0." << endl;
            }
        };
        Formulario formulario = {
            {"ID detalle", "", [&]() { return numero("ID detalle: ", idDet, false); }},
            {"ID empleado", "", [&]() { return numero("ID empleado: ", idEmp, false); }},
            {"Cantidad", "", [&]() { return numero("Cantidad: ", cantDev, false); }},
            {"Motivo", "", [&]() {
                for (;;) {
                    motivo = leerDatoSeguro("Motivo: ");
                    if (!cin) throw CancelarOperacionException();
                    if (!motivo.empty()) return motivo;
                    cout << ROJO << "El motivo es obligatorio." << RESET << endl;
                }
            }},
            {"ID garantia", "", [&]() { return numero("ID garantia (Enter = sin garantia): ", gId, true); }},
            {"Condicion", "", [&]() {
                for (;;) {
                    cond = leerDatoSeguro("Condicion [BUENO/DANADO/USADO] (Enter = BUENO): ");
                    if (!cin) throw CancelarOperacionException();
                    if (cond.empty()) cond = "BUENO";
                    if (cond == "BUENO" || cond == "DANADO" || cond == "USADO") return cond;
                    cout << ROJO << "Condicion invalida." << RESET << endl;
                }
            }}
        };
        pedirTodos(formulario);
        // Solo SIGNAL anteriores al INSERT: modulos/26-DEVOLUCIONES.sql:90-148.
        const vector<string> registroSeguro = {
            "ERROR: LA CANTIDAD DEBE SER MAYOR A 0.",
            "ERROR: EL EMPLEADO NO EXISTE.",
            "ERROR: EL DETALLE DE VENTA NO EXISTE.",
            "ERROR: SOLO SE PUEDEN DEVOLVER VENTAS REALIZADAS. SI ESTA EN PROCESO, CANCELE LA VENTA.",
            "ERROR: LA GARANTÍA ESPECIFICADA NO EXISTE.",
            "ERROR: LA GARANTÍA NO CORRESPONDE A ESTE DETALLE DE VENTA.",
            "ERROR: LA CANTIDAD SUPERA EL LÍMITE PERMITIDO (YA SE HAN DEVUELTO O ESTÁN PENDIENTES ALGUNAS UNIDADES)."
        };
        // SIGNAL anteriores al UPDATE: modulos/26-DEVOLUCIONES.sql:236-242
        // y modulos/25-GARANTIAS.sql:95-101, respectivamente.
        const vector<string> aprobarSeguro = {"ERROR: LA DEVOLUCIÓN NO EXISTE.", "ERROR: ESTA DEVOLUCIÓN YA FUE PROCESADA."};
        const vector<string> rechazarSeguro = {"ERROR: LA DEVOLUCIÓN NO EXISTE.", "ERROR: SOLO SE PUEDEN RECHAZAR DEVOLUCIONES EN ESTADO PENDIENTE."};
        auto conocido = [](const string& error, const vector<string>& lista) {
            for (const auto& mensaje : lista) if (error == mensaje) return true;
            return false;
        };
        long long idDev = 0;
        for (;;) {
            string mensaje, error;
            bool rechazoAlEjecutar = false;
            try {
                std::unique_ptr<sql::PreparedStatement> pr(globalCon->prepareStatement(
                    "CALL SP_REGISTRAR_DEVOLUCION(?, ?, ?, ?, ?, ?)"));
                pr->setInt(1, idDet);
                if (gId < 0) pr->setNull(2, sql::DataType::INTEGER); else pr->setInt(2, gId);
                pr->setInt(3, idEmp); pr->setInt(4, cantDev);
                pr->setString(5, motivo); pr->setString(6, cond);
                {
                    std::unique_ptr<sql::ResultSet> rr;
                    try { rr.reset(pr->executeQuery()); }
                    catch (const sql::SQLException& e) {
                        error = e.what();
                        rechazoAlEjecutar = true;
                    }
                    if (rr && rr->next()) {
                        mensaje = rr->getString("MENSAJE");
                        if (!rr->isNull("ID_DEVOLUCION")) idDev = rr->getInt64("ID_DEVOLUCION");
                    }
                }
                drenarResultados(pr.get());
            } catch (const sql::SQLException& e) { error = e.what(); }
            if (rechazoAlEjecutar && conocido(error, registroSeguro)) {
                if (!corregirTrasError(formulario, error)) {
                    cout << ROJO << "No se registro la devolucion: no se aprueba ni se rechaza nada." << RESET << endl;
                    return;
                }
                continue;
            }
            if (!error.empty() || idDev <= 0) {
                if (!error.empty()) cout << "Error DB: " << error << endl;
                cout << "No se sabe si la devolucion quedo registrada: revise la lista de devoluciones antes de volver a cargarla." << endl;
                return;
            }
            cout << "\n--------------------------------------------" << endl;
            cout << ">>> " << mensaje << " <<<" << endl;
            cout << "--------------------------------------------" << endl;
            break;
        }
        cout << "Devolucion #" << idDev << " registrada como PENDIENTE." << endl;
        for (;;) {
            string dec = leerDatoSeguro("Aprobar / Rechazar / Enter deja PENDIENTE [a/r/Enter]: ");
            if (!cin) throw CancelarOperacionException();
            bool aprobar = dec == "a" || dec == "A";
            if (!aprobar && dec != "r" && dec != "R") { cout << "Queda PENDIENTE." << endl; break; }
            string mot2;
            if (!aprobar) {
                mot2 = leerDatoSeguro("Motivo del rechazo: ");
                if (!cin) throw CancelarOperacionException();
                if (mot2.empty()) { cout << ROJO << "El motivo es obligatorio." << RESET << endl; continue; }
            }
            string mensaje, error;
            bool rechazoAlEjecutar = false;
            try {
                std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(aprobar
                    ? "CALL 25_SP_PROCESAR_DEVOLUCION(?, 'APROBADA')"
                    : "CALL 26_SP_RECHAZAR_DEVOLUCION(?, ?)"));
                ps->setInt64(1, idDev);
                if (!aprobar) ps->setString(2, mot2);
                {
                    std::unique_ptr<sql::ResultSet> rr;
                    try { rr.reset(ps->executeQuery()); }
                    catch (const sql::SQLException& e) {
                        error = e.what();
                        rechazoAlEjecutar = true;
                    }
                    if (rr && rr->next()) mensaje = rr->getString("MENSAJE");
                }
                drenarResultados(ps.get());
            } catch (const sql::SQLException& e) { error = e.what(); }
            if (!error.empty()) {
                cout << ">>> Error DB: " << error << " <<<" << endl;
                if (rechazoAlEjecutar && conocido(error, aprobar ? aprobarSeguro : rechazarSeguro)) continue;
            } else if (!mensaje.empty()) {
                cout << ">>> " << mensaje << " <<<" << endl;
                break;
            }
            cout << "No se sabe si la decision fue aplicada: revise la devolucion antes de volver a procesarla." << endl;
            return;
        }
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &e) {
        cout << ROJO << "No se pudo registrar la devolucion." << RESET << endl;
    }
}

static void verGananciasUI() {
    cout << "\n--- GANANCIAS (interno, sin IVA) ---" << endl;
    try {
        std::unique_ptr<sql::PreparedStatement> pm(globalCon->prepareStatement(
            "CALL SP_GANANCIAS_MENSUAL()"));
        std::unique_ptr<sql::ResultSet> rm(pm->executeQuery());
        printf("\n%-7s | %-6s | %-10s | %-10s | %-10s | %-10s\n", "MES", "VENTAS", "SUBTOTAL", "BRUTA", "DEVUELTA", "NETA");
        bool hayMes = false;
        while (rm->next()) {
            hayMes = true;
            printf("%-7s | %-6d | %-10.2f | %-10.2f | %-10.2f | %-10.2f\n",
                   rm->getString("MES").c_str(),
                   rm->getInt("VENTAS"),
                   (double)rm->getDouble("SUBTOTAL"),
                   (double)rm->getDouble("GANANCIA_BRUTA"),
                   (double)rm->getDouble("GANANCIA_DEVUELTA"),
                   (double)rm->getDouble("GANANCIA_NETA"));
        }
        if (!hayMes) cout << "[!] Sin ganancias registradas." << endl;
        drenarResultados(pm.get());

        string mes = leerDatoSeguro("Mes (AAAA-MM, Enter = ultimas lineas): ");
        if (!mes.empty()) {
            bool okMes = mes.size() == 7 && mes[4] == '-';
            for (size_t k = 0; okMes && k < mes.size(); k++) {
                if (k == 4) continue;
                if (!isdigit(static_cast<unsigned char>(mes[k]))) okMes = false;
            }
            if (!okMes) {
                cout << ROJO << "Mes invalido. Use AAAA-MM." << RESET << endl;
                return;
            }
        }
        std::unique_ptr<sql::PreparedStatement> pl(globalCon->prepareStatement(
            "CALL SP_GANANCIAS_LINEAS(?)"));
        pl->setString(1, mes);
        std::unique_ptr<sql::ResultSet> rl(pl->executeQuery());
        // (08/11/2026) tablaCelda: el nombre del producto puede traer acentos o
        // simbolos y printf corre las columnas. Se mantiene el formato numerico
        // de antes (dos decimales, sin simbolo de moneda).
        const size_t W_VEN = 6, W_FEC = 19, W_PRO = 25, W_CAN = 4, W_MON = 10;
        const size_t ANCHO = W_VEN + W_FEC + W_PRO + W_CAN + W_MON * 4 + 7 * 3;
        cout << "\n"
             << tablaCelda("VENTA", W_VEN) << " | "
             << tablaCelda("FECHA", W_FEC) << " | "
             << tablaCelda("PRODUCTO", W_PRO) << " | "
             << tablaCelda("CANT", W_CAN) << " | "
             << tablaCelda("ITBIS", W_MON) << " | "
             << tablaCelda("P.COMPRA", W_MON) << " | "
             << tablaCelda("P.VENTA", W_MON) << " | "
             << tablaCelda("GANANCIA", W_MON) << "\n"
             << tablaLinea(ANCHO) << "\n";
        while (rl->next()) {
            double itbis = 0.0, pcompra = 0.0, pventa = 0.0, neta = 0.0;
            bool sinCosto = false;
            try { itbis = rl->getDouble("ITBIS"); } catch (...) { itbis = 0.0; }
            try { pcompra = rl->getDouble("COSTO_TOTAL"); sinCosto = rl->wasNull(); } catch (...) { sinCosto = true; }
            try { pventa = rl->getDouble("TOTAL_LINEA"); } catch (...) { pventa = 0.0; }
            try { neta = rl->getDouble("GANANCIA_NETA"); } catch (...) { neta = 0.0; }
            char bItbis[24], bCompra[24], bVenta[24], bNeta[24];
            snprintf(bItbis, sizeof(bItbis), "%.2f", itbis);
            if (sinCosto) snprintf(bCompra, sizeof(bCompra), "%s", "---");
            else snprintf(bCompra, sizeof(bCompra), "%.2f", pcompra);
            snprintf(bVenta, sizeof(bVenta), "%.2f", pventa);
            snprintf(bNeta, sizeof(bNeta), "%.2f", neta);
            cout << tablaCelda(to_string(rl->getInt("ID_VENTA")), W_VEN) << " | "
                 << tablaCelda(rl->getString("FECHA"), W_FEC) << " | "
                 << tablaCelda(rl->getString("PRODUCTO"), W_PRO) << " | "
                 << tablaCelda(to_string(rl->getInt("CANTIDAD")), W_CAN) << " | "
                 << tablaCelda(bItbis, W_MON) << " | "
                 << tablaCelda(bCompra, W_MON) << " | "
                 << tablaCelda(bVenta, W_MON) << " | "
                 << tablaCelda(bNeta, W_MON) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }
        drenarResultados(pl.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudieron ver las ganancias." << RESET << endl;
    }
}

// (07/11/2026) El cobro se registra a nombre del empleado de la sesion: el
// cajero ya no elige a otro escribiendo un ID. Antes pedia "ID empleado que
// cobra" y era un numero a memorizar (y una forma de atribuir mal el cobro).
static string nombreEmpleadoDeSesion(int idEmp) {
    string n;
    if (idEmp <= 0) return n;
    try {
        std::unique_ptr<sql::PreparedStatement> q(globalCon->prepareStatement(
            "SELECT NOMBRE FROM EMPLEADOS WHERE ID_EMPLEADO = ?"));
        q->setInt(1, idEmp);
        std::unique_ptr<sql::ResultSet> r(q->executeQuery());
        if (r->next()) n = r->getString("NOMBRE");
        drenarResultados(q.get());
    } catch (const exception &) {
        // Si la lectura falla se muestra el usuario, que ya esta en la sesion.
    }
    return n;
}

// (15/11/2026) Plazo de cobro: 48 h. Una venta abierta retiene stock y ensucia
// el kardex. Vive en un solo lugar porque lo usan DOS pantallas/flujos: el
// aviso de «Cobrar venta en proceso» y el barrido de borradores vacios.
static const int HORAS_PLAZO_COBRO = 48;

// ---------------------------------------------------------------------------
// Barrido de borradores vacios (opcion D de P-4, alcance acotado 15/11/2026)
// ---------------------------------------------------------------------------
// Cancela SOLO las ventas EN_PROCESO SIN lineas que pasaron el plazo. Esas no
// retienen stock, no se pueden cobrar (no hay nada que cobrar) y nadie puede
// estar trabajando en algo que no tiene ni una linea.
//
// NUNCA toca una venta con lineas: esa puede ser un apartado legitimo y
// cancelarla le borraria la venta a un cajero que la tenia abierta. Por eso el
// alcance es solo borradores vacios y no «toda EN_PROCESO vieja».
//
// Reusa las dos puertas que ya existen: SP_VENTAS_BORRADOR_VIEJO lista y
// SP_CANCELAR_VENTA cancela (es la unica puerta a CANCELADA y deja el rastro en
// HISTORIAL_ESTADOS_VENTA). Las dos exigen GESTIONAR_VENTAS: si el usuario que
// entro no lo tiene, la guarda corta y el barrido no hace nada.
//
// Se llama al entrar a la app: es mantenimiento, y el cajero no deberia tener
// que acordarse de limpiar. Si cancela algo, lo dice.
void limpiarBorradoresVacios() {
    if (sesionActual.idEmpleado <= 0) return;   // sin empleado no hay quien firme
    try {
        std::unique_ptr<sql::PreparedStatement> pl(globalCon->prepareStatement(
            "CALL SP_VENTAS_BORRADOR_VIEJO(?)"));
        pl->setInt(1, HORAS_PLAZO_COBRO);
        std::unique_ptr<sql::ResultSet> rl(pl->executeQuery());
        vector<int> ids;
        while (rl->next()) ids.push_back(rl->getInt("ID_VENTA"));
        drenarResultados(pl.get());
        if (ids.empty()) return;

        int hechos = 0, fallaron = 0;
        for (int id : ids) {
            try {
                std::unique_ptr<sql::PreparedStatement> pc(globalCon->prepareStatement(
                    "CALL SP_CANCELAR_VENTA(?, ?)"));
                pc->setInt(1, id);
                pc->setInt(2, sesionActual.idEmpleado);
                Recogermensaje(pc.get());
                drenarResultados(pc.get());
                ++hechos;
            } catch (const exception &) {
                ++fallaron;
            }
        }

        if (hechos > 0 || fallaron > 0) {
            cout << AMARILLO << "[!] " << hechos
                 << " borrador(es) EN_PROCESO sin lineas de mas de "
                 << HORAS_PLAZO_COBRO << " h se cancelaron (no retenian stock)."
                 << (fallaron ? " " + to_string(fallaron) + " no se pudieron cancelar." : "")
                 << RESET << endl;
        }
    } catch (const exception &) {
        // Es mantenimiento: si no se puede (por ejemplo, sin GESTIONAR_VENTAS)
        // la app sigue igual. El aviso de «Cobrar venta» los sigue mostrando.
    }
}

static void cobrarVentaUI() {
    cout << "\n--- COBRAR VENTA EN PROCESO ---" << endl;
    if (!hayTurnoAbierto()) {
        cout << ROJO << "No hay un turno de caja abierto: abra la caja antes de cobrar." << RESET << endl;
        return;
    }
    try {
        // (08/11/2026) Paginado: antes traia las 20 ventas pendientes mas
        // recientes y una vieja quedaba inalcanzable.
        // (15/11/2026) Plazo de cobro: 48 h (HORAS_PLAZO_COBRO). Una venta
        // abierta retiene stock y ensucia el kardex, asi que pasadas las 48 h
        // se marca en rojo y se avisa. Borradores vacios aparte: no tienen
        // saldo, la vista los descarta y hay que listarlos por otro SP.
        const size_t W_ID = 6, W_EST = 12, W_MON = 12, W_ABI = 9;
        const size_t ANCHO = W_ID + W_EST + W_MON * 2 + W_ABI + 4 * 3;
        cout << "\n"
             << tablaCelda("VENTA", W_ID) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("PAGADO", W_MON) << " | "
             << tablaCelda("SALDO", W_MON) << " | "
             << tablaCelda("ABIERTA", W_ABI) << "\n"
             << tablaLinea(ANCHO) << "\n";

        int vencidas = 0;
        const int hay = mostrarPaginadoSP(
            "CALL SP_VENTAS_PENDIENTES_PAGINADO(?, ?)",
            "CALL SP_CONTAR_VENTAS_PENDIENTES()",
            {},
            [=, &vencidas](sql::ResultSet *res) {
                char pagado[24], saldo[24], abierta[24];
                snprintf(pagado, sizeof(pagado), "%.2f", (double)res->getDouble("PAGADO"));
                snprintf(saldo, sizeof(saldo), "%.2f", (double)res->getDouble("SALDO"));
                const int horas = res->getInt("HORAS_ABIERTA");
                if (horas >= 24)
                    snprintf(abierta, sizeof(abierta), "%d d", horas / 24);
                else
                    snprintf(abierta, sizeof(abierta), "%d h", horas);
                const bool vencida = horas >= HORAS_PLAZO_COBRO;
                if (vencida) ++vencidas;
                string estado = res->getString("ESTADO");
                cout << tablaCelda(to_string(res->getInt("ID_VENTA")), W_ID) << " | "
                     << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << " | "
                     << tablaCelda(pagado, W_MON) << " | "
                     << tablaCelda(saldo, W_MON) << " | "
                     << (vencida ? ROJO : "") << tablaCelda(abierta, W_ABI)
                     << (vencida ? RESET : "") << "\n"
                     << tablaLinea(ANCHO) << "\n";
            });

        if (vencidas > 0) {
            cout << ROJO << "[!] " << vencidas << " venta(s) de esta pagina llevan "
                 << "mas de " << HORAS_PLAZO_COBRO << " h sin cobrarse: retienen stock."
                 << RESET << endl;
        }

        // Borradores vacios: EN_PROCESO sin lineas y viejas. No salen en la
        // tabla de arriba (su saldo es 0) y no se pueden cobrar. Se cancelan
        // por ID desde «Cancelar venta».
        try {
            std::unique_ptr<sql::PreparedStatement> pb(globalCon->prepareStatement(
                "CALL SP_VENTAS_BORRADOR_VIEJO(?)"));
            pb->setInt(1, HORAS_PLAZO_COBRO);
            std::unique_ptr<sql::ResultSet> rb(pb->executeQuery());
            string ids;
            int n = 0;
            while (rb->next()) {
                ++n;
                if (n > 1) ids += ", ";
                ids += to_string(rb->getInt("ID_VENTA"));
            }
            drenarResultados(pb.get());
            if (n > 0) {
                cout << AMARILLO << "[!] " << n << " venta(s) EN_PROCESO sin lineas hace "
                     << "mas de " << HORAS_PLAZO_COBRO << " h: #" << ids
                     << ". No hay nada que cobrar; cancelalas por ID." << RESET << endl;
            }
        } catch (const exception &) {
            // El aviso es informativo: si no se puede leer, la pantalla sigue.
        }

        if (hay == 0) {
            cout << "[!] Sin ventas pendientes." << endl;
            return;
        }
        int idVenta = (int)leerNumeroConIntentos("ID venta: ", 1, 999999999);
        int idEmp = sesionActual.idEmpleado;
        if (idEmp <= 0) {
            cout << ROJO << "Tu usuario no esta vinculado a un empleado: no se"
                 << " puede registrar el cobro." << RESET << endl;
            return;
        }
        string nombreCobra = nombreEmpleadoDeSesion(idEmp);
        cout << "Empleado que cobra: "
             << (nombreCobra.empty() ? sesionActual.username : nombreCobra)
             << " (ID " << idEmp << ")" << endl;
        std::unique_ptr<sql::PreparedStatement> ps(globalCon->prepareStatement(
            "CALL SP_VENTAS_PENDIENTES()"));
        std::unique_ptr<sql::ResultSet> rs(ps->executeQuery());
        double saldo = -1.0;
        while (rs->next()) {
            if (rs->getInt("ID_VENTA") == idVenta) saldo = rs->getDouble("SALDO");
        }
        drenarResultados(ps.get());
        if (saldo < 0) {
            cout << ROJO << "Esa venta no esta pendiente." << RESET << endl;
            return;
        }
        CierreVenta c;
        c.idVenta = idVenta;
        c.idEmpleado = idEmp;
        c.subtotal = saldo;
        c.bruto = saldo;
        pagarVenta(c);
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo cobrar." << RESET << endl;
    }
}

// ---------------------------------------------------------------------------
// Garantias
// ---------------------------------------------------------------------------
// (30/10/2026) El vendedor atiende y registra, pero NO cierra reclamos: por eso
// cada opcion pide su permiso (modulo 62). La UI lista en vez de pedir IDs a
// ciegas y las tablas usan tabla.h para que los acentos no desalineen.
enum class AccionGarantia { Registrar, Reclamar, Asignar, Avance, Finalizar, Consultar, Volver };

struct OpcionGarantia {
    const char* etiqueta;
    const char* permiso;   // vacio = siempre visible
    AccionGarantia accion;
};

static const vector<OpcionGarantia>& opcionesGarantias() {
    static const vector<OpcionGarantia> opciones = {
        {"Registrar garantia",  "GARANTIAS_REGISTRAR", AccionGarantia::Registrar},
        {"Reclamar garantia",   "GARANTIAS_RECLAMAR",  AccionGarantia::Reclamar},
        {"Asignar tecnico",     "GARANTIAS_ASIGNAR",   AccionGarantia::Asignar},
        {"Registrar avance",    "GARANTIAS_AVANZAR",   AccionGarantia::Avance},
        {"Finalizar reclamo",   "GARANTIAS_FINALIZAR", AccionGarantia::Finalizar},
        {"Consultar garantias", "GARANTIAS_CONSULTAR", AccionGarantia::Consultar},
        {"Volver",              "",                    AccionGarantia::Volver}
    };
    return opciones;
}

static vector<const OpcionGarantia*> opcionesGarantiasVisibles() {
    vector<const OpcionGarantia*> visibles;
    for (const OpcionGarantia& opcion : opcionesGarantias()) {
        if (opcion.permiso == nullptr || opcion.permiso[0] == '\0' || tienePermiso(opcion.permiso)) {
            visibles.push_back(&opcion);
        }
    }
    return visibles;
}

// El actor va como NULL si la sesion no tiene empleado valido: la columna es
// NULL-able y la FK se cumple igual.
static void setEmpleadoSesion(sql::PreparedStatement *pstmt, unsigned int indice) {
    if (sesionActual.idEmpleado > 0) {
        pstmt->setInt(indice, sesionActual.idEmpleado);
    } else {
        pstmt->setNull(indice, sql::DataType::INTEGER);
    }
}

static void garantiaRegistrarUI() {
    cout << "\n--- REGISTRAR GARANTIA ---" << endl;
    try {
        // (07/11/2026) Antes se pedia el ID de la venta a ciegas. Ahora se
        // listan las ventas REALIZADA con lineas sin garantia, que son las
        // unicas sobre las que se puede registrar una.
        std::unique_ptr<sql::PreparedStatement> pVentas(globalCon->prepareStatement(
            "CALL SP_VENTAS_GARANTIZABLES()"));
        std::unique_ptr<sql::ResultSet> rVentas(pVentas->executeQuery());

        const size_t W_VENTA = 6, W_FEC = 19, W_CLI = 22, W_EST = 10, W_LIN = 6;
        const size_t ANCHO_V = W_VENTA + W_FEC + W_CLI + W_EST + W_LIN + 4 * 3;
        cout << "\n"
             << tablaCelda("VENTA", W_VENTA) << " | "
             << tablaCelda("FECHA", W_FEC) << " | "
             << tablaCelda("CLIENTE", W_CLI) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("LINEAS", W_LIN) << "\n"
             << tablaLinea(ANCHO_V) << "\n";

        vector<int> garantizablesVenta;
        while (rVentas->next()) {
            garantizablesVenta.push_back(rVentas->getInt("ID_VENTA"));
            cout << tablaCelda(to_string(rVentas->getInt("ID_VENTA")), W_VENTA) << " | "
                 << tablaCelda(rVentas->getString("FECHA"), W_FEC) << " | "
                 << tablaCelda(rVentas->getString("CLIENTE"), W_CLI) << " | "
                 << tablaCelda(rVentas->getString("ESTADO"), W_EST) << " | "
                 << tablaCelda(to_string(rVentas->getInt("LINEAS_SIN_GARANTIA")), W_LIN) << "\n"
                 << tablaLinea(ANCHO_V) << "\n";
        }
        drenarResultados(pVentas.get());

        if (garantizablesVenta.empty()) {
            cout << "\n[!] No hay ventas con lineas sin garantia." << endl;
            return;
        }

        int idVenta = (int)leerNumeroConIntentos("ID venta: ", 1, 999999999);
        bool ventaEnLista = false;
        for (int v : garantizablesVenta) {
            if (v == idVenta) { ventaEnLista = true; break; }
        }
        if (!ventaEnLista) {
            cout << ROJO << "Esa venta no esta en la lista de ventas garantizables."
                 << RESET << endl;
            return;
        }

        std::unique_ptr<sql::PreparedStatement> pLineas(globalCon->prepareStatement(
            "CALL SP_LINEAS_VENTA_CON_GARANTIA(?)"));
        pLineas->setInt(1, idVenta);
        std::unique_ptr<sql::ResultSet> res(pLineas->executeQuery());

        struct LineaGarantia { int idDetalle; int diasSugeridos; };
        vector<LineaGarantia> garantizables;

        const size_t W_DET = 7, W_PROD = 28, W_CANT = 5, W_DIAS = 5, W_TIENE = 6;
        const size_t ANCHO = W_DET + W_PROD + W_CANT + W_DIAS + W_TIENE + 4 * 3;
        const string linea(ANCHO, '-');
        cout << "\n"
             << tablaCelda("DETALLE", W_DET) << " | "
             << tablaCelda("PRODUCTO", W_PROD) << " | "
             << tablaCelda("CANT", W_CANT) << " | "
             << tablaCelda("DIAS", W_DIAS) << " | "
             << tablaCelda("TIENE", W_TIENE) << "\n"
             << linea << "\n";

        while (res->next()) {
            string tiene = res->getString("TIENE_GARANTIA");
            cout << tablaCelda(to_string(res->getInt("ID_DETALLE_VENTA")), W_DET) << " | "
                 << tablaCelda(res->getString("PRODUCTO"), W_PROD) << " | "
                 << tablaCelda(to_string(res->getInt("CANTIDAD")), W_CANT) << " | "
                 << tablaCelda(to_string(res->getInt("DIAS_SUGERIDOS")), W_DIAS) << " | "
                 << (tiene == "SI" ? ROJO : VERDE)
                 << tablaCelda(tiene, W_TIENE) << RESET << "\n"
                 << linea << "\n";
            if (tiene != "SI") {
                garantizables.push_back({res->getInt("ID_DETALLE_VENTA"), res->getInt("DIAS_SUGERIDOS")});
            }
        }
        drenarResultados(pLineas.get());

        if (garantizables.empty()) {
            cout << "\n[!] Esa venta no tiene lineas sin garantia." << endl;
            return;
        }

        int idDetalle = (int)leerNumeroConIntentos("ID detalle a garantizar: ", 1, 999999999);
        int diasSugeridos = 0;
        bool pertenece = false;
        for (const LineaGarantia &l : garantizables) {
            if (l.idDetalle == idDetalle) {
                pertenece = true;
                diasSugeridos = l.diasSugeridos;
                break;
            }
        }
        if (!pertenece) {
            cout << ROJO << "Ese detalle no esta en la lista de lineas garantizables." << RESET << endl;
            return;
        }

        double defDias = diasSugeridos > 0 ? (double)diasSugeridos : 30.0;
        int dias = (int)leerNumeroConIntentos(
            "Dias de validez (Enter = " + to_string((int)defDias) + "): ", 1, 999999999, &defDias);

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_REGISTRAR_GARANTIA(?, ?, ?)"));
        pstmt->setInt(1, idDetalle);
        pstmt->setInt(2, dias);
        setEmpleadoSesion(pstmt.get(), 3);
        cout << ">>> " << Recogermensaje(pstmt.get()) << " <<<" << endl;
        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo registrar la garantia." << RESET << endl;
    }
}

static void reclamoRegistrarUI() {
    cout << "\n--- RECLAMAR GARANTIA ---" << endl;
    try {
        std::unique_ptr<sql::PreparedStatement> pLista(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_GARANTIAS(?, ?)"));
        pLista->setString(1, "");
        pLista->setInt(2, 1);
        std::unique_ptr<sql::ResultSet> res(pLista->executeQuery());

        vector<int> ids;
        const size_t W_ID = 6, W_VENTA = 5, W_CLI = 20, W_PROD = 26, W_FIN = 10;
        const size_t ANCHO = W_ID + W_VENTA + W_CLI + W_PROD + W_FIN + 4 * 3;
        const string linea(ANCHO, '-');
        cout << "\n"
             << tablaCelda("GARANT", W_ID) << " | "
             << tablaCelda("VENTA", W_VENTA) << " | "
             << tablaCelda("CLIENTE", W_CLI) << " | "
             << tablaCelda("PRODUCTO", W_PROD) << " | "
             << tablaCelda("VENCE", W_FIN) << "\n"
             << linea << "\n";

        while (res->next()) {
            ids.push_back(res->getInt("ID_GARANTIA"));
            cout << tablaCelda(to_string(res->getInt("ID_GARANTIA")), W_ID) << " | "
                 << tablaCelda(to_string(res->getInt("ID_VENTA")), W_VENTA) << " | "
                 << tablaCelda(res->getString("CLIENTE"), W_CLI) << " | "
                 << tablaCelda(res->getString("PRODUCTO"), W_PROD) << " | "
                 << tablaCelda(res->getString("FECHA_FIN"), W_FIN) << "\n"
                 << linea << "\n";
        }
        drenarResultados(pLista.get());

        if (ids.empty()) {
            cout << "\n[!] No hay garantias vigentes para reclamar." << endl;
            return;
        }

        int gIdR = (int)leerNumeroConIntentos("ID garantia: ", 1, 999999999);
        bool pertenece = false;
        for (int id : ids) {
            if (id == gIdR) { pertenece = true; break; }
        }
        if (!pertenece) {
            cout << ROJO << "Esa garantia no esta en la lista de vigentes." << RESET << endl;
            return;
        }

        string desc = leerDatoSeguro("Descripcion del dano: ");
        if (desc.empty()) {
            cout << ROJO << "La descripcion es obligatoria." << RESET << endl;
            return;
        }

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL 27_SP_REGISTRAR_RECLAMO_GARANTIA(?, ?, ?)"));
        pstmt->setInt(1, gIdR);
        pstmt->setString(2, desc);
        setEmpleadoSesion(pstmt.get(), 3);
        cout << ">>> " << Recogermensaje(pstmt.get()) << " <<<" << endl;
        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo registrar el reclamo." << RESET << endl;
    }
}

static void reclamoFinalizarUI() {
    cout << "\n--- FINALIZAR RECLAMO ---" << endl;
    try {
        // (15/11/2026) El cierre va por la ASIGNACION, no por el reclamo suelto:
        // SP_FINALIZAR_RECLAMO(id_asignacion) cierra la asignacion Y el reclamo
        // juntos. Antes se llamaba 27_SP_FINALIZAR_RECLAMO_TOTAL, que dejaba
        // asignaciones EN_PROCESO colgando de un reclamo ya CERRADO.
        std::unique_ptr<sql::PreparedStatement> pLista(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_ASIGNACIONES(?, ?)"));
        pLista->setInt(1, 1);   // solo las que siguen en curso
        pLista->setInt(2, 0);   // todos los tecnicos
        std::unique_ptr<sql::ResultSet> res(pLista->executeQuery());

        vector<int> ids;
        const size_t W_ASI = 9, W_REC = 8, W_GAR = 7, W_TEC = 22, W_PRI = 8, W_EST = 12, W_FECHA = 19;
        const size_t ANCHO = W_ASI + W_REC + W_GAR + W_TEC + W_PRI + W_EST + W_FECHA + 6 * 3;
        const string linea(ANCHO, '-');
        cout << "\n"
             << tablaCelda("ASIGNAC", W_ASI) << " | "
             << tablaCelda("RECLAMO", W_REC) << " | "
             << tablaCelda("GARANT", W_GAR) << " | "
             << tablaCelda("TECNICO", W_TEC) << " | "
             << tablaCelda("PRIORID", W_PRI) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("FECHA", W_FECHA) << "\n"
             << linea << "\n";

        while (res->next()) {
            ids.push_back(res->getInt("ID_ASIGNACION"));
            string estado = res->getString("ESTADO_ASIGNACION");
            cout << tablaCelda(to_string(res->getInt("ID_ASIGNACION")), W_ASI) << " | "
                 << tablaCelda(to_string(res->getInt("ID_RECLAMO_GARAN")), W_REC) << " | "
                 << tablaCelda(to_string(res->getInt("ID_GARANTIA")), W_GAR) << " | "
                 << tablaCelda(res->getString("TECNICO"), W_TEC) << " | "
                 << tablaCelda(res->getString("PRIORIDAD"), W_PRI) << " | "
                 << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << " | "
                 << tablaCelda(res->getString("FECHA_ASIGNACION"), W_FECHA) << "\n"
                 << linea << "\n";
        }
        drenarResultados(pLista.get());

        if (ids.empty()) {
            cout << "\n[!] No hay asignaciones en curso para finalizar." << endl;
            return;
        }

        int aId = (int)leerNumeroConIntentos("ID asignacion: ", 1, 999999999);
        bool pertenece = false;
        for (int id : ids) {
            if (id == aId) { pertenece = true; break; }
        }
        if (!pertenece) {
            cout << ROJO << "Esa asignacion no esta en la lista de abiertas." << RESET << endl;
            return;
        }

        string nota = leerDatoSeguro("Nota final (Enter para omitir): ");

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_FINALIZAR_RECLAMO(?, ?)"));
        pstmt->setInt(1, aId);
        if (nota.empty()) pstmt->setNull(2, sql::DataType::VARCHAR);
        else pstmt->setString(2, nota);
        cout << ">>> " << Recogermensaje(pstmt.get()) << " <<<" << endl;
        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo finalizar el reclamo." << RESET << endl;
    }
}

// ---------------------------------------------------------------------------
// (15/11/2026) Asignar un reclamo a un tecnico.
// ---------------------------------------------------------------------------
static void asignarTecnicoUI() {
    cout << "\n--- ASIGNAR TECNICO A UN RECLAMO ---" << endl;
    try {
        std::unique_ptr<sql::PreparedStatement> pLista(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_RECLAMOS(?, ?)"));
        pLista->setInt(1, 0);   // todas las garantias
        pLista->setInt(2, 1);   // solo abiertos
        std::unique_ptr<sql::ResultSet> res(pLista->executeQuery());

        vector<int> reclamos;
        const size_t W_REC = 8, W_GAR = 7, W_FECHA = 19, W_EST = 10, W_DESC = 30;
        const size_t ANCHO = W_REC + W_GAR + W_FECHA + W_EST + W_DESC + 4 * 3;
        cout << "\n"
             << tablaCelda("RECLAMO", W_REC) << " | "
             << tablaCelda("GARANT", W_GAR) << " | "
             << tablaCelda("FECHA", W_FECHA) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("DESCRIPCION", W_DESC) << "\n"
             << tablaLinea(ANCHO) << "\n";

        while (res->next()) {
            reclamos.push_back(res->getInt("ID_RECLAMO_GARAN"));
            string estado = res->getString("ESTADO");
            cout << tablaCelda(to_string(res->getInt("ID_RECLAMO_GARAN")), W_REC) << " | "
                 << tablaCelda(to_string(res->getInt("ID_GARANTIA")), W_GAR) << " | "
                 << tablaCelda(res->getString("FECHA_RECLAMO"), W_FECHA) << " | "
                 << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << " | "
                 << tablaCelda(res->getString("DESCRIPCION"), W_DESC) << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }
        drenarResultados(pLista.get());

        if (reclamos.empty()) {
            cout << "\n[!] No hay reclamos abiertos para asignar." << endl;
            return;
        }

        int idRec = (int)leerNumeroConIntentos("ID reclamo: ", 1, 999999999);
        bool enLista = false;
        for (int r : reclamos) { if (r == idRec) { enLista = true; break; } }
        if (!enLista) {
            cout << ROJO << "Ese reclamo no esta en la lista de abiertos." << RESET << endl;
            return;
        }

        // Tecnicos: empleados ACTIVO con usuario de rol TECNICO. Sin usuario no
        // podrian registrar el avance, asi que no se ofrecen. Vienen ordenados
        // de menos a mas trabajo en curso.
        std::unique_ptr<sql::PreparedStatement> pTec(globalCon->prepareStatement(
            "CALL SP_TECNICOS_DISPONIBLES()"));
        std::unique_ptr<sql::ResultSet> rTec(pTec->executeQuery());

        vector<int> tecnicos;
        const size_t W_ID = 6, W_NOM = 25, W_CAR = 18, W_EN = 8;
        const size_t ANCHO_T = W_ID + W_NOM + W_CAR + W_EN + 3 * 3;
        cout << "\n"
             << tablaCelda("ID", W_ID) << " | "
             << tablaCelda("TECNICO", W_NOM) << " | "
             << tablaCelda("CARGO", W_CAR) << " | "
             << tablaCelda("EN CURSO", W_EN) << "\n"
             << tablaLinea(ANCHO_T) << "\n";

        while (rTec->next()) {
            tecnicos.push_back(rTec->getInt("ID_EMPLEADO"));
            cout << tablaCelda(to_string(rTec->getInt("ID_EMPLEADO")), W_ID) << " | "
                 << tablaCelda(rTec->getString("NOMBRE"), W_NOM) << " | "
                 << tablaCelda(rTec->getString("CARGO"), W_CAR) << " | "
                 << tablaCelda(to_string(rTec->getInt("EN_CURSO")), W_EN) << "\n"
                 << tablaLinea(ANCHO_T) << "\n";
        }
        drenarResultados(pTec.get());

        if (tecnicos.empty()) {
            cout << "\n[!] No hay tecnicos con usuario de rol TECNICO." << endl;
            cout << "    Crea el usuario del tecnico con ese rol antes de asignarle trabajo." << endl;
            return;
        }

        int idTec = (int)leerNumeroConIntentos("ID tecnico: ", 1, 999999999);
        bool tecEnLista = false;
        for (int t : tecnicos) { if (t == idTec) { tecEnLista = true; break; } }
        if (!tecEnLista) {
            cout << ROJO << "Ese tecnico no esta en la lista." << RESET << endl;
            return;
        }

        string prioridad = leerDatoSeguro("Prioridad (BAJA/MEDIA/ALTA/URGENTE, Enter = MEDIA): ");
        if (prioridad.empty()) prioridad = "MEDIA";
        string observaciones = leerDatoSeguro("Observaciones (Enter para omitir): ");

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_ASIGNAR_TECNICO_RECLAMO(?, ?, ?, ?)"));
        pstmt->setInt(1, idRec);
        pstmt->setInt(2, idTec);
        pstmt->setString(3, prioridad);
        if (observaciones.empty()) pstmt->setNull(4, sql::DataType::VARCHAR);
        else pstmt->setString(4, observaciones);
        cout << ">>> " << Recogermensaje(pstmt.get()) << " <<<" << endl;
        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo asignar el tecnico." << RESET << endl;
    }
}

// ---------------------------------------------------------------------------
// (15/11/2026) Registrar el avance de una reparacion, con su repuesto.
// ---------------------------------------------------------------------------
static void avanceReparacionUI() {
    cout << "\n--- REGISTRAR AVANCE DE REPARACION ---" << endl;
    try {
        // (15/11/2026) Un tecnico ve SOLO sus asignaciones; gerencia ve todas.
        // El SP tambien lo exige del lado del servidor: esto es comodidad.
        const bool esGerencia = tienePermiso("GARANTIAS_ASIGNAR");
        std::unique_ptr<sql::PreparedStatement> pLista(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_ASIGNACIONES(?, ?)"));
        pLista->setInt(1, 1);   // solo en curso
        pLista->setInt(2, esGerencia ? 0 : sesionActual.idEmpleado);
        std::unique_ptr<sql::ResultSet> res(pLista->executeQuery());

        vector<int> asignaciones;
        const size_t W_ASI = 9, W_REC = 8, W_TEC = 22, W_PRI = 8, W_EST = 12;
        const size_t ANCHO = W_ASI + W_REC + W_TEC + W_PRI + W_EST + 4 * 3;
        cout << "\n"
             << tablaCelda("ASIGNAC", W_ASI) << " | "
             << tablaCelda("RECLAMO", W_REC) << " | "
             << tablaCelda("TECNICO", W_TEC) << " | "
             << tablaCelda("PRIORID", W_PRI) << " | "
             << tablaCelda("ESTADO", W_EST) << "\n"
             << tablaLinea(ANCHO) << "\n";

        while (res->next()) {
            asignaciones.push_back(res->getInt("ID_ASIGNACION"));
            string estado = res->getString("ESTADO_ASIGNACION");
            cout << tablaCelda(to_string(res->getInt("ID_ASIGNACION")), W_ASI) << " | "
                 << tablaCelda(to_string(res->getInt("ID_RECLAMO_GARAN")), W_REC) << " | "
                 << tablaCelda(res->getString("TECNICO"), W_TEC) << " | "
                 << tablaCelda(res->getString("PRIORIDAD"), W_PRI) << " | "
                 << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << "\n"
                 << tablaLinea(ANCHO) << "\n";
        }
        drenarResultados(pLista.get());

        if (asignaciones.empty()) {
            cout << "\n[!] No hay asignaciones en curso." << endl;
            return;
        }

        int idAsi = (int)leerNumeroConIntentos("ID asignacion: ", 1, 999999999);
        bool enLista = false;
        for (int a : asignaciones) { if (a == idAsi) { enLista = true; break; } }
        if (!enLista) {
            cout << ROJO << "Esa asignacion no esta en la lista de abiertas." << RESET << endl;
            return;
        }

        string accion = leerDatoSeguro("Que se hizo: ");

        // El repuesto: SOLO productos marcados ES_REPUESTO (modo SOLO). Elegir el
        // producto es lo que descuenta stock; Enter deja la reparacion sin repuesto.
        std::unique_ptr<sql::PreparedStatement> pRep(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_PRODUCTOS_FILTRADO('', 'SOLO')"));
        std::unique_ptr<sql::ResultSet> rRep(pRep->executeQuery());

        vector<int> repuestos;
        const size_t W_PID = 6, W_COD = 14, W_PNOM = 25, W_PST = 8;
        const size_t ANCHO_R = W_PID + W_COD + W_PNOM + W_PST + 3 * 3;
        cout << "\n"
             << tablaCelda("ID", W_PID) << " | "
             << tablaCelda("CODIGO", W_COD) << " | "
             << tablaCelda("REPUESTO", W_PNOM) << " | "
             << tablaCelda("STOCK", W_PST) << "\n"
             << tablaLinea(ANCHO_R) << "\n";

        while (rRep->next()) {
            repuestos.push_back(rRep->getInt("ID_PRODUCTO"));
            int stock = 0;
            try { stock = rRep->getInt("STOCK"); } catch (...) { stock = 0; }
            cout << tablaCelda(to_string(rRep->getInt("ID_PRODUCTO")), W_PID) << " | "
                 << tablaCelda(rRep->getString("CODIGO"), W_COD) << " | "
                 << tablaCelda(rRep->getString("NOMBRE"), W_PNOM) << " | "
                 << tablaCelda(to_string(stock), W_PST) << "\n"
                 << tablaLinea(ANCHO_R) << "\n";
        }
        drenarResultados(pRep.get());

        double dCero = 0;
        int idRepuesto = 0;
        int cantidad = 0;
        if (repuestos.empty()) {
            cout << "\n[!] No hay productos marcados como repuesto. Se registra sin repuesto." << endl;
        } else {
            idRepuesto = (int)leerNumeroConIntentos(
                "ID repuesto (Enter = sin repuesto): ", 0, 999999999, &dCero);
            if (idRepuesto > 0) {
                bool repEnLista = false;
                for (int r : repuestos) { if (r == idRepuesto) { repEnLista = true; break; } }
                if (!repEnLista) {
                    cout << ROJO << "Ese producto no esta marcado como repuesto." << RESET << endl;
                    return;
                }
                cantidad = (int)leerNumeroConIntentos("Cantidad de repuesto: ", 1, 999999999);
            }
        }

        int tiempo = (int)leerNumeroConIntentos("Minutos empleados (Enter = 0): ", 0, 999999999, &dCero);
        string estado = leerDatoSeguro(
            "Estado del avance (PENDIENTE/EN_PROCESO/COMPLETADO/CANCELADO, Enter = EN_PROCESO): ");
        if (estado.empty()) estado = "EN_PROCESO";
        string ruta = leerDatoSeguro("Evidencia (ruta o nombre, Enter para omitir): ");

        std::unique_ptr<sql::PreparedStatement> pstmt(globalCon->prepareStatement(
            "CALL SP_REGISTRAR_AVANCE_REPARACION(?, ?, ?, ?, ?, ?, ?, ?, ?)"));
        pstmt->setInt(1, idAsi);
        pstmt->setInt(2, sesionActual.idUsuario);
        pstmt->setString(3, accion);
        if (idRepuesto > 0) {
            pstmt->setInt(4, idRepuesto);
            pstmt->setInt(5, cantidad);
        } else {
            pstmt->setNull(4, sql::DataType::INTEGER);
            pstmt->setNull(5, sql::DataType::INTEGER);
        }
        pstmt->setDouble(6, 0.0);   // el costo del repuesto lo calcula el SP
        pstmt->setInt(7, tiempo);
        pstmt->setString(8, estado);
        if (ruta.empty()) pstmt->setNull(9, sql::DataType::VARCHAR);
        else pstmt->setString(9, ruta);
        cout << ">>> " << Recogermensaje(pstmt.get()) << " <<<" << endl;
        drenarResultados(pstmt.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo registrar el avance." << RESET << endl;
    }
}

static void consultarGarantiasUI() {
    cout << "\n--- CONSULTAR GARANTIAS ---" << endl;
    try {
        string filtro = leerDatoSeguro(
            "Filtro (cliente, producto, ID venta o estado; Enter = todo): ");

        std::unique_ptr<sql::PreparedStatement> pLista(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_GARANTIAS(?, ?)"));
        pLista->setString(1, filtro);
        pLista->setInt(2, 0);
        std::unique_ptr<sql::ResultSet> res(pLista->executeQuery());

        vector<int> ids;
        const size_t W_ID = 6, W_VENTA = 5, W_CLI = 18, W_PROD = 24,
                     W_INI = 10, W_FIN = 10, W_EST = 10, W_REG = 16;
        const size_t ANCHO = W_ID + W_VENTA + W_CLI + W_PROD + W_INI + W_FIN +
                             W_EST + W_REG + 7 * 3;
        const string linea(ANCHO, '-');
        cout << "\n"
             << tablaCelda("GARANT", W_ID) << " | "
             << tablaCelda("VENTA", W_VENTA) << " | "
             << tablaCelda("CLIENTE", W_CLI) << " | "
             << tablaCelda("PRODUCTO", W_PROD) << " | "
             << tablaCelda("INICIO", W_INI) << " | "
             << tablaCelda("VENCE", W_FIN) << " | "
             << tablaCelda("ESTADO", W_EST) << " | "
             << tablaCelda("REGISTRO", W_REG) << "\n"
             << linea << "\n";

        while (res->next()) {
            ids.push_back(res->getInt("ID_GARANTIA"));
            string estado = res->getString("ESTADO");
            cout << tablaCelda(to_string(res->getInt("ID_GARANTIA")), W_ID) << " | "
                 << tablaCelda(to_string(res->getInt("ID_VENTA")), W_VENTA) << " | "
                 << tablaCelda(res->getString("CLIENTE"), W_CLI) << " | "
                 << tablaCelda(res->getString("PRODUCTO"), W_PROD) << " | "
                 << tablaCelda(res->getString("FECHA_INICIO"), W_INI) << " | "
                 << tablaCelda(res->getString("FECHA_FIN"), W_FIN) << " | "
                 << tablaColorEstado(estado) << tablaCelda(estado, W_EST) << RESET << " | "
                 << tablaCelda(res->getString("REGISTRO"), W_REG) << "\n"
                 << linea << "\n";
        }
        drenarResultados(pLista.get());

        if (ids.empty()) {
            cout << "\n[!] No hay garantias que coincidan con el filtro." << endl;
            return;
        }

        double dNada = 0.0;
        int verReclamos = (int)leerNumeroConIntentos(
            "ID garantia para ver sus reclamos (Enter = no): ", 0, 999999999, &dNada);
        if (verReclamos <= 0) return;

        bool pertenece = false;
        for (int id : ids) {
            if (id == verReclamos) { pertenece = true; break; }
        }
        if (!pertenece) {
            cout << ROJO << "Esa garantia no esta en la lista." << RESET << endl;
            return;
        }

        std::unique_ptr<sql::PreparedStatement> pReclamos(globalCon->prepareStatement(
            "CALL SP_CONSULTAR_RECLAMOS(?, ?)"));
        pReclamos->setInt(1, verReclamos);
        pReclamos->setInt(2, 0);
        std::unique_ptr<sql::ResultSet> resR(pReclamos->executeQuery());

        const size_t W_RECL = 7, W_FECHA_R = 19, W_EST_R = 10, W_REG_R = 16, W_DESC = 30;
        const size_t ANCHO_R = W_RECL + W_FECHA_R + W_EST_R + W_REG_R + W_DESC + 4 * 3;
        const string lineaR(ANCHO_R, '-');
        cout << "\n"
             << tablaCelda("RECLAMO", W_RECL) << " | "
             << tablaCelda("FECHA", W_FECHA_R) << " | "
             << tablaCelda("ESTADO", W_EST_R) << " | "
             << tablaCelda("REGISTRO", W_REG_R) << " | "
             << tablaCelda("DESCRIPCION", W_DESC) << "\n"
             << lineaR << "\n";

        bool hayReclamos = false;
        while (resR->next()) {
            hayReclamos = true;
            string estado = resR->getString("ESTADO");
            cout << tablaCelda(to_string(resR->getInt("ID_RECLAMO_GARAN")), W_RECL) << " | "
                 << tablaCelda(resR->getString("FECHA_RECLAMO"), W_FECHA_R) << " | "
                 << tablaColorEstado(estado) << tablaCelda(estado, W_EST_R) << RESET << " | "
                 << tablaCelda(resR->getString("REGISTRO"), W_REG_R) << " | "
                 << tablaCelda(resR->getString("DESCRIPCION"), W_DESC) << "\n"
                 << lineaR << "\n";
        }
        if (!hayReclamos) cout << "[!] Esa garantia no tiene reclamos." << endl;
        drenarResultados(pReclamos.get());
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo consultar las garantias." << RESET << endl;
    }
}

static void ejecutarSubmenuGarantias() {
    int opcion = 0;
    while (true) {
        vector<const OpcionGarantia*> visibles = opcionesGarantiasVisibles();
        cout << "\n=== GARANTIAS ===" << endl;
        int n = 0;
        for (const OpcionGarantia* opcionGarantia : visibles) {
            cout << ++n << ". " << opcionGarantia->etiqueta << endl;
        }
        cout << "=================" << endl;
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            break;
        }
        if (opcion < 1 || opcion > (int)visibles.size()) {
            cout << ROJO << "Opcion no valida." << RESET << endl;
            continue;
        }
        const OpcionGarantia &elegido = *visibles[opcion - 1];
        if (elegido.accion == AccionGarantia::Volver) return;
        switch (elegido.accion) {
            case AccionGarantia::Registrar: garantiaRegistrarUI(); break;
            case AccionGarantia::Reclamar:  reclamoRegistrarUI(); break;
            case AccionGarantia::Asignar:   asignarTecnicoUI(); break;
            case AccionGarantia::Avance:    avanceReparacionUI(); break;
            case AccionGarantia::Finalizar: reclamoFinalizarUI(); break;
            case AccionGarantia::Consultar: consultarGarantiasUI(); break;
            case AccionGarantia::Volver:    break;
        }
        pausar();
    }
}

static void historialVentaUI() {
    cout << "\n--- HISTORIAL DE VENTA ---" << endl;
    try {
        // (07/11/2026) Enter lista el historial de todas las ventas; un ID
        // puntual filtra a esa venta (P_ID_VENTA = 0 en el SP).
        // (15/11/2026) Paginado de 10 en 10. SP_HISTORIAL_VENTA (21) no tiene
        // LIMIT: devolvia el historial COMPLETO y la pantalla no tenia forma de
        // parar. Se usa la variante con filtro entero del paginador, que ya
        // agrega pagina y porPagina detras de P_ID_VENTA.
        double dTodas = 0.0;
        int vHist = (int)leerNumeroConIntentos("ID venta (Enter = todas): ",
                                               0, 999999999, &dTodas);
        const size_t W_VEN = 6, W_FEC = 19, W_EST = 10, W_EMP = 15, W_MOT = 30;
        const size_t ANCHO = W_VEN + W_FEC + W_EST * 2 + W_EMP + W_MOT + 5 * 3;
        cout << "\n"
             << tablaCelda("VENTA", W_VEN) << " | "
             << tablaCelda("FECHA", W_FEC) << " | "
             << tablaCelda("DE", W_EST) << " | "
             << tablaCelda("A", W_EST) << " | "
             << tablaCelda("EMPLEADO", W_EMP) << " | "
             << tablaCelda("MOTIVO", W_MOT) << "\n"
             << tablaLinea(ANCHO) << "\n";

        const int hay = mostrarPaginadoSPCon(
            "CALL SP_HISTORIAL_VENTA_PAGINADO(?, ?, ?)",
            "CALL SP_CONTAR_HISTORIAL_VENTA(?)",
            [&](sql::PreparedStatement *ps, unsigned int &n) {
                ps->setInt(n++, vHist);
            },
            [=](sql::ResultSet *res) {
                string ant;
                try { ant = res->getString("ESTADO_ANTERIOR"); } catch (...) { ant = "---"; }
                string nuevo = res->getString("ESTADO_NUEVO");
                string motivo;
                try { motivo = res->isNull("MOTIVO") ? "" : res->getString("MOTIVO"); } catch (...) { motivo = ""; }
                cout << tablaCelda(to_string(res->getInt("ID_VENTA")), W_VEN) << " | "
                     << tablaCelda(res->getString("FECHA"), W_FEC) << " | "
                     << tablaColorEstado(ant) << tablaCelda(ant, W_EST) << RESET << " | "
                     << tablaColorEstado(nuevo) << tablaCelda(nuevo, W_EST) << RESET << " | "
                     << tablaCelda(res->getString("EMPLEADO"), W_EMP) << " | "
                     << tablaCelda(motivo, W_MOT) << "\n"
                     << tablaLinea(ANCHO) << "\n";
            });

        if (hay == 0) cout << "[!] Sin historial." << endl;
    } catch (const CancelarOperacionException &e) {
        cout << "\n[!] " << e.what() << endl;
    } catch (const exception &) {
        cout << ROJO << "No se pudo ver el historial." << RESET << endl;
    }
}

void ejecutarSubmenuVentas() {
    int opcion = 0;
    while (true) {
        vector<const OpcionVenta*> visibles = opcionesVisibles();
        imprimirMenuVentas(visibles);
        cout << AZUL << "Seleccione una opcion: " << RESET;
        if (!leerOpcionMenu(opcion)) {
            cout << "\n[!] Entrada agotada. Saliendo del menu." << endl;
            break;
        }
        if (opcion < 1 || opcion > (int)visibles.size()) {
            cout << ROJO << "Opcion no valida." << RESET << endl;
            continue;
        }

        const OpcionVenta& elegido = *visibles[opcion - 1];
        switch (elegido.accion) {
            case AccionVenta::VentaRapida:      ventaRapida(); break;
            case AccionVenta::VerVentaIVA:      verVentaConIVA(); break;
            case AccionVenta::CancelarVenta:    cancelarVentaUI(); break;
            case AccionVenta::AnularPago:       anularPagoUI(); break;
            case AccionVenta::Devolucion:       devolucionVentaUI(); break;
            case AccionVenta::ReporteRango:     reporteVentasUI(); break;
            case AccionVenta::CierreCaja:       cierreCajaUI(); break;
            case AccionVenta::Ganancias:        verGananciasUI(); break;
            case AccionVenta::CobrarVenta:      cobrarVentaUI(); break;
            case AccionVenta::ReportePeriodo:   reportePeriodoUI(); break;
            case AccionVenta::GananciasPeriodo: reportePeriodoGananciaUI(); break;
            case AccionVenta::Garantias:        ejecutarSubmenuGarantias(); break;
            case AccionVenta::Historial:        historialVentaUI(); break;
            case AccionVenta::ExportarWeb:      exportarDatosWeb(); break;
            case AccionVenta::CobrarCuota:      cobrarCuotaUI(); break;
            case AccionVenta::ReimprimirRecibo: reimprimirReciboUI(); break;
            case AccionVenta::ReversarAbono:    reversarAbonoUI(); break;
            case AccionVenta::CarteraCredito:   verCarteraCreditoUI(); break;
            case AccionVenta::EstadoCuentaCredito: verEstadoCuentaCreditoUI(); break;
            case AccionVenta::CotizarCredito:   cotizarFinanciamientoUI(); break;
            case AccionVenta::AsignarFactura:   asignarFacturaVentaUI(); break;
            case AccionVenta::FijarTopeCredito: fijarTopeCreditoUI(); break;
            case AccionVenta::ReglasCredito:    reglasCreditoUI(); break;
        case AccionVenta::Volver:           return;
        }
        pausar();
    }
}
