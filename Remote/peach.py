"""Explicitly preview one reviewed Git commit on Peach Cloud.

Run install-peach.py first. Review code and bundled resources before allowing
the build. Local builds can execute project code and previews use cloud minutes.
"""
import argparse
import datetime as dt
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

ROOT = Path.home() / '.local/state/testfleet/peach'
CONFIG = Path.home() / '.config/testfleet/peach.json'
URL = r'https://peachsim\.com/sim/[A-Za-z0-9%:_-]+'


def run(*args, cwd=None, timeout=120):
    return subprocess.run(args, cwd=cwd, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=timeout, check=True).stdout.strip()


def validate(repo, project, expect):
    if not repo.is_absolute() or Path(run('git', 'rev-parse', '--show-toplevel', cwd=repo)) != repo:
        raise ValueError('Select a Git root')
    if project.is_absolute() or '..' in project.parts or project.suffix != '.xcodeproj':
        raise ValueError('Select a relative Xcode project path')
    if not isinstance(expect, str) or not expect.strip():
        raise ValueError('Specify a visible first screen label')


def preview(repo, project, expect, sha):
    if not re.fullmatch('[0-9a-f]{40}', sha):
        raise ValueError('Supply the full reviewed commit SHA')
    validate(repo, project, expect)
    if run('git', 'rev-parse', '--verify', sha+'^{commit}', cwd=repo) != sha:
        raise ValueError('Select a commit, not a tag')
    start = time.monotonic()
    before = os.times()
    row = dict(sha=sha, event=project.stem, status='Failed', stage='Prepare',
               savingsSeconds=None, cloudMinutes=None, uploadBytes=None,
               gaps=['First screen only', 'Hardware unverified'])
    try:
        with tempfile.TemporaryDirectory(dir=ROOT) as tmp:
            app = Path(tmp) / 'app'
            app.mkdir()
            archive = Path(tmp) / 'src.tar'
            run('git', 'archive', '--format=tar', '-o', archive, sha, cwd=repo)
            run('tar', 'xf', archive, cwd=app)
            pbx = app / project / 'project.pbxproj'
            if not pbx.is_file() or pbx.resolve() != pbx:
                raise ValueError('Missing or linked project in commit')
            row['stage'] = 'Compile and upload'
            out = run('peach', 'stream', 'ios', './'+str(project), '--no-open', cwd=app, timeout=1200)
            url = re.search(r'(?m)^\s*simulator: ('+URL+r')\s*$', out)
            if not url:
                raise ValueError('No simulator URL')
            row['url'] = url[1]
            size = re.search(r'upload: (\d+) bytes', out)
            if size:
                row['uploadBytes'] = int(size[1])
            row['stage'] = 'Verify first screen'
            run('peach', 'wait', 'ready', cwd=app)
            if expect not in run('peach', 'describe', cwd=app):
                raise ValueError('Unexpected screen')
            run('peach', 'screenshot', ROOT/(sha+'.png'), cwd=app)
            row.update(status='Ready', stage='First screen verified')
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        row['error'] = type(exc).__name__
    finally:
        after = os.times()
        row['seconds'] = round(time.monotonic()-start, 1)
        row['macCPU'] = round(after.children_user+after.children_system-before.children_user-before.children_system, 1)
        row['at'] = dt.datetime.now(dt.timezone.utc).isoformat()
        with (ROOT/'history.jsonl').open('a') as log:
            print(json.dumps(row), file=log)
    return row


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument('--upload', required=True, metavar='SHA',
                        help='Authorize cloud upload of this reviewed commit only')
    args = parser.parse_args(argv)
    os.umask(0o077)
    if not CONFIG.is_file():
        parser.error('Configure a project with Remote/install-peach.py first')
    ROOT.mkdir(parents=True, exist_ok=True)
    try:
        cfg = json.loads(CONFIG.read_text())
        with (ROOT/'lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            row = preview(Path(cfg['repo']), Path(cfg['project']), cfg['expect'], args.upload)
    except (KeyError, TypeError, OSError, ValueError, subprocess.SubprocessError) as exc:
        parser.error('Check project, commit and preview lock ('+type(exc).__name__+')')
    print(json.dumps(row))
    return 0 if row['status'] == 'Ready' else 1


if __name__ == '__main__':
    raise SystemExit(main())
