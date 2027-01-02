#!/usr/bin/env python3
"""Exercise the guarded T1–T3 sales-promotion pass with fake MariaDB clients only.

Run: python3 db/test-pase-promociones-venta-offline.py
No connection to any database is made; the fixture copies the runner into a
private temporary repository and replaces all database, guard and grant tools.
"""
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import unittest


PASS_SOURCE = Path(__file__).with_name("pase-promociones-venta.sh")
MIGRATIONS = (
    "2027-01-08-promocion-descuento",
    "2027-01-09-venta-promocion",
    "2027-01-10-promos-venta-carrito",
)
GUARDAS_T1_T3 = (
    "45_SP_VALIDAR_DESCUENTO_PROMOCION",
    "45_SP_CREAR_PROMOCION_INTERNA",
    "45_SP_EDITAR_PROMOCION_INTERNA",
    "45_SP_CREAR_PROMOCION_V2",
    "45_SP_EDITAR_PROMOCION_V2",
    "45_SP_CREAR_PROMOCION_V3",
    "45_SP_EDITAR_PROMOCION_V3",
    "45_SP_CREAR_PROMOCION",
    "45_SP_EDITAR_PROMOCION",
    "45_SP_LISTAR_PROMOCIONES",
    "45_SP_LEER_PROMOCION",
    "SP_AGREGAR_DETALLE_VENTA_INTERNA",
    "SP_AGREGAR_DETALLE_VENTA",
    "SP_AGREGAR_DETALLE_VENTA_PROMO",
    "SP_REGISTRAR_DEVOLUCION",
    "45_SP_PUEDE_CAMBIAR_PROMOCION",
    "45_SP_LISTAR_PROMOS_VENTA_PRODUCTO",
)
GUARDAS_T1_T3_FUTURAS = (
    "45_SP_VALIDAR_DESCUENTO_PROMOCION",
    "45_SP_CREAR_PROMOCION_V3",
    "45_SP_EDITAR_PROMOCION_V3",
    "SP_AGREGAR_DETALLE_VENTA_INTERNA",
    "SP_AGREGAR_DETALLE_VENTA_PROMO",
    "45_SP_LISTAR_PROMOS_VENTA_PRODUCTO",
)

CLIENT = r'''#!/usr/bin/env python3
import os
from pathlib import Path
import stat
import sys

root = Path(os.environ["FAKE_STATE"])
case = os.environ["FAKE_CASE"]
events = root / "events"
auth_events = root / "auth_events"

def event(name):
    with events.open("a") as stream:
        stream.write(name + "\n")

def auth_event(name):
    with auth_events.open("a") as stream:
        stream.write(name + "\n")

def record_auth():
    auth_event("client-env-mysql-pwd:" + ("present" if "MYSQL_PWD" in os.environ else "absent"))
    auth_event("client-env-admin-password:" + ("present" if "DB_ADMIN_PASSWORD" in os.environ else "absent"))
    auth_event("client-env-root-password:" + ("present" if "DB_ROOT_PASSWORD" in os.environ else "absent"))
    option_arg = next((arg for arg in sys.argv[1:] if arg.startswith((
        "--defaults-extra-file=", "--defaults-file="
    ))), None)
    if not option_arg:
        auth_event("client-option-file:missing")
        return
    option_path = Path(option_arg.split("=", 1)[1])
    auth_event("client-option-file-first:" + ("yes" if option_arg == sys.argv[1] else "no"))
    auth_event("client-option-file-mode:" + format(stat.S_IMODE(option_path.stat().st_mode), "04o"))
    auth_event("client-option-file-password:" + (
        "present" if 'password="fake-only"' in option_path.read_text() else "absent"
    ))
    auth_event("client-option-file-path:" + str(option_path))

record_auth()

def root_route():
    socket_route = "--protocol=socket" in sys.argv and any(
        arg.startswith("--socket=") for arg in sys.argv
    )
    with (root / "routes").open("a") as stream:
        stream.write(("socket" if socket_route else "tcp") + "\n")

def applied():
    return sum(1 for line in events.read_text().splitlines() if line.startswith("migration:")) == 3

def grants_applied():
    return sum(1 for line in events.read_text().splitlines() if line.startswith("grant:")) == 3

if "-e" not in sys.argv:
    sql = sys.stdin.read()
    if "GRANT EXECUTE" in sql:
        root_route()
        target = "BALBU_TECH_TEST_LAB" if "BALBU_TECH_TEST_LAB" in sql else "BALBU_TECH"
        event("grant:" + target)
        if case == "grant_failure" and sql.startswith("GRANT EXECUTE"):
            sys.exit(1)
        sys.exit(0)
    if "T1 promociones-venta" in sql:
        event("migration:t1")
    elif "T1b promociones-venta" in sql:
        event("migration:t1b")
        if case == "migration_failure":
            sys.exit(1)
    elif "T3 promociones-venta" in sql:
        event("migration:t3")
    else:
        sys.exit("Unexpected SQL input: " + sql[:120])
    sys.exit(0)

query = sys.argv[sys.argv.index("-e") + 1]
if "@@port" in query and "@@datadir" in query:
    root_route()
    if case == "wrong_root_target":
        print("3306|/tmp/not-the-lab")
    else:
        lab_data = Path(os.environ["HOME"]) / ".local/share/balbutech-lab/data"
        print(f"3310|{lab_data}")
elif query == "SELECT CURRENT_USER()":
    print("balbu_admin@localhost")
elif query.startswith("SHOW GRANTS FOR CURRENT_USER()"):
    db = os.environ.get("DB_NAME", "BALBU_TECH_TEST_LAB")
    print(f"GRANT ALL PRIVILEGES ON `{db}`.* TO `balbu_admin`@`localhost`")
elif "information_schema.SCHEMATA" in query:
    print("1")
elif "TIPO_DESCUENTO" in query and "FK_DETALLE_VENTA_PROMOCION" in query:
    if case == "already_applied" or (case not in ("partial",) and applied()):
        print("2|1|3|3|2|1|1|2|2|1")
    elif case == "partial":
        print("2|0|0|0|0|0|0|0|0|0")
    else:
        print("0|0|0|0|0|0|0|0|0|0")
elif "FROM DETALLES_VENTA" in query and "SUBTOTAL" in query:
    print("0|0|0|0")
elif "SELECT COUNT(*) FROM PROMOCIONES_CREDITO" in query:
    print("0")
elif "TIPO_DESCUENTO='NINGUNO'" in query:
    print("0")
elif "ROUTINE_NAME NOT IN" in query:
    print("18|17" if case == "guard_scope_drift" else "17|17")
elif "LOCATE('SP_EXIGIR_PERMISO('" in query:
    applied_guards = any(line.startswith("guards:apply:") for line in events.read_text().splitlines())
    print("17" if applied_guards else "0")
elif "PERMISO_POR_RUTINA" in query and "CREDITO_POLITICAS" in query:
    print("2|1|2")
elif "mysql.user" in query and "balbu_app" in query:
    root_route()
    if "COUNT(*)" in query:
        print("2")
    else:
        print("localhost\n%")
elif "mysql.procs_priv" in query and "45_SP_CREAR_PROMOCION_V3" in query:
    root_route()
    print("8" if grants_applied() or case == "already_applied" else "0")
elif "TURNO_CAJA" in query:
    print("1" if case == "open_shift" else "0")
else:
    sys.exit("Unexpected query: " + query)
'''

DUMP = r'''#!/usr/bin/env bash
if [[ "${MYSQL_PWD+x}" == x ]]; then
  printf '%s\n' 'dump-env-mysql-pwd:present' >> "$FAKE_STATE/auth_events"
else
  printf '%s\n' 'dump-env-mysql-pwd:absent' >> "$FAKE_STATE/auth_events"
fi
if [[ "${DB_ADMIN_PASSWORD+x}" == x ]]; then
  printf '%s\n' 'dump-env-admin-password:present' >> "$FAKE_STATE/auth_events"
else
  printf '%s\n' 'dump-env-admin-password:absent' >> "$FAKE_STATE/auth_events"
fi
option_arg="${1:-}"
if [[ "$option_arg" == --defaults-extra-file=* ]]; then
  option_file="${option_arg#*=}"
  printf '%s\n' 'dump-option-file-first:yes' >> "$FAKE_STATE/auth_events"
  printf 'dump-option-file-mode:%s\n' "$(stat -c '%a' "$option_file")" >> "$FAKE_STATE/auth_events"
  if grep -Fq 'password="fake-only"' "$option_file"; then
    printf '%s\n' 'dump-option-file-password:present' >> "$FAKE_STATE/auth_events"
  else
    printf '%s\n' 'dump-option-file-password:absent' >> "$FAKE_STATE/auth_events"
  fi
  printf 'client-option-file-path:%s\n' "$option_file" >> "$FAKE_STATE/auth_events"
else
  printf '%s\n' 'dump-option-file:missing' >> "$FAKE_STATE/auth_events"
fi
if [[ " $* " == *" --no-data "* ]]; then
  printf '%s\n' '-- Dump completed'
else
  if [[ "${FAKE_CASE:-}" == backup_failure ]]; then exit 1; fi
  printf '%s\n' '-- Dump completed'
fi
'''

PYTHON = r'''#!/usr/bin/env bash
if [[ "${1:-}" == "-c" ]]; then
  [[ "${MYSQL_PWD+x}" == x ]] && printf '%s\n' 'writer-env-mysql-pwd:present' >> "$FAKE_STATE/auth_events" || printf '%s\n' 'writer-env-mysql-pwd:absent' >> "$FAKE_STATE/auth_events"
  [[ "${DB_ADMIN_PASSWORD+x}" == x ]] && printf '%s\n' 'writer-env-admin-password:present' >> "$FAKE_STATE/auth_events" || printf '%s\n' 'writer-env-admin-password:absent' >> "$FAKE_STATE/auth_events"
  [[ "${DB_ROOT_PASSWORD+x}" == x ]] && printf '%s\n' 'writer-env-root-password:present' >> "$FAKE_STATE/auth_events" || printf '%s\n' 'writer-env-root-password:absent' >> "$FAKE_STATE/auth_events"
  [[ "${DB_CLIENT_FILE_PASSWORD+x}" == x ]] && printf '%s\n' 'writer-env-client-file-password:present' >> "$FAKE_STATE/auth_events" || printf '%s\n' 'writer-env-client-file-password:absent' >> "$FAKE_STATE/auth_events"
  if [[ " $* " == *"fake-only"* ]]; then
    printf '%s\n' 'writer-argv-password:present' >> "$FAKE_STATE/auth_events"
  else
    printf '%s\n' 'writer-argv-password:absent' >> "$FAKE_STATE/auth_events"
  fi
fi
if [[ "${1:-}" == "db/injectar-guardas.py" ]]; then
  [[ "${MYSQL_PWD+x}" == x ]] && printf '%s\n' 'guard-env-mysql-pwd:present' >> "$FAKE_STATE/auth_events" || printf '%s\n' 'guard-env-mysql-pwd:absent' >> "$FAKE_STATE/auth_events"
  [[ "${DB_ADMIN_PASSWORD+x}" == x ]] && printf '%s\n' 'guard-env-admin-password:present' >> "$FAKE_STATE/auth_events" || printf '%s\n' 'guard-env-admin-password:absent' >> "$FAKE_STATE/auth_events"
  if [[ -n "${DB_ADMIN_CLIENT_FILE:-}" && -f "$DB_ADMIN_CLIENT_FILE" ]]; then
    printf 'client-option-file-path:%s\n' "$DB_ADMIN_CLIENT_FILE" >> "$FAKE_STATE/auth_events"
    printf 'guard-option-file-mode:%s\n' "$(stat -c '%a' "$DB_ADMIN_CLIENT_FILE")" >> "$FAKE_STATE/auth_events"
    if grep -Fq 'password="fake-only"' "$DB_ADMIN_CLIENT_FILE"; then
      printf '%s\n' 'guard-option-file-password:present' >> "$FAKE_STATE/auth_events"
    else
      printf '%s\n' 'guard-option-file-password:absent' >> "$FAKE_STATE/auth_events"
    fi
  else
    printf '%s\n' 'guard-option-file:missing' >> "$FAKE_STATE/auth_events"
  fi
  mode=dry
  [[ " $* " == *" --aplicar "* ]] && mode=apply
  if [[ " $* " == *" --solo-rutinas "* ]]; then
    printf 'guards:%s:scoped\n' "$mode" >> "$FAKE_STATE/events"
    printf 'scope=%s\n' "${4:-}" >> "$FAKE_STATE/guard_args"
    if [[ " $* " == *" --rutinas-futuras "* ]]; then
      printf 'future=%s\n' "${6:-}" >> "$FAKE_STATE/guard_args"
    else
      printf 'future=<none>\n' >> "$FAKE_STATE/guard_args"
    fi
  else
    printf 'guards:%s:global\n' "$mode" >> "$FAKE_STATE/events"
  fi
  exit 0
fi
exec /usr/bin/python3 "$@"
'''


class DeploymentTest(unittest.TestCase):
    def run_case(self, case, overrides=None, create_lab_socket=True):
        temporary = tempfile.TemporaryDirectory(prefix="pvo-", dir="/tmp")
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        db = root / "db"
        migrations = db / "migraciones"
        bin_dir = root / "bin"
        migrations.mkdir(parents=True)
        bin_dir.mkdir()
        shutil.copyfile(PASS_SOURCE, db / "pase-promociones-venta.sh")
        (root / "events").write_text("")
        (root / "routes").write_text("")
        (root / "auth_events").write_text("")
        if create_lab_socket:
            lab_socket = root / ".local/share/balbutech-lab/run/mariadb.sock"
            lab_socket.parent.mkdir(parents=True)
            listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            listener.bind(str(lab_socket))
            listener.close()
        for name in MIGRATIONS:
            (migrations / (name + ".sql")).write_text("-- " + name.replace("2027-01-08-promocion-descuento", "T1 promociones-venta").replace("2027-01-09-venta-promocion", "T1b promociones-venta").replace("2027-01-10-promos-venta-carrito", "T3 promociones-venta") + "\n")
            (migrations / (name + "-grants.sql")).write_text("GRANT EXECUTE ON PROCEDURE BALBU_TECH.sample TO 'balbu_app'@'localhost';\n")
        (db / "injectar-guardas.py").write_text("# replaced by the fixture PATH wrapper\n")
        env = {
            "PATH": str(bin_dir) + os.pathsep + os.defpath,
            "HOME": str(root), "FAKE_STATE": str(root), "FAKE_CASE": case,
            "DB_HOST": "127.0.0.1", "DB_PORT": "3310", "DB_NAME": "BALBU_TECH_TEST_LAB",
            "DB_ADMIN_USER": "balbu_admin", "DB_APP_USER": "balbu_app",
            "DB_ADMIN_PASSWORD": "fake-only", "DB_ROOT_PASSWORD": "fake-only",
            "GRANTS_VIA": "clave", "PASE_ENSAYO": "1", "PASE_APP_CERRADA": "SI",
        }
        env.update(overrides or {})
        for name, content in (("mariadb", CLIENT), ("mariadb-dump", DUMP), ("python3", PYTHON)):
            path = bin_dir / name
            path.write_text(content)
            path.chmod(0o700)
        result = subprocess.run(
            ["bash", str(db / "pase-promociones-venta.sh")], env=env, cwd=root,
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30,
        )
        events = (root / "events").read_text().splitlines()
        return root, result, events

    def test_normal_path_orders_migrations_guards_grants_and_targets_lab(self):
        root, result, events = self.run_case("normal", {"MYSQL_PWD": "stale-env"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASE PROMOCIONES-VENTA TERMINADO", result.stdout)
        self.assertEqual(events, [
            "guards:dry:scoped", "migration:t1", "migration:t1b", "migration:t3", "guards:apply:scoped",
            "grant:BALBU_TECH_TEST_LAB", "grant:BALBU_TECH_TEST_LAB", "grant:BALBU_TECH_TEST_LAB",
        ])
        guard_args = (root / "guard_args").read_text().splitlines()
        expected_scope = "scope=" + ",".join(GUARDAS_T1_T3)
        expected_future = "future=" + ",".join(GUARDAS_T1_T3_FUTURAS)
        self.assertEqual(guard_args, [
            expected_scope, expected_future,
            expected_scope, "future=<none>",
        ])
        auth_events = (root / "auth_events").read_text().splitlines()
        self.assertNotIn("client-env-mysql-pwd:present", auth_events)
        self.assertNotIn("client-env-admin-password:present", auth_events)
        self.assertNotIn("client-env-root-password:present", auth_events)
        self.assertNotIn("writer-env-mysql-pwd:present", auth_events)
        self.assertNotIn("writer-env-admin-password:present", auth_events)
        self.assertNotIn("writer-env-root-password:present", auth_events)
        self.assertNotIn("writer-env-client-file-password:present", auth_events)
        self.assertNotIn("writer-argv-password:present", auth_events)
        self.assertNotIn("client-option-file:missing", auth_events)
        self.assertIn("client-option-file-first:yes", auth_events)
        self.assertIn("client-option-file-mode:0600", auth_events)
        self.assertIn("client-option-file-password:present", auth_events)
        self.assertNotIn("dump-env-mysql-pwd:present", auth_events)
        self.assertNotIn("dump-env-admin-password:present", auth_events)
        self.assertNotIn("dump-option-file:missing", auth_events)
        self.assertNotIn("guard-env-mysql-pwd:present", auth_events)
        self.assertNotIn("guard-env-admin-password:present", auth_events)
        self.assertNotIn("guard-option-file:missing", auth_events)
        self.assertIn("guard-option-file-mode:600", auth_events)
        self.assertIn("guard-option-file-password:present", auth_events)
        self.assertIn("dump-option-file-first:yes", auth_events)
        self.assertIn("dump-option-file-mode:600", auth_events)
        self.assertIn("dump-option-file-password:present", auth_events)
        paths = [Path(line.split(":", 1)[1]) for line in auth_events if line.startswith("client-option-file-path:")]
        self.assertTrue(paths)
        self.assertTrue(all(not path.exists() for path in paths))
        self.assertNotIn("BALBU_TECH.", "\n".join(events))
        output = next(root.glob("pase-promociones-venta-*"))
        self.assertTrue(next(output.glob("respaldo-*.sql")).exists())

    def test_lab_root_queries_and_grants_use_local_socket(self):
        root, result, events = self.run_case("normal")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        routes = (root / "routes").read_text().splitlines()
        self.assertGreater(len(routes), 0)
        self.assertEqual(set(routes), {"socket"})

    def test_missing_lab_socket_stops_before_connecting(self):
        root, result, events = self.run_case("normal", create_lab_socket=False)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("socket local del laboratorio", result.stdout)
        self.assertEqual(events, [])

    def test_wrong_lab_socket_target_stops_before_backup_or_writes(self):
        root, result, events = self.run_case("wrong_root_target")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("socket root no corresponde al laboratorio", result.stdout)
        self.assertFalse(any(event.startswith("migration:") for event in events))
        output = next(root.glob("pase-promociones-venta-*"))
        self.assertEqual(list(output.glob("respaldo-*.sql")), [])

    def test_partial_state_stops_before_backup_or_writes(self):
        root, result, events = self.run_case("partial")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("estado a medias", result.stdout)
        self.assertEqual(events, [])
        output = next(root.glob("pase-promociones-venta-*"))
        self.assertEqual(list(output.glob("respaldo-*.sql")), [])

    def test_already_applied_stops_without_reapplying(self):
        root, result, events = self.run_case("already_applied")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("YA ESTAN APLICADAS", result.stdout)
        self.assertEqual(events, [])

    def test_wrong_lab_target_is_refused_before_connecting(self):
        root, result, events = self.run_case("normal", {"DB_PORT": "3306"})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("ensayo requiere 127.0.0.1:3310/BALBU_TECH_TEST_LAB", result.stdout)
        self.assertEqual(events, [])

    def test_open_cash_shift_stops_before_backup_or_writes(self):
        root, result, events = self.run_case("open_shift")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("turno(s) de caja ABIERTO", result.stdout)
        self.assertEqual(events, [])
        output = next(root.glob("pase-promociones-venta-*"))
        self.assertEqual(list(output.glob("respaldo-*.sql")), [])

    def test_backup_failure_stops_before_migrations(self):
        root, result, events = self.run_case("backup_failure")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("no se pudo crear el respaldo", result.stdout)
        self.assertFalse(any(line.startswith("migration:") for line in events))
        self.assertNotIn("DROP DATABASE", result.stdout)

    def test_app_not_confirmed_stops_before_backup_or_migrations(self):
        root, result, events = self.run_case("normal", {"PASE_APP_CERRADA": ""})
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("sin terminal hace falta PASE_APP_CERRADA=SI", result.stdout)
        self.assertFalse(any(line.startswith("migration:") for line in events))
        output = next(root.glob("pase-promociones-venta-*"))
        self.assertEqual(list(output.glob("respaldo-*.sql")), [])

    def test_guard_injection_stays_scoped_when_other_routines_are_unguarded(self):
        root, result, events = self.run_case("guard_scope_drift")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("injectar-guardas: alcance limitado al lote T1–T3", result.stdout)
        self.assertEqual(events[:5], [
            "guards:dry:scoped", "migration:t1", "migration:t1b", "migration:t3", "guards:apply:scoped",
        ])
        self.assertNotIn("guards:dry:global", events)
        self.assertNotIn("guards:apply:global", events)
        self.assertIn("PASE PROMOCIONES-VENTA TERMINADO", result.stdout)

    def test_grant_failure_stops_without_retry_or_drop(self):
        root, result, events = self.run_case("grant_failure")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("falló la aplicación de grants", result.stdout)
        self.assertEqual(events.count("grant:BALBU_TECH_TEST_LAB"), 1)
        self.assertNotIn("DROP DATABASE", result.stdout)

    def test_migration_failure_stops_without_running_later_steps_or_rollback(self):
        root, result, events = self.run_case("migration_failure")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("la migración 2027-01-09-venta-promocion.sql falló", result.stdout)
        self.assertEqual(events, ["guards:dry:scoped", "migration:t1", "migration:t1b"])
        self.assertNotIn("DROP DATABASE", result.stdout)
        self.assertNotIn("guards:apply", events)
        self.assertNotIn("grant:BALBU_TECH_TEST_LAB", events)

    def test_failure_removes_option_files_and_never_prints_secret(self):
        secret = "s3cret-must-not-leak"
        root, result, _ = self.run_case("migration_failure", {
            "DB_ADMIN_PASSWORD": secret, "DB_ROOT_PASSWORD": secret,
        })
        self.assertEqual(result.returncode, 1, result.stdout)
        auth_events = (root / "auth_events").read_text().splitlines()
        paths = [Path(line.split(":", 1)[1]) for line in auth_events if line.startswith("client-option-file-path:")]
        self.assertTrue(paths)
        self.assertTrue(all(not path.exists() for path in paths))
        self.assertNotIn(secret, result.stdout + result.stderr)
        logs = list(root.glob("pase-promociones-venta-*/*.log"))
        self.assertTrue(logs)
        self.assertTrue(all(secret not in log.read_text() for log in logs))


if __name__ == "__main__":
    unittest.main()
