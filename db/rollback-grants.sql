-- ROLLBACK de db/grant-minimos.sql (03/11/2026)
-- Privilegios de balbu_app ANTES del recorte, por esquema. Correr con root.
-- (06/12/2026) Los EXECUTE por rutina que deja grant-minimos.sql no se tocan
-- aca (viven en mysql.procs_priv y el REVOKE de esquema no los ve). Con el
-- EXECUTE de esquema de abajo quedan redundantes; si se quieren borrar, correr
-- antes `REVOKE ALL PRIVILEGES ON PROCEDURE|FUNCTION <esquema>.<rutina> FROM ...`
-- por cada fila de mysql.procs_priv de balbu_app en ese esquema.
REVOKE ALL PRIVILEGES ON `__DB__`.* FROM 'balbu_app'@'%';
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE TEMPORARY TABLES, EXECUTE, SHOW VIEW
  ON `__DB__`.* TO 'balbu_app'@'%';
FLUSH PRIVILEGES;
