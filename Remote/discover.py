"""Read-only local iOS inventory. No builds, network, project scripts or key access.

Run with python3 discover.py, or repeat --root DIR to replace the default roots.
The JSON contains local paths. Redact paths before sharing it with another device.
"""
import argparse
from collections import defaultdict, deque
from xml.parsers.expat import ExpatError
from zlib import error as ZlibError
from struct import error as StructError
from concurrent.futures import ThreadPoolExecutor
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import socket
import stat
import subprocess
import time
import xml.etree.ElementTree as ET
import zipfile

MAX_METADATA = 8 * 1024 * 1024
MAX_FOLDERS = 60000
MAX_ITEMS = 2000
MAX_REPOS = 64
XCODEGEN = {'project.yml', 'project.yaml'}
OUTPUT_FOLDERS = {'.build', '.testfleet', 'DerivedData', 'build', 'Build', 'Products', 'dist'}
SKIP = {'node_modules', 'Pods', 'Carthage', 'SourcePackages', 'Index.noindex',
        'Intermediates.noindex', 'BuildCache', 'venv', '__pycache__', 'vendor',
        'ModuleCache.noindex', 'DocumentationCache', 'Logs'}
BUNDLE = re.compile(r'[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+')
SUFFIXES = {'.xcodeproj', '.xcworkspace', '.xcarchive', '.ipa', '.app'}


def defaults():
    return [Path.home() / suffix for suffix in (
        'Library/Developer/Xcode/Archives', 'Library/Developer/Xcode/DerivedData',
        '.local/state/testfleet/runs', '.local/state/testfleet/simulator-builds',
        'Library/Application Support/TestFleet/Remote/Simulators',
        'Developer', 'Development', 'Code', 'projects', 'Projects', 'src', 'Workspace', 'Vault')]


def read(path):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_METADATA:
        raise ValueError('bad metadata')
    with path.open('rb') as stream:
        return stream.read(MAX_METADATA + 1)


def run(*args, cwd=None, stdin=None):
    # Fixed system tools only. Neither PATH nor Git environment comes from the project.
    env = dict(HOME=str(Path.home()), PATH='/usr/bin:/bin:/usr/sbin:/sbin',
               GIT_TERMINAL_PROMPT='0', GIT_ALLOW_PROTOCOL='', GIT_NO_LAZY_FETCH='1',
               GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL='/dev/null', LC_ALL='C')
    try:
        data = subprocess.check_output(args, cwd=cwd, input=stdin, env=env, timeout=4,
                                       stderr=subprocess.DEVNULL)
        return data.decode('utf-8', 'replace').strip()
    except (OSError, subprocess.SubprocessError):
        return None


def telemetry():
    selected = run('/usr/bin/xcode-select', '-p')
    tools = {'macOS': run('/usr/bin/sw_vers', '-productVersion') or 'Unknown', 'xcodebuild': 'Not found', 'Git': 'Not found', 'iPhone SDK': 'Not found',
             'simctl': 'Not found'}
    if selected:
        tools['Git'] = run('/usr/bin/git', '--version') or 'Unknown'
        if selected.endswith('/Contents/Developer'):
            tools['xcodebuild'] = (run('/usr/bin/xcodebuild', '-version') or 'Unknown').splitlines()[0]
            tools['iPhone SDK'] = run('/usr/bin/xcrun', '--sdk', 'iphoneos', '--show-sdk-version') or 'Not found'
            if run('/usr/bin/xcrun', '--find', 'simctl'):
                tools['simctl'] = 'Available'
    mem = run('/usr/sbin/sysctl', '-n', 'hw.memsize') or ''
    return dict(tools=tools, cpuCount=os.cpu_count(), load1=round(os.getloadavg()[0], 2),
                freeGB=round(shutil.disk_usage(Path.home()).free / 10**9, 1),
                memoryGB=round(int(mem) / 2**30, 1) if mem.isdigit() else None)


def git_info(repo):
    def git(*args):
        return run('/usr/bin/git', '--no-optional-locks', '-c', 'core.fsmonitor=false',
                   '-c', 'core.hooksPath=/dev/null', '-c', 'core.untrackedCache=false',
                   '-c', 'submodule.recurse=false', *args, cwd=repo)
    branch = git('symbolic-ref', '--short', '-q', 'HEAD')
    head = git('rev-parse', '--verify', 'HEAD')
    upstream = git('rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{upstream}')
    ahead = behind = dirty = None
    if upstream:
        counts = (git('rev-list', '--left-right', '--count', 'HEAD...@{upstream}') or '').split()
        if len(counts) == 2 and all(n.isdigit() for n in counts):
            ahead, behind = map(int, counts)
    # git status can run a repository-defined clean/process filter. Never invoke it there.
    keys = git('config', '--name-only', '--list')
    if keys is not None and not any(k.lower().startswith('filter.') for k in keys.splitlines()):
        status = git('status', '--porcelain=v1', '--ignore-submodules=all', '--no-renames', '-z')
        if status is not None:
            dirty = status.count('\0')
    return dict(repo=str(repo), branch=branch, head=head, upstream=upstream, dirty=dirty,
                ahead=ahead, behind=behind)


def team(value):
    return value if isinstance(value, str) and re.fullmatch('[A-Za-z0-9]{1,32}', value) else ''


def release_numbers(settings):
    version = str(settings.get('MARKETING_VERSION', ''))
    number = str(settings.get('CURRENT_PROJECT_VERSION', ''))
    if all(re.fullmatch(r'[0-9]{1,12}(?:\.[0-9]{1,12}){0,2}', value) for value in (version, number)):
        return dict(version=version, number=number, platform='IOS')
    return None


def literal_targets(path):
    """Index only plain literal XcodeGen app targets. Never resolve YAML includes or scripts."""
    spec = read(path).decode('utf-8')
    targets = re.search(r'^targets:[ \t]*\n(.*?)(?=^\S|\Z)', spec, re.M | re.S)
    if not targets:
        return
    for target in re.finditer(r'^  ([\w .-]+):[ \t]*\n(.*?)(?=^  \S|\Z)', targets[1], re.M | re.S):
        fields = dict(re.findall(r'^    (type|platform):[ \t]*([\w.-]+)[ \t]*$', target[2], re.M))
        if fields.get('type') != 'application' or fields.get('platform') != 'iOS':
            continue
        settings = re.search(r'^    settings:[ \t]*\n(.*?)(?=^    \S|\Z)', target[2], re.M | re.S)
        if settings:
            values = dict(re.findall(
                r"""^ {6,8}(PRODUCT_BUNDLE_IDENTIFIER|DEVELOPMENT_TEAM|MARKETING_VERSION|CURRENT_PROJECT_VERSION):[ \t]*["']?([\w.-]+)["']?[ \t]*$""",
                settings[1], re.M))
            bundle = values.get('PRODUCT_BUNDLE_IDENTIFIER', '')
            if BUNDLE.fullmatch(bundle):
                yield bundle, target[1], team(values.get('DEVELOPMENT_TEAM')), release_numbers(values)
                continue
        yield None


def project_targets(path):
    """Read target configurations statically. Leave unresolved build variables unlinked."""
    raw = read(path / 'project.pbxproj')
    if re.match(rb'\s*\{\s*"', raw):
        data = json.loads(raw)
    elif raw.startswith((b'bplist', b'<?xml')):
        data = plistlib.loads(raw)
    else:
        data = json.loads(run('/usr/bin/plutil', '-convert', 'json', '-o', '-', '-', stdin=raw) or '')
    objects = data['objects']

    def configurations(node):
        config_list = objects.get(node.get('buildConfigurationList'), {})
        for key in config_list.get('buildConfigurations', []):
            cfg = objects[key]
            yield cfg.get('name'), cfg.get('buildSettings', {})

    project = objects[data['rootObject']]
    shared = dict(configurations(project))
    for key in project['targets']:
        target = objects[key]
        if target.get('productType') != 'com.apple.product-type.application':
            continue
        for config, settings in configurations(target):
            merged = {**shared.get(config, {}), **settings}
            sdk = str(merged.get('SDKROOT', ''))
            platforms = str(merged.get('SUPPORTED_PLATFORMS', ''))
            if 'iphone' not in sdk + platforms and not ('IPHONEOS_DEPLOYMENT_TARGET' in merged and not sdk):
                continue
            bundle = merged.get('PRODUCT_BUNDLE_IDENTIFIER', '')
            name = str(target.get('name') or path.stem)
            if not BUNDLE.fullmatch(bundle):
                yield None
            else:
                yield bundle, name, team(merged.get('DEVELOPMENT_TEAM')), release_numbers(merged) if config == 'Release' else None


def build_purpose(path):
    # The release engine increments the build number in a disposable worktree,
    # even for a dry run. Keep its output searchable without recommending it.
    for folder in path.parents:
        if folder.name != '.testfleet':
            continue
        relative = path.relative_to(folder).parts
        if relative[0] == 'export-dryrun':
            return 'dry-run'
        if folder.parent.name == 'worktree' and folder.parent.parent.name == '.testfleet':
            return 'staging'
        if relative[0] == 'DerivedData':
            return 'staging'
    return None


def product(path):
    kind = path.suffix[1:]
    account = ''
    stamp = dt.datetime.fromtimestamp(path.stat().st_mtime, dt.timezone.utc)
    if kind == 'xcarchive':
        kind = 'archive'
        archive = plistlib.loads(read(path / 'Info.plist'))
        props = archive['ApplicationProperties']
        account = team(props.get('Team'))
        if isinstance(archive.get('CreationDate'), dt.datetime):
            stamp = archive['CreationDate'].replace(tzinfo=dt.timezone.utc)
        name = archive.get('Name') or path.stem
        meta = props
        app = props.get('ApplicationPath')
        if app:
            if not re.fullmatch(r'Applications/[^/]+\.app', app):
                raise ValueError('unexpected archive layout')
            nested = path / 'Products' / app / 'Info.plist'
            if nested.resolve() != nested:
                raise ValueError('external metadata')
            if nested.exists():
                meta = {**props, **plistlib.loads(read(nested))}
    elif kind == 'ipa':
        with zipfile.ZipFile(path) as package:
            info, = [i for i in package.infolist() if re.fullmatch(r'Payload/[^/]+\.app/Info.plist', i.filename)]
            if info.file_size > MAX_METADATA or info.flag_bits & 1:
                raise ValueError('unsupported IPA')
            meta = plistlib.loads(package.read(info))
            name = Path(info.filename).parent.stem
    else:
        name = path.stem
        meta = plistlib.loads(read(path / 'Info.plist'))
    platform = str(meta.get('DTPlatformName') or (meta.get('CFBundleSupportedPlatforms') or [''])[0]).lower()
    if platform not in ('iphoneos', 'iphonesimulator') and not (not platform and kind in ('ipa', 'archive')):
        return None
    if kind == 'app':
        kind = 'simulator' if platform == 'iphonesimulator' else 'device'
    bundle = meta['CFBundleIdentifier']
    if not BUNDLE.fullmatch(bundle):
        raise ValueError('invalid bundle')
    if bundle.lower().endswith('.xctrunner'):
        return None
    row = dict(path=str(path), kind=kind, version=str(meta.get('CFBundleShortVersionString', '')),
               number=str(meta['CFBundleVersion']), platform='IOS', date=stamp.isoformat(),
               tool=str(meta.get('DTXcodeBuild', '')))
    purpose = build_purpose(path)
    if purpose:
        row['purpose'] = purpose
    return bundle, str(meta.get('CFBundleDisplayName') or meta.get('CFBundleName') or name), account, row


def walk(roots, issues):
    queue = deque((root, 0) for root in roots)
    visited = set()
    items = []
    while queue:
        path, depth = queue.popleft()
        if path in visited:
            continue
        if len(visited) >= MAX_FOLDERS or len(items) >= MAX_ITEMS or depth > 32:
            issues['truncated'] += 1
            break
        visited.add(path)
        if path.suffix in {'.xcworkspace', '.xcodeproj'} or path.name in XCODEGEN:
            # Build directories may include a copy of an unrelated app in the host repository.
            if not any(not OUTPUT_FOLDERS.intersection(path.relative_to(root).parts)
                       for root in roots if path.is_relative_to(root)):
                continue
        if path.suffix in SUFFIXES or path.name in XCODEGEN:
            if path.suffix == '.app' and (path / 'Contents').is_dir():
                continue  # macOS bundle
            items.append(path)
            continue
        try:
            with os.scandir(path) as entries:
                for entry in entries:
                    if entry.is_symlink() or entry.name in SKIP:
                        continue
                    if entry.name.startswith('.') and entry.name not in ('.testfleet', '.build'):
                        continue
                    product_file = entry.name.endswith('.ipa') or entry.name in XCODEGEN
                    if entry.is_dir(follow_symlinks=False) or product_file and entry.is_file(follow_symlinks=False):
                        if len(queue) + len(visited) >= MAX_FOLDERS:
                            issues['truncated'] += 1
                            break
                        queue.append((Path(entry.path), depth + 1))
        except OSError:
            issues['folders'] += 1
    return sorted(items)


def discover(roots=None):
    started = time.monotonic()
    issues = defaultdict(int)
    diagnostics = []

    def note(title, detail, level='warning'):
        diagnostics.append(dict(level=level, title=title, detail=detail))

    paths = []
    for entry in (defaults() if roots is None else roots):
        try:
            path = Path(entry).expanduser().resolve(strict=True)
            if not any(path.samefile(p) for p in paths):
                paths.append(path)
        except (OSError, RuntimeError):
            if roots is not None:
                issues['folders'] += 1

    items = walk(paths, issues)
    rows = []
    workspaces = defaultdict(list)
    repositories = {}
    release_configs = {}
    for path in items:
        try:
            if path.suffix == '.xcworkspace':
                doc = ET.fromstring(read(path / 'contents.xcworkspacedata'))
                for ref in doc.iter('FileRef'):
                    location = ref.get('location', '')
                    if location.startswith(('group:', 'container:')) and location.endswith('.xcodeproj'):
                        workspaces[(path.parent / location.split(':', 1)[1]).resolve()].append(str(path))
            elif path.suffix == '.xcodeproj' or path.name in XCODEGEN:
                source = literal_targets if path.name in XCODEGEN else project_targets
                for target in source(path):
                    if not target:
                        issues['unresolved'] += 1
                        continue
                    bundle, name, account, release = target
                    if release:
                        release_configs[(bundle,account,path)] = release
                    repositories[path] = next((d for d in path.parents if (d / '.git').exists() and not (d / '.git').is_symlink()), None)
                    rows.append((bundle, name, account, path, None))
            else:
                found = product(path)
                if found:
                    bundle, name, account, build = found
                    rows.append((bundle, name, account, path, build))
        except (OSError, KeyError, ValueError, IndexError, TypeError, AttributeError, OverflowError,
                RuntimeError, plistlib.InvalidFileException, zipfile.BadZipFile, ET.ParseError,
                ExpatError, ZlibError, StructError, EOFError):
            issues['metadata'] += 1

    hardware = telemetry()
    repos = sorted({repo for repo in repositories.values() if repo})
    git = {}
    if len(repos) > MAX_REPOS:
        note('Git checks limited', 'Select fewer project folders to check all repository states.')
        repos = repos[:MAX_REPOS]
    if hardware['tools']['Git'] != 'Not found':
        with ThreadPoolExecutor(max_workers=4) as workers:
            git = dict(zip(repos, workers.map(git_info, repos)))
    known = defaultdict(set)
    for bundle, _, account, _, _ in rows:
        if account:
            known[bundle].add(account)
    apps = {}
    seen = set()
    for bundle, name, account, path, build in rows:
        teams = known[bundle]
        if len(teams) == 1:
            account = next(iter(teams))
        key = bundle if len(teams) <= 1 else bundle + ':' + account
        if (key, path) in seen:
            continue
        seen.add((key, path))
        uid = 'local-' + hashlib.sha256(key.encode()).hexdigest()[:20]
        app = apps.setdefault(key, dict(id=uid, bundle=bundle, team=account, name=name,
                                        builds=[], projects=[]))
        if build:
            app['builds'].append(build)
        else:
            repo = repositories.get(path)
            app['projects'].append(dict(path=str(path), workspaces=workspaces[path],
                                        release=release_configs.get((bundle, account, path)) or release_configs.get((bundle, '', path)),
                                        **git.get(repo, dict(repo=str(repo) if repo else None,
                                            branch=None, head=None, dirty=None, ahead=None, behind=None))))
    for app in apps.values():
        app['builds'].sort(key=lambda b: b['date'], reverse=True)
    if any(len(teams) > 1 for teams in known.values()):
        note('Multiple developer teams', 'Apps with the same bundle ID are separated by team. Verify unassigned builds.')
    if issues['truncated']:
        note('Partial results', 'Choose a smaller folder to include deeply nested projects.')
    if issues['folders']:
        note('Folders unavailable', f"Check access to {issues['folders']} missing or unreadable folders.")
    if issues['metadata']:
        note('Some items skipped', f"{issues['metadata']} projects or products had unreadable metadata.")
    if issues['unresolved']:
        note('Build settings needed', 'Some bundle IDs depend on generated values. Scan a built app to identify them.')
    if not apps:
        note('No iOS apps found', 'Choose a project folder or build an iOS target in Xcode.', 'info')
    if hardware['tools']['iPhone SDK'] == 'Not found':
        note('iOS tools unavailable', 'Open Xcode and select its Command Line Tools to build for iPhone.')
    if hardware['freeGB'] < 15:
        note('Low disk space', 'Review unused archives before your next build.')
    return dict(host=socket.gethostname().split('.')[0], at=int(time.time() * 1000),
                durationMs=round((time.monotonic() - started) * 1000),
                roots=[str(p) for p in paths], diagnostics=diagnostics, truncated=bool(issues['truncated']),
                apps=sorted(apps.values(), key=lambda a: (a['name'].casefold(), a['bundle'])), **hardware)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Index local iOS projects and products without building.')
    parser.add_argument('--root', action='append', help='Folder or product to scan instead of defaults. Repeat for more.')
    print(json.dumps(discover(parser.parse_args().root), separators=(',', ':')))
