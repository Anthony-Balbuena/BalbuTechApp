#!/usr/bin/env python3
"""Exercise the public capacity deployment script with fake clients; never connect to a DB.

Run: python3 db/archivo/pases/test-pase-capacidad-credito-offline.py
The fixture copies only the runner, replaces all SQL clients/helpers, and fails on
unknown SQL. It tests orchestration (order, stop points, writes, plan B), not MariaDB
SQL semantics or a real restore. Capacidad = 2027-01-02-capacidad-credito
(odd capacidad-credito-editable T3 / S6).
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
TECHO_APLICADO = '0|2'
TECHO_PENDIENTE = '2|0'
CAP_PENDIENTE = '0|0|3|10'
CAP_APLICADO = '1|1|0|11'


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
    print(f"GRANT EXECUTE ON PROCEDURE `BALBU_TECH`.`45_SP_EDITAR_BORRADOR_POLITICA` TO `balbu_app`@`{host}`")
elif 'SELECT Host FROM mysql.user' in q:
    print('%\nlocalhost')
elif 'SELECT COUNT(*) FROM mysql.user' in q:
    print('2')
elif 'SELECT COUNT(*) FROM mysql.procs_priv' in q:
    print('1')
elif 'SELECT COUNT(*) FROM information_schema.SCHEMATA' in q:
    print('1')
elif 'SELECT CONCAT_WS' in q and 'mysql.procs_priv' in q:
    if (case == 'fingerprint_before' and not post) or (case == 'fingerprint_after' and post):
        sys.exit('Injected fingerprint connection failure')
    print('%|BALBU_TECH|balbu_app|45_SP_EDITAR_BORRADOR_POLITICA|PROCEDURE|root@localhost|Execute')
    if case == 'grants_drift' and post:
        print('%|BALBU_TECH|balbu_app|45_SP_MONTO_MAXIMO_FIAR|PROCEDURE|root@localhost|Execute')
elif 'SELECT CONCAT_WS' in q and 'mysql.tables_priv' in q:
    pass
elif 'SELECT CONCAT_WS' in q and 'PERMISO_POR_RUTINA' in q:
    print('45_SP_EDITAR_BORRADOR_POLITICA|CREDITO_POLITICAS|1')
elif "SELECT CONCAT('INSERT INTO mysql.procs_priv" in q:
    for host in ('%', 'localhost'):
        print("INSERT INTO mysql.procs_priv (Host,Db,User,Routine_name,Routine_type,Grantor,Proc_priv) "
              f"VALUES ('{host}','BALBU_TECH','balbu_app','45_SP_EDITAR_BORRADOR_POLITICA','PROCEDURE','root@localhost','Execute');")
elif 'BORRADOR_UNICO' in q:
    print('4|1|1|1|14|14')
elif 'TOPE_MANUAL' in q:
    print('0|0|0|0|0|0' if case == 'topes_missing' else '3|4|3|2|1|2')
elif 'LOCATE(\'100000\'' in q:
    if case == 'techo_missing' and not post:
        print(TECHO_PENDIENTE)
    else:
        print(TECHO_APLICADO)
elif "LOCATE('0.30'" in q:
    # Estado de la capacidad: [columna | CHECK | rutinas con 0.30 | parametros de EDITAR].
    if case == 'already_applied' or (post and case != 'editar_10'):
        print(CAP_APLICADO)
    elif case == 'editar_10' and post:
        print('1|1|0|10')
    elif case == 'half_applied' and not post:
        print('1|0|3|10')
    else:
        print(CAP_PENDIENTE)
elif 'SP_EXIGIR_PERMISO' in q and 'ROUTINE_DEFINITION' in q:
    print('5' if (case == 'guard_missing' and post) else '6')
elif q == 'SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE CAPACIDAD_PCT <> 30.00':
    print('1' if (case == 'rows_not_30' and post) else '0')
elif q == 'SELECT CAPACIDAD_PCT FROM POLITICAS_CREDITO WHERE VIGENTE = 1':
    print('30.00')
elif q == 'SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE VIGENTE = 1':
    print('2' if case == 'two_policies' else '1')
elif 'SELECT COUNT(*) FROM TURNO_CAJA' in q:
    print('1' if case == 'open_shift' else '0')
elif 'group_concat_max_len' in q:
    print('changed-policy' if (case == 'policy_drift' and post) else 'unchanged-policy')
else:
    sys.exit('Unexpected query: ' + q)
'''


class DeploymentTest(unittest.TestCase):
    def run_case(self, case):
        temporary = tempfile.TemporaryDirectory(prefix='capacidad-offline-')
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        db, bin_dir = root / 'db', root / 'bin'
        db.mkdir()
        bin_dir.mkdir()
        (db / 'archivo' / 'pases').mkdir(parents=True)
        shutil.copyfile(Path(__file__).with_name('pase-capacidad-credito.sh'), db / 'archivo' / 'pases' / 'pase-capacidad-credito.sh')
        (root / 'events').write_text('')
        (db / 'migraciones').mkdir()
        for suffix, text in (('.sql', '-- MIGRATION'), ('-rollback.sql', '-- ROLLBACK')):
            (db / 'migraciones' / ('2027-01-02-capacidad-credito' + suffix)).write_text(text)
        (db / 'grant-minimos.sql').write_text('-- 45_SP_EDITAR_BORRADOR_POLITICA\n')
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
        result = subprocess.run(['bash', str(db / 'archivo' / 'pases' / 'pase-capacidad-credito.sh')],
                                env=env, cwd=root, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.stderr, '', result.stderr)
        return root, result, (root / 'events').read_text().splitlines()

    def assert_failure(self, result, message, events, root):
        self.assertEqual(result.returncode, 1, result.stdout)
        errors = [line.split(' ERROR: ', 1)[1] for line in result.stdout.splitlines() if ' ERROR: ' in line]
        self.assertEqual(errors, [message], result.stdout)
        self.assertNotIn('PASE CAPACIDAD-CREDITO TERMINADO', result.stdout)

    def assert_no_plan_b(self, result):
        self.assertNotIn('PLAN B', result.stdout)
        self.assertNotIn('DROP DATABASE', result.stdout)
        self.assertNotIn('NO CORRAS ESTAS LINEAS', result.stdout)

    def test_normal_path_backs_up_then_applies_in_order_without_plan_b(self):
        root, result, events = self.run_case('normal')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('PASE CAPACIDAD-CREDITO TERMINADO', result.stdout)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        # The plan B is only printed after the first write; a clean run never shows it.
        self.assert_no_plan_b(result)
        output = root / 'output'
        backup = next(output.glob('grants-*-antes-*.sql')).read_text()
        self.assertIn('GRANT USAGE ON *.* TO `balbu_app`@`%`;', backup)
        self.assertIn('GRANT USAGE ON *.* TO `balbu_app`@`localhost`;', backup)
        self.assertIn('FLUSH PRIVILEGES;', backup)
        self.assertTrue(next(output.glob('respaldo-*.sql')).read_text().rstrip().endswith('-- Dump completed'))
        self.assertIn('politica vigente: 1', result.stdout)
        self.assertIn('CAPACIDAD_PCT = 30 en todas las filas', result.stdout)

    def test_already_applied_stops_without_writes(self):
        root, result, events = self.run_case('already_applied')
        self.assert_failure(result, 'la capacidad de pago YA ESTA APLICADA (1|1|0|11): no se repite', events, root)
        self.assertEqual(events, [])
        self.assertEqual(list((root / 'output').glob('respaldo-*.sql')), [])
        self.assert_no_plan_b(result)

    def test_half_applied_stops_before_writes(self):
        root, result, events = self.run_case('half_applied')
        self.assert_failure(result, 'estado a medias de la capacidad de pago (1|0|3|10; '
                                    'pendiente=0|0|3|10, aplicada=1|1|0|11): revisar la base antes de seguir',
                            events, root)
        self.assertEqual(events, [])
        self.assert_no_plan_b(result)

    def test_missing_techo_prerequisite_stops_before_writes(self):
        root, result, events = self.run_case('techo_missing')
        self.assert_failure(result, 'falta el pase de techo (estado 2|0; completo=0|2): '
                                    'correr antes db/archivo/pases/pase-techo-credito.sh', events, root)
        self.assertEqual(events, [])
        self.assert_no_plan_b(result)

    def test_missing_topes_prerequisite_stops_before_writes(self):
        root, result, events = self.run_case('topes_missing')
        self.assert_failure(result, 'falta o esta a medias el pase de topes (estado 0|0|0|0|0|0; '
                                    'completo=3|4|3|2|1|2): correr antes db/archivo/pases/pase-topes-credito.sh', events, root)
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
        self.assert_no_plan_b(result)
        self.assertIn('Se detuvo antes de cambiar nada', result.stdout)

    def test_grants_fingerprint_after_failure_stops_after_grants_with_plan_b(self):
        root, result, events = self.run_case('fingerprint_after')
        self.assert_failure(result, 'no se pudo leer la huella de grants despues del pase', events, root)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        self.assertIn('PLAN B - volver al respaldo', result.stdout)

    def test_execute_drift_after_grants_stops_with_plan_b(self):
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

    def test_missing_guard_after_migration_stops_at_verification_with_plan_b(self):
        root, result, events = self.run_case('guard_missing')
        self.assert_failure(result, 'la verificacion de la capacidad no quedo completa', events, root)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        self.assertIn('PLAN B - volver al respaldo', result.stdout)

    def test_historical_row_not_30_after_migration_stops_at_verification(self):
        root, result, events = self.run_case('rows_not_30')
        self.assert_failure(result, 'la verificacion de la capacidad no quedo completa', events, root)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        self.assertIn('PLAN B - volver al respaldo', result.stdout)

    def test_edit_procedure_with_ten_params_after_migration_stops_at_verification(self):
        root, result, events = self.run_case('editar_10')
        self.assert_failure(result, 'la verificacion de la capacidad no quedo completa', events, root)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        self.assertIn('PLAN B - volver al respaldo', result.stdout)


if __name__ == '__main__':
    unittest.main()
