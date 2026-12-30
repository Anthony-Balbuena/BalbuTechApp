#!/usr/bin/env python3
"""Exercise the public deployment script with fake clients; never connect to a DB.

Run: python3 db/archivo/pases/test-pase-reglas-credito-offline.py
The fixture copies only the runner, replaces all SQL clients/helpers, and fails on
unknown SQL. It tests orchestration, not MariaDB SQL semantics or real recovery.
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


CLIENT = r'''#!/usr/bin/env python3
import os
from pathlib import Path
import sys

root = Path(os.environ['FAKE_STATE'])
case = os.environ['FAKE_CASE']
post = (root / 'migrated').exists()

def event(name):
    with (root / 'events').open('a') as stream:
        stream.write(name + '\n')

if '-e' not in sys.argv:
    payload = sys.stdin.read().strip()
    if payload == '-- MIGRATION':
        event('migration')
        (root / 'migrated').touch()
    elif payload == '-- MAPPING':
        event('mapping')
    else:
        sys.exit('Unexpected SQL input: ' + payload)
    sys.exit(0)

q = sys.argv[sys.argv.index('-e') + 1]
if q == 'SELECT CURRENT_USER()':
    print('balbu_admin@localhost')
elif q == 'SHOW GRANTS FOR CURRENT_USER()':
    print('GRANT ALL PRIVILEGES ON `BALBU_TECH`.* TO `balbu_admin`@`localhost`')
elif q.startswith('SHOW GRANTS FOR '):
    host = 'localhost' if "@'localhost'" in q else '%'
    print(f"GRANT USAGE ON *.* TO `balbu_app`@`{host}`")
    if case != 'usage_only':
        print(f"GRANT EXECUTE ON PROCEDURE `BALBU_TECH`.`old_sp` TO `balbu_app`@`{host}`")
elif 'SELECT Host FROM mysql.user' in q:
    print('%\nlocalhost')
elif 'SELECT COUNT(*) FROM mysql.user' in q:
    print('2')
elif 'SELECT CONCAT(' in q and 'TOPE_MANUAL' in q:
    print('3|4|3|2|1|2')
elif 'SELECT CONCAT(' in q and 'BORRADOR_UNICO' in q:
    print('4|1|1|1|14|14' if post or case == 'already_applied' else '0|0|0|0|0|0')
elif 'SELECT COUNT(*) FROM PERMISO_POR_RUTINA WHERE RUTINA IN' in q:
    print('1' if case == 'unexpected_mapping' else '0')
elif 'SELECT COUNT(*) FROM information_schema.SCHEMATA' in q:
    print('1')
elif 'SELECT COUNT(*) FROM POLITICAS_CREDITO' in q:
    print('1')
elif 'SELECT COUNT(*) FROM TURNO_CAJA' in q:
    print('0')
elif 'SELECT CONCAT_WS' in q and 'mysql.procs_priv' in q:
    if (case == 'fingerprint_before' and not post) or (case == 'fingerprint_after' and post):
        sys.exit('Injected fingerprint connection failure')
    if case != 'usage_only':
        print('%|BALBU_TECH|balbu_app|old_sp|PROCEDURE|root@localhost|Execute')
elif 'SELECT CONCAT_WS' in q and 'mysql.tables_priv' in q:
    pass
elif 'SELECT CONCAT_WS' in q and 'PERMISO_POR_RUTINA' in q:
    print('old_sp|OLD_PERMISSION|1')
elif 'SELECT COUNT(*) FROM mysql.procs_priv' in q:
    if 'FIND_IN_SET' in q:
        print('20')
    elif 'Routine_name IN' in q:
        print('0')
    else:
        print('0' if case == 'usage_only' else '2')
elif "SELECT CONCAT('INSERT INTO mysql.procs_priv" in q:
    if case != 'usage_only':
        for host in ('%', 'localhost'):
            print("INSERT INTO mysql.procs_priv (Host,Db,User,Routine_name,Routine_type,Grantor,Proc_priv) "
                  f"VALUES ('{host}','BALBU_TECH','balbu_app','old_sp','PROCEDURE','root@localhost','Execute');")
elif 'group_concat_max_len' in q:
    print('unchanged-policy')
elif 'SELECT COUNT(*) FROM information_schema.ROUTINES' in q and 'LOCATE' in q:
    print('10')
else:
    sys.exit('Unexpected query: ' + q)
'''


class DeploymentTest(unittest.TestCase):
    def run_case(self, case):
        temporary = tempfile.TemporaryDirectory(prefix='reglas-offline-')
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        db, bin_dir = root / 'db', root / 'bin'
        db.mkdir()
        bin_dir.mkdir()
        (db / 'archivo' / 'pases').mkdir(parents=True)
        shutil.copyfile(Path(__file__).with_name('pase-reglas-credito.sh'), db / 'archivo' / 'pases' / 'pase-reglas-credito.sh')
        (root / 'events').write_text('')
        (db / 'migraciones').mkdir()
        for suffix, text in (('.sql', '-- MIGRATION'), ('-rollback.sql', '-- ROLLBACK')):
            (db / 'migraciones' / ('2026-12-31-reglas-credito' + suffix)).write_text(text)
        (db / 'mapear-permisos.sql').write_text('-- MAPPING')
        (db / 'grant-minimos.sql').write_text('-- 45_SP_PUBLICAR_BORRADOR_POLITICA')
        (db / 'injectar-guardas.py').write_text(
            "import os, pathlib, sys\n"
            "if '--aplicar' in sys.argv:\n"
            "    with (pathlib.Path(os.environ['FAKE_STATE']) / 'events').open('a') as f: f.write('guards\\n')\n")
        (db / 'aplicar-grants.sh').write_text(
            'if [ "${1:-}" != --verificar ]; then echo grants >> "$FAKE_STATE/events"; fi\n')
        for name in ('check-app-sps', 'verificar-orden-triggers', 'verificar-esquema'):
            (db / (name + '.sh')).write_text('exit 0\n')
        for name, text in (
            ('mariadb', CLIENT),
            ('mariadb-dump', '#!/bin/bash\nprintf "%s\\n" "-- Dump completed"\n'),
            ('sudo', '#!/bin/bash\necho "Forbidden sudo invocation" >&2; exit 99\n'),
        ):
            path = bin_dir / name
            path.write_text(text)
            path.chmod(0o700)
        env = {
            'PATH': str(bin_dir) + os.pathsep + os.defpath,
            'HOME': str(root), 'FAKE_STATE': str(root), 'FAKE_CASE': case,
            'DB_HOST': '127.0.0.1', 'DB_PORT': '3310', 'DB_NAME': 'BALBU_TECH',
            'DB_ADMIN_USER': 'balbu_admin', 'DB_APP_USER': 'balbu_app',
            'DB_ADMIN_PASSWORD': 'fake-only', 'DB_ROOT_PASSWORD': 'fake-only',
            'GRANTS_VIA': 'clave', 'PASE_ENSAYO': '1', 'PASE_APP_CERRADA': 'SI',
            'PASE_DIR': str(root / 'output'),
        }
        result = subprocess.run(['bash', str(db / 'archivo' / 'pases' / 'pase-reglas-credito.sh')],
                                env=env, cwd=root, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.stderr, '', result.stderr)
        return root, result, (root / 'events').read_text().splitlines()

    def assert_failure(self, result, message):
        self.assertEqual(result.returncode, 1, result.stdout)
        errors = [line.split(' ERROR: ', 1)[1] for line in result.stdout.splitlines() if ' ERROR: ' in line]
        self.assertEqual(errors, [message], result.stdout)
        self.assertNotIn('PASE REGLAS-CREDITO TERMINADO', result.stdout)

    def test_routine_only_accounts_keep_usage_and_routine_backup(self):
        root, result, events = self.run_case('routine_only')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('PASE REGLAS-CREDITO TERMINADO', result.stdout)
        self.assertEqual(events, ['migration', 'guards', 'grants', 'mapping'])
        backup = next((root / 'output').glob('grants-*-antes-*.sql')).read_text()
        for host in ('%', 'localhost'):
            self.assertIn(f'GRANT USAGE ON *.* TO `balbu_app`@`{host}`;', backup)
            self.assertIn(f"VALUES ('{host}','BALBU_TECH','balbu_app','old_sp'", backup)
        self.assertNotIn('GRANT EXECUTE ON PROCEDURE', backup)
        self.assertTrue(backup.endswith('FLUSH PRIVILEGES;\n'))

    def test_usage_only_accounts_are_backed_up(self):
        root, result, events = self.run_case('usage_only')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(events, ['migration', 'guards', 'grants', 'mapping'])
        backup = next((root / 'output').glob('grants-*-antes-*.sql')).read_text()
        self.assertEqual(backup.count('GRANT USAGE ON *.*'), 2)
        self.assertNotIn('INSERT INTO mysql.procs_priv', backup)

    def test_existing_unexpected_mapping_stops_before_writes(self):
        root, result, events = self.run_case('unexpected_mapping')
        self.assert_failure(result, 'ya existen permisos para rutinas del lote de reglas (1): revisar la base antes de seguir')
        self.assertEqual(events, [])
        self.assertFalse((root / 'migrated').exists())
        self.assertEqual(list((root / 'output').glob('respaldo-*.sql')), [])

    def test_fingerprint_failure_before_migration_stops(self):
        root, result, events = self.run_case('fingerprint_before')
        self.assert_failure(result, 'no se pudo leer la huella de grants antes del pase')
        self.assertEqual(events, [])
        self.assertFalse((root / 'migrated').exists())
        self.assertIn('PLAN B - volver al respaldo', result.stdout)

    def test_fingerprint_failure_after_grants_stops_before_mapping(self):
        _, result, events = self.run_case('fingerprint_after')
        self.assert_failure(result, 'no se pudo leer la huella de grants despues del pase')
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        self.assertIn('PLAN B - volver al respaldo', result.stdout)

    def test_already_applied_still_stops_without_writes(self):
        _, result, events = self.run_case('already_applied')
        self.assert_failure(result, 'el lote de reglas YA ESTA APLICADO (4|1|1|1|14|14): no se repite')
        self.assertEqual(events, [])


if __name__ == '__main__':
    unittest.main()
