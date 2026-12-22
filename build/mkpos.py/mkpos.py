# -*- coding: utf-8 -*-
"""Build the private portfolio snapshot from the published page.

The holdings basis (units, average price, cost) is PRIVATE and never lives in this
repo: keep it in /downloads/egx/build/positions.basis.json, shaped as
  [{"t": "ETEL", "units": 600, "avg": 134.40057, "cost": 80640.34}, ...]
This script reads that file plus the built index.html and writes positions.local.json
next to it. Nothing here contains a number of its own.
"""
import json
import os

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
BASIS = os.path.join(BASE_DIR, 'positions.basis.json')
PAGE = '/downloads/egx/index.html'
OUT = os.path.join(BASE_DIR, 'positions.local.json')

if not os.path.exists(BASIS):
    raise SystemExit('missing %s — the holdings basis is private and never in the repo' % BASIS)

basis = json.load(open(BASIS, encoding='utf-8'))
h = open(PAGE, encoding='utf-8').read()
i = h.index('window.DATA=') + len('window.DATA=')
depth = 0
for j in range(i, len(h)):
    if h[j] == '[':
        depth += 1
    elif h[j] == ']':
        depth -= 1
        if depth == 0:
            break
rows = {r['t']: r for r in json.loads(h[i:j + 1])}

out = []
for b in basis:
    t, units, avg, cost = b['t'], b['units'], b['avg'], b['cost']
    r = rows.get(t) or {}
    last = r.get('p')
    if last is None:
        raise SystemExit('no price for %s in the page' % t)
    market = round(units * last, 2)
    out.append({'t': t, 'units': units, 'avg': avg, 'cost': cost, 'last': last,
                'prev': r.get('pdi'), 'market': market, 'pl': round(market - cost, 2)})
    print(t, units, last, market, round(market - cost, 2))

json.dump(out, open(OUT, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
print('market', round(sum(p['market'] for p in out), 2), 'cost', round(sum(p['cost'] for p in out), 2))
