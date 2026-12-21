-- T7b S27: revertir; aplicar manualmente a una base existente; repetible.
-- 45_SP_MONTO_MAXIMO_FIAR dice cuanto se le puede fiar al cliente al guardar su
-- perfil (redondeado hacia abajo a 500). Exige CREDITO_VENDER (perfil sensible).
-- Despues de aplicar o revertir:
--   python3 db/injectar-guardas.py <DB> --aplicar
--   bash db/aplicar-grants.sh <DB>
--   bash db/verificar-esquema.sh
SET NAMES utf8mb4;
DROP PROCEDURE IF EXISTS 45_SP_MONTO_MAXIMO_FIAR;
DELETE FROM PERMISO_POR_RUTINA WHERE RUTINA = '45_SP_MONTO_MAXIMO_FIAR';
