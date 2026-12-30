#!/usr/bin/env python3
"""Exercise the public promociones deployment script with fake clients; never connect to a DB.

Run: python3 db/test-pase-promociones-credito-offline.py
The fixture copies only the runner, replaces all SQL clients/helpers, and fails on
unknown SQL. It tests orchestration (order, stop points, writes, plan B, fingerprints),
not MariaDB SQL semantics or a real restore. Promociones = 2027-01-03-promociones-credito
(odd promociones-credito T3 / S7).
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
PROM_PENDIENTE = '0|0|0|0'
PROM_APLICADO = '3|1|15|15'
PUBLICAS = ['45_SP_CREAR_PROMOCION', '45_SP_EDITAR_PROMOCION', '45_SP_AGREGAR_TASA_PROMOCION',
            '45_SP_CAMBIAR_TASA_PROMOCION', '45_SP_BORRAR_TASA_PROMOCION', '45_SP_VALIDAR_PROMOCION',
            '45_SP_ACTIVAR_PROMOCION', '45_SP_DESACTIVAR_PROMOCION', '45_SP_ACORTAR_PROMOCION',
            '45_SP_BORRAR_PROMOCION', '45_SP_LISTAR_PROMOCIONES', '45_SP_LEER_PROMOCION']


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
    if post:
        # Lo que deja aplicar-grants tras el pase: los 12 publicos, por cuenta.
        # MariaDB imprime SHOW GRANTS con el nombre en minusculas (45_sp_..._promocion).
        for name in PUBLICAS:
            print(f"GRANT EXECUTE ON PROCEDURE `BALBU_TECH`.`{name.lower()}` TO `balbu_app`@`{host}`")
    if case == 'grants_drift' and post:
        print(f"GRANT EXECUTE ON PROCEDURE `BALBU_TECH`.`45_SP_MONTO_MAXIMO_FIAR` TO `balbu_app`@`{host}`")
elif 'SELECT Host FROM mysql.user' in q:
    print('%\nlocalhost')
elif q.startswith('SELECT COUNT(*) FROM mysql.user'):
    print('2')
elif q.startswith('SELECT COUNT(*) FROM mysql.procs_priv'):
    print('1')
elif 'FROM mysql.user U' in q:
    # Verificacion por cuenta: EXECUTE de los 12 publicos y de ninguna interna.
    if case == 'exec_missing' and post:
        print('%|11|0\nlocalhost|11|0')
    elif case == 'internal_execute' and post:
        print('%|12|1\nlocalhost|12|1')
    else:
        print('%|12|0\nlocalhost|12|0' if post else '%|0|0\nlocalhost|0|0')
elif 'SHA2' in q and 'PROMOCIONES_CREDITO' in q:
    # Huella de las promociones y sus tasas (sin las columnas nuevas).
    if case == 'promos_fingerprint_before' and not post:
        sys.exit('Injected promotions fingerprint connection failure')
    print('promos-changed' if (case == 'promos_drift' and post) else 'promos-unchanged')
elif 'SHA2' in q and 'P.VIGENTE = 1' in q:
    print('changed-policy' if (case == 'policy_drift' and post) else 'unchanged-policy')
elif 'SHA2' in q and 'FROM POLITICAS_CREDITO' in q:
    print('unchanged-politicas')
elif 'CONCAT_WS' in q and 'mysql.procs_priv' in q:
    if (case == 'fingerprint_before' and not post) or (case == 'fingerprint_after' and post):
        sys.exit('Injected fingerprint connection failure')
    print('%|BALBU_TECH|balbu_app|45_SP_EDITAR_BORRADOR_POLITICA|PROCEDURE|root@localhost|Execute')
elif 'CONCAT_WS' in q and 'mysql.tables_priv' in q:
    pass
elif 'CONCAT_WS' in q and 'PERMISO_POR_RUTINA' in q:
    print('45_SP_EDITAR_BORRADOR_POLITICA|CREDITO_POLITICAS|1')
    if case == 'perm_drift' and post:
        print('45_SP_LEER_POLITICA|CREDITO_POLITICAS|0')
elif "SELECT CONCAT('INSERT INTO mysql.procs_priv" in q:
    for host in ('%', 'localhost'):
        print("INSERT INTO mysql.procs_priv (Host,Db,User,Routine_name,Routine_type,Grantor,Proc_priv) "
              f"VALUES ('{host}','BALBU_TECH','balbu_app','45_SP_EDITAR_BORRADOR_POLITICA','PROCEDURE','root@localhost','Execute');")
elif 'SELECT COUNT(*) FROM information_schema.SCHEMATA' in q:
    print('1')
elif 'BORRADOR_UNICO' in q:
    print('4|1|1|1|14|14')
elif 'TOPE_MANUAL' in q:
    print('0|0|0|0|0|0' if case == 'topes_missing' else '3|4|3|2|1|2')
elif "LOCATE('100000'" in q:
    print(TECHO_PENDIENTE if (case == 'techo_missing' and not post) else TECHO_APLICADO)
elif "LOCATE('0.30'" in q:
    # Capacidad: [columna | CHECK | rutinas con 0.30 | parametros de EDITAR].
    if case == 'capacidad_missing':
        print(CAP_PENDIENTE)
    elif case == 'capacidad_half':
        print('1|0|3|10')
    else:
        print(CAP_APLICADO)
elif 'ID_EMPLEADO_ESTADO' in q and 'information_schema' in q:
    # Estado de las promociones: [columnas | FK | 15 rutinas | 15 permisos].
    if case == 'already_applied' or (post and case not in ('promo_half_after',)):
        print(PROM_APLICADO)
    elif case == 'promo_half' and not post:
        print('3|0|15|15')
    elif case == 'promo_half_after' and post:
        print('3|1|14|15')
    else:
        print(PROM_PENDIENTE)
elif 'BORRADOR_UNICO' not in q and 'EXIGIR=1' in q and 'PERMISO_POR_RUTINA' in q:
    print('14' if (case == 'perm_missing' and post) else '15')
elif 'SP_EXIGIR_PERMISO' in q and 'ROUTINE_DEFINITION' in q:
    print('14' if (case == 'guard_missing' and post) else '15')
elif q == 'SELECT COUNT(*) FROM POLITICAS_CREDITO WHERE VIGENTE = 1':
    print('2' if case == 'two_policies' else '1')
elif 'SELECT COUNT(*) FROM TURNO_CAJA' in q:
    print('1' if case == 'open_shift' else '0')
else:
    sys.exit('Unexpected query: ' + q)
'''

PUBLICAS = ['45_SP_CREAR_PROMOCION', '45_SP_EDITAR_PROMOCION', '45_SP_AGREGAR_TASA_PROMOCION',
            '45_SP_CAMBIAR_TASA_PROMOCION', '45_SP_BORRAR_TASA_PROMOCION', '45_SP_VALIDAR_PROMOCION',
            '45_SP_ACTIVAR_PROMOCION', '45_SP_DESACTIVAR_PROMOCION', '45_SP_ACORTAR_PROMOCION',
            '45_SP_BORRAR_PROMOCION', '45_SP_LISTAR_PROMOCIONES', '45_SP_LEER_PROMOCION']


class DeploymentTest(unittest.TestCase):
    def run_case(self, case, extra_env=None, expected_stderr=''):
        temporary = tempfile.TemporaryDirectory(prefix='promociones-offline-')
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        db, bin_dir = root / 'db', root / 'bin'
        db.mkdir()
        bin_dir.mkdir()
        shutil.copyfile(Path(__file__).with_name('pase-promociones-credito.sh'), db / 'pase-promociones-credito.sh')
        (root / 'events').write_text('')
        (db / 'migraciones').mkdir()
        for suffix, text in (('.sql', '-- MIGRATION'), ('-rollback.sql', '-- ROLLBACK')):
            (db / 'migraciones' / ('2027-01-03-promociones-credito' + suffix)).write_text(text)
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
        env.update(extra_env or {})
        result = subprocess.run(['bash', str(db / 'pase-promociones-credito.sh')],
                                env=env, cwd=root, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=30)
        # stderr exacto: vacio, salvo la unica linea legitima de un caso (error inyectado del fake).
        self.assertEqual(result.stderr, expected_stderr, result.stderr)
        return root, result, (root / 'events').read_text().splitlines()

    def assert_failure(self, result, message, events, root):
        self.assertEqual(result.returncode, 1, result.stdout)
        errors = [line.split(' ERROR: ', 1)[1] for line in result.stdout.splitlines() if ' ERROR: ' in line]
        self.assertEqual(errors, [message], result.stdout)
        self.assertNotIn('PASE PROMOCIONES-CREDITO TERMINADO', result.stdout)

    def assert_no_plan_b(self, result):
        self.assertNotIn('PLAN B', result.stdout)
        self.assertNotIn('DROP DATABASE', result.stdout)

    def assert_stopped_before_writes(self, result, root, events, message):
        self.assert_failure(result, message, events, root)
        self.assertEqual(events, [])
        self.assertFalse((root / 'migrated').exists())
        self.assert_no_plan_b(result)

    def assert_plan_b_after_write(self, result, events, message, root):
        self.assert_failure(result, message, events, root)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        self.assertIn('PLAN B - volver al respaldo', result.stdout)
        self.assertIn('El pase se detuvo DESPUES de empezar a cambiar la base.', result.stdout)

    # --- Camino normal -----------------------------------------------------------------

    def test_normal_path_backs_up_then_applies_in_order_without_plan_b(self):
        root, result, events = self.run_case('normal')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('PASE PROMOCIONES-CREDITO TERMINADO', result.stdout)
        self.assertEqual(events, ['migration', 'guards', 'grants'])
        self.assert_no_plan_b(result)
        output = root / 'output'
        backup = next(output.glob('grants-*-antes-*.sql')).read_text()
        self.assertIn('GRANT USAGE ON *.* TO `balbu_app`@`%`;', backup)
        self.assertIn('GRANT USAGE ON *.* TO `balbu_app`@`localhost`;', backup)
        self.assertIn('FLUSH PRIVILEGES;', backup)
        # Los EXECUTE de promociones no existian antes: no van al archivo de grants previo.
        self.assertNotIn('PROMOCION', backup)
        self.assertTrue(next(output.glob('respaldo-*.sql')).read_text().rstrip().endswith('-- Dump completed'))
        self.assertIn('guardas SP_EXIGIR_PERMISO en las 15 rutinas de promociones: 15 de 15', result.stdout)
        self.assertIn('EXECUTE de balbu_app en los 12 publicos: 2 de 2 cuentas', result.stdout)
        self.assertIn('promociones y tasas existentes: sin cambios', result.stdout)

    def test_clean_path_shows_no_plan_b_even_with_fingerprints_matching(self):
        root, result, events = self.run_case('normal')
        self.assertNotIn('PLAN B', result.stdout)
        self.assertIn('huella de grants de balbu_app (sin promociones) antes', result.stdout)

    # --- Parada antes de cambiar nada ---------------------------------------------------

    def test_already_applied_stops_without_writes(self):
        root, result, events = self.run_case('already_applied')
        self.assert_failure(result, 'las promociones YA ESTAN APLICADAS (3|1|15|15): no se repite', events, root)
        self.assertEqual(events, [])
        self.assertEqual(list((root / 'output').glob('respaldo-*.sql')), [])
        self.assert_no_plan_b(result)

    def test_half_applied_stops_before_writes(self):
        root, result, events = self.run_case('promo_half')
        self.assert_failure(result, 'estado a medias de las promociones (3|0|15|15; '
                                    'pendiente=0|0|0|0, aplicada=3|1|15|15): revisar la base antes de seguir',
                            events, root)
        self.assertEqual(events, [])
        self.assert_no_plan_b(result)

    def test_missing_capacidad_prerequisite_stops_before_writes(self):
        root, result, events = self.run_case('capacidad_missing')
        self.assert_failure(result, 'falta el pase de capacidad (estado 0|0|3|10; completo=1|1|0|11): '
                                    'correr antes db/archivo/pases/pase-capacidad-credito.sh', events, root)
        self.assertEqual(events, [])
        self.assert_no_plan_b(result)

    def test_half_capacidad_stops_before_writes(self):
        root, result, events = self.run_case('capacidad_half')
        self.assert_failure(result, 'estado a medias de la capacidad de pago (1|0|3|10; '
                                    'pendiente=0|0|3|10, aplicada=1|1|0|11): revisar la base antes de seguir',
                            events, root)
        self.assertEqual(events, [])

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

    def test_app_not_confirmed_closed_stops_before_writes(self):
        root, result, events = self.run_case('normal', {'PASE_APP_CERRADA': ''})
        self.assert_failure(result, 'sin terminal: hace falta PASE_APP_CERRADA=SI (app cerrada en todas las PC)',
                            events, root)
        self.assertEqual(events, [])

    def test_production_port_refused_without_ensayo_flag(self):
        root, result, events = self.run_case('normal', {'PASE_ENSAYO': '0', 'DB_PORT': '3310'})
        self.assert_failure(result, 'produccion es 127.0.0.1:3306 (DB_HOST=127.0.0.1 DB_PORT=3310); '
                                    'los ensayos usan PASE_ENSAYO=1', events, root)
        self.assertEqual(events, [])

    def test_grants_fingerprint_before_failure_stops_before_migration(self):
        root, result, events = self.run_case('fingerprint_before')
        self.assert_failure(result, 'no se pudo leer la huella de grants antes del pase', events, root)
        self.assertEqual(events, [])
        self.assertFalse((root / 'migrated').exists())
        self.assert_no_plan_b(result)
        self.assertIn('Se detuvo antes de cambiar nada', result.stdout)

    def test_promotions_fingerprint_before_failure_stops_before_migration(self):
        # Unica linea de stderr legitima: el error que el fake inyecta en la huella de promociones.
        root, result, events = self.run_case(
            'promos_fingerprint_before',
            expected_stderr='Injected promotions fingerprint connection failure\n')
        self.assert_failure(result, 'no se pudo leer la huella de promociones antes del pase', events, root)
        self.assertEqual(events, [])
        self.assert_no_plan_b(result)
        self.assertIn('Se detuvo antes de cambiar nada', result.stdout)

    # --- Parada despues de empezar: plan B ----------------------------------------------

    def test_grants_fingerprint_after_failure_stops_after_grants_with_plan_b(self):
        root, result, events = self.run_case('fingerprint_after')
        self.assert_plan_b_after_write(result, events, 'no se pudo leer la huella de grants despues del pase', root)

    def test_grant_drift_outside_promotions_stops_with_plan_b(self):
        root, result, events = self.run_case('grants_drift')
        self.assert_plan_b_after_write(result, events,
                                       'el pase cambio grants, permisos, politica o promociones que no debia tocar',
                                       root)

    def test_policy_drift_stops_and_names_the_policy(self):
        root, result, events = self.run_case('policy_drift')
        self.assert_plan_b_after_write(result, events,
                                       'el pase cambio grants, permisos, politica o promociones que no debia tocar',
                                       root)
        log = next((root / 'output').glob('5-control*.log')).read_text()
        self.assertIn('politica vigente, antes:', log)
        self.assertIn('politica vigente, despues: changed-policy', log)

    def test_permission_drift_outside_promotions_stops_with_plan_b(self):
        root, result, events = self.run_case('perm_drift')
        self.assert_plan_b_after_write(result, events,
                                       'el pase cambio grants, permisos, politica o promociones que no debia tocar',
                                       root)
        log = next((root / 'output').glob('5-control*.log')).read_text()
        self.assertIn('PERMISO_POR_RUTINA (sin promociones) cambio', log)

    def test_existing_promotions_or_rates_changed_stop_with_plan_b(self):
        root, result, events = self.run_case('promos_drift')
        self.assert_plan_b_after_write(result, events,
                                       'el pase cambio grants, permisos, politica o promociones que no debia tocar',
                                       root)
        log = next((root / 'output').glob('5-control*.log')).read_text()
        self.assertIn('promociones y tasas existentes, antes:', log)
        self.assertIn('promociones y tasas existentes, despues: promos-changed', log)

    def test_missing_guard_after_migration_stops_at_verification_with_plan_b(self):
        root, result, events = self.run_case('guard_missing')
        self.assert_plan_b_after_write(result, events,
                                       'la verificacion de las promociones no quedo completa', root)

    def test_missing_permission_row_after_migration_stops_at_verification_with_plan_b(self):
        root, result, events = self.run_case('perm_missing')
        self.assert_plan_b_after_write(result, events,
                                       'la verificacion de las promociones no quedo completa', root)

    def test_missing_public_execute_stops_at_verification_with_plan_b(self):
        root, result, events = self.run_case('exec_missing')
        self.assert_plan_b_after_write(result, events,
                                       'la verificacion de las promociones no quedo completa', root)

    def test_internal_execute_granted_stops_at_verification_with_plan_b(self):
        root, result, events = self.run_case('internal_execute')
        self.assert_plan_b_after_write(result, events,
                                       'la verificacion de las promociones no quedo completa', root)

    def test_half_applied_after_migration_stops_at_verification_with_plan_b(self):
        root, result, events = self.run_case('promo_half_after')
        self.assert_plan_b_after_write(result, events,
                                       'la verificacion de las promociones no quedo completa', root)


if __name__ == '__main__':
    unittest.main()
