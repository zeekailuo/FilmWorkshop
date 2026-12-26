#!/usr/bin/env python3
"""Generate the catalog from the pinned upstream profiles, resolving aliases.
ISO is a label inferred from a stock's filename; pushed variants keep box ISO.
The upstream profiles do not declare a separate machine-readable ISO field.
"""
from pathlib import Path
import json,re,collections
R=Path(__file__).resolve().parents[1];up=R/'ThirdParty/SpektraLab';stocks=[]
paths=sorted([*(up/'engine/resources/profiles').glob('*.json'),*(up/'engine/resources_product/profiles').glob('*.json')],key=lambda p:p.stem)
for p in paths:
 d=json.loads(p.read_text());info=d['info']
 if 'derived_from' in d:info={**json.loads((up/'engine/resources/profiles'/f"{d['derived_from']}.json").read_text())['info'],**info}
 stage=info['stage'];nums=re.findall(r'(?<!\d)(\d{2,4})(?!\d)',p.stem)
 iso=(int(nums[0]) if nums else None) if stage=='filming' else None
 if p.stem in ['kodak_verita_200d','kodak_vision3_200t','kodak_vision3_250d','kodak_vision3_500t','kodak_vision3_50d']:iso=int(re.findall(r'_(\d+)[dt]',p.stem)[0])
 if p.stem=='cinestill_800t':iso=800
 name=info.get('name',p.stem)
 stocks.append(dict(id=p.stem,name=name,brand=name.split()[0],iso=iso,stage=stage,kind='bw' if info.get('channel_model')=='bw' else ('cine' if info.get('use')=='cine' and stage=='filming' else info['type']),targetPrint=info.get('target_print'),resource=f'profiles/{p.name}',source=str(p.relative_to(R))))
neutral=json.loads((up/'engine/resources/neutral_print_filters.json').read_text())
neutral.update(json.loads((up/'engine/resources_product/neutral_print_filters.json').read_text()))
out=R/'FilmWorkshop/Resources/Catalog.json';out.write_text(json.dumps({'stocks':stocks,'neutralFilters':neutral},ensure_ascii=False,indent=2)+'\n')
print(dict(collections.Counter((s['stage'] for s in stocks))))
