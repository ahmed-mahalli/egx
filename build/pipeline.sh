#!/bin/bash
# ============================================================================
# EGX dashboard — self-contained rebuild script.
# This one file carries the whole pipeline: run it in the workspace box and it
# writes every build script back, regenerates the derived metadata from the
# published index.html, and (if raw pages are present) rebuilds + validates.
#
#   bash build/pipeline.sh            # write scripts + metadata only
#   bash build/pipeline.sh --build    # ... and run refresh.sh
#
# Raw pages expected in build/{yh2,sa2,sas,eb}/<TICKER>.txt (fetch.sh pulls them
# from the tools box). Nothing here contains personal data.
# ============================================================================
set -u
B=/downloads/egx/build
OUT=/downloads/egx
mkdir -p "$B"
cd "$B" || exit 1
cat > build.py <<'PY'
import json,re,os,math
ks={r['ticker']:r for r in json.load(open('compliant91.json'))}
def num(s):
    s=s.strip().replace(',','')
    m=re.match(r'^(-?[\d.]+)\s*([BMK])?',s)
    if not m: return None
    v=float(m.group(1)); u=m.group(2)
    if u=='B': v*=1e9
    elif u=='M': v*=1e6
    elif u=='K': v*=1e3
    return v
def parse_sa(t):
    p=f'sa2/{t}.txt'
    if not os.path.exists(p): return None
    txt=open(p,encoding='utf-8').read()
    d={}
    m=re.search(r'\n([\d.,]+)\s+([+-]?[\d.,]+)\s+\(([+-]?[\d.]+)%\)\s*At close:\s*([A-Za-z]+ \d+, \d{4})',txt)
    if m:
        d['price']=num(m.group(1)); d['chg_pct']=float(m.group(3)); d['asof']=m.group(4)
    def fld(name):
        mm=re.search(r'\|\s*'+name+r'\s*\|\s*(.+?)\s*\|',txt)
        return mm.group(1).strip() if mm else ''
    d['mcap']=num(fld('Market Cap')) if fld('Market Cap') not in ('','n/a') else None
    pe=fld('PE Ratio'); d['pe']=num(pe) if pe and pe!='n/a' else None
    dv=fld('Dividend'); d['div']=None; d['div_yield']=None
    if dv and dv!='n/a':
        mm=re.search(r'([\d.]+)\s*\(([\d.]+)%\)',dv)
        if mm: d['div']=float(mm.group(1)); d['div_yield']=float(mm.group(2))
    vol=fld('Volume'); d['vol']=num(vol) if vol and vol!='n/a' else None
    r52=fld('52-Week Range')
    if r52 and r52!='n/a':
        mm=re.findall(r'([\d.,]+)',r52)
        if len(mm)>=2: d['w52l']=num(mm[0]); d['w52h']=num(mm[1])
    so=fld('Shares Out'); d['shares']=num(so) if so and so!='n/a' else None
    ni=fld('Net Income'); d['ni']=num(ni) if ni and ni!='n/a' else None
    return d
def parse_yh(t):
    p=f'yh2/{t}.txt'
    if not os.path.exists(p): return None
    txt=open(p,encoding='utf-8').read()
    i=txt.find('{"chart"')
    if i<0: return None
    try: j=json.loads(txt[i:])
    except Exception: return None
    r=j['chart']['result'][0]
    ts=r['timestamp']; q=r['indicators']['quote'][0]
    rows=[(ts[k],q['close'][k],q['volume'][k]) for k in range(len(ts)) if q['close'][k] is not None]
    if not rows: return None
    closes=[c for _,c,_ in rows]
    vols=[v or 0 for _,_,v in rows]
    def ma(n): return round(sum(closes[-n:])/n,2) if len(closes)>=n else None
    # RSI14 (Wilder)
    rsi=None
    if len(closes)>15:
        g=l=0
        for k in range(1,15):
            ch=closes[k]-closes[k-1]
            if ch>0: g+=ch
            else: l-=ch
        g/=14; l/=14
        for k in range(15,len(closes)):
            ch=closes[k]-closes[k-1]
            g=(g*13+max(ch,0))/14; l=(l*13+max(-ch,0))/14
        rsi=round(100-100/(1+g/l),1) if l>0 else 100.0
    import datetime
    last_dt=datetime.datetime.utcfromtimestamp(rows[-1][0]).strftime('%Y-%m-%d')
    prev=closes[-2] if len(closes)>1 else None
    chg=round((closes[-1]/prev-1)*100,2) if prev else None
    return dict(close=round(closes[-1],2),date=last_dt,chg_pct=chg,ma50=ma(50),ma100=ma(100),ma200=ma(200),rsi=rsi,
                hi52=round(max(closes),2),lo52=round(min(closes),2),
                avgvol20=round(sum(vols[-20:])/min(20,len(vols))) if vols else None,
                avgto20=int(round(sum(c*(v or 0) for _,c,v in rows[-20:])/len(rows[-20:]))) if rows else None,
                lvol=vols[-1] if vols else None,
                bars=len(closes),series=[[datetime.datetime.utcfromtimestamp(a).strftime('%Y-%m-%d'),round(c,2)] for a,c,_ in rows])
out={}
for t,k in ks.items():
    e=dict(k); e['sa']=parse_sa(t); e['yh']=parse_yh(t)
    out[t]=e
json.dump(out,open('dataset.json','w'),ensure_ascii=False)
hasy=sum(1 for e in out.values() if e['yh']); hasa=sum(1 for e in out.values() if e['sa'] and e['sa'].get('price'))
print('total',len(out),'yahoo',hasy,'sa',hasa)
full=[t for t,e in out.items() if e['yh'] and e['sa'] and e['sa'].get('mcap') and e['sa'].get('pe')]
print('full core',len(full))
print('no yahoo:',[t for t,e in out.items() if not e['yh']])
print('no sa:',[t for t,e in out.items() if not (e['sa'] and e['sa'].get('price'))])


PY
cat > ebparse.py <<'PY'
import json,re,os
d=json.load(open('dataset.json'))
def num(s):
    s=s.strip().replace(',','')
    m=re.match(r'^(-?[\d.]+)\s*([BMK])?',s)
    if not m: return None
    v=float(m.group(1)); u=m.group(2)
    if u=='B': v*=1e9
    elif u=='M': v*=1e6
    elif u=='K': v*=1e3
    return v
def fld(txt,name):
    m=re.search(r'\n'+re.escape(name)+r'\s+([^\n]+)',txt)
    return m.group(1).strip() if m else ''
n=0
for t,e in d.items():
    p=f'eb/{t}.txt'
    if not os.path.exists(p): continue
    txt=open(p,encoding='utf-8').read()
    x={}
    m=re.search(r'\n\s*([\d.,]+)\s*EGP\s*\n+\s*([+-]?[\d.]+)%',txt)
    if m:
        x['price']=num(m.group(1)); x['chg_pct']=float(m.group(2))
    m=re.search(r'Last updated:\s*(\d{4}-\d{2}-\d{2})',txt)
    if m: x['asof']=m.group(1)
    x['vol']=num(fld(txt,'Volume'))
    x['turnover']=num(fld(txt,'Turnover'))
    x['mcap']=num(fld(txt,'Market cap'))
    x['pe']=num(fld(txt,'P/E ratio'))
    x['hi52']=num(fld(txt,'52-week high'))
    x['lo52']=num(fld(txt,'52-week low'))
    dy=fld(txt,'Dividend yield')
    mm=re.search(r'(-?[\d.]+)%',dy) if dy else None
    x['div_yield']=float(mm.group(1)) if mm else None
    e['eb']=x
    if x.get('price'): n+=1
json.dump(d,open('dataset.json','w'),ensure_ascii=False)
print('eb price',n,'of',len(d))
print('sample',json.dumps({k:d[k]['eb'] for k in list(d)[:2]},ensure_ascii=False))
PY
cat > sasparse.py <<'PY'
import json,re,os
d=json.load(open('dataset.json'))
def num(s):
    s=str(s).strip().replace(',','')
    m=re.match(r'^(-?[\d.]+)\s*([BMK])?$',s)
    if not m: return None
    v=float(m.group(1)); u=m.group(2)
    if u=='B': v*=1e9
    elif u=='M': v*=1e6
    elif u=='K': v*=1e3
    return v
def f(txt,name):
    m=re.search(r'\|\s*'+re.escape(name)+r'\s*\|\s*([^|]+?)\s*\|',txt)
    return m.group(1).strip() if m else ''
n=0
for t,e in d.items():
    p=f'sas/{t}.txt'
    if not os.path.exists(p): continue
    txt=open(p,encoding='utf-8').read()
    x={}
    pb=f(txt,'PB Ratio'); x['pb']=num(pb) if pb and pb!='n/a' else None
    roe=f(txt,'Return on Equity (ROE)'); x['roe']=None
    if roe and roe!='n/a':
        m=re.search(r'(-?[\d.]+)%',roe); x['roe']=float(m.group(1)) if m else None
    de=f(txt,'Debt / Equity'); x['de']=num(de) if de and de!='n/a' else None
    nm=f(txt,'Profit Margin'); 
    if nm and nm!='n/a':
        m=re.search(r'(-?[\d.]+)%',nm); x['nm']=float(m.group(1)) if m else None
    ps=f(txt,'PS Ratio'); x['ps']=num(ps) if ps and ps!='n/a' else None
    m=re.search(r'return on equity[^.]*?(-?[\d.]+)%',txt)
    e['sas']=x
    if x['pb']: n+=1
json.dump(d,open('dataset.json','w'),ensure_ascii=False)
print('pb',n)
for k in ['pb','roe','de','nm','ps']:
    print(k,sum(1 for e in d.values() if e.get('sas') and e['sas'].get(k) is not None))
print(json.dumps({t:d[t]['sas'] for t in list(d)[:3]},ensure_ascii=False))


PY
cat > gen.py <<'PY'
# -*- coding: utf-8 -*-
import json, os, re, datetime

D = json.load(open('/tmp/dataset.json'))
OUT = '/downloads/egx'
os.makedirs(OUT + '/stock', exist_ok=True)
os.makedirs(OUT + '/assets', exist_ok=True)

AR_MONTHS = {1:'يناير',2:'فبراير',3:'مارس',4:'أبريل',5:'مايو',6:'يونيو',7:'يوليو',8:'أغسطس',9:'سبتمبر',10:'أكتوبر',11:'نوفمبر',12:'ديسمبر'}
def ardate(iso):
    if not iso: return None
    y,m,d = [int(x) for x in iso.split('-')]
    return f"{d} {AR_MONTHS[m]} {y}"

def parse_date(s):
    if not s: return None
    s = s.strip()
    for f in ('%b %d, %Y', '%Y-%m-%d'):
        try: return datetime.datetime.strptime(s, f).date()
        except Exception: pass
    return None

def f2(v, dec=2):
    if v is None: return '—'
    return f"{v:,.{dec}f}"

def fint(v):
    if v is None: return '—'
    return f"{v:,.0f}"

def fmoney(v):
    if v is None: return '—'
    a = abs(v)
    if a >= 1e9: return f"{v/1e9:,.2f} مليار"
    if a >= 1e6: return f"{v/1e6:,.1f} مليون"
    if a >= 1e3: return f"{v/1e3:,.0f} ألف"
    return f"{v:,.0f}"

def purpct(s):
    if not s: return None
    m = re.search(r'([\d.]+)', s.replace('٪',''))
    return float(m.group(1)) if m else None

rows = []
for t, e in D.items():
    sa, yh, eb = e.get('sa') or {}, e.get('yh') or {}, e.get('eb') or {}
    cands = []
    if sa.get('price'): cands.append((parse_date(sa.get('asof')), sa['price'], 'ستوك أناليسيس', sa.get('asof'), sa.get('chg_pct')))
    if yh.get('close'): cands.append((parse_date(yh.get('date')), yh['close'], 'ياهو فاينانس', yh.get('date'), yh.get('chg_pct')))
    if eb.get('price'): cands.append((parse_date(eb.get('asof')), eb['price'], 'إيجي إكس بوت', eb.get('asof'), eb.get('chg_pct')))
    cands = [c for c in cands if c[0]]
    cands.sort(key=lambda c: c[0], reverse=True)
    price, psrc, pdate, pchg = (None, None, None, None)
    if cands:
        _, price, psrc, pdate, pchg = cands[0]
    srcs = {}
    for d0, p0, s0, _, _ in cands:
        srcs[s0] = p0
    rows.append(dict(
        t=t, n=e['name'].strip(), sec=(e.get('sector') or '').strip() or '—',
        price=price, psrc=psrc, pdate=pdate, pchg=pchg,
        pe=(sa.get('pe') if sa.get('pe') is not None else eb.get('pe')),
        pb=(e.get('sas') or {}).get('pb'),
        dy=sa.get('div_yield'),
        mc=(sa.get('mcap') or eb.get('mcap')),
        to=None, avgto20=yh.get('avgto20'), ebto=eb.get('turnover'), ebasof=eb.get('asof'),

        vol=eb.get('vol'),
        hi52=(yh.get('hi52') if yh.get('hi52') else (eb.get('hi52') if eb.get('hi52') else sa.get('w52h'))),
        lo52=(yh.get('lo52') if yh.get('lo52') else (eb.get('lo52') if eb.get('lo52') else sa.get('w52l'))),
        m50=yh.get('ma50'), m100=yh.get('ma100'), m200=yh.get('ma200'), rsi=yh.get('rsi'),
        roe=(e.get('sas') or {}).get('roe'), nm=(e.get('sas') or {}).get('nm'), de=(e.get('sas') or {}).get('de'),
        grade=(e.get('grade') or '').strip(), pur=(e.get('pur') or '').strip(), purv=purpct(e.get('pur')),
        stmt=e.get('stmt'), series=yh.get('series') or [],
        ydate=yh.get('date'), srcs=srcs, hi52_eb=eb.get('hi52'), lo52_eb=eb.get('lo52'),
    ))

# ---- data quality flags ----
for r in rows:
    ser = r['series']
    closes = [p[1] for p in ser] if ser else []
    distinct = len(set(closes))
    yvalid = (len(closes) >= 100 and distinct >= 60)
    r['yh_valid'] = bool(yvalid)
    r['lastclose'] = closes[-1] if closes else None
    if not yvalid:
        r['m50'] = r['m100'] = r['m200'] = r['rsi'] = None
        r['series'] = []
        if r['hi52'] is None or True:
            pass
    vals = [v for v in r['srcs'].values() if v]
    r['conflict'] = bool(vals and max(vals)/min(vals) > 1.30)
    if r.get('hi52_eb'):
        r['hi52'] = r['hi52_eb']
        r['lo52'] = r['lo52_eb']

DD = None
for r in rows:
    d0 = parse_date(r.get('pdate'))
    if d0 and (DD is None or d0 > DD): DD = d0
for r in rows:
    if r['yh_valid'] and r.get('avgto20'):
        r['to'], r['tos'], r['tod'] = r['avgto20'], 'ياهو فاينانس', ardate(r.get('ydate'))
        r['tst'] = False
    elif r.get('ebto'):
        r['to'], r['tos'], r['tod'] = r['ebto'], 'إيجي إكس بوت', ardate(r.get('ebasof'))
        e0 = parse_date(r.get('ebasof'))
        r['tst'] = bool(DD and e0 and (DD - e0).days > 30)
    else:
        r['to'] = r['tos'] = r['tod'] = None; r['tst'] = False

def pct_rank(vals, v, higher_better):
    vals = [x for x in vals if x is not None]
    if v is None or len(vals) < 3: return None
    lo = min(vals); hi = max(vals)
    if hi == lo: return 0.5
    r = (v - lo) / (hi - lo)
    return r if higher_better else 1 - r

pe_vals = [r['pe'] for r in rows if r['pe'] and r['pe'] > 0 and r['pe'] < 500]
pb_vals = [r['pb'] for r in rows if r['pb'] and r['pb'] > 0]
roe_vals = [r['roe'] for r in rows if r['roe'] is not None]
nm_vals = [r['nm'] for r in rows if r['nm'] is not None]
de_vals = [r['de'] for r in rows if r['de'] is not None]
to_vals = [r['to'] for r in rows if r['to']]

for r in rows:
    comp = []
    vp = []
    if r['pe'] and 0 < r['pe'] < 500:
        q = pct_rank(pe_vals, r['pe'], False)
        if q is not None: vp.append((q, 0.6))
    if r['pb'] and r['pb'] > 0:
        q = pct_rank(pb_vals, r['pb'], False)
        if q is not None: vp.append((q, 0.4))
    if vp:
        w = sum(x[1] for x in vp)
        comp.append(('value', sum(q*wt for q, wt in vp)/w, 30, 'القيمة (مكرر الربحية ومضاعف الدفترية)'))
    qp = []
    if r['roe'] is not None:
        q = pct_rank(roe_vals, r['roe'], True)
        if q is not None: qp.append((q, 0.5))
    if r['nm'] is not None:
        q = pct_rank(nm_vals, r['nm'], True)
        if q is not None: qp.append((q, 0.3))
    if r['de'] is not None:
        q = pct_rank(de_vals, r['de'], False)
        if q is not None: qp.append((q, 0.2))
    if qp:
        w = sum(x[1] for x in qp)
        comp.append(('quality', sum(q*wt for q, wt in qp)/w, 25, 'الجودة والربحية (العائد على حقوق الملكية، هامش الربح، المديونية)'))
    tp = []
    lc = r.get('lastclose') or r['price']
    for m in ('m50', 'm100', 'm200'):
        if r[m] and lc:
            tp.append(1.0 if lc > r[m] else 0.0)
    if len(tp) >= 2:
        comp.append(('trend', sum(tp)/len(tp), 25, 'الاتجاه (السعر مقابل متوسطات 50 و100 و200 يوم)'))
    if r['to']:
        q = pct_rank(to_vals, r['to'], True)
        if q is not None: comp.append(('liq', q, 20, 'السيولة (متوسط قيمة التداول اليومية)'))
    avail = sum(c[2] for c in comp)
    raw = sum(c[1]*c[2] for c in comp)
    score = (raw/avail*100) if avail else None
    pen = 0.0
    if r['purv'] is not None:
        pen = min(20.0, r['purv']*4)
    if score is not None:
        score = max(0.0, min(100.0, score - pen))
    r['score'] = round(score, 1) if score is not None else None
    r['pen'] = round(pen, 1)
    r['comp'] = [(c[0], round(c[1]*100, 1), c[2], c[3]) for c in comp]
    r['cov'] = len(comp)

rows.sort(key=lambda r: (r['score'] is None, -(r['score'] or 0)))
json.dump(rows, open('/tmp/rows_out.json','w'), ensure_ascii=False)
print('scored', len(rows), 'with score', sum(1 for r in rows if r['score'] is not None))
print('top5', [(r['t'], r['score']) for r in rows[:5]])
PY
cat > render.py <<'PY'
# -*- coding: utf-8 -*-
"""Render /downloads/egx/index.html from rows + index.template.html."""
import json, os, re, datetime
try:
    from zoneinfo import ZoneInfo
    NOW = datetime.datetime.now(ZoneInfo('Africa/Cairo'))
except Exception:
    NOW = datetime.datetime.now()
OUT = '/downloads/egx'
AR = {1:'يناير',2:'فبراير',3:'مارس',4:'أبريل',5:'مايو',6:'يونيو',7:'يوليو',8:'أغسطس',9:'سبتمبر',10:'أكتوبر',11:'نوفمبر',12:'ديسمبر'}
def ariso(iso):
    if not iso: return None
    y,m,d = [int(x) for x in iso.split('-')]
    return f"{d} {AR[m]} {y}"
def iso_of(s):
    if not s: return None
    if re.match(r'^\d{4}-\d{2}-\d{2}$', s): return s
    for fmt in ('%b %d, %Y','%B %d, %Y'):
        try: return datetime.datetime.strptime(s.strip(), fmt).strftime('%Y-%m-%d')
        except Exception: pass
    return None

rows = json.load(open('/tmp/rows_out.json'))
payload = []
for r in rows:
    raw = r.get('series') or []
    step = max(1, len(raw)//60)
    ser = raw[::step]
    if raw and (not ser or ser[-1][0] != raw[-1][0]): ser.append(raw[-1])
    series = [[p[0][2:].replace('-',''), round(p[1],2)] for p in ser]
    srcs = ' · '.join(f'{k}: {v:,.2f}' for k, v in (r.get('srcs') or {}).items())
    pdi = iso_of(r.get('pdate'))
    payload.append(dict(
        t=r['t'], n=r['n'], s=r['sec'], p=r['price'], pd=(ariso(pdi) if pdi else r.get('pdate')), pdi=pdi,
        ps=r['psrc'], c=r['pchg'], pe=r['pe'], pb=r['pb'], dy=r['dy'], mc=r['mc'], to=r['to'],
        tos=r.get('tos'), tst=r.get('tst'), tod=r.get('tod'),
        hi=r['hi52'], lo=r['lo52'], m50=r['m50'], m100=r['m100'], m200=r['m200'], rsi=r['rsi'],
        gr=r['grade'], pur=r['pur'], sc=r['score'], cov=r['cov'], pen=r['pen'],
        comp=[[c[0], c[1], c[2], c[3]] for c in r['comp']], compKeys=[c[0] for c in r['comp']],
        roe=r.get('roe'), nm=r.get('nm'), de=r.get('de'), stmt=r.get('stmt'), yd=(ariso(r.get('ydate')) if r.get('ydate') else None),
        srcs=srcs, cf=bool(r.get('conflict')), yv=bool(r.get('yh_valid')), series=series))

dates = sorted([p['pdi'] for p in payload if p.get('pdi')])
DATADATE = ariso(dates[-1]) if dates else '—'
LAST = open('screening_date.txt', encoding='utf-8').read().strip() or '—'
SYNC = '%d %s %d:%02d %s' % (NOW.day, AR[NOW.month], (NOW.hour % 12) or 12, NOW.minute, 'ص' if NOW.hour < 12 else 'م')
tpl = open(OUT + '/index.template.html', encoding='utf-8').read()
html = (tpl.replace('__DATA__', json.dumps(payload, ensure_ascii=False, separators=(',',':')))
           .replace('__LAST__', LAST).replace('__DATADATE__', DATADATE).replace('__SYNC__', SYNC))
open(OUT + '/index.html', 'w', encoding='utf-8').write(html)
json.dump({'data_date': dates[-1] if dates else None, 'datadate': DATADATE, 'last': LAST, 'sync': SYNC},
          open('/tmp/egx_meta.json','w'), ensure_ascii=False)
print('data date', dates[-1] if dates else None)
print('dates: data %s | screening %s | sync %s | rows %d' % (DATADATE, LAST, SYNC, len(payload)))
print('bytes', len(html))
PY
cat > validate.py <<'PY'
# -*- coding: utf-8 -*-
"""Guard the freshly built index.html against the previously published build.

Exit 0 = safe to publish. Exit 1 = do not publish; leave the live page alone.
Checks: same ticker count, no lost prices, no lost Yahoo series, no stale
data date, header date present. Warnings never block.
"""
import re, json, sys

OUT = '/downloads/egx'
NEW = OUT + '/index.html'
OLD = OUT + '/index.prev.html'


def data_of(path):
    try:
        h = open(path, encoding='utf-8').read()
    except FileNotFoundError:
        return None, None
    m = re.search(r'window\.DATA=(\[.*?\]);</script>', h, re.S)
    if not m:
        return None, h
    return json.loads(m.group(1)), h


def header_date(h):
    m = re.search(r'(?:آخر إغلاق في البيانات|آخر تحديث للبيانات):\s*([^<]+)', h or '')
    return m.group(1).strip() if m else None


def pdate_key(r):
    s = (r.get('pd') or '').strip()
    m = re.match(r'^(\d{4})-(\d{2})-(\d{2})$', s)
    if m:
        return (int(m.group(1)), int(m.group(2)), int(m.group(3)))
    m = re.match(r'^([A-Za-z]{3})[a-z]* (\d{1,2}), (\d{4})$', s)
    if m:
        months = dict(Jan=1, Feb=2, Mar=3, Apr=4, May=5, Jun=6, Jul=7, Aug=8, Sep=9, Oct=10, Nov=11, Dec=12)
        mo = months.get(m.group(1)[:3].title())
        if mo:
            return (int(m.group(3)), mo, int(m.group(2)))
    return None


new, hnew = data_of(NEW)
old, hold = data_of(OLD)
fails, warns = [], []

if not new:
    print('FAIL: no window.DATA in new index.html')
    sys.exit(1)
if len(new) != 91:
    fails.append('ticker count %d != 91' % len(new))

hd = header_date(hnew)
if not hd:
    fails.append('header date missing')

priced = [r['t'] for r in new if r.get('p') is not None]
yv = [r['t'] for r in new if r.get('yv')]
if len(priced) < 85:
    fails.append('only %d tickers with a price' % len(priced))
if len(yv) < 60:
    fails.append('only %d tickers with a valid Yahoo series' % len(yv))

for r in new:
    if not (r.get('n') or '').strip() or not (r.get('t') or '').strip():
        fails.append('row without ticker/name: %r' % r.get('t'))

if old:
    old_priced = {r['t'] for r in old if r.get('p') is not None}
    lost = sorted(old_priced - set(priced))
    if lost:
        fails.append('lost price for %d ticker(s): %s' % (len(lost), ','.join(lost[:8])))

    old_yv = {r['t'] for r in old if r.get('yv')}
    lost_yv = sorted(old_yv - set(yv))
    if lost_yv:
        fails.append('lost Yahoo series for %d ticker(s): %s' % (len(lost_yv), ','.join(lost_yv[:8])))

    nd = [d for d in (pdate_key(r) for r in new) if d]
    od = [d for d in (pdate_key(r) for r in old) if d]
    if nd and od and max(nd) < max(od):
        fails.append('data date went backwards: %s -> %s' % (max(od), max(nd)))

    # day-over-day moves that no conflict flag explains
    oldp = {r['t']: r.get('p') for r in old}
    for r in new:
        p0, p1 = oldp.get(r['t']), r.get('p')
        if p0 and p1 and not r.get('cf') and abs(p1 / p0 - 1) > 0.50:
            warns.append('%s %s -> %s' % (r['t'], p0, p1))

    oc = sum(1 for r in old if r.get('cf'))
    nc = sum(1 for r in new if r.get('cf'))
    if nc > oc:
        warns.append('conflict flags %d -> %d' % (oc, nc))
else:
    warns.append('no previous build to compare against')

print('rows %d | priced %d | yahoo series %d | header «%s» | conflicts %d'
      % (len(new), len(priced), len(yv), hd, sum(1 for r in new if r.get('cf'))))
for w in warns:
    print('WARN: ' + w)
if fails:
    for f in fails:
        print('FAIL: ' + f)
    sys.exit(1)
print('VALID: safe to publish')
PY
cat > refresh.sh <<'SH'
#!/bin/bash
# EGX dashboard: rebuild from freshly fetched raw pages, then validate.
# Run in the workspace box AFTER the raw pages are extracted into this dir:
#   yh2/<T>.txt  sa2/<T>.txt  sas/<T>.txt  eb/<T>.txt   (tickers.txt = 91 codes)
# Exit 0 = /downloads/egx/index.html is fresh and safe to publish.
# Exit 1 = nothing to publish; the previous index.html is put back as it was.
set -u
B=/downloads/egx/build
OUT=/downloads/egx
cd "$B" || { echo "FAIL: build dir missing"; exit 1; }

fail() { echo "FAIL: $1"; cp -f "$OUT/index.prev.html" "$OUT/index.html" 2>/dev/null; exit 1; }

N=$(grep -c . tickers.txt)
for d in yh2 sa2 sas eb; do
  c=$(ls "$d" 2>/dev/null | wc -l)
  [ "$c" -ge 88 ] || fail "raw pages in $d/ = $c of $N"
done
grep -l 'fetch failed' yh2/*.txt 2>/dev/null | head -5

cp -f "$OUT/index.html" "$OUT/index.prev.html" 2>/dev/null
cp -f dataset.json /tmp/dataset.prev.json 2>/dev/null

python3 build.py     > /tmp/step1.txt 2>&1 || { cat /tmp/step1.txt; fail "build.py"; }
python3 ebparse.py   > /tmp/step2.txt 2>&1 || { cat /tmp/step2.txt; fail "ebparse.py"; }
python3 sasparse.py  > /tmp/step3.txt 2>&1 || { cat /tmp/step3.txt; fail "sasparse.py"; }
cp -f dataset.json /tmp/dataset.json  || fail "dataset copy"
python3 gen.py       > /tmp/step4.txt 2>&1 || { cat /tmp/step4.txt; fail "gen.py"; }
python3 render.py    > /tmp/step5.txt 2>&1 || { cat /tmp/step5.txt; fail "render.py"; }

head -2 /tmp/step1.txt
grep '^eb price' /tmp/step2.txt
grep '^data date' /tmp/step5.txt
grep '^dates:' /tmp/step5.txt
python3 validate.py || fail "validate.py"
echo "BUILD OK"
SH
cat > mk2.py <<'PY'
# -*- coding: utf-8 -*-
# يبني داشبورد الأسهم المحلي (تاب «داشبورد الأسهم» جوه التطبيق)
# البيانات: مراكز البروكر 9 ديسمبر 2026 + تحليل من إغلاق 8 ديسمبر في داشبورد EGX
import json

h = open('/downloads/egx/index.html', encoding='utf-8').read()
i = h.index('window.DATA=') + 12
d = 0
for j in range(i, len(h)):
    if h[j] == '[':
        d += 1
    elif h[j] == ']':
        d -= 1
        if d == 0:
            break
D = {r['t']: r for r in json.loads(h[i:j + 1])}

_pds = [r.get('pdi') for r in D.values() if r.get('pdi')]
AD_AR = '\u0669 \u062f\u064a\u0633\u0645\u0628\u0631 \u0662\u0660\u0662\u0666'
if _pds:
    import datetime as _dt
    _m = {1:'يناير',2:'فبراير',3:'مارس',4:'أبريل',5:'مايو',6:'يونيو',7:'يوليو',8:'أغسطس',9:'سبتمبر',10:'أكتوبر',11:'نوفمبر',12:'ديسمبر'}
    _d = _dt.date.fromisoformat(max(_pds))
    _tr = str.maketrans('0123456789','٠١٢٣٤٥٦٧٨٩')
    AD_AR = '%s %s %s' % (str(_d.day).translate(_tr), _m[_d.month], str(_d.year).translate(_tr))
print('analysis date', AD_AR)

import os as _os, sys as _sys
POSF = _os.path.join(_os.path.dirname(_os.path.abspath(__file__)), 'positions.local.json')
if not _os.path.exists(POSF):
    _sys.exit('missing %s — the broker positions live only on this machine, never in the repo' % POSF)
_pos = json.load(open(POSF, encoding='utf-8'))
P = [(x['t'], x['units'], x['avg'], x['cost'], x['market'], x['pl'], x['last']) for x in _pos]

for t, u, a, pv, mv, pl, lp in P:
    assert abs(u * a - pv) < 0.6 and abs(u * lp - mv) < 0.6 and abs(mv - pv - pl) < 0.02, t
tp = sum(p[3] for p in P)
tm = sum(p[4] for p in P)
tl = sum(p[5] for p in P)

f = lambda v, d=2: format(v, ",.%df" % d)
b = lambda s: '<bdi dir="ltr">%s</bdi>' % s
AR = str.maketrans('0123456789', '٠١٢٣٤٥٦٧٨٩')


def kv(l, v, c=""):
    return '<div class="kv"><span>%s</span><b class="%s">%s</b></div>' % (l, c, v)


rows = sorted(P, key=lambda p: -p[4])
items = []
for t, u, a, pv, mv, pl, lp in rows:
    r = D[t]
    yd = r['yd'].translate(AR)
    avgs = []
    for k, n in (('m50', '٥٠'), ('m100', '١٠٠'), ('m200', '٢٠٠')):
        m = r[k]
        avgs.append("المتوسط %s يوم: %s، السعر %s" % (n, b(f(m)), "فوقه" if lp > m else "تحته"))
    rs = r['rsi']
    z = "تشبّع شراء (فوق ٧٠)" if rs >= 70 else "تشبّع بيع (تحت ٣٠)" if rs <= 30 else "محايد (٣٠–٧٠)"
    pos = (lp - r['lo']) / (r['hi'] - r['lo']) * 100
    tech_html = ('<h3>مستويات فنية <small>(من إغلاق %s)</small></h3><ul>%s'
                 '<li>مؤشر القوة النسبية RSI(14) = %s، %s</li>'
                 '<li>أعلى ٥٢ أسبوع %s، أدنى %s، السعر في %s من النطاق</li></ul>'
                 ) % (yd, "".join("<li>%s</li>" % x for x in avgs), b(f(rs, 1)), z,
                      b(f(r['hi'])), b(f(r['lo'])), b(f(pos, 0) + '%'))
    fund_rows = [("مكرر الربحية", b(f(r['pe'], 1))),
                 ("مضاعف الدفترية", b(f(r['pb'], 2))),
                 ("العائد على حقوق الملكية", b(f(r['roe'], 1) + '%')),
                 ("هامش الربح", b(f(r['nm'], 1) + '%')),
                 ("الدين/حقوق الملكية", b(f(r['de'], 2))),
                 ("عائد التوزيعات", b(f(r['dy'], 2) + '%'))]
    fund_html = ('<h3>نظرة أساسية مختصرة</h3>' + "".join(kv(l, v) for l, v in fund_rows) +
                 '<p class="m">القطاع: %s · تصنيف كاشف: %s (تطهير %s) · آخر قوائم: %s · '
                 'تقييم اللوحة %s من ١٠٠</p>'
                 % (r['s'], r['gr'], b(r['pur'] + '%'), r['stmt'].translate(AR), b(f(r['sc'], 1))))
    note = ""
    if t == "ARCC":
        note = ('<p class="n">ملحوظة: العائد على حقوق الملكية ٧٩٫٦٪ مرتفع جدًا عن المعتاد، وعائد التوزيعات '
                'مطابق لمضاعف الدفترية (٤٫٤٦)، فراجع الرقمين من المصدر قبل الاعتماد عليهما.</p>')
    if t == "ETRS":
        note = ('<p class="n">ملحوظة: السهم عليه عرض استحواذ إلزامي من AGL، آخر موعد ٢١ ديسمبر ٢٠٢٦، '
                'والسعر لسه ما اتعلنش.</p>')
    if t == "INFI":
        note = '<p class="n">ملحوظة: مكرر الربحية ٥٠٫٥ أعلى بكتير من باقي الخمسة.</p>'
    items.append({'t': t, 'n': r['n'], 'u': u, 'avg': a, 'pv': pv, 'last': lp, 'sym': t,
                  'tech': tech_html, 'fund': fund_html, 'note': note})

DATA_JS = json.dumps(items, ensure_ascii=False)

html = '''<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="robots" content="noindex"><title>داشبورد الأسهم</title><style>
:root{--bg:#0b0f14;--card:#131a22;--line:#233040;--txt:#e8eef5;--mut:#8a9aab;--up:#3ddc97;--dn:#ff6b6b;--acc:#2dd4bf}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--txt);font:15px/1.7 system-ui,"Noto Naskh Arabic",sans-serif;
     padding:14px 14px 28px;max-width:640px;margin-inline:auto}
h1{font-size:20px;margin:2px 0 2px}h2{font-size:17px;margin:0}
h3{font-size:14px;color:var(--acc);margin:14px 0 4px}h3 small{color:var(--mut);font-weight:400;font-size:12.5px}
.btn{background:#0f766e;color:#fff;border-radius:12px;padding:10px 14px;font:600 14px system-ui;
     text-decoration:none;min-height:44px;display:inline-flex;align-items:center;justify-content:center}
.btn.ghost{background:#1b2734;color:var(--txt)}
.btn.grow{flex:1}
.btns{display:flex;gap:8px;margin:10px 0 6px}
.sub{color:var(--mut);font-size:13px;margin:0 0 4px}
.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:12px 14px;margin:12px 0}
.hd{display:flex;justify-content:space-between;align-items:center;margin-bottom:2px;gap:8px}
.w{background:#0e2a2a;color:var(--acc);border-radius:10px;padding:2px 10px;font-weight:700;white-space:nowrap}
.nm{color:var(--mut);font-size:13px;margin:0 0 8px}
.kv{display:flex;justify-content:space-between;padding:5px 0;border-bottom:1px solid var(--line)}
.kv span{color:var(--mut)}.kv b{font-weight:600}
.up{color:var(--up)}.dn{color:var(--dn)}
ul{margin:4px 0;padding-inline-start:20px}p{margin:6px 0}
.m{color:var(--mut);font-size:13px}
.n{background:#2a2410;border:1px solid #5a4a14;border-radius:10px;padding:6px 10px;font-size:13px}
.note{color:var(--mut);font-size:12.5px}
.tot{background:#0f1c26}
.chip{display:inline-block;background:#101b26;border:1px solid var(--line);border-radius:999px;
      padding:3px 12px;font-size:12.5px;color:var(--mut);margin:2px 0 4px}
</style></head><body>
<h1>داشبورد الأسهم</h1>
<p class="sub">مراكزي الستة بالنسب والتحليل — البيانات محفوظة على جهازك جوه التطبيق، مش منشورة على أي لينك.
معلومات مش توصيات.</p>
<div class="btns">
<a class="btn grow" href="https://ahmed-mahalli.github.io/egx/">افتح داشبورد السوق</a>
<a class="btn ghost" href="#" onclick="if(history.length>1){history.back();return false}">رجوع</a>
</div>
<div id="pdate" class="chip">آخر أسعار: ٩ ديسمبر ٢٠٢٦ (شاشة البروكر)</div>
<section class="card tot" id="tot"></section>
<div id="cards"></div>
<a class="btn" style="width:100%;margin-top:6px"
   href="https://ahmed-mahalli.github.io/egx/">افتح داشبورد السوق (٩١ سهم + الأخبار)</a>
<p class="note">الوزن = القيمة السوقية للسهم ÷ إجمالي القيمة السوقية. الوحدات ومتوسط السعر والقيمة الشرائية
منقولة من شاشة «موقفك» في تطبيق البروكر (٩ ديسمبر ٢٠٢٦، ٢:١٩–٢:٢٠ م). المستويات الفنية والأساسيات من
إغلاق '+AD_AR+' في داشبورد الأسهم. المستويات الفنية بيانات وصفية (متوسطات ونطاق ٥٢ أسبوع) ومش أهداف
ولا وقف خسارة. «نظرة أساسية» أرقام من المصادر المذكورة في المنهجية، ومش حكم على السهم.</p>
<script>
var H = __DATA__;
var TP = __TP__, LASTDATE = '2026-12-09';
var f = function(v,d){d=(d==null?2:d);return Number(v).toLocaleString('en-US',{minimumFractionDigits:d,maximumFractionDigits:d});};
var sg = function(v){return (v>0?'+':v<0?'−':'')+f(Math.abs(v));};
var cl = function(v){return v>0?'up':v<0?'dn':'';};
var bd = function(s){return '<bdi dir="ltr">'+s+'</bdi>';};
var kv = function(l,v,c){return '<div class="kv"><span>'+l+'</span><b class="'+(c||'')+'">'+v+'</b></div>';};
function render(){
  var TM = 0;
  H.forEach(function(h){ TM += h.u*h.last; });
  var TL = TM - TP;
  document.getElementById('tot').innerHTML = '<h2>الإجمالي</h2>'+
    kv('القيمة الشرائية',bd(f(TP)))+kv('القيمة السوقية',bd(f(TM)))+
    kv('الربح/الخسارة',bd(sg(TL)+' ('+sg(TL/TP*100)+'%)'),cl(TL));
  var out = '';
  H.slice().sort(function(a,b){return b.u*b.last - a.u*a.last;}).forEach(function(h){
    var mv = h.u*h.last, pl = mv - h.pv, w = mv/TM*100;
    out += '<section class="card"><div class="hd"><h2>'+h.t+'</h2>'+
           '<span class="w">'+bd(f(w,1)+'%')+'</span></div>'+
           '<p class="nm">'+h.n+'</p>'+
           kv('الوحدات',bd(f(h.u,0)))+kv('متوسط السعر',bd(f(h.avg,5)))+
           kv('آخر سعر',bd(f(h.last)))+kv('القيمة الشرائية',bd(f(h.pv)))+
           kv('القيمة السوقية',bd(f(mv)))+
           kv('الربح/الخسارة',bd(sg(pl)+' ('+sg(pl/h.pv*100)+'%)'),cl(pl))+
           h.tech + h.fund + h.note + '</section>';
  });
  document.getElementById('cards').innerHTML = out;
}
render();
fetch('https://ahmed-mahalli.github.io/mahalli/hub/prices.json',{cache:'no-store'})
 .then(function(r){return r.json();})
 .then(function(j){
   if(!j || !j.stocks) return;
   var used = 0;
   H.forEach(function(h){
     var v = j.stocks[h.sym];
     if(v!=null && isFinite(v) && Number(v)>0){ h.last = Number(v); used++; }
   });
   if(!used) return;
   document.getElementById('pdate').textContent = 'الأسعار: إغلاق '+(j.updated||LASTDATE)+' · '+used+' من ٦';
   render();
 })
 .catch(function(){});
</script></body></html>'''
html = html.replace('__DATA__', DATA_JS).replace('__TP__', repr(round(tp, 2)))
open('/downloads/egx-private/dashboard.html', 'w', encoding='utf-8').write(html)
print('bytes', len(html.encode('utf-8')), 'items', len(items))
PY
cat > _mktemplate.py <<'PY'
import re
h = open('/downloads/egx/index.html', encoding='utf-8').read()
i = h.index('window.DATA=') + len('window.DATA=')
depth = 0
for pos in range(i, len(h)):
    if h[pos] == '[':
        depth += 1
    elif h[pos] == ']':
        depth -= 1
        if depth == 0:
            end = pos + 1
            break
h = h[:i] + '__DATA__' + h[end:]
h = re.sub(r"var LAST = '[^']*';", "var LAST = '__LAST__';", h)
h = re.sub(r"DATADATE = '[^']*'", "DATADATE = '__DATADATE__'", h)
h = re.sub(r'آخر إغلاق في البيانات: [^<]+', 'آخر إغلاق في البيانات: __DATADATE__', h, count=1)
h = re.sub(r'آخر مزامنة: [^<]+', 'آخر مزامنة: __SYNC__', h, count=1)
open('/downloads/egx/index.template.html', 'w', encoding='utf-8').write(h)
print('template ok', {p: h.count(p) for p in ('__DATA__','__LAST__','__DATADATE__','__SYNC__')})
PY
python3 _mktemplate.py || exit 1

cat > _mkmeta.py <<'PY'
import json, re
h = open('/downloads/egx/index.html', encoding='utf-8').read()
i = h.index('window.DATA=') + len('window.DATA=')
depth = 0
for pos in range(i, len(h)):
    if h[pos] == '[':
        depth += 1
    elif h[pos] == ']':
        depth -= 1
        if depth == 0:
            end = pos + 1
            break
data = json.loads(h[i:end])
comp = [{'ticker': r['t'], 'name': r['n'], 'sector': r['s'], 'grade': r['gr'], 'pur': r['pur'], 'stmt': r['stmt']} for r in data]
json.dump(comp, open('compliant91.json', 'w'), ensure_ascii=False)
open('tickers.txt', 'w').write('\n'.join(r['t'] for r in data) + '\n')
if not re.search(r'\S', open('screening_date.txt').read() if __import__('os').path.exists('screening_date.txt') else ''):
    open('screening_date.txt', 'w', encoding='utf-8').write('7 ديسمبر 2026\n')
print('meta ok', len(comp), 'tickers')
PY
python3 _mkmeta.py || exit 1
[ -f screening_date.txt ] || echo '7 ديسمبر 2026' > screening_date.txt

echo "pipeline written to $B"
ls -1 build.py ebparse.py sasparse.py gen.py render.py validate.py refresh.sh mk2.py tickers.txt compliant91.json screening_date.txt 2>/dev/null
if [ "${1:-}" = "--build" ]; then
  bash refresh.sh
fi
#!/bin/bash
# ============================================================================
# EGX dashboard — self-contained rebuild script.
# This one file carries the whole pipeline: run it in the workspace box and it
# writes every build script back, regenerates the derived metadata from the
# published index.html, and (if raw pages are present) rebuilds + validates.
#
#   bash build/pipeline.sh            # write scripts + metadata only
#   bash build/pipeline.sh --build    # ... and run refresh.sh
#
# Raw pages expected in build/{yh2,sa2,sas,eb}/<TICKER>.txt (fetch.sh pulls them
# from the tools box). Nothing here contains personal data.
# ============================================================================
set -u
B=/downloads/egx/build
OUT=/downloads/egx
mkdir -p "$B"
cd "$B" || exit 1
cat > build.py <<'PY'
import json,re,os,math
ks={r['ticker']:r for r in json.load(open('compliant91.json'))}
def num(s):
    s=s.strip().replace(',','')
    m=re.match(r'^(-?[\d.]+)\s*([BMK])?',s)
    if not m: return None
    v=float(m.group(1)); u=m.group(2)
    if u=='B': v*=1e9
    elif u=='M': v*=1e6
    elif u=='K': v*=1e3
    return v
def parse_sa(t):
    p=f'sa2/{t}.txt'
    if not os.path.exists(p): return None
    txt=open(p,encoding='utf-8').read()
    d={}
    m=re.search(r'\n([\d.,]+)\s+([+-]?[\d.,]+)\s+\(([+-]?[\d.]+)%\)\s*At close:\s*([A-Za-z]+ \d+, \d{4})',txt)
    if m:
        d['price']=num(m.group(1)); d['chg_pct']=float(m.group(3)); d['asof']=m.group(4)
    def fld(name):
        mm=re.search(r'\|\s*'+name+r'\s*\|\s*(.+?)\s*\|',txt)
        return mm.group(1).strip() if mm else ''
    d['mcap']=num(fld('Market Cap')) if fld('Market Cap') not in ('','n/a') else None
    pe=fld('PE Ratio'); d['pe']=num(pe) if pe and pe!='n/a' else None
    dv=fld('Dividend'); d['div']=None; d['div_yield']=None
    if dv and dv!='n/a':
        mm=re.search(r'([\d.]+)\s*\(([\d.]+)%\)',dv)
        if mm: d['div']=float(mm.group(1)); d['div_yield']=float(mm.group(2))
    vol=fld('Volume'); d['vol']=num(vol) if vol and vol!='n/a' else None
    r52=fld('52-Week Range')
    if r52 and r52!='n/a':
        mm=re.findall(r'([\d.,]+)',r52)
        if len(mm)>=2: d['w52l']=num(mm[0]); d['w52h']=num(mm[1])
    so=fld('Shares Out'); d['shares']=num(so) if so and so!='n/a' else None
    ni=fld('Net Income'); d['ni']=num(ni) if ni and ni!='n/a' else None
    return d
def parse_yh(t):
    p=f'yh2/{t}.txt'
    if not os.path.exists(p): return None
    txt=open(p,encoding='utf-8').read()
    i=txt.find('{"chart"')
    if i<0: return None
    try: j=json.loads(txt[i:])
    except Exception: return None
    r=j['chart']['result'][0]
    ts=r['timestamp']; q=r['indicators']['quote'][0]
    rows=[(ts[k],q['close'][k],q['volume'][k]) for k in range(len(ts)) if q['close'][k] is not None]
    if not rows: return None
    closes=[c for _,c,_ in rows]
    vols=[v or 0 for _,_,v in rows]
    def ma(n): return round(sum(closes[-n:])/n,2) if len(closes)>=n else None
    # RSI14 (Wilder)
    rsi=None
    if len(closes)>15:
        g=l=0
        for k in range(1,15):
            ch=closes[k]-closes[k-1]
            if ch>0: g+=ch
            else: l-=ch
        g/=14; l/=14
        for k in range(15,len(closes)):
            ch=closes[k]-closes[k-1]
            g=(g*13+max(ch,0))/14; l=(l*13+max(-ch,0))/14
        rsi=round(100-100/(1+g/l),1) if l>0 else 100.0
    import datetime
    last_dt=datetime.datetime.utcfromtimestamp(rows[-1][0]).strftime('%Y-%m-%d')
    prev=closes[-2] if len(closes)>1 else None
    chg=round((closes[-1]/prev-1)*100,2) if prev else None
    return dict(close=round(closes[-1],2),date=last_dt,chg_pct=chg,ma50=ma(50),ma100=ma(100),ma200=ma(200),rsi=rsi,
                hi52=round(max(closes),2),lo52=round(min(closes),2),
                avgvol20=round(sum(vols[-20:])/min(20,len(vols))) if vols else None,
                avgto20=int(round(sum(c*(v or 0) for _,c,v in rows[-20:])/len(rows[-20:]))) if rows else None,
                lvol=vols[-1] if vols else None,
                bars=len(closes),series=[[datetime.datetime.utcfromtimestamp(a).strftime('%Y-%m-%d'),round(c,2)] for a,c,_ in rows])
out={}
for t,k in ks.items():
    e=dict(k); e['sa']=parse_sa(t); e['yh']=parse_yh(t)
    out[t]=e
json.dump(out,open('dataset.json','w'),ensure_ascii=False)
hasy=sum(1 for e in out.values() if e['yh']); hasa=sum(1 for e in out.values() if e['sa'] and e['sa'].get('price'))
print('total',len(out),'yahoo',hasy,'sa',hasa)
full=[t for t,e in out.items() if e['yh'] and e['sa'] and e['sa'].get('mcap') and e['sa'].get('pe')]
print('full core',len(full))
print('no yahoo:',[t for t,e in out.items() if not e['yh']])
print('no sa:',[t for t,e in out.items() if not (e['sa'] and e['sa'].get('price'))])


PY
cat > ebparse.py <<'PY'
import json,re,os
d=json.load(open('dataset.json'))
def num(s):
    s=s.strip().replace(',','')
    m=re.match(r'^(-?[\d.]+)\s*([BMK])?',s)
    if not m: return None
    v=float(m.group(1)); u=m.group(2)
    if u=='B': v*=1e9
    elif u=='M': v*=1e6
    elif u=='K': v*=1e3
    return v
def fld(txt,name):
    m=re.search(r'\n'+re.escape(name)+r'\s+([^\n]+)',txt)
    return m.group(1).strip() if m else ''
n=0
for t,e in d.items():
    p=f'eb/{t}.txt'
    if not os.path.exists(p): continue
    txt=open(p,encoding='utf-8').read()
    x={}
    m=re.search(r'\n\s*([\d.,]+)\s*EGP\s*\n+\s*([+-]?[\d.]+)%',txt)
    if m:
        x['price']=num(m.group(1)); x['chg_pct']=float(m.group(2))
    m=re.search(r'Last updated:\s*(\d{4}-\d{2}-\d{2})',txt)
    if m: x['asof']=m.group(1)
    x['vol']=num(fld(txt,'Volume'))
    x['turnover']=num(fld(txt,'Turnover'))
    x['mcap']=num(fld(txt,'Market cap'))
    x['pe']=num(fld(txt,'P/E ratio'))
    x['hi52']=num(fld(txt,'52-week high'))
    x['lo52']=num(fld(txt,'52-week low'))
    dy=fld(txt,'Dividend yield')
    mm=re.search(r'(-?[\d.]+)%',dy) if dy else None
    x['div_yield']=float(mm.group(1)) if mm else None
    e['eb']=x
    if x.get('price'): n+=1
json.dump(d,open('dataset.json','w'),ensure_ascii=False)
print('eb price',n,'of',len(d))
print('sample',json.dumps({k:d[k]['eb'] for k in list(d)[:2]},ensure_ascii=False))
PY
cat > sasparse.py <<'PY'
import json,re,os
d=json.load(open('dataset.json'))
def num(s):
    s=str(s).strip().replace(',','')
    m=re.match(r'^(-?[\d.]+)\s*([BMK])?$',s)
    if not m: return None
    v=float(m.group(1)); u=m.group(2)
    if u=='B': v*=1e9
    elif u=='M': v*=1e6
    elif u=='K': v*=1e3
    return v
def f(txt,name):
    m=re.search(r'\|\s*'+re.escape(name)+r'\s*\|\s*([^|]+?)\s*\|',txt)
    return m.group(1).strip() if m else ''
n=0
for t,e in d.items():
    p=f'sas/{t}.txt'
    if not os.path.exists(p): continue
    txt=open(p,encoding='utf-8').read()
    x={}
    pb=f(txt,'PB Ratio'); x['pb']=num(pb) if pb and pb!='n/a' else None
    roe=f(txt,'Return on Equity (ROE)'); x['roe']=None
    if roe and roe!='n/a':
        m=re.search(r'(-?[\d.]+)%',roe); x['roe']=float(m.group(1)) if m else None
    de=f(txt,'Debt / Equity'); x['de']=num(de) if de and de!='n/a' else None
    nm=f(txt,'Profit Margin'); 
    if nm and nm!='n/a':
        m=re.search(r'(-?[\d.]+)%',nm); x['nm']=float(m.group(1)) if m else None
    ps=f(txt,'PS Ratio'); x['ps']=num(ps) if ps and ps!='n/a' else None
    m=re.search(r'return on equity[^.]*?(-?[\d.]+)%',txt)
    e['sas']=x
    if x['pb']: n+=1
json.dump(d,open('dataset.json','w'),ensure_ascii=False)
print('pb',n)
for k in ['pb','roe','de','nm','ps']:
    print(k,sum(1 for e in d.values() if e.get('sas') and e['sas'].get(k) is not None))
print(json.dumps({t:d[t]['sas'] for t in list(d)[:3]},ensure_ascii=False))


PY
cat > gen.py <<'PY'
# -*- coding: utf-8 -*-
import json, os, re, datetime

D = json.load(open('/tmp/dataset.json'))
OUT = '/downloads/egx'
os.makedirs(OUT + '/stock', exist_ok=True)
os.makedirs(OUT + '/assets', exist_ok=True)

AR_MONTHS = {1:'يناير',2:'فبراير',3:'مارس',4:'أبريل',5:'مايو',6:'يونيو',7:'يوليو',8:'أغسطس',9:'سبتمبر',10:'أكتوبر',11:'نوفمبر',12:'ديسمبر'}
def ardate(iso):
    if not iso: return None
    y,m,d = [int(x) for x in iso.split('-')]
    return f"{d} {AR_MONTHS[m]} {y}"

def parse_date(s):
    if not s: return None
    s = s.strip()
    for f in ('%b %d, %Y', '%Y-%m-%d'):
        try: return datetime.datetime.strptime(s, f).date()
        except Exception: pass
    return None

def f2(v, dec=2):
    if v is None: return '—'
    return f"{v:,.{dec}f}"

def fint(v):
    if v is None: return '—'
    return f"{v:,.0f}"

def fmoney(v):
    if v is None: return '—'
    a = abs(v)
    if a >= 1e9: return f"{v/1e9:,.2f} مليار"
    if a >= 1e6: return f"{v/1e6:,.1f} مليون"
    if a >= 1e3: return f"{v/1e3:,.0f} ألف"
    return f"{v:,.0f}"

def purpct(s):
    if not s: return None
    m = re.search(r'([\d.]+)', s.replace('٪',''))
    return float(m.group(1)) if m else None

rows = []
for t, e in D.items():
    sa, yh, eb = e.get('sa') or {}, e.get('yh') or {}, e.get('eb') or {}
    cands = []
    if sa.get('price'): cands.append((parse_date(sa.get('asof')), sa['price'], 'ستوك أناليسيس', sa.get('asof'), sa.get('chg_pct')))
    if yh.get('close'): cands.append((parse_date(yh.get('date')), yh['close'], 'ياهو فاينانس', yh.get('date'), yh.get('chg_pct')))
    if eb.get('price'): cands.append((parse_date(eb.get('asof')), eb['price'], 'إيجي إكس بوت', eb.get('asof'), eb.get('chg_pct')))
    cands = [c for c in cands if c[0]]
    cands.sort(key=lambda c: c[0], reverse=True)
    price, psrc, pdate, pchg = (None, None, None, None)
    if cands:
        _, price, psrc, pdate, pchg = cands[0]
    srcs = {}
    for d0, p0, s0, _, _ in cands:
        srcs[s0] = p0
    rows.append(dict(
        t=t, n=e['name'].strip(), sec=(e.get('sector') or '').strip() or '—',
        price=price, psrc=psrc, pdate=pdate, pchg=pchg,
        pe=(sa.get('pe') if sa.get('pe') is not None else eb.get('pe')),
        pb=(e.get('sas') or {}).get('pb'),
        dy=sa.get('div_yield'),
        mc=(sa.get('mcap') or eb.get('mcap')),
        to=None, avgto20=yh.get('avgto20'), ebto=eb.get('turnover'), ebasof=eb.get('asof'),

        vol=eb.get('vol'),
        hi52=(yh.get('hi52') if yh.get('hi52') else (eb.get('hi52') if eb.get('hi52') else sa.get('w52h'))),
        lo52=(yh.get('lo52') if yh.get('lo52') else (eb.get('lo52') if eb.get('lo52') else sa.get('w52l'))),
        m50=yh.get('ma50'), m100=yh.get('ma100'), m200=yh.get('ma200'), rsi=yh.get('rsi'),
        roe=(e.get('sas') or {}).get('roe'), nm=(e.get('sas') or {}).get('nm'), de=(e.get('sas') or {}).get('de'),
        grade=(e.get('grade') or '').strip(), pur=(e.get('pur') or '').strip(), purv=purpct(e.get('pur')),
        stmt=e.get('stmt'), series=yh.get('series') or [],
        ydate=yh.get('date'), srcs=srcs, hi52_eb=eb.get('hi52'), lo52_eb=eb.get('lo52'),
    ))

# ---- data quality flags ----
for r in rows:
    ser = r['series']
    closes = [p[1] for p in ser] if ser else []
    distinct = len(set(closes))
    yvalid = (len(closes) >= 100 and distinct >= 60)
    r['yh_valid'] = bool(yvalid)
    r['lastclose'] = closes[-1] if closes else None
    if not yvalid:
        r['m50'] = r['m100'] = r['m200'] = r['rsi'] = None
        r['series'] = []
        if r['hi52'] is None or True:
            pass
    vals = [v for v in r['srcs'].values() if v]
    r['conflict'] = bool(vals and max(vals)/min(vals) > 1.30)
    if r.get('hi52_eb'):
        r['hi52'] = r['hi52_eb']
        r['lo52'] = r['lo52_eb']

DD = None
for r in rows:
    d0 = parse_date(r.get('pdate'))
    if d0 and (DD is None or d0 > DD): DD = d0
for r in rows:
    if r['yh_valid'] and r.get('avgto20'):
        r['to'], r['tos'], r['tod'] = r['avgto20'], 'ياهو فاينانس', ardate(r.get('ydate'))
        r['tst'] = False
    elif r.get('ebto'):
        r['to'], r['tos'], r['tod'] = r['ebto'], 'إيجي إكس بوت', ardate(r.get('ebasof'))
        e0 = parse_date(r.get('ebasof'))
        r['tst'] = bool(DD and e0 and (DD - e0).days > 30)
    else:
        r['to'] = r['tos'] = r['tod'] = None; r['tst'] = False

def pct_rank(vals, v, higher_better):
    vals = [x for x in vals if x is not None]
    if v is None or len(vals) < 3: return None
    lo = min(vals); hi = max(vals)
    if hi == lo: return 0.5
    r = (v - lo) / (hi - lo)
    return r if higher_better else 1 - r

pe_vals = [r['pe'] for r in rows if r['pe'] and r['pe'] > 0 and r['pe'] < 500]
pb_vals = [r['pb'] for r in rows if r['pb'] and r['pb'] > 0]
roe_vals = [r['roe'] for r in rows if r['roe'] is not None]
nm_vals = [r['nm'] for r in rows if r['nm'] is not None]
de_vals = [r['de'] for r in rows if r['de'] is not None]
to_vals = [r['to'] for r in rows if r['to']]

for r in rows:
    comp = []
    vp = []
    if r['pe'] and 0 < r['pe'] < 500:
        q = pct_rank(pe_vals, r['pe'], False)
        if q is not None: vp.append((q, 0.6))
    if r['pb'] and r['pb'] > 0:
        q = pct_rank(pb_vals, r['pb'], False)
        if q is not None: vp.append((q, 0.4))
    if vp:
        w = sum(x[1] for x in vp)
        comp.append(('value', sum(q*wt for q, wt in vp)/w, 30, 'القيمة (مكرر الربحية ومضاعف الدفترية)'))
    qp = []
    if r['roe'] is not None:
        q = pct_rank(roe_vals, r['roe'], True)
        if q is not None: qp.append((q, 0.5))
    if r['nm'] is not None:
        q = pct_rank(nm_vals, r['nm'], True)
        if q is not None: qp.append((q, 0.3))
    if r['de'] is not None:
        q = pct_rank(de_vals, r['de'], False)
        if q is not None: qp.append((q, 0.2))
    if qp:
        w = sum(x[1] for x in qp)
        comp.append(('quality', sum(q*wt for q, wt in qp)/w, 25, 'الجودة والربحية (العائد على حقوق الملكية، هامش الربح، المديونية)'))
    tp = []
    lc = r.get('lastclose') or r['price']
    for m in ('m50', 'm100', 'm200'):
        if r[m] and lc:
            tp.append(1.0 if lc > r[m] else 0.0)
    if len(tp) >= 2:
        comp.append(('trend', sum(tp)/len(tp), 25, 'الاتجاه (السعر مقابل متوسطات 50 و100 و200 يوم)'))
    if r['to']:
        q = pct_rank(to_vals, r['to'], True)
        if q is not None: comp.append(('liq', q, 20, 'السيولة (متوسط قيمة التداول اليومية)'))
    avail = sum(c[2] for c in comp)
    raw = sum(c[1]*c[2] for c in comp)
    score = (raw/avail*100) if avail else None
    pen = 0.0
    if r['purv'] is not None:
        pen = min(20.0, r['purv']*4)
    if score is not None:
        score = max(0.0, min(100.0, score - pen))
    r['score'] = round(score, 1) if score is not None else None
    r['pen'] = round(pen, 1)
    r['comp'] = [(c[0], round(c[1]*100, 1), c[2], c[3]) for c in comp]
    r['cov'] = len(comp)

rows.sort(key=lambda r: (r['score'] is None, -(r['score'] or 0)))
json.dump(rows, open('/tmp/rows_out.json','w'), ensure_ascii=False)
print('scored', len(rows), 'with score', sum(1 for r in rows if r['score'] is not None))
print('top5', [(r['t'], r['score']) for r in rows[:5]])
PY
cat > render.py <<'PY'
# -*- coding: utf-8 -*-
"""Render /downloads/egx/index.html from rows + index.template.html."""
import json, os, re, datetime
try:
    from zoneinfo import ZoneInfo
    NOW = datetime.datetime.now(ZoneInfo('Africa/Cairo'))
except Exception:
    NOW = datetime.datetime.now()
OUT = '/downloads/egx'
AR = {1:'يناير',2:'فبراير',3:'مارس',4:'أبريل',5:'مايو',6:'يونيو',7:'يوليو',8:'أغسطس',9:'سبتمبر',10:'أكتوبر',11:'نوفمبر',12:'ديسمبر'}
def ariso(iso):
    if not iso: return None
    y,m,d = [int(x) for x in iso.split('-')]
    return f"{d} {AR[m]} {y}"
def iso_of(s):
    if not s: return None
    if re.match(r'^\d{4}-\d{2}-\d{2}$', s): return s
    for fmt in ('%b %d, %Y','%B %d, %Y'):
        try: return datetime.datetime.strptime(s.strip(), fmt).strftime('%Y-%m-%d')
        except Exception: pass
    return None

rows = json.load(open('/tmp/rows_out.json'))
payload = []
for r in rows:
    raw = r.get('series') or []
    step = max(1, len(raw)//60)
    ser = raw[::step]
    if raw and (not ser or ser[-1][0] != raw[-1][0]): ser.append(raw[-1])
    series = [[p[0][2:].replace('-',''), round(p[1],2)] for p in ser]
    srcs = ' · '.join(f'{k}: {v:,.2f}' for k, v in (r.get('srcs') or {}).items())
    pdi = iso_of(r.get('pdate'))
    payload.append(dict(
        t=r['t'], n=r['n'], s=r['sec'], p=r['price'], pd=(ariso(pdi) if pdi else r.get('pdate')), pdi=pdi,
        ps=r['psrc'], c=r['pchg'], pe=r['pe'], pb=r['pb'], dy=r['dy'], mc=r['mc'], to=r['to'],
        tos=r.get('tos'), tst=r.get('tst'), tod=r.get('tod'),
        hi=r['hi52'], lo=r['lo52'], m50=r['m50'], m100=r['m100'], m200=r['m200'], rsi=r['rsi'],
        gr=r['grade'], pur=r['pur'], sc=r['score'], cov=r['cov'], pen=r['pen'],
        comp=[[c[0], c[1], c[2], c[3]] for c in r['comp']], compKeys=[c[0] for c in r['comp']],
        roe=r.get('roe'), nm=r.get('nm'), de=r.get('de'), stmt=r.get('stmt'), yd=(ariso(r.get('ydate')) if r.get('ydate') else None),
        srcs=srcs, cf=bool(r.get('conflict')), yv=bool(r.get('yh_valid')), series=series))

dates = sorted([p['pdi'] for p in payload if p.get('pdi')])
DATADATE = ariso(dates[-1]) if dates else '—'
LAST = open('screening_date.txt', encoding='utf-8').read().strip() or '—'
SYNC = '%d %s %d:%02d %s' % (NOW.day, AR[NOW.month], (NOW.hour % 12) or 12, NOW.minute, 'ص' if NOW.hour < 12 else 'م')
tpl = open(OUT + '/index.template.html', encoding='utf-8').read()
html = (tpl.replace('__DATA__', json.dumps(payload, ensure_ascii=False, separators=(',',':')))
           .replace('__LAST__', LAST).replace('__DATADATE__', DATADATE).replace('__SYNC__', SYNC))
open(OUT + '/index.html', 'w', encoding='utf-8').write(html)
json.dump({'data_date': dates[-1] if dates else None, 'datadate': DATADATE, 'last': LAST, 'sync': SYNC},
          open('/tmp/egx_meta.json','w'), ensure_ascii=False)
print('data date', dates[-1] if dates else None)
print('dates: data %s | screening %s | sync %s | rows %d' % (DATADATE, LAST, SYNC, len(payload)))
print('bytes', len(html))
PY
cat > validate.py <<'PY'
# -*- coding: utf-8 -*-
"""Guard the freshly built index.html against the previously published build.

Exit 0 = safe to publish. Exit 1 = do not publish; leave the live page alone.
Checks: same ticker count, no lost prices, no lost Yahoo series, no stale
data date, header date present. Warnings never block.
"""
import re, json, sys

OUT = '/downloads/egx'
NEW = OUT + '/index.html'
OLD = OUT + '/index.prev.html'


def data_of(path):
    try:
        h = open(path, encoding='utf-8').read()
    except FileNotFoundError:
        return None, None
    m = re.search(r'window\.DATA=(\[.*?\]);</script>', h, re.S)
    if not m:
        return None, h
    return json.loads(m.group(1)), h


def header_date(h):
    m = re.search(r'(?:آخر إغلاق في البيانات|آخر تحديث للبيانات):\s*([^<]+)', h or '')
    return m.group(1).strip() if m else None


def pdate_key(r):
    s = (r.get('pd') or '').strip()
    m = re.match(r'^(\d{4})-(\d{2})-(\d{2})$', s)
    if m:
        return (int(m.group(1)), int(m.group(2)), int(m.group(3)))
    m = re.match(r'^([A-Za-z]{3})[a-z]* (\d{1,2}), (\d{4})$', s)
    if m:
        months = dict(Jan=1, Feb=2, Mar=3, Apr=4, May=5, Jun=6, Jul=7, Aug=8, Sep=9, Oct=10, Nov=11, Dec=12)
        mo = months.get(m.group(1)[:3].title())
        if mo:
            return (int(m.group(3)), mo, int(m.group(2)))
    return None


new, hnew = data_of(NEW)
old, hold = data_of(OLD)
fails, warns = [], []

if not new:
    print('FAIL: no window.DATA in new index.html')
    sys.exit(1)
if len(new) != 91:
    fails.append('ticker count %d != 91' % len(new))

hd = header_date(hnew)
if not hd:
    fails.append('header date missing')

priced = [r['t'] for r in new if r.get('p') is not None]
yv = [r['t'] for r in new if r.get('yv')]
if len(priced) < 85:
    fails.append('only %d tickers with a price' % len(priced))
if len(yv) < 60:
    fails.append('only %d tickers with a valid Yahoo series' % len(yv))

for r in new:
    if not (r.get('n') or '').strip() or not (r.get('t') or '').strip():
        fails.append('row without ticker/name: %r' % r.get('t'))

if old:
    old_priced = {r['t'] for r in old if r.get('p') is not None}
    lost = sorted(old_priced - set(priced))
    if lost:
        fails.append('lost price for %d ticker(s): %s' % (len(lost), ','.join(lost[:8])))

    old_yv = {r['t'] for r in old if r.get('yv')}
    lost_yv = sorted(old_yv - set(yv))
    if lost_yv:
        fails.append('lost Yahoo series for %d ticker(s): %s' % (len(lost_yv), ','.join(lost_yv[:8])))

    nd = [d for d in (pdate_key(r) for r in new) if d]
    od = [d for d in (pdate_key(r) for r in old) if d]
    if nd and od and max(nd) < max(od):
        fails.append('data date went backwards: %s -> %s' % (max(od), max(nd)))

    # day-over-day moves that no conflict flag explains
    oldp = {r['t']: r.get('p') for r in old}
    for r in new:
        p0, p1 = oldp.get(r['t']), r.get('p')
        if p0 and p1 and not r.get('cf') and abs(p1 / p0 - 1) > 0.50:
            warns.append('%s %s -> %s' % (r['t'], p0, p1))

    oc = sum(1 for r in old if r.get('cf'))
    nc = sum(1 for r in new if r.get('cf'))
    if nc > oc:
        warns.append('conflict flags %d -> %d' % (oc, nc))
else:
    warns.append('no previous build to compare against')

print('rows %d | priced %d | yahoo series %d | header «%s» | conflicts %d'
      % (len(new), len(priced), len(yv), hd, sum(1 for r in new if r.get('cf'))))
for w in warns:
    print('WARN: ' + w)
if fails:
    for f in fails:
        print('FAIL: ' + f)
    sys.exit(1)
print('VALID: safe to publish')
PY
cat > refresh.sh <<'SH'
#!/bin/bash
# EGX dashboard: rebuild from freshly fetched raw pages, then validate.
# Run in the workspace box AFTER the raw pages are extracted into this dir:
#   yh2/<T>.txt  sa2/<T>.txt  sas/<T>.txt  eb/<T>.txt   (tickers.txt = 91 codes)
# Exit 0 = /downloads/egx/index.html is fresh and safe to publish.
# Exit 1 = nothing to publish; the previous index.html is put back as it was.
set -u
B=/downloads/egx/build
OUT=/downloads/egx
cd "$B" || { echo "FAIL: build dir missing"; exit 1; }

fail() { echo "FAIL: $1"; cp -f "$OUT/index.prev.html" "$OUT/index.html" 2>/dev/null; exit 1; }

N=$(grep -c . tickers.txt)
for d in yh2 sa2 sas eb; do
  c=$(ls "$d" 2>/dev/null | wc -l)
  [ "$c" -ge 88 ] || fail "raw pages in $d/ = $c of $N"
done
grep -l 'fetch failed' yh2/*.txt 2>/dev/null | head -5

cp -f "$OUT/index.html" "$OUT/index.prev.html" 2>/dev/null
cp -f dataset.json /tmp/dataset.prev.json 2>/dev/null

python3 build.py     > /tmp/step1.txt 2>&1 || { cat /tmp/step1.txt; fail "build.py"; }
python3 ebparse.py   > /tmp/step2.txt 2>&1 || { cat /tmp/step2.txt; fail "ebparse.py"; }
python3 sasparse.py  > /tmp/step3.txt 2>&1 || { cat /tmp/step3.txt; fail "sasparse.py"; }
cp -f dataset.json /tmp/dataset.json  || fail "dataset copy"
python3 gen.py       > /tmp/step4.txt 2>&1 || { cat /tmp/step4.txt; fail "gen.py"; }
python3 render.py    > /tmp/step5.txt 2>&1 || { cat /tmp/step5.txt; fail "render.py"; }

head -2 /tmp/step1.txt
grep '^eb price' /tmp/step2.txt
grep '^data date' /tmp/step5.txt
grep '^dates:' /tmp/step5.txt
python3 validate.py || fail "validate.py"
echo "BUILD OK"
SH
cat > mk2.py <<'PY'
# -*- coding: utf-8 -*-
# يبني داشبورد الأسهم المحلي (تاب «داشبورد الأسهم» جوه التطبيق)
# البيانات: مراكز البروكر 9 ديسمبر 2026 + تحليل من إغلاق 8 ديسمبر في داشبورد EGX
import json

h = open('/downloads/egx/index.html', encoding='utf-8').read()
i = h.index('window.DATA=') + 12
d = 0
for j in range(i, len(h)):
    if h[j] == '[':
        d += 1
    elif h[j] == ']':
        d -= 1
        if d == 0:
            break
D = {r['t']: r for r in json.loads(h[i:j + 1])}

_pds = [r.get('pdi') for r in D.values() if r.get('pdi')]
AD_AR = '\u0669 \u062f\u064a\u0633\u0645\u0628\u0631 \u0662\u0660\u0662\u0666'
if _pds:
    import datetime as _dt
    _m = {1:'يناير',2:'فبراير',3:'مارس',4:'أبريل',5:'مايو',6:'يونيو',7:'يوليو',8:'أغسطس',9:'سبتمبر',10:'أكتوبر',11:'نوفمبر',12:'ديسمبر'}
    _d = _dt.date.fromisoformat(max(_pds))
    _tr = str.maketrans('0123456789','٠١٢٣٤٥٦٧٨٩')
    AD_AR = '%s %s %s' % (str(_d.day).translate(_tr), _m[_d.month], str(_d.year).translate(_tr))
print('analysis date', AD_AR)

import os as _os, sys as _sys
POSF = _os.path.join(_os.path.dirname(_os.path.abspath(__file__)), 'positions.local.json')
if not _os.path.exists(POSF):
    _sys.exit('missing %s — the broker positions live only on this machine, never in the repo' % POSF)
_pos = json.load(open(POSF, encoding='utf-8'))
P = [(x['t'], x['units'], x['avg'], x['cost'], x['market'], x['pl'], x['last']) for x in _pos]

for t, u, a, pv, mv, pl, lp in P:
    assert abs(u * a - pv) < 0.6 and abs(u * lp - mv) < 0.6 and abs(mv - pv - pl) < 0.02, t
tp = sum(p[3] for p in P)
tm = sum(p[4] for p in P)
tl = sum(p[5] for p in P)

f = lambda v, d=2: format(v, ",.%df" % d)
b = lambda s: '<bdi dir="ltr">%s</bdi>' % s
AR = str.maketrans('0123456789', '٠١٢٣٤٥٦٧٨٩')


def kv(l, v, c=""):
    return '<div class="kv"><span>%s</span><b class="%s">%s</b></div>' % (l, c, v)


rows = sorted(P, key=lambda p: -p[4])
items = []
for t, u, a, pv, mv, pl, lp in rows:
    r = D[t]
    yd = r['yd'].translate(AR)
    avgs = []
    for k, n in (('m50', '٥٠'), ('m100', '١٠٠'), ('m200', '٢٠٠')):
        m = r[k]
        avgs.append("المتوسط %s يوم: %s، السعر %s" % (n, b(f(m)), "فوقه" if lp > m else "تحته"))
    rs = r['rsi']
    z = "تشبّع شراء (فوق ٧٠)" if rs >= 70 else "تشبّع بيع (تحت ٣٠)" if rs <= 30 else "محايد (٣٠–٧٠)"
    pos = (lp - r['lo']) / (r['hi'] - r['lo']) * 100
    tech_html = ('<h3>مستويات فنية <small>(من إغلاق %s)</small></h3><ul>%s'
                 '<li>مؤشر القوة النسبية RSI(14) = %s، %s</li>'
                 '<li>أعلى ٥٢ أسبوع %s، أدنى %s، السعر في %s من النطاق</li></ul>'
                 ) % (yd, "".join("<li>%s</li>" % x for x in avgs), b(f(rs, 1)), z,
                      b(f(r['hi'])), b(f(r['lo'])), b(f(pos, 0) + '%'))
    fund_rows = [("مكرر الربحية", b(f(r['pe'], 1))),
                 ("مضاعف الدفترية", b(f(r['pb'], 2))),
                 ("العائد على حقوق الملكية", b(f(r['roe'], 1) + '%')),
                 ("هامش الربح", b(f(r['nm'], 1) + '%')),
                 ("الدين/حقوق الملكية", b(f(r['de'], 2))),
                 ("عائد التوزيعات", b(f(r['dy'], 2) + '%'))]
    fund_html = ('<h3>نظرة أساسية مختصرة</h3>' + "".join(kv(l, v) for l, v in fund_rows) +
                 '<p class="m">القطاع: %s · تصنيف كاشف: %s (تطهير %s) · آخر قوائم: %s · '
                 'تقييم اللوحة %s من ١٠٠</p>'
                 % (r['s'], r['gr'], b(r['pur'] + '%'), r['stmt'].translate(AR), b(f(r['sc'], 1))))
    note = ""
    if t == "ARCC":
        note = ('<p class="n">ملحوظة: العائد على حقوق الملكية ٧٩٫٦٪ مرتفع جدًا عن المعتاد، وعائد التوزيعات '
                'مطابق لمضاعف الدفترية (٤٫٤٦)، فراجع الرقمين من المصدر قبل الاعتماد عليهما.</p>')
    if t == "ETRS":
        note = ('<p class="n">ملحوظة: السهم عليه عرض استحواذ إلزامي من AGL، آخر موعد ٢١ ديسمبر ٢٠٢٦، '
                'والسعر لسه ما اتعلنش.</p>')
    if t == "INFI":
        note = '<p class="n">ملحوظة: مكرر الربحية ٥٠٫٥ أعلى بكتير من باقي الخمسة.</p>'
    items.append({'t': t, 'n': r['n'], 'u': u, 'avg': a, 'pv': pv, 'last': lp, 'sym': t,
                  'tech': tech_html, 'fund': fund_html, 'note': note})

DATA_JS = json.dumps(items, ensure_ascii=False)

html = '''<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="robots" content="noindex"><title>داشبورد الأسهم</title><style>
:root{--bg:#0b0f14;--card:#131a22;--line:#233040;--txt:#e8eef5;--mut:#8a9aab;--up:#3ddc97;--dn:#ff6b6b;--acc:#2dd4bf}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--txt);font:15px/1.7 system-ui,"Noto Naskh Arabic",sans-serif;
     padding:14px 14px 28px;max-width:640px;margin-inline:auto}
h1{font-size:20px;margin:2px 0 2px}h2{font-size:17px;margin:0}
h3{font-size:14px;color:var(--acc);margin:14px 0 4px}h3 small{color:var(--mut);font-weight:400;font-size:12.5px}
.btn{background:#0f766e;color:#fff;border-radius:12px;padding:10px 14px;font:600 14px system-ui;
     text-decoration:none;min-height:44px;display:inline-flex;align-items:center;justify-content:center}
.btn.ghost{background:#1b2734;color:var(--txt)}
.btn.grow{flex:1}
.btns{display:flex;gap:8px;margin:10px 0 6px}
.sub{color:var(--mut);font-size:13px;margin:0 0 4px}
.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:12px 14px;margin:12px 0}
.hd{display:flex;justify-content:space-between;align-items:center;margin-bottom:2px;gap:8px}
.w{background:#0e2a2a;color:var(--acc);border-radius:10px;padding:2px 10px;font-weight:700;white-space:nowrap}
.nm{color:var(--mut);font-size:13px;margin:0 0 8px}
.kv{display:flex;justify-content:space-between;padding:5px 0;border-bottom:1px solid var(--line)}
.kv span{color:var(--mut)}.kv b{font-weight:600}
.up{color:var(--up)}.dn{color:var(--dn)}
ul{margin:4px 0;padding-inline-start:20px}p{margin:6px 0}
.m{color:var(--mut);font-size:13px}
.n{background:#2a2410;border:1px solid #5a4a14;border-radius:10px;padding:6px 10px;font-size:13px}
.note{color:var(--mut);font-size:12.5px}
.tot{background:#0f1c26}
.chip{display:inline-block;background:#101b26;border:1px solid var(--line);border-radius:999px;
      padding:3px 12px;font-size:12.5px;color:var(--mut);margin:2px 0 4px}
</style></head><body>
<h1>داشبورد الأسهم</h1>
<p class="sub">مراكزي الستة بالنسب والتحليل — البيانات محفوظة على جهازك جوه التطبيق، مش منشورة على أي لينك.
معلومات مش توصيات.</p>
<div class="btns">
<a class="btn grow" href="https://ahmed-mahalli.github.io/egx/">افتح داشبورد السوق</a>
<a class="btn ghost" href="#" onclick="if(history.length>1){history.back();return false}">رجوع</a>
</div>
<div id="pdate" class="chip">آخر أسعار: ٩ ديسمبر ٢٠٢٦ (شاشة البروكر)</div>
<section class="card tot" id="tot"></section>
<div id="cards"></div>
<a class="btn" style="width:100%;margin-top:6px"
   href="https://ahmed-mahalli.github.io/egx/">افتح داشبورد السوق (٩١ سهم + الأخبار)</a>
<p class="note">الوزن = القيمة السوقية للسهم ÷ إجمالي القيمة السوقية. الوحدات ومتوسط السعر والقيمة الشرائية
منقولة من شاشة «موقفك» في تطبيق البروكر (٩ ديسمبر ٢٠٢٦، ٢:١٩–٢:٢٠ م). المستويات الفنية والأساسيات من
إغلاق '+AD_AR+' في داشبورد الأسهم. المستويات الفنية بيانات وصفية (متوسطات ونطاق ٥٢ أسبوع) ومش أهداف
ولا وقف خسارة. «نظرة أساسية» أرقام من المصادر المذكورة في المنهجية، ومش حكم على السهم.</p>
<script>
var H = __DATA__;
var TP = __TP__, LASTDATE = '2026-12-09';
var f = function(v,d){d=(d==null?2:d);return Number(v).toLocaleString('en-US',{minimumFractionDigits:d,maximumFractionDigits:d});};
var sg = function(v){return (v>0?'+':v<0?'−':'')+f(Math.abs(v));};
var cl = function(v){return v>0?'up':v<0?'dn':'';};
var bd = function(s){return '<bdi dir="ltr">'+s+'</bdi>';};
var kv = function(l,v,c){return '<div class="kv"><span>'+l+'</span><b class="'+(c||'')+'">'+v+'</b></div>';};
function render(){
  var TM = 0;
  H.forEach(function(h){ TM += h.u*h.last; });
  var TL = TM - TP;
  document.getElementById('tot').innerHTML = '<h2>الإجمالي</h2>'+
    kv('القيمة الشرائية',bd(f(TP)))+kv('القيمة السوقية',bd(f(TM)))+
    kv('الربح/الخسارة',bd(sg(TL)+' ('+sg(TL/TP*100)+'%)'),cl(TL));
  var out = '';
  H.slice().sort(function(a,b){return b.u*b.last - a.u*a.last;}).forEach(function(h){
    var mv = h.u*h.last, pl = mv - h.pv, w = mv/TM*100;
    out += '<section class="card"><div class="hd"><h2>'+h.t+'</h2>'+
           '<span class="w">'+bd(f(w,1)+'%')+'</span></div>'+
           '<p class="nm">'+h.n+'</p>'+
           kv('الوحدات',bd(f(h.u,0)))+kv('متوسط السعر',bd(f(h.avg,5)))+
           kv('آخر سعر',bd(f(h.last)))+kv('القيمة الشرائية',bd(f(h.pv)))+
           kv('القيمة السوقية',bd(f(mv)))+
           kv('الربح/الخسارة',bd(sg(pl)+' ('+sg(pl/h.pv*100)+'%)'),cl(pl))+
           h.tech + h.fund + h.note + '</section>';
  });
  document.getElementById('cards').innerHTML = out;
}
render();
fetch('https://ahmed-mahalli.github.io/mahalli/hub/prices.json',{cache:'no-store'})
 .then(function(r){return r.json();})
 .then(function(j){
   if(!j || !j.stocks) return;
   var used = 0;
   H.forEach(function(h){
     var v = j.stocks[h.sym];
     if(v!=null && isFinite(v) && Number(v)>0){ h.last = Number(v); used++; }
   });
   if(!used) return;
   document.getElementById('pdate').textContent = 'الأسعار: إغلاق '+(j.updated||LASTDATE)+' · '+used+' من ٦';
   render();
 })
 .catch(function(){});
</script></body></html>'''
html = html.replace('__DATA__', DATA_JS).replace('__TP__', repr(round(tp, 2)))
open('/downloads/egx-private/dashboard.html', 'w', encoding='utf-8').write(html)
print('bytes', len(html.encode('utf-8')), 'items', len(items))
PY
cat > _mktemplate.py <<'PY'
import re
h = open('/downloads/egx/index.html', encoding='utf-8').read()
i = h.index('window.DATA=') + len('window.DATA=')
depth = 0
for pos in range(i, len(h)):
    if h[pos] == '[':
        depth += 1
    elif h[pos] == ']':
        depth -= 1
        if depth == 0:
            end = pos + 1
            break
h = h[:i] + '__DATA__' + h[end:]
h = re.sub(r"var LAST = '[^']*';", "var LAST = '__LAST__';", h)
h = re.sub(r"DATADATE = '[^']*'", "DATADATE = '__DATADATE__'", h)
h = re.sub(r'آخر إغلاق في البيانات: [^<]+', 'آخر إغلاق في البيانات: __DATADATE__', h, count=1)
h = re.sub(r'آخر مزامنة: [^<]+', 'آخر مزامنة: __SYNC__', h, count=1)
open('/downloads/egx/index.template.html', 'w', encoding='utf-8').write(h)
print('template ok', {p: h.count(p) for p in ('__DATA__','__LAST__','__DATADATE__','__SYNC__')})
PY
python3 _mktemplate.py || exit 1

cat > _mkmeta.py <<'PY'
import json, re
h = open('/downloads/egx/index.html', encoding='utf-8').read()
i = h.index('window.DATA=') + len('window.DATA=')
depth = 0
for pos in range(i, len(h)):
    if h[pos] == '[':
        depth += 1
    elif h[pos] == ']':
        depth -= 1
        if depth == 0:
            end = pos + 1
            break
data = json.loads(h[i:end])
comp = [{'ticker': r['t'], 'name': r['n'], 'sector': r['s'], 'grade': r['gr'], 'pur': r['pur'], 'stmt': r['stmt']} for r in data]
json.dump(comp, open('compliant91.json', 'w'), ensure_ascii=False)
open('tickers.txt', 'w').write('\n'.join(r['t'] for r in data) + '\n')
if not re.search(r'\S', open('screening_date.txt').read() if __import__('os').path.exists('screening_date.txt') else ''):
    open('screening_date.txt', 'w', encoding='utf-8').write('7 ديسمبر 2026\n')
print('meta ok', len(comp), 'tickers')
PY
python3 _mkmeta.py || exit 1
[ -f screening_date.txt ] || echo '7 ديسمبر 2026' > screening_date.txt

echo "pipeline written to $B"
ls -1 build.py ebparse.py sasparse.py gen.py render.py validate.py refresh.sh mk2.py tickers.txt compliant91.json screening_date.txt 2>/dev/null
if [ "${1:-}" = "--build" ]; then
  bash refresh.sh
fi
