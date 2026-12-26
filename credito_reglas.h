#ifndef CREDITO_REGLAS_H
#define CREDITO_REGLAS_H

// ---------------------------------------------------------------------------
// (odd reglas-credito, T2 / S6) Ventas -> "Reglas de credito" (CREDITO_POLITICAS).
//
// Submenu: Ver politica vigente; Editar borrador (crea o retoma el borrador y abre su
// menu: cambiar valores, agregar, cambiar y borrar tasas, validar, publicar, descartar);
// Promociones (listar, crear, ver o administrar una: editar, tabla de tasas, validar, activar,
// desactivar, acortar, borrar; odd promociones-credito, T2 / S1-S4).
// Toda regla la decide la base (45_SP_*_BORRADOR_*); la pantalla solo pide datos, muestra
// rangos en forma humana (inclusivos) y muestra los mensajes de la base tal cual.
// ---------------------------------------------------------------------------

void reglasCreditoUI();

#endif
