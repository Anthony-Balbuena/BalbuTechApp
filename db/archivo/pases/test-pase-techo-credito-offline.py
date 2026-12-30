#!/usr/bin/env python3
"""Exercise the public deployment script with fake clients; never connect to a DB.

Run: python3 db/archivo/pases/test-pase-techo-credito-offline.py
The fixture copies only the runner, replaces all SQL clients/helpers, and fails on
unknown SQL. It tests orchestration (order, stop points, writes), not MariaDB SQL
semantics or a real restore. Techo = 2027-01-01-techo-credito (odd techo-credito-editable T3).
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
TECHO_PENDIENTE = '2|0'
TECHO_APLICADO = '0|2'


def event(name):
    with (root / 'events').open('a') as stream:
        stream.write(name + '\n')


if '-e' not in sys.argv:
    payload = sys.stdin.read().strip()
    if payload == '-- MIGRATION':
        event('migration')
        (root / 'migrated').touch()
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
    print(f"GRANT EXECUTE ON PROCEDURE `BALBU_TECH`.`45_SP_FIJAR_TOPE_CREDITO_CLIENTE` TO `balbu_app`@`{host}`")
elif 'SELECT Host FROM mysql.user' in q:
    print('%\nlocalhost')
elif 'SELECT COUNT(*) FROM mysql.user' in q:
    print('2')
elif "LOCATE('100000'" in q:
    # Estado del techo: [rutinas con 100000 | rutinas con IFNULL(LIMITE_CLIENTE, 0.00)].
    if case == 'already_applied' or (post and case != 'verify_stuck'):
        print(TECHO_APLICADO)
    elif case == 'half_applied' and not post:
        print('1|1')
    else:
        print(TECHO_PENDIENTE)
elif 'SP_EXIGIR_PERMISO' in q and 'ROUTINE_DEFINITION' in q:
    print('1' if (case == 'guard_missing' and post) else '2')
elif 'BORRADOR_UNICO' in q:
    print('0|0|0|0|0|0' if case == 'reglas_missing' else '4|1|1|1|14|14')
elif 'TOPE_MANUAL' in q:
    print('0|0|0|0|0|0' if case == 'topes_missing' else '3|4|3|2|1|2')
elif q == 'SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE VIGENTE = 1':
    print('2' if case == 'two_policies' else '1')
elif q == 'SELECT LIMITE_CLIENTE FROM POLITICAS_CREDITO WHERE VIGENTE = 1':
    print('100000.00')
elif 'SELECT COUNT(*) FROM TURNO_CAJA' in q:
    print('1' if case == 'open_shift' else '0')
elif 'SELECT COUNT(*) FROM information_schema.SCHEMATA' in q:
    print('1')
elif 'SELECT CONCAT_WS' in q and 'mysql.procs_priv' in q:
    if (case == 'fingerprint_before' and not post) or (case == 'fingerprint_after' and post):
        sys.exit('Injected fingerprint connection failure')
    print('%|BALBU_TECH|balbu_app|45_SP_FIJAR_TOPE_CREDITO_CLIENTE|PROCEDURE|root@localhost|Execute')
    if case == 'grants_drift' and post:
        print('%|BALBU_TECH|balbu_app|45_SP_TOPE_CREDITO_CLIENTE|PROCEDURE|root@localhost|Execute')
elif 'SELECT CONCAT_WS' in q and 'mysql.tables_priv' in q:
    pass
elif 'SELECT CONCAT_WS' in q and 'PERMISO_POR_RUTINA' in q:
    print('45_SP_FIJAR_TOPE_CREDITO_CLIENTE|CREDITO_POLITICAS|1')
elif 'group_concat_max_len' in q:
    print('changed-policy' if (case == 'policy_drift' and post) else 'unchanged-policy')
elif "SELECT CONCAT('INSERT INTO mysql.procs_priv" in q:
    for host in ('%', 'localhost'):
        print("INSERT INTO mysql.procs_priv (Host,Db,User,Routine_name,Routine_type,Grantor,Proc_priv) "
              f"VALUES ('{host}','BALBU_TECH','balbu_app','45_SP_FIJAR_TOPE_CREDITO_CLIENTE','PROCEDURE','root@localhost','Execute');")
elif 'SELECT COUNT(*) FROM mysql.procs_priv' in q:
    print('1')
else:
    sys.exit('Unexpected query: ' + q)
'''


class DeploymentTest(unittest.TestCase):
    def run_case(self, case):
        temporary = tempfile.TemporaryDirectory(prefix='techo-offline-')
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        db, bin_dir = root / 'db', root / 'bin'
        db.mkdir()
        bin_dir.mkdir()
        (db / 'archivo' / 'pases').mkdir(parents=True)
        shutil.copyfile(Path(__file__).with_name('pase-techo-credito.sh'), db / 'archivo' / 'pases' / 'pase-techo-credito.sh')
        (root / 'events').write_text('')
        (db / 'migraciones').mkdir()
        for suffix, text in (('.sql', '-- MIGRATION'), ('-rollback.sql', '-- ROLLBACK')):
            (db / 'migraciones' / ('2027-01-01-techo-credito' + suffix)).write_text(text)
        (db / 'grant-minimos.sql').write_text('-- 45_SP_PUBLICAR_BORRADOR_POLITICA\n-- 45_SP_FIJAR_TOPE_CREDITO_CLIENTE\n')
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
        result = subprocess.run(['bash', str(db / 'archivo' / 'pases' / 'pase-techo-credito.sh')],
                                env=env, cwd=root, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.stderr, '', result.stderr)
        return root, result, (root / 'events').read_text().splitlines()

    def assert_failure(self, result, message, events, root):
        self.assertEqual(result.returncode, 1, result.stdout)
        errors = [line.split(' ERROR: ', 1)[1] for line in result.stdout.splitlines() if ' ERROR: ' in line]
        self.assertEqual(errors, [message], result.stdout)
        self.assertNotIn('PASE TECHO-CREDITO TERMINADO', result.stdout)

    def test_normal_path_backs_up_then_applies_in_order(self):
        root, result, events = self.run_case('normal')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('PASE TECHO-CREDITO TERMINADO', result.stdout)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        output = root / 'output'
        backup = next(output.glob('grants-*-antes-*.sql')).read_text()
        self.assertIn('GRANT USAGE ON *.* TO `balbu_app`@`%`;', backup)
        self.assertIn('GRANT USAGE ON *.* TO `balbu_app`@`localhost`;', backup)
        self.assertIn('FLUSH PRIVILEGES;', backup)
        self.assertTrue(next(output.glob('respaldo-*.sql')).read_text().rstrip().endswith('-- Dump completed'))
        self.assertIn('limite general (LIMITE_CLIENTE) de la politica vigente: 100000.00', result.stdout)

    def test_already_applied_stops_without_writes(self):
        root, result, events = self.run_case('already_applied')
        self.assert_failure(result, 'el techo de deuda YA ESTA APLICADO (0|2): no se repite', events, root)
        self.assertEqual(events, [])
        self.assertEqual(list((root / 'output').glob('respaldo-*.sql')), [])

    def test_half_applied_stops_before_writes(self):
        root, result, events = self.run_case('half_applied')
        self.assert_failure(result, 'estado a medias del techo de deuda (1|1; pendiente=2|0, aplicado=0|2): '
                                    'revisar la base antes de seguir', events, root)
        self.assertEqual(events, [])
        self.assertEqual(list((root / 'output').glob('respaldo-*.sql')), [])

    def test_missing_reglas_prerequisite_stops_before_writes(self):
        root, result, events = self.run_case('reglas_missing')
        self.assert_failure(result, 'falta el lote de reglas de credito (estado 0|0|0|0|0|0; completo=4|1|1|1|14|14): '
                                    'correr antes db/archivo/pases/pase-reglas-credito.sh', events, root)
        self.assertEqual(events, [])
        self.assertEqual(list((root / 'output').glob('respaldo-*.sql')), [])

    def test_missing_topes_prerequisite_stops_before_writes(self):
        root, result, events = self.run_case('topes_missing')
        self.assert_failure(result, 'falta o esta a medias el pase de topes (estado 0|0|0|0|0|0; completo=3|4|3|2|1|2): '
                                    'correr antes db/archivo/pases/pase-topes-credito.sh', events, root)
        self.assertEqual(events, [])

    def test_two_active_policies_stop_before_writes(self):
        root, result, events = self.run_case('two_policies')
        self.assert_failure(result, 'debe haber exactamente 1 politica vigente (hay 2); no se cambio nada',
                            events, root)
        self.assertEqual(events, [])

    def test_open_cash_shift_stops_before_writes(self):
        root, result, events = self.run_case('open_shift')
        self.assert_failure(result, 'hay 1 turno(s) de caja ABIERTO: cerrar caja en todas las PC antes del pase',
                            events, root)
        self.assertEqual(events, [])

    def test_grants_fingerprint_before_failure_stops_before_migration(self):
        root, result, events = self.run_case('fingerprint_before')
        self.assert_failure(result, 'no se pudo leer la huella de grants antes del pase', events, root)
        self.assertEqual(events, [])
        self.assertFalse((root / 'migrated').exists())
        # Nothing changed yet: no destructive restore plan, the backup stays for reference.
        self.assertNotIn('PLAN B', result.stdout)
        self.assertNotIn('DROP DATABASE', result.stdout)
        self.assertIn('Se detuvo antes de cambiar nada', result.stdout)

    def test_grants_fingerprint_after_failure_stops_after_grants(self):
        root, result, events = self.run_case('fingerprint_after')
        self.assert_failure(result, 'no se pudo leer la huella de grants despues del pase', events, root)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        self.assertIn('PLAN B - volver al respaldo', result.stdout)

    def test_execute_drift_after_grants_stops(self):
        root, result, events = self.run_case('grants_drift')
        self.assert_failure(result, 'el pase cambio grants, permisos o politica que no debia tocar', events, root)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        self.assertIn('PLAN B - volver al respaldo', result.stdout)

    def test_policy_drift_stops_and_names_the_policy(self):
        root, result, events = self.run_case('policy_drift')
        self.assert_failure(result, 'el pase cambio grants, permisos o politica que no debia tocar', events, root)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        log = next((root / 'output').glob('5-control*.log')).read_text()
        self.assertIn('politica vigente, antes:', log)
        self.assertIn('politica vigente, despues: changed-policy', log)

    def test_guard_missing_after_migration_stops_at_verification(self):
        root, result, events = self.run_case('guard_missing')
        self.assert_failure(result, 'la verificacion del techo no quedo completa', events, root)
        self.assertEqual(events, ['migration', 'guards', 'grants'])


if __name__ == '__main__':
    unittest.main()
