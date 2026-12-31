-- Aplicar solo después de la migración de marca y de verificar su estado.
-- Alcance autorizado: EXECUTE de las tres rutinas nuevas a las dos cuentas balbu_app.
GRANT EXECUTE ON PROCEDURE BALBU_TECH.45_SP_CREAR_PROMOCION_V2 TO 'balbu_app'@'localhost';
GRANT EXECUTE ON PROCEDURE BALBU_TECH.45_SP_CREAR_PROMOCION_V2 TO 'balbu_app'@'%';
GRANT EXECUTE ON PROCEDURE BALBU_TECH.45_SP_EDITAR_PROMOCION_V2 TO 'balbu_app'@'localhost';
GRANT EXECUTE ON PROCEDURE BALBU_TECH.45_SP_EDITAR_PROMOCION_V2 TO 'balbu_app'@'%';
GRANT EXECUTE ON PROCEDURE BALBU_TECH.45_SP_LISTAR_MARCAS_PROMOCION TO 'balbu_app'@'localhost';
GRANT EXECUTE ON PROCEDURE BALBU_TECH.45_SP_LISTAR_MARCAS_PROMOCION TO 'balbu_app'@'%';
