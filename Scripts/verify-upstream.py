#!/usr/bin/env python3
from pathlib import Path
import json,hashlib
R=Path(__file__).resolve().parents[1];lock=json.loads((R/'ThirdParty/SpektraLab.lock.json').read_text());up=R/'ThirdParty/SpektraLab'
for path,want in lock['vendoredFiles'].items():
 p=up/path
 assert p.is_file(),f'Missing {path}'
 assert hashlib.sha256(p.read_bytes()).hexdigest()==want,f'Upstream modified: {path}'
print(f"Verified {len(lock['vendoredFiles'])} upstream files at {lock['commit']}")
