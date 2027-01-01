import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import peach


class PreviewTests(unittest.TestCase):
    def test_explicit_consent(self):
        with patch.object(peach, 'preview') as build, contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                peach.main([])
            build.assert_not_called()

    def test_no_symbolic_refs(self):
        with self.assertRaises(ValueError):
            peach.preview(Path('/tmp'), Path('Test.xcodeproj'), 'Demo', 'main')

    def test_project_scope(self):
        with patch.object(peach, 'run', return_value='/tmp'):
            for project in ['../App.xcodeproj', '/App.xcodeproj', 'App.swift']:
                with self.assertRaises(ValueError):
                    peach.validate(Path('/tmp'), Path(project), 'Hello')

    def test_snapshot_and_ledger(self):
        # Exercise actual Git export, mocking only the paid cloud commands.
        original = peach.run
        def fake(*args, **kwargs):
            if args[0] != 'peach':
                return original(*args, **kwargs)
            if args[1] == 'stream':
                self.assertEqual((kwargs['cwd']/pbx).read_text(), 'committed')
                return 'upload: 77 bytes\nsimulator: https://peachsim.com/sim/test'
            if args[1] == 'describe':
                return 'Demo'
            return ''
        with tempfile.TemporaryDirectory() as d:
            root = Path(d).resolve()
            repo = root/'repo'
            repo.mkdir()
            project = Path('Demo.xcodeproj')
            pbx = project/'project.pbxproj'
            (repo/project).mkdir()
            (repo/pbx).write_text('committed')
            original('git', 'init', cwd=repo)
            original('git', 'add', '.', cwd=repo)
            original('git', '-c', 'user.name=Demo', '-c', 'user.email=test@example.com',
                     '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null',
                     'commit', '-m', 'fixture', cwd=repo)
            sha = original('git', 'rev-parse', 'HEAD', cwd=repo)
            (repo/pbx).write_text('local edit')
            with patch.object(peach, 'ROOT', root), patch.object(peach, 'run', fake):
                self.assertEqual(peach.preview(repo, project, 'Demo', sha)['status'], 'Ready')
                self.assertEqual(peach.preview(repo, project, 'Missing', sha)['status'], 'Failed')
            rows = [json.loads(line) for line in (root/'history.jsonl').read_text().splitlines()]
            self.assertEqual(rows[0]['uploadBytes'], 77)
            self.assertEqual(rows[1]['stage'], 'Verify first screen')
