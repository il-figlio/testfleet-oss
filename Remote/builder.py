"""Run one explicitly trusted simulator build on this Mac, never sign or distribute."""
import fcntl, json, os, pathlib, re, subprocess, sys, tempfile, time
from pathlib import Path

def plan(project, commit):
    approval = project.get('simulator', {})
    if not re.fullmatch('[0-9a-f]{40}', commit) or approval.get('commit') != commit:
        raise ValueError('Approve this commit on the selected Mac')
    scheme = approval.get('scheme','')
    pbx = pathlib.PurePosixPath(project['pbx'])
    if (not re.fullmatch(r'[\w .()-]{1,90}', scheme) or scheme.startswith('-') or
            pbx.is_absolute() or '..' in pbx.parts or pbx.name != 'project.pbxproj' or
            pbx.parent.suffix != '.xcodeproj'):
        raise ValueError('Check the project configuration')
    return (pbx.parent, scheme)

def build(app, commit, job):
    os.umask(0o077)
    home = Path.home()
    cfg = json.loads((home/'.config/testfleet/work.json').read_text())
    project = cfg['projects'][app]
    target, scheme = plan(project, commit)
    repo = Path(project['repo'])
    if not repo.is_absolute() or not re.fullmatch('[0-9a-f-]{36}',job):
        raise ValueError('Invalid build request')
    root = home/'.local/state/testfleet/simulator-builds'
    root.mkdir(parents=True, exist_ok=True)
    with (root/'builder.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        folder = root/job
        folder.mkdir()
        env = dict(HOME=str(home),PATH='/usr/bin:/bin:/usr/sbin:/sbin',GIT_CONFIG_NOSYSTEM='1',
                   GIT_CONFIG_GLOBAL='/dev/null',GIT_TERMINAL_PROMPT='0')
        with (folder/'build.log').open('wb') as log, tempfile.TemporaryDirectory(dir=folder) as tmp:
            checkout = Path(tmp)/'repo'
            def run(*args):
                subprocess.run(args,check=True,env=env,cwd=tmp,stdout=log,stderr=log,timeout=1500)
            git = '/usr/bin/git'
            run(git,'clone','--no-local','--quiet','--no-checkout','--',str(repo),str(checkout))
            run(git,'-C',str(checkout),'remote','remove','origin')
            run(git,'-C',str(checkout),'checkout','--quiet','--detach',commit)
            if (checkout/target).resolve() != checkout/target:
                raise ValueError('Invalid project path')
            run('/usr/bin/xcodebuild','-project',str(checkout/target),'-scheme',scheme,
                '-configuration','Release','-destination','generic/platform=iOS Simulator',
                '-derivedDataPath',tmp+'/Derived','-disableAutomaticPackageResolution',
                'CODE_SIGNING_ALLOWED=NO','CONFIGURATION_BUILD_DIR='+str(folder/'Products'),'build')
            if not list((folder/'Products').glob('*.app')):
                raise ValueError('No simulator app produced')

if __name__=='__main__':
    try:
        build(*sys.argv[1:4])
        outcome='Built'
    except ValueError as error:
        outcome=str(error) if not isinstance(error,json.JSONDecodeError) else 'Check configuration'
    except Exception:
        outcome='Check local approval, checkout and build log'
    print('TESTFLEET_RESULT '+json.dumps({'result':outcome}),flush=True)
    if '--terminal' in sys.argv: time.sleep(15)
