#!/usr/bin/env python3
"""Offline preflight and backup tests; all database clients are fakes."""
from pathlib import Path
import hashlib
import re
import subprocess
import os
import tempfile
import unittest

PASS = Path(__file__).resolve().with_name('pase-promociones-marca.sh')
NOT_READY = 'ERROR: pase de marca no esta listo; no ejecutar la migracion. Grants pendientes; respaldo no validado para restauracion.\n'
PREFLIGHT_ERROR = 'ERROR: no se pudo verificar la identidad de BALBU_TECH:3306.\n'
SCHEMA_ERROR = 'ERROR: no se pudieron verificar los prerequisitos de esquema.\n'
BACKUP_ERROR = 'ERROR: no se pudo guardar el respaldo completo; conservar evidencia.\n'
DIR_ERROR = 'ERROR: no se pudo crear el directorio privado del respaldo.\n'
SNAPSHOT_ERROR = 'ERROR: no se pudo capturar datos de credito; conservar evidencia.\n'
METADATA_ERROR = 'ERROR: no se pudo consultar la columna de marca; conservar evidencia.\n'
METADATA_QUERY = "SELECT COLUMN_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'PROMOCIONES_CREDITO' AND COLUMN_NAME = 'ID_MARCA';"
ACCOUNTS_QUERY = "SELECT HEX(CAST(User AS BINARY)), HEX(CAST(Host AS BINARY)) FROM mysql.user WHERE BINARY User = BINARY 'balbu_app' ORDER BY BINARY User, BINARY Host;"
ACCOUNTS_ERROR = 'ERROR: no se pudieron enumerar cuentas balbu_app; conservar evidencia.\n'
GRANTS_ERROR = 'ERROR: no se pudo obtener la huella de grants; conservar evidencia.\n'
RAW_SECRET = 'synthetic-auth-and-other-schema-secret'
COLUMNS = {
    'POLITICAS_CREDITO': 'ID_POLITICA NOMBRE INICIAL_MINIMA_PCT PLAZO_MAXIMO_MESES LIMITE_CLIENTE DIAS_GRACIA REQUIERE_APROBACION MONTO_APROBACION BLOQUEAR_SI_VENCIDO MORA_PCT INCREMENTO_TASA_PUNTOS INCREMENTO_TASA_MESES TOPE_FAVORABLE TOPE_ESTANDAR TOPE_ELEVADO CAPACIDAD_PCT VIGENTE ID_EMPLEADO_CREA FECHA_CREACION ESTADO BORRADOR_UNICO ID_EMPLEADO_PUBLICA FECHA_PUBLICACION',
    'PROMOCIONES_CREDITO': 'ID_PROMOCION NOMBRE FECHA_INICIO FECHA_FIN INICIAL_MINIMA_PCT PLAZO_MAXIMO_MESES ID_CATEGORIA ID_PRODUCTO ESTADO ID_EMPLEADO_CREA FECHA_CREACION ID_EMPLEADO_ESTADO FECHA_ESTADO FECHA_ULTIMO_CAMBIO',
    'TASAS_CREDITO': 'ID_TASA ID_POLITICA ID_PROMOCION PLAZO_MIN_MESES PLAZO_MAX_MESES INICIAL_MIN_PCT INICIAL_MAX_PCT TASA_ANUAL',
    'FINANCIAMIENTOS': 'ID_FINANCIAMIENTO ID_VENTA ID_CLIENTE ID_POLITICA PRECIO_TOTAL INICIAL CAPITAL TASA_ANUAL FRECUENCIA PLAZO_MESES FECHA_INICIO ESTADO CONDICIONES ID_EMPLEADO_CREA ID_EMPLEADO_APRUEBA FECHA_CREACION FECHA_APROBACION MORA_PCT DIAS_GRACIA',
    'FINANCIAMIENTO_LINEAS': 'ID_LINEA ID_FINANCIAMIENTO ID_DETALLE_VENTA MONTO ID_PROMOCION ID_TASA INICIAL_MINIMA_PCT PLAZO_MAXIMO_MESES TASA_ANUAL',
}
TABLES = tuple(COLUMNS)


class MigrationStructureTest(unittest.TestCase):
    def test_brand_runtime_grants_are_exactly_scoped(self):
        sql = (PASS.parent / 'migraciones/2027-01-04-promociones-marca-grants.sql').read_text()
        routines = ('45_SP_CREAR_PROMOCION_V2', '45_SP_EDITAR_PROMOCION_V2',
                    '45_SP_LISTAR_MARCAS_PROMOCION')
        hosts = ('localhost', '%')
        expected = {
            f"GRANT EXECUTE ON PROCEDURE BALBU_TECH.{routine} TO 'balbu_app'@'{host}';"
            for routine in routines for host in hosts
        }
        statements = {line.strip() for line in sql.splitlines() if line.strip().startswith('GRANT ')}
        self.assertEqual(statements, expected)
        self.assertEqual(len(statements), 6)
        self.assertNotRegex(sql, r'(?i)\b(REVOKE|ALL PRIVILEGES)\b|ON\s+\*')

    def test_routines_use_grant_preserving_replace(self):
        sql = (PASS.parent / 'migraciones/2027-01-04-promociones-marca.sql').read_text()
        names = '''45_SP_CONDICIONES_CREDITO 45_SP_COTIZAR_FINANCIAMIENTO
            45_SP_EVALUAR_TASA_CANDIDATA 45_SP_CREAR_FINANCIAMIENTO
            45_SP_VALIDAR_DATOS_PROMOCION 45_SP_PUEDE_CAMBIAR_PROMOCION
            45_SP_CALCULAR_CHOQUES_PROMOCION 45_SP_CREAR_PROMOCION_INTERNA
            45_SP_EDITAR_PROMOCION_INTERNA 45_SP_CREAR_PROMOCION_V2
            45_SP_EDITAR_PROMOCION_V2 45_SP_CREAR_PROMOCION
            45_SP_EDITAR_PROMOCION 45_SP_AGREGAR_TASA_PROMOCION
            45_SP_CAMBIAR_TASA_PROMOCION 45_SP_BORRAR_TASA_PROMOCION
            45_SP_VALIDAR_PROMOCION 45_SP_ACTIVAR_PROMOCION
            45_SP_DESACTIVAR_PROMOCION 45_SP_ACORTAR_PROMOCION
            45_SP_BORRAR_PROMOCION 45_SP_LISTAR_PROMOCIONES
            45_SP_LEER_PROMOCION 45_SP_LISTAR_MARCAS_PROMOCION'''.split()
        pattern = r'^CREATE OR REPLACE PROCEDURE (\w+)(?=\()'
        self.assertEqual(re.findall(pattern, sql, re.MULTILINE), names)
        self.assertNotRegex(sql, r'(?m)^DROP PROCEDURE\b|^CREATE PROCEDURE\b')
        # Reconstruct the old wrappers and pin all bytes, including routine bodies.
        original = re.sub(pattern, lambda m: f'DROP PROCEDURE IF EXISTS {m[1]} //\nCREATE PROCEDURE {m[1]}',
                          sql, flags=re.MULTILINE)
        self.assertEqual(hashlib.sha256(original.encode()).hexdigest(),
                         'e5ce91d4ec5d2d06cc4a9992c41a713f6bff6e5de9cf2a127fbcecb913e2eebb')

class BackupTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        bindir = self.root / 'bin'
        bindir.mkdir()
        self.events = self.root / 'events'
        mariadb = bindir / 'mariadb'
        mariadb.write_text('''#!/bin/sh
printf '%s\\n' "mariadb $*" >> "$FAKE_EVENTS"
case "$*" in *--protocol=SOCKET*) ;; *) [ "$MYSQL_PWD" = fake-secret ] || exit 98 ;; esac
case "$*" in
  *'--execute=SELECT DATABASE(), @@port;'*) printf '%s\\n' "$FAKE_IDENTITY"; exit "$FAKE_IDENTITY_EXIT" ;;
  *'--execute=SHOW CREATE TABLE BALBU_TECH.PROMOCIONES_CREDITO;'*)
    [ "$FAKE_SHOW_EXIT" = 0 ] || exit "$FAKE_SHOW_EXIT"
    printf '%s\\n' 'PROMOCIONES_CREDITO synthetic-private-ddl'
    printf '%s\\n' "$FAKE_SCHEMA"; exit "$FAKE_SCHEMA_EXIT" ;;
  *'--execute=SELECT DATABASE() = '*) printf '%s\\n' "$FAKE_SCHEMA"; exit "$FAKE_SCHEMA_EXIT" ;;
  *'--execute=SELECT COLUMN_NAME FROM information_schema.COLUMNS '*) printf '%s' "$FAKE_METADATA"; exit "$FAKE_METADATA_EXIT" ;;
  *'--execute=SELECT HEX(CAST(User AS BINARY)), HEX(CAST(Host AS BINARY)) FROM mysql.user '*) printf '%s' "$FAKE_ACCOUNTS"; printf '%s\\n' 'fake-secret' >&2; exit "$FAKE_ACCOUNTS_EXIT" ;;
  *'--execute=SHOW GRANTS FOR '* )
    case "$*" in *"@'localhost';"*) grants=${FAKE_GRANTS_LOCALHOST-$FAKE_GRANTS} ;; *) grants=$FAKE_GRANTS ;; esac
    printf '%s' "$grants"; printf '%s' "$grants" >&2; exit "$FAKE_GRANTS_EXIT" ;;
  *'--execute=SELECT HEX(CAST(ID_PROMOCION AS BINARY)), HEX(CAST(ID_MARCA AS BINARY)) FROM PROMOCIONES_CREDITO ORDER BY ID_PROMOCION;'*) printf '%s' "$FAKE_BRAND_ROWS"; exit "$FAKE_BRAND_EXIT" ;;
  *'--execute=SELECT '*)
    for table in POLITICAS_CREDITO PROMOCIONES_CREDITO TASAS_CREDITO FINANCIAMIENTOS FINANCIAMIENTO_LINEAS; do
      case "$*" in *" FROM $table ORDER BY "*)
        printf '%s' "$FAKE_ROWS"
        [ "$table" != "$FAKE_FAIL_TABLE" ] || exit 1
        exit 0 ;;
      esac
    done
    exit 99 ;;
  *) exit 99 ;;
esac
''')
        dump = bindir / 'mariadb-dump'
        dump.write_text('''#!/bin/sh
printf '%s\\n' "dump $*" >> "$FAKE_EVENTS"
case "$*" in *--protocol=SOCKET*) ;; *) [ "$MYSQL_PWD" = fake-secret ] || exit 98 ;; esac
printf '%s' "$FAKE_DUMP"
printf '%s\\n' 'fake-secret' >&2
exit "$FAKE_DUMP_EXIT"
''')
        digest = bindir / 'sha256sum'
        digest.write_text('''#!/bin/sh
[ "$FAKE_DIGEST_EXIT" = 0 ] || exit "$FAKE_DIGEST_EXIT"
exec /usr/bin/sha256sum "$@"
''')
        sudo = bindir / 'sudo'
        sudo.write_text('''#!/bin/sh
[ "$1" = -n ] || exit 99
[ -z "${MYSQL_PWD+x}" ] || exit 97
[ -z "${DB_ADMIN_PASSWORD+x}" ] || exit 96
shift
exec "$@"
''')
        ss = bindir / 'ss'
        ss.write_text('''#!/bin/sh
printf '%s\\n' "ss $*" >> "$FAKE_SS_EVENTS"
count=$(wc -l < "$FAKE_SS_EVENTS")
[ "$FAKE_SS_FAIL" = 0 ] || exit 1
[ "$FAKE_SS_CHANGE_AT" = 0 ] || [ "$count" -lt "$FAKE_SS_CHANGE_AT" ] || exit 1
if [ "$FAKE_PID_CHANGE_AT" != 0 ] && [ "$count" -ge "$FAKE_PID_CHANGE_AT" ]; then
  FAKE_TCP=$FAKE_TCP_CHANGED
  FAKE_UNIX=$FAKE_UNIX_CHANGED
fi
case "$*" in
  *-ltnp*) printf '%s\\n' "$FAKE_TCP" ;;
  *-lxnp*) printf '%s\\n' "$FAKE_UNIX" ;;
  *) exit 1 ;;
esac
''')
        for client in (mariadb, dump, digest, sudo, ss):
            client.chmod(0o755)
        self.output = self.root / 'output'
        self.env = {'PATH': str(bindir) + ':/usr/bin:/bin', 'HOME': str(self.root),
                    'FAKE_EVENTS': str(self.events), 'FAKE_IDENTITY': 'BALBU_TECH\t3306',
                    'FAKE_IDENTITY_EXIT': '0', 'FAKE_SCHEMA': '1', 'FAKE_SCHEMA_EXIT': '0', 'FAKE_SHOW_EXIT': '0',
                    'FAKE_DUMP': '-- fake dump\n-- Dump completed\n', 'FAKE_DUMP_EXIT': '0',
                    'FAKE_ROWS': '31\tNULL\t4E554C4C\t\n32\t00\t\t4142\n', 'FAKE_FAIL_TABLE': '',
                    'FAKE_METADATA': '', 'FAKE_METADATA_EXIT': '0',
                    'FAKE_BRAND_ROWS': '31\tNULL\n32\t3132\n', 'FAKE_BRAND_EXIT': '0',
                    'FAKE_ACCOUNTS': '62616C62755F617070\t25\n62616C62755F617070\t6C6F63616C686F7374\n',
                    'FAKE_ACCOUNTS_EXIT': '0',
                    'FAKE_GRANTS': 'GRANT USAGE IDENTIFIED BY ' + RAW_SECRET + '\nGRANT SELECT ON other_schema.* ' + RAW_SECRET + '\n',
                    'FAKE_GRANTS_EXIT': '0', 'FAKE_DIGEST_EXIT': '0',
                    'DB_HOST': '127.0.0.1', 'DB_PORT': '3306', 'DB_NAME': 'BALBU_TECH',
                    'DB_ADMIN_USER': 'fake-admin', 'DB_ADMIN_PASSWORD': 'fake-secret',
                    'PASE_APP_CERRADA': 'SI', 'PASE_DIR': str(self.output),
                    'FAKE_SS_EVENTS': str(self.root / 'ss-events'), 'FAKE_SS_FAIL': '0', 'FAKE_SS_CHANGE_AT': '0', 'FAKE_PID_CHANGE_AT': '0',
                    'FAKE_TCP_CHANGED': f'LISTEN 0 80 127.0.0.1:3306 127.0.0.1:* users:(("mariadbd",pid={os.getppid()},fd=131))',
                    'FAKE_UNIX_CHANGED': f'u_str LISTEN 0 80 /run/mysqld/mysqld.sock 123 * 0 users:(("mariadbd",pid={os.getppid()},fd=133))',
                    'FAKE_TCP': f'LISTEN 0 80 127.0.0.1:3306 127.0.0.1:* users:(("mariadbd",pid={os.getpid()},fd=131))',
                    'FAKE_UNIX': f'u_str LISTEN 0 80 /run/mysqld/mysqld.sock 123 * 0 users:(("mariadbd",pid={os.getpid()},fd=133))'}

    def run_pass(self, **overrides):
        env = dict(self.env, **overrides)
        result = subprocess.run(['/bin/bash', str(PASS)], cwd=self.root, env=env,
                                stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
        calls = self.events.read_text().splitlines() if self.events.exists() else []
        self.assertNotIn('fake-secret', result.stdout + result.stderr + '\n'.join(calls))
        forbidden = [RAW_SECRET, 'GRANT USAGE IDENTIFIED BY', 'GRANT SELECT ON other_schema.*', 'synthetic-private-ddl']
        if env['FAKE_GRANTS']:
            forbidden.append(env['FAKE_GRANTS'])
        exposed = result.stdout + result.stderr + '\n'.join(calls)
        for value in forbidden:
            self.assertNotIn(value, exposed)
        if self.output.exists():
            for artifact in self.output.iterdir():
                for value in forbidden:
                    self.assertNotIn(value.encode(), artifact.read_bytes())
        for call in calls:
            self.assertFalse(any(x in call.upper() for x in ('--EXECUTE=ALTER ', '--EXECUTE=DROP ', '--EXECUTE=INSERT ', '--EXECUTE=UPDATE ', '--EXECUTE=DELETE ', '--EXECUTE=GRANT ', '--EXECUTE=REVOKE ')), call)
            if 'mysql.' in call.lower():
                self.assertEqual(call.split('--execute=', 1)[1], ACCOUNTS_QUERY)
        return result, calls

    def assert_preflight(self, calls):
        self.assertEqual(len(calls), 2)
        self.assertIn('--execute=SELECT DATABASE(), @@port;', calls[0])
        self.assertIn('information_schema.TABLES', calls[1])
        for call in calls:
            self.assertIn('--protocol=TCP --host=127.0.0.1 --port=3306', call)
            self.assertIn('--database=BALBU_TECH', call)

    def test_socket_routes_all_connections_and_checks_each(self):
        result, calls = self.run_pass(PASE_SOCKET='SI', DB_ADMIN_USER='', DB_ADMIN_PASSWORD='')
        self.assertEqual((result.returncode, result.stderr), (1, NOT_READY))
        self.assertEqual(len(calls), 12)
        for call in calls:
            self.assertIn('--no-defaults --protocol=SOCKET --socket=/run/mysqld/mysqld.sock', call)
            if call.startswith('dump '):
                self.assertNotIn('--database=BALBU_TECH', call)
                self.assertTrue(call.endswith(' BALBU_TECH'), call)
            else:
                self.assertIn('--database=BALBU_TECH', call)
        checks = (self.root / 'ss-events').read_text().splitlines()
        self.assertEqual(len(checks), 2 * (len(calls) + 1))

    def test_socket_never_forwards_tcp_password_to_sudo(self):
        result, calls = self.run_pass(PASE_SOCKET='SI', DB_ADMIN_PASSWORD='fake-secret')
        self.assertEqual((result.returncode, result.stderr), (1, NOT_READY))
        self.assertEqual(len(calls), 12)

    def test_socket_clears_inherited_mysql_password_before_listener_probe(self):
        result, calls = self.run_pass(PASE_SOCKET='SI', MYSQL_PWD='fake-secret')
        self.assertEqual((result.returncode, result.stderr), (1, NOT_READY))
        self.assertEqual(len(calls), 12)

    def test_socket_accepts_wildcard_ipv4_ipv6_and_unix_listener_same_pid(self):
        pid = os.getpid()
        tcp = (f'LISTEN 0 80 0.0.0.0:3306 0.0.0.0:* users:(("mariadbd",pid={pid},fd=131))\n'
               f'LISTEN 0 80 [::]:3306 [::]:* users:(("mariadbd",pid={pid},fd=132))')
        unix = f'u_str LISTEN 0 80 /run/mysqld/mysqld.sock 8041 * 0 users:(("mariadbd",pid={pid},fd=133))'
        result, calls = self.run_pass(PASE_SOCKET='SI', DB_ADMIN_USER='', DB_ADMIN_PASSWORD='',
                                      FAKE_TCP=tcp, FAKE_UNIX=unix)
        self.assertEqual((result.returncode, result.stderr), (1, NOT_READY))
        self.assertEqual(len(calls), 12)
        self.assertTrue(all('--protocol=SOCKET --socket=/run/mysqld/mysqld.sock' in call for call in calls))

    def test_socket_accepts_ipv4_and_ipv6_same_pid(self):
        ipv6 = f'LISTEN 0 80 [::1]:3306 [::1]:* users:(("mariadbd",pid={os.getpid()},fd=132))'
        result, calls = self.run_pass(PASE_SOCKET='SI', DB_ADMIN_USER='', DB_ADMIN_PASSWORD='',
                                      FAKE_TCP=self.env['FAKE_TCP'] + '\n' + ipv6)
        self.assertEqual((result.returncode, result.stderr), (1, NOT_READY))
        self.assertEqual(len(calls), 12)

    def test_socket_rejects_unix_listener_with_trailing_ambiguous_text(self):
        unix = self.env['FAKE_UNIX'] + ' unexpected-owner-data'
        result, calls = self.run_pass(PASE_SOCKET='SI', FAKE_UNIX=unix)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(calls, [])
        self.assertFalse(self.output.exists())

    def test_socket_accepts_unix_listener_without_peer_columns(self):
        unix = f'u_str LISTEN 0 80 /run/mysqld/mysqld.sock users:(("mariadbd",pid={os.getpid()},fd=133))'
        result, calls = self.run_pass(PASE_SOCKET='SI', DB_ADMIN_USER='', DB_ADMIN_PASSWORD='',
                                      FAKE_UNIX=unix)
        self.assertEqual((result.returncode, result.stderr), (1, NOT_READY))
        self.assertEqual(len(calls), 12)

    def test_socket_rejects_ipv6_owned_by_different_pid(self):
        ipv6 = f'LISTEN 0 80 [::]:3306 [::]:* users:(("mariadbd",pid={os.getppid()},fd=132))'
        result, calls = self.run_pass(PASE_SOCKET='SI', DB_ADMIN_USER='', DB_ADMIN_PASSWORD='',
                                      FAKE_TCP=self.env['FAKE_TCP'] + '\n' + ipv6)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(calls, [])
        self.assertFalse(self.output.exists())

    def test_socket_stops_when_listener_check_fails_before_dump(self):
        result, calls = self.run_pass(PASE_SOCKET='SI', FAKE_SS_CHANGE_AT='7')
        self.assertEqual(result.returncode, 1)
        self.assertEqual(len(calls), 2)
        self.assertFalse(any(call.startswith('dump ') for call in calls))

    def test_socket_stops_when_both_listeners_change_pid(self):
        result, calls = self.run_pass(PASE_SOCKET='SI', FAKE_PID_CHANGE_AT='7')
        self.assertEqual(result.returncode, 1)
        self.assertEqual(len(calls), 2)
        self.assertFalse(any(call.startswith('dump ') for call in calls))

    def test_socket_guards_precede_sudo(self):
        for key, value in [('DB_HOST', 'localhost'), ('DB_PORT', '3310'),
                           ('DB_NAME', 'OTHER'), ('PASE_APP_CERRADA', '')]:
            with self.subTest(key=key):
                result, calls = self.run_pass(PASE_SOCKET='SI', **{key: value})
                self.assertEqual(result.returncode, 1)
                self.assertEqual(calls, [])
                self.assertFalse((self.root / 'ss-events').exists())

    def test_socket_rejects_bad_listener_evidence_before_clients(self):
        for overrides in ({'FAKE_SS_FAIL': '1'}, {'FAKE_TCP': ''}, {'FAKE_UNIX': ''},
                          {'FAKE_TCP': 'LISTEN 0 80 0.0.0.0:3306 0.0.0.0:* users:(("mariadbd",pid=99999999,fd=1))'},
                          {'FAKE_UNIX': 'u_str LISTEN 0 80 /run/mysqld/mysqld.sock 123 * 0 users:(("mariadbd",pid=99999999,fd=2))'},
                          {'FAKE_TCP': self.env['FAKE_TCP'] + '\\n' + self.env['FAKE_TCP']}):
            with self.subTest(overrides=overrides):
                self.events.unlink(missing_ok=True)
                result, calls = self.run_pass(PASE_SOCKET='SI', **overrides)
                self.assertEqual(result.returncode, 1)
                self.assertEqual(calls, [])
                self.assertFalse(self.output.exists())

    def test_prebrand_requires_same_session_show_and_positive_old_check(self):
        result, calls = self.run_pass()
        self.assertEqual((result.returncode, result.stderr), (1, NOT_READY))
        sql = calls[1].split('--execute=', 1)[1]
        self.assertTrue(sql.startswith('SHOW CREATE TABLE BALBU_TECH.PROMOCIONES_CREDITO;'))
        self.assertIn("COLUMN_NAME = 'ID_MARCA') = 0", sql)
        self.assertIn("'id_categoriaisnullorid_productoisnull'", sql)
        self.assertIn("'(id_categoriaisnullorid_productoisnull)'", sql)
        self.assertIn("CONSTRAINT_NAME = 'FK_PROMOCION_MARCA'", sql)

    def test_rejected_schema_states_stop_before_backup(self):
        # Fake server returns the predicate result; SQL semantics require real DB verification.
        for state in ('absent check', 'incompatible check', 'partial brand'):
            with self.subTest(state=state):
                self.events.unlink(missing_ok=True)
                result, calls = self.run_pass(FAKE_SCHEMA='0')
                self.assertEqual((result.returncode, result.stdout, result.stderr), (1, '', SCHEMA_ERROR))
                self.assertEqual(len(calls), 2)
                self.assertFalse(self.output.exists())

    def test_denied_show_stops_before_backup(self):
        result, calls = self.run_pass(FAKE_SHOW_EXIT='1')
        self.assertEqual((result.returncode, result.stdout, result.stderr), (1, '', SCHEMA_ERROR))
        self.assertEqual(len(calls), 2)
        self.assertFalse(self.output.exists())

    def test_schema_query_checks_existing_brand_constraints(self):
        result, calls = self.run_pass()
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (1, f'Directorio de evidencia: {self.output}\n', NOT_READY))
        sql = calls[1].split('--execute=', 1)[1]
        for required in (
            'information_schema.CHECK_CONSTRAINTS',
            'information_schema.KEY_COLUMN_USAGE',
            'information_schema.REFERENTIAL_CONSTRAINTS',
            "CONSTRAINT_NAME = 'FK_PROMOCION_MARCA'",
            "CONSTRAINT_TYPE = 'FOREIGN KEY'",
            "REFERENCED_TABLE_SCHEMA = DATABASE()",
            "REFERENCED_TABLE_NAME = 'MARCAS'",
            "REFERENCED_COLUMN_NAME = 'ID_MARCA'",
            'ORDINAL_POSITION = 1',
            'POSITION_IN_UNIQUE_CONSTRAINT = 1',
            "UPDATE_RULE = 'RESTRICT'",
            "DELETE_RULE = 'RESTRICT'",
            "((id_categoriaisnotnull)+(id_productoisnotnull)+(id_marcaisnotnull)<=1)",
        ):
            self.assertIn(required, sql)

    def test_brand_check_preserves_term_grouping(self):
        # Flattening parentheses also accepts a different CHECK where <= 1
        # applies only to ID_MARCA, allowing simultaneous category and product.
        _, calls = self.run_pass()
        sql = calls[1].split('--execute=', 1)[1]
        self.assertNotIn("CHECK_CLAUSE, CHAR(96), ''), '(', '')", sql)
        self.assertIn("(id_categoriaisnotnull)+(id_productoisnotnull)+(id_marcaisnotnull)<=1", sql)

    def test_backup_after_preflight_and_unconditional_stop(self):
        result, calls = self.run_pass()
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (1, f'Directorio de evidencia: {self.output}\n', NOT_READY))
        self.assert_preflight(calls[:2])
        self.assertEqual(len(calls), 12)
        self.assertIn(f'--execute={METADATA_QUERY}', calls[3])
        self.assertIn('--protocol=TCP --host=127.0.0.1 --port=3306', calls[3])
        self.assertIn('--database=BALBU_TECH', calls[3])
        self.assertEqual(calls[2], 'dump --no-defaults --protocol=TCP --host=127.0.0.1 --port=3306 --user=fake-admin --single-transaction --routines --triggers --events --default-character-set=utf8mb4 BALBU_TECH')
        artifact = self.output / 'respaldo-BALBU_TECH.sql'
        self.assertEqual(artifact.read_text(), self.env['FAKE_DUMP'])
        self.assertEqual(self.output.stat().st_mode & 0o777, 0o700)
        self.assertEqual(artifact.stat().st_mode & 0o777, 0o600)
        for table, call in zip(TABLES, calls[4:9]):
            self.assertIn('--protocol=TCP --host=127.0.0.1 --port=3306', call)
            self.assertIn('--database=BALBU_TECH', call)
            cols = COLUMNS[table].split()
            expressions = ', '.join(f'HEX(CAST({col} AS BINARY))' for col in cols)
            self.assertIn(f'--execute=SELECT {expressions} FROM {table} ORDER BY {cols[0]};', call)
            self.assertNotIn('GROUP_CONCAT', call.upper())
            self.assertNotIn('ID_MARCA', call)
            snapshot = self.output / f'{table}.tsv'
            self.assertEqual(snapshot.read_text(), self.env['FAKE_ROWS'])
            self.assertEqual(snapshot.stat().st_mode & 0o777, 0o600)

    def test_account_enumeration_after_snapshots(self):
        result, calls = self.run_pass()
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (1, f'Directorio de evidencia: {self.output}\n', NOT_READY))
        self.assertEqual(len(calls), 12)
        self.assertEqual(calls[9], 'mariadb --no-defaults --protocol=TCP --host=127.0.0.1 --port=3306 --user=fake-admin --database=BALBU_TECH --default-character-set=utf8mb4 --batch --skip-column-names --execute=' + ACCOUNTS_QUERY)
        self.assertEqual([call.split('--execute=', 1)[1] for call in calls[10:]],
                         ["SHOW GRANTS FOR 'balbu_app'@'%';", "SHOW GRANTS FOR 'balbu_app'@'localhost';"])
        artifact = self.output / 'cuentas-balbu_app.tsv'
        self.assertEqual(artifact.read_text(), self.env['FAKE_ACCOUNTS'])
        self.assertEqual(artifact.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.output.stat().st_mode & 0o777, 0o700)

    def test_empty_or_failed_account_enumeration_preserves_evidence(self):
        for rows, rc in [('', '0'), ('partial\n', '1')]:
            with self.subTest(rows=rows, rc=rc), tempfile.TemporaryDirectory(dir=self.root) as tmp:
                self.output = Path(tmp) / 'output'
                self.env['PASE_DIR'] = str(self.output)
                self.events.unlink(missing_ok=True)
                result, calls = self.run_pass(FAKE_ACCOUNTS=rows, FAKE_ACCOUNTS_EXIT=rc)
                self.assertEqual((result.returncode, result.stdout, result.stderr),
                                 (1, f'Directorio de evidencia: {self.output}\n', ACCOUNTS_ERROR))
                self.assertEqual(len(calls), 10)
                self.assertEqual(calls[-1].split('--execute=', 1)[1], ACCOUNTS_QUERY)
                self.assertEqual((self.output / 'cuentas-balbu_app.tsv').read_text(), rows)
                self.assertEqual((self.output / 'respaldo-BALBU_TECH.sql').read_text(), self.env['FAKE_DUMP'])
                for table in TABLES:
                    self.assertEqual((self.output / f'{table}.tsv').read_text(), self.env['FAKE_ROWS'])

    def test_fingerprints_change_and_are_private(self):
        import hashlib
        self.run_pass()
        artifact = self.output / 'huellas-grants-balbu_app.tsv'
        digest = hashlib.sha256(self.env['FAKE_GRANTS'].encode()).hexdigest()
        self.assertEqual(artifact.read_text(), f'62616C62755F617070\t25\t{digest}\n62616C62755F617070\t6C6F63616C686F7374\t{digest}\n')
        self.assertEqual(artifact.stat().st_mode & 0o777, 0o600)
        with tempfile.TemporaryDirectory(dir=self.root) as tmp:
            self.output = Path(tmp) / 'output'
            self.env['PASE_DIR'] = str(self.output)
            self.events.unlink()
            self.run_pass(FAKE_GRANTS=self.env['FAKE_GRANTS'] + 'GRANT SELECT ON other_schema.*\n')
            self.assertNotEqual((self.output / 'huellas-grants-balbu_app.tsv').read_text(), artifact.read_text())

    def test_supported_special_host_is_exact_and_case_preserved(self):
        host = 'Ab-1._%:9'
        encoded = host.encode().hex().upper()
        result, calls = self.run_pass(FAKE_ACCOUNTS=f'62616C62755F617070\t{encoded}\n')
        self.assertEqual((result.returncode, result.stderr), (1, NOT_READY))
        self.assertEqual(len(calls), 11)
        self.assertEqual(calls[-1].split('--execute=', 1)[1], f"SHOW GRANTS FOR 'balbu_app'@'{host}';")
        self.assertTrue((self.output / 'huellas-grants-balbu_app.tsv').read_text().startswith(f'62616C62755F617070\t{encoded}\t'))

    def test_successful_non_grant_or_whitespace_output_fails_closed(self):
        for output in ('   \n\t\n', 'not a GRANT row\n', 'GRANT\n'):
            with self.subTest(output=output), tempfile.TemporaryDirectory(dir=self.root) as tmp:
                self.output = Path(tmp) / 'output'
                self.events.unlink(missing_ok=True)
                result, calls = self.run_pass(FAKE_GRANTS=output, PASE_DIR=str(self.output))
                self.assertEqual((result.returncode, result.stdout, result.stderr),
                                 (1, f'Directorio de evidencia: {self.output}\n', GRANTS_ERROR))
                self.assertEqual(len(calls), 11)
                artifact = self.output / 'huellas-grants-balbu_app.tsv'
                if artifact.exists():
                    self.assertEqual(artifact.read_text(), '')

    def test_later_malformed_grant_output_records_no_partial_fingerprints(self):
        self.events.unlink(missing_ok=True)
        result, calls = self.run_pass(FAKE_GRANTS_LOCALHOST='invalid second response\n')
        self.assertEqual((result.returncode, result.stderr), (1, GRANTS_ERROR))
        self.assertEqual(len(calls), 12)
        artifact = self.output / 'huellas-grants-balbu_app.tsv'
        self.assertFalse(artifact.exists())

    def test_successful_empty_grant_output_fails_closed(self):
        result, calls = self.run_pass(FAKE_GRANTS='')
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (1, f'Directorio de evidencia: {self.output}\n', GRANTS_ERROR))
        self.assertEqual(len(calls), 11)
        self.assertEqual(calls[-1].split('--execute=', 1)[1], "SHOW GRANTS FOR 'balbu_app'@'%';")
        self.assertEqual((self.output / 'respaldo-BALBU_TECH.sql').read_text(), self.env['FAKE_DUMP'])
        self.assertEqual((self.output / 'cuentas-balbu_app.tsv').read_text(), self.env['FAKE_ACCOUNTS'])
        artifact = self.output / 'huellas-grants-balbu_app.tsv'
        if artifact.exists():
            self.assertEqual(artifact.read_text(), '')

    def test_grant_and_digest_failure_preserve_prior_artifacts(self):
        for overrides in ({'FAKE_GRANTS_EXIT': '1'}, {'FAKE_DIGEST_EXIT': '1'}):
            with self.subTest(overrides=overrides), tempfile.TemporaryDirectory(dir=self.root) as tmp:
                self.output = Path(tmp) / 'output'
                self.env['PASE_DIR'] = str(self.output)
                self.events.unlink(missing_ok=True)
                result, calls = self.run_pass(**overrides)
                self.assertEqual((result.returncode, result.stdout, result.stderr),
                                 (1, f'Directorio de evidencia: {self.output}\n', GRANTS_ERROR))
                self.assertEqual(len(calls), 11)
                self.assertEqual((self.output / 'respaldo-BALBU_TECH.sql').read_text(), self.env['FAKE_DUMP'])
                self.assertEqual((self.output / 'cuentas-balbu_app.tsv').read_text(), self.env['FAKE_ACCOUNTS'])

    def test_malformed_or_unsafe_accounts_fail_before_grants(self):
        for rows in ['62616C62755F617070\t27203B44524F50\n',
                     '62616C62755F617070\t25\n62616C62755F617070\t27\n',
                     '62616C62755F617070\t2\n', '62616C62755F617071\t25\n',
                     '62616C62755F617070\t25\textra\n',
                     '62616C62755F617070\t25', '62616C62755F617070\t25\n62616C62755F617070\t25\n']:
            with self.subTest(rows=rows), tempfile.TemporaryDirectory(dir=self.root) as tmp:
                self.output = Path(tmp) / 'output'
                self.env['PASE_DIR'] = str(self.output)
                self.events.unlink(missing_ok=True)
                result, calls = self.run_pass(FAKE_ACCOUNTS=rows)
                self.assertEqual((result.returncode, result.stderr), (1, GRANTS_ERROR))
                self.assertEqual(len(calls), 10)
                self.assertEqual((self.output / 'cuentas-balbu_app.tsv').read_text(), rows)
                self.assertEqual((self.output / 'respaldo-BALBU_TECH.sql').read_text(), self.env['FAKE_DUMP'])

    def test_snapshot_failure_retains_backup_and_partial_evidence(self):
        result, calls = self.run_pass(FAKE_FAIL_TABLE='TASAS_CREDITO')
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (1, f'Directorio de evidencia: {self.output}\n', SNAPSHOT_ERROR))
        self.assertEqual(len(calls), 7)
        self.assertEqual((self.output / 'respaldo-BALBU_TECH.sql').read_text(), self.env['FAKE_DUMP'])
        for table in TABLES[:3]:
            self.assertEqual((self.output / f'{table}.tsv').read_text(), self.env['FAKE_ROWS'])
        self.assertFalse((self.output / 'FINANCIAMIENTOS.tsv').exists())

    def test_empty_snapshot_is_valid(self):
        result, calls = self.run_pass(FAKE_ROWS='')
        self.assertEqual((result.returncode, result.stderr), (1, NOT_READY))
        self.assertEqual(len(calls), 12)
        for table in TABLES:
            self.assertEqual((self.output / f'{table}.tsv').read_text(), '')

    def test_visible_brand_column_snapshot_precedes_existing_snapshots(self):
        result, calls = self.run_pass(FAKE_METADATA='ID_MARCA\n')
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (1, f'Directorio de evidencia: {self.output}\n', NOT_READY))
        self.assertEqual(len(calls), 13)
        self.assertIn(f'--execute={METADATA_QUERY}', calls[3])
        self.assertIn('--execute=SELECT HEX(CAST(ID_PROMOCION AS BINARY)), HEX(CAST(ID_MARCA AS BINARY)) FROM PROMOCIONES_CREDITO ORDER BY ID_PROMOCION;', calls[4])
        self.assertIn('--protocol=TCP --host=127.0.0.1 --port=3306', calls[4])
        self.assertIn('--database=BALBU_TECH', calls[4])
        brand = self.output / 'PROMOCIONES_CREDITO_MARCA.tsv'
        self.assertEqual(brand.read_text(), self.env['FAKE_BRAND_ROWS'])
        self.assertEqual(brand.stat().st_mode & 0o777, 0o600)
        for table, call in zip(TABLES, calls[5:]):
            cols = COLUMNS[table].split()
            expressions = ', '.join(f'HEX(CAST({col} AS BINARY))' for col in cols)
            self.assertIn(f'--execute=SELECT {expressions} FROM {table} ORDER BY {cols[0]};', call)
            self.assertEqual((self.output / f'{table}.tsv').read_text(), self.env['FAKE_ROWS'])

    def test_hidden_or_absent_metadata_is_not_a_compatibility_claim(self):
        result, calls = self.run_pass(FAKE_METADATA='')
        self.assertEqual((result.returncode, result.stderr), (1, NOT_READY))
        self.assertEqual(len(calls), 12)
        self.assertIn(f'--execute={METADATA_QUERY}', calls[3])
        self.assertFalse((self.output / 'PROMOCIONES_CREDITO_MARCA.tsv').exists())
        self.assertNotIn('compatible', (result.stdout + result.stderr).lower())

    def test_metadata_failure_stops_with_backup_before_snapshots(self):
        for overrides in ({'FAKE_METADATA_EXIT': '1'}, {'FAKE_METADATA': 'unexpected\n'}):
            with self.subTest(overrides=overrides), tempfile.TemporaryDirectory(dir=self.root) as tmp:
                self.output = Path(tmp) / 'output'
                self.env['PASE_DIR'] = str(self.output)
                self.events.unlink(missing_ok=True)
                result, calls = self.run_pass(**overrides)
                self.assertEqual((result.returncode, result.stdout, result.stderr),
                                 (1, f'Directorio de evidencia: {self.output}\n', METADATA_ERROR))
                self.assertEqual(len(calls), 4)
                self.assertEqual((self.output / 'respaldo-BALBU_TECH.sql').read_text(), self.env['FAKE_DUMP'])
                self.assertFalse((self.output / 'POLITICAS_CREDITO.tsv').exists())
                self.assertFalse((self.output / 'PROMOCIONES_CREDITO_MARCA.tsv').exists())

    def test_brand_snapshot_failure_retains_partial_evidence(self):
        result, calls = self.run_pass(FAKE_METADATA='ID_MARCA\n', FAKE_BRAND_EXIT='1')
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (1, f'Directorio de evidencia: {self.output}\n', SNAPSHOT_ERROR))
        self.assertEqual(len(calls), 5)
        self.assertEqual((self.output / 'PROMOCIONES_CREDITO_MARCA.tsv').read_text(), self.env['FAKE_BRAND_ROWS'])
        self.assertEqual((self.output / 'respaldo-BALBU_TECH.sql').read_text(), self.env['FAKE_DUMP'])
        self.assertFalse((self.output / 'POLITICAS_CREDITO.tsv').exists())

    def test_dump_failure_and_empty_or_incomplete_preserve_artifact(self):
        for dump, rc in [('partial', '1'), ('', '0'), ('partial', '0')]:
            with self.subTest(dump=dump, rc=rc), tempfile.TemporaryDirectory(dir=self.root) as tmp:
                self.output = Path(tmp) / 'output'
                self.env['PASE_DIR'] = str(self.output)
                self.events.unlink(missing_ok=True)
                result, calls = self.run_pass(FAKE_DUMP=dump, FAKE_DUMP_EXIT=rc)
                self.assertEqual((result.returncode, result.stdout, result.stderr),
                                 (1, f'Directorio de evidencia: {self.output}\n', BACKUP_ERROR))
                self.assertEqual(len(calls), 3)
                self.assertEqual((self.output / 'respaldo-BALBU_TECH.sql').read_text(), dump)

    def test_evidence_path_quotes_whitespace_and_control_characters(self):
        self.output = self.root / 'espacio tab\tlinea\nsiguiente'
        self.env['PASE_DIR'] = str(self.output)
        result, calls = self.run_pass()
        expected = f"Directorio de evidencia: $'{self.root}/espacio tab\\tlinea\\nsiguiente'\n"
        self.assertEqual((result.returncode, result.stdout, result.stderr), (1, expected, NOT_READY))
        self.assert_preflight(calls[:2])
        self.assertEqual(len(calls), 12)
        self.assertEqual((self.output / 'respaldo-BALBU_TECH.sql').read_text(), self.env['FAKE_DUMP'])

    def test_directory_creation_failure_has_no_path(self):
        self.env['PASE_DIR'] = str(self.root / 'missing-parent' / 'output')
        result, calls = self.run_pass()
        self.assertEqual((result.returncode, result.stdout, result.stderr), (1, '', DIR_ERROR))
        self.assert_preflight(calls)
        self.assertFalse((self.root / 'missing-parent').exists())

    def test_existing_directory_is_not_touched(self):
        self.output.mkdir()
        sentinel = self.output / 'respaldo-BALBU_TECH.sql'
        sentinel.write_text('foreign')
        result, calls = self.run_pass()
        self.assertEqual((result.returncode, result.stdout, result.stderr), (1, '', DIR_ERROR))
        self.assert_preflight(calls)
        self.assertEqual(sentinel.read_text(), 'foreign')

    def test_invalid_target_or_app_stops_before_clients(self):
        for key, value in [('DB_HOST', 'localhost'), ('DB_PORT', '3310'), ('DB_NAME', 'OTHER'), ('PASE_APP_CERRADA', '')]:
            with self.subTest(key=key):
                result, calls = self.run_pass(**{key: value})
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stdout, '')
                expected = ('ERROR: cierre la app en todas las PC y confirme PASE_APP_CERRADA=SI.\n'
                            if key == 'PASE_APP_CERRADA' else
                            'ERROR: destino invalido; use DB_HOST=127.0.0.1 DB_PORT=3306 DB_NAME=BALBU_TECH.\n')
                self.assertEqual(result.stderr, expected)
                self.assertEqual(calls, [])
                self.assertFalse(self.output.exists())

    def test_identity_and_schema_failures_stop_before_backup(self):
        for overrides, message, count in [({'FAKE_IDENTITY': 'OTHER\t3306'}, PREFLIGHT_ERROR, 1),
                                           ({'FAKE_IDENTITY': 'BALBU_TECH\t3310'}, PREFLIGHT_ERROR, 1),
                                           ({'FAKE_IDENTITY': ''}, PREFLIGHT_ERROR, 1),
                                           ({'FAKE_IDENTITY_EXIT': '1'}, PREFLIGHT_ERROR, 1),
                                           ({'FAKE_SCHEMA': '0'}, SCHEMA_ERROR, 2),
                                           ({'FAKE_SCHEMA': ''}, SCHEMA_ERROR, 2),
                                           ({'FAKE_SCHEMA': '1\t1'}, SCHEMA_ERROR, 2),
                                           ({'FAKE_SCHEMA_EXIT': '1'}, SCHEMA_ERROR, 2)]:
            with self.subTest(overrides=overrides):
                self.events.unlink(missing_ok=True)
                result, calls = self.run_pass(**overrides)
                self.assertEqual((result.returncode, result.stdout, result.stderr), (1, '', message))
                self.assertEqual(len(calls), count)
                self.assertFalse(self.output.exists())


if __name__ == '__main__':
    unittest.main()
