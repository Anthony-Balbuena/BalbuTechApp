#ifndef DATABASE_H
#define DATABASE_H

#include <string>
#include <mysql_connection.h>
#include <cppconn/prepared_statement.h>
#include <cppconn/connection.h>

// Variable global de conexión accesible en todo el proyecto
extern sql::Connection *globalCon;

// Prototipos de base de datos
void inicializarConexion();
std::string Recogermensaje(sql::PreparedStatement *pstmt);
std::string generarClaveIdempotencia();
std::string obtenerClaveIdempotencia(const std::string &identidadSolicitud);
bool confirmarClaveIdempotencia(const std::string &identidadSolicitud);
void mostrarCategoriasYMarcas();

// Drena los result-sets que deja pendiente un CALL (si no, la proxima
// query falla con "Commands out of sync"). Inofensivo en SELECTs simples.
void drenarResultados(sql::PreparedStatement *pstmt);
void drenarResultados(sql::Statement *stmt);

// Pausa "Presione Enter para volver": para leer el resultado antes de
// que el submenú se redibuje.
void pausar();

#endif
