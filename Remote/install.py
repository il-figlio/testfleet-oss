"""Install the owner-only remote on the current Mac, leaving other Serve routes alone."""
import time,json,os,plistlib,shutil,subprocess,sys
from pathlib import Path
os.umask(0o077)
home=Path.home()
src=Path(__file__).resolve().parent
target=home/'Library/Application Support/TestFleet/Remote'
target.mkdir(parents=True,exist_ok=True)
ts='/Applications/Tailscale.app/Contents/MacOS/Tailscale'
if not Path(ts).exists():raise SystemExit('Install Tailscale on both devices for private sync.')
d=json.loads(subprocess.check_output([ts,'status','--json']))
me=d['Self']
login=d['User'][str(me['UserID'])]['LoginName']
origin="https://"+me['DNSName'].rstrip('.')+':8811'
conf=home/'.config/testfleet'
conf.mkdir(parents=True,exist_ok=True)
(home/'Library/LaunchAgents').mkdir(parents=True,exist_ok=True)
if not shutil.which('node'):raise SystemExit('Install Node.js first')
if len(sys.argv)!=2 and not (len(sys.argv)==3 and sys.argv[1]=='--connect-apple'): raise SystemExit('Usage: python3 Remote/install.py /path/to/registered/project')
if not login or d['BackendState']!='Running': raise SystemExit('Connect Tailscale first')
connecting=sys.argv[1]=='--connect-apple' and len(sys.argv)==3
if sys.argv[1]=='--inventory':
 status=json.loads(subprocess.check_output([ts,'serve','status','--json'])) or {}
 if '8811' in (status.get('TCP') or {}) and not (conf/'remote.json').exists():
  raise SystemExit('Port 8811 is already in use. Existing route kept.')
 if (status.get('AllowFunnel') or {}).get(me['DNSName'].rstrip('.')+':8811'):
  raise SystemExit('This address is not private. Choose a private workspace.')
 config=dict(login=login,origin=origin,inventoryOnly=True,name='TestFleet')
else:
 repo=Path(sys.argv[-1]).expanduser().resolve()
 app=json.loads((repo/'release.json').read_text())
 if not login or not app['asc']['appId'].isdigit() or d['BackendState']!='Running': raise SystemExit('Check Tailscale and the app ID')
 config=dict(login=login,origin=origin,repo=str(repo),appId=app['asc']['appId'],name=app['name'])
file=conf/'remote.json'
previous=json.loads(file.read_text()) if file.exists() else None
if previous and previous!=config and not (connecting and previous.get('inventoryOnly') and previous['login']==login and previous['origin']==origin):
 raise SystemExit('Different owner or project already configured')
if connecting and not previous:raise SystemExit('Start an inventory workspace first')
if not config.get('inventoryOnly'):
 bundled=src.parent.parent/'MacOS/beta-manager'
 if not bundled.exists():
  subprocess.run(['swift','build','-c','release','--product','beta-manager','-j','4'],cwd=src.parent,check=True)
  bundled=src.parent/'.build/release/beta-manager'
 collector=bundled.parent/'collect-apple'
 if not collector.exists():
  subprocess.run(['swift','build','-c','release','--product','collect-apple','-j','4'],cwd=src.parent,check=True)
 shutil.copy2(collector,target/'collect-apple.new')
 (target/'collect-apple.new').replace(target/'collect-apple')
 shutil.copy2(bundled,target/'beta-manager.new')
 (target/'beta-manager.new').replace(target/'beta-manager')
for f in src.iterdir():
 if f.suffix in ['.js','.css','.webmanifest','.html','.svg','.png'] or f.name in ['agent.mjs','updates.mjs','access.mjs','audiences.mjs','flags.mjs','production.mjs','release-checks.mjs','store-source.mjs','catalog.mjs','pairing.mjs','worker.mjs','discover.py','distribution.mjs','builder.py','builders.mjs','suite.mjs','lab.py','lab_diff.swift','actions.mjs','intelligence.mjs','destinations.mjs','triage.mjs','server.mjs','feedback.mjs','replay.py','inventory.py','fleet.mjs','work.mjs']:
  shutil.copyfile(f,target/f.name)
shutil.copy2(src/'testfleet',target/'testfleet')
temporary=conf/'remote.json.new'
temporary.write_text(json.dumps(config))
temporary.chmod(0o600)
temporary.replace(file)
label='local.testfleet.remote'
job=home/'Library/LaunchAgents'/f'{label}.plist'
domain=f'gui/{os.getuid()}'
job.write_bytes(plistlib.dumps(dict(Label=label,ProgramArguments=[shutil.which('node'),str(target/'server.mjs')],RunAtLoad=True,KeepAlive=True,WorkingDirectory=str(target),EnvironmentVariables=dict(PATH='/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:'+str(home/'.local/bin')),StandardErrorPath=str(conf/'remote-error.log'))))
subprocess.run(['launchctl','bootout',domain+'/'+label],capture_output=True)
for attempt in range(6):
 if subprocess.run(['launchctl','bootstrap',domain,str(job)],capture_output=True).returncode==0: break
 time.sleep(1)
else: raise SystemExit('Could not start TestFleet remote')
if config.get('inventoryOnly'):
 subprocess.run([ts,'serve','--bg','--https=8811','http://127.0.0.1:48811'],check=True,timeout=25)
print(origin)
