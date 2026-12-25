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
# Set EGX_DIR to build somewhere else (default /downloads/egx).
#
# Raw pages expected in build/{yh2,sa2,sas,eb}/<TICKER>.txt (fetch.sh pulls them
# from the tools box). Nothing here contains personal data.
# ============================================================================
set -u
EGX=${EGX_DIR:-/downloads/egx}
B=$EGX/build
OUT=$EGX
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
    # technical levels as stockanalysis computes them, stamped with that page's own close
    ma50=f(txt,'50-Day Moving Average'); x['ma50']=num(ma50) if ma50 and ma50!='n/a' else None
    ma200=f(txt,'200-Day Moving Average'); x['ma200']=num(ma200) if ma200 and ma200!='n/a' else None
    rsi=f(txt,'Relative Strength Index (RSI)'); x['rsi']=num(rsi) if rsi and rsi!='n/a' else None
    m=re.search(r'At close:\s*([A-Za-z]{3} \d{1,2}, \d{4})', txt)
    x['asof']=m.group(1) if m else None
    m=re.search(r'([\d,]+\.\d+)\s+[-+]?[\d.]+\s*\([-+]?[\d.]+%\)\s*At close', txt)
    x['price']=num(m.group(1)) if m else None
    m=re.search(r'return on equity[^.]*?(-?[\d.]+)%',txt)
    e['sas']=x
    if x['pb']: n+=1
json.dump(d,open('dataset.json','w'),ensure_ascii=False)
print('pb',n)
for k in ['pb','roe','de','nm','ps']:
    print(k,sum(1 for e in d.values() if e.get('sas') and e['sas'].get(k) is not None))
print(json.dumps({t:d[t].get('sas') for t in list(d)[:3]},ensure_ascii=False))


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

# Official Arabic names and sectors (Main, 19 Dec). Kasheif ships spelling errors,
# so this fixed map wins over whatever it sends; unmapped entries pass through as-is.
NF = {}
try:
    NF = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'names_fix.json'), encoding='utf-8'))
except Exception:
    NF = {}
NAME_FIX = NF.get('names') or {}
SECTOR_FIX = NF.get('sectors') or {}

rows = []
SERIES_LOST = set()
try:
    for _ln in open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'series_lost.txt'), encoding='utf-8'):
        _p = _ln.split()
        if _p and not _p[0].startswith('#'):
            SERIES_LOST.add(_p[0])
except Exception:
    SERIES_LOST = set()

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
        t=t, n=NAME_FIX.get(t, e['name']).strip(), sec=SECTOR_FIX.get((e.get('sector') or '').strip(), (e.get('sector') or '').strip()) or '—',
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
    # Main (17 Dec): a row whose Yahoo series is gone stays visible and priced from the
    # other sources, but it is not scored or ranked on half the indicators.
    # only a stock with no Yahoo data at all is flagged (17 Dec: Yahoo dropped 15 symbols);
    # a short-but-real series keeps its normal scoring, as before.
    # Main (18 Dec): if Yahoo's series does not reach the price date, take the levels from
    # stockanalysis, but only when that page's own close date equals the price date.
    _pd = parse_date(r.get('pdate'))
    _pd = _pd.strftime('%Y-%m-%d') if _pd else None
    _ser_last = None
    if r['series']:
        _z = r['series'][-1][0]
        _ser_last = '20%s-%s-%s' % (_z[0:2], _z[2:4], _z[4:6])
    _e = D.get(r['t']) or {}
    _sas = _e.get('sas') or {}
    _sas_d = parse_date(_sas.get('asof'))
    _sas_d = _sas_d.strftime('%Y-%m-%d') if _sas_d else None
    r['isrc'] = 'yahoo' if (_ser_last and _pd and _ser_last == _pd) else None
    r['idate'] = _ser_last if r['isrc'] == 'yahoo' else None
    if r['isrc'] is None and _pd and _sas_d == _pd and _sas.get('rsi') is not None:
        r['m50'] = _sas.get('ma50')
        r['m200'] = _sas.get('ma200')
        r['m100'] = None
        r['rsi'] = _sas.get('rsi')
        r['series'] = []
        r['isrc'] = 'sa'
        r['idate'] = _sas_d
    r['noser'] = bool(not r.get('ydate') and not r.get('series') and r['isrc'] != 'sa')
    if r['t'] in SERIES_LOST:
        r['m50'] = r['m100'] = r['m200'] = r['rsi'] = None
        r['series'] = []
        r['isrc'] = None
        r['idate'] = None
        r['noser'] = True
    r['lastclose'] = closes[-1] if closes else None
    if not yvalid and r['isrc'] != 'sa':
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
    if r.get('noser'):
        score = None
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
        srcs=srcs, cf=bool(r.get('conflict')), yv=bool(r.get('yh_valid')), series=series,
        ns=bool(r.get('noser')), isrc=r.get('isrc'), idate=r.get('idate')))

dates = sorted([p['pdi'] for p in payload if p.get('pdi')])
DATADATE = ariso(dates[-1]) if dates else '—'
LAST = open('screening_date.txt', encoding='utf-8').read().strip() or '—'
SYNC = '%d %s %d:%02d %s' % (NOW.day, AR[NOW.month], (NOW.hour % 12) or 12, NOW.minute, 'ص' if NOW.hour < 12 else 'م')
tpl = open(OUT + '/index.template.html', encoding='utf-8').read()
NNS = sum(1 for p in payload if p.get('ns'))
NFB = sum(1 for p in payload if p.get('isrc') == 'sa')
_parts = []
if NFB:
    _parts.append('مؤشرات %d سهم من ستوك أناليسيس على نفس إغلاق البيانات (سلسلة ياهو اليوم مش واصلة) — بدون متوسط ١٠٠ يوم' % NFB)
if NNS:
    _parts.append('%d سهم بدون مؤشرات خالص' % NNS)
YHNOTE = (' · '.join(_parts)) if _parts else ''
html = (tpl.replace('__DATA__', json.dumps(payload, ensure_ascii=False, separators=(',',':')))
           .replace('__LAST__', LAST).replace('__DATADATE__', DATADATE).replace('__SYNC__', SYNC)
           .replace('__YHNOTE__', YHNOTE))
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
    ns_new = {r['t'] for r in new if r.get('ns')}
    lost_yv = sorted(t for t in (old_yv - set(yv)) if t not in ns_new)
    # Main (18 Dec): technical levels on an older close than the data date are worse than none.
    bad_tech = []
    for r in new:
        if r.get('rsi') is None and r.get('m50') is None:
            continue
        if r.get('isrc') == 'sa':
            # levels from stockanalysis, stamped with the same close as the price
            if r.get('idate') and r.get('pdi') and r['idate'] != r['pdi']:
                bad_tech.append((r['t'], 'fallback-date-mismatch'))
            continue
        ser = r.get('series') or []
        last = ser[-1][0] if ser else None
        if not last:
            bad_tech.append((r['t'], None))
        else:
            iso = '20%s-%s-%s' % (last[0:2], last[2:4], last[4:6])
            if r.get('pdi') and iso != r['pdi']:
                bad_tech.append((r['t'], iso))
    if bad_tech:
        fails.append('technical levels older than the price date for %d ticker(s): %s' % (len(bad_tech), bad_tech[:6]))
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
EGX=${EGX_DIR:-/downloads/egx}
B=$EGX/build
OUT=$EGX
cd "$B" || { echo "FAIL: build dir missing"; exit 1; }

fail() { echo "FAIL: $1"; cp -f "$OUT/index.prev.html" "$OUT/index.html" 2>/dev/null; exit 1; }

N=$(grep -c . tickers.txt)
for d in yh2 sa2 sas eb; do
  c=$(ls "$d" 2>/dev/null | wc -l)
  min=70
  [ "$d" = "eb" ] && min=88
  [ "$c" -ge "$min" ] || fail "raw pages in $d/ = $c of $N"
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
python3 mk_lastclose.py || echo "WARN: last-close.json not written"
python3 mk_levels.py || echo "WARN: levels.json not written"
SH
[ -f series_lost.txt ] || cat > series_lost.txt <<'EOF'
# Tickers whose Yahoo series disappeared (Main, 21 Dec). Format: TICKER date-noted
GTWL 2026-12-21
EOF

cat > mkpos.py <<'MKPOS'
# -*- coding: utf-8 -*-
"""Private portfolio snapshot: basis from positions.basis.json (never in the repo)."""
import json
import os

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
BASIS = os.path.join(BASE_DIR, 'positions.basis.json')
PAGE = '/downloads/egx/index.html'
OUT = os.path.join(BASE_DIR, 'positions.local.json')

if not os.path.exists(BASIS):
    raise SystemExit('missing %s - the holdings basis is private and never in the repo' % BASIS)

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
MKPOS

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
    _iso = None
    if r.get('isrc') == 'sa' and r.get('idate'):
        _iso = r['idate']
    else:
        _s = r.get('series') or []
        if _s:
            _x = _s[-1][0]
            _iso = '20%s-%s-%s' % (_x[0:2], _x[2:4], _x[4:6])
    if _iso:
        _d2 = _dt.date.fromisoformat(_iso)
        yd = '%s %s %s' % (str(_d2.day).translate(_tr), _m[_d2.month], str(_d2.year).translate(_tr))
    else:
        yd = r['yd'].translate(AR)
    avgs = []
    for k, n in (('m50', '٥٠'), ('m100', '١٠٠'), ('m200', '٢٠٠')):
        m = r.get(k)
        if m is None:
            avgs.append("المتوسط %s يوم: — (مش متاح)" % n)
            continue
        avgs.append("المتوسط %s يوم: %s، السعر %s" % (n, b(f(m)), "فوقه" if lp > m else "تحته"))
    rs = r['rsi']
    z = "تشبّع شراء (فوق ٧٠)" if rs >= 70 else "تشبّع بيع (تحت ٣٠)" if rs <= 30 else "محايد (٣٠–٧٠)"
    pos = (lp - r['lo']) / (r['hi'] - r['lo']) * 100
    _stale = bool(_iso and _pds and _iso != max(_pds))
    _ydb = ('<b style="color:#e3b44b">%s</b> \u2014 أقدم من إغلاق البيانات' % yd) if _stale else yd
    tech_html = ('<h3>مستويات فنية <small>(من إغلاق %s)</small></h3><ul>%s'
                 '<li>مؤشر القوة النسبية RSI(14) = %s، %s</li>'
                 '<li>أعلى ٥٢ أسبوع %s، أدنى %s، السعر في %s من النطاق</li></ul>'
                 ) % (_ydb, "".join("<li>%s</li>" % x for x in avgs), b(f(rs, 1)), z,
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
# ---- ملخص المحفظة في أول الشاشة (خاص بأحمد، مش بينشر على أي لينك) ----
_prevs = [x.get('prev') for x in _pos]
_day_html = ''
if all(isinstance(p, (int, float)) and p and p > 0 for p in _prevs):
    _day = sum(x['units'] * (x['last'] - x['prev']) for x in _pos)
    _pv = tm - _day
    _pct = (_day / _pv * 100) if _pv else 0
    _col = '#ff6b6b' if _day < 0 else '#3ddc97'
    _day_html = ('<div style="font-size:12px;color:#8d9aa8">حركة اليوم</div>'
                 '<div style="font-size:15px;font-weight:700;color:%s;margin:2px 0 14px">%s جنيه · %s%%</div>'
                 % (_col, b(f(_day)), ('%+.2f' % _pct)))
_egal = D.get('EGAL', {}).get('p')
_egal_txt = b(f(_egal)) if _egal else '—'
_sum = ('<section class="card" id="sum" style="padding:14px">'
        '<div style="font-size:12px;color:#8d9aa8;margin-bottom:12px">ملخص المحفظة — %s</div>'
        '<div style="font-size:12px;color:#8d9aa8">قيمة المحفظة</div>'
        '<div style="font-size:21px;font-weight:700;color:#e8eef5;margin:2px 0 12px">%s جنيه</div>'
        '%s'
        '<div style="border-top:1px solid #233040;padding-top:11px;margin-bottom:12px">'
        '<div style="font-size:12.5px;color:#8d9aa8;margin-bottom:3px">خطة ٤٠/٣٠/٣٠ — خروج الألومنيوم</div>'
        '<div style="font-size:12.5px;font-weight:700;color:#3ddc97;margin-bottom:5px">منفّذة ١٠٠٪ — مفيش مركز ألومنيوم مفتوح</div>'
        '<div style="font-size:11.5px;color:#8d9aa8;line-height:1.9">٤٠٪ فورًا · ٣٠٪ ارتداد ٣٠٥–٣١٥<br>٣٠٪ حماية تحت ٢٨٥</div></div>'
        '<div style="font-size:12.5px;color:#8d9aa8;margin-bottom:3px">متابعة سعر الألومنيوم</div>'
        '<div style="font-size:12px;color:#e8eef5;line-height:1.8">EGAL %s — تحت مستوى الحماية ٢٨٥ اللي كان في الخطة. '
        'مادام مفيش مركز مفتوح، دي متابعة سعرية مش تنبيه بيع: مفيش حاجة تتنفّذ.</div>'
        '</section>') % (AD_AR, b(f(tm)), _day_html, _egal_txt)
html = html.replace('<section class="card tot" id="tot"></section>', _sum + '<section class="card tot" id="tot"></section>', 1)
html = html.replace('__DATA__', DATA_JS).replace('__TP__', repr(round(tp, 2)))

# ---- guard (Main, 18 Dec): the technical levels must be on the same close as the page ----
_mis = []
for _t, _r in D.items():
    _s = _r.get('series') or []
    _last = _s[-1][0] if _s else None
    if _r.get('rsi') is not None and _last:
        _iso = '20%s-%s-%s' % (_last[0:2], _last[2:4], _last[4:6])
        if _pds and _iso != max(_pds):
            _mis.append((_t, _iso))
if _mis:
    print('WARN: technical levels are older than the data close for %d stock(s): %s' % (len(_mis), _mis[:8]))
    _posset = set(x[0] for x in P)
    _mis = [x for x in _mis if x[0] in _posset]
if _mis:
    _names = '\u060c '.join('%s (%s)' % (t, iso[8:10] + '/' + iso[5:7].lstrip('0')) for t, iso in _mis[:8])
    html = ('<div style="background:#1d2635;border:1px solid #3b4a63;color:#dfe7f3;padding:10px 14px;font:600 13px system-ui;border-radius:10px;margin:10px 0">'
            'المستويات الفنية لبعض الأسهم محسوبة على إغلاق أقدم من إغلاق البيانات \u2014 التاريخ مكتوب جنب كل سهم: %s</div>' % _names) + html

open('/downloads/egx-private/dashboard.html', 'w', encoding='utf-8').write(html)
print('bytes', len(html.encode('utf-8')), 'items', len(items))
PY
cat > mk_levels.py <<'PY'
# -*- coding: utf-8 -*-
"""Write /downloads/egx/levels.json — public market data for the Door app.

Prices and technical levels for every stock on the page. Never contains units,
cost, P/L or anything that points at a particular portfolio.

Rule (Main, 18 Dec): if a stock's price date and its indicator date disagree,
the stock is left out of "items" and named in "skipped" instead.
"""
import json
import sys

OUT = "/downloads/egx"
PAGE = OUT + "/index.html"


def payload():
    h = open(PAGE, encoding="utf-8").read()
    i = h.index("window.DATA=") + len("window.DATA=")
    depth = 0
    for j in range(i, len(h)):
        if h[j] == "[":
            depth += 1
        elif h[j] == "]":
            depth -= 1
            if depth == 0:
                break
    return json.loads(h[i:j + 1])


def series_last(row):
    ser = row.get("series") or []
    if not ser:
        return None
    s = ser[-1][0]
    return "20%s-%s-%s" % (s[0:2], s[2:4], s[4:6])


def main():
    rows = payload()
    dates = sorted(r["pdi"] for r in rows if r.get("pdi"))
    if not dates:
        sys.exit("no price dates in the page — refusing to write levels.json")
    updated = dates[-1]

    items, skipped = {}, []
    for r in sorted(rows, key=lambda x: x["t"]):
        t = r["t"]
        if r.get("p") is None:
            skipped.append({"t": t, "why": "مفيش سعر", "code": "no-price"})
            continue
        has_ind = any(r.get(k) is not None for k in ("m50", "m100", "m200", "rsi"))
        if not has_ind:
            skipped.append({"t": t, "why": "مفيش مؤشرات", "code": "no-indicators"})
            continue
        last = series_last(r)
        if r.get("isrc") == "sa":
            last = r.get("idate")
        if not last or (r.get("pdi") and last != r["pdi"]):
            skipped.append({"t": t, "why": "تاريخ المؤشر مختلف", "code": "indicator-date-mismatch", "price_date": r.get("pdi"), "levels_date": last})
            continue
        items[t] = {
            "src": r.get("isrc") or "yahoo",
            "p": r["p"],
            "pd": r.get("pdi"),
            "m50": r.get("m50"),
            "m100": r.get("m100"),
            "m200": r.get("m200"),
            "rsi": r.get("rsi"),
            "hi": r.get("hi"),
            "lo": r.get("lo"),
        }

    doc = {
        "updated": updated,
        "source": "EGX close + Yahoo daily series",
        "count": len(items),
        "items": items,
        "skipped": skipped,
    }
    text = json.dumps(doc, ensure_ascii=False, separators=(",", ":"))
    open(OUT + "/levels.json", "w", encoding="utf-8").write(text + "\n")
    print("levels.json", len(text) + 1, "bytes |", len(items), "items |", len(skipped), "skipped")
    for s in skipped:
        print("  skipped", s["t"], s["why"])


main()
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

SPAN_STALE = '<span class=b-m style=font-size:10px>سعر قديم</span>'
SPAN_NOSER = '<span class=b-m style=font-size:10px>مؤشرات غير متاحة — مش داخلة في الترتيب</span>'

# 1) stale-price badge next to the price date
OLD_CARD = "+'<div class=\"d\">إغلاق '+esc(r.pd||'—')+' · '+esc(r.ps||'—')+'</div></div>'"
if OLD_CARD in h and 'r.ns?' not in h:
    NEW_CARD = ("+'<div class=\"d\">إغلاق '+esc(r.pd||'—')"
                "+(r.pd&&r.pd!=DATADATE?' " + SPAN_STALE + "':'')"
                "+(r.ns?' " + SPAN_NOSER + "':'')"
                "+' · '+esc(r.ps||'—')+'</div></div>'")
    h = h.replace(OLD_CARD, NEW_CARD, 1)
print('card badges', 'ok' if 'r.ns?' in h and 'سعر قديم' in h else 'MISSING')

# 2) header note under the stamp, rebuilt fresh on every build
h = re.sub(r'<span[^>]*id="yhnote"[^>]*>.*?</span>', '', h, flags=re.S)
if '__SYNC__' in h:
    h = h.replace('__SYNC__</span>',
                  '__SYNC__</span><span class="ssync" id="yhnote" style="display:block">__YHNOTE__</span>', 1)
print('header note', 'ok' if 'yhnote' in h else 'MISSING')


# 3) list row: same badge in the compact card, next to the price
OLD_ROW = "        + '<div>السعر <b class=\"'+c+'\">'+(r.p==null?'\u2014':f2(r.p))+'</b></div>'"
if OLD_ROW in h and 'r.pd&&r.pd!=DATADATE' not in h:
    NEW_ROW = (OLD_ROW + "\n"
               "        + (r.ns?'<div><span class=b-m style=font-size:10px>مؤشرات غير متاحة \u2014 مش داخلة في الترتيب</span></div>':'')\n"
               "        + (r.pd&&r.pd!=DATADATE?'<div class=m-d>'+esc(r.pd)+'</div>':'')")
    h = h.replace(OLD_ROW, NEW_ROW, 1)
print('list badge', 'ok' if 'r.ns?\'<div>' in h else 'MISSING')


# 4) fallback badge + the 100-day gap note (Main, 18 Dec)
SPAN_NOSER = '<span class=b-m style=font-size:10px>مؤشرات غير متاحة — مش داخلة في الترتيب</span>'
SPAN_FB = '<span class=b-m style=font-size:10px>مؤشرات من مصدر بديل — بدون ١٠٠ يوم، مش داخلة في الترتيب</span>'
OLD_A = "+(r.ns?' " + SPAN_NOSER + "':'')"
NEW_A = "+(r.ns?' " + SPAN_NOSER + "':(r.isrc==='sa'?' " + SPAN_FB + "':''))"
if OLD_A in h:
    h = h.replace(OLD_A, NEW_A)
OLD_B = "+ (r.ns?'<div>" + SPAN_NOSER + "</div>':'')"
NEW_B = "+ (r.ns?'<div>" + SPAN_NOSER + "</div>':(r.isrc==='sa'?'<div>" + SPAN_FB + "</div>':''))"
if OLD_B in h:
    h = h.replace(OLD_B, NEW_B)
OLD_N = '<p class="note">محسوبة من إغلاقات يومية سنة كاملة (ياهو فاينانس).</p>'
NEW_N = """<p class="note">'+(r.isrc==='sa'?'المؤشرات من ستوك أناليسيس على إغلاق '+esc(r.pd||'—')+' — متوسط ١٠٠ يوم غير متاح من المصدر البديل.':'محسوبة من إغلاقات يومية سنة كاملة (ياهو فاينانس).')+'</p>"""
if OLD_N in h:
    h = h.replace(OLD_N, NEW_N)
print('fallback badges', 'ok' if 'r.isrc' in h else 'MISSING')

# 4b) collapse duplicated badge/date lines left by older runs (keep the first pair only)
lines = h.split('\n')
out_lines = []
seen_pair = False
i = 0
while i < len(lines):
    if (lines[i].startswith("        + (r.ns?'<div>")
            and i + 1 < len(lines) and lines[i + 1].startswith("        + (r.pd&&r.pd!=DATADATE?")):
        if not seen_pair:
            out_lines.append(lines[i]); out_lines.append(lines[i + 1]); seen_pair = True
        i += 2
        continue
    out_lines.append(lines[i]); i += 1
removed = len(lines) - len(out_lines)
h = '\n'.join(out_lines)
if removed:
    print('dedup removed', removed, 'duplicate lines')

# 5) table row: show the price date next to the price when it is not the data close (Main, 25 Dec)
OLD_TD = "        + '<td>'+(r.p==null?'\u2014':f2(r.p))+'</td>'"
if OLD_TD in h and 'pdi.slice(8,10)' not in h:
    NEW_TD = ("        + '<td>'+(r.p==null?'\u2014':f2(r.p))"
              "+(r.pd&&r.pdi&&r.pd!=DATADATE?'<span style=\"font-size:10px;color:#e3b44b;margin-inline-start:4px\">'+r.pdi.slice(8,10)+'/'+r.pdi.slice(5,7)+'</span>':'')"
              "+'</td>'")
    h = h.replace(OLD_TD, NEW_TD, 1)
print('price date badge', 'ok' if 'pdi.slice(8,10)' in h else 'MISSING')

open('/downloads/egx/index.template.html', 'w', encoding='utf-8').write(h)
print('template ok', {p: h.count(p) for p in ('__DATA__', '__LAST__', '__DATADATE__', '__SYNC__', '__YHNOTE__')})
PY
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
[ -f screening_date.txt ] || echo '7 ديسمبر 2026' > screening_date.txt

# --- paths: rewrite the default root inside the generated scripts if EGX_DIR differs
case "$EGX" in
  *'#'*|*'&'*) echo "FAIL: EGX_DIR must not contain # or &"; exit 1;;
esac
if [ "$EGX" != "/downloads/egx" ]; then
  for f in "$B"/*.py; do sed -i "s#/downloads/egx#$EGX#g" "$f"; done
  echo "paths rewritten to $EGX"
fi
python3 _mktemplate.py || exit 1
python3 _mkmeta.py || exit 1

echo "pipeline written to $B"
ls -1 build.py ebparse.py sasparse.py gen.py render.py validate.py refresh.sh mk2.py mk_levels.py mk_lastclose.py tickers.txt compliant91.json screening_date.txt 2>/dev/null
if [ "${1:-}" = "--build" ]; then
  bash refresh.sh
fi
