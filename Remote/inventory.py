"""Read-only inventory. Emits tool versions, archive identities and relative paths."""
import json, os, pathlib, plistlib, shutil, socket, subprocess, sys, time
home=pathlib.Path.home()
def run(*args):
    try:
        return subprocess.check_output(args,timeout=10,stderr=subprocess.DEVNULL,text=True).strip()
    except Exception:
        return ''
def probe(name, *args):
    executable=shutil.which(name)
    if not executable:
        for p in [home/'.local/bin'/name, pathlib.Path('/opt/homebrew/bin')/name, pathlib.Path('/usr/local/bin')/name]:
            if os.access(p,os.X_OK): executable=str(p); break
    if name=='simslim' and not executable:
        candidates=sorted((home/'Library/Application Support/Trails/DeveloperTools').glob('simslim-*/simslim'))
        if candidates: executable=str(candidates[-1])
    if not executable: return 'Not found'
    return (run(executable,*args) or 'Version unavailable').splitlines()[0][:100]
def git(repo,*args):
    return subprocess.check_output(
        ['/usr/bin/git','--no-optional-locks','-c','core.fsmonitor=false','-c','core.hooksPath=/dev/null',
         '-C',repo,*args],timeout=5,stderr=subprocess.DEVNULL,
        env=dict(os.environ,GIT_NO_LAZY_FETCH='1',GIT_TERMINAL_PROMPT='0')).decode('utf8','replace')

def project_rows():
    try:
        projects=json.loads((home/'.config/testfleet/work.json').read_text())['projects']
        if not isinstance(projects,dict):return []
    except (OSError,ValueError,KeyError,TypeError):return []
    rows=[]
    for key,entry in projects.items():
        if not key.isdigit():continue
        try:
            repo=entry['repo']
            if not pathlib.Path(repo).is_absolute():continue
            if git(repo,'rev-parse','--show-prefix').strip():continue
            head=git(repo,'rev-parse','--verify','HEAD').strip()
            branch=git(repo,'rev-parse','--abbrev-ref','HEAD').strip()
            dirty=git(repo,'status','--porcelain=v1','--no-renames','--untracked-files=normal','-z').count(chr(0))
            upstream=git(repo,'for-each-ref','--format=%(upstream:short)','refs/heads/'+branch).strip() or 'origin/main'
            try:
                ahead,behind=map(int,git(repo,'rev-list','--left-right','--count',head+'...'+upstream,'--').split())
            except (ValueError,subprocess.SubprocessError):
                ahead=behind=upstream=None
            row=dict(id=key,branch=branch,head=head,dirty=dirty,upstream=upstream,ahead=ahead,behind=behind)
            if entry.get('simulator',{}).get('commit')==head:
                row['simulator']=True
            rows.append(row)
        except (OSError,KeyError,ValueError,TypeError,subprocess.SubprocessError):
            rows.append(dict(id=key,branch='Unavailable',head='',dirty=None,upstream=None,ahead=None,behind=None))
    return rows

def capabilities():
    memory=run('/usr/sbin/sysctl','-n','hw.memsize')
    identity=run('/usr/bin/security','find-identity','-v','-p','codesigning')
    signing=next((int(line.split()[0]) for line in identity.splitlines()
                  if 'valid identities found' in line and line.split()[0].isdigit()),None)
    try:
        devices=json.loads(run('/usr/bin/xcrun','simctl','list','devices','available','--json'))['devices']
        simulators=sum(len(group) for group in devices.values())
    except (ValueError,TypeError,KeyError,AttributeError):simulators=None
    return dict(freeGB=round(shutil.disk_usage(home).free/10**9,1),
                memoryGB=round(int(memory)/2**30,1) if memory.isdigit() else None,
                cpuCount=os.cpu_count(),load1=round(os.getloadavg()[0],2),
                simulators=simulators,signing=signing)

def emit(**fields):
    data=dict(host=socket.gethostname().split('.')[0],at=int(time.time()*1000),projects=project_rows(),**fields)
    print('TESTFLEET_DATA '+json.dumps(data,separators=(',',':')),flush=True)
    if '--terminal' in sys.argv:time.sleep(12)

if '--sources' in sys.argv:
    emit()
    sys.exit(0)
tools={'macOS':run('/usr/bin/sw_vers','-productVersion'),'xcodebuild':probe('xcodebuild','-version'),'Developer directory':run('/usr/bin/xcode-select','-p'),
       'iPhone SDK':run('/usr/bin/xcrun','--sdk','iphoneos','--show-sdk-version'),
       'simctl':run('/usr/bin/xcrun','--find','simctl'),'Swift':probe('swift','--version'),
       'SimSlim':probe('simslim','--version'),'Codex':probe('codex','--version'),'Git':probe('git','--version')}
items=[]
paths=['Library/Developer/Xcode/Archives/*/*.xcarchive',
       '.local/state/testfleet/runs/*/*.xcarchive',
       'Library/Application Support/TestFleet/Remote/Simulators/*/*.app']
paths.append('.local/state/testfleet/simulator-builds/*/Products/*.app')
for pat in paths:
    for archive in home.glob(pat):
        try:
            raw=plistlib.loads((archive/'Info.plist').read_bytes())
            sim=archive.suffix=='.app'
            a=raw if sim else raw['ApplicationProperties']
            app=archive if sim else archive/'Products'/a['ApplicationPath']
            meta=plistlib.loads((app/'Info.plist').read_bytes())
            items.append(dict(bundle=a['CFBundleIdentifier'],version=str(a['CFBundleShortVersionString']),
                number=str(a['CFBundleVersion']),kind=('Simulator product' if archive.parent.name=='Products' else 'Simulator') if sim else 'Archive',
                tool=str(meta.get('DTXcodeBuild','')),path='~/'+str(archive.relative_to(home))))
        except Exception: pass
for f in (home/'.local/state/testfleet/runs').glob('*/run.json'):
    try:
        r=json.loads(f.read_text())
        if r.get('mode')!='ship' or r.get('status')!='succeeded':continue
        cfg=json.loads((pathlib.Path(r['repoPath'])/'release.json').read_text())
        items.append(dict(appId=cfg['asc']['appId'],version=r['version'],number=str(r['buildNumber']),
                          kind='Shipped here',tool='',path='~/'+str(f.relative_to(home))))
    except Exception: pass
emit(tools=tools,items=items,**capabilities())
