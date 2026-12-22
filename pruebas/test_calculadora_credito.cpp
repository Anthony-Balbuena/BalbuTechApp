// Pruebas de la calculadora de credito (calculadora_credito.h, dinero.h).
// Sin base de datos: las compila y corre db/test-calculadora-credito.sh.
// Cada caso cita la regla de odd/tasks/credito-cuotas.md que cubre.

#include <climits>
#include <iostream>
#include <string>
#include <vector>

#include "../calculadora_credito.h"
#include "../dinero.h"

static int fallos = 0;
static int casos = 0;

template <typename A, typename B>
static void igual(const A &obtenido, const B &esperado, const std::string &que)
{
    ++casos;
    if (obtenido == esperado) {
        std::cout << "OK: " << que << "\n";
    } else {
        ++fallos;
        std::cerr << "FALLO: " << que << "\n";
    }
}

static void igualFecha(const Fecha &f, const std::string &esperada,
                       const std::string &que)
{
    igual(formatearFecha(f), esperada, que + " (" + formatearFecha(f) + ")");
}

static Centavos sumaCapital(const std::vector<Cuota> &cs)
{
    Centavos s = 0;
    for (const Cuota &c : cs) s += c.capital;
    return s;
}

static Centavos sumaInteres(const std::vector<Cuota> &cs)
{
    Centavos s = 0;
    for (const Cuota &c : cs) s += c.interes;
    return s;
}

static void pruebasDinero()
{
    igual(formatearMonto(690193), std::string("6901.93"), "S1 formato 6901.93");
    igual(formatearMonto(5), std::string("0.05"), "S1 formato 0.05");
    igual(formatearMonto(-5), std::string("-0.05"), "S1 formato -0.05");
    igual(formatearMonto(0), std::string("0.00"), "S1 formato 0.00");
    igual(formatearMonto(LLONG_MIN), std::string("-92233720368547758.08"),
          "S1 formato INT64_MIN sin desborde");
}

static void pruebasFechas()
{
    igual(esBisiesto(2024), true, "S5 2024 bisiesto");
    igual(esBisiesto(2000), true, "S5 2000 bisiesto");
    igual(esBisiesto(2100), false, "S5 2100 no bisiesto");
    igual(esBisiesto(2026), false, "S5 2026 no bisiesto");
    igual(diasDelMes(2028, 2), 29, "S5 febrero 2028 = 29");
    igual(diasDelMes(2026, 2), 28, "S5 febrero 2026 = 28");
    igual(diasDelMes(2026, 4), 30, "S5 abril = 30");
    igual(diasDelMes(2026, 12), 31, "S5 diciembre = 31");

    igual(cantidadCuotas(6, Frecuencia::Mensual), 6, "S15 6 meses mensual = 6 cuotas");
    igual(cantidadCuotas(6, Frecuencia::Quincenal), 12, "S15 6 meses quincenal = 12 cuotas");

    // Mensual: mismo dia; si el mes no lo tiene, su ultimo dia. Se ancla al
    // dia original (31), no al vencimiento anterior (28).
    auto m = calcularVencimientos({2026, 1, 31}, 3, Frecuencia::Mensual);
    igual(m.size(), size_t(3), "S5 mensual desde 31/01: 3 vencimientos");
    if (m.size() == 3) {
        igualFecha(m[0], "2026-02-28", "S5 mensual 31/01 -> fin de febrero");
        igualFecha(m[1], "2026-03-31", "S5 mensual vuelve al 31 en marzo");
        igualFecha(m[2], "2026-04-30", "S5 mensual abril cierra el 30");
    }
    auto b = calcularVencimientos({2028, 1, 30}, 1, Frecuencia::Mensual);
    if (b.size() == 1) igualFecha(b[0], "2028-02-29", "S5 mensual febrero bisiesto");
    else igual(b.size(), size_t(1), "S5 mensual bisiesto: 1 vencimiento");
    auto y = calcularVencimientos({2027, 12, 15}, 2, Frecuencia::Mensual);
    if (y.size() == 2) {
        igualFecha(y[0], "2028-01-15", "S5 mensual cruza de anio");
        igualFecha(y[1], "2028-02-15", "S5 mensual segundo mes del anio nuevo");
    } else {
        igual(y.size(), size_t(2), "S5 mensual cruce de anio: 2 vencimientos");
    }

    // Quincenal: dias 15 y fin de mes, nunca el mismo dia de la venta.
    auto q = calcularVencimientos({2026, 12, 10}, 4, Frecuencia::Quincenal);
    igual(q.size(), size_t(4), "S5 quincenal: 4 vencimientos");
    if (q.size() == 4) {
        igualFecha(q[0], "2026-12-15", "S5 quincenal primero el 15");
        igualFecha(q[1], "2026-12-31", "S5 quincenal fin de diciembre");
        igualFecha(q[2], "2027-01-15", "S5 quincenal cruza de anio");
        igualFecha(q[3], "2027-01-31", "S5 quincenal fin de enero");
    }
    auto q15 = calcularVencimientos({2026, 12, 15}, 1, Frecuencia::Quincenal);
    if (q15.size() == 1) igualFecha(q15[0], "2026-12-31", "S5 venta el 15 -> primera a fin de mes");
    else igual(q15.size(), size_t(1), "S5 venta el 15: 1 vencimiento");
    auto qfin = calcularVencimientos({2026, 12, 31}, 1, Frecuencia::Quincenal);
    if (qfin.size() == 1) igualFecha(qfin[0], "2027-01-15", "S5 venta a fin de mes -> 15 siguiente");
    else igual(qfin.size(), size_t(1), "S5 venta a fin de mes: 1 vencimiento");
    auto qf28 = calcularVencimientos({2028, 2, 1}, 2, Frecuencia::Quincenal);
    if (qf28.size() == 2) igualFecha(qf28[1], "2028-02-29", "S5 quincenal fin de febrero bisiesto");
    else igual(qf28.size(), size_t(2), "S5 quincenal febrero bisiesto: 2 vencimientos");
    auto qf26 = calcularVencimientos({2026, 2, 1}, 2, Frecuencia::Quincenal);
    if (qf26.size() == 2) igualFecha(qf26[1], "2026-02-28", "S5 quincenal fin de febrero comun");
    else igual(qf26.size(), size_t(2), "S5 quincenal febrero comun: 2 vencimientos");
}

static void pruebasCuotas()
{
    // S3: ejemplo de la especificacion, sin interes.
    ResultadoCuotas r = calcularCuotas({4000000, 6, Frecuencia::Mensual, 0, {2026, 1, 31}});
    igual(r.ok, true, "S3 sin interes: plan valido");
    igual(r.cuotas.size(), size_t(6), "S3 seis cuotas");
    if (r.cuotas.size() == 6) {
        bool cincoIguales = true;
        for (int i = 0; i < 5; ++i)
            cincoIguales = cincoIguales && r.cuotas[i].total() == 666667 && r.cuotas[i].interes == 0;
        igual(cincoIguales, true, "S3 cuotas 1-5 = 6666.67 sin interes");
        igual(formatearMonto(r.cuotas[5].total()), std::string("6666.65"), "S3 ultima cuota = 6666.65");
        igual(sumaCapital(r.cuotas), Centavos(4000000), "S14.1 suma de cuotas = capital exacto");
        igual(r.cuotas[0].numero, 1, "S3 numeracion arranca en 1");
        igual(r.cuotas[5].numero, 6, "S3 numeracion termina en 6");
        igualFecha(r.cuotas[0].vencimiento, "2026-02-28", "S5 plan usa el calendario mensual");
    }

    // S4: ejemplo dorado amortizado, mensual.
    ResultadoCuotas a = calcularCuotas({4000000, 6, Frecuencia::Mensual, 12 * TASA_UNIDAD, {2026, 1, 15}});
    igual(a.ok, true, "S4 amortizado: plan valido");
    igual(a.cuotas.size(), size_t(6), "S4 seis cuotas");
    if (a.cuotas.size() == 6) {
        bool iguales = true;
        for (int i = 0; i < 5; ++i) iguales = iguales && a.cuotas[i].total() == 690193;
        igual(iguales, true, "S4 cuotas 1-5 = 6901.93");
        igual(formatearMonto(a.cuotas[5].total()), std::string("6901.97"), "S4 ultima cuota = 6901.97");
        igual(formatearMonto(a.cuotas[0].interes), std::string("400.00"), "S4 interes cuota 1 = saldo x 1%");
        igual(formatearMonto(sumaInteres(a.cuotas)), std::string("1411.62"), "S4 interes total = 1411.62");
        igual(sumaCapital(a.cuotas), Centavos(4000000), "S4 capital amortizado = capital");
    }

    // S4 + S15: quincenal, r = tasa / 24, 6 meses = 12 cuotas.
    ResultadoCuotas q = calcularCuotas({4000000, 6, Frecuencia::Quincenal, 12 * TASA_UNIDAD, {2026, 12, 10}});
    igual(q.ok, true, "S4 quincenal: plan valido");
    igual(q.cuotas.size(), size_t(12), "S15 quincenal 6 meses = 12 cuotas");
    if (q.cuotas.size() == 12) {
        igual(formatearMonto(q.cuotas[0].total()), std::string("3442.66"), "S4 quincenal cuota = 3442.66");
        igual(formatearMonto(q.cuotas[0].interes), std::string("200.00"), "S4 quincenal interes 1 = saldo x 0.5%");
        igual(formatearMonto(q.cuotas[11].total()), std::string("3442.64"), "S4 quincenal ultima = 3442.64");
        igual(formatearMonto(sumaInteres(q.cuotas)), std::string("1311.90"), "S4 quincenal interes total = 1311.90");
        igual(sumaCapital(q.cuotas), Centavos(4000000), "S4 quincenal capital = capital");
        igualFecha(q.cuotas[1].vencimiento, "2026-12-31", "S5 plan usa el calendario quincenal");
    }

    // Rechazos: nunca un plan con cuota <= 0 ni datos fuera de rango.
    auto rechaza = [](const CondicionesCredito &c, const std::string &que) {
        ResultadoCuotas x = calcularCuotas(c);
        igual(x.ok == false && !x.error.empty() && x.cuotas.empty(), true, que);
    };
    rechaza({0, 6, Frecuencia::Mensual, 0, {2026, 1, 1}}, "rechaza capital 0");
    rechaza({-100, 6, Frecuencia::Mensual, 0, {2026, 1, 1}}, "rechaza capital negativo");
    rechaza({100000, 0, Frecuencia::Mensual, 0, {2026, 1, 1}}, "rechaza plazo 0");
    rechaza({100000, 6, Frecuencia::Mensual, -1, {2026, 1, 1}}, "rechaza tasa negativa");
    rechaza({3, 6, Frecuencia::Mensual, 0, {2026, 1, 1}}, "rechaza cuotas de 0 o negativas (3 centavos en 6)");
    rechaza({1000000000000LL, 6, Frecuencia::Mensual, 0, {2026, 1, 1}}, "rechaza capital mayor que DECIMAL(12,2)");
    rechaza({100000, 6, Frecuencia::Mensual, 0, {2026, 13, 1}}, "rechaza fecha de venta invalida");
    rechaza({100000, 6, Frecuencia::Mensual, 0, {2026, 2, 30}}, "rechaza 30 de febrero");

    ResultadoCuotas tope = calcularCuotas({999999999999LL, 12, Frecuencia::Mensual, 100 * TASA_UNIDAD, {2026, 1, 1}});
    igual(tope.ok && sumaCapital(tope.cuotas) == 999999999999LL, true,
          "capital maximo DECIMAL(12,2) al 100% sin desborde");
}

static std::vector<FilaTasa> matrizEjemplo()
{
    // La tabla de ejemplo del plan: plazo [1,4) [4,7) [7,13) x inicial
    // [20,30) [30,50) [50,+).
    return {
        {1, 1, 4, 2000, 3000, 0},
        {2, 1, 4, 3000, 5000, 0},
        {3, 1, 4, 5000, std::nullopt, 0},
        {4, 4, 7, 2000, 3000, 18 * TASA_UNIDAD},
        {5, 4, 7, 3000, 5000, 15 * TASA_UNIDAD},
        {6, 4, 7, 5000, std::nullopt, 12 * TASA_UNIDAD},
        {7, 7, 13, 2000, 3000, 24 * TASA_UNIDAD},
        {8, 7, 13, 3000, 5000, 20 * TASA_UNIDAD},
        {9, 7, 13, 5000, std::nullopt, 16 * TASA_UNIDAD},
    };
}

static int idFila(const ResultadoTasa &r)
{
    return (r.estado == EstadoTasa::Encontrada && r.fila) ? r.fila->id : -1;
}

static void pruebasTasa()
{
    const auto m = matrizEjemplo();
    igual(idFila(seleccionarTasa(m, 6, 1500000, 5000000)), 5, "S15 30% exacto cae en 30-49 (inferior incluido)");
    igual(idFila(seleccionarTasa(m, 6, 1499999, 5000000)), 4, "S15 29.99998% cae en 20-29 (superior excluido)");
    igual(idFila(seleccionarTasa(m, 4, 1000000, 5000000)), 4, "S15 plazo 4 entra en 4-6");
    igual(idFila(seleccionarTasa(m, 3, 1000000, 5000000)), 1, "S15 plazo 3 entra en 1-3");
    igual(idFila(seleccionarTasa(m, 12, 4000000, 5000000)), 9, "S15 80% sin tope en 7-12");
    igual(idFila(seleccionarTasa(m, 12, 5000000, 5000000)), 9, "S15 inicial 100% sin tope");
    igual(seleccionarTasa(m, 6, 1500000, 5000000).fila.value_or(FilaTasa{}).tasaAnual,
          15 * TASA_UNIDAD, "S15 devuelve la tasa de la fila");

    auto noFin = [&](const ResultadoTasa &r, const std::string &que) {
        igual(r.estado == EstadoTasa::NoFinanciable && !r.fila, true, que);
    };
    noFin(seleccionarTasa(m, 13, 2500000, 5000000), "S15 plazo 13 fuera de la tabla");
    noFin(seleccionarTasa(m, 6, 500000, 5000000), "S15 inicial 10% fuera de la tabla");
    // 10000.00 sobre 50000.01 es 19.99996%: comparacion exacta, sin redondear.
    noFin(seleccionarTasa(m, 6, 1000000, 5000001), "S15 un centavo bajo 20% no se redondea");
    noFin(seleccionarTasa(m, 0, 2500000, 5000000), "S15 plazo 0");
    noFin(seleccionarTasa(m, 6, 2500000, 0), "S15 precio 0");
    noFin(seleccionarTasa(m, 6, -1, 5000000), "S15 inicial negativa");
    noFin(seleccionarTasa(m, 6, 5000001, 5000000), "S15 inicial mayor que el precio");
    noFin(seleccionarTasa({}, 6, 2500000, 5000000), "S15 matriz vacia");

    auto solapada = m;
    solapada.push_back({10, 5, 6, 2500, 3500, 9 * TASA_UNIDAD});
    ResultadoTasa amb = seleccionarTasa(solapada, 5, 1500000, 5000000);
    igual(amb.estado == EstadoTasa::Ambigua && !amb.fila, true, "S15 filas solapadas = Ambigua, no adivina");
}

// (C3-B) Avisos de la revision de C1 y helpers que usa la pantalla del fiado.
static void pruebasC3()
{
    // R3-001 de C1: un valor de Frecuencia fuera del enum se rechaza.
    ResultadoCuotas f = calcularCuotas({100000, 6, static_cast<Frecuencia>(7), 0, {2026, 1, 1}});
    igual(f.ok == false && f.error == "La frecuencia debe ser mensual o quincenal." && f.cuotas.empty(), true,
          "S5 frecuencia invalida se rechaza");
    igual(cantidadCuotas(6, static_cast<Frecuencia>(7)), 0, "S5 cantidadCuotas de frecuencia invalida = 0");
    // R3-002 de C1: formatearFecha no inventa una fecha.
    igual(formatearFecha({2026, 2, 30}), std::string(""), "formatearFecha de 30 de febrero = vacio");
    igual(formatearFecha({2026, 13, 1}), std::string(""), "formatearFecha de mes 13 = vacio");
    // Aviso del verificador: ningun vencimiento despues del anio 9999.
    ResultadoCuotas y = calcularCuotas({100000, 1, Frecuencia::Mensual, 0, {9999, 12, 31}});
    igual(y.ok == false && y.error == "El plazo termina despues del anio 9999.", true,
          "un plazo que pasa del anio 9999 se rechaza");

    // parsearDecimal: los DECIMAL de la base, exactos y sin double.
    std::int64_t v = 0;
    igual(parsearDecimal("12.375000", 6, v) && v == 12375000, true, "parsear tasa 12.375000 en micro");
    igual(parsearDecimal("3400.00", 2, v) && v == 340000, true, "parsear 3400.00 en centavos");
    igual(parsearDecimal("3400", 2, v) && v == 340000, true, "parsear 3400 sin decimales");
    igual(parsearDecimal("0.5", 2, v) && v == 50, true, "parsear 0.5 = 50 centavos");
    igual(parsearDecimal("-1.25", 2, v) && v == -125, true, "parsear negativo");
    igual(parsearDecimal("1.230", 2, v) && v == 123, true, "ceros de mas al final se aceptan");
    igual(parsearDecimal("1.235", 2, v), false, "mas decimales de los permitidos se rechaza");
    igual(parsearDecimal("", 2, v), false, "vacio se rechaza");
    igual(parsearDecimal("1,5", 2, v), false, "coma se rechaza");
    igual(parsearDecimal("12a", 2, v), false, "letras se rechazan");
    igual(parsearDecimal(".", 2, v), false, "un punto solo se rechaza");
    igual(parsearDecimal("99999999999999999999", 2, v), false, "desborde se rechaza");

    // cuotasJson: lo que recibe 45_SP_CREAR_FINANCIAMIENTO.
    ResultadoCuotas r = calcularCuotas({1000, 2, Frecuencia::Mensual, 0, {2026, 1, 31}});
    igual(cuotasJson(r.cuotas),
          std::string("[{\"numero\":1,\"vencimiento\":\"2026-02-28\",\"capital\":\"5.00\",\"interes\":\"0.00\"},"
                      "{\"numero\":2,\"vencimiento\":\"2026-03-31\",\"capital\":\"5.00\",\"interes\":\"0.00\"}]"),
          "cuotasJson arma el JSON del SP");
    igual(cuotasJson({}), std::string("[]"), "cuotasJson vacio");
}

static void pruebasDiaPago()
{
    auto fechas = [](Fecha venta, Frecuencia f, int dia,
                     const std::vector<std::string> &esperadas, const std::string &nombre) {
        const auto obtenidas = calcularVencimientos(venta, static_cast<int>(esperadas.size()), f, dia);
        igual(obtenidas.size(), esperadas.size(), nombre + " cantidad");
        for (size_t i = 0; i < obtenidas.size() && i < esperadas.size(); ++i)
            igualFecha(obtenidas[i], esperadas[i], nombre + " cuota " + std::to_string(i + 1));
    };
    fechas({2026, 12, 21}, Frecuencia::Mensual, 30, {"2027-01-30"}, "S37 compra 21/12");
    fechas({2026, 12, 5}, Frecuencia::Mensual, 30, {"2026-12-30"}, "S37 compra 05/12");
    fechas({2026, 12, 15}, Frecuencia::Mensual, 30, {"2026-12-30"}, "S37 exactamente 15 dias");
    fechas({2026, 12, 16}, Frecuencia::Mensual, 30,
           {"2027-01-30", "2027-02-28", "2027-03-30"}, "S37 14 dias y febrero comun");
    fechas({2027, 12, 16}, Frecuencia::Mensual, 30,
           {"2028-01-30", "2028-02-29", "2028-03-30"}, "S37 febrero bisiesto");
    fechas({2026, 3, 1}, Frecuencia::Mensual, 31,
           {"2026-03-31", "2026-04-30", "2026-05-31"}, "S37 dia 31 abril");
    fechas({2027, 12, 31}, Frecuencia::Mensual, 31,
           {"2028-01-31", "2028-02-29", "2028-03-31"}, "S37 dia 31 bisiesto");
    fechas({2026, 12, 31}, Frecuencia::Mensual, 31,
           {"2027-01-31", "2027-02-28", "2027-03-31"}, "S37 dia 31 comun");
    for (int diaVenta : {1, 8, 14, 15, 31})
        fechas({2026, 12, diaVenta}, Frecuencia::Quincenal, 30,
               {"2027-01-15", "2027-01-31", "2027-02-15", "2027-02-28"},
               "S37 quincenal venta dia " + std::to_string(diaVenta));
    fechas({2027, 12, 8}, Frecuencia::Quincenal, 1,
           {"2028-01-15", "2028-01-31", "2028-02-15", "2028-02-29"}, "S37 quincenal bisiesto");
    for (Frecuencia f : {Frecuencia::Mensual, Frecuencia::Quincenal}) {
        const auto anterior = calcularVencimientos({2026, 12, 1}, 4, f);
        const auto cero = calcularVencimientos({2026, 12, 1}, 4, f, 0);
        igual(cero == anterior, true, "S37 cero conserva calendario anterior");
        CondicionesCredito c{4000000, 6, f, 12 * TASA_UNIDAD, {2026, 12, 1}};
        const auto sin = calcularCuotas(c);
        c.diaPago = 30;
        const auto con = calcularCuotas(c);
        igual(sin.ok && con.ok && sin.cuotas.size() == con.cuotas.size(), true, "S37 planes validos");
        bool montosIguales = sin.cuotas.size() == con.cuotas.size();
        for (size_t i = 0; i < sin.cuotas.size() && i < con.cuotas.size(); ++i)
            montosIguales = montosIguales && sin.cuotas[i].capital == con.cuotas[i].capital &&
                            sin.cuotas[i].interes == con.cuotas[i].interes &&
                            sin.cuotas[i].total() == con.cuotas[i].total();
        igual(montosIguales, true, "S37 capital e interes no cambian");
        const auto calendario = calcularVencimientos(c.fechaVenta, static_cast<int>(con.cuotas.size()), f, 30);
        bool usaCalendario = calendario.size() == con.cuotas.size() && con.ok;
        for (size_t i = 0; i < calendario.size() && i < con.cuotas.size(); ++i)
            usaCalendario = usaCalendario && calendario[i] == con.cuotas[i].vencimiento;
        igual(usaCalendario, true, "S37 plan usa dia elegido");
        igual(con.ok && !con.cuotas.empty() &&
                  formatearFecha(con.cuotas[0].vencimiento) ==
                      (f == Frecuencia::Mensual ? "2026-12-30" : "2027-01-15"),
              true, "S37 plan transmite opcion a calendario");
        for (int invalido : {-1, 32}) {
            c.diaPago = invalido;
            const auto r = calcularCuotas(c);
            igual(!r.ok && r.error == "El dia de pago debe estar entre 1 y 31." && r.cuotas.empty(),
                  true, "S37 rechaza dia " + std::to_string(invalido));
        }
    }
}

int main()
{
    pruebasDiaPago();
    pruebasC3();
    pruebasDinero();
    pruebasFechas();
    pruebasCuotas();
    pruebasTasa();
    std::cout << (casos - fallos) << "/" << casos << " casos OK\n";
    return fallos == 0 ? 0 : 1;
}
