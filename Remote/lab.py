"""TestFleet's owner-only, disposable iOS simulator smoke tests."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import signal
import subprocess
import sys
import time
import uuid

HERE = Path(__file__).resolve().parent
ROOT = Path.home() / '.local/state/testfleet/lab'
APPS = HERE / 'Simulators'


class LabError(Exception):
    pass


def execute(*args):
    env = {k: v for k, v in os.environ.items() if not k.startswith('SIMCTL_CHILD_')}
    return subprocess.check_output(args, text=True, env=env, timeout=180,
                                   stderr=subprocess.PIPE).strip()


def sim(*args):
    try:
        return execute('/usr/bin/xcrun', 'simctl', *args)
    except subprocess.SubprocessError:
        raise LabError('Simulator failed at ' + args[0])


def catalog():
    apps = {}
    for path in sorted(APPS.glob('*/*.app')):
        number = path.parent.name
        if not re.fullmatch('[0-9]{1,8}', number) or path.resolve() != path:
            continue
        try:
            info = plistlib.loads((path / 'Info.plist').read_bytes())
            bundle = info['CFBundleIdentifier']
            valid = (info['DTPlatformName'] == 'iphonesimulator' and
                     info['CFBundleVersion'] == number and
                     re.fullmatch('[A-Za-z0-9][A-Za-z0-9.-]+', bundle))
        except (OSError, TypeError, KeyError, ValueError, plistlib.InvalidFileException):
            continue
        if valid:
            key = bundle, number
            apps[key] = None if key in apps else path
    return {k: v for k, v in apps.items() if v}


def ios(device=None):
    runtimes = json.loads(sim('list', 'runtimes', '-j'))['runtimes']
    available = [r for r in runtimes if r['isAvailable'] and r['name'].startswith('iOS ')]
    if not available:
        return None, {}
    # The Duo has a separate runtime identifier even at the same iOS version.
    version = max(available, key=lambda r: tuple(map(int, r['version'].split('.'))))['version']
    current = [r for r in available if r['version'] == version]
    runtime = next((r for r in current if any(t['name'] == device for t in r['supportedDeviceTypes'])), current[0])
    types = {t['name']: t['identifier'] for r in current for t in r['supportedDeviceTypes']
             if t['name'].startswith(('iPhone ', 'iPad'))}
    return runtime, types


def history():
    runs = []
    cutoff = int(time.time()*1000) - 86400000
    for path in sorted(ROOT.glob('*/run.json'), key=lambda p: p.stat().st_mtime, reverse=True):
        run = json.loads(path.read_bytes())
        if run.get('report') and run['at'] > cutoff:
            continue
        if run.get('report'):
            for name in ('before.png', 'after.png', 'diff.png', 'preview.png', 'current.png'):
                (path.parent / name).unlink(missing_ok=True)
            continue
        if len(runs) < 50:
            runs.append(run)
    return runs


def app_version(app):
    return str(plistlib.loads((app / 'Info.plist').read_bytes()).get('CFBundleShortVersionString', ''))


def inventory():
    runtime, types = ios()
    devices = json.loads(sim('list', 'devices', '-j'))['devices']
    runs = history()
    return dict(runtime=runtime['name'] if runtime else '', types=list(types), runs=runs,
                devices=[dict(name=d['name'], state=d['state'], runtime=r.split('.')[-1])
                         for r, rows in devices.items() if '.iOS-' in r
                         for d in rows if d['isAvailable']],
                apps=[dict(bundle=b, build=n, version=app_version(p), name=p.stem,
                           replay=False)
                      for (b, n), p in catalog().items()])


def record(folder, run):
    tmp = folder / 'run.tmp'
    tmp.write_text(json.dumps(run))
    tmp.replace(folder / 'run.json')


def simulate(args):
    if args.report is not None:
        raise LabError('Report replay is unavailable')
    bundle, build, prev = args.bundle, args.build, args.previous
    apps = catalog()
    if (bundle, build) not in apps or (prev is not None and (bundle, prev) not in apps):
        raise LabError('Missing or ambiguous simulator app')
    if prev is not None and int(prev) >= int(build):
        raise LabError('Choose an older baseline')
    version = app_version(apps[bundle, build])
    if getattr(args, 'version', None) and args.version != version:
        raise LabError('Registered version changed')
    runtime, types = ios(args.device)
    if args.device not in types:
        raise LabError('Choose a device on the latest installed iOS runtime')
    ident = str(uuid.uuid4())
    folder = ROOT / ident
    folder.mkdir(mode=0o700)
    run = dict(id=ident, bundle=bundle, version=version, device=args.device, runtime=runtime['name'],
               build=build, previous=prev, at=int(time.time()*1000), status='Running',
               shots=[], metrics={}, report=args.report, assertions=[])
    record(folder, run)
    device = None
    try:
        created = sim('create', 'TestFleet Lab ' + ident, types[args.device], runtime['identifier'])
        if str(uuid.UUID(created)) != created.lower():
            raise LabError('Invalid simulator identifier')
        device = created
        (folder / 'device').write_text(device)
        sim('bootstatus', device, '-b')
        stages = ([('before', prev)] if prev else []) + [('after', build)]
        for index, (stage, number) in enumerate(stages):
            app = apps[bundle, number]
            sim('install', device, str(app))
            docs = Path(sim('get_app_container', device, bundle, 'data')) / 'Documents'
            if device not in docs.parts or docs.resolve() != docs or not docs.is_dir():
                raise LabError('Unexpected simulator container')
            marker = docs / ('.testfleet-' + ident)
            if index:
                if not marker.is_file() or marker.read_text() != ident:
                    raise LabError('Upgrade lost the Documents marker')
                run['documentsRetained'] = True
            elif prev:
                marker.write_text(ident)
            start = time.monotonic()
            launch = sim('launch', device, bundle)
            elapsed = round(1000 * (time.monotonic() - start))
            pid = str(int(launch.split(':')[-1]))
            time.sleep(5)
            try:
                rss = int(execute('/bin/ps', '-p', pid, '-o', 'rss='))
            except (ValueError, subprocess.SubprocessError):
                raise LabError('App exited before screenshot')
            run['metrics'][stage] = dict(launchCommandMs=elapsed, rssKB=rss,
                                         appBytes=sum(f.stat().st_size for f in app.rglob('*')
                                                      if f.is_file() and not f.is_symlink()))
            shot = stage + '.png'
            sim('io', device, 'screenshot', '--display=primary', str(folder / shot))
            run['shots'].append(shot)
            record(folder, run)
            if prev and not index:
                sim('terminate', device, bundle)
        if prev:
            percent = execute('/usr/bin/xcrun', 'swift', '-O', str(HERE / 'lab_diff.swift'),
                              *(str(folder / f) for f in ['before.png', 'after.png', 'diff.png']))
            run['changedPercent'] = round(float(percent), 3)
            run['shots'].append('diff.png')
        run['status'] = 'Captured'
    except Exception as error:
        run.update(status='Failed', error=str(error) if isinstance(error, LabError) else 'Lab capture failed')
    finally:
        if device:
            try:
                sim('delete', device)
                (folder / 'device').unlink()
            except Exception:
                run.update(status='Failed', error='Disposable device cleanup failed · ' + ident)
        record(folder, run)
    return run


def preview(ident):
    if str(uuid.UUID(ident)) != ident:
        raise LabError('Invalid run')
    folder = ROOT / ident
    with (folder / 'preview.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        run = json.loads((folder / 'run.json').read_bytes())
        if (run.get('report') or run['status'] != 'Running' or run['id'] != ident
                or time.time()*1000 - run['at'] > 1800000):
            raise LabError('No active run')
        device = (folder / 'device').read_text()
        devices = json.loads(sim('list', 'devices', '-j'))['devices']
        if not any(d['udid'] == device and d['name'] == 'TestFleet Lab ' + ident
                   and d['state'] == 'Booted' for group in devices.values() for d in group):
            raise LabError('Lab device unavailable')
        target = folder / 'preview.png'
        if not target.exists() or time.time() - target.stat().st_mtime >= 2:
            tmp = folder / 'current.png'
            tmp.unlink(missing_ok=True)
            subprocess.run(['/usr/bin/xcrun', 'simctl', 'io', device, 'screenshot', '--display=primary', str(tmp)],
                           check=True, timeout=8, capture_output=True)
            tmp.replace(target)
        return dict(id=ident, shot=target.name)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(required=True, dest='action')
    commands.add_parser('inventory')
    commands.add_parser('preview').add_argument('--id', required=True)
    test = commands.add_parser('run')
    test.add_argument('--bundle', required=True)
    test.add_argument('--build', required=True)
    test.add_argument('--version')
    test.add_argument('--previous')
    test.add_argument('--device', default='iPhone 17 Pro')
    test.add_argument('--report')
    args = parser.parse_args()
    if args.action == 'inventory':
        return inventory()
    if args.action == 'preview':
        return preview(args.id)
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (ROOT / 'run.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise LabError('Another lab test is running')
        return simulate(args)


if __name__ == '__main__':
    def cancel(*_):
        raise LabError('Cancelled')

    signal.signal(signal.SIGTERM, cancel)
    signal.signal(signal.SIGINT, cancel)
    try:
        result = main()
    except Exception as e:
        result = dict(status='Failed', error=str(e) if isinstance(e, LabError) else 'Lab unavailable')
    print(json.dumps(result))
    sys.exit(int(result.get('status') == 'Failed'))
