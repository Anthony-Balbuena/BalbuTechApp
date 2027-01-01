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
CLIENT = r'''#!/usr/bin/env python3
import os
from pathlib import Path
import sys

events = Path(os.environ["FAKE_EVENTS"])
def record(text):
    with events.open("a", encoding="utf-8") as stream:
        stream.write(text + "\n")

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

    def test_unknown_scope_routine_fails_before_show_create_or_apply(self):
        result = self.run_injector("--solo-rutinas", "SP_T1_PROMO,SP_MISSING")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("rutinas solicitadas no existen", result.stdout)
        events = self.events()
        self.assertNotIn("SHOW CREATE PROCEDURE", events)
        self.assertNotIn("apply:", events)


if __name__ == "__main__":
    unittest.main()
