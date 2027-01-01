"""Configure a local Peach project without scheduling builds or uploading files."""
import argparse
import json
import os
from pathlib import Path
from peach import CONFIG, validate

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('repo', type=Path, help='Trusted local Git root')
parser.add_argument('project', type=Path, help='Relative Xcode project path')
parser.add_argument('--expect', required=True, help='Visible first screen label')
args = parser.parse_args()
repo = args.repo.resolve(strict=True)
validate(repo, args.project, args.expect)
os.umask(0o077)
CONFIG.parent.mkdir(parents=True, exist_ok=True)
CONFIG.write_text(json.dumps(dict(repo=str(repo), project=str(args.project), expect=args.expect))+'\n')
print('Saved local settings. No preview uploaded.')
print('After reviewing a snapshot run python3 Remote/peach.py --upload FULL_COMMIT_SHA')
