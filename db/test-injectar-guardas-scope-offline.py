#!/usr/bin/env python3
"""Prueba el alcance opcional de injectar-guardas sin conectar a MariaDB.

Run: python3 db/test-injectar-guardas-scope-offline.py
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import uuid


INJECTOR = Path(__file__).with_name("injectar-guardas.py")
SCOPE = "SP_T1_PROMO,SP_T3_PROMO"
FUTURE_ROUTINES = (
    "45_SP_CREAR_PROMOCION_V3",
    "45_SP_EDITAR_PROMOCION_V3",
    "45_SP_LISTAR_PROMOS_VENTA_PRODUCTO",
    "45_SP_VALIDAR_DESCUENTO_PROMOCION",
    "SP_AGREGAR_DETALLE_VENTA_INTERNA",
    "SP_AGREGAR_DETALLE_VENTA_PROMO",
)
CLIENT = r'''#!/usr/bin/env python3
import os
from pathlib import Path
import stat
import sys

events = Path(os.environ["FAKE_EVENTS"])
def record(text):
    with events.open("a", encoding="utf-8") as stream:
        stream.write(text + "\n")

option_arg = next((arg.split("=", 1)[1] for arg in sys.argv[1:]
                   if arg.startswith("--defaults-extra-file=")), None)
record("client-env-mysql-pwd:" + ("present" if "MYSQL_PWD" in os.environ else "absent"))
record("client-env-admin-password:" + ("present" if "DB_ADMIN_PASSWORD" in os.environ else "absent"))
record("client-argv-password:" + ("present" if any(
    arg.startswith("-p") and not arg.startswith("--") for arg in sys.argv[1:]
) else "absent"))
if option_arg:
    options_path = Path(option_arg)
    record("client-option-file-mode:" + format(stat.S_IMODE(options_path.stat().st_mode), "04o"))
    record("client-option-file-password:" + (
        "present" if 'password="fake-only"' in options_path.read_text(encoding="utf-8") else "absent"
    ))
    record("client-option-file-path:" + str(options_path))
else:
    record("client-option-file:missing")

if os.environ.get("FAKE_CLIENT_FAIL"):
    sys.exit(1)
if "-e" in sys.argv:
    query = sys.argv[sys.argv.index("-e") + 1]
    record("query:" + query)
    if "SELECT ROUTINE_NAME FROM information_schema.ROUTINES" in query:
        print("SP_EXIGIR_PERMISO\nSP_T1_PROMO\nSP_T3_PROMO\nSP_AJENA")
    elif query.startswith("SHOW CREATE PROCEDURE"):
        name = query.rsplit(".", 1)[1].strip("`")
        print(f"TEST_SCHEMA\t{name}\tCREATE PROCEDURE `{name}`()\\nBEGIN\\n  SELECT 1;\\nEND")
    else:
        sys.exit("Unexpected query: " + query)
else:
    record("apply:" + sys.stdin.read())
'''


class GuardInjectionScopeTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="injectar-guardas-scope-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin_dir = self.root / "bin"
        self.bin_dir.mkdir()
        self.events_path = self.root / "events"
        self.events_path.write_text("", encoding="utf-8")
        client = self.bin_dir / "mariadb"
        client.write_text(CLIENT, encoding="utf-8")
        client.chmod(0o700)
        self.db = "TEST_GUARD_SCOPE_" + uuid.uuid4().hex.upper()
        self.dump = Path("/tmp") / f"originales_{self.db}.sql"
        self.addCleanup(lambda: self.dump.unlink(missing_ok=True))
        self.env = {
            "PATH": str(self.bin_dir) + os.pathsep + os.environ.get("PATH", ""),
            "FAKE_EVENTS": str(self.events_path),
            "DB_ADMIN_PASSWORD": "fake-only",
            "DB_HOST": "127.0.0.1",
            "DB_PORT": "3306",
            "DB_ADMIN_USER": "test_user",
        }

    def run_injector(self, *args):
        return subprocess.run(
            [sys.executable, str(INJECTOR), self.db, *args],
            cwd=INJECTOR.parent.parent,
            env=self.env,
            capture_output=True,
            text=True,
            timeout=10,
        )

    def events(self):
        return self.events_path.read_text(encoding="utf-8")

    def test_mariadb_password_uses_private_temporary_option_file(self):
        self.env["MYSQL_PWD"] = "must-not-reach-client"
        result = self.run_injector()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        events = self.events().splitlines()
        self.assertIn("client-option-file-mode:0600", events)
        self.assertIn("client-option-file-password:present", events)
        self.assertNotIn("client-env-mysql-pwd:present", events)
        self.assertNotIn("client-env-admin-password:present", events)
        self.assertNotIn("client-argv-password:present", events)
        paths = [Path(line.split(":", 1)[1]) for line in events if line.startswith("client-option-file-path:")]
        self.assertTrue(paths)
        self.assertTrue(all(not path.exists() for path in paths))

    def test_client_failure_removes_option_file_and_never_prints_secret(self):
        secret = "s3cret-must-not-leak"
        self.env["DB_ADMIN_PASSWORD"] = secret
        self.env["FAKE_CLIENT_FAIL"] = "1"
        result = self.run_injector()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn(secret, result.stdout + result.stderr)
        paths = [Path(line.split(":", 1)[1]) for line in self.events().splitlines()
                 if line.startswith("client-option-file-path:")]
        self.assertTrue(paths)
        self.assertTrue(all(not path.exists() for path in paths))

    def test_uses_callers_private_option_file_without_owning_cleanup(self):
        option_file = self.root / "client.cnf"
        option_file.write_text('[client]\npassword="fake-only"\n', encoding="utf-8")
        option_file.chmod(0o600)
        self.env.pop("DB_ADMIN_PASSWORD")
        self.env["DB_ADMIN_CLIENT_FILE"] = str(option_file)
        self.env["MYSQL_PWD"] = "must-not-reach-client"
        result = self.run_injector()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        events = self.events().splitlines()
        self.assertIn("client-option-file-password:present", events)
        self.assertIn("client-option-file-path:" + str(option_file), events)
        self.assertNotIn("client-env-mysql-pwd:present", events)
        self.assertNotIn("client-env-admin-password:present", events)
        self.assertNotIn("client-argv-password:present", events)
        self.assertTrue(option_file.exists())

    def test_insecure_callers_option_file_fails_before_database_access(self):
        option_file = self.root / "insecure.cnf"
        option_file.write_text('[client]\npassword="fake-only"\n', encoding="utf-8")
        option_file.chmod(0o644)
        self.env.pop("DB_ADMIN_PASSWORD")
        self.env["DB_ADMIN_CLIENT_FILE"] = str(option_file)
        result = self.run_injector()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("0600", result.stdout)
        self.assertEqual(self.events(), "")

    def test_default_dry_run_keeps_global_selection(self):
        result = self.run_injector()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("(dry-run) SP_T1_PROMO", result.stdout)
        self.assertIn("(dry-run) SP_T3_PROMO", result.stdout)
        self.assertIn("(dry-run) SP_AJENA", result.stdout)
        self.assertNotIn("apply:", self.events())

    def test_scoped_dry_run_only_reads_allowlisted_routines(self):
        result = self.run_injector("--solo-rutinas", SCOPE)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("(dry-run) SP_T1_PROMO", result.stdout)
        self.assertIn("(dry-run) SP_T3_PROMO", result.stdout)
        self.assertNotIn("SP_AJENA", result.stdout)
        self.assertNotIn("SHOW CREATE PROCEDURE `" + self.db + "`.`SP_AJENA`", self.events())

    def test_scoped_apply_does_not_recreate_out_of_scope_routines(self):
        result = self.run_injector("--solo-rutinas", SCOPE, "--aplicar")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        events = self.events()
        self.assertIn("DROP PROCEDURE IF EXISTS `SP_T1_PROMO`", events)
        self.assertIn("DROP PROCEDURE IF EXISTS `SP_T3_PROMO`", events)
        self.assertNotIn("SP_AJENA", events)

    def test_legacy_apply_without_scope_keeps_global_behavior(self):
        result = self.run_injector("--aplicar")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        events = self.events()
        self.assertIn("DROP PROCEDURE IF EXISTS `SP_T1_PROMO`", events)
        self.assertIn("DROP PROCEDURE IF EXISTS `SP_T3_PROMO`", events)
        self.assertIn("DROP PROCEDURE IF EXISTS `SP_AJENA`", events)

    def test_invalid_scope_name_fails_before_database_access(self):
        result = self.run_injector("--solo-rutinas", "SP_T1_PROMO;DROP")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("nombres válidos", result.stdout)
        self.assertEqual(self.events(), "")

    def test_excluded_control_routine_is_rejected(self):
        result = self.run_injector("--solo-rutinas", "SP_EXIGIR_PERMISO")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("rutinas excluidas", result.stdout)
        self.assertNotIn("SHOW CREATE PROCEDURE", self.events())

    def test_dry_run_skips_only_declared_routines_created_by_pending_migrations(self):
        scope = ",".join(("SP_T1_PROMO", "SP_T3_PROMO", *FUTURE_ROUTINES))
        future = ",".join(FUTURE_ROUTINES)
        result = self.run_injector(
            "--solo-rutinas", scope, "--rutinas-futuras", future,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("rutinas futuras ausentes en dry-run", result.stdout)
        self.assertIn("(dry-run) SP_T1_PROMO", result.stdout)
        self.assertIn("(dry-run) SP_T3_PROMO", result.stdout)
        events = self.events()
        self.assertIn("SHOW CREATE PROCEDURE `" + self.db + "`.`SP_T1_PROMO`", events)
        for routine in FUTURE_ROUTINES:
            self.assertNotIn("SHOW CREATE PROCEDURE `" + self.db + "`.`" + routine + "`", events)
        self.assertNotIn("apply:", events)

    def test_future_routines_option_is_rejected_for_apply(self):
        result = self.run_injector(
            "--solo-rutinas", SCOPE, "--rutinas-futuras", "SP_T1_PROMO", "--aplicar",
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("solo se permite en informe", result.stdout)
        self.assertEqual(self.events(), "")

    def test_future_allowlist_requires_scope_before_database_access(self):
        result = self.run_injector("--rutinas-futuras", "SP_T1_PROMO")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("requiere --solo-rutinas", result.stdout)
        self.assertEqual(self.events(), "")

    def test_future_allowlist_must_be_subset_of_scoped_routines(self):
        result = self.run_injector(
            "--solo-rutinas", "SP_T1_PROMO", "--rutinas-futuras", "SP_T3_PROMO",
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("debe pertenecer a --solo-rutinas", result.stdout)
        self.assertEqual(self.events(), "")

    def test_invalid_future_routine_name_fails_before_database_access(self):
        result = self.run_injector(
            "--solo-rutinas", SCOPE, "--rutinas-futuras", "SP_T1_PROMO;DROP",
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("nombres válidos", result.stdout)
        self.assertEqual(self.events(), "")

    def test_unknown_scope_routine_fails_before_show_create_or_apply(self):
        result = self.run_injector("--solo-rutinas", "SP_T1_PROMO,SP_MISSING")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("rutinas solicitadas no existen", result.stdout)
        events = self.events()
        self.assertNotIn("SHOW CREATE PROCEDURE", events)
        self.assertNotIn("apply:", events)

    def test_unlisted_missing_routine_still_fails_with_future_allowlist(self):
        result = self.run_injector(
            "--solo-rutinas", "SP_T1_PROMO,SP_FUTURE,SP_MISSING",
            "--rutinas-futuras", "SP_FUTURE",
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("rutinas solicitadas no existen", result.stdout)
        self.assertIn("SP_MISSING", result.stdout)
        self.assertNotIn("SP_FUTURE", result.stdout)
        events = self.events()
        self.assertNotIn("SHOW CREATE PROCEDURE", events)
        self.assertNotIn("apply:", events)


if __name__ == "__main__":
    unittest.main()
