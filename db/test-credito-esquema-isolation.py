#!/usr/bin/env python3
"""Offline exercise of the real shell cleanup and rate builder, not SQL integration."""
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name('test-credito-esquema.sh')


class Isolation(unittest.TestCase):
    def test_cleanup_and_rate_ownership(self):
        source = SCRIPT.read_text()
        prefix = source.split('# 1. Tablas y politica base.')[0]
        rate_builder = source[source.index('fila() {'):source.index('SOLAPE=')]
        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp, 'mariadb')
            fake.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$LOG"\n')
            fake.chmod(0o755)
            log = Path(tmp, 'queries')
            env = dict(os.environ, PATH=tmp + os.pathsep + os.environ['PATH'],
                       DB_ADMIN_PASSWORD='offline', LOG=str(log))
            # Run the actual initialization, then replace only transport with a recorder.
            # Simulate independent pre-existing rows and owned parent/row IDs.
            harness = prefix + rate_builder + r'''
Q() { printf '%s\n' "$1" >> "$LOG"; }
ID_POL=101
ID_PROMO=202
ID_TASAS_EXTRA=(303)
printf 'RATE:%s\n' "$(fila POL 1 4 20 30)" >> "$LOG"
'''
            result = subprocess.run(['bash', '-c', harness], env=env, text=True,
                                    capture_output=True, cwd=SCRIPT.parent.parent)
            self.assertEqual((result.returncode, result.stdout, result.stderr), (0, '', ''))
            queries = log.read_text()
            self.assertTrue(queries.startswith('RATE:'), queries)
            self.assertNotIn('LIKE', queries.upper())
            self.assertNotRegex(queries, r'DELETE[^;]*TASA_ANUAL')
            self.assertRegex(queries, r'VALUES \(101, NULL,')
            deletes = re.findall(r'DELETE\s+FROM\s+(\w+)\s+WHERE\s+(\w+)\s*=\s*(\d+)\s*;', queries, re.I)
            self.assertEqual(deletes, [('TASAS_CREDITO', 'ID_TASA', '303'),
                                       ('TASAS_CREDITO', 'ID_PROMOCION', '202'),
                                       ('PROMOCIONES_CREDITO', 'ID_PROMOCION', '202'),
                                       ('TASAS_CREDITO', 'ID_POLITICA', '101'),
                                       ('POLITICAS_CREDITO', 'ID_POLITICA', '101')])
            # Apply the exact recorded predicates to unrelated sentinels and owned rows.
            rows = {'TASAS_CREDITO': [dict(ID_TASA=900, ID_POLITICA=1, ID_PROMOCION=8),
                                      dict(ID_TASA=303, ID_POLITICA=None, ID_PROMOCION=None),
                                      dict(ID_TASA=304, ID_POLITICA=101, ID_PROMOCION=None),
                                      dict(ID_TASA=305, ID_POLITICA=None, ID_PROMOCION=202)],
                    'PROMOCIONES_CREDITO': [dict(ID_PROMOCION=8), dict(ID_PROMOCION=202)],
                    'POLITICAS_CREDITO': [dict(ID_POLITICA=1), dict(ID_POLITICA=101)]}
            for table, column, value in deletes:
                rows[table] = [row for row in rows[table] if row.get(column) != int(value)]
            self.assertEqual([len(rows[t]) for t in rows], [1, 1, 1])


if __name__ == '__main__':
    unittest.main()
